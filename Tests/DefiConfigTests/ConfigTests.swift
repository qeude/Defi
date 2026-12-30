@testable import DefiConfig
import DefiModel
import Foundation
import Testing

struct ConfigTests {
  @Test(arguments: ["code", "up", "down"])
  func workspaceEditsPreserveMouseBindingReferences(name: String) throws {
    let source = """
      [workspaces]
      names = ["dev", "web"]
      [keys]
      mod-x = "workspace dev"
      mousemiddle = "focus-column left"
      mouseback = "focus-workspace-name dev"
      mouseforward = "move-column-to-workspace dev"
      mouse6 = "focus-workspace up"
      mouse7 = "focus-workspace-name web"
      """
    var document = LosslessTOMLDocument(source)
    try document.renameWorkspace("dev", to: name, in: Config.decode(Data(source.utf8)))
    #expect(!document.render().contains("default ="), "an implicit default stays implicit")
    let renamed = try Config.decode(Data(document.render().utf8))
    #expect(renamed.keyOverrides["mod-x"] == "workspace \(name)")
    #expect(renamed.mouseBindings["mouseback"] == "focus-workspace-name \(name)")
    let move = ["up", "down"].contains(name) ? "move-column-to-workspace-name" : "move-column-to-workspace"
    #expect(renamed.mouseBindings["mouseforward"] == "\(move) \(name)")
    #expect(renamed.mouseBindings["mousemiddle"] == "focus-column left")
    #expect(renamed.mouseBindings["mouse6"] == "focus-workspace up")
    #expect(renamed.mouseBindings["mouse7"] == "focus-workspace-name web")
    let references = ["mod-x", "mouseback", "mouseforward"]
    #expect(renamed.shortcutsReferencingWorkspace(name) == references)
    let beforeRemoval = document.render()
    #expect(throws: WorkspaceEditError.referencedByShortcuts(references)) {
      try document.removeWorkspace(name, in: renamed, clearingRules: true)
    }
    #expect(document.render() == beforeRemoval)
  }

  @Test
  func removingAWorkspaceWithoutAnExplicitDefaultLeavesItImplicit() throws {
    let source = "[workspaces]\nnames = [\"dev\", \"web\"]\n"
    var document = LosslessTOMLDocument(source)
    try document.removeWorkspace("web", in: Config.decode(Data(source.utf8)), clearingRules: true)
    #expect(document.render() == "[workspaces]\nnames = [\"dev\"]\n")

    var explicit = LosslessTOMLDocument("[workspaces]\nnames = [\"dev\", \"web\"]\ndefault = \"web\"\n")
    try explicit.removeWorkspace("web", in: Config.decode(Data(explicit.render().utf8)), clearingRules: true)
    #expect(try Config.decode(Data(explicit.render().utf8)).workspaces.defaultName == "dev")
  }

  @Test
  func mouseBindingsDecodeWithoutAddingDefaultsOrChangingKeyboardBindings() throws {
    #expect(Config().mouseBindings.isEmpty)
    let config = try Config.decode(Data("""
      [keys]
      mouseback = "focus-column left"
      mouseforward = "focus-column right"
      mod-mousemiddle = "toggle-overview"
      """.utf8))
    #expect(config.mouseBindings == ["mouseback": "focus-column left", "mouseforward": "focus-column right",
      "mod-mousemiddle": "toggle-overview"])
    #expect(config.keyOverrides == config.mouseBindings)
    #expect(config.keys.filter { config.mouseBindings[$0.key] == nil } == Config().keys)
    #expect(normalizedMouseAccelerator("mod-shift-mousemiddle", aliases: config.modifierAliases) == "alt-ctrl-shift-mousemiddle")
    #expect(normalizedMouseAccelerator("option-control-mouseback", aliases: [:]) == "alt-ctrl-mouseback")
    try Config(keys: ["mouse32": "diagnostic-mark"]).validate()
  }

  @Test(arguments: ["mouse1", "mouse2", "mouse33", "mouse0", "mouse06", "mouse-6", "mouse", "alt--mouseback", "fn-mouseback", "button4", "space", "return"])
  func invalidMouseBindingsAreRejected(accelerator: String) {
    #expect(throws: ConfigError.invalidValue("keys.\(accelerator)")) {
      try Config(keys: [accelerator: "focus-column left"]).validate()
    }
  }

  @Test
  func mouseBindingsRejectAliasCollisionsInvalidCommandsAndUnknownWorkspaces() {
    #expect(throws: (any Error).self) {
      try Config(keys: ["mod-mouseback": "focus-column left", "ctrl-alt-mouseback": "focus-column right"]).validate()
    }
    #expect(throws: ConfigError.invalidCommand("not-a-command")) {
      try Config(keys: ["mouseback": "not-a-command"]).validate()
    }
    #expect(throws: ConfigError.unknownWorkspace("missing")) {
      try Config(keys: ["mouseback": "workspace missing"]).validate()
    }
  }

  @Test(arguments: [("mouse3", "mousemiddle"), ("mouse4", "mouseback"), ("mouse5", "mouseforward")])
  func numberedMouseNamesSuggestTheirCanonicalNames(name: String, suggestion: String) {
    for prefix in ["", "mod-"] {
      #expect(throws: ConfigError.invalidValue("keys.\(prefix)\(name) (use \(prefix)\(suggestion) instead)")) {
        try Config(keys: [prefix + name: "toggle-overview"]).validate()
      }
    }
  }

  @Test(arguments: Array(6...32).map { "mouse\($0)" } + ["mousemiddle", "mouseback", "mouseforward"])
  func mouseBindingsAllowUnmodifiedButtonsButNotUnmodifiedKeyboardKeys(name: String) throws {
    try Config(keys: [name: "toggle-overview", "mod-space": "toggle-overview"]).validate()
    #expect(normalizedAccelerator(name, aliases: [:]) == name)
    #expect(normalizedMouseAccelerator("mod-space", aliases: Config().modifierAliases) == nil)
  }

  @Test(arguments: ["a", "alt-fn", "typo-left", "-left", "alt--left", "alt-left-", ""])
  func malformedAcceleratorsAreRejectedWithoutReplacingDefaults(accelerator: String) throws {
    let config = Config(keys: [accelerator: "diagnostic-mark"])
    #expect(config.keys["mod-left"] == "focus-column left")
    #expect(throws: ConfigError.invalidValue("keys.\(accelerator)")) {
      try config.validate()
    }
  }

  @Test
  func singleCharacterKeyNamesNormalizeAndSymbolsCollideWithTheirNames() {
    #expect(normalizedAccelerator("ctrl-alt-[", aliases: [:]) == "alt-ctrl-leftbracket")
    #expect(normalizedAccelerator("ctrl-alt-leftbracket", aliases: [:]) == "alt-ctrl-leftbracket")
    #expect(normalizedAccelerator("ctrl-alt-\\", aliases: [:]) == "alt-ctrl-backslash")
    #expect(normalizedAccelerator("ctrl-alt-É", aliases: [:]) == "alt-ctrl-é")
    #expect(normalizedAccelerator("ctrl-alt-e\u{301}", aliases: [:]) == normalizedAccelerator("ctrl-alt-\u{e9}", aliases: [:]))
    #expect(normalizedAccelerator("ctrl-alt-¥", aliases: [:]) == "alt-ctrl-¥")
    #expect(normalizedAccelerator("ctrl-alt-unknown", aliases: [:]) == nil)
    #expect(normalizedAccelerator("ctrl-alt-fn", aliases: [:]) == nil)
    #expect(normalizedAccelerator("ctrl-alt- ", aliases: [:]) == nil)
    #expect(normalizedAccelerator("Loption-RCommand-l", aliases: [:]) == "lalt-rcmd-l")
    #expect(normalizedAccelerator("mod-alt-l", aliases: ["mod": "lalt"]) == "lalt-l")
  }

  @Test
  func literalAndSpaceKeyNamesAreValidConfiguration() throws {
    let config = Config(keys: [
      "ctrl-alt-¥": "toggle-floating", "ctrl-alt-é": "maximize-column", "mod-space": "spawn-sh open -a Raycast",
    ])
    try config.validate()
    #expect(config.keys["mod-space"] == "spawn-sh open -a Raycast")
    #expect(config.keys["ctrl-alt-¥"] == "toggle-floating")
  }

  /// Each layer takes a modifier `mod` lacks: Command moves first, Shift then reaches other monitors.
  @Test(arguments: [
    ("ctrl+alt", "cmd", "shift"),
    ("ctrl+alt+cmd", "shift", nil),
    ("lalt", "cmd", "shift"),
    ("rcmd", "shift", nil),
    ("ctrl+alt+shift", "cmd", nil),
    ("ctrl+alt+cmd+shift", nil, nil),
  ] as [(String, String?, String?)])
  func layersTakeModifiersThatModLacks(modifier: String, move: String?, monitor: String?) throws {
    let config = try Config.decode(Data("mod = \"\(modifier)\"".utf8))
    #expect(config.keys["mod-left"] == "focus-column left")
    let moved = move.flatMap { config.keys["mod-\($0)-left"] }
    #expect(moved == (move == nil ? nil : "move-column left"))
    let monitored = monitor.flatMap { config.keys["mod-\($0)-left"] }
    #expect(monitored == (monitor == nil ? nil : "focus-monitor left"))
    let monitorMove = config.keys["mod-shift-cmd-left"]
    #expect(monitorMove == (move != nil && monitor != nil ? "move-column-to-monitor left" : nil))
    let overridden = Config(mod: modifier, keys: ["mod-left": "focus-monitor left"])
    #expect(overridden.keys["mod-left"] == "focus-monitor left")
  }

  @Test(arguments: ["", "ctrl+fn", "hyper", "xalt", "l"])
  func invalidModIsRejected(mod: String) {
    #expect(throws: ConfigError.invalidValue("mod")) { try Config.decode(Data("mod = \"\(mod)\"".utf8)) }
  }

  @Test
  func defaultBindingsFocusMoveAndReachMonitorsInLayers() {
    let keys = Config().keys
    #expect(keys["mod-h"] == "focus-column left")
    #expect(keys["mod-down"] == "focus-window down")
    #expect(keys["mod-home"] == "focus-column first")
    #expect(keys["mod-u"] == "focus-workspace down")
    #expect(keys["mod-pageup"] == "focus-workspace up")
    #expect(keys["mod-cmd-l"] == "move-column right")
    #expect(keys["mod-cmd-k"] == "move-window up")
    #expect(keys["mod-cmd-end"] == "move-column last")
    #expect(keys["mod-cmd-i"] == "move-column-to-workspace up")
    #expect(keys["mod-cmd-2"] == "move-column-to-workspace-position 2")
    #expect(keys["mod-shift-j"] == "focus-monitor down")
    #expect(keys["mod-shift-cmd-right"] == "move-column-to-monitor right")
    #expect(keys["mod-shift-u"] == "reorder-workspace down")
    #expect(keys["mod-leftbracket"] == "consume-or-expel-window left")
    #expect(keys["mod-period"] == "unjoin-windows")
    #expect(keys["mod-r"] == "cycle-width next")
    #expect(keys["mod-shift-slash"] == "toggle-cheatsheet")
    #expect(!keys.values.contains { $0.hasPrefix("move-workspace-to-monitor") })
  }

  // Command-` and Command-Shift-` switch between an app's windows in macOS.
  @Test(arguments: [("ctrl+alt", true), ("alt", true), ("ctrl+alt+cmd", true), ("lalt", true), ("cmd", false), ("lcmd", false), ("shift+cmd", false)])
  func appSwitcherDefaultLeavesTheMacOSShortcutAlone(mod: String, bound: Bool) {
    let keys = Config(mod: mod).keys
    #expect(keys["mod-grave"] == (bound ? "recent-windows next app" : nil))
    #expect(keys["mod-shift-grave"] == (bound ? "recent-windows previous app" : nil))
  }

  @Test
  func disabledBuiltInShortcutLeavesOtherDefaults() throws {
    let config = try Config.decode(Data(#"disabled_keys = ["ctrl-alt-left"]"#.utf8))
    #expect(config.keys["mod-left"] == nil)
    #expect(config.keys["mod-right"] == "focus-column right")
  }

  @Test
  func namedWorkspaceDisplayPriorityListsDecodeNextToSingleIDs() throws {
    let config = try Config.decode(Data("""
      [workspaces]
      names = ["dev", "chat", "home"]
      monitor_ids = { dev = "display-uuid", chat = ["desk-a-small", "desk-b-small", "built-in"], home = ["only"] }
      """.utf8))
    #expect(config.workspaces.monitorIDs == [
      "dev": ["display-uuid"],
      "chat": ["desk-a-small", "desk-b-small", "built-in"],
      "home": ["only"],
    ])
  }

  @Test
  func aliasedOverrideAcceleratorCollisionsAreRejected() throws {
    let data = Data("""
      mod = "alt"

      [keys]
      "alt-left" = "focus-column left"
      "mod-left" = "focus-monitor left"
      """.utf8)
    #expect {
      try Config.decode(data)
    } throws: { error in
      guard case ConfigError.conflictingAccelerators(let first, let second) = error else { return false }
      return Set([first, second]) == Set(["alt-left", "mod-left"])
    }
  }

  @Test
  func initialColumnWidthRulesCombineMatches() throws {
    let config = try Config.decode(Data("""
      [[rules]]
      app_id = "device"
      initial_column_width = 0.5
      include_initial_width_in_cycle = true
      [[rules]]
      title = "Phone"
      initial_column_width = 0.44
      [[rules]]
      app_id = "device"
      follow_focus = true
      """.utf8))
    #expect(config.decision(appID: "device", title: "Phone", role: nil).initialColumnWidth == 0.44)
    #expect(config.decision(appID: "device", title: "Other", role: nil).initialColumnWidth == 0.5)
    #expect(config.decision(appID: "other", title: "Other", role: nil).initialColumnWidth == nil)
    #expect(config.decision(appID: "device", title: "Phone", role: nil).includeInitialWidthInCycle)
    #expect(!config.decision(appID: "other", title: "Phone", role: nil).includeInitialWidthInCycle)
    for width in [0.05, 1.0] {
      try Config(rules: [Rule(appID: "device", initialColumnWidth: width)]).validate()
    }
  }

  static let rule = "[[rules]]\napp_id = \"device\"\ninitial_column_width"
  @Test(arguments: [
    ("[overview]\nzoom = 0.76", ConfigError.invalidValue("overview.zoom")),
    ("[menu_bar]\ncolumns_width = 10", .invalidValue("menu_bar.columns_width")),
    ("[animation]\nstiffness = 99", .invalidValue("animation.stiffness")),
    ("[animation]\ndamping_ratio = 1.1", .invalidValue("animation.damping_ratio")),
    ("[animation]\ndamping_ratio = 0.4", .invalidValue("animation.damping_ratio")),
    ("[overview]\nwindow_corner_radius = -1", .invalidValue("overview.window_corner_radius")),
    ("[overview]\nwindow_corner_radius = 65", .invalidValue("overview.window_corner_radius")),
    ("[decorations.borders]\nwidth = 65", .invalidValue("decorations.borders.width")),
    ("[decorations.borders]\ncolor = \"ffffff\"", .invalidValue("decorations.borders.color")),
    ("[decorations.borders]\nfloating_color = \"ff0000\"", .invalidValue("decorations.borders.floating_color")),
    ("[decorations.borders]\ninactive_dim = 0.95", .invalidValue("decorations.borders.inactive_dim")),
    ("[input]\nfocus_follows_mouse_delay_ms = -1", .invalidValue("input.focus_follows_mouse_delay_ms")),
    ("[input]\nfocus_follows_mouse_max_scroll_amount = -0.1",
      .invalidValue("input.focus_follows_mouse_max_scroll_amount")),
    ("[input]\nfocus_follows_mouse_max_scroll_amount = 1.1",
      .invalidValue("input.focus_follows_mouse_max_scroll_amount")),
    ("[input]\nscroll_gesture_modifier = \"tab\"", .invalidValue("input.scroll_gesture_modifier")),
    ("[input]\nscroll_gesture_modifier = \"\"", .invalidValue("input.scroll_gesture_modifier")),
    ("[input]\nscroll_gesture_speed = 0", .invalidValue("input.scroll_gesture_speed")),
    ("[input]\nscroll_gesture_wheel_notches = 0", .invalidValue("input.scroll_gesture_wheel_notches")),
    ("[input]\nscroll_gesture_wheel_notches = 11", .invalidValue("input.scroll_gesture_wheel_notches")),
    ("[input]\nscroll_gesture_wheel_speed = 0.0", .invalidValue("input.scroll_gesture_wheel_speed")),
    ("[input]\nscroll_gesture_wheel_speed = 5.0", .invalidValue("input.scroll_gesture_wheel_speed")),
    ("[input]\nscroll_gesture_fingers = 5", .invalidValue("input.scroll_gesture_fingers")),
    ("[input]\noverview_gesture_fingers = 2", .invalidValue("input.overview_gesture_fingers")),
    ("[input]\nscroll_gesture_modifier = \"none\"", .invalidValue("input.scroll_gesture_modifier")),
    ("[input]\nscroll_gesture_speed = 5.0", .invalidValue("input.scroll_gesture_speed")),
    ("[layout]\nouter_top_gap = 257", .invalidValue("layout.outer_top_gap")),
    ("[layout]\nouter_right_gap = 257", .invalidValue("layout.outer_right_gap")),
    ("[layout]\nouter_bottom_gap = 257", .invalidValue("layout.outer_bottom_gap")),
    ("[layout]\nouter_left_gap = 257", .invalidValue("layout.outer_left_gap")),
    ("[layout]\npreset_window_heights = []", .invalidValue("layout.preset_window_heights")),
    ("[layout]\npreset_window_heights = [1.0]", .invalidValue("layout.preset_window_heights")),
    ("[layout.monitors.\"DELL U3818DW\"]\ndefault_column_width = 0", .invalidValue("layout.monitors.DELL U3818DW.default_column_width")),
    ("[layout.monitors.LG]\npreset_column_widths = []", .invalidValue("layout.monitors.LG.preset_column_widths")),
    ("[layout.monitors.LG]\npreset_column_widths = [1.5]", .invalidValue("layout.monitors.LG.preset_column_widths")),
    ("[layout.monitors.LG]\nouter_left_gap = -1", .invalidValue("layout.monitors.LG.outer_left_gap")),
    ("[layout.monitors.LG]\nouter_right_gap = 257", .invalidValue("layout.monitors.LG.outer_right_gap")),
    ("[layout.monitors.\"DELL U3818DW\"]\nouter_top_gap = 257", .invalidValue("layout.monitors.DELL U3818DW.outer_top_gap")),
    ("[layout.monitors.LG]\nouter_bottom_gap = nan", .invalidValue("layout.monitors.LG.outer_bottom_gap")),
    ("[layout]\ndefault_column_display = \"tabs\"", .invalidValue("layout.default_column_display")),
    ("[layout]\nreserved_top = -1", .invalidValue("layout.reserved_top")),
    ("[layout]\nreserved_top = 513", .invalidValue("layout.reserved_top")),
    ("\(rule) = 0", .invalidValue("rules.initial_column_width")),
    ("\(rule) = 0.049", .invalidValue("rules.initial_column_width")),
    ("\(rule) = 1.01", .invalidValue("rules.initial_column_width")),
    ("\(rule) = nan", .invalidValue("rules.initial_column_width")),
    ("\(rule) = inf", .invalidValue("rules.initial_column_width")),
    ("\(rule) = -inf", .invalidValue("rules.initial_column_width")),
    ("[workspaces]\nnames = [\"__defi_dynamic_1\"]", .invalidWorkspaces),
    ("[workspaces]\nnames = [\"dev\"]\nmonitor_ids = { dev = [] }", .invalidValue("workspaces.monitor_ids.dev")),
    ("[workspaces]\nnames = [\"dev\"]\nmonitor_ids = { dev = [\"\"] }", .invalidValue("workspaces.monitor_ids.dev")),
    ("[workspaces]\nnames = [\"dev\"]\nmonitor_ids = { dev = [\"a\", \"a\"] }", .invalidValue("workspaces.monitor_ids.dev")),
    ("[workspaces]\nnames = [\"dev\"]\nmonitor_ids = { missing = [\"a\"] }", .unknownWorkspace("missing")),
    ("[workspaces]\nnames = [\"dev\"]\nmonitors = { dev = 1 }\nmonitor_ids = { dev = [\"a\"] }", .invalidValue("workspaces.monitor_ids.dev")),
    ("[workspaces]\nnames = [\"dev\"]\n[[rules]]\napp_id = \"app\"\nworkspace = \"missing\"", .unknownWorkspace("missing")),
    ("[[rules]]\napp_id = \"a\"\ntitle_regex = \"(unclosed\"", .invalidValue("rules.title_regex")),
    ("[[rules]]\napp_id = \"a\"\nmonitor = 2", .invalidValue("rules.monitor takes a display name")),
    ("[[rules]]\napp_id = \"a\"\nmonitor = \"\"", .invalidValue("rules.monitor")),
    ("[[rules]]\napp_id = \"a\"\npin = \"up\"", .invalidValue("rules.pin takes \"left\" or \"right\"")),
  ] as [(String, ConfigError)])
  func invalidValuesAreRejectedWithTheirKey(toml: String, error: ConfigError) {
    #expect(throws: error) { try Config.decode(Data(toml.utf8)) }
  }

  @Test
  func `Missing config uses defaults without creating files`() throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "defi-missing-config-\(UUID().uuidString)")
    let config = try Config.load(from: directory.appending(path: "config.toml"))

    #expect(config == Config())
    #expect(FileManager.default.fileExists(atPath: directory.path) == false)
  }

  @Test
  func everySectionDecodesItsOverrides() throws {
    let config = try Config.decode(Data("""
      [overview]
      zoom = 0.25
      window_previews = false
      window_corner_radius = 18
      search_bar = false
      free_scroll = true
      pinch_zoom = true

      [decorations.borders]
      enabled = true
      width = 3.5
      color = "#ff33aaff"
      floating_color = "0x11ff0000"
      inactive_enabled = true
      inactive_color = "0x4433aaff"
      inactive_dim = 0.25
      capture_enabled = true

      [input]
      focus_follows_mouse = true
      focus_follows_mouse_max_scroll_amount = 0.1
      focus_follows_mouse_delay_ms = 50
      mouse_follows_focus = true
      scroll_gestures = true
      scroll_gesture_modifier = "cmd+shift"

      [layout]
      gaps = 8
      outer_top_gap = 1
      outer_right_gap = 2
      outer_bottom_gap = 0
      outer_left_gap = 3
      reserved_top = 11
      reserved_bottom = 4

      [layout.monitors."DELL U3818DW"]
      default_column_width = 0.5
      preset_column_widths = [0.25, 0.5]
      outer_top_gap = 12
      outer_right_gap = 24
      outer_bottom_gap = 0
      outer_left_gap = 64

      [layout.monitors.LG]
      default_column_width = 0.6

      [workspaces]
      show_name_on_switch = true

      [menu_bar]
      enabled = false
      indicator = "pill"
      inactive_style = "outlined"
      equal_width = false
      show = "all"
      columns = true
      columns_style = "icons"
      columns_app_colors = true
      columns_width = 90

      [keys]
      "mod-d" = "diagnostic-mark"
      """.utf8))
    #expect(config.overview.zoom == 0.25)
    #expect(config.input.scrollGestures)
    #expect(config.scrollGestureModifier == "cmd+shift")
    #expect(Config().scrollGestureModifier == Config().mod)
    let swipe = try Config.decode(Data("[input]\nscroll_gesture_fingers = 3\nscroll_gesture_modifier = \"none\"".utf8))
    #expect(swipe.input.scrollGestureFingers == 3)
    #expect(Config().input.scrollGestureFingers == 2)
    #expect(Config().input.scrollGestureWheelNotches == 1)
    #expect(!Config().input.scrollGestureWheelSmooth && Config().input.scrollGestureWheelSpeed == 1)
    let smooth = try Config.decode(
      Data("[input]\nscroll_gesture_wheel_smooth = true\nscroll_gesture_wheel_speed = 0.5".utf8)).input
    #expect(smooth.scrollGestureWheelSmooth && smooth.scrollGestureWheelSpeed == 0.5)
    #expect(try Config.decode(Data("[input]\nscroll_gesture_wheel_notches = 3".utf8)).input.scrollGestureWheelNotches == 3)
    #expect(Config().input.scrollGestureSnap)
    #expect(try !Config.decode(Data("[input]\nscroll_gesture_snap = false".utf8)).input.scrollGestureSnap)
    #expect(Config().input.modDragMovesWindows)
    #expect(try !Config.decode(Data("[input]\nmod_drag_moves_windows = false".utf8)).input.modDragMovesWindows)
    #expect(Config().input.haptics)
    #expect(try !Config.decode(Data("[input]\nhaptics = false".utf8)).input.haptics)
    #expect(!Config().input.overviewGesture)
    #expect(Config().input.overviewGestureFingers == 4)
    #expect(!Config().input.overviewGestureFocusesHovered)
    #expect(try Config.decode(Data("[input]\noverview_gesture_focuses_hovered = true".utf8))
      .input.overviewGestureFocusesHovered)
    let overview = try Config.decode(Data("[input]\noverview_gesture = true\noverview_gesture_fingers = 3".utf8))
    #expect(overview.input.overviewGesture && overview.input.overviewGestureFingers == 3)
    #expect(!config.overview.windowPreviews)
    #expect(config.workspaces.showNameOnSwitch && !Config().workspaces.showNameOnSwitch)
    #expect(config.overview.windowCornerRadius == 18)
    #expect(!config.overview.searchBar)
    #expect(config.overview.freeScroll && !Config().overview.freeScroll)
    #expect(config.overview.pinchZoom && !Config().overview.pinchZoom)
    #expect(config.decorations.borders.width == 3.5)
    #expect(config.decorations.borders.inactiveEnabled)
    #expect(config.decorations.borders.inactiveDim == 0.25)
    #expect(Config().decorations.borders.inactiveDim == 0)
    #expect(config.decorations.borders.captureEnabled)
    #expect(parseBorderColor(config.decorations.borders.color) == 0xff33_aaff)
    #expect(config.decorations.borders.floatingColor.flatMap(parseBorderColor) == 0x11ff_0000)
    #expect(parseBorderColor(config.decorations.borders.inactiveColor) == 0x4433_aaff)
    #expect(Config().decorations.borders.color == "#FF7FC8FF")
    #expect(Config().decorations.borders.floatingColor == nil)
    #expect(Config().decorations.borders.inactiveColor == "#667FC8FF")
    #expect(parseBorderColor("#fff") == nil)
    #expect(parseBorderColor("8033aaff") == nil)
    #expect(config.input.focusFollowsMouse)
    #expect(config.input.focusFollowsMouseMaxScrollAmount == 0.1)
    #expect(config.input.focusFollowsMouseDelayMS == 50)
    #expect(config.input.mouseFollowsFocus)
    #expect(config.layout.gaps == 8)
    #expect([config.layout.outerTopGap, config.layout.outerRightGap, config.layout.outerBottomGap,
      config.layout.outerLeftGap] == [1, 2, 0, 3])
    #expect(config.layout.reservedTop == 11)
    #expect(config.layout.reservedBottom == 4)
    #expect(config.layout.monitors == [
      "DELL U3818DW": MonitorLayoutConfig(
        defaultColumnWidth: 0.5, presetColumnWidths: [0.25, 0.5],
        outerTopGap: 12, outerRightGap: 24, outerBottomGap: 0, outerLeftGap: 64),
      "LG": MonitorLayoutConfig(defaultColumnWidth: 0.6),
    ])
    #expect(!config.menuBar.enabled)
    #expect(config.menuBar.indicator == .pill && config.menuBar.show == .all)
    #expect(config.menuBar.inactiveStyle == .outlined && !config.menuBar.equalWidth && Config().menuBar.equalWidth)
    #expect(Config().menuBar.indicator == .dot && Config().menuBar.show == .current)
    #expect(config.menuBar.columns && !Config().menuBar.columns)
    #expect(config.menuBar.columnsStyle == .icons && Config().menuBar.columnsStyle == .bars)
    #expect(config.menuBar.columnsAppColors && !Config().menuBar.columnsAppColors)
    #expect(try Config.decode(Data("[menu_bar]\ncolumns_style = \"icons\"".utf8)).menuBar.columnsWidth == 80)
    #expect(config.menuBar.columnsWidth == 90 && Config().menuBar.columnsWidth == 60)
    #expect(config.keys["mod-d"] == "diagnostic-mark")
  }

  @Test(arguments: [
    ("never", CenterFocusedColumn.never), ("always", .always), ("on-overflow", .onOverflow),
  ])
  func decodesCenterFocusedColumn(value: String, expected: CenterFocusedColumn) throws {
    #expect(try Config.decode(Data("[layout]\ncenter_focused_column = \"\(value)\"".utf8)).layout
      .centerFocusedColumn == expected)
  }

  @Test(arguments: ColumnDisplay.allCases)
  func decodesDefaultColumnDisplay(display: ColumnDisplay) throws {
    #expect(try Config.decode(Data("[layout]\ndefault_column_display = \"\(display.rawValue)\"".utf8)).layout
      .defaultColumnDisplay == display)
  }

  @Test(arguments: [("true", true), ("false", false)])
  func decodesAlwaysCenterSingleColumn(value: String, expected: Bool) throws {
    #expect(try Config.decode(Data("[layout]\nalways_center_single_column = \(value)".utf8)).layout
      .alwaysCenterSingleColumn == expected)
  }

  @Test
  func `Decodes example shape and generates named workspace keys`() throws {
    let data = Data(
      """
      mod = "ctrl+alt+cmd"

      [layout]
      gaps = 4

      [animation]
      enabled = false
      stiffness = 1000

      [workspaces]
      names = ["dev", "web"]

      [[rules]]
      app_id = "com.apple.dt.Xcode"
      workspace = "dev"
      follow_focus = true
      """.utf8
    )

    let config = try Config.decode(data)

    #expect(config.layout.gaps == 4)
    #expect(!config.animation.enabled)
    #expect(config.animation.stiffness == 1000 && config.animation.dampingRatio == 0.9)
    #expect(config.workspaces.defaultName == "dev")
    #expect(config.keys["mod-1"] == "workspace dev")
    // A Hyper mod already holds Command, so moving takes mod-shift and mod-cmd-1 stays unbound.
    #expect(config.keys["mod-cmd-1"] == nil)
    #expect(config.keys["mod-3"] == "focus-workspace-position 3")
    #expect(config.keys["mod-minus"] == "cycle-width previous")
    #expect(config.keys["mod-equal"] == "cycle-width next")
    #expect(config.keys["mod-w"] == "toggle-column-tabbed-display")
    #expect(config.keys["mod-f"] == "maximize-column")
    #expect(config.keys["mod-c"] == "center-column")
    #expect(config.keys["mod-p"] == "pin-column left")
    #expect(config.keys["mod-shift-p"] == "pin-column right")
    #expect(config.keys["mod-v"] == "toggle-floating")
    #expect(config.keys["mod-s"] == "toggle-scratchpad")
    #expect(config.keys["mod-shift-s"] == "toggle-scratchpad-window")
    #expect(config.keys["mod-shift-v"] == "activate-floating")
    #expect(config.keys["mod-return"] == "activate-window")
    #expect(config.keys["mod-shift-comma"] == "focus-floating previous")
    #expect(config.keys["mod-shift-period"] == "focus-floating next")
    #expect(config.mod == "ctrl+alt+cmd")
  }

  @Test
  func `Rule decision combines matches`() {
    let config = Config(
      workspaces: WorkspacesConfig(names: ["dev", "web"]),
      rules: [
        Rule(
          appID: "com.apple.dt.Xcode",
          workspace: "dev",
          followFocus: true,
          window: .forceFloating
        ),
        Rule(title: "Preview", window: .forceTiled, intrinsicSize: true),
      ]
    )
    let window = Window(
      id: WindowID(rawValue: 1),
      appID: "com.apple.dt.Xcode",
      title: "Preview",
      frame: Rect(x: 0, y: 0, width: 500, height: 600)
    )

    let decision = config.decision(for: window)

    #expect(
      decision == config.decision(appID: window.appID, title: window.title, role: window.role))
    #expect(decision.workspace == WorkspaceID(rawValue: "dev"))
    #expect(decision.followFocus)
    // The last matching window placement wins.
    #expect(!decision.floating)
    #expect(decision.forceTiling)
    #expect(decision.intrinsicSize)
  }

  @Test
  func `Placement rules decode monitor, focus, and title regex`() throws {
    let config = try Config.decode(Data("""
      [workspaces]
      names = ["chat"]
      [[rules]]
      app_id = "slack"
      monitor = "Built-in Retina Display"
      open_focused = false
      [[rules]]
      title_regex = "^(settings|preferences)$"
      monitor = "DELL U2720Q"
      open_focused = true
      [[rules]]
      app_id = "slack"
      title = "Huddle"
      workspace = "chat"
      """.utf8))
    #expect(config.rules.map(\.monitor) == ["Built-in Retina Display", "DELL U2720Q", nil])
    #expect(config.rules.map(\.openFocused) == [false, true, nil])
    func decision(_ appID: String, _ title: String, _ displays: [String]) -> RuleDecision {
      config.decision(appID: appID, title: title, role: nil, displays: displays)
    }
    let builtIn = "built-in retina display"
    #expect(decision("slack", "General", [builtIn])
      == RuleDecision(monitor: "Built-in Retina Display", display: "Built-in Retina Display", openFocused: false))
    // A disconnected display's rule is skipped whole.
    #expect(decision("slack", "General", ["DELL U2720Q"]) == RuleDecision())
    #expect(decision("notes", "Settings", ["DELL U2720Q"])
      == RuleDecision(monitor: "DELL U2720Q", display: "DELL U2720Q", openFocused: true))
    // The regex searches case-insensitively and must match the whole title only when anchored.
    #expect(decision("notes", "App Settings", ["DELL U2720Q"]) == RuleDecision())
    // The display's rule wins over a later one without a display.
    #expect(decision("slack", "Huddle", [builtIn]).monitor == "Built-in Retina Display")
    #expect(decision("slack", "Huddle", []) == RuleDecision(workspace: WorkspaceID(rawValue: "chat")))
  }

  @Test
  func `A display's rule can name a workspace, and the first connected display wins`() throws {
    let config = try Config.decode(Data("""
      [workspaces]
      names = ["others", "music"]
      [[rules]]
      app_id = "spotify"
      monitor = "toto"
      workspace = "music"
      [[rules]]
      app_id = "spotify"
      monitor = "tata"
      pin = "left"
      [[rules]]
      app_id = "spotify"
      workspace = "others"
      initial_column_width = 0.4
      """.utf8))
    let toto = config.decision(appID: "spotify", title: "", role: nil, displays: ["tata", "toto"])
    #expect(toto == RuleDecision(workspace: WorkspaceID(rawValue: "music"), display: "toto", initialColumnWidth: 0.4))
    let tata = config.decision(appID: "spotify", title: "", role: nil, displays: ["tata"])
    #expect(tata == RuleDecision(monitor: "tata", display: "tata", initialColumnWidth: 0.4, pin: .left))
  }

  @Test
  func `Window placement decodes and the last matching rule wins`() throws {
    let config = try Config.decode(Data("""
      [[rules]]
      app_id = "net.kovidgoyal.kitty"
      window = "force-tiled"
      [[rules]]
      title = "Picture-in-Picture"
      window = "force-floating"
      [[rules]]
      app_id = "com.apple.Notes"
      pin = "left"
      [[rules]]
      app_id = "notes"
      pin = "right"
      """.utf8))
    #expect(config.rules.map(\.window) == [.forceTiled, .forceFloating, nil, nil])
    #expect(config.decision(appID: "com.apple.Notes", title: "", role: nil) == RuleDecision(pin: .right))
    #expect(config.decision(appID: "net.kovidgoyal.kitty", title: "zsh", role: nil) == RuleDecision(forceTiling: true))
    #expect(config.decision(appID: "net.kovidgoyal.kitty", title: "Picture-in-Picture", role: nil) == RuleDecision(floating: true))
    #expect(throws: (any Error).self) { try Config.decode(Data("[[rules]]\napp_id = \"a\"\nwindow = \"stacked\"".utf8)) }
  }

  @Test
  func `Subrole matcher is exact and unset is a wildcard`() throws {
    let config = try Config.decode(Data("""
      [[rules]]
      app_id = "device"
      role = "AXWindow"
      subrole = "AXStandardWindow"
      window = "force-tiled"
      [[rules]]
      app_id = "other"
      role = "AXWindow"
      window = "force-floating"
      """.utf8))
    #expect(config.rules[0].subrole == "AXStandardWindow")
    #expect(config.rules[1].subrole == nil)
    #expect(config.decision(appID: "device", title: "", role: "AXWindow", subrole: "AXStandardWindow").forceTiling)
    #expect(!config.decision(appID: "device", title: "", role: "AXWindow", subrole: "AXSystemDialog").forceTiling)
    #expect(!config.decision(appID: "device", title: "", role: "AXWindow", subrole: nil).forceTiling)
    #expect(!config.decision(appID: "device", title: "", role: "AXWindow", subrole: "axstandardwindow").forceTiling)
    #expect(config.decision(appID: "other", title: "", role: "AXWindow", subrole: "AXStandardWindow").floating)
    #expect(config.decision(appID: "other", title: "", role: "AXWindow", subrole: "AXSystemDialog").floating)
    #expect(config.decision(appID: "other", title: "", role: "AXWindow", subrole: nil).floating)

    #expect(throws: ConfigError.invalidValue("rules.subrole needs app_id, title, title_regex, or role")) {
      try Config.decode(Data("[[rules]]\nsubrole = \"AXStandardWindow\"\nwindow = \"force-tiled\"".utf8))
    }
    // Even when constructed without validation, a subrole-only rule never matches.
    #expect(!Config(rules: [Rule(subrole: "AXStandardWindow", window: .forceTiled)])
      .decision(appID: "anything", title: "", role: nil, subrole: "AXStandardWindow").forceTiling)

    let window = Window(
      id: WindowID(rawValue: 1),
      appID: "device",
      title: "",
      frame: Rect(x: 0, y: 0, width: 500, height: 600),
      role: "AXWindow",
      subrole: "AXStandardWindow"
    )
    #expect(config.decision(for: window).forceTiling)
  }

  @Test
  func `Repository example decodes`() throws {
    let repository = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let config = try Config.load(from: repository.appending(path: "config.example.toml"))
    #expect(config.workspaces.names.first == "dev")
    #expect(config.keys["mod-left"] == "focus-column left")
  }

  @Test
  func `Removed keys fail with their replacement, also inside arrays of tables`() throws {
    let removed = ["default_key_modifier": "use mod", "rules.floating": "use window", "layout.old": "gone"]
    #expect(throws: ConfigError.removedKey("rules.floating", replacement: "use window")) {
      try Config.decode(Data("[[rules]]\napp_id = \"a\"\n[[rules]]\napp_id = \"b\"\nfloating = true\n".utf8), removedKeys: removed)
    }
    #expect(throws: ConfigError.removedKey("default_key_modifier", replacement: "use mod")) {
      try Config.decode(Data("default_key_modifier = \"hyper\"\n".utf8), removedKeys: removed)
    }
    _ = try Config.decode(Data("[layout]\n[[rules]]\napp_id = \"a\"\nwindow = \"force-tiled\"\n".utf8), removedKeys: removed)
  }

  @Test
  func `Unknown keys are named by path and names the user chooses are not`() throws {
    let toml = """
      mod = "ctrl+alt"
      moddd = 1

      [animation]
      enabled = true
      duration_ms = 200

      [input.trackpad]
      speed = 2

      [layout.monitors."DELL U27"]
      default_column_width = 0.5
      colum_width = 0.3

      [decorations.borders]
      widht = 3

      [workspaces]
      names = ["dev"]
      icons = { dev = "hammer" }
      monitors = { dev = 1 }

      [keys]
      "mod-t" = "focus-column left"

      [[rules]]
      app_id = "a"

      [[rules]]
      app_id = "b"
      folow_focus = true
      """
    #expect(Config.unknownKeys(in: Data(toml.utf8)) == [
      "animation.duration_ms", "decorations.borders.widht", "input.trackpad",
      "layout.monitors.\"DELL U27\".colum_width", "moddd", "rules.2.folow_focus",
    ])
    #expect(try Config.decode(Data(toml.utf8)).animation.enabled, "An unknown key does not refuse the file")
  }

  @Test
  func `Every key of the example config is known`() throws {
    let example = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../config.example.toml")
    // Its settings are commented out: read them as a user who enables them all would.
    #expect(try Config.unknownKeys(in: Data(contentsOf: example)).isEmpty)
  }
}

