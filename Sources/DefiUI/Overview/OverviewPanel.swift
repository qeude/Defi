import AppKit
import DefiCore
import DefiModel
import Metal
import DefiMacOS

@MainActor
protocol OverviewViewDelegate: AnyObject {
  func overviewView(_ view: OverviewView, clickedAt point: NSPoint)
  /// Accessibility pressed this card, which another card may cover.
  func overviewView(_ view: OverviewView, pressed windowID: WindowID)
  func overviewView(_ view: OverviewView, movedPointerTo point: NSPoint)
  func overviewView(_ view: OverviewView, beganDragging windowID: WindowID, at: NSPoint)
  func overviewView(_ view: OverviewView, draggedTo: NSPoint)
  func overviewView(_ view: OverviewView, endedDraggingAt: NSPoint)
  func overviewView(
    _ view: OverviewView,
    scrolled delta: NSPoint,
    hasPreciseScrollingDeltas: Bool,
    scrollsStrip: Bool,
    at: NSPoint
  )
  /// The fingers lifted or the fling stopped; true when the view springs back to the windows.
  func overviewViewEndedScroll(_ view: OverviewView) -> Bool
  func overviewView(_ view: OverviewView, rightDraggedBy deltaX: Double, at: NSPoint)
  func overviewView(_ view: OverviewView, pageWorkspace: WorkspaceID, direction: Int)
}

/// ProMotion: without a preference the compositor may settle for 60 Hz.
let overviewAnimationFrameRate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

@MainActor
final class OverviewPanel {
  static let wallpaperFadeDuration = 0.16
  let monitorID: MonitorID
  let usesCapturedDesktop: Bool
  private let keyPanel: OverviewKeyPanel
  private let offscreen: Bool
  var window: NSPanel { keyPanel }
  let view: OverviewView
  var isKeyWindow: Bool { keyPanel.isKeyWindow }
  var isFilterInputFocused: Bool { keyPanel.isKeyWindow && keyPanel.firstResponder === view.filterField }
  var onKeyStateChanged: ((Bool) -> Void)? {
    get { keyPanel.onKeyStateChanged }
    set { keyPanel.onKeyStateChanged = newValue }
  }
  private let desktopView: NSView
  private let rootView: NSView
  let glassView: NSView
  private var surfaceScene: OverviewSurfaceScene?
  /// A scene handed back to the cards, while its pictures dissolve into them.
  private var dissolvingScene: OverviewSurfaceScene?
  private var previewClosingScene: OverviewPreviewClosingScene?
  /// The wallpaper left over the menu bar and the Dock while they fade back in.
  private var barCover: CALayer?
  var hasSurfaceScene: Bool { surfaceScene != nil || previewClosingScene != nil }
  var surfacePresentedFrameCount: Int { surfaceScene?.presentedFrameCount ?? 0 }
  private(set) var surfaceTask: Task<Void, Never>?
  /// A closing zoom over a transparent panel: the frosted glass stays, and hides the parked windows
  /// on their way back until the cards land on them.
  private var holdsGlass = false
  /// What fades with the zoom.
  private var fadingView: NSView { holdsGlass ? view : glassView }
  private var invalidatedSurfaceWindowIDs = Set<WindowID>()
  private var surfaceGeneration: UInt64 = 0
  var openingTransitionChanged: ((String) -> Void)?
  /// Once the zoom's first pose is on screen, over the windows, or gives way to the plain Overview.
  var openingPresented: (() -> Void)?
  /// The cards take over from a zoom that a scroll carried.
  var openingFinished: (() -> Void)?
  private var openingTransitionInProgress = false {
    // Captures and window reads load the WindowServer that composites the zoom.
    didSet {
      guard oldValue != openingTransitionInProgress else { return }
      RibbonProxyStore.shared.setOverviewZooming(openingTransitionInProgress, monitorID)
    }
  }
  private var surfaceStartPending = false
  private var closingHoldGeneration: UInt64 = 0
  /// The fingers hold the zoom: a newer layout waits for them to let go.
  var surfaceHeld = false { didSet { if !surfaceHeld { progressChase.stop() } } }
  /// Draws the fingers' progress at every refresh: the trackpad reports at 60 Hz.
  private lazy var progressChase = OverviewProgressChase { [weak self] progress in
    self?.surfaceScene?.setProgress(progress)
    self?.previewClosingScene?.setProgress(progress)
    self?.fadeGlass(to: progress, spring: nil)
  }
  /// The windows matched the scene when the fingers began zooming it back.
  private var closingVerified = false
  private lazy var presentationProbe = OverviewPresentationProbe(host: rootView.layer)
  // The captured desktop shown, forgotten with the images so a reopen shows it again.
  var capturedDesktop: CGImage?

