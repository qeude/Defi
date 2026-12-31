import AppKit

/// Blurs what its own window draws under it: fully at the top, less and less down to nothing at the bottom.
/// Public materials blur by one amount everywhere and tint what they cover.
public final class ProgressiveBlurView: NSView {
  /// Whether this macOS still has the private layer and filter the blur needs.
  public static let isAvailable = makeBackdrop(radius: 1, ramp: { $0 }) != nil

  private let backdrop: CALayer?

  /// `ramp` gives the share of `radius` at each height, from 0 at the bottom to 1 at the top.
  public init(radius: Double, ramp: (Double) -> Double) {
    backdrop = Self.makeBackdrop(radius: radius, ramp: ramp)
    super.init(frame: .zero)
    wantsLayer = true
    // AppKit clears the filters of a view's own layer.
    if let backdrop { layer?.addSublayer(backdrop) }
  }

  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  public override func hitTest(_ point: NSPoint) -> NSView? { nil }

  public override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    backdrop?.frame = bounds
    CATransaction.commit()
  }

  private static func makeBackdrop(radius: Double, ramp: (Double) -> Double) -> CALayer? {
    let make = NSSelectorFromString("filterWithType:")
    guard let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type,
      let filterClass = NSClassFromString("CAFilter") as? NSObject.Type, filterClass.responds(to: make),
      let filter = filterClass.perform(make, with: "variableBlur")?.takeUnretainedValue() as? NSObject,
      let mask = maskImage(ramp)
    else { return nil }
    filter.setValue(radius, forKey: "inputRadius")
    filter.setValue(mask, forKey: "inputMaskImage")
    filter.setValue(true, forKey: "inputNormalizeEdges")
    let layer = backdropClass.init()
    layer.setValue(1.0, forKey: "scale")
    layer.filters = [filter]
    return layer
  }

  private static func maskImage(_ ramp: (Double) -> Double) -> CGImage? {
    let height = 256
    guard let context = CGContext(data: nil, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    for row in 0..<height {
      context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: ramp(Double(row) / Double(height - 1))))
      context.fill(CGRect(x: 0, y: row, width: 1, height: 1))
    }
    return context.makeImage()
  }
}
