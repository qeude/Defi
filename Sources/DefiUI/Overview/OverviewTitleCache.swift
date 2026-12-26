import AppKit
import DefiModel
import DefiMacOS

// Rasterize small, unchanged labels once; moving a card must not invoke the
// typesetter or resolve application icon representations on every refresh.
func overviewLabelBitmap(size: CGSize, scale: CGFloat, draw: () -> Void) -> NSImage? {
  guard size.width.isFinite, size.height.isFinite, scale.isFinite,
    size.width > 0, size.height > 0, scale > 0 else { return nil }
  let width = Int(ceil(size.width * scale))
  let height = Int(ceil(size.height * scale))
  guard width <= 16_384, height <= 256,
    let context = CGContext(data: nil, width: width, height: height,
      bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
  context.translateBy(x: 0, y: CGFloat(height))
  context.scaleBy(x: scale, y: -scale)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
  draw()
  NSGraphicsContext.restoreGraphicsState()
  guard let image = context.makeImage() else { return nil }
  return NSImage(cgImage: image, size: size)
}

@MainActor
final class OverviewTitleCache {
  struct Label {
    let image: NSImage
    let intrinsicSize: CGSize
    /// The width the image holds, at the requested font size.
    let drawnWidth: CGFloat

    func scaled(_ factor: CGFloat) -> Label {
      Label(image: image, intrinsicSize: CGSize(width: intrinsicSize.width * factor,
        height: intrinsicSize.height * factor), drawnWidth: drawnWidth * factor)
    }
  }
  // Every size is drawn once at this one and scaled by Core Animation, so a pinch redraws nothing.
  static let canonicalFontSize: CGFloat = 13
  private struct Entry {
    let text: String
    let maximumWidth: CGFloat
    let scale: CGFloat
    let label: Label
    let bytes: Int
  }
  private var entries: [WindowID: Entry] = [:]
  private let maximumBytes: Int
  private(set) var byteCount = 0
  private(set) var rasterizationCount = 0

  init(maximumBytes: Int = 4 * 1024 * 1024) { self.maximumBytes = maximumBytes }

  func prune(windowIDs: Set<WindowID>) {
    for id in Array(entries.keys) where !windowIDs.contains(id) {
      byteCount -= entries.removeValue(forKey: id)?.bytes ?? 0
    }
  }

  /// Drops titles out of view until the rest fit. Those in view stay past the limit: their layers
  /// hold the same images, so dropping them would free nothing and draw them again on every frame.
  func trim(keeping visible: Set<WindowID> = []) {
    while byteCount > maximumBytes, let id = entries.keys.first(where: { !visible.contains($0) }) {
      byteCount -= entries.removeValue(forKey: id)?.bytes ?? 0
    }
  }

  func label(for id: WindowID, text: String, fontSize: CGFloat,
    maximumWidth: CGFloat, scale: CGFloat) -> Label? {
    let factor = fontSize / Self.canonicalFontSize
    if let entry = entries[id], entry.text == text, entry.maximumWidth == maximumWidth,
      entry.scale == scale { return entry.label.scaled(factor) }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: Self.canonicalFontSize, weight: .medium),
      .foregroundColor: NSColor.white.withAlphaComponent(0.9),
    ]
    let title = text as NSString
    let intrinsic = title.size(withAttributes: attributes)
    let size = CGSize(width: min(intrinsic.width, maximumWidth), height: intrinsic.height)
    guard let image = overviewLabelBitmap(size: size, scale: scale, draw: {
      title.draw(in: CGRect(origin: .zero, size: size), withAttributes: attributes)
    }) else { return nil }
    rasterizationCount += 1
    let label = Label(image: image, intrinsicSize: intrinsic, drawnWidth: size.width)
    let bytes = Int(ceil(size.width * scale)) * Int(ceil(size.height * scale)) * 4
    byteCount -= entries.removeValue(forKey: id)?.bytes ?? 0
    entries[id] = Entry(text: text, maximumWidth: maximumWidth, scale: scale, label: label, bytes: bytes)
    byteCount += bytes
    return label.scaled(factor)
  }
}

func overviewRasterizedIcon(_ image: NSImage) -> NSImage {
  let size = CGSize(width: 24, height: 24)
  return overviewLabelBitmap(size: size, scale: 2) {
    image.draw(in: CGRect(origin: .zero, size: size), from: .zero,
      operation: .sourceOver, fraction: 1, respectFlipped: true,
      hints: [.interpolation: NSImageInterpolation.high])
  } ?? image
}

@MainActor let overviewPlaceholderIcon = overviewRasterizedIcon(
  NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage(size: NSSize(width: 24, height: 24))
)