  init(
    monitorID: MonitorID,
    screen: NSScreen,
    usesCapturedDesktop: Bool,
    offscreen: Bool = false,
    delegate: OverviewViewDelegate
  ) {
    self.offscreen = offscreen
    self.monitorID = monitorID
    self.usesCapturedDesktop = usesCapturedDesktop
    view = OverviewView(monitorID: monitorID, delegate: delegate)
    desktopView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
    keyPanel = OverviewKeyPanel(
      contentRect: screen.frame,
      styleMask: [.borderless],
      backing: .buffered,
      defer: false,
      screen: screen
    )
    keyPanel.setFrame(screen.frame, display: false)
    keyPanel.title = "Defi Overview"
    keyPanel.setAccessibilityLabel(String(localized: "Defi Overview"))
    keyPanel.isOpaque = usesCapturedDesktop
    keyPanel.backgroundColor = usesCapturedDesktop ? .black : .clear
    keyPanel.hasShadow = false
    keyPanel.hidesOnDeactivate = false
    keyPanel.isReleasedWhenClosed = false
    keyPanel.isExcludedFromWindowsMenu = true
    keyPanel.animationBehavior = .none
    keyPanel.level = .statusBar
    keyPanel.collectionBehavior = [
      .canJoinAllSpaces,
      .fullScreenAuxiliary,
      .stationary,
      .ignoresCycle,
    ]
    keyPanel.sharingType = .readOnly
    rootView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
    rootView.wantsLayer = true
    rootView.layer?.backgroundColor = usesCapturedDesktop
      ? NSColor.black.cgColor
      : NSColor.clear.cgColor
    rootView.autoresizingMask = [.width, .height]
    desktopView.wantsLayer = true
    desktopView.layer?.backgroundColor = usesCapturedDesktop
      ? NSColor.black.cgColor
      : NSColor.clear.cgColor
    desktopView.layer?.contentsGravity = .resizeAspectFill
    desktopView.layer?.contentsScale = screen.backingScaleFactor
    desktopView.layer?.masksToBounds = true
    desktopView.autoresizingMask = [.width, .height]
    let glassFrame = NSRect(origin: .zero, size: screen.frame.size)
    view.frame = glassFrame
    view.wantsLayer = true
    view.autoresizingMask = [.width, .height]
    // Not NSGlassEffectView: it looks the same here, and its full-screen fade held the
    // compositor 100 to 170 ms at each opening and closing.
    let material = NSVisualEffectView(frame: glassFrame)
    material.material = .hudWindow
    material.blendingMode = usesCapturedDesktop ? .withinWindow : .behindWindow
    material.state = .active
    material.addSubview(view)
    glassView = material
    glassView.appearance = NSAppearance(named: .darkAqua)
    glassView.autoresizingMask = [.width, .height]
    rootView.addSubview(desktopView)
    rootView.addSubview(glassView)
    window.contentView = rootView
    rootView.layoutSubtreeIfNeeded()
  }

  func setDesktopImage(_ image: NSImage, fadeDuration: TimeInterval = 0) {
    if usesCapturedDesktop {
      if fadeDuration > 0, desktopView.layer?.contents != nil {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = fadeDuration
        transition.preferredFrameRateRange = overviewAnimationFrameRate
        desktopView.layer?.add(transition, forKey: "desktopImage")
      }
      desktopView.layer?.contents = image
    }
    view.setDesktopImage(image, fadeDuration: fadeDuration)
  }

