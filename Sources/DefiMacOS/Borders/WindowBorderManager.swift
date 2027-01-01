import AppKit
import CoreFoundation
import Darwin
import DefiCore
import DefiModel

/// Reduce Motion and `[animation] enabled = false` make borders, dims and tab rails change at once.
@MainActor
package func overlaySkipsFades() -> Bool {
  !RibbonProxyStore.shared.spring.enabled || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
}

@MainActor
final class WindowBorderManager {
  private let radiusProvider: WindowCornerRadiusProvider
  private let roundScreens: @MainActor () -> [RoundScreen]
  private let skipsFades: @MainActor () -> Bool
  private var overlays: [WindowID: BorderOverlay] = [:]
  /// Hidden overlays of untracked windows, kept for the next workspace: creating border
  /// panels mid-motion costs the overlay about half of its 120 Hz frames.
  private var spareOverlays: [BorderOverlay] = []
  private(set) var activeWindowID: WindowID?
  private var lastPlan: WindowBorderRenderPlan?
  private var lastDisplayedFrames: [WindowID: Rect] = [:]
  private var compositorCommitPending = false
  private(set) var isSuppressed = false
  private let now: () -> CFTimeInterval
  init(
    radiusProvider: WindowCornerRadiusProvider = WindowCornerRadiusProvider(),
    roundScreens: @escaping @MainActor () -> [RoundScreen] = { BorderScreens.current.round },
    skipsFades: @escaping @MainActor () -> Bool = overlaySkipsFades,
    now: @escaping () -> CFTimeInterval = CACurrentMediaTime
  ) {
    self.radiusProvider = radiusProvider
    self.roundScreens = roundScreens
    self.skipsFades = skipsFades
    self.now = now
  }
  /// Windows each display's ribbon overlay draws itself: their native borders hide
  /// without teardown.
  private var presentationHiddenByDisplay: [UInt32: Set<WindowID>] = [:]
  /// Windows a landed motion left out of view, with the frame they left: hidden until a
  /// plan drops them or places them elsewhere, such as on another display, since the plan
  /// of their old place arrives after the overlay lifts.
  private var departedFrames: [WindowID: Rect?] = [:]
  private var presentationHiddenWindowIDs: Set<WindowID> = []
  /// Windows some display's overlay draws now: their rings need no geometry until it lands.
  private var motionHiddenWindowIDs: Set<WindowID> = []
  func setPresentationHidden(
    _ windowIDs: Set<WindowID>, for display: UInt32, departed: Set<WindowID> = [], landed: Set<WindowID> = []
  ) {
    presentationHiddenByDisplay[display] = windowIDs.isEmpty ? nil : windowIDs
    // A new motion draws these windows again, and a landing that leaves them on screen
    // shows them, such as one that arrived from another display's motion.
    for windowID in windowIDs.union(landed) { departedFrames.removeValue(forKey: windowID) }
    for windowID in departed {
      departedFrames.updateValue(lastPlan?.tracked.first { $0.windowID == windowID }?.frame, forKey: windowID)
    }
    updatePresentationHidden()
  }

