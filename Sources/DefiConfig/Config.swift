import DefiModel
import Foundation
import TOMLDecoder

public struct Config: Equatable, Sendable {
  public var input: InputConfig
  public var layout: LayoutConfig
  public var animation: AnimationConfig
  public var overview: OverviewConfig
  public var decorations: DecorationsConfig
  public var menuBar: MenuBarConfig
  public var workspaces: WorkspacesConfig
  /// The `+`-separated modifiers that `mod` stands for in every accelerator.
  public var mod: String
  public var showCheatsheetOnModifierHold: Bool
  public var disabledKeys: [String]
  public var keys: [String: String]
  public var keyOverrides: [String: String]
  public var rules: [Rule]

  public init(
    input: InputConfig = InputConfig(),
    layout: LayoutConfig = LayoutConfig(),
    animation: AnimationConfig = AnimationConfig(),
    overview: OverviewConfig = OverviewConfig(),
    decorations: DecorationsConfig = DecorationsConfig(),
    menuBar: MenuBarConfig = MenuBarConfig(),
    workspaces: WorkspacesConfig = WorkspacesConfig(),
    mod: String = Config.defaultMod,
    showCheatsheetOnModifierHold: Bool = true,
    disabledKeys: [String] = [],
    keys: [String: String]? = nil,
    rules: [Rule] = []
  ) {
    self.input = input
    self.layout = layout
    self.animation = animation
    self.overview = overview
    self.decorations = decorations
    self.menuBar = menuBar
    self.workspaces = workspaces
    self.mod = mod
    let modifierAliases = ["mod": mod]
    self.showCheatsheetOnModifierHold = showCheatsheetOnModifierHold
    self.disabledKeys = disabledKeys
    self.keyOverrides = keys ?? [:]
    let defaults = Self.defaultKeys(
      modifier: "mod", workspaceNames: workspaces.names,
      aliases: modifierAliases, mod: mod
    ).filter { accelerator, _ in
      guard let normalized = normalizedAccelerator(accelerator, aliases: modifierAliases) else {
        return true
      }
      return !disabledKeys.contains { normalizedAccelerator($0, aliases: modifierAliases) == normalized }
    }
    self.keys = mergingKeyBindings(
      defaults,
      overrides: keys ?? [:], aliases: modifierAliases
    )
    self.rules = rules
  }

  public static func decode(_ data: Data) throws -> Config {
    try decode(data, removedKeys: removedConfigKeys)
  }

  static func decode(_ data: Data, removedKeys: [String: String]) throws -> Config {
    if !removedKeys.isEmpty, let removed = firstRemovedKey(in: try TOMLTable(source: data), removed: removedKeys) {
      throw ConfigError.removedKey(removed.key, replacement: removed.replacement)
    }
    let raw = try TOMLDecoder().decode(RawConfig.self, from: data)
    let workspaces = raw.workspaces ?? WorkspacesConfig()
    let config = Config(
      input: raw.input ?? InputConfig(),
      layout: raw.layout ?? LayoutConfig(),
      animation: raw.animation ?? AnimationConfig(),
      overview: raw.overview ?? OverviewConfig(),
      decorations: raw.decorations ?? DecorationsConfig(),
      menuBar: raw.menuBar ?? MenuBarConfig(),
      workspaces: workspaces,
      mod: raw.mod ?? defaultMod,
      showCheatsheetOnModifierHold: raw.showCheatsheetOnModifierHold ?? true,
      disabledKeys: raw.disabledKeys ?? [],
      keys: raw.keys,
      rules: raw.rules ?? []
    )
    try config.validate()
    return config
  }

  public static func load(from url: URL?) throws -> Config {
    let path = url ?? defaultURL
    guard FileManager.default.fileExists(atPath: path.path) else {
      return Config()
    }
    return try decode(Data(contentsOf: path))
  }

  public static let defaultMod = "ctrl+alt"

  public var modifierAliases: [String: String] { ["mod": mod] }

  public var mouseBindings: [String: String] {
    keys.filter { normalizedMouseAccelerator($0.key, aliases: modifierAliases) != nil }
  }

