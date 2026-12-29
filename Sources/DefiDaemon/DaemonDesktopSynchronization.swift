import AppKit
import DefiConfig
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation

typealias DesktopSnapshotRequest = (
  forceFullWindowRefresh: Bool,
  forceWindowListRefresh: Bool,
  forceApplicationInventoryRefresh: Bool,
  targetedWindowRetryRefresh: Bool,
  consumePeriodicWindowRefresh: Bool
)

func coalescedDesktopSnapshotRequest(
  _ request: DesktopSnapshotRequest,
  pending: DesktopSnapshotRequest?
) -> DesktopSnapshotRequest {
  (
    request.forceFullWindowRefresh || pending?.forceFullWindowRefresh == true,
    request.forceWindowListRefresh || pending?.forceWindowListRefresh == true,
    request.forceApplicationInventoryRefresh || pending?.forceApplicationInventoryRefresh == true,
    request.targetedWindowRetryRefresh || pending?.targetedWindowRetryRefresh == true,
    request.consumePeriodicWindowRefresh || pending?.consumePeriodicWindowRefresh == true
  )
}

/// Windows whose frame writes wait for pending native focus to resolve.
/// A window admitted in this snapshot has no earlier target to roll back to,
/// and its own creation usually emits the pending focus event.
func nativeFocusPendingSkippedWindowIDs(
  nativeFocusWasPending: Bool,
  reflowsLifecycle: Bool = false,
  focusMonitorID: MonitorID?,
  windowMonitorIDs: [WindowID: MonitorID?],
  previouslyManagedWindowIDs: Set<WindowID>,
  parkedWindowIDs: Set<WindowID> = []
) -> Set<WindowID> {
  // An opened or closed window's own focus event is pending: holding its neighbours back
  // moved them a snapshot later, over the new window or after a hole stayed open.
  // A window parked on an inactive workspace moves out of sight, so a re-park at the size
  // its app settled at lands at once.
  guard nativeFocusWasPending, !reflowsLifecycle else { return [] }
  return Set(windowMonitorIDs.compactMap { windowID, monitorID in
    previouslyManagedWindowIDs.contains(windowID) && !parkedWindowIDs.contains(windowID)
      && (focusMonitorID == nil || monitorID != focusMonitorID) ? windowID : nil
  })
}

/// How long after discovery a rule's `open_focused = false` still refuses its app's focus.
let unfocusedOpeningGrace: TimeInterval = 1

/// How long an app may take to come to the front after Defi gave one of its opened windows the keyboard.
let openingFocusGrace: TimeInterval = 1

func nativeFocusAnimationMonitorID(
  focusedMonitorID: MonitorID?, floating: Bool, activatedWorkspace: Bool,
  overviewOpen: Bool, mouseGestureActive: Bool, displayGeometryChanged: Bool
) -> MonitorID? {
  // A workspace switch is vertical; sliding parked windows in from the side reads as horizontal.
  guard !floating, !activatedWorkspace, !overviewOpen, !mouseGestureActive,
    !displayGeometryChanged
  else { return nil }
  return focusedMonitorID
}

func validatedNativeActivationTimestamp(
  snapshot: DesktopSnapshot, resolvedActivation: UserInputTracker.ApplicationActivation?,
  input: UserInputTracker.Snapshot
) -> TimeInterval? {
  guard let resolvedActivation, input.applicationActivation == resolvedActivation,
    snapshot.nativeFocusIsApplicationActivation,
    resolvedActivation.processID == snapshot.frontmostProcessID,
    resolvedActivation.timestamp == snapshot.applicationActivationTimestamp
  else { return nil }
  return resolvedActivation.timestamp
}

/// The user asked for this app: Command-Tab, the Dock, or a click on its window. A later Command-Q or
/// click ends the request, and one from before the quitting app took over had led to that app.
func userAskedForApplication(
  _ processID: pid_t?, leaving quittingProcessID: pid_t?, snapshot: DesktopSnapshot,
  input: UserInputTracker.Snapshot, state: RuntimeState
) -> Bool {
  let takeover = quittingProcessID.flatMap { input.activeSince[$0] } ?? 0
  guard let intent = input.latestFocusIntent, intent.timestamp > max(input.latestCloseIntent, takeover)
  else { return false }
  guard case .mouse(let windowID) = intent.source else { return true }
  return snapshot.mousePressedDock
    || processID != nil && windowID.flatMap { state.windows[$0]?.processID } == processID
}

func shouldCloseOverviewAfterNativeFocusChange(
  nativeFocusChanged: Bool, overviewOpenedAt: TimeInterval?,
  mouseFocusIntentTimestamp: TimeInterval?, keyboardFocusIntentTimestamp: TimeInterval?
) -> Bool {
  guard nativeFocusChanged else { return false }
  guard let overviewOpenedAt else { return true }
  return max(mouseFocusIntentTimestamp ?? 0, keyboardFocusIntentTimestamp ?? 0) > overviewOpenedAt
}

@NavigationActor
extension Daemon {
  func synchronizeDesktop(
    forceFullWindowRefresh: Bool = false, forceWindowListRefresh: Bool = false,
    forceApplicationInventoryRefresh: Bool = false, targetedWindowRetryRefresh: Bool = false,
    consumePeriodicWindowRefresh: Bool = false
  ) {
    guard windowManagementStarted, desktopSessionActive,
      !shouldShutdown, !restorationInFlight else { return }
    let request = coalescedDesktopSnapshotRequest(
      (forceFullWindowRefresh, forceWindowListRefresh, forceApplicationInventoryRefresh,
        targetedWindowRetryRefresh, consumePeriodicWindowRefresh),
      pending: supersededDesktopSnapshotRequest
    )
    // Both an in-flight snapshot and display reconciliation can defer this request.
    supersededDesktopSnapshotRequest = request
    let sessionGeneration = desktopSessionGeneration
    let requestedConfigGeneration = configGeneration
    let nativeFocusWasPending = platform.hasPendingNativeFocusEvent
    if desktopSnapshotInFlight { return }
    // Cheap flag first: isEnabled queries the event tap and can block this actor for tens of ms.
    if displayReconciliationPending, hotKeys?.isEnabled == true {
      reconcileDisplays()
      return
    }
    supersededDesktopSnapshotRequest = nil
    desktopSnapshotInFlight = true
    platform.beginSnapshot(
      config: config, forceFullWindowRefresh: request.forceFullWindowRefresh,
      forceWindowListRefresh: request.forceWindowListRefresh,
      forceApplicationInventoryRefresh: request.forceApplicationInventoryRefresh
    ) { [weak self] snapshot in
      guard let self else { return }
      guard !shouldShutdown, !restorationInFlight, desktopSessionActive,
        desktopSessionGeneration == sessionGeneration,
        configGeneration == requestedConfigGeneration
      else {
        desktopSnapshotInFlight = false
        supersededDesktopSnapshotRequest = nil
        if desktopSessionActive {
          synchronizeDesktop(
            forceFullWindowRefresh: true, forceWindowListRefresh: true, forceApplicationInventoryRefresh: true
          )
        }
        return
      }
      applyDesktopSnapshot(
        snapshot, nativeFocusWasPending: nativeFocusWasPending,
        forceFullWindowRefresh: request.forceFullWindowRefresh,
        forceWindowListRefresh: request.forceWindowListRefresh,
        forceApplicationInventoryRefresh: request.forceApplicationInventoryRefresh,
        targetedWindowRetryRefresh: request.targetedWindowRetryRefresh,
        consumePeriodicWindowRefresh: request.consumePeriodicWindowRefresh
      )
    }
  }

  /// The background app whose window opens alone into the active workspace, and so takes the keyboard, as Niri
  /// focuses it: the windows it opens along with it follow, as they would in the app in front.
  private func processOpeningIntoEmptyWorkspace(
    _ snapshot: DesktopSnapshot, on monitorID: MonitorID?, known: Set<WindowID>, after latestWindowID: UInt64
  ) -> pid_t? {
    snapshot.windows.filter { window in
      guard !known.contains(window.id), window.id.rawValue > latestWindowID, !window.floating,
        window.processID != snapshot.frontmostProcessID, window.monitorID == monitorID
      else { return false }
      let decision = config.decision(for: window, displays: latestMonitors.compactMap(\.name))
      return decision.workspace == nil && decision.monitor == nil && !decision.floating && decision.openFocused != false
    }.min { $0.id.rawValue < $1.id.rawValue }?.processID
  }

