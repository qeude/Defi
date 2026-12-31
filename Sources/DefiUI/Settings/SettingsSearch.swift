import DefiConfig
import Foundation
import DefiMacOS

enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
  case general = "General"
  case columns = "Columns"
  case spacing = "Spacing & Displays"
  case workspaces = "Workspaces"
  case appRules = "App Rules"
  case appearance = "Appearance"
  case overview = "Overview"
  case menuBar = "Menu Bar"
  case shortcuts = "Shortcuts"
  case input = "Mouse & Trackpad"
  case about = "About"

  var id: Self { self }

  var title: String {
    switch self {
    case .general: String(localized: "General")
    case .columns: String(localized: "Columns")
    case .spacing: String(localized: "Spacing & Displays")
    case .workspaces: String(localized: "Workspaces")
    case .appRules: String(localized: "App Rules")
    case .appearance: String(localized: "Appearance")
    case .overview: String(localized: "Overview")
    case .menuBar: String(localized: "Menu Bar")
    case .shortcuts: String(localized: "Shortcuts")
    case .input: String(localized: "Mouse & Trackpad")
    case .about: String(localized: "About")
    }
  }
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
  case menuBarColumnsStyle
  case menuBarColumnsAppColors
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
  case hideParkedEdges
  case parkInCorners
  case modSymbol
  case focusFollowsPointer
  case pointerFollowsFocus
  case modDragMovesWindows
  case pointerFocusScroll
  case pointerFocusDelay
  case mouseButtons
  case scrollGestures
  case scrollGestureFingers
  case scrollGestureModifier
  case scrollGestureSpeed
  case scrollGestureWheelNotches
  case scrollGestureWheelSmooth
  case scrollGestureWheelSpeed
  case scrollGestureSnap
  case haptics
  case overviewGesture
  case overviewGestureFocusesHovered
  case modKey
  case modKeySide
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

  private var metadata: (page: SettingsPage, terms: String) {
    switch self {
    case .accessibility: (.general, "permissions accessibility settings system app protection override control all apps")
    case .screenRecording: (.general, "permissions screen recording capture animations previews")
    case .launchAtLogin: (.general, "startup launch login launch defi at login")
    case .automaticUpdates: (.general, "updates automatic check automatically check for updates")
    case .supportPrompt: (.general, "support prompt reminder changelog show what's new after updates")
    case .menuBar: (.menuBar, "menu_bar.enabled")
    case .workspaceDisplay: (.menuBar, "menu_bar.workspace_style icon only icon and name name only number none")
    case .menuBarIndicator: (.menuBar, "menu_bar.indicator dots pills boxes circles rectangles spaces")
    case .menuBarInactiveStyle: (.menuBar, "menu_bar.inactive_style filled outlined dimmed bordered")
    case .menuBarEqualWidth: (.menuBar, "menu_bar.equal_width same width")
    case .menuBarDisplays: (.menuBar, "menu_bar.show all displays focused display monitors active workspace only")
    case .menuBarColumns: (.menuBar, "menu_bar.columns minimap overview strip windows map")
    case .menuBarColumnsStyle: (.menuBar, "menu_bar.columns_style minimap bars app icons")
    case .menuBarColumnsAppColors: (.menuBar, "menu_bar.columns_app_colors tint icons")
    case .menuBarColumnsWidth: (.menuBar, "menu_bar.columns_width minimap size maximum")
    case .configurationFile: (.general, "configuration file config toml path")
    case .configurationGuide: (.general, "documentation configuration guide")
    case .logs: (.general, "diagnostics logs troubleshooting triage issue claude codex")
    case .about: (.about, "version build github repository releases release notes updates documentation issues website twitter support sponsor donate")
    case .defaultColumnWidth: (.columns, "layout.default_column_width default column width")
    case .focusedColumn: (.columns, "layout.center_focused_column reveal as needed always center on overflow focused column")
    case .centerLoneColumn: (.columns, "layout.always_center_single_column single only one column middle center a lone column")
    case .newColumns: (.columns, "layout.default_column_display tabbed tabs normal stacked column display new columns")
    case .widthPresets: (.columns, "layout.preset_column_widths cycle width preset add remove width presets")
    case .heightPresets: (
      .columns, "layout.preset_window_heights switch stacked window height preset add remove height presets"
    )
    case .displayLayouts: (
      .spacing, "layout.monitors display monitor screen ultrawide laptop override default_column_width preset_column_widths per-display column widths gaps outer_top_gap outer_right_gap outer_bottom_gap outer_left_gap edges struts per-display layout"
    )
    case .screenMargins: (
      .spacing, "layout.gaps default gap outer_top_gap outer_right_gap outer_bottom_gap outer_left_gap between windows screen margins edges"
    )
    case .animations: (.appearance, "animation.enabled enable animations")
    case .animationStiffness: (.appearance, "animation.stiffness spring speed faster slower")
    case .animationDamping: (.appearance, "animation.damping_ratio spring overshoot bounce")
    case .reservedTop: (.spacing, "layout.reserved_top reserved top area")
    case .reservedBottom: (.spacing, "layout.reserved_bottom reserved bottom area")
    case .hideParkedEdges: (.spacing, "layout.hide_parked_edges black line sliver screen edge parked windows hide parked window edges")
    case .parkInCorners: (.spacing, "layout.park_in_corners shadow dark band screen edge parked windows park hidden windows in the corners")
    case .modSymbol: (.shortcuts, "mod hyper symbol shortcut display")
    case .focusFollowsPointer: (.input, "input.focus_follows_mouse mouse focus follows pointer")
    case .pointerFollowsFocus: (.input, "input.mouse_follows_focus mouse move pointer to keyboard focus")
    case .modDragMovesWindows: (.input, "input.mod_drag_moves_windows mouse modifier reorder option command click drag windows with the modifier")
    case .pointerFocusScroll: (.input, "input.focus_follows_mouse_max_scroll_amount mouse")
    case .pointerFocusDelay: (.input, "input.focus_follows_mouse_delay_ms mouse")
    case .mouseButtons: (.input, "keys mousemiddle mouseback mouseforward mouse button side back forward middle bindings shortcuts")
    case .scrollGestures: (.input, "input.scroll_gestures trackpad swipe gesture wheel move the strip with swipes")
    case .scrollGestureFingers: (.input, "input.scroll_gesture_fingers trackpad three four fingers swipe gesture")
    case .scrollGestureModifier: (.input, "input.scroll_gesture_modifier trackpad swipe gesture wheel modifier")
    case .scrollGestureSnap: (.input, "input.scroll_gesture_snap trackpad swipe free position center snap to columns")
    case .scrollGestureSpeed: (.input, "input.scroll_gesture_speed trackpad swipe gesture faster slower")
    case .scrollGestureWheelNotches: (.input, "input.scroll_gesture_wheel_notches mouse trackball scroll sensitivity slower steps")
    case .scrollGestureWheelSmooth: (.input, "input.scroll_gesture_wheel_smooth mouse trackball continuous scroll glide")
    case .scrollGestureWheelSpeed: (.input, "input.scroll_gesture_wheel_speed mouse trackball scroll sensitivity faster slower")
    case .haptics: (.input, "input.haptics trackpad tap vibration force touch swipe drag resize limit")
    case .overviewGesture: (.overview, "input.overview_gesture input.overview_gesture_fingers trackpad swipe gesture three four fingers mission control overview swipe")
    case .overviewGestureFocusesHovered: (.overview, "input.overview_gesture_focuses_hovered trackpad swipe gesture overview close hover mouse mission control swipe down focuses the window under the pointer")
    case .modKey: (.shortcuts, "mod modifier keyboard hyper prefix mod key")
    case .modKeySide: (.shortcuts, "mod lalt ralt lcmd rcmd lctrl rctrl lshift rshift")
    case .customShortcut: (.shortcuts, "custom command keybinding keyboard binding")
    case .cheatsheet: (.shortcuts, "show_cheatsheet_on_modifier_hold shortcut guide cheatsheet show cheatsheet when holding the main modifier")
    case .keyboardShortcuts: (.shortcuts, "keys keybinding bindings record reset actions")
    case .focusedBorder: (.appearance, "decorations.borders.enabled show focused window border")
    case .borderWidth: (.appearance, "decorations.borders.width")
    case .focusedBorderColor: (.appearance, "decorations.borders.color focused border color")
    case .floatingBorderColor: (
      .appearance, "decorations.borders.floating_color separate floating window dialog focus ring color floating border color"
    )
    case .unfocusedBorders: (.appearance, "decorations.borders.inactive_enabled show unfocused window borders")
    case .unfocusedBorderColor: (.appearance, "decorations.borders.inactive_color unfocused border color")
    case .captureBorders: (.appearance, "decorations.borders.capture_enabled include borders in screenshots")
    case .borderPlacement: (.appearance, "decorations.borders.placement inside window outside window border placement")
    case .unfocusedDim: (.appearance, "decorations.borders.inactive_dim dim darken inactive unfocused dim unfocused windows")
    case .overviewScale: (.overview, "overview.zoom scale")
    case .overviewCornerRadius: (.overview, "overview.window_corner_radius corner radius")
    case .windowPreviews: (.overview, "overview.window_previews screen recording show optional window previews")
    case .overviewSearchBar: (.overview, "overview.search_bar filter type to filter show search bar")
    case .overviewFreeScroll: (.overview, "overview.free_scroll pan trackpad two finger scroll diagonal canvas command strip scroll the overview freely")
    case .overviewPinchZoom: (.overview, "overview.pinch_zoom trackpad pinch zoom magnify scale two finger pinch to zoom the overview")
    case .namedWorkspaces: (.workspaces, "workspaces.names workspace name rename reorder add delete")
    case .defaultWorkspace: (.workspaces, "workspaces.default startup workspace")
    case .workspaceNameOnSwitch: (.workspaces, "workspaces.show_name_on_switch hud overlay announce lost")
    case .addAppRule: (.appRules, "rules application rule add")
    case .appRules: (.appRules, "rules app rules add edit reorder remove")
    }
  }

  var page: SettingsPage { metadata.page }
  var title: LocalizedStringResource {
    switch self {
    case .accessibility: "Accessibility"
    case .screenRecording: "Screen Recording"
    case .launchAtLogin: "Open Defi at login"
    case .automaticUpdates: "Check for updates automatically"
    case .supportPrompt: "Show what's new after an update"
    case .menuBar: "Show Defi in the menu bar"
    case .workspaceDisplay: "Workspace labels"
    case .menuBarIndicator: "Workspace indicator"
    case .menuBarInactiveStyle: "Inactive workspaces"
    case .menuBarEqualWidth: "Equal workspace widths"
    case .menuBarDisplays: "Displays"
    case .menuBarColumns: "Show the columns of the active workspace"
    case .menuBarColumnsStyle: "Show columns as"
    case .menuBarColumnsAppColors: "Fill columns with app colors"
    case .menuBarColumnsWidth: "Columns width"
    case .configurationFile: "Open Configuration File…"
    case .configurationGuide: "Configuration Guide…"
    case .logs: "Open Logs Folder…"
    case .about: "About Defi"
    case .defaultColumnWidth: "Column width"
    case .focusedColumn: "When focus moves to another column"
    case .centerLoneColumn: "Center a column that is alone"
    case .newColumns: "Several windows in one column"
    case .widthPresets: "Column widths to cycle through"
    case .heightPresets: "Window heights to cycle through"
    case .displayLayouts: "Different settings for one display"
    case .screenMargins: "Spacing"
    case .animations: "Animate windows"
    case .animationStiffness: "Spring stiffness"
    case .animationDamping: "Damping ratio"
    case .reservedTop: "Kept free for a top bar"
    case .reservedBottom: "Kept free for a bottom bar"
    case .hideParkedEdges: "Cover the edge of hidden windows"
    case .parkInCorners: "Keep hidden windows in the bottom corners"
    case .modSymbol: "Show mod as ✧"
    case .focusFollowsPointer: "Focus follows the pointer"
    case .pointerFollowsFocus: "Pointer follows the keyboard focus"
    case .modDragMovesWindows: "Drag a window from anywhere with the modifier"
    case .pointerFocusScroll: "Maximum pointer-focus scroll"
    case .pointerFocusDelay: "Pointer-focus delay"
    case .mouseButtons: "Add Mouse Button Binding…"
    case .scrollGestures: "Swipe between columns and workspaces"
    case .scrollGestureFingers: "Fingers"
    case .scrollGestureModifier: "Only while holding the modifier"
    case .scrollGestureSnap: "Stop on a column"
    case .scrollGestureSpeed: "Swipe speed"
    case .scrollGestureWheelNotches: "Wheel notches per column"
    case .scrollGestureWheelSmooth: "Smooth wheel scrolling"
    case .scrollGestureWheelSpeed: "Wheel speed"
    case .haptics: "Haptic feedback"
    case .overviewGesture: "Trackpad swipe up"
    case .overviewGestureFocusesHovered: "Swipe down goes to the window under the pointer"
    case .modKey: "Main modifier"
    case .modKeySide: "Side of the keyboard"
    case .customShortcut: "Add Custom Shortcut"
    case .cheatsheet: "Show every shortcut while holding the modifier"
    case .keyboardShortcuts: "Keyboard shortcuts"
    case .focusedBorder: "Focused window border"
    case .borderWidth: "Border width"
    case .focusedBorderColor: "Focused window border color"
    case .floatingBorderColor: "Floating window border color"
    case .unfocusedBorders: "Border on other windows"
    case .unfocusedBorderColor: "Border color of other windows"
    case .captureBorders: "Borders in screenshots"
    case .borderPlacement: "Border position"
    case .unfocusedDim: "Dim other windows"
    case .overviewScale: "Overview zoom"
    case .overviewCornerRadius: "Window corner radius"
    case .windowPreviews: "Pictures of your windows"
    case .overviewSearchBar: "Search bar"
    case .overviewFreeScroll: "Scroll in every direction"
    case .overviewPinchZoom: "Pinch to zoom"
    case .namedWorkspaces: "Named workspaces"
    case .defaultWorkspace: "Default workspace"
    case .workspaceNameOnSwitch: "Show the workspace name when switching"
    case .addAppRule: "Add App Rule"
    case .appRules: "Application rules"
    }
  }
  var terms: String { metadata.terms }
}