  func show(fadeDuration: TimeInterval = 0) {
    cancelSurfaceTransition()
    restoreWallpaperFade()
    view.wantsLayer = true
    window.alphaValue = 1
    if fadeDuration > 0, let layer = rootView.layer {
      let opaque = window.isOpaque
      let background = window.backgroundColor
      let generation = surfaceGeneration
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 0
      fade.duration = fadeDuration
      fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
      fade.preferredFrameRateRange = overviewAnimationFrameRate
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      window.isOpaque = false
      window.backgroundColor = .clear
      layer.add(fade, forKey: "overview-wallpaper-fade")
      CATransaction.commit()
      surfaceTask = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(fadeDuration)) } catch { return }
        guard !Task.isCancelled, let self, surfaceGeneration == generation else { return }
        window.isOpaque = opaque
        window.backgroundColor = background
        surfaceTask = nil
      }
    }
    if !offscreen { window.orderFrontRegardless() }
  }

  func hide() {
    resignFilterInput()
    window.ignoresMouseEvents = true
    window.orderOut {
      cancelSurfaceTransition(reason: "hide")
      discardImages()
    }
  }

  /// Shows the zoom's first pose, which matches the desktop; `startSurfaceSceneWhenPresented` moves it.
  /// The panel covers the menu bar and Dock at once, also for a swipe: masking it to fade them
  /// made the compositor render the whole screen offscreen at every frame, 33-58 ms on the first.
  /// Over a closing zoom still under way the first pose is the one on screen instead: returns true,
  /// and the zoom has nothing to wait for.
  @discardableResult
  func presentSurfaceScene(_ scene: OverviewSurfaceScene, windowIDs: Set<WindowID>) -> Bool {
    let shown = closingProgress ?? 0, heldGlass = shown > 0 && holdsGlass
    cancelSurfaceTransition()
    restoreWallpaperFade()
    surfaceScene = scene
    progressChase.reset(to: shown)
    openingTransitionInProgress = true
    openingTransitionChanged?("started(\(scene.openingContentDescription))")
    view.suppressedSurfaceWindowIDs = windowIDs
    view.displayIfNeeded()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    scene.cover(at: shown, with: view.cardCopy)
    // Not 0: the glass and its cards render once during the still first pose, so the first
    // moving frame of the zoom does not pay for them. The tint is invisible at this alpha.
    // Glass a closing zoom held still hides the windows: the cards alone fade back in.
    holdsGlass = heldGlass
    fadingView.alphaValue = max(shown, 0.002)
    if shown > 0 { scene.setProgress(shown) }
    rootView.layer?.addSublayer(scene.layer)
    CATransaction.commit()
    window.alphaValue = 1
    if !offscreen { window.orderFrontRegardless() }
    window.displayIfNeeded()
    surfaceStartPending = true
    return shown > 0
  }

  /// How much of the Overview a closing zoom still shows: its glass fades on the cards' own curve.
  private var closingProgress: Double? {
    guard hasSurfaceScene, let glass = fadingView.layer else { return nil }
    // Core Animation keeps one presentation per commit: without this it is as old as this turn of the main thread.
    CATransaction.flush()
    return glass.presentation().map { Double($0.opacity) }
  }

  /// Starts the zoom once its first pose is on screen. A cold panel can take several
  /// frames to appear, and a zoom whose clock ran meanwhile would show only its end.
  func startSurfaceSceneWhenPresented() {
    let generation = surfaceGeneration, requested = CACurrentMediaTime()
    surfaceTask = Task { [weak self] in
      // A late or missing report never holds the zoom longer than this.
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      self?.startSurfaceScene(generation: generation, requested: requested)
    }
    let reported = presentationProbe?.notifyWhenPresented { [weak self] in
      Task { @MainActor in
        self?.startSurfaceScene(generation: generation, requested: requested)
      }
    } ?? false
    if !reported { startSurfaceScene(generation: generation, requested: requested) }
  }

  private func startSurfaceScene(generation: UInt64, requested: CFTimeInterval) {
    guard surfaceStartPending, surfaceGeneration == generation else { return }
    openingTransitionChanged?("presented(ms:\(Int((CACurrentMediaTime() - requested) * 1_000)))")
    reportPresented()
    finishSurfaceOpening(lead: zoomLead)
  }

  private func reportPresented() {
    let report = openingPresented
    openingPresented = nil
    report?()
  }

  /// How long a zoom from rest waits before it moves, unlike one the fingers already moved. The
  /// compositor takes about 60 ms to take in the new panel, and a zoom started sooner showed
  /// those 60 ms in three frames. On a display with adaptive refresh a still lead that long made
  /// the compositor run ribbon motions at 80 Hz, so the zoom waits two frames there.
  private var zoomLead: CFTimeInterval {
    let frames = 2 / Double(max(window.screen?.maximumFramesPerSecond ?? 60, 1))
    guard let screen = window.screen,
      screen.minimumRefreshInterval == screen.maximumRefreshInterval else { return frames }
    return max(frames, 0.06)
  }

  /// Holds the zoom where the fingers put it, `progress` of the way into the Overview.
  func setSurfaceProgress(_ progress: Double) {
    guard hasSurfaceScene else { return }
    surfaceHeld = true
    surfaceStartPending = false
    surfaceTask?.cancel()
    surfaceTask = nil
    progressChase.chase(progress, on: window.screen)
  }

  /// Plays the rest of the opening from the pose on screen.
  func finishSurfaceOpening(lead: CFTimeInterval = 0, spring: OverviewSpring = .zoom) {
    guard openingTransitionInProgress, let scene = surfaceScene else { return }
    let generation = surfaceGeneration
    surfaceStartPending = false
    surfaceTask?.cancel()
    progressChase.stop()
    scene.animate(opening: true, lead: lead, spring: spring)
    MotionSignpost.span("overview-zoom", spring.duration, after: lead)
    fadeGlass(to: 1, lead: lead, spring: spring)
    surfaceTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(spring.duration + lead)) } catch { return }
      guard !Task.isCancelled, let self, surfaceGeneration == generation else { return }
      // One commit: released cards draw in the frame their zoom layers leave, never a frame apart.
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      openingTransitionInProgress = false
      openingTransitionChanged?("completed")
      glassView.alphaValue = 1
      view.suppressedSurfaceWindowIDs.subtract(scene.finishOpening())
      view.displayIfNeeded()
      if scene.nativeFrames.isEmpty {
        scene.layer.removeFromSuperlayer()
        surfaceScene = nil
      } else if !scene.showsPictures {
        scene.layer.removeFromSuperlayer()
      }
      if scene.isCarried { openingFinished?() }
      CATransaction.commit()
      surfaceTask = nil
    }
  }

  func setFilterDimmed(_ ids: Set<WindowID>, animated: Bool) {
    surfaceScene?.setFilterDimmed(ids, animated: animated)
  }

  /// Whether the windows are where the scene would land. Behind a transparent panel they are
  /// parked, and return there as it closes.
  private func canLand(_ scene: OverviewSurfaceScene, on screen: NSScreen) -> Bool {
    !usesCapturedDesktop || scene.matchesNativeFrames(screen: screen)
  }

  /// Puts the scene's windows back over the cards that hold their place at rest.
  private func liftSurfaceScene(_ scene: OverviewSurfaceScene) {
    holdsGlass = !usesCapturedDesktop
    // Core Animation fades a layer in by default, and the cards below would show through it.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if scene.layer.superlayer == nil {
      view.displayIfNeeded()
      scene.cover(at: 1, with: view.cardCopy)
    }
    view.suppressedSurfaceWindowIDs = Set(scene.nativeFrames.keys)
    rootView.layer?.addSublayer(scene.layer)
    CATransaction.commit()
  }

  /// Lifts the open Overview's windows above its cards, so the fingers can zoom them back.
  func beginSurfaceClosing() -> Bool {
    closingVerified = false
    guard !openingTransitionInProgress, let surfaceScene, let screen = window.screen,
      canLand(surfaceScene, on: screen) else { return false }
    surfaceTask?.cancel()
    liftSurfaceScene(surfaceScene)
    progressChase.reset(to: 1)
    closingVerified = true
    return true
  }

  /// The same for an Overview that scrolled away from its opening zoom.
  func beginPreviewClosing(_ scene: OverviewPreviewClosingScene) -> Bool {
    guard !openingTransitionInProgress, surfaceScene == nil else { return false }
    let shown = showPreviewScene(scene) ?? 1
    progressChase.reset(to: shown)
    if shown == 1 { scene.setProgress(1) }
    return true
  }

  /// Returns a zoom the fingers took back toward the desktop to the open Overview.
  func restoreSurfaceScene(spring: OverviewSpring) {
    guard !openingTransitionInProgress, hasSurfaceScene else { return }
    // Back open, the windows may move again before a later close.
    closingVerified = false
    progressChase.stop()
    surfaceScene?.animate(opening: true, spring: spring)
    MotionSignpost.span("overview-zoom", spring.duration)
    fadeGlass(to: 1, spring: spring)
    guard previewClosingScene != nil || surfaceScene?.showsPictures == false else { return }
    previewClosingScene?.animate(opening: true, spring: spring)
    let generation = surfaceGeneration
    surfaceTask?.cancel()
    surfaceTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(spring.duration)) } catch { return }
      guard !Task.isCancelled, let self, surfaceGeneration == generation else { return }
      dropPreviewScene()
      giveBackPlainCards()
    }
  }

  /// Without previews a zoom moves copies of the cards, which go stale once the Overview rests.
  private func giveBackPlainCards() {
    guard let surfaceScene, !surfaceScene.showsPictures else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    view.suppressedSurfaceWindowIDs = []
    view.displayIfNeeded()
    surfaceScene.layer.removeFromSuperlayer()
    CATransaction.commit()
  }

  /// Hands a held zoom's windows back to the cards, in one commit.
  func dropPreviewScene() {
    guard previewClosingScene != nil else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    cancelSurfaceTransition()
    view.displayIfNeeded()
    CATransaction.commit()
  }

  /// Captures load the WindowServer that composites the closing zoom: none start until it lands.
  private func holdCaptures(for seconds: TimeInterval) {
    RibbonProxyStore.shared.setOverviewZooming(true, monitorID)
    closingHoldGeneration &+= 1
    let generation = closingHoldGeneration
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self, monitorID] in
      if let self { guard closingHoldGeneration == generation, !openingTransitionInProgress else { return } }
      RibbonProxyStore.shared.setOverviewZooming(false, monitorID)
    }
  }

  func hideSurfaceSceneIfUnchanged(focusedWindowID: WindowID?, fromRest: Bool,
    spring: OverviewSpring = .zoom) -> Bool {
    // The fingers zooming it back just checked the windows: no second WindowServer read at release.
    guard let surfaceScene, let screen = window.screen,
      (!fromRest && closingVerified) || canLand(surfaceScene, on: screen) else { return false }
    closingVerified = false
    surfaceScene.focusedWindowID = focusedWindowID
    // After a few seconds open, the compositor held a zoom started at once on its first frame
    // for 40 to 70 ms: it starts after that instead, unless the scene is already moving.
    let lead = fromRest && !openingTransitionInProgress ? zoomLead : 0
    if openingTransitionInProgress {
      openingTransitionInProgress = false
      openingTransitionChanged?("interrupted(exit)")
    }
    surfaceTask?.cancel()
    progressChase.stop()
    surfaceGeneration &+= 1
    let generation = surfaceGeneration
    liftSurfaceScene(surfaceScene)
    surfaceScene.animate(opening: false, lead: lead, spring: spring)
    MotionSignpost.span("overview-zoom", spring.duration, after: lead)
    holdCaptures(for: spring.duration + lead)
    fadeGlass(to: 0, lead: lead, spring: spring)
    let landing = holdsGlass ? spring.nearlyLanded : spring.duration
    surfaceTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(landing + lead)) } catch { return }
      guard !Task.isCancelled, let self, surfaceGeneration == generation else { return }
      if holdsGlass { dissolve() }
      else { await fadeInBars(clearOf: Array(surfaceScene.nativeFrames.values), generation: generation) }
    }
    return true
  }

  func hidePreviewScene(_ scene: OverviewPreviewClosingScene, fromRest: Bool,
    spring: OverviewSpring = .zoom) {
    let isMoving = showPreviewScene(scene, spring: spring) != nil
    // The same compositor hold as the surface zoom's, unless the zoom already moves.
    let lead = fromRest && !isMoving ? zoomLead : 0
    let generation = surfaceGeneration
    let zoomsWallpaper = scene.zoomsWallpaper
    scene.animate(lead: lead, spring: spring)
    MotionSignpost.span("overview-zoom", spring.duration, after: lead)
    holdCaptures(for: spring.duration + lead)
    fadeGlass(to: 0, lead: lead, spring: spring)
    let landing = holdsGlass ? spring.nearlyLanded : spring.duration
    surfaceTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(landing + lead)) } catch { return }
      guard !Task.isCancelled, let self, surfaceGeneration == generation else { return }
      if holdsGlass || zoomsWallpaper { dissolve() }
      else { await fadeInBars(clearOf: scene.landingFrames, generation: generation) }
    }
  }

  /// Lays `scene` over the cards it zooms. Over a zoom under way it leaves from the poses on
  /// screen, not from the open Overview, and returns how much of the Overview they show.
  private func showPreviewScene(_ scene: OverviewPreviewClosingScene, spring: OverviewSpring = .zoom) -> Double? {
    let isMoving = openingTransitionInProgress || previewClosingScene != nil
    let shown = isMoving ? closingProgress : nil, heldGlass = holdsGlass
    if let shown, let frames = previewClosingScene?.shownFrames ?? surfaceScene?.shownFrames {
      scene.start(from: frames, progress: shown)
    }
    cancelSurfaceTransition()
    if let shown {
      holdsGlass = heldGlass
      fadingView.alphaValue = shown
      // Glass still coming in goes on until it hides the parked windows.
      if !usesCapturedDesktop, !heldGlass { fadeGlass(to: 1, spring: spring) }
    }
    holdsGlass = !usesCapturedDesktop
    view.displayIfNeeded()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    scene.cover(at: shown ?? 1, with: view.cardCopy)
    view.suppressedSurfaceWindowIDs = scene.windowIDs
    previewClosingScene = scene
    rootView.layer?.addSublayer(scene.layer)
    CATransaction.commit()
    return shown
  }

  /// Fades the whole panel out, wallpaper included: ahead of a macOS Space slide it must not ride,
  /// and for a closing that cannot zoom.
  func fadeOut() {
    cancelSurfaceTransition(reason: "fade-out")
    dissolve()
  }

  /// From the opacity on screen, so a second call adds no flash.
  private func dissolve() {
    let generation = surfaceGeneration
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = (rootView.layer?.presentation() ?? rootView.layer)?.opacity
    fade.duration = Self.wallpaperFadeDuration
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    fade.preferredFrameRateRange = overviewAnimationFrameRate
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.ignoresMouseEvents = true
    rootView.layer?.opacity = 0
    rootView.layer?.add(fade, forKey: "overview-wallpaper-fade")
    CATransaction.commit()
    surfaceTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(Self.wallpaperFadeDuration)) } catch { return }
      guard !Task.isCancelled, let self, surfaceGeneration == generation else { return }
      hide()
    }
  }

  /// Once the zoom landed: the windows show at once, and only the menu bar and the Dock fade in.
  /// Fading the whole wallpaper kept still pictures over a strip that a next command already moved.
  private func fadeInBars(clearOf windows: [CGRect], generation: UInt64) async {
    guard let cover = wallpaperOverBars(clearOf: windows) else { return hide() }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 1
    fade.duration = Self.wallpaperFadeDuration
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    fade.preferredFrameRateRange = overviewAnimationFrameRate
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.ignoresMouseEvents = true
    rootView.layer?.backgroundColor = NSColor.clear.cgColor
    desktopView.isHidden = true
    surfaceScene?.layer.removeFromSuperlayer()
    previewClosingScene?.layer.removeFromSuperlayer()
    barCover = cover
    rootView.layer?.addSublayer(cover)
    cover.opacity = 0
    cover.add(fade, forKey: "overview-bar-fade")
    CATransaction.commit()
    do { try await Task.sleep(for: .seconds(Self.wallpaperFadeDuration)) } catch { return }
    guard !Task.isCancelled, surfaceGeneration == generation else { return }
    hide()
  }

  /// The wallpaper cut to what macOS keeps for the menu bar and the Dock. Nil without one, or
  /// when a window reaches there, as a floating one can: the wallpaper would flash over it.
  private func wallpaperOverBars(clearOf windows: [CGRect]) -> CALayer? {
    guard usesCapturedDesktop, let wallpaper = desktopView.layer?.contents, let screen = window.screen else { return nil }
    let bounds = rootView.bounds
    let visible = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    let bars = [
      CGRect(x: 0, y: visible.maxY, width: bounds.width, height: bounds.maxY - visible.maxY),
      CGRect(x: 0, y: 0, width: bounds.width, height: visible.minY),
      CGRect(x: 0, y: visible.minY, width: visible.minX, height: visible.height),
      CGRect(x: visible.maxX, y: visible.minY, width: bounds.maxX - visible.maxX, height: visible.height),
    ].filter { $0.width >= 1 && $0.height >= 1 }
    let covered = windows.contains { frame in
      let window = CGRect(x: frame.minX, y: bounds.maxY - frame.maxY, width: frame.width, height: frame.height)
      return bars.contains { $0.insetBy(dx: 0.5, dy: 0.5).intersects(window) }
    }
    guard !bars.isEmpty, !covered else { return nil }
    let cover = CALayer()
    cover.frame = bounds
    // The bars do not overlap: fading each on its own spares a full-screen group pass.
    cover.allowsGroupOpacity = false
    for bar in bars {
      let clip = CALayer(), picture = CALayer()
      clip.frame = bar
      clip.masksToBounds = true
      picture.frame = bounds.offsetBy(dx: -bar.minX, dy: -bar.minY)
      picture.contents = wallpaper
      picture.contentsGravity = .resizeAspectFill
      picture.masksToBounds = true
      clip.addSublayer(picture)
      cover.addSublayer(clip)
    }
    return cover
  }

  /// Compositor-driven with a 120 Hz preference: an AppKit animator stays on the main
  /// thread's clock and never asks ProMotion for more than 60 Hz. Without a `spring`, at once.
  private func fadeGlass(to alpha: CGFloat, lead: CFTimeInterval = 0, spring: OverviewSpring?) {
    let view = fadingView
    guard let layer = view.layer, let spring else {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      view.layer?.removeAnimation(forKey: "overview-glass-fade")
      view.alphaValue = alpha
      CATransaction.commit()
      return
    }
    // On the cards' spring, so the glass settles with them.
    let fade = spring.animation("opacity")
    fade.fromValue = (layer.presentation() ?? layer).opacity
    if lead > 0 {
      fade.beginTime = layer.convertTime(CACurrentMediaTime() + lead, from: nil)
      fade.fillMode = .backwards
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    view.alphaValue = alpha
    layer.add(fade, forKey: "overview-glass-fade")
    CATransaction.commit()
  }

  private func cancelSurfaceTransition(reason: String = "replaced") {
    surfaceHeld = false
    closingVerified = false
    if openingTransitionInProgress {
      openingTransitionInProgress = false
      openingTransitionChanged?("interrupted(\(reason))")
    }
    surfaceGeneration &+= 1
    if surfaceStartPending { reportPresented() }
    surfaceStartPending = false
    surfaceTask?.cancel()
    surfaceTask = nil
    surfaceScene?.layer.removeFromSuperlayer()
    surfaceScene = nil
    previewClosingScene?.layer.removeFromSuperlayer()
    previewClosingScene = nil
    barCover?.removeFromSuperlayer()
    barCover = nil
    view.suppressedSurfaceWindowIDs = []
    glassView.layer?.removeAllAnimations()
    glassView.alphaValue = 1
    if holdsGlass {
      view.layer?.removeAnimation(forKey: "overview-glass-fade")
      view.alphaValue = 1
      holdsGlass = false
    }
  }

  // Reset only before ordering front; resetting while visible would flash the panel.
  private func restoreWallpaperFade() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    window.ignoresMouseEvents = false
    rootView.layer?.removeAnimation(forKey: "overview-wallpaper-fade")
    rootView.layer?.opacity = 1
    // No wallpaper captured yet: the real desktop shows through, not a black first frame.
    let hasWallpaper = usesCapturedDesktop && desktopView.layer?.contents != nil
    window.isOpaque = hasWallpaper
    window.backgroundColor = hasWallpaper ? .black : .clear
    let backing = (hasWallpaper ? NSColor.black : NSColor.clear).cgColor
    rootView.layer?.backgroundColor = backing
    desktopView.layer?.backgroundColor = backing
    desktopView.isHidden = false
    CATransaction.commit()
  }

  @discardableResult
  func invalidateSurfaceScene(ifProjectionChanged projection: OverviewProjection) -> Set<WindowID> {
    guard !surfaceHeld else { return [] }
    var ids = invalidatedSurfaceWindowIDs
    invalidatedSurfaceWindowIDs = []
    // A scroll carries a zoom under way; it hands over to the cards once it has opened.
    if let surfaceScene, surfaceScene.projection != projection,
      !openingTransitionInProgress || !surfaceScene.canCarry(to: projection) {
      ids.formUnion(dropSurfaceScene(surfaceScene, reason: "projection-changed"))
    }
    return ids
  }

  /// Hands the scene's windows back to the cards, which a dragged card must pass over.
  func releaseSurfaceScene() -> Set<WindowID> {
    guard !surfaceHeld, let surfaceScene else { return [] }
    return dropSurfaceScene(surfaceScene, reason: "drag")
  }

  private func dropSurfaceScene(_ surfaceScene: OverviewSurfaceScene, reason: String) -> Set<WindowID> {
    let ids = Set(surfaceScene.nativeFrames.keys)
    let sceneLayer = surfaceScene.layer
    // Without the scene, the closing zoom falls back to the Overview's pictures.
    if !openingTransitionInProgress { openingTransitionChanged?("dropped(\(reason))") }
    let isShown = sceneLayer.superlayer != nil
    cancelSurfaceTransition(reason: reason)
    guard isShown else { return ids }
    dissolvingScene = surfaceScene
    // The cards gain their titles below: the zoom's pictures dissolve instead of popping.
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 1
    fade.duration = 0.1
    fade.preferredFrameRateRange = overviewAnimationFrameRate
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    rootView.layer?.addSublayer(sceneLayer)
    sceneLayer.opacity = 0
    sceneLayer.add(fade, forKey: "overview-scene-fade")
    CATransaction.commit()
    Task {
      try? await Task.sleep(for: .seconds(fade.duration))
      sceneLayer.removeFromSuperlayer()
      if dissolvingScene === surfaceScene { dissolvingScene = nil }
    }
    return ids
  }

  func moveScene(to projection: OverviewProjection) {
    dissolvingScene?.follow(projection)
    previewClosingScene?.follow(projection)
    if openingTransitionInProgress, !surfaceHeld, let surfaceScene, surfaceScene.isCarried || surfaceScene.projection != projection {
      surfaceScene.carry(to: projection)
    }
  }

  func discardImages() {
    cancelSurfaceTransition()
    desktopView.layer?.contents = nil
    capturedDesktop = nil
    view.discardPreviewImages()
    view.setDesktopImage(nil)
  }

  func localPoint(fromScreen point: NSPoint) -> NSPoint {
    let windowPoint = window.convertPoint(fromScreen: point)
    return view.convert(windowPoint, from: nil)
  }

  func close() {
    hide()
    window.close()
  }

  func focusFilterInput() {
    keyPanel.allowsKey = true
    if !offscreen { keyPanel.makeKeyAndOrderFront(nil) }
    keyPanel.makeFirstResponder(view.filterField)
  }

  func resignFilterInput() {
    view.filterField.discardMarkedText()
    keyPanel.allowsKey = false
    if keyPanel.isKeyWindow { keyPanel.resignKey() }
  }
}

