import AppKit
import DefiConfig
import DefiModel
import Foundation
import Testing

@testable import DefiMacOS
@testable import DefiUI

@MainActor
struct DefiSettingsModelTests {
  @Test
  func onlyExactBundleIdentifiersOfMissingAppsCountAsUninstalled() {
    let rules = [
      Rule(appID: "com.example.gone"), Rule(appID: "com.example.here"), Rule(appID: ".suffix"),
      Rule(appID: "noDot"), Rule(title: "Untitled"),
    ]
    #expect(uninstalledRuleIndices(rules) { $0 == "com.example.here" } == [0])
    // A rule naming a suffix of an installed app still matches it.
    #expect(uninstalledRuleIndices([Rule(appID: "apple.Notes")], known: ["com.apple.Notes"]) { _ in false }.isEmpty)
  }

  @Test
  func windowGapKeepsScreenEdgesWhereTheyWere() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    try Data("[layout]\ngaps = 6\nouter_left_gap = 10\n".utf8).write(to: url)
    let model = DefiSettingsModel(configURL: url)

    model.setWindowGap(20)
    let reloaded = DefiSettingsModel(configURL: url)
    #expect(reloaded.config.layout.gaps == 20)
    #expect(reloaded.config.layout.outerLeftGap == 10)
    #expect(reloaded.config.layout.outerTopGap == 6)
    #expect(reloaded.config.layout.outerRightGap == 6)
    #expect(reloaded.config.layout.outerBottomGap == 6)

    model.setScreenMargin(12, edges: [.left, .right])
    #expect(model.config.layout.outerLeftGap == 12)
    #expect(model.config.layout.outerRightGap == 12)

