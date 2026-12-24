import AppKit
import DefiCore
import DefiModel
import QuartzCore
import DefiMacOS

// A short-lived layer scene: Core Animation moves existing textures rather than
// repainting the overview or sending frame writes to applications on every refresh.
@MainActor
final class OverviewSurfaceScene {
  let layer = CALayer()
  let presentedFrameCount = 1
  private(set) var openingContentDescription = "none"
  private var entries: [(WindowID, CALayer, CGRect, CGRect)]
  private var fallbackIDs: Set<WindowID> = []
  /// Windows without a picture to zoom.
  private var bareIDs: Set<WindowID> = []
  /// False when the open Overview shows no picture: its cards take over at rest, and the scene waits for the way back.
  let showsPictures: Bool
  private var plainCards: OverviewPlainCards?
  /// Windows shown by their own full-resolution picture, not a stand-in card.
  var surfaceWindowIDs: Set<WindowID> { Set(entries.map(\.0)).subtracting(fallbackIDs) }
  private(set) var nativeFrames: [WindowID: CGRect]
  let projection: OverviewProjection
  private let nativeOwners: [WindowID: Int32]
  private let cornerRadius: CGFloat
  /// The inactive dim over each card, so the zoom starts and ends as the desktop shows it.
  private var dims: [WindowID: CALayer] = [:]
  /// A tabbed card's page control, shown only at rest: zoomed with the window it would swell.
  private var tabMarks: [CALayer] = []
  private let dim: Float
  /// Floating windows, which the desktop never dims.
  private let floatingWindowIDs: Set<WindowID>
  /// The window left undimmed; a close takes the Overview's selection.
  var focusedWindowID: WindowID?
  private let borderStyle: WindowBorderStyle?
  /// The focused window's ring, fading with the zoom: the desktop draws it at either end.
  private var ring: (id: WindowID, layer: CALayer)?
  /// A scroll moved the cards during the zoom: the pictures no longer sit where they were laid out.
  private(set) var isCarried = false