extension NSWindow {
  /// Hides the window and frees the pictures `clear` takes off its layers. WindowServer keeps a window's last contents
  /// until it has drawn the window without them, so the window is made invisible at once and goes out a few frames
  /// later. Showing it again sets `alphaValue` back to 1.
  func orderOut(clearing clear: () -> Void) {
    CATransaction.begin()
    // An implicit fade would hold the old picture, and never ends in a window that is out.
    CATransaction.setDisableActions(true)
    alphaValue = 0
    clear()
    CATransaction.commit()
    CATransaction.flush()
    // Closed again after a quick reopening, it waits its full time again.
    NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(orderOutIfInvisible), object: nil)
    perform(#selector(orderOutIfInvisible), with: nil, afterDelay: 0.05, inModes: [.common])
  }

  @objc private func orderOutIfInvisible() {
    if alphaValue == 0 { orderOut(nil) }
  }
}

/// Takes keyboard focus for the Overview filter's IME without activating Defi.
@MainActor
private final class OverviewKeyPanel: NSPanel {
  var allowsKey = false
  var onKeyStateChanged: ((Bool) -> Void)?

  override var canBecomeKey: Bool { allowsKey }
  override var canBecomeMain: Bool { false }

  override func becomeKey() {
    super.becomeKey()
    onKeyStateChanged?(true)
  }