    model.setScreenMargin(nil, edges: ScreenEdge.allCases)
    #expect(model.config.layout.outerTopGap == nil)
    #expect(model.config.layout.outerLeftGap == nil)
    #expect(model.message == nil)
  }

  @Test
  func displayOverrideEditsTheTableTheFileAlreadyNames() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    try Data("[layout]\ndefault_column_width = 0.7\n\n[layout.monitors.LG]\ndefault_column_width = 0.6\n".utf8)
      .write(to: url)
    let model = DefiSettingsModel(configURL: url)

    model.setMonitorLayout("lg", key: "preset_column_widths", value: "[0.3, 0.6]")
    model.setMonitorLayout("DELL U3818DW", key: "default_column_width", value: "0.7")
    #expect(model.message == nil)
    #expect(model.config.layout.monitors == [
      "LG": MonitorLayoutConfig(defaultColumnWidth: 0.6, presetColumnWidths: [0.3, 0.6]),
      "DELL U3818DW": MonitorLayoutConfig(defaultColumnWidth: 0.7),
    ])
    #expect(try String(contentsOf: url, encoding: .utf8).contains("[layout.monitors.\"DELL U3818DW\"]"))

    // Inheriting one value keeps the table; inheriting both removes it.
    model.setMonitorLayout("LG", key: "default_column_width", value: nil)
    #expect(model.config.layout.monitors["LG"] == MonitorLayoutConfig(presetColumnWidths: [0.3, 0.6]))
    model.setMonitorLayout("LG", key: "preset_column_widths", value: nil)
    model.setMonitorLayout("DELL U3818DW", key: "default_column_width", value: nil)
    #expect(model.config.layout.monitors.isEmpty)
    #expect(try !String(contentsOf: url, encoding: .utf8).contains("layout.monitors"))
  }

  @Test(arguments: ["up", "down", "1"])
  func workspaceRenamePreservesDirectionalAndPositionalShortcuts(name: String) throws {
    let url = try configFile()
    defer { removeConfig(url) }
    let relative = name == "1" ? "move-window-to-workspace-position 1" : "move-window-to-workspace \(name)"
    try Data("""
      [workspaces]
      names = ["\(name)"]
      [keys]
      ctrl-alt-a = "\(relative)"
      ctrl-alt-b = "focus-workspace-name \(name)"
      """.utf8).write(to: url)
    let model = DefiSettingsModel(configURL: url)
    model.renameWorkspace(name, to: "renamed")
    #expect(model.message == nil)
    #expect(model.config.keyOverrides["ctrl-alt-a"] == relative)
    #expect(model.config.keyOverrides["ctrl-alt-b"] == "focus-workspace-name renamed")
  }

  @Test
  func disabledGeneratedShortcutCanRestoreItsDefault() throws {
    let url = configURL()
    defer { removeConfig(url) }
    let model = DefiSettingsModel(configURL: url)
    let row = try #require(model.shortcutRows.first { $0.accelerator == "mod-left" })
    model.removeShortcut(row)
    let disabled = try #require(model.shortcutRows.first { $0.accelerator == row.accelerator })
    #expect(disabled.isEnabled == false)
    #expect(disabled.canRestore)
    model.restoreShortcut(disabled)
    #expect(model.config.keys[row.accelerator] == row.command)
    #expect(model.config.keyOverrides.isEmpty)
  }

  @Test
  func borderColorChangesSaveOnceWithTheLatestValue() throws {
    let url = configURL()
    defer { removeConfig(url) }
    let model = DefiSettingsModel(configURL: url)
    model.setBorderColor("color", hex: "#FF112233")
    model.setBorderColor("color", hex: "#FF445566")
    #expect(model.pendingBorderColors["color"] == "#FF445566")
    #expect(!FileManager.default.fileExists(atPath: url.path))
    model.stopWatching()
    #expect(model.pendingBorderColors.isEmpty)
    #expect(DefiSettingsModel(configURL: url).config.decorations.borders.color == "#FF445566")
  }

  @Test
  func workspaceIconsPersistAndFollowRenameAndDeletion() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    try Data("[workspaces]\nnames = [\"dev\"]\n".utf8).write(to: url)
    let model = DefiSettingsModel(configURL: url)
    #expect(model.config.menuBar.workspaceStyle == .name)
    model.setWorkspaceIcon("dev", symbol: "terminal")
    model.set(table: "menu_bar", key: "workspace_style", value: "\"icon_and_name\"")
    let reloaded = DefiSettingsModel(configURL: url)
    #expect(reloaded.config.workspaces.icons["dev"] == "terminal")
    #expect(reloaded.config.menuBar.workspaceStyle == .iconAndName)
    model.renameWorkspace("dev", to: "code")
    #expect(model.config.workspaces.icons == ["code": "terminal"])
    model.removeWorkspace("code", clearingRuleAssignments: true)
    #expect(model.config.workspaces.icons.isEmpty)
    #expect(model.message == nil)
  }

  @Test
  func everyCommandWithChoicesIsOfferedInSettings() {
    for spec in commandSpecs {
      if case .text(let suggestions) = spec.argument, suggestions.isEmpty { continue }
      #expect(spec.isConfigurable, "\(spec.name) can be bound but Settings never offers it")
    }
  }

  @Test
  func shortcutActionCatalogContainsValidUnassignedActionsAndNamedWorkspaces() throws {
    let commands = SettingsShortcutActions.availableCommands(workspaces: ["dev", "web"])
    #expect(commands.contains("focus-column first"))
    #expect(commands.contains("focus-workspace-name dev"))
    #expect(commands.contains("send-window-to-workspace-name web"))
    #expect(commands.contains("focus-workspace-position 9"))
    #expect(commands.contains("toggle-overview"))
    #expect(commands.contains("center-column"))
    #expect(commands.contains("focus-window-or-workspace up"))
    #expect(commands.contains("focus-window-or-workspace down"))
    #expect(commands.contains("focus-workspace-previous"))
    #expect(commands.contains("set-column-width +10%"))
    #expect(commands.contains("expand-column-to-available-width"))
    for command in commands { _ = try parseCommand(command) }
    let unnamed = SettingsShortcutActions.availableCommands(workspaces: [])
    #expect(!unnamed.contains("focus-workspace-name dev"))
    #expect(unnamed.contains("focus-workspace down"))
  }

  @Test
  func editingARuleWritesPlacementFocusAndTitlePattern() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    try Data("[workspaces]\nnames = [\"chat\"]\n\n[[rules]]\napp_id = \"slack\"\nworkspace = \"chat\"\n".utf8).write(to: url)
    let model = DefiSettingsModel(configURL: url)
    let original = model.config.rules[0]
    var edited = original
    edited.workspace = nil
    edited.monitor = "DELL U2720Q"
    edited.openFocused = false
    edited.titleRegex = "^General$"

    model.updateRule(edited, original: original, originalIndex: 0)
    #expect(model.message == nil)
    #expect(DefiSettingsModel(configURL: url).config.rules == [edited])

    var cleared = edited
    cleared.monitor = nil
    cleared.openFocused = nil
    cleared.titleRegex = nil
    cleared.followFocus = true
    model.updateRule(cleared, original: edited, originalIndex: 0)
    #expect(DefiSettingsModel(configURL: url).config.rules == [cleared])
  }

  @Test
  func dragReorderingPreservesRulesAndWorkspaceAssignments() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    try Data("""
      [workspaces]
      names = ["dev", "web", "tools"]
      monitors = { dev = 2 }
      [[rules]]
      app_id = "first" # keep first comment
      workspace = "dev"
      [[rules]]
      app_id = "second" # keep second comment
      window = "force-floating"
      [[rules]]
      app_id = "third"
      window = "force-tiled"
      """.utf8).write(to: url)
    let model = DefiSettingsModel(configURL: url)
    let ids = model.ruleRows.map(\.id)

    model.reorderRules([ids[0]], before: nil)
    #expect(model.config.rules.map(\.appID) == ["second", "third", "first"])
    #expect(model.ruleRows.map(\.id) == [ids[1], ids[2], ids[0]])
    model.reorderRules([ids[2], ids[0]], before: ids[1])
    #expect(model.ruleRows.map(\.id) == [ids[2], ids[0], ids[1]])
    let source = try String(contentsOf: url, encoding: .utf8)
    #expect(source.contains("app_id = \"first\" # keep first comment"))
    #expect(source.contains("app_id = \"second\" # keep second comment"))

    model.reorderWorkspaces(["dev"], before: nil)
    #expect(model.config.workspaces.names == ["web", "tools", "dev"])
    #expect(model.config.workspaces.monitors["dev"] == 2)
    #expect(model.config.rules[1].workspace == "dev")
    model.reorderWorkspaces(["tools", "dev"], before: "web")
    #expect(model.config.workspaces.names == ["tools", "dev", "web"])
    let saved = try Data(contentsOf: url)
    model.reorderWorkspaces(["missing"], before: "web")
    model.reorderRules([UUID()], before: ids[0])
    #expect(try Data(contentsOf: url) == saved)
    #expect(model.message == nil)
  }

  @Test
  func modDisplayDoesNotChangeShortcutMeaning() {
    let hyper = ["mod": "ctrl+alt+cmd"]
    #expect(shortcutKeyLabel("mod-shift-k", aliases: hyper, displayMod: true) == "✧⇧K")
    #expect(shortcutKeyLabel("ctrl-alt-cmd-k", aliases: hyper, displayMod: true) == "✧K")
    #expect(shortcutKeyLabel("mod-k", aliases: hyper) == "⌃⌥⌘K")
    let mod = ["mod": "ctrl+alt"]
    #expect(shortcutKeyLabel("ctrl-alt-cmd-k", aliases: mod, displayMod: true) == "✧⌘K")
    #expect(shortcutKeyLabel("ctrl-k", aliases: mod, displayMod: true) == "⌃K")
    #expect(shortcutKeyLabel("alt-k", aliases: [:]) == "⌥K")
  }

  @Test
  func recordedKeysMatchHotkeyEngine() throws {
    for code in acceleratorKeyCodes.values {
      let accelerator = try #require(
        recordedAccelerator(
          keyCode: code, modifiers: [.control, .option, .shift, .command, .capsLock]
        ))
      let key = try Key(accelerator: accelerator, aliases: [:])
      #expect(key.code == code)
      #expect(
        key.modifierBits
          == hotKeyModifierBits([
            .maskControl, .maskAlternate, .maskShift, .maskCommand,
          ]))
    }
    #expect(recordedAccelerator(keyCode: 0, modifiers: []) == nil)
    #expect(recordedAccelerator(keyCode: 0, modifiers: [.shift]) == nil)
    #expect(recordedAccelerator(keyCode: 53, modifiers: [.command]) == nil)
  }

  @Test
  func recordingRejectsOccupiedShortcutAndPreservesFile() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    let original = Data("# Keep my settings\n".utf8)
    try original.write(to: url)
    let model = DefiSettingsModel(configURL: url)
    let rows = model.shortcutRows
    let first = try #require(rows.first)
    let other = try #require(rows.dropFirst().first)
    model.saveShortcut(first, accelerator: other.accelerator, command: first.command)
    #expect(try Data(contentsOf: url) == original)
    #expect(model.message?.contains("already used") == true)

    let recorded = try #require(recordedAccelerator(keyCode: 7, modifiers: [.control, .option]))
    model.saveShortcut(first, accelerator: recorded, command: first.command)
    #expect(model.config.keys[recorded] == first.command)
    #expect(model.config.keys[first.accelerator] == nil)
    let moved = try #require(model.shortcutRows.first { $0.accelerator == recorded })
    model.restoreShortcut(moved)
    #expect(model.config.keys[first.accelerator] == first.command)
    #expect(model.config.keys[recorded] == nil)
  }

  @Test
  func recordingRejectsAChordHeldUnderAnotherName() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    let model = DefiSettingsModel(configURL: url)
    let french = try #require(keyboardLayout(inputSourceID: "com.apple.keylayout.French", keyboardType: 91))
    model.followKeyboardLayout { french }
    // On French `ctrl-alt-leftbracket` falls back to the `^` key, which `ctrl-alt-^` also names.
    let row = try #require(model.shortcutRows.first { $0.accelerator == "mod-f" })
    model.saveShortcut(row, accelerator: "ctrl-alt-^", command: row.command)
    #expect(model.message?.contains("already used") == true)
    #expect(model.config.keys["ctrl-alt-^"] == nil)
  }

  @Test
  func changingACommandKeepsItsLayoutChord() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    let model = DefiSettingsModel(configURL: url)
    let french = try #require(keyboardLayout(inputSourceID: "com.apple.keylayout.French", keyboardType: 91))
    model.followKeyboardLayout { french }
    let row = try #require(model.shortcutRows.first { $0.accelerator == "mod-shift-period" })
    model.saveShortcut(row, accelerator: row.accelerator, command: "center-column")
    #expect(model.message?.contains("already used") != true)
    #expect(model.config.keys["alt-ctrl-shift-period"] == "center-column")
  }

  @Test
  func recordingEveryExistingCombinationKeepsItsBinding() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    let original = Data("mod = \"ctrl+alt+cmd\"\n".utf8)
    try original.write(to: url)
    let model = DefiSettingsModel(configURL: url)
    let aliases = model.config.modifierAliases
    func sameAccelerator(_ lhs: String, _ rhs: String) -> Bool {
      normalizedAccelerator(lhs, aliases: aliases) == normalizedAccelerator(rhs, aliases: aliases)
    }
    var recordings: [(accelerator: String, recorded: String)] = []
    for row in model.shortcutRows {
      let key = try Key(accelerator: row.accelerator, aliases: aliases)
      let recorded = try #require(recordedAccelerator(
        keyCode: key.code, modifiers: NSEvent.ModifierFlags(rawValue: UInt(key.modifierBits))))
      #expect(try Key(accelerator: recorded, aliases: aliases) == key, "Re-recording \(row.command): \(row.accelerator)")
      #expect(!model.config.keys.keys.contains { $0 != row.accelerator && sameAccelerator($0, recorded) },
        "Re-recording \(row.command): \(row.accelerator) names another binding")
      recordings.append((row.accelerator, recorded))
    }
    // Saving takes one path for every recording spelled as its row is, and another for each respelled one.
    let respelled = recordings.filter { !sameAccelerator($0.recorded, $0.accelerator) }
    for (accelerator, recorded) in recordings.prefix(1) + respelled {
      let row = try #require(model.shortcutRows.first { $0.accelerator == accelerator })
      let boundCommands = model.config.keys.values.sorted()
      model.saveShortcut(row, accelerator: recorded, command: row.command)
      #expect(model.message == nil, "Re-recording \(row.command): \(accelerator)")
      #expect(model.config.keys.values.sorted() == boundCommands,
        "Re-recording \(row.command): \(accelerator) changed the bound commands")
    }
  }

  @Test
  func recordingSameShortcutAgainIsIdempotent() throws {
    let url = configURL()
    defer { removeConfig(url) }
    let model = DefiSettingsModel(configURL: url)
    let original = try #require(model.shortcutRows.first)
    model.saveShortcut(original, accelerator: "ctrl-alt-x", command: original.command)
    let saved = try Data(contentsOf: url)
    let current = try #require(model.shortcutRows.first { $0.accelerator == "alt-ctrl-x" })
    model.saveShortcut(current, accelerator: "option-control-x", command: current.command)
    #expect(model.message == nil)
    #expect(try Data(contentsOf: url) == saved)
    let respelled = try #require(model.shortcutRows.first { $0.accelerator == "alt-ctrl-x" })
    model.saveShortcut(respelled, accelerator: "ctrl-alt-x", command: respelled.command)
    #expect(model.message == nil)
    #expect(try Data(contentsOf: url) == saved)
    model.saveShortcut(respelled, accelerator: original.accelerator, command: respelled.command)
    #expect(model.message == nil)
    #expect(model.config.keys[original.accelerator] == original.command)
    #expect(model.config.keyOverrides.isEmpty)
    #expect(model.config.disabledKeys.isEmpty)
  }

  @Test
  func editsWriteOnlyValidConfiguration() throws {
    let missing = configURL()
    defer { removeConfig(missing) }
    DefiSettingsModel(configURL: missing).set(table: "layout", key: "gaps", value: "16")
    #expect(try Config.load(from: missing).layout.gaps == 16)

    let url = try configFile()
    defer { removeConfig(url) }
    let original = Data("[layout]\ngaps = 8 # keep\n".utf8)
    try original.write(to: url)
    let model = DefiSettingsModel(configURL: url)
    model.set(table: "layout", key: "gaps", value: "300")
    #expect(try Data(contentsOf: url) == original)
    #expect(model.config.layout.gaps == 8)
    #expect(model.message?.hasPrefix("Settings could not be saved") == true)
  }

  @Test
  func gestureSettingsPreventAndResolveConflicts() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    try Data("""
      [input]
      scroll_gestures = true
      scroll_gesture_fingers = 4
      scroll_gesture_modifier = "none"
      overview_gesture = true
      overview_gesture_fingers = 4
      """.utf8).write(to: url)
    let model = DefiSettingsModel(configURL: url)
    #expect(model.config.input.overviewSwipesMoveStrip)

    model.setScrollGesturesEnabled(false)
    model.setScrollGesturesEnabled(true)
    #expect(!model.config.input.scrollGestures)

    model.setScrollGestureFingers(2)
    model.setScrollGesturesEnabled(true)
    model.setScrollGestureFingers(4)
    #expect(model.config.input.scrollGestures)
    #expect(model.config.input.scrollGestureFingers == 2)
    #expect(model.config.scrollGestureModifier != "none")
    #expect(model.config.input.overviewGestureActive)

    model.setScrollGestureFingers(3)
    model.setOverviewGestureFingers(3)
    #expect(try Config.load(from: url).input.overviewGestureFingers == 4)
    model.setOverviewGestureFingers(nil)
    model.setScrollGestureFingers(4)
    model.setOverviewGestureFingers(3)
    #expect(try Config.load(from: url).input.overviewGestureActive)
  }

  @Test
  func externalReplacementRefreshesAndWinsOverPendingWrite() throws {
    let url = try configFile()
    defer { removeConfig(url) }
    try Data("[layout]\ngaps = 8\n".utf8).write(to: url)
    let model = DefiSettingsModel(configURL: url)
    try Data("[layout]\ngaps = 10\n".utf8).write(to: url, options: .atomic)
    model.refreshExternalChanges()
    #expect(model.config.layout.gaps == 10)

    let external = Data("[layout]\ngaps = 12\n".utf8)
    try external.write(to: url, options: .atomic)
    model.set(table: "layout", key: "outer_top_gap", value: "20")
    #expect(try Data(contentsOf: url) == external)
    #expect(model.config.layout.gaps == 12)
    #expect(model.message?.contains("changed outside Settings") == true)
  }

  private func configURL() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "config.toml")
  }

  private func configFile() throws -> URL {
    let url = configURL()
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    return url
  }

  private func removeConfig(_ url: URL) {
    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
  }
}
