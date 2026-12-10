import AppKit
import DefiCore
import DefiModel
import QuartzCore
import DefiMacOS

// Reuse the compact images already displayed when navigation discarded the
// opening surface scene; cards stand in for windows without one. No capture,
// encoding, or native mutation at closing.
@MainActor
final class OverviewPreviewClosingScene {
  let layer = CALayer()
  private let entries: [(CALayer, CGRect, CGRect)]
  /// Inactive dims the closing zoom fades in, to the opacity the desktop draws on arrival.
  private var arrivingDims: [(CALayer, Float)] = []
  /// The focused card's ring, posed like it, fading in toward the desktop's own.
  private var ring: (layer: CALayer, item: CALayer)?
  private let cornerRadius: CGFloat
  // An empty workspace zooms its wallpaper card to the full, square-cornered screen.
  private let endsSquare: Bool
  // Matches the overview's wallpaper dimming, then fades with the glass.
  private var dim: CALayer?
  var zoomsWallpaper: Bool { endsSquare }

  init?(projection: OverviewProjection, workspaceID: WorkspaceID, screen: NSScreen,
    previews: [WindowID: WindowPicture], wallpaper: NSImage? = nil, cornerRadius: Double = 12,
    targets: [FrameAssignment], windows: [WindowID: Window], dim: Float = 0, focusedWindowID: WindowID? = nil,
    floatingWindowIDs: Set<WindowID> = [], borderStyle: WindowBorderStyle? = nil) {
    guard let workspace = projection.workspaces.first(where: { $0.workspaceID == workspaceID })
    else { return nil }
    self.cornerRadius = max(cornerRadius, 0)
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    let origin = CGPoint(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY)
    let viewport = CGRect(origin: origin, size: screen.frame.size)
    let desired = Dictionary(uniqueKeysWithValues: targets.map { assignment in
      (assignment.windowID, CGRect(x: assignment.frame.x, y: assignment.frame.y,
        width: assignment.frame.width, height: assignment.frame.height))
    }).filter { $0.value.intersects(viewport) }
    endsSquare = workspace.windows.isEmpty
      && workspace.hiddenTiledWindowCountBefore + workspace.hiddenTiledWindowCountAfter == 0
    if endsSquare {
      let card = workspace.visibleFrame
      guard let image = wallpaper?.cgImage(forProposedRect: nil, context: nil, hints: nil),
        card.width > 0, card.height > 0 else { return nil }
      let source = CGRect(x: card.x, y: card.y, width: card.width, height: card.height)
      let item = CALayer()
      item.contents = image
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      defer { CATransaction.commit() }
      layer.frame = CGRect(origin: .zero, size: screen.frame.size)
      layer.isGeometryFlipped = true
      layer.masksToBounds = true
      Self.place(item, source: source, scale: screen.backingScaleFactor, cornerRadius: self.cornerRadius)
      let dim = CALayer()
      dim.frame = item.bounds
      dim.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
      item.addSublayer(dim)
      self.dim = dim
      layer.addSublayer(item)
      entries = [(item, source, layer.bounds)]
      return
    }
    guard !desired.isEmpty else { return nil }
    let infos = ribbonProxyWindowDescriptions(desired.keys.compactMap { CGWindowID(exactly: $0.rawValue) })
    var observed: [WindowID: CGRect] = [:]
    for info in infos {
      guard let number = info[kCGWindowNumber as String] as? NSNumber,
        let owner = info[kCGWindowOwnerPID as String] as? NSNumber,
        let bounds = info[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
      let id = WindowID(rawValue: number.uint64Value)
      if windows[id]?.processID == owner.int32Value { observed[id] = rect }
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    layer.frame = CGRect(origin: .zero, size: screen.frame.size)
    layer.isGeometryFlipped = true
    layer.masksToBounds = true
    var entries: [(CALayer, CGRect, CGRect)] = []
    for card in workspace.windows where desired[card.windowID] != nil {
      guard let target = desired[card.windowID], let actual = observed[card.windowID],
        abs(actual.minX - target.minX) <= 2, abs(actual.minY - target.minY) <= 2,
        abs(actual.width - target.width) <= 2, abs(actual.height - target.height) <= 2,
        card.frame.width > 0, card.frame.height > 0 else { return nil }
      let source = CGRect(x: card.frame.x, y: card.frame.y,
        width: card.frame.width, height: card.frame.height)
      // Windows without a captured image zoom back as cards from verified native frames.
      let item = overviewCardLayer(
        image: previews[card.windowID]?.contents,
        size: source.size)
      Self.place(item, source: source, scale: screen.backingScaleFactor, cornerRadius: self.cornerRadius)
      if dim > 0, card.windowID != focusedWindowID, !floatingWindowIDs.contains(card.windowID) {
        let shade = overviewDimLayer(size: source.size)
        shade.opacity = 0
        item.addSublayer(shade)
        arrivingDims.append((shade, dim))
      }
      layer.addSublayer(item)
      if card.windowID == focusedWindowID, let borderStyle,
        let ringLayer = overviewFocusRingLayer(size: source.size, style: borderStyle, cornerRadius: self.cornerRadius) {
        ringLayer.position = source.origin
        ringLayer.opacity = 0
        layer.addSublayer(ringLayer)
        ring = (ringLayer, item)
      }
      entries.append((item, source, target.offsetBy(dx: -origin.x, dy: -origin.y)))
    }
    guard entries.count == desired.count else { return nil }
    self.entries = entries
  }

  private static func place(_ item: CALayer, source: CGRect, scale: CGFloat, cornerRadius: CGFloat) {
    item.anchorPoint = .zero
    item.bounds = CGRect(origin: .zero, size: source.size)
    item.position = source.origin
    item.contentsGravity = .resizeAspectFill
    item.contentsScale = scale
    item.cornerRadius = cornerRadius
    item.cornerCurve = .continuous
    item.masksToBounds = true
  }

  /// `fromRest` false: the fingers let the zoom go mid-motion, and it eases out from their speed.
  func animate(duration: TimeInterval, lead: CFTimeInterval = 0, fromRest: Bool = true) {
    let timing = CAMediaTimingFunction(name: fromRest ? .easeInEaseOut : .easeOut)
    func add(_ animation: CAAnimation, to layer: CALayer) {
      if lead > 0 {
        animation.beginTime = layer.convertTime(CACurrentMediaTime() + lead, from: nil)
        animation.fillMode = .backwards
      }
      layer.add(animation, forKey: "overview-preview-close")
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (item, source, target) in entries {
      item.position = target.origin
      item.transform = CATransform3DMakeScale(target.width / source.width, target.height / source.height, 1)
      let radius = CABasicAnimation(keyPath: "cornerRadius")
      radius.fromValue = cornerRadius
      item.cornerRadius = endsSquare ? 0 : cornerRadius * source.width / target.width
      radius.toValue = item.cornerRadius
      let position = CABasicAnimation(keyPath: "position")
      position.fromValue = NSValue(point: source.origin)
      position.toValue = NSValue(point: target.origin)
      let transform = CABasicAnimation(keyPath: "transform")
      transform.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
      transform.toValue = NSValue(caTransform3D: item.transform)
      let animation = CAAnimationGroup()
      animation.animations = [position, transform, radius]
      animation.duration = duration
      animation.timingFunction = timing
      animation.preferredFrameRateRange = overviewAnimationFrameRate
      add(animation, to: item)
      if let ring, ring.item === item {
        ring.layer.position = target.origin
        ring.layer.transform = item.transform
        ring.layer.opacity = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        let rides = CAAnimationGroup()
        rides.animations = [position, transform, fade]
        rides.duration = duration
        rides.timingFunction = timing
        rides.preferredFrameRateRange = overviewAnimationFrameRate
        add(rides, to: ring.layer)
      }
    }
    if let dim {
      dim.opacity = 0
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 1
      fade.duration = duration
      fade.timingFunction = timing
      fade.preferredFrameRateRange = overviewAnimationFrameRate
      add(fade, to: dim)
    }
    for (shade, opacity) in arrivingDims {
      shade.opacity = opacity
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 0
      fade.duration = duration
      fade.timingFunction = timing
      fade.preferredFrameRateRange = overviewAnimationFrameRate
      add(fade, to: shade)
    }
    CATransaction.commit()
  }
}
