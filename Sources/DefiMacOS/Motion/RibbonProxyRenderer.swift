import AppKit
import CoreMedia
import CoreVideo
import DefiConfig
import DefiCore
import DefiModel
import OSLog
import QuartzCore
import ScreenCaptureKit
import VideoToolbox

let ribbonProxyLogger = Logger(subsystem: "com.qeude.defi", category: "ribbon-proxy")

/// Main-thread side: owns the overlay window and keeps pictures warm.
@MainActor
final class RibbonProxyRenderer {
  package static let shared = RibbonProxyRenderer()

  /// Low Power Mode trades smoothness for battery: animations then ask for 60 Hz at most.
  private var powerObserver: NSObjectProtocol?

  var enabled = false {
    didSet {
      guard !enabled else {
        refreshEnvironment()
        if powerObserver == nil {
          powerObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main
          ) { _ in MainActor.assumeIsolated { RibbonProxyRenderer.shared.refreshEnvironment() } }
        }
        // At rest, pictures refresh only on events (a landing, a layout, a resize) or user activity.
        return
      }
      if oldValue { WindowCaptureStore.shared.clear() }
      for panel in panels.values { panel.orderOut(nil) }
      panels = [:]
    }
  }
  /// One overlay per display, as each display moves on its own.
  private var panels: [CGDirectDisplayID: NSPanel] = [:]
  private var presentedDisplays: Set<CGDirectDisplayID> = []

  /// The overlay never blocks the pointer: Defi's hit test skips it.
  var surfaceWindowIDs: Set<CGWindowID> {
    Set(panels.values.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
  }

  /// Publishes screen geometry and permission for the navigation presenter.
  func refreshEnvironment() {
    let authorized = ScreenCaptureAccess.shared.isGranted()
    RibbonProxyStore.shared.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    RibbonProxyStore.shared.update(screens: NSScreen.screens.compactMap { screen in
      guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
        as? NSNumber)?.uint32Value else { return nil }
      return RibbonProxyScreen(displayID: id, frame: cgRect(screen.frame),
        visibleFrame: cgRect(screen.visibleFrame), scale: screen.backingScaleFactor,
        refreshRate: Double(max(screen.maximumFramesPerSecond, 1)), cornerRadius: screenCornerRadius(screen))
    }, authorized: authorized)
    guard enabled else { return }
    let screens = RibbonProxyStore.shared.allScreens
    let live = Set(screens.map(\.displayID))
    for (display, panel) in panels where !live.contains(display) {
      panel.orderOut(nil); panels[display] = nil
    }
    if presentedDisplays != live {
      presentedDisplays = live
      NavigationActor.enqueue { RibbonProxyPresenter.retain(live) }
    }
    // Warm each new or reshaped display's overlay and wallpaper now: its first motion
    // must not fall back for want of either.
    for screen in screens where panels[screen.displayID]?.frame != appKitFrame(screen.overlayArea) {
      if let prepared = prepareSurface(area: screen.overlayArea, display: screen.displayID) {
        NavigationActor.enqueue { RibbonProxyPresenter.on(screen.displayID).adopt(prepared) }
      }
      WindowCaptureCache.shared.requestBackground(screen)
    }
  }

  private func appKitFrame(_ area: Rect) -> CGRect {
    // AppKit's origin is the bottom left of the primary display.
    CGRect(x: area.x, y: (NSScreen.screens.first?.frame.height ?? 0) - area.y - area.height,
      width: area.width, height: area.height)
  }

  /// Creates once, or reframes, the always-ordered transparent overlay. Its
  /// layers are then driven off the main thread with explicit transactions.
  func prepareSurface(area: Rect, display: CGDirectDisplayID) -> RibbonProxyLayers? {
    guard enabled else { return nil }
    let appKitFrame = appKitFrame(area)
    let created = panels[display] == nil
    let panel = panels[display] ?? Self.overlayPanel(frame: appKitFrame)
    panels[display] = panel
    let reframed = panel.frame != appKitFrame
    if reframed { panel.setFrame(appKitFrame, display: false) }
    guard let host = panel.contentView?.layer?.sublayers, host.count == 3, let backdrop = host[2].sublayers?.first else { return nil }
    let (backing, warmth, root) = (host[0], host[1], host[2])
    CATransaction.begin(); CATransaction.setDisableActions(true)
    root.frame = CGRect(origin: .zero, size: appKitFrame.size)
    root.isHidden = true
    backing.frame = root.frame; warmth.frame = root.frame
    backing.isHidden = true
    CATransaction.commit()
    let ordered = !panel.isVisible
    if ordered { panel.orderFrontRegardless() }
    if created || reframed || ordered { ribbonProxyClearEventShape?(panel.windowNumber) }
    return RibbonProxyLayers(root: root, backdrop: backdrop, backing: backing, warmth: warmth, area: area)
  }

  /// The overlay panel for a display. Building it orders nothing, so tests assert its
  /// configuration without putting a panel on screen.
  static func overlayPanel(frame: CGRect) -> NSPanel {
    // Above ordinary windows and their dims: floating panels, the Dock and the menu bar
    // stay visible above the motion instead of blinking out.
    // No .fullScreenAuxiliary: window pictures must never cover a fullscreen Space.
    let panel = makeOverlayPanel(
      frame: frame,
      level: NSWindow.Level(rawValue: elevatedWindowDimLevel + 1),
      collectionBehavior: [.canJoinAllSpaces, .stationary, .ignoresCycle]
    )
    panel.title = "Defi Ribbon"
    let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    let root = CALayer(); root.frame = view.bounds
    // Until its first motion reads the display's own rate.
    root.setValue(120.0, forKey: ribbonProxyRefreshRateKey)
    root.masksToBounds = true; root.isHidden = true
    root.opacity = ribbonProxyDrawingAlpha
    // Each layer keeps its own opacity, which spares the compositor a pass and leaves nothing opaque over the holes.
    root.allowsGroupOpacity = false
    let backdrop = CALayer(); backdrop.contentsGravity = .resize
    // Every presentation waits for the wallpaper, so the backdrop always covers the screen.
    backdrop.backgroundColor = .black
    // Below everything, including the landing zone.
    backdrop.zPosition = -1_000
    root.addSublayer(backdrop)
    let host = CALayer(), backing = CALayer(), warmth = CALayer()
    backing.isHidden = true
    warmth.backgroundColor = .black; warmth.opacity = 0
    host.sublayers = [backing, warmth, root]
    view.layer = host
    panel.contentView = view
    return panel
  }

}

/// Navigation side: presents and lands the overlay without waiting for the main thread.
/// One presenter per display: each display moves, drags and lands on its own overlay,
/// exactly as a single display does.
@NavigationActor
final class RibbonProxyPresenter {
  private static var presenters: [CGDirectDisplayID: RibbonProxyPresenter] = [:]
  static func on(_ display: CGDirectDisplayID) -> RibbonProxyPresenter {
    if let presenter = presenters[display] { return presenter }
    let presenter = RibbonProxyPresenter(display: display)
    presenters[display] = presenter
    return presenter
  }
  static var all: Dictionary<CGDirectDisplayID, RibbonProxyPresenter>.Values { presenters.values }
  static var isCarrying: Bool { presenters.values.contains { $0.isCarrying } }
  static func picturesArrived() { for presenter in presenters.values { presenter.picturesArrived() } }
  static func cancelAllFading() { for presenter in presenters.values { presenter.cancelFading() } }
  static func cancelAll(_ reason: String = "external") { for presenter in presenters.values { presenter.cancel(reason) } }
  static var isHoldingAny: Bool { presenters.values.contains(where: \.isHolding) }
  static func releaseHolds() { for presenter in presenters.values { presenter.releaseHold() } }
  static func extendHolds(to seconds: CFTimeInterval = 1.2) { for presenter in presenters.values { presenter.extendHold(to: seconds) } }
  static func endDrag() { for presenter in presenters.values { presenter.endDrag() } }
  /// A display gone: its motion stops and its windows' borders come back.
  static func retain(_ displays: Set<CGDirectDisplayID>) {
    for (display, presenter) in presenters where !displays.contains(display) {
      presenter.cancel("display-removed")
      presenter.borderRestore?.cancel()
      setBordersHidden?(display, [], [], [])
      RibbonProxyStore.shared.setMoving(false, display)
      presenters[display] = nil
    }
  }

  static var enabled = false {
    didSet {
      guard oldValue != enabled else { return }
      if !enabled {
        for presenter in presenters.values {
          presenter.cancel(); presenter.layers = nil; presenter.windowLayers = [:]
        }
      }
      let enabled = enabled
      RibbonProxyPointerTrack.shared.isEnabled = enabled
      DispatchQueue.main.async { RibbonProxyRenderer.shared.enabled = enabled }
    }
  }
  static var borderStyle: WindowBorderStyle?
  /// The window the native dim leaves lit, and the one before it: a motion's cards start
  /// from what the desktop shows, which may already be the motion's own target.
  static var dimFocus: (current: WindowID?, previous: WindowID?) = (nil, nil)
  /// When the desktop's focus last moved: the previous window is still lit only while its dim fades in.
  static var dimFocusChangedAt: CFTimeInterval = 0
  /// Floating windows, which no native dim covers, so their cards stay lit too.
  static var floatingWindowIDs: Set<WindowID> = []
  /// Each other monitor's selection, which the native dim leaves lit.
  static var otherMonitorSelections: Set<WindowID> = []
  /// Windows no native dim covers besides the focused one.
  static var undimmedWindowIDs: Set<WindowID> { floatingWindowIDs.union(otherMonitorSelections) }
  static var tabIndicators: [WindowID: TabIndicator] = [:]
  static var tabIndicatorColors: TabIndicatorColors?
  /// Each tab's process, whose icon the rail draws; the icons are cached before it is set.
  static var tabProcessIDs: [WindowID: Int32] = [:]
  static func setDimFocus(_ windowID: WindowID?) {
    guard dimFocus.current != windowID else { return }
    noteInputOtherThanTyping()
    dimFocus = (windowID, dimFocus.current)
    dimFocusChangedAt = CACurrentMediaTime()
  }
  /// Native corner radii, so each card and its ring match the real window's.
  static var cornerRadii: [WindowID: Double] = [:]
  /// Windows whose bottom corners macOS fits to a round display.
  static var screenFittedWindowIDs: Set<WindowID> = []
  /// Hides, on the main thread, the native borders of the windows a display's overlay
  /// draws (none: shown again); the overlay draws its own.
  /// Windows the motion left out of view stay hidden until the plan drops them.
  static var setBordersHidden: (@Sendable (CGDirectDisplayID, Set<WindowID>, Set<WindowID>, Set<WindowID>) -> Void)?
  /// Whether the native ring of the focused window, and the dims of these windows, are on screen.
  /// Asked after a pause, in milliseconds.
  static var nativeBordersShown: (@Sendable (WindowID?, Set<WindowID>, Int) async -> Bool)?

  let display: CGDirectDisplayID
  init(display: CGDirectDisplayID, store: RibbonProxyStore = .shared) { self.display = display; self.store = store }
  private let store: RibbonProxyStore
  /// A test gives a store of its own: enabling every presenter would put real panels on screen.
  private var isEnabled: Bool { Self.enabled || store !== RibbonProxyStore.shared }
  private var borderStyle: WindowBorderStyle? { Self.borderStyle }
  private var cornerRadii: [WindowID: Double] {
    get { Self.cornerRadii }
    set { Self.cornerRadii = newValue }
  }
  private func corners(of id: WindowID, at frame: Rect) -> WindowCorners {
    let radius = cornerRadii[id] ?? defaultWindowCornerRadius
    guard Self.screenFittedWindowIDs.contains(id) else { return WindowCorners(radius) }
    return windowCorners(radius: radius, frame: frame, screens: RibbonProxyStore.shared.allScreens.map {
      RoundScreen(frame: $0.frame, radius: $0.cornerRadius)
    })
  }
  private struct RingImageKey: Hashable { let corners: WindowCorners, width: Double, color: UInt32, scale: Double }
  private static var ringImages: [RingImageKey: WindowRingImage] = [:]
  private func ringImage(_ corners: WindowCorners, width: Double, color: UInt32, at frame: Rect) -> WindowRingImage? {
    let scale = RibbonProxyStore.shared.allScreens.first { $0.frame.ribbonIntersects(frame) }?.scale ?? 2
    let key = RingImageKey(corners: corners, width: width, color: color, scale: scale)
    if let image = Self.ringImages[key] { return image }
    // Both sides, focused or not, on a few displays; a drag along the edge makes more.
    if Self.ringImages.count >= 16 { Self.ringImages.removeAll() }
    let image = WindowRingImage(corners: corners, width: width, color: srgbCGColor(argb: color), scale: scale)
    Self.ringImages[key] = image
    return image
  }
  private var hiddenBorderIDs: Set<WindowID> = []
  private static var modifierHeld = false
  /// The shortcut's modifier is down: a motion may follow. At rest a ProMotion display and the GPU slow down, and drew
  /// the first frames of a motion late: some 50 ms of drawing every frame wakes them.
  static func expectMotion(modifierHeld held: Bool) {
    modifierHeld = held
    guard held, enabled else { return }
    for presenter in presenters.values { presenter.warm() }
  }