  init?(
    projection: OverviewProjection, workspaceID: WorkspaceID, screen: NSScreen,
    pictures: [WindowID: WindowPicture], windows: [WindowID: Window], cornerRadius: Double = 12,
    dim: Float = 0, focusedWindowID: WindowID? = nil, floatingWindowIDs: Set<WindowID> = [],
    borderStyle: WindowBorderStyle? = nil, showsPictures: Bool = true
  ) {
    guard let workspace = projection.workspaces.first(where: { $0.workspaceID == workspaceID }),
      !workspace.windows.isEmpty
    else { return nil }
    let workspaceIDs = Set(workspace.windows.map(\.windowID))
    // Only this workspace's descriptions, not every window of the session; the on-screen list,
    // front to back, gives their stacking.
    let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [NSDictionary] ?? []
    var stacking: [WindowID: Int] = [:]
    for (index, info) in onScreen.enumerated() {
      if let number = info[kCGWindowNumber as String] as? NSNumber { stacking[WindowID(rawValue: number.uint64Value)] = index }
    }
    let observed = observedOverviewWindowFrames(
      for: workspaceIDs, expectedOwner: { windows[$0]?.processID }, offset: overviewScreenOrigin(screen)
    )
    let frames = observed.frames
    let order = Dictionary(uniqueKeysWithValues: frames.keys.map { ($0, stacking[$0] ?? stacking.count) })
    nativeFrames = frames
    nativeOwners = observed.owners
    self.projection = projection
    self.cornerRadius = max(cornerRadius, 0)
    self.dim = dim
    self.focusedWindowID = focusedWindowID
    self.floatingWindowIDs = floatingWindowIDs
    self.borderStyle = borderStyle
    self.showsPictures = showsPictures
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    layer.frame = CGRect(origin: .zero, size: screen.frame.size)
    layer.isGeometryFlipped = true
    layer.masksToBounds = true
    var entries: [(WindowID, CALayer, CGRect, CGRect)] = []
    var cachedCount = 0
    let placed = workspace.windows.compactMap { card -> (id: WindowID, native: CGRect, target: CGRect)? in
      guard let native = frames[card.windowID], native.width > 0, native.height > 0 else { return nil }
      return (card.windowID, native, CGRect(x: card.frame.x, y: card.frame.y,
        width: card.frame.width, height: card.frame.height))
    }
    let bounds = layer.bounds
    let anchor = placed.filter { !overviewWindowIsParked($0.native, in: bounds) }
      .max { $0.native.width * $0.native.height < $1.native.width * $1.native.height }
      .map { (native: $0.native, target: $0.target) }
    // Public CGWindow order is front to back; parked windows pass under visible ones.
    for (windowID, native, target) in placed.sorted(by: { lhs, rhs in
      let lhsParked = overviewWindowIsParked(lhs.native, in: bounds)
      if lhsParked != overviewWindowIsParked(rhs.native, in: bounds) { return lhsParked }
      return order[lhs.id, default: 0] > order[rhs.id, default: 0]
    }) {
      guard let source = overviewZoomSource(native: native, target: target,
        screen: bounds, anchor: anchor) else { continue }
      let item: CALayer
      let picture = pictures[windowID]
      if let picture, !picture.isReduced, ribbonProxyPictureMatches(captured: picture.size,
        native: Rect(x: native.minX, y: native.minY, width: native.width, height: native.height)) {
        // The shared full-resolution picture; Core Animation scales it, no copy.
        item = CALayer()
        item.contents = picture.contents
      } else {
        item = CALayer()
        if let picture {
          item.contents = picture.contents
          item.backgroundColor = overviewPictureBacking
          cachedCount += 1
        } else {
          bareIDs.insert(windowID)
        }
        fallbackIDs.insert(windowID)
      }
      item.removeFromSuperlayer(); item.removeAllAnimations()
      item.contentsGravity = .resize
      item.contentsScale = screen.backingScaleFactor
      item.transform = CATransform3DIdentity
      item.anchorPoint = .zero
      item.bounds = CGRect(origin: .zero, size: source.size)
      item.position = source.origin
      item.cornerRadius = self.cornerRadius
      item.cornerCurve = .continuous
      item.masksToBounds = true
      if dim > 0, !bareIDs.contains(windowID) {
        let shade = overviewDimLayer(size: source.size)
        shade.opacity = windowID == focusedWindowID || floatingWindowIDs.contains(windowID) ? 0 : dim
        item.addSublayer(shade)
        dims[windowID] = shade
      }
      if showsPictures, !bareIDs.contains(windowID),
        let card = workspace.windows.first(where: { $0.windowID == windowID }), card.tabs.count > 1 {
        // Drawn at the card's size: at rest the item's zoom cancels this scale.
        let holder = CALayer()
        holder.anchorPoint = .zero
        holder.position = .zero
        holder.bounds = CGRect(origin: .zero, size: target.size)
        holder.transform = CATransform3DMakeScale(source.width / target.width, source.height / target.height, 1)
        holder.opacity = 0
        let marks = CALayer()
        holder.addSublayer(marks)
        renderOverviewTabs(card, icons: card.tabs.map { windows[$0]?.processID.flatMap(applicationIcon) },
          colors: TabIndicatorColors(appearance: NSApp.effectiveAppearance), in: marks, size: target.size)
        item.addSublayer(holder)
        tabMarks.append(holder)
      }
      layer.addSublayer(item)
      entries.append((windowID, item, source, target))
    }
    guard !entries.isEmpty else { return nil }
    self.entries = entries
    openingContentDescription = "surfaces:\(entries.count - fallbackIDs.count),cached:\(cachedCount),cards:\(fallbackIDs.count - cachedCount)"
    nativeFrames = frames.filter { id, _ in entries.contains { $0.0 == id } }
    syncRing(opacity: 1)
  }

  /// Lays each window's card, as `card` draws it, over the pictures the open Overview does not show,
  /// `progress` of the way into the Overview.
  func cover(at progress: Double, with card: (WindowID) -> CALayer?) {
    let plainCards = OverviewPlainCards()
    for (id, item, _, _) in entries where !showsPictures || bareIDs.contains(id) {
      item.sublayers?.first { $0.name == "card" }?.removeFromSuperlayer()
      if let card = card(id) { plainCards.add(card, over: item, isBare: bareIDs.contains(id)) }
    }
    plainCards.setProgress(progress)
    self.plainCards = plainCards
  }

