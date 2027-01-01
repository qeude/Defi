import Accelerate
import AppKit
import Compression
import CoreMedia
import CoreVideo
import DefiModel
import QuartzCore
import ScreenCaptureKit
import Synchronization
import VideoToolbox

package enum WindowCaptureMode: Sendable {
  case windowServer
  case composited
}

package struct WindowPicture: @unchecked Sendable {
  // An IOSurface or CGImage; the buffer keeps a captured surface alive.
  package let contents: AnyObject
  package var buffer: CVPixelBuffer? = nil
  /// In points; `pixelScale` pixels per point (2 for Retina captures).
  package let size: CGSize
  package var capturedAt: TimeInterval
  package var pixelScale: CGFloat = 1
  /// The colour along the right and bottom edges: fills a frame larger than the
  /// picture, which is never scaled up. Nil when the edge is transparent. Read only
  /// then: computing it decodes the picture.
  package var edge: CGColor? { edgeColor.value }
  private var edgeColor: WindowPictureEdge
  /// Whether the picture's interior is opaque: transparent overlays carry no synthetic shadow.
  package var hasOpaqueInterior: Bool { interiorOpacity.value }
  private var interiorOpacity: WindowPictureOpacity
  /// The picture includes the compositor backdrop behind a translucent window, so its
  /// square corners must be clipped to the window's corner radius.
  package var captureMode: WindowCaptureMode = .windowServer
  /// Whether the window needs the compositor backdrop behind its content; nil until classified.
  package var backdropRequired: Bool?
  package var needsCornerClip: Bool { captureMode == .composited }

  /// Set by the store from the capture request; consumers compare it with their window.
  package var appID = ""
  package var processID: Int32 = 0
  /// Scaled down to fit the byte cap; restored from `full`, else recaptured once shown.
  package var isReduced = false
  /// The full-resolution pixels, compressed: kept from the first reduction on.
  package var full: WindowPixels? = nil
  /// A restored picture's own stand-in: reducing it again costs nothing until a recapture.
  package var standIn: CGImage? = nil
  package let byteCost: Int

  package init(contents: AnyObject, buffer: CVPixelBuffer? = nil, size: CGSize, capturedAt: TimeInterval,
    pixelScale: CGFloat = 1) {
    self.contents = contents
    self.buffer = buffer
    self.size = size
    self.capturedAt = capturedAt
    self.pixelScale = pixelScale
    let image = CFGetTypeID(contents) == CGImage.typeID ? (contents as! CGImage) : nil
    edgeColor = WindowPictureEdge(image)
    interiorOpacity = WindowPictureOpacity(image)
    byteCost = buffer.map { CVPixelBufferGetBytesPerRow($0) * CVPixelBufferGetHeight($0) }
      ?? image.map { $0.bytesPerRow * $0.height }
      ?? Int(size.width * size.height * pixelScale * pixelScale * 4)
  }

  package var image: CGImage? { CFGetTypeID(contents) == CGImage.typeID ? (contents as! CGImage) : nil }

  /// The bytes left after reduction, or nil when reducing would not save anything.
  package var reducedByteCost: Int? {
    guard !isReduced, let size = windowPictureReducedPixels(image) else { return nil }
    return size.width * size.height * 4
  }

  /// The same point size at a lower pixel scale: every consumer draws it unchanged.
  /// One surface holds the full pixels: the stand-in is scaled and the original compressed from it.
  package func reduced() -> WindowPicture? {
    if let standIn, let full {
      var picture = WindowPicture(contents: standIn, size: size, capturedAt: capturedAt,
        pixelScale: CGFloat(standIn.width) / max(size.width, 1))
      picture.appID = appID; picture.processID = processID; picture.isReduced = true
      picture.full = full; picture.edgeColor = edgeColor; picture.interiorOpacity = interiorOpacity
      picture.captureMode = captureMode; picture.backdropRequired = backdropRequired
      return picture
    }
    guard let image, let pixels = windowPictureReducedPixels(image),
      let source = buffer ?? windowPixelsSurface(image) else { return nil }
    CVPixelBufferLockBaseAddress(source, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
    guard let small = windowPictureResized(source, width: pixels.width, height: pixels.height,
      colorSpace: image.colorSpace) else { return nil }
    var picture = WindowPicture(contents: small, size: size, capturedAt: capturedAt,
      pixelScale: CGFloat(pixels.width) / max(size.width, 1))
    picture.appID = appID; picture.processID = processID; picture.isReduced = true
    picture.full = full ?? WindowPixels(source, colorSpace: image.colorSpace)
    picture.captureMode = captureMode; picture.backdropRequired = backdropRequired
    // Keeps a colour already read; else the stand-in reads its own, small and cheap.
    if edgeColor.isRead { picture.edgeColor = edgeColor }
    if interiorOpacity.isRead { picture.interiorOpacity = interiorOpacity }
    return picture
  }

  /// The full-resolution picture a reduced one stands in for, decompressed.
  package func restored() -> WindowPicture? {
    guard isReduced, let full, let buffer = full.buffer(), let image = ribbonProxyTaggedImage(buffer)
    else { return nil }
    var picture = WindowPicture(contents: image, buffer: buffer, size: size, capturedAt: capturedAt,
      pixelScale: CGFloat(full.width) / max(size.width, 1))
    picture.appID = appID; picture.processID = processID; picture.full = full
    picture.standIn = self.image
    picture.captureMode = captureMode; picture.backdropRequired = backdropRequired
    // Same pixels: the stand-in's colour holds, and decoding the full picture is spared.
    picture.edgeColor = edgeColor
    picture.interiorOpacity = interiorOpacity
    return picture
  }
}

/// A picture's edge colour, read on first use and shared by the stand-ins of the same pixels.
final class WindowPictureEdge: @unchecked Sendable {
  private let lock = NSLock()
  private var image: CGImage?
  private var color: CGColor?

  init(_ image: CGImage?) { self.image = image }

  var isRead: Bool { lock.withLock { image == nil } }

  var value: CGColor? {
    lock.withLock {
      if let image { color = ribbonProxyEdgeColor(image); self.image = nil }
      return color
    }
  }
}

/// Whether a picture's interior is opaque, read on first use and shared by stand-ins of the same pixels.
final class WindowPictureOpacity: @unchecked Sendable {
  private let lock = NSLock()
  private var image: CGImage?
  private var opaque = true

  init(_ image: CGImage?) { self.image = image }

  var isRead: Bool { lock.withLock { image == nil } }

  var value: Bool {
    lock.withLock {
      if let image { opaque = ribbonProxyImageHasOpaqueInterior(image); self.image = nil }
      return opaque
    }
  }
}

/// A full-resolution BGRA picture, LZ4-compressed: a window shrinks tens of times and
/// decompresses in about 10 ms, straight into an IOSurface the layers display as is.
package struct WindowPixels: @unchecked Sendable {
  let data: Data
  let width: Int
  let height: Int
  /// The row stride of an IOSurface this size: restoration decodes into it in place.
  let bytesPerRow: Int
  let colorSpace: CGColorSpace?

  /// From a locked BGRA surface. Nil below a fourfold saving (video, photos): the reduced
  /// picture is then recaptured instead.
  init?(_ source: CVPixelBuffer, colorSpace: CGColorSpace?) {
    guard let base = CVPixelBufferGetBaseAddress(source)?.assumingMemoryBound(to: UInt8.self) else { return nil }
    let stride = CVPixelBufferGetBytesPerRow(source), height = CVPixelBufferGetHeight(source)
    let length = stride * height
    guard let data = windowPixelsScratch(length / 4, { scratch, capacity -> Data? in
      let count = compression_encode_buffer(scratch, capacity, base, length, nil, COMPRESSION_LZ4)
      return count > 0 ? Data(bytes: scratch, count: count) : nil
    }) else { return nil }
    self.data = data
    width = CVPixelBufferGetWidth(source); self.height = height; bytesPerRow = stride
    self.colorSpace = colorSpace
  }

  var fullByteCount: Int { bytesPerRow * height }

  func buffer() -> CVPixelBuffer? {
    guard let buffer = windowPixelsBuffer(width: width, height: height),
      CVPixelBufferGetBytesPerRow(buffer) == bytesPerRow else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
    let decoded = data.withUnsafeBytes {
      compression_decode_buffer(base, fullByteCount, $0.bindMemory(to: UInt8.self).baseAddress!, data.count,
        nil, COMPRESSION_LZ4)
    }
    guard decoded == fullByteCount else { return nil }
    if let colorSpace { CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate) }
    return buffer
  }
}

