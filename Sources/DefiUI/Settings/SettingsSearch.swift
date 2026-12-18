import DefiConfig
import Foundation
import DefiMacOS

enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
  case general = "General"
  case layout = "Layout"
  case keyboard = "Keyboard"
  case input = "Mouse & Trackpad"
  case appearance = "Appearance"
  case menuBar = "Menu Bar"
  case workspaces = "Workspaces"
  case appRules = "App Rules"
  case about = "About"

  var id: Self { self }
}

enum SettingsOption: String, CaseIterable, Sendable {
  case accessibility
  case screenRecording
  case launchAtLogin
  case automaticUpdates
  case supportPrompt
  case menuBar
  case workspaceDisplay
  case menuBarIndicator
  case menuBarInactiveStyle
  case menuBarEqualWidth
  case menuBarDisplays
  case menuBarColumns
  case menuBarColumnsWidth
  case configurationFile
  case configurationGuide
  case logs
  case about
  case defaultColumnWidth
  case focusedColumn
  case centerLoneColumn
  case newColumns
  case widthPresets
  case heightPresets
  case screenMargins
  case displayLayouts
  case animations
  case animationStiffness
  case animationDamping
  case reservedTop
  case reservedBottom
  case modSymbol
  case focusFollowsPointer
  case pointerFollowsFocus
  case pointerFocusScroll
  case pointerFocusDelay
  case scrollGestures
  case scrollGestureFingers
  case scrollGestureModifier
  case scrollGestureSpeed
  case scrollGestureSnap
  case haptics
  case overviewGesture
  case overviewGestureFocusesHovered
  case modKey
  case customShortcut
  case cheatsheet
  case keyboardShortcuts
  case focusedBorder
  case borderWidth
  case focusedBorderColor
  case floatingBorderColor
  case unfocusedBorders
  case unfocusedBorderColor
  case captureBorders
  case borderPlacement
  case unfocusedDim
  case overviewScale
  case overviewCornerRadius
  case windowPreviews
  case overviewSearchBar
  case overviewFreeScroll
  case overviewPinchZoom
  case namedWorkspaces
  case defaultWorkspace
  case workspaceNameOnSwitch
  case addAppRule
  case appRules

