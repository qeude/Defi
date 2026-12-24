import DefiModel
import Testing

struct ModelTests {
  @Test(arguments: [
    ("focus-column left", Command.focusColumn(.left)),
    ("focus-column first", Command.focusColumn(.first)),
    ("focus-window last", Command.focusWindow(.last)),
    ("focus-window-or-workspace up", Command.focusWindowOrWorkspace(.up)),
    ("focus-window-or-workspace down", Command.focusWindowOrWorkspace(.down)),
    ("move-window-or-to-workspace up", Command.moveWindowOrToWorkspace(.up)),
    ("move-column last", Command.moveColumn(.last)),
    ("move-window down", Command.moveWindow(.down)),
    ("consume-or-expel-window left", Command.consumeOrExpelWindow(.left)),
    ("swap-window right", Command.swapWindow(.right)),
    ("move-column-to-monitor left", Command.moveColumnToMonitor(.left)),
    ("move-window-to-monitor up", Command.moveWindowToMonitor(.up)),
    ("focus-column-or-monitor left", Command.focusColumnOrMonitor(.left)),
    ("move-column-or-to-monitor right", Command.moveColumnOrToMonitor(.right)),
    ("focus-floating next", Command.focusFloating(.next)),
    ("workspace sim", Command.switchWorkspace(WorkspaceID(rawValue: "sim"))),
    ("focus-workspace down", Command.focusWorkspace(.relative(.down))),
    ("focus-workspace-position 4", Command.focusWorkspace(.position(4))),
    ("focus-workspace-previous", Command.focusWorkspace(.lastActive)),
    ("focus-window-previous", Command.focusWindowPrevious),
    ("recent-windows next", Command.recentWindows(.next)),
    ("recent-windows prev", Command.recentWindows(.previous)),
    ("recent-windows next app", Command.recentWindows(.nextInApp)),
    ("recent-windows prev app", Command.recentWindows(.previousInApp)),
    ("recent-windows scope next", Command.recentWindows(.scopeNext)),
    ("recent-windows confirm", Command.recentWindows(.confirm)),
    ("recent-windows cancel", Command.recentWindows(.cancel)),
    (
      "move-column-to-workspace up",
      Command.moveColumnToWorkspace(.relative(.up), follow: true)
    ),
    (
      "move-column-to-workspace-name up",
      Command.moveColumnToWorkspace(.named("up"), follow: true)
    ),
    (
      "move-window-to-workspace down",
      Command.moveWindowToWorkspaceTarget(.relative(.down), follow: true)
    ),
    (
      "send-window-to-workspace-position 3",
      Command.moveWindowToWorkspaceTarget(.position(3), follow: false)
    ),
    ("reorder-workspace down", Command.reorderWorkspace(.down)),
    ("move-workspace-to-monitor right", Command.moveWorkspaceToMonitor(.right)),
    ("focus-monitor left", Command.focusMonitor(.left)),
    ("focus-monitor next", Command.focusMonitor(.next)),
    ("move-column-to-monitor previous", Command.moveColumnToMonitor(.previous)),
    ("move-window-to-monitor next", Command.moveWindowToMonitor(.next)),
    ("move-workspace-to-monitor previous", Command.moveWorkspaceToMonitor(.previous)),
    ("maximize-column", Command.maximizeColumn),
    ("set-column-width +5%", Command.setColumnWidth(.adjust(.fraction(0.05)))),
    ("set-column-width -10%", Command.setColumnWidth(.adjust(.fraction(-0.1)))),
    ("set-column-width 60%", Command.setColumnWidth(.set(.fraction(0.6)))),
    ("set-column-width 960", Command.setColumnWidth(.set(.pixels(960)))),
    ("set-column-width -40", Command.setColumnWidth(.adjust(.pixels(-40)))),
    ("expand-column-to-available-width", Command.expandColumnToAvailableWidth),
    ("center-column", Command.centerColumn),
    ("center-visible-columns", Command.centerVisibleColumns),
    ("pin-column left", Command.pinColumn(.left)),
    ("pin-column right", Command.pinColumn(.right)),
    ("toggle-column-tabbed-display", Command.toggleColumnTabbedDisplay),
    ("toggle-floating", Command.toggleFloating),
    ("toggle-scratchpad", Command.toggleScratchpad),
    ("toggle-scratchpad-window", Command.toggleScratchpadWindow),
    ("activate-floating", Command.activateFloating),
    ("activate-window", Command.activateWindow),
    ("toggle-overview", Command.toggleOverview),
    ("toggle-cheatsheet", Command.toggleCheatsheet),
    ("open-settings", Command.openSettings),
    (" spawn-sh  defi  focus-column left | tee \"a  b\" ", Command.spawnShell("defi  focus-column left | tee \"a  b\"")),
    ("focus-window-id 42", Command.focusWindowID(WindowID(rawValue: 42))),
    ("close-window", Command.closeWindow(nil)),
    ("close-window 42", Command.closeWindow(WindowID(rawValue: 42))),
    ("set-window-height 40%", Command.setWindowHeight(.share(0.4))),
    ("set-window-height +10%", Command.setWindowHeight(.adjust(0.1))),
    ("set-window-height -5%", Command.setWindowHeight(.adjust(-0.05))),
    ("set-window-height 420", Command.setWindowHeight(.points(420))),
    ("reset-window-height", Command.resetWindowHeight),
    ("switch-preset-window-height", Command.switchPresetWindowHeight),
  ])
  func `Parses shared commands`(
    testCase: (input: String, expected: Command)
  ) throws {
    #expect(try parseCommand(testCase.input) == testCase.expected)
  }

