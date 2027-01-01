import CoreGraphics
import DefiPictureCapture
import Foundation
import IOSurface
import Synchronization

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