  private var metadata: (page: SettingsPage, title: String, terms: String) {
    switch self {
    case .accessibility: (.general, "Accessibility", "permissions accessibility settings system app protection override control all apps")
    case .screenRecording: (.general, "Screen Recording", "permissions screen recording capture animations previews")
    case .launchAtLogin: (.general, "Launch Defi at login", "startup launch login")
    case .automaticUpdates: (.general, "Automatically check for updates", "updates automatic check")
    case .supportPrompt: (.general, "Ask for support after major updates", "support prompt reminder")
    case .menuBar: (.menuBar, "Show Defi in the menu bar", "menu_bar.enabled")
    case .workspaceDisplay: (.menuBar, "Workspace labels", "menu_bar.workspace_style icon only icon and name name only number none")
    case .menuBarIndicator: (.menuBar, "Workspace indicator", "menu_bar.indicator dots pills boxes circles rectangles spaces")
    case .menuBarInactiveStyle: (.menuBar, "Inactive workspaces", "menu_bar.inactive_style filled outlined dimmed bordered")
    case .menuBarEqualWidth: (.menuBar, "Equal workspace widths", "menu_bar.equal_width same width")
    case .menuBarDisplays: (.menuBar, "Displays", "menu_bar.show all displays focused display monitors active workspace only")
    case .menuBarColumns: (.menuBar, "Show the columns of the active workspace", "menu_bar.columns minimap overview strip windows map")
    case .menuBarColumnsWidth: (.menuBar, "Columns width", "menu_bar.columns_width minimap size maximum")
    case .configurationFile: (.general, "Open Configuration File…", "configuration file config toml path")
    case .configurationGuide: (.general, "Configuration Guide…", "documentation configuration guide")
    case .logs: (.general, "Open Logs Folder…", "diagnostics logs troubleshooting triage issue claude codex")
    case .about: (.about, "About Defi", "version build github repository releases release notes updates documentation issues website twitter support sponsor donate")
    case .defaultColumnWidth: (.layout, "Default column width", "layout.default_column_width")
    case .focusedColumn: (.layout, "Focused column", "layout.center_focused_column reveal as needed always center on overflow")
    case .centerLoneColumn: (.layout, "Center a lone column", "layout.always_center_single_column single only one column middle")
    case .newColumns: (.layout, "New columns", "layout.default_column_display tabbed tabs normal stacked column display")
    case .widthPresets: (.layout, "Width presets", "layout.preset_column_widths cycle width preset add remove")
    case .heightPresets: (
      .layout, "Height presets", "layout.preset_window_heights switch stacked window height preset add remove"
    )
    case .displayLayouts: (
      .layout, "Per-display layout",
      "layout.monitors display monitor screen ultrawide laptop override default_column_width preset_column_widths per-display column widths gaps outer_top_gap outer_right_gap outer_bottom_gap outer_left_gap edges struts"
    )
    case .screenMargins: (
      .layout, "Spacing",
      "layout.gaps default gap outer_top_gap outer_right_gap outer_bottom_gap outer_left_gap between windows screen margins edges"
    )
    case .animations: (.appearance, "Enable animations", "animation.enabled")
    case .animationStiffness: (.appearance, "Spring stiffness", "animation.stiffness spring speed faster slower")
    case .animationDamping: (.appearance, "Damping ratio", "animation.damping_ratio spring overshoot bounce")
    case .reservedTop: (.layout, "Reserved top area", "layout.reserved_top")
    case .reservedBottom: (.layout, "Reserved bottom area", "layout.reserved_bottom")
    case .modSymbol: (.keyboard, "Show mod as ✧", "mod hyper symbol shortcut display")
    case .focusFollowsPointer: (.input, "Focus follows pointer", "input.focus_follows_mouse mouse")
    case .pointerFollowsFocus: (.input, "Move pointer to keyboard focus", "input.mouse_follows_focus mouse")
    case .pointerFocusScroll: (.input, "Maximum pointer-focus scroll", "input.focus_follows_mouse_max_scroll_amount mouse")
    case .pointerFocusDelay: (.input, "Pointer-focus delay", "input.focus_follows_mouse_delay_ms mouse")
    case .scrollGestures: (.input, "Move the strip with swipes", "input.scroll_gestures trackpad swipe gesture wheel")
    case .scrollGestureFingers: (.input, "Fingers", "input.scroll_gesture_fingers trackpad three four fingers swipe gesture")
    case .scrollGestureModifier: (.input, "Only while holding the modifier", "input.scroll_gesture_modifier trackpad swipe gesture wheel modifier")
    case .scrollGestureSnap: (.input, "Snap to columns", "input.scroll_gesture_snap trackpad swipe free position center")
    case .scrollGestureSpeed: (.input, "Swipe speed", "input.scroll_gesture_speed trackpad swipe gesture faster slower")
    case .haptics: (.input, "Haptic feedback", "input.haptics trackpad tap vibration force touch swipe drag resize limit")
    case .overviewGesture: (.input, "Overview swipe", "input.overview_gesture input.overview_gesture_fingers trackpad swipe gesture three four fingers mission control")
    case .overviewGestureFocusesHovered: (.input, "Swipe down focuses the window under the pointer", "input.overview_gesture_focuses_hovered trackpad swipe gesture overview close hover mouse mission control")
    case .modKey: (.keyboard, "Mod key", "mod modifier keyboard hyper prefix")
    case .customShortcut: (.keyboard, "Add Custom Shortcut", "custom command keybinding keyboard binding")
    case .cheatsheet: (.keyboard, "Show cheatsheet when holding the main modifier", "show_cheatsheet_on_modifier_hold shortcut guide cheatsheet")
    case .keyboardShortcuts: (.keyboard, "Keyboard shortcuts", "keys keybinding bindings record reset actions")
    case .focusedBorder: (.appearance, "Show focused window border", "decorations.borders.enabled")
    case .borderWidth: (.appearance, "Border width", "decorations.borders.width")
    case .focusedBorderColor: (.appearance, "Focused border color", "decorations.borders.color")
    case .floatingBorderColor: (
      .appearance, "Floating border color",
      "decorations.borders.floating_color separate floating window dialog focus ring color"
    )
    case .unfocusedBorders: (.appearance, "Show unfocused window borders", "decorations.borders.inactive_enabled")
    case .unfocusedBorderColor: (.appearance, "Unfocused border color", "decorations.borders.inactive_color")
    case .captureBorders: (.appearance, "Include borders in screenshots", "decorations.borders.capture_enabled")
    case .borderPlacement: (.appearance, "Border placement", "decorations.borders.placement inside window outside window")
    case .unfocusedDim: (.appearance, "Dim unfocused windows", "decorations.borders.inactive_dim dim darken inactive unfocused")
    case .overviewScale: (.appearance, "Scale", "overview.zoom scale")
    case .overviewCornerRadius: (.appearance, "Corner radius", "overview.window_corner_radius")
    case .windowPreviews: (.appearance, "Show optional window previews", "overview.window_previews screen recording")
    case .overviewSearchBar: (.appearance, "Show search bar", "overview.search_bar filter type to filter")
    case .overviewFreeScroll: (.appearance, "Scroll the Overview freely", "overview.free_scroll pan trackpad two finger scroll diagonal canvas command strip")
    case .overviewPinchZoom: (.appearance, "Pinch to zoom the Overview", "overview.pinch_zoom trackpad pinch zoom magnify scale two finger")
    case .namedWorkspaces: (.workspaces, "Named workspaces", "workspaces.names workspace name rename reorder add delete")
    case .defaultWorkspace: (.workspaces, "Default workspace", "workspaces.default startup workspace")
    case .workspaceNameOnSwitch: (.workspaces, "Show the workspace name when switching", "workspaces.show_name_on_switch hud overlay announce lost")
    case .addAppRule: (.appRules, "Add App Rule", "rules application rule add")
    case .appRules: (.appRules, "Application rules", "rules app rules add edit reorder remove")
    }
  }

