import AppKit
import CoreGraphics
import CoreImage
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

// Shared so each derivation does not pay for a new Core Image context.
let overviewPreviewRenderingContext = CIContext(options: [.cacheIntermediates: false])

/// A small blurred copy of some `rows` of a shared window picture (shares of its height, from
/// the top), ready to lay over a card's title band. It fades into the sharp picture and darkens
/// under the title on its own, so the card needs no mask (an offscreen pass) and no scrim layer.
func overviewBlurredPreview(
  _ image: CGImage,
  rows: ClosedRange<CGFloat> = 0...1,
  context: CIContext = overviewPreviewRenderingContext
) -> CGImage? {
  guard let blurred = overviewBlurredRows(image, rows: rows, context: context),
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
  rows: ClosedRange<CGFloat>,
  context: CIContext = overviewPreviewRenderingContext
) -> CGImage? {
  let scale = min(256 / CGFloat(max(image.width, image.height, 1)), 1)
  let extent = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale).integral
  guard extent.width > 1, extent.height > 1 else { return nil }
  // Core Image's origin is at the bottom: the picture's top is the extent's top.
  let start = (extent.height * min(max(rows.lowerBound, 0), 1)).rounded(.down)
  let height = min(max((extent.height * rows.upperBound).rounded(.up) - start, 1), extent.height - start)
  let top = CGRect(x: extent.minX, y: extent.maxY - start - height, width: extent.width, height: height)
  let sigma = max(extent.height * 0.04, 3)
  // What the blur of these rows reads: shrinking the whole picture cost more than the rest of the band.
  let read = top.insetBy(dx: 0, dy: -(3 * sigma).rounded(.up)).intersection(extent)
  // Core Image keeps a surface as large as each image it reads: it only gets the small one. Shrunk in the picture's
  // own space, as another would convert every pixel first, several times the cost.
  let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
  guard let shrinking = CGContext(data: nil, width: Int(read.width), height: Int(read.height), bitsPerComponent: 8,
    bytesPerRow: 0, space: own ?? CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
  shrinking.interpolationQuality = .medium
  shrinking.draw(image, in: extent.offsetBy(dx: 0, dy: -read.minY))
  guard let small = shrinking.makeImage().map(CIImage.init(cgImage:)) else { return nil }
  let blurred = small.transformed(by: CGAffineTransform(translationX: 0, y: read.minY)).clampedToExtent()
    .applyingGaussianBlur(sigma: sigma).cropped(to: top)
  return context.createCGImage(blurred, from: top)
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
