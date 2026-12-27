import DefiConfig
import DefiModel
import Testing

@testable import DefiRuntime

struct TransientReconciliationTests {
  private let firstMonitor = mid(1), secondMonitor = mid(2)
  private let web = WorkspaceID(rawValue: "web")
  private let vps = [mid(1): Rect(x: 0, y: 0, width: 1_000, height: 800), mid(2): Rect(x: 1_000, y: 0, width: 2_000, height: 800)]

  @Test
  func ownerlessTransientDoesNotFollowAnotherInstanceOfTheSameApplication() throws {
    var state = makeSingleMonitorState(firstMonitor)
    try discoverWindow(
      testWindow(1, appID: "editor", title: "Other instance", frame: Rect(x: 0, y: 0, width: 600, height: 800), processID: 200, monitorID: firstMonitor),
      decision: RuleDecision(), state: &state)
    let transient = testWindow(
      2, appID: "editor", title: "Sheet", frame: Rect(x: 100, y: 100, width: 300, height: 200),
      processID: 100, isModal: true, monitorID: nil, floating: true, floatingOrigin: .automatic)
    #expect(transientPlacementLocation(for: transient, state: state) == nil)
  }

  @Test
  func movingTransientToWorkspaceMovesItsWholeOwnershipChain() throws {
    var state = makeSingleMonitorState(firstMonitor, config: Config(workspaces: WorkspacesConfig(names: ["dev", "web"])))
    let owner = testWindow(1, appID: "editor", title: "Document", frame: Rect(x: 0, y: 0, width: 600, height: 800), monitorID: firstMonitor)
    let transient = sheet(2, owner: owner.id, monitor: firstMonitor)
    try discoverWindow(owner, decision: RuleDecision(), state: &state)
    try discoverWindow(transient, decision: RuleDecision(), state: &state)
    _ = focusWindow(transient.id, state: &state)
    try reduce(.moveWindowToWorkspace(web), on: firstMonitor, state: &state)
    #expect(state.location(containing: owner.id)?.workspaceID == web)
    #expect(state.location(containing: transient.id)?.workspaceID == web && state.selectedWindowID(on: firstMonitor) == transient.id)
  }

  @Test
  func movingOwnerToWorkspacePreservesStackedForceTiledTransients() throws {
    var state = makeSingleMonitorState(firstMonitor, config: Config(workspaces: WorkspacesConfig(names: ["dev", "web"])))
    let transientIDs = [wid(2), wid(3)]
    let expectedCols = [
      Column(window: wid(1), width: .fraction(0.5)),
      Column(windows: transientIDs, focusedWindow: 1, width: .pixels(700), preMaximizedWidth: .pixels(400)),
    ]
    state.monitors[0].workspaces[0].columns = expectedCols
    state.windows[wid(1)] = testWindow(1, appID: "editor", title: "Owner", frame: Rect(x: 0, y: 0, width: 500, height: 800), monitorID: firstMonitor)
    for tID in transientIDs {
      state.windows[tID] = testWindow(
        tID.rawValue, appID: "editor", title: "Dialog", frame: Rect(x: 0, y: 0, width: 500, height: 400),
        transientOwnerID: wid(1), monitorID: firstMonitor, forceTiling: true)
    }
    try reduce(.sendWindowToWorkspace(web), on: firstMonitor, state: &state)
    #expect(state.monitors[0].workspaces[1].columns == expectedCols)
  }

  @Test
  func delayedOwnershipRebasesSuspendedTiledPlacement() throws {
    let config = Config(workspaces: WorkspacesConfig(names: ["dev", "web"], monitors: ["web": 2]))
    var state = makeTwoMonitorState(sourceID: firstMonitor, targetID: secondMonitor, config: config)
    var transient = sheet(1, owner: nil, monitor: firstMonitor)
    let owner = testWindow(2, appID: "editor", title: "Owner", frame: Rect(x: 1_000, y: 0, width: 600, height: 800), monitorID: secondMonitor)
    try discoverWindow(transient, decision: RuleDecision(), state: &state)
    try discoverWindow(owner, decision: RuleDecision(workspace: web), state: &state)
    state.suspendedTiledPlacements[transient.id] = SuspendedTiledPlacement(
      monitorID: firstMonitor, workspaceID: WorkspaceID(rawValue: "dev"),
      columnIndex: 1, windowIndex: 0, column: Column(window: transient.id, width: .pixels(500)))
    transient.transientOwnerID = owner.id
    _ = reconcileWindows([transient, owner], config: config, viewports: vps, state: &state)
    let placement = try #require(state.suspendedTiledPlacements[transient.id])
    #expect(placement.monitorID == secondMonitor && placement.workspaceID == web)
    #expect(placement.columnIndex == 1 && placement.column.width == .pixels(1_000))
  }

