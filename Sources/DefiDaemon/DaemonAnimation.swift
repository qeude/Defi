import AppKit
import DefiConfig
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import OSLog

func workspaceFocusNeedsNativeCancellation(
  requestGeneration: UInt64,
  submittedGeneration: UInt64?,
  currentGeneration: UInt64
) -> Bool {
  requestGeneration != currentGeneration
    && submittedGeneration == requestGeneration
}

func focusInputNeedsRefresh(
  requestTimestamp: TimeInterval,
  newInputTimestamp: TimeInterval
) -> Bool {
  newInputTimestamp > requestTimestamp
}

func commandFocusAfterNoOp(
  _ request: PendingAnimatedFocus,
  inputTimestamp: TimeInterval
) -> PendingAnimatedFocus {
  PendingAnimatedFocus(
    windowID: request.windowID,
    previousSelectedWindowID: request.previousSelectedWindowID,
    monitorID: request.monitorID,
    sourceWorkspaceID: request.sourceWorkspaceID,
    commandGeneration: request.commandGeneration,
    focusInputTimestamp: max(request.focusInputTimestamp, inputTimestamp),
    cursorWarpInputTimestamp: request.cursorWarpInputTimestamp,
    retryCount: request.retryCount
  )
}

func workspaceFocusAfterNoOp(
  _ request: PendingWorkspaceFocus,
  inputTimestamp: TimeInterval
) -> PendingWorkspaceFocus {
  PendingWorkspaceFocus(
    monitorID: request.monitorID,
    requestedWorkspaceID: request.requestedWorkspaceID,
    previousWorkspaceID: request.previousWorkspaceID,
    requestedWindowID: request.requestedWindowID,
    restoresPreviousWorkspaceOnCancellation:
      request.restoresPreviousWorkspaceOnCancellation,
    commandGeneration: request.commandGeneration,
    focusInputTimestamp: max(request.focusInputTimestamp, inputTimestamp),
    cursorWarpInputTimestamp: request.cursorWarpInputTimestamp,
    retryCount: request.retryCount
  )
}

func workspaceTransitionPathIsClear(
  ownerFrame: Rect,
  otherMonitorFrames: [Rect]
) -> Bool {
  let envelope = Rect(
    x: ownerFrame.x,
    y: ownerFrame.y - ownerFrame.height,
    width: ownerFrame.width,
    height: ownerFrame.height * 3
  )
  return otherMonitorFrames.allSatisfy { other in
    envelope.x + envelope.width <= other.x
      || other.x + other.width <= envelope.x
      || envelope.y + envelope.height <= other.y
      || other.y + other.height <= envelope.y
  }
}

@NavigationActor
extension Daemon {
  var animationsEnabled: Bool {
    config.animation.enabled
      && !platform.reduceMotion
  }

  func safeWorkspaceVerticalTransition(
    _ intent: WorkspaceTransitionIntent
  ) -> WorkspaceVerticalTransition? {
    guard animationsEnabled,
      pendingDisplaySyncDeadlines.isEmpty,
      latestMonitors.count == state.monitors.count,
      let monitor = state.monitors.first(where: { $0.id == intent.monitorID }),
      let outgoing = monitor.workspaces.first(where: {
        $0.id == intent.outgoingWorkspaceID
      }),
      let incoming = monitor.workspaces.first(where: {
        $0.id == intent.incomingWorkspaceID
      }),
      let ownerFrame = latestMonitors.first(where: {
        $0.id == intent.monitorID
      })?.physicalFrame
    else { return nil }
    // The overlay also slides to and from an empty workspace: the other side, or the
    // wallpaper alone, moves on the same timeline.
    let participantWindowIDs = Set(
      outgoing.columns.flatMap(\.windows) + outgoing.floatingWindows
        + incoming.columns.flatMap(\.windows) + incoming.floatingWindows
    )
    guard !participantWindowIDs.isEmpty,
      participantWindowIDs.isSubset(of: platform.frameWritableWindowIDs),
      participantWindowIDs.isDisjoint(with: state.nativeFullscreenWindowIDs),
      workspaceTransitionPathIsClear(
        ownerFrame: ownerFrame,
        otherMonitorFrames: latestMonitors.compactMap {
          $0.id == intent.monitorID ? nil : $0.physicalFrame
        }
      )
    else { return nil }
    return WorkspaceVerticalTransition(
      monitorID: intent.monitorID,
      outgoingWorkspaceID: intent.outgoingWorkspaceID,
      direction: intent.direction
    )
  }

