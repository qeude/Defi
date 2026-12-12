import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct PointerFocusTests {
  private let monitorID = mid(1)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 800)
  private var vp: [MonitorID: Rect] { [monitorID: viewport] }

  @Test
  func pointerFocusRecoveryAndGuardTimestamp() {
    for managed in [false, true] {
      #expect(pointerFocusRecoveryWindowID(
        pointerWindowIsManaged: managed, pointerWindowIsReady: false,
        targetAccepted: false, logicalFocusWindowID: wid(1)) == wid(1))
    }
    #expect(pointerFocusRecoveryTargetAfterCancellation(cancellationSucceeded: false, logicalFocusWindowID: wid(1)) == wid(1))
    #expect(pointerFocusRecoveryTargetAfterCancellation(cancellationSucceeded: true, logicalFocusWindowID: wid(1)) == nil)
    #expect(pointerFocusGuardTimestamp(pointerTimestamp: 12, targetAccepted: false) == nil)
    #expect(pointerFocusGuardTimestamp(pointerTimestamp: 12, targetAccepted: true) == 12)
  }

  @Test(arguments: [false, true])
  func pointerFocusChangesVisibleSelectionWithoutScrolling(sameProcess: Bool) throws {
    var state = try makeState(columnWidths: [0.4, 0.4])
    if sameProcess {
      for id in [wid(1), wid(2)] { state.windows[id]?.appID = "same.app"; state.windows[id]?.processID = 42 }
    }
    let originalOffset = state.monitors[0].workspaces[0].targetScrollOffset
    let original = state
    #expect(pointerFocusMonitor(wid(2), activeMonitorID: monitorID, state: state, viewports: vp, maximumScrollAmount: 0) == monitorID)
    #expect(state == original, "the preview does not mutate the selection")
    #expect(focusPointer(2, state: &state, maxScroll: 0) == monitorID)
    #expect(state.selectedWindowID(on: monitorID) == wid(2))
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == originalOffset)
  }

  @Test(arguments: [0.0, 4.0, 8.0, 12.0])
  func halfWidthPointerFocusNeverMovesTheStrip(gaps: Double) throws {
    var state = try makeState(columnWidths: [0.8, 0.5, 0.5], gaps: gaps)
    state.monitors[0].workspaces[0].columns = [
      Column(window: wid(1), width: .fraction(0.8)),
      Column(window: wid(2), width: .fraction(0.5)),
      Column(window: wid(3), width: .fraction(0.5)),
    ]
    for id in [wid(2), wid(3)] { state.windows[id]?.appID = "same.app"; state.windows[id]?.processID = 42 }
    _ = focusWindow(wid(2), state: &state)
    let originalOffset = focusedColumnLeftScrollOffset(
      workspace: state.monitors[0].workspaces[0], viewport: viewport,
      windows: Array(state.windows.values), settings: state.layout)
    state.monitors[0].workspaces[0].scrollOffset = originalOffset
    state.monitors[0].workspaces[0].targetScrollOffset = originalOffset
    let originalFrames = layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport)
    for target: UInt64 in [3, 2, 3, 2] {
      #expect(focusPointer(target, state: &state, maxScroll: 0) == monitorID)
      #expect(state.monitors[0].workspaces[0].targetScrollOffset == originalOffset)
      state.monitors[0].workspaces[0].scrollOffset = state.monitors[0].workspaces[0].targetScrollOffset
      #expect(layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport) == originalFrames)
    }
  }

  @Test
  func pointerFocusStillRejectsClippedContent() throws {
    var state = try makeState(columnWidths: [0.5, 0.51, 0.5], gaps: 0)
    state.monitors[0].workspaces[0].columns = [
      Column(window: wid(1), width: .fraction(0.5)),
      Column(window: wid(2), width: .fraction(0.51)),
      Column(window: wid(3), width: .fraction(0.5)),
    ]
    #expect(pointerFocusMonitor(wid(2), activeMonitorID: monitorID, state: state, viewports: vp, maximumScrollAmount: 0) == nil)
  }

  @Test
  func pointerFocusRejectsCenteringThatWouldMoveVisibleStrip() throws {
    var state = try makeState(columnWidths: [0.4, 0.4, 0.4], centerFocusedColumn: .always)
    let original = state
    #expect(focusPointer(2, state: &state, maxScroll: 0) == nil && state == original)
  }

  @Test
  func pointerFocusFromAnEdgeColumnCenteredWithEdgeSpaceFollowsTheScrollLimit() throws {
    var state = try makeState(columnWidths: [0.4, 0.4], gaps: 0, centerFocusedColumn: .always)
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == -0.3)
    let original = state
    #expect(focusPointer(2, state: &state, maxScroll: 0.39) == nil && state == original)
    #expect(focusPointer(2, state: &state, maxScroll: 0.4) == monitorID)
  }

  @Test
  func modalBlocksPointerFocusBehindItButAllowsDescendants() throws {
    var state = try makeState(columnWidths: [0.3, 0.3, 0.3])
    for id in [wid(1), wid(2), wid(3)] { state.windows[id]?.appID = "app" }
    state.windows[wid(2)]?.isModal = true
    state.windows[wid(2)]?.transientOwnerID = wid(1)
    state.windows[wid(3)]?.transientOwnerID = wid(2)
    #expect(!modalAllowsPointerFocus(wid(1), state: state))
    #expect(modalAllowsPointerFocus(wid(2), state: state) && modalAllowsPointerFocus(wid(3), state: state))
  }

  @Test
  func selectedNonmodalTransientHoldsPointerFocus() throws {
    var state = try makeState(columnWidths: [0.3, 0.3, 0.3])
    state.windows[wid(1)]?.appID = "browser"
    state.windows[wid(2)]?.appID = "browser"
    state.windows[wid(2)]?.transientOwnerID = wid(1)
    state.windows[wid(3)]?.appID = "other-app"
    _ = focusWindow(wid(2), state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(2) && state.windows[wid(2)]?.transientOwnerID == wid(1))
    #expect(state.location(containing: wid(3)) != nil && state.windows[wid(2)]?.isModal == false)
    let original = state
    #expect(focusPointer(1, state: &state) == nil && focusPointer(3, state: &state) == nil && state == original)
  }

  @Test(arguments: [FloatingOrigin.automatic, .configured, .user], [
    ("AXWindow", "AXStandardWindow", "", true),
    ("AXWindow", "AXStandardWindow", "Mini player", false),
    ("AXWindow", "AXDialog", "Dialog", true),
    ("AXWindow", "AXSystemDialog", "System dialog", true),
    ("AXWindow", "AXFloatingWindow", "", false),
    ("AXWindow", "AXFloatingWindow", "Tools", false),
    ("AXWindow", "AXSystemFloatingWindow", "", false),
    ("AXSheet", "", "", false),
    ("AXWindow", "", "", false),
  ])
  func selectedOwnerlessFloatingWindowProtectsAutomaticPopup(
    origin: FloatingOrigin, metadata: (role: String, subrole: String, title: String, popup: Bool)
  ) throws {
    var state = try makeState(columnWidths: [0.3, 0.3])
    let owner = try #require(state.windows[wid(1)])
    try discoverWindow(
      testWindow(
        3, appID: owner.appID, title: metadata.title, frame: Rect(x: 100, y: 100, width: 480, height: 632),
        role: metadata.role, subrole: metadata.subrole, monitorID: monitorID, floating: true, floatingOrigin: origin),
      decision: RuleDecision(), state: &state)
    for target: UInt64 in [1, 2] {
      _ = focusWindow(wid(3), state: &state)
      let original = state
      #expect(focusPointer(target, state: &state) == (origin == .automatic && metadata.popup ? nil : monitorID))
      if origin == .automatic && metadata.popup { #expect(state == original) }
    }
    _ = focusWindow(wid(1), state: &state)
    #expect(focusPointer(2, state: &state) == monitorID)
  }

  @Test
  func modalBlockingScopesByDocumentProcessAndMonitor() throws {
    var docState = try makeState(columnWidths: [0.25, 0.25, 0.25, 0.25])
    for id in [wid(1), wid(2), wid(4)] { docState.windows[id]?.appID = "app" }
    docState.windows[wid(2)]?.isModal = true
    docState.windows[wid(2)]?.transientOwnerID = wid(1)
    #expect(modalAllowsPointerFocus(wid(4), state: docState))

    var ownerless = try makeState(columnWidths: [0.5, 0.5])
    ownerless.windows[wid(1)]?.appID = "app"
    ownerless.windows[wid(1)]?.isModal = true
    ownerless.windows[wid(2)]?.appID = "app"
    #expect(!modalAllowsPointerFocus(wid(2), state: ownerless) && modalAllowsPointerFocus(wid(1), state: ownerless))

    var otherPID = ownerless
    otherPID.windows[wid(1)]?.processID = 100
    otherPID.windows[wid(2)]?.processID = 200
    #expect(modalAllowsPointerFocus(wid(2), state: otherPID))

    var acrossMonitors = ownerless
    acrossMonitors.monitors[0].workspaces[0].columns.removeLast()
    acrossMonitors.attachMonitor(mid(2))
    acrossMonitors.monitors[1].workspaces[0].columns = [Column(window: wid(2), width: .fraction(0.5))]
    acrossMonitors.windows[wid(2)]?.monitorID = mid(2)
    #expect(!modalAllowsPointerFocus(wid(2), state: acrossMonitors))
  }

  @Test
  func pointerFocusFromTransitOverDocumentKeepsFocusedModal() throws {
    var state = try makeState(columnWidths: [0.5, 0.5])
    state.windows[wid(1)]?.appID = "editor"
    state.windows[wid(2)]?.appID = "com.apple.finder"
    state.windows[wid(2)]?.isModal = true
    _ = focusWindow(wid(2), state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(2))
    #expect(!modalAllowsPointerFocus(wid(1), state: state) && modalAllowsPointerFocus(wid(2), state: state))
    let original = state
    #expect(focusPointer(1, state: &state, maxScroll: 0) == nil && state == original)
  }

  @Test
  func alreadySelectedPointerTargetCanRestoreNativeFocus() throws {
    var state = try makeState(columnWidths: [0.4, 0.4])
    let original = state
    #expect(focusPointer(1, state: &state) == nil, "repeated pointer focus does nothing")
    #expect(focusWindowFromPointer(
      wid(1), activeMonitorID: monitorID, state: &state, viewports: vp, acceptsAlreadySelectedWindow: true) == monitorID)
    #expect(state == original)
  }

  @Test
  func pointerFocusHonorsViewportFractionScrollLimit() throws {
    let original = try makeState(columnWidths: [0.5, 0.5, 0.5])
    var unrestricted = original
    #expect(focusPointer(3, state: &unrestricted) == monitorID)
    #expect(unrestricted.selectedWindowID(on: monitorID) == wid(3))
    #expect(unrestricted.monitors[0].workspaces[0].targetScrollOffset > original.monitors[0].workspaces[0].targetScrollOffset)
    let required = abs(
      unrestricted.monitors[0].workspaces[0].targetScrollOffset - original.monitors[0].workspaces[0].targetScrollOffset)
    var rejected = original
    #expect(focusPointer(3, state: &rejected, maxScroll: required / 2) == nil && rejected == original)
    var accepted = original
    #expect(focusPointer(3, state: &accepted, maxScroll: required) == monitorID)
  }

  @Test
  func displayChangeRequeueKeepsPointerInputGuard() {
    #expect(pointerDisplacedFocusInputTimestamp(commandInputTimestamp: 12, pointerInputTimestamp: 18) == 18)
    #expect(pointerDisplacedFocusInputTimestamp(commandInputTimestamp: 18, pointerInputTimestamp: 12) == 18)
  }

  @Test(arguments: [
    (42, 4, 12.0, true), (43, 4, 12.0, false), (42, 4, 13.0, false), (42, 5, 12.0, false),
  ] as [(UInt64, UInt64, Double, Bool)])
  func pendingPointerFocusRequiresSameWindowAndNoNewerInput(
    underPointer: UInt64, currentGen: UInt64, latestInput: Double, expected: Bool
  ) {
    #expect(pointerFocusRetryIsCurrent(
      pendingWindowID: wid(42), windowUnderPointerID: wid(underPointer), requestGeneration: 4,
      currentGeneration: currentGen, pointerTimestamp: 12, latestUserInputTimestamp: latestInput) == expected)
  }

  @Test
  func keyboardFocusWarpsOnlyWhenMouseFollowsAndAlwaysKeepsAnInputGuard() {
    #expect(keyboardCursorWarpTimestamp(mouseFollowsFocus: true, capturedInputTimestamp: 12) == 12)
    #expect(keyboardCursorWarpTimestamp(mouseFollowsFocus: true, capturedInputTimestamp: nil) == nil)
    #expect(keyboardCursorWarpTimestamp(mouseFollowsFocus: false, capturedInputTimestamp: 12) == nil)
    #expect(commandFocusInputTimestamp(capturedInputTimestamp: 12, commandHandledAt: 14) == 12)
    #expect(commandFocusInputTimestamp(capturedInputTimestamp: nil, commandHandledAt: 14) == 14)
  }

  @Test
  func pointerFocusIntentYieldsOnlyToNewerInputOrTransition() {
    #expect(!pointerFocusRequestIsCurrent(requestGeneration: 4, currentGeneration: 5, pointerTimestamp: 12,
      latestUserInputTimestamp: 12), "a newer pointer transition invalidates without general input")
    #expect(!pointerFocusIntentIsCurrent(pointerTimestamp: 12, latestUserInputTimestamp: 10, latestPointerMotionTimestamp: 13))
    #expect(pointerFocusIntentIsCurrent(pointerTimestamp: 12, latestUserInputTimestamp: 10, latestPointerMotionTimestamp: 12))
    #expect(pointerFocusIntentIsCurrent(pointerTimestamp: 12, latestUserInputTimestamp: 12))
    #expect(!pointerFocusIntentIsCurrent(pointerTimestamp: 12, latestUserInputTimestamp: 13))
    #expect(cancelledPointerFocusShouldRearm(pointerTimestamp: 12, latestUserInputTimestamp: 12))
    #expect(!cancelledPointerFocusShouldRearm(pointerTimestamp: 12, latestUserInputTimestamp: 13),
      "a stale cancellation does not rearm the transition")
  }

  @Test
  func commandFocusPreservationRetriesAndMonitorReadiness() {
    for (pending, submitted, expected) in [
      (wid(42), nil, true), (nil, wid(42), true), (wid(43), nil, false), (nil, wid(43), false), (nil, nil, false),
    ] as [(WindowID?, WindowID?, Bool)] {
      #expect(commandFocusIsPreserved(pendingWindowID: pending, submittedWindowID: submitted, selectedWindowID: wid(42)) == expected)
    }
    #expect(nextPointerFocusRetryCount(currentRetryCount: 0, maximumRetryCount: 1, intentCurrent: true) == 1)
    #expect(nextPointerFocusRetryCount(currentRetryCount: 1, maximumRetryCount: 1, intentCurrent: true) == nil)
    #expect(nextPointerFocusRetryCount(currentRetryCount: 0, maximumRetryCount: 1, intentCurrent: false) == nil)
    #expect(!focusMonitorIsReady(targetMonitorID: monitorID, pendingFrameMonitorIDs: [monitorID]))
    #expect(focusMonitorIsReady(targetMonitorID: monitorID, pendingFrameMonitorIDs: [mid(2)]))
  }

  private func focusPointer(_ rawID: UInt64, state: inout RuntimeState, maxScroll: Double? = nil) -> MonitorID? {
    focusWindowFromPointer(wid(rawID), activeMonitorID: monitorID, state: &state, viewports: vp, maximumScrollAmount: maxScroll)
  }

  private func makeState(
    columnWidths: [Double], gaps: Double = 8, centerFocusedColumn: CenterFocusedColumn = .never
  ) throws -> RuntimeState {
    let config = Config(layout: LayoutConfig(centerFocusedColumn: centerFocusedColumn, gaps: gaps))
    var state = makeSingleMonitorState(monitorID, config: config)
    for (index, width) in columnWidths.enumerated() {
      try discoverWindow(
        testWindow(UInt64(index + 1), appID: "app-\(index + 1)", frame: viewport, monitorID: monitorID),
        decision: RuleDecision(), state: &state)
      state.monitors[0].workspaces[0].columns[index].width = .fraction(width)
    }
    _ = focusWindow(wid(1), state: &state)
    synchronizeScrollOffsets(state: &state, viewports: vp)
    return state
  }
}
