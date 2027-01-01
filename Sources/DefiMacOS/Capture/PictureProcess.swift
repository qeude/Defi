import CoreGraphics
import Foundation
import IOSurface
import Synchronization

typealias WindowListImage = @Sendable (CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption) -> CGImage?

@objc private protocol PictureService {
  func picture(_ rect: CGRect, windows: UInt32, window: UInt32, image: UInt32,
    reply: @escaping @Sendable (IOSurface?, Data?) -> Void)
  /// Ends the process, without a reply, unless a capture is under way.
  func leave(reply: @escaping @Sendable () -> Void)
  func start(reply: @escaping @Sendable () -> Void)
}

/// macOS leaks 176 bytes into the process that asks for each picture of a window (27.3). The XPC service in Defi's
/// bundle asks instead, with Defi's Screen Recording permission, and is replaced now and then: the leak goes with it.
final class PictureProcess: Sendable {
  /// Nil outside the app bundle, as in tests.
  static let shared = PictureProcess(bundle: .main)

  private struct Use {
    var running = 0
    var made = 0
    var since = ContinuousClock.now
    var isLeaving = false
  }

  nonisolated(unsafe) private let connection: NSXPCConnection
  private let use = Mutex(Use())
  private let colorSpace = Mutex<(profile: Data, space: CGColorSpace)?>(nil)

  private init?(bundle: Bundle) {
    guard let name = bundle.bundleIdentifier.map({ $0 + ".pictures" }),
      FileManager.default.fileExists(atPath: bundle.bundlePath + "/Contents/XPCServices/\(name).xpc")
    else { return nil }
    connection = NSXPCConnection(serviceName: name)
    connection.remoteObjectInterface = NSXPCInterface(with: PictureService.self)
    connection.resume()
  }

  /// The process replaces `direct`, which stays the way when it cannot be reached.
  func picture(_ rect: CGRect, _ windows: CGWindowListOption, _ window: CGWindowID, _ image: CGWindowImageOption,
    otherwise direct: WindowListImage) -> CGImage? {
    use.withLock { $0.running += 1 }
    defer { finish() }
    let answer = Mutex<(IOSurface?, Data?)>((nil, nil))
    let isAnswered = ask {
      $0.picture(rect, windows: windows.rawValue, window: window, image: image.rawValue) { surface, profile in
        answer.withLock { $0 = (surface, profile) }
      }
    }
    guard isAnswered else { return direct(rect, windows, window, image) }
    guard case (let surface?, let profile?) = answer.withLock({ $0 }), let space = space(profile) else { return nil }
    return pictureImage(surface, space)
  }

  /// A process that left is started again by the next message, so one lost message is sent twice.
  private func ask(_ message: (any PictureService) -> Void) -> Bool {
    for _ in 0..<2 {
      let failed = Atomic(false)
      let service = connection.synchronousRemoteObjectProxyWithErrorHandler { _ in failed.store(true, ordering: .relaxed) }
      guard let service = service as? any PictureService else { return false }
      message(service)
      if !failed.load(ordering: .relaxed) { return true }
    }
    ribbonProxyLogger.error("picture-process-unreachable")
    return false
  }

  private func space(_ profile: Data) -> CGColorSpace? {
    colorSpace.withLock { known in
      if let known, known.profile == profile { return known.space }
      guard let space = CGColorSpace(iccData: profile as CFData) else { return nil }
      known = (profile, space)
      return space
    }
  }

  private func finish() {
    let isWorn = use.withLock { use in
      use.running -= 1
      use.made += 1
      guard !use.isLeaving, use.running == 0, pictureProcessIsWorn(made: use.made, age: ContinuousClock.now - use.since)
      else { return false }
      use.isLeaving = true
      return true
    }
    if isWorn { DispatchQueue.global(qos: .utility).async { self.replace() } }
  }

  /// Starting takes about 70 ms, so a new process starts before anyone needs it, while nobody uses the Mac.
  private func replace() {
    let isIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) >= 5
    let leaves = isIdle && use.withLock { $0.running == 0 }
    if leaves {
      (connection.synchronousRemoteObjectProxyWithErrorHandler { _ in } as? any PictureService)?.leave {}
      _ = ask { $0.start {} }
    }
    use.withLock { use in
      use.isLeaving = false
      if leaves { (use.made, use.since) = (0, .now) }
    }
  }
}

/// launchd waits 10 s before it restarts a process that lived less than that.
func pictureProcessIsWorn(made: Int, age: Duration) -> Bool { made >= 1000 && age > .seconds(15) }

func pictureSurface(_ image: CGImage) -> (IOSurface, Data)? {
  let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
  guard let profile = space.copyICCData() as Data?,
    let surface = IOSurface(properties: [
      .width: image.width, .height: image.height, .bytesPerElement: 4, .pixelFormat: 0x4247_5241, // BGRA
    ])
  else { return nil }
  surface.lock(options: [], seed: nil)
  defer { surface.unlock(options: [], seed: nil) }
  guard let context = CGContext(data: surface.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
    bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: pictureBitmapInfo.rawValue)
  else { return nil }
  context.setBlendMode(.copy)
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  return (surface, profile)
}

/// Reads the surface in place: no second copy of the picture.
func pictureImage(_ surface: IOSurface, _ space: CGColorSpace) -> CGImage? {
  CGDataProvider(dataInfo: Unmanaged.passRetained(surface).toOpaque(), data: surface.baseAddress,
    size: surface.bytesPerRow * surface.height, releaseData: { surface, _, _ in
      surface.map { Unmanaged<IOSurface>.fromOpaque($0).release() }
    }).flatMap {
      CGImage(width: surface.width, height: surface.height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: pictureBitmapInfo, provider: $0, decode: nil,
        shouldInterpolate: true, intent: .defaultIntent)
    }
}

private let pictureBitmapInfo = CGBitmapInfo(
  rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)

private final class PictureServer: NSObject, PictureService, NSXPCListenerDelegate, Sendable {
  private let running = Mutex(0)

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    connection.exportedInterface = NSXPCInterface(with: PictureService.self)
    connection.exportedObject = self
    connection.resume()
    return true
  }

  func picture(_ rect: CGRect, windows: UInt32, window: UInt32, image: UInt32,
    reply: @escaping @Sendable (IOSurface?, Data?) -> Void) {
    running.withLock { $0 += 1 }
    // A connection delivers one message at a time: a stalled capture would hold the others.
    Thread.detachNewThread {
      let picture = autoreleasepool {
        windowListImageDirect?(rect, CGWindowListOption(rawValue: windows), window, CGWindowImageOption(rawValue: image))
          .flatMap(pictureSurface)
      }
      self.running.withLock { $0 -= 1 }
      reply(picture?.0, picture?.1)
    }
  }

  /// A process that ends during a capture makes macOS ask the user about direct access to the screen.
  func leave(reply: @escaping @Sendable () -> Void) {
    if running.withLock({ $0 == 0 }) { exit(0) }
    reply()
  }

  func start(reply: @escaping @Sendable () -> Void) { reply() }
}

/// The whole of the picture process.
public func servePictures() -> Never {
  // Opens the connection to WindowServer that the captures need.
  _ = CGMainDisplayID()
  let server = PictureServer(), listener = NSXPCListener.service()
  listener.delegate = server
  listener.resume()
  dispatchMain()
}