  /// The modifier held for scroll gestures.
  public var scrollGestureModifier: String { input.scrollGestureModifier ?? mod }

  public static var defaultURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appending(path: ".config/defi/config.toml")
  }

  public func validate() throws {
    guard normalizedAccelerator("mod-a", aliases: modifierAliases) != nil else {
      throw ConfigError.invalidValue("mod")
    }
    if let maximumScrollAmount = input.focusFollowsMouseMaxScrollAmount {
      guard maximumScrollAmount.isFinite,
        (0...1).contains(maximumScrollAmount)
      else {
        throw ConfigError.invalidValue(
          "input.focus_follows_mouse_max_scroll_amount"
        )
      }
    }
    guard (0...1_000).contains(input.focusFollowsMouseDelayMS) else {
      throw ConfigError.invalidValue("input.focus_follows_mouse_delay_ms")
    }
    guard (30...300).contains(menuBar.columnsWidth) else {
      throw ConfigError.invalidValue("menu_bar.columns_width")
    }
    guard (2...4).contains(input.scrollGestureFingers) else {
      throw ConfigError.invalidValue("input.scroll_gesture_fingers")
    }
    // Two fingers without a modifier would take every app's scrolling.
    guard scrollGestureModifier == "none"
      ? input.scrollGestureFingers >= 3
      : normalizedAccelerator("\(scrollGestureModifier)-a", aliases: modifierAliases) != nil
    else {
      throw ConfigError.invalidValue("input.scroll_gesture_modifier")
    }
    guard (3...4).contains(input.overviewGestureFingers) else {
      throw ConfigError.invalidValue("input.overview_gesture_fingers")
    }
    guard (0.25...4).contains(input.scrollGestureSpeed) else {
      throw ConfigError.invalidValue("input.scroll_gesture_speed")
    }
    guard (1...10).contains(input.scrollGestureWheelNotches) else {
      throw ConfigError.invalidValue("input.scroll_gesture_wheel_notches")
    }
    guard (0.25...4).contains(input.scrollGestureWheelSpeed) else {
      throw ConfigError.invalidValue("input.scroll_gesture_wheel_speed")
    }
    let columnWidths: [(String, Double?, [Double]?)] =
      [("layout", layout.defaultColumnWidth, layout.presetColumnWidths)]
      + layout.monitors.sorted { $0.key < $1.key }.map {
        ("layout.monitors.\($0.key)", $0.value.defaultColumnWidth, $0.value.presetColumnWidths)
      }
    for (table, defaultWidth, presets) in columnWidths {
      guard defaultWidth.map({ (0.05...1).contains($0) }) ?? true else {
        throw ConfigError.invalidValue("\(table).default_column_width")
      }
      guard presets.map({ !$0.isEmpty && $0.allSatisfy { (0.05...1).contains($0) } }) ?? true else {
        throw ConfigError.invalidValue("\(table).preset_column_widths")
      }
    }
    guard !layout.presetWindowHeights.isEmpty,
      layout.presetWindowHeights.allSatisfy({ (0.05...0.95).contains($0) })
    else {
      throw ConfigError.invalidValue("layout.preset_window_heights")
    }
    guard (0...256).contains(layout.gaps) else {
      throw ConfigError.invalidValue("layout.gaps")
    }
    let outerGaps: [(String, MonitorLayoutConfig?)] =
      [("layout", nil)]
      + layout.monitors.sorted { $0.key < $1.key }.map {
        ("layout.monitors.\($0.key)", $0.value)
      }
    for (table, monitor) in outerGaps {
      let values: [(String, Double?)] =
        monitor.map { [
          ("outer_top_gap", $0.outerTopGap),
          ("outer_right_gap", $0.outerRightGap),
          ("outer_bottom_gap", $0.outerBottomGap),
          ("outer_left_gap", $0.outerLeftGap),
        ] } ?? [
          ("outer_top_gap", layout.outerTopGap),
          ("outer_right_gap", layout.outerRightGap),
          ("outer_bottom_gap", layout.outerBottomGap),
          ("outer_left_gap", layout.outerLeftGap),
        ]
      for (key, value) in values {
        if let value, value.isFinite == false || (0...256).contains(value) == false {
          throw ConfigError.invalidValue("\(table).\(key)")
        }
      }
    }
    guard layout.reservedTop.isFinite, (0...512).contains(layout.reservedTop) else {
      throw ConfigError.invalidValue("layout.reserved_top")
    }
    guard layout.reservedBottom.isFinite, (0...512).contains(layout.reservedBottom) else {
      throw ConfigError.invalidValue("layout.reserved_bottom")
    }
    guard animation.stiffness.isFinite, (100...2_000).contains(animation.stiffness) else {
      throw ConfigError.invalidValue("animation.stiffness")
    }
    guard animation.dampingRatio.isFinite, (0.5...1).contains(animation.dampingRatio) else {
      throw ConfigError.invalidValue("animation.damping_ratio")
    }
    guard overview.zoom.isFinite, (0...0.75).contains(overview.zoom) else {
      throw ConfigError.invalidValue("overview.zoom")
    }
    guard overview.windowCornerRadius.isFinite,
      (0...64).contains(overview.windowCornerRadius)
    else {
      throw ConfigError.invalidValue("overview.window_corner_radius")
    }
    guard (0...64).contains(decorations.borders.width) else {
      throw ConfigError.invalidValue("decorations.borders.width")
    }
    guard parseBorderColor(decorations.borders.color) != nil else {
      throw ConfigError.invalidValue("decorations.borders.color")
    }
    if let floatingColor = decorations.borders.floatingColor,
      parseBorderColor(floatingColor) == nil
    {
      throw ConfigError.invalidValue("decorations.borders.floating_color")
    }
    guard parseBorderColor(decorations.borders.inactiveColor) != nil else {
      throw ConfigError.invalidValue("decorations.borders.inactive_color")
    }
    guard (0...0.9).contains(decorations.borders.inactiveDim) else {
      throw ConfigError.invalidValue("decorations.borders.inactive_dim")
    }
    guard ["inside", "outside"].contains(decorations.borders.placement) else {
      throw ConfigError.invalidValue("decorations.borders.placement")
    }
    guard Set(workspaces.names).count == workspaces.names.count,
      workspaces.names.allSatisfy({ name in
        !name.isEmpty
          && !name.hasPrefix(WorkspaceID.dynamicPrefix)
          && name.allSatisfy { !$0.isWhitespace }
      })
    else {
      throw ConfigError.invalidWorkspaces
    }
    if let defaultName = workspaces.defaultName,
      !workspaces.names.contains(defaultName)
    {
      throw ConfigError.unknownWorkspace(defaultName)
    }
    for (name, icon) in workspaces.icons {
      guard workspaces.names.contains(name) else { throw ConfigError.unknownWorkspace(name) }
      guard !icon.isEmpty else { throw ConfigError.invalidValue("workspaces.icons.\(name)") }
    }
    for (name, monitor) in workspaces.monitors {
      guard workspaces.names.contains(name) else {
        throw ConfigError.unknownWorkspace(name)
      }
      guard monitor > 0 else {
        throw ConfigError.invalidValue("workspaces.monitors.\(name)")
      }
    }
    for (name, monitorIDs) in workspaces.monitorIDs {
      guard workspaces.names.contains(name) else {
        throw ConfigError.unknownWorkspace(name)
      }
      guard !monitorIDs.isEmpty,
        monitorIDs.allSatisfy({ !$0.isEmpty }),
        Set(monitorIDs).count == monitorIDs.count
      else {
        throw ConfigError.invalidValue("workspaces.monitor_ids.\(name)")
      }
      guard workspaces.monitors[name] == nil else {
        throw ConfigError.invalidValue("workspaces.monitor_ids.\(name)")
      }
    }

    var overrideAccelerators: [String: String] = [:]
    for accelerator in keyOverrides.keys {
      let parts = accelerator.lowercased().split(separator: "-", omittingEmptySubsequences: false)
      if let key = parts.last,
        let name = ["mouse3": "mousemiddle", "mouse4": "mouseback", "mouse5": "mouseforward"][String(key)]
      {
        let suggestion = (parts.dropLast().map(String.init) + [name]).joined(separator: "-")
        throw ConfigError.invalidValue("keys.\(accelerator) (use \(suggestion) instead)")
      }
      guard let normalized = normalizedAccelerator(accelerator, aliases: modifierAliases) else {
        throw ConfigError.invalidValue("keys.\(accelerator)")
      }
      if let existing = overrideAccelerators[normalized] {
        throw ConfigError.conflictingAccelerators(existing, accelerator)
      }
      overrideAccelerators[normalized] = accelerator
    }
    var disabledAccelerators = Set<String>()
    for accelerator in disabledKeys {
      guard let normalized = normalizedAccelerator(accelerator, aliases: modifierAliases) else {
        throw ConfigError.invalidValue("disabled_keys.\(accelerator)")
      }
      guard disabledAccelerators.insert(normalized).inserted else {
        throw ConfigError.invalidValue("disabled_keys.\(accelerator)")
      }
    }
    for (accelerator, command) in keys {
      guard normalizedAccelerator(accelerator, aliases: modifierAliases) != nil else {
        throw ConfigError.invalidValue("keys.\(accelerator)")
      }
      if isClientVerb(command) { continue }
      do {
        _ = try parseCommand(command)
        try validateCommandWorkspace(command)
      } catch let error as ConfigError {
        throw error
      } catch {
        throw ConfigError.invalidCommand(command)
      }
    }
    for rule in rules {
      if let width = rule.initialColumnWidth, !(0.05...1).contains(width) {
        throw ConfigError.invalidValue("rules.initial_column_width")
      }
      if let workspace = rule.workspace, !workspaces.names.contains(workspace) {
        throw ConfigError.unknownWorkspace(workspace)
      }
      if let pattern = rule.titleRegex, Rule.titleExpression(pattern) == nil {
        throw ConfigError.invalidValue("rules.title_regex")
      }
      if rule.subrole != nil,
        rule.appID == nil, rule.title == nil, rule.titleRegex == nil, rule.role == nil
      {
        throw ConfigError.invalidValue("rules.subrole needs app_id, title, title_regex, or role")
      }
      if let monitor = rule.monitor {
        guard !monitor.isEmpty else { throw ConfigError.invalidValue("rules.monitor") }
      }
    }
  }

  public func decision(for window: Window, displays: [String] = []) -> RuleDecision {
    decision(
      appID: window.appID, title: window.title, role: window.role, subrole: window.subrole, displays: displays)
  }

  public func decision(
    appID: String,
    title: String,
    role: String?,
    subrole: String? = nil,
    displays: [String] = []
  ) -> RuleDecision {
    Self.decision(appID: appID, title: title, role: role, subrole: subrole, rules: rules, displays: displays)
  }

  /// Rules naming a display apply only while it is among the connected `displays`, after the
  /// others whatever their place in the list. The first one connected is the only one in effect.
  public static func decision(
    appID: String, title: String, role: String?, subrole: String? = nil, rules: [Rule], displays: [String] = []
  ) -> RuleDecision {
    let matching = rules.filter { $0.matches(appID: appID, title: title, role: role, subrole: subrole) }
    let display = matching.lazy.compactMap(\.monitor).first { name in
      displays.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
    var result = RuleDecision()
    for rule in matching where rule.monitor == nil { result.apply(rule) }
    if let display {
      result.workspace = nil
      result.monitor = display
      result.display = display
      for rule in matching where rule.monitor?.caseInsensitiveCompare(display) == .orderedSame { result.apply(rule) }
    }
    return result
  }
}

