import CoreGraphics
import CoreVideo
import DefiModel
import VideoToolbox

/// Pictures held in a surface the graphics hardware compresses by a quarter. The format is called lossy, but a block of
/// pixels only loses detail when it does not fit: text stays exact, and a photo changes by three levels of 255 at most.
/// Each function returns nil where the format is missing, and callers keep the plain picture. Each drains its own pool:
/// CoreVideo autoreleases whole surfaces, and the threads of Swift tasks keep them for minutes.
private let compressedFormat = kCVPixelFormatType_Lossy_32BGRA

private let transferLock = NSLock()
nonisolated(unsafe) private let transferSession: VTPixelTransferSession? = {
  var session: VTPixelTransferSession?
  return VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr ? session : nil
}()

private func converted(_ source: CVPixelBuffer, to format: OSType) -> CVPixelBuffer? {
  guard let session = transferSession,
    let output = windowPixelsBuffer(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source),
      format: format),
    transferLock.withLock({ VTPixelTransferSessionTransferImage(session, from: source, to: output) }) == noErr
  else { return nil }
  return output
}

/// Plain pixels in, the same picture compressed out.
func windowPixelsCompressed(_ source: CVPixelBuffer) -> (buffer: CVPixelBuffer, image: CGImage)? {
  guard CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA,
    let buffer = converted(source, to: compressedFormat), let image = ribbonProxyTaggedImage(buffer) else { return nil }
  return (buffer, image)
}

/// Pixels the processor can read, from a compressed surface; nil for any other.
func windowPixelsDecompressed(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
  guard CVPixelBufferGetPixelFormatType(buffer) == compressedFormat else { return nil }
  return converted(buffer, to: kCVPixelFormatType_32BGRA)
}

/// A small plain copy of a compressed surface, shrunk by the hardware; nil for any other.
func windowPixelsShrunk(_ buffer: CVPixelBuffer, longSide: Int) -> CGImage? {
  let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
  let scale = min(Double(longSide) / Double(max(width, height, 1)), 1)
  guard CVPixelBufferGetPixelFormatType(buffer) == compressedFormat else { return nil }
  return windowPictureResized(buffer, width: max(Int((Double(width) * scale).rounded(.up)), 1),
    height: max(Int((Double(height) * scale).rounded(.up)), 1), colorSpace: nil)
}

/// Private and read-only: the surface behind a WindowServer capture, which the hardware then converts without the
/// processor touching a pixel. Without the symbols, captures stay as WindowServer gave them.
private let imageSurface: (@Sendable (CGImage) -> IOSurfaceRef?)? = {
  typealias Property = @convention(c) (CGImage, CFString) -> UnsafeRawPointer?
  guard let coreGraphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
    let symbol = dlsym(coreGraphics, "CGImageGetProperty"), let key = dlsym(coreGraphics, "kCGImagePropertyIOSurface")
  else { return nil }
  let property = unsafeBitCast(symbol, to: Property.self)
  nonisolated(unsafe) let name = key.assumingMemoryBound(to: CFString.self).pointee
  return { image in
    guard let value = property(image, name) else { return nil }
    let object = Unmanaged<CFTypeRef>.fromOpaque(value).takeUnretainedValue()
    return CFGetTypeID(object) == IOSurfaceGetTypeID() ? (object as! IOSurfaceRef) : nil
  }
}()

func windowCaptureCompressed(_ image: CGImage) -> (buffer: CVPixelBuffer, image: CGImage)? {
  autoreleasepool { captureCompressed(image) }
}

private func captureCompressed(_ image: CGImage) -> (buffer: CVPixelBuffer, image: CGImage)? {
  // A cropped image shares the surface of the whole one.
  guard let surface = imageSurface?(image), IOSurfaceGetWidth(surface) == image.width,
    IOSurfaceGetHeight(surface) == image.height else { return nil }
  var source: Unmanaged<CVPixelBuffer>?
  guard CVPixelBufferCreateWithIOSurface(nil, surface, nil, &source) == kCVReturnSuccess,
    let source = source?.takeRetainedValue() else { return nil }
  if let space = image.colorSpace {
    CVBufferSetAttachment(source, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
  }
  return windowPixelsCompressed(source)
}
