import AppKit
import DefiCore
import DefiModel
import QuartzCore

@MainActor
final class BorderOverlay {
  private let segments: [WindowBorderSegmentKind: BorderSegment]
  /// One window-sized fill under the ring, made on first use: the inactive dim.
  private var dimSurface: BorderSegment?
  private var dimOpacity: Float = 0
  /// Above every normal window while no other window overlaps this one; nil until known.
  private var dimElevated: Bool?
  var dimElevation: Bool? { dimElevated }
  private var hasRing = true
  private var targetWindowNumber: Int
  private let now: () -> TimeInterval
  private var stacking: WindowBorderStacking?
  private var surfaces: [BorderSegment] { Array(segments.values) + (dimSurface.map { [$0] } ?? []) }
  private var dimStacking: WindowBorderStacking? {
    guard dimElevated == true else { return stacking }
    return WindowBorderStacking(
      targetWindowID: WindowID(rawValue: UInt64(targetWindowNumber)), activeWindowIsFrontmost: true,
      upperBoundWindowID: nil, upperBoundLevel: elevatedWindowDimLevel)
  }
  private var windowFrame: Rect?
  private var width = -1.0
  private var color: UInt32 = 0
  private var corners = WindowCorners(-1)
  /// The window's own corners, which the dim follows.
  private var baseCorners = WindowCorners(0)
  private var captureEnabled = false
  private var placement: WindowBorderPlacement = .inside
  private var visible = false
  private var opacityValue: Float = 0
  private var pendingOpacityReveal: Float?
  private var geometryNeedsRefresh = false

  var isVisible: Bool { visible }

  var frame: Rect? { windowFrame }

  var estimatedSurfacePixels: Int {
    surfaces.reduce(0) { $0 + $1.estimatedSurfacePixels }
  }

  /// The ring's opacity: 0 while the overlay holds only a dim.
  var opacity: Double { hasRing ? Double(opacityValue) : 0 }

  var orderingCount: Int { surfaces.reduce(0) { $0 + $1.orderingCount } }

  var dim: Double { Double(dimOpacity) }
  /// What the dim shows now, on its way to `dim` while it fades.
  var drawnDim: Float { dimSurface?.drawnOpacity ?? 0 }

  var showsDim: Bool { visible && !isPresentationHidden && dimOpacity > 0 && dimSurface?.isShown == true }

  var windowLevelRawValues: [Int] {
    segments.values.map(\.windowLevelRawValue)
  }

  var upperBoundWindowNumbers: [Int?] {
    segments.values.map(\.upperBoundWindowNumber)
  }

  var windowIDs: Set<CGWindowID> {
    Set(
      surfaces.compactMap { panel in
        guard panel.windowNumber > 0 else { return nil }
        return CGWindowID(panel.windowNumber)
      })
  }

  var ownedSurfaceWindowID: WindowID? {
    for segment in surfaces {
      guard let frame = segment.frame, frame.width > 0, frame.height > 0,
        segment.windowNumber > 0 else { continue }
      return WindowID(rawValue: UInt64(segment.windowNumber))
    }
    return nil
  }

  init(windowID: WindowID, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
    let targetWindowNumber = Int(windowID.rawValue)
    self.targetWindowNumber = targetWindowNumber
    self.now = now
    segments = Dictionary(
      uniqueKeysWithValues: WindowBorderSegmentKind.allCases.map {
        ($0, BorderSegment(targetWindowNumber: targetWindowNumber, now: now))
      }
    )
  }

  private(set) var isPresentationHidden = false
  func setPresentationHidden(_ hidden: Bool) {
    guard isPresentationHidden != hidden else { return }
    isPresentationHidden = hidden
    for segment in surfaces { segment.setPresentationHidden(hidden) }
  }

  private var orderingSuspended = false
  func setOrderingSuspended(_ suspended: Bool) {
    orderingSuspended = suspended
    for segment in surfaces { segment.orderingSuspended = suspended }
  }
  func spaceDidSettle() {
    for segment in surfaces { segment.spaceDidSettle() }
  }
  var collectionBehaviors: [NSWindow.CollectionBehavior] { surfaces.map(\.panelCollectionBehavior) }
  /// Off-screen panels count: they cannot fade in.
  var isOnActiveSpace: Bool { surfaces.allSatisfy(\.panelIsOnActiveSpace) }

