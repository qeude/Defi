import DefiConfig
import DefiModel
import DefiRuntime
import Testing

struct FocusWindowOrWorkspaceTests {
  private let monitorID = mid(1)
  private let first = WorkspaceID(rawValue: "first")
  private let second = WorkspaceID(rawValue: "second")
  private let third = WorkspaceID(rawValue: "third")

  private func makeState() -> RuntimeState {
    var state = makeSingleMonitorState(monitorID, config: Config(workspaces: WorkspacesConfig(names: ["first", "second", "third"])))
    for (index, base) in [10, 20, 30].enumerated() {
      state.monitors[0].workspaces[index].columns = [
        Column(windows: [wid(UInt64(base)), wid(UInt64(base + 1))], focusedWindow: 0, width: .fraction(0.5))
      ]
    }
    state.monitors[0].activeWorkspace = second
    return state
  }

  private func active(_ state: RuntimeState) -> WorkspaceID { state.monitors[0].activeWorkspace }
  private func focusedWindow(_ state: RuntimeState, in id: WorkspaceID) -> Int? {
    state.monitors[0].workspaces.first { $0.id == id }?.columns.first?.focusedWindow
  }
  private func resolved(_ direction: Direction, _ state: RuntimeState) -> Command {
    resolvedCommand(.focusWindowOrWorkspace(direction), on: monitorID, state: state)
  }

  @Test(arguments: [(Direction.down, 0, 1), (.up, 1, 0)])
  func `Inside a stack the focus moves within it`(direction: Direction, from start: Int, to expected: Int) throws {
    var state = makeState()
    state.monitors[0].workspaces[1].columns[0].focusedWindow = start
    #expect(resolved(direction, state) == .focusWindow(direction))
    try reduce(.focusWindowOrWorkspace(direction), on: monitorID, state: &state)
    #expect(active(state) == second && focusedWindow(state, in: second) == expected)
  }

  @Test
  func `Stack ends cross to adjacent workspaces on their remembered windows`() throws {
    var down = makeState()
    down.monitors[0].workspaces[1].columns[0].focusedWindow = 1
    down.monitors[0].workspaces[2].columns[0].focusedWindow = 1
    #expect(resolved(.down, down) == .focusWorkspace(.relative(.down)))
    try reduce(.focusWindowOrWorkspace(.down), on: monitorID, state: &down)
    #expect(active(down) == third && focusedWindow(down, in: third) == 1 && focusedWindow(down, in: second) == 1)

    var up = makeState()
    #expect(resolved(.up, up) == .focusWorkspace(.relative(.up)))
    try reduce(.focusWindowOrWorkspace(.up), on: monitorID, state: &up)
    #expect(active(up) == first && focusedWindow(up, in: first) == 0)
  }

  @Test(arguments: [Direction.up, .down])
  func `Single window, empty, or floating-only workspace crosses to adjacent workspace`(direction: Direction) {
    var single = makeState()
    single.monitors[0].workspaces[1].columns = [Column(window: wid(10), width: .fraction(0.5))]
    #expect(resolved(direction, single) == .focusWorkspace(.relative(direction)))

    for floating in [false, true] {
      var empty = makeState()
      empty.monitors[0].workspaces[1].columns = []
      if floating {
        empty.monitors[0].workspaces[1].floatingWindows = [wid(99)]
        empty.monitors[0].workspaces[1].focusedLayer = .floating
      }
      #expect(resolved(direction, empty) == .focusWorkspace(.relative(direction)))
    }
  }

  @Test
  func `A lone floating selection crosses and never returns to the columns`() throws {
    var state = makeState()
    state.monitors[0].workspaces[1].floatingWindows = [wid(99)]
    state.monitors[0].workspaces[1].focusedLayer = .floating
    state.monitors[0].workspaces[1].columns[0].focusedWindow = 1
    #expect(resolved(.down, state) == .focusWorkspace(.relative(.down)))
    try reduce(.focusWindowOrWorkspace(.down), on: monitorID, state: &state)
    #expect(active(state) != second && state.monitors[0].workspaces[1].focusedLayer == .floating)
  }

  @Test
  func `Workspace boundaries and command resolution idempotence`() throws {
    var top = makeState(); top.monitors[0].activeWorkspace = first
    #expect(try changedState(after: .focusWindowOrWorkspace(.up), on: monitorID, from: top) == nil)
    #expect(try changedState(after: .moveWindowOrToWorkspace(.up), on: monitorID, from: top) == nil)

    var bottom = makeState()
    bottom.monitors[0].activeWorkspace = third
    bottom.monitors[0].workspaces[2].columns[0].focusedWindow = 1
    try reduce(.focusWindowOrWorkspace(.down), on: monitorID, state: &bottom)
    #expect(bottom.monitors[0].workspaces.first { $0.id == active(bottom) }?.kind == .trailing)

    for dir in [Direction.up, .down] {
      for fw in 0...1 {
        var s = makeState(); s.monitors[0].workspaces[1].columns[0].focusedWindow = fw
        let once = resolved(dir, s)
        #expect(resolvedCommand(once, on: monitorID, state: s) == once)
      }
    }
    let state = makeState()
    for cmd in [Command.focusWindow(.down), .focusWorkspace(.relative(.up)), .centerColumn] {
      #expect(resolvedCommand(cmd, on: monitorID, state: state) == cmd)
    }
  }

  @Test
  func `Move inside stack swaps and floating selection behaves as move-window`() throws {
    var state = makeState()
    #expect(resolvedCommand(.moveWindowOrToWorkspace(.down), on: monitorID, state: state) == .moveWindow(.down))
    try reduce(.moveWindowOrToWorkspace(.down), on: monitorID, state: &state)
    #expect(active(state) == second && state.monitors[0].workspaces[1].columns[0].windows == [wid(21), wid(20)])

    var floating = makeState()
    floating.monitors[0].workspaces[1].floatingWindows = [wid(99)]
    floating.monitors[0].workspaces[1].focusedLayer = .floating
    floating.monitors[0].workspaces[1].columns[0].focusedWindow = 1
    #expect(resolvedCommand(.moveWindowOrToWorkspace(.down), on: monitorID, state: floating) == .moveWindow(.down))
  }

  @Test(arguments: [(Direction.down, 1), (.up, 0)])
  func `Move at a stack end takes only the window to the adjacent workspace and follows it`(
    direction: Direction, focusedWindow: Int
  ) throws {
    var state = makeState()
    state.monitors[0].workspaces[1].columns[0].focusedWindow = focusedWindow
    let moved = state.monitors[0].workspaces[1].columns[0].windows[focusedWindow]
    #expect(resolvedCommand(.moveWindowOrToWorkspace(direction), on: monitorID, state: state)
      == .moveWindowToWorkspaceTarget(.relative(direction), follow: true))
    try reduce(.moveWindowOrToWorkspace(direction), on: monitorID, state: &state)
    #expect(active(state) == (direction == .down ? third : first))
    #expect(state.selectedWindowID(on: monitorID) == moved)
    #expect(state.monitors[0].workspaces[1].columns.flatMap(\.windows).count == 1)
  }

  @Test
  func `Focusing a window by ID activates its workspace or rejects unknown ID`() throws {
    var state = makeState()
    try reduce(.focusWindowID(wid(31)), on: monitorID, state: &state)
    #expect(active(state) == third && focusedWindow(state, in: third) == 1 && state.selectedWindowID(on: monitorID) == wid(31))
    let before = state
    #expect(throws: ReducerError.unknownWindow(wid(99))) {
      try reduce(.focusWindowID(wid(99)), on: monitorID, state: &state)
    }
    #expect(state == before)
  }
}