  var page: SettingsPage { metadata.page }
  var title: String { metadata.title }
  var terms: String { metadata.terms }
}

enum SettingsWorkspaceField: CaseIterable, Sendable {
  case name, icon, display, displayNumber

  var title: String {
    switch self {
    case .name: "Workspace name"
    case .icon: "Workspace icon"
    case .display: "Workspace display"
    case .displayNumber: "Display number"
    }
  }

  var terms: String {
    switch self {
    case .name: "workspaces.names rename"
    case .icon: "workspaces.icons SF Symbol"
    case .display: "workspaces.monitor_ids workspaces.monitors monitor affinity priority fallback"
    case .displayNumber: "workspaces.monitors display position"
    }
  }
}

enum SettingsSearchAnchor: Hashable {
  case option(SettingsOption)
  case keyboardShortcuts
  case workspace(String)
}

enum SettingsDestination: Hashable {
  case page(SettingsPage)
  case option(SettingsOption)
  case shortcut(String)
  case workspace(name: String, field: SettingsWorkspaceField)

  var page: SettingsPage {
    switch self {
    case .page(let page): page
    case .option(let option): option.page
    case .shortcut: .keyboard
    case .workspace: .workspaces
    }
  }

  var anchor: SettingsSearchAnchor? {
    switch self {
    case .page: nil
    case .option(let option): option == .keyboardShortcuts ? .keyboardShortcuts : .option(option)
    case .shortcut: .keyboardShortcuts
    case .workspace(let name, _): .workspace(name)
    }
  }
}

struct SettingsRevealRequest: Equatable {
  let destination: SettingsDestination
  let id = UUID()
}

struct SettingsSearchResult: Identifiable {
  let destination: SettingsDestination
  let title: String
  let context: String
  var detail: String = ""
  var terms: String = ""

  var id: SettingsDestination { destination }

  func matches(_ query: String) -> Bool {
    SettingsSearchCatalog.matches(query, in: [title, context, detail, terms].joined(separator: " "))
  }
}

enum SettingsSearchCatalog {
  static func contains(_ destination: SettingsDestination, config: Config, shortcuts: [SettingsShortcutRow]) -> Bool {
    switch destination {
    case .page, .option:
      true
    case .shortcut(let command):
      SettingsShortcutActions.commands(workspaces: config.workspaces.names, rows: shortcuts).contains(command)
    case .workspace(let name, let field):
      config.workspaces.names.contains(name)
        && (field != .displayNumber || config.workspaces.monitors[name] != nil)
    }
  }