  private func lit(_ windowID: WindowID) -> Bool {
    windowID == focusedWindowID || floatingWindowIDs.contains(windowID)
  }

  /// Rings the focused window's card, posed like it, at `opacity` when the ring is new.
  private func syncRing(opacity: Float) {
    guard ring?.id != focusedWindowID else { return }
    ring?.layer.removeFromSuperlayer()
    ring = nil
    guard let borderStyle, let id = focusedWindowID, let (_, item, source, _) = entries.first(where: { $0.0 == id }),
      let ringLayer = overviewFocusRingLayer(size: source.size, isFloating: floatingWindowIDs.contains(id),
        style: borderStyle, cornerRadius: cornerRadius)
    else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    ringLayer.position = item.position
    ringLayer.transform = item.transform
    ringLayer.opacity = opacity
    layer.insertSublayer(ringLayer, above: item)
    CATransaction.commit()
    ring = (id, ringLayer)
  }

  // Compact/placeholder layers only bridge the opening. The regular card owns
  // progressive image delivery afterward; never keep a stale fallback on top.
  /// Dims the windows the filter leaves out, as their cards beneath would be.
  func setFilterDimmed(_ ids: Set<WindowID>, animated: Bool) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (id, item, _, _) in entries {
      fadeOpacity(item, to: ids.contains(id) ? overviewFilterDimmedOpacity : 1,
        duration: animated ? overviewTransitionDuration : 0)
    }
    CATransaction.commit()
  }

  private func fadeOpacity(_ item: CALayer, to opacity: Float, duration: TimeInterval) {
    guard item.opacity != opacity else { return }
    if duration > 0 {
      addOverviewAnimation(
        overviewBasicAnimation("opacity", from: (item.presentation() ?? item).opacity),
        to: item, key: "filter", duration: duration, timing: overviewEaseOut
      )
    }
    item.opacity = opacity
  }

  func finishOpening() -> Set<WindowID> {
    guard showsPictures else { return Set(nativeFrames.keys) }
    let released = fallbackIDs
    for (id, item, _, _) in entries where released.contains(id) { item.removeFromSuperlayer() }
    if let ring, released.contains(ring.id) { ring.layer.removeFromSuperlayer(); self.ring = nil }
    entries.removeAll { released.contains($0.0) }
    nativeFrames = nativeFrames.filter { !released.contains($0.key) }
    fallbackIDs = []
    return released
  }

  /// Puts the zoom `progress` of the way from the desktop to the Overview, where the fingers
  /// hold it: set outright, so the cards follow them without trailing and nothing is allocated per event.
  func setProgress(_ progress: Double) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    plainCards?.setProgress(progress)
    for marks in tabMarks { marks.removeAnimation(forKey: "overview-tabs"); marks.opacity = 0 }
    for (id, item, source, target) in entries {
      let lerp = { (from: CGFloat, to: CGFloat) in from + (to - from) * progress }
      let frame = CGRect(x: lerp(source.minX, target.minX), y: lerp(source.minY, target.minY),
        width: lerp(source.width, target.width), height: lerp(source.height, target.height))
      item.removeAnimation(forKey: "overview-surface")
      item.position = frame.origin
      item.transform = CATransform3DMakeScale(frame.width / source.width, frame.height / source.height, 1)
      item.cornerRadius = cornerRadius * source.width / frame.width
      item.contentsRect = overviewAspectFillContentsRect(for: source.size, in: frame.size)
      if let ring, ring.id == id {
        ring.layer.removeAllAnimations()
        ring.layer.position = item.position
        ring.layer.transform = item.transform
        ring.layer.opacity = Float(1 - progress)
      }
    }
    for (id, shade) in dims {
      shade.removeAnimation(forKey: "overview-dim")
      shade.opacity = lit(id) ? 0 : dim * Float(min(max(1 - progress, 0), 1))
    }
    CATransaction.commit()
  }

  /// Whether the zoom under way can slide with these cards: they moved, and kept their size.
  func canCarry(to projection: OverviewProjection) -> Bool {
    let cards = overviewCardFrames(projection)
    return entries.allSatisfy { id, _, _, target in
      cards[id].map { abs($0.width - target.width) < 0.5 && abs($0.height - target.height) < 0.5 } ?? true
    }
  }

  /// Slides each picture by as much as the card it opens onto moved since the zoom was laid out.
  func carry(to projection: OverviewProjection) {
    let cards = overviewCardFrames(projection)
    let moves = entries.map { id, _, _, target in
      cards[id].map { NSPoint(x: $0.x - target.minX, y: $0.y - target.minY) }
    }
    // A column that left the view slides on with the strip.
    let strip = zip(entries, moves).first { $1 != nil && !floatingWindowIDs.contains($0.0) }?.1
    for ((id, item, _, _), move) in zip(entries, moves) {
      guard let move = move ?? strip else { continue }
      isCarried = true
      for layer in [item, ring?.id == id ? ring?.layer : nil].compactMap({ $0 }) {
        // Added to the zoom's own motion, which keeps its clock.
        let slide = overviewBasicAnimation("position", from: NSValue(point: move), to: NSValue(point: move))
        slide.isAdditive = true
        slide.duration = 1_000
        layer.add(slide, forKey: "overview-carry")
      }
    }
  }

  /// Where the zoom shows each picture now, in the panel's top-left coordinates.
  var shownFrames: [WindowID: CGRect] {
    Dictionary(uniqueKeysWithValues: entries.map { id, item, _, _ in
      let shown = item.presentation() ?? item
      return (id, CGRect(x: shown.position.x, y: shown.position.y,
        width: shown.bounds.width * shown.transform.m11, height: shown.bounds.height * shown.transform.m22))
    })
  }

  /// Keeps each picture on the card it dissolves into, which already moves.
  func follow(_ projection: OverviewProjection) {
    let cards = overviewCardFrames(projection)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (id, item, source, _) in entries {
      item.removeAnimation(forKey: "overview-carry")
      item.isHidden = cards[id] == nil
      if let card = cards[id] {
        item.position = CGPoint(x: card.x, y: card.y)
        item.transform = CATransform3DMakeScale(card.width / source.width, card.height / source.height, 1)
      }
      if let ring, ring.id == id {
        ring.layer.removeAnimation(forKey: "overview-carry")
        ring.layer.isHidden = item.isHidden
        ring.layer.position = item.position
        ring.layer.transform = item.transform
      }
    }
    CATransaction.commit()
  }

  /// Sets each card's dim to `share` of the desktop's: 1 at the desktop pose, 0 in the Overview.
  private func fadeDims(toward share: Double, duration: TimeInterval, timing: CAMediaTimingFunction?,
    lead: CFTimeInterval = 0, spring: OverviewSpring? = nil) {
    for (windowID, shade) in dims {
      let fade = overviewBasicAnimation("opacity", from: (shade.presentation() ?? shade).opacity, spring: spring)
      shade.opacity = lit(windowID) ? 0 : dim * Float(min(max(share, 0), 1))
      addOverviewAnimation(fade, to: shade, key: "overview-dim", duration: duration,
        timing: timing, lead: lead, backwards: true)
    }
  }

  /// `lead` starts a zoom from rest that much later: its first frames reach the compositor
  /// before its clock runs, as the ribbon's do. A zoom the fingers let go of (`fromRest` false)
  /// eases out only: easing in from a standstill braked the motion the fingers had under way.
  /// A `spring` replaces the curve: it carries the fingers' speed into the rest of the zoom.
  func animate(opening: Bool, duration: TimeInterval, lead: CFTimeInterval = 0, fromRest: Bool = true,
    spring: OverviewSpring? = nil) {
    let timing = spring == nil ? CAMediaTimingFunction(name: fromRest ? .easeInEaseOut : .easeOut) : nil
    if !opening { syncRing(opacity: 0) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (id, item, source, target) in entries {
      // A closing zoom lands on the real window, which the filter never dims.
      if !opening { fadeOpacity(item, to: 1, duration: duration) }
      let end = opening ? target : source
      // A scene not committed yet has no presentation: it leaves from the pose it was given.
      let start = item.presentation() ?? item
      let (startPosition, startTransform) = (start.position, start.transform)
      let (startRadius, startCrop) = (start.cornerRadius, start.contentsRect)
      // Transform a fixed-size image; this retains one texture through the zoom.
      item.bounds = CGRect(origin: .zero, size: source.size)
      item.position = end.origin
      item.transform = CATransform3DMakeScale(end.width / source.width, end.height / source.height, 1)
      item.cornerRadius = cornerRadius * source.width / end.width
      item.contentsRect = overviewAspectFillContentsRect(for: source.size, in: end.size)
      let radius = overviewBasicAnimation("cornerRadius", from: startRadius, to: item.cornerRadius, spring: spring)
      // A card shaped unlike its window, such as a full-screen one, crops like the card instead of stretching.
      let crop = overviewBasicAnimation("contentsRect",
        from: NSValue(rect: startCrop), to: NSValue(rect: item.contentsRect), spring: spring)
      let position = overviewBasicAnimation("position",
        from: NSValue(point: startPosition), to: NSValue(point: end.origin), spring: spring)
      let transform = overviewBasicAnimation("transform",
        from: NSValue(caTransform3D: startTransform), to: NSValue(caTransform3D: item.transform), spring: spring)
      // A frame composited before the commit lands draws the start, not the end.
      addOverviewAnimation(overviewAnimationGroup([position, transform, radius, crop]),
        to: item, key: "overview-surface", duration: duration, timing: timing, lead: lead, backwards: true)
      if let ring, ring.id == id {
        // The ring rides its card and fades toward the desktop's own, which takes over at the end.
        let fade = overviewBasicAnimation("opacity",
          from: (ring.layer.presentation() ?? ring.layer).opacity, spring: spring)
        ring.layer.opacity = opening ? 0 : 1
        ring.layer.position = item.position
        ring.layer.transform = item.transform
        addOverviewAnimation(overviewAnimationGroup([position, transform, fade]),
          to: ring.layer, key: "overview-surface", duration: duration, timing: timing, lead: lead, backwards: true)
      }
    }
    plainCards?.animate(opening: opening, duration: duration, timing: timing, lead: lead, spring: spring)
    fadeDims(toward: opening ? 0 : 1, duration: duration, timing: timing, lead: lead, spring: spring)
    for marks in tabMarks {
      marks.removeAnimation(forKey: "overview-tabs")
      marks.opacity = opening ? 1 : 0
      guard opening else { continue }
      addOverviewAnimation(overviewBasicAnimation("opacity", from: 0),
        to: marks, key: "overview-tabs", duration: 0.15, lead: lead + duration, backwards: true)
    }
    CATransaction.commit()
  }

  func matchesNativeFrames(screen: NSScreen) -> Bool {
    // The zoomed windows only: the whole list of every Space's windows came back for a few.
    let observed = observedOverviewWindowFrames(
      for: nativeFrames.keys, expectedOwner: { nativeOwners[$0] }, offset: overviewScreenOrigin(screen)
    )
    return !observed.mismatchedOwner && observed.frames == nativeFrames
  }
}

