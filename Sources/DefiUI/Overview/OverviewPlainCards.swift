import AppKit
import QuartzCore

/// The Overview's cards without a picture, over the windows of a zoom: each window turns into its
/// card on the way in, and back into itself on the way out.
@MainActor
final class OverviewPlainCards {
  private var covers: [(layer: CALayer, isBare: Bool)] = []

  /// Lays `card` over `item`, whose size at rest is the card's. `isBare`: no picture lies under it.
  func add(_ card: CALayer, over item: CALayer, isBare: Bool) {
    let cover = CALayer()
    cover.name = "card"
    cover.anchorPoint = .zero
    cover.bounds = CGRect(origin: .zero, size: card.bounds.size)
    cover.transform = CATransform3DMakeScale(
      item.bounds.width / card.bounds.width, item.bounds.height / card.bounds.height, 1)
    cover.addSublayer(card)
    item.addSublayer(cover)
    covers.append((cover, isBare))
  }

  /// `progress` of the way from the desktop to the Overview, where the fingers hold the zoom.
  func setProgress(_ progress: Double) {
    for (cover, isBare) in covers {
      cover.removeAnimation(forKey: "overview-card")
      cover.opacity = isBare ? 1 : Float(min(max(progress, 0), 1))
    }
  }

  func animate(opening: Bool, duration: TimeInterval, timing: CAMediaTimingFunction?,
    lead: CFTimeInterval = 0, spring: OverviewSpring? = nil) {
    for (cover, isBare) in covers {
      let fade = overviewBasicAnimation("opacity", from: (cover.presentation() ?? cover).opacity, spring: spring)
      cover.opacity = opening || isBare ? 1 : 0
      addOverviewAnimation(fade, to: cover, key: "overview-card", duration: duration,
        timing: timing, lead: lead, backwards: true)
    }
  }
}

/// A still copy of what `layer` shows, at the origin.
@MainActor
func overviewLayerCopy(_ layer: CALayer) -> CALayer {
  let copy = CALayer()
  copy.bounds = layer.bounds
  copy.anchorPoint = .zero
  copy.contents = layer.contents
  copy.contentsRect = layer.contentsRect
  copy.contentsGravity = layer.contentsGravity
  copy.contentsScale = layer.contentsScale
  copy.backgroundColor = layer.backgroundColor
  copy.cornerRadius = layer.cornerRadius
  copy.cornerCurve = layer.cornerCurve
  copy.borderWidth = layer.borderWidth
  copy.borderColor = layer.borderColor
  copy.masksToBounds = layer.masksToBounds
  copy.shadowColor = layer.shadowColor
  copy.shadowOpacity = layer.shadowOpacity
  copy.shadowRadius = layer.shadowRadius
  copy.shadowOffset = layer.shadowOffset
  copy.shadowPath = layer.shadowPath
  copy.sublayers = layer.sublayers?.filter { !$0.isHidden }.map { sublayer in
    let child = overviewLayerCopy(sublayer)
    child.position = sublayer.frame.origin
    child.opacity = sublayer.opacity
    return child
  }
  return copy
}