  func retarget(to windowID: WindowID, preservingBacking: Bool = false, keepingVisible: Bool = false) {
    if preservingBacking, keepingVisible {
      pendingOpacityReveal = nil
    } else if preservingBacking {
      // Reuse only during a synchronous selection handoff, never as a hidden cache.
      for segment in surfaces { segment.makeTransparent() }
      opacityValue = 0
      pendingOpacityReveal = nil
      visible = false
      geometryNeedsRefresh = true
    } else {
      compactBacking()
    }
    targetWindowNumber = Int(windowID.rawValue)
    for segment in surfaces {
      segment.retarget(to: targetWindowNumber)
    }
    setDimElevated(nil)
  }

  /// A nil color draws no ring, leaving only the dim.
  func sync(
    frame: Rect,
    width: Double,
    color: UInt32?,
    windowCorners: WindowCorners,
    captureEnabled: Bool,
    placement: WindowBorderPlacement
  ) {
    // The geometry below redraws a ring that comes back: setRing would draw it once more first.
    if hasRing != (color != nil) {
      hasRing = color != nil
      geometryNeedsRefresh = true
    }
    _ = syncGeometry(
      frame: frame,
      width: width,
      windowCorners: windowCorners,
      captureEnabled: captureEnabled,
      placement: placement
    )
    if let color {
      updateAppearance(to: color)
    } else {
      _ = orderInTransparentIfNeeded()
    }
  }

  /// Takes the ring away and keeps the overlay, and its dim, on screen.
  func removeRing() {
    setRing(false)
    pendingOpacityReveal = nil
    opacityValue = 0
  }

  private func setRing(_ shown: Bool) {
    guard hasRing != shown else { return }
    hasRing = shown
    geometryNeedsRefresh = true
    guard let windowFrame else { return }
    _ = syncGeometry(
      frame: windowFrame, width: max(width, 0), windowCorners: baseCorners,
      captureEnabled: captureEnabled, placement: placement)
  }

  /// Fades a dim in when `animated`, and drops one at once, so the focused window brightens at once.
  func setDim(_ opacity: Float, animated: Bool) {
    guard opacity != dimOpacity else { return }
    // Hidden under a motion, nothing would show the fade: it lands at once.
    let fades = animated && opacity > dimOpacity && !isPresentationHidden
    dimOpacity = opacity
    if opacity > 0, dimSurface == nil {
      let surface = BorderSegment(targetWindowNumber: targetWindowNumber, now: now, fills: true)
      surface.setPresentationHidden(isPresentationHidden)
      surface.orderingSuspended = orderingSuspended
      if let dimStacking { surface.setStacking(dimStacking) }
      dimSurface = surface
      syncDimGeometry(drawingChanged: true)
      if visible, surface.frame != nil { surface.ensureOrderedIn() }
    }
    if fades {
      dimSurface?.fadeOpacity(to: opacity, duration: windowDimFadeDuration)
    } else {
      dimSurface?.setOpacityImmediately(opacity)
    }
  }

  /// Closes the dim's panel once the dim is off, rather than keeping a clear one.
  func releaseDim() {
    guard let dimSurface else { return }
    dimSurface.close()
    self.dimSurface = nil
    dimOpacity = 0
  }

  private func syncDimGeometry(drawingChanged: Bool) {
    guard let dimSurface, let windowFrame else { return }
    dimSurface.syncGeometry(
      WindowBorderSegmentGeometry(kind: .top, frame: windowFrame, pathOriginFromWindowBottom: .zero),
      windowFrame: windowFrame, width: 0, corners: baseCorners, captureEnabled: captureEnabled,
      drawingChanged: drawingChanged)
  }