  /// Windows on a display that shows a full-screen Space. Their panels stay on the desktop
  /// Space, out of sight, and slide back with it; only their ordering waits.
  func setFullscreenOrderingSuspended(_ windowIDs: Set<WindowID>) {
    guard windowIDs != fullscreenSuspendedWindowIDs else { return }
    let released = fullscreenSuspendedWindowIDs.subtracting(windowIDs).compactMap { overlays[$0] }
    // Before lifting suspension, whose pending reorder could join the fullscreen Space.
    let desktopShows = !released.isEmpty && released.allSatisfy(\.isOnActiveSpace)
    fullscreenSuspendedWindowIDs = windowIDs
    for (windowID, overlay) in overlays { overlay.setOrderingSuspended(windowIDs.contains(windowID)) }
    if !windowIDs.isEmpty, spaceObserver == nil {
      spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.spaceDidSettle() } }
    }
    // The daemon sees the desktop return before or after the Space switch lands: settle once it shows.
    if desktopShows { spaceDidSettle() }
  }
  private(set) var fullscreenSuspendedWindowIDs: Set<WindowID> = []
  func collectionBehaviors(for windowID: WindowID) -> [NSWindow.CollectionBehavior] {
    overlays[windowID]?.collectionBehaviors ?? []
  }
  private var spaceObserver: NSObjectProtocol?
  private func spaceDidSettle() {
    for overlay in overlays.values { overlay.spaceDidSettle() }
    guard fullscreenSuspendedWindowIDs.isEmpty, let spaceObserver else { return }
    NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
    self.spaceObserver = nil
  }

  private func updatePresentationHidden() {
    motionHiddenWindowIDs = presentationHiddenByDisplay.values.reduce(into: []) { $0.formUnion($1) }
    let hidden = motionHiddenWindowIDs.union(departedFrames.keys)
    guard hidden != presentationHiddenWindowIDs else { return }
    let changed = hidden.symmetricDifference(presentationHiddenWindowIDs)
    presentationHiddenWindowIDs = hidden
    var shownChange = false
    for windowID in changed {
      guard let overlay = overlays[windowID] else { continue }
      overlay.setPresentationHidden(hidden.contains(windowID))
      shownChange = shownChange || overlay.isVisible
    }
    if shownChange { CATransaction.flush() }
  }
  /// Corner radii last sent to the ribbon overlay, which draws the same rings.
  private var reportedRadii: [WindowID: Double] = [:]
  /// Windows the ribbon overlay knows macOS fits to a round display.
  private(set) var reportedFitted: Set<WindowID> = []
  private var appliedPlans = 0
  private var skippedPlans = 0
  private var geometryUpdateCount = 0

  var performance: WindowBorderPerformance {
    let visible = overlays.values.lazy.filter(\.isVisible).count
    return WindowBorderPerformance(
      allocated: overlays.count + spareOverlays.count,
      visible: visible,
      dormant: overlays.count + spareOverlays.count - visible,
      activeOpacity: activeWindowID.flatMap { overlays[$0]?.opacity } ?? 0,
      estimatedSurfacePixels: overlays.values.reduce(0) {
        $0 + $1.estimatedSurfacePixels
      },
      appliedPlans: appliedPlans,
      skippedPlans: skippedPlans,
      geometryUpdates: geometryUpdateCount,
      captureEnabled: lastPlan?.style.captureEnabled ?? false
    )
  }

  var dimmedWindowIDs: Set<WindowID> {
    Set(overlays.compactMap { $0.value.isVisible && $0.value.dim > 0 ? $0.key : nil })
  }

  func drawnDim(of windowID: WindowID) -> Float { overlays[windowID]?.drawnDim ?? 0 }

  /// Windows whose dim may be elevated: every shown overlay while the dim is on.
  var dimCandidateWindowIDs: Set<WindowID> {
    guard (lastPlan?.style.inactiveDim ?? 0) > 0 else { return [] }
    return liveGeometryWindowIDs
  }

  func orderDimsAgain(over windowIDs: Set<WindowID>) {
    for windowID in windowIDs { overlays[windowID]?.orderDimAgain() }
  }

  func setDimElevations(_ elevated: Set<WindowID>) {
    for (windowID, overlay) in overlays { overlay.setDimElevated(elevated.contains(windowID)) }
  }

  var hasElevatedDim: Bool { overlays.values.contains { $0.dimElevation == true } }

  func lowerDims(overlapping frame: Rect, movedWindowID: WindowID) {
    for (windowID, overlay) in overlays where windowID != movedWindowID {
      overlay.lowerDim(ifOverlapping: frame)
    }
  }

  var liveGeometryWindowIDs: Set<WindowID> {
    Set(
      overlays.compactMap { windowID, overlay in
        overlay.isVisible ? windowID : nil
      })
  }

  var transparentSurfaceWindowIDs: Set<CGWindowID> {
    (overlays.values + spareOverlays).reduce(into: Set<CGWindowID>()) {
      $0.formUnion($1.windowIDs)
    }
  }

  var ownedSurfaceWindowID: WindowID? {
    for overlay in overlays.values {
      if let windowID = overlay.ownedSurfaceWindowID {
        return windowID
      }
    }
    return nil
  }

  func showsActiveRing(for windowID: WindowID) -> Bool {
    // Suppressed borders never come back on their own: nothing to wait for.
    guard !isSuppressed else { return true }
    guard activeWindowID == windowID, let overlay = overlays[windowID] else { return false }
    return !overlay.isPresentationHidden && overlay.isVisible && overlay.opacity > 0
  }

  /// Whether the focused window's ring and the dims of `windowIDs` are on screen.
  func showsNativeBorders(ring windowID: WindowID?, dimming windowIDs: Set<WindowID>) -> Bool {
    guard !isSuppressed else { return true }
    if let windowID, !showsActiveRing(for: windowID) { return false }
    return windowIDs.allSatisfy { overlays[$0]?.showsDim == true }
  }

  private var pendingPulse: (windowID: WindowID, requestedAt: CFTimeInterval)?

  func pulseActiveRing(for windowID: WindowID, requestedAt: CFTimeInterval = CACurrentMediaTime()) {
    pendingPulse = nil
    // A pulse still waiting for its ring after the flash would have ended is dropped.
    guard !isSuppressed, CACurrentMediaTime() - requestedAt < 0.5, activeWindowID == windowID,
      let overlay = overlays[windowID], !overlay.isPresentationHidden
    else { return }
    if overlay.revealIsPending { return pendingPulse = (windowID, requestedAt) }
    overlay.pulseSideEdges()
  }

  func revealPendingBorders() {
    guard !isSuppressed else { return }
    compositorCommitPending = true
    commitVisibleOverlays()
    revealPendingOpacities(in: overlays.values.filter(\.isVisible))
  }

  /// The windows may have been restacked: each visible ring is ordered again at its next fallback.
  func noteStackingMayHaveChanged() {
    for overlay in overlays.values where overlay.isVisible { overlay.noteStackingMayHaveChanged() }
  }

  func updateActiveStacking(
    for expectedActiveWindowID: WindowID,
    stacking: WindowBorderStacking
  ) {
    guard activeWindowID == expectedActiveWindowID,
      stacking.targetWindowID == expectedActiveWindowID,
      let overlay = overlays[expectedActiveWindowID]
    else {
      return
    }
    overlay.setStacking(stacking)
  }

  private func framesMatch(_ a: Rect, _ b: Rect) -> Bool {
    abs(a.x - b.x) + abs(a.y - b.y) + abs(a.width - b.width) + abs(a.height - b.height) <= 1
  }

  func drawnFrame(of windowID: WindowID) -> Rect? { overlays[windowID]?.frame }

  func hasVisibleOverlay(for windowID: WindowID, at frame: Rect) -> Bool {
    guard let overlay = overlays[windowID], overlay.isVisible, let current = overlay.frame else { return false }
    return framesMatch(current, frame)
  }

  @discardableResult
  func prepareForSelection(
    _ windowID: WindowID?,
    displayedFrame: Rect?,
    plannedFrame: Rect? = nil,
    previousActiveIsHidden: Bool = false,
    raisesOverFloating: Bool = false,
    previousActiveStaysLit: Bool = false
  ) -> Bool {
    guard !isSuppressed, activeWindowID != windowID else { return false }
    let previousActiveWindowID = activeWindowID
    activeWindowID = windowID
    var handedOff = false
    var keptVisible = false
    guard let style = lastPlan?.style else {
      return false
    }
    let targetIsFloating = windowID.map { lastPlan?.floating.contains($0) == true } ?? false
    let targetColor = style.activeColor(floating: targetIsFloating)
    if let previousActiveWindowID,
      let overlay = overlays[previousActiveWindowID],
      overlay.isVisible
    {
      let canReuseForActive = (!style.inactiveEnabled && style.inactiveDim == 0) || previousActiveIsHidden
        || raisesOverFloating
      let handoffFrame = plannedFrame ?? displayedFrame
      if canReuseForActive, style.enabled, style.width > 0,
        windowBorderAlpha(of: targetColor) > 0,
        let windowID, let handoffFrame, raisesOverFloating || overlays[windowID]?.isVisible != true
      {
        let replaced = overlays.removeValue(forKey: windowID)
        let previousFrame = overlay.frame
        if let dormant = replaced, !dormant.isVisible {
          dormant.setOrderingSuspended(false)
          dormant.spaceDidSettle()
          if spareOverlays.count < 4 { spareOverlays.append(dormant) } else { dormant.close() }
        }
        // A tab switch keeps the active ring at the column's frame instead of blinking off.
        let sameFrame = previousActiveIsHidden && overlay.opacity > 0
          && (overlay.frame.map { framesMatch($0, handoffFrame) } ?? false)
        overlay.retarget(to: windowID, preservingBacking: true, keepingVisible: sameFrame || raisesOverFloating)
        if sameFrame { overlay.updateAppearance(to: targetColor) }
        overlay.setPresentationHidden(presentationHiddenWindowIDs.contains(windowID))
        overlay.setOrderingSuspended(fullscreenSuspendedWindowIDs.contains(windowID))
        overlays[previousActiveWindowID] = nil
        // With a dim both windows keep an overlay: they trade, so the drawn ring moves to the new one.
        if let replaced, replaced.isVisible, let previousFrame {
          replaced.retarget(to: previousActiveWindowID, preservingBacking: true, keepingVisible: true)
          replaced.setPresentationHidden(presentationHiddenWindowIDs.contains(previousActiveWindowID))
          replaced.setOrderingSuspended(fullscreenSuspendedWindowIDs.contains(previousActiveWindowID))
          replaced.setStacking(.inactive(for: previousActiveWindowID))
          replaced.setDim(0, animated: false)
          _ = replaced.syncGeometry(
            frame: previousFrame, width: style.width, windowCorners: corners(for: previousActiveWindowID, at: previousFrame),
            captureEnabled: style.captureEnabled, placement: style.placement)
          overlays[previousActiveWindowID] = replaced
        }
        overlays[windowID] = overlay
        handedOff = true
        keptVisible = sameFrame
      } else if previousActiveIsHidden {
        overlay.hide()
      } else {
        overlay.setStacking(.inactive(for: previousActiveWindowID))
        let floating = lastPlan?.floating.contains(previousActiveWindowID) == true
        if style.inactiveEnabled, !floating {
          overlay.updateAppearance(to: style.inactiveColor)
        } else if style.inactiveDim > 0 {
          overlay.removeRing()
        } else {
          overlay.hide()
        }
        overlay.setDim(floating || previousActiveStaysLit ? 0 : style.inactiveDim, animated: !skipsFades())
      }
    }
    if let windowID { overlays[windowID]?.setDim(0, animated: false) }
    if !keptVisible, style.enabled,
      style.width > 0,
      windowBorderAlpha(of: targetColor) > 0,
      let windowID,
      let displayedFrame
    {
      let overlay: BorderOverlay
      if let existing = overlays[windowID] {
        overlay = existing
      } else {
        overlay = reusableOrNewOverlay(for: windowID)
      }
      // A ring handed off stays transparent until the new window's stacking is read:
      // restacking it in between cost every panel two WindowServer level changes and orders.
      if raisesOverFloating {
        overlay.setStacking(.frontmost(windowID))
      } else if !handedOff {
        overlay.setStacking(.inactive(for: windowID))
      }
      _ = overlay.syncGeometry(
        frame: displayedFrame,
        width: style.width,
        windowCorners: corners(for: windowID, at: displayedFrame),
        captureEnabled: style.captureEnabled,
        placement: style.placement
      )
      overlay.prepareReveal(to: targetColor)
      if raisesOverFloating {
        revealPendingBorders()
        keptVisible = true
      }
    }
    compositorCommitPending = true
    return keptVisible
  }

  @discardableResult
  func updateGeometry(
    frames: [WindowID: Rect],
    style: WindowBorderStyle,
    includingHidden: Bool = false
  ) -> Bool {
    guard !isSuppressed else { return false }
    var geometryChanged = false
    for (windowID, frame) in frames {
      guard let overlay = overlays[windowID], overlay.isVisible,
        includingHidden || !motionHiddenWindowIDs.contains(windowID) else { continue }
      let changed = overlay.syncGeometry(
        frame: frame,
        width: style.width,
        windowCorners: corners(for: windowID, at: frame),
        captureEnabled: style.captureEnabled,
        placement: style.placement
      )
      if changed {
        geometryChanged = true
        geometryUpdateCount += 1
      }
    }
    if compositorCommitPending || geometryChanged {
      commitVisibleOverlays()
    }
    return geometryChanged
  }

  func sync(
    _ plan: WindowBorderRenderPlan,
    displayedFrames: [WindowID: Rect],
    stacking: WindowBorderStacking
  ) {
    guard !isSuppressed else { return }
    let trackedWindowIDs = Set(plan.tracked.map(\.windowID))
    if let activeWindowID = plan.active?.windowID {
      overlays[activeWindowID]?.setStacking(
        stacking.targetWindowID == activeWindowID
          ? stacking
          : .inactive(for: activeWindowID)
      )
    }
    guard plan != lastPlan || displayedFrames != lastDisplayedFrames else {
      skippedPlans += 1
      commitVisibleOverlays()
      return
    }
    lastPlan = plan
    lastDisplayedFrames = displayedFrames
    appliedPlans += 1
    if !departedFrames.isEmpty {
      departedFrames = remainingBorderDepartures(departedFrames, tracked: plan.tracked)
      updatePresentationHidden()
    }
    let now = now()
    closingUntil = closingUntil.filter { $0.value > now && trackedWindowIDs.contains($0.key) }
    orderedOutWindowIDs.formIntersection(trackedWindowIDs)
    SkyLight.requestEvents(
      for: Set(trackedWindowIDs.compactMap { CGWindowID(exactly: $0.rawValue) }), subscriber: .borders)
    radiusProvider.retain(
      windowIDs: trackedWindowIDs.union(overlays.keys)
    )
    let radii = Dictionary(uniqueKeysWithValues: trackedWindowIDs.map { ($0, radiusProvider.radius(for: $0)) })
    if radii != reportedRadii {
      reportedRadii = radii
      NavigationActor.enqueue {
        // Each motion prunes them, and none runs without the overlay.
        if !RibbonProxyPresenter.enabled {
          RibbonProxyPresenter.cornerRadii = RibbonProxyPresenter.cornerRadii.filter { trackedWindowIDs.contains($0.key) }
          RibbonProxyPresenter.screenFittedWindowIDs.formIntersection(trackedWindowIDs)
        }
        RibbonProxyPresenter.cornerRadii.merge(radii) { $1 }
      }
    }
    reportedFitted.formIntersection(trackedWindowIDs)
    // With a dim, the focused window keeps its overlay too: refocusing only changes opacities.
    let desiredAssignments = (plan.style.inactiveDim > 0 ? plan.tracked : plan.inactive + [plan.active].compactMap { $0 })
      .filter { !isClosing($0.windowID) }
    let desiredWindowIDs = Set(desiredAssignments.map(\.windowID))
    // First, so the workspace shown now takes over the panels of the one that left.
    for windowID in overlays.keys where !desiredWindowIDs.contains(windowID) && !trackedWindowIDs.contains(windowID) {
      guard let overlay = overlays.removeValue(forKey: windowID) else { continue }
      if overlay.isVisible { overlay.hide() }
      // Hidden, a spare cannot fade in: it leaves Mission Control now.
      overlay.setOrderingSuspended(false)
      overlay.spaceDidSettle()
      spareOverlays.append(overlay)
    }
    for assignment in desiredAssignments where overlays[assignment.windowID] == nil {
      _ = reusableOrNewOverlay(
        for: assignment.windowID,
        excluding: desiredWindowIDs
      )
    }

    if plan.style.inactiveDim == 0 {
      for overlay in overlays.values + spareOverlays { overlay.releaseDim() }
    }
    let inactiveWindowIDs = Set(plan.inactive.map(\.windowID))
    let dimmedWindowIDs = Set(plan.dimmed.map(\.windowID))
    let skipsFades = self.skipsFades()
    for assignment in desiredAssignments {
      guard let overlay = overlays[assignment.windowID] else { continue }
      let windowID = assignment.windowID
      let isActive = windowID == plan.active?.windowID
      overlay.setStacking(isActive && stacking.targetWindowID == windowID ? stacking : .inactive(for: windowID))
      let wasShown = overlay.isVisible
      var ringColor: UInt32?
      if isActive {
        ringColor = plan.style.activeColor(floating: plan.floating.contains(windowID))
      } else if inactiveWindowIDs.contains(windowID) {
        ringColor = plan.style.inactiveColor
      }
      let frame = displayedFrames[windowID] ?? assignment.frame
      overlay.sync(
        frame: frame,
        width: plan.style.width,
        color: ringColor,
        windowCorners: corners(for: windowID, at: frame),
        captureEnabled: plan.style.captureEnabled,
        placement: plan.style.placement
      )
      // Until the next stacking read, Defi's own windows decide: an arriving window's app
      // brought forward must not lift the window over a dim just above it.
      if overlay.dimElevation == nil {
        overlay.setDimElevated(!plan.tracked.contains {
          $0.windowID != windowID && targetIntersects($0.frame, monitor: frame)
        })
      }
      overlay.setDim(dimmedWindowIDs.contains(windowID) ? plan.style.inactiveDim : 0, animated: wasShown && !skipsFades)
    }

    for (windowID, overlay) in overlays where !desiredWindowIDs.contains(windowID) && overlay.isVisible {
      overlay.hide()
    }
    // A workspace shows a handful of borders; spares beyond that are released.
    while spareOverlays.count > 4 { spareOverlays.removeLast().close() }
    compositorCommitPending = true
  }

  /// Windows closing: plans keep them until the next snapshot drops them.
  private var closingUntil: [WindowID: CFTimeInterval] = [:]
  func isClosing(_ windowID: WindowID) -> Bool {
    orderedOutWindowIDs.contains(windowID) || closingUntil[windowID].map { $0 > now() } ?? false
  }
  /// A closing window's ring goes at once: macOS shrinks the window for ~180 ms first,
  /// which the ring would outline.
  func hideClosing(_ windowID: WindowID) {
    // shortcut: a window wrongly reported closed gets its ring back only with the next
    // plan change after 1 s; track destroyed elements if one ever stays.
    closingUntil[windowID] = now() + 1
    guard let overlay = overlays[windowID], overlay.isVisible else { return }
    overlay.hide()
    CATransaction.flush()
  }

  private var orderedOutWindowIDs: Set<WindowID> = []
  /// A window gone from the screen takes its ring along, even when its app has not said so yet.
  func windowLeftScreen(_ windowID: WindowID, isOrderedOut: (WindowID) -> Bool = SkyLight.isOrderedOut) {
    guard overlays[windowID] != nil, isOrderedOut(windowID) else { return }
    orderedOutWindowIDs.insert(windowID)
    hideClosing(windowID)
  }

  /// Whether the window had left the screen: it was hidden, not closed, and the next plan draws its ring again.
  func windowReturned(_ windowID: WindowID) -> Bool {
    guard orderedOutWindowIDs.remove(windowID) != nil else { return false }
    closingUntil[windowID] = nil
    lastDisplayedFrames.removeAll(keepingCapacity: true)
    return true
  }

  /// A minimizing window's ring goes with it into the Dock, not once it has landed there.
  func hideMinimizing(isMinimized: (WindowID) -> Bool = SkyLight.isMinimized) {
    overlays.filter { $0.value.isVisible && isMinimized($0.key) }.map(\.key).forEach(hideClosing)
  }

  func hide() {
    for overlay in overlays.values {
      overlay.hide()
    }
    // Hidden overlays stay as a dormant pool: creating border panels again on the next
    // reveal costs WindowServer round trips that stalled the overview and workspace motion.
    activeWindowID = nil
    lastPlan = nil
    lastDisplayedFrames.removeAll(keepingCapacity: true)
    compositorCommitPending = false
  }

  func setSuppressed(_ suppressed: Bool) {
    guard isSuppressed != suppressed else { return }
    isSuppressed = suppressed
    if suppressed {
      hide()
    }
  }

  func expectedEdgeFrames(
    windowFrame: (WindowID) -> Rect?
  ) -> [WindowID: [UInt32: Rect]] {
    overlays.reduce(into: [:]) { result, entry in
      guard entry.value.isVisible, let frame = windowFrame(entry.key) else { return }
      result[entry.key] = entry.value.expectedEdgeFrames(for: frame)
    }
  }

  private func commitVisibleOverlays() {
    let visibleOverlays = overlays.values.filter(\.isVisible)
    guard !visibleOverlays.isEmpty else {
      compositorCommitPending = false
      return
    }
    for overlay in visibleOverlays {
      overlay.applyCompositorFallback()
    }
    compositorCommitPending = false
  }

  private func revealPendingOpacities(
    in overlays: [BorderOverlay]
  ) {
    for overlay in overlays {
      overlay.revealPendingOpacity()
    }
    if let pendingPulse { pulseActiveRing(for: pendingPulse.windowID, requestedAt: pendingPulse.requestedAt) }
  }

  private func corners(for windowID: WindowID, at frame: Rect) -> WindowCorners {
    let corners = radiusProvider.corners(for: windowID, at: frame, screens: roundScreens())
    if radiusProvider.fitsScreen(windowID), reportedFitted.insert(windowID).inserted {
      WindowRingImage.warmUp
      NavigationActor.enqueue { RibbonProxyPresenter.screenFittedWindowIDs.insert(windowID) }
    }
    return corners
  }

  private func reusableOrNewOverlay(
    for windowID: WindowID,
    excluding reservedWindowIDs: Set<WindowID> = []
  ) -> BorderOverlay {
    if let (previousWindowID, overlay) = overlays.first(where: {
      !$0.value.isVisible && !reservedWindowIDs.contains($0.key)
    }) {
      overlays[previousWindowID] = nil
      overlay.retarget(to: windowID)
      overlay.setPresentationHidden(presentationHiddenWindowIDs.contains(windowID))
      overlay.setOrderingSuspended(fullscreenSuspendedWindowIDs.contains(windowID))
      overlays[windowID] = overlay
      return overlay
    }
    if let overlay = spareOverlays.popLast() {
      overlay.retarget(to: windowID)
      overlay.setPresentationHidden(presentationHiddenWindowIDs.contains(windowID))
      overlay.setOrderingSuspended(fullscreenSuspendedWindowIDs.contains(windowID))
      overlays[windowID] = overlay
      return overlay
    }
    let overlay = BorderOverlay(windowID: windowID)
    overlay.setPresentationHidden(presentationHiddenWindowIDs.contains(windowID))
    overlay.setOrderingSuspended(fullscreenSuspendedWindowIDs.contains(windowID))
    overlays[windowID] = overlay
    return overlay
  }
}

/// Departed windows stay hidden while a plan still tracks them where they left; one the
/// plan drops or places elsewhere, such as on another display, shows again.
func remainingBorderDepartures(_ departed: [WindowID: Rect?], tracked: [FrameAssignment]) -> [WindowID: Rect?] {
  let frames = Dictionary(tracked.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first })
  return departed.filter { windowID, left in frames[windowID].map { left == nil || $0 == left } ?? false }
}
