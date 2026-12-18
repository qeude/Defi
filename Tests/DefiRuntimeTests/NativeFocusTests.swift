import DefiConfig
import DefiModel
import Testing

@testable import DefiRuntime

struct NativeFocusTests {
  private let monitorID = mid(1)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)

  @Test func defiOwnActivationCannotUndoTheNextWorkspaceSwitch() {
    #expect(nativeActivationLacksHumanIntent(
      applicationActivation: true, switchesWorkspace: true, latestUserInputTimestamp: 10, latestCommandInputTimestamp: 10))
    #expect(!nativeActivationLacksHumanIntent(
      applicationActivation: true, switchesWorkspace: true, latestUserInputTimestamp: 10.1, latestCommandInputTimestamp: 10))
    #expect(!nativeActivationLacksHumanIntent(
      applicationActivation: true, switchesWorkspace: false, latestUserInputTimestamp: 10, latestCommandInputTimestamp: 10))
  }

  @Test(arguments: [false, true])
  func consumedClickCannotAuthorizeLaterFocus(applicationActivation: Bool) {
    let deferred = updatedDeferredMouseFocusIntent(
      current: nil, consumedMouseFocusIntentTimestamp: 12, mouseFocusIntentWindowID: wid(1),
      mouseFocusIntentTimestamp: 12, focusedWindowID: wid(2), nativeFocusChanged: true,
      mouseInteractionEnded: false, nativeFocusEventAfterMouseRelease: true)
    #expect(deferred == nil)
    #expect(mutationReady(
      changed: true, deferredPending: deferred != nil, deferredReady: deferred?.mouseInteractionEnded == true,
      mouseRelease: deferred?.windowID == wid(2), appActivation: applicationActivation ? 13 : nil
    ) == applicationActivation)
  }

  @Test(arguments: [false, true])
  func confirmedActivationRevealsWorkspaceWithoutClickButNeverOverridesNewerCommand(newerCommand: Bool) throws {
    var fixture = try makeRemovalFixture()
    let accepted = mutationReady(
      changed: true, suppressed: true, appActivation: 10, latestCommand: newerCommand ? 11 : 9)
    #expect(accepted == !newerCommand)
    if accepted { #expect(focusWindow(fixture.external.id, state: &fixture.state)) }
    #expect(fixture.state.selectedWindowID(on: monitorID) == (newerCommand ? fixture.selected.id : fixture.external.id))
    #expect(fixture.state.monitors[0].activeWorkspace == (newerCommand ? fixture.devWorkspace : WorkspaceID(rawValue: "web")))
  }

  @Test
  func newerCapturedCommandRejectsActivationAndEarlierKeyboardIntent() {
    let kbd = keyboardFocusIntentIsCurrent(keyboardFocusIntentTimestamp: 10, latestCommandInputTimestamp: 11)
    #expect(!kbd)
    #expect(!mutationReady(changed: true, keyboard: kbd, appActivation: 10, latestCommand: 11))
  }

  @Test(arguments: [false, true])
  func externalActivationRequiresConfirmationAndMouseRelease(mouseHeld: Bool) {
    #expect(!mutationReady(changed: mouseHeld, mouseDown: mouseHeld, appActivation: 10, latestCommand: 9))
  }

  @Test
  func currentCommandFocusRetriesOnceWhileSelectionMatches() {
    #expect(nextCommandFocusRetryCount(
      currentRetryCount: 0, maximumRetryCount: 1, requestGeneration: 4, currentGeneration: 4,
      requestedWindowID: wid(2), selectedWindowID: wid(2)) == 1)
    #expect(nextCommandFocusRetryCount(
      currentRetryCount: 1, maximumRetryCount: 1, requestGeneration: 4, currentGeneration: 4,
      requestedWindowID: wid(2), selectedWindowID: wid(2)) == nil)
  }

  @Test
  func redundantNativeFocusOnTheSelectedWindowChangesNothing() throws {
    var state = try makeState()
    #expect(!focusWindow(wid(1), state: &state))
    #expect(!nativeFocusChangesSelection(wid(1), activeMonitorID: monitorID, state: state))
    #expect(nativeFocusChangesSelection(wid(2), activeMonitorID: monitorID, state: state))
    #expect(nativeFocusChangesSelection(wid(1), activeMonitorID: mid(2), state: state),
      "the same window on another active monitor is a monitor change")
  }

  @Test
  func aClickFocusesOnlyAfterReleaseAndOnlyWhileNoNewerCommandExists() throws {
    var state = try makeState()
    focusWindow(wid(1), state: &state)
    func apply(_ ready: Bool) { if ready { _ = focusWindow(wid(2), state: &state) } }
    apply(mutationReady(changed: true, mouseDown: true))
    #expect(state.selectedWindowID(on: monitorID) == wid(1), "the press does not move focus")
    let staleRelease = mouseReleaseFocusIntentIsCurrent(
      focusedWindowID: wid(2), mouseFocusIntentWindowID: wid(2),
      mouseFocusIntentTimestamp: 10, latestCommandInputTimestamp: 11, nativeFocusChanged: true)
    #expect(!staleRelease)
    apply(mutationReady(changed: true, ended: true, mouseRelease: staleRelease))
    apply(mutationReady(changed: true, deferredPending: true, deferredReady: true))
    #expect(state.selectedWindowID(on: monitorID) == wid(1), "a newer command wins over the release")
    apply(mutationReady(ended: true, mouseRelease: true))
    #expect(state.selectedWindowID(on: monitorID) == wid(2))
  }

  @Test
  func sameApplicationNativeFocusRequiresRecentPressAndRespectsGuards() {
    #expect(sameApplicationFocusIntentIsCurrent(
      sameApplication: true, latestPressTimestamp: 10.5, latestCommandInputTimestamp: 10, now: 12.0))
    #expect(!sameApplicationFocusIntentIsCurrent(
      sameApplication: false, latestPressTimestamp: 10.5, latestCommandInputTimestamp: 10, now: 12.0))
    #expect(!sameApplicationFocusIntentIsCurrent(
      sameApplication: true, latestPressTimestamp: 10.0, latestCommandInputTimestamp: 10, now: 11.0))
    #expect(!sameApplicationFocusIntentIsCurrent(
      sameApplication: true, latestPressTimestamp: 10.5, latestCommandInputTimestamp: 10, now: 12.6))
    #expect(!sameApplicationFocusIntentIsCurrent(
      sameApplication: true, latestPressTimestamp: 10.5, latestCommandInputTimestamp: 10, now: 11.0,
      commandFocusInFlight: true))
    #expect(!sameApplicationFocusIntentIsCurrent(
      sameApplication: true, latestPressTimestamp: 10.5, latestCommandInputTimestamp: 10, now: 11.0,
      overviewOpen: true))

    #expect(nativeFocusMutationIsReady(
      nativeFocusChanged: true, mouseInteractionEnded: false, leftMouseButtonDown: false,
      mouseReleaseFocusIntentCurrent: false, keyboardFocusIntentCurrent: false,
      sameApplicationFocusIntentCurrent: true))
    #expect(!nativeFocusMutationIsReady(
      nativeFocusChanged: true, mouseInteractionEnded: false, leftMouseButtonDown: true,
      mouseReleaseFocusIntentCurrent: false, keyboardFocusIntentCurrent: false,
      sameApplicationFocusIntentCurrent: true))
    #expect(!nativeFocusMutationIsReady(
      nativeFocusChanged: true, mouseInteractionEnded: false, leftMouseButtonDown: false,
      mouseReleaseFocusIntentCurrent: false, keyboardFocusIntentCurrent: false,
      nativeFocusSuppressed: true, sameApplicationFocusIntentCurrent: true))
  }

  @Test
  func currentKeyboardFocusMutatesAndPreemptsAHeldOrSettlingMouseGesture() {
    #expect(keyboardFocusIntentIsCurrent(keyboardFocusIntentTimestamp: 12, latestCommandInputTimestamp: 11))
    #expect(!keyboardFocusIntentIsCurrent(keyboardFocusIntentTimestamp: 10, latestCommandInputTimestamp: 11))
    #expect(mutationReady(changed: true, mouseDown: true, keyboard: true))
    for (accepted, held, settling, preempts) in [
      (true, true, false, true), (false, true, false, false), (true, false, true, true), (true, false, false, false),
    ] {
      #expect(keyboardFocusPreemptsMouseGesture(
        nativeFocusAccepted: accepted, keyboardFocusIntentCurrent: true,
        leftMouseButtonDown: held, postReleaseSettlementActive: settling) == preempts)
    }
  }

  @Test
  func dockClickWaitsForObservedManagedFocusAfterRelease() {
    #expect(mouseReleaseFocusIntentIsCurrent(
      focusedWindowID: wid(2), mouseFocusIntentWindowID: nil,
      mouseFocusIntentTimestamp: 12, latestCommandInputTimestamp: 11, nativeFocusChanged: true),
      "a current release accepts observed focus without a window hint")
    let released = updatedDeferredMouseFocusIntent(
      current: nil, mouseFocusIntentWindowID: nil, mouseFocusIntentTimestamp: 12,
      focusedWindowID: wid(1), nativeFocusChanged: false, mouseInteractionEnded: true)
    #expect(released?.mouseInteractionEnded == true && released?.focusObserved == false)
    let observed = updatedDeferredMouseFocusIntent(
      current: released, mouseFocusIntentWindowID: nil, mouseFocusIntentTimestamp: 12,
      focusedWindowID: wid(2), nativeFocusChanged: true, mouseInteractionEnded: false)
    #expect(observed?.windowID == wid(2) && observed?.focusObserved == true)
    #expect(mouseReleaseFocusIntentIsCurrent(
      focusedWindowID: wid(2), mouseFocusIntentWindowID: observed?.windowID,
      mouseFocusIntentTimestamp: observed?.timestamp, latestCommandInputTimestamp: 11,
      nativeFocusChanged: observed?.focusObserved == true))
    #expect(mutationReady(ended: true, deferredPending: true, deferredReady: true, mouseRelease: true, suppressed: true))
    #expect(!mutationReady(changed: true, suppressed: true))
  }

  // current intent window, consumed, focused window, released, new target, event after release -> window, observed
  @Test(arguments: [
    (nil, true, 2, false, false, false, nil, nil),
    (1, false, 2, true, true, false, 2, true),
    (1, false, 2, true, false, true, 2, true),
    (2, false, 1, true, false, false, 2, false),
    (2, false, 1, false, false, false, 2, false),
  ] as [(UInt64?, Bool, UInt64, Bool, Bool, Bool, UInt64?, Bool?)])
  func deferredMouseIntentRebindsOnlyToACurrentNativeTarget(
    current: UInt64?, consumed: Bool, focused: UInt64,
    released: Bool, targetIsNew: Bool, eventAfterRelease: Bool, window: UInt64?, observed: Bool?
  ) {
    let intent = updatedDeferredMouseFocusIntent(
      current: current.map { DeferredMouseFocusIntent(timestamp: 12, windowID: wid($0)) },
      consumedMouseFocusIntentTimestamp: consumed ? 12 : 0, mouseFocusIntentWindowID: wid(current ?? focused),
      mouseFocusIntentTimestamp: 12, focusedWindowID: wid(focused), nativeFocusChanged: !consumed,
      mouseInteractionEnded: released, nativeFocusTargetIsNew: targetIsNew,
      nativeFocusEventAfterMouseRelease: eventAfterRelease)
    #expect(intent?.windowID.map(\.rawValue) == window)
    #expect(intent?.focusObserved == observed)
  }

  @Test
  func activationBeforeReleaseDoesNotRebindUnfinishedSourceClick() throws {
    let pressed = updatedDeferredMouseFocusIntent(
      current: nil, mouseFocusIntentWindowID: wid(1), mouseFocusIntentTimestamp: 12,
      focusedWindowID: wid(2), nativeFocusChanged: true, mouseInteractionEnded: false)
    let released = try #require(updatedDeferredMouseFocusIntent(
      current: pressed, mouseFocusIntentWindowID: wid(1), mouseFocusIntentTimestamp: 12,
      focusedWindowID: wid(2), nativeFocusChanged: false, mouseInteractionEnded: true))
    #expect(released.windowID == wid(1) && !released.focusObserved)
    #expect(mutationReady(changed: true, ended: true, appActivation: 13))
  }

  @Test
  func delayedLinkActivationSurvivesConsumedSourceClick() throws {
    let released = try #require(updatedDeferredMouseFocusIntent(
      current: nil, mouseFocusIntentWindowID: wid(1), mouseFocusIntentTimestamp: 12,
      focusedWindowID: wid(1), nativeFocusChanged: false, mouseInteractionEnded: true))
    let redirected = updatedDeferredMouseFocusIntent(
      current: nil, consumedMouseFocusIntentTimestamp: released.timestamp, mouseFocusIntentWindowID: wid(1),
      mouseFocusIntentTimestamp: 12, focusedWindowID: wid(2), nativeFocusChanged: true, mouseInteractionEnded: false)
    #expect(redirected == nil)
    #expect(mutationReady(changed: true, deferredPending: false, appActivation: 13, latestCommand: 12))
  }

  @Test
  func queuedHotKeyKeepsCapturedInputOrder() {
    #expect(resolvedLatestCommandInputTimestamp(previousTimestamp: 0, capturedInputTimestamp: 10, commandHandledAt: 12) == 10)
    #expect(resolvedLatestCommandInputTimestamp(previousTimestamp: 11, capturedInputTimestamp: 10, commandHandledAt: 12) == 11)
    #expect(resolvedLatestCommandInputTimestamp(previousTimestamp: 11, capturedInputTimestamp: nil, commandHandledAt: 12) == 12)
  }

  @Test(arguments: [
    (true, false, 4, "dev", wid(1)),
    (false, true, 4, "dev", wid(1)),
    (true, false, 3, "dev", nil),
    (false, false, 4, "dev", nil),
    (true, false, 4, "web", nil),
  ] as [(Bool, Bool, UInt64, String, WindowID?)])
  func commandFocusCancellationRestoresPreviousSelectionOnlyWhenCurrent(
    cancelledBefore: Bool, rollback: Bool, gen: UInt64, prevWS: String, fallback: WindowID?
  ) {
    #expect(commandFocusCancellationFallback(
      cancelledBeforeMutation: cancelledBefore, rollbackAfterMutation: rollback,
      requestGeneration: gen, currentGeneration: 4, requestedWindowID: wid(2), selectedWindowID: wid(2),
      previousSelectedWindowID: wid(1), sourceWorkspaceID: WorkspaceID(rawValue: "dev"),
      previousSelectedWindowWorkspaceID: WorkspaceID(rawValue: prevWS)) == fallback)
  }

  @Test
  func newerClickOnRequestedWindowPreventsCancellationRollback() {
    #expect(cancelledFocusTargetsRequestedWindow(
      requestedWindowID: wid(2), requestedWindowIsNativelyFocused: false, cancellingFocusTargetWindowID: wid(2)))
    #expect(cancelledFocusTargetsRequestedWindow(
      requestedWindowID: wid(2), requestedWindowIsNativelyFocused: true, cancellingFocusTargetWindowID: nil))
    #expect(!cancelledFocusTargetsRequestedWindow(
      requestedWindowID: wid(2), requestedWindowIsNativelyFocused: false, cancellingFocusTargetWindowID: wid(3)))
    #expect(cancelledFocusTargetsRequestedWindow(
      requestedWindowID: wid(2), requestedWindowIsNativelyFocused: false,
      cancellingFocusTargetWindowID: nil, commandCapturedAfterRequest: true),
      "The next key press of a burst supersedes the focus it cancelled")
  }

  @Test(arguments: [
    (4, "web", true, WorkspaceID(rawValue: "dev")),
    (3, "web", true, nil),
    (4, "dev", true, nil),
    (4, "web", false, nil),
  ] as [(UInt64, String, Bool, WorkspaceID?)])
  func workspaceFocusCancellationRestoresPreviousWorkspaceOnlyWhenCurrent(
    gen: UInt64, activeWS: String, restoresPrev: Bool, fallback: WorkspaceID?
  ) {
    #expect(workspaceFocusCancellationFallback(
      cancelledBeforeMutation: true, requestGeneration: gen, currentGeneration: 4,
      requestedWorkspaceID: WorkspaceID(rawValue: "web"), activeWorkspaceID: WorkspaceID(rawValue: activeWS),
      previousWorkspaceID: WorkspaceID(rawValue: "dev"), requestedWindowID: wid(2), selectedWindowID: wid(2),
      restoresPreviousWorkspace: restoresPrev) == fallback)
  }

  @Test
  func pendingWorkspaceFocusRefreshRequiresSameMonitorWorkspaceAndSelection() {
    let ws = WorkspaceID(rawValue: "web")
    for (cmdMon, sel, expected) in [(mid(1), wid(2), true), (mid(2), wid(2), false), (mid(1), wid(3), false)] {
      #expect(pendingWorkspaceFocusIsPreserved(
        pendingMonitorID: mid(1), commandMonitorID: cmdMon, requestedWorkspaceID: ws,
        activeWorkspaceID: ws, requestedWindowID: wid(2), selectedWindowID: sel) == expected)
    }
  }

  @Test
  func acceptedNativeSelectionCarriesCursorWarpGuard() {
    let cases: [(Bool, Bool, Bool, Double?, Double?)] = [
      (true, true, true, 12, 12), (true, true, false, 12, nil), (false, true, true, 12, nil),
      (true, false, true, 12, nil), (true, true, true, nil, nil),
    ]
    for (mff, accepted, kbd, ts, expected) in cases {
      #expect(nativeFocusCursorWarpTimestamp(
        mouseFollowsFocus: mff, nativeFocusAccepted: accepted,
        keyboardFocusIntentCurrent: kbd, keyboardFocusIntentTimestamp: ts) == expected)
    }
  }

  @Test
  func selectedRemovalKeepsFocusLocalUntilNewerInput() throws {
    var fixture = try makeRemovalFixture()
    let guardToken = try removeSelectedWindow(keeping: [fixture.localFallback, fixture.external], from: &fixture)
    func decision(nativeFocus: Window?, ts: Double) -> WindowRemovalFocusDecision {
      windowRemovalFocusDecision(
        guard: guardToken, nativeFocusedWindowID: nativeFocus?.id, nativeFocusChanged: nativeFocus != nil,
        latestUserInputTimestamp: ts, state: fixture.state)
    }
    #expect(decision(nativeFocus: fixture.external, ts: 10) == .preserve(localFallback: fixture.localFallback.id),
      "automatic external focus cannot take the workspace")
    #expect(decision(nativeFocus: fixture.external, ts: 11) == .accept, "input after the removal accepts external focus")
    #expect(windowRemovalFocusGuard(
      previousMonitorID: monitorID, previousWorkspaceID: fixture.devWorkspace,
      previousSelectedWindowID: fixture.selected.id, removedWindowIDs: [fixture.selected.id],
      userInputAfterWindowTopology: true, latestUserInputTimestamp: 11) == nil)
    #expect(decision(nativeFocus: fixture.localFallback, ts: 10) == .accept)
    let delayed = decision(nativeFocus: nil, ts: 10)
    #expect(guardedWindowRemovalFocusAction(decision: delayed, focusGuard: guardToken, newlyCreated: true)
      == GuardedWindowRemovalFocusAction(windowID: fixture.localFallback.id, monitorID: monitorID, inputTimestamp: 10),
      "the delayed fallback carries its monitor for viewport alignment")
    #expect(guardedWindowRemovalFocusAction(decision: delayed, focusGuard: guardToken, newlyCreated: false) == nil)
  }

  @Test
  func consecutiveSameApplicationClosuresRetargetLatestFallback() throws {
    let wsID = WorkspaceID(rawValue: "dev")
    let config = Config(workspaces: WorkspacesConfig(names: [wsID.rawValue]))
    var state = makeSingleMonitorState(monitorID, config: config)
    let windows = (1...3 as ClosedRange<UInt64>).map {
      testWindow($0, appID: "terminal", title: "Terminal \($0)", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: monitorID)
    }
    for w in windows { try discoverWindow(w, decision: RuleDecision(), state: &state) }
    focusWindow(windows[0].id, state: &state)
    reconcileWindows(Array(windows.dropFirst()), config: config, state: &state)
    let firstFallback = try #require(state.selectedWindowID(on: monitorID))
    let firstGuard = try #require(windowRemovalFocusGuard(
      previousMonitorID: monitorID, previousWorkspaceID: wsID, previousSelectedWindowID: windows[0].id,
      removedWindowIDs: [windows[0].id], userInputAfterWindowTopology: false, latestUserInputTimestamp: 10))
    let finalWindow = try #require(windows.dropFirst().first { $0.id != firstFallback })
    reconcileWindows([finalWindow], config: config, state: &state)
    let secondGuard = try #require(windowRemovalFocusGuard(
      previousMonitorID: monitorID, previousWorkspaceID: wsID, previousSelectedWindowID: firstFallback,
      removedWindowIDs: [firstFallback], userInputAfterWindowTopology: false, latestUserInputTimestamp: 10))
    let secondDecision = windowRemovalFocusDecision(
      guard: secondGuard, nativeFocusedWindowID: nil, nativeFocusChanged: false, latestUserInputTimestamp: 10, state: state)
    #expect(guardedWindowRemovalFocusAction(decision: secondDecision, focusGuard: secondGuard, newlyCreated: true)
      == GuardedWindowRemovalFocusAction(windowID: finalWindow.id, monitorID: monitorID, inputTimestamp: 10))
    #expect(firstGuard.monitorID == secondGuard.monitorID)
  }

  @Test
  func nonSelectedRemovalDoesNotCreateFocusGuard() throws {
    let fixture = try makeRemovalFixture()
    #expect(windowRemovalFocusGuard(
      previousMonitorID: monitorID, previousWorkspaceID: fixture.devWorkspace,
      previousSelectedWindowID: fixture.selected.id, removedWindowIDs: [fixture.localFallback.id],
      userInputAfterWindowTopology: false, latestUserInputTimestamp: 10) == nil)
  }

  @Test
  func emptyWorkspaceStaysActiveWithoutInventingFallback() throws {
    var fixture = try makeRemovalFixture()
    let guardToken = try removeSelectedWindow(
      keeping: [fixture.external], removedWindowIDs: [fixture.selected.id, fixture.localFallback.id], from: &fixture)
    #expect(windowRemovalFocusDecision(
      guard: guardToken, nativeFocusedWindowID: fixture.external.id, nativeFocusChanged: true,
      latestUserInputTimestamp: 10, state: fixture.state) == .preserve(localFallback: nil))
    #expect(fixture.state.monitors[0].activeWorkspace == fixture.devWorkspace)
  }

  @Test(arguments: [(2, UInt64(2), 0.0, 0.0), (4, UInt64(3), 0.5, 0.5), (4, UInt64(4), 0.0, 1.0)])
  func nativeFocusKeepsVisibleColumnsAndClampsToStripEnd(
    windowCount: Int, focusedWindow: UInt64, scrollOffset: Double, expectedOffset: Double
  ) throws {
    var state = try makeState(windowCount: windowCount)
    setColumnWidths(.fraction(0.5), state: &state)
    focusWindow(wid(focusedWindow), state: &state)
    state.monitors[0].workspaces[0].scrollOffset = scrollOffset
    synchronizeScrollOffsets(state: &state, viewports: [monitorID: viewport])
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == expectedOffset)
  }

  @Test(arguments: [
    (CenterFocusedColumn.always, UInt64(2), 0.25),
    (CenterFocusedColumn.always, UInt64(3), 0.75),
    (CenterFocusedColumn.never, UInt64(3), 0.5),
    (CenterFocusedColumn.onOverflow, UInt64(2), 0.0),
    (CenterFocusedColumn.onOverflow, UInt64(3), 0.75),
  ])
  func nativeAndShortcutFocusRespectConfiguredScroll(
    centering: CenterFocusedColumn, focusedWindow: UInt64, expectedOffset: Double
  ) throws {
    var native = try makeState(windowCount: 4, config: Config(layout: LayoutConfig(centerFocusedColumn: centering, gaps: 0)))
    setColumnWidths(.fraction(0.5), state: &native)
    let vps = [monitorID: viewport]
    focusWindow(wid(1), state: &native)
    synchronizeScrollOffsets(state: &native, viewports: vps)
    native.monitors[0].workspaces[0].scrollOffset = 0
    native.monitors[0].workspaces[0].targetScrollOffset = 0
    var shortcut = native
    for _ in 1..<focusedWindow { try reduce(.focusColumn(.right), on: monitorID, state: &shortcut) }
    synchronizeScrollOffsets(state: &shortcut, viewports: vps)
    focusWindow(wid(focusedWindow), state: &native)
    synchronizeScrollOffsets(state: &native, viewports: vps)
    #expect(shortcut.monitors[0].workspaces[0].targetScrollOffset == expectedOffset)
    #expect(native.monitors[0].workspaces[0].targetScrollOffset == expectedOffset)
    #expect(native.monitors[0].workspaces[0].focusedColumn == Int(focusedWindow - 1))
    #expect(shortcut.monitors[0].workspaces[0].focusedColumn == Int(focusedWindow - 1))
  }

  @Test
  func onOverflowDecisionHoldsUntilSelectionChanges() throws {
    var state = try makeState(windowCount: 4, config: Config(layout: LayoutConfig(centerFocusedColumn: .onOverflow, gaps: 0)))
    setColumnWidths(.fraction(0.5), state: &state)
    let vps = [monitorID: viewport]
    focusWindow(wid(1), state: &state)
    synchronizeScrollOffsets(state: &state, viewports: vps)
    state.monitors[0].workspaces[0].scrollOffset = 0
    var targets: [Double] = []
    func settle() {
      synchronizeScrollOffsets(state: &state, viewports: vps)
      state.monitors[0].workspaces[0].scrollOffset = state.monitors[0].workspaces[0].targetScrollOffset
      targets.append(state.monitors[0].workspaces[0].targetScrollOffset)
    }
    try reduce(.focusColumn(.right), on: monitorID, state: &state); settle()
    try reduce(.focusColumn(.right), on: monitorID, state: &state); settle()
    focusWindow(wid(3), state: &state); settle()
    focusWindow(wid(1), state: &state); settle()
    focusWindow(wid(3), state: &state); settle()
    state.monitors[0].workspaces[0].scrollOffset = 0.5; settle()
    focusWindow(wid(1), state: &state); settle()
    focusWindow(wid(2), state: &state); settle()
    try reduce(.moveColumn(.right), on: monitorID, state: &state); settle()
    #expect(targets == [0, 0.5, 0.5, 0, 0.75, 0.75, 0, 0, 0.5])
    #expect(state.monitors[0].workspaces[0].scrollFocus == ScrollFocus(windowID: wid(2), centered: false))
  }

  private func mutationReady(
    changed: Bool = false, ended: Bool = false, mouseDown: Bool = false,
    deferredPending: Bool? = nil, deferredReady: Bool? = nil, mouseRelease: Bool = false,
    keyboard: Bool = false, suppressed: Bool = false,
    appActivation: Double? = nil, latestCommand: Double = 0
  ) -> Bool {
    nativeFocusMutationIsReady(
      nativeFocusChanged: changed, mouseInteractionEnded: ended, leftMouseButtonDown: mouseDown,
      deferredMouseFocusPending: deferredPending, deferredMouseFocusReady: deferredReady,
      mouseReleaseFocusIntentCurrent: mouseRelease, keyboardFocusIntentCurrent: keyboard,
      nativeFocusSuppressed: suppressed, applicationActivationTimestamp: appActivation,
      latestCommandInputTimestamp: latestCommand)
  }

  private func makeState(windowCount: Int = 2, config: Config = Config()) throws -> RuntimeState {
    try makeRuntimeState(
      windowCount: windowCount, monitorID: monitorID, config: config,
      appID: { "app-\($0)" }, windowFrame: Rect(x: 0, y: 0, width: 800, height: 700))
  }

  private struct RemovalFixture {
    var state: RuntimeState
    let config: Config
    let devWorkspace: WorkspaceID
    let selected: Window
    let localFallback: Window
    let external: Window
  }

  private func makeRemovalFixture() throws -> RemovalFixture {
    let dev = WorkspaceID(rawValue: "dev"), web = WorkspaceID(rawValue: "web")
    let config = Config(workspaces: WorkspacesConfig(names: ["dev", "web"]))
    var state = makeSingleMonitorState(monitorID, config: config)
    let frame = Rect(x: 0, y: 0, width: 800, height: 700)
    let selected = testWindow(1, appID: "selected", title: "Selected", frame: frame, monitorID: monitorID)
    let fallback = testWindow(2, appID: "fallback", title: "Fallback", frame: frame, monitorID: monitorID)
    let external = testWindow(3, appID: "external", title: "External", frame: frame, monitorID: monitorID)
    try discoverWindow(selected, decision: RuleDecision(), state: &state)
    try discoverWindow(fallback, decision: RuleDecision(), state: &state)
    try discoverWindow(external, decision: RuleDecision(workspace: web), state: &state)
    focusWindow(selected.id, state: &state)
    return RemovalFixture(state: state, config: config, devWorkspace: dev, selected: selected, localFallback: fallback, external: external)
  }

  private func removeSelectedWindow(
    keeping windows: [Window], removedWindowIDs: Set<WindowID>? = nil, from fixture: inout RemovalFixture
  ) throws -> WindowRemovalFocusGuard {
    reconcileWindows(windows, config: fixture.config, state: &fixture.state)
    return try #require(windowRemovalFocusGuard(
      previousMonitorID: monitorID, previousWorkspaceID: fixture.devWorkspace,
      previousSelectedWindowID: fixture.selected.id, removedWindowIDs: removedWindowIDs ?? [fixture.selected.id],
      userInputAfterWindowTopology: false, latestUserInputTimestamp: 10))
  }

  private func setColumnWidths(_ width: ColumnWidth, state: inout RuntimeState) {
    for i in state.monitors[0].workspaces[0].columns.indices { state.monitors[0].workspaces[0].columns[i].width = width }
  }
}