  static func results(
    matching query: String, config: Config, shortcuts: [SettingsShortcutRow],
    resolution: ShortcutResolution? = nil
  ) -> [SettingsSearchResult] {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
    let pages = SettingsPage.allCases.map {
      SettingsSearchResult(destination: .page($0), title: $0.rawValue, context: "Settings page")
    }
    let options = SettingsOption.allCases.map {
      SettingsSearchResult(destination: .option($0), title: $0.title,
        context: $0.page.rawValue, terms: $0.terms)
    }
    let workspaces = config.workspaces.names.flatMap { name in
      SettingsWorkspaceField.allCases.compactMap { field -> SettingsSearchResult? in
        if field == .displayNumber && config.workspaces.monitors[name] == nil { return nil }
        return SettingsSearchResult(destination: .workspace(name: name, field: field),
          title: "\(field.title) · \(name)", context: "Workspaces · Named workspaces", terms: field.terms)
      }
    }
    return (pages + options + workspaces + shortcutResults(config: config, shortcuts: shortcuts, resolution: resolution))
      .filter { $0.matches(query) }
  }

  static func shortcutResults(
    config: Config, shortcuts: [SettingsShortcutRow], resolution: ShortcutResolution? = nil
  ) -> [SettingsSearchResult] {
    let bindings = Dictionary(grouping: shortcuts, by: \.command)
    return SettingsShortcutActions.commands(workspaces: config.workspaces.names, rows: shortcuts).map { command in
      let rows = bindings[command] ?? []
      let labels = rows.map { row in
        let label = shortcutKeyLabel(
          row.accelerator, aliases: config.modifierAliases, resolved: resolution)
        return label + (row.isEnabled ? "" : " (Disabled)")
      }
      let keys = rows.flatMap { row -> [String] in
        let normalized = normalizedAccelerator(row.accelerator, aliases: config.modifierAliases) ?? row.accelerator
        let words = normalized.replacingOccurrences(of: "alt", with: "option")
          .replacingOccurrences(of: "ctrl", with: "control")
          .replacingOccurrences(of: "cmd", with: "command")
        return [row.accelerator, normalized, words,
          shortcutKeyLabel(row.accelerator, aliases: config.modifierAliases, resolved: resolution),
          shortcutKeyLabel(row.accelerator, aliases: config.modifierAliases, displayMod: true, resolved: resolution)]
      }
      return SettingsSearchResult(destination: .shortcut(command), title: commandTitle(command),
        context: "Input · Keyboard shortcuts", detail: labels.isEmpty ? "Not assigned" : labels.joined(separator: " · "),
        terms: ([command, "keys keybinding binding shortcut"] + keys).joined(separator: " "))
    }
  }

  static func commandTitle(_ command: String) -> String {
    command.replacingOccurrences(of: "-", with: " ").capitalized
  }

  static func matches(_ query: String, in text: String) -> Bool {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
    let query = normalizedSearchText(query).split(whereSeparator: \.isWhitespace)
    guard !query.isEmpty else { return false }
    let text = normalizedSearchText(text)
    return query.allSatisfy { text.localizedCaseInsensitiveContains(String($0)) }
  }

  private static func normalizedSearchText(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "-", with: " ")
      .replacingOccurrences(of: "_", with: " ")
      .replacingOccurrences(of: "+", with: " ")
  }
}

enum SettingsShortcutFilter: Equatable {
  case query(String)
  case command(String)

  var text: String {
    switch self {
    case .query(let text), .command(let text): text
    }
  }

  func includes(_ command: String) -> Bool {
    switch self {
    case .query(let query): SettingsSearchCatalog.matches(query, in: command)
    case .command(let target): command == target
    }
  }
  /// A query or a revealed command narrows the list; otherwise it shows grouped by category.
  var isActive: Bool {
    switch self {
    case .query(let query): !query.trimmingCharacters(in: .whitespaces).isEmpty
    case .command: true
    }
  }
}
