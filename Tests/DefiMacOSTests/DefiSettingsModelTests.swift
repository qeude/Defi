import AppKit
import DefiConfig
import DefiModel
import Foundation
import Observation
import os
import SwiftUI
import Testing

@testable import DefiMacOS
@testable import DefiUI

@MainActor
struct DefiSettingsModelTests {
  private func withConfig(
    _ toml: String? = nil, createDirectory: Bool = true,
    _ body: (URL, DefiSettingsModel) throws -> Void
  ) throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "config.toml")
    if createDirectory || toml != nil {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    if let toml { try Data(toml.utf8).write(to: url) }
    try body(url, DefiSettingsModel(configURL: url))
  }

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
  func numberFieldLeftAsItWasCommitsNothing() {
    let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
    var commits: [Double] = []
    let field = fieldBinding(100.0 / 3, format: format) { commits.append($0) }
    field.wrappedValue = 33.33
    #expect(commits.isEmpty, "Losing focus commits the rounded value the field shows")
    field.wrappedValue = 33.34
    #expect(commits == [33.34])
  }

  @Test
  func windowGapKeepsScreenEdgesWhereTheyWere() throws {
    let source = "[layout]\ngaps = 6\nouter_left_gap = 10\n"
    try withConfig(source) { url, model in
      model.setWindowGap(6)
      try #expect(String(contentsOf: url, encoding: .utf8) == source, "Leaving the field as it was writes nothing")
      model.setWindowGap(20)
      let reloaded = DefiSettingsModel(configURL: url)
      #expect(reloaded.config.layout.gaps == 20)
      #expect(reloaded.config.layout.outerLeftGap == 10)
      #expect(reloaded.config.layout.outerTopGap == 6)
      #expect(reloaded.config.layout.outerRightGap == 6)
      #expect(reloaded.config.layout.outerBottomGap == 6)

      model.setScreenMargin(12, edges: [.left, .right])
      #expect(model.config.layout.outerLeftGap == 12 && model.config.layout.outerRightGap == 12)

      model.setScreenMargin(nil, edges: ScreenEdge.allCases)
      #expect(model.config.layout.outerTopGap == nil && model.config.layout.outerLeftGap == nil)
      #expect(model.message == nil)
    }
  }

  @Test
  func displayOverrideEditsTheTableTheFileAlreadyNames() throws {
    try withConfig("[layout]\ndefault_column_width = 0.7\n\n[layout.monitors.LG]\ndefault_column_width = 0.6\n") { url, model in
      model.setMonitorLayout("lg", key: "preset_column_widths", value: "[0.3, 0.6]")
      model.setMonitorLayout("DELL U3818DW", key: "default_column_width", value: "0.7")
      #expect(model.message == nil)
      #expect(model.config.layout.monitors == [
        "LG": MonitorLayoutConfig(defaultColumnWidth: 0.6, presetColumnWidths: [0.3, 0.6]),
        "DELL U3818DW": MonitorLayoutConfig(defaultColumnWidth: 0.7),
      ])
      try #expect(String(contentsOf: url, encoding: .utf8).contains("[layout.monitors.\"DELL U3818DW\"]"))

      // Inheriting one value keeps the table; inheriting both removes it.
      model.setMonitorLayout("LG", key: "default_column_width", value: nil)
      #expect(model.config.layout.monitors["LG"] == MonitorLayoutConfig(presetColumnWidths: [0.3, 0.6]))
      model.setMonitorLayout("LG", key: "preset_column_widths", value: nil)
      model.setMonitorLayout("DELL U3818DW", key: "default_column_width", value: nil)
      #expect(model.config.layout.monitors.isEmpty)
      try #expect(!String(contentsOf: url, encoding: .utf8).contains("layout.monitors"))
    }
  }

  @Test
  func displayOuterGapOverridesKeepTableUntilTheLastKeyIsCleared() throws {
    try withConfig("[layout]\ngaps = 8\n") { url, model in
      model.setMonitorLayout("DELL U3818DW", key: "outer_left_gap", value: "64")
      model.setMonitorLayout("DELL U3818DW", key: "outer_right_gap", value: "0")
      model.setMonitorLayout("DELL U3818DW", key: "outer_top_gap", value: "12")
      model.setMonitorLayout("DELL U3818DW", key: "outer_bottom_gap", value: "16")
      #expect(model.message == nil)
      #expect(model.config.layout.monitors["DELL U3818DW"] == MonitorLayoutConfig(
        outerTopGap: 12, outerRightGap: 0, outerBottomGap: 16, outerLeftGap: 64))
      let written = try String(contentsOf: url, encoding: .utf8)
      #expect(written.contains("[layout.monitors.\"DELL U3818DW\"]"))
      #expect(written.contains("outer_left_gap = 64"))

      model.setMonitorLayout("DELL U3818DW", key: "outer_left_gap", value: nil)
      model.setMonitorLayout("DELL U3818DW", key: "outer_right_gap", value: nil)
      model.setMonitorLayout("DELL U3818DW", key: "outer_top_gap", value: nil)
      #expect(model.config.layout.monitors["DELL U3818DW"] == MonitorLayoutConfig(outerBottomGap: 16))
      model.setMonitorLayout("DELL U3818DW", key: "outer_bottom_gap", value: nil)
      #expect(model.config.layout.monitors.isEmpty)
      try #expect(!String(contentsOf: url, encoding: .utf8).contains("layout.monitors"))

      model.setMonitorLayout("DELL U3818DW", key: "default_column_width", value: "0.5")
      model.setMonitorLayout("DELL U3818DW", key: "outer_left_gap", value: "24")
      model.setMonitorLayout("DELL U3818DW", key: "default_column_width", value: nil)
      #expect(model.config.layout.monitors["DELL U3818DW"] == MonitorLayoutConfig(outerLeftGap: 24))
      model.setMonitorLayout("DELL U3818DW", key: "outer_left_gap", value: nil)
      #expect(model.config.layout.monitors.isEmpty)
    }
  }

  @Test(arguments: ["up", "down", "1"])
  func workspaceRenamePreservesDirectionalAndPositionalShortcuts(name: String) throws {
    let relative = name == "1" ? "move-window-to-workspace-position 1" : "move-window-to-workspace \(name)"
    let toml = """
      [workspaces]
      names = ["\(name)"]
      [keys]
      ctrl-alt-a = "\(relative)"
      ctrl-alt-b = "focus-workspace-name \(name)"
      mouseback = "focus-workspace-name \(name)"
      """
    try withConfig(toml) { _, model in
      model.renameWorkspace(name, to: "renamed")
      #expect(model.message == nil)
      #expect(model.config.keyOverrides["ctrl-alt-a"] == relative)
      #expect(model.config.keyOverrides["ctrl-alt-b"] == "focus-workspace-name renamed")
      #expect(model.config.mouseBindings["mouseback"] == "focus-workspace-name renamed")
      model.set(table: "keys", key: "ctrl-alt-b", value: nil)
      model.removeWorkspace("renamed")
      #expect(model.message != nil && model.config.workspaces.names == ["renamed"])
    }
  }

  @Test
  func disabledGeneratedShortcutCanRestoreItsDefault() throws {
    try withConfig(createDirectory: false) { _, model in
      let row = try #require(model.shortcutRows.first { $0.accelerator == "mod-left" })
      model.removeShortcut(row)
      let disabled = try #require(model.shortcutRows.first { $0.accelerator == row.accelerator })
      #expect(disabled.isEnabled == false && disabled.canRestore)
      model.restoreShortcut(disabled)
      #expect(model.config.keys[row.accelerator] == row.command)
      #expect(model.config.keyOverrides.isEmpty)
    }
  }

  @Test(arguments: ["mod-left", "mod-h"])
  func aMovedShortcutResetsToTheDefaultItCameFrom(accelerator: String) throws {
    try withConfig("") { _, model in
      let row = try #require(model.shortcutRows.first { $0.accelerator == accelerator })
      let before = model.shortcutRows
      model.moveShortcut(row, to: "mod-y")
      let moved = try #require(model.shortcutRows.first { $0.isEnabled && !before.contains($0) })
      model.restoreShortcut(moved)
      #expect(model.config.disabledKeys.isEmpty && model.shortcutRows == before)
    }
  }

  @Test
  func borderColorChangesSaveOnceWithTheLatestValue() throws {
    try withConfig(createDirectory: false) { url, model in
      model.setBorderColor("color", hex: "#FF112233")
      model.setBorderColor("color", hex: "#FF445566")
      #expect(model.pendingBorderColors["color"] == "#FF445566")
      #expect(!FileManager.default.fileExists(atPath: url.path))
      model.stopWatching()
      #expect(model.pendingBorderColors.isEmpty)
      #expect(DefiSettingsModel(configURL: url).config.decorations.borders.color == "#FF445566")
    }
  }

  @Test(arguments: ["", "\n# mine\n[workspaces.icons]\nother = \"globe\" # keep\n\n[workspaces.monitors]\nother = 2\n"])
  func workspaceIconsPersistAndFollowRenameAndDeletion(tables: String) throws {
    try withConfig("[workspaces]\nnames = [\"dev\", \"other\"]\n" + tables) { url, model in
      #expect(model.config.menuBar.workspaceStyle == .name)
      model.setWorkspaceIcon("dev", symbol: "terminal")
      model.set(table: "menu_bar", key: "workspace_style", value: "\"icon_and_name\"")
      let reloaded = DefiSettingsModel(configURL: url)
      #expect(reloaded.config.workspaces.icons["dev"] == "terminal")
      #expect(reloaded.config.menuBar.workspaceStyle == .iconAndName)
      model.setWorkspaceMonitorPosition("dev", position: 1)
      model.renameWorkspace("dev", to: "code")
      #expect(model.config.workspaces.icons["code"] == "terminal" && model.config.workspaces.icons["dev"] == nil)
      #expect(model.config.workspaces.monitors["code"] == 1 && model.config.workspaces.monitors["dev"] == nil)
      try #expect(tables.isEmpty || String(contentsOf: url, encoding: .utf8).contains("other = \"globe\" # keep"))
      model.removeWorkspace("code", clearingRuleAssignments: true)
      model.removeWorkspace("other", clearingRuleAssignments: true)
      #expect(model.config.workspaces.icons.isEmpty && model.config.workspaces.monitors.isEmpty && model.message == nil)
    }
  }

  @Test
  func everyCommandWithChoicesIsOfferedInSettings() {
    for spec in commandSpecs {
      if case .text(let suggestions) = spec.argument, suggestions.isEmpty { continue }
      #expect(spec.isConfigurable, "\(spec.name) can be bound but Settings never offers it")
    }
  }

  @Test
  func workspaceDisplayPriorityEditsRoundTripThroughTOML() throws {
    let toml = """
      [workspaces]
      names = ["chat", "dev", "tools"]
      monitors = { tools = 2 }
      monitor_ids = { dev = "display-single" }
      """
    try withConfig(toml) { url, model in
      model.addWorkspaceDisplay("chat", identifier: "display-a")
      model.addWorkspaceDisplay("chat", identifier: "display-b")
      model.addWorkspaceDisplay("chat", identifier: "display-c")
      model.addWorkspaceDisplay("chat", identifier: "display-b")
      #expect(model.workspaceMonitorIDs("chat") == ["display-a", "display-b", "display-c"])
      model.moveWorkspaceDisplays("chat", fromOffsets: [0], toOffset: 3)
      #expect(model.workspaceMonitorIDs("chat") == ["display-b", "display-c", "display-a"])
      model.moveWorkspaceDisplays("chat", fromOffsets: [2], toOffset: 0)
      model.moveWorkspaceDisplays("chat", fromOffsets: [2], toOffset: 1)
      #expect(model.workspaceMonitorIDs("chat") == ["display-a", "display-c", "display-b"])
      model.removeWorkspaceDisplay("chat", identifier: "display-a")
      #expect(model.workspaceMonitorIDs("chat") == ["display-c", "display-b"])
      model.addWorkspaceDisplay("chat", identifier: "display-a")
      #expect(model.workspaceMonitorIDs("chat") == ["display-c", "display-b", "display-a"])
      #expect(model.message == nil)

      let written = try String(contentsOf: url, encoding: .utf8)
      #expect(written.contains("monitor_ids = { \"chat\" = [\"display-c\", \"display-b\", \"display-a\"], \"dev\" = \"display-single\" }"))
      #expect(DefiSettingsModel(configURL: url).config.workspaces.monitorIDs == model.config.workspaces.monitorIDs)

      model.addWorkspaceDisplay("tools", identifier: "display-x")
      #expect(model.config.workspaces.monitors["tools"] == nil)
      #expect(model.workspaceMonitorIDs("tools") == ["display-x"])

      model.setWorkspaceMonitorPosition("dev", position: 3)
      #expect(model.config.workspaces.monitors["dev"] == 3)
      #expect(model.config.workspaces.monitorIDs["dev"] == nil)
      model.setWorkspaceMonitorPosition("dev", position: nil)
      #expect(model.config.workspaces.monitors["dev"] == nil)

      model.renameWorkspace("chat", to: "talk")
      #expect(model.workspaceMonitorIDs("talk") == ["display-c", "display-b", "display-a"])
      model.removeWorkspace("talk", clearingRuleAssignments: true)
      #expect(model.config.workspaces.monitorIDs["talk"] == nil)
      #expect(model.message == nil)
    }
  }

  @Test
  func shortcutActionCatalogContainsValidUnassignedActionsAndNamedWorkspaces() throws {
    let commands = SettingsShortcutActions.availableCommands(workspaces: ["dev", "web"])
    for expected in [
      "focus-column first", "focus-workspace-name dev", "send-window-to-workspace-name web",
      "focus-workspace-position 9", "toggle-overview", "center-column",
      "focus-window-or-workspace up", "focus-window-or-workspace down",
      "focus-workspace-previous", "set-column-width +10%", "expand-column-to-available-width",
    ] { #expect(commands.contains(expected)) }
    for command in commands { _ = try parseCommand(command) }
    let unnamed = SettingsShortcutActions.availableCommands(workspaces: [])
    #expect(!unnamed.contains("focus-workspace-name dev"))
    #expect(unnamed.contains("focus-workspace down"))
  }

  @Test
  func editingARuleWritesPlacementFocusAndTitlePattern() throws {
    try withConfig("[workspaces]\nnames = [\"chat\"]\n\n[[rules]]\napp_id = \"slack\"\nworkspace = \"chat\"\n") { url, model in
      let original = model.config.rules[0]
      var edited = original
      edited.workspace = nil; edited.monitor = "DELL U2720Q"; edited.openFocused = false; edited.titleRegex = "^General$"; edited.subrole = "AXStandardWindow"
      model.saveRules([SettingsRuleEdit(original: original, rule: edited)])
      #expect(model.message == nil)
      #expect(DefiSettingsModel(configURL: url).config.rules == [edited])

      var cleared = edited
      cleared.monitor = nil; cleared.openFocused = nil; cleared.titleRegex = nil; cleared.subrole = nil; cleared.followFocus = true
      model.saveRules([SettingsRuleEdit(original: edited, rule: cleared)])
      #expect(DefiSettingsModel(configURL: url).config.rules == [cleared])
    }
  }

  /// Settings shows an app's rules as one card and writes only what changed.
  @Test
  func editingAnAppGroupsItsRulesAndKeepsTheOthers() throws {
    let toml = """
      [workspaces]
      names = ["others"]
      [[rules]]
      app_id = "Spotify" # mine
      monitor = "toto"
      pin = "left"
      [[rules]]
      app_id = "firefox"
      title = "Picture-in-Picture"
      window = "force-floating"
      [[rules]]
      app_id = "spotify"
      monitor = "TOTO"
      initial_column_width = 0.25
      """
    try withConfig(toml) { url, model in
      let groups = settingsRuleGroups(model.ruleRows)
      #expect(groups.map { $0.rules.count } == [2, 1])
      var draft = SettingsRuleDraft(rules: groups[0].rules)
      #expect(draft.displays.map(\.rule.pin) == [.left] && draft.displays.map(\.rule.initialColumnWidth) == [0.25])
      #expect(draft.activePartID(connected: ["Toto"]) == draft.displays[0].id)
      #expect(draft.activePartID(connected: ["Other"]) == draft.normal.id)
      draft.normal.rule.workspace = "music"
      model.saveRules(draft.edits, addingWorkspaces: ["music"])
      #expect(model.message == nil)
      let saved = DefiSettingsModel(configURL: url).config
      #expect(saved.workspaces.names == ["others", "music"])
      #expect(saved.rules == [
        Rule(appID: "Spotify", workspace: "music"),
        Rule(appID: "Spotify", monitor: "toto", initialColumnWidth: 0.25, pin: .left),
        Rule(appID: "firefox", title: "Picture-in-Picture", window: .forceFloating),
      ])
      try #expect(String(contentsOf: url, encoding: .utf8).contains("# mine"))

      var emptied = SettingsRuleDraft(rules: Array(saved.rules.prefix(2)))
      emptied.normal.rule = Rule()
      emptied.removeDisplay(emptied.displays[0].id)
      model.saveRules(emptied.edits)
      #expect(model.message != nil && model.config.rules == saved.rules)

      var added = SettingsRuleDraft(rules: [Rule(appID: "com.apple.Notes")])
      added.normal.rule.workspace = "others"
      #expect(added.edits == [SettingsRuleEdit(rule: Rule(appID: "com.apple.Notes", workspace: "others"))])

      var undisplayed = SettingsRuleDraft(rules: Array(saved.rules.prefix(2)))
      undisplayed.removeDisplay(undisplayed.displays[0].id)
      model.saveRules(undisplayed.edits)
      #expect(DefiSettingsModel(configURL: url).config.rules == [saved.rules[0], saved.rules[2]])
    }
  }

  @Test
  func dragReorderingPreservesRulesAndWorkspaceAssignments() throws {
    let toml = """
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
      """
    try withConfig(toml) { url, model in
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
      try #expect(Data(contentsOf: url) == saved && model.message == nil)
    }
  }

  @Test
  func modDisplayDoesNotChangeShortcutMeaning() {
    let hyper = ["mod": "ctrl+alt+cmd"], mod = ["mod": "ctrl+alt"]
    #expect(shortcutKeyLabel("mod-shift-k", aliases: hyper, displayMod: true) == "✧⇧K")
    #expect(shortcutKeyLabel("ctrl-alt-cmd-k", aliases: hyper, displayMod: true) == "✧K")
    #expect(shortcutKeyLabel("mod-k", aliases: hyper) == "⌃⌥⌘K")
    #expect(shortcutKeyLabel("ctrl-alt-cmd-k", aliases: mod, displayMod: true) == "✧⌘K")
    #expect(shortcutKeyLabel("ctrl-k", aliases: mod, displayMod: true) == "⌃K")
    #expect(shortcutKeyLabel("alt-k", aliases: [:]) == "⌥K")
  }

  @Test
  func recordedKeysMatchHotkeyEngine() throws {
    let expectedBits = hotKeyModifierBits([.maskControl, .maskAlternate, .maskShift, .maskCommand])
    for code in acceleratorKeyCodes.values {
      let accelerator = try #require(
        recordedAccelerator(keyCode: code, modifiers: [.control, .option, .shift, .command, .capsLock]))
      let key = try Key(accelerator: accelerator, aliases: [:])
      #expect(key.code == code && key.modifierBits == expectedBits)
    }
    #expect(recordedAccelerator(keyCode: 0, modifiers: []) == nil)
    let rightOption = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x40)
    #expect(recordedAccelerator(keyCode: 0, modifiers: rightOption) == "alt-a")
    #expect(recordedAccelerator(keyCode: 0, modifiers: rightOption, sided: ["alt"]) == "ralt-a")
    let bothOptions = rightOption.union(NSEvent.ModifierFlags(rawValue: 0x20))
    #expect(recordedAccelerator(keyCode: 0, modifiers: bothOptions, sided: ["alt"]) == "lalt-ralt-a")
    #expect(shortcutKeyLabel("mod-h", aliases: ["mod": "lalt"]) == "ʟ⌥H")
    #expect(shortcutKeyLabel("mod-h", aliases: ["mod": "lalt+ralt"]) == "ʟ⌥\u{2009}ʀ⌥H")
    #expect(shortcutKeyLabel("mod-l", aliases: ["mod": "ctrl+ralt"]) == "⌃\u{2009}ʀ⌥L")
    #expect(recordedAccelerator(keyCode: 0, modifiers: [.shift]) == nil)
    #expect(recordedAccelerator(keyCode: 53, modifiers: [.command]) == nil)
  }

  @Test
  func aShortcutTakesASideAndGoesBackToItsDefault() throws {
    try withConfig("") { _, model in
      let row = try #require(model.shortcutRows.first { $0.accelerator == "mod-o" })
      #expect(model.modifiers(of: row).map(\.name) == ["ctrl", "alt"])
      model.setSide(.right, of: "alt", in: row)
      #expect(model.config.keys["ctrl-ralt-o"] == "toggle-overview" && model.config.keys["mod-o"] == nil)
      let moved = try #require(model.shortcutRows.first { $0.accelerator == "ctrl-ralt-o" })
      #expect(model.side(of: "alt", in: moved) == .right && model.side(of: "ctrl", in: moved) == .either)
      model.setSide(.either, of: "alt", in: moved)
      #expect(model.config.keys["mod-o"] == "toggle-overview" && model.config.keys["ctrl-ralt-o"] == nil)
    }
  }

  @Test
  func eachModModifierKeepsItsOwnSide() throws {
    try withConfig("mod = \"ctrl+lalt\"\n") { _, model in
      let selection = ModKeySelection(model: model)
      selection.set("ctrl", side: .right)
      #expect(model.config.mod == "rctrl+lalt")
      selection.set("cmd", held: true)
      #expect(model.config.mod == "rctrl+lalt+cmd")
      selection.set("alt", side: .either)
      selection.set("cmd", held: false)
      selection.set("ctrl", side: .either)
      #expect(model.config.mod == Config.defaultMod)
    }
  }

  @Test
  func recordingRejectsOccupiedShortcutAndPreservesFile() throws {
    let original = "# Keep my settings\n"
    try withConfig(original) { url, model in
      let first = try #require(model.shortcutRows.first), other = try #require(model.shortcutRows.dropFirst().first)
      #expect(!model.saveShortcut(first, accelerator: other.accelerator, command: first.command))
      try #expect(Data(contentsOf: url) == Data(original.utf8))
      #expect(model.message?.contains("already used") == true)

      let recorded = try #require(recordedAccelerator(keyCode: 7, modifiers: [.control, .option]))
      #expect(model.saveShortcut(first, accelerator: recorded, command: first.command))
      #expect(model.config.keys[recorded] == first.command && model.config.keys[first.accelerator] == nil)
      let moved = try #require(model.shortcutRows.first { $0.accelerator == recorded })
      model.restoreShortcut(moved)
      #expect(model.config.keys[first.accelerator] == first.command && model.config.keys[recorded] == nil)
    }
  }

  @Test
  func theSwitcherMovesToOptionTabFromSettings() throws {
    try withConfig { _, model in
      let us = try #require(keyboardLayout(inputSourceID: "com.apple.keylayout.US", keyboardType: 91))
      for (modifiers, command) in [
        (NSEvent.ModifierFlags.option, "recent-windows next"), ([.option, .shift], "recent-windows previous"),
      ] {
        let row = try #require(model.shortcutRows.first { $0.command == command })
        let recorded = try #require(recordedAccelerator(keyCode: 48, modifiers: modifiers, layout: us))
        model.saveShortcut(row, accelerator: recorded, command: command)
        #expect(model.message == nil)
      }
      let keys = try configuredHotKeys(model.config, layout: us)
      let tabs = keys.filter { $0.key.code == 48 }.mapValues(\.command)
      #expect(tabs == [
        Key(code: 48, flags: CGEventFlags.maskAlternate.rawValue): "recent-windows next",
        Key(code: 48, flags: CGEventFlags([.maskAlternate, .maskShift]).rawValue): "recent-windows previous",
      ])
    }
  }

  private func searchResults(_ results: [SettingsSearchResult]) -> [String] {
    results.map { "\($0.destination)|\($0.title)|\($0.context)|\($0.detail)|\($0.terms)" }
  }

  private func uncachedResults(_ query: String, _ model: DefiSettingsModel) -> [String] {
    searchResults(SettingsSearchCatalog.results(
      matching: query, config: model.config, shortcuts: model.shortcutRows, resolution: model.shortcutResolution))
  }

  @Test
  func typingASearchBuildsTheCatalogOnce() throws {
    let names = (0..<100).map { "\"space\($0)\"" }.joined(separator: ", ")
    let keys = acceleratorKeyCodes.keys.sorted().map { "\"ctrl-shift-\($0)\" = \"spawn-sh open café-\($0)\"" }
    try withConfig("[workspaces]\nnames = [\(names)]\n[keys]\n\(keys.joined(separator: "\n"))\n") { _, model in
      let cache = SettingsSearchCache()
      let entries = SettingsSearchCatalog.entries(
        config: model.config, shortcuts: model.shortcutRows, resolution: model.shortcutResolution)
      for query in [
        "c", "co", "col", "column", "", " \n", "---", "café", "CAFÉ", "cafe\u{301}", "focus workspace name space3",
        "workspace icon space42", "layout.reserved_top", "unfindable-value", "⌃⇧A", "✧←", "mod-left", "control+option", "·",
      ] {
        let uncached = searchResults(SettingsSearchCatalog.filter(entries, matching: query))
        #expect(searchResults(cache.results(matching: query, model: model)) == uncached, "\(query)")
      }
      #expect(!cache.results(matching: "café", model: model).isEmpty)
      #expect(cache.buildCount == 1)
    }
  }

  @Test
  func searchFollowsEveryChangeWhileAQueryIsActive() throws {
    try withConfig { _, model in
      let french = try #require(keyboardLayout(inputSourceID: "com.apple.keylayout.French", keyboardType: 91))
      let row = try #require(model.shortcutRows.first { $0.accelerator == "mod-f" })
      let cache = SettingsSearchCache()
      // Each step names a query whose results it changes.
      let steps: [(name: String, query: String, change: () throws -> Void)] = [
        ("add a workspace", "design", { model.addWorkspace("design") }),
        ("rename a workspace", "design", { model.renameWorkspace("design", to: "code") }),
        ("place a workspace", "display number code", { model.setWorkspaceMonitorPosition("code", position: 2) }),
        ("record a shortcut", "⌃⇧Y", { model.saveShortcut(row, accelerator: "ctrl-shift-y", command: row.command) }),
        ("reset a shortcut", "⌃⇧Y", {
          model.restoreShortcut(try #require(model.shortcutRows.first { $0.accelerator.hasSuffix("shift-y") && $0.command == row.command }))
        }),
        ("disable a shortcut", "(Disabled)", { model.removeShortcut(row) }),
        ("change the mod key", "⌃⌘", { model.set(table: "", key: "mod", value: "\"ctrl+cmd\"") }),
        ("change the keyboard layout", "mod", { model.followKeyboardLayout { french } }),
      ]
      for (index, step) in steps.enumerated() {
        let before = searchResults(cache.results(matching: step.query, model: model))
        try step.change()
        let after = searchResults(cache.results(matching: step.query, model: model))
        #expect(after == uncachedResults(step.query, model), "\(step.name)")
        #expect(after != before, "\(step.name)")
        #expect(cache.buildCount == index + 2, "\(step.name)")
      }
      model.saveRules([SettingsRuleEdit(rule: Rule(appID: "com.example.app", workspace: "code"))])
      #expect(model.config.rules.count == 1)
      #expect(searchResults(cache.results(matching: "c", model: model)) == uncachedResults("c", model))
    }
  }

  @Test
  func recordingRejectsAChordHeldUnderAnotherName() throws {
    try withConfig { _, model in
      let french = try #require(keyboardLayout(inputSourceID: "com.apple.keylayout.French", keyboardType: 91))
      model.followKeyboardLayout { french }
      // On French `ctrl-alt-leftbracket` falls back to the `^` key, which `ctrl-alt-^` also names.
      let row = try #require(model.shortcutRows.first { $0.accelerator == "mod-f" })
      model.saveShortcut(row, accelerator: "ctrl-alt-^", command: row.command)
      #expect(model.message?.contains("already used") == true)
      #expect(model.config.keys["ctrl-alt-^"] == nil)
    }
  }

  @Test
  func changingACommandKeepsItsLayoutChord() throws {
    try withConfig { _, model in
      let french = try #require(keyboardLayout(inputSourceID: "com.apple.keylayout.French", keyboardType: 91))
      model.followKeyboardLayout { french }
      let row = try #require(model.shortcutRows.first { $0.accelerator == "mod-shift-period" })
      model.saveShortcut(row, accelerator: row.accelerator, command: "center-column")
      #expect(model.message?.contains("already used") != true)
      #expect(model.config.keys["alt-ctrl-shift-period"] == "center-column")
    }
  }

  @Test
  func recordingEveryExistingCombinationKeepsItsBinding() throws {
    try withConfig("mod = \"ctrl+alt+cmd\"\n") { _, model in
      let aliases = model.config.modifierAliases
      func sameAccelerator(_ lhs: String, _ rhs: String) -> Bool {
        normalizedAccelerator(lhs, aliases: aliases) == normalizedAccelerator(rhs, aliases: aliases)
      }
      var recordings: [(accelerator: String, recorded: String)] = []
      for row in model.shortcutRows {
        let key = try Key(accelerator: row.accelerator, aliases: aliases)
        let recorded = try #require(recordedAccelerator(
          keyCode: key.code, modifiers: NSEvent.ModifierFlags(rawValue: UInt(key.modifierBits))))
        try #expect(Key(accelerator: recorded, aliases: aliases) == key, "Re-recording \(row.command): \(row.accelerator)")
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
  }

  @Test
  func recordingSameShortcutAgainIsIdempotent() throws {
    try withConfig(createDirectory: false) { url, model in
      let original = try #require(model.shortcutRows.first)
      model.saveShortcut(original, accelerator: "ctrl-alt-x", command: original.command)
      let saved = try Data(contentsOf: url)
      let current = try #require(model.shortcutRows.first { $0.accelerator == "alt-ctrl-x" })
      model.saveShortcut(current, accelerator: "option-control-x", command: current.command)
      try #expect(model.message == nil && Data(contentsOf: url) == saved)
      let respelled = try #require(model.shortcutRows.first { $0.accelerator == "alt-ctrl-x" })
      model.saveShortcut(respelled, accelerator: "ctrl-alt-x", command: respelled.command)
      try #expect(model.message == nil && Data(contentsOf: url) == saved)
      model.saveShortcut(respelled, accelerator: original.accelerator, command: respelled.command)
      #expect(model.message == nil && model.config.keys[original.accelerator] == original.command)
      #expect(model.config.keyOverrides.isEmpty && model.config.disabledKeys.isEmpty)
    }
  }

  /// How many of the Keyboard page's views `change` makes SwiftUI evaluate again.
  private func keyboardViewsInvalidated(_ model: DefiSettingsModel, by change: () throws -> Void) rethrows -> Set<String> {
    let request = SettingsRevealRequest(destination: .page(.keyboard))
    let slots = SettingsShortcutSlotsCache().slots(model: model, displayMod: false)
    let row = model.shortcutRows.first { $0.isEnabled }!
    let views: [(String, () -> Void)] = [
      ("page", { _ = KeyboardSettingsView(model: model, request: request).body }),
      ("list", { _ = SettingsShortcutListForm(model: model, commands: [row.command], slots: slots, request: request, onAdd: {}).body }),
      ("mod", { _ = ModKeyRow(model: model).body }),
      ("mod side", { _ = ModKeySideRow(model: model).body }),
      ("shortcut menu", { _ = model.modifiers(of: row).map { model.side(of: $0.name, in: row) } }),
    ]
    let invalidated = OSAllocatedUnfairLock(initialState: Set<String>())
    for (name, body) in views {
      withObservationTracking(body) { invalidated.withLock { _ = $0.insert(name) } }
    }
    try change()
    return invalidated.withLock { $0 }
  }

  @Test
  func anEditElsewhereLeavesTheHiddenKeyboardPageAlone() throws {
    let workspaces = "[workspaces]\nnames = [\"code\"]\n"
    try withConfig(workspaces) { url, model in
      let edits: [(name: String, change: () throws -> Void)] = [
        ("gap", { model.setWindowGap(20) }),
        ("border color", { model.setBorderColor("color", hex: "#FF112233"); model.savePendingBorderColors() }),
        ("rule", { model.saveRules([SettingsRuleEdit(rule: Rule(appID: "com.example.app", workspace: "code"))]) }),
        ("file", {
          try Data((workspaces + "[layout]\ngaps = 31\n").utf8).write(to: url, options: .atomic)
          model.refreshExternalChanges()
        }),
      ]
      for edit in edits {
        let config = model.config
        let invalidated = try keyboardViewsInvalidated(model, by: edit.change)
        #expect(model.config != config, "\(edit.name)")
        #expect(invalidated.isEmpty, "\(edit.name)")
      }
      #expect(keyboardViewsInvalidated(model) { model.set(table: "", key: "mod", value: "\"ctrl+cmd\"") }.count == 5)
    }
  }

  /// What the Keyboard page shows, computed from the configuration as it is now.
  private func expectKeyboardPageIsFresh(
    _ model: DefiSettingsModel, _ cache: SettingsShortcutSlotsCache, displayMod: Bool, _ name: String
  ) {
    let config = model.config, shown = model.keyboard.shown
    let resolution = ShortcutResolution(config: config, layout: model.keyboardLayout,
      heldByAnotherApp: DefiSettingsRuntimeStatus.shared.heldShortcuts)
    #expect(shown.mod == config.mod, "\(name)")
    #expect(shown.modifierAliases == config.modifierAliases, "\(name)")
    #expect(shown.showsCheatsheetOnModifierHold == config.showCheatsheetOnModifierHold, "\(name)")
    #expect(shown.workspaceNames == config.workspaces.names, "\(name)")
    #expect(shown.rows == model.shortcutRows, "\(name)")
    let slots = cache.slots(model: model, displayMod: displayMod)
    for (command, rows) in Dictionary(grouping: model.shortcutRows, by: \.command) {
      let fresh = rows.map {
        SettingsShortcutSlots.Slot(row: $0,
          label: shortcutKeyLabel($0.accelerator, aliases: config.modifierAliases, displayMod: displayMod, resolved: resolution),
          pause: passwordFieldPause($0.accelerator, aliases: config.modifierAliases, resolved: resolution))
      }
      #expect(slots[command] == fresh, "\(name): \(command)")
    }
  }

  @Test
  func theKeyboardPageFollowsEverythingItShows() throws {
    let held = DefiSettingsRuntimeStatus.shared.heldShortcuts
    defer { DefiSettingsRuntimeStatus.shared.updateHeldShortcuts(held.sorted()) }
    try withConfig { url, model in
      let french = try #require(keyboardLayout(inputSourceID: "com.apple.keylayout.French", keyboardType: 91))
      let row = try #require(model.shortcutRows.first { $0.accelerator == "mod-f" })
      @MainActor func write(_ toml: String) throws {
        try Data(toml.utf8).write(to: url, options: .atomic)
        model.refreshExternalChanges()
      }
      let steps: [(name: String, change: () throws -> Void)] = [
        ("cheatsheet", { model.set(table: "", key: "show_cheatsheet_on_modifier_hold", value: "\(!model.config.showCheatsheetOnModifierHold)") }),
        ("mod", { model.set(table: "", key: "mod", value: "\"ctrl+cmd\"") }),
        ("one side of mod", { model.set(table: "", key: "mod", value: "\"lalt\"") }),
        ("reset mod", { model.reset(table: "", key: "mod") }),
        ("record", { model.saveShortcut(row, accelerator: "ctrl-shift-y", command: row.command) }),
        ("reset a shortcut", { model.restoreShortcut(try #require(model.shortcutRows.first { $0.command == row.command && $0.canRestore && $0.isEnabled })) }),
        ("disable", { model.removeShortcut(row) }),
        ("enable", { model.restoreShortcut(try #require(model.shortcutRows.first { !$0.isEnabled })) }),
        ("add a workspace", { model.addWorkspace("design") }),
        ("rename a workspace", { model.renameWorkspace("design", to: "code") }),
        ("keyboard layout", { model.followKeyboardLayout { french } }),
        ("two names for one key", { try write("[keys]\n\"ctrl-alt-^\" = \"focus-column left\"\n\"ctrl-alt-leftbracket\" = \"focus-column right\"\n") }),
        ("a default written out", { try write("[keys]\n\"mod-f\" = \"\(row.command)\"\n") }),
        ("file edited", { try write("mod = \"cmd+alt\"\n[keys]\n\"mod-shift-y\" = \"spawn-sh open x\"\n") }),
        ("file deleted", { try FileManager.default.removeItem(at: url); model.refreshExternalChanges() }),
        // Read the next time the configuration is applied, whatever the edit.
        ("held by another app", {
          DefiSettingsRuntimeStatus.shared.updateHeldShortcuts(["mod-f"])
          model.setWindowGap(21)
        }),
      ]
      let cache = SettingsShortcutSlotsCache()
      for (index, step) in steps.enumerated() {
        let invalidated = try keyboardViewsInvalidated(model, by: step.change)
        #expect(invalidated.isSuperset(of: ["page", "list"]), "\(step.name)")
        expectKeyboardPageIsFresh(model, cache, displayMod: index % 2 == 1, step.name)
      }
      let keyboard = model.keyboard.version
      try write("mod = 3\n")
      #expect(model.message != nil && model.keyboard.version == keyboard, "An invalid file keeps the last valid page")
    }
  }

  @Test
  func theKeyboardPageStaysFreshThroughRandomEdits() throws {
    try withConfig { _, model in
      var random = SeededGenerator()
      let cache = SettingsShortcutSlotsCache()
      for step in 0..<8 {
        let row = model.shortcutRows.randomElement(using: &random)!
        switch Int.random(in: 0..<7, using: &random) {
        case 0: model.setWindowGap(Double(step + 30))
        case 1: model.set(table: "", key: "mod", value: ["\"ctrl+cmd\"", "\"ralt\"", nil].randomElement(using: &random)!)
        case 2: model.saveShortcut(row, accelerator: "ctrl-shift-\(["a", "y", "7"].randomElement(using: &random)!)", command: row.command)
        case 3: model.removeShortcut(row)
        case 4: model.restoreShortcut(row)
        case 5: model.addWorkspace("w\(step)")
        default: model.set(table: "", key: "show_cheatsheet_on_modifier_hold", value: "\(Bool.random(using: &random))")
        }
        expectKeyboardPageIsFresh(model, cache, displayMod: Bool.random(using: &random), "step \(step)")
      }
    }
  }

  @Test
  func mouseBindingsSaveEditRejectConflictsAndRemoveWithoutChangingKeyboard() throws {
    try withConfig("# keep\n[layout]\ngaps = 8\n") { url, model in
      let keyboardRows = model.shortcutRows
      model.saveMouseBinding(nil, accelerator: "mouseback", command: "focus-column left")
      model.saveMouseBinding(nil, accelerator: "mod-mouseforward", command: "focus-column right")
      #expect(model.message == nil)
      #expect(model.config.keyOverrides["mouseback"] == "focus-column left")
      #expect(model.config.keyOverrides["mod-mouseforward"] == "focus-column right")
      let saved = try Data(contentsOf: url)
      model.saveMouseBinding(nil, accelerator: "ctrl-alt-mouseforward", command: "toggle-overview")
      #expect(model.message != nil)
      try #expect(Data(contentsOf: url) == saved)
      model.saveMouseBinding("mouseback", accelerator: "shift-mouseback", command: "toggle-overview")
      #expect(model.message == nil && model.config.mouseBindings["mouseback"] == nil)
      model.removeMouseBinding("shift-mouseback")
      #expect(model.config.mouseBindings.count == 1)
      model.saveMouseBinding(nil, accelerator: "mouse6", command: "not-a-command")
      #expect(model.message != nil && model.config.mouseBindings.count == 1)
      #expect(model.shortcutRows == keyboardRows && model.config.layout.gaps == 8)
      try #expect(String(contentsOf: url, encoding: .utf8).hasPrefix("# keep\n"))
      try #expect(Config.load(from: url).mouseBindings == model.config.mouseBindings)
    }
  }

  @Test(arguments: [("focus-column left", true), ("toggle-overview", true), ("focus-workspace-name dev", true),
    ("recent-windows cancel", false), ("close-window 123", false), ("focus-monitor prev", false), ("focus-workspace-name gone", false)])
  func editorShowsOnlyCommandsItsPickersKeepAsWritten(command: String, shown: Bool) throws {
    #expect(throws: Never.self) { try parseCommand(command) }
    let picked = SettingsShortcutActions.picked(command, workspaces: ["dev"])
    #expect((picked != nil) == shown)
    if let picked {
      #expect([picked.action, picked.argument].filter { !$0.isEmpty }.joined(separator: " ") == command)
    }
  }

  @Test
  func mouseRecorderUsesCanonicalNamesAndOptionalModifiers() {
    #expect(recordedMouseAccelerator(buttonNumber: 2, modifiers: []) == "mousemiddle")
    #expect(recordedMouseAccelerator(buttonNumber: 3, modifiers: []) == "mouseback")
    #expect(recordedMouseAccelerator(buttonNumber: 4, modifiers: [.control, .option]) == "alt-ctrl-mouseforward")
    #expect(recordedMouseAccelerator(buttonNumber: 5, modifiers: []) == "mouse6")
    #expect(recordedMouseAccelerator(buttonNumber: 31, modifiers: []) == "mouse32")
    #expect(recordedMouseAccelerator(buttonNumber: 1, modifiers: []) == nil)
  }

  @Test(arguments: [("mod-mousemiddle", "cmd-mousemiddle"),
    ("mod-shift-mouseback", "cmd-shift-mouseback"), ("ctrl-alt-mousemiddle", "alt-ctrl-mousemiddle")])
  func editingMouseActionPreservesWrittenModifiersAndFollowsMod(accelerator: String, resolved: String) throws {
    let source = """
      mod = "ctrl+alt"
      [keys]
      \(accelerator) = "toggle-overview"
      """
    try withConfig(source) { url, model in
      model.saveMouseBinding(accelerator, accelerator: accelerator, command: "focus-column left")
      #expect(model.message == nil)
      #expect(model.config.keyOverrides == [accelerator: "focus-column left"])
      model.set(table: "", key: "mod", value: "\"cmd\"")
      #expect(model.message == nil)
      let config = try Config.load(from: url)
      #expect(config.keyOverrides == [accelerator: "focus-column left"])
      let written = try #require(config.mouseBindings.keys.first)
      #expect(normalizedMouseAccelerator(written, aliases: config.modifierAliases) == resolved)
    }
  }

  @Test
  func editsWriteOnlyValidConfiguration() throws {
    try withConfig(createDirectory: false) { missing, model in
      model.set(table: "layout", key: "gaps", value: "16")
      try #expect(Config.load(from: missing).layout.gaps == 16)
    }
    let original = "[layout]\ngaps = 8 # keep\n"
    try withConfig(original) { url, model in
      model.set(table: "layout", key: "gaps", value: "300")
      try #expect(Data(contentsOf: url) == Data(original.utf8))
      #expect(model.config.layout.gaps == 8)
      #expect(model.message?.hasPrefix("Settings could not be saved") == true)
    }
  }

  @Test
  func gestureSettingsPreventAndResolveConflicts() throws {
    let toml = """
      [input]
      scroll_gestures = true
      scroll_gesture_fingers = 4
      scroll_gesture_modifier = "none"
      overview_gesture = true
      overview_gesture_fingers = 4
      """
    try withConfig(toml) { url, model in
      #expect(model.config.input.overviewSwipesMoveStrip)
      model.setScrollGesturesEnabled(false)
      model.setScrollGesturesEnabled(true)
      #expect(!model.config.input.scrollGestures)

      model.setScrollGestureFingers(2)
      model.setScrollGesturesEnabled(true)
      model.setScrollGestureFingers(4)
      #expect(model.config.input.scrollGestures && model.config.input.scrollGestureFingers == 2)
      #expect(model.config.scrollGestureModifier != "none" && model.config.input.overviewGestureActive)

      model.setScrollGestureFingers(3)
      model.setOverviewGestureFingers(3)
      let firstSaved = try Config.load(from: url)
      #expect(firstSaved.input.overviewGestureFingers == 4)
      model.setOverviewGestureFingers(nil)
      model.setScrollGestureFingers(4)
      model.setOverviewGestureFingers(3)
      let secondSaved = try Config.load(from: url)
      #expect(secondSaved.input.overviewGestureActive)
    }
  }

  @Test
  func savingWritesThroughASymbolicLink() throws {
    try withConfig("[layout]\ngaps = 8\n") { url, _ in
      let link = url.deletingLastPathComponent().appending(path: "link.toml")
      try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "config.toml")
      DefiSettingsModel(configURL: link).set(table: "layout", key: "gaps", value: "20")
      #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "config.toml")
      #expect(try String(contentsOf: url, encoding: .utf8) == "[layout]\ngaps = 20\n")
    }
  }

  @Test
  func anUnreadableConfigurationIsNeverReplaced() throws {
    try withConfig("# mine\nmod = \"alt\"\n") { url, _ in
      try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: url.path)
      let model = DefiSettingsModel(configURL: url)
      #expect(model.message?.contains("NSCocoaErrorDomain") == false)
      model.setWindowGap(20)
      #expect(model.message != nil)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      #expect(try String(contentsOf: url, encoding: .utf8) == "# mine\nmod = \"alt\"\n")
    }
  }

  @Test
  func anInPlaceSaveReachesAnOpenSettingsWindow() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appending(path: "config.toml")
    try Data("[layout]\ngaps = 8\n".utf8).write(to: url)
    let model = DefiSettingsModel(configURL: url)
    model.startWatching()
    defer { model.stopWatching() }

    let (changes, change) = AsyncStream<Void>.makeStream()
    withObservationTracking { _ = model.config } onChange: { change.finish() }
    let deadline = Task {
      // real-time: times out a real file-system event
      try? await Task.sleep(for: .seconds(5))
      change.finish()
    }
    try Data("[layout]\ngaps = 10\n".utf8).write(to: url)
    for await _ in changes {}
    deadline.cancel()
    #expect(model.config.layout.gaps == 10)
  }

  @Test
  func `Only a save that reached the file is reported`() throws {
    try withConfig("[layout]\ngaps = 8\n") { url, _ in
      let directory = url.deletingLastPathComponent()
      let link = directory.appending(path: "link.toml")
      try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "config.toml")
      var saved: [Double] = []
      let model = DefiSettingsModel(configURL: link, onSave: { saved.append($0.layout.gaps) })
      model.setWindowGap(20)
      model.set(table: "layout", key: "gaps", value: "20.0")
      model.set(table: "layout", key: "gaps", value: "\"wide\"")
      #expect(saved == [20])

      try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
      model.setWindowGap(24)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
      #expect(saved == [20] && model.message != nil && model.config.layout.gaps == 20)

      try Data("[layout]\ngaps = 12\n".utf8).write(to: url, options: .atomic)
      model.setWindowGap(28)
      #expect(saved == [20], "An external edit wins over the save")
    }
  }

  @Test
  func externalReplacementRefreshesAndWinsOverPendingWrite() throws {
    try withConfig("[layout]\ngaps = 8\n") { url, model in
      try Data("[layout]\ngaps = 10\n".utf8).write(to: url, options: .atomic)
      model.refreshExternalChanges()
      #expect(model.config.layout.gaps == 10)

      let external = Data("[layout]\ngaps = 12\n".utf8)
      try external.write(to: url, options: .atomic)
      model.set(table: "layout", key: "outer_top_gap", value: "20")
      try #expect(Data(contentsOf: url) == external && model.config.layout.gaps == 12)
      #expect(model.message?.contains("changed outside Settings") == true)
    }
  }

  @Test(arguments: [1e20, -1e20, .infinity])
  func `A number too large to store is refused with the range it must be in`(typed: Double) throws {
    try withConfig("") { url, model in
      model.set(table: "input", key: "focus_follows_mouse_delay_ms", value: wholeNumber(typed))
      #expect(model.message?.contains("focus_follows_mouse_delay_ms") == true, "\(model.message ?? "none")")
      let saved = try String(contentsOf: url, encoding: .utf8)
      #expect(saved.isEmpty)
    }
    #expect(wholeNumber(119.6) == "120")
  }
}

private struct SeededGenerator: RandomNumberGenerator {
  private var state: UInt64 = 7

  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state ^ (state >> 32)
  }
}
