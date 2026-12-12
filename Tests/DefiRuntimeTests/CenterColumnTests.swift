import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct CenterColumnTests {
  private let monitorID = mid(1)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
  private var vp: [MonitorID: Rect] { [monitorID: viewport] }

  private func makeState(
    columns: Int = 4, focusedColumn: Int = 0, centerFocusedColumn: CenterFocusedColumn = .never
  ) -> RuntimeState {
    var state = makeSingleMonitorState(
      monitorID, config: Config(layout: LayoutConfig(centerFocusedColumn: centerFocusedColumn, gaps: 0)))
    state.monitors[0].workspaces[0].columns = (0..<columns).map { Column(window: wid(UInt64($0 + 1)), width: .fraction(0.5)) }
    state.monitors[0].workspaces[0].focusedColumn = focusedColumn
    synchronizeScrollOffsets(state: &state, viewports: vp)
    return state
  }

  private func centered(_ command: Command, in state: inout RuntimeState) throws {
    try reduce(command, on: monitorID, state: &state, viewports: vp)
    synchronizeScrollOffsets(state: &state, viewports: vp)
  }

  @Test
  func `Center column centers edge and inner columns, holds on recompute, and drops pin on move`() throws {
    var first = makeState()
    #expect(first.monitors[0].workspaces[0].targetScrollOffset == 0)
    try centered(.centerColumn, in: &first)
    #expect(first.monitors[0].workspaces[0].targetScrollOffset == -0.25)
    #expect(try changedState(after: .centerColumn, on: monitorID, from: first) == nil)
    try centered(.focusColumn(.right), in: &first)
    #expect(first.monitors[0].workspaces[0].targetScrollOffset == 0.0 && first.monitors[0].workspaces[0].scrollFocus?.pinned == nil)
    try centered(.focusColumn(.left), in: &first)
    #expect(first.monitors[0].workspaces[0].targetScrollOffset == 0.0)

    var inner = makeState(focusedColumn: 3)
    #expect(inner.monitors[0].workspaces[0].targetScrollOffset == 1.0)
    try centered(.centerColumn, in: &inner)
    synchronizeScrollOffsets(state: &inner, viewports: vp)
    #expect(inner.monitors[0].workspaces[0].targetScrollOffset == 1.25)
  }

  @Test
  func `Center column handles empty, floating, pinned, and fullscreen states`() throws {
    #expect(try changedState(after: .centerColumn, on: monitorID, from: makeState(columns: 0)) == nil)

    var floating = makeState()
    floating.monitors[0].workspaces[0].floatingWindows = [wid(9)]
    floating.monitors[0].workspaces[0].focusedLayer = .floating
    try centered(.centerColumn, in: &floating)
    #expect(floating.monitors[0].workspaces[0].focusedLayer == .floating && floating.monitors[0].workspaces[0].targetScrollOffset == -0.25)

    var pinned = makeState()
    pinned.monitors[0].workspaces[0].columns[0].pin = .left
    pinned.maintainWorkspaceLifecycle()
    synchronizeScrollOffsets(state: &pinned, viewports: vp)
    #expect(try changedState(after: .centerColumn, on: monitorID, from: pinned) == nil)

    var fs = makeState()
    fs.nativeFullscreenWindowIDs = [wid(1)]
    #expect(try changedState(after: .centerColumn, on: monitorID, from: fs) == nil)
  }

  @Test
  func `Always center single column centers lone column, maps config, and triggers reload reflow`() {
    let config = Config(layout: LayoutConfig(alwaysCenterSingleColumn: true))
    #expect(RuntimeState(config: config).layout.alwaysCenterSingleColumn)
    #expect(!RuntimeState(config: Config()).layout.alwaysCenterSingleColumn)

    var state = makeState(columns: 1)
    let appliedFirst = state.applyConfiguration(config)
    let appliedSecond = state.applyConfiguration(config)
    #expect(appliedFirst && !appliedSecond)
    synchronizeScrollOffsets(state: &state, viewports: vp)
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == -0.25)
    state.monitors[0].workspaces[0].columns.append(Column(window: wid(2), width: .fraction(0.5)))
    state.monitors[0].workspaces[0].focusedColumn = 1
    synchronizeScrollOffsets(state: &state, viewports: vp)
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == 0.0)
  }
}