  @Test(arguments: [
    ("move-window right", CommandParseError.invalidDirection("right")),
    ("consume-or-expel-window next", .invalidDirection("next")),
    ("swap-window up", .invalidDirection("up")),
    ("move-column-to-monitor first", .invalidDirection("first")),
    ("focus-window-or-workspace next", .invalidDirection("next")),
    ("move-window-or-to-workspace left", .invalidDirection("left")),
    ("recent-windows left", .invalidDirection("left")),
    ("recent-windows next window", .invalidDirection("next window")),
    ("focus-column-or-monitor up", .invalidDirection("up")),
    ("move-column-or-to-monitor first", .invalidDirection("first")),
    ("pin-column up", .invalidDirection("up")),
    ("pin-column", .missingArgument("edge")),
    ("focus-window-or-workspace", .missingArgument("direction")),
    ("toggle-fullscreen", .unknownCommand("toggle-fullscreen")),
    ("set-column-width", .missingArgument("width")),
    ("spawn-sh   ", .missingArgument("command")),
    ("set-column-width 0", .invalidWidth("0")),
    ("set-column-width 0%", .invalidWidth("0%")),
    ("set-column-width wide", .invalidWidth("wide")),
    ("set-column-width +-5%", .invalidWidth("+-5%")),
    ("set-column-width 1e3", .invalidWidth("1e3")),
    ("set-column-width inf", .invalidWidth("inf")),
    ("focus-window-id safari", .invalidWindowID("safari")),
    ("close-window safari", .invalidWindowID("safari")),
    ("set-window-height", .missingArgument("height")),
    ("set-window-height 0%", .invalidHeight("0%")),
    ("set-window-height 150%", .invalidHeight("150%")),
    ("set-window-height -300", .invalidHeight("-300")),
    ("set-window-height +-5%", .invalidHeight("+-5%")),
    ("set-window-height tall", .invalidHeight("tall")),
  ])
  func `Rejects invalid directions and obsolete commands`(input: String, error: CommandParseError) {
    #expect(throws: error) { try parseCommand(input) }
  }

  @Test(arguments: [
    ("place-window 7 column dev 2", DaemonVerb.placeWindow(WindowID(rawValue: 7), .column(workspace: "dev", index: 2))),
    ("place-window focused stack current 1 3", .placeWindow(nil, .stack(workspace: "current", column: 1, row: 3))),
    ("place-window 7 floating a 10 20 300 200",
      .placeWindow(WindowID(rawValue: 7), .floating(workspace: "a", frame: Rect(x: 10, y: 20, width: 300, height: 200)))),
    ("place-window 7 new-workspace 2 1", .placeWindow(WindowID(rawValue: 7), .newWorkspace(display: 2, position: 1))),
    ("on-window 7 set-column-width 50%", .onWindow(WindowID(rawValue: 7), command: "set-column-width 50%")),
    ("wait-idle", .waitIdle(timeoutSeconds: defaultWaitIdleSeconds)),
    ("wait-idle 0.5", .waitIdle(timeoutSeconds: 0.5)),
    ("status --json", .status(json: true)),
  ])
  func `Parses scripting verbs`(testCase: (input: String, expected: DaemonVerb)) throws {
    #expect(try parseVerb(testCase.input) == .daemon(testCase.expected))
  }

  @Test(arguments: [
    ("place-window 7 column dev 0", CommandParseError.invalidPosition("0")),
    ("place-window window column dev 1", .invalidWindowID("window")),
    ("place-window 7 diagonal", .missingArgument("column|stack|floating|new-workspace")),
    ("place-window 7 stack dev 1", .missingArgument("stack <workspace> <column> <row>")),
    ("on-window 7", .missingArgument("command")),
    ("wait-idle 0", .invalidValue("0")),
    ("wait-idle 61", .invalidValue("61")),
  ])
  func `Rejects malformed scripting verbs`(input: String, error: CommandParseError) {
    #expect(throws: error) { try parseVerb(input) }
  }

