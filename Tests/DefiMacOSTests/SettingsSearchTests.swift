import DefiConfig
import Foundation
import Testing

@testable import DefiMacOS
@testable import DefiUI

struct SettingsSearchTests {
  @Test func sidebarGroupsListEveryPageOnceInOrder() {
    #expect(SettingsPage.sidebarGroups.flatMap(\.pages) == SettingsPage.allCases)
  }

  @Test(arguments: [
    ("version", .option(.about)), ("github", .option(.about)), ("updates", .option(.automaticUpdates)),
    ("sponsor", .option(.about)), ("triage", .option(.logs)),
    ("release notes", .option(.about)), ("default gap", .option(.screenMargins)),
    ("gap between windows", .option(.screenMargins)), ("outer_left_gap", .option(.screenMargins)),
    ("screen margins", .option(.screenMargins)), ("enable animations", .option(.animations)),
    ("preset_window_heights", .option(.heightPresets)), ("height presets", .option(.heightPresets)),
    ("animation.stiffness", .option(.animationStiffness)), ("overshoot", .option(.animationDamping)),
    ("center lone column", .option(.centerLoneColumn)),
    ("parked window edges", .option(.hideParkedEdges)),
    ("layout.always_center_single_column", .option(.centerLoneColumn)), ("single column", .option(.centerLoneColumn)),
  ] as [(String, SettingsDestination)])
  func queryFindsDestinationFirst(query: String, destination: SettingsDestination) {
    let results = SettingsSearchCatalog.results(matching: query, config: Config(), shortcuts: [])
    #expect(results.first?.destination == destination)
  }

  @Test(arguments: ["display gaps", "monitor outer gap", "per-display layout", "layout.monitors"])
  func findsPerDisplayLayout(query: String) {
    let results = SettingsSearchCatalog.results(matching: query, config: Config(), shortcuts: [])
    #expect(results.first?.destination == .option(.displayLayouts))
  }

  @Test(arguments: ["  RESERVED_TOP \n", "Layout.reserved_top", "reserved top area"])
  func findsOptionByLabelAndConfigKey(query: String) throws {
    let results = SettingsSearchCatalog.results(matching: query, config: Config(), shortcuts: [])
    let result = try #require(results.first)
    #expect(result.destination == .option(.reservedTop))
    #expect(result.title == "Reserved top area")
    #expect(result.context == "Layout")
    #expect(result.destination.anchor == .option(.reservedTop))
  }

  // Blank queries keep every shortcut; separator-only and unknown queries match nothing.
  @Test(arguments: [
    ("", true), (" \n \t", true), (" \n ", true), ("unfindable-value", false),
    ("---", false), ("___", false), ("+++", false), (" -_+ \n", false),
  ])
  func queriesWithoutSearchResults(query: String, keepsShortcuts: Bool) {
    #expect(SettingsSearchCatalog.results(matching: query, config: Config(), shortcuts: []).isEmpty)
    let commands = ["focus-column left", "focus-column right", "reload"]
    #expect(commands.filter(SettingsShortcutFilter.query(query).includes) == (keepsShortcuts ? commands : []))
  }

  @Test(arguments: ["mod-left", "control+option+command+left", "⌃⌥⌘←", "✧←"])
  func findsConfiguredCombinationAndAliases(query: String) throws {
    var config = Config()
    config.mod = "ctrl+alt+cmd"
    let rows = [binding("mod-left", "focus-column left")]
    let results = SettingsSearchCatalog.results(matching: query, config: config, shortcuts: rows)
    let result = try #require(results.first)
    #expect(result.destination == .shortcut("focus-column left"))
    #expect(result.title == "Column left")
    #expect(result.detail == "⌃⌥⌘←")
    #expect(result.destination.anchor == .keyboardShortcuts)
  }

  @Test
  func includesUnassignedCustomAndWorkspaceCommandsWithoutDuplicateActions() throws {
    var config = Config()
    config.workspaces.names = ["design"]
    let rows = [
      binding("ctrl-a", "focus-column left"), binding("ctrl-b", "focus-column left"),
      binding("ctrl-c", "focus-workspace-position 12"), binding("ctrl-d", "reload"),
    ]
    let commands = SettingsSearchCatalog.shortcutResults(config: config, shortcuts: rows)
    let left = try #require(commands.first { $0.destination == .shortcut("focus-column left") })
    #expect(commands.filter { $0.destination == .shortcut("focus-column left") }.count == 1)
    #expect(left.detail == "⌃A · ⌃B")
    #expect(commands.contains { $0.destination == .shortcut("reload") })
    #expect(commands.contains { $0.destination == .shortcut("focus-workspace-position 12") })
    let workspace = SettingsSearchCatalog.results(matching: "focus workspace name design", config: config, shortcuts: rows)
    #expect(workspace.map(\.destination) == [.shortcut("focus-workspace-name design")])
    let unassigned = try #require(commands.first { $0.destination == .shortcut("toggle-overview") })
    #expect(unassigned.detail == "Not assigned")
  }