  func syncGeometry(
    frame: Rect,
    width: Double,
    windowCorners: WindowCorners,
    captureEnabled: Bool,
    placement: WindowBorderPlacement = .inside
  ) -> Bool {
    // The outside ring renders against a frame expanded by the stroke width;
    // its corner radius grows by the same outset so the stroke keeps hugging
    // the real window curvature.
    let corners = placement == .outside ? windowCorners.outset(by: width) : windowCorners
    let dimCornersChanged = baseCorners != windowCorners
    let drawingChanged =
      windowFrame?.width != frame.width
      || windowFrame?.height != frame.height || self.width != width
      || self.corners != corners || self.placement != placement
    guard
      windowFrame != frame || self.width != width || self.corners != corners
        || self.captureEnabled != captureEnabled || self.placement != placement
        || geometryNeedsRefresh
    else {
      return false
    }
    let outset = placement == .outside ? width : 0
    let ringFrame = Rect(
      x: frame.x - outset,
      y: frame.y - outset,
      width: frame.width + outset * 2,
      height: frame.height + outset * 2
    )
    let geometries =
      hasRing
      ? windowBorderSegmentGeometries(windowFrame: ringFrame, width: width, radius: corners.largest) : []
    let geometryByKind = Dictionary(
      uniqueKeysWithValues: geometries.map { ($0.kind, $0) }
    )
    for kind in WindowBorderSegmentKind.allCases {
      guard let segment = segments[kind] else { continue }
      guard let geometry = geometryByKind[kind] else {
        segment.compactBacking()
        continue
      }
      segment.syncGeometry(
        geometry,
        windowFrame: ringFrame,
        width: width,
        corners: corners,
        captureEnabled: captureEnabled,
        drawingChanged: drawingChanged
      )
    }
    windowFrame = frame
    self.width = width
    self.corners = corners
    baseCorners = windowCorners
    self.captureEnabled = captureEnabled
    self.placement = placement
    // The ring coming or going leaves the dim as it is, and each of its commits is a round trip.
    syncDimGeometry(drawingChanged: dimCornersChanged)
    geometryNeedsRefresh = false
    return true
  }

  func updateAppearance(to color: UInt32) {
    setRing(true)
    let opacity = borderOpacity(color)
    updateColor(color)
    if orderInTransparentIfNeeded() {
      pendingOpacityReveal = opacity
      return
    }
    if pendingOpacityReveal != nil {
      self.pendingOpacityReveal = opacity
      return
    }
    setOpacityImmediately(opacity)
  }

  var revealIsPending: Bool { pendingOpacityReveal != nil }

  /// Flashes the side edges red: a resize hit a limit. Opacity only, so Reduce Motion
  /// keeps it, and the frame stays put.
  func pulseSideEdges() {
    guard visible, hasRing, pendingOpacityReveal == nil, opacityValue > 0 else { return }
    for kind in [WindowBorderSegmentKind.left, .right] {
      guard let segment = segments[kind], segment.frame != nil else { continue }
      segment.flash(resizeRefusalColor, duration: 0.5)
    }
  }

  func prepareReveal(to color: UInt32) {
    setRing(true)
    updateColor(color)
    _ = orderInTransparentIfNeeded()
    pendingOpacityReveal = borderOpacity(color)
  }

  func revealPendingOpacity() {
    guard let pendingOpacityReveal else { return }
    self.pendingOpacityReveal = nil
    setOpacityImmediately(pendingOpacityReveal)
  }

  func hide() {
    compactBacking()
  }

  /// Takes the compacted panels off screen before the overlay is released.
  func close() {
    for segment in surfaces { segment.close() }
  }

  /// A click, an activation or a focus change may have raised the window over its ring:
  /// the next fallback orders it again.
  func noteStackingMayHaveChanged() {
    for segment in surfaces { segment.stackingMayHaveChanged = true }
  }

  /// The window was just raised, over its dim too.
  func orderDimAgain() {
    if visible { dimSurface?.orderAgain() }
  }

  func applyCompositorFallback() {
    guard visible else { return }
    for segment in surfaces where segment.frame != nil {
      segment.applyCompositorFallback()
    }
  }

  func setStacking(_ stacking: WindowBorderStacking) {
    self.stacking = stacking
    for segment in segments.values {
      segment.setStacking(stacking)
    }
    if let dimStacking { dimSurface?.setStacking(dimStacking) }
  }

  func setDimElevated(_ elevated: Bool?) {
    guard dimElevated != elevated else { return }
    dimElevated = elevated
    dimSurface?.setStacking(dimStacking ?? .inactive(for: WindowID(rawValue: UInt64(targetWindowNumber))))
  }

  /// Lowers an elevated dim the moment another window moves over this one.
  func lowerDim(ifOverlapping frame: Rect) {
    guard dimElevated == true, let windowFrame, targetIntersects(frame, monitor: windowFrame) else { return }
    setDimElevated(false)
  }

