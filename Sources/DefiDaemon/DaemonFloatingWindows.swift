import AppKit
import DefiConfig
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import OSLog

@NavigationActor
extension Daemon {
func updateFloatingWindowFrames(
    from windows: [Window],
    externallyChangedFrames: [WindowID: Rect],
    displayGeometryChanged: Bool,
    mouseResizeGestureActive: Bool
  ) -> [WindowID: MonitorID] {
    var reassignedMonitorIDs: [WindowID: MonitorID] = [:]
    let trackedFloatingIDs = Set(
      state.monitors.flatMap(\.workspaces).flatMap { $0.floatingWindows + ($0.scratchpadWindows ?? []) }
    )
    floatingWindowFrames = floatingWindowFrames.filter {
      trackedFloatingIDs.contains($0.key)
    }
    displayMovedFloatingWindowIDs.formIntersection(trackedFloatingIDs)
    for window in windows where trackedFloatingIDs.contains(window.id) {
      if !displayGeometryChanged,
        mouseResizeGestureActive,
        // The drop decides, and Escape changes nothing.
        window.id != modDrag?.windowID,
        !platform.isWindowHidden(window.id),
        let targetMonitorID = window.monitorID,
        moveFloatingWindow(window.id, to: targetMonitorID, state: &state)
      {
        reassignedMonitorIDs[window.id] = targetMonitorID
      }
      if displayGeometryChanged {
        if floatingWindowFrames[window.id] == nil,
          let monitorID = state.monitorID(containing: window.id),
          let viewport = viewportsByMonitor[monitorID]
        {
          floatingWindowFrames[window.id] = constrainedFloatingFrame(
            window.frame,
            to: viewport
          )
        }
        continue
      }
      // Overview edits are logical until exit submits their native frames.
      if overviewState.isOpen, overviewFloatingFrameWriteIDs.contains(window.id) { continue }
      if let externalFrame = externallyChangedFrames[window.id] {
        let settledFrame = settledFloatingFrame(window.id, at: externalFrame, userResized: mouseResizeGestureActive)
        floatingWindowFrames[window.id] = settledFrame
        // Not accepted when it still has to move: the next layout then writes it.
        if settledFrame == externalFrame { platform.acceptObservedFrame(externalFrame, for: window.id) }
        continue
      }
      guard floatingWindowFrames[window.id] != nil else {
        if platform.isWindowHidden(window.id),
          let monitorID = state.monitorID(containing: window.id),
          let viewport = viewportsByMonitor[monitorID]
        {
          floatingWindowFrames[window.id] = constrainedFloatingFrame(window.frame, to: viewport)
        } else {
          floatingWindowFrames[window.id] = window.frame
        }
        continue
      }
      // Once the move lands, the size is the app's: Finder grows its Settings after they move.
      if displayMovedFloatingWindowIDs.contains(window.id), let target = floatingWindowFrames[window.id],
        abs(target.x - window.frame.x) < 2, abs(target.y - window.frame.y) < 2
      {
        displayMovedFloatingWindowIDs.remove(window.id)
        floatingWindowFrames[window.id] = window.frame
        platform.acceptObservedFrame(window.frame, for: window.id)
        continue
      }
      guard !platform.isWindowHidden(window.id),
        !platform.hasPendingFrameTransition(window.id)
      else {
        continue
      }
      floatingWindowFrames[window.id] = settledFloatingFrame(
        window.id, at: window.frame, userResized: mouseResizeGestureActive)
    }
    return reassignedMonitorIDs
  }

  /// Records where a floating window settled after a width command, and returns the frame it should
  /// have: centred as before when the app chose another width than the one asked for.
  func settledFloatingFrame(_ windowID: WindowID, at frame: Rect, userResized: Bool) -> Rect {
    let wasPending = state.windows[windowID]?.floatingWidthRequest?.accepted == nil
    state.settleFloatingWidth(of: windowID, at: frame.width, userResized: userResized)
    guard wasPending, let request = state.windows[windowID]?.floatingWidthRequest, request.accepted != nil,
      let viewport = state.monitorID(containing: windowID).flatMap({ viewportsByMonitor[$0] })
    else { return frame }
    return resizedFloatingFrame(frame, width: frame.width, centeredAt: request.centerX, in: viewport)
  }

  func rebaseFloatingWindowFrames(
    previousViewports: [MonitorID: Rect],
    nextViewports: [MonitorID: Rect],
    previousMonitorIDs: [WindowID: MonitorID],
    windowIDs: Set<WindowID>? = nil
  ) {
    let frames = windowIDs.map { windowIDs in
      floatingWindowFrames.filter { windowIDs.contains($0.key) }
    } ?? floatingWindowFrames
    let nextMonitorIDs = Dictionary(
      uniqueKeysWithValues: frames.keys.compactMap { windowID in
        state.monitorID(containing: windowID).map { (windowID, $0) }
      }
    )
    let rebasedFrames = rebasedFloatingWindowFrames(
      frames,
      previousViewports: previousViewports,
      nextViewports: nextViewports,
      previousMonitorIDs: previousMonitorIDs,
      nextMonitorIDs: nextMonitorIDs
    )
    for windowID in frames.keys {
      floatingWindowFrames[windowID] = rebasedFrames[windowID]
      if let frame = rebasedFrames[windowID] {
        state.windows[windowID]?.floatingWidthRequest?.centerX = frame.x + frame.width / 2
      }
    }
  }

