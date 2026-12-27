import CoreGraphics
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation

struct PendingPointerRest {
  let invocation: PointerMotionInvocation
  let previousWindowID: WindowID?
  let generation: UInt64
  let session: UInt64
  let deadline: DispatchTime
}

@NavigationActor
extension Daemon {
  func handleEventTapReenabled(at timestamp: TimeInterval) {
    // Scroll events were lost: a pan may never see its fingers lift.
    cancelScrollPan()
    platform.invalidateInputAfterEventTapReenabled(at: timestamp)
    focus.discardDisplacedFocus()
    invalidatePointerFocusIntent()
    rearmPointerFocusTransition()
    needsDesktopSync = true
    scheduleTick()
  }

  func handlePointerMotion(_ invocation: PointerMotionInvocation) {
    // The strip is drawn panned over windows that have not moved yet.
    guard !shouldShutdown, !restorationInFlight, scrollPan == nil else { return }
    defer { if pointerFocusPending { scheduleTick() } }
    if pointerRawWindowTransitionRequiresRefresh(
      previousRawWindowID: lastRawPointerWindowID,
      currentRawWindowID: invocation.windowID
    ) {
      platform.invalidatePointerHitTestCache()
    }
    lastRawPointerWindowID = invocation.windowID
    guard
      pointerFocusIntentIsCurrent(
        pointerTimestamp: invocation.timestamp,
        latestUserInputTimestamp: platform.userInputTracker.latestEventTimestamp,
        latestPointerMotionTimestamp: platform.pointerMotionTracker.latestTimestamp
      )
    else {
      invalidatePointerFocusIntent()
      rearmPointerFocusTransition()
      pointerFocusIgnoredCount += 1
      return
    }
    pointerHitTestTask?.cancel()
    let rest = PendingPointerRest(
      invocation: invocation, previousWindowID: lastPointerWindowID,
      generation: commandGeneration, session: desktopSessionGeneration,
      deadline: .now() + .milliseconds(config.input.focusFollowsMouseDelayMS)
    )
    let armed = pendingPointerRest != nil
    pendingPointerRest = rest
    // Each motion pushes the deadline back, so focus waits for the pointer to rest; one timer
    // serves a whole burst of motions.
    if !armed { armPointerRest(at: rest.deadline) }
  }

  private func armPointerRest(at deadline: DispatchTime) {
    NavigationActor.shared.queue.asyncAfter(deadline: deadline) { [weak self] in
      NavigationActor.assumeIsolated { self?.pointerRestDeadlineReached() }
    }
  }

  private func pointerRestDeadlineReached() {
    guard let rest = pendingPointerRest else { return }
    guard rest.deadline <= .now() else { return armPointerRest(at: rest.deadline) }
    pendingPointerRest = nil
    guard desktopSessionGeneration == rest.session, commandGeneration == rest.generation else { return }
    let invocation = rest.invocation
    // The event names the window under the pointer; no overlay hides another when that one is managed.
    if let windowID = invocation.windowID, windowID == lastPointerWindowID, state.windows[windowID] != nil {
      return applyPointerMotion(invocation, pointerWindowID: windowID)
    }
    pointerHitTestTask = Task { [weak self] in
      guard let self else { return }
      let hit = await platform.managedWindowID(
        at: invocation.location, rawWindowID: invocation.windowID, retaining: rest.previousWindowID
      )
      guard !Task.isCancelled, desktopSessionActive, !shouldShutdown, !restorationInFlight,
        desktopSessionGeneration == rest.session, commandGeneration == rest.generation,
        pointerFocusIntentIsCurrent(pointerTimestamp: invocation.timestamp,
          latestUserInputTimestamp: platform.userInputTracker.latestEventTimestamp,
          latestPointerMotionTimestamp: platform.pointerMotionTracker.latestTimestamp)
      else { return }
      applyPointerMotion(invocation, pointerWindowID: normalizedPointerWindowID(
        rawWindowID: invocation.windowID, hitTestedWindowID: hit
      ))
    }
  }

