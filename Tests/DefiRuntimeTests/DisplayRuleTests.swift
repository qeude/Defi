import DefiConfig
import DefiModel
import Foundation
import Testing
@testable import DefiRuntime

@Suite("Display rules")
struct DisplayRuleTests {
  let laptop = MonitorID(rawValue: 1)
  let toto = MonitorID(rawValue: 2)
  let spotify = WindowID(rawValue: 1)
  let editor = WindowID(rawValue: 2)
  let others = WorkspaceID(rawValue: "others")
  let dev = WorkspaceID(rawValue: "dev")
  static let general = Rule(appID: "spotify", workspace: "others")
  static let pinned = Rule(appID: "spotify", monitor: "toto", initialColumnWidth: 0.25, pin: .left)

  func config(_ rules: [Rule] = [general, pinned]) -> Config {
    Config(workspaces: WorkspacesConfig(names: ["others", "dev"]), rules: rules)
  }

  func connect(_ displays: [MonitorID], _ state: inout RuntimeState, keyboard: WindowID? = nil) {
    let names = [laptop: "Built-in", toto: "toto"]
    state.retainMonitors(displays, names: names.filter { displays.contains($0.key) }, keyboardWindowID: keyboard)
  }

  func window(_ id: WindowID, floating: Bool = false) -> Window {
    var window = testWindow(id.rawValue, appID: id == spotify ? "spotify" : "editor", monitorID: laptop)
    window.floating = floating
    return window
  }

  func reconcile(_ windows: [Window], _ config: Config, hidden: Set<WindowID> = [], _ state: inout RuntimeState) {
    reconcileWindows(
      windows, config: config, hiddenWindowIDs: hidden,
      displays: state.monitors.map { ($0.id, state.monitorNames[$0.id]) }, state: &state)
  }

  func makeState(_ config: Config, displays: [MonitorID]) -> RuntimeState {
    var state = RuntimeState(config: config)
    connect(displays, &state)
    reconcile([window(editor), window(spotify)], config, &state)
    return state
  }

  func column(_ id: WindowID, _ state: RuntimeState) -> Column? {
    state.monitors.flatMap(\.workspaces).flatMap(\.columns).first { $0.windows.contains(id) }
  }

  func change(_ id: WindowID, _ state: inout RuntimeState, _ body: (inout Column) -> Void) {
    for m in state.monitors.indices {
      for w in state.monitors[m].workspaces.indices {
        for c in state.monitors[m].workspaces[w].columns.indices
        where state.monitors[m].workspaces[w].columns[c].windows.contains(id) {
          body(&state.monitors[m].workspaces[w].columns[c])
        }
      }
    }
  }

  @Test
  func `Connecting a display applies its rules to open windows, and disconnecting undoes them`() {
    var state = makeState(config(), displays: [laptop])
    #expect(state.location(containing: spotify)?.workspaceID == others)
    let active = state.monitors[0].activeWorkspace
    for _ in 0..<2 {
      connect([laptop, toto], &state)
      #expect(state.monitorID(containing: spotify) == toto)
      #expect(column(spotify, state)?.pin == .left)
      #expect(column(spotify, state)?.width == .fraction(0.25))
      #expect(state.monitors[0].activeWorkspace == active)
      connect([laptop], &state)
      #expect(state.location(containing: spotify)?.workspaceID == others)
      #expect(column(spotify, state)?.pin == nil)
      #expect(column(spotify, state)?.width == .fraction(state.layout.defaultColumnWidth))
      #expect(state.monitors[0].activeWorkspace == active)
    }
  }

  @Test
  func `A window opened under the display's rules follows the general rule once it is gone`() {
    var state = makeState(config(), displays: [laptop, toto])
    #expect(state.monitorID(containing: spotify) == toto)
    #expect(column(spotify, state)?.pin == .left)
    connect([laptop], &state)
    #expect(state.location(containing: spotify)?.workspaceID == others)
    #expect(column(spotify, state)?.pin == nil)
  }