  /// Centers each dialog over its owner, where the strip will show it once it has scrolled.
  func placeDialogsOverOwners(_ windowIDs: Set<WindowID>, viewports: [MonitorID: Rect]) {
    for monitor in state.monitors {
      guard let viewport = viewports[monitor.id] else { continue }
      for var workspace in monitor.workspaces {
        // Owners first: a dialog can have opened another one.
        let dialogs = workspace.floatingWindows.filter(windowIDs.contains)
          .sorted { dialogDepth($0, windows: state.windows) < dialogDepth($1, windows: state.windows) }
        guard !dialogs.isEmpty else { continue }
        workspace.scrollOffset = workspace.targetScrollOffset
        let layout = computeLayout(
          workspace: workspace, viewport: viewport,
          windows: workspace.columns.flatMap(\.windows).compactMap { state.windows[$0] },
          settings: state.layout(on: monitor.id))
        for windowID in dialogs {
          guard let ownerID = state.windows[windowID]?.transientOwnerID,
            let owner = layout.first(where: { $0.windowID == ownerID })?.frame
              ?? (workspace.floatingWindows.contains(ownerID) ? floatingFrame(for: ownerID) : nil),
            let current = floatingFrame(for: windowID)
          else { continue }
          let frame = dialogFrame(current, centeredOver: owner, in: viewport)
          floatingWindowFrames[windowID] = frame
          state.placeFloatingWindow(windowID, at: frame)
        }
      }
    }
  }

  func floatingAssignments(in workspace: Workspace) -> [FrameAssignment] {
    floatingAssignments(for: workspace.floatingWindows)
  }

  func floatingAssignments(for windowIDs: [WindowID]) -> [FrameAssignment] {
    windowIDs.compactMap { windowID in
      guard let frame = floatingFrame(for: windowID) else { return nil }
      return FrameAssignment(windowID: windowID, frame: frame)
    }
  }

  /// Commands build on the frames asked for, not on ones the apps have yet to reach or are parked at.
  func adoptFloatingTargets(_ windowIDs: Set<WindowID>) {
    for windowID in windowIDs {
      if let frame = floatingWindowFrames[windowID] { state.updateWindowFrame(frame, for: windowID) }
    }
  }

  func cancelPendingCommandFrameRead() {
    commandFrameReadTask?.cancel()
    commandFrameReadTask = nil
    commandsAfterFrameRead.removeAll(keepingCapacity: true)
    for reply in deferredFrameReplies {
      reply.fail("window geometry read cancelled; command was not applied")
    }
    deferredFrameReplies.removeAll(keepingCapacity: true)
  }

  private func floatingFrame(for windowID: WindowID) -> Rect? {
    if let frame = floatingWindowFrames[windowID] {
      return frame
    }
    guard let rawFrame = state.windows[windowID]?.frame else { return nil }
    let frame = state.monitorID(containing: windowID)
      .flatMap { viewportsByMonitor[$0] }
      .map { constrainedFloatingFrame(rawFrame, to: $0) }
      ?? rawFrame
    floatingWindowFrames[windowID] = frame
    return frame
  }

  func roundAnimatedPosition(
    _ assignment: FrameAssignment
  ) -> FrameAssignment {
    FrameAssignment(
      windowID: assignment.windowID,
      frame: Rect(
        x: assignment.frame.x.rounded(),
        y: assignment.frame.y.rounded(),
        width: assignment.frame.width,
        height: assignment.frame.height
      )
    )
  }

  func preserveIntrinsicSize(_ assignment: FrameAssignment) -> FrameAssignment {
    guard let window = state.windows[assignment.windowID], window.intrinsicSize else {
      return assignment
    }
    let width = window.frame.width
    let height = window.frame.height
    return FrameAssignment(
      windowID: assignment.windowID,
      frame: Rect(
        x: assignment.frame.x + (assignment.frame.width - width) / 2,
        y: assignment.frame.y + (assignment.frame.height - height) / 2,
        width: width,
        height: height
      )
    )
  }
}

func floatingWindowIDsForWorkspaceMutation(
  monitors: [Monitor],
  monitorID: MonitorID
) -> Set<WindowID> {
  guard let monitor = monitors.first(where: { $0.id == monitorID }),
    let workspace = monitor.workspaces.first(where: {
      $0.id == monitor.activeWorkspace
    })
  else { return [] }
  return Set(workspace.floatingWindows)
}

func rebasedFloatingWindowFrames(
  _ frames: [WindowID: Rect],
  previousViewports: [MonitorID: Rect],
  nextViewports: [MonitorID: Rect],
  previousMonitorIDs: [WindowID: MonitorID],
  nextMonitorIDs: [WindowID: MonitorID]
) -> [WindowID: Rect] {
  Dictionary(uniqueKeysWithValues: frames.compactMap { windowID, frame in
    guard let previousMonitorID = previousMonitorIDs[windowID],
      let previousViewport = previousViewports[previousMonitorID],
      let nextMonitorID = nextMonitorIDs[windowID],
      let nextViewport = nextViewports[nextMonitorID]
    else { return nil }
    return (
      windowID,
      rebasedFloatingFrame(frame, from: previousViewport, to: nextViewport)
    )
  })
}