  /// Draws every frame for a moment, without showing anything. A modifier held longer is for something else.
  private func warm() {
    guard let warmth = layers?.warmth, !presenting, !RibbonProxyStore.shared.reduceMotion else { return }
    // A move too small to see draws no frame: the display would rest again. This one draws each of them.
    let stir = CABasicAnimation(keyPath: "opacity")
    stir.fromValue = 0.001; stir.toValue = 0.004; stir.duration = 0.1; stir.autoreverses = true; stir.repeatDuration = 0.4
    CATransaction.begin(); CATransaction.setDisableActions(true)
    ribbonProxyStartNow(stir, on: warmth, key: "warm")
    ribbonProxyCommit(#line)
  }

  private var pierced: (rows: [Int: IndexSet], bounds: CGRect) = ([:], .null)
  /// An opaque backing with points missing inside each frame. A window seen through one stays visible to macOS, so its
  /// app keeps drawing, while its shadow, whose redraw at a focus change costs the motion a frame, stays covered.
  private func pierce(_ frames: [Rect], in layers: RibbonProxyLayers) {
    let bounds = layers.root.bounds
    var rows: [Int: IndexSet] = [:]
    for frame in frames {
      let shown = local(frame, layers.area).intersection(bounds)
      guard shown.width >= 8, shown.height >= 8 else { continue }
      for hole in ribbonProxyHoles(in: shown) { rows[Int(hole.y), default: []].insert(Int(hole.x)) }
    }
    guard rows != pierced.rows || bounds != pierced.bounds || layers.backing.sublayers == nil else { return }
    pierced = (rows, bounds)
    // Pieces are kept from one motion to the next: a new layer costs its commit far more than a new frame.
    let kept = layers.backing.sublayers ?? []
    var count = 0
    func fill(_ frame: CGRect) {
      guard frame.width > 0, frame.height > 0 else { return }
      defer { count += 1 }
      if count < kept.count { return kept[count].frame = frame }
      let piece = CALayer()
      piece.isOpaque = true; piece.backgroundColor = .black; piece.frame = frame
      layers.backing.addSublayer(piece)
    }
    var top: CGFloat = 0
    for (row, holes) in rows.sorted(by: { $0.key < $1.key }) {
      let y = CGFloat(row)
      fill(CGRect(x: 0, y: top, width: bounds.width, height: y - top))
      var x: CGFloat = 0
      for hole in holes { fill(CGRect(x: x, y: y, width: CGFloat(hole) - x, height: 1)); x = CGFloat(hole) + 1 }
      fill(CGRect(x: x, y: y, width: bounds.width - x, height: 1))
      top = y + 1
    }
    fill(CGRect(x: 0, y: top, width: bounds.width, height: bounds.height - top))
    // An empty piece covers nothing, and is there for a motion with more holes.
    for piece in kept.dropFirst(count) { piece.frame = .zero }
  }

  private func setBordersHidden(_ hidden: Bool) {
    Self.setBordersHidden?(display, hidden ? hiddenBorderIDs : [], [], [])
  }
  private var selectedID: WindowID?
  private(set) var lastFallback = "none"

  private var layers: RibbonProxyLayers?
  private var preparingArea: Rect?
  private var windowLayers: [WindowID: CALayer] = [:]
  /// Where the dragged window will land, shown under it for the whole drag.
  private var placeholder: CALayer?
  private var drag = RibbonProxyDrag.idle
  /// The released scroll gesture's velocity, in layer space: the next motion starts from
  /// the drawn ribbon at that speed.
  private var panRelease: CGPoint?
  var releasesPan: Bool { panRelease != nil }
  /// One window of the gesture and where it rests: how far the fingers drew the stack.
  private var panAnchor: (layer: CALayer, rest: CGPoint)?
  /// What brings the released stack back to rest, when nothing shown moves it (an empty workspace).
  private var panReturn = CGPoint.zero
  /// Resized windows whose live native redraw we cross-dissolve into during and at landing.
  private var hasResizedVisible = false
  /// New windows kept off the overlay until their app draws them at their slot's size, and the size each had.
  private var openings: [WindowID: CGSize] = [:]
  /// New windows whose opening another motion cut short before they had a picture: off the overlay until one arrives.
  private var unopened: Set<WindowID> = []
  /// Resized windows awaiting a mid-motion capture to cross-dissolve over the old content.
  private var resizingIDs: Set<WindowID> = []
  /// The spring active for the running motion (critically damped layout spring vs navigation spring).
  private var activeSpring = AnimationConfig()
  /// Windows shown with their icon, until a picture newer than `veiledSince` arrives.
  private var veiled: Set<WindowID> = []
  /// Native frames read when the motion landed; the fade starts from them.
  var landedNative: [WindowID: Rect] = [:]
  private var veiledSince: CFTimeInterval = 0
  /// Windows shown from an older picture, recaptured while the motion runs.
  private var refreshing: Set<WindowID> = []
  /// Windows shown from a reduced picture, sharpened once its full one is restored.
  private var standIns: Set<WindowID> = []
  /// The carried window's own slot in the ribbon, and a stacking slot that overrides it.
  private var ownSlot: Rect?
  private var previewSlot: Rect?
  /// The mark shown for the drop while held; the slot is where the window lands.
  private var previewHint: Rect?
  private var rejectionMarker: CALayer?
  /// Running slide of each proxy frame, so a retarget keeps both position and size velocity.
  private var slides: [WindowID: (from: CGRect, to: CGRect, start: CFTimeInterval, positionVelocity: Double, sizeVelocity: Double)] = [:]
  private var presenting = false
  /// Outgoing windows of earlier motions not yet seen off screen: a quick next motion
  /// (a focus change right after a switch) must still wait for them before lifting.
  private var unsettledLeaving: Set<WindowID> = []
  /// Windows this motion takes out of view: their native borders stay hidden past landing.
  private var departingIDs: Set<WindowID> = []
  /// Windows whose cards end on screen, moved or drawn still: their native dims come back at landing.
  private var remainingIDs: Set<WindowID> = []
  /// Windows Defi managed while on screen: one gone from the layout closed, it is never a still.
  private var knownManaged: Set<WindowID> = []
  private var springStopped = true
  /// A launching app's first window: the screen holds still until its layout opens it.
  private var holdUntil: CFTimeInterval = 0
  /// When the screen began holding for a new window.
  private var holdStart: CFTimeInterval = 0
  private var holdRelease: Task<Void, Never>?
  private var bordersHidden = false
  private var borderRestore: Task<Void, Never>?
  private var expectedTargets: [WindowID: Rect] = [:]
  /// What Defi asked each window for; expected targets add the app's placement.
  private var requestedTargets: [WindowID: Rect] = [:]
  private var presentedSubmission: UInt64 = 0
  private var generation: UInt64 = 0
  private var landedRefresh: [RibbonProxyRefresh] = []
  private var stills: [RibbonProxyRefresh] = []
  /// Pictures of windows just closed, fading out behind the reflow.
  private var closingCards: [CALayer] = []
  /// Wallpaper around the pinned columns, over the strip passing beneath them.
  private var pinCovers: [CALayer] = []

  /// The strip stops at a pinned column as at a screen edge: nothing of it, nor its ring, shows
  /// in the gaps around the column.
  @discardableResult
  private func coverPins(_ windows: [RibbonProxyWindow], in layers: RibbonProxyLayers) -> [RibbonProxyPinCover] {
    let covers = ribbonProxyPinCovers(windows, area: layers.area, cornerRadii: cornerRadii)
    while pinCovers.count > covers.count { pinCovers.removeLast().removeFromSuperlayer() }
    while pinCovers.count < covers.count {
      let cover = CALayer()
      cover.contentsGravity = .resize
      cover.isOpaque = true; cover.backgroundColor = .black
      // Over the strip and its selected column, under the scratchpad.
      cover.zPosition = 110_000
      pinCovers.append(cover)
    }
    let bounds = layers.root.bounds, wallpaper = layers.backdrop.contentsRect
    return zip(pinCovers, covers).map { layer, span in
      if layer.superlayer !== layers.root { layers.root.addSublayer(layer) }
      setContents(layer, layers.backdrop.contents as AnyObject?)
      let cover = RibbonProxyPinCover(layer: layer, span: span, bounds: bounds.size, wallpaper: wallpaper)
      cover.place(span)
      return cover
    }
  }

  /// A pinned column sliding with its workspace has no cover: the strip windows under it are cut at
  /// its inner corners instead, for they slide along with it.
  private func clipStrip(_ windows: [RibbonProxyWindow], under pins: Set<WindowID>, in layers: RibbonProxyLayers) {
    let clips = ribbonProxyPinClips(windows, under: pins, cornerRadii: cornerRadii)
    for window in windows {
      guard let layer = windowLayers[window.id], let clip = clips[window.id] else { continue }
      if clip.isEmpty { layer.isHidden = true } else if layer.animation(forKey: "bounds.size") == nil {
        layer.crop(to: clip.lowerBound - window.to.x ... clip.upperBound - window.to.x)
      }
    }
  }

  /// Shrinks and fades the picture of a window that is gone, wherever it is drawn.
  private func close(_ card: CALayer, at now: CFTimeInterval) {
    let shrink = CABasicAnimation(keyPath: "transform.scale")
    shrink.fromValue = 1; shrink.toValue = 0.92
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = (card.presentation() ?? card).opacity; fade.toValue = 0
    let close = CAAnimationGroup()
    close.animations = [shrink, fade]
    close.duration = ribbonWindowCloseDuration
    close.timingFunction = CAMediaTimingFunction(name: .easeOut)
    card.opacity = 0
    card.transform = CATransform3DMakeScale(0.92, 0.92, 1)
    ribbonProxyStartNow(close, on: card, key: "close", at: now)
    closingCards.append(card)
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(ribbonWindowCloseDuration + 0.02))
      self?.removeClosingCard(card)
    }
  }

  private func removeClosingCard(_ card: CALayer) {
    guard let index = closingCards.firstIndex(where: { $0 === card }) else { return }
    closingCards.remove(at: index)
    CATransaction.begin(); CATransaction.setDisableActions(true)
    card.removeFromSuperlayer()
    CATransaction.commit()
  }

  // Returns false when windows must move at once instead.
  func begin(windows: [RibbonProxyWindow], viewport nextViewport: Rect, generation submission: UInt64,
    nativeTargets: [WindowID: Rect], requestedTargets requested: [WindowID: Rect] = [:],
    duration: TimeInterval, selectedWindowID: WindowID?,
    keepsOffscreen: Bool = false, holds: Bool = false,
    managedWindowIDs: Set<WindowID> = [], hiddenWindowIDs: Set<WindowID> = [],
    borderWindowIDs: Set<WindowID>? = nil,
    held: Bool = false, isLayoutTransform: Bool = false, carriedWindowID: WindowID? = nil) -> Bool {
    let began = CACurrentMediaTime()
    // Any layout landing mid-drag leaves the carried proxy to the pointer.
    let draggedWindowID = drag.heldWindowID
    func fallback(_ reason: String) -> Bool {
      lastFallback = reason
      ribbonProxyLogger.notice("fallback \(reason, privacy: .public)")
      cancel()
      return false
    }
    let pictures = store.pictures
    // Every overlay starts here, so none brings back a window that already left the screen. Only a layout
    // leaves a grace: a hold or a gesture would keep the picture over the desktop until it ends.
    let left = store.leftWindowIDs(after: held || holds ? 0 : ribbonProxyLeftGrace)
    let requestedIDs = Set(windows.map(\.id))
    let windows = windows.filter { $0.card != nil || !left.contains($0.id) }
    guard isEnabled, duration > 0, !store.reduceMotion
    else { return fallback("disabled") }
    if let carriedWindowID, left.contains(carriedWindowID) { return fallback("carried-left") }
    guard store.isAuthorized else {
      DispatchQueue.main.async { RibbonProxyRenderer.shared.refreshEnvironment() }
      return fallback("permission")
    }
    guard let screen = store.screen(containing: nextViewport) else {
      DispatchQueue.main.async { RibbonProxyRenderer.shared.refreshEnvironment() }
      return fallback("screen")
    }
    // Down to the screen's bottom: a native window dragged under the Dock must stay
    // hidden. The Dock sits above the overlay's level anyway.
    let area = screen.overlayArea
    guard let layers, layers.area == area else {
      prepareSurface(area)
      return fallback("surface")
    }
    guard let background = pictures.background(screen.displayID),
      background.width == Int(screen.frame.width * screen.scale)
    else {
      DispatchQueue.main.async { WindowCaptureCache.shared.requestBackground(screen) }
      return fallback("background")
    }
    // A released gesture also brings back windows it drew on screen but that rest off it.
    let drawnOnScreen = panRelease == nil ? [] : Set(windowLayers.compactMap { id, layer in
      ribbonProxyShows(layer.drawnFrame, in: layers.root.bounds) ? id : nil
    })
    // The swapped neighbour passes beneath the column on the overlay, though it never shows at either end.
    let swap = held || holds || panRelease != nil ? nil
      : ribbonColumnSwap(selected: selectedWindowID, windows: windows, area: area)
    var shown = windows.filter {
      $0.id != draggedWindowID
        && (keepsOffscreen || drawnOnScreen.contains($0.id) || $0.from.ribbonIntersects(area) || $0.to.ribbonIntersects(area)
          || $0.id == swap?.neighbor)
        && !(panRelease != nil && ribbonProxySettlesWithStack(local($0.from, area), local($0.to, area),
          in: layers.root.bounds))
    }
    guard !shown.isEmpty || holds || panRelease != nil else {
      // Windows moving off screen under a running hold stay hidden; the hold goes on.
      if presenting, holdUntil > CACurrentMediaTime() { lastFallback = "held"; return false }
      return fallback("no-visible-window")
    }
    // Visible ordinary windows Defi does not manage stay still on the overlay,
    // drawn from their own picture so the handoff is invisible.
    let phaseScreen = CACurrentMediaTime()
    let cached = store.onScreen
    let onScreen = cached.isEmpty ? ribbonProxyOnScreenWindows() : cached
    // Managed windows outside this motion are never stills: the cached list can still
    // show one at the place it just left, which would cross the new workspace.
    let managed = requestedIDs.union(managedWindowIDs)
    // The cached list still shows a window just closed (macOS may still be animating it
    // out): drawn as a still from its old picture, it lingered over the reflow.
    let onScreenIDs = Set(onScreen.map(\.id))
    let closed = managedWindowIDs.isEmpty ? [] : knownManaged.intersection(onScreenIDs).subtracting(managed)
    knownManaged = managedWindowIDs.isEmpty ? knownManaged.union(managed)
      : knownManaged.intersection(onScreenIDs).union(managed)
    // Radii arrive for visible windows only and are kept for later entries; closed ones go.
    if !managedWindowIDs.isEmpty {
      cornerRadii = cornerRadii.filter { managed.contains($0.key) }
      Self.screenFittedWindowIDs.formIntersection(managed)
    }
    // Whole frames: the capture returns the whole window and the root layer clips it.
    let candidates = onScreen.filter {
      !knownManaged.contains($0.id) && $0.processID != getpid() && $0.layer == 0
    }
    // Sheets and child windows ride their parent, as macOS moves them.
    let moving = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let movingProcesses = Set(windows.map(\.processID))
    let owners = ribbonProxyAttachedOwners(
      candidates.filter { movingProcesses.contains($0.processID) }.map(\.id),
      managed: Set(moving.keys), parents: SkyLight.parentIDs)
    let nativeFrames = Dictionary(onScreen.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
    // A carried window's sheet is not drawn: the native one stays under the overlay until the drop.
    let carriedSheets = owners.filter { $0.value == (carriedWindowID ?? draggedWindowID) }.map(\.key)
    for id in carriedSheets { windowLayers[id]?.removeFromSuperlayer(); windowLayers[id] = nil }
    let unmanaged = candidates.compactMap { window -> (id: WindowID, processID: Int32, from: Rect, to: Rect, attached: Bool)? in
      if carriedSheets.contains(window.id) { return nil }
      if let ownerID = owners[window.id], let owner = moving[ownerID], let ownerNative = nativeFrames[ownerID] {
        let path = ribbonProxyAttachedPath(window.frame, ownerNative: ownerNative, ownerFrom: owner.from, ownerTo: owner.to)
        guard path.from.ribbonIntersects(area) || path.to.ribbonIntersects(area) else { return nil }
        return (window.id, window.processID, path.from, path.to, true)
      }
      guard windowProxyVisibleOverlap(window.frame, area) > 1.01 else { return nil }
      return (window.id, window.processID, window.frame, window.frame, false)
    }
    let missing = unmanaged.filter { window in
      guard let picture = pictures.picture(window.id) else { return true }
      return !ribbonProxyPictureMatches(captured: picture.size, native: window.from)
    }
    // An uncapturable still must not cost the animation: it is briefly covered
    // instead, and captured for the next motion.
    let missingIDs = Set(missing.map(\.id))
    let attachedIDs = Set(unmanaged.filter(\.attached).map(\.id))
    let unmanagedShown = unmanaged.filter { !missingIDs.contains($0.id) }
    shown += unmanagedShown.map {
      RibbonProxyWindow(id: $0.id, appID: "", processID: $0.processID, from: $0.from, to: $0.to, unmanaged: true)
    }
    stills = unmanaged.map {
      var still = RibbonProxyRefresh(id: $0.id, appID: "", processID: $0.processID, frame: $0.to, distance: 0)
      still.attached = $0.attached
      return still
    }
    // Stack like the screen: front-most windows on top, parked ones beneath.
    let depth = Dictionary(onScreen.enumerated().map { ($0.element.id, Double(onScreen.count - $0.offset)) }) {
      first, _ in first
    }

    let previous = presenting ? windowLayers.mapValues(\.drawnFrame) : [:]
    windowLayers.values.forEach { $0.uncrop() }
    let droppingID: WindowID? = if case .dropping(let id) = drag { id } else { nil }
    let droppingShadowOpacity: Float? = droppingID.flatMap { id in
      windowLayers[id]?.sublayers?.first { $0.name == "shadow" }.map { ($0.presentation() ?? $0).opacity }
    }
    let now = CACurrentMediaTime()
    let releasedPan = panRelease
    panRelease = nil
    generation &+= 1
    let previousSelectedID = ribbonLitWindowID(
      focus: Self.dimFocus, selected: selectedWindowID, sinceFocusChange: CACurrentMediaTime() - Self.dimFocusChangedAt)
    selectedID = selectedWindowID
    borderRestore?.cancel(); borderRestore = nil
    CATransaction.begin(); CATransaction.setDisableActions(true)
    if layers.root.value(forKey: ribbonProxyRefreshRateKey) as? Double != screen.refreshRate {
      layers.root.setValue(screen.refreshRate, forKey: ribbonProxyRefreshRateKey)
    }
    layers.backdrop.frame = layers.root.bounds
    // Same surface every time: reassigning or cropping would re-upload a 5K
    // texture to the compositor right when the motion starts.
    setContents(layers.backdrop, background)
    // Unit content space starts at the bottom, like the layer tree.
    layers.backdrop.contentsRect = CGRect(x: (area.x - screen.frame.x) / screen.frame.width,
      y: (screen.frame.y + screen.frame.height - area.y - area.height) / screen.frame.height,
      width: area.width / screen.frame.width, height: area.height / screen.frame.height)
    let shownIDs = Set(shown.map(\.id))
    // The windows in view outrank the others for the budget, planned with the same recency:
    // what it restores stays full. Parked windows keep their own recency: marking them
    // with the motion let them outrank the next column, reduced and restored at every step.
    let inView = Set(shown.filter {
      ribbonProxyShows(local($0.from, area), in: layers.root.bounds)
        || ribbonProxyShows(local($0.to, area), in: layers.root.bounds)
    }.map(\.id))
    // Arriving windows outrank leaving ones: under pressure, a workspace switch lands sharp.
    let arriving = shown.filter { ribbonProxyShows(local($0.to, area), in: layers.root.bounds) }
    pictures.markShown(Array(inView), at: now + 0.001)
    pictures.markShown(arriving.map(\.id), at: now + 0.002)
    pictures.restore(inView.filter { pictures.picture($0)?.isReduced == true })
    // One command can submit twice (layout, then scroll) with a narrower window set;
    // mid-motion, a window left out keeps travelling instead of vanishing.
    for (id, layer) in windowLayers where !shownIDs.contains(id) {
      if previous[id] == nil {
        layer.removeFromSuperlayer(); windowLayers[id] = nil
      } else if id != draggedWindowID, left.contains(id) || closed.contains(id) {
        // One that is gone must not travel on until the overlay lifts.
        windowLayers[id] = nil
        close(layer, at: now)
      }
    }
    let phaseLayers = CACurrentMediaTime()
    // A motion from rest starts two frames after this commit: its pictures and layers reach
    // the compositor first, and an earlier clock showed its opening frames all at once.
    let motionStart = phaseLayers + 2 * screen.frameInterval
    var pictured = 0, badged = 0
    var stop = 0.0
    // A released gesture moved the whole stack as one: what this motion leaves out (the
    // other neighbour workspace) settles with it.
    var rigid = CGPoint.zero
    // Mid-flight windows continue from where they are drawn. A layer left off screen
    // by an earlier motion starts from the planned place instead: continuing it came
    // in diagonally from a corner.
    // A released gesture continues every window from where it was drawn, on screen or not.
    // Rapid commands retarget mid-flight: carry the current velocity instead of
    // restarting the spring from rest.
    let previousSpring = activeSpring
    let motionSpring = isLayoutTransform ? ribbonLayoutTransformSpring(store.spring) : store.spring
    activeSpring = motionSpring
    let inFlight = Dictionary(shown.compactMap { window -> (WindowID, RibbonProxyDrawn)? in
      guard let current = previous[window.id].flatMap({
        releasedPan != nil || ribbonProxyShows($0, in: layers.root.bounds) ? $0 : nil
      }) else { return nil }
      let slide = slides[window.id]
      let velocity = releasedPan ?? slide.map {
        ribbonProxySpringVelocity(
          from: CGPoint(x: $0.from.midX, y: $0.from.midY),
          to: CGPoint(x: $0.to.midX, y: $0.to.midY),
          elapsed: now - $0.start, velocity: $0.positionVelocity, spring: previousSpring)
      } ?? .zero
      let sizeVelocity = releasedPan != nil ? .zero : slide.map {
        ribbonProxySpringSizeVelocity(
          from: $0.from.size, to: $0.to.size, elapsed: now - $0.start, velocity: $0.sizeVelocity, spring: previousSpring)
      } ?? .zero
      return (window.id, (local(window.from, area), current, velocity, sizeVelocity,
        window.pinned || window.floats || Self.floatingWindowIDs.contains(window.id)))
    }) { first, _ in first }
    let selectedColumnIDs = ribbonSelectedColumnWindowIDs(selected: selectedWindowID, windows: shown)
    // The active column travels above the windows it crosses, as in Niri.
    func zPosition(_ window: RibbonProxyWindow) -> CGFloat {
      let selected = window.id == selectedWindowID, stacked = depth[window.id] ?? 0
      if window.tucked { return -1 }
      if window.pinned { return 150_000 }
      if window.floats { return 120_000 + (selected ? 10_000 : stacked) }
      if selected { return 100_000 }
      if selectedColumnIDs.contains(window.id) { return 99_999 }
      return stacked
    }
    let attachedOwners = owners.filter { attachedIDs.contains($0.key) }
    hasResizedVisible = false
    // From a hold the screen is at rest too: the resize waits for the app's new pixels.
    let deferResize = (!presenting || isHolding) && !held && !holds && releasedPan == nil && isLayoutTransform
      && shown.contains { window in
        window.card == nil && !window.appears
          && ribbonProxyShows(local(window.to, area), in: layers.root.bounds)
          && (abs(window.to.width - window.from.width) >= 2 || abs(window.to.height - window.from.height) >= 2)
      }
    // A new window shows once its app has drawn it at its slot's size, as in Niri: before that,
    // only its old content in the corner of a blank card could show. Its neighbours move at once.
    let opening = held || holds || deferResize ? [] : shown.compactMap { window -> (window: RibbonProxyWindow, old: CGSize)? in
      guard ribbonProxyShows(local(window.to, area), in: layers.root.bounds) else { return nil }
      if let old = openings[window.id] { return (window, old) }
      guard let placed = window.placed else { return nil }
      let drawn = ribbonProxyPictureMatches(captured: placed, native: window.to)
        && pictures.picture(window.id).map { picture in
          picture.image.map { ribbonProxyDrawnLight($0, scale: picture.pixelScale) } == true } != true
      return drawn ? nil : (window, placed)
    }
    let awaiting = unopened.union(openings.keys)
    openings = Dictionary(opening.map { ($0.window.id, $0.old) }) { first, _ in first }
    unopened = awaiting.subtracting(openings.keys).intersection(shownIDs).filter { pictures.picture($0) == nil }
    var resizingWindows: [RibbonProxyWindow] = []
    var deferredMoves: [(id: WindowID, from: CGRect, to: CGRect)] = []
    for window in shown {
      let layer = windowLayers[window.id] ?? makeLayer()
      windowLayers[window.id] = layer
      if layer.superlayer == nil { layers.root.addSublayer(layer) }
      let current = inFlight[window.id]?.drawn
      var from = current ?? local(window.from, area)
      var velocity = inFlight[window.id]?.velocity ?? .zero
      let sizeVelocity = inFlight[window.id]?.sizeVelocity ?? .zero
      // Entering mid-flight, it rides with its drawn neighbour: from rest, a gap opened between them.
      let carried = current == nil && !window.appears && !window.pinned && !window.floats
        ? ribbonProxyEnteringStart(from, to: local(window.to, area), beside: inFlight.values.filter { !$0.floats }) : nil
      if let carried { (from, velocity) = carried }
      var to = local(window.to, area)
      // Already leaving the screen (a switch cut short by a focus change): it keeps its
      // course. Retargeting it to its native parking slot sent it across the screen.
      if current != nil, !ribbonProxyShows(to, in: layers.root.bounds),
        !ribbonProxyShows(layer.frame, in: layers.root.bounds) {
        to = layer.frame
      }
      // Off screen at both ends across two edges: the straight path would cut through
      // the screen, so it jumps instead. A ribbon sweep (horizontal) still passes by.
      if abs(to.minY - from.minY) > 4, !ribbonProxyShows(from, in: layers.root.bounds),
        !ribbonProxyShows(to, in: layers.root.bounds) {
        from = to
      }
      if ParkingCoverManager.coversNow.load(ordering: .relaxed) {
        from = ribbonProxyClearOfEdge(from, in: layers.root.bounds)
        to = ribbonProxyClearOfEdge(to, in: layers.root.bounds)
      }
      if releasedPan != nil, current != nil, hypot(to.midX - from.midX, to.midY - from.midY) > hypot(rigid.x, rigid.y) {
        rigid = CGPoint(x: to.midX - from.midX, y: to.midY - from.midY)
      }
      if ribbonProxyShows(to, in: layers.root.bounds),
        abs(to.width - from.width) >= 2 || abs(to.height - from.height) >= 2 {
        hasResizedVisible = true
        if window.card == nil, !window.appears, !held, !holds {
          resizingWindows.append(window)
        }
      }
      // The dim on screen as the motion takes over: the card's own, or the desktop's.
      var dimFrom = ribbonCardDimStart(
        lit: window.id == previousSelectedID || Self.undimmedWindowIDs.contains(window.id),
        onScreen: ribbonProxyShows(from, in: layers.root.bounds),
        inactiveDim: borderStyle?.inactiveDim ?? 0)
      if presenting, !layer.isHidden, let dim = layer.sublayers?.first(where: { $0.name == "dim" }) {
        dimFrom = (dim.presentation() ?? dim).opacity
      }
      layer.removeAllAnimations()
      layer.isHidden = false
      for sublayer in layer.sublayers ?? [] { sublayer.removeAllAnimations() }
      let styled = style(layer, for: window, selected: window.id == selectedWindowID, dimFrom: dimFrom,
        leaves: !ribbonProxyShows(to, in: layers.root.bounds))
      // A window parked for the whole motion has no border or tab rail at rest: its sliver gets none here.
      if !ribbonProxyShows(from, in: layers.root.bounds), !ribbonProxyShows(to, in: layers.root.bounds) {
        for sublayer in layer.sublayers ?? [] where sublayer.name == "border" || sublayer.name == "tabs" {
          sublayer.isHidden = true
        }
      }
      if styled.pictured { pictured += 1 }
      if styled.badged { badged += 1; veiled.insert(window.id) } else { veiled.remove(window.id) }
      if window.card == nil, pictures.picture(window.id)?.isReduced == true {
        standIns.insert(window.id)
      } else {
        standIns.remove(window.id)
      }
      // A sheet stays just above the window it rides, wherever that one travels.
      layer.zPosition = attachedOwners[window.id].flatMap { moving[$0] }.map { zPosition($0) + 0.5 }
        ?? zPosition(window)
      // Mid-flight windows retarget at once: holding them still would stall their motion.
      let start = current == nil && carried == nil ? motionStart : now
      if deferResize {
        layer.frame = from
        layer.opacity = unopened.contains(window.id) ? 0 : 1
        for (sublayer, subFrom) in sublayerFrames(layer, size: from.size) {
          sublayer.frame = subFrom
        }
        slides[window.id] = (from, from, now, 0, 0)
        deferredMoves.append((window.id, from, to))
        stop = max(stop, max(
          ribbonProxyVisualStop(travel: hypot(to.midX - from.midX, to.midY - from.midY), spring: motionSpring),
          ribbonProxyVisualStop(travel: abs(to.width - from.width) + abs(to.height - from.height), spring: motionSpring)))
      } else {
        let starts = Dictionary(sublayerFrames(layer, size: from.size).map { (ObjectIdentifier($0.0), $0.1) }) { a, _ in a }
        let launched = ribbonProxyMove(layer, from: from, to: to, velocity: velocity, sizeVelocity: sizeVelocity,
          spring: motionSpring, at: start)
        slides[window.id] = (from, to, start, launched.position, launched.size)
        // A motion from rest starts after its lead: it settles that much later than now.
        stop = max(stop, start - now + max(
          ribbonProxyVisualStop(travel: hypot(to.midX - from.midX, to.midY - from.midY),
            velocity: launched.position, spring: motionSpring),
          ribbonProxyVisualStop(travel: abs(to.width - from.width) + abs(to.height - from.height),
            velocity: launched.size, spring: motionSpring)))
        layer.opacity = 1
        if window.id == droppingID, let lifted = droppingShadowOpacity,
          lifted > ribbonProxyRestingShadowOpacity + 0.01,
          let shadow = layer.sublayers?.first(where: { $0.name == "shadow" }) {
          shadow.opacity = ribbonProxyRestingShadowOpacity
          let settle = CABasicAnimation(keyPath: "opacity")
          settle.fromValue = lifted; settle.toValue = ribbonProxyRestingShadowOpacity; settle.duration = 0.16
          settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
          ribbonProxyStartNow(settle, on: shadow, key: "opacity", at: start)
        }
        if openings[window.id] != nil || unopened.contains(window.id) {
          layer.opacity = 0
        } else if window.appears {
          stop = max(stop, start - now + ribbonWindowOpenDuration)
          ribbonProxyOpen(layer, at: start)
        }
        let sublayerVelocity = CGPoint(x: sizeVelocity.width / 2, y: sizeVelocity.height / 2)
        for (sublayer, end) in sublayerFrames(layer, size: to.size) {
          let subFrom = starts[ObjectIdentifier(sublayer)] ?? end
          let subPosVel = sublayer.name == "tabs" ? CGPoint(x: 0, y: sizeVelocity.height / 2) : sublayerVelocity
          let subSizeVel = ["icon", "tabs", "badge"].contains(sublayer.name) ? .zero : sizeVelocity
          ribbonProxyMove(sublayer, from: subFrom, to: end, velocity: subPosVel, sizeVelocity: subSizeVel,
            spring: motionSpring, at: start)
        }
      }
    }
    // A pin also slides when it settles from where a swipe or an earlier switch left it drawn.
    let sliding = Set(shown.filter { window in
      window.pinned && (abs(window.from.y - window.to.y) >= 1
        || previous[window.id].map { abs($0.minY - local(window.to, layers.area).minY) >= 1 } == true)
    }.map(\.id))
    // The mouse moves the pins further in than the one it resizes, too.
    let stretched = shown.first { $0.id == draggedWindowID && $0.pinned }
    coverPins(shown.filter { window in
      window.id != carriedWindowID && window.id != draggedWindowID && !sliding.contains(window.id)
        && stretched.map { ribbonProxyPinFollows(window, resized: $0) } != true
    }, in: layers)
    clipStrip(shown, under: sliding, in: layers)
    // Otherwise nothing on screen would say the column moved: it dips and leans its way and back.
    var nudges: [WindowID: (lean: CGFloat, scale: CGFloat)] = [:]
    if let swap {
      let nudgedIDs = selectedColumnIDs.isEmpty ? Set([selectedWindowID].compactMap { $0 }) : selectedColumnIDs
      for id in nudgedIDs { nudges[id] = (40 * swap.direction, 0.96) }
    }
    // Pinning a column that already sits at its edge moves nothing either.
    if !held, !holds, panRelease == nil {
      for window in shown { window.dockingLean.map { nudges[window.id] = ($0, 0.98) } }
    }
    if !nudges.isEmpty {
      for (id, dip) in nudges {
        guard let layer = windowLayers[id] else { continue }
        let leaned = CATransform3DScale(CATransform3DMakeTranslation(dip.lean, 0, 0), dip.scale, dip.scale, 1)
        let nudge = CAKeyframeAnimation(keyPath: "transform")
        nudge.values = [CATransform3DIdentity, leaned, CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
        nudge.keyTimes = [0, 0.4, 1]
        nudge.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        nudge.duration = ribbonColumnNudgeDuration
        ribbonProxyStartNow(nudge, on: layer, key: "nudge", at: motionStart)
      }
      stop = max(stop, motionStart - now + ribbonColumnNudgeDuration)
    }
    // A closed window macOS takes away under the overlay shrinks and fades behind the reflow, as in Niri.
    // Not a minimized or hidden one: macOS has already taken it away, so it would show twice.
    for id in closed where previous[id] == nil && !hiddenWindowIDs.contains(id) && !left.contains(id) {
      guard let window = onScreen.first(where: { $0.id == id }), let picture = pictures.picture(id),
        ribbonProxyPictureMatches(captured: picture.size, native: window.frame) else { continue }
      let frame = local(window.frame, area)
      guard ribbonProxyShows(frame, in: layers.root.bounds) else { continue }
      let card = CALayer()
      card.contents = picture.contents
      card.contentsGravity = .resize
      card.frame = frame
      if picture.needsCornerClip {
        card.setWindowCorners(corners(of: id, at: window.frame))
        card.cornerCurve = .continuous
        card.masksToBounds = true
      }
      card.zPosition = -10
      layers.root.addSublayer(card)
      close(card, at: now)
    }
    if let releasedPan {
      // Nothing shown moves (an empty workspace, or only stills): the stack returns by itself.
      if hypot(rigid.x, rigid.y) < 1 { rigid = panReturn }
      for (id, layer) in windowLayers where !shownIDs.contains(id) {
        let from = layer.drawnFrame
        let launched = ribbonProxyMove(layer, from: from, to: from.offsetBy(dx: rigid.x, dy: rigid.y), velocity: releasedPan)
        stop = max(stop, ribbonProxyVisualStop(travel: hypot(rigid.x, rigid.y), velocity: launched.position))
      }
    }
    if case .dropping = drag { drag = .idle }
    if draggedWindowID != nil {
      showSlot(in: layers)
    } else if let placeholder {
      // Keep a placeholder that is already fading out from a drop; only a stale one goes at once.
      if placeholder.animation(forKey: "drop-fade") == nil {
        placeholder.removeFromSuperlayer(); self.placeholder = nil
      }
    }
    layers.root.removeAnimation(forKey: "fade")
    layers.root.opacity = ribbonProxyDrawingAlpha
    layers.root.allowsGroupOpacity = false
    pierce(windows.flatMap { [$0.from, $0.to] } + stills.map(\.frame), in: layers)
    layers.root.isHidden = false; layers.backing.isHidden = false
    layers.root.mask = nil
    let committing = CACurrentMediaTime()
    // Commit now, from this thread: the overlay is on screen before any native write. A drag
    // taking the overlay (`held`) adds its own changes and commits them in this transaction.
    if !held { ribbonProxyCommit(#line) }
    // A layout landing mid-drag moved layers the pointer or the fingers hold: the next frame places them.
    if drag != .idle { RibbonProxyPointerTrack.shared.redraw() }
    let flushMS = Int((CACurrentMediaTime() - committing) * 1_000)
    presenting = true
    holdUntil = holds ? CACurrentMediaTime() + 0.5 : 0
    holdRelease?.cancel(); holdRelease = nil
    holdStart = CACurrentMediaTime()
    // A hold is still: the snapshot that opens the window and fresh pictures must not wait for it.
    store.setMoving(!holds, display)
    if !holds { MotionSignpost.begin("ribbon", UInt64(display)) }
    // This display's borders only: another display's stay as they are.
    let borders = borderWindowIDs.map { $0.union(shownIDs) } ?? managed
    if !bordersHidden || hiddenBorderIDs != borders {
      bordersHidden = true; hiddenBorderIDs = borders; setBordersHidden(true)
    }

    expectedTargets = ribbonProxyLandingTargets(nativeTargets.filter { $0.key != draggedWindowID && !left.contains($0.key) }, area: area)
    requestedTargets = requested.filter { expectedTargets[$0.key] != nil }
    presentedSubmission = submission
    landedRefresh = windows.filter { $0.card == nil }.map {
      RibbonProxyRefresh(id: $0.id, appID: $0.appID, processID: $0.processID, frame: $0.to,
        distance: ribbonProxyDistance($0.to, area))
    }
    lastFallback = "none"
    // Captures load the compositor that draws this motion, so none start now: a
    // picture that arrives anyway (an urgent capture) replaces an old or veiled card.
    veiled.formIntersection(shownIDs)
    standIns.formIntersection(shownIDs)
    veiledSince = CACurrentMediaTime()
    refreshing = Set(windows.filter { window in
      window.appID != "" && window.card == nil && !veiled.contains(window.id) && window.to.ribbonIntersects(area)
        && pictures.picture(window.id).map { veiledSince - $0.capturedAt > ribbonProxyPictureFreshness } == true
    }.map(\.id))
    // Its capture did not come in time: shown as soon as it does.
    refreshing.formUnion(shown.map(\.id).filter { !veiled.contains($0) && windowCaptureIsUnderWay($0) })
    let unpictured = shown.filter { pictures.picture($0.id) == nil }.map(\.id.rawValue)
    // Pictures that do not match their window's size or are old: the landing shows the
    // live content reflowed or changed, which reads as a zoom or resize.
    let mismatched = shown.compactMap { window -> String? in
      guard let picture = pictures.picture(window.id) else { return nil }
      let age = Int(CACurrentMediaTime() - picture.capturedAt)
      guard !ribbonProxyPictureMatches(captured: picture.size, native: window.to) || age >= 10 else { return nil }
      return "\(window.id.rawValue):\(Int(picture.size.width))x\(Int(picture.size.height))->\(Int(window.to.width))x\(Int(window.to.height)),\(age)s"
    }
    ribbonProxyLogger.notice("present windows=\(shown.count) pictures=\(pictured) missing=\(unpictured, privacy: .public) stale=\(mismatched, privacy: .public) veiled=\(self.veiled.count) closing=\(closed.map(\.rawValue), privacy: .public) ms=\(Int((CACurrentMediaTime() - began) * 1_000)) flushMs=\(flushMS) preMs=\(Int((phaseScreen - began) * 1_000)) screenMs=\(Int((phaseLayers - phaseScreen) * 1_000)) layersMs=\(Int((committing - phaseLayers) * 1_000)) cold=\(cached.isEmpty)")
    let token = generation, expected = expectedTargets, requested = requestedTargets
    let display = display, presenter = self
    store.setCurrentMotion(token, display)
    // One on its way out has nothing to show; a gesture would keep the others hidden until it ends.
    shown.filter { unopened.contains($0.id) && ribbonProxyShows(local($0.to, area), in: layers.root.bounds) }
      .forEach(ribbonProxyCaptureNow)
    resizingIDs = Set(resizingWindows.map(\.id))
    if !resizingWindows.isEmpty, !deferResize {
      let toRecapture = resizingWindows
      Task { [weak self] in
        // Mid-flight retargets do not wait: capture the 1:1 reflowed window during the spring.
        for delay in [50, 60, 55] {
          try? await Task.sleep(for: .milliseconds(delay))
          guard let self, generation == token, !resizingIDs.isEmpty else { return }
          toRecapture.filter { self.resizingIDs.contains($0.id) }.forEach(ribbonProxyCaptureNow)
        }
      }
    }
    // Windows leaving the screen must be gone too, or a slow app's outgoing window
    // pops back into view when the overlay lifts.
    let leaving = Set(windows.filter {
      $0.id != draggedWindowID && $0.card == nil && ribbonProxyLeaves(from: $0.from, to: $0.to, area: area)
    }.map(\.id)).union(unsettledLeaving.subtracting(expected.keys).subtracting([draggedWindowID].compactMap { $0 }))
    unsettledLeaving = leaving
    departingIDs = Set(windows.filter { ribbonProxyLeaves(from: $0.from, to: $0.to, area: area) }.map(\.id))
    remainingIDs = Set(windows.filter { windowProxyVisibleOverlap($0.to, area) > 2 }.map(\.id))
    let drawn = Set(shown.map(\.id) + [draggedWindowID].compactMap { $0 })
    if holds { stop = 0 }
    springStopped = false
    // The pointer or the fingers hold the overlay until the drag ends: nothing lands meanwhile,
    // and a landing without a drop layout must not glide to frames read before the drag.
    if held { landedNative = [:]; return true }
    let deferredPlan = deferResize ? deferredMoves : []
    let deferredResizing = deferResize ? resizingWindows : []
    let startFrames = Dictionary(windows.map { ($0.id, $0.from) }) { a, _ in a }
    Task.detached(priority: .userInitiated) {
      if !deferredPlan.isEmpty {
        // Niri wait-for-commit: briefly hold the pre-resize frame (up to 130 ms) while the app
        // paints its new size, then launch geometry spring and 1:1 crossfade on the exact same frame.
        let waitStart = CACurrentMediaTime()
        let painted = await ribbonProxyWait(atMost: 0.15) {
          await ribbonProxyCaptureRedrawn(
            deferredResizing.map { ($0, CGSize(width: $0.from.width, height: $0.from.height)) },
            until: waitStart + 0.13, every: 10, opening: false) { RibbonProxyStore.shared.currentMotion(display) == token }
        } ?? []
        guard RibbonProxyStore.shared.currentMotion(display) == token else { return }
        let waitedMS = Int((CACurrentMediaTime() - waitStart) * 1_000)
        let pendingRecapture = deferredResizing.filter { !painted.contains($0.id) }
        NavigationActor.enqueue {
          presenter.launchDeferredResize(token, moves: deferredPlan, spring: motionSpring,
            waitedMS: waitedMS, painted: painted, pendingRecapture: pendingRecapture)
        }
      }
      var stop = stop
      if !opening.isEmpty {
        let waitStart = CACurrentMediaTime()
        let undrawn = await ribbonProxyWait(atMost: ribbonWindowOpenWait + 0.03) {
          let drawn = await ribbonProxyCaptureRedrawn(opening, until: waitStart + ribbonWindowOpenWait, every: 16, opening: true) {
            RibbonProxyStore.shared.currentMotion(display) == token
          }
          let undrawn = opening.map(\.window).filter { !drawn.contains($0.id) }
          for window in undrawn { await ribbonProxyCapture(window) }
          return undrawn
        }
        guard RibbonProxyStore.shared.currentMotion(display) == token else { return }
        let waited = CACurrentMediaTime() - waitStart
        let late = undrawn ?? opening.map(\.window)
        ribbonProxyLogger.notice("open-reveal ids=\(opening.map(\.window.id.rawValue), privacy: .public) waitedMs=\(Int(waited * 1_000)) late=\(late.count)")
        NavigationActor.enqueue { presenter.revealOpenings(token, late: Set(late.map(\.id))) }
        if !late.isEmpty {
          Task {
            try? await Task.sleep(for: .milliseconds(170))
            guard RibbonProxyStore.shared.currentMotion(display) == token else { return }
            late.forEach(ribbonProxyCaptureNow)
          }
        }
        stop = max(stop - waited, ribbonWindowOpenDuration)
      }
      // The spring decides how long the motion lasts; the overlay stays until it settles. A default sleep may end a tenth later.
      do { try await Task.sleep(for: .seconds(stop), tolerance: .zero) } catch { return }
      NavigationActor.enqueue { presenter.stopped(token) }
      // Native windows move from the start, under the opaque overlay: they usually wait
      // here already, and apps that apply moves late still get a short grace.
      let deadline = CACurrentMediaTime() + 0.9
      var landed = false
      var native: [WindowID: Rect] = [:]
      func cleared(_ id: WindowID) -> Bool {
        native[id].map { windowProxyVisibleOverlap($0, area) <= 2 } ?? true
      }
      let polled = Set(expected.keys).union(leaving)
      // One quick recheck, then a frame apart: a slow app must not cost the main thread a read every 8 ms.
      var pause = 0
      var stableNative: [WindowID: Rect]?
      var stableSince: CFTimeInterval = 0
      while CACurrentMediaTime() < deadline {
        guard RibbonProxyStore.shared.currentMotion(display) == token else { return }
        // On the main thread: off it, SkyLight waits for the main thread's pending commit
        // while holding the lock that commit needs, stalling both for half a second.
        native = await ribbonProxyOnMain(after: pause) { MotionSignpost.cause("poll") { ribbonProxyNativeFrames(polled) } }
        guard RibbonProxyStore.shared.currentMotion(display) == token else { return }
        pause = pause == 0 ? 8 : 16
        let allCleared = leaving.allSatisfy(cleared)
        if ribbonProxyLanded(native: native, targets: expected), allCleared {
          landed = true; break
        }
        // An app clamping to its own min/max size (e.g. Safari 504 pt) is already in place:
        // once its frame stays stable for ~40 ms at the target position, land without a 900 ms stall.
        if allCleared, ribbonProxyPositioned(native: native, targets: expected, starts: startFrames) {
          let now = CACurrentMediaTime()
          if stableNative == native {
            if now - stableSince >= 0.04 {
              landed = true; break
            }
          } else {
            stableNative = native
            stableSince = now
          }
        } else {
          stableNative = nil
        }
      }
      var finished = landed
      if landed { RibbonProxyStore.shared.learnSettles(targets: requested, native: native) }
      guard RibbonProxyStore.shared.currentMotion(display) == token else { return }
      // A slow app has not moved its window yet (arriving or leaving): lifting would
      // show it sliding into place later, so the overlay keeps covering it alone, over
      // where it is and where it goes, until it gets there.
      // Position only: an app refusing the asked size is in place, not late.
      func arrived(_ id: WindowID) -> Bool {
        guard let target = expected[id] else { return cleared(id) }
        return native[id].map { abs($0.x - target.x) < 3 && abs($0.y - target.y) < 12 } ?? true
      }
      let late = Set(expected.keys).union(leaving).filter { !arrived($0) }
      if !landed, !late.isEmpty {
        let covered = late.compactMap { native[$0] } + late.compactMap { expected[$0] }
        NavigationActor.enqueue { presenter.cover(covered, generation: token) }
        let coverDeadline = CACurrentMediaTime() + 2
        while CACurrentMediaTime() < coverDeadline, !late.allSatisfy(arrived) {
          let frames = await ribbonProxyOnMain(after: 16) { MotionSignpost.cause("poll") { ribbonProxyNativeFrames(late) } }
          guard RibbonProxyStore.shared.currentMotion(display) == token else { return }
          for id in late { native[id] = frames[id] }
        }
        finished = late.allSatisfy(arrived)
        ribbonProxyLogger.notice("landing-cover ids=\(late.map(\.rawValue), privacy: .public) arrived=\(finished)")
      }
      if !finished {
        // Placed but not at the asked size: the app's own limit, landed from now on.
        let placed = requested.filter { id, _ in
          native[id].flatMap { frame in expected[id].map { abs(frame.x - $0.x) < 3 && abs(frame.y - $0.y) < 12 } } == true
        }
        RibbonProxyStore.shared.learnSettles(targets: placed, native: native)
        let late = expected.filter { id, target in !ribbonProxyLanded(native: native.filter { $0.key == id }, targets: [id: target]) }
          .map(\.key) + leaving.filter { !cleared($0) }
        let detail = late.map { id in
          let n = native[id].map { "\(Int($0.x)),\(Int($0.y)),\(Int($0.width))x\(Int($0.height))" } ?? "none"
          let t = expected[id].map { "\(Int($0.x)),\(Int($0.y)),\(Int($0.width))x\(Int($0.height))" } ?? "offscreen"
          return "\(id.rawValue):\(n)->\(t)"
        }
        ribbonProxyLogger.notice("landing-timeout late=\(detail, privacy: .public)")
      }
      // A closed window macOS still animates out would show when the overlay lifts.
      if !closed.isEmpty {
        let closedNumbers = closed.compactMap { CGWindowID(exactly: $0.rawValue) }
        let closingDeadline = CACurrentMediaTime() + 0.3
        while CACurrentMediaTime() < closingDeadline, await MainActor.run(body: {
          ribbonProxyWindowDescriptions(closedNumbers).contains { ($0[kCGWindowIsOnscreen as String] as? Bool) == true }
        }) {
          try? await Task.sleep(for: .milliseconds(16))
          guard RibbonProxyStore.shared.currentMotion(display) == token else { return }
        }
        let onScreen = await MainActor.run { ribbonProxyOnScreenWindows() }
        RibbonProxyStore.shared.onScreen = onScreen
        let stray = onScreen.filter {
          $0.layer == 0 && $0.processID != getpid() && !drawn.contains($0.id)
            && windowProxyVisibleOverlap($0.frame, area) > 2
        }
        if !stray.isEmpty {
          ribbonProxyLogger.notice("landing-stray ids=\(stray.map(\.id.rawValue), privacy: .public)")
        }
      }
      let observed = native
      NavigationActor.enqueue {
        // Waited for (and covered) once: a window that never leaves must not hold
        // every later landing.
        presenter.unsettledLeaving.subtract(leaving)
        presenter.landedNative = observed
        presenter.land(token, timedOut: !finished)
      }
    }
    return true
  }

  /// Launches the geometry spring and 1:1 `fresh` crossfade on the exact same frame once the
  /// resized app has painted its new layout (or the 130 ms wait cap elapsed), matching Niri's single-beat resize.
  private func launchDeferredResize(_ token: UInt64, moves: [(id: WindowID, from: CGRect, to: CGRect)],
    spring: AnimationConfig, waitedMS: Int, painted: Set<WindowID>, pendingRecapture: [RibbonProxyWindow]) {
    guard generation == token, presenting else { return }
    let start = CACurrentMediaTime()
    var dissolved = 0
    CATransaction.begin(); CATransaction.setDisableActions(true)
    for move in moves {
      guard let layer = windowLayers[move.id] else { continue }
      let launched = ribbonProxyMove(layer, from: move.from, to: move.to, spring: spring, at: start)
      slides[move.id] = (move.from, move.to, start, launched.position, launched.size)
      let starts = Dictionary(sublayerFrames(layer, size: move.from.size).map { (ObjectIdentifier($0.0), $0.1) }) { a, _ in a }
      for (sublayer, end) in sublayerFrames(layer, size: move.to.size) {
        ribbonProxyMove(sublayer, from: starts[ObjectIdentifier(sublayer)] ?? end, to: end, spring: spring, at: start)
      }
      if painted.contains(move.id), resizingIDs.contains(move.id),
        let picture = WindowCaptureStore.shared.picture(move.id),
        picture.capturedAt > veiledSince,
        let fresh = layer.sublayers?.first(where: { $0.name == "fresh" }) {
        fresh.setWindowCorners(ribbonProxyCorners(layer))
        fresh.contentsGravity = .topLeft
        fresh.contents = picture.contents
        fresh.contentsScale = picture.pixelScale
        fresh.backgroundColor = ribbonProxyEdgeFill(picture, covering: move.to.size)
        fresh.isHidden = false
        fresh.opacity = 1
        let dissolve = CABasicAnimation(keyPath: "opacity")
        dissolve.fromValue = Float(0); dissolve.toValue = Float(1)
        dissolve.duration = 0.11
        dissolve.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ribbonProxyStartNow(dissolve, on: fresh, key: "fresh-dissolve", at: start)
        resizingIDs.remove(move.id)
        dissolved += 1
      }
    }
    ribbonProxyCommit(#line)
    if !pendingRecapture.isEmpty {
      Task { [weak self] in
        for delay in [65, 70] {
          try? await Task.sleep(for: .milliseconds(delay))
          guard let self, generation == token, !resizingIDs.isEmpty else { return }
          pendingRecapture.filter { self.resizingIDs.contains($0.id) }.forEach(ribbonProxyCaptureNow)
        }
      }
    }
    ribbonProxyLogger.notice("resize-launch waitedMs=\(waitedMS) painted=\(painted.count)/\(painted.count + pendingRecapture.count) dissolved=\(dissolved)")
  }

  /// The new windows are drawn at their slot's size, or their apps took too long: they open now.
  private func revealOpenings(_ token: UInt64, late: Set<WindowID>) {
    guard generation == token, presenting else { return }
    let opened = Set(openings.keys)
    openings = [:]
    open(opened)
    refreshing.formUnion(late.intersection(opened))
  }

  private func open(_ opened: Set<WindowID>) {
    let start = CACurrentMediaTime()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    for id in opened {
      guard let layer = windowLayers[id] else { continue }
      if let picture = WindowCaptureStore.shared.picture(id) {
        for sublayer in layer.sublayers ?? [] {
          if sublayer.name == "content" { show(picture, in: sublayer) }
          if sublayer.name == "icon" { sublayer.opacity = 0 }
          if sublayer.name == "shadow" { sublayer.isHidden = !picture.hasOpaqueInterior }
        }
        veiled.remove(id)
        // A slow app's window shows as it is, then dissolves into the slot-sized one.
        if !ribbonProxyPictureMatches(captured: picture.size, native: Rect(x: 0, y: 0,
          width: layer.bounds.width, height: layer.bounds.height)) { refreshing.insert(id) }
      }
      layer.opacity = 1
      ribbonProxyOpen(layer, at: start)
    }
    ribbonProxyCommit(#line)
  }

  /// The spring has stopped: a still overlay costs the compositor nothing, so reads and
  /// captures (a close, a new window) no longer wait for slow apps to land.
  private func stopped(_ token: UInt64) {
    guard generation == token, presenting, drag == .idle else { return }
    springStopped = true
    MotionSignpost.end("ribbon", UInt64(display))
    stopMoving()
  }

  private func stopMoving() {
    store.setMoving(false, display)
  }

  /// Freezes the screen as it is when an app creates a window: macOS's own placement
  /// never shows, and the window then opens in its slot, as in Niri.
  func hold(windows: [RibbonProxyWindow], viewport: Rect, generation submission: UInt64,
    processID: Int32, opening: CGWindowID? = nil, picturedSince: TimeInterval = 0, selectedWindowID: WindowID?, managedWindowIDs: Set<WindowID>,
    borderWindowIDs: Set<WindowID>) {
    // The still windows must look unchanged: a missing picture flashes an icon, a
    // stand-in a blurred card under it. An old picture still holds: after a pause the
    // screen rarely changed, and it is recaptured at once and dissolves into the new one,
    // where refusing showed macOS's own placement instead.
    let now = CACurrentMediaTime()
    guard windows.allSatisfy({ window in
      WindowCaptureStore.shared.picture(window.id).map { $0.capturedAt >= picturedSince } != false
    }) else { return ribbonProxyLogger.notice("open-hold-refused pid=\(processID) outdated") }
    let unsharp = windows.filter { window in
      WindowCaptureStore.shared.picture(window.id).map {
        ribbonProxyPictureShowsWindow(captured: $0.size, reduced: $0.isReduced, native: window.to)
      } != true
    }
    guard !presenting, drag == .idle, unsharp.isEmpty else {
      // The overlay already covers the screen: it must not lift before the layout opens
      // the window, or macOS's own placement shows.
      if presenting, drag == .idle {
        holdStart = now; holdUntil = max(holdUntil, now + 0.5)
      }
      let why = unsharp.map { window -> String in
        let picture = WindowCaptureStore.shared.picture(window.id)
        let captured = picture.map { "\(Int($0.size.width))x\(Int($0.size.height))\($0.isReduced ? " reduced" : "")" } ?? "none"
        return "\(window.id.rawValue):\(captured)->\(Int(window.to.width))x\(Int(window.to.height))"
      }
      return ribbonProxyLogger.notice("open-hold-refused pid=\(processID) presenting=\(self.presenting) unsharp=\(why, privacy: .public)")
    }
    // Too late to hide macOS's placement: a still screen without the window would blink it out
    // until its layout. Left in view, it grows into its slot from there.
    if let opening, ribbonProxyWindowDescriptions([opening]).contains(where: {
      ($0[kCGWindowIsOnscreen as String] as? Bool) == true && $0.cgWindowAlpha > 0.01
    }) {
      return ribbonProxyLogger.notice("open-hold-late pid=\(processID)")
    }
    guard begin(windows: windows, viewport: viewport, generation: submission, nativeTargets: [:],
      duration: ribbonProxySpringDuration, selectedWindowID: selectedWindowID, holds: true,
      managedWindowIDs: managedWindowIDs, borderWindowIDs: borderWindowIDs) else { return }
    let aged = windows.filter { window in
      WindowCaptureStore.shared.picture(window.id).map { now - $0.capturedAt > ribbonProxyPictureFreshness } == true
    }
    // A picture older than the last input may show content the user has since scrolled.
    let oldest = windows.compactMap { WindowCaptureStore.shared.picture($0.id).map { now - $0.capturedAt } }.max() ?? 0
    aged.forEach(ribbonProxyCaptureNow)
    let input = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    ribbonProxyLogger.notice("open-hold pid=\(processID) recaptured=\(aged.count) oldestPicture=\(oldest, format: .fixed(precision: 2))s lastInput=\(input, format: .fixed(precision: 2))s")
  }

  /// Nothing behind the overlay shows: not while it fades out, nor lifted around slow windows.
  var coversScreen: Bool { presenting && layers?.backing.isHidden == false }

  /// Drawn still and opaque, waiting for a layout; false once it fades out.
  var isHolding: Bool { presenting && holdUntil > CACurrentMediaTime() && layers.map { $0.root.opacity > 0 } == true }

  /// The held window is not one the ribbon opens (a dialog, a native tab): the screen
  /// moves again now. A layout that already took over the hold is left alone.
  func releaseHold() {
    guard presenting, holdUntil > 0 else { return }
    holdUntil = 0
    guard let pending = holdRelease else { return }
    pending.cancel(); holdRelease = nil
    land(generation, timedOut: false)
  }

  /// The held window opens a column, but its app is slow to expose it (Finder): the screen
  /// stays held until the layout opens it in its slot, rather than showing macOS's placement.
  /// At most 1.2 s after the hold began, so a window never opened cannot freeze the screen.
  func extendHold(to seconds: CFTimeInterval) {
    let until = holdStart + min(seconds, 1.2)
    guard presenting, holdUntil > 0, holdUntil < until else { return }
    holdUntil = until
    ribbonProxyLogger.notice("open-hold-extended s=\(seconds)")
  }

  /// Lifts the overlay everywhere but over `frames` (native, slow apps' outgoing windows).
  func cover(_ frames: [Rect], generation token: UInt64) {
    guard generation == token, presenting, let layers else { return }
    let path = CGMutablePath()
    for frame in frames { path.addRect(local(frame, layers.area)) }
    let mask = CAShapeLayer()
    mask.frame = layers.root.bounds; mask.path = path
    CATransaction.begin(); CATransaction.setDisableActions(true)
    layers.root.mask = mask
    layers.backing.isHidden = true
    ribbonProxyCommit(#line)
  }

  private func land(_ token: UInt64, timedOut: Bool) {
    guard generation == token, presenting else { return }
    let held = holdUntil - CACurrentMediaTime()
    if held > 0 {
      // No layout opened the window (a dialog, a floating panel): the hold lifts alone.
      holdRelease = Task { [weak self] in
        try? await Task.sleep(for: .seconds(held))
        guard !Task.isCancelled else { return }
        self?.land(token, timedOut: timedOut)
      }
      return
    }
    holdRelease = nil
    if timedOut { lastFallback = "landing-timeout" }
    // The carried window and the reflowed neighbours stay on the overlay until the
    // drop layout (or its timeout) takes over.
    guard drag == .idle else { return }
    // Only extend the landing dissolve when a resized window never got its mid-motion fresh capture.
    let hasUnrefreshedResize = !resizingIDs.isEmpty || (hasResizedVisible && landedRefresh.contains { window in
      window.distance == 0 && WindowCaptureStore.shared.picture(window.id).map {
        !ribbonProxyPictureMatches(captured: $0.size, native: window.frame)
      } == true
    })
    // A picture that came with the landing is drawn first: the fills below are taken from it, and a card still
    // waiting to show it went clear, onto the desktop.
    picturesArrived()
    // Always a cross-fade, never a cut: stale or resized pictures dissolve smoothly
    // directly into the live windows already in place below, without stalling to recapture.
    if let layers {
      generation &+= 1
      let fadeToken = generation
      let duration = ribbonProxyLandingFadeDuration(veiled: !veiled.isEmpty, resized: hasUnrefreshedResize)
      let easing: CAMediaTimingFunctionName = veiled.isEmpty ? .easeOut : .easeInEaseOut
      CATransaction.begin(); CATransaction.setDisableActions(true)
      // Landing tolerates a few points (an app's own clamp or rounding): the pictures
      // glide onto the real windows over the exact fade duration, so nothing shifts in the dissolve.
      for (id, layer) in windowLayers {
        guard !layer.isCropped, let native = landedNative[id] else { continue }
        let to = local(native, layers.area), from = layer.frame
        guard from != to, abs(to.minX - from.minX) < 40, abs(to.minY - from.minY) < 40,
          abs(to.width - from.width) < 40, abs(to.height - from.height) < 40 else { continue }
        let starts = Dictionary(sublayerFrames(layer, size: from.size).map { (ObjectIdentifier($0.0), $0.1) }) { a, _ in a }
        ribbonProxyGlide(layer, from: from, to: to, duration: duration, timing: easing)
        if let content = layer.sublayers?.first(where: { $0.name == "content" }), content.contents != nil,
          let picture = WindowCaptureStore.shared.picture(id) {
          content.backgroundColor = ribbonProxyEdgeFill(picture, drawn: ribbonProxyDrawnSize(content), covering: CGSize(
            width: max(from.width, to.width), height: max(from.height, to.height)))
        }
        for (sublayer, end) in sublayerFrames(layer, size: to.size) {
          ribbonProxyGlide(sublayer, from: starts[ObjectIdentifier(sublayer)] ?? end, to: end,
            duration: duration, timing: easing)
        }
      }
      ribbonProxyLogger.notice("fade ms=\(Int((CACurrentMediaTime() - self.veiledSince) * 1_000))")
      ribbonProxyCommit(#line)
      // The real rings and dims come back under the cards. The focused ring waits for native
      // focus, so the cards stay until it shows: fading first left it without a ring, and an
      // arriving window without its dim flashed bright.
      borderRestore?.cancel(); borderRestore = nil
      if bordersHidden {
        bordersHidden = false
        Self.setBordersHidden?(display, [], hiddenBorderIDs.intersection(departingIDs), remainingIDs)
      }
      // The ribbon is still: border tracking goes back to full rate.
      stopMoving()
      let ringID = selectedID.flatMap { id in
        windowLayers[id]?.sublayers?.contains { $0.name == "border" && !$0.isHidden } == true ? id : nil
      }
      let nativeBordersShown = Self.nativeBordersShown
      let dimmed = (borderStyle?.inactiveDim ?? 0) > 0
        ? remainingIDs.subtracting([Self.dimFocus.current].compactMap { $0 }).subtracting(Self.undimmedWindowIDs) : []
      Task {
        if ParkingCoverManager.coversNow.load(ordering: .relaxed) { await ParkingCoverManager.shared.settle() }
        if ringID != nil || !dimmed.isEmpty, let nativeBordersShown {
          // shortcut: a slow app's focus beyond 300 ms still leaves a short gap.
          let held = CACurrentMediaTime(), deadline = held + 0.3
          var bordersReady = false, pause = 0
          while generation == fadeToken, CACurrentMediaTime() < deadline {
            if await nativeBordersShown(ringID, dimmed, pause) {
              bordersReady = true
              break
            }
            pause = 8
          }
          guard generation == fadeToken else { return }
          ribbonProxyLogger.notice("ring-handoff ms=\(Int((CACurrentMediaTime() - held) * 1_000))")
          let screen = RibbonProxyStore.shared.allScreens.first { $0.displayID == display }
          // Committed borders can take two refreshes to reach the screen.
          let delay = bordersReady ? screen.map { min(2 * $0.frameInterval, 0.04) } ?? 0.04 : 0.04
          try? await Task.sleep(for: .seconds(delay))
        }
        // A window opening during the handoff: lifting now would show macOS's placement.
        while generation == fadeToken, holdUntil > CACurrentMediaTime() {
          try? await Task.sleep(for: .milliseconds(8))
        }
        guard generation == fadeToken, let layers = self.layers else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // The cards fade over the real windows: each dims as the desktop now does, so a card
        // styled for a superseded selection cannot leave the focused window dark.
        let focused = Self.dimFocus.current, inactiveDim = self.borderStyle?.inactiveDim ?? 0
        for (id, layer) in self.windowLayers {
          guard let dim = layer.sublayers?.first(where: { $0.name == "dim" }) else { continue }
          let shown = (dim.presentation() ?? dim).opacity
          let target = id == focused || Self.undimmedWindowIDs.contains(id) ? 0 : inactiveDim
          dim.removeAllAnimations()
          dim.opacity = target
          // Glides with the dissolve: a snap right before it showed as a flash.
          guard abs(shown - target) > 0.001 else { continue }
          let glide = CABasicAnimation(keyPath: "opacity")
          glide.fromValue = shown; glide.toValue = target; glide.duration = duration
          glide.timingFunction = CAMediaTimingFunction(name: easing)
          ribbonProxyStartNow(glide, on: dim, key: "dim")
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0; fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: easing)
        layers.root.opacity = 0
        layers.root.allowsGroupOpacity = true
        layers.backing.isHidden = true
        fade.preferredFrameRateRange = ribbonProxyFrameRateRange(for: layers.root)
        fade.beginTime = layers.root.convertTime(CACurrentMediaTime(), from: nil)
        layers.root.add(fade, forKey: "fade")
        ribbonProxyCommit(#line)
        MotionSignpost.begin("ribbon", UInt64(display))
        try? await Task.sleep(for: .milliseconds(Int(duration * 1_000) + 10))
        guard generation == fadeToken else { return }
        cancel("landed")
      }
    } else {
      cancel()
    }
    let windows = landedRefresh, stills = stills, display = display
    DispatchQueue.main.async {
      WindowCaptureCache.shared.noteWindows(windows, on: display, afterLanding: true)
      WindowCaptureCache.shared.noteStills(stills)
    }
  }

  /// Late pictures fade in over the cards of a running motion.
  func picturesArrived() {
    guard presenting else { return }
    let pictured = unopened.filter { WindowCaptureStore.shared.picture($0) != nil }
    if !pictured.isEmpty {
      unopened.subtract(pictured)
      open(pictured)
    }
    // Restored stand-ins sharpen in place, without a dissolve.
    CATransaction.begin(); CATransaction.setDisableActions(true)
    for id in standIns {
      guard let layer = windowLayers[id], let picture = WindowCaptureStore.shared.picture(id), !picture.isReduced,
        let content = layer.sublayers?.first(where: { $0.name == "content" }) else { continue }
      show(picture, in: content)
      standIns.remove(id)
    }
    CATransaction.commit()
    // Resized windows dissolve into their newly reflowed layout mid-motion, inside the
    // animating rounded frame, so no flat edge fill lingers until landing.
    for id in resizingIDs {
      guard let layer = windowLayers[id], let picture = WindowCaptureStore.shared.picture(id),
        picture.capturedAt > veiledSince,
        let content = layer.sublayers?.first(where: { $0.name == "content" })
      else { continue }
      let slot = layer.bounds.size
      // Wait until the app actually redrew at a different size (or matches its target slot).
      let matchesSlot = abs(picture.size.width - slot.width) < 3 && abs(picture.size.height - slot.height) < 3
      let old = ribbonProxyDrawnSize(content) ?? .zero
      let ready: Bool
      if CFGetTypeID(picture.contents) == CGImage.typeID {
        ready = ribbonProxyResizeCommitReady(picture.contents as! CGImage,
          from: old, to: slot, scale: picture.pixelScale)
      } else {
        ready = matchesSlot || abs(picture.size.width - old.width) >= 2 || abs(picture.size.height - old.height) >= 2
      }
      guard ready else { continue }
      show(picture, in: content, dissolve: 0.13)
      if matchesSlot { resizingIDs.remove(id) }
    }
    let workedIn = CACurrentMediaTime() - Self.dimFocusChangedAt < 0.5 ? Self.dimFocus.previous : Self.dimFocus.current
    // A fresh picture lifts the veil and icon in one smooth dissolve.
    CATransaction.begin(); CATransaction.setAnimationDuration(0.22)
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
    for id in veiled.union(refreshing) {
      guard let layer = windowLayers[id], let picture = WindowCaptureStore.shared.picture(id),
        picture.capturedAt > veiledSince else { continue }
      for sublayer in layer.sublayers ?? [] {
        switch sublayer.name {
        case "content":
          // In the first frames a cut passes for the departure, where a dissolve would keep the text typed in view. In
          // another window it flashes the title bar.
          let departs = id == workedIn && !veiled.contains(id) && CACurrentMediaTime() - veiledSince < 0.1
          show(picture, in: sublayer, dissolve: departs ? nil : 0.22)
        case "icon": sublayer.opacity = 0
        default: break
        }
      }
      // A capture taken before the app redrew at its slot size is shown, and the next one awaited.
      let slot = layer.bounds.size
      if abs(picture.size.width - slot.width) < 3, abs(picture.size.height - slot.height) < 3 {
        refreshing.remove(id)
      }
      guard veiled.remove(id) != nil else { continue }
      ribbonProxyLogger.notice("veil-lift id=\(id.rawValue) ms=\(Int((CACurrentMediaTime() - self.veiledSince) * 1_000))")
    }
    CATransaction.commit()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    for (id, layer) in windowLayers {
      guard let content = layer.sublayers?.first(where: { $0.name == "content" }),
        content.contents == nil, let picture = WindowCaptureStore.shared.picture(id) else { continue }
      show(picture, in: content, dissolve: 0.18)
    }
    ribbonProxyCommit(#line)
  }

  /// Dissolves the whole card, its fill included, into the new picture. Animating `contents` alone faded
  /// the fill out while the picture was still see-through (the desktop showed), cut from an empty card
  /// to its picture, and drew the outgoing picture at the incoming pixel scale.
  func show(_ picture: WindowPicture, in content: CALayer, dissolve: CFTimeInterval? = nil) {
    CATransaction.begin(); CATransaction.setDisableActions(true)
    if let dissolve {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = dissolve
      fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      ribbonProxyStartNow(fade, on: content, key: kCATransition)
    }
    content.contents = picture.contents
    content.contentsScale = picture.pixelScale
    let shown = (content.presentation() ?? content).bounds.size
    content.backgroundColor = ribbonProxyEdgeFill(picture, covering: CGSize(
      width: max(shown.width, content.bounds.width), height: max(shown.height, content.bounds.height)))
    // A slot-sized picture arriving while the window still grows is cropped by it.
    if picture.needsCornerClip || content.superlayer.map({ !ribbonProxyCorners($0).areEven }) == true
      || picture.size.width > min(shown.width, content.bounds.width) + 0.5
      || picture.size.height > min(shown.height, content.bounds.height) + 0.5 {
      content.masksToBounds = true
    }
    CATransaction.commit()
  }

  /// Whether a newer layout moves windows the running motion is still carrying.
  func isRetargeted(by assignments: [FrameAssignment], generation submission: UInt64) -> Bool {
    // Only x: native clamping makes the logical vertical extent differ by design.
    presenting && submission > presentedSubmission && assignments.contains { assignment in
      requestedTargets[assignment.windowID].map { abs($0.x - assignment.frame.x) >= 3 } ?? false
    }
  }

  func supersedeIfTargetsChanged(_ assignments: [FrameAssignment], generation submission: UInt64) {
    if isRetargeted(by: assignments, generation: submission) { cancel("superseded") }
  }

  /// A click interrupts the motion: the pictures fade over the windows already in place.
  func cancelFading() {
    guard presenting, let layers else { return cancel("click") }
    generation &+= 1
    let token = generation
    CATransaction.begin(); CATransaction.setDisableActions(true)
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = (layers.root.presentation() ?? layers.root).opacity
    fade.duration = ribbonProxyClickFadeDuration
    fade.preferredFrameRateRange = ribbonProxyFrameRateRange(for: layers.root)
    layers.root.opacity = 0
    layers.root.allowsGroupOpacity = true
    layers.backing.isHidden = true
    // Under begin()'s key: a motion starting during this fade removes it.
    layers.root.add(fade, forKey: "fade")
    ribbonProxyCommit(#line)
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(ribbonProxyClickFadeDuration))
      guard let self, generation == token else { return }
      cancel("click")
    }
  }

  func cancel(_ reason: String = "external") {
    generation &+= 1
    holdUntil = 0
    expectedTargets = [:]; requestedTargets = [:]
    releasePointerTrack()
    drag = .idle; panRelease = nil; ownSlot = nil; previewSlot = nil; previewHint = nil; hasResizedVisible = false; resizingIDs = []; veiled = []; refreshing = []; openings = [:]; unopened = []; standIns = []
    removeRejection()
    guard presenting, let layers else { return }
    removePlaceholder()
    if reason != "landed" { ribbonProxyLogger.notice("cancel \(reason, privacy: .public)") }
    presenting = false
    MotionSignpost.end("ribbon", UInt64(display))
    springStopped = true
    stopMoving()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    layers.root.isHidden = true; layers.backing.isHidden = true
    layers.root.mask = nil
    // The next motion styles fresh layers: kept ones pinned pictures the store had let go.
    for layer in windowLayers.values { layer.removeFromSuperlayer() }
    windowLayers = [:]
    closingCards.forEach { $0.removeFromSuperlayer() }
    closingCards = []
    pinCovers.forEach { $0.removeFromSuperlayer() }
    pinCovers = []
    ribbonProxyCommit(#line)
    // Held, the modifier may send the next step.
    if Self.modifierHeld { warm() }
    // Rapid navigation keeps borders hidden instead of toggling them per step.
    // A click ended the motion: its window's ring shows at once.
    let restoreDelay = reason == "click" ? 0 : 250
    borderRestore = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(restoreDelay)) } catch { return }
      guard let self, !presenting, bordersHidden else { return }
      bordersHidden = false; setBordersHidden(false); borderRestore = nil
    }
  }

  /// Holds the pointer's window (a carry or a stretch), not a preview of another display's.
  var isCarrying: Bool {
    if case .hosting = drag { return false }
    return drag.heldWindowID != nil
  }
  var hostedWindowID: WindowID? {
    if case .hosting(let id) = drag { return id }
    return nil
  }

  /// A tiled window started moving under the pointer: from here its proxy follows the
  /// pointer on the overlay, lifted, while the native window moves unseen below.
  func carry(_ id: WindowID, stretches: Bool, widths: ClosedRange<Double> = 240...Double.infinity,
    pin: PinnedColumnReach? = nil, haptics: Bool = false,
    windows: [RibbonProxyWindow], viewport: Rect, slot: Rect?, grab: (x: Double, y: Double)? = nil,
    generation submission: UInt64) {
    guard case .idle = drag, begin(windows: windows, viewport: viewport, generation: submission,
      nativeTargets: [:], duration: ribbonProxySpringDuration, selectedWindowID: id,
      keepsOffscreen: true, held: true, carriedWindowID: id)
    else { return }
    // Still in the motion's transaction, with actions off: the lift lands in its one commit.
    guard let layer = windowLayers[id], let layers else { return ribbonProxyCommit(#line) }
    if stretches {
      drag = .stretching(id)
      layer.zPosition = 200_000
      // The picture keeps its start width: narrowed, it spilled into the gap.
      layer.sublayers?.first { $0.name == "content" }?.masksToBounds = true
      let cover = pin.flatMap { pin in
        coverPins(ribbonProxyPinsBeside(windows, resized: id, slot: slot, pin: pin), in: layers)
          .first { pin.edge.isLeft ? $0.span.lowerBound == 0 : $0.span.upperBound == $0.bounds.width }
      }
      ribbonProxyCommit(#line)
      if let held = windows.first(where: { $0.id == id }) {
        let base = slot ?? held.to
        let picture = WindowCaptureStore.shared.picture(id)
        var siblings: [RibbonProxyStretchSibling] = []
        var ribbon: [(CALayer, Rect)] = []
        var yielding: [(pin: ColumnPin, window: RibbonProxyStretchSibling)] = []
        func sibling(_ window: RibbonProxyWindow, _ layer: CALayer) -> RibbonProxyStretchSibling {
          layer.sublayers?.first { $0.name == "content" }?.masksToBounds = true
          let picture = WindowCaptureStore.shared.picture(window.id)
          return RibbonProxyStretchSibling(layer: layer, base: window.to, pictureSize: picture?.size ?? .zero,
            edgeColor: picture?.edge ?? CGColor(gray: 0.16, alpha: 1))
        }
        for window in windows where window.id != id {
          guard let neighborLayer = windowLayers[window.id] else { continue }
          if !window.floats && window.pinned == held.pinned
            && abs(window.to.x - base.x) < 1 && abs(window.to.width - base.width) < 1 {
            siblings.append(sibling(window, neighborLayer))
          } else if !window.pinned {
            ribbon.append((neighborLayer, window.to))
          } else if let place = pin?.yieldingPin(of: window.id) {
            yielding.append((place, sibling(window, neighborLayer)))
          }
        }
        // Without a picture, the grey card `style` draws.
        RibbonProxyPointerTrack.shared.set(.stretch(RibbonProxyStretch(
          // Its ribbon place: a fast drag has resized the native window before the overlay starts.
          id: id, layer: layer, area: layers.area, base: base, widths: widths,
          siblings: siblings, ribbon: ribbon, pin: pin, yielding: yielding, cover: cover,
          borderStyle: borderStyle, pictureSize: picture?.size ?? .zero,
          edgeColor: picture?.edge ?? CGColor(gray: 0.16, alpha: 1), haptics: haptics)), display: display)
      }
      ribbonProxyLogger.notice("stretch id=\(id.rawValue)")
      return
    }
    drag = .carrying(id)
    ribbonProxyLogger.notice("carry id=\(id.rawValue)")
    layer.zPosition = 200_000
    // Lifted by its shadow only: scaling the picture made the edges jump on grab.
    if let shadow = layer.sublayers?.first(where: { $0.name == "shadow" }) {
      shadow.opacity = 1
      let lift = CABasicAnimation(keyPath: "opacity")
      lift.fromValue = ribbonProxyRestingShadowOpacity; lift.toValue = 1; lift.duration = 0.18
      ribbonProxyStartNow(lift, on: shadow)
    }
    ownSlot = slot; previewSlot = nil; previewHint = nil
    showSlot(in: layers)
    ribbonProxyCommit(#line)
    // The overlay's y grows upward.
    RibbonProxyPointerTrack.shared.set(.carry(id: id, layer: layer, area: layers.area,
      grab: grab.map { CGPoint(x: $0.x, y: -$0.y) }), display: display)
  }

  /// Hands this display's ribbon to a scroll gesture: it follows the fingers on the
  /// overlay at each display refresh, while no native window moves. `ribbon` are the
  /// windows on the strip; the others stay still. Returns how far right of its resting
  /// place the ribbon is drawn (a motion still running), nil when the overlay cannot draw.
  func pan(_ id: UInt64, windows: [RibbonProxyWindow], ribbon: Set<WindowID>, vertical: Bool,
    viewport: Rect, generation submission: UInt64, selectedWindowID: WindowID?, scale: Double,
    bounds: ClosedRange<Double>, dimension: Double, stiffness: Double) -> Double? {
    guard case .idle = drag else { return nil }
    let drawn = presenting ? windowLayers.mapValues(\.drawnFrame) : [:]
    let now = CACurrentMediaTime(), running = activeSpring
    let velocities = presenting ? slides.mapValues { slide in
      ribbonProxySpringVelocity(from: CGPoint(x: slide.from.midX, y: slide.from.midY),
        to: CGPoint(x: slide.to.midX, y: slide.to.midY), elapsed: now - slide.start,
        velocity: slide.positionVelocity, spring: running)
    } : [:]
    guard begin(windows: windows, viewport: viewport, generation: submission, nativeTargets: [:],
      duration: ribbonProxySpringDuration, selectedWindowID: selectedWindowID, keepsOffscreen: true, held: true)
    else { return nil }
    guard let layers else { ribbonProxyCommit(#line); return nil }
    drag = .panning
    if vertical {
      let leaving = Set(windows.filter { $0.pinned && ribbon.contains($0.id) }.map(\.id))
      coverPins(windows.filter { !leaving.contains($0.id) }, in: layers)
      clipStrip(windows, under: leaving, in: layers)
    }
    var rests: [(CALayer, CGPoint)] = []
    // A motion still running continues from where it is drawn: along the gesture's axis the
    // strip moves as one, across it each window finishes its own way.
    var offsets: [(id: WindowID, layer: CALayer, offset: CGPoint)] = []
    for window in windows where ribbon.contains(window.id) {
      guard let layer = windowLayers[window.id] else { continue }
      let rest: CGRect = local(window.to, layers.area)
      rests.append((layer, CGPoint(x: rest.midX, y: rest.midY)))
      guard let frame = drawn[window.id], ribbonProxyShows(frame, in: layers.root.bounds) else { continue }
      offsets.append((window.id, layer, CGPoint(x: frame.midX - rest.midX, y: frame.midY - rest.midY)))
    }
    let leader = (offsets.first { $0.id == selectedWindowID } ?? offsets.first)?.offset ?? .zero
    let shift = Double(vertical ? -leader.y : leader.x)
    panAnchor = rests.first.map { (layer: $0.0, rest: $0.1) }
    RibbonProxyPointerTrack.shared.set(.pan(RibbonProxyPan(id: id, area: layers.area, ribbon: rests,
      vertical: vertical, start: shift, scale: scale, bounds: ribbonPanBounds(bounds, start: shift),
      dimension: dimension, stiffness: stiffness)), display: display)
    // Placed now, in the motion's own commit: the first display refresh may come after the
    // spring begin() started.
    RibbonProxyPointerTrack.shared.move(to: .zero)
    for (id, layer, offset) in offsets {
      ribbonProxyDrift(layer, from: vertical ? CGPoint(x: offset.x, y: 0) : CGPoint(x: 0, y: offset.y),
        velocity: velocities[id] ?? .zero)
    }
    ribbonProxyCommit(#line)
    ribbonProxyLogger.notice("pan id=\(id) shift=\(Int(shift))")
    return shift
  }

  /// The fingers lifted: the next layout settles the ribbon from where it is drawn, at
  /// `velocity` points per second (global coordinates). Without one soon, the overlay lifts.
  func endPan(velocity: Double, vertical: Bool) {
    guard drag == .panning else { return }
    panReturn = panAnchor.map { anchor in
      let drawn = (anchor.layer.presentation() ?? anchor.layer).position
      return CGPoint(x: anchor.rest.x - drawn.x, y: anchor.rest.y - drawn.y)
    } ?? .zero
    releasePointerTrack()
    drag = .idle
    panRelease = vertical ? CGPoint(x: 0, y: -velocity) : CGPoint(x: velocity, y: 0)
    let token = generation
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard let self, generation == token, panRelease != nil else { return }
      panRelease = nil
      cancel("pan-unsettled")
    }
  }

  /// Another display's carried window entered this one: this ribbon goes on the overlay
  /// to preview the drop, and a copy of the carried proxy follows the pointer here too,
  /// above the native window hidden below. `windows` include the carried one.
  func host(_ id: WindowID, windows: [RibbonProxyWindow], viewport: Rect,
    generation submission: UInt64) -> Bool {
    guard case .idle = drag, begin(windows: windows, viewport: viewport, generation: submission,
      nativeTargets: [:], duration: ribbonProxySpringDuration, selectedWindowID: id,
      keepsOffscreen: true, held: true, carriedWindowID: id)
    else { return false }
    guard let layer = windowLayers[id], let layers else { ribbonProxyCommit(#line); return false }
    drag = .hosting(id)
    ownSlot = nil; previewSlot = nil; previewHint = nil
    ribbonProxyLogger.notice("host id=\(id.rawValue)")
    layer.zPosition = 200_000
    layer.sublayers?.first { $0.name == "shadow" }?.opacity = 1
    ribbonProxyCommit(#line)
    RibbonProxyPointerTrack.shared.addGuest(layer, area: layers.area)
    return true
  }

  /// Lays every other window out as the drop at the pointer would, on the overlay only,
  /// and marks the carried window's place in that layout and any column it cannot join.
  /// `scroll` moves its windows by `shift` points at once: a strip scrolling under the
  /// pointer follows it frame by frame, and only layout changes spring.
  func preview(_ frames: [WindowID: Rect], heldWindowID: WindowID, rejectedFrame: Rect?, hint: Rect? = nil,
    scroll: (shift: Double, windowIDs: Set<WindowID>)? = nil) {
    guard drag == .carrying(heldWindowID) || drag == .hosting(heldWindowID), let layers else { return }
    let now = CACurrentMediaTime()
    func shift(_ id: WindowID) -> CGFloat { scroll.map { $0.windowIDs.contains(id) ? $0.shift : 0 } ?? 0 }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    for (id, layer) in windowLayers where id != heldWindowID {
      guard let target = frames[id] else { continue }
      let current = (layer.presentation() ?? layer).frame
      let followed = layer.frame.offsetBy(dx: shift(id), dy: 0)
      var to = local(target, layers.area)
      // Same height and place: keep the app's own vertical placement (some snap a few points).
      // A window moving to another row of its stack keeps its height but must move.
      if abs(to.height - followed.height) < 40, abs(to.minY - followed.minY) < 40 {
        to.origin.y = followed.minY; to.size.height = followed.height
      }
      // Logical and native frames differ by a point or two: not a move.
      guard abs(to.minX - followed.minX) >= 3 || abs(to.width - followed.width) >= 3
        || abs(to.minY - followed.minY) >= 3 || abs(to.height - followed.height) >= 3
      else {
        layer.position.x += shift(id)
        continue
      }
      // Retargets stack on the motions under way, which keep their own velocity.
      slides[id] = (current, to, now, 0, 0)
      ribbonProxyRetarget(layer, to: to, following: shift(id))
      // Keep the picture clipped whenever either end of the motion is smaller than the capture,
      // so un-previewing a stack does not pop the full-height picture out before the frame grows.
      if let content = layer.sublayers?.first(where: { $0.name == "content" }),
        let picture = WindowCaptureStore.shared.picture(id) {
        content.masksToBounds = ribbonProxyNeedsContentMask(picture, corners: ribbonProxyCorners(layer), from: current.size, to: to.size)
        content.backgroundColor = ribbonProxyEdgeFill(picture, drawn: ribbonProxyDrawnSize(content), covering: CGSize(
          width: max(current.width, to.width), height: max(current.height, to.height)))
      }
      for (sublayer, end) in sublayerFrames(layer, size: to.size) {
        ribbonProxyRetarget(sublayer, to: end, following: 0)
      }
    }
    previewSlot = frames[heldWindowID]
    previewHint = hint
    showSlot(in: layers, following: shift(heldWindowID))
    showRejection(rejectedFrame, in: layers)
    ribbonProxyCommit(#line)
  }

  private func showRejection(_ frame: Rect?, in layers: RibbonProxyLayers) {
    guard let frame, frame.ribbonIntersects(layers.area) else {
      removeRejection()
      return
    }
    let marker = rejectionMarker ?? CALayer()
    if rejectionMarker == nil {
      marker.cornerCurve = .continuous
      marker.borderWidth = 4
      marker.borderColor = NSColor.systemRed.cgColor
      marker.backgroundColor = NSColor.systemRed.cgColor.copy(alpha: 0.15)
      // Over the column's windows, under the carried one.
      marker.zPosition = 100_000
      layers.root.addSublayer(marker)
      rejectionMarker = marker
    }
    marker.frame = local(frame, layers.area)
    marker.cornerRadius = dropMarkCornerRadius(marker.bounds.size)
  }

  private func removeRejection() {
    rejectionMarker?.removeFromSuperlayer()
    rejectionMarker = nil
  }

  /// Mouse released: the carried proxy glides into its slot. The daemon's drop layout
  /// takes over from wherever it is; without one, the overlay lands on its own.
  func endDrag() {
    guard let id = drag.heldWindowID else { return }
    let carried = drag == .carrying(id) || drag == .hosting(id)
    removeRejection()
    releasePointerTrack()
    drag = .dropping(id)
    ribbonProxyLogger.notice("drop id=\(id.rawValue) slot=\(self.placeholder.map { Int($0.frame.minX) } ?? -1)")
    // The mark becomes the landing slot under the window gliding into it.
    let landing = previewSlot.flatMap { slot in layers.map { local(slot, $0.area) } } ?? placeholder?.frame
    // The zone and the window gliding into it change in one commit.
    if let landing {
      let now = CACurrentMediaTime()
      CATransaction.begin(); CATransaction.setDisableActions(true)
      if let placeholder {
        // Fade the drop mark out cleanly instead of snapping it away when the drop layout takes over.
        if previewHint == nil, placeholder.frame != landing {
          placeholder.borderWidth = 4
          ribbonProxyRetarget(placeholder, to: landing, following: 0)
        }
        placeholder.zPosition = -1
        let shownOpacity = (placeholder.presentation() ?? placeholder).opacity
        placeholder.opacity = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = shownOpacity; fade.toValue = 0; fade.duration = 0.14
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ribbonProxyStartNow(fade, on: placeholder, key: "drop-fade", at: now)
      }
      if carried, let layer = windowLayers[id] {
        let current = layer.presentation() ?? layer
        let from = CGRect(x: current.position.x - current.bounds.width / 2,
          y: current.position.y - current.bounds.height / 2,
          width: current.bounds.width, height: current.bounds.height)
        layer.removeAllAnimations()
        let launched = ribbonProxyMove(layer, from: from, to: landing, at: now)
        slides[id] = (from, landing, now, launched.position, launched.size)
        if let content = layer.sublayers?.first(where: { $0.name == "content" }),
          let picture = WindowCaptureStore.shared.picture(id) {
          content.masksToBounds = ribbonProxyNeedsContentMask(picture, corners: ribbonProxyCorners(layer), from: from.size, to: landing.size)
          content.backgroundColor = ribbonProxyEdgeFill(picture, drawn: ribbonProxyDrawnSize(content), covering: CGSize(
            width: max(from.width, landing.width), height: max(from.height, landing.height)))
        }
        let starts = Dictionary(sublayerFrames(layer, size: from.size).map { (ObjectIdentifier($0.0), $0.1) }) { a, _ in a }
        for (sublayer, end) in sublayerFrames(layer, size: landing.size) {
          sublayer.removeAllAnimations()
          ribbonProxyMove(sublayer, from: starts[ObjectIdentifier(sublayer)] ?? end, to: end, at: now)
        }
        // It sets down as it was lifted.
        if let shadow = layer.sublayers?.first(where: { $0.name == "shadow" }) {
          let lifted = (shadow.presentation() ?? shadow).opacity
          shadow.opacity = ribbonProxyRestingShadowOpacity
          let settle = CABasicAnimation(keyPath: "opacity")
          settle.fromValue = lifted; settle.toValue = ribbonProxyRestingShadowOpacity; settle.duration = 0.18
          settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
          ribbonProxyStartNow(settle, on: shadow, key: "opacity", at: now)
        }
      }
      ribbonProxyCommit(#line)
    }
    let token = generation
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(900))
      guard let self, generation == token else { return }
      landDrop()
    }
  }

  /// The window dropped from this display now belongs to another one: its picture and
  /// landing zone leave at once instead of gliding back to its old slot as a ghost.
  /// Its native frame may still be here when a reflow of its neighbours lands: that landing waits
  /// for it as for any window leaving view. Returns whether this display was holding it.
  func release(_ id: WindowID, to target: Rect?) -> Bool {
    guard drag == .dropping(id) else { return false }
    if let target, let area = layers?.area, windowProxyVisibleOverlap(target, area) <= 2 { unsettledLeaving.insert(id) }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    windowLayers.removeValue(forKey: id)?.removeFromSuperlayer()
    CATransaction.commit()
    slides[id] = nil
    removePlaceholder()
    return true
  }

  /// No drop layout took over: the overlay lands on its own.
  func landDrop() {
    guard case .dropping = drag else { return }
    drag = .idle
    land(generation, timedOut: false)
  }

  /// The window this display released goes to another one, but its native frame may not have
  /// moved yet: the overlay stays until it has, or the window would show at its old place.
  /// `endDrag` bounds the wait.
  func landDrop(after id: WindowID, reaches target: Rect?) {
    guard let target else { return landDrop() }
    let token = generation
    Task { [weak self] in
      while let self, generation == token {
        let native = await MainActor.run { ribbonProxyNativeFrames([id]) }
        if native[id] == nil || ribbonProxyPositioned(native: native, targets: [id: target], starts: [:]) { break }
        try? await Task.sleep(for: .milliseconds(16))
      }
      guard let self, generation == token else { return }
      unsettledLeaving.remove(id)
      landDrop()
    }
  }

  /// The pointer track belongs to the display holding the window; a hosting display
  /// only lets go of its copy.
  private func releasePointerTrack() {
    if case .hosting(let id) = drag {
      RibbonProxyPointerTrack.shared.removeGuest(windowLayers[id])
    } else if drag.heldWindowID != nil || drag == .panning {
      RibbonProxyPointerTrack.shared.set(nil)
    }
  }

  /// The landing zone, on the display the drop lands on only.
  private func showSlot(in layers: RibbonProxyLayers, following shift: CGFloat = 0) {
    if let slot = previewHint ?? previewSlot ?? ownSlot, slot.ribbonIntersects(layers.area) {
      showPlaceholder(at: local(slot, layers.area), in: layers, following: shift)
    } else {
      removePlaceholder()
    }
  }

  /// Every mark of a drop has the held window's corners, like Niri's insert hint.
  private func dropMarkCornerRadius(_ size: CGSize) -> CGFloat {
    min(drag.heldWindowID.flatMap { cornerRadii[$0] } ?? defaultWindowCornerRadius, min(size.width, size.height) / 2)
  }

  private func showPlaceholder(at slot: CGRect, in layers: RibbonProxyLayers, following shift: CGFloat = 0) {
    if placeholder?.frame != slot {
      ribbonProxyLogger.notice("placeholder x=\(Int(slot.minX)) width=\(Int(slot.width)) carrying=\(self.isCarrying)")
    }
    let layer: CALayer
    if let placeholder {
      layer = placeholder
      if layer.frame != slot { ribbonProxyRetarget(layer, to: slot, following: shift) }
    } else {
      layer = CALayer()
      layer.cornerCurve = .continuous
      layer.borderWidth = 3
      layer.zPosition = -1
      layers.root.addSublayer(layer)
      placeholder = layer
      layer.frame = slot
      let grow = ribbonProxySpringAnimation("transform.scale")
      grow.fromValue = 0.94; grow.toValue = 1
      ribbonProxyStartNow(grow, on: layer)
      let reveal = CABasicAnimation(keyPath: "opacity")
      reveal.fromValue = 0; reveal.toValue = 1; reveal.duration = 0.15
      ribbonProxyStartNow(reveal, on: layer)
    }
    let accent = ribbonProxyAccentColor(borderStyle)
    layer.borderColor = accent
    layer.cornerRadius = dropMarkCornerRadius(slot.size)
    switch drag {
    // The insert hint is over every window, the carried one included: that one is opaque and would hide it.
    case .carrying where previewHint != nil, .hosting where previewHint != nil:
      layer.zPosition = 300_000
      layer.borderWidth = 0
      layer.backgroundColor = accent.copy(alpha: 0.5)
    // The whole slot sits just beneath the carried window, which hangs over where it lands.
    case .carrying, .hosting:
      layer.zPosition = 190_000
      layer.borderWidth = 2.5
      layer.borderColor = accent.copy(alpha: 0.85)
      layer.backgroundColor = accent.copy(alpha: 0.2)
    default:
      layer.zPosition = -1
      layer.borderWidth = 4
      layer.backgroundColor = accent.copy(alpha: 0.4)
    }
  }

  private func removePlaceholder() {
    guard let placeholder else { return }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    placeholder.removeFromSuperlayer()
    CATransaction.commit()
    self.placeholder = nil
  }

  private func prepareSurface(_ area: Rect) {
    guard preparingArea != area else { return }
    preparingArea = area
    let display = display
    DispatchQueue.main.async {
      let prepared = RibbonProxyRenderer.shared.prepareSurface(area: area, display: display)
      NavigationActor.enqueue {
        let presenter = RibbonProxyPresenter.on(display)
        presenter.preparingArea = nil
        if let prepared { presenter.adopt(prepared) }
      }
    }
  }

  func adopt(_ prepared: RibbonProxyLayers) {
    guard isEnabled, !presenting, layers?.area != prepared.area || layers?.root !== prepared.root else { return }
    layers = prepared
    windowLayers.values.forEach { $0.removeFromSuperlayer() }
    windowLayers = [:]
  }

  func makeLayer() -> CALayer {
    let layer = CALayer()
    // A stretched, pre-blurred image: a live layer shadow cost the compositor a blur
    // per window per frame, enough to miss 120 Hz on a 5K display.
    let shadow = CALayer()
    shadow.name = "shadow"; shadow.contents = ribbonProxyShadowImage; shadow.contentsScale = 2
    shadow.contentsCenter = ribbonProxyShadowCenter; shadow.opacity = ribbonProxyRestingShadowOpacity
    // Fill, never stretch: a resized window shows its picture cropped, not distorted.
    let content = CALayer()
    // Never scaled: a smaller frame crops it like the real window, a larger one shows
    // the edge colour beyond it.
    content.name = "content"; content.contentsGravity = .topLeft
    // Captures already carry the window's transparent rounded corners: the content is
    // only clipped while a larger picture is cropped by a smaller frame.
    content.cornerRadius = defaultWindowCornerRadius; content.cornerCurve = .continuous
    // Receives the newly reflowed capture during a resize or stack so it cross-dissolves
    // smoothly over the old picture while the window frame is still springing.
    let fresh = CALayer()
    fresh.name = "fresh"; fresh.contentsGravity = .topLeft
    fresh.cornerRadius = defaultWindowCornerRadius; fresh.cornerCurve = .continuous
    fresh.masksToBounds = true; fresh.opacity = 0; fresh.isHidden = true
    let icon = CALayer()
    icon.name = "icon"; icon.contentsGravity = .resizeAspect
    icon.shadowColor = CGColor(gray: 0, alpha: 1); icon.shadowOpacity = 0.4
    icon.shadowRadius = 10; icon.shadowOffset = CGSize(width: 0, height: -3)
    // The native inactive dim, drawn on the card while the overlay stands in for the window.
    let dim = makeWindowDimLayer()
    dim.name = "dim"; dim.opacity = 0
    let border = CALayer()
    border.name = "border"; border.cornerCurve = .continuous
    // A tabbed column's indicator, in the room the column keeps left of the window.
    let tabs = CALayer()
    tabs.name = "tabs"
    for sublayer in [shadow, content, fresh, icon, dim, border, tabs] { layer.addSublayer(sublayer) }
    return layer
  }

  /// Styles the proxy; returns whether it shows a picture and whether the app
  /// icon is laid over it.
  func style(_ layer: CALayer, for window: RibbonProxyWindow,
    selected: Bool, dimFrom: Float, leaves: Bool,
    picture suppliedPicture: WindowPicture? = nil,
    borderStyle: WindowBorderStyle? = nil) -> (pictured: Bool, badged: Bool) {
    let borderStyle = borderStyle ?? self.borderStyle
    let sublayers = Dictionary((layer.sublayers ?? []).compactMap { sublayer in
      sublayer.name.map { ($0, sublayer) } }) { first, _ in first }
    if let fresh = sublayers["fresh"] {
      fresh.isHidden = true; fresh.opacity = 0; fresh.contents = nil; fresh.backgroundColor = nil
    }
    if let own = window.card {
      let card = sublayers["card"] ?? CALayer(), badge = sublayers["badge"] ?? CALayer()
      card.name = "card"; badge.name = "badge"
      if sublayers["card"] == nil { layer.addSublayer(card); layer.addSublayer(badge) }
      own.dress(card, badge: badge)
      // The card draws its own selection, and its panel has no shadow.
      for (name, sublayer) in sublayers where name != "card" && name != "badge" { sublayer.isHidden = true }
      return (true, false)
    }
    if let card = sublayers["card"] {
      card.removeFromSuperlayer(); sublayers["badge"]?.removeFromSuperlayer()
      for name in ["content", "icon", "dim"] { sublayers[name]?.isHidden = false }
    }
    if let tabs = sublayers["tabs"] {
      let indicator = Self.tabIndicators[window.id]
      tabs.isHidden = indicator == nil || Self.tabIndicatorColors == nil
      if let indicator, let colors = Self.tabIndicatorColors {
        tabs.setValue(indicator.tabs.count, forKey: ribbonProxyTabCountKey)
        tabs.bounds = CGRect(origin: .zero, size: tabRailFrame(count: indicator.tabs.count, windowHeight: window.to.height).size)
        layoutTabRail(tabs, style: tabRailStyle(indicator, focused: selected, colors: colors),
          icons: indicator.tabs.map { Self.tabProcessIDs[$0].flatMap(WindowCaptureStore.shared.icon) },
          colors: colors)
      }
    }
    let picture = suppliedPicture ?? WindowCaptureStore.shared.picture(window.id)
    // Transparent pictures carry no window shadow; drawing the filled shadow card
    // behind them darkens the whole backdrop for the duration of every motion.
    sublayers["shadow"]?.isHidden = picture?.hasOpaqueInterior == false
    // Any picture reads as the window: an icon popped over an old or reduced one at every
    // workspace switch, then faded. Only a window without a picture gets its icon.
    let badged = !window.unmanaged && window.appID != "" && picture == nil
    let corners = corners(of: window.id, at: window.to)
    layer.setValue(corners, forKey: ribbonProxyCornersKey)
    sublayers["content"]?.setWindowCorners(corners)
    setContents(sublayers["content"], picture?.contents)
    sublayers["content"]?.contentsGravity = .topLeft
    sublayers["content"]?.masksToBounds = picture.map {
      ribbonProxyNeedsContentMask($0, corners: corners, from: CGSize(width: window.from.width, height: window.from.height),
        to: CGSize(width: window.to.width, height: window.to.height))
    } ?? false
    sublayers["content"]?.contentsScale = picture?.pixelScale ?? 1
    sublayers["content"]?.backgroundColor = window.unmanaged ? nil : picture.map {
      ribbonProxyEdgeFill($0, covering: CGSize(width: max(window.from.width, window.to.width),
        height: max(window.from.height, window.to.height)))
    } ?? CGColor(gray: 0.16, alpha: 1)
    setContents(sublayers["icon"], badged ? WindowCaptureStore.shared.icon(window.processID) : nil)
    sublayers["icon"]?.opacity = 1
    if let dim = sublayers["dim"] {
      // Unmanaged stills have no native dim at rest.
      if window.unmanaged {
        dim.opacity = 0
      } else {
        // Starts as the desktop shows the window, then darkens like the native dim: the card
        // leaving focus stays lit while the next one slides in. One leaving the screen keeps
        // its look, as a Space does: darkening it on its way out left a frame with no lit window.
        let target = leaves ? dimFrom : selected || Self.undimmedWindowIDs.contains(window.id) ? 0 : borderStyle?.inactiveDim ?? 0
        dim.opacity = target
        if target > dimFrom {
          let fade = CABasicAnimation(keyPath: "opacity")
          fade.fromValue = dimFrom
          fade.toValue = target
          fade.duration = windowDimFadeDuration
          fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
          ribbonProxyStartNow(fade, on: dim, key: "dim")
        }
      }
    }
    if let border = sublayers["border"] {
      if !window.unmanaged, let borderStyle, let appearance = overviewWindowBorderAppearance(isSelected: selected,
        isFloating: Self.floatingWindowIDs.contains(window.id), style: borderStyle, scale: 1) {
        border.borderColor = srgbCGColor(argb: appearance.color)
        // Width 0 with an image: the image is then the whole ring.
        let image = corners.areEven ? nil : ringImage(
          corners.outset(by: borderStyle.placement == .outside ? appearance.width : 0),
          width: appearance.width, color: appearance.color, at: window.to)
        border.borderWidth = image == nil ? appearance.width : 0
        border.contents = image?.contents
        border.contentsScale = image?.scale ?? 1
        border.contentsCenter = image?.center ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        border.isHidden = false
      } else {
        border.isHidden = true
      }
    }
    return (picture != nil, badged)
  }

  private func sublayerFrames(_ layer: CALayer, size: CGSize) -> [(CALayer, CGRect)] {
    ribbonProxySublayerFrames(layer, size: size, borderStyle: borderStyle)
  }

  private func setContents(_ layer: CALayer?, _ contents: AnyObject?) {
    guard let layer, (layer.contents as AnyObject?) !== contents else { return }
    layer.contents = contents
  }

  private func local(_ frame: Rect, _ area: Rect) -> CGRect {
    ribbonProxyLocal(frame, in: area)
  }
}

package func cgRect(_ rect: CGRect) -> Rect {
  Rect(x: rect.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - rect.maxY,
    width: rect.width, height: rect.height)
}

/// More of the window than a parked window's one-point sliver shows on some display.
@MainActor
func ribbonProxyVisibleOnScreen(_ frame: Rect) -> Bool {
  NSScreen.screens.contains {
    let screen = cgRect($0.frame)
    return min(frame.x + frame.width, screen.x + screen.width) - max(frame.x, screen.x) > 1.01
      && min(frame.y + frame.height, screen.y + screen.height) - max(frame.y, screen.y) > 1.01
  }
}

@MainActor
func ribbonProxyFullyOnScreen(_ frame: Rect) -> Bool {
  NSScreen.screens.contains {
    let screen = cgRect($0.frame)
    return frame.x >= screen.x && frame.x + frame.width <= screen.x + screen.width
      && frame.y >= screen.y && frame.y + frame.height <= screen.y + screen.height
  }
}

/// Its middle and two opposite corners, clear of their rounding: a floating window centered over it covers only the first.
func ribbonProxyHoles(in shown: CGRect) -> [CGPoint] {
  let x = min(shown.width / 4, 32), y = min(shown.height / 4, 32)
  return [CGPoint(x: shown.minX + x, y: shown.minY + y), CGPoint(x: shown.midX, y: shown.midY),
    CGPoint(x: shown.maxX - x, y: shown.maxY - y)]
}

/// An opaque overlay occludes the windows below: their apps stop drawing and show stale content when it lifts. macOS
/// takes a layer at 0.999 for opaque.
let ribbonProxyDrawingAlpha: Float = 0.997
let ribbonProxyClickFadeDuration: CFTimeInterval = 0.06

/// The edge colour fills only an opaque picture in a frame larger than it: under a picture
/// that covers it, the fill is a second full-window pass the compositor blends for nothing.
/// `drawn` is the size of the picture the card shows, when `picture` may be a newer one it does not show yet.
func ribbonProxyEdgeFill(_ picture: WindowPicture, drawn: CGSize? = nil, covering size: CGSize) -> CGColor? {
  let drawn = drawn ?? picture.size
  guard picture.hasOpaqueInterior, drawn.width + 0.5 < size.width || drawn.height + 0.5 < size.height
  else { return nil }
  return picture.edge
}

/// The size in points of the picture a card's layer shows.
func ribbonProxyDrawnSize(_ content: CALayer) -> CGSize? {
  guard let contents = content.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID,
    content.contentsScale > 0 else { return nil }
  let image = contents as! CGImage, scale = content.contentsScale
  return CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
}

/// Whether an app gave its window another size. macOS zooms a window it opens by about 1 %, in the frame
/// it reports and in its picture alike: both sides of an `opening` one then change by the same ratio.
func ribbonProxyResized(_ old: CGSize, to new: CGSize, opening: Bool) -> Bool {
  guard abs(new.width - old.width) >= 2 || abs(new.height - old.height) >= 2 else { return false }
  guard opening else { return true }
  let horizontal = new.width / max(old.width, 1), vertical = new.height / max(old.height, 1)
  return abs(horizontal - 1) > 0.05 || abs(horizontal - vertical) > 0.004
}

/// The darkest component of `rect` when it is one flat colour, nil when something is drawn there.
func ribbonProxyFlatColor(_ image: CGImage, in rect: CGRect) -> UInt8? {
  let clamped = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
  guard clamped.width >= 4, clamped.height >= 4 else { return nil }
  let columns = 64, rows = 24
  guard let context = CGContext(data: nil, width: columns, height: rows, bitsPerComponent: 8,
    bytesPerRow: columns * 4, space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
    let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
  context.interpolationQuality = .low
  // Thin slices: Core Graphics converts every pixel it is given, 16 ms for half a 5K screen.
  for row in 0..<rows {
    let y = clamped.minY + ((clamped.height - 2) * CGFloat(row) / CGFloat(rows - 1)).rounded()
    guard let slice = image.cropping(to: CGRect(x: clamped.minX, y: y, width: clamped.width, height: 2))
    else { return nil }
    context.draw(slice, in: CGRect(x: 0, y: row, width: columns, height: 1))
  }
  var darkest = UInt8.max
  for component in 0..<3 {
    var low = UInt8.max, high = UInt8.min
    for i in stride(from: component, to: columns * rows * 4, by: 4) {
      low = min(low, pixels[i]); high = max(high, pixels[i])
    }
    guard Int(high) - Int(low) <= 6 else { return nil }
    darkest = min(darkest, low)
  }
  return darkest
}

/// Launched in dark mode, an app can draw its window light and empty before its dark content.
func ribbonProxyDrawnLight(_ image: CGImage, scale: Double) -> Bool {
  guard UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" else { return false }
  return ribbonProxyLightAndEmpty(image, scale: scale)
}

/// Judged below its toolbar.
func ribbonProxyLightAndEmpty(_ image: CGImage, scale: Double) -> Bool {
  let below = CGRect(x: 0, y: image.height / 2, width: image.width, height: image.height / 2)
  return ribbonProxyFlatColor(image, in: below.insetBy(dx: 12 * scale, dy: 12 * scale)).map { $0 > 200 } ?? false
}

/// Returns true once a resized capture is no longer an unpainted backing buffer:
/// when a window grows, AppKit resizes its backing store ~30 ms before Chromium/Electron
/// paints the newly exposed strip, leaving that strip a flat solid colour.
/// Flat for twice that long is content: an empty margin must not hold the motion, then be recaptured during it.
func ribbonProxyResizeCommitReady(_ image: CGImage, from: CGSize, to: CGSize, scale: Double,
  resizedFor: CFTimeInterval = 0, opening: Bool = false) -> Bool {
  let width = Double(image.width) / scale, height = Double(image.height) / scale
  guard ribbonProxyResized(from, to: CGSize(width: width, height: height), opening: opening) else { return false }
  if resizedFor >= 0.06 { return true }
  func stripHasContent(_ rect: CGRect) -> Bool { ribbonProxyFlatColor(image, in: rect) == nil }
  let inset = 12.0 * scale
  if width > from.width + 8 {
    let x = min(from.width, to.width) * scale + inset
    let w = Double(image.width) - inset - x
    // Below the title bar, which AppKit widens before the app paints under it.
    let top = max(inset, min(64 * scale, Double(image.height) / 4))
    let h = Double(image.height) - inset - top
    if w >= 8, h >= 8, !stripHasContent(CGRect(x: x, y: top, width: w, height: h)) { return false }
  }
  if height > from.height + 8 {
    let y = min(from.height, to.height) * scale + inset
    let h = Double(image.height) - inset - y
    let w = Double(image.width) - 2 * inset
    if w >= 8, h >= 8, !stripHasContent(CGRect(x: inset, y: y, width: w, height: h)) { return false }
  }
  return true
}

/// `work` on the main thread after `milliseconds`. A poll paused with `Task.sleep` wakes a pool thread
/// first, which then wakes the main one.
nonisolated(nonsending) func ribbonProxyOnMain<T: Sendable>(
  after milliseconds: Int, _ work: @escaping @MainActor @Sendable () -> T
) async -> T {
  await withCheckedContinuation { continuation in
    let run = { @Sendable in continuation.resume(returning: MainActor.assumeIsolated(work)) }
    guard milliseconds > 0 else { return DispatchQueue.main.async(execute: run) }
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(milliseconds), execute: run)
  }
}

/// What `work` returns, or nil after `seconds`, when it goes on alone: a WindowServer read can block
/// for half a second, past any deadline checked between two reads.
func ribbonProxyWait<T: Sendable>(atMost seconds: CFTimeInterval, _ work: @escaping @Sendable () async -> T) async -> T? {
  let (results, result) = AsyncStream.makeStream(of: T?.self, bufferingPolicy: .bufferingOldest(1))
  Task.detached(priority: .userInitiated) { result.yield(await work()) }
  // A cancelled `Task.sleep` still wakes the process when its time comes.
  let limit = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
  limit.setEventHandler { result.yield(nil) }
  limit.schedule(deadline: .now() + seconds)
  limit.resume()
  defer { limit.cancel() }
  for await first in results { return first }
  return nil
}

/// Captures each window as soon as its app has drawn it at another size than `old`, and stores
/// the picture; returns the windows drawn before `deadline`.
private func ribbonProxyCaptureRedrawn(_ windows: [(window: RibbonProxyWindow, old: CGSize)],
  until deadline: CFTimeInterval, every interval: Int, opening: Bool, while isCurrent: () -> Bool) async -> Set<WindowID> {
  let ids = Set(windows.map(\.window.id))
  var painted = Set<WindowID>()
  var sizes: [WindowID: (size: CGSize, since: CFTimeInterval)] = [:]
  let capture = windowCaptureService.direct
  while CACurrentMediaTime() < deadline, isCurrent() {
    let frames = await MainActor.run { ribbonProxyNativeFrames(ids) }
    var waiting = false
    for (window, old) in windows where !painted.contains(window.id) {
      // Opened at its slot's size, it only waits for its app's drawing.
      let sized = opening && ribbonProxyPictureMatches(captured: old, native: window.to)
      guard let frame = frames[window.id], sized || ribbonProxyResized(old, to: frame.cgSize, opening: opening) else { waiting = true; continue }
      // Without the direct capture, the resize alone ends the wait.
      guard let capture, let number = CGWindowID(exactly: window.id.rawValue),
        let scale = RibbonProxyStore.shared.screen(containing: frame)?.scale, let image = capture([number])?.first else { continue }
      let now = CACurrentMediaTime(), size = CGSize(width: image.width, height: image.height)
      if sizes[window.id]?.size != size { sizes[window.id] = (size, now) }
      let since = sizes[window.id]?.since ?? now
      guard !(opening && ribbonProxyDrawnLight(image, scale: scale)), sized || ribbonProxyResizeCommitReady(image, from: old,
        to: CGSize(width: window.to.width, height: window.to.height), scale: scale, resizedFor: now - since, opening: opening)
      else { waiting = true; continue }
      switch windowCaptureService.capture(number: number, id: window.id,
        processID: window.processID, fallbackFrame: frame, taken: image) {
      case .image(let captured):
        ribbonProxyStore(captured, of: window, scale: scale)
        painted.insert(window.id)
      case .preserved: painted.insert(window.id)
      case .failed: waiting = true
      }
    }
    if !waiting { break }
    try? await Task.sleep(for: .milliseconds(interval))
  }
  return painted
}

/// One window captured at once, off the presenter's thread, even while moving.
func ribbonProxyCaptureNow(_ window: RibbonProxyWindow) {
  Task.detached(priority: .userInitiated) {
    await ribbonProxyCapture(window)
    NavigationActor.enqueue { RibbonProxyPresenter.picturesArrived() }
  }
}

/// Blocks for the capture, some 10 ms: never on the presenter's thread.
private func ribbonProxyCapture(_ window: RibbonProxyWindow) async {
  let id = window.id, frames = await MainActor.run { ribbonProxyNativeFrames([id]) }
  guard RibbonProxyStore.shared.isAuthorized, windowCaptureService.canCapture,
    let number = CGWindowID(exactly: id.rawValue), let frame = frames[id],
    let scale = RibbonProxyStore.shared.screen(containing: frame)?.scale,
    case .image(let captured) = windowCaptureService.capture(number: number, id: id, processID: window.processID,
      fallbackFrame: frame) else { return }
  ribbonProxyStore(captured, of: window, scale: scale)
}

private func ribbonProxyStore(_ captured: WindowCaptureImage, of window: RibbonProxyWindow, scale: Double) {
  let scale = RibbonProxyStore.shared.screen(containing: captured.frame)?.scale ?? scale
  WindowCaptureStore.shared.setPicture(windowPicture(captured, scale: scale),
    for: RibbonProxyRefresh(id: window.id, appID: window.appID, processID: window.processID,
      frame: captured.frame, distance: 0))
}

// Private and optional, on Defi's own panels only (the overlay, borders, dims): an empty event
// shape leaves WindowServer no part of the panel to route the pointer to. Missing symbols keep the panel as is.
let ribbonProxyClearEventShape: (@Sendable (Int) -> Void)? = {
  typealias NewRegion = @convention(c) (UnsafeMutablePointer<OpaquePointer?>) -> Int32
  typealias SetShape = @convention(c) (Int32, UInt32, OpaquePointer) -> Int32
  typealias ReleaseRegion = @convention(c) (OpaquePointer) -> Int32
  guard let connectionID = SkyLight.mainConnectionID,
    let setEventShape: SetShape = SkyLight.symbol("SLSSetWindowEventShape", "CGSSetWindowEventShape"),
    let newEmptyRegion: NewRegion = SkyLight.symbol("CGSNewEmptyRegion", "SLSNewEmptyRegion"),
    let release: ReleaseRegion = SkyLight.symbol("CGSReleaseRegion", "SLSReleaseRegion")
  else { return nil }
  return { windowNumber in
    guard let windowID = UInt32(exactly: windowNumber), windowID > 0 else { return }
    var region: OpaquePointer?
    guard newEmptyRegion(&region) == 0, let region else { return }
    defer { _ = release(region) }
    _ = setEventShape(connectionID(), windowID, region)
  }
}()

/// The wallpaper and desktop icons of a display (`area` in global top-left points),
/// one capture of its desktop-level windows.
func ribbonProxyDesktopImage(_ area: CGRect,
  _ capture: @Sendable ([CGWindowID]) -> [CGImage]?) -> CGImage? {
  let windows = RibbonProxyStore.shared.readUnlessOverviewOpens { screenWindows(includingDesktop: true) } ?? []
  let ids = windows.filter { $0.layer < 0 && area.contains($0.bounds) }.map(\.id)
  // The composite spans the windows given: anything but the whole screen falls back.
  guard !ids.isEmpty, let images = capture(ids), images.count == 1, let image = images.first
  else { return nil }
  let scale = (Double(image.width) / area.width).rounded()
  guard scale >= 1, image.width == Int(area.width * scale), image.height == Int(area.height * scale)
  else { return nil }
  return image
}

/// A full-screen Space, or the slide to one, shows no wallpaper: captured then, it is all black.
func ribbonProxyImageIsBlack(_ image: CGImage) -> Bool {
  // Nine single-pixel crops: drawing the whole image would decode, and map, every pixel of it.
  let grid = 3
  var pixels = [UInt8](repeating: 0, count: grid * grid * 4)
  guard image.width > 0, image.height > 0,
    let context = CGContext(data: &pixels, width: grid * grid, height: 1, bitsPerComponent: 8,
      bytesPerRow: grid * grid * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
  context.interpolationQuality = .none
  for row in 0..<grid {
    for column in 0..<grid {
      let point = CGRect(x: (2 * column + 1) * image.width / (2 * grid),
        y: (2 * row + 1) * image.height / (2 * grid), width: 1, height: 1)
      guard let sample = image.cropping(to: point) else { return false }
      context.draw(sample, in: CGRect(x: row * grid + column, y: 0, width: 1, height: 1))
    }
  }
  return pixels.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element < 8 }
}

/// Front-to-back on-screen windows, for unmanaged stills and stacking order.
typealias RibbonProxyOnScreenWindow = (id: WindowID, processID: Int32, layer: Int, frame: Rect)

func ribbonProxyOnScreenWindow(from info: NSDictionary) -> RibbonProxyOnScreenWindow? {
  ScreenWindow(info).flatMap(ribbonProxyOnScreenWindow)
}

func ribbonProxyOnScreenWindow(_ window: ScreenWindow) -> RibbonProxyOnScreenWindow? {
  guard window.alpha > 0.01, window.bounds.width > 1, window.bounds.height > 1 else { return nil }
  return (window.windowID, window.processID, window.layer, window.frame)
}

func ribbonProxyOnScreenWindows() -> [RibbonProxyOnScreenWindow] {
  screenWindows().compactMap(ribbonProxyOnScreenWindow)
}

extension AnimationConfig {
  package var omega: Double { stiffness.squareRoot() }

  /// Fraction of the travel still ahead `t` seconds after a launch at `velocity` (a fraction
  /// of the travel per second toward the target, as CASpringAnimation takes it); negative past it.
  package func remaining(after t: Double, velocity: Double = 0) -> Double {
    let decay = exp(-dampingRatio * omega * t)
    guard dampingRatio < 1 else { return (1 + (omega - velocity) * t) * decay }
    let damped = omega * (1 - dampingRatio * dampingRatio).squareRoot()
    return decay * (cos(damped * t) + (dampingRatio * omega - velocity) / damped * sin(damped * t))
  }

  /// Rate of progress (a fraction of the travel per second) `t` seconds after that launch.
  package func rate(after t: Double, velocity: Double = 0) -> Double {
    let decay = exp(-dampingRatio * omega * t)
    guard dampingRatio < 1 else { return (velocity + omega * (omega - velocity) * t) * decay }
    let damped = omega * (1 - dampingRatio * dampingRatio).squareRoot()
    let sine = (dampingRatio * omega * (dampingRatio * omega - velocity) / damped + damped) * sin(damped * t)
    return decay * (velocity * cos(damped * t) + sine)
  }
}

/// Niri's default layout spring (`damping-ratio=1.0, stiffness=800`): crisp, critically damped
/// with zero overshoot so sibling gaps never breathe during resize, column move, or stack.
func ribbonLayoutTransformSpring(_ base: AnimationConfig) -> AnimationConfig {
  AnimationConfig(
    enabled: base.enabled,
    stiffness: base.stiffness,
    dampingRatio: max(base.dampingRatio, 1.0)
  )
}

// A spring starts gently and settles without a long ease-out crawl, whatever the travel.
private func ribbonProxySpringAnimation(_ key: String, spring config: AnimationConfig? = nil) -> CASpringAnimation {
  let config = config ?? RibbonProxyStore.shared.spring
  let spring = CASpringAnimation(keyPath: key)
  spring.mass = 1; spring.stiffness = config.stiffness
  spring.damping = 2 * config.dampingRatio * config.omega
  spring.duration = spring.settlingDuration
  return spring
}

var ribbonProxySpringDuration: TimeInterval { ribbonProxySpringAnimation("position").settlingDuration }

/// When a motion of `travel` points last has two points or more left (an overshoot
/// counts): the ribbon visibly stops there, and the landing fade glides over the rest.
package func ribbonProxyVisualStop(travel: Double, velocity: Double = 0, spring: AnimationConfig? = nil) -> TimeInterval {
  let config = spring ?? RibbonProxyStore.shared.spring
  let duration = ribbonProxySpringAnimation("position", spring: config).settlingDuration
  let steps = Int((duration * 240).rounded(.up))
  let last = (0..<steps).last { abs(config.remaining(after: Double($0) / 240, velocity: velocity)) * travel >= 2 }
  return min(max(Double((last ?? -1) + 1) / 240, 0.12), duration)
}

private func ribbonProxySpring(_ layer: CALayer, _ key: String, _ from: Any, _ to: Any,
  at start: CFTimeInterval? = nil) {
  let animation = ribbonProxySpringAnimation(key)
  animation.fromValue = from; animation.toValue = to
  ribbonProxyStartNow(animation, on: layer, at: start)
}

/// Layers are committed off the main thread, and the main run loop may commit the
/// tree again: an animation without an explicit start would restart from its
/// first frame, making windows jump back mid-motion.
func ribbonProxyStartNow(_ animation: CAAnimation, on layer: CALayer, key: String? = nil,
  at start: CFTimeInterval? = nil) {
  animation.preferredFrameRateRange = ribbonProxyFrameRateRange(for: layer)
  animation.beginTime = layer.convertTime(start ?? CACurrentMediaTime(), from: nil)
  animation.fillMode = .backwards
  layer.add(animation, forKey: key ?? (animation as? CAPropertyAnimation)?.keyPath)
}

/// The border colour, opaque, or the system accent: drop zones and limit pulses glow in it.
func ribbonProxyAccentColor(_ style: WindowBorderStyle?) -> CGColor {
  style.flatMap { overviewWindowBorderAppearance(isSelected: true, style: $0, scale: 1) }
    .map { srgbCGColor(argb: $0.color, alpha: 1) }
    ?? NSColor.controlAccentColor.cgColor
}

let ribbonColumnNudgeDuration: CFTimeInterval = 0.22
let ribbonWindowCloseDuration: CFTimeInterval = 0.16
let ribbonWindowOpenDuration: CFTimeInterval = 0.2
/// How long a new window waits for its app to draw it at its slot's size. Nothing else waits with it.
let ribbonWindowOpenWait: CFTimeInterval = 0.25

/// A new window grows in at its place, with Niri's open curve. The fade is shorter:
/// a longer one blends it with the neighbour sliding out beneath.
private func ribbonProxyOpen(_ layer: CALayer, at start: CFTimeInterval) {
  let grow = CABasicAnimation(keyPath: "transform.scale")
  grow.fromValue = 0.9; grow.toValue = 1; grow.duration = ribbonWindowOpenDuration
  grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
  ribbonProxyStartNow(grow, on: layer, at: start)
  let fade = CABasicAnimation(keyPath: "opacity")
  fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.1
  fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
  ribbonProxyStartNow(fade, on: layer, at: start)
}

/// All non-floating, non-pinned windows belonging to the selected window's column,
/// so a stacked column travels and nudges as one cohesive unit above its neighbours.
func ribbonSelectedColumnWindowIDs(selected: WindowID?, windows: [RibbonProxyWindow]) -> Set<WindowID> {
  guard let column = windows.first(where: { $0.id == selected }), !column.floats, !column.pinned else { return [] }
  return Set(windows.filter { window in
    !window.floats && !window.pinned
      && abs(window.from.x - column.from.x) < 1 && abs(window.from.width - column.from.width) < 1
      && abs(window.to.x - column.to.x) < 1 && abs(window.to.width - column.to.width) < 1
  }.map(\.id))
}

/// A full-width column moved along the strip stays where it is, and only the neighbour it
/// swapped with crosses beneath it. Returns that neighbour and the column's move, -1 left or 1 right.
func ribbonColumnSwap(selected: WindowID?, windows: [RibbonProxyWindow], area: Rect)
  -> (neighbor: WindowID, direction: CGFloat)? {
  guard let column = windows.first(where: { $0.id == selected }), !column.floats, !column.pinned,
    abs(column.to.x - column.from.x) < 1, abs(column.to.y - column.from.y) < 1,
    abs(column.to.width - column.from.width) < 1, column.to.width >= area.width * 0.9 else { return nil }
  let columnIDs = ribbonSelectedColumnWindowIDs(selected: selected, windows: windows)
  let left = column.to.x + 1, right = column.to.x + column.to.width - 1
  for window in windows where !columnIDs.contains(window.id) && !window.floats && !window.pinned
    && abs(window.to.y - window.from.y) < 1 {
    let fromLeft = window.from.x + window.from.width <= left, fromRight = window.from.x >= right
    let toLeft = window.to.x + window.to.width <= left, toRight = window.to.x >= right
    if fromLeft && toRight { return (window.id, -1) }
    if fromRight && toLeft { return (window.id, 1) }
  }
  return nil
}

/// The horizontal spans of `area` from each edge of the screen to the inner corners of the innermost column
/// pinned there, while that column stays at its edge: a resized one covers its narrowest width.
func ribbonProxyPinCovers(
  _ windows: [RibbonProxyWindow], area: Rect, cornerRadii: [WindowID: Double]
) -> [ClosedRange<Double>] {
  let still = windows.filter {
    $0.pinned && !$0.tucked && abs($0.from.y - $0.to.y) < 1 && $0.to.ribbonIntersects(area)
  }
  func radius(_ window: RibbonProxyWindow) -> Double { cornerRadii[window.id] ?? defaultWindowCornerRadius }
  let left = still.filter { !$0.pinnedRight && abs($0.from.x - $0.to.x) < 1 }
  let right = still.filter { $0.pinnedRight && abs($0.from.x + $0.from.width - $0.to.x - $0.to.width) < 1 }
  // Windows of one column share its outer edge; a second column starts further in.
  let leftEnd = Dictionary(grouping: left) { $0.to.x.rounded() }.values
    .compactMap { $0.map { $0.to.x + min($0.from.width, $0.to.width) - radius($0) - area.x }.min() }.max()
  let rightStart = Dictionary(grouping: right) { ($0.to.x + $0.to.width).rounded() }.values
    .compactMap { $0.map { max($0.from.x, $0.to.x) + radius($0) - area.x }.max() }.min()
  return [leftEnd.flatMap { $0 > 0 ? 0...$0 : nil }, rightStart.flatMap { $0 < area.width ? $0...area.width : nil }]
    .compactMap { $0 }
}

/// Whether a pinned column stands further in than the `resized` one at its edge, and so moves with that one's inner edge.
func ribbonProxyPinFollows(_ window: RibbonProxyWindow, resized: RibbonProxyWindow) -> Bool {
  guard window.pinned, window.pinnedRight == resized.pinnedRight else { return false }
  return resized.pinnedRight ? window.to.x + window.to.width < resized.to.x + resized.to.width - 1 : window.to.x > resized.to.x + 1
}

/// The windows to cover pins for when `resized` starts to widen or narrow: a workspace's one at the other edge
/// counts at the narrowest it may get, for only the cover on this side follows the mouse. `slot` is the place
/// the resized one had: a fast drag has changed its native frame already.
func ribbonProxyPinsBeside(
  _ windows: [RibbonProxyWindow], resized: WindowID, slot: Rect?, pin: PinnedColumnReach
) -> [RibbonProxyWindow] {
  guard let base = slot ?? windows.first(where: { $0.id == resized })?.to else { return windows }
  let widening = max(pin.maximumWidth - base.width, 0) * (pin.edge.isLeft ? 1 : -1)
  return windows.map { window in
    var window = window
    if window.id == resized { window.to = base }
    if window.pinned { window.from = window.to }
    guard let place = pin.yieldingPin(of: window.id), place.isLeft != pin.edge.isLeft else { return window }
    window.from = pin.yieldingFrame(window.to, at: place, innerEdge: widening)
    return window
  }
}

/// The horizontal span, in global points, left to each strip window that reaches under one of `pins`,
/// its workspace's own pinned columns. Empty for one that shows nothing beside them.
func ribbonProxyPinClips(
  _ windows: [RibbonProxyWindow], under pins: Set<WindowID>, cornerRadii: [WindowID: Double]
) -> [WindowID: Range<Double>] {
  let pinned = windows.filter { pins.contains($0.id) && !$0.tucked }
  guard !pinned.isEmpty else { return [:] }
  // Another workspace sliding at the same time is a screen away: none of its windows is level with the pin.
  func together(_ a: RibbonProxyWindow, _ b: RibbonProxyWindow) -> Bool {
    a.to.y < b.to.y + b.to.height && b.to.y < a.to.y + a.to.height
  }
  var clips: [WindowID: Range<Double>] = [:]
  for window in windows where !window.pinned && !window.floats && !window.unmanaged
    && abs(window.from.x - window.to.x) < 1 && abs(window.from.width - window.to.width) < 1 {
    let left = window.to.x - 50, right = window.to.x + window.to.width + 50
    var span = (left, right), shown = (window.to.x, window.to.x + window.to.width)
    for pin in pinned where together(window, pin) {
      let radius = cornerRadii[pin.id] ?? defaultWindowCornerRadius
      if !pin.pinnedRight {
        if window.to.x < pin.to.x + pin.to.width {
          span.0 = max(span.0, pin.to.x + pin.to.width - radius); shown.0 = max(shown.0, pin.to.x + pin.to.width)
        }
      } else if window.to.x + window.to.width > pin.to.x {
        span.1 = min(span.1, pin.to.x + radius); shown.1 = min(shown.1, pin.to.x)
      }
    }
    if span != (left, right) { clips[window.id] = shown.1 - shown.0 < 1 ? span.0..<span.0 : span.0..<span.1 }
  }
  return clips
}

/// How long the overlay dissolves into the live desktop once the spring settles.
/// Resized windows cross-dissolve slightly longer so reflowed content blends seamlessly.
func ribbonProxyLandingFadeDuration(veiled: Bool, resized: Bool) -> CFTimeInterval {
  if veiled { return 0.18 }
  return resized ? 0.11 : 0.06
}

/// Content stays masked whenever the captured picture is larger than either end of the motion.
func ribbonProxyNeedsContentMask(picture: CGSize, from: CGSize, to: CGSize) -> Bool {
  picture.width > to.width + 0.5 || picture.height > to.height + 0.5
    || picture.width > from.width + 0.5 || picture.height > from.height + 0.5
}

/// Uneven corners: the picture can still have those of the place the window leaves, past the dim's.
func ribbonProxyNeedsContentMask(_ picture: WindowPicture, corners: WindowCorners, from: CGSize, to: CGSize) -> Bool {
  picture.needsCornerClip || !corners.areEven
    || ribbonProxyNeedsContentMask(picture: picture.size, from: from, to: to)
}

/// Glides a small landing adjustment over the exact fade duration so the card meets its native frame.
func ribbonProxyGlide(_ layer: CALayer, from: CGRect, to: CGRect,
  duration: CFTimeInterval, timing: CAMediaTimingFunctionName) {
  layer.frame = to
  guard from != to else { return }
  layer.removePositionAnimations(); layer.removeAnimation(forKey: "bounds.size")
  let fn = CAMediaTimingFunction(name: timing)
  let start = CGPoint(x: from.midX, y: from.midY), end = CGPoint(x: to.midX, y: to.midY)
  if start != end {
    let position = CABasicAnimation(keyPath: "position")
    position.fromValue = NSValue(point: start); position.toValue = NSValue(point: end)
    position.duration = duration; position.timingFunction = fn
    ribbonProxyStartNow(position, on: layer, key: "position")
  }
  if from.size != to.size {
    let size = CABasicAnimation(keyPath: "bounds.size")
    size.fromValue = NSValue(size: from.size); size.toValue = NSValue(size: to.size)
    size.duration = duration; size.timingFunction = fn
    ribbonProxyStartNow(size, on: layer, key: "bounds.size")
  }
}

/// The window the desktop showed lit as a motion starts: the focus the motion leaves, or
/// one that just lost focus and is still fading.
func ribbonLitWindowID(
  focus: (current: WindowID?, previous: WindowID?), selected: WindowID?, sinceFocusChange: CFTimeInterval
) -> WindowID? {
  if focus.current != selected { return focus.current }
  return sinceFocusChange < windowDimFadeDuration ? focus.previous : nil
}

/// A card starts as the desktop shows its window: lit only if it was lit on screen.
func ribbonCardDimStart(lit: Bool, onScreen: Bool, inactiveDim: Float) -> Float {
  lit && onScreen ? 0 : inactiveDim
}

/// Velocity of the overlay spring `from` → `to`, launched at `velocity`, after `elapsed` seconds.
func ribbonProxySpringVelocity(from: CGPoint, to: CGPoint, elapsed: TimeInterval,
  velocity: Double = 0, spring: AnimationConfig? = nil) -> CGPoint {
  let factor = (spring ?? RibbonProxyStore.shared.spring).rate(after: max(elapsed, 0), velocity: velocity)
  return CGPoint(x: (to.x - from.x) * factor, y: (to.y - from.y) * factor)
}

/// Size velocity of the overlay spring `from` → `to`, launched at `velocity`, after `elapsed` seconds.
func ribbonProxySpringSizeVelocity(from: CGSize, to: CGSize, elapsed: TimeInterval,
  velocity: Double = 0, spring: AnimationConfig? = nil) -> CGSize {
  let factor = (spring ?? RibbonProxyStore.shared.spring).rate(after: max(elapsed, 0), velocity: velocity)
  return CGSize(width: (to.width - from.width) * factor, height: (to.height - from.height) * factor)
}

/// A window mid-flight: its planned start, where it is drawn, and its velocities.
typealias RibbonProxyDrawn = (from: CGRect, drawn: CGRect, velocity: CGPoint, sizeVelocity: CGSize, floats: Bool)

/// Where a window entering mid-flight starts: as far from its planned start as its nearest
/// drawn neighbour in its row, at the edge they share, moving with it. A window that stays
/// put (parked on another workspace) rides nothing: carried, it crossed the screen back to its slot.
func ribbonProxyEnteringStart(_ from: CGRect, to: CGRect, beside drawn: [RibbonProxyDrawn]) -> (from: CGRect, velocity: CGPoint)? {
  guard from != to else { return nil }
  func gap(_ other: CGRect) -> Double { max(other.minX - from.maxX, from.minX - other.maxX) }
  guard let neighbour = drawn.filter({ $0.from.minY < from.maxY && from.minY < $0.from.maxY })
    .min(by: { gap($0.from) < gap($1.from) }) else { return nil }
  let dx = neighbour.from.midX < from.midX
    ? neighbour.drawn.maxX - neighbour.from.maxX : neighbour.drawn.minX - neighbour.from.minX
  return (from.offsetBy(dx: dx, dy: neighbour.drawn.minY - neighbour.from.minY), neighbour.velocity)
}

/// Projects `(vx, vy)` onto travel `(dx, dy)` as a CASpringAnimation initialVelocity, clamped to `[-omega, omega]`.
private func ribbonProxyLaunchVelocity(vx: Double, vy: Double, dx: Double, dy: Double, omega: Double) -> Double {
  let squared = dx * dx + dy * dy
  guard squared > 1 else { return 0 }
  return min(max((vx * dx + vy * dy) / squared, -omega), omega)
}

/// Returns the launch velocities applied, each as a fraction of its travel per second.
@discardableResult
func ribbonProxyMove(_ layer: CALayer, from: CGRect, to: CGRect, velocity: CGPoint = .zero,
  sizeVelocity: CGSize = .zero, spring: AnimationConfig? = nil,
  at begin: CFTimeInterval? = nil) -> (position: Double, size: Double) {
  layer.frame = to
  // A still layer gets no spring: a sublayer animated in place under its moving window made
  // the compositor redraw the whole tree each frame, about three dropped frames per motion.
  guard from != to else {
    layer.removePositionAnimations(); layer.removeAnimation(forKey: "bounds.size")
    return (0, 0)
  }
  layer.removePositionAnimations()
  let config = spring ?? RibbonProxyStore.shared.spring
  let omega = config.omega
  var positionLaunch = 0.0
  let start = CGPoint(x: from.midX, y: from.midY), end = CGPoint(x: to.midX, y: to.midY)
  if start != end {
    let position = ribbonProxySpringAnimation("position", spring: config)
    position.fromValue = NSValue(point: start); position.toValue = NSValue(point: end)
    position.initialVelocity = ribbonProxyLaunchVelocity(
      vx: velocity.x, vy: velocity.y, dx: end.x - start.x, dy: end.y - start.y, omega: omega)
    position.duration = position.settlingDuration
    ribbonProxyStartNow(position, on: layer, at: begin)
    positionLaunch = position.initialVelocity
  }
  // An unchanged size is not animated: the compositor then only translates the layer.
  var sizeLaunch = 0.0
  if from.size != to.size {
    let size = ribbonProxySpringAnimation("bounds.size", spring: config)
    size.fromValue = NSValue(size: from.size); size.toValue = NSValue(size: to.size)
    size.initialVelocity = ribbonProxyLaunchVelocity(
      vx: sizeVelocity.width, vy: sizeVelocity.height,
      dx: to.width - from.width, dy: to.height - from.height, omega: omega)
    size.duration = size.settlingDuration
    ribbonProxyStartNow(size, on: layer, at: begin)
    sizeLaunch = size.initialVelocity
  } else {
    layer.removeAnimation(forKey: "bounds.size")
  }
  return (positionLaunch, sizeLaunch)
}


/// Moves `layer` to `to`, springing over the remainder on top of the motions already
/// under way, so a retarget keeps their velocity. `shift` points of the move follow at
/// once: the strip scrolling under the pointer.
func ribbonProxyRetarget(_ layer: CALayer, to: CGRect, following shift: CGFloat) {
  let presented = layer.presentation() ?? layer
  var start = CGPoint(x: layer.position.x + shift, y: layer.position.y)
  // A layout's own motion runs from absolute values: it continues from where it shows.
  if layer.animation(forKey: "position") != nil {
    start = CGPoint(x: presented.position.x + shift, y: presented.position.y)
    layer.removePositionAnimations()
  }
  let size = presented.bounds.size
  layer.removeAnimation(forKey: "bounds.size")
  layer.frame = to
  let offset = CGPoint(x: start.x - layer.position.x, y: start.y - layer.position.y)
  if hypot(offset.x, offset.y) >= 0.5 {
    let spring = ribbonProxySpringAnimation("position")
    spring.isAdditive = true
    spring.fromValue = NSValue(point: offset); spring.toValue = NSValue(point: .zero)
    ribbonProxyStartNow(spring, on: layer, key: ribbonProxyRetargetKey + UUID().uuidString)
  }
  if size != to.size { ribbonProxySpring(layer, "bounds.size", NSValue(size: size), NSValue(size: to.size)) }
}

/// Finishes, on top of a gesture that places `layer` along one axis, the motion it had across it.
private func ribbonProxyDrift(_ layer: CALayer, from offset: CGPoint, velocity: CGPoint) {
  guard hypot(offset.x, offset.y) >= 1 else { return }
  let spring = ribbonProxySpringAnimation("position")
  spring.isAdditive = true
  spring.fromValue = NSValue(point: offset); spring.toValue = NSValue(point: .zero)
  spring.initialVelocity = ribbonProxyLaunchVelocity(vx: velocity.x, vy: velocity.y,
    dx: -offset.x, dy: -offset.y, omega: RibbonProxyStore.shared.spring.omega)
  spring.duration = spring.settlingDuration
  ribbonProxyStartNow(spring, on: layer, key: ribbonProxyDriftKey)
}

private let ribbonProxyRetargetKey = "retarget."
private let ribbonProxyDriftKey = "drift"

extension CALayer {
  private static let fullSizeKey = "ribbonProxyFullSize"
  var isCropped: Bool { value(forKey: Self.fullSizeKey) != nil }

  /// Draws only `span` of a card, in its own points. The anchor keeps the card's centre at its
  /// position, so motions and gestures move it as before.
  func crop(to span: ClosedRange<CGFloat>) {
    uncrop()
    let full = bounds.size
    let shown = CGRect(x: span.lowerBound, y: -100, width: span.upperBound - span.lowerBound, height: full.height + 200)
    setValue(NSValue(size: full), forKey: Self.fullSizeKey)
    bounds = shown; masksToBounds = true
    anchorPoint = CGPoint(x: (full.width / 2 - shown.minX) / shown.width, y: (full.height / 2 - shown.minY) / shown.height)
  }

  func uncrop() {
    guard let full = value(forKey: Self.fullSizeKey) as? NSValue else { return }
    setValue(nil, forKey: Self.fullSizeKey)
    masksToBounds = false; anchorPoint = CGPoint(x: 0.5, y: 0.5)
    bounds = CGRect(origin: .zero, size: full.sizeValue)
  }

  /// Where the card is drawn now, whole even while cropped.
  var drawnFrame: CGRect {
    let drawn = presentation() ?? self
    guard let full = (value(forKey: Self.fullSizeKey) as? NSValue)?.sizeValue else { return drawn.frame }
    return CGRect(x: drawn.position.x - full.width / 2, y: drawn.position.y - full.height / 2,
      width: full.width, height: full.height)
  }

  /// The absolute motion and everything stacked on it; a gesture keeps the drift across its axis.
  func removePositionAnimations(keepingDrift: Bool = false) {
    for key in animationKeys() ?? [] where key == "position" || key.hasPrefix(ribbonProxyRetargetKey)
      || key == ribbonProxyDriftKey && !keepingDrift {
      removeAnimation(forKey: key)
    }
  }
}

/// The pointer's carried window: lifted while carried, then released into its slot.