/// The capture's pixels in a BGRA surface of our own. Not through Core Image: it keeps a full-size surface for each
/// picture it reads, and gives none back, not even from `clearCaches()` (macOS 27.3).
private func windowPixelsSurface(_ image: CGImage) -> CVPixelBuffer? {
  guard let buffer = windowPixelsBuffer(width: image.width, height: image.height) else { return nil }
  CVPixelBufferLockBaseAddress(buffer, [])
  defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
  // The picture's own space: pixels are copied as captured. A bitmap takes no other kind than RGB.
  let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
  guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
    width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
    space: own ?? CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
  else { return nil }
  context.interpolationQuality = .none
  context.setBlendMode(.copy)
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  return buffer
}

private func windowPixelsBuffer(width: Int, height: Int) -> CVPixelBuffer? {
  var buffer: CVPixelBuffer?
  CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
    [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
  return buffer
}

/// Pages returned to the system on exit: the allocator would keep a freed multi-megabyte block.
private func windowPixelsScratch<T>(_ capacity: Int,
  _ body: (UnsafeMutablePointer<UInt8>, Int) -> T?) -> T? {
  guard capacity > 0, let pages = mmap(nil, capacity, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
    pages != MAP_FAILED else { return nil }
  defer { munmap(pages, capacity) }
  return body(pages.assumingMemoryBound(to: UInt8.self), capacity)
}

// A stand-in for the few frames a restoration takes, and for Overview cards: a quarter of a
// 5K-wide window still reads as the window, at about 2 MB in compressible memory.
let windowPictureReducedLongSide = 1_024
/// A slow capture backlog must not delay visible windows; the rest follows next pass.
let maximumCaptureRequestsPerPass = 3

func windowPictureReducedPixels(_ image: CGImage?) -> (width: Int, height: Int)? {
  guard let image else { return nil }
  let scale = Double(windowPictureReducedLongSide) / Double(max(image.width, image.height))
  guard scale < 1 else { return nil }
  return (max(Int(Double(image.width) * scale), 1), max(Int(Double(image.height) * scale), 1))
}

/// The hardware scaler shrinks the picture: a 5K Lanczos downscale on the CPU was the largest
/// cost of every budget reduction, and a Core Image scale kept hundreds of megabytes of
/// intermediate surfaces cached. One session, serialized: reductions run one at a time.
private let windowPictureScalerLock = NSLock()
nonisolated(unsafe) private let windowPictureScaler: VTPixelTransferSession? = {
  var session: VTPixelTransferSession?
  guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr,
    let session else { return nil }
  VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DownsamplingMode,
    value: kVTDownsamplingMode_Average)
  return session
}()

func windowPictureResized(_ source: CVPixelBuffer, width: Int, height: Int,
  colorSpace: CGColorSpace?) -> CGImage? {
  guard let output = windowPixelsBuffer(width: width, height: height),
    windowPictureScalerLock.withLock({
      windowPictureScaler.map { VTPixelTransferSessionTransferImage($0, from: source, to: output) == noErr } ?? false
    })
  else { return nil }
  var image: CGImage?
  VTCreateCGImageFromCVPixelBuffer(output, options: nil, imageOut: &image)
  guard let image else { return nil }
  return colorSpace.flatMap { image.copy(colorSpace: $0) } ?? image
}

/// Positions sampled along each border. Prime, so it rarely falls in step with text lines.
private let ribbonProxyEdgeSampleCount = 251

/// Average colour of the picture's right and bottom borders, without the rounded corners:
/// their transparency would let the desktop show faintly through an opaque window's fill.
func ribbonProxyEdgeColor(_ image: CGImage) -> CGColor? {
  guard let borders = ribbonProxyEdgeSamples(image), let right = ribbonProxyMeanColor(borders.right),
    let bottom = ribbonProxyMeanColor(borders.bottom) else { return nil }
  // The bottom half over the right: both borders weigh the same.
  let mean = bottom * 0.5 + right * (1 - 0.5 * bottom.w)
  guard mean.w * 255 >= 0.5 else { return nil }
  // Premultiplied.
  return CGColor(srgbRed: mean.x / mean.w, green: mean.y / mean.w, blue: mean.z / mean.w, alpha: mean.w)
}

/// Pixels of the right and bottom borders, still in the picture's own space: Core Graphics
/// converts every pixel of what it draws into another space, even those it then skips. Across a
/// border every pixel is kept, or a one-pixel frame line would weigh several times its share.
func ribbonProxyEdgeSamples(_ image: CGImage) -> (right: CGImage, bottom: CGImage)? {
  let strip = max(image.width / 50, 2), corner = min(80, image.width / 4, image.height / 4)
  guard let right = image.cropping(to: CGRect(x: image.width - strip, y: corner, width: strip,
      height: image.height - 2 * corner)),
    let bottom = image.cropping(to: CGRect(x: corner, y: image.height - strip,
      width: image.width - 2 * corner, height: strip))
  else { return nil }
  func sampled(_ border: CGImage, width: Int, height: Int) -> CGImage {
    // Eight bits lose too much of a deeper picture, and some spaces have no context.
    guard border.bitsPerComponent == 8, let space = border.colorSpace, space.model == .rgb, space.supportsOutput
    else { return border }
    return ribbonProxyDrawnPixels(border, width: width, height: height, space: space)?.makeImage() ?? border
  }
  return (sampled(right, width: right.width, height: min(right.height, ribbonProxyEdgeSampleCount)),
    sampled(bottom, width: min(bottom.width, ribbonProxyEdgeSampleCount), height: bottom.height))
}

/// Premultiplied BGRA, nearest pixels.
private func ribbonProxyDrawnPixels(_ image: CGImage, width: Int, height: Int, space: CGColorSpace) -> CGContext? {
  guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
  context.interpolationQuality = .none
  context.setBlendMode(.copy)
  context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
  return context
}

/// Mean premultiplied sRGB and alpha, from 0 to 1.
private func ribbonProxyMeanColor(_ image: CGImage) -> SIMD4<Double>? {
  let width = image.width, height = image.height
  guard let space = CGColorSpace(name: CGColorSpace.sRGB),
    let context = ribbonProxyDrawnPixels(image, width: width, height: height, space: space),
    let data = context.data else { return nil }
  var sum = SIMD4<UInt32>.zero
  for row in 0..<height {
    let pixels = (data + row * context.bytesPerRow).assumingMemoryBound(to: SIMD4<UInt8>.self)
    for column in 0..<width { sum &+= SIMD4<UInt32>(truncatingIfNeeded: pixels[column]) }
  }
  return SIMD4(Double(sum.z), Double(sum.y), Double(sum.x), Double(sum.w)) / Double(255 * width * height)
}

/// Transparent pictures must not receive the filled card shadow.
func ribbonProxyImageHasOpaqueInterior(_ image: CGImage) -> Bool {
  switch image.alphaInfo {
  case .none, .noneSkipFirst, .noneSkipLast: return true
  default: break
  }
  // Nine single-pixel interior crops: avoids decoding and mapping a whole 5K capture.
  let grid = 3, count = grid * grid * 4
  let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
  pixels.initialize(repeating: 0, count: count)
  defer { pixels.deallocate() }
  guard image.width > 0, image.height > 0,
    let context = CGContext(data: pixels, width: grid * grid, height: 1, bitsPerComponent: 8,
      bytesPerRow: count, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
  context.interpolationQuality = .none
  for row in 0..<grid {
    for column in 0..<grid {
      let point = CGRect(x: (2 * column + 1) * image.width / (2 * grid),
        y: (2 * row + 1) * image.height / (2 * grid), width: 1, height: 1)
      guard let sample = image.cropping(to: point) else { return true }
      context.draw(sample, in: CGRect(x: row * grid + column, y: 0, width: 1, height: 1))
    }
  }
  return stride(from: 3, to: count, by: 4).allSatisfy { pixels[$0] >= 128 }
}

/// Samples a uniform grid of single pixels, avoiding the rounded corners of a capture.
func ribbonProxySampleGrid(_ image: CGImage, side: Int = 5) -> [UInt8]? {
  guard side > 0, image.width >= side, image.height >= side else { return nil }
  var pixels = [UInt8](repeating: 0, count: side * side * 4)
  let sampled = pixels.withUnsafeMutableBytes { raw -> Bool in
    guard let base = raw.baseAddress,
      let context = CGContext(data: base, width: side, height: side, bitsPerComponent: 8,
        bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    context.interpolationQuality = .none
    for row in 0..<side {
      for column in 0..<side {
        let point = CGRect(x: (2 * column + 1) * image.width / (2 * side),
          y: (2 * row + 1) * image.height / (2 * side), width: 1, height: 1)
        guard let sample = image.cropping(to: point) else { return false }
        context.draw(sample, in: CGRect(x: column, y: row, width: 1, height: 1))
      }
    }
    return true
  }
  return sampled ? pixels : nil
}

/// The composite cut to the window's own alpha: a glass sheet keeps the blur the compositor
/// drew through it, and its transparent shadow margin stays transparent.
func ribbonProxyImageMasked(_ composite: CGImage, by direct: CGImage) -> CGImage? {
  guard composite.width == direct.width, composite.height == direct.height,
    let context = CGContext(data: nil, width: direct.width, height: direct.height, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
  else { return nil }
  let bounds = CGRect(x: 0, y: 0, width: direct.width, height: direct.height)
  context.draw(composite, in: bounds)
  context.setBlendMode(.destinationIn)
  context.draw(direct, in: bounds)
  return context.makeImage()
}

/// Whether a window capture is missing a backdrop the Compositor was showing through it.
/// Both captures come from the same live window, so isolated content changes can differ;
/// a large difference across an opaque interior marks a glass window.
func ribbonProxyImageNeedsBackdrop(_ direct: CGImage, _ composite: CGImage) -> Bool {
  guard direct.width == composite.width, direct.height == composite.height,
    let directPixels = ribbonProxySampleGrid(direct),
    let compositePixels = ribbonProxySampleGrid(composite),
    // A window with its own alpha already shows the live desktop through the overlay.
    stride(from: 3, to: directPixels.count, by: 4).allSatisfy({ directPixels[$0] >= 250 })
  else { return false }
  var changed = 0, total = 0
  for offset in stride(from: 0, to: directPixels.count, by: 4) {
    let difference = abs(Int(directPixels[offset]) - Int(compositePixels[offset]))
      + abs(Int(directPixels[offset + 1]) - Int(compositePixels[offset + 1]))
      + abs(Int(directPixels[offset + 2]) - Int(compositePixels[offset + 2]))
    total += difference
    if difference >= 45 { changed += 1 }
  }
  let cells = directPixels.count / 4
  return changed >= max(2, cells / 4) && total >= cells * 12
}

/// A single-window capture as a picture, or nil when it does not match the window.
/// Kept as the CGImage: an IOSurface copy ignores contentsScale and showed Retina
/// pictures at twice their size.
func windowPicture(_ image: CGImage, native: Rect) -> WindowPicture? {
  guard let points = ribbonProxyCapturedPoints(image, native: native) else { return nil }
  return WindowPicture(contents: image, size: points.size, capturedAt: CACurrentMediaTime(),
    pixelScale: points.scale)
}

func windowPicture(_ capture: WindowCaptureImage) -> WindowPicture? {
  guard var picture = windowPicture(capture.image, native: capture.frame) else { return nil }
  picture.captureMode = capture.mode
  picture.backdropRequired = capture.backdropRequired
  return picture
}

/// A window macOS is still growing in: its frame is a few points off its picture, so the
/// picture keeps its own size.
func windowPicture(_ capture: WindowCaptureImage, scale: CGFloat) -> WindowPicture {
  var picture = WindowPicture(contents: capture.image,
    size: CGSize(width: Double(capture.image.width) / scale,
      height: Double(capture.image.height) / scale),
    capturedAt: CACurrentMediaTime(), pixelScale: scale)
  picture.captureMode = capture.mode
  picture.backdropRequired = capture.backdropRequired
  return picture
}

func windowPicture(_ images: [CGImage]?, native: Rect) -> WindowPicture? {
  guard let images, images.count == 1, let image = images.first else { return nil }
  return windowPicture(image, native: native)
}

/// The point size of a capture of a window `native` points large, at 1× or Retina.
func ribbonProxyCapturedPoints(_ image: CGImage, native: Rect) -> (size: CGSize, scale: CGFloat)? {
  for scale in [2.0, 1.0, 3.0] {
    let size = CGSize(width: Double(image.width) / scale, height: Double(image.height) / scale)
    if ribbonProxyPictureMatches(captured: size, native: native) { return (size, CGFloat(scale)) }
  }
  return nil
}

extension Notification.Name {
  package static let windowCapturesArrived = Notification.Name("com.qeude.defi.window-captures-arrived")
}

func announceWindowCaptures() {
  NavigationActor.enqueue { RibbonProxyPresenter.picturesArrived() }
  NotificationCenter.default.post(name: .windowCapturesArrived, object: nil)
}

struct WindowCaptureBudgetEntry {
  let id: WindowID
  /// WindowServer bytes held: zero once reduced.
  let bytes: Int
  /// False when the picture is already reduced or too small to shrink.
  let reducible: Bool
  let shownAt: TimeInterval
}

/// Most recently shown first: full resolution until the cap, then reduced; a picture too
/// small to reduce is dropped. Only full captures count against the cap: they stay resident
/// in WindowServer, while reduced copies are ours and compressible.
/// Once one picture is reduced every older one is too, so recency alone decides.
func windowCaptureBudgetPlan(_ entries: [WindowCaptureBudgetEntry], limit: Int)
  -> (reduce: [WindowID], drop: [WindowID]) {
  var remaining = limit, full = true
  var reduce: [WindowID] = [], drop: [WindowID] = []
  for entry in entries.sorted(by: {
    $0.shownAt != $1.shownAt ? $0.shownAt > $1.shownAt : $0.id.rawValue < $1.id.rawValue
  }) {
    if (full || !entry.reducible) && entry.bytes <= remaining {
      remaining -= entry.bytes
    } else if entry.reducible {
      full = false
      reduce.append(entry.id)
    } else {
      full = false
      drop.append(entry.id)
    }
  }
  return (reduce, drop)
}

/// One picture per window for every consumer (ribbon motion, Overview cards and zoom),
/// under one byte cap. Thread-safe so a navigation never waits for the main thread.
final package class WindowCaptureStore: @unchecked Sendable {
  static package let shared = WindowCaptureStore()
  // Full captures are WindowServer IOSurfaces: each byte held stays resident and
  // uncompressed in WindowServer. Reduced copies are ours and compressible.
  static package let byteLimit = 128 * 1_024 * 1_024
  private let lock = NSLock()
  private var pictures: [WindowID: WindowPicture] = [:]
  private var shown: [WindowID: TimeInterval] = [:]
  private var reducing: Set<WindowID> = []
  private var restoring: Set<WindowID> = []
  private var budgetDeferred = false
  /// Serial: each reduction allocates a full-size surface; restorations of a batch run in parallel.
  private let pixelQueue = DispatchQueue(label: "com.qeude.defi.capture-pixels", qos: .userInitiated)
  private var backgrounds: [CGDirectDisplayID: CGImage] = [:]
  private var icons: [Int32: CGImage] = [:]
  private var limit: Int
  private var fullLimit: Int
  private let baseLimit: Int
  private let isMoving: @Sendable () -> Bool

  package init(byteLimit: Int = WindowCaptureStore.byteLimit,
    isMoving: @escaping @Sendable () -> Bool = { RibbonProxyStore.shared.isMoving }) {
    self.isMoving = isMoving
    baseLimit = byteLimit
    fullLimit = byteLimit
    limit = byteLimit
  }

  /// At least three screens of the largest display stay sharp: on 5K the base cap held
  /// fewer windows than a ribbon shows and its neighbours, so every navigation reduced and
  /// restored pictures, about a tenth of a second of CPU each.
  package func fit(_ screens: [RibbonProxyScreen]) {
    let largest = screens.map { Int($0.frame.width * $0.frame.height * $0.scale * $0.scale * 4) }.max() ?? 0
    let fitted = max(baseLimit, 3 * largest)
    let changed = locked { () -> Bool in
      guard fitted != fullLimit else { return false }
      if limit == fullLimit { limit = fitted }
      fullLimit = fitted
      return true
    }
    if changed { enforceBudget() }
  }

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock(); defer { lock.unlock() }
    return body()
  }

  package func picture(_ id: WindowID) -> WindowPicture? { locked { pictures[id] } }
  package var pictureIDs: Set<WindowID> { locked { Set(pictures.keys) } }
  package var byteCount: Int { locked { pictures.values.reduce(0) { $0 + $1.byteCost + ($1.full?.data.count ?? 0) } } }
  package var reducedCount: Int { locked { pictures.values.filter(\.isReduced).count } }
  package var compressedCount: Int { locked { pictures.values.filter { $0.full != nil }.count } }
  /// Full-resolution bytes held as surfaces: what the cap bounds.
  package var fullByteCount: Int { locked { pictures.values.filter { !$0.isReduced }.reduce(0) { $0 + $1.byteCost } } }
  package var backgroundByteCount: Int { locked { backgrounds.values.reduce(0) { $0 + $1.bytesPerRow * $1.height } } }
  package var count: Int { locked { pictures.count } }

  /// Returns once queued reductions and restorations have run, with any they queue in turn.
  package func waitForPixelWork() {
    repeat { pixelQueue.sync {} } while !locked({ reducing.isEmpty && restoring.isEmpty })
  }

  /// A capture pass stores its pictures with `enforcingBudget: false` and calls `enforceBudgetOnce()` at its end.
  package func setPicture(_ picture: WindowPicture, for window: RibbonProxyRefresh, enforcingBudget: Bool = true) {
    var picture = picture
    picture.appID = window.appID; picture.processID = window.processID
    locked { pictures[window.id] = picture }
    if enforcingBudget { enforceBudget() }
  }

  package func enforceBudgetOnce() { enforceBudget() }

  /// A consumer displayed these windows: they keep full resolution longest.
  package func markShown(_ ids: [WindowID], at time: TimeInterval = CACurrentMediaTime()) {
    locked { for id in ids { shown[id] = time } }
  }

  /// Decompresses the reduced pictures among `ids` that the cap keeps at full resolution
  /// once restored, off the caller's thread; consumers swap to them when announced.
  /// Returns the reduced pictures among `ids` that become sharp.
  @discardableResult
  package func restore(_ ids: [WindowID]) -> Set<WindowID> {
    let (sharpening, work): (Set<WindowID>, [(WindowID, WindowPicture)]) = locked {
      // Planned as if every restorable picture were full: what fits is restored, and
      // the next budget pass keeps it rather than reducing it again.
      let plan = windowCaptureBudgetPlan(pictures.map { id, picture in
        let restorable = picture.isReduced ? picture.full : nil
        return WindowCaptureBudgetEntry(id: id,
          bytes: restorable?.fullByteCount ?? (picture.isReduced ? 0 : picture.byteCost),
          reducible: restorable != nil || picture.reducedByteCost != nil, shownAt: shown[id] ?? 0)
      }, limit: limit)
      let kept = Set(ids).subtracting(plan.reduce).subtracting(plan.drop)
        .filter { pictures[$0]?.isReduced == true && pictures[$0]?.full != nil }
      return (kept, kept.compactMap { id in
        guard let picture = pictures[id], restoring.insert(id).inserted else { return nil }
        return (id, picture)
      })
    }
    guard !work.isEmpty else { return sharpening }
    pixelQueue.async { [self] in
      // In parallel: the windows a motion waits for sharpen together, within a frame or two.
      DispatchQueue.concurrentPerform(iterations: work.count) { index in
        let (id, picture) = work[index]
        // Per picture: Core Image and CoreVideo autorelease their full-size buffers.
        let restored = autoreleasepool { picture.restored() }
        locked {
          restoring.remove(id)
          guard let restored, pictures[id]?.contents === picture.contents else { return }
          var replacement = restored
          replacement.capturedAt = pictures[id]?.capturedAt ?? restored.capturedAt
          pictures[id] = replacement
        }
      }
      enforceBudget()
      DispatchQueue.main.async { announceWindowCaptures() }
    }
    return sharpening
  }

  /// Every picture becomes stale (kept as a stand-in until recaptured).
  package func expirePictures() {
    locked {
      pictures = pictures.mapValues {
        var picture = $0
        picture.capturedAt = 0
        picture.backdropRequired = nil
        return picture
      }
    }
  }
  package func retainPictures(_ ids: Set<WindowID>) {
    locked {
      pictures = pictures.filter { ids.contains($0.key) }
      shown = shown.filter { ids.contains($0.key) }
      icons = icons.filter { processIsRunning($0.key) }
    }
  }
  package func background(_ id: CGDirectDisplayID) -> CGImage? { locked { backgrounds[id] } }
  package func setBackground(_ image: CGImage, for id: CGDirectDisplayID) { locked { backgrounds[id] = image } }
  package func retainBackgrounds(_ ids: Set<CGDirectDisplayID>) { locked { backgrounds = backgrounds.filter { ids.contains($0.key) } } }
  package func icon(_ processID: Int32) -> CGImage? { locked { icons[processID] } }
  package func setIcon(_ icon: CGImage, for processID: Int32) {
    // Here too: without Screen Recording no picture is taken.
    locked { icons = icons.filter { processIsRunning($0.key) }; icons[processID] = icon }
  }
  package func clear() { locked { pictures = [:]; backgrounds = [:]; reducing = [] } }

  /// Warning quarters the cap, but never below twice the displays' own pixels: the windows
  /// in view and those a motion brings in stay sharp. Critical drops every picture; normal
  /// restores the cap.
  package func applyMemoryPressure(_ events: DispatchSource.MemoryPressureEvent,
    screens: [RibbonProxyScreen] = RibbonProxyStore.shared.allScreens) {
    if events.contains(.critical) { clear() }
    let screenBytes = screens.reduce(0) { $0 + Int($1.frame.width * $1.frame.height * $1.scale * $1.scale * 4) }
    locked { limit = events.contains(.normal) ? fullLimit : min(fullLimit, max(fullLimit / 4, 2 * screenBytes)) }
    enforceBudget()
  }

  private func enforceBudget() {
    // A reduction reads and compresses a full picture, on the GPU too: never while the
    // compositor draws a motion. The cap catches up once the screen is still.
    if isMoving() {
      let scheduled = locked { () -> Bool in defer { budgetDeferred = true }; return budgetDeferred }
      guard !scheduled else { return }
      pixelQueue.asyncAfter(deadline: .now() + 0.25) { [self] in
        locked { budgetDeferred = false }
        enforceBudget()
      }
      return
    }
    let work: [(WindowID, WindowPicture)] = locked {
      let plan = windowCaptureBudgetPlan(pictures.map { id, picture in
        WindowCaptureBudgetEntry(id: id, bytes: picture.isReduced ? 0 : picture.byteCost,
          reducible: picture.reducedByteCost != nil, shownAt: shown[id] ?? 0)
      }, limit: limit)
      for id in plan.drop { pictures[id] = nil }
      return plan.reduce.compactMap { id in
        reducing.insert(id).inserted ? pictures[id].map { (id, $0) } : nil
      }
    }
    guard !work.isEmpty else { return }
    // shortcut: a one-time downscale and compression per demoted picture; the GPU draws every consumer.
    pixelQueue.async { [self] in
      var replaced = false
      for (index, (id, picture)) in work.enumerated() {
        // A motion started mid-batch: the rest waits until the screen is still again.
        if isMoving() {
          locked { for (id, _) in work[index...] { reducing.remove(id) } }
          replaced = true
          break
        }
        let reduced = autoreleasepool { picture.reduced() }
        replaced = locked {
          reducing.remove(id)
          // A newer capture replaced it meanwhile: plan again once this batch ends.
          guard let current = pictures[id], current.contents === picture.contents else { return true }
          // Keeps an expiry (appearance change) made while reducing.
          var replacement = reduced
          replacement?.capturedAt = current.capturedAt
          pictures[id] = replacement
          return false
        } || replaced
      }
      if replaced { enforceBudget() }
      // Consumers holding the full pictures swap to the reduced ones and release them.
      DispatchQueue.main.async { announceWindowCaptures() }
    }
  }
}

private let keepWarmParked = Atomic<Bool>(false)

/// Called on the event tap thread for each input event: re-arms an idle-parked keep-warm loop once.
func wakeKeepWarmOnInput() {
  guard keepWarmParked.load(ordering: .relaxed),
    keepWarmParked.exchange(false, ordering: .acquiringAndReleasing)
  else { return }
  DispatchQueue.main.async { MainActor.assumeIsolated { WindowCaptureCache.shared.keepWarm() } }
}

/// Whether someone has only typed since they last did anything else. Nothing moves meanwhile: pictures taken since show all
/// but the text, so they wait for the typing to end. macOS 15 may light its recording indicator for each capture (issue #778).
struct TypingSpell {
  private var typed = false, otherInputAt: CFTimeInterval = 0

  mutating func noteKey() { typed = true }
  /// Anything else may move a window. Returns whether it ends a spell long enough to age the picture of the window typed in.
  mutating func noteOther(at now: CFTimeInterval) -> Bool {
    defer { (typed, otherInputAt) = (false, now) }
    return typed && now - otherInputAt > 2.5
  }
  /// A second later, the focus and its title bars have settled.
  func spares(pictureAt capturedAt: CFTimeInterval) -> Bool { typed && capturedAt > otherInputAt + 1 }
}
private let typingSpell = Mutex(TypingSpell())

/// A letter, a new line or a capital, and letting go of any key; what Command, Control or Option starts may move a window.
func isTyping(_ type: CGEventType, _ event: CGEvent) -> Bool {
  type == .keyUp || (type == .keyDown || type == .flagsChanged) && event.flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate])
}

/// Event tap thread, for each input event.
func noteTyping(_ type: CGEventType, _ event: CGEvent) {
  guard isTyping(type, event) else { return noteInputOtherThanTyping() }
  if type == .keyDown { typingSpell.withLock { $0.noteKey() } }
}

func noteInputOtherThanTyping() {
  guard typingSpell.withLock({ $0.noteOther(at: CACurrentMediaTime()) }) else { return }
  DispatchQueue.main.async { MainActor.assumeIsolated { WindowCaptureCache.shared.captureTyped() } }
}

/// When the end of a typing spell last had each window captured: the motion shows the picture as it comes.
private let windowCapturesUnderWay = Mutex<[WindowID: CFTimeInterval]>([:])
func windowCaptureIsUnderWay(_ id: WindowID) -> Bool {
  windowCapturesUnderWay.withLock { started in
    started = started.filter { CACurrentMediaTime() - $0.value < 0.3 }
    return started[id] != nil
  }
}

/// Main-thread side: decides what to capture and when, for every consumer.
@MainActor
final package class WindowCaptureCache {
  static package let shared = WindowCaptureCache()
  private var appearanceObserver: NSObjectProtocol?
  private(set) package var failureCount = 0
  /// Includes a pass waiting out a motion: it still captures once the motion ends.
  package var isCapturing: Bool { refresh != nil || slowCapturesRunning }
  private var refresh: Task<Void, Never>?
  private var warming: Task<Void, Never>?
  /// Aged pictures on screen that the next pass refreshes.
  private var warmIDs: Set<WindowID> = []
  private var refreshDue: CFTimeInterval = 0
  private var refreshQueuedSoon = false
  /// The last pass found a motion running: retry shortly, never in a tight loop.
  private var refreshBlockedByMotion = false
  private var slowCapturesRunning = false
  /// ScreenCaptureKit failures by the frame they failed at: skipped until the window
  /// changes or an Overview opening retries it, so a backlog never stalls behind them.
  private var fallbackFailures: [WindowID: Rect] = [:]
  /// Windows a running presentation waits for: captured first, reported at once.
  private var urgent: Set<WindowID> = []
  private var refreshing = false
  private var refreshQueued = false
  private var refreshAfterLanding = false
  private var queue = WindowCaptureQueue(canCaptureDirect: windowCaptureService.canCaptureDirect)
  private var pendingStills: [RibbonProxyRefresh] = []
  private var pendingDisplays: [CGDirectDisplayID: RibbonProxyScreen] = [:]
  private var forcedBackgrounds: Set<CGDirectDisplayID> = []
  private var agedBackgrounds: Set<CGDirectDisplayID> = []
  private var backgroundCapturedAt: [CGDirectDisplayID: CFTimeInterval] = [:]
  /// Displays showing a fullscreen Space: their desktop is off screen and captures black.
  private var fullscreenDisplays: Set<CGDirectDisplayID> = []

  package func setFullscreenDisplays(_ displays: Set<CGDirectDisplayID>) {
    guard displays != fullscreenDisplays else { return }
    let returned = fullscreenDisplays.subtracting(displays)
    fullscreenDisplays = displays
    guard !returned.isEmpty else { return }
    // After the Space slide, so the capture shows the desktop and nothing in between.
    for screen in RibbonProxyStore.shared.allScreens where returned.contains(screen.displayID) {
      pendingDisplays[screen.displayID] = screen
    }
    forcedBackgrounds.formUnion(returned)
    scheduleRefresh(after: 1, afterLanding: false)
  }

  private init() {
    // Light and dark mode redraw every window and may swap the wallpaper: pictures
    // stay as stand-ins but are recaptured as soon as each window is in view.
    appearanceObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        let cache = WindowCaptureCache.shared
        guard !WindowCaptureStore.shared.pictureIDs.isEmpty else { return }
        ribbonProxyLogger.notice("appearance-changed pictures expired")
        WindowCaptureStore.shared.expirePictures()
        for screen in RibbonProxyStore.shared.allScreens { cache.requestBackground(screen, force: true) }
        cache.scheduleRefresh(after: 0.3, afterLanding: false)
      }
    }
  }

  /// The backdrop of the next motion shows the new picture, not the one before it.
  func wallpaperChanged() {
    for screen in RibbonProxyStore.shared.allScreens { requestBackground(screen, force: true) }
  }

  /// Keeps pictures warm for the next navigation. Missing or resized pictures are
  /// captured promptly; others refresh rarely.
  package func noteWindows(_ windows: [RibbonProxyRefresh], on display: CGDirectDisplayID, afterLanding: Bool) {
    RibbonProxyRenderer.shared.refreshEnvironment()
    guard RibbonProxyRenderer.shared.enabled, RibbonProxyStore.shared.isAuthorized else { return }
    let store = WindowCaptureStore.shared
    // A neighbour enters on the next step: kept sharp right behind the windows in view,
    // which are recaptured instead.
    let neighbours = windows.filter { $0.distance > 0 && $0.distance < $0.frame.width }.map(\.id)
    store.markShown(neighbours, at: CACurrentMediaTime() - 1)
    store.markShown(windows.filter { $0.distance == 0 }.map(\.id))
    sharpenNeighbours(neighbours, on: display)
    queue.note(windows)
    for window in windows where window.distance == 0 {
      if let screen = RibbonProxyStore.shared.screen(containing: window.frame) {
        pendingDisplays[screen.displayID] = screen
      }
    }
    for processID in Set(windows.map(\.processID)) { prepareIcon(processID) }
    // Right after a landing: rapid navigation would otherwise start the next motion
    // first, and pictures aged until every arrival showed an old one under a veil.
    scheduleRefresh(after: afterLanding ? 0.05 : 0.5, afterLanding: afterLanding)
  }

  private var restingNeighbours: [CGDirectDisplayID: [WindowID]] = [:], sharpening: Task<Void, Never>?

  /// Once navigation rests: the cap rarely holds the neighbours of two workspaces on top of their windows, so each
  /// switch dropped those of the one it left to decompress those of the other. A motion sharpens what it brings in.
  private func sharpenNeighbours(_ ids: [WindowID], on display: CGDirectDisplayID) {
    restingNeighbours[display] = ids
    sharpening?.cancel()
    sharpening = Task {
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
      WindowCaptureStore.shared.restore(restingNeighbours.values.flatMap { $0 })
      restingNeighbours = [:]
    }
  }

  /// While someone uses the Mac, visible windows are recaptured on a gentle cadence so
  /// the next motion departs with a recent picture and a window opening can hold the screen
  /// (pictures under `ribbonProxyPictureFreshness`). An idle desktop parks the loop until
  /// the next input event; fresh pictures or a running motion capture nothing, and
  /// ScreenCaptureKit never refreshes a picture that is merely old.
  fileprivate func keepWarm() {
    guard warming == nil else { return }
    warming = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(2.5))
        guard let self else { return }
        guard RibbonProxyRenderer.shared.enabled else { warming = nil; return }
        guard CGEventSource.secondsSinceLastEventType(.combinedSessionState,
          eventType: CGEventType(rawValue: ~0)!) < ribbonProxyPictureFreshness
        else {
          warming = nil
          keepWarmParked.store(true, ordering: .releasing)
          return
        }
        guard RibbonProxyStore.shared.isAuthorized, windowCaptureService.canCaptureDirect,
          !RibbonProxyStore.shared.isMoving
        else { continue }
        // Checked here, in memory, against the last pass's WindowServer list: a pass only
        // starts when a capture is due. Not `distance`: a staircase offsets it from the screen.
        let now = CACurrentMediaTime()
        // Wallpaper and desktop icons change without any signal: recaptured when aged,
        // aged from the attempt so a failing capture never retries every tick.
        let staleScreens = RibbonProxyStore.shared.allScreens.filter {
          backgroundCapturedAt[$0.displayID].map { now - $0 > ribbonProxyBackgroundMaxAge } == true
        }
        for screen in staleScreens {
          pendingDisplays[screen.displayID] = screen
          agedBackgrounds.insert(screen.displayID)
          backgroundCapturedAt[screen.displayID] = now
        }
        let due = agedWindows(at: now).map(\.id)
        guard !due.isEmpty || !staleScreens.isEmpty else { continue }
        warmIDs = Set(due)
        scheduleRefresh(after: 0, afterLanding: false)
      }
    }
  }

  /// Nothing announces a script's command: after typing, it waits here for the picture its motion departs with, or the old one
  /// blinks out the text. Called on the connection's queue, never on the navigation actor. One at a time keeps commands in order.
  package nonisolated static func awaitPicturesForCommand() {
    commandPictures.sync {
      guard typingSpell.withLock({ $0.noteOther(at: CACurrentMediaTime()) }) else { return }
      let captures = DispatchGroup()
      captures.enter()
      DispatchQueue.main.async {
        MainActor.assumeIsolated { shared.captureTyped(command: captures) }
        captures.leave()
      }
      _ = captures.wait(timeout: .now() + 0.05)
    }
  }
  private nonisolated static let commandPictures = DispatchQueue(label: "com.qeude.defi.command-pictures", qos: .userInteractive)

  /// The Overview's cards take their own pictures, and its closing would wait for these.
  package var overviewIsOpen = false

  /// The typing ended, and a motion may follow at once: outside the passes, which wait out a motion.
  fileprivate func captureTyped(command: DispatchGroup? = nil) {
    guard !overviewIsOpen, RibbonProxyRenderer.shared.enabled, RibbonProxyStore.shared.isAuthorized,
      windowCaptureService.canCaptureDirect, !RibbonProxyStore.shared.isMoving else { return }
    let now = CACurrentMediaTime(), service = windowCaptureService
    // Only a command's motion follows at once: another capture could delay its first frame.
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let due = agedWindows(at: now).sorted { $0.processID == front && $1.processID != front }.filter { command == nil || $0.processID == front }
    let frames = Dictionary(RibbonProxyStore.shared.onScreen.map { ($0.id, $0.frame) }) { first, _ in first }
    windowCapturesUnderWay.withLock { started in for window in due { started[window.id] = now } }
    command?.enter()
    DispatchQueue.global(qos: .userInteractive).async {
      defer { command?.leave() }
      for window in due {
        guard let number = CGWindowID(exactly: window.id.rawValue),
          case .image(let captured) = service.captureNearMotion(number: number, id: window.id, processID: window.processID,
            fallbackFrame: frames[window.id] ?? window.frame, isMoving: { RibbonProxyStore.shared.isMoving }),
          let picture = windowPicture(captured) else { continue }
        WindowCaptureStore.shared.setPicture(picture, for: RibbonProxyRefresh(id: window.id, appID: window.appID,
          processID: window.processID, frame: captured.frame, distance: 0))
        NavigationActor.enqueue { RibbonProxyPresenter.picturesArrived() }
      }
    }
  }

  /// Windows in view whose picture is old. The app worked in keeps fresh pictures; static windows beside it age longer.
  private func agedWindows(at now: CFTimeInterval) -> [RibbonProxyRefresh] {
    let shown = Set(RibbonProxyStore.shared.onScreen.filter { ribbonProxyVisibleOnScreen($0.frame) }.map(\.id))
    let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier, spell = typingSpell.withLock { $0 }
    return queue.windows.filter { window in
      shown.contains(window.id) && WindowCaptureStore.shared.picture(window.id).map {
        now - $0.capturedAt > (window.processID == frontmost ? 2.5 : 6) && !spell.spares(pictureAt: $0.capturedAt)
      } == true
    }
  }

  /// The Overview opening counts as a landing: the cards it shows (distance 0) are
  /// refreshed like windows in view, the others like offscreen ribbon windows.
  /// Without a landing (idle warming) only missing, resized or expired pictures are taken.
  package func refreshForOverview(_ windows: [RibbonProxyRefresh], displays: [CGDirectDisplayID], landing: Bool) {
    RibbonProxyRenderer.shared.refreshEnvironment()
    guard RibbonProxyStore.shared.isAuthorized else { return }
    WindowCaptureStore.shared.markShown(windows.filter { $0.distance == 0 }.map(\.id))
    if landing, !windowCaptureService.canCaptureDirect {
      for window in windows where window.distance == 0 { fallbackFailures[window.id] = nil }
    }
    queue.requestOverview(windows, landing: landing, followsSizes: !RibbonProxyRenderer.shared.enabled)
    for screen in RibbonProxyStore.shared.allScreens where displays.contains(screen.displayID) {
      pendingDisplays[screen.displayID] = screen
    }
    scheduleRefresh(after: landing ? 0 : 0.5, afterLanding: landing)
  }

  /// Unmanaged windows shown still on the overlay; refreshed with each landing.
  package func noteStills(_ windows: [RibbonProxyRefresh]) {
    guard RibbonProxyRenderer.shared.enabled else { return }
    pendingStills = windows
    guard !windows.isEmpty else { return }
    scheduleRefresh(after: 0, afterLanding: true)
  }

  package func captureSoon(_ windows: [RibbonProxyRefresh]) {
    guard RibbonProxyStore.shared.isAuthorized else { return }
    urgent.formUnion(windows.map(\.id))
    queue.note(windows)
    for processID in Set(windows.map(\.processID)) { prepareIcon(processID) }
    scheduleRefresh(after: 0.03, afterLanding: false)
  }

  /// The few windows a running motion shows veiled or empty, captured as soon as their
  /// native window sits fully on screen below the overlay. One small capture each,
  /// off the main thread; the usual refresh stays paused while moving.
  package func requestBackground(_ screen: RibbonProxyScreen, force: Bool = false) {
    pendingDisplays[screen.displayID] = screen
    if force { forcedBackgrounds.insert(screen.displayID) }
    scheduleRefresh(after: 0, afterLanding: false)
  }

  private func prepareIcon(_ processID: Int32) {
    guard WindowCaptureStore.shared.icon(processID) == nil else { return }
    Task.detached(priority: .utility) { _ = applicationIcon(processID) }
  }

  // Throttled, not debounced: rapid navigation must not postpone captures
  // forever. A running batch is never cancelled; it reruns once.
  private func scheduleRefresh(after delay: TimeInterval, afterLanding: Bool) {
    keepWarm()
    refreshAfterLanding = refreshAfterLanding || afterLanding
    guard !refreshing else {
      refreshQueued = true
      refreshQueuedSoon = refreshQueuedSoon || delay < 0.1
      return
    }
    let due = CACurrentMediaTime() + delay
    // A sooner request (a landing waiting for a fresh picture) replaces a pass that
    // is still only waiting to start.
    if refresh != nil {
      guard due < refreshDue else { return }
      refresh?.cancel()
    }
    refreshDue = due
    refresh = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      if RibbonProxyStore.shared.isMoving {
        // Woken by the end of the motion: a retry every 50 ms kept waking the processor during it.
        await RibbonProxyStore.shared.untilStill()
        guard !Task.isCancelled else { return }
        do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
      }
      guard let self else { return }
      refreshing = true
      let afterLanding = refreshAfterLanding
      refreshAfterLanding = false
      await refreshPictures(afterLanding: afterLanding)
      // A pass skipped for a running motion captured nothing: no overlay commit.
      if !refreshBlockedByMotion { announceWindowCaptures() }
      refreshing = false
      refresh = nil
      if refreshQueued {
        let soon = refreshQueuedSoon, blocked = refreshBlockedByMotion
        refreshQueued = false; refreshQueuedSoon = false; refreshBlockedByMotion = false
        // A landing's fade still counts as moving: 50 ms later, not 0.5 s, or rapid
        // navigation postpones every refresh.
        scheduleRefresh(after: blocked ? 0.05 : soon ? 0 : 0.5, afterLanding: false)
      }
    }
  }

  /// A pass blocked by a running motion retries shortly, keeping its landing refresh.
  private func deferForMotion(afterLanding: Bool) {
    refreshQueued = true; refreshBlockedByMotion = true
    refreshAfterLanding = refreshAfterLanding || afterLanding
  }

  /// A motion started mid-pass: the captures left wait for it to end, and what the pass
  /// already took is still announced, since the motion may be waiting for it.
  private func requeueForMotion(afterLanding: Bool) {
    refreshQueued = true; refreshQueuedSoon = true
    refreshAfterLanding = refreshAfterLanding || afterLanding
  }

  private func refreshPictures(afterLanding: Bool) async {
    let store = WindowCaptureStore.shared, ribbon = RibbonProxyStore.shared
    guard !ribbon.isMoving else { return deferForMotion(afterLanding: afterLanding) }
    // One WindowServer list per pass gives native frames, stacking and liveness at once.
    let warm = warmIDs
    warmIDs = []
    let known = store.pictureIDs.union(queue.windows.map(\.id))
    let onScreen = ribbonProxyOnScreenWindows(), shown = Set(onScreen.map(\.id))
    // Hidden and minimized windows are alive but absent from the on-screen list.
    let alive = shown.union(ribbonProxyNativeFrames(known.subtracting(shown)).keys)
    ribbon.onScreen = onScreen
    store.retainPictures(alive)
    queue.retain(alive)
    urgent.formIntersection(alive)
    fallbackFailures = fallbackFailures.filter { alive.contains($0.key) }
    // A sheet opened since the last landing gets its picture before it first slides.
    let managed = Set(queue.windows.map(\.id)), processes = Set(queue.windows.map(\.processID))
    let unpictured = onScreen.filter { window in
      window.layer == 0 && processes.contains(window.processID) && !managed.contains(window.id)
        && ribbonProxyVisibleOnScreen(window.frame) && store.picture(window.id) == nil
        && !pendingStills.contains { $0.id == window.id }
    }
    if !unpictured.isEmpty {
      let owners = ribbonProxyAttachedOwners(unpictured.map(\.id), managed: managed, parents: SkyLight.parentIDs)
      pendingStills += unpictured.filter { owners[$0.id] != nil }.map { window in
        var sheet = RibbonProxyRefresh(id: window.id, appID: "", processID: window.processID,
          frame: window.frame, distance: 0)
        sheet.attached = true
        return sheet
      }
    }
    let now = CACurrentMediaTime()
    var requests = queue.due(at: now, afterLanding: afterLanding, warm: warm, picture: store.picture)
    // The wallpaper gates every presentation, so it is captured first, once per
    // display geometry. A display gone or reshaped since its request uses its current geometry.
    let screens = Dictionary(ribbon.allScreens.map { ($0.displayID, $0) }) { first, _ in first }
    pendingDisplays = pendingDisplays.compactMapValues { screens[$0.displayID] }
    var displays = pendingDisplays.values.filter { display in
      !fullscreenDisplays.contains(display.displayID)
        && (forcedBackgrounds.contains(display.displayID) || agedBackgrounds.contains(display.displayID)
          || store.background(display.displayID)?.width != Int(display.frame.width * display.scale))
    }
    let forced = forcedBackgrounds, aged = agedBackgrounds.subtracting(forcedBackgrounds)
    forcedBackgrounds.subtract(displays.map(\.displayID))
    agedBackgrounds.subtract(displays.map(\.displayID))
    // ScreenCaptureKit lights the recording indicator and pays a privacy check (tccd,
    // systemstatusd) per call: the WindowServer capture covers the wallpaper and every
    // window, parked ones included, and ScreenCaptureKit is only its fallback.
    if let capture = windowCaptureAreas {
      for shown in displays {
        let area = CGRect(x: shown.frame.x, y: shown.frame.y, width: shown.frame.width, height: shown.frame.height)
        var image: CGImage?
        if !ribbon.isMoving, let read = ribbonProxyDesktopRead(area) {
          image = await Task.detached(priority: .userInitiated) { capture([read])[0] }.value
        }
        if image == nil, ribbon.isMoving {
          // Kept for the next pass, never handed to ScreenCaptureKit.
          let left = Set(displays.map(\.displayID))
          forcedBackgrounds.formUnion(left.intersection(forced))
          agedBackgrounds.formUnion(left.intersection(aged))
          displays = []
          requeueForMotion(afterLanding: afterLanding)
          break
        }
        guard let image, image.width == Int(shown.frame.width * shown.scale) else { continue }
        // A black wallpaper stays black; a black capture of a lit one came from a full-screen Space.
        let unlit = ribbonProxyImageIsBlack(image)
          && store.background(shown.displayID).map(ribbonProxyImageIsBlack) == false
        if !unlit { store.setBackground(image, for: shown.displayID) }
        backgroundCapturedAt[shown.displayID] = CACurrentMediaTime()
        displays.removeAll { $0.displayID == shown.displayID }
      }
    }
    // An aged background still fits its display: never worth a ScreenCaptureKit capture.
    displays.removeAll { display in
      aged.contains(display.displayID)
        && store.background(display.displayID)?.width == Int(display.frame.width * display.scale)
    }
    // Native frames, not targets: a window still resizing is captured, and cropped,
    // at its real size.
    let native = Dictionary(onScreen.map { ($0.id, $0.frame) }) { first, _ in first }
    let owners = Dictionary(onScreen.map { ($0.id, $0.processID) }) { first, _ in first }
    let visible = requests.compactMap { request -> RibbonProxyRefresh? in
      // A reused window number must never show another app's picture.
      guard owners[request.id].map({ $0 == request.processID }) != false else { return nil }
      guard windowCaptureService.canCaptureDirect
        || native[request.id].map(ribbonProxyFullyOnScreen) == true else { return nil }
      return RibbonProxyRefresh(id: request.id, appID: request.appID, processID: request.processID,
        frame: native[request.id] ?? request.frame, distance: request.distance)
    }
    let visibleIDs = Set(visible.map(\.id))
    // ScreenCaptureKit fallback: only windows never captured, resized since (a display
    // change), or expired by an appearance change; a cropped picture made each landing wait.
    requests = requests.filter { request in
      if fallbackFailures[request.id] == request.frame { return false }
      if !windowCaptureService.canCaptureDirect, queue.overviewRefreshes.contains(request.id) { return true }
      return (!windowCaptureService.canCaptureDirect || !visibleIDs.contains(request.id)) && store.picture(request.id).map {
        $0.capturedAt == 0 || !ribbonProxyPictureMatches(captured: $0.size, native: native[request.id] ?? request.frame)
      } ?? true
    }
    // Short passes keep stills and visible windows from queueing behind slow
    // ScreenCaptureKit captures of parked windows; the rest follows next pass.
    let backlog = requests.count > maximumCaptureRequestsPerPass
    if backlog {
      requests = Array(requests.prefix(maximumCaptureRequestsPerPass))
      refreshQueued = true
    }
    guard !displays.isEmpty || !visible.isEmpty || !requests.isEmpty || !pendingStills.isEmpty
    else { return }
    // One call per window: a multi-window call returns a single composite whose
    // extent did not reliably match the requested frames, losing every picture.
    if windowCaptureService.canCapture {
      // A landing waits for these: capture them together, report each at once.
      let pressing = visible.filter { urgent.contains($0.id) }
      await withTaskGroup(of: (RibbonProxyRefresh, WindowPicture?).self) { group in
        for request in pressing {
          guard let id = CGWindowID(exactly: request.id.rawValue) else { continue }
          if queue.canCaptureDirect { queue.attempted(request.id) }
          group.addTask(priority: .userInitiated) {
            let result = windowCaptureService.capture(number: id, id: request.id,
              processID: request.processID, fallbackFrame: request.frame)
            guard case .image(let captured) = result else { return (request, nil) }
            return (request, windowPicture(captured))
          }
        }
        for await (request, picture) in group {
          urgent.remove(request.id)
          if let picture { store.setPicture(picture, for: request, enforcingBudget: false) }
          // Reported even when the app had not redrawn yet: the presenter asks again.
          announceWindowCaptures()
        }
      }
      let pressed = Set(pressing.map(\.id))
      for request in visible where !pressed.contains(request.id) {
        guard !ribbon.isMoving else { requeueForMotion(afterLanding: afterLanding); break }
        guard let id = CGWindowID(exactly: request.id.rawValue) else { continue }
        // Else ScreenCaptureKit, below, makes the attempt.
        if queue.canCaptureDirect { queue.attempted(request.id) }
        let started = CACurrentMediaTime()
        let outcome = await Task.detached(priority: .utility) { () -> (WindowPicture?, Bool) in
          let result = windowCaptureService.capture(number: id, id: request.id,
            processID: request.processID, fallbackFrame: request.frame)
          switch result {
          case .image(let captured):
            return (windowPicture(captured), false)
          case .preserved:
            return (nil, true)
          case .failed:
            return (nil, false)
          }
        }.value
        let (picture, preserved) = outcome
        ribbonProxyLogger.debug("capture-fast id=\(id) ok=\(picture != nil) preserved=\(preserved) expected=\(Int(request.frame.width))x\(Int(request.frame.height)) ms=\(Int((CACurrentMediaTime() - started) * 1_000))")
        if let picture {
          store.setPicture(picture, for: request, enforcingBudget: false)
        } else if !preserved {
          failureCount += 1
        }
      }
    }
    // Unmanaged windows may overlap managed ones, so each gets its own call.
    if let capture = windowCaptureService.direct {
      for still in pendingStills {
        if let picture = store.picture(still.id), !afterLanding || now - picture.capturedAt < 2,
          ribbonProxyPictureMatches(captured: picture.size, native: still.frame) { continue }
        // An attached window is only captured whole on screen: its own buffer is grey glass.
        if still.attached, !windowCaptureService.isFullyOnScreen(still.frame) { continue }
        guard !ribbon.isMoving else { requeueForMotion(afterLanding: afterLanding); break }
        guard let id = CGWindowID(exactly: still.id.rawValue) else { continue }
        let service = windowCaptureService
        let (picture, glass) = await Task.detached(priority: .utility) { () -> (WindowPicture?, Bool) in
          let direct = capture([id])
          guard still.attached else { return (windowPicture(direct, native: still.frame), false) }
          // Only an attached window takes the backdrop: it moves with what lies beneath it.
          guard let image = direct?.first, let composite = service.composite,
            let below = stableCompositeCapture(number: id, composite: composite,
              frame: { service.nativeFrame(still.id) }, accepts: service.isFullyOnScreen),
            let masked = ribbonProxyImageMasked(below.image, by: image)
          else { return (nil, false) }
          return (windowPicture(masked, native: below.frame), true)
        }.value
        ribbonProxyLogger.notice("capture-still id=\(still.id.rawValue) ok=\(picture != nil) attached=\(still.attached) glass=\(glass) expected=\(Int(still.frame.width))x\(Int(still.frame.height))")
        if let picture {
          store.setPicture(picture, for: still, enforcingBudget: false)
        } else {
          // Gone or no longer capturable: the next presentation reports it again if still visible.
          pendingStills.removeAll { $0.id == still.id }
        }
      }
    }
    store.enforceBudgetOnce()
    // ScreenCaptureKit (wallpaper, never-seen windows) can stall for seconds, e.g.
    // while macOS asks for permission: it runs apart, so visible windows above keep
    // refreshing every pass and a landing never waits behind it.
    if (!displays.isEmpty || !requests.isEmpty) && !slowCapturesRunning {
      slowCapturesRunning = true
      let slowRequests = requests, slowDisplays = displays
      Task { [weak self] in
        let attempted = await self?.slowCaptures(displays: slowDisplays, requests: slowRequests) ?? 0
        self?.slowCapturesRunning = false
        // A pass queued meanwhile skipped the backlog; failures are skipped next, so it ends.
        if backlog && attempted > 0 { self?.scheduleRefresh(after: 0, afterLanding: false) }
        announceWindowCaptures()
      }
    }
  }

  /// Returns the number of windows attempted, captured or failed.
  @discardableResult
  private func slowCaptures(displays: [RibbonProxyScreen], requests: [RibbonProxyRefresh]) async -> Int {
    let store = WindowCaptureStore.shared, ribbon = RibbonProxyStore.shared
    var content: SCShareableContent?
    if !displays.isEmpty || !requests.isEmpty {
      guard await overviewCaptureLimiter.acquire() else { return 0 }
      do {
        content = try await withOverviewCaptureTimeout {
          try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        }
        await overviewCaptureLimiter.release()
      } catch {
        await overviewCaptureLimiter.release(error: error as NSError)
      }
    }
    for display in displays {
      guard let content,
        let scDisplay = content.displays.first(where: { $0.displayID == display.displayID }) else { continue }
      let filter = SCContentFilter(display: scDisplay,
        including: content.windows.filter { $0.windowLayer < 0 })
      filter.includeMenuBar = false
      if let buffer = await capture(filter, width: display.frame.width * display.scale,
        height: display.frame.height * display.scale), let image = ribbonProxyTaggedImage(buffer) {
        store.setBackground(image, for: display.displayID)
      }
    }
    guard let content, !requests.isEmpty else { return 0 }
    var attempted = 0
    let windows = Dictionary(content.windows.map { ($0.windowID, $0) }) { first, _ in first }
    for request in requests where !Task.isCancelled && !ribbon.isMoving {
      // One attempt per opening, captured or not.
      queue.attempted(request.id)
      attempted += 1
      guard let id = CGWindowID(exactly: request.id.rawValue), let window = windows[id],
        window.owningApplication?.bundleIdentifier == request.appID
      else {
        fallbackFailures[request.id] = request.frame
        continue
      }
      let scale = CGFloat(ribbon.screen(containing: request.frame)?.scale ?? 2)
      // Backing resolution like the WindowServer captures: a 1× picture swapped for a 2×
      // one mid-dissolve was drawn at the wrong scale, the content visibly zooming.
      let buffer = await capture(SCContentFilter(desktopIndependentWindow: window),
        width: window.frame.width * scale, height: window.frame.height * scale)
      ribbonProxyLogger.notice("capture-sck id=\(request.id.rawValue) ok=\(buffer != nil)")
      if let buffer, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() {
        store.setPicture(WindowPicture(contents: ribbonProxyTaggedImage(buffer) ?? surface, buffer: buffer,
          size: window.frame.size, capturedAt: CACurrentMediaTime(), pixelScale: scale), for: request)
        fallbackFailures[request.id] = nil
      } else {
        failureCount += 1
        fallbackFailures[request.id] = request.frame
      }
    }
    return attempted
  }

  // IOSurface-backed BGRA: layers display it without a CPU copy or re-upload.
  private func capture(_ filter: SCContentFilter, width: CGFloat, height: CGFloat) async -> CVPixelBuffer? {
    let configuration = SCStreamConfiguration()
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.width = max(Int(width.rounded()), 2)
    configuration.height = max(Int(height.rounded()), 2)
    configuration.showsCursor = false
    configuration.capturesAudio = false
    configuration.ignoreShadowsSingleWindow = true
    guard await overviewCaptureLimiter.acquire() else { return nil }
    do {
      let sample = try await withOverviewCaptureTimeout {
        try await screenReads.read {
          SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: configuration,
            completionHandler: $0)
        }.value
      }
      await overviewCaptureLimiter.release()
      guard let buffer = CMSampleBufferGetImageBuffer(sample),
        CVPixelBufferGetIOSurface(buffer) != nil else { return nil }
      return buffer
    } catch {
      await overviewCaptureLimiter.release(error: error as NSError)
      return nil
    }
  }
}

extension WindowPicture: Equatable {
  package static func == (lhs: WindowPicture, rhs: WindowPicture) -> Bool {
    lhs.contents === rhs.contents && lhs.capturedAt == rhs.capturedAt
  }
}

extension Rect {
  var cgSize: CGSize { CGSize(width: width, height: height) }
  func ribbonIntersects(_ other: Rect) -> Bool {
    x + width > other.x && other.x + other.width > x
      && y + height > other.y && other.y + other.height > y
  }
}

/// An app's icon, 64 px, shared with the overlay's cards and loaded on first use.
package func applicationIcon(_ processID: Int32) -> CGImage? {
  if let icon = WindowCaptureStore.shared.icon(processID) { return icon }
  var rect = CGRect(x: 0, y: 0, width: 64, height: 64)
  guard let icon = NSRunningApplication(processIdentifier: processID)?.icon?
    .cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
  WindowCaptureStore.shared.setIcon(icon, for: processID)
  return icon
}