private func overviewCardFrames(_ projection: OverviewProjection) -> [WindowID: Rect] {
  Dictionary(projection.workspaces.flatMap(\.windows).map { ($0.windowID, $0.frame) }) { first, _ in first }
}

@MainActor
func overviewScreenOrigin(_ screen: NSScreen) -> CGPoint {
  let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
  return CGPoint(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY)
}

/// Behind a stand-in picture, whose window may be translucent.
let overviewPictureBacking = CGColor(gray: 0.12, alpha: 1)

/// Where the zooms read the windows; tests describe their own.
@MainActor var overviewWindowDescriptions: ([CGWindowID]) -> [NSDictionary] = ribbonProxyWindowDescriptions

@MainActor
func observedOverviewWindowFrames(
  for ids: some Sequence<WindowID>,
  expectedOwner: (WindowID) -> Int32?,
  offset: CGPoint = .zero
) -> (frames: [WindowID: CGRect], owners: [WindowID: Int32], mismatchedOwner: Bool) {
  let infos = overviewWindowDescriptions(ids.compactMap { CGWindowID(exactly: $0.rawValue) })
  var frames: [WindowID: CGRect] = [:]
  var owners: [WindowID: Int32] = [:]
  var mismatchedOwner = false
  for info in infos {
    guard let number = info[kCGWindowNumber as String] as? NSNumber,
      let bounds = info[kCGWindowBounds as String] as? NSDictionary,
      let rect = CGRect(dictionaryRepresentation: bounds),
      let owner = info[kCGWindowOwnerPID as String] as? NSNumber
    else { continue }
    let id = WindowID(rawValue: number.uint64Value)
    guard expectedOwner(id) == owner.int32Value else {
      if expectedOwner(id) != nil { mismatchedOwner = true }
      continue
    }
    owners[id] = owner.int32Value
    frames[id] = rect.offsetBy(dx: -offset.x, dy: -offset.y)
  }
  return (frames, owners, mismatchedOwner)
}