  /// Edge frames this overlay would commit for `windowFrame` with its current style.
  func expectedEdgeFrames(for windowFrame: Rect) -> [UInt32: Rect] {
    guard visible, width > 0 else { return [:] }
    return windowBorderSegmentGeometries(
      windowFrame: windowFrame, width: width, radius: corners.largest, placement: placement
    ).reduce(into: [:]) { result, geometry in
      guard let segment = segments[geometry.kind], segment.frame != nil,
        let number = UInt32(exactly: segment.windowNumber)
      else { return }
      result[number] = geometry.frame
    }
  }

  private func updateColor(_ color: UInt32) {
    guard self.color != color else { return }
    for segment in segments.values {
      segment.setColor(color)
    }
    self.color = color
  }

  private func orderInTransparentIfNeeded() -> Bool {
    guard !visible else { return false }
    opacityValue = 0
    visible = true
    for segment in segments.values where segment.frame != nil {
      segment.setOpacityImmediately(0)
      segment.ensureOrderedIn()
    }
    // After the ring: each surface orders just above the window, so the dim lies under the ring.
    if let dimSurface, dimSurface.frame != nil { dimSurface.ensureOrderedIn() }
    return true
  }

  private func setOpacityImmediately(_ opacity: Float) {
    opacityValue = opacity
    for segment in segments.values where segment.frame != nil {
      segment.setOpacityImmediately(opacity)
    }
  }

  private func compactBacking() {
    for segment in surfaces {
      segment.compactBacking()
    }
    dimOpacity = 0
    windowFrame = nil
    opacityValue = 0
    pendingOpacityReveal = nil
    visible = false
  }

}

@MainActor
private final class BorderSegment {
  private var targetWindowNumber: Int
  private let panel: NSPanel
  private let rootView: NSView
  /// The ring: a layer border the GPU draws with continuous corners, sized to the whole ring
  /// and clipped to this segment.
  private let ringLayer = CALayer()
  private var ringCorners = WindowCorners(0)
  /// The dim's solid fill: a plain layer the compositor draws without a backing bitmap.
  private let fillLayer: CALayer?
  private var drawnLayer: CALayer { fillLayer ?? ringLayer }
  private(set) var frame: Rect?
  private var backingScale = 1.0
  private var orderedIn = false
  private let now: () -> TimeInterval
  /// While its display shows a fullscreen Space, ordering would move the panel onto that Space:
  /// the order waits for the desktop, where the panel slides back in with its window.
  var orderingSuspended = false {
    didSet {
      if orderingSuspended { panel.collectionBehavior = Self.fullscreenSpaceBehavior }
      if !orderingSuspended, orderedIn, reorderPending { orderForCurrentStacking() }
    }
  }
  /// Transient keeps the panel out of Mission Control, but macOS fades transient panels back in
  /// after a Space switch: around a fullscreen Space they stay stationary until the desktop settles.
  static let behavior: NSWindow.CollectionBehavior = [.ignoresCycle, .stationary, .transient]
  static let fullscreenSpaceBehavior: NSWindow.CollectionBehavior = [.ignoresCycle, .stationary]
  var panelCollectionBehavior: NSWindow.CollectionBehavior { panel.collectionBehavior }
  var panelIsOnActiveSpace: Bool { !panel.isVisible || panel.isOnActiveSpace }
  func spaceDidSettle() {
    if !orderingSuspended { panel.collectionBehavior = Self.behavior }
  }
  private var pendingPanelFrame: CGRect?
  private var reorderPending = false
  private var lastOrderedAt = -TimeInterval.infinity
  /// Set when the windows may have been restacked since this panel was last ordered.
  var stackingMayHaveChanged = false
  private(set) var orderingCount = 0
  private(set) var upperBoundWindowNumber: Int?

  var windowNumber: Int { panel.windowNumber }
  var windowLevelRawValue: Int { panel.level.rawValue }
  var isShown: Bool { orderedIn && frame != nil && panel.alphaValue > 0 && !rootView.isHidden }

  var estimatedSurfacePixels: Int {
    guard let frame else { return 0 }
    let pixelWidth = max(Int((frame.width * backingScale).rounded(.up)), 1)
    let pixelHeight = max(Int((frame.height * backingScale).rounded(.up)), 1)
    return pixelWidth * pixelHeight
  }

