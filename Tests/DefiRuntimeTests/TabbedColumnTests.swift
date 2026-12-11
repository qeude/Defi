import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct TabbedColumnTests {
  private let monitorID = MonitorID(rawValue: 1)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 1_000)
  private let ids = (1...4).map { WindowID(rawValue: $0) }

  private func state(columns: [Column], layout: LayoutSettings = LayoutSettings(
    innerHorizontalGap: 0, innerVerticalGap: 0,
    outerTopGap: 0, outerRightGap: 0, outerBottomGap: 0, outerLeftGap: 0
  )) -> RuntimeState {
    var state = RuntimeState(config: Config())
    state.layout = layout
    state.attachMonitor(monitorID)
    for id in ids {
      state.windows[id] = Window(
        id: id, appID: "app", title: "\(id.rawValue)",
        frame: Rect(x: 0, y: 0, width: 500, height: 300), monitorID: monitorID)
    }
    state.monitors[0].workspaces[0].columns = columns
    return state
  }

  private func frames(_ state: RuntimeState) -> [WindowID: Rect] {
    Dictionary(uniqueKeysWithValues: computeLayout(
      workspace: state.monitors[0].workspaces[0], viewport: viewport,
      windows: Array(state.windows.values), settings: state.layout
    ).map { ($0.windowID, $0.frame) })
  }

  private func apply(_ command: String, _ state: inout RuntimeState) throws {
    try reduce(parseCommand(command), on: monitorID, state: &state, viewports: [monitorID: viewport])
  }

  @Test
  func `Tabs fill the column beside their indicator and the stack comes back as it was`() throws {
    var state = state(columns: [
      Column(windows: Array(ids.prefix(3)), focusedWindow: 1, width: .fraction(0.5))
    ])
    try apply("set-window-height 50%", &state)
    let stacked = frames(state)

    try apply("toggle-column-tabbed-display", &state)
    let column = state.monitors[0].workspaces[0].columns[0]
    #expect(column.isTabbed)
    let tab = Rect(x: tabIndicatorReserve, y: 0, width: 500 - tabIndicatorReserve, height: 1_000)
    #expect(ids.prefix(3).map { frames(state)[$0] } == [tab, tab, tab])
    #expect(inactiveTabWindowIDs(state.monitors[0].workspaces[0].columns) == [ids[0], ids[2]])

    // Each tab fills the column: height commands change nothing.
    try apply("set-window-height 30%", &state)
    #expect(frames(state)[ids[1]] == tab)

    try apply("toggle-column-tabbed-display", &state)
    #expect(state.monitors[0].workspaces[0].columns[0].display == nil)
    #expect(frames(state) == stacked)
  }

  @Test
  func `Focusing up and down selects the neighbouring tab`() throws {
    var state = state(columns: [
      Column(windows: Array(ids.prefix(3)), focusedWindow: 0, width: .fraction(0.5), display: .tabbed)
    ])
    try apply("focus-window down", &state)
    #expect(state.monitors[0].workspaces[0].selectedWindowID == ids[1])
    #expect(inactiveTabWindowIDs(state.monitors[0].workspaces[0].columns) == [ids[0], ids[2]])
    try apply("focus-window up", &state)
    #expect(state.monitors[0].workspaces[0].selectedWindowID == ids[0])
  }

  @Test
  func `A tabbed column takes a window too tall to stack`() throws {
    var state = state(columns: [
      Column(windows: [ids[0], ids[1]], focusedWindow: 0, width: .fraction(0.5), display: .tabbed),
      Column(window: ids[2], width: .fraction(0.5)),
    ])
    for id in ids.prefix(3) { state.windows[id]?.minimumTiledHeight = 600 }
    state.monitors[0].workspaces[0].focusedColumn = 1
    try apply("join-window left", &state)
    synchronizeScrollOffsets(state: &state, viewports: [monitorID: viewport])
    let columns = state.monitors[0].workspaces[0].columns
    #expect(columns.map(\.windows) == [[ids[0], ids[1], ids[2]]])
    #expect(columns[0].focusedWindow == 2)
  }

  @Test
  func `A window swaps with the tab on screen, and a lone tab keeps its column tabbed on another workspace`() throws {
    var state = state(columns: [
      Column(window: ids[0], width: .fraction(0.5)),
      Column(windows: [ids[1], ids[2]], focusedWindow: 1, width: .fraction(0.5), display: .tabbed),
      Column(window: ids[3], width: .fraction(0.5), display: .tabbed),
    ])
    try apply("swap-window right", &state)
    #expect(state.monitors[0].workspaces[0].columns.map(\.windows) == [[ids[2]], [ids[1], ids[0]], [ids[3]]])

    state.monitors[0].workspaces[0].focusedColumn = 2
    try apply("move-window-to-workspace down", &state)
    #expect(state.monitors[0].workspaces[1].columns.map(\.display) == [.tabbed])
  }

  @Test
  func `New columns open tabbed when the default display is tabbed`() throws {
    var config = Config()
    config.layout.defaultColumnDisplay = .tabbed
    var state = RuntimeState(config: config)
    state.attachMonitor(monitorID)
    for id in ids.prefix(2) {
      try discoverWindow(
        Window(id: id, appID: "app", title: "\(id.rawValue)",
          frame: Rect(x: 0, y: 0, width: 500, height: 300), monitorID: monitorID),
        decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &state)
    }
    try apply("consume-or-expel-window left", &state)
    let columns = state.monitors[0].workspaces[0].columns
    #expect(columns.map(\.windows) == [[ids[0], ids[1]]])
    #expect(columns[0].isTabbed)

    // Expelled, a tab opens a column of the default display too.
    try apply("consume-or-expel-window right", &state)
    #expect(state.monitors[0].workspaces[0].columns.map(\.display) == [.tabbed, .tabbed])
  }
}
