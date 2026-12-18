import Foundation
import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct MonitorLayoutOverrideTests {
  let laptopID = MonitorID(rawValue: 1)
  let wideID = MonitorID(rawValue: 2)
  let frames: [MonitorID: Rect] = [
    MonitorID(rawValue: 1): Rect(x: 0, y: 0, width: 1_000, height: 800),
    MonitorID(rawValue: 2): Rect(x: 1_000, y: 0, width: 3_000, height: 1_000),
  ]

  func config(_ wide: MonitorLayoutConfig? = MonitorLayoutConfig(
    defaultColumnWidth: 0.4, presetColumnWidths: [0.25, 0.4, 0.6]
  )) -> Config {
    Config(layout: LayoutConfig(monitors: wide.map { ["DELL U3818DW": $0] } ?? [:]))
  }

  func state(_ config: Config, names: [MonitorID: String]? = nil) -> RuntimeState {
    var state = makeTwoMonitorState(sourceID: laptopID, targetID: wideID, config: config)
    state.retainMonitors(
      [laptopID, wideID], names: names ?? [laptopID: "Built-in Retina Display", wideID: "dell u3818dw"])
    return state
  }

  func open(_ rawID: UInt64, on monitorID: MonitorID, config: Config, state: inout RuntimeState) {
    let window = testWindow(rawID, title: "\(rawID)", monitorID: monitorID)
    _ = reconcileWindows(Array(state.windows.values) + [window], config: config, state: &state)
  }

  func width(of rawID: UInt64, in state: RuntimeState) -> ColumnWidth? {
    state.monitors.flatMap(\.workspaces).flatMap(\.columns)
      .first { $0.windows.contains(WindowID(rawValue: rawID)) }?.width
  }

  @Test
  func `New windows open at the width of their display`() {
    let config = config()
    var state = state(config)
    open(1, on: wideID, config: config, state: &state)
    open(2, on: laptopID, config: config, state: &state)
    #expect(width(of: 1, in: state) == .fraction(0.4))
    #expect(width(of: 2, in: state) == .fraction(0.80))
  }

  @Test(arguments: [nil, [MonitorID(rawValue: 2): "LG UltraFine"]] as [[MonitorID: String]?])
  func `An unknown or unnamed display uses the global layout`(names: [MonitorID: String]?) {
    let config = config()
    var state = RuntimeState(config: config)
    state.attachMonitor(wideID)
    if let names { state.retainMonitors([wideID], names: names) }
    open(1, on: wideID, config: config, state: &state)
    #expect(width(of: 1, in: state) == .fraction(0.80))
    #expect(state.layout(on: wideID).presetColumnWidths == LayoutConfig().presetColumnWidths)
  }

  @Test
  func `Cycle width steps through the presets of the column's display`() throws {
    let config = config()
    var state = state(config)
    open(1, on: wideID, config: config, state: &state)
    try reduce(.cycleWidth(.next), on: wideID, state: &state, viewports: frames)
    #expect(width(of: 1, in: state) == .fraction(0.6))
    try reduce(.cycleWidth(.next), on: wideID, state: &state, viewports: frames)
    #expect(width(of: 1, in: state) == .fraction(0.25))
  }

  @Test
  func `A moved column keeps its size relative to each display's default width`() throws {
    let config = config()
    var state = state(config)
    open(1, on: laptopID, config: config, state: &state)
    try reduce(.moveColumnToMonitor(.right), on: laptopID, state: &state, monitorFrames: frames, viewports: frames)
    #expect(state.monitorID(containing: WindowID(rawValue: 1)) == wideID)
    #expect(width(of: 1, in: state) == .fraction(0.4))
    try reduce(.cycleWidth(.next), on: wideID, state: &state, viewports: frames)
    #expect(width(of: 1, in: state) == .fraction(0.6))
    try reduce(.moveColumnToMonitor(.left), on: wideID, state: &state, monitorFrames: frames, viewports: frames)
    #expect(width(of: 1, in: state) == .fraction(1))

    let window = WindowID(rawValue: 1)
    let source = try #require(state.location(containing: window))
    let target = try #require(state.monitors.first { $0.id == wideID }?.activeWorkspace)
    _ = try applyOverviewDrop(
      OverviewWindowIntent(
        windowID: window, expectedAppID: try #require(state.windows[window]?.appID),
        sourceMonitorID: source.monitorID, sourceWorkspaceID: source.workspaceID),
      target: .newColumn(monitorID: wideID, workspaceID: target, columnIndex: 0),
      viewports: frames, state: &state)
    #expect(state.monitorID(containing: window) == wideID)
    #expect(width(of: 1, in: state) == .fraction(0.5))
  }

  @Test
  func `A column moved away and back lands exactly on its preset`() throws {
    var config = config()
    config.layout.monitors["Built-in Retina Display"] = MonitorLayoutConfig(defaultColumnWidth: 0.25)
    var state = state(config)
    open(1, on: wideID, config: config, state: &state)
    try reduce(.cycleWidth(.next), on: wideID, state: &state, viewports: frames)
    try reduce(.moveColumnToMonitor(.left), on: wideID, state: &state, monitorFrames: frames, viewports: frames)
    #expect(width(of: 1, in: state) == .fraction(0.375))
    try reduce(.moveColumnToMonitor(.right), on: laptopID, state: &state, monitorFrames: frames, viewports: frames)
    #expect(width(of: 1, in: state) == .fraction(0.6))
  }

  @Test
  func `A workspace that follows its display away and back keeps its widths relative to each default`() throws {
    let config = config()
    var state = state(config)
    open(1, on: wideID, config: config, state: &state)
    open(2, on: wideID, config: config, state: &state)
    try reduce(.setColumnWidth(.set(.fraction(0.3))), on: wideID, state: &state, viewports: frames)
    try reduce(.focusColumn(.right), on: wideID, state: &state, viewports: frames)
    try reduce(.maximizeColumn, on: wideID, state: &state, viewports: frames)

    state.retainMonitors([laptopID])
    #expect(state.monitorID(containing: WindowID(rawValue: 1)) == laptopID)
    #expect(width(of: 1, in: state) == .fraction(0.6))
    #expect(width(of: 2, in: state) == .fraction(1))

    state.retainMonitors([laptopID, wideID])
    #expect(state.monitorID(containing: WindowID(rawValue: 1)) == wideID)
    #expect(width(of: 1, in: state) == .fraction(0.3))
    try reduce(.maximizeColumn, on: wideID, state: &state, viewports: frames)
    #expect(width(of: 2, in: state) == .fraction(0.4))
  }

  @Test
  func `A workspace that migrates after a disconnection uses its new display's layout`() {
    let config = config()
    var state = state(config)
    state.retainMonitors([wideID])
    open(1, on: wideID, config: config, state: &state)
    #expect(width(of: 1, in: state) == .fraction(0.4))
  }

  @Test
  func `Reloading the configuration changes new columns only`() {
    var state = state(config())
    open(1, on: wideID, config: config(), state: &state)
    let reloaded = config(MonitorLayoutConfig(defaultColumnWidth: 0.5))
    state.applyConfiguration(reloaded)
    open(2, on: wideID, config: reloaded, state: &state)
    #expect(width(of: 1, in: state) == .fraction(0.4))
    #expect(width(of: 2, in: state) == .fraction(0.5))
    #expect(state.layout(on: wideID).presetColumnWidths == LayoutConfig().presetColumnWidths)

    state.applyConfiguration(config(nil))
    open(3, on: wideID, config: config(nil), state: &state)
    #expect(width(of: 3, in: state) == .fraction(0.80))
  }

  @Test
  func `A restart keeps column widths and each display's override`() throws {
    let config = config()
    var state = state(config)
    open(1, on: wideID, config: config, state: &state)
    let saved = try JSONDecoder().decode(WorkspaceTopology.self, from: JSONEncoder().encode(state.topology))
    var restarted = RuntimeState(config: config, topology: saved)
    #expect(restarted.layout(on: wideID) == state.layout(on: wideID))
    // The wide display was unplugged while the daemon was stopped.
    restarted.retainMonitors([laptopID])
    #expect(width(of: 1, in: restarted) == .fraction(0.8))
    restarted.retainMonitors([laptopID, wideID])
    #expect(width(of: 1, in: restarted) == .fraction(0.4))
  }

  @Test
  func `A narrow point width comes back at its own width`() throws {
    let config = config()
    var state = state(config)
    open(1, on: wideID, config: config, state: &state)
    let location = try #require(state.location(containing: WindowID(rawValue: 1)))
    let monitorIndex = try #require(state.monitors.firstIndex { $0.id == location.monitorID })
    let workspaceIndex = try #require(
      state.monitors[monitorIndex].workspaces.firstIndex { $0.id == location.workspaceID })
    state.monitors[monitorIndex].workspaces[workspaceIndex].columns[0].width = .pixels(180)
    try reduce(.moveColumnToMonitor(.left), on: wideID, state: &state, monitorFrames: frames, viewports: frames)
    #expect(width(of: 1, in: state) == .pixels(120))
    try reduce(.moveColumnToMonitor(.right), on: laptopID, state: &state, monitorFrames: frames, viewports: frames)
    #expect(width(of: 1, in: state) == .pixels(180))
  }

  @Test
  func `Display outer gaps override their edges and inherit the rest`() {
    let config = Config(
      layout: LayoutConfig(
        gaps: 8, outerTopGap: 12, outerRightGap: 14, outerBottomGap: 16, outerLeftGap: 18,
        monitors: ["DELL U3818DW": MonitorLayoutConfig(outerRightGap: 0, outerLeftGap: 64)]
      ),
      decorations: DecorationsConfig(borders: BordersConfig(enabled: false))
    )
    let state = state(
      config, names: [laptopID: "Built-in Retina Display", wideID: "DELL U3818DW"])
    let wide = state.layout(on: wideID)
    #expect(wide.outerLeftGap == 64 && wide.outerRightGap == 0)
    #expect(wide.outerTopGap == 12 && wide.outerBottomGap == 16)
    let laptop = state.layout(on: laptopID)
    #expect(laptop.outerLeftGap == 18 && laptop.outerRightGap == 14)
    #expect(laptop.outerTopGap == 12 && laptop.outerBottomGap == 16)
  }

  @Test
  func `Outside borders add to display outer gaps`() {
    let config = Config(
      layout: LayoutConfig(
        gaps: 4, outerLeftGap: 10,
        monitors: ["DELL U3818DW": MonitorLayoutConfig(outerLeftGap: 64)]),
      decorations: DecorationsConfig(borders: BordersConfig(width: 3, placement: "outside"))
    )
    let state = state(
      config, names: [laptopID: "Built-in Retina Display", wideID: "DELL U3818DW"])
    #expect(state.layout(on: wideID).outerLeftGap == 67)
    #expect(state.layout(on: wideID).outerRightGap == 7)
    #expect(state.layout(on: laptopID).outerLeftGap == 13)
    #expect(state.layout(on: laptopID).outerRightGap == 7)
  }

  @Test
  func `Width commands measure the display's outer gaps`() throws {
    let config = Config(
      layout: LayoutConfig(
        gaps: 8, monitors: ["DELL U3818DW": MonitorLayoutConfig(
          defaultColumnWidth: 0.4, outerRightGap: 64, outerLeftGap: 64)]
      ),
      decorations: DecorationsConfig(borders: BordersConfig(enabled: false))
    )
    var state = state(config)
    open(1, on: wideID, config: config, state: &state)
    let settings = state.layout(on: wideID)
    let strip = stripViewport(frames[wideID]!, settings: settings).width
    try reduce(.setColumnWidth(.adjust(.pixels(100))), on: wideID, state: &state, viewports: frames)
    guard case .pixels(let pixels) = width(of: 1, in: state) else {
      Issue.record("expected a pixel column width")
      return
    }
    #expect(abs(pixels - (0.4 * strip + 100)) < 0.001)
  }

  @Test
  func `Reloading a display's outer gaps requests reflow and updates its layout`() {
    let noBorders = DecorationsConfig(borders: BordersConfig(enabled: false))
    let initial = Config(
      layout: LayoutConfig(monitors: ["DELL U3818DW": MonitorLayoutConfig(outerLeftGap: 64)]),
      decorations: noBorders)
    var state = state(initial)
    #expect(state.layout(on: wideID).outerLeftGap == 64)
    let changed = state.applyConfiguration(Config(
      layout: LayoutConfig(monitors: ["DELL U3818DW": MonitorLayoutConfig(outerLeftGap: 80)]),
      decorations: noBorders))
    #expect(changed)
    #expect(state.layout(on: wideID).outerLeftGap == 80)
    let widthOnly = state.applyConfiguration(Config(
      layout: LayoutConfig(monitors: ["DELL U3818DW": MonitorLayoutConfig(
        defaultColumnWidth: 0.5, outerLeftGap: 80)]),
      decorations: noBorders))
    #expect(!widthOnly)
    let inherited = state.applyConfiguration(Config(
      layout: LayoutConfig(outerLeftGap: 12), decorations: noBorders))
    #expect(inherited)
    #expect(state.layout(on: wideID).outerLeftGap == 12)
    #expect(state.layout(on: laptopID).outerLeftGap == 12)
  }
}