  func dispatchWorkspaceVerticalTransition(
    _ transition: WorkspaceVerticalTransition,
    affectedMonitorIDs: Set<MonitorID>,
    forcingFloatingFrameWritesFor forcedFloatingWindowIDs: Set<WindowID>,
    postCommitFocus: PostCommitFocus,
    commandPerformance: CommandPerformanceContext
  ) {
    beginFrameAnimationActivity()
    applyCurrentLayout(
      monitorIDs: affectedMonitorIDs,
      asynchronousPositions: true,
      updateVisibility: true,
      positionTimeoutSeconds: 0.05,
      animated: true,
      positionsOnly: true,
      postCommitFocus: postCommitFocus,
      forcingFloatingFrameWritesFor: forcedFloatingWindowIDs,
      workspaceTransition: transition,
      commandPerformance: commandPerformance,
      source: "workspace-transition"
    )
    needsDesktopSync = true
  }

  /// Snaps every scroll offset to its target; true when an active workspace scrolls with animation.
  func startScrollAnimationsIfNeeded() -> Bool {
    let scrolls = animationsEnabled && state.monitors.contains { monitor in
      monitor.workspaces.contains {
        $0.id == monitor.activeWorkspace && abs($0.scrollOffset - $0.targetScrollOffset) >= 0.000_1
      }
    }
    snapScrollOffsetsToTargets()
    if scrolls {
      beginFrameAnimationActivity()
    }
    return scrolls
  }

  func beginFrameAnimationActivity() {
    if !frameNotificationsSuspended {
      platform.enqueuePresentation { $0.presentSetFrameNotificationsEnabled(false) }
      frameNotificationsSuspended = true
    }
    // The overlay runs the motion on its own display link: ticks keep the follow-up rate,
    // and only a held window (tick()) asks for the display's.
    scheduleTick()
  }

  func snapScrollOffsetsToTargets() {
    for monitorIndex in state.monitors.indices {
      for workspaceIndex in state.monitors[monitorIndex].workspaces.indices {
        state.monitors[monitorIndex].workspaces[workspaceIndex].scrollOffset =
          state.monitors[monitorIndex].workspaces[workspaceIndex].targetScrollOffset
      }
    }
  }

  func dispatchScrollAnimation(
    monitorIDs: Set<MonitorID>? = nil,
    forcingFloatingFrameWritesFor forcedFloatingWindowIDs: Set<WindowID> = [],
    commandPerformance: CommandPerformanceContext? = nil
  ) {
    applyCurrentLayout(
      monitorIDs: monitorIDs,
      asynchronousPositions: true,
      updateVisibility: true,
      positionTimeoutSeconds: 0.05,
      animated: true,
      positionsOnly: true,
      forcingFloatingFrameWritesFor: forcedFloatingWindowIDs,
      commandPerformance: commandPerformance,
      source: "command-animation"
    )
    needsDesktopSync = true
  }

  func dispatchManagedLayoutAnimation(
    monitorIDs: Set<MonitorID>? = nil,
    forcingFloatingFrameWritesFor forcedFloatingWindowIDs: Set<WindowID> = [],
    commandPerformance: CommandPerformanceContext? = nil
  ) -> Bool {
    guard animationsEnabled else { return false }
    snapScrollOffsetsToTargets()
    beginFrameAnimationActivity()
    applyCurrentLayout(
      monitorIDs: monitorIDs,
      asynchronousPositions: true,
      updateVisibility: true,
      positionTimeoutSeconds: 0.05,
      animated: true,
      forcingFloatingFrameWritesFor: forcedFloatingWindowIDs,
      commandPerformance: commandPerformance,
      source: "command-layout-animation"
    )
    needsDesktopSync = true
    return true
  }

  func beginMouseGesture() {
    // Its release was missed.
    cancelModDrag()
    mouseGestureGeneration &+= 1
    mouseGestureDroppedOnOverlay = false
    mouseGestureSettlement = nil
    mouseGesturePreempted = false
    activelyResizedWindowID = nil
    mouseGestureInitialFrame = nil
    proxyPreviewTarget = nil
    dragEdgeScroll = nil
    presentedEdgeScrollOffset = nil
    mouseGestureChangedWindowFrame = false
    mouseGestureScrollAnchor = nil
  }

  func preemptMouseGesture() {
    cancelModDrag()
    mouseGestureGeneration &+= 1
    mouseGesturePreempted = true
    finishMouseGestureTracking()
  }