enum SettingsWorkspaceField: CaseIterable, Sendable {
  case name, icon, display, displayNumber

  var title: String {
    switch self {
    case .name: String(localized: "Workspace name")
    case .icon: String(localized: "Workspace icon")
    case .display: String(localized: "Workspace display")
    case .displayNumber: String(localized: "Display number")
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
    case .shortcut: .shortcuts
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

  /// Everything a query can match, ready to search.
  var searchText: String {
    SettingsSearchCatalog.normalizedSearchText([title, context, detail, terms].joined(separator: " "))
  }
}

enum SettingsSearchCatalog {
  struct Entry {
    let result: SettingsSearchResult
    let text: String
  }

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
    filter(entries(config: config, shortcuts: shortcuts, resolution: resolution), matching: query)
  }

  static func filter(_ entries: [Entry], matching query: String) -> [SettingsSearchResult] {
    let terms = searchTerms(query)
    guard !terms.isEmpty else { return [] }
    return entries.filter { matches(terms, in: $0.text) }.map(\.result)
  }

  static func entries(
    config: Config, shortcuts: [SettingsShortcutRow], resolution: ShortcutResolution?
  ) -> [Entry] {
    // Each lookup of a localized string is slow, so the ones shared by many results are read once.
    let pageContext = String(localized: "Settings page")
    let pages = SettingsPage.allCases.map {
      SettingsSearchResult(destination: .page($0), title: $0.title, context: pageContext)
    }
    let options = SettingsOption.allCases.map {
      SettingsSearchResult(destination: .option($0), title: String(localized: $0.title),
        context: $0.page.title, terms: $0.terms)
    }
    let workspaceContext = String(localized: "Workspaces · Named workspaces")
    let fields = SettingsWorkspaceField.allCases.map { (field: $0, title: $0.title) }
    let workspaces = config.workspaces.names.flatMap { name in
      fields.compactMap { field, title -> SettingsSearchResult? in
        if field == .displayNumber && config.workspaces.monitors[name] == nil { return nil }
        return SettingsSearchResult(destination: .workspace(name: name, field: field),
          title: "\(title) · \(name)", context: workspaceContext, terms: field.terms)
      }
    }
    return (pages + options + workspaces + shortcutResults(config: config, shortcuts: shortcuts, resolution: resolution))
      .map { Entry(result: $0, text: $0.searchText) }
  }

  static func shortcutResults(
    config: Config, shortcuts: [SettingsShortcutRow], resolution: ShortcutResolution? = nil
  ) -> [SettingsSearchResult] {
    let bindings = Dictionary(grouping: shortcuts, by: \.command)
    let context = String(localized: "Shortcuts")
    let notAssigned = String(localized: "Not assigned")
    return SettingsShortcutActions.commands(workspaces: config.workspaces.names, rows: shortcuts).map { command in
      let rows = bindings[command] ?? []
      let keyLabels = rows.map {
        shortcutKeyLabel($0.accelerator, aliases: config.modifierAliases, resolved: resolution)
      }
      let labels = zip(rows, keyLabels).map { row, label in
        row.isEnabled ? label : String(localized: "\(label) (Disabled)")
      }
      let keys = zip(rows, keyLabels).flatMap { row, label -> [String] in
        let normalized = normalizedAccelerator(row.accelerator, aliases: config.modifierAliases) ?? row.accelerator
        let words = normalized.replacingOccurrences(of: "alt", with: "option")
          .replacingOccurrences(of: "ctrl", with: "control")
          .replacingOccurrences(of: "cmd", with: "command")
        return [row.accelerator, normalized, words, label,
          shortcutKeyLabel(row.accelerator, aliases: config.modifierAliases, displayMod: true, resolved: resolution)]
      }
      return SettingsSearchResult(destination: .shortcut(command), title: commandTitle(command),
        context: context, detail: labels.isEmpty ? notAssigned : labels.joined(separator: " · "),
        terms: ([command, "keys keybinding binding shortcut"] + keys).joined(separator: " "))
    }
  }

  static func commandTitle(_ command: String) -> String {
    shortcutActionTitle(command)
  }

  static func matches(_ query: String, in text: String) -> Bool {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
    let terms = searchTerms(query)
    return !terms.isEmpty && matches(terms, in: normalizedSearchText(text))
  }

  private static func searchTerms(_ query: String) -> [String] {
    normalizedSearchText(query).split(whereSeparator: \.isWhitespace).map(String.init)
  }

  private static func matches(_ terms: [String], in text: String) -> Bool {
    terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
  }

  fileprivate static func normalizedSearchText(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "-", with: " ")
      .replacingOccurrences(of: "_", with: " ")
      .replacingOccurrences(of: "+", with: " ")
  }
}

/// Keeps the catalog between keystrokes. A new shortcut resolution follows every change of the
/// configuration or the keyboard layout, the only inputs that change while Defi runs.
@MainActor
final class SettingsSearchCache {
  private var version: Int?
  private var entries: [SettingsSearchCatalog.Entry] = []
  private(set) var buildCount = 0

  func results(matching query: String, model: DefiSettingsModel) -> [SettingsSearchResult] {
    if version != model.shortcutResolutionVersion {
      entries = SettingsSearchCatalog.entries(
        config: model.config, shortcuts: model.shortcutRows, resolution: model.shortcutResolution)
      version = model.shortcutResolutionVersion
      buildCount += 1
    }
    return SettingsSearchCatalog.filter(entries, matching: query)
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