  @Test
  func `Every verb has a summary and a JSON flag only where it takes one`() {
    for spec in verbSpecs {
      #expect(!spec.summary.isEmpty, "\(spec.name) has no summary")
    }
    #expect(verbSpecs.filter(\.acceptsJSON).map(\.name).sorted() == ["list-windows", "list-workspaces", "status"])
    #expect(!verbIsAllowedOverIPC("on-window 7 spawn-sh echo"))
  }

  @Test
  func `Suggests the closest verbs for a typo`() {
    #expect(verbSuggestions(for: "focus-colum").first == "focus-column")
    #expect(verbSuggestions(for: "wokspace").first == "workspace")
    #expect(verbSuggestions(for: "zzzzzzzz").isEmpty)
  }

  @Test
  func `Client verbs are not layout commands`() {
    #expect(isClientVerb("diagnostic-mark"))
    #expect(!isClientVerb(" diagnostic-mark"))
    #expect(!isClientVerb("diagnostic-mark extra"))
    #expect(!isClientVerb("focus-column left"))
    #expect(!isClientVerb("diagnostic"))
    #expect(throws: CommandParseError.unknownCommand("diagnostic-mark")) {
      try parseCommand("diagnostic-mark")
    }
    #expect(throws: CommandParseError.missingArgument("diagnostic-mark")) {
      try parseVerb("diagnostic-mark extra")
    }
  }

  @Test
  func `Single-window activation fallback is unambiguous`() {
    let frame = Rect(x: 0, y: 0, width: 10, height: 10)
    let solo = Window(
      id: WindowID(rawValue: 1), appID: "a", title: "solo",
      frame: frame, processID: 42
    )
    let other = Window(
      id: WindowID(rawValue: 2), appID: "b", title: "other",
      frame: frame, processID: 43
    )
    let sibling = Window(
      id: WindowID(rawValue: 3), appID: "a", title: "sibling",
      frame: frame, processID: 42
    )
    #expect(singleManagedWindowID(processID: 42, in: [solo, other]) == solo.id)
    #expect(singleManagedWindowID(processID: 42, in: [solo, sibling, other]) == nil)
    #expect(singleManagedWindowID(processID: 99, in: [solo, other]) == nil)
    #expect(singleManagedWindowID(processID: nil, in: [solo]) == nil)
    #expect(singleManagedWindowID(processID: 42, in: []) == nil)
  }

  @Test
  func `Sending a column does not follow it`() {
    #expect(Command.moveColumnToWorkspace(.named("web"), follow: true).followsWindowMove)
    #expect(!Command.moveColumnToWorkspace(.named("web"), follow: false).followsWindowMove)
  }

  @Test(arguments: [
    (Command.moveColumn(.right), true),
    (Command.moveWindow(.down), true),
    (Command.cycleWidth(.next), true),
    (Command.maximizeColumn, true),
    (Command.setColumnWidth(.set(.fraction(0.5))), true),
    (Command.expandColumnToAvailableWidth, true),
    (Command.setWindowHeight(.adjust(0.1)), true),
    (Command.resetWindowHeight, true),
    (Command.centerColumn, false),
    (Command.centerVisibleColumns, false),
    (Command.focusWindowOrWorkspace(.down), false),
    (Command.focusWorkspace(.lastActive), false),
    (Command.toggleFloating, true),
    (Command.joinWindow(.left), true),
    (Command.unjoinWindows, true),
    (Command.consumeOrExpelWindow(.left), true),
    (Command.swapWindow(.right), true),
    (Command.focusColumn(.right), false),
    (Command.toggleOverview, false),
  ])
  func selectedLayoutEditsAnimate(testCase: (command: Command, expected: Bool)) {
    #expect(testCase.command.editsSelectedLayout == testCase.expected)
  }

  @Test(arguments: [
    (Command.moveColumnToMonitor(.right), true),
    (Command.moveWindowToMonitor(.right), true),
    (Command.moveWorkspaceToMonitor(.right), true),
    (Command.sendWindowToWorkspace(WorkspaceID(rawValue: "2")), true),
    (Command.moveColumnToWorkspace(.relative(.down), follow: false), true),
    (Command.moveColumnToWorkspace(.relative(.down), follow: true), false),
    (Command.centerColumn, false),
  ])
  func onlyWindowMovesAnimateWithoutEditingTheSelection(testCase: (command: Command, expected: Bool)) {
    #expect(testCase.command.editsSelectedLayout == false)
    #expect(testCase.command.animatesManagedLayout == testCase.expected)
  }
}