  @Test
  func `Without a general rule the window becomes a normal column`() {
    var state = makeState(config([Self.pinned]), displays: [laptop, toto])
    connect([laptop], &state)
    #expect(state.monitorID(containing: spotify) == laptop)
    #expect(column(spotify, state)?.pin == nil)
    #expect(column(spotify, state)?.width == .fraction(state.layout.defaultColumnWidth))
  }

  @Test(arguments: [false, true])
  func `What the user changes by hand wins, also across a restart`(restarts: Bool) throws {
    var state = makeState(config(), displays: [laptop, toto])
    change(spotify, &state) { $0.pin = nil; $0.width = .fraction(0.6) }
    connect([laptop], &state)
    #expect(column(spotify, state)?.width == .fraction(0.6))
    if restarts {
      let stored = try JSONEncoder().encode(state.topology)
      state = RuntimeState(config: config(), topology: try JSONDecoder().decode(WorkspaceTopology.self, from: stored))
    }
    change(spotify, &state) { $0.width = .fraction(0.5) }
    connect([laptop, toto], &state)
    #expect(state.monitorID(containing: spotify) == toto)
    #expect(column(spotify, state)?.pin == nil)
    #expect(column(spotify, state)?.width == .fraction(0.6))
    connect([laptop], &state)
    #expect(column(spotify, state)?.width == .fraction(0.5))
  }

  @Test
  func `A column pinned by hand stays pinned once the display is gone`() {
    var state = makeState(config([Rule(appID: "spotify", monitor: "toto")]), displays: [laptop, toto])
    change(spotify, &state) { $0.pin = .right }
    connect([laptop], &state)
    #expect(column(spotify, state)?.pin == .right)
  }

  @Test
  func `Changing display drops what the first display's rule set`() {
    let studio = MonitorID(rawValue: 3)
    let names = [laptop: "Built-in", toto: "toto", studio: "studio"]
    var state = makeState(config([Self.general, Self.pinned, Rule(appID: "spotify", monitor: "studio")]), displays: [laptop])
    connect([laptop, toto], &state)
    state.retainMonitors([laptop, studio], names: names.filter { $0.key != toto }, keyboardWindowID: nil)
    #expect(state.monitorID(containing: spotify) == studio)
    #expect(column(spotify, state)?.pin == nil)
    #expect(column(spotify, state)?.width == .fraction(state.layout.defaultColumnWidth))
    connect([laptop], &state)
    #expect(state.location(containing: spotify)?.workspaceID == others)
  }

  @Test
  func `A rule whose edge is taken leaves the column's own pin`() {
    var state = makeState(
      config([Self.general, Rule(appID: "spotify", workspace: "others", monitor: "toto", pin: .left)]),
      displays: [laptop])
    change(spotify, &state) { $0.pin = .right }
    removeWindowFromEveryWorkspace(editor, state: &state)
    let location = state.workspaceLocation(for: others)!
    state.monitors[location.monitorIndex].workspaces[location.workspaceIndex].columns
      .insert(Column(window: editor, width: .fraction(0.2)), at: 0)
    change(editor, &state) { $0.pin = .left }
    connect([laptop, toto], &state)
    #expect(column(spotify, state)?.pin == .right)
  }

  @Test
  func `A window with the keyboard stays in view when its workspace returns with the display gone`() {
    var state = makeState(config([Self.pinned]), displays: [laptop, toto])
    connect([laptop], &state, keyboard: spotify)
    #expect(state.monitors[0].activeWorkspace == state.location(containing: spotify)?.workspaceID)
    #expect(state.selectedWindowID(on: laptop) == spotify)
  }

