import CoreGraphics
import DefiCore
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import DefiUI

extension Daemon {
  var physicalMonitorFrames: [MonitorID: Rect] {
    Dictionary(latestMonitors.map { ($0.id, $0.physicalFrame) }) { first, _ in first }
  }

  func mousePointer() -> (x: Double, y: Double)? {
    mousePointerLocation().map { (Double($0.x), Double($0.y)) }
  }

  /// Once ever, after a drop released where macOS tiles too: it resizes the window before Defi
  /// moves it, so the notice names the setting. Only the installed app shows it, never a test.
  func noticeMacOSTilingOnce() {
    let shownKey = "macOSTilingNoticeShown"
    guard Bundle.main.bundleURL.pathExtension == "app", !UserDefaults.standard.bool(forKey: shownKey),
      let pointer = mousePointer(),
      let monitor = latestMonitors.first(where: {
        $0.physicalFrame.contains(centerOf: Rect(x: pointer.x, y: pointer.y, width: 0, height: 0))
      })
    else { return }
    func tiles(_ sides: Bool, _ top: Bool) -> Bool {
      macOSTilesRelease(at: pointer, screen: monitor.physicalFrame, visible: monitor.frame, sides: sides, top: top)
    }
    // Reads the preferences only for a release in a tiling place.
    guard tiles(true, true) else { return }
    let tiling = systemWindowTilingByEdgeDrag()
    guard tiles(tiling.sides, tiling.top) else { return }
    UserDefaults.standard.set(true, forKey: shownKey)
    platform.recordPerformanceTrace("macos-tiling-notice")
    Task { @MainActor in
      // After Defi has put the window back.
      try? await Task.sleep(for: .seconds(1.5))
      presentMacOSTilingNotice()
    }
  }

  /// Every held frame: scrolls the strip while the dragged window rests at a side edge and
  /// updates the drop under the pointer. Only the overlay moves; the drop commits the scroll.
  func advanceDragEdgeScroll() {
    guard var edge = dragEdgeScroll else { return }
    // The pointer the carried window follows, on the refresh that shows it: the strip then
    // scrolls frame by frame with it, and no event is made to read the cursor each tick.
    let uptime = ProcessInfo.processInfo.systemUptime
    let frame = platform.windowProxyPointer.flatMap { uptime - $0.time < 0.05 ? $0 : nil }
    guard let pointer = frame.map({ ($0.x, $0.y) }) ?? mousePointer() else { return }
    guard dragEdgeScrollIsCurrent(edge) else {
      presentMouseDropPreview(edge.windowID, pointer: pointer)
      return
    }
    let wasInZone = edge.isInEdgeZone
    let changed = edge.advance(
      pointer: pointer, now: frame?.time ?? uptime, refreshRate: activeDisplayRefreshRate,
      state: state)
    dragEdgeScroll = edge
    if edge.isInEdgeZone != wasInZone {
      platform.recordPerformanceTrace(
        "drag-edge-scroll window=\(edge.windowID.rawValue) phase=\(edge.phase) offset=\(edge.offset)")
    }
    // The target follows the pointer every frame; an unchanged one redraws nothing.
    presentMouseDropPreview(edge.windowID, pointer: pointer, force: changed)
  }

  /// The release drops the window where the overlay shows it: waiting for Accessibility to
  /// report a window the pointer already placed held a slow app's drop for up to a second.
  func dropPreviewedWindowOnRelease(movedByMacOS: Bool = true) {
    guard let target = proxyPreviewTarget, let windowID = activelyResizedWindowID,
      state.windows[windowID]?.floating == false else { return }
    let monitorFrames = physicalMonitorFrames, viewports = viewportsByMonitor
    let edgeScroll = dragEdgeScroll.flatMap {
      $0.isCurrent(state: state, viewports: viewports, monitorFrames: monitorFrames) ? $0 : nil
    }
    var dropState = edgeScroll?.applied(to: state) ?? state
    let reordered = applyMouseDrop(windowID, target, state: &dropState, viewports: viewports,
      monitorFrames: monitorFrames)
    state = dropState
    mouseGestureDroppedOnOverlay = true
    platform.recordPerformanceTrace("mouse-drop window=\(windowID.rawValue) target=\(target)")
    platform.endWindowProxyPreview()
    if movedByMacOS { noticeMacOSTilingOnce() }
    if reordered, let destination = state.monitorID(containing: windowID),
      destination != mouseGestureScrollAnchor?.monitorID
    {
      mouseGestureScrollAnchor = nil
      activeMonitorID = destination
    }
    if edgeScroll?.scrolled == true { mouseGestureScrollAnchor = nil }
    synchronizeScrollOffsets(state: &state, viewports: viewports)
    // As the synchronized drop: the strip moves only when the window would sit partly off screen.
    if let anchor = mouseGestureScrollAnchor,
      windowStaysInView(windowID, holding: anchor, state: state, viewports: viewports)
    {
      restoreWorkspaceScroll(anchor, state: &state)
    }
    // Laid out at the old scroll, the windows would move again at the next synchronization.
    snapScrollOffsetsToTargets()
    let animated = animationsEnabled
    if animated { proxyDroppedWindowID = windowID }
    finishMouseGestureTracking()
    applyCurrentLayout(asynchronousPositions: true, updateVisibility: true, positionTimeoutSeconds: 0.05,
      animated: animated, source: animated ? "mouse-drop-animation" : "desktop-sync")
    persistTopology()
    updateMenuBar()
    needsDesktopSync = true
  }