  override func resignKey() {
    super.resignKey()
    onKeyStateChanged?(false)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // Only swallow unbound Command shortcuts; Control chords (e.g. Ctrl-K/J in Japanese IME) must reach keyDown.
    event.modifierFlags.contains(.command)
  }
}

/// Reports when the panel's next frame reaches the screen, through a one-pixel drawable.
@MainActor
final class OverviewPresentationProbe {
  private static let device = MTLCreateSystemDefaultDevice()
  private static let queue = device?.makeCommandQueue()
  private let layer = CAMetalLayer()

  init?(host: CALayer?) {
    guard let host, let device = Self.device else { return nil }
    layer.device = device
    layer.pixelFormat = .bgra8Unorm
    layer.isOpaque = false
    layer.drawableSize = CGSize(width: 1, height: 1)
    layer.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    host.addSublayer(layer)
  }

  func notifyWhenPresented(_ handler: @escaping @Sendable () -> Void) -> Bool {
    guard let drawable = layer.nextDrawable(), let buffer = Self.queue?.makeCommandBuffer() else { return false }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    buffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
    drawable.addPresentedHandler { _ in handler() }
    buffer.present(drawable)
    buffer.commit()
    return true
  }
}

/// The Overview's zoom: a critically damped spring. Its start speed stays under the spring's own
/// rate, so it never overshoots.
struct OverviewSpring {
  /// A zoom from rest, on Niri's `overview-open-close`: it is halfway after 60 ms.
  static let zoom = OverviewSpring(velocity: 0, remaining: 1, stiffness: 800)
  /// A swipe's release, as Mission Control's.
  static let releaseStiffness = 560.0
  let stiffness: Double
  /// Toward the end, in remaining distances per second, as `CASpringAnimation` reads it.
  let velocity: Double
  /// Until the zoom is a thousandth of the whole transition from its end.
  let duration: TimeInterval
  /// Until a hundredth is left, when a dissolve can start over the end of the zoom.
  let nearlyLanded: TimeInterval

