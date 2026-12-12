import DefiConfig
import DefiModel
import DefiRuntime
import Testing

struct BackgroundWindowDiscoveryTests {
  private let monitorID = mid(1)
  private let defaultFrame = Rect(x: 0, y: 0, width: 600, height: 800)

  @Test(arguments: [false, true])
  func reopenedApplicationUsesCurrentWorkspaceUnlessRuleAssignsIt(hasRule: Bool) {
    let dev = WorkspaceID(rawValue: "dev"), web = WorkspaceID(rawValue: "web")
    let config = Config(
      workspaces: WorkspacesConfig(names: ["dev", "web"]),
      rules: hasRule ? [Rule(appID: "mail", workspace: "dev")] : [])
    var state = makeSingleMonitorState(monitorID, config: config)
    let first = testWindow(1, appID: "mail", title: "Mail", frame: defaultFrame, processID: 42, monitorID: monitorID)
    reconcileWindows([first], config: config, frontmostProcessID: 42, state: &state)
    #expect(state.location(containing: first.id)?.workspaceID == dev)
    reconcileWindows([], config: config, state: &state)
    state.monitors[0].activeWorkspace = web
    let second = testWindow(2, appID: "mail", title: "Mail", frame: defaultFrame, processID: 43, monitorID: monitorID)
    reconcileWindows([second], config: config, frontmostProcessID: 43, state: &state)
    let expected = hasRule ? dev : web
    #expect(state.location(containing: second.id)?.workspaceID == expected)
    #expect(state.monitors[0].activeWorkspace == expected && state.selectedWindowID(on: monitorID) == second.id)
  }

  @Test
  func initialColumnWidthAppliesOnlyToNewTiledWindows() throws {
    var config = Config(rules: [Rule(appID: "device", initialColumnWidth: 0.44)])
    var state = makeSingleMonitorState(monitorID, config: config)
    let frame = Rect(x: 0, y: 0, width: 824, height: 800)
    let window = testWindow(1, appID: "device", title: "Phone", frame: frame, monitorID: monitorID)
    try discoverWindow(window, decision: config.decision(for: window), state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.44))
    state.monitors[0].workspaces[0].columns[0].width = .pixels(900)
    config.rules[0].initialColumnWidth = 0.6
    reconcileWindows([window], config: config, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .pixels(900))
    state = RuntimeState(config: config, topology: state.topology)
    reconcileWindows([window], config: config, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .pixels(900))

    let other = testWindow(2, appID: "other", title: "Other", frame: frame, monitorID: monitorID)
    try discoverWindow(other, decision: config.decision(for: other), state: &state)
    #expect(state.monitors[0].workspaces[0].columns.last?.width == .fraction(config.layout.defaultColumnWidth))

    let floating = testWindow(3, appID: "device", title: "Floating", frame: frame, monitorID: monitorID)
    try discoverWindow(floating, decision: RuleDecision(floating: true, initialColumnWidth: 0.6), state: &state)
    #expect(state.windows[floating.id]?.frame == floating.frame && state.monitors[0].workspaces[0].columns.count == 2)
    #expect(state.monitors[0].workspaces[0].floatingWindows == [floating.id])
  }

  @Test
  func followFocusRuleDoesNotActivateUnfocusedBackgroundWindow() throws {
    let tools = WorkspaceID(rawValue: "tools")
    let config = Config(
      workspaces: WorkspacesConfig(names: ["dev", "tools"]),
      rules: [Rule(appID: "proxy", workspace: "tools", followFocus: true)])
    var state = makeSingleMonitorState(monitorID, config: config)
    let selected = testWindow(1, appID: "editor", title: "Selected", frame: defaultFrame, processID: 7, monitorID: monitorID)
    let background = testWindow(2, appID: "proxy", title: "Background", frame: Rect(x: 600, y: 0, width: 600, height: 800), processID: 42, monitorID: monitorID)
    try discoverWindow(selected, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &state)
    reconcileWindows([selected, background], config: config, nativeFocusedWindowID: selected.id, frontmostProcessID: 7, state: &state)
    #expect(state.monitors[0].activeWorkspace.rawValue == "dev" && state.selectedWindowID(on: monitorID) == selected.id)
    #expect(state.location(containing: background.id)?.workspaceID == tools)
  }

  @Test
  func tiledWindowDiscoveredWithoutFollowFocusPreservesSelectionAndScroll() throws {
    var state = makeSingleMonitorState(monitorID)
    let selected = testWindow(1, appID: "editor", title: "Selected", frame: defaultFrame, monitorID: monitorID)
    let background = testWindow(2, appID: "mail", title: "Background", frame: Rect(x: 600, y: 0, width: 600, height: 800), monitorID: monitorID)
    try discoverWindow(selected, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &state)
    state.monitors[0].workspaces[0].scrollOffset = 0.25
    state.monitors[0].workspaces[0].targetScrollOffset = 0.25
    try discoverWindow(background, decision: RuleDecision(), state: &state)
    #expect(state.selectedWindowID(on: monitorID) == selected.id)
    #expect(state.monitors[0].workspaces[0].scrollOffset == 0.25 && state.monitors[0].workspaces[0].targetScrollOffset == 0.25)
  }

  @Test
  func frontmostApplicationSpawnFollowsSelectedWindowAndTakesFocus() throws {
    var state = makeSingleMonitorState(monitorID)
    let windows = (1...3 as ClosedRange<UInt64>).map {
      testWindow($0, appID: "terminal", frame: Rect(x: Double($0 - 1) * 600, y: 0, width: 600, height: 800), processID: 42, monitorID: monitorID)
    }
    try discoverWindow(windows[0], decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &state)
    try discoverWindow(windows[1], decision: RuleDecision(), state: &state)
    reconcileWindows(windows, config: Config(), frontmostProcessID: 42, state: &state)
    #expect(state.monitors[0].workspaces[0].columns.map(\.windows) == [[windows[0].id], [windows[2].id], [windows[1].id]])
    #expect(state.selectedWindowID(on: monitorID) == windows[2].id)
  }
}
