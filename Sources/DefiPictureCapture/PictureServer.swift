import CoreGraphics
import Darwin
import Foundation
import IOSurface
import Synchronization

/// Its own module, for a picture process of a few kilobytes that loads nothing else of Defi.
package typealias WindowListImage = @Sendable (CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption) -> CGImage?

/// Public CoreGraphics capture, resolved dynamically because newer SDKs mark the symbol unavailable. It reads the
/// window's own buffer in tens of milliseconds where a ScreenCaptureKit screenshot costs about a second here.
/// Each picture made from a list of windows, by `CGWindowListCreateImageFromArray` or SkyLight's window capture,
/// costs WindowServer 16 KB it never frees (macOS 27.3): always name one window, and stack the pictures here.
package let windowListImageDirect: WindowListImage? = {
  typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  guard let coreGraphics = dlopen(
    "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
    let symbol = dlsym(coreGraphics, "CGWindowListCreateImage")
  else { return nil }
  let capture = unsafeBitCast(symbol, to: Capture.self)
  return { rect, windows, windowID, image in
    capture(rect, windows.rawValue, windowID, image.rawValue)?.takeRetainedValue()
  }
}()

@objc package protocol PictureService {
  func picture(_ rect: CGRect, windows: UInt32, window: UInt32, image: UInt32,
    reply: @escaping @Sendable (IOSurface?, Data?) -> Void)
  /// Ends the process, without a reply, unless a capture is under way.
  func leave(reply: @escaping @Sendable () -> Void)
  func start(reply: @escaping @Sendable () -> Void)
}

package func pictureSurface(_ image: CGImage) -> (IOSurface, Data)? {
  let own = image.colorSpace.flatMap { space in space.model == .rgb ? space.copyICCData().map { (space, $0) } : nil }
  let space = own?.0 ?? CGColorSpace(name: CGColorSpace.sRGB)!
  guard let profile = (own?.1 ?? space.copyICCData()) as Data?,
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
package func pictureImage(_ surface: IOSurface, _ space: CGColorSpace) -> CGImage? {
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
package func servePictures() -> Never {
  // Opens the connection to WindowServer that the captures need.
  _ = CGMainDisplayID()
  let server = PictureServer(), listener = NSXPCListener.service()
  listener.delegate = server
  listener.resume()
  dispatchMain()
}