  @Test
  func disabledBindingsRemainFindableAndAreLabelledDisabled() throws {
    let rows = [binding("alt-left", "focus-column left", enabled: false)]
    let results = SettingsSearchCatalog.results(matching: "alt-left", config: Config(), shortcuts: rows)
    let result = try #require(results.first)
    #expect(result.destination == .shortcut("focus-column left"))
    #expect(result.detail == "⌥← (Disabled)")
  }

  @Test
  func shortcutRevealUsesExactCommandUntilLocalSearchIsEdited() {
    let commands = ["focus-column left", "focus-column left extra", "focus-column right"]
    let exact = SettingsShortcutFilter.command("focus-column left")
    #expect(commands.filter(exact.includes) == ["focus-column left"])
    #expect(exact.text == "focus-column left")
    let query = SettingsShortcutFilter.query("  FOCUS-COLUMN  ")
    #expect(commands.filter(query.includes) == commands)
  }

  // A page switch keeps a typed shortcut search; an option on the Keyboard page needs the full list.
  @Test(arguments: [
    (.page(.keyboard), .query("cen"), nil),
    (.page(.general), .query("cen"), nil),
    (.option(.cheatsheet), .query("cen"), .query("")),
    (.option(.cheatsheet), .query(" "), nil),
    (.page(.keyboard), .command("center-column"), .query("")),
    (.shortcut("center-column"), .query("cen"), .command("center-column")),
    (.shortcut("gone"), .command("center-column"), .query("")),
    (.shortcut("gone"), .query("cen"), nil),
  ] as [(SettingsDestination, SettingsShortcutFilter, SettingsShortcutFilter?)])
  func revealSetsTheShortcutSearch(
    destination: SettingsDestination, current: SettingsShortcutFilter, expected: SettingsShortcutFilter?
  ) {
    #expect(shortcutFilter(revealing: destination, from: current, commands: ["center-column"]) == expected)
  }

  @Test
  func workspaceFieldsAndActionsFollowCurrentConfiguration() {
    var config = Config()
    config.workspaces.names = ["design"]
    config.workspaces.monitors["design"] = 2
    let results = SettingsSearchCatalog.results(matching: "workspace icon design", config: config, shortcuts: [])
    #expect(results.map(\.destination) == [.workspace(name: "design", field: .icon)])
    let number = SettingsSearchCatalog.results(matching: "display number design", config: config, shortcuts: [])
    #expect(number.map(\.destination) == [.workspace(name: "design", field: .displayNumber)])
    config.workspaces.names = ["code"]
    config.workspaces.monitors = [:]
    #expect(SettingsSearchCatalog.results(matching: "workspace icon design", config: config, shortcuts: []).isEmpty)
    #expect(SettingsSearchCatalog.results(matching: "display number code", config: config, shortcuts: []).isEmpty)
    let renamed = SettingsSearchCatalog.results(matching: "workspace icon code", config: config, shortcuts: [])
    #expect(renamed.map(\.destination) == [.workspace(name: "code", field: .icon)])
    let shortcut = SettingsSearchCatalog.results(matching: "focus workspace name code", config: config, shortcuts: [])
    #expect(shortcut.map(\.destination) == [.shortcut("focus-workspace-name code")])
  }

  @Test
  func removedDynamicDestinationsFallBackToTheirPage() {
    var config = Config()
    config.workspaces.names = ["design"]
    config.workspaces.monitors["design"] = 2
    let target = SettingsDestination.workspace(name: "design", field: .displayNumber)
    #expect(SettingsSearchCatalog.contains(target, config: config, shortcuts: []))
    config.workspaces.monitors = [:]
    #expect(!SettingsSearchCatalog.contains(target, config: config, shortcuts: []))
    #expect(target.page == .workspaces)
    let custom = SettingsDestination.shortcut("focus-workspace-position 12")
    #expect(SettingsSearchCatalog.contains(custom, config: config,
      shortcuts: [binding("ctrl-a", "focus-workspace-position 12")]))
    #expect(!SettingsSearchCatalog.contains(custom, config: config, shortcuts: []))
    #expect(custom.page == .keyboard)
  }

  private func binding(_ accelerator: String, _ command: String, enabled: Bool = true) -> SettingsShortcutRow {
    SettingsShortcutRow(accelerator: accelerator, command: command, defaultAccelerator: nil,
      canRestore: !enabled, isEnabled: enabled)
  }

  @Test func presetAddMenuOffersNoDuplicateOrOutOfRangeValue() {
    #expect(PresetKind.height.addableChoices(to: [0.33, 0.50, 0.66]) == [25, 67, 75])
    #expect(PresetKind.width.addableChoices(to: [0.33, 0.50, 0.66, 0.80]) == [25, 67, 75, 100])
    #expect(PresetKind.duplicates(50, in: [0.33, 0.50, 0.66], except: 0))
    #expect(!PresetKind.duplicates(50, in: [0.33, 0.50, 0.66], except: 1), "an unchanged edit is not a duplicate")
  }
}