func overviewBasicAnimation(
  _ keyPath: String,
  from: Any? = nil,
  to: Any? = nil,
  spring: OverviewSpring? = nil
) -> CABasicAnimation {
  let animation = spring?.animation(keyPath) ?? CABasicAnimation(keyPath: keyPath)
  animation.fromValue = from
  animation.toValue = to
  return animation
}

func overviewAnimationGroup(_ animations: [CAAnimation]) -> CAAnimationGroup {
  let group = CAAnimationGroup()
  group.animations = animations
  return group
}

func addOverviewAnimation(
  _ animation: CAAnimation,
  to layer: CALayer,
  key: String,
  duration: TimeInterval,
  timing: CAMediaTimingFunction? = nil,
  lead: CFTimeInterval = 0,
  backwards: Bool = false
) {
  animation.duration = duration
  animation.timingFunction = timing
  animation.preferredFrameRateRange = overviewAnimationFrameRate
  if backwards || lead > 0 {
    animation.beginTime = layer.convertTime(CACurrentMediaTime() + lead, from: nil)
    animation.fillMode = .backwards
  }
  layer.add(animation, forKey: key)
}

/// A parked window shows at most a sliver of itself on its display.
func overviewWindowIsParked(_ native: CGRect, in screen: CGRect) -> Bool {
  let visible = native.intersection(screen)
  return visible.isNull || visible.width * visible.height < native.width * native.height * 0.01
}