  func applyDesktopSnapshot(
    _ snapshot: DesktopSnapshot, nativeFocusWasPending: Bool,
    forceFullWindowRefresh: Bool, forceWindowListRefresh: Bool,
    forceApplicationInventoryRefresh: Bool, targetedWindowRetryRefresh: Bool,
    consumePeriodicWindowRefresh: Bool
  ) {
    defer {
      desktopSnapshotInFlight = false
      // Recompute the idle deadline without recursively requesting another snapshot.
      if timerFrequencyHz == 0 {
        // The window under the pointer may be one this snapshot has just made Defi's.
        if pointerFocusPending { scheduleTick() }
        else if hasPendingFollowUp { setTimerFrequency(60) }
        else { scheduleIdleTick() }
      }
      if let pending = supersededDesktopSnapshotRequest {
        supersededDesktopSnapshotRequest = nil
        synchronizeDesktop(
          forceFullWindowRefresh: pending.forceFullWindowRefresh,
          forceWindowListRefresh: pending.forceWindowListRefresh,
          forceApplicationInventoryRefresh: pending.forceApplicationInventoryRefresh,
          targetedWindowRetryRefresh: pending.targetedWindowRetryRefresh,
          consumePeriodicWindowRefresh: pending.consumePeriodicWindowRefresh
        )
      } else if platform.hasDeferredFreshWindowReads || platform.hasChunkedFullRefreshPending {
        // Continue when the preceding chunk completes, never by spinning ticks
        // that can only supersede a snapshot still waiting on Accessibility.
        needsDesktopSync = true
        // Background reads wait for the motion to end: retrying at once would spin until then.
        if platform.windowProxiesMoving { setTimerFrequency(60) } else { scheduleTick() }
      }
      publishIdleTransition()
    }
    let snapshotCompletedAt = ProcessInfo.processInfo.systemUptime
    if shouldCloseOverviewAfterNativeFocusChange(
      nativeFocusChanged: snapshot.nativeFocusChanged, overviewOpenedAt: overviewOpenedAt,
      mouseFocusIntentTimestamp: snapshot.mouseFocusIntentTimestamp,
      keyboardFocusIntentTimestamp: snapshot.keyboardFocusIntentTimestamp
    ) {
      closeOverview()
    }
    nextPeriodicWindowRefreshAt = boundedSnapshotRefreshDeadline(
      current: nextPeriodicWindowRefreshAt, now: snapshotCompletedAt,
      interval: reliableObservationRefreshInterval(reliableObservation: platform.hasReliableDesktopObservation),
      reset: forceFullWindowRefresh || consumePeriodicWindowRefresh
    )
    nextWindowListRefreshAt = windowDiscoveryGlobalDeadline(
      current: nextWindowListRefreshAt, now: snapshotCompletedAt,
      interval: platform.recommendedGlobalWindowListRefreshInterval,
      globalRefresh: forceWindowListRefresh || forceApplicationInventoryRefresh,
      targetedRefresh: targetedWindowRetryRefresh
    )
    let nextInventoryAt = snapshotCompletedAt + platform.recommendedApplicationInventoryRefreshInterval
    nextApplicationInventoryRefreshAt = forceApplicationInventoryRefresh
      ? nextInventoryAt : min(nextApplicationInventoryRefreshAt, nextInventoryAt)
    let previousObservedWindowFrames = state.windows.mapValues(\.frame)
    let tracesWindowCreation = platform.hasNewlyDiscoveredWindows
    if tracesWindowCreation { platform.recordPerformanceTrace("sync-snapshot-return") }
    let previousViewports = viewportsByMonitor
    let previousActiveMonitorID = activeMonitorID
    let previousActiveWorkspaceID = previousActiveMonitorID.flatMap { monitorID in
      state.monitors.first(where: { $0.id == monitorID })?.activeWorkspace
    }
    let previousSelectedWindowID = previousActiveMonitorID.flatMap {
      state.selectedWindowID(on: $0)
    }.map { snapshot.windowIDReplacements[$0] ?? $0 }
    let previousSelectedProcessID = previousSelectedWindowID.flatMap { state.windows[$0]?.processID }
    let closesWindowOfSelectedApp = snapshot.removedWindowIDs.contains {
      state.windows[$0]?.processID == previousSelectedProcessID
    }
    // A settling release already ended: later snapshots advance its settlement.
    let mouseGestureEnded = !snapshot.leftMouseButtonDown && mouseGestureSettlement == nil
      && (snapshot.mouseResizeGestureObserved || mouseGestureChangedWindowFrame)
    let mouseInteractionEnded = mouseGestureEnded || snapshot.mouseFocusReleaseObserved
    let previousFloatingMonitorIDs: [WindowID: MonitorID] = Dictionary(
      uniqueKeysWithValues: state.windows.keys.compactMap { windowID in
        guard state.windows[windowID]?.floating == true else { return nil }
        return state.monitorID(containing: windowID).map { (windowID, $0) }
      }
    )
    let displayGeometryChanged = monitorGeometryChanged(from: latestMonitors, to: snapshot.monitors)
    var preservedCommandFocus: PendingAnimatedFocus?
    var preservedWorkspaceFocus: PendingWorkspaceFocus?
    var preservedDisplacedFocus: DisplacedPointerFocusRecovery?
    if displayGeometryChanged {
      let previous = displaySizeDescription(latestMonitors)
      let next = displaySizeDescription(snapshot.monitors)
      displayLogger.info(
        "geometry changed previous=\(previous, privacy: .public) next=\(next, privacy: .public)"
      )
      preservedCommandFocus = focus.pendingAnimatedFocus ?? focus.submittedCommandFocus
      preservedWorkspaceFocus = focus.pendingWorkspaceFocus
      preservedDisplacedFocus = focus.displacedPointerFocusRecovery
      let preservedLogicalFocusWindowID = activeMonitorID.flatMap {
        state.selectedWindowID(on: $0)
      }
      focus.queueCommand(nil)
      invalidateSubmittedCommandFocus()
      invalidateSubmittedWorkspaceFocus()
      focus.queueWorkspace(nil)
      focus.cancelSubmittedWorkspace()
      focus.discardDisplacedFocus()
      platform.invalidateFrameStateForDisplayChange()
      platform.invalidateFocusStateForDisplayChange()
      // A display change the arrangement did not apply (one display left, no staircase needed).
      // The first snapshot after launch has nothing to compare and nothing open to close.
      if !previousViewports.isEmpty {
        closeOverview()
        handleCheatsheetInput(.dismiss)
        closeRecentWindows()
      }
      invalidatePointerFocusIntent(recoveringTo: preservedLogicalFocusWindowID)
      rearmPointerFocusTransition()
      pendingWindowRemovalFocusGuard = nil
      consumeDeferredMouseFocusIntent()
      finishMouseGestureTracking()
    }
    latestMonitors = snapshot.monitors
    let previousMismatchObservationState =
      displayGeometryChanged
      ? WidthMismatchObservationState()
      : targetMismatchObservationState
    let previousTargetMismatches = Array(
      previousMismatchObservationState.mismatchesByWindowID.values
    )
    targetMismatches = displayGeometryChanged ? [] : snapshot.targetMismatches
    targetMismatchObservationState = updateWidthMismatchObservationState(
      previous: previousMismatchObservationState,
      current: targetMismatches,
      freshObservationIDs: snapshot.freshFrameObservationIDs,
      removedWindowIDs: snapshot.removedWindowIDs.union(
        snapshot.windowIDReplacements.keys
      ),
      now: snapshotCompletedAt
    )
    state.retainMonitors(
      snapshot.monitors.map(\.id),
      previousViewports: previousViewports,
      nextViewports: viewportsByMonitor,
      stableIDs: Dictionary(uniqueKeysWithValues: snapshot.monitors.compactMap { monitor in
        monitor.stableID.map { (monitor.id, $0) }
      }),
      names: Dictionary(uniqueKeysWithValues: snapshot.monitors.compactMap { monitor in
        monitor.name.map { (monitor.id, $0) }
      }),
      keyboardWindowID: previousSelectedWindowID
    )
    if displayGeometryChanged {
      focus.requeuePreservedFocusAfterMonitorRetention(
        command: preservedCommandFocus,
        workspace: preservedWorkspaceFocus,
        displaced: preservedDisplacedFocus,
        state: state
      )
    }
    var nativelyFocusedMonitorID: MonitorID?
    var nativelyActivatedWorkspace = false
    var nativeWorkspaceIntent: WorkspaceTransitionIntent?
    var nativeCursorWarpWindowID: WindowID?
    var nativeCursorWarpInputTimestamp: TimeInterval?
    var nativeFocusFrameMonitorID: MonitorID?
    let previouslyManagedWindowIDs = Set(
      state.windows.keys.map {
        snapshot.windowIDReplacements[$0] ?? $0
      })
    let enteringNativeFullscreenWindowIDs = snapshot.nativeFullscreenWindowIDs
      .subtracting(state.nativeFullscreenWindowIDs)
    let exitsNativeFullscreen = !state.nativeFullscreenWindowIDs
      .isSubset(of: snapshot.nativeFullscreenWindowIDs)
    if !enteringNativeFullscreenWindowIDs.isEmpty { nativeFullscreenEntrySlideDeadline = snapshotCompletedAt + 1 }
    platform.updateNativeFullscreenWindowIDs(
      snapshot.nativeFullscreenWindowIDs,
      activeWindowIDs: snapshot.activeNativeFullscreenWindowIDs
    )
    rebindFocusRequests(using: snapshot.windowIDReplacements)
    if focus.pendingAnimatedFocus.map({ enteringNativeFullscreenWindowIDs.contains($0.windowID) }) == true {
      focus.queueCommand(nil)
    }
    if focus.submittedCommandFocus.map({ enteringNativeFullscreenWindowIDs.contains($0.windowID) }) == true {
      invalidateSubmittedCommandFocus()
    }
    let lateTitleRuleCandidateIDs = Set(state.lateTitleRuleCandidates.keys)
    let latestWindowIDBeforeSnapshot = state.latestWindowID?.rawValue ?? 0
    // A window cannot show over another app's native fullscreen Space.
    let openingMonitorID = activeMonitorID.flatMap { monitorID in
      snapshot.activeNativeFullscreenWindowIDs.contains { state.monitorID(containing: $0) == monitorID }
        ? nil : monitorID
    }
    let restoredWindows = state.hiddenWindows.filter { hidden in
      snapshot.windows.contains { $0.id == hidden.window.id && state.isReturningHiddenWindow($0) }
    }
    let restoredWindowIDs = Set(restoredWindows.map(\.window.id))
    if let opening = openingFocus, opening.windowID != previousSelectedWindowID
      || snapshot.latestUserInputTimestamp > opening.inputTimestamp
      || snapshotCompletedAt - opening.at > openingFocusGrace
    {
      openingFocus = nil
    }
    let openingProcessID = openingFocus?.processID ?? (hasSynchronizedDesktop && previousSelectedWindowID == nil
      ? processOpeningIntoEmptyWorkspace(
        snapshot, on: previousActiveMonitorID, known: previouslyManagedWindowIDs.union(restoredWindowIDs),
        after: latestWindowIDBeforeSnapshot) : nil)
    let relocatedTransientIDs = reconcileWindows(
      snapshot.windows,
      config: config,
      windowIDReplacements: snapshot.windowIDReplacements,
      externallyChangedWindowIDs: Set(snapshot.externallyChangedFrames.keys),
      nativeFullscreenWindowIDs: snapshot.nativeFullscreenWindowIDs,
      explicitlyRemovedWindowIDs: snapshot.explicitlyDestroyedWindowIDs.union(windowsClosedWhileStopped),
      pendingWindowIDs: snapshot.pendingWindowIDs,
      hiddenWindowIDs: snapshot.hiddenWindowIDs,
      cachedWindowIDs: snapshot.cachedWindowIDs,
      viewports: viewportsByMonitor,
      nativeFocusedWindowID: snapshot.focusedWindowID,
      frontmostProcessID: snapshot.frontmostProcessID,
      openingFocus: openingProcessID.flatMap { processID in previousActiveMonitorID.map { (processID, $0) } },
      displays: latestMonitors.map { ($0.id, $0.name) },
      appliesOpenFocus: hasSynchronizedDesktop,
      activeMonitorID: openingMonitorID,
      now: snapshotCompletedAt,
      state: &state
    )
    if forceWindowListRefresh || forceApplicationInventoryRefresh {
      watchdogRest.recordRefresh(
        at: snapshotCompletedAt,
        foundChange: displayGeometryChanged || state.windows.mapValues(\.frame) != previousObservedWindowFrames,
        eventCount: observedPlatformEventCount, latestInputAt: platform.latestHumanInputAt
      )
    }
    scheduleLateTitleReads(for: Set(state.lateTitleRuleCandidates.keys).subtracting(lateTitleRuleCandidateIDs))
    // A window hidden while parked is observed off screen: keep the frame it returns to.
    for index in state.hiddenWindows.indices {
      guard let frame = floatingWindowFrames[state.hiddenWindows[index].window.id] else { continue }
      state.hiddenWindows[index].window.frame = frame
    }
    var forcedOpeningFocusWindowID: WindowID?
    // New floating windows placed on another display than the one they opened on, by that display.
    var ruleRelocatedFloatingMonitorIDs: [WindowID: MonitorID] = [:]
    unfocusedOpenings = unfocusedOpenings.filter {
      state.windows[$0.key] != nil && snapshotCompletedAt - $0.value <= unfocusedOpeningGrace
    }
    // A late title rule places a window as an opening would, but its focus was settled when it opened.
    let lateTitleRuledWindowIDs = lateTitleRuleCandidateIDs.intersection(relocatedTransientIDs)
    for windowID in snapshot.windows.map(\.id)
    where (!previouslyManagedWindowIDs.contains(windowID) && !restoredWindowIDs.contains(windowID))
      || lateTitleRuledWindowIDs.contains(windowID) {
      guard let window = state.windows[windowID] else { continue }
      let decision = config.decision(for: window, displays: latestMonitors.compactMap(\.name))
      // Windows already open when Defi starts, or returning from minimize or hide, stay where
      // they are unless a rule moves them.
      if decision.monitor != nil
        || (hasSynchronizedDesktop && windowID.rawValue > latestWindowIDBeforeSnapshot),
        window.floating,
        let observedMonitorID = window.monitorID,
        state.monitorID(containing: windowID) != observedMonitorID
      {
        ruleRelocatedFloatingMonitorIDs[windowID] = observedMonitorID
      }
      // Alone in the active workspace a background app's new window is selected, while the keyboard
      // still sits in a window parked elsewhere: it takes the keyboard, as Niri focuses it.
      let opensIntoEmptyActiveWorkspace = previousSelectedWindowID == nil
        && windowID.rawValue > latestWindowIDBeforeSnapshot
        && window.processID != snapshot.frontmostProcessID
        && state.monitorID(containing: windowID) == previousActiveMonitorID
      let followsOpeningFocus = openingProcessID != nil && window.processID == openingProcessID
        && !window.floating && state.monitorID(containing: windowID) == previousActiveMonitorID
      guard hasSynchronizedDesktop, !lateTitleRuledWindowIDs.contains(windowID),
        let openFocused = decision.openFocused ?? (opensIntoEmptyActiveWorkspace || followsOpeningFocus ? true : nil)
      else { continue }
      if !openFocused {
        unfocusedOpenings[windowID] = snapshotCompletedAt
      } else if snapshot.focusedWindowID != windowID || openingFocus != nil,
        let monitorID = state.monitorID(containing: windowID),
        state.selectedWindowID(on: monitorID) == windowID
      {
        forcedOpeningFocusWindowID = windowID
        activeMonitorID = monitorID
      }
    }
    if let windowID = keyboardPlaceholderAfterRestart(handedOffKeyedNativeFullscreenWindowID,
      state: state, activeNativeFullscreenWindowIDs: snapshot.activeNativeFullscreenWindowIDs)
    {
      platform.focus(windowID)
    }
    handedOffKeyedNativeFullscreenWindowID = nil
    windowsClosedWhileStopped = []
    hasSynchronizedDesktop = true
    let relocatedFloatingWindowIDs =
      displayGeometryChanged
      ? []
      : floatingWindowIDsMovedBetweenMonitors(
        previousWindowMonitorIDs: previousFloatingMonitorIDs,
        nextWindowMonitorIDs: Dictionary(
          uniqueKeysWithValues: previousFloatingMonitorIDs.keys.compactMap { windowID in
            state.monitorID(containing: windowID).map { (windowID, $0) }
          }
        ),
        windows: state.windows
      ).intersection(relocatedTransientIDs)
      // A rule that sent the window to another display rebases it once, below.
      .subtracting(ruleRelocatedFloatingMonitorIDs.keys)
    if let previousSelectedWindowID,
      let reboundMonitorID = state.reboundFocusMonitorID(for: previousSelectedWindowID),
      reboundMonitorID != previousActiveMonitorID
    {
      activeMonitorID = reboundMonitorID
      nativelyFocusedMonitorID = reboundMonitorID
    }
    deferredMouseFocusIntent = updatedDeferredMouseFocusIntent(
      current: deferredMouseFocusIntent,
      consumedMouseFocusIntentTimestamp: consumedMouseFocusIntentTimestamp,
      mouseFocusIntentWindowID: snapshot.mouseFocusIntentWindowID.flatMap {
        state.windows[$0] == nil ? nil : $0
      },
      mouseFocusIntentTimestamp: snapshot.mouseFocusIntentTimestamp,
      focusedWindowID: snapshot.focusedWindowID,
      nativeFocusChanged: snapshot.nativeFocusChanged,
      mouseInteractionEnded: mouseInteractionEnded,
      nativeFocusTargetIsNew: snapshot.focusedWindowID.map {
        !previouslyManagedWindowIDs.contains($0)
      } ?? false,
      nativeFocusEventAfterMouseRelease:
        snapshot.nativeFocusObservedAfterMouseRelease
    )
    // Without previous geometry (the first snapshot), frames restored at a restart stay as saved.
    if displayGeometryChanged, !previousViewports.isEmpty {
      rebaseFloatingWindowFrames(
        previousViewports: previousViewports, nextViewports: viewportsByMonitor,
        previousMonitorIDs: previousFloatingMonitorIDs
      )
    }
    if mouseGestureSettlement?.generation != mouseGestureGeneration { mouseGestureSettlement = nil }
    let postReleaseMouseGestureActive = mouseGestureSettlement != nil
    if displayGeometryChanged { cancelTitleBarZoom() }
    let titleBarZoomStep = advanceTitleBarZoom(now: snapshotCompletedAt)
    if let windowID = titleBarZoomStep.resizing {
      // The width macOS zooms to must not age into an app constraint.
      targetMismatchObservationState.forget(windowID)
      lastTiledSizeMismatches[windowID] = nil
      targetMismatches.removeAll { $0.windowID == windowID }
    }
    // A click that jitters reports a gesture too; its zoom is no dragged width to learn.
    var mouseResizeGestureActive = !mouseGesturePreempted && titleBarZoom == nil && titleBarZoomStep.resizing == nil
      && (snapshot.leftMouseButtonDown || mouseGestureEnded
        || snapshot.mouseResizeGestureObserved || postReleaseMouseGestureActive)
    if snapshot.leftMouseButtonDown,
      let heldWindowID = snapshot.mouseFocusIntentWindowID ?? snapshot.focusedWindowID,
      let previousFrame = previousObservedWindowFrames[heldWindowID],
      snapshot.windows.contains(where: { $0.id == heldWindowID && $0.frame != previousFrame })
    {
      platform.noteLeftPressChangedFrame()
    }
    let reassignedFloatingMonitorIDs = updateFloatingWindowFrames(
      from: snapshot.windows, externallyChangedFrames: snapshot.externallyChangedFrames,
      displayGeometryChanged: displayGeometryChanged, mouseResizeGestureActive: mouseResizeGestureActive
    )
    for hidden in restoredWindows where hidden.window.floating {
      let viewport = state.monitorID(containing: hidden.window.id).flatMap { viewportsByMonitor[$0] }
      floatingWindowFrames[hidden.window.id] =
        if let previous = hidden.viewport, let viewport, previous != viewport {
          rebasedFloatingFrame(hidden.window.frame, from: previous, to: viewport)
        } else { hidden.window.frame }
    }
    if !relocatedFloatingWindowIDs.isEmpty {
      rebaseFloatingWindowFrames(
        previousViewports: previousViewports, nextViewports: viewportsByMonitor,
        previousMonitorIDs: previousFloatingMonitorIDs, windowIDs: relocatedFloatingWindowIDs
      )
    }
    if !ruleRelocatedFloatingMonitorIDs.isEmpty {
      displayMovedFloatingWindowIDs.formUnion(ruleRelocatedFloatingMonitorIDs.keys)
      rebaseFloatingWindowFrames(
        previousViewports: viewportsByMonitor, nextViewports: viewportsByMonitor,
        previousMonitorIDs: ruleRelocatedFloatingMonitorIDs, windowIDs: Set(ruleRelocatedFloatingMonitorIDs.keys)
      )
    }
    let reassignedMonitorID = snapshot.focusedWindowID.flatMap { reassignedFloatingMonitorIDs[$0] }
      ?? previousSelectedWindowID.flatMap { reassignedFloatingMonitorIDs[$0] }
    if let reassignedMonitorID {
      activeMonitorID = reassignedMonitorID
      nativelyFocusedMonitorID = reassignedMonitorID
    }
    let removalInput = platform.userInputTracker.snapshot
    let selectedAppQuit = previousSelectedProcessID.map(processIsExiting) == true
    let switchesApplication = userAskedForApplication(
      snapshot.frontmostProcessID,
      leaving: selectedAppQuit ? previousSelectedProcessID : removalInput.replacedProcessID,
      snapshot: snapshot, input: removalInput, state: state)
    var keepsQuitFocus = selectedAppQuit && !switchesApplication
    let newRemovalFocusGuard = displayGeometryChanged ? nil : windowRemovalFocusGuard(
      previousMonitorID: previousActiveMonitorID, previousWorkspaceID: previousActiveWorkspaceID,
      previousSelectedWindowID: previousSelectedWindowID, removedWindowIDs: snapshot.removedWindowIDs,
      // After a quit, typing or the click on a menu's Quit is no request to leave.
      userInputAfterWindowTopology: selectedAppQuit ? switchesApplication : snapshot.userInputAfterWindowTopology,
      latestUserInputTimestamp: snapshot.latestUserInputTimestamp,
      now: snapshotCompletedAt
    )
    if let newRemovalFocusGuard { pendingWindowRemovalFocusGuard = newRemovalFocusGuard }
    var preservesSelectionOverNativeFocus = false
    var guardedRemovalFocus: GuardedWindowRemovalFocusAction?
    var contestedRemovalFocus: GuardedWindowRemovalFocusAction?
    func revealAfterRemoval(_ action: GuardedWindowRemovalFocusAction) {
      guardedRemovalFocus = action
      nativelyFocusedMonitorID = action.monitorID
      // Defi picks the reveal, so the closed window's pending focus event must not hold it back.
      nativeFocusFrameMonitorID = action.monitorID
      platform.recordPerformanceTrace(
        "close-focus-reveal window=\(action.windowID.rawValue) monitor=\(action.monitorID.rawValue)"
      )
    }
    if let focusGuard = pendingWindowRemovalFocusGuard {
      let decision = windowRemovalFocusDecision(
        guard: focusGuard, nativeFocusedWindowID: snapshot.focusedWindowID,
        nativeFocusChanged: snapshot.nativeFocusChanged,
        latestUserInputTimestamp: snapshot.latestUserInputTimestamp,
        latestSwitchInputTimestamp: snapshot.latestSwitchInputTimestamp, state: state
      )
      let action = guardedWindowRemovalFocusAction(
        decision: decision, focusGuard: focusGuard, newlyCreated: newRemovalFocusGuard != nil,
        latestUserInputTimestamp: snapshot.latestUserInputTimestamp
      )
      if case .contested = decision {
        // A click on that window still waits for its release, and the activation that follows a quit for its event.
        let clicked = deferredMouseFocusIntent.map {
          $0.windowID == snapshot.focusedWindowID && $0.timestamp > latestCommandInputTimestamp
        } == true
        contestedRemovalFocus = clicked || selectedAppQuit ? nil : action
      } else if let action {
        revealAfterRemoval(action)
      }
      switch decision {
      case .accept: pendingWindowRemovalFocusGuard = nil
      case .contested: if contestedRemovalFocus == nil { pendingWindowRemovalFocusGuard = nil }
      case .wait: break
      case .preserve(let localFallback):
        preservesSelectionOverNativeFocus = true
        pendingWindowRemovalFocusGuard = nil
        preservedWindowRemovalFocusCount += 1
        platform.recordPerformanceTrace(
          "close-focus-preserved target=\(snapshot.focusedWindowID?.rawValue.description ?? "none") fallback=\(localFallback?.rawValue.description ?? "none")"
        )
      }
    }
    var acceptedNativeFocusMonitorID: MonitorID?
    var refusedQuitFocusWindowID: WindowID?
    if snapshot.nativeFocusChanged, !switchesApplication,
      let focusedWindowID = snapshot.focusedWindowID,
      let location = state.location(containing: focusedWindowID),
      location.monitorID != previousActiveMonitorID || location.workspaceID != previousActiveWorkspaceID,
      // A press since the next app took over is meant for that app.
      snapshot.nativeFocusIsApplicationActivation || removalInput.latestPress <= removalInput.replacedAt,
      removalInput.replacedProcessID.map(processIsExiting) == true
    {
      preservesSelectionOverNativeFocus = true
      keepsQuitFocus = true
      platform.recordPerformanceTrace("quit-focus-refused target=\(focusedWindowID.rawValue)")
      if guardedRemovalFocus == nil, let selected = activeMonitorID.flatMap({ state.selectedWindowID(on: $0) }),
        state.windows[selected]?.processID.map(processIsExiting) != true
      {
        refusedQuitFocusWindowID = selected
      }
    }
    if preservesSelectionOverNativeFocus {
      // Refused for good: the next snapshot must not read the same activation or press again.
      // A switch asked for since this snapshot belongs to the next one.
      if removalInput.latestFocusIntent.map({ $0.timestamp <= snapshot.latestUserInputTimestamp }) ?? true {
        if let activation = removalInput.applicationActivation {
          platform.userInputTracker.consumeApplicationActivation(processID: activation.processID, at: activation.timestamp)
        }
        if let intent = removalInput.latestFocusIntent { platform.userInputTracker.consumeFocusIntent(at: intent.timestamp) }
      }
      consumeDeferredMouseFocusIntent()
    }
    // The app's own focus on a window a rule opened unfocused returns to the previous selection.
    var refusedOpeningFocusWindowID: WindowID?
    if let focusedWindowID = snapshot.focusedWindowID,
      unfocusedOpenings.removeValue(forKey: focusedWindowID) != nil,
      snapshot.mouseFocusIntentWindowID != focusedWindowID,
      !keyboardFocusIntentIsCurrent(
        keyboardFocusIntentTimestamp: snapshot.keyboardFocusIntentTimestamp,
        latestCommandInputTimestamp: max(
          latestCommandInputTimestamp, platform.userInputTracker.snapshot.latestCapturedCommandTimestamp)
      ),
      let previousSelectedWindowID, previousSelectedWindowID != focusedWindowID,
      state.windows[previousSelectedWindowID] != nil
    {
      refusedOpeningFocusWindowID = previousSelectedWindowID
      preservesSelectionOverNativeFocus = true
    }
    // An app coming to the front can still report an earlier window of those it just opened.
    // A dialog it opened is where the keyboard belongs.
    if !preservesSelectionOverNativeFocus, snapshot.nativeFocusChanged, let focusedWindowID = snapshot.focusedWindowID,
      state.windows[focusedWindowID].map({ !$0.floating && !$0.isModal }) == true,
      let selectedWindowID = activeMonitorID.flatMap({ state.selectedWindowID(on: $0) }),
      selectedWindowID.rawValue > focusedWindowID.rawValue,
      let openedAt = state.recentOpenings[focusedWindowID], state.recentOpenings[selectedWindowID] != nil,
      state.windows[focusedWindowID]?.processID == state.windows[selectedWindowID]?.processID,
      removalInput.latestPress <= openedAt, snapshot.mouseFocusIntentWindowID != focusedWindowID
    {
      forcedOpeningFocusWindowID = selectedWindowID
      preservesSelectionOverNativeFocus = true
    }
    if let focusedWindowID = snapshot.focusedWindowID {
      let currentActivation = platform.userInputTracker.pendingApplicationActivation(
        frontmostProcessID: platform.frontmostProcessID
      )
      // Revalidate the resolved activation and commands against one coherent input snapshot.
      let liveInput = platform.userInputTracker.snapshot
      let latestFocusIntentTimestamp = max(
        latestCommandInputTimestamp,
        liveInput.latestCapturedCommandTimestamp
      )
      let keyboardFocusIntentCurrent = keyboardFocusIntentIsCurrent(
        keyboardFocusIntentTimestamp: snapshot.keyboardFocusIntentTimestamp,
        latestCommandInputTimestamp: latestFocusIntentTimestamp
      )
      let mouseReleaseFocusIntentCurrent = mouseReleaseFocusIntentIsCurrent(
        focusedWindowID: focusedWindowID,
        mouseFocusIntentWindowID: deferredMouseFocusIntent?.windowID,
        mouseFocusIntentTimestamp: deferredMouseFocusIntent?.timestamp,
        latestCommandInputTimestamp: latestFocusIntentTimestamp,
        nativeFocusChanged: deferredMouseFocusIntent?.focusObserved == true
      )
      let deferredMouseFocusPending = deferredMouseFocusIntent != nil
      let deferredMouseFocusReady =
        deferredMouseFocusIntent?.mouseInteractionEnded == true
        && (deferredMouseFocusIntent?.focusObserved == true
          || deferredMouseFocusIntent?.windowID == focusedWindowID)
      let activationTimestamp = validatedNativeActivationTimestamp(
        snapshot: snapshot,
        resolvedActivation: currentActivation,
        input: liveInput
      )
      let latestUserInputTimestamp = liveInput.latestEventTimestamp
      let sameApplicationAsSelected: Bool = {
        guard let focusedPID = state.windows[focusedWindowID]?.processID,
          snapshot.frontmostProcessID.map({ $0 == focusedPID }) ?? true
        else {
          return false
        }
        if let previousSelectedWindowID {
          return previousSelectedWindowID != focusedWindowID
            && state.windows[previousSelectedWindowID]?.processID == focusedPID
        }
        return snapshot.frontmostProcessID == focusedPID
      }()
      let commandFocusInFlight =
        focus.pendingAnimatedFocus != nil
        || focus.submittedCommandFocus != nil
        || focus.pendingWorkspaceFocus != nil
      let sameApplicationFocusIntentCurrent = sameApplicationFocusIntentIsCurrent(
        sameApplication: sameApplicationAsSelected,
        latestPressTimestamp: liveInput.latestPress,
        latestCommandInputTimestamp: latestFocusIntentTimestamp,
        now: snapshotCompletedAt,
        commandFocusInFlight: commandFocusInFlight,
        overviewOpen: overviewOpenedAt != nil
      )
      // The focus event can come before discovery sees the restored window; the press that
      // restored it still counts, unless a command followed it.
      let restoredByUser = restoredWindowIDs.contains(focusedWindowID) && !snapshot.leftMouseButtonDown
        && liveInput.latestPress > latestFocusIntentTimestamp
      let nativeFocusAccepted =
        (restoredByUser || nativeFocusMutationIsReady(
          nativeFocusChanged: snapshot.nativeFocusChanged,
          mouseInteractionEnded: mouseInteractionEnded,
          leftMouseButtonDown: snapshot.leftMouseButtonDown,
          deferredMouseFocusPending: deferredMouseFocusPending,
          deferredMouseFocusReady: deferredMouseFocusReady,
          mouseReleaseFocusIntentCurrent: mouseReleaseFocusIntentCurrent,
          keyboardFocusIntentCurrent: keyboardFocusIntentCurrent,
          nativeFocusSuppressed:
            ProcessInfo.processInfo.systemUptime < suppressNativeFocusUntil,
          applicationActivationTimestamp: activationTimestamp,
          latestCommandInputTimestamp: latestFocusIntentTimestamp,
          sameApplicationFocusIntentCurrent: sameApplicationFocusIntentCurrent
        ))
        && !preservesSelectionOverNativeFocus
        // Until the app clicked in the Dock shows its window, focus elsewhere predates the click.
        && !awaitsReturningWindow()
        && !nativeActivationLacksHumanIntent(
          applicationActivation: activationTimestamp != nil,
          switchesWorkspace: state.monitors.contains { monitor in
            monitor.workspaces.contains { workspace in
              workspace.id != monitor.activeWorkspace
                && (workspace.columns.contains { $0.windows.contains(focusedWindowID) }
                  || workspace.floatingWindows.contains(focusedWindowID))
            }
          },
          latestUserInputTimestamp: latestUserInputTimestamp,
          latestCommandInputTimestamp: latestFocusIntentTimestamp
        )
      if let contestedRemovalFocus {
        if nativeFocusAccepted {
          pendingWindowRemovalFocusGuard = nil
        } else {
          revealAfterRemoval(contestedRemovalFocus)
        }
      }
      let selectionChanged = nativeFocusChangesSelection(
        focusedWindowID,
        activeMonitorID: activeMonitorID,
        state: state
      )
      if snapshot.nativeFocusChanged && selectionChanged {
        platform.recordPerformanceTrace(
          "native-focus target=\(focusedWindowID.rawValue) activation=\(snapshot.nativeFocusIsApplicationActivation) activationTS=\(activationTimestamp.map { String($0) } ?? "none") accepted=\(nativeFocusAccepted) inputTS=\(latestUserInputTimestamp) commandTS=\(latestCommandInputTimestamp) mouseDown=\(snapshot.leftMouseButtonDown) mouseIntent=\(mouseReleaseFocusIntentCurrent) keyboardIntent=\(keyboardFocusIntentCurrent) sameAppIntent=\(sameApplicationFocusIntentCurrent)"
        )
      }
      nativeCursorWarpInputTimestamp = nativeFocusCursorWarpTimestamp(
        mouseFollowsFocus: config.input.mouseFollowsFocus,
        nativeFocusAccepted: nativeFocusAccepted,
        keyboardFocusIntentCurrent: keyboardFocusIntentCurrent,
        keyboardFocusIntentTimestamp: snapshot.keyboardFocusIntentTimestamp
      )
      if nativeCursorWarpInputTimestamp != nil {
        nativeCursorWarpWindowID = focusedWindowID
      }
      if nativeFocusAccepted {
        if let activationTimestamp, let processID = snapshot.frontmostProcessID {
          platform.userInputTracker.consumeApplicationActivation(
            processID: processID, at: activationTimestamp
          )
        }
        focus.interrupt()
        nativeFocusFrameMonitorID = state.monitorID(containing: focusedWindowID)
        if let keyboardFocusIntentTimestamp = snapshot.keyboardFocusIntentTimestamp {
          platform.userInputTracker.consumeFocusIntent(
            at: keyboardFocusIntentTimestamp
          )
        }
        platform.invalidateFocusRecovery(recoveringTo: focusedWindowID)
        invalidateSubmittedCommandFocus(recoveringTo: focusedWindowID)
        invalidateSubmittedWorkspaceFocus(recoveringTo: focusedWindowID)
        cancelSubmittedPointerFocus(recoveringTo: focusedWindowID)
        rearmPointerFocusTransition()
      }
      if keyboardFocusPreemptsMouseGesture(
        nativeFocusAccepted: nativeFocusAccepted,
        keyboardFocusIntentCurrent: keyboardFocusIntentCurrent,
        leftMouseButtonDown: snapshot.leftMouseButtonDown,
        postReleaseSettlementActive: postReleaseMouseGestureActive
      ) {
        preemptMouseGesture()
        mouseResizeGestureActive = false
        platform.recordPerformanceTrace(
          "mouse-gesture-preempted-by-keyboard-focus window=\(focusedWindowID.rawValue)"
        )
      }
      if snapshot.leftMouseButtonDown && snapshot.nativeFocusChanged
        && selectionChanged && !nativeFocusAccepted
      {
        platform.recordPerformanceTrace(
          "mouse-focus-deferred window=\(focusedWindowID.rawValue)"
        )
      }
      if !preservesSelectionOverNativeFocus
        && (!snapshot.leftMouseButtonDown || nativeFocusAccepted)
        && nativeFocusAccepted && selectionChanged
      {
        let intent = workspaceTransitionIntent(
          targetWorkspaceID: state.location(containing: focusedWindowID)?.workspaceID, state: state)
        let activatedWorkspace = focusWindow(focusedWindowID, state: &state)
        nativelyActivatedWorkspace = nativeFocusAccepted && activatedWorkspace
        nativeWorkspaceIntent = nativelyActivatedWorkspace ? intent : nil
        acceptedNativeFocusMonitorID = state.monitorID(containing: focusedWindowID)
        nativelyFocusedMonitorID = acceptedNativeFocusMonitorID
        if mouseInteractionEnded {
          platform.recordPerformanceTrace(
            "mouse-focus-committed window=\(focusedWindowID.rawValue)"
          )
        }
      } else if nativeFocusAccepted {
        ignoredRedundantNativeFocusCount += 1
        // Command-Tab brings every window of the app forward, over the pinned ones too.
        if snapshot.nativeFocusIsApplicationActivation {
          platform.raisePinnedWindows(selected: focusedWindowID)
        }
      }
      if nativeFocusAccepted && deferredMouseFocusReady {
        if focusedWindowID != snapshot.mouseFocusIntentWindowID,
          let timestamp = deferredMouseFocusIntent?.timestamp
        {
          platform.userInputTracker.consumeFocusIntent(at: timestamp)
        }
        consumeDeferredMouseFocusIntent()
      } else if deferredMouseFocusPending
        && snapshot.nativeFocusChanged
        && !snapshot.leftMouseButtonDown
        && !keyboardFocusIntentCurrent
        && !mouseReleaseFocusIntentCurrent
      {
        consumeDeferredMouseFocusIntent()
      }
    }
    if let activeMonitorID,
      !state.monitors.contains(where: { $0.id == activeMonitorID })
    {
      self.activeMonitorID = nil
    }
    activeMonitorID = acceptedNativeFocusMonitorID ?? activeMonitorID ?? state.monitors.first?.id
    // Only a window both natively focused and selected counts: transient selections during
    // rapid navigation and stale native focus that Defi rejected never agree.
    if let focusedWindowID = snapshot.focusedWindowID,
      focusedWindowID == activeMonitorID.flatMap({ state.selectedWindowID(on: $0) })
    {
      state.recordCommittedFocus(focusedWindowID)
    }

    var mouseReordered = false
    // A released tiled window glides from where it was dropped into its slot.
    var animatesMouseDrop = false
    var releasedResizeFrame: Rect?
    var releasedResizeWindowID: WindowID?
    if let modDrag, !displayGeometryChanged {
      // It drives itself; only its window going away ends it here.
      if state.windows[modDrag.windowID] == nil {
        platform.releaseCarriedWindow()
        platform.endWindowProxyPreview()
        // No drop layout follows, and the picture is of a window that is gone.
        platform.fadeWindowProxies()
        finishMouseGestureTracking()
        mouseGesturePreempted = true
      }
    } else if !displayGeometryChanged && mouseResizeGestureActive {
      let physicalMonitorFrames = self.physicalMonitorFrames
      // A Dock or menu bar press is no gesture of the focused window (issue #210).
      let gestureFocusedWindowID = snapshot.mousePressedOtherApplication ? nil : snapshot.focusedWindowID
      let mouseGestureCandidateWindowIDs = [
        activelyResizedWindowID,
        snapshot.mouseFocusIntentWindowID,
        gestureFocusedWindowID,
      ].compactMap { $0 }
      let translatedWindowID = mouseTranslatedTiledWindowID(
        candidateWindowIDs: mouseGestureCandidateWindowIDs,
        externallyChangedFrames: snapshot.externallyChangedFrames,
        state: state,
        viewports: viewportsByMonitor,
        monitorFrames: physicalMonitorFrames
      )
      let gestureWindowID = mouseGestureTiledWindowID(
        translatedWindowID: translatedWindowID,
        activeWindowID: activelyResizedWindowID,
        mouseFocusIntentWindowID: snapshot.mouseFocusIntentWindowID,
        focusedWindowID: gestureFocusedWindowID,
        state: state
      )
      if let gestureWindowID {
        // A user-held width must not age into an app constraint once the gesture ends.
        targetMismatchObservationState.forget(gestureWindowID)
        lastTiledSizeMismatches[gestureWindowID] = nil
      }
      mouseGestureScrollAnchor = resolvedMouseGestureScrollAnchor(
        current: mouseGestureScrollAnchor,
        gestureWindowID: gestureWindowID,
        mouseGestureActive: mouseResizeGestureActive,
        state: state
      )
      let actualFrame = gestureWindowID.flatMap { windowID in
        snapshot.windows.first(where: { $0.id == windowID })?.frame
      }
      mouseGestureInitialFrame = resolvedMouseGestureInitialFrame(
        currentInitialFrame: mouseGestureInitialFrame,
        gestureWindowID: gestureWindowID,
        activeWindowID: activelyResizedWindowID,
        translatedWindowID: translatedWindowID,
        leftMouseButtonDown: snapshot.leftMouseButtonDown,
        previousObservedFrames: previousObservedWindowFrames,
        actualFrame: actualFrame
      )
      // Read before a release clears the gesture tracking below.
      let gestureStartFrame = mouseGestureInitialFrame ?? mouseGestureSettlement?.initialFrame
      // Only the pointer drags a window, and only away from its ribbon place: a window
      // Defi moves into that place (a click that reveals it) is no drag, even while the
      // pointer drifts during the press.
      let draggedByUser =
        if platform.leftPressPointerDragged, let gestureWindowID, let actualFrame {
          mouseTranslatedTiledWindowID(
            candidateWindowIDs: [gestureWindowID], externallyChangedFrames: [gestureWindowID: actualFrame],
            state: state, viewports: viewportsByMonitor, monitorFrames: physicalMonitorFrames
          ) == gestureWindowID
        } else {
          false
        }
      // A drop the release already applied ends the gesture: a snapshot read before the
      // release must not carry the window again, nor drop it a second time.
      if mouseGestureDroppedOnOverlay, activelyResizedWindowID == nil {
        finishMouseGestureTracking()
      } else if snapshot.leftMouseButtonDown {
        activelyResizedWindowID = gestureWindowID
        if let gestureWindowID, state.windows[gestureWindowID]?.floating == false,
          let actualFrame, let mouseGestureInitialFrame
        {
          if draggedByUser && mouseFrameWasTranslated(from: mouseGestureInitialFrame, to: actualFrame) {
            mouseGestureChangedWindowFrame = true
            platform.carryWindowProxy(gestureWindowID, stretches: false)
          } else if mouseFrameWasResized(from: mouseGestureInitialFrame, to: actualFrame) {
            mouseGestureChangedWindowFrame = true
            // Only horizontal width drags enter the overlay's horizontal stretch mode;
            // vertical edge drags on stacked windows resize natively while siblings absorb live.
            if abs(actualFrame.width - mouseGestureInitialFrame.width) > 2 {
              platform.carryWindowProxy(gestureWindowID, stretches: true)
            }
          }
        }
        // A drag never reorders for real: the overlay shows the layout the drop would
        // produce at the pointer, and the drop applies it.
        if let gestureWindowID, state.windows[gestureWindowID]?.floating == false {
          // A click or a resize is no drop: only a moved window previews one.
          let moved = actualFrame.flatMap { actual in
            mouseGestureInitialFrame.map { draggedByUser && mouseFrameWasTranslated(from: $0, to: actual) }
          } ?? false
          // The overlay draws the strip scrolling at an edge; the held-button tick moves it.
          if moved, platform.windowProxyCarrying, dragEdgeScroll?.windowID != gestureWindowID {
            dragEdgeScroll = DragEdgeScroll(windowID: gestureWindowID, state: state,
              viewports: viewportsByMonitor, monitorFrames: physicalMonitorFrames)
          }
          // Once a drop shows, a sync that misses the native move does not take it away.
          presentMouseDropPreview(gestureWindowID,
            pointer: moved || proxyPreviewTarget != nil ? mousePointer() : nil)
        }
      } else {
        let previewedTarget = proxyPreviewTarget
        proxyPreviewTarget = nil
        platform.endWindowProxyPreview()
        // The release already ended the overlay's carry: only the topology must still hold.
        let edgeScroll = dragEdgeScroll.flatMap {
          $0.isCurrent(state: state, viewports: viewportsByMonitor, monitorFrames: physicalMonitorFrames) ? $0 : nil
        }
        dragEdgeScroll = nil
        // The drop lands on the strip as the edge scroll left it.
        var dropState = edgeScroll?.applied(to: state) ?? state
        var droppedOnOverlay = false
        // The preview belongs to this gesture only if the window really moved: an edge
        // resize never drops. The drop is the one shown, still settling or not.
        if let target = previewedTarget, let gestureWindowID,
          let actualFrame, let mouseGestureInitialFrame,
          draggedByUser && mouseFrameWasTranslated(from: mouseGestureInitialFrame, to: actualFrame)
        {
          mouseReordered = applyMouseDrop(gestureWindowID, target, state: &dropState,
            viewports: viewportsByMonitor, monitorFrames: physicalMonitorFrames)
          droppedOnOverlay = true
          mouseGestureDroppedOnOverlay = true
          platform.recordPerformanceTrace("mouse-drop window=\(gestureWindowID.rawValue) target=\(target)")
          noticeMacOSTilingOnce()
        } else if draggedByUser, !mouseGestureDroppedOnOverlay, let gestureWindowID,
          let actualFrame,
          let mouseGestureInitialFrame,
          reorderTiledWindowAfterCompletedMouseDrag(
            gestureWindowID,
            actualFrame: actualFrame,
            initialFrame: mouseGestureInitialFrame,
            state: &dropState,
            viewports: viewportsByMonitor,
            monitorFrames: physicalMonitorFrames
          )
        {
          mouseReordered = true
          platform.recordPerformanceTrace(
            "mouse-reorder window=\(gestureWindowID.rawValue)"
          )
        }
        if mouseReordered || droppedOnOverlay { state = dropState }
        // A drop on another display makes it the active one.
        if mouseReordered, let gestureWindowID,
          let destination = state.monitorID(containing: gestureWindowID),
          destination != mouseGestureScrollAnchor?.monitorID
        {
          mouseGestureScrollAnchor = nil
          activeMonitorID = destination
          nativelyFocusedMonitorID = destination
          if nativeFocusFrameMonitorID != nil { nativeFocusFrameMonitorID = destination }
        }
        // The drop reveals its column from where the edge scroll left the strip.
        if mouseReordered || droppedOnOverlay, edgeScroll?.scrolled == true { mouseGestureScrollAnchor = nil }
        if mouseGestureEnded,
          let gestureWindowID,
          let mouseGestureInitialFrame,
          let actualFrame
        {
          let releasedFrame = platform.windowServerFrame(gestureWindowID) ?? actualFrame
          if !droppedOnOverlay, mouseFrameWasResized(from: mouseGestureInitialFrame, to: releasedFrame) {
            releasedResizeFrame = releasedFrame
            releasedResizeWindowID = gestureWindowID
          }
          let now = ProcessInfo.processInfo.systemUptime
          animatesMouseDrop = animationsEnabled && state.windows[gestureWindowID]?.floating == false
            && ((draggedByUser && mouseFrameWasTranslated(from: mouseGestureInitialFrame, to: releasedFrame))
              || mouseFrameWasResized(from: mouseGestureInitialFrame, to: releasedFrame))
          if animatesMouseDrop {
            // The overlay carries the window into its slot, so Defi writes the final
            // frame now instead of waiting for the native window to settle where it
            // was released (it was skipped until then and stayed there).
            proxyDroppedWindowID = gestureWindowID
            finishMouseGestureTracking()
          } else if droppedOnOverlay {
            // The drop already decided the layout: settling against the released native
            // frame would reorder the window a second time.
            finishMouseGestureTracking()
          } else {
            mouseGestureSettlement = MouseGestureSettlement(
              generation: mouseGestureGeneration,
              windowID: gestureWindowID,
              initialFrame: mouseGestureInitialFrame,
              releasedFrame: releasedFrame,
              now: now,
              maximumDuration: mouseGestureSettlementMaximumDuration(
                latencySensitive: platform.latencySensitiveWindowIDs.contains(
                  gestureWindowID
                )
              )
            )
            activelyResizedWindowID = gestureWindowID
          }
        } else if let settlement = mouseGestureSettlement,
          settlement.generation == mouseGestureGeneration,
          settlement.windowID == gestureWindowID,
          let actualFrame
        {
          let update = advanceMouseGestureSettlement(
            settlement,
            actualFrame: actualFrame,
            now: ProcessInfo.processInfo.systemUptime
          )
          mouseGestureSettlement = update.settlement
          if update.shouldFinish {
            finishMouseGestureTracking(preservingScrollAnchor: true)
          }
        } else {
          finishMouseGestureTracking()
        }
      }
      if !mouseReordered, !mouseGestureDroppedOnOverlay, let gestureWindowID,
        let widthLearningFrame = mouseGestureWidthLearningFrame(
          externallyChangedFrame: snapshot.externallyChangedFrames[gestureWindowID],
          actualFrame: actualFrame, postReleaseSettlementActive: postReleaseMouseGestureActive,
          actualFrameMatchesRecentDefiWrite: actualFrame.map {
            platform.frameMatchesPendingInternalWrite(windowID: gestureWindowID, actual: $0)
          } ?? false,
          overlayHoldsGesture: snapshot.leftMouseButtonDown && platform.windowProxyCarrying,
          releasedResizeFrame: releasedResizeFrame
        )
      {
        let learned = learnTiledWindowWidth(
          gestureWindowID, actualFrame: widthLearningFrame, state: &state, viewports: viewportsByMonitor
        )
        // Only a gesture that changed the height carries one: a width drag of an app that
        // snaps its height to rows would otherwise read the snap as a dragged edge.
        if gestureStartFrame.map({ abs($0.height - widthLearningFrame.height) >= 1 }) ?? false {
          learnStackedWindowHeight(
            gestureWindowID, actualFrame: widthLearningFrame, state: &state, viewports: viewportsByMonitor
          )
        }
        // The learned scroll keeps a released left edge in place; the anchor would undo it.
        if learned, !snapshot.leftMouseButtonDown { mouseGestureScrollAnchor = nil }
      }
    } else {
      finishMouseGestureTracking()
      acceptSettledTiledSizeClamps(targetMismatches)
      learnPersistentWidthConstraints(
        targetMismatches, previous: previousTargetMismatches,
        observedSince: targetMismatchObservationState.observedSince, now: snapshotCompletedAt
      )
    }
    synchronizeScrollOffsets(state: &state, viewports: viewportsByMonitor)
    // An overlay drop settles natives out of sight: release the scroll anchor now so
    // the drop and the scroll to the focused window are one motion. The strip moves
    // only when the dropped window would otherwise sit partly off screen.
    if animatesMouseDrop {
      if let anchor = mouseGestureScrollAnchor, let dropped = proxyDroppedWindowID,
        windowStaysInView(dropped, holding: anchor, state: state, viewports: viewportsByMonitor)
      {
        restoreWorkspaceScroll(anchor, state: &state)
      }
      mouseGestureScrollAnchor = nil
    }
    if let mouseGestureScrollAnchor { restoreWorkspaceScroll(mouseGestureScrollAnchor, state: &state) }
    let focusedWindowIDForAlignment = guardedRemovalFocus?.windowID ?? snapshot.focusedWindowID
    if tracesWindowCreation { platform.recordPerformanceTrace("sync-before-layout") }
    let nativeAnimationMonitorID = nativeFocusAnimationMonitorID(
      focusedMonitorID: nativelyFocusedMonitorID,
      floating: focusedWindowIDForAlignment.flatMap { state.windows[$0]?.floating } == true,
      activatedWorkspace: nativelyActivatedWorkspace, overviewOpen: overviewState.isOpen,
      mouseGestureActive: mouseResizeGestureActive, displayGeometryChanged: displayGeometryChanged
    )
    let nativeFocusRequiresMovement = nativeAnimationMonitorID.flatMap { id in
      state.monitors.first { $0.id == id }
    }.flatMap { monitor in
      monitor.workspaces.first { $0.id == monitor.activeWorkspace }
    }.map { abs($0.scrollOffset - $0.targetScrollOffset) >= 0.000_1 } == true
    let animatesNativeFocus = nativeAnimationMonitorID != nil && nativeFocusRequiresMovement && animationsEnabled
    // Opened and closed windows reflow their neighbours on the overlay.
    let animatesLifecycle = !animatesNativeFocus
      && !nativelyActivatedWorkspace && !snapshot.leftMouseButtonDown && animationsEnabled
      && (Set(state.windows.keys) != previouslyManagedWindowIDs
        // The app puts a window back from full screen where it likes; slide it home.
        || exitsNativeFullscreen)
    // Without the overlay a gap closes at once too, unless a focus the user asked for may still
    // scroll the strip: its windows would jump twice.
    let closesGapAtOnce = nativeFocusWasPending && !animationsEnabled
      && !nativelyActivatedWorkspace && !snapshot.leftMouseButtonDown
      && (Set(state.windows.keys).isStrictSubset(of: previouslyManagedWindowIDs) || exitsNativeFullscreen)
      && !awaitsRequestedFocus(snapshot, closesWindowOfSelectedApp: closesWindowOfSelectedApp, now: snapshotCompletedAt)
    snapScrollOffsetsToTargets()
    // Command-Tab, the Dock or a click reached another workspace: it slides in as a command's does.
    let nativeWorkspaceTransition = overviewState.isOpen || mouseResizeGestureActive || displayGeometryChanged
      ? nil : nativeWorkspaceIntent.flatMap(safeWorkspaceVerticalTransition)
    if animatesNativeFocus || nativeWorkspaceTransition != nil { beginFrameAnimationActivity() }
    let windowLocations = state.windowLocationMap()
    let activeWorkspaceIDs = Set(state.monitors.map(\.activeWorkspace))
    let nativeFocusSkippedWindowIDs = nativeFocusPendingSkippedWindowIDs(
      // A focus event retired by this snapshot without a native focus change no longer gates writes.
      nativeFocusWasPending: nativeFocusWasPending
        && (platform.hasPendingNativeFocusEvent || snapshot.nativeFocusChanged),
      reflowsLifecycle: animatesLifecycle || closesGapAtOnce, focusMonitorID: nativeFocusFrameMonitorID,
      windowMonitorIDs: Dictionary(uniqueKeysWithValues: state.windows.keys.map { ($0, windowLocations[$0]?.monitorID) }),
      previouslyManagedWindowIDs: previouslyManagedWindowIDs,
      parkedWindowIDs: Set(state.windows.keys.filter { windowID in
        windowLocations[windowID].map { !activeWorkspaceIDs.contains($0.workspaceID) } == true
          && platform.isWindowHidden(windowID)
      })
    )
    // The Space change that ends the slide brings a fresh snapshot, which writes them unseen.
    let desktopWindowIDs = Set(state.windows.keys).subtracting(state.nativeFullscreenWindowIDs)
    func desktopWindows(on monitorIDs: Set<MonitorID>) -> Set<WindowID> {
      monitorIDs.isEmpty ? [] : desktopWindowIDs.filter {
        state.monitorID(containing: $0).map(monitorIDs.contains) == true
      }
    }
    let slidingMonitorIDs = Set(snapshot.nativeFullscreenWindowIDs.compactMap(state.monitorID(containing:)))
    let slidingDesktopWindowIDs = snapshotCompletedAt < nativeFullscreenEntrySlideDeadline
      && platform.anyWindowOnScreen(desktopWindowIDs) ? desktopWindows(on: slidingMonitorIDs) : []
    // Behind a full-screen Space the desk stays as the user left it, so the exit slide
    // shows it unchanged and the window lands back in its slot without a move.
    let frozenDesktopWindowIDs = desktopWindows(
      on: Set(platform.activeNativeFullscreenWindowIDs.compactMap(state.monitorID(containing:)))
    )
    var nativeCursorWarpIsCurrentAfterCommit: (@NavigationActor @Sendable () -> Bool)?
    if let windowID = nativeCursorWarpWindowID {
      nativeCursorWarpIsCurrentAfterCommit = { [weak self] in
        guard let self, let monitorID = self.state.monitorID(containing: windowID),
          !self.platform.hasPendingNativeFocusEvent
        else { return false }
        return self.state.selectedWindowID(on: monitorID) == windowID
      }
    }
    // macOS leaves the keyboard with the previous app, and its window in front, when a background
    // window's edge is dragged, though the press selected that window.
    let resizeFocus = releasedResizeWindowID.map { (windowID: $0, inputTimestamp: snapshot.latestUserInputTimestamp) }
      ?? supersededResizeFocus
    supersededResizeFocus = nil
    let resizedFocusWindowID = resizeFocus == nil ? nil : activeMonitorID.flatMap {
      state.selectedWindowID(on: $0)
    }.flatMap { windowID in
      let processID = state.windows[windowID]?.processID
      let hasKeyboard = snapshot.focusedWindowID == windowID
        && (snapshot.frontmostProcessID.map { $0 == processID } ?? true)
      return windowID == resizeFocus?.windowID && !hasKeyboard ? windowID : nil
    }
    platform.windowIDRaisedByNextFocus = resizedFocusWindowID
    var resizeFocusCompletion: (@NavigationActor @Sendable (NativeFocusResult) -> Void)?
    if resizedFocusWindowID != nil {
      // A newer layout may take this one's place before its focus: the next snapshot asks again.
      resizeFocusCompletion = { [weak self] result in
        guard let self, result == .frameSuperseded else { return }
        self.supersededResizeFocus = resizeFocus
        self.needsDesktopSync = true
      }
    }
    applyCurrentLayout(
      monitorIDs: animatesNativeFocus ? nativeAnimationMonitorID.map { [$0] } : nil,
      asynchronousPositions: true,
      updateVisibility: true,
      positionTimeoutSeconds: 0.05,
      animated: animatesNativeFocus || animatesLifecycle || animatesMouseDrop || nativeWorkspaceTransition != nil,
      skipping: nativeFocusSkippedWindowIDs.union(slidingDesktopWindowIDs).union(frozenDesktopWindowIDs)
        .union(titleBarZoomStep.resizing.map { [$0] } ?? []),
      positionsOnly: animatesNativeFocus || nativeWorkspaceTransition != nil,
      stagesVisibleBeforeParking: nativelyActivatedWorkspace && nativeWorkspaceTransition == nil,
      postCommitFocus: PostCommitFocus(
        windowID: resizedFocusWindowID,
        inputTimestamp: resizedFocusWindowID == nil ? nil : resizeFocus?.inputTimestamp,
        cursorWarpWindowID: nativeCursorWarpWindowID,
        cursorWarpInputTimestamp: nativeCursorWarpInputTimestamp,
        isCursorWarpCurrent: nativeCursorWarpIsCurrentAfterCommit,
        completion: resizeFocusCompletion
      ),
      forceFloatingFrameWrites: displayGeometryChanged,
      forcingFloatingFrameWritesFor: relocatedFloatingWindowIDs.union(
        ruleRelocatedFloatingMonitorIDs.keys).union(restoredWindowIDs),
      workspaceTransition: nativeWorkspaceTransition,
      source: nativeWorkspaceTransition != nil ? "workspace-transition" : animatesNativeFocus
        ? "native-focus-animation"
        : (nativelyActivatedWorkspace ? "native-workspace"
          : (animatesMouseDrop ? "mouse-drop-animation"
            : (animatesLifecycle ? "window-lifecycle-animation" : "desktop-sync")))
    )
    // The slide moves positions only: the next snapshot writes the sizes.
    if nativeWorkspaceTransition != nil { needsDesktopSync = true }
    // Nothing else may follow the focus that held these back: the next snapshot writes them.
    // The follow-up timer's back-off paces it while the focus stays pending.
    if !platform.heldBackWindowIDs.isDisjoint(with: nativeFocusSkippedWindowIDs) { needsDesktopSync = true }
    // Behind a full-screen Space no write comes to settle the debt, which would keep the sync awake.
    platform.keepFrameCorrections(of: nativeFocusSkippedWindowIDs.subtracting(frozenDesktopWindowIDs))
    // Both keep their selection when the write fails, so native focus must not fall back to
    // the window the app chose and Defi refused.
    if let guardedRemovalFocus {
      platform.focus(
        guardedRemovalFocus.windowID,
        unlessUserInputAfter: guardedRemovalFocus.inputTimestamp,
        cancelledBy: keepsQuitFocus ? .requests : .switching,
        restoresPreviousFocusOnFailure: false
      )
    }
    // The app put the keyboard in another of its windows since, such as a dialog.
    if let opened = forcedOpeningFocusWindowID, activeMonitorID.flatMap({ state.selectedWindowID(on: $0) }) != opened {
      forcedOpeningFocusWindowID = nil
    }
    if let windowID = refusedOpeningFocusWindowID ?? refusedQuitFocusWindowID ?? forcedOpeningFocusWindowID {
      platform.recordPerformanceTrace("opening-focus window=\(windowID.rawValue)")
      if windowID == forcedOpeningFocusWindowID {
        openingFocus = (windowID, state.windows[windowID]?.processID, snapshotCompletedAt, snapshot.latestUserInputTimestamp)
      }
      platform.focus(
        windowID,
        unlessUserInputAfter: snapshot.latestUserInputTimestamp,
        cancelledBy: windowID == refusedQuitFocusWindowID ? .requests : .any,
        restoresPreviousFocusOnFailure: false)
    }
    if let previousActiveMonitorID, !state.monitors.contains(where: { $0.id == previousActiveMonitorID }) {
      checksKeyboardAfterDisplayLoss = true
    }
    if let windowID = keyboardWindowAfterDisplayLoss(snapshot) {
      if snapshot.activeNativeFullscreenWindowIDs.contains(windowID) { platform.nativeFullscreenActivationWindowID = windowID }
      platform.recordPerformanceTrace("display-loss-focus window=\(windowID.rawValue)")
      platform.focus(
        windowID,
        unlessUserInputAfter: snapshot.latestUserInputTimestamp,
        cancelledBy: .switching,
        restoresPreviousFocusOnFailure: false)
    }
    persistTopology()
    updateMenuBar()
    desktopSnapshotOverviewUpdater(self)
    if !snapshot.leftMouseButtonDown && mouseGestureSettlement == nil {
      mouseGestureScrollAnchor = nil
    }
    askOpeningWidths()
    applyTitleBarZoom(titleBarZoomStep)
  }