  init(targetWindowNumber: Int, now: @escaping () -> TimeInterval, fills: Bool = false) {
    self.targetWindowNumber = targetWindowNumber
    self.now = now
    // On the desktop Space only, so borders and dims slide with it and stay off fullscreen Spaces.
    // AppKit fades a panel ordered back in on the desktop after a Space switch.
    panel = makeOverlayPanel(
      styleMask: [.nonactivatingPanel],
      sharingType: .none,
      collectionBehavior: Self.behavior
    )
    rootView = NSView(frame: .zero)
    panel.alphaValue = 0
    rootView.wantsLayer = true
    rootView.layer?.masksToBounds = true
    if fills {
      let fill = CALayer()
      fill.backgroundColor = CGColor(gray: 0, alpha: 1)
      // A fade starts from the drawn opacity: a fresh fill must start clear, not black.
      fill.opacity = 0
      fillLayer = fill
      rootView.layer?.addSublayer(fill)
    } else {
      fillLayer = nil
      ringLayer.cornerCurve = .continuous
      rootView.layer?.addSublayer(ringLayer)
    }
    panel.contentView = rootView
  }

  func setPresentationHidden(_ hidden: Bool) {
    // Under a motion nothing shows a running fade, which would still commit at every refresh.
    if hidden, let fade, fade.isRunning {
      fade.apply(at: .infinity)
      BorderOpacityFades.shared.removeFinished()
    }
    if !hidden, let pending = pendingPanelFrame {
      pendingPanelFrame = nil
      if !appKitFramesMatch(panel.frame, pending) {
        setPanelFrame(pending)
      }
    }
    // Both: AppKit rewrites a layer-backed view's layer visibility on its next update,
    // which brought the ring back mid-drag, while the view alone reached the screen
    // frames late, after the overlay that stood in for it had faded.
    rootView.isHidden = hidden
    rootView.layer?.isHidden = hidden
    if !hidden, orderedIn, reorderPending { orderForCurrentStacking() }
  }

  func retarget(to targetWindowNumber: Int) {
    self.targetWindowNumber = targetWindowNumber
    lastOrderedAt = -.infinity
    stackingMayHaveChanged = true
  }

  func syncGeometry(
    _ geometry: WindowBorderSegmentGeometry,
    windowFrame: Rect,
    width: Double,
    corners: WindowCorners,
    captureEnabled: Bool,
    drawingChanged: Bool
  ) {
    let previousFrame = frame
    let sizeChanged =
      previousFrame?.width != geometry.frame.width
      || previousFrame?.height != geometry.frame.height
    let scale = screenScale(for: geometry.frame)
    let scaleChanged = backingScale != scale
    let localBounds = CGRect(
      x: 0,
      y: 0,
      width: geometry.frame.width,
      height: geometry.frame.height
    )
    if previousFrame != geometry.frame || scaleChanged {
      let targetFrame = appKitRect(for: geometry.frame)
      if rootView.isHidden {
        pendingPanelFrame = targetFrame
      } else {
        pendingPanelFrame = nil
        setPanelFrame(targetFrame)
      }
    }

    if drawingChanged || previousFrame == nil || sizeChanged || scaleChanged {
      withoutCAAnimation {
      rootView.layer?.contentsScale = scale
      if previousFrame == nil || sizeChanged {
        rootView.frame = localBounds
        rootView.layer?.frame = localBounds
        fillLayer?.frame = localBounds
      }
      if fillLayer != nil {
        // The clip rounds the fill: rounding the fill itself is slow with uneven corners.
        rootView.layer?.cornerCurve = .continuous
        rootView.layer?.setWindowCorners(corners)
        CATransaction.commit()
        return finishSync(geometry: geometry, captureEnabled: captureEnabled, scale: scale)
      }
      ringLayer.frame = CGRect(
        x: -geometry.pathOriginFromWindowBottom.x, y: -geometry.pathOriginFromWindowBottom.y,
        width: windowFrame.width, height: windowFrame.height)
      ringLayer.borderWidth = width
      ringLayer.setWindowCorners(corners)
      ringCorners = corners
      }
    }
    finishSync(geometry: geometry, captureEnabled: captureEnabled, scale: scale)
  }

