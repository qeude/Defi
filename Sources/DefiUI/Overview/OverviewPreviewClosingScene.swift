import AppKit
import DefiCore
import DefiModel
import QuartzCore
import DefiMacOS

// Reuse the compact images already displayed when navigation discarded the
// opening surface scene; plain cards stand in for windows without one. No capture,
// encoding, or native mutation at closing.
@MainActor
final class OverviewPreviewClosingScene {
  let layer = CALayer()
  private let entries: [(id: WindowID?, item: CALayer, card: CGRect, target: CGRect)]
  /// Where cards leave from when not from their place in the open Overview, and how open it was.
  private var starts: [WindowID: CGRect] = [:], openness: Float = 1
  /// Inactive dims the closing zoom fades in, to the opacity the desktop draws on arrival.
  private var arrivingDims: [(CALayer, Float)] = []
  /// The focused card's ring, posed like it, fading in toward the desktop's own.
  private var ring: (layer: CALayer, item: CALayer)?
  private let cornerRadius: CGFloat
  private var plainCards: OverviewPlainCards?
  private let bareIDs: Set<WindowID>
  private let showsPictures: Bool
  // An empty workspace zooms its wallpaper card to the full, square-cornered screen.
  private let endsSquare: Bool
  // Matches the overview's wallpaper dimming, then fades with the glass.
  private var dim: CALayer?
  var zoomsWallpaper: Bool { endsSquare }
  /// Where the windows land, in the panel's top-left coordinates.
  var landingFrames: [CGRect] { entries.map(\.target) }

