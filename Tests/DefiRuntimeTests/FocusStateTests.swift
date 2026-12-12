import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct FocusStateTests {
  private let monitor = mid(1)
  private let first = WorkspaceID(rawValue: "first")
  private let second = WorkspaceID(rawValue: "second")
  private let a = wid(1), b = wid(2), c = wid(3)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 800)

  @Test(arguments: [UInt64(10), 11])
  func pendingFocusCannotSupersedeANewerMonitorCommand(currentGeneration: UInt64) {
    var focus = FocusState()
    let newer = command(windowID: c, generation: currentGeneration)
    let submission = focus.submitCommand(newer)
    let oldCmd = command(), oldWS = wsRequest(first, prev: second, window: b)
    focus.queueCommand(oldCmd)
    focus.queueWorkspace(oldWS)
    focus.discardSupersededPendingFocus(commandGeneration: currentGeneration)
    #expect(focus.pendingAnimatedFocus == (currentGeneration == 10 ? oldCmd : nil))
    #expect(focus.pendingWorkspaceFocus == (currentGeneration == 10 ? oldWS : nil))
    #expect(focus.commandCompletionIsCurrent(newer, submission: submission))
  }

  @Test
  func refreshedDeferredFocusRejectsTheOlderNativeCompletion() throws {
    var state = makeState(), focus = FocusState()

    let oldCmd = command()
    let oldCmdSub = focus.submitCommand(oldCmd)
    focus.cancelSubmittedCommand()
    let refreshedCmd = command(timestamp: 11)
    focus.queueCommand(refreshedCmd)
    let curCmdSub = focus.submitCommand(refreshedCmd)
    #expect(completeCmd(&focus, oldCmd, oldCmdSub, .cancelledAfterInputMutation, state: &state) == .stale)
    #expect(focus.commandCompletionIsCurrent(refreshedCmd, submission: curCmdSub))

    let oldWS = wsRequest(first, prev: nil, window: b, restores: false)
    let oldWSSub = focus.submitWorkspace(oldWS)
    focus.cancelSubmittedWorkspace()
    let refreshedWS = wsRequest(first, prev: nil, window: b, restores: false, timestamp: 11)
    focus.queueWorkspace(refreshedWS)
    let curWSSub = focus.submitWorkspace(refreshedWS)
    #expect(completeWS(&focus, oldWS, oldWSSub, .cancelledAfterInputMutation, state: &state) == .stale)
    #expect(focus.workspaceCompletionIsCurrent(refreshedWS, submission: curWSSub))
  }

  @Test(arguments: [false, true])
  func workspaceRoundTripRejectsOldCompletionForTheSameTarget(newestCompletesFirst: Bool) throws {
    var state = makeState(), focus = FocusState()
    var requests: [(PendingWorkspaceFocus, FocusSubmissionID)] = []
    for (offset, target) in [second, first, second].enumerated() {
      let prev = state.monitors[0].activeWorkspace
      try reduce(.switchWorkspace(target), on: monitor, state: &state)
      let req = wsRequest(
        target, prev: prev, window: try #require(state.selectedWindowID(on: monitor)),
        gen: UInt64(10 + offset), timestamp: Double(10 + offset))
      requests.append((req, focus.submitWorkspace(req)))
    }
    let newest = try #require(requests.last), expectedState = state
    if newestCompletesFirst {
      #expect(completeWS(&focus, newest.0, newest.1, .completed, gen: 12, state: &state) == .settled)
    }
    let expectedFocus = focus
    for (req, sub) in requests.dropLast().reversed() {
      #expect(completeWS(&focus, req, sub, .failedAfterMutation, gen: 12, state: &state) == .stale)
      #expect(state == expectedState && focus == expectedFocus)
    }
    if !newestCompletesFirst {
      #expect(completeWS(&focus, newest.0, newest.1, .completed, gen: 12, state: &state) == .settled)
    }
    #expect(state.monitors[0].activeWorkspace == second && state.selectedWindowID(on: monitor) == c)
    #expect(focus.pendingWorkspaceFocus == nil)
  }

  @Test func delayedParkedFramesCannotReorderOrReactivateThePreviousWorkspace() throws {
    var state = makeState()
    let config = Config(workspaces: WorkspacesConfig(names: ["first", "second"], defaultName: "first"))
    let expectedLayout = layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport)
    try reduce(.switchWorkspace(second), on: monitor, state: &state)
    let expectedMonitors = state.monitors
    for observedX in [-10_000.0, 0, -10_000.0] {
      var snapshot = Array(state.windows.values).sorted { $0.id.rawValue > $1.id.rawValue }
      for i in snapshot.indices where snapshot[i].id != c { snapshot[i].frame.x = observedX; snapshot[i].frame.width = 320 }
      reconcileWindows(snapshot, config: config, viewports: [monitor: viewport], nativeFocusedWindowID: b, state: &state)
      #expect(state.monitors == expectedMonitors && state.selectedWindowID(on: monitor) == c)
    }
    try reduce(.switchWorkspace(first), on: monitor, state: &state)
    #expect(state.selectedWindowID(on: monitor) == b)
    #expect(layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport) == expectedLayout)
  }

  @Test(arguments: [
    NativeFocusResult.completed, .completedWithoutMutation, .frameSuperseded,
    .superseded, .supersededAfterMutation, .cancelled, .cancelledAfterMutation,
    .cancelledAfterInputMutation, .failed, .failedAfterMutation,
  ])
  func interruptionRejectsEveryLateResultWithoutRetiringNewFocus(result: NativeFocusResult) {
    var state = makeState(), focus = FocusState()
    let oldCmd = command(), cmdSub = focus.submitCommand(oldCmd)
    let oldWS = wsRequest(first, prev: second, window: b, warp: 10), wsSub = focus.submitWorkspace(oldWS)
    let oldPtr = PendingPointerFocus(windowID: a, generation: 0, timestamp: 20), ptrSub = focus.submitPointer(oldPtr)

    focus.interrupt()
    #expect(focus.pendingAnimatedFocus == nil && focus.pendingWorkspaceFocus == nil)
    #expect(focus.pendingPointerFocus == nil && focus.displacedPointerFocusRecovery == nil)
    _ = focusWindow(c, state: &state)

    let newSub = focus.submitCommand(oldCmd)
    let expectedState = state, expectedFocus = focus
    #expect(completeCmd(&focus, oldCmd, cmdSub, result, state: &state) == .stale)
    #expect(completeWS(&focus, oldWS, wsSub, result, state: &state) == .stale)
    #expect(completePointer(&focus, oldPtr, submission: ptrSub, result: result, state: &state) == .stale)
    #expect(state == expectedState && focus == expectedFocus)
    #expect(focus.commandCompletionIsCurrent(oldCmd, submission: newSub))
  }

  @Test func exhaustedFocusFailureKeepsRequestedSelection() throws {
    var state = makeState(), focus = FocusState()
    let req = command()
    let superseded = focus.submitCommand(req), sub = focus.submitCommand(req)
    #expect(completeCmd(&focus, req, superseded, .failedAfterMutation, state: &state) == .stale)
    #expect(completeCmd(&focus, req, sub, .failed, state: &state) == .settled)
    let retry = try #require(focus.pendingAnimatedFocus)
    #expect(retry.retryCount == 1)
    let retrySub = focus.submitCommand(retry)
    #expect(completeCmd(&focus, req, sub, .failedAfterMutation, state: &state) == .stale)
    #expect(focus.submittedCommandFocus == retry && state.selectedWindowID(on: monitor) == b)

    var attempt = retry, attemptSub = retrySub
    while true {
      #expect(completeCmd(&focus, attempt, attemptSub, .failedAfterMutation, state: &state) == .settled)
      #expect(state.selectedWindowID(on: monitor) == b)
      guard let next = focus.pendingAnimatedFocus else { break }
      #expect(next.retryCount == attempt.retryCount + 1)
      attempt = next; attemptSub = focus.submitCommand(next)
    }
    #expect(attempt.retryCount == 3)

    let cancelled = focus.submitCommand(req)
    #expect(completeCmd(&focus, req, cancelled, .cancelled, state: &state) == .selectionChanged(monitor))
    #expect(state.selectedWindowID(on: monitor) == a, "Newer human input still restores native focus's window")

    let obsolete = focus.submitCommand(req)
    let newer = command(windowID: a, generation: 11)
    focus.submitCommand(newer)
    let before = state
    #expect(completeCmd(&focus, req, obsolete, .cancelledAfterInputMutation, gen: 11, state: &state) == .stale)
    #expect(state == before && focus.submittedCommandFocus == newer)
  }

  @Test func workspaceRetryAndLateCompletionPreserveLatestRequest() throws {
    var state = makeState(); state.monitors[0].activeWorkspace = second
    var focus = FocusState()
    let req = wsRequest(second, prev: first, window: c)
    focus.queueWorkspace(req)
    var sub = focus.submitWorkspace(req)
    #expect(completeWS(&focus, req, sub, .frameSuperseded, state: &state) == .settled)
    #expect(focus.pendingWorkspaceFocus == req && focus.submittedWorkspaceFocusGeneration == nil)
    sub = focus.submitWorkspace(req)
    #expect(completeWS(&focus, req, sub, .failed, state: &state) == .settled)
    let retry = try #require(focus.pendingWorkspaceFocus), retrySub = focus.submitWorkspace(retry)
    #expect(completeWS(&focus, req, sub, .failed, state: &state) == .stale)
    #expect(completeWS(&focus, retry, retrySub, .failed, state: &state) == .selectionChanged(monitor))
    #expect(state.monitors[0].activeWorkspace == first)
  }

  @Test func failedPointerRetryRestoresDisplacedCommandAtLatestMonitor() throws {
    var state = makeState(), focus = FocusState()
    focus.submitCommand(command())
    let req = PendingPointerFocus(windowID: a, generation: 0, timestamp: 20)
    let sub = focus.submitPointer(req)
    focus.cancelSubmittedCommand()
    #expect(completePointer(&focus, req, submission: sub, state: &state) == .ignored(rearm: false))
    let retry = try #require(focus.pendingPointerFocus)
    #expect(retry.retryCount == 1)
    let retrySub = focus.submitPointer(retry)
    #expect(completePointer(&focus, retry, submission: retrySub, state: &state) == .resumeDisplaced)
    let restored = try #require(focus.pendingAnimatedFocus)
    #expect(restored.windowID == b && restored.focusInputTimestamp == 20 && restored.cursorWarpInputTimestamp == nil)
    #expect(focus.displacedPointerFocusRecovery == nil)

    let dest = mid(2)
    state.monitors[0] = Monitor(id: dest, workspaces: state.monitors[0].workspaces, activeWorkspace: state.monitors[0].activeWorkspace)
    state.windows[b]?.monitorID = dest
    focus.queueCommand(nil)
    focus.requeuePreservedFocusAfterMonitorRetention(command: restored, workspace: nil, displaced: nil, state: state)
    #expect(focus.pendingAnimatedFocus?.monitorID == dest && focus.pendingAnimatedFocus?.focusInputTimestamp == 20)
  }

  @Test func pointerCompletionCannotOvertakeNewerInputOrSelection() {
    var state = makeState(), focus = FocusState()
    let req = PendingPointerFocus(windowID: a, generation: 0, timestamp: 20)
    var sub = focus.submitPointer(req)
    #expect(completePointer(&focus, req, submission: sub, result: .completed, latestInput: 21, state: &state) == .ignored(rearm: true))
    #expect(state.selectedWindowID(on: monitor) == b)

    sub = focus.submitPointer(req)
    focus.invalidatePointer()
    let newer = PendingPointerFocus(windowID: a, generation: 1, timestamp: 22), newerSub = focus.submitPointer(newer)
    #expect(completePointer(&focus, req, submission: sub, result: .completed, state: &state) == .stale)
    #expect(focus.submittedPointerFocus == newer)
    #expect(completePointer(&focus, newer, submission: newerSub, result: .completed, latestInput: 22, state: &state) == .selectionChanged(monitor))
    #expect(state.selectedWindowID(on: monitor) == a)
  }

  @Test func identityReplacementRequeuesFocusAndRejectsOldCompletion() {
    var state = makeState(), focus = FocusState()
    let req = command(), sub = focus.submitCommand(req)
    let effects = focus.rebind(using: [b: wid(4)], workspaceWritePending: false)
    #expect(effects.command == wid(4) && focus.pendingAnimatedFocus?.windowID == wid(4))
    #expect(completeCmd(&focus, req, sub, .failedAfterMutation, state: &state) == .stale)
    #expect(state.selectedWindowID(on: monitor) == b)
  }

  @Test func pointerObservationWaitsForGeometryAndRechecksInput() throws {
    var focus = FocusState()
    let state = makeState(), vps = [monitor: viewport]
    func observe() -> PointerFocusIntentEffect {
      focus.observePointer(
        windowID: a, timestamp: 20, latestInputTimestamp: 20, ready: false, restoresNativeFocus: true,
        activeMonitorID: monitor, viewports: vps, input: InputConfig(focusFollowsMouse: true), state: state)
    }
    #expect(observe() == .changed(recoveringTo: b, request: nil))
    let pending = try #require(focus.pendingPointerFocus)
    #expect(focus.resumePointer(latestInputTimestamp: 20, ready: false, windowUnderPointerID: a) == .waiting)
    #expect(focus.pendingPointerFocus == pending)
    #expect(focus.resumePointer(latestInputTimestamp: 20, ready: true, windowUnderPointerID: a) == .ready(pending))
    #expect(focus.pendingPointerFocus == nil)
    focus.rearmPointer()
    _ = observe()
    #expect(focus.resumePointer(latestInputTimestamp: 21, ready: true, windowUnderPointerID: a) == .stale)
    #expect(focus.pendingPointerFocus == nil)
  }

  private func completeCmd(
    _ focus: inout FocusState, _ req: PendingAnimatedFocus, _ sub: FocusSubmissionID,
    _ result: NativeFocusResult, gen: UInt64 = 10, state: inout RuntimeState
  ) -> FocusCompletionEffect {
    focus.completeCommand(req, submission: sub, result: result, commandGeneration: gen, keepsRequestedWindow: false, state: &state)
  }

  private func completeWS(
    _ focus: inout FocusState, _ req: PendingWorkspaceFocus, _ sub: FocusSubmissionID,
    _ result: NativeFocusResult, gen: UInt64 = 10, state: inout RuntimeState
  ) -> FocusCompletionEffect {
    focus.completeWorkspace(req, submission: sub, result: result, commandGeneration: gen, keepsRequestedWindow: false, state: &state)
  }

  private func completePointer(
    _ focus: inout FocusState, _ req: PendingPointerFocus, submission: FocusSubmissionID,
    result: NativeFocusResult = .failed, latestInput: Double = 20, state: inout RuntimeState
  ) -> PointerFocusCompletionEffect {
    focus.completePointer(
      req, submission: submission, result: result, latestInputTimestamp: latestInput,
      windowUnderPointerID: a, commandGeneration: 10, activeMonitorID: monitor,
      viewports: [monitor: viewport], maximumScrollAmount: nil, acceptsAlreadySelectedWindow: true, state: &state)
  }

  private func command(windowID: WindowID? = nil, generation: UInt64 = 10, timestamp: Double = 10) -> PendingAnimatedFocus {
    PendingAnimatedFocus(
      windowID: windowID ?? b, previousSelectedWindowID: a, monitorID: monitor, sourceWorkspaceID: first,
      commandGeneration: generation, focusInputTimestamp: timestamp, cursorWarpInputTimestamp: 10)
  }

  private func wsRequest(
    _ requested: WorkspaceID, prev: WorkspaceID?, window: WindowID,
    restores: Bool = true, gen: UInt64 = 10, timestamp: Double = 10, warp: Double? = nil
  ) -> PendingWorkspaceFocus {
    PendingWorkspaceFocus(
      monitorID: monitor, requestedWorkspaceID: requested, previousWorkspaceID: prev, requestedWindowID: window,
      restoresPreviousWorkspaceOnCancellation: restores, commandGeneration: gen,
      focusInputTimestamp: timestamp, cursorWarpInputTimestamp: warp)
  }

  private func makeState() -> RuntimeState {
    var state = makeSingleMonitorState(
      monitor, config: Config(workspaces: WorkspacesConfig(names: ["first", "second"], defaultName: "first")))
    state.monitors[0].workspaces[0].columns = [Column(window: a, width: .fraction(0.5)), Column(window: b, width: .fraction(0.5))]
    state.monitors[0].workspaces[0].focusedColumn = 1
    state.monitors[0].workspaces[1].columns = [Column(window: c, width: .fraction(0.5))]
    for id in [a, b, c] {
      state.windows[id] = testWindow(id.rawValue, appID: "test", title: "test", frame: Rect(x: 0, y: 0, width: 500, height: 800), monitorID: monitor)
    }
    return state
  }
}