  private func finishSync(geometry: WindowBorderSegmentGeometry, captureEnabled: Bool, scale: CGFloat) {
    if panel.sharingType != (captureEnabled ? .readOnly : .none) {
      panel.sharingType = captureEnabled ? .readOnly : .none
    }
    frame = geometry.frame
    backingScale = scale
  }

  func setColor(_ value: UInt32) {
    withoutCAAnimation {
    ringLayer.borderColor = opaqueColor(value)
    }
  }

  private var flashLayer: CALayer?

  /// Strokes the edge in `value` over the ring for `duration`, fading in, out, and toward
  /// both ends, so it never stops square against a corner.
  func flash(_ value: UInt32, duration: CFTimeInterval) {
    guard fillLayer == nil, frame != nil, let bounds = rootView.layer?.bounds else { return }
    let flash = flashLayer ?? makeFlashLayer()
    withoutCAAnimation {
    flash.frame = ringLayer.frame
    flash.borderWidth = ringLayer.borderWidth
    flash.setWindowCorners(ringCorners)
    flash.borderColor = opaqueColor(value)
    // The fade spans this segment, not the whole ring it is cut from.
    flash.mask?.frame = bounds.offsetBy(dx: -ringLayer.frame.minX, dy: -ringLayer.frame.minY)
    }
    let animation = CAKeyframeAnimation(keyPath: "opacity")
    animation.values = [0, 1, 0]
    animation.keyTimes = [0, 0.2, 1]
    animation.duration = duration
    animation.preferredFrameRateRange = borderFrameRateRange(for: rootView)
    flash.add(animation, forKey: "flash")
  }

  private func makeFlashLayer() -> CALayer {
    let flash = CALayer()
    flash.cornerCurve = .continuous
    flash.opacity = 0
    let fade = CAGradientLayer()
    fade.colors = [0, 1, 1, 0].map { CGColor(gray: 0, alpha: $0) }
    fade.locations = [0, 0.3, 0.7, 1]
    flash.mask = fade
    rootView.layer?.addSublayer(flash)
    flashLayer = flash
    return flash
  }

  private func opaqueColor(_ value: UInt32) -> CGColor {
    srgbCGColor(argb: value, alpha: 1)
  }

  func setOpacityImmediately(_ opacity: Float) {
    // An unfinished fade would otherwise keep drawing its old target.
    stopFade()
    guard drawnLayer.opacity != opacity else { return }
    withoutCAAnimation {
    drawnLayer.opacity = opacity
    }
  }

  var drawnOpacity: Float { drawnLayer.opacity }
  private var fade: BorderOpacityFade?
  func fadeOpacity(to opacity: Float, duration: CFTimeInterval) {
    stopFade()
    fade = BorderOpacityFade(layer: drawnLayer, to: opacity, duration: duration, view: rootView)
  }

  private func stopFade() {
    fade?.stop()
    fade = nil
  }

  func ensureOrderedIn() {
    guard !orderedIn, !orderingSuspended else { return }
    panel.alphaValue = 0
    orderForCurrentStacking()
    ribbonProxyClearEventShape?(panel.windowNumber)
    orderedIn = true
  }

  func setStacking(_ stacking: WindowBorderStacking) {
    let level = resolvedBorderWindowLevel(for: stacking)
    let upperBoundWindowNumber = stacking.upperBoundWindowID.flatMap {
      Int(exactly: $0.rawValue)
    }
    guard
      panel.level != level
        || self.upperBoundWindowNumber != upperBoundWindowNumber
    else {
      return
    }
    panel.level = level
    self.upperBoundWindowNumber = upperBoundWindowNumber
    if orderedIn {
      orderForCurrentStacking()
    }
  }

  func orderAgain() {
    if orderedIn { orderForCurrentStacking() }
  }

  func applyCompositorFallback() {
    guard let frame else { return }
    // Repair only external drift.
    let expectedFrame = appKitRect(for: frame)
    if rootView.isHidden {
      pendingPanelFrame = expectedFrame
    } else if !appKitFramesMatch(panel.frame, expectedFrame) {
      pendingPanelFrame = nil
      setPanelFrame(expectedFrame)
    }
    let wasOrderedIn = orderedIn
    ensureOrderedIn()
    if panel.alphaValue != 1 { panel.alphaValue = 1 }
    // A hidden panel waits for its reveal: this reorder blocked the main thread 20-36 ms
    // at the start of a workspace motion. At rest nothing restacks the windows, and a
    // reorder each second only kept the WindowServer busy.
    if wasOrderedIn, stackingMayHaveChanged, !rootView.isHidden, now() - lastOrderedAt >= 1 {
      orderForCurrentStacking()
    }
  }