extension RuleDecision {
  fileprivate mutating func apply(_ rule: Rule) {
    if let workspace = rule.workspace {
      self.workspace = WorkspaceID(rawValue: workspace)
      monitor = nil
    }
    if let openFocused = rule.openFocused { self.openFocused = openFocused }
    if let width = rule.initialColumnWidth { initialColumnWidth = width }
    if let pin = rule.pin { self.pin = pin }
    followFocus = followFocus || rule.followFocus
    if let window = rule.window {
      floating = window == .forceFloating
      forceTiling = window == .forceTiled
    }
    intrinsicSize = intrinsicSize || rule.intrinsicSize
    includeInitialWidthInCycle = includeInitialWidthInCycle || rule.includeInitialWidthInCycle
  }
}

extension Config {
  private func validateCommandWorkspace(_ rawCommand: String) throws {
    let name = rawCommand.split(whereSeparator: \.isWhitespace).first
      .flatMap { commandSpec(named: String($0)) }?
      .argument.workspaceNameArgument(in: rawCommand)
    guard let name, !workspaces.names.contains(name) else { return }
    throw ConfigError.unknownWorkspace(name)
  }

  private static func defaultKeys(
    modifier: String,
    workspaceNames: [String],
    aliases: [String: String],
    mod: String
  ) -> [String: String] {
    // `mod` focuses, the first of Command and Shift that `mod` lacks moves, and the
    // other one reaches other monitors; a layer with no free modifier stays unbound.
    let used = Set((normalizedAccelerator("mod-a", aliases: ["mod": mod]) ?? "").split(separator: "-").dropLast()
      .compactMap { modifierParts(String($0))?.base })
    var free = ["cmd", "shift"].filter { !used.contains($0) }
    let move = free.isEmpty ? nil : free.removeFirst()
    let monitor = free.first
    // An unbound layer's prefix starts with "!" and is dropped below.
    let moveKey = move.map { "\(modifier)-\($0)" } ?? "!move"
    let monitorKey = monitor.map { "\(modifier)-\($0)" } ?? "!monitor"
    let moveMonitorKey = move.flatMap { m in monitor.map { "\(modifier)-\($0)-\(m)" } } ?? "!both"
    var result: [String: String] = [
      "\(modifier)-home": "focus-column first",
      "\(modifier)-end": "focus-column last",
      "\(moveKey)-home": "move-column first",
      "\(moveKey)-end": "move-column last",
      "\(modifier)-u": "focus-workspace down",
      "\(modifier)-i": "focus-workspace up",
      "\(modifier)-pagedown": "focus-workspace down",
      "\(modifier)-pageup": "focus-workspace up",
      "\(moveKey)-u": "move-column-to-workspace down",
      "\(moveKey)-i": "move-column-to-workspace up",
      "\(moveKey)-pagedown": "move-column-to-workspace down",
      "\(moveKey)-pageup": "move-column-to-workspace up",
      "\(monitorKey)-u": "reorder-workspace down",
      "\(monitorKey)-i": "reorder-workspace up",
      "\(monitorKey)-pagedown": "reorder-workspace down",
      "\(monitorKey)-pageup": "reorder-workspace up",
      "\(modifier)-leftbracket": "consume-or-expel-window left",
      "\(modifier)-rightbracket": "consume-or-expel-window right",
      "\(modifier)-period": "unjoin-windows",
      "\(modifier)-semicolon": "join-window left",
      "\(modifier)-quote": "join-window right",
      "\(modifier)-w": "toggle-column-tabbed-display",
      "\(modifier)-r": "cycle-width next",
      "\(modifier)-minus": "cycle-width previous",
      "\(modifier)-equal": "cycle-width next",
      "\(modifier)-f": "maximize-column",
      "\(modifier)-c": "center-column",
      "\(modifier)-p": "pin-column left",
      "\(modifier)-shift-p": "pin-column right",
      "\(modifier)-v": "toggle-floating",
      "\(modifier)-shift-v": "activate-floating",
      "\(modifier)-s": "toggle-scratchpad",
      "\(modifier)-shift-s": "toggle-scratchpad-window",
      "\(modifier)-return": "activate-window",
      "\(modifier)-shift-comma": "focus-floating previous",
      "\(modifier)-shift-period": "focus-floating next",
      "\(modifier)-o": "toggle-overview",
      "\(modifier)-tab": "recent-windows next",
      "\(modifier)-shift-tab": "recent-windows previous",
      "\(modifier)-shift-slash": "toggle-cheatsheet",
    ]
    let directions = [
      ("left", "h", "left"), ("right", "l", "right"), ("up", "k", "up"), ("down", "j", "down"),
    ]
    for (arrow, letter, direction) in directions {
      let horizontal = direction == "left" || direction == "right"
      for key in [arrow, letter] {
        result["\(modifier)-\(key)"] =
          horizontal ? "focus-column \(direction)" : "focus-window \(direction)"
        result["\(moveKey)-\(key)"] =
          horizontal ? "move-column \(direction)" : "move-window \(direction)"
        result["\(monitorKey)-\(key)"] = "focus-monitor \(direction)"
        result["\(moveMonitorKey)-\(key)"] = "move-column-to-monitor \(direction)"
      }
    }
    for number in 1...9 {
      if workspaceNames.indices.contains(number - 1) {
        let workspace = workspaceNames[number - 1]
        result["\(modifier)-\(number)"] = "workspace \(workspace)"
        result["\(moveKey)-\(number)"] =
          "move-column-to-workspace-name \(workspace)"
      } else {
        result["\(modifier)-\(number)"] = "focus-workspace-position \(number)"
        result["\(moveKey)-\(number)"] =
          "move-column-to-workspace-position \(number)"
      }
    }
    // When `mod` already includes Shift or Command, the binding with fewer added
    // modifiers wins the chord they share.
    func addedModifiers(_ accelerator: String) -> Int {
      ["-shift-", "-cmd-"].filter(accelerator.contains).count
    }
    result = result.filter { !$0.key.hasPrefix("!") }
    // On Command alone, these are macOS's own shortcuts for an app's next and previous window.
    if !used.isDisjoint(with: ["ctrl", "alt"]) {
      result["\(modifier)-grave"] = "recent-windows next app"
      result["\(modifier)-shift-grave"] = "recent-windows previous app"
    }
    return [2, 1, 0].reduce(into: [String: String]()) { merged, count in
      merged = mergingKeyBindings(
        merged, overrides: result.filter { addedModifiers($0.key) == count }, aliases: aliases)
    }
  }
}