  @Test
  func `A pinned window that followed its display's workspace was not moved by hand`() {
    var state = makeState(
      config([Self.general, Rule(appID: "spotify", workspace: "dev", monitor: "toto", pin: .left)]),
      displays: [laptop, toto])
    let index = state.monitors.firstIndex { $0.id == state.monitorID(containing: spotify) }!
    state.monitors[index].activeWorkspace = others
    state.maintainWorkspaceLifecycle()
    #expect(state.location(containing: spotify)?.workspaceID == others)
    state.monitors[index].activeWorkspace = state.monitors[index].workspaces.last!.id
    state.maintainWorkspaceLifecycle()
    connect([laptop], &state)
    #expect(state.location(containing: spotify)?.workspaceID == others)
    #expect(column(spotify, state)?.pin == nil)
  }

  @Test
  func `A window in native fullscreen as the display connects still returns to its place`() {
    var state = makeState(config([Self.pinned]), displays: [laptop])
    change(spotify, &state) { $0.width = .fraction(0.45) }
    let home = state.location(containing: spotify)?.workspaceID
    state.nativeFullscreenWindowIDs = [spotify]
    connect([laptop, toto], &state)
    state.nativeFullscreenWindowIDs = []
    state.applyPendingDisplayRules()
    #expect(state.monitorID(containing: spotify) == toto)
    connect([laptop], &state)
    #expect(state.location(containing: spotify)?.workspaceID == home)
    #expect(column(spotify, state)?.width == .fraction(0.45))
  }

  @Test
  func `A window moved off the display by hand is left alone`() throws {
    var state = makeState(config(), displays: [laptop, toto])
    let source = try #require(state.location(containing: spotify))
    removeWindowFromEveryWorkspace(spotify, state: &state)
    #expect(source.monitorID == toto)
    let target = try #require(state.workspaceLocation(for: dev))
    state.monitors[target.monitorIndex].workspaces[target.workspaceIndex].columns.append(Column(window: spotify, width: .fraction(0.3)))
    for displays in [[laptop], [laptop, toto], [laptop]] {
      connect(displays, &state)
      #expect(state.location(containing: spotify)?.workspaceID == dev)
      #expect(column(spotify, state)?.width == .fraction(0.3))
    }
  }

  @Test
  func `A hidden window takes the display's rules when it returns`() {
    var state = makeState(config(), displays: [laptop])
    reconcile([window(editor)], config(), hidden: [spotify], &state)
    connect([laptop, toto], &state)
    reconcile([window(editor), window(spotify)], config(), &state)
    #expect(state.monitorID(containing: spotify) == toto)
    #expect(column(spotify, state)?.pin == .left)
    reconcile([window(editor)], config(), hidden: [spotify], &state)
    connect([laptop], &state)
    reconcile([window(editor), window(spotify)], config(), &state)
    #expect(state.location(containing: spotify)?.workspaceID == others)
    #expect(column(spotify, state)?.pin == nil)
  }

  @Test
  func `A floating window moves with its display`() {
    let config = config()
    var state = RuntimeState(config: config)
    connect([laptop], &state)
    reconcile([window(spotify, floating: true)], config, &state)
    connect([laptop, toto], &state)
    #expect(state.monitorID(containing: spotify) == toto)
    #expect(state.windows[spotify]?.floating == true)
    connect([laptop], &state)
    #expect(state.location(containing: spotify)?.workspaceID == others)
  }

  @Test
  func `The view follows only the window holding the keyboard`() {
    var state = makeState(config(), displays: [laptop, toto])
    connect([laptop], &state, keyboard: spotify)
    #expect(state.monitors[0].activeWorkspace == others)
    #expect(state.selectedWindowID(on: laptop) == spotify)
  }

  @Test
  func `A display rule saved while the display is connected waits for its next connection`() {
    var state = makeState(config([Self.general]), displays: [laptop, toto])
    state.applyConfiguration(config())
    connect([laptop, toto], &state)
    #expect(state.location(containing: spotify)?.workspaceID == others)
    connect([laptop], &state)
    connect([laptop, toto], &state)
    #expect(column(spotify, state)?.pin == .left)
  }
}