  func orderOut() {
    makeTransparent()
    if orderedIn {
      MotionSignpost.cause("border-order") { panel.orderOut(nil) }
    }
    orderedIn = false
  }

  func makeTransparent() {
    if panel.alphaValue != 0 { panel.alphaValue = 0 }
  }

  func close() {
    stopFade()
    MotionSignpost.cause("border-order") { panel.orderOut(nil) }
    orderedIn = false
  }

  func compactBacking() {
    guard frame != nil else { return }
    // Transparent and one point large, the panel can stay ordered in: ordering it out
    // waits for a WindowServer transaction, tens of milliseconds on the main thread.
    makeTransparent()
    let compactBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    withoutCAAnimation {
    stopFade()
    drawnLayer.opacity = 0
    rootView.frame = compactBounds
    rootView.layer?.frame = compactBounds
    ringLayer.frame = compactBounds
    ringLayer.borderWidth = 0
    fillLayer?.frame = compactBounds
    }
    if rootView.isHidden {
      pendingPanelFrame = compactBounds
    } else {
      pendingPanelFrame = nil
      setPanelFrame(compactBounds)
    }
    frame = nil
    backingScale = 1
    // Still on screen, but ordered again against its next window once reused.
    orderedIn = false
  }

  private func orderForCurrentStacking() {
    guard !orderingSuspended, !rootView.isHidden else {
      reorderPending = true
      return
    }
    reorderPending = false
    stackingMayHaveChanged = false
    lastOrderedAt = now()
    orderingCount += 1
    MotionSignpost.cause("border-order") {
      if let upperBoundWindowNumber {
        panel.order(.below, relativeTo: upperBoundWindowNumber)
      } else {
        panel.order(.above, relativeTo: targetWindowNumber)
      }
    }
  }

  /// The pointer never hit-tests these panels, a full-window dim least of all: an empty event
  /// shape, set again when the size changes, keeps WindowServer from routing moves to them.
  private func setPanelFrame(_ frame: CGRect) {
    let resized = panel.frame.size != frame.size
    MotionSignpost.cause("border-frame") { panel.setFrame(frame, display: false) }
    if resized { ribbonProxyClearEventShape?(panel.windowNumber) }
  }

  private func appKitRect(for frame: Rect) -> CGRect {
    let mainTop = BorderScreens.current.mainTop
    return CGRect(
      x: frame.x,
      y: mainTop - frame.y - frame.height,
      width: frame.width,
      height: frame.height
    )
  }

  private func screenScale(for frame: Rect) -> CGFloat {
    let center = CGPoint(
      x: frame.x + frame.width / 2,
      y: frame.y + frame.height / 2
    )
    let screens = BorderScreens.current
    let appKitCenter = CGPoint(x: center.x, y: screens.mainTop - center.y)
    return screens.screens.first { $0.frame.contains(appKitCenter) }?.scale ?? 1
  }
}

/// The screens as border frames need them, read once per main-queue turn: `NSScreen.screens`
/// builds its list on every call, and each segment of each window asked twice per pass.
@MainActor
enum BorderScreens {
  typealias Snapshot = (mainTop: CGFloat, screens: [(frame: CGRect, scale: CGFloat)], round: [RoundScreen])
  private static var snapshot: Snapshot?

  static var current: Snapshot {
    if let snapshot { return snapshot }
    let screens = NSScreen.screens
    let round = screens.compactMap { screen -> RoundScreen? in
      let radius = screenCornerRadius(screen)
      return radius > 0 ? RoundScreen(frame: cgRect(screen.frame), radius: radius) : nil
    }
    let read: Snapshot = (screens.first?.frame.maxY ?? 0, screens.map { ($0.frame, $0.backingScaleFactor) }, round)
    snapshot = read
    // Dropped once this pass ends, so a display change shows up at the next one.
    DispatchQueue.main.async { MainActor.assumeIsolated { snapshot = nil } }
    return read
  }
}