  /// Marks on the overlay where a drop at `pointer` would land; nil previews no drop.
  func presentMouseDropPreview(_ windowID: WindowID, pointer: (x: Double, y: Double)?, force: Bool = false) {
    var force = force
    if let edge = dragEdgeScroll, edge.windowID != windowID || !dragEdgeScrollIsCurrent(edge) {
      // The strip returns to where it really is, and the drop target with it.
      dragEdgeScroll = nil
      force = true
      platform.recordPerformanceTrace("drag-edge-scroll window=\(edge.windowID.rawValue) cancelled")
    }
    let monitorFrames = physicalMonitorFrames
    let viewports = viewportsByMonitor
    let viewed = dragEdgeScroll?.applied(to: state) ?? state
    let target = pointer.flatMap { pointer in
      mouseDropTarget(windowID, pointer: dragEdgeScroll?.targetPointer(pointer) ?? pointer,
        previous: proxyPreviewTarget, allowsStacking: dragEdgeScroll?.isInEdgeZone != true,
        state: viewed, viewports: viewports, monitorFrames: monitorFrames)
    }
    guard force || target != proxyPreviewTarget else { return }
    if target != proxyPreviewTarget {
      if config.input.haptics, mouseDropSlotMoved(windowID, from: proxyPreviewTarget, to: target, state: viewed,
        viewports: viewports, monitorFrames: monitorFrames)
      {
        platform.playDropSlotHaptic()
      }
      platform.recordPerformanceTrace(
        "mouse-drop-preview window=\(windowID.rawValue) target=\(target.map { "\($0)" } ?? "none")"
          + (dragEdgeScroll.map { " edge-offset=\($0.offset)" } ?? ""))
    }
    proxyPreviewTarget = target
    // The strip scrolling at an edge moves under the pointer at once.
    var scroll: (shift: Double, windowIDs: Set<WindowID>)?
    if let edge = dragEdgeScroll {
      scroll = presentedEdgeScrollOffset.map { edgeScrollShift(edge, since: $0, viewports: viewports) }
      presentedEdgeScrollOffset = edge.offset
    } else {
      presentedEdgeScrollOffset = nil
    }
    platform.presentWindowProxyPreview(
      mouseDropHeldFrames(windowID, target, state: viewed, viewports: viewports, monitorFrames: monitorFrames),
      heldWindowID: windowID,
      rejectedFrame: mouseDropRejectedFrame(target, state: viewed, viewports: viewports),
      hint: target.flatMap { mouseDropHintFrame(windowID, $0, state: viewed, viewports: viewports) },
      scroll: scroll)
  }

  /// The points the strip moved since `offset` was drawn: its windows follow the pointer
  /// at once instead of springing after it.
  private func edgeScrollShift(
    _ edge: DragEdgeScroll, since offset: Double, viewports: [MonitorID: Rect]
  ) -> (shift: Double, windowIDs: Set<WindowID>) {
    let workspace = state.monitors.first { $0.id == edge.anchor.monitorID }?.workspaces
      .first { $0.id == edge.anchor.workspaceID }
    let windowIDs = workspace.map {
      Set($0.columns.flatMap(\.windows)).subtracting(pinnedWindowIDs($0.columns))
        .subtracting(inactiveTabWindowIDs($0.columns))
    } ?? []
    let strip = viewports[edge.anchor.monitorID].map {
      scrollingStripWidth(workspace?.columns ?? [], viewport: $0, windowsByID: state.windows,
        settings: state.layout(on: edge.anchor.monitorID))
    } ?? 0
    return ((offset - edge.offset) * strip, windowIDs)
  }

  /// Without the overlay carrying the window nothing draws the scroll, so the strip stays.
  private func dragEdgeScrollIsCurrent(_ edge: DragEdgeScroll) -> Bool {
    platform.windowProxyCarrying
      && edge.isCurrent(state: state, viewports: viewportsByMonitor, monitorFrames: physicalMonitorFrames)
  }
}