  /// The workspace of a lost display parks on another one, and macOS leaves the keyboard in its window.
  private func keyboardWindowAfterDisplayLoss(_ snapshot: DesktopSnapshot) -> WindowID? {
    // A focus still being announced may be the user's own: the next snapshot decides.
    guard checksKeyboardAfterDisplayLoss, !platform.hasPendingNativeFocusEvent else { return nil }
    checksKeyboardAfterDisplayLoss = false
    guard focus.pendingAnimatedFocus == nil, focus.submittedCommandFocus == nil, focus.pendingWorkspaceFocus == nil,
      let keyboardWindowID = snapshot.focusedWindowID,
      !snapshot.activeNativeFullscreenWindowIDs.contains(keyboardWindowID),
      let location = state.location(containing: keyboardWindowID),
      state.monitors.first(where: { $0.id == location.monitorID })?.activeWorkspace != location.workspaceID
    else { return nil }
    return activeMonitorID.flatMap { state.selectedWindowID(on: $0) }
  }

  /// A click, Command-Tab, an activation, or a key press in the app that just closed a window can
  /// still move the selection once macOS names the focused window.
  private func awaitsRequestedFocus(
    _ snapshot: DesktopSnapshot, closesWindowOfSelectedApp: Bool, now: TimeInterval
  ) -> Bool {
    if snapshot.userInputAfterWindowTopology || deferredMouseFocusIntent != nil { return true }
    let input = platform.userInputTracker.snapshot
    let latestCommandAt = max(latestCommandInputTimestamp, input.latestCapturedCommandTimestamp)
    return platform.userInputTracker.pendingApplicationActivation(frontmostProcessID: platform.frontmostProcessID) != nil
      || keyboardFocusIntentIsCurrent(
        keyboardFocusIntentTimestamp: input.latestFocusIntent.flatMap { $0.source == .keyboard ? $0.timestamp : nil },
        latestCommandInputTimestamp: latestCommandAt)
      || sameApplicationFocusIntentIsCurrent(
        sameApplication: closesWindowOfSelectedApp, latestPressTimestamp: input.latestPress,
        latestCommandInputTimestamp: latestCommandAt, now: now)
  }
}

func mouseFrameWasResized(from initial: Rect, to actual: Rect) -> Bool {
  abs(actual.width - initial.width) > 2 || abs(actual.height - initial.height) > 2
}

/// A restart hands the keyboard back to the placeholder that held it while it stays
/// selected and its Space hidden; the new process starts inactive otherwise.
func keyboardPlaceholderAfterRestart(
  _ windowID: WindowID?, state: RuntimeState, activeNativeFullscreenWindowIDs: Set<WindowID>
) -> WindowID? {
  guard let windowID, state.nativeFullscreenWindowIDs.contains(windowID),
    !activeNativeFullscreenWindowIDs.contains(windowID),
    let monitorID = state.monitorID(containing: windowID), state.selectedWindowID(on: monitorID) == windowID
  else { return nil }
  return windowID
}