let windowDimFadeDuration: CFTimeInterval = 0.15

/// Steps an opacity once per refresh: on these panels a Core Animation fade first drew its
/// end value, a dark flash.
@MainActor
private final class BorderOpacityFade {
  private let layer: CALayer
  private let from: Float
  private let to: Float
  private let start = CACurrentMediaTime()
  private let duration: CFTimeInterval
  private(set) var isRunning = true

  init(layer: CALayer, to: Float, duration: CFTimeInterval, view: NSView) {
    self.layer = layer
    from = layer.opacity
    self.to = to
    self.duration = max(duration, 0.001)
    BorderOpacityFades.shared.add(self, view: view)
    // A panel off screen gets no refresh: the fade still ends.
    DispatchQueue.main.asyncAfter(deadline: .now() + self.duration + 0.1) { [weak self] in
      guard let self, isRunning else { return }
      apply(at: .infinity)
      BorderOpacityFades.shared.removeFinished()
    }
  }

  /// Draws the fade as it should look at `time`, the refresh it will show on.
  func apply(at time: CFTimeInterval) {
    let t = Float(min(max((time - start) / duration, 0), 1))
    let eased = t < 0.5 ? 2 * t * t : 1 - (2 - 2 * t) * (2 - 2 * t) / 2
    withoutCAAnimation {
    layer.opacity = from + (to - from) * eased
    }
    if t >= 1 { stop() }
  }

  func stop() {
    isRunning = false
  }
}

/// Every running dim fade steps on one display link, paused while none runs: making one takes the
/// main thread 2 ms, at the start of the motion the fade goes with.
@MainActor
private final class BorderOpacityFades: NSObject {
  static let shared = BorderOpacityFades()
  private var fades: [BorderOpacityFade] = []
  private var link: CADisplayLink?
  private var linkScreen: NSScreen?

  override private init() {
    super.init()
    // A link does not outlive a change of its display.
    NotificationCenter.default.addObserver(self, selector: #selector(dropLink),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  func add(_ fade: BorderOpacityFade, view: NSView) {
    let isFirst = fades.isEmpty
    fades.append(fade)
    guard isFirst || link == nil,
      let screen = view.window?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
    if linkScreen !== screen { dropLink() }
    // Not the view's own link: it never ticks while a motion hides that view, or before its
    // panel reaches a screen, and every fade sharing it would only snap to its end.
    let link = link ?? {
      let link = screen.displayLink(target: self, selector: #selector(step))
      link.preferredFrameRateRange = ribbonProxyFrameRateRange(Double(screen.maximumFramesPerSecond))
      link.add(to: .main, forMode: .common)
      return link
    }()
    link.isPaused = false
    self.link = link
    linkScreen = screen
  }

  @objc private func dropLink() {
    link?.invalidate()
    link = nil
    linkScreen = nil
  }

  @objc private func step(_ link: CADisplayLink) {
    let time = link.targetTimestamp
    fades.removeAll { !$0.isRunning }
    for fade in fades { fade.apply(at: time) }
    removeFinished()
  }

  func removeFinished() {
    fades.removeAll { !$0.isRunning }
    if fades.isEmpty { link?.isPaused = true }
  }
}

/// The refresh of the display showing `view`: fades and flashes ask for all of it.
@MainActor
func borderFrameRateRange(for view: NSView) -> CAFrameRateRange {
  ribbonProxyFrameRateRange(Double(view.window?.screen?.maximumFramesPerSecond ?? 60))
}

/// The system red.
private let resizeRefusalColor: UInt32 = 0xffff_3b30

private func appKitFramesMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
  abs(lhs.minX - rhs.minX) < 0.5 && abs(lhs.minY - rhs.minY) < 0.5
    && abs(lhs.width - rhs.width) < 0.5 && abs(lhs.height - rhs.height) < 0.5
}

private func resolvedBorderWindowLevel(
  for stacking: WindowBorderStacking
) -> NSWindow.Level {
  guard stacking.activeWindowIsFrontmost else { return .normal }
  return NSWindow.Level(
    rawValue: min(
      stacking.upperBoundLevel ?? NSWindow.Level.floating.rawValue,
      NSWindow.Level.floating.rawValue
    )
  )
}