  /// `movingWindowIDs`: windows still on their way to their target, which only their size vouches for.
  /// `returnsParkedWindows`: every window takes its place and size behind the zoom.
  init?(projection: OverviewProjection, workspaceID: WorkspaceID, screen: NSScreen,
    previews: [WindowID: WindowPicture], wallpaper: NSImage? = nil, cornerRadius: Double = 12,
    targets: [FrameAssignment], movingWindowIDs: Set<WindowID> = [], returnsParkedWindows: Bool = false,
    windows: [WindowID: Window], dim: Float = 0, focusedWindowID: WindowID? = nil,
    floatingWindowIDs: Set<WindowID> = [], borderStyle: WindowBorderStyle? = nil,
    showsPictures: Bool = true) {
    guard let workspace = projection.workspaces.first(where: { $0.workspaceID == workspaceID })
    else { return nil }
    self.cornerRadius = max(cornerRadius, 0)
    self.showsPictures = showsPictures
    bareIDs = Set(workspace.windows.map(\.windowID).filter { previews[$0] == nil })
    let origin = overviewScreenOrigin(screen)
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
      dim.frame = layer.bounds
      dim.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
      item.addSublayer(dim)
      self.dim = dim
      layer.addSublayer(item)
      entries = [(nil, item, source, layer.bounds)]
      return
    }
    guard !desired.isEmpty else { return nil }
    let observed = observedOverviewWindowFrames(for: desired.keys, expectedOwner: { windows[$0]?.processID }).frames
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    layer.frame = CGRect(origin: .zero, size: screen.frame.size)
    layer.isGeometryFlipped = true
    layer.masksToBounds = true
    var entries: [(id: WindowID?, item: CALayer, card: CGRect, target: CGRect)] = []
    for card in workspace.windows where desired[card.windowID] != nil {
      guard let target = desired[card.windowID], let actual = observed[card.windowID],
        returnsParkedWindows || movingWindowIDs.contains(card.windowID)
          || (abs(actual.minX - target.minX) <= 2 && abs(actual.minY - target.minY) <= 2),
        returnsParkedWindows || (abs(actual.width - target.width) <= 2 && abs(actual.height - target.height) <= 2),
        card.frame.width > 0, card.frame.height > 0 else { return nil }
      let source = CGRect(x: card.frame.x, y: card.frame.y,
        width: card.frame.width, height: card.frame.height)
      let item = CALayer()
      if let picture = previews[card.windowID] {
        item.contents = picture.contents
        item.backgroundColor = overviewPictureBacking
      }
      Self.place(item, source: source, scale: screen.backingScaleFactor, cornerRadius: self.cornerRadius)
      if dim > 0, !bareIDs.contains(card.windowID), card.windowID != focusedWindowID, !floatingWindowIDs.contains(card.windowID) {
        let shade = overviewDimLayer(size: source.size)
        shade.opacity = 0
        item.addSublayer(shade)
        arrivingDims.append((shade, dim))
      }
      layer.addSublayer(item)
      if card.windowID == focusedWindowID, let borderStyle,
        // At the window's size, so it lands as wide as the desktop's, not enlarged with the card.
        let ringLayer = overviewFocusRingLayer(size: target.size, isFloating: floatingWindowIDs.contains(card.windowID),
          style: borderStyle, cornerRadius: self.cornerRadius) {
        ringLayer.position = source.origin
        ringLayer.transform = CATransform3DMakeScale(source.width / target.width, source.height / target.height, 1)
        ringLayer.opacity = 0
        layer.addSublayer(ringLayer)
        ring = (ringLayer, item)
      }
      entries.append((card.windowID, item, source, target.offsetBy(dx: -origin.x, dy: -origin.y)))
    }
    guard entries.count == desired.count else { return nil }
    self.entries = entries
  }

  /// Lays each window's card, as `card` draws it, over the pictures the open Overview does not show.
  func cover(with card: (WindowID) -> CALayer?) {
    let plainCards = OverviewPlainCards()
    for (id, item, _, _) in entries {
      guard let id, !showsPictures || bareIDs.contains(id), let card = card(id) else { continue }
      plainCards.add(card, over: item, isBare: bareIDs.contains(id))
    }
    self.plainCards = plainCards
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

  /// Takes over from an opening zoom that shows its cards at `frames`, `openness` of the way in.
  func start(from frames: [WindowID: CGRect], openness: Double) {
    starts = frames
    self.openness = Float(min(max(openness, 0), 1))
  }

  /// `fromRest` false: the fingers let the zoom go mid-motion, and it eases out from their speed.
  func animate(duration: TimeInterval, lead: CFTimeInterval = 0, fromRest: Bool = true) {
    let timing = CAMediaTimingFunction(name: fromRest ? .easeInEaseOut : .easeOut)
    func add(_ animation: CAAnimation, to layer: CALayer) {
      addOverviewAnimation(animation, to: layer, key: "overview-preview-close",
        duration: duration, timing: timing, lead: lead)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    plainCards?.setProgress(Double(openness))
    plainCards?.animate(opening: false, duration: duration, timing: timing, lead: lead)
    for (id, item, source, target) in entries {
      let start = id.flatMap { starts[$0] } ?? source
      item.position = target.origin
      let resize: CAAnimation
      if endsSquare {
        // The card crops the wallpaper: growing its bounds uncovers the rest, where a scale would stretch the crop.
        item.bounds.size = target.size
        resize = overviewBasicAnimation("bounds",
          from: NSValue(rect: CGRect(origin: .zero, size: source.size)), to: NSValue(rect: item.bounds))
      } else {
        item.transform = CATransform3DMakeScale(target.width / source.width, target.height / source.height, 1)
        resize = overviewBasicAnimation("transform",
          from: NSValue(caTransform3D: CATransform3DMakeScale(start.width / source.width, start.height / source.height, 1)),
          to: NSValue(caTransform3D: item.transform))
      }
      item.cornerRadius = endsSquare ? 0 : cornerRadius * source.width / target.width
      let radius = overviewBasicAnimation("cornerRadius", from: cornerRadius * source.width / start.width, to: item.cornerRadius)
      let position = overviewBasicAnimation("position", from: NSValue(point: start.origin), to: NSValue(point: target.origin))
      add(overviewAnimationGroup([position, resize, radius]), to: item)
      if let ring, ring.item === item {
        let grow = overviewBasicAnimation("transform",
          from: NSValue(caTransform3D: CATransform3DMakeScale(start.width / target.width, start.height / target.height, 1)),
          to: NSValue(caTransform3D: CATransform3DIdentity))
        ring.layer.position = target.origin
        ring.layer.transform = CATransform3DIdentity
        ring.layer.opacity = 1
        add(overviewAnimationGroup([position, grow, overviewBasicAnimation("opacity", from: 1 - openness)]), to: ring.layer)
      }
    }
    if let dim {
      dim.opacity = 0
      add(overviewBasicAnimation("opacity", from: 1), to: dim)
    }
    for (shade, opacity) in arrivingDims {
      shade.opacity = opacity
      add(overviewBasicAnimation("opacity", from: opacity * (1 - openness)), to: shade)
    }
    CATransaction.commit()
  }
}
