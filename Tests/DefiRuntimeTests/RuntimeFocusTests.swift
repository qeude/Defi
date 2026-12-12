import DefiConfig
import DefiModel
import DefiRuntime
import Testing

struct RuntimeFocusTests {
  private let monitorID = mid(1)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)

  @Test
  func `Changed state rejects boundary focus no op`() throws {
    var state = makeSingleMonitorState(monitorID)
    for id: UInt64 in 1...2 {
      try discoverWindow(
        testWindow(id, appID: "app-\(id)", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: monitorID),
        decision: RuleDecision(), isFrontmostAppSpawn: true, state: &state)
    }
    state.monitors[0].workspaces[0].focusedColumn = 0
    let rejected = try changedState(after: .focusColumn(.left), on: monitorID, from: state)
    #expect(rejected?.monitors[0].workspaces[0].focusedColumn == state.monitors[0].workspaces[0].focusedColumn)
    #expect(try changedState(after: .focusColumn(.right), on: monitorID, from: state) != nil)
  }

  @Test
  func `External focus synchronizes never scroll using real viewport`() throws {
    var state = makeSingleMonitorState(monitorID)
    let first = testWindow(1, appID: "editor", title: "First", frame: Rect(x: 0, y: 0, width: 200, height: 700), monitorID: monitorID)
    let intrinsic = testWindow(2, appID: "simulator", title: "Phone", frame: Rect(x: 200, y: 0, width: 900, height: 700), monitorID: monitorID)
    try discoverWindow(first, decision: RuleDecision(), state: &state)
    try discoverWindow(intrinsic, decision: RuleDecision(intrinsicSize: true), state: &state)
    state.monitors[0].workspaces[0].columns[0].width = .fraction(0.2)
    state.monitors[0].workspaces[0].columns[1].width = .fraction(0.2)
    focusWindow(intrinsic.id, state: &state)
    synchronizeScrollOffsets(state: &state, viewports: [monitorID: viewport])
    #expect(abs(state.monitors[0].workspaces[0].targetScrollOffset - (0.2 + 900.0 / 992 - 1)) <= 0.001)
  }

  @Test
  func `Native focus on first column reveals strip start`() throws {
    var state = makeSingleMonitorState(monitorID)
    for id: UInt64 in 1...3 {
      try discoverWindow(
        testWindow(id, appID: "app-\(id)", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: monitorID),
        decision: RuleDecision(), state: &state)
    }
    focusWindow(wid(1), state: &state)
    synchronizeScrollOffsets(state: &state, viewports: [monitorID: viewport])
    #expect(abs(state.monitors[0].workspaces[0].targetScrollOffset) <= 0.001)
  }
}