  func applyPointerMotion(_ invocation: PointerMotionInvocation, pointerWindowID: WindowID?) {
    defer { if pointerFocusPending { scheduleTick() } }
    // Left unrecorded, so the window under the pointer focuses on the next motion
    // once the popup closes.
    if config.input.focusFollowsMouse, platform.nativeFocusIsAppPopup {
      pointerFocusIgnoredCount += 1
      return
    }
    // Leaving the Displays pane restores the staircase, which moves the displays under the
    // pointer and hands focus back: crossing a display would toggle the arrangement.
    if config.input.focusFollowsMouse, displayArrangementStatus == "suspended" {
      pointerFocusIgnoredCount += 1
      return
    }
    guard lastPointerWindowID != pointerWindowID else {
      pointerFocusObservedCount += 1
      return
    }
    let ready = pointerWindowID.map(pointerFocusIsReady) ?? false
    let restoresNativeFocus =
      config.input.focusFollowsMouse && ready
      && pointerWindowID.map { !platform.isWindowNativelyFocused($0) } == true
    let effect = focus.observePointer(
      windowID: pointerWindowID,
      timestamp: invocation.timestamp,
      latestInputTimestamp: platform.userInputTracker.latestEventTimestamp,
      ready: ready,
      restoresNativeFocus: restoresNativeFocus,
      activeMonitorID: activeMonitorID,
      viewports: viewportsByMonitor,
      input: config.input,
      state: state
    )
    switch effect {
    case .stale:
      cancelSubmittedPointerFocus()
      rearmPointerFocusTransition()
      pointerFocusIgnoredCount += 1
    case .redundant:
      pointerFocusObservedCount += 1
    case .changed(let recovery, let request):
      pointerFocusObservedCount += 1
      cancelSubmittedPointerFocus(recoveringTo: recovery)
      if let request {
        submitPointerFocus(
          request.windowID, generation: request.generation,
          timestamp: request.timestamp, retryCount: request.retryCount
        )
      } else {
        pointerFocusIgnoredCount += 1
      }
    }
  }

  /// A click on another window moves the ribbon at the press, as the keyboard does, instead
  /// of after the button's release, macOS's activation and a read of the app's windows.
  /// macOS focuses the window itself; its focus event then finds it already selected.
  /// shortcut: a press macOS never turns into focus (a first-mouse drag out of a background
  /// window) leaves the selection ahead of native focus until the next focus change; give it
  /// back after the release if that proves common.
  func focusClickedWindow(_ windowID: WindowID) {
    selectNativeTarget(windowID, trace: "click-focus",
      inputAt: platform.userInputTracker.snapshot.latestFocusIntent?.timestamp)
  }

  /// Command-Tab or the Dock brought this window's app forward. Defi's own focus work
  /// activates apps too: after it focused this app lately, or a newer command, the usual
  /// path decides.
  func focusActivatedWindow(_ windowID: WindowID, activatedAt timestamp: TimeInterval) {
    let skipped = activationSkipReason(state.windows[windowID]?.processID, activatedAt: timestamp)
      ?? (platform.isLeftMouseButtonDown ? "button-down" : nil)
    if let skipped {
      return platform.recordPerformanceTrace("activation-skipped window=\(windowID.rawValue) reason=\(skipped)")
    }
    selectNativeTarget(windowID, trace: "activation-focus", inputAt: timestamp)
  }

  private func activationSkipReason(_ processID: pid_t?, activatedAt timestamp: TimeInterval) -> String? {
    let input = platform.userInputTracker.snapshot
    if input.applicationActivation?.timestamp != timestamp { return "superseded" }
    if timestamp <= max(latestCommandInputTimestamp, input.latestCapturedCommandTimestamp) { return "command" }
    guard let processID else { return "unknown-window" }
    if platform.internalFocusIsRecent(processID: processID) { return "internal-focus" }
    return nil
  }