  @Test
  func delayedOwnershipPreservesForceTiledColumnWidths() throws {
    let config = Config()
    var state = makeTwoMonitorState(sourceID: firstMonitor, targetID: secondMonitor, config: config)
    var transient = testWindow(
      1, appID: "editor", title: "Dialog", frame: Rect(x: 0, y: 0, width: 700, height: 800),
      isModal: true, monitorID: firstMonitor, forceTiling: true)
    let owner = testWindow(2, appID: "editor", title: "Owner", frame: Rect(x: 1_000, y: 0, width: 600, height: 800), monitorID: secondMonitor)
    try discoverWindow(transient, decision: RuleDecision(), state: &state)
    try discoverWindow(owner, decision: RuleDecision(), state: &state)
    state.monitors[0].workspaces[0].columns[0].width = .pixels(700)
    state.monitors[0].workspaces[0].columns[0].preMaximizedWidth = .pixels(400)
    transient.transientOwnerID = owner.id
    _ = reconcileWindows([transient, owner], config: config, viewports: vps, state: &state)
    let col = try #require(state.monitors[1].workspaces[0].columns.first { $0.windows.contains(transient.id) })
    #expect(col.width == .pixels(1_400) && col.preMaximizedWidth == .pixels(800))
  }

  /// The owner has the highest ID, so it is placed last.
  @Test
  func newlyDiscoveredTransientChainConvergesRegardlessOfSnapshotOrder() {
    let config = Config()
    var state = makeTwoMonitorState(sourceID: firstMonitor, targetID: secondMonitor, config: config)
    let owner = testWindow(3, appID: "editor", title: "Owner", frame: Rect(x: 1_000, y: 0, width: 600, height: 800), monitorID: secondMonitor)
    let midSheet = sheet(2, owner: owner.id, monitor: firstMonitor)
    let child = sheet(1, owner: midSheet.id, monitor: firstMonitor, frame: Rect(x: 120, y: 120, width: 250, height: 180))
    #expect(reconcileWindows([child, midSheet, owner], config: config, state: &state) == [child.id, midSheet.id])
    #expect(state.location(containing: midSheet.id)?.monitorID == secondMonitor)
    #expect(state.location(containing: child.id)?.monitorID == secondMonitor)
  }

  @Test
  func delayedOwnershipRelocatesTransientToOwnerWorkspace() throws {
    let config = Config(workspaces: WorkspacesConfig(names: ["dev", "web"], monitors: ["web": 2]))
    var state = makeTwoMonitorState(sourceID: firstMonitor, targetID: secondMonitor, config: config)
    let decoy = testWindow(1, appID: "editor", title: "Other document", frame: Rect(x: 0, y: 0, width: 600, height: 800), monitorID: firstMonitor)
    let owner = testWindow(2, appID: "editor", title: "Owner", frame: Rect(x: 1_000, y: 0, width: 600, height: 800), monitorID: secondMonitor)
    var transient = sheet(3, owner: nil, monitor: firstMonitor)
    try discoverWindow(decoy, decision: RuleDecision(), state: &state)
    try discoverWindow(owner, decision: RuleDecision(workspace: web), state: &state)
    try discoverWindow(transient, decision: RuleDecision(), state: &state)
    #expect(state.location(containing: transient.id)?.monitorID == firstMonitor)

    transient.transientOwnerID = owner.id
    #expect(reconcileWindows([decoy, owner, transient], config: config, state: &state) == [transient.id])
    let loc = try #require(state.location(containing: transient.id))
    #expect(loc.monitorID == secondMonitor && loc.workspaceID == web)
    #expect(state.monitors[0].activeWorkspace.rawValue == "dev")
    #expect(state.monitors[1].workspaces.last?.id == state.monitors[1].activeWorkspace)

    var selected = sheet(4, owner: nil, monitor: firstMonitor, frame: Rect(x: 120, y: 120, width: 300, height: 200))
    try discoverWindow(selected, decision: RuleDecision(), state: &state)
    _ = focusWindow(selected.id, state: &state)
    selected.transientOwnerID = owner.id
    _ = reconcileWindows([decoy, owner, transient, selected], config: config, state: &state)
    #expect(state.monitors[1].activeWorkspace.rawValue == "web" && state.selectedWindowID(on: secondMonitor) == selected.id)
  }

  private func sheet(
    _ id: UInt64, owner: WindowID?, monitor: MonitorID,
    frame: Rect = Rect(x: 100, y: 100, width: 300, height: 200)
  ) -> Window {
    testWindow(
      id, appID: "editor", title: "Sheet", frame: frame, transientOwnerID: owner,
      isModal: true, monitorID: monitor, floating: true, floatingOrigin: .automatic)
  }
}
