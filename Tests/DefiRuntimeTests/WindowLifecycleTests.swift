import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct WindowLifecycleTests {
  private let monitorID = mid(1)
  private let defaultFrame = Rect(x: 0, y: 0, width: 600, height: 800)

  @Test
  func `Discovery uses rule workspace and follow focus`() throws {
    let config = Config(
      workspaces: WorkspacesConfig(names: ["dev", "web"]),
      rules: [Rule(appID: "browser", workspace: "web", followFocus: true)])
    var state = makeSingleMonitorState(monitorID, config: config)
    let window = testWindow(1, appID: "browser", title: "Web", frame: defaultFrame, monitorID: monitorID)
    try discoverWindow(window, decision: config.decision(for: window), isNativelyFocused: true, state: &state)
    #expect(state.monitors[0].activeWorkspace == WorkspaceID(rawValue: "web"))
    #expect(state.monitors[0].workspaces[1].columns[0].windows == [window.id])
  }

  @Test
  func `A window opened outside every display remembers its own frame, not its column`() throws {
    let config = Config(), viewport = Rect(x: 0, y: 0, width: 1_440, height: 900)
    var state = makeSingleMonitorState(monitorID, config: config)
    for frame in [Rect(x: 2_000, y: 100, width: 500, height: 400), Rect(x: 8, y: 8, width: 1_100, height: 884)] {
      reconcileWindows(
        [testWindow(1, frame: frame, monitorID: frame.x > 1_440 ? nil : monitorID)], config: config,
        viewports: [monitorID: viewport], state: &state)
    }
    #expect(state.originalFrames[wid(1)]?.frame(in: viewport) == Rect(x: 940, y: 100, width: 500, height: 400))
  }

  @Test
  func `A known window discovery has not read yet keeps its column`() {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    let windows = (1...3 as ClosedRange<UInt64>).map {
      testWindow($0, appID: "app\($0)", title: "", frame: defaultFrame, processID: Int32($0), monitorID: monitorID)
    }
    reconcileWindows(windows, config: config, appliesOpenFocus: false, state: &state)
    let order = state.monitors[0].workspaces[0].columns.map(\.windows)
    reconcileWindows([windows[0], windows[2]], config: config, pendingWindowIDs: [windows[1].id], state: &state)
    reconcileWindows(windows, config: config, state: &state)
    #expect(state.monitors[0].workspaces[0].columns.map(\.windows) == order)
  }

  /// Unfocused windows used to stack up right of the selection, the last one read first.
  @Test(arguments: [
    ([], [[6, 5, 4, 3, 2]], [2, 3, 4, 5, 6]), ([1], [[4, 6, 2, 5, 3]], [1, 2, 3, 4, 5, 6]),
    ([1], [[3, 2], [6, 5, 4]], [1, 2, 3, 4, 5, 6]),
    ([1], [[6, 5, 3, 2], [4]], [1, 2, 3, 4, 5, 6]),
  ] as [([UInt64], [[UInt64]], [UInt64])])
  func `Windows a background app opens together line up in their opening order`(
    existing: [UInt64], snapshots: [[UInt64]], expected: [UInt64]
  ) {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    var listed = existing
    let read = { (ids: [UInt64]) in
      ids.map { testWindow($0, appID: "app", title: "\($0)", frame: self.defaultFrame, processID: 7, monitorID: self.monitorID) }
    }
    reconcileWindows(read(listed), config: config, appliesOpenFocus: false, state: &state)
    for (index, opened) in snapshots.enumerated() {
      listed = opened + listed
      reconcileWindows(read(listed), config: config, now: 10 + Double(index) / 10, state: &state)
    }
    #expect(state.monitors[0].workspaces[0].columns.flatMap(\.windows).map(\.rawValue) == expected)
    #expect(state.selectedWindowID(on: monitorID)?.rawValue == expected[0])

    // One opened later goes next to the selection, as Niri places it.
    reconcileWindows(read([7] + listed), config: config, now: 20, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[1].windows == [wid(7)])
  }

  /// Its siblings opened later, but a rule asks for the focus of the one found after them.
  @Test(arguments: [true, false])
  func `A rule focuses its window even found after the others its app opened`(ruled: Bool) {
    let config = Config(rules: ruled ? [Rule(titleRegex: "^2$", openFocused: true)] : [])
    var state = makeSingleMonitorState(monitorID, config: config)
    for (index, ids) in ([[3, 4], [2, 3, 4]] as [[UInt64]]).enumerated() {
      reconcileWindows(ids.map { testWindow($0, appID: "app", title: "\($0)", frame: defaultFrame, processID: 7, monitorID: monitorID) },
        config: config, frontmostProcessID: 7, now: 10 + Double(index) / 10, state: &state)
    }
    #expect(state.selectedWindowID(on: monitorID) == wid(ruled ? 2 : 4))
  }

  private func lateTitleFixture() -> (Config, RuntimeState, (String) -> Window) {
    let config = Config(
      workspaces: WorkspacesConfig(names: ["dev", "web"]),
      rules: [Rule(title: "Inspector", workspace: "web", window: .forceFloating)])
    var state = makeSingleMonitorState(monitorID, config: config)
    reconcileWindows([], config: config, appliesOpenFocus: false, state: &state)
    let f = defaultFrame, m = monitorID
    return (config, state, { testWindow(1, appID: "browser", title: $0, frame: f, processID: 7, monitorID: m) })
  }

  @Test
  func `A title set right after opening applies its rules`() throws {
    var (config, state, window) = lateTitleFixture()
    reconcileWindows([window("")], config: config, frontmostProcessID: 7, state: &state)
    #expect(state.location(containing: wid(1))?.workspaceID == WorkspaceID(rawValue: "dev"))
    reconcileWindows([window("Web Inspector")], config: config, frontmostProcessID: 7, state: &state)
    let web = WorkspaceID(rawValue: "web")
    #expect(state.location(containing: wid(1))?.workspaceID == web)
    #expect(state.windows[wid(1)]?.floating == true)
    #expect(state.monitors[0].activeWorkspace == web)
  }

  @Test(arguments: [
    (lateTitleRuleGrace + 0.1, nil, false),
    (0.1, Command.toggleFloating, false),
    (0.1, Command.moveColumn(.left), false),
    (0.1, nil, true),
  ] as [(Double, Command?, Bool)])
  func `A late title never overrides the user or a window in use`(
    titleAt: Double, userCommand: Command?, titleChangedTwice: Bool
  ) throws {
    var (config, state, window) = lateTitleFixture()
    let editor = testWindow(2, appID: "editor", title: "Code", frame: defaultFrame, monitorID: monitorID)
    reconcileWindows([editor], config: config, appliesOpenFocus: false, state: &state)
    reconcileWindows([editor, window("")], config: config, frontmostProcessID: 7, now: 10, state: &state)
    if let userCommand { try reduce(userCommand, on: monitorID, state: &state) }
    if titleChangedTwice { reconcileWindows([editor, window("New Tab")], config: config, now: 10.05, state: &state) }
    let dev = WorkspaceID(rawValue: "dev")
    let placement = state.monitors[0].workspaces.first { $0.id == dev }
    reconcileWindows([editor, window("Web Inspector")], config: config, now: 10 + titleAt, state: &state)
    #expect(state.location(containing: wid(1))?.workspaceID == dev)
    #expect(state.monitors[0].workspaces.first { $0.id == dev } == placement)
  }

  @Test
  func `A late rule without a destination keeps the window on its workspace`() throws {
    let config = Config(rules: [Rule(title: "Inspector", initialColumnWidth: 0.5)])
    var state = makeSingleMonitorState(monitorID, config: config)
    let window = { (title: String) in
      testWindow(1, appID: "browser", title: title, frame: self.defaultFrame, processID: 7, monitorID: self.monitorID)
    }
    reconcileWindows([], config: config, appliesOpenFocus: false, state: &state)
    reconcileWindows([window("")], config: config, frontmostProcessID: 7, state: &state)
    let opened = try #require(state.location(containing: wid(1))?.workspaceID)
    try reduce(.focusWorkspace(.relative(.down)), on: monitorID, state: &state)
    #expect(state.monitors[0].activeWorkspace != opened)
    reconcileWindows([window("Web Inspector")], config: config, state: &state)
    #expect(state.location(containing: wid(1))?.workspaceID == opened)
    #expect(state.monitors[0].workspaces.flatMap(\.columns).first { $0.windows == [wid(1)] }?.width == .fraction(0.5))
  }

  @Test
  func `A late title never moves a floating window the user moved`() {
    var (config, state, window) = lateTitleFixture()
    var dialog = window("")
    dialog.floating = true
    reconcileWindows([dialog], config: config, frontmostProcessID: 7, now: 10, state: &state)
    #expect(state.location(containing: dialog.id)?.workspaceID == WorkspaceID(rawValue: "dev"))
    dialog.frame.x += 200
    reconcileWindows([dialog], config: config, externallyChangedWindowIDs: [dialog.id], now: 10.1, state: &state)
    dialog.title = "Web Inspector"
    reconcileWindows([dialog], config: config, now: 10.2, state: &state)
    #expect(state.location(containing: dialog.id)?.workspaceID == WorkspaceID(rawValue: "dev"))
  }

  @Test
  func `A late title leaves a native fullscreen window where it is`() {
    var (config, state, window) = lateTitleFixture()
    reconcileWindows([window("")], config: config, frontmostProcessID: 7, state: &state)
    reconcileWindows([window("")], config: config, nativeFullscreenWindowIDs: [wid(1)], state: &state)
    reconcileWindows([window("Web Inspector")], config: config, nativeFullscreenWindowIDs: [wid(1)], state: &state)
    reconcileWindows([window("Web Inspector")], config: config, state: &state)
    let workspaces = state.monitors[0].workspaces.filter {
      $0.columns.contains { $0.windows.contains(wid(1)) } || $0.floatingWindows.contains(wid(1))
    }
    #expect(workspaces.map(\.id) == [WorkspaceID(rawValue: "dev")])
  }

  @Test
  func `A late title rule on the same workspace keeps the window's column`() throws {
    let config = Config(rules: [Rule(title: "Inspector", initialColumnWidth: 0.5)])
    var state = makeSingleMonitorState(monitorID, config: config)
    let window = { (id: UInt64, title: String) in
      testWindow(id, appID: "browser", title: title, frame: self.defaultFrame, processID: 7, monitorID: self.monitorID)
    }
    let left = window(1, "Left"), right = window(2, "Right")
    reconcileWindows([left, right], config: config, appliesOpenFocus: false, state: &state)
    focusWindow(left.id, state: &state)
    reconcileWindows([left, right, window(3, "")], config: config, frontmostProcessID: 7, state: &state)
    #expect(state.monitors[0].workspaces[0].columns.map(\.windows) == [[wid(1)], [wid(3)], [wid(2)]])
    reconcileWindows([left, right, window(3, "Web Inspector")], config: config, state: &state)
    let ws = state.monitors[0].workspaces[0]
    #expect(ws.columns.map(\.windows) == [[wid(1)], [wid(3)], [wid(2)]])
    #expect(ws.columns[1].width == .fraction(0.5))
    #expect(state.selectedWindowID(on: monitorID) == wid(3))
  }

  @Test
  func `Rule monitor and open focus place a new window`() throws {
    let second = mid(2)
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: second, config: Config())
    let displays: [(id: MonitorID, name: String?)] = [(monitorID, "Built-in"), (second, "DELL")]
    #expect(ruleMonitorID("dell", displays: displays) == second)
    #expect(ruleMonitorID("Studio Display", displays: displays) == nil)
    let existing = testWindow(1, appID: "editor", title: "Code", frame: defaultFrame, monitorID: monitorID)
    try discoverWindow(existing, decision: RuleDecision(), isFrontmostAppSpawn: true, state: &state)
    let chat = testWindow(2, appID: "chat", title: "General", frame: defaultFrame, monitorID: monitorID)
    try discoverWindow(
      chat, decision: RuleDecision(monitor: "DELL", openFocused: false),
      ruleMonitorID: second, isNativelyFocused: true, isFrontmostAppSpawn: true, state: &state)
    #expect(state.monitorID(containing: chat.id) == second)
    #expect(state.selectedWindowID(on: monitorID) == existing.id)
    let note = testWindow(3, appID: "notes", title: "Note", frame: defaultFrame, monitorID: monitorID)
    try discoverWindow(note, decision: RuleDecision(openFocused: true), state: &state)
    #expect(state.monitorID(containing: note.id) == monitorID)
    #expect(state.selectedWindowID(on: monitorID) == note.id)
  }

  @Test
  func `Open focus applies only to windows opened after the first sync`() {
    let config = Config(rules: [Rule(appID: "notes", openFocused: true)])
    var state = makeSingleMonitorState(monitorID, config: config)
    let existing = [
      testWindow(1, appID: "editor", title: "editor", frame: defaultFrame, monitorID: monitorID),
      testWindow(2, appID: "notes", title: "notes", frame: defaultFrame, monitorID: monitorID),
    ]
    reconcileWindows(existing, config: config, appliesOpenFocus: false, state: &state)
    #expect(state.selectedWindowID(on: monitorID) != wid(2))
    reconcileWindows(
      existing + [testWindow(3, appID: "notes", title: "notes", frame: defaultFrame, monitorID: monitorID)],
      config: config, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(3))
  }

  @Test(arguments: [(false, false, UInt64(1)), (true, false, UInt64(3)), (false, true, UInt64(1))])
  func `Closing a window that just opened returns to the window it opened from`(
    focusMovedAway: Bool, fullscreen: Bool, expected: UInt64
  ) {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    let window = { (id: UInt64) in
      testWindow(id, appID: "app", title: "\(id)", frame: self.defaultFrame, processID: 7, monitorID: self.monitorID)
    }
    let existing = [window(1), window(2), window(3)]
    reconcileWindows(existing, config: config, appliesOpenFocus: false, state: &state)
    focusWindow(wid(1), state: &state)
    let opened = wid(4)
    reconcileWindows(
      existing + [window(4)], config: config,
      nativeFullscreenWindowIDs: fullscreen ? [opened] : [], frontmostProcessID: 7, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == opened)
    if focusMovedAway { focusWindow(wid(2), state: &state); focusWindow(opened, state: &state) }
    reconcileWindows(
      existing, config: config, explicitlyRemovedWindowIDs: fullscreen ? [opened] : [],
      frontmostProcessID: 7, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(expected))
  }

  @Test(arguments: [UInt64(1), 4])
  func `Closing a window returns to its opener after either one switches native tabs`(switching: UInt64) {
    let config = Config(), tab = wid(9)
    var state = makeSingleMonitorState(monitorID, config: config)
    let window = { (id: UInt64) in testWindow(id, processID: 7, monitorID: self.monitorID) }
    var windows = [window(1), window(2), window(3)]
    reconcileWindows(windows, config: config, appliesOpenFocus: false, state: &state)
    focusWindow(wid(1), state: &state)
    windows.append(window(4))
    reconcileWindows(windows, config: config, frontmostProcessID: 7, state: &state)

    windows = windows.map { $0.id == wid(switching) ? window(9) : $0 }
    reconcileWindows(
      windows, config: config, windowIDReplacements: [wid(switching): tab], frontmostProcessID: 7, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == (switching == 4 ? tab : wid(4)))
    windows.removeLast()
    reconcileWindows(windows, config: config, frontmostProcessID: 7, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == (switching == 1 ? tab : wid(1)))
  }

  @Test
  func `A native tab replacement keeps the window's place in focus history`() throws {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    let first = testWindow(1, appID: "terminal", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: monitorID)
    let second = testWindow(2, appID: "editor", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: monitorID)
    reconcileWindows([first, second], config: config, appliesOpenFocus: false, state: &state)
    state.recordCommittedFocus(first.id)
    state.recordCommittedFocus(second.id)
    let replacement = testWindow(9, appID: "terminal", frame: first.frame, monitorID: monitorID)
    reconcileWindows(
      [replacement, second], config: config, windowIDReplacements: [first.id: replacement.id], state: &state)
    focusWindow(second.id, state: &state)
    #expect(state.recentWindowIDs == [second.id, replacement.id])
    #expect(state.previousFocusedWindowTarget == replacement.id)
  }

  @Test
  func `Only a floating window the app in use opens appears on the active monitor`() {
    let second = mid(2), config = Config()
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: second, config: config)
    func window(_ id: UInt64, app: Int32? = nil, floating: Bool = true, subrole: String? = nil, on m: MonitorID? = nil) -> Window {
      testWindow(
        id, appID: "app-\(app ?? Int32(id))", frame: Rect(x: 0, y: 0, width: 400, height: 300),
        subrole: subrole, processID: app ?? Int32(id), monitorID: m ?? monitorID,
        floating: floating, floatingOrigin: floating ? .automatic : nil)
    }
    func open(_ windows: [Window], frontmost: Int32? = nil) {
      reconcileWindows(
        windows, config: config, frontmostProcessID: frontmost ?? windows.last?.processID,
        activeMonitorID: second, state: &state)
    }
    func monitor(_ id: UInt64) -> MonitorID? { state.monitorID(containing: wid(id)) }

    let present = window(1)
    reconcileWindows([present], config: config, appliesOpenFocus: false, activeMonitorID: second, state: &state)
    #expect(monitor(1) == monitorID)
    var windows = [present, window(2)]
    open(windows); #expect(monitor(2) == second)
    windows.append(window(3, floating: false)); open(windows); #expect(monitor(3) == monitorID)
    windows.append(window(4)); open(windows, frontmost: 3); #expect(monitor(4) == monitorID)
    open(windows.filter { $0.id.rawValue != 1 })
    state = RuntimeState(config: config, topology: WorkspaceTopology(state: state))
    open(windows, frontmost: 1); #expect(monitor(1) == monitorID)
    windows += [window(5, app: 9), window(6, app: 9, floating: false)]
    open(windows, frontmost: 9); #expect(monitor(5) == monitorID && monitor(6) == monitorID)
    windows.append(window(7, app: 9, floating: false, on: second)); open(windows)
    windows.append(window(8, app: 9)); open(windows); #expect(monitor(8) == second)
    windows.append(window(9, app: 10, subrole: "AXFloatingWindow")); open(windows); #expect(monitor(9) == monitorID)
    windows.append(window(10, app: 10, floating: false)); open(windows)
    #expect(monitor(9) == monitorID && monitor(10) == monitorID)
  }

  @Test
  func `Transient inherits owners workspace without activating it`() throws {
    let config = Config(workspaces: WorkspacesConfig(names: ["dev", "web"]))
    var state = makeSingleMonitorState(monitorID, config: config)
    let owner = testWindow(1, appID: "finder", title: "Trash", frame: defaultFrame, monitorID: monitorID)
    try discoverWindow(owner, decision: RuleDecision(workspace: WorkspaceID(rawValue: "web")), state: &state)
    let dialog = testWindow(
      2, appID: "finder", title: "Empty Trash?", frame: Rect(x: 100, y: 100, width: 300, height: 200),
      transientOwnerID: owner.id, isModal: true, monitorID: monitorID, floating: true, floatingOrigin: .automatic)
    try discoverWindow(dialog, decision: RuleDecision(), state: &state)
    #expect(state.monitors[0].activeWorkspace == WorkspaceID(rawValue: "dev"))
    #expect(state.location(containing: dialog.id)?.workspaceID == WorkspaceID(rawValue: "web"))
  }

  @Test
  func `Background transient ignores follow focus rule`() throws {
    let web = WorkspaceID(rawValue: "web")
    let config = Config(
      workspaces: WorkspacesConfig(names: ["dev", web.rawValue]),
      rules: [Rule(appID: "finder", followFocus: true)])
    var state = makeSingleMonitorState(monitorID, config: config)
    let owner = testWindow(1, appID: "finder", title: "Trash", frame: defaultFrame, monitorID: monitorID)
    try discoverWindow(owner, decision: RuleDecision(workspace: web), state: &state)
    let dialog = testWindow(
      2, appID: "finder", title: "Empty Trash?", frame: Rect(x: 100, y: 100, width: 300, height: 200),
      transientOwnerID: owner.id, isModal: true, monitorID: monitorID, floating: true, floatingOrigin: .automatic)
    reconcileWindows([owner, dialog], config: config, state: &state)
    #expect(state.monitors[0].activeWorkspace == WorkspaceID(rawValue: "dev"))
    #expect(state.location(containing: dialog.id)?.workspaceID == web)
    reconcileWindows([owner], config: config, state: &state)
    reconcileWindows([owner, dialog], config: config, nativeFocusedWindowID: dialog.id, state: &state)
    #expect(state.monitors[0].activeWorkspace == web)
  }

  @Test
  func `Move window to workspace follows`() throws {
    let config = Config(workspaces: WorkspacesConfig(names: ["dev", "web"]))
    var state = makeSingleMonitorState(monitorID, config: config)
    let window = testWindow(1, appID: "editor", title: "Editor", frame: defaultFrame, monitorID: monitorID)
    try discoverWindow(window, decision: RuleDecision(), state: &state)
    try reduce(.moveWindowToWorkspace(WorkspaceID(rawValue: "web")), on: monitorID, state: &state)
    #expect(state.monitors[0].activeWorkspace == WorkspaceID(rawValue: "web"))
    #expect(state.monitors[0].workspaces[1].columns[0].windows == [window.id])
    #expect(state.monitors[0].workspaces[0].columns.isEmpty)
  }

  @Test
  func `Reconcile removes closed window`() throws {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    let window = testWindow(1, appID: "editor", title: "Editor", frame: defaultFrame, monitorID: monitorID)
    try discoverWindow(window, decision: RuleDecision(), state: &state)
    reconcileWindows([], config: config, state: &state)
    #expect(state.windows.isEmpty && state.monitors[0].workspaces[0].columns.isEmpty)
  }

  @Test(arguments: [nil, 700.0])
  func `Closing a column left of the view keeps the visible columns in place`(firstMinimumWidth: Double?) throws {
    let config = Config(layout: LayoutConfig(defaultColumnWidth: 0.5))
    var state = makeSingleMonitorState(monitorID, config: config)
    let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
    var windows = (1...5 as ClosedRange<UInt64>).map { testWindow($0, title: "\($0)", monitorID: monitorID) }
    windows[0].minimumTiledWidth = firstMinimumWidth
    func settle() {
      synchronizeScrollOffsets(state: &state, viewports: [monitorID: viewport])
      state.monitors[0].workspaces[0].scrollOffset = state.monitors[0].workspaces[0].targetScrollOffset
    }
    for w in windows { try discoverWindow(w, decision: RuleDecision(), isFrontmostAppSpawn: true, state: &state); settle() }
    for dir in [Direction.left, .left, .right] {
      try reduce(.focusColumn(dir), on: monitorID, state: &state, viewports: [monitorID: viewport]); settle()
    }
    let firstWidth = (firstMinimumWidth ?? 500) / 1_000
    #expect(abs(state.monitors[0].workspaces[0].targetScrollOffset - firstWidth - 0.5) < 0.05)
    reconcileWindows(Array(windows.dropFirst()), config: config, viewports: [monitorID: viewport], state: &state)
    settle()
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == 0.5)
    #expect(state.monitors[0].workspaces[0].scrollOffset == 0.5)
  }

  @Test
  func `Reconcile preserves layout when a native tab replaces the window ID`() throws {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    let original = testWindow(
      1, appID: "terminal", title: "First", frame: Rect(x: 0, y: 0, width: 1_200, height: 800),
      monitorID: monitorID, maximumTiledHeight: 900)
    try discoverWindow(original, decision: RuleDecision(), state: &state)
    state.monitors[0].workspaces[0].columns[0].width = .fraction(0.8)
    state.monitors[0].workspaces[0].targetScrollOffset = 240
    state.windows[original.id]?.minimumTiledHeight = 400
    let replacement = testWindow(2, appID: original.appID, title: "Second", frame: original.frame, monitorID: monitorID)
    reconcileWindows(
      [replacement, replacement], config: config, windowIDReplacements: [original.id: replacement.id], state: &state)
    let ws = state.monitors[0].workspaces[0]
    #expect(ws.columns.count == 1 && ws.columns[0].windows == [replacement.id])
    #expect(ws.columns[0].width == .fraction(0.8) && ws.targetScrollOffset == 240)
    #expect(state.selectedWindowID(on: monitorID) == replacement.id)
    #expect(state.windows[original.id] == nil && state.windows[replacement.id]?.maximumTiledHeight == nil)
    #expect(state.windows[replacement.id]?.minimumTiledHeight == 400)
  }

  @Test
  func `Unbounded windows keep full height after repeated short native frames`() throws {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    let window = testWindow(1, appID: "resizable-app", title: "Window", frame: Rect(x: 0, y: 0, width: 800, height: 738), monitorID: monitorID)
    try discoverWindow(window, decision: RuleDecision(), state: &state)
    let viewport = Rect(x: 0, y: 0, width: 2560, height: 1371)
    func layout(_ s: RuntimeState) throws -> Rect {
      try #require(layoutFrames(for: s.monitors[0].workspaces[0], in: s, viewport: viewport)[window.id])
    }
    let requested = try layout(state)
    var provisional = requested; provisional.height = 738
    for _ in 0..<3 {
      state.acceptTiledWindowFrame(provisional, requested: requested, for: window.id, settled: false)
      var observed = window; observed.frame = provisional
      reconcileWindows([observed], config: config, state: &state)
      #expect(state.windows[window.id]?.frame == provisional)
      #expect(state.windows[window.id]?.tiledSizeAcceptance == nil)
      #expect(try layout(state) == requested)
    }
    state.acceptTiledWindowFrame(provisional, requested: requested, for: window.id, settled: true)
    #expect(try layout(state) == requested && state.windows[window.id]?.tiledSizeAcceptance == nil)
  }

  @Test
  func `A width a few points off the request is kept only once settled`() throws {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    let window = testWindow(
      1, appID: "com.mitchellh.ghostty", title: "Terminal", frame: Rect(x: 0, y: 0, width: 800, height: 738), monitorID: monitorID)
    try discoverWindow(window, decision: RuleDecision(), state: &state)
    let requested = Rect(x: 4, y: 34, width: 1270, height: 1356)
    let snapped = Rect(x: 6, y: 34, width: 1268, height: 1356)
    state.acceptTiledWindowFrame(snapped, requested: requested, for: window.id, settled: false)
    #expect(state.windows[window.id]?.tiledSizeAcceptance == nil)
    state.acceptTiledWindowFrame(snapped, requested: requested, for: window.id, settled: true)
    #expect(state.windows[window.id]?.tiledSizeAcceptance == TiledSizeAcceptance(requested: requested, accepted: snapped))
    var observed = window; observed.frame = snapped
    reconcileWindows([observed], config: config, state: &state)
    #expect(state.windows[window.id]?.tiledSizeAcceptance?.accepted == snapped)
  }

  @Test
  func `A settled width far from the request is a bound, not a snap`() throws {
    var state = makeSingleMonitorState(monitorID)
    let window = testWindow(
      1, appID: "com.apple.mail", title: "Mail", frame: Rect(x: 0, y: 0, width: 800, height: 738), monitorID: monitorID)
    try discoverWindow(window, decision: RuleDecision(), state: &state)
    state.acceptTiledWindowFrame(
      Rect(x: 4, y: 34, width: 1200, height: 1356),
      requested: Rect(x: 4, y: 34, width: 1270, height: 1356), for: window.id, settled: true)
    #expect(state.windows[window.id]?.tiledSizeAcceptance == nil)
  }

  @Test
  func `Native bounded tile size settles and mode changes retry the preferred tile`() throws {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    var window = testWindow(
      1, appID: "resizable-app", title: "Panel", frame: Rect(x: 0, y: 0, width: 344, height: 738),
      monitorID: monitorID, maximumTiledHeight: 1371)
    try discoverWindow(window, decision: RuleDecision(), state: &state)
    let viewport = Rect(x: 0, y: 0, width: 2560, height: 1371)
    func layout(_ s: RuntimeState, viewport vp: Rect) throws -> Rect {
      try #require(layoutFrames(for: s.monitors[0].workspaces[0], in: s, viewport: vp)[window.id])
    }
    let requested = try layout(state, viewport: viewport)
    let preferredWidth = state.monitors[0].workspaces[0].columns[0].width
    window.frame = Rect(x: requested.x, y: requested.y, width: 344, height: 738)
    state.acceptTiledWindowFrame(window.frame, requested: requested, for: window.id, settled: false)
    var cachedBeforeWrite = window; cachedBeforeWrite.frame = requested
    reconcileWindows([cachedBeforeWrite], config: config, state: &state)
    #expect(state.windows[window.id]?.tiledSizeAcceptance?.accepted == window.frame)
    for _ in 0..<3 {
      reconcileWindows([window], config: config, state: &state)
      let settled = try layout(state, viewport: viewport)
      #expect(settled.width == window.frame.width && settled.height == window.frame.height)
      state.acceptTiledWindowFrame(window.frame, requested: settled, for: window.id, settled: false)
    }
    #expect(state.monitors[0].workspaces[0].columns[0].width == preferredWidth)
    #expect(try layout(state, viewport: Rect(x: 0, y: 0, width: 1200, height: 900)).height != 738)
    window.frame.height = 900
    reconcileWindows([window], config: config, externallyChangedWindowIDs: [window.id], state: &state)
    #expect(try layout(state, viewport: viewport) == requested)
    window.frame.height = 738
    state.acceptTiledWindowFrame(window.frame, requested: requested, for: window.id, settled: false)
    window.maximumTiledHeight = nil
    reconcileWindows([window], config: config, state: &state)
    #expect(state.windows[window.id]?.maximumTiledHeight == nil && state.windows[window.id]?.tiledSizeAcceptance == nil)
    #expect(try layout(state, viewport: viewport).height == requested.height)
  }

  @Test func `A window served from the snapshot cache keeps the size its app accepted since`() throws {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    let opening = testWindow(1, frame: Rect(x: 40, y: 40, width: 640, height: 440), monitorID: monitorID)
    try discoverWindow(opening, decision: RuleDecision(), state: &state)
    state.updateWindowFrame(Rect(x: 8, y: 8, width: 1_515, height: 1_296), for: opening.id)
    reconcileWindows([opening], config: config, cachedWindowIDs: [opening.id], state: &state)
    #expect(state.windows[opening.id]?.frame.width == 1_515 && state.windows[opening.id]?.frame.height == 1_296)
    reconcileWindows([opening], config: config, state: &state)
    #expect(state.windows[opening.id]?.frame == opening.frame, "A fresh read still replaces it")
  }

  @Test(arguments: [
    (Rect(x: 8, y: 8, width: 304, height: 624), false, 320.0, 640.0),
    (Rect(x: 0, y: 0, width: 430, height: 860), true, 430.0, 860.0),
  ])
  func `Reconcile preserves intrinsic dimensions after layout and adopts external resizes`(
    observedFrame: Rect, externallyChanged: Bool, expectedWidth: Double, expectedHeight: Double
  ) throws {
    let config = Config()
    var state = makeSingleMonitorState(monitorID, config: config)
    let initial = testWindow(
      1, appID: "simulator", title: "Phone", frame: Rect(x: 0, y: 0, width: 320, height: 640),
      monitorID: monitorID, intrinsicSize: true)
    try discoverWindow(initial, decision: RuleDecision(intrinsicSize: true), state: &state)
    let observed = testWindow(1, appID: initial.appID, title: initial.title, frame: observedFrame, monitorID: monitorID)
    reconcileWindows(
      [observed], config: config,
      externallyChangedWindowIDs: externallyChanged ? [initial.id] : [], state: &state)
    #expect(state.windows[initial.id]?.frame.width == expectedWidth)
    #expect(state.windows[initial.id]?.frame.height == expectedHeight)
  }
}
