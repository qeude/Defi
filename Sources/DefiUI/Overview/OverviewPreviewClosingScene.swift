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
  private var entries: [(id: WindowID?, item: CALayer, card: CGRect, target: CGRect)]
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
  /// Where the fingers hold the zoom, nil once it runs on its own.
  private var held: Double?
  /// Where the windows land, in the panel's top-left coordinates.
  var landingFrames: [CGRect] { entries.map(\.target) }
  var windowIDs: Set<WindowID> { Set(entries.compactMap(\.id)) }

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
  func cover(at progress: Double = 1, with card: (WindowID) -> CALayer?) {
    let plainCards = OverviewPlainCards()
    for (id, item, _, _) in entries {
      guard let id, !showsPictures || bareIDs.contains(id), let card = card(id) else { continue }
      plainCards.add(card, over: item, isBare: bareIDs.contains(id))
    }
    plainCards.setProgress(progress)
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

  /// Takes over from a zoom that shows its cards at `frames`, `progress` of the way into the Overview.
  func start(from frames: [WindowID?: CGRect], progress: Double) {
    pose(at: progress) { id, card, _ in frames[id] ?? card }
  }

  /// Puts the zoom `progress` of the way from the desktop to the Overview, where the fingers hold it.
  func setProgress(_ progress: Double) {
    held = progress
    plainCards?.setProgress(progress)
    pose(at: progress) { _, card, target in
      let lerp = { (from: CGFloat, to: CGFloat) in from + (to - from) * progress }
      return CGRect(x: lerp(target.minX, card.minX), y: lerp(target.minY, card.minY),
        width: lerp(target.width, card.width), height: lerp(target.height, card.height))
    }
  }

  /// The open Overview's cards can still settle from a scroll while the fingers hold the zoom.
  func follow(_ projection: OverviewProjection) {
    let cards = overviewCardFrames(projection)
    for index in entries.indices {
      guard let id = entries[index].id, let card = cards[id] else { continue }
      entries[index].card = CGRect(x: card.x, y: card.y, width: card.width, height: card.height)
    }
    if let held { setProgress(held) }
  }

  /// Where the zoom shows each card now, in the panel's top-left coordinates.
  var shownFrames: [WindowID?: CGRect] {
    Dictionary(uniqueKeysWithValues: entries.map { ($0.id, overviewShownFrame($0.item)) })
  }

  private func pose(at progress: Double, _ frame: (WindowID?, CGRect, CGRect) -> CGRect) {
    let openness = min(max(progress, 0), 1)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for layer in motions.map(\.layer) { layer.removeAnimation(forKey: Self.animationKey) }
    for (id, item, card, target) in entries {
      let frame = frame(id, card, target)
      item.position = frame.origin
      if endsSquare {
        // The card crops the wallpaper: growing its bounds uncovers the rest, where a scale would stretch the crop.
        item.bounds.size = frame.size
        item.cornerRadius = cornerRadius * openness
      } else {
        item.transform = CATransform3DMakeScale(frame.width / item.bounds.width, frame.height / item.bounds.height, 1)
        item.cornerRadius = cornerRadius * item.bounds.width / frame.width
      }
      if let ring, ring.item === item {
        ring.layer.position = frame.origin
        ring.layer.transform = CATransform3DMakeScale(frame.width / target.width, frame.height / target.height, 1)
        ring.layer.opacity = Float(1 - openness)
      }
    }
    dim?.opacity = Float(openness)
    for (shade, opacity) in arrivingDims { shade.opacity = opacity * Float(1 - openness) }
    CATransaction.commit()
  }

  private static let animationKey = "overview-preview-close"
  /// What moves with the zoom, and how.
  private var motions: [(layer: CALayer, keys: [String])] {
    entries.map { ($0.item, ["position", endsSquare ? "bounds" : "transform", "cornerRadius"]) }
      + (ring.map { [($0.layer, ["position", "transform", "opacity"])] } ?? [])
      + ([dim].compactMap { $0 } + arrivingDims.map(\.0)).map { ($0, ["opacity"]) }
  }

  func animate(opening: Bool = false, lead: CFTimeInterval = 0, spring: OverviewSpring = .zoom) {
    held = nil
    let starts = motions.map { layer, keys in
      // At rest the presentation can still be the one from before the last pose.
      let shown = layer.animation(forKey: Self.animationKey).flatMap { _ in layer.presentation() } ?? layer
      return (layer, keys.map { ($0, shown.value(forKey: $0)) })
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    plainCards?.animate(opening: opening, lead: lead, spring: spring)
    pose(at: opening ? 1 : 0) { _, card, target in opening ? card : target }
    for (layer, values) in starts {
      let animations = values.map { key, start in
        overviewBasicAnimation(key, from: start, to: layer.value(forKey: key), spring: spring)
      }
      addOverviewAnimation(overviewAnimationGroup(animations), to: layer, key: Self.animationKey,
        duration: spring.duration, lead: lead, backwards: true)
    }
    CATransaction.commit()
  }
}