  /// A Dock click brings back an app whose windows are all minimized or hidden: their workspace
  /// slides in at once, not once macOS has shown them, up to 0.6 s later.
  func showReturningWorkspace(of processID: pid_t, activatedAt timestamp: TimeInterval) {
    if let skipped = activationSkipReason(processID, activatedAt: timestamp) {
      return platform.recordPerformanceTrace("return-skipped pid=\(processID) reason=\(skipped)")
    }
    guard !shouldShutdown, !restorationInFlight, !overviewState.isOpen else { return }
    let previous = state
    guard let monitorID = state.showReturningWorkspace(of: processID) else { return }
    let workspaceID = state.monitors.first { $0.id == monitorID }?.activeWorkspace
    focus.interrupt()
    platform.invalidateFocusRecovery(recoveringTo: nil)
    invalidateSubmittedCommandFocus()
    invalidateSubmittedWorkspaceFocus()
    cancelSubmittedPointerFocus()
    activeMonitorID = monitorID
    awaitedReturn = AwaitedReturn(
      processID: processID, activatedAt: timestamp, deadline: ProcessInfo.processInfo.systemUptime + 1.5)
    platform.recordPerformanceTrace("return-workspace pid=\(processID) workspace=\(workspaceID?.rawValue ?? "none")")
    // An app that shows no window leaves the ring to the selection.
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(1.6))
      guard let self, awaitedReturn?.activatedAt == timestamp else { return }
      awaitedReturn = nil
      needsDesktopSync = true
      scheduleTick()
    }
    guard previous.monitors.first(where: { $0.id == monitorID })?.activeWorkspace != workspaceID else {
      return platform.commitWindowBorderSelection(nil)
    }
    let transition = workspaceTransitionIntent(targetWorkspaceID: workspaceID, state: previous)
      .flatMap(safeWorkspaceVerticalTransition)
    if transition != nil { beginFrameAnimationActivity() }
    applyCurrentLayout(
      asynchronousPositions: true, updateVisibility: true, positionTimeoutSeconds: 0.05,
      animated: transition != nil, positionsOnly: transition != nil,
      stagesVisibleBeforeParking: transition == nil, workspaceTransition: transition,
      source: transition == nil ? "native-workspace" : "workspace-transition")
    needsDesktopSync = true
    updateMenuBar()
  }

  /// Whether the keyboard is with an app whose window macOS has yet to show: no window wears
  /// the ring meanwhile. Its window, another app or a command ends the wait.
  func awaitsReturningWindow() -> Bool {
    guard let awaited = awaitedReturn else { return false }
    let input = platform.userInputTracker.snapshot
    let waits = ProcessInfo.processInfo.systemUptime < awaited.deadline
      && awaited.activatedAt > max(latestCommandInputTimestamp, input.latestCapturedCommandTimestamp)
      && input.applicationActivation.map { $0.timestamp <= awaited.activatedAt } ?? true
      && !state.windows.values.contains { $0.processID == awaited.processID }
    if !waits { awaitedReturn = nil }
    return waits
  }

  /// Selects a window the user chose natively and moves the ribbon to it on the keyboard's
  /// path. Only a window on an active workspace: a workspace switch keeps the usual path.
  private func selectNativeTarget(_ windowID: WindowID, trace: String, inputAt: TimeInterval?) {
    guard !shouldShutdown, !restorationInFlight, !overviewState.isOpen,
      !platform.nativeFocusIsAppPopup,
      let monitorID = focusWindowFromPointer(
        windowID, activeMonitorID: activeMonitorID, state: &state, viewports: viewportsByMonitor)
    else { return }
    focus.interrupt()
    platform.invalidateFocusRecovery(recoveringTo: windowID)
    invalidateSubmittedCommandFocus(recoveringTo: windowID)
    invalidateSubmittedWorkspaceFocus(recoveringTo: windowID)
    cancelSubmittedPointerFocus(recoveringTo: windowID)
    activeMonitorID = monitorID
    platform.recordPerformanceTrace("\(trace) window=\(windowID.rawValue) inputAgeMs=\(inputAt.map { String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - $0) * 1_000) } ?? "none")")
    platform.commitWindowBorderSelection(windowID)
    if startScrollAnimationsIfNeeded() {
      dispatchScrollAnimation()
    }
    needsDesktopSync = true
    updateMenuBar()
  }

  /// The pointer's window waits for the keyboard. One Defi does not manage, such as another
  /// app's panel, may never take it: that request waits without keeping the daemon awake.
  var pointerFocusPending: Bool {
    focus.pendingPointerFocus.map { state.monitorID(containing: $0.windowID) != nil } == true
  }

  func finishPendingPointerFocusIfReady() {
    guard let pendingPointerFocus = focus.pendingPointerFocus, pointerResumeTask == nil,
      !dropStalePointerFocus(pendingPointerFocus),
      pointerFocusIsReady(for: pendingPointerFocus.windowID) else { return }
    pointerResumeTask = Task { [weak self] in
      guard let self else { return }
      defer { if !Task.isCancelled { pointerResumeTask = nil } }
      let hit = await platform.managedWindowIDUnderPointer(retaining: pendingPointerFocus.windowID)
      guard !Task.isCancelled, desktopSessionActive, !shouldShutdown, !restorationInFlight,
        self.focus.pendingPointerFocus == pendingPointerFocus,
        !dropStalePointerFocus(pendingPointerFocus) else { return }
      resumePointerFocus(windowUnderPointerID: hit)
    }
  }

  /// Newer input or motion never becomes older: asking again each tick would not end.
  private func dropStalePointerFocus(_ request: PendingPointerFocus) -> Bool {
    guard !pointerFocusIntentIsCurrent(pointerTimestamp: request.timestamp,
      latestUserInputTimestamp: platform.userInputTracker.latestEventTimestamp,
      latestPointerMotionTimestamp: platform.pointerMotionTracker.latestTimestamp)
    else { return false }
    invalidatePointerFocusIntent()
    // Not the event tap's own state: the newer motion may still wait there.
    focus.rearmPointer()
    lastRawPointerWindowID = nil
    return true
  }

  private func resumePointerFocus(windowUnderPointerID: WindowID?) {
    guard let pendingPointerFocus = focus.pendingPointerFocus else { return }
    let ready = pointerFocusIsReady(for: pendingPointerFocus.windowID)
    switch focus.resumePointer(
      latestInputTimestamp: platform.userInputTracker.latestEventTimestamp,
      ready: ready,
      windowUnderPointerID: windowUnderPointerID
    ) {
    case .waiting:
      return
    case .stale:
      cancelSubmittedPointerFocus()
      rearmPointerFocusTransition()
    case .ready(let request):
      submitPointerFocus(
        request.windowID, generation: request.generation,
        timestamp: request.timestamp, retryCount: request.retryCount
      )
    }
  }

  private func submitPointerFocus(
    _ windowID: WindowID,
    generation: UInt64,
    timestamp: TimeInterval,
    retryCount: Int = 0
  ) {
    let restoresNativeFocus = !platform.isWindowNativelyFocused(windowID)
    let acceptedMonitorID = pointerFocusMonitor(
      windowID,
      activeMonitorID: activeMonitorID,
      state: state,
      viewports: viewportsByMonitor,
      maximumScrollAmount: config.input.focusFollowsMouseMaxScrollAmount,
      acceptsAlreadySelectedWindow: restoresNativeFocus
    )
    guard
      let focusGuardTimestamp = pointerFocusGuardTimestamp(
        pointerTimestamp: timestamp,
        targetAccepted: acceptedMonitorID != nil
      )
    else {
      pointerFocusIgnoredCount += 1
      return
    }
    platform.userInputTracker.record(timestamp: focusGuardTimestamp)

    let request = PendingPointerFocus(
      windowID: windowID, generation: generation, timestamp: timestamp, retryCount: retryCount
    )
    let submission = focus.submitPointer(request)
    invalidateSubmittedCommandFocus()
    invalidateSubmittedWorkspaceFocus()
    pendingWindowRemovalFocusGuard = nil
    let requestID = platform.focus(
      windowID,
      unlessUserInputAfter: timestamp,
      focusRecoveryFallbackWindowID: activeMonitorID.flatMap {
        state.selectedWindowID(on: $0)
      },
      completion: { [weak self] result in
        guard let self else { return }
        Task { [weak self] in
          guard let self else { return }
          let windowUnderPointerID: WindowID?
          if result == .failed || result == .failedAfterMutation {
            windowUnderPointerID = await self.platform.managedWindowIDUnderPointer(retaining: windowID)
          } else {
            windowUnderPointerID = nil
          }
          let effect = self.focus.completePointer(
            request,
            submission: submission,
            result: result,
            latestInputTimestamp: self.platform.userInputTracker.latestEventTimestamp,
            windowUnderPointerID: windowUnderPointerID,
            commandGeneration: self.commandGeneration,
            activeMonitorID: self.activeMonitorID,
            viewports: self.viewportsByMonitor,
            maximumScrollAmount: self.config.input.focusFollowsMouseMaxScrollAmount,
            acceptsAlreadySelectedWindow: restoresNativeFocus,
            state: &self.state
          )
          guard effect != .stale else {
            self.pointerFocusIgnoredCount += 1
            return
          }
          self.submittedPointerFocusRequestID = nil
          self.submittedPointerFocusTimestamp = nil
          switch effect {
          case .stale:
            break
          case .ignored(let rearm):
            self.pointerFocusIgnoredCount += 1
            if rearm { self.rearmPointerFocusTransition() }
          case .recover(let previousSelection):
            self.recoverPointerFocus(to: previousSelection, unlessUserInputAfter: timestamp)
          case .selectionChanged(let monitorID):
            self.activeMonitorID = monitorID
            self.pointerFocusAppliedCount += 1
            self.platform.commitWindowBorderSelection(windowID)
            if self.startScrollAnimationsIfNeeded() {
              self.dispatchScrollAnimation()
            }
            self.needsDesktopSync = true
            self.updateMenuBar()
          case .resumeDisplaced:
            self.pointerFocusIgnoredCount += 1
            self.needsDesktopSync = true
            self.finishPendingAnimatedFocusIfReady()
            self.finishPendingWorkspaceFocusIfReady()
          case .refresh:
            self.pointerFocusIgnoredCount += 1
            self.needsDesktopSync = true
          }
        }
      }
    )
    submittedPointerFocusRequestID = requestID
    submittedPointerFocusTimestamp = requestID == nil ? nil : timestamp
  }

}
