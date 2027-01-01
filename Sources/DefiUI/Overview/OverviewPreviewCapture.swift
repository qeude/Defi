import Accelerate
import AppKit
import CoreGraphics
import DefiModel
import Foundation
import ScreenCaptureKit
import os
import DefiMacOS

func overviewPreviewBlurFadeHeight(
  titleBandHeight: CGFloat,
  imageScale: CGFloat,
  imageHeight: CGFloat
) -> CGFloat {
  min(max((titleBandHeight + 20) * imageScale, 1), imageHeight)
}

/// A small blurred copy of some `rows` of a shared window picture (shares of its height, from
/// the top), ready to lay over a card's title band. It fades into the sharp picture and darkens
/// under the title on its own, so the card needs no mask (an offscreen pass) and no scrim layer.
func overviewBlurredPreview(
  _ image: CGImage,
  rows: ClosedRange<CGFloat> = 0...1
) -> CGImage? {
  guard let blurred = overviewBlurredRows(image, rows: rows),
    let space = CGColorSpace(name: CGColorSpace.sRGB),
    let drawing = CGContext(data: nil, width: blurred.width, height: blurred.height, bitsPerComponent: 8,
      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { return nil }
  let bounds = CGRect(x: 0, y: 0, width: blurred.width, height: blurred.height)
  func gradient(_ stops: [(alpha: CGFloat, at: CGFloat)]) -> CGGradient? {
    CGGradient(colorsSpace: space, colors: stops.map { CGColor(srgbRed: 0, green: 0, blue: 0, alpha: $0.alpha) } as CFArray,
      locations: stops.map(\.at))
  }
  // From the band's top edge (location 0) to its end.
  let topEdge = CGPoint(x: 0, y: bounds.maxY), bottomEdge = CGPoint(x: 0, y: 0)
  drawing.draw(blurred, in: bounds)
  // Opaque at the top edge, clear at the band's end: the blur fades into the picture.
  drawing.setBlendMode(.destinationIn)
  if let fade = gradient([(1, 0), (1, 0.35), (0.5, 0.7), (0, 1)]) {
    drawing.drawLinearGradient(fade, start: topEdge, end: bottomEdge, options: [])
  }
  // The title's scrim, darkest at the top.
  drawing.setBlendMode(.normal)
  let scrim = [0, 0.25, 0.5, 0.75, 0.9, 0.97, 1].map { (overviewTitleScrimAlpha(progress: $0, opacity: 1), $0) }
  if let scrim = gradient(scrim) {
    drawing.drawLinearGradient(scrim, start: topEdge, end: bottomEdge, options: [])
  }
  return drawing.makeImage()
}

func overviewBlurredRows(
  _ image: CGImage,
  rows: ClosedRange<CGFloat>
) -> CGImage? {
  let scale = min(256 / CGFloat(max(image.width, image.height, 1)), 1)
  let extent = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale).integral
  guard extent.width > 1, extent.height > 1 else { return nil }
  // The origin is at the bottom: the picture's top is the extent's top.
  let start = (extent.height * min(max(rows.lowerBound, 0), 1)).rounded(.down)
  let height = min(max((extent.height * rows.upperBound).rounded(.up) - start, 1), extent.height - start)
  let top = CGRect(x: extent.minX, y: extent.maxY - start - height, width: extent.width, height: height)
  let sigma = max(extent.height * 0.04, 3)
  // What the blur of these rows reads: shrinking the whole picture cost more than the rest of the band.
  let read = top.insetBy(dx: 0, dy: -(3 * sigma).rounded(.up)).intersection(extent)
  // Shrunk in the picture's own space, as another would convert every pixel first, several times the cost.
  let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
  guard let shrinking = CGContext(data: nil, width: Int(read.width), height: Int(read.height), bitsPerComponent: 8,
    bytesPerRow: 0, space: own ?? CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
  shrinking.interpolationQuality = .medium
  shrinking.draw(image, in: extent.offsetBy(dx: 0, dy: -read.minY))
  return shrinking.makeImage().flatMap { blurredInLinearLight($0, sigma: Float(sigma)) }?
    .cropping(to: CGRect(x: 0, y: read.maxY - top.maxY, width: top.width, height: top.height))
}

/// A Gaussian blur that extends the edges. Not through Core Image: it keeps a surface for each picture it reads, and gives
/// none back, not even from `clearCaches()` (macOS 27.3).
private func blurredInLinearLight(_ image: CGImage, sigma: Float) -> CGImage? {
  guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 32, bytesPerRow: 0,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  var pixels = vImage_Buffer(data: context.data, height: vImagePixelCount(image.height),
    width: vImagePixelCount(image.width), rowBytes: context.bytesPerRow)
  var columns = vImage_Buffer()
  guard vImageBuffer_Init(&columns, pixels.height, pixels.width, 128, vImage_Flags(kvImageNoFlags)) == kvImageNoError
  else { return nil }
  defer { free(columns.data) }
  let radius = Int((sigma * 3).rounded(.up))
  let weights = (-radius...radius).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
  let total = weights.reduce(0, +), kernel = weights.map { $0 / total }
  let size = UInt32(kernel.count), extend = vImage_Flags(kvImageEdgeExtend)
  guard vImageConvolve_ARGBFFFF(&pixels, &columns, nil, 0, 0, kernel, size, 1, nil, extend) == kvImageNoError,
    vImageConvolve_ARGBFFFF(&columns, &pixels, nil, 0, 0, kernel, 1, size, nil, extend) == kvImageNoError
  else { return nil }
  return context.makeImage()
}

let overviewPreviewFadeDuration: TimeInterval = 0.45

func overviewPreviewOpacity(
  startedAt: TimeInterval?,
  now: TimeInterval,
  reduceMotion: Bool,
  duration: TimeInterval = overviewPreviewFadeDuration
) -> Double {
  guard !reduceMotion, let startedAt, duration > 0 else { return 1 }
  let progress = min(max((now - startedAt) / duration, 0), 1)
  return progress * progress * (3 - 2 * progress)
}

public enum OverviewPreviewPermissionState: String, Sendable {
  case disabled
  case notDetermined = "not-determined"
  case granted
  case denied
}