/// Where a window starts the opening zoom. A parked window starts from its place in the
/// strip, mapped back through the anchor's zoom, never from its parking sliver.
func overviewZoomSource(native: CGRect, target: CGRect, screen: CGRect,
  anchor: (native: CGRect, target: CGRect)?) -> CGRect? {
  guard overviewWindowIsParked(native, in: screen) else { return native }
  guard let anchor, anchor.target.width > 0 else { return nil }
  let scale = anchor.native.width / anchor.target.width
  return CGRect(x: anchor.native.minX + (target.minX - anchor.target.minX) * scale,
    y: anchor.native.minY + (target.minY - anchor.target.minY) * scale,
    width: native.width, height: native.height)
}

/// Black over a zoom card, scaled with it, standing in for the native inactive dim.
func overviewDimLayer(size: CGSize) -> CALayer {
  let shade = CALayer()
  shade.name = "dim"
  shade.anchorPoint = .zero
  shade.frame = CGRect(origin: .zero, size: size)
  shade.backgroundColor = CGColor(gray: 0, alpha: 1)
  return shade
}

/// The desktop's focus ring around a zoom card of `size`, scaled with it; nil without a ring.
/// It sits beside the card, which clips, so an outside ring is not cut off.
func overviewFocusRingLayer(
  size: CGSize, isFloating: Bool = false, style: WindowBorderStyle, cornerRadius: CGFloat
) -> CALayer? {
  guard let appearance = overviewWindowBorderAppearance(
    isSelected: true, isFloating: isFloating, style: style, scale: 1
  ) else { return nil }
  let holder = CALayer()
  holder.name = "ring"
  holder.anchorPoint = .zero
  holder.bounds = CGRect(origin: .zero, size: size)
  let ring = CALayer()
  let outset = style.placement == .outside ? appearance.width : 0
  ring.frame = CGRect(x: -outset, y: -outset, width: size.width + 2 * outset, height: size.height + 2 * outset)
  ring.cornerRadius = cornerRadius + outset
  ring.cornerCurve = .continuous
  ring.borderWidth = appearance.width
  let color = appearance.color
  ring.borderColor = CGColor(srgbRed: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255,
    blue: CGFloat(color & 255) / 255, alpha: CGFloat(windowBorderAlpha(of: color)) / 255)
  holder.addSublayer(ring)
  return holder
}
