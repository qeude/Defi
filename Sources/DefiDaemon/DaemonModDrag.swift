import CoreGraphics
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation

struct ModDrag {
  let windowID: WindowID
  let start: CGPoint
  /// The window where it was pressed.
  let frame: Rect
  var moving = false
  /// Where the real window follows the pointer, when no overlay carries its picture.
  var followedFrame: Rect?

  func frame(at pointer: (x: Double, y: Double)) -> Rect {
    Rect(x: frame.x + pointer.x - start.x, y: frame.y + pointer.y - start.y,
      width: frame.width, height: frame.height)
  }
}

/// Moves a window by dragging anywhere inside it with the modifier held. macOS moves nothing:
/// the overlay carries the window and the drop writes its frame once, or without an overlay the
/// window itself follows the pointer. Everything between is the title-bar drag's own path.
@NavigationActor
extension Daemon {
  /// Shown windows Defi places. A window in native full screen keeps its clicks.
  var movableWindowIDs: Set<WindowID> {
    Set(state.monitors.flatMap { monitor in
      monitor.workspaces.filter { $0.id == monitor.activeWorkspace }
        .flatMap { $0.columns.flatMap(\.windows) + $0.floatingWindows }
    }).subtracting(state.nativeFullscreenWindowIDs)
  }

  func handleModDrag(_ event: ModDragEvent) {
    guard desktopSessionActive, !shouldShutdown, !restorationInFlight, !overviewState.isOpen else {
      return cancelModDrag()
    }
    switch event {
    case .pressed(let windowID, let start, let timestamp):
      beginMouseGesture()
      guard movableWindowIDs.contains(windowID),
        let frame = platform.windowServerFrame(windowID) ?? state.windows[windowID]?.frame else { return }
      platform.fadeWindowProxies()
      modDrag = ModDrag(windowID: windowID, start: start, frame: frame)
      focusClickedWindow(windowID)
      // The app never sees the press, so macOS does not focus it.
      if !platform.isWindowNativelyFocused(windowID) {
        _ = platform.focus(windowID, unlessUserInputAfter: timestamp)
      }
    case .began:
      guard let drag = modDrag else { return }
      modDrag?.moving = true
      activelyResizedWindowID = drag.windowID
      mouseGestureScrollAnchor = workspaceScrollAnchor(containing: drag.windowID, state: state)
      platform.recordPerformanceTrace("mod-drag window=\(drag.windowID.rawValue)")
      scheduleTick()
    case .ended(let location):
      endModDrag(at: (Double(location.x), Double(location.y)))
    case .cancelled:
      cancelModDrag()
    }
  }

  /// Every held frame: macOS sends no window event for a window it does not move.
  func advanceModDrag() {
    guard let drag = modDrag, drag.moving, state.windows[drag.windowID] != nil else { return }
    platform.carryWindowProxy(drag.windowID, stretches: false,
      grab: (drag.frame.x + drag.frame.width / 2 - drag.start.x, drag.frame.y + drag.frame.height / 2 - drag.start.y))
    guard let pointer = platform.windowProxyPointer.map({ ($0.x, $0.y) }) ?? mousePointer() else { return }
    let carrying = platform.windowProxyCarrying
    if !carrying { followModDrag(at: pointer) }
    if state.windows[drag.windowID]?.floating == true {
      presentFloatingDrag(drag, at: pointer)
      return
    }
    if carrying, dragEdgeScroll?.windowID != drag.windowID {
      dragEdgeScroll = DragEdgeScroll(windowID: drag.windowID, state: state, viewports: viewportsByMonitor,
        monitorFrames: physicalMonitorFrames)
    }
    if !carrying || dragEdgeScroll == nil { presentMouseDropPreview(drag.windowID, pointer: pointer) }
  }

  /// Without an overlay (no Screen Recording, animations off) the layout writes the window under
  /// the pointer; the others keep their place until the drop.
  func followModDrag(at pointer: (x: Double, y: Double)) {
    guard let drag = modDrag, drag.moving else { return }
    let frame = shownFrame(drag, at: pointer)
    guard frame != drag.followedFrame ?? drag.frame else { return }
    modDrag?.followedFrame = frame
    applyCurrentLayout(monitorIDs: state.monitorID(containing: drag.windowID).map { [$0] },
      asynchronousPositions: true, updateVisibility: true, positionTimeoutSeconds: 0.05, source: "mod-drag")
  }