  func finishMouseGestureTracking(
    preservingScrollAnchor: Bool = false
  ) {
    modDrag = nil
    mouseGestureSettlement = nil
    activelyResizedWindowID = nil
    mouseGestureInitialFrame = nil
    proxyPreviewTarget = nil
    dragEdgeScroll = nil
    presentedEdgeScrollOffset = nil
    mouseGestureChangedWindowFrame = false
    if !preservingScrollAnchor {
      mouseGestureScrollAnchor = nil
    }
  }

  func finishPendingAnimatedFocusIfReady() {
    discardSupersededPendingFocus()
    if let pendingAnimatedFocus = focus.pendingAnimatedFocus,
      focusIsReady(pendingAnimatedFocus.windowID)
    {
      self.focus.queueCommand(nil)
      commitCommandFocus(
        pendingAnimatedFocus.windowID,
        previousSelectedWindowID:
          pendingAnimatedFocus.previousSelectedWindowID,
        monitorID: pendingAnimatedFocus.monitorID,
        sourceWorkspaceID: pendingAnimatedFocus.sourceWorkspaceID,
        commandGeneration: pendingAnimatedFocus.commandGeneration,
        focusInputTimestamp: pendingAnimatedFocus.focusInputTimestamp,
        cursorWarpInputTimestamp: pendingAnimatedFocus.cursorWarpInputTimestamp,
        retryCount: pendingAnimatedFocus.retryCount
      )
    }
  }

  func preserveFocusIntentAfterNoOp(at inputTimestamp: TimeInterval) {
    if let commandRequest = focus.pendingAnimatedFocus ?? focus.submittedCommandFocus,
      focusInputNeedsRefresh(
        requestTimestamp: commandRequest.focusInputTimestamp,
        newInputTimestamp: inputTimestamp
      )
    {
      if focus.submittedCommandFocus != nil {
        invalidateSubmittedCommandFocus(recoveringTo: commandRequest.windowID)
      }
      focus.queueCommand(commandFocusAfterNoOp(commandRequest, inputTimestamp: inputTimestamp))
    }

    if let workspaceRequest = focus.pendingWorkspaceFocus,
      focusInputNeedsRefresh(
        requestTimestamp: workspaceRequest.focusInputTimestamp,
        newInputTimestamp: inputTimestamp
      )
    {
      if focus.submittedWorkspaceFocusGeneration == workspaceRequest.commandGeneration {
        invalidateSubmittedWorkspaceFocus(recoveringTo: workspaceRequest.requestedWindowID)
      }
      focus.queueWorkspace(workspaceFocusAfterNoOp(workspaceRequest, inputTimestamp: inputTimestamp))
    }
  }

  func finishPendingWorkspaceFocusIfReady() {
    discardSupersededPendingFocus()
    guard let request = focus.pendingWorkspaceFocus,
      focus.submittedWorkspaceFocusGeneration != request.commandGeneration,
      focusIsReady(request.requestedWindowID)
    else { return }

    let submission = focus.submitWorkspace(request)
    let requestID = platform.focus(
      request.requestedWindowID,
      unlessUserInputAfter: request.focusInputTimestamp,
      cursorWarpUnlessPointerMovedAfter: request.cursorWarpInputTimestamp,
      cursorWarpIsCurrent: { [weak self] in
        guard let self else { return false }
        return self.focus.workspaceCompletionIsCurrent(request, submission: submission)
      },
      completion: { [weak self] result in
        self?.commitWorkspaceCommandFocus(result: result, request: request, submission: submission)
      }
    )
    submittedWorkspaceFocusSlot.record(requestID, timestamp: request.focusInputTimestamp)
  }

  private func discardSupersededPendingFocus() {
    if let request = focus.pendingWorkspaceFocus,
      workspaceFocusNeedsNativeCancellation(
        requestGeneration: request.commandGeneration,
        submittedGeneration: focus.submittedWorkspaceFocusGeneration,
        currentGeneration: commandGeneration
      )
    {
      invalidateSubmittedWorkspaceFocus(
        recoveringTo: state.selectedWindowID(on: request.monitorID)
      )
    }
    focus.discardSupersededPendingFocus(commandGeneration: commandGeneration)
  }

  /// Frame debt from sibling windows must not block keyboard focus on the selected window.
  func focusIsReady(_ windowID: WindowID) -> Bool {
    platform.focusFrameIsReady(windowID)
  }

  func isSpeculativeRibbonNavigation(_ command: Command) -> Bool {
    if case .focusColumn = command {
      return true
    }
    return false
  }

}
