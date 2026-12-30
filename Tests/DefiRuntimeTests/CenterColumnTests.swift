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
    columns: Int = 4, focusedColumn: Int = 0, width: Double = 0.5,
    centerFocusedColumn: CenterFocusedColumn = .never
  ) -> RuntimeState {
    var state = makeSingleMonitorState(
      monitorID, config: Config(layout: LayoutConfig(centerFocusedColumn: centerFocusedColumn, gaps: 0)))
    state.monitors[0].workspaces[0].columns = (0..<columns).map { Column(window: wid(UInt64($0 + 1)), width: .fraction(width)) }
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

    for mode in [CenterFocusedColumn.never, .onOverflow] {
      var narrow = makeState(columns: 3, focusedColumn: 1, width: 0.2, centerFocusedColumn: mode)
      try centered(.centerColumn, in: &narrow)
      let held = narrow.monitors[0].workspaces[0].targetScrollOffset
      #expect(abs(held + 0.2) < 1e-9)
      for direction in [Direction.left, .right, .right] {
        try centered(.focusColumn(direction), in: &narrow)
        #expect(abs(narrow.monitors[0].workspaces[0].targetScrollOffset - held) < 1e-9)
      }
    }

    var always = makeState(columns: 3, focusedColumn: 1, width: 0.2, centerFocusedColumn: .always)
    try centered(.centerColumn, in: &always)
    try centered(.focusColumn(.left), in: &always)
    #expect(abs(always.monitors[0].workspaces[0].targetScrollOffset + 0.4) < 1e-9)
  }

  @Test
  func `Centered view holds for columns sized in points on a wide display`() throws {
    let wide = [monitorID: Rect(x: 0, y: 0, width: 5_000, height: 1_400)]
    var state = makeState(columns: 2)
    state.monitors[0].workspaces[0].columns[0].width = .pixels(1_000)
    state.monitors[0].workspaces[0].columns[1].width = .fraction(0.15)
    let run = { (command: Command, state: inout RuntimeState) in
      try reduce(command, on: monitorID, state: &state, viewports: wide)
      synchronizeScrollOffsets(state: &state, viewports: wide)
    }
    try run(.centerColumn, &state)
    #expect(abs(state.monitors[0].workspaces[0].targetScrollOffset + 0.4) < 1e-9)

    for direction in [Direction.right, .left] {
      try run(.focusColumn(direction), &state)
      #expect(abs(state.monitors[0].workspaces[0].targetScrollOffset + 0.4) < 1e-9)
    }
  }

  @Test
  func `Centered view holds through a column pinned to the edge`() throws {
    for (edge, focused, other) in [(ColumnPin.left, 2, 1), (.right, 0, 1)] {
      var state = makeState(columns: 3, width: 0.2)
      let pinnedColumn = edge == .left ? 0 : 2
      state.monitors[0].workspaces[0].columns[pinnedColumn].pin = edge
      state.monitors[0].workspaces[0].focusedColumn = focused
      synchronizeScrollOffsets(state: &state, viewports: vp)
      try centered(.centerColumn, in: &state)
      let held = state.monitors[0].workspaces[0].targetScrollOffset
      #expect(held < 0)
      for column in [pinnedColumn, other] {
        try centered(.focusWindowID(wid(UInt64(column + 1))), in: &state)
        #expect(state.monitors[0].workspaces[0].focusedColumn == column)
        #expect(abs(state.monitors[0].workspaces[0].targetScrollOffset - held) < 1e-9)
      }
    }
  }

  @Test
  func `Pinning the centered column drops the held view`() throws {
    var state = makeState(columns: 3, width: 0.2)
    try centered(.centerColumn, in: &state)
    #expect(state.monitors[0].workspaces[0].targetScrollOffset < 0)
    try centered(.pinColumn(.left), in: &state)
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == 0)
    try centered(.focusColumn(.right), in: &state)
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == 0)
  }

  @Test
  func `Center column handles empty, floating, pinned, and fullscreen states`() throws {
    #expect(try changedState(after: .centerColumn, on: monitorID, from: makeState(columns: 0)) == nil)

    var floating = makeState()
    floating.monitors[0].workspaces[0].floatingWindows = [wid(9)]
    floating.monitors[0].workspaces[0].focusedLayer = .floating
    for command in [Command.centerColumn, .centerVisibleColumns] {
      #expect(try changedState(after: command, on: monitorID, from: floating, viewports: vp) == nil)
    }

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