  private func endModDrag(at pointer: (x: Double, y: Double)) {
    guard let drag = modDrag, drag.moving else {
      modDrag = nil
      return
    }
    if state.windows[drag.windowID]?.floating == true { return dropFloatingWindow(drag, at: pointer) }
    presentMouseDropPreview(drag.windowID, pointer: pointer)
    guard proxyPreviewTarget != nil else { return cancelModDrag() }
    modDrag = nil
    platform.releaseCarriedWindow()
    dropPreviewedWindowOnRelease(movedByMacOS: false)
  }

  /// The window goes back where it was pressed.
  func cancelModDrag() {
    guard let drag = modDrag else { return }
    finishMouseGestureTracking()
    guard drag.moving else { return }
    mouseGesturePreempted = true
    platform.releaseCarriedWindow()
    platform.endWindowProxyPreview()
    platform.recordPerformanceTrace("mod-drag-cancelled window=\(drag.windowID.rawValue)")
    var returned = Set<WindowID>()
    if drag.followedFrame != nil, state.windows[drag.windowID]?.floating == true {
      // A sync may have handed it to the display it was over.
      if let monitorID = monitorID(showing: drag.frame, pointer: (drag.start.x, drag.start.y)) {
        moveFloatingWindow(drag.windowID, to: monitorID, state: &state)
        activeMonitorID = monitorID
      }
      floatingWindowFrames[drag.windowID] = drag.frame
      returned = [drag.windowID]
    }
    layOutAfterModDrag(drag.windowID, forcing: returned)
    if !returned.isEmpty {
      persistTopology()
      updateMenuBar()
    }
  }

  private func dropFloatingWindow(_ drag: ModDrag, at pointer: (x: Double, y: Double)) {
    let frame = presentFloatingDrag(drag, at: pointer)
    if let monitorID = monitorID(showing: frame, pointer: pointer) {
      moveFloatingWindow(drag.windowID, to: monitorID, state: &state)
      activeMonitorID = monitorID
    }
    floatingWindowFrames[drag.windowID] = frame
    finishMouseGestureTracking()
    mouseGesturePreempted = true
    platform.releaseCarriedWindow()
    platform.endWindowProxyPreview()
    layOutAfterModDrag(drag.windowID, forcing: [drag.windowID])
    persistTopology()
    updateMenuBar()
  }

  private func layOutAfterModDrag(_ windowID: WindowID, forcing floating: Set<WindowID> = []) {
    let animated = animationsEnabled
    if animated { proxyDroppedWindowID = windowID }
    applyCurrentLayout(asynchronousPositions: true, updateVisibility: true, positionTimeoutSeconds: 0.05,
      animated: animated, forcingFloatingFrameWritesFor: floating,
      source: animated ? "mouse-drop-animation" : "desktop-sync")
    needsDesktopSync = true
  }

  /// Another display draws the window only while it previews a drop there. A floating window
  /// has no landing zone, so the hint is empty.
  @discardableResult
  private func presentFloatingDrag(_ drag: ModDrag, at pointer: (x: Double, y: Double)) -> Rect {
    let frame = shownFrame(drag, at: pointer)
    platform.presentWindowProxyPreview([drag.windowID: frame], heldWindowID: drag.windowID, rejectedFrame: nil,
      hint: Rect(x: 0, y: 0, width: 0, height: 0))
    return frame
  }

  private func shownFrame(_ drag: ModDrag, at pointer: (x: Double, y: Double)) -> Rect {
    var frame = drag.frame(at: pointer)
    if let screen = latestMonitors.first(where: { $0.id == monitorID(showing: frame, pointer: pointer) })?.frame {
      // macOS keeps the title bar between the menu bar and the visible bottom, as `parkedFrame` does.
      frame.y = max(min(frame.y, screen.y + screen.height - 32), screen.y)
    }
    return frame
  }

  private func monitorID(showing frame: Rect, pointer: (x: Double, y: Double)) -> MonitorID? {
    let point = Rect(x: pointer.x, y: pointer.y, width: 0, height: 0)
    return (latestMonitors.first { $0.physicalFrame.contains(centerOf: frame) }
      ?? latestMonitors.first { $0.physicalFrame.contains(centerOf: point) })?.id
  }
}