  /// `velocity` is the transition's progress per second toward its end; `remaining` the share left.
  init(velocity: Double, remaining: Double, stiffness: Double) {
    let remaining = min(max(remaining, 0.001), 1), omega = stiffness.squareRoot()
    self.stiffness = stiffness
    let launch = min(max(velocity / remaining, -omega), omega)
    self.velocity = launch
    func time(until share: Double) -> TimeInterval {
      var time = 0.0
      while time * omega < 24, (1 + (omega - launch) * time) * exp(-omega * time) > share / remaining {
        time += 0.1 / omega
      }
      return max(time, 1.0 / 60)
    }
    duration = time(until: 0.001)
    nearlyLanded = time(until: 0.01)
  }

  func animation(_ keyPath: String) -> CASpringAnimation {
    let spring = CASpringAnimation(keyPath: keyPath)
    spring.mass = 1
    spring.stiffness = stiffness
    spring.damping = 2 * stiffness.squareRoot()
    spring.initialVelocity = velocity
    spring.duration = duration
    spring.preferredFrameRateRange = overviewAnimationFrameRate
    return spring
  }
}

/// Moves the zoom toward the fingers at every refresh of its display. Trackpad events come at
/// 60 Hz: drawn as they came, a 120 Hz display showed every pose for two refreshes.
@MainActor
final class OverviewProgressChase: NSObject {
  /// About one 120 Hz refresh: two events blend into the refreshes between them.
  private static let smoothing: CFTimeInterval = 0.014
  private var shown = 0.0, target = 0.0
  private var link: CADisplayLink?
  private var lastFrame: CFTimeInterval?
  private let draw: (Double) -> Void

  init(draw: @escaping (Double) -> Void) { self.draw = draw }

  /// The pose on screen, which the fingers move from.
  func reset(to progress: Double) {
    stop()
    (shown, target) = (progress, progress)
  }

  func chase(_ progress: Double, on screen: NSScreen?) {
    target = progress
    guard link == nil, let screen else { return }
    let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
    let rate = Float(max(screen.maximumFramesPerSecond, 1))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: min(80, rate), maximum: rate, preferred: rate)
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
    lastFrame = nil
  }

  @objc private func tick(_ link: CADisplayLink) {
    let frame = link.targetTimestamp
    let interval = frame - (lastFrame ?? link.timestamp)
    lastFrame = frame
    guard shown != target else { return }
    let next = target + (shown - target) * exp(-max(interval, 0) / Self.smoothing)
    shown = abs(next - target) < 0.0005 ? target : next
    draw(shown)
    CATransaction.flush()
  }
}