public enum ConfigError: Error, Equatable, CustomStringConvertible, Sendable {
  case invalidValue(String)
  case invalidWorkspaces
  case unknownWorkspace(String)
  case invalidCommand(String)
  case conflictingAccelerators(String, String)
  case removedKey(String, replacement: String)

  public var description: String {
    switch self {
    case .invalidValue(let key): "invalid value: \(key)"
    case .invalidWorkspaces:
      "workspace names must be unique, contain no whitespace, and not use Defi's reserved prefix"
    case .unknownWorkspace(let name): "unknown workspace: \(name)"
    case .invalidCommand(let command): "invalid command: \(command)"
    case .conflictingAccelerators(let first, let second):
      "conflicting key bindings: \(first) and \(second)"
    case .removedKey(let key, let replacement):
      "\(key) was removed: \(replacement)"
    }
  }
}

struct RawConfig: Decodable {
  var input: InputConfig?
  var layout: LayoutConfig?
  var animation: AnimationConfig?
  var overview: OverviewConfig?
  var decorations: DecorationsConfig?
  var menuBar: MenuBarConfig?
  var workspaces: WorkspacesConfig?
  var mod: String?
  var showCheatsheetOnModifierHold: Bool?
  var disabledKeys: [String]?
  var keys: [String: String]?
  var rules: [Rule]?

  enum CodingKeys: String, CodingKey, CaseIterable {
    case input
    case layout
    case animation
    case overview
    case decorations
    case menuBar = "menu_bar"
    case workspaces
    case mod
    case showCheatsheetOnModifierHold = "show_cheatsheet_on_modifier_hold"
    case disabledKeys = "disabled_keys"
    case keys
    case rules
  }
}
