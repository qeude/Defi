import DefiModel
import Foundation
import TOMLDecoder

public struct InputConfig: Codable, Equatable, Sendable {
  public var focusFollowsMouse: Bool
  public var focusFollowsMouseMaxScrollAmount: Double?
  public var focusFollowsMouseDelayMS: Int
  public var mouseFollowsFocus: Bool
  public var scrollGestures: Bool
  /// Held to scroll the strip; nil uses the `[keys]` modifier, "none" holds nothing.
  public var scrollGestureModifier: String?
  /// Fingers that swipe the strip: two scroll, three or four swipe.
  public var scrollGestureFingers: Int
  /// Multiplies how far the strip moves for the same finger travel.
  public var scrollGestureSpeed: Double
  /// Whether a released swipe rests on a column as a key press would place it.
  public var scrollGestureSnap: Bool
  /// Light trackpad taps as a swipe or a dragged window crosses a column.
  public var haptics: Bool
  /// Swiping up opens the Overview and down closes it, as Niri's four-finger swipe.
  public var overviewGesture: Bool
  /// Three or four.
  public var overviewGestureFingers: Int

  public init(
    focusFollowsMouse: Bool = false,
    focusFollowsMouseMaxScrollAmount: Double? = 0,
    focusFollowsMouseDelayMS: Int = 50,
    mouseFollowsFocus: Bool = false,
    scrollGestures: Bool = false,
    scrollGestureModifier: String? = nil,
    scrollGestureFingers: Int = 2,
    scrollGestureSpeed: Double = 1,
    scrollGestureSnap: Bool = true,
    haptics: Bool = true,
    overviewGesture: Bool = false,
    overviewGestureFingers: Int = 4
  ) {
    self.focusFollowsMouse = focusFollowsMouse
    self.focusFollowsMouseMaxScrollAmount = focusFollowsMouseMaxScrollAmount
    self.focusFollowsMouseDelayMS = focusFollowsMouseDelayMS
    self.mouseFollowsFocus = mouseFollowsFocus
    self.scrollGestures = scrollGestures
    self.scrollGestureModifier = scrollGestureModifier
    self.scrollGestureFingers = scrollGestureFingers
    self.scrollGestureSpeed = scrollGestureSpeed
    self.scrollGestureSnap = scrollGestureSnap
    self.haptics = haptics
    self.overviewGesture = overviewGesture
    self.overviewGestureFingers = overviewGestureFingers
  }

  /// Swipes that move the strip keep their vertical axis for the workspaces.
  public var overviewSwipesMoveStrip: Bool { scrollGestures && scrollGestureFingers == overviewGestureFingers }
  public var overviewGestureActive: Bool { overviewGesture && !overviewSwipesMoveStrip }

  enum CodingKeys: String, CodingKey {
    case focusFollowsMouse = "focus_follows_mouse"
    case focusFollowsMouseMaxScrollAmount =
      "focus_follows_mouse_max_scroll_amount"
    case focusFollowsMouseDelayMS = "focus_follows_mouse_delay_ms"
    case mouseFollowsFocus = "mouse_follows_focus"
    case scrollGestures = "scroll_gestures"
    case scrollGestureModifier = "scroll_gesture_modifier"
    case scrollGestureFingers = "scroll_gesture_fingers"
    case scrollGestureSpeed = "scroll_gesture_speed"
    case scrollGestureSnap = "scroll_gesture_snap"
    case haptics
    case overviewGesture = "overview_gesture"
    case overviewGestureFingers = "overview_gesture_fingers"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = InputConfig()
    focusFollowsMouse =
      try values.decodeIfPresent(Bool.self, forKey: .focusFollowsMouse) ?? defaults.focusFollowsMouse
    focusFollowsMouseMaxScrollAmount =
      try values.decodeIfPresent(
        Double.self,
        forKey: .focusFollowsMouseMaxScrollAmount
      ) ?? defaults.focusFollowsMouseMaxScrollAmount
    focusFollowsMouseDelayMS =
      try values.decodeIfPresent(Int.self, forKey: .focusFollowsMouseDelayMS)
      ?? defaults.focusFollowsMouseDelayMS
    mouseFollowsFocus =
      try values.decodeIfPresent(Bool.self, forKey: .mouseFollowsFocus) ?? defaults.mouseFollowsFocus
    scrollGestures =
      try values.decodeIfPresent(Bool.self, forKey: .scrollGestures) ?? defaults.scrollGestures
    scrollGestureModifier = try values.decodeIfPresent(String.self, forKey: .scrollGestureModifier)
    scrollGestureFingers =
      try values.decodeIfPresent(Int.self, forKey: .scrollGestureFingers) ?? defaults.scrollGestureFingers
    scrollGestureSpeed =
      try values.decodeIfPresent(Double.self, forKey: .scrollGestureSpeed) ?? defaults.scrollGestureSpeed
    scrollGestureSnap =
      try values.decodeIfPresent(Bool.self, forKey: .scrollGestureSnap) ?? defaults.scrollGestureSnap
    haptics = try values.decodeIfPresent(Bool.self, forKey: .haptics) ?? defaults.haptics
    overviewGesture =
      try values.decodeIfPresent(Bool.self, forKey: .overviewGesture) ?? defaults.overviewGesture
    overviewGestureFingers =
      try values.decodeIfPresent(Int.self, forKey: .overviewGestureFingers) ?? defaults.overviewGestureFingers
  }
}

public struct DecorationsConfig: Codable, Equatable, Sendable {
  public var borders: BordersConfig

  public init(borders: BordersConfig = BordersConfig()) {
    self.borders = borders
  }

  enum CodingKeys: String, CodingKey {
    case borders
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    borders =
      try values.decodeIfPresent(BordersConfig.self, forKey: .borders)
      ?? BordersConfig()
  }
}

public struct BordersConfig: Codable, Equatable, Sendable {
  public var enabled: Bool
  public var width: Double
  public var color: String
  public var inactiveEnabled: Bool
  public var inactiveColor: String
  /// Black laid over unfocused tiled windows, from 0 (off) to 0.9.
  public var inactiveDim: Double
  public var captureEnabled: Bool
  public var placement: String

  public init(
    enabled: Bool = true,
    width: Double = 4,
    color: String = "#FFC099FF",
    inactiveEnabled: Bool = false,
    inactiveColor: String = "#66C099FF",
    inactiveDim: Double = 0,
    captureEnabled: Bool = false,
    placement: String = "outside"
  ) {
    self.enabled = enabled
    self.width = width
    self.color = color
    self.inactiveEnabled = inactiveEnabled
    self.inactiveColor = inactiveColor
    self.inactiveDim = inactiveDim
    self.captureEnabled = captureEnabled
    self.placement = placement
  }

  enum CodingKeys: String, CodingKey {
    case enabled
    case width
    case color
    case inactiveEnabled = "inactive_enabled"
    case inactiveColor = "inactive_color"
    case inactiveDim = "inactive_dim"
    case captureEnabled = "capture_enabled"
    case placement
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = BordersConfig()
    enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
    width = try values.decodeIfPresent(Double.self, forKey: .width) ?? defaults.width
    color = try values.decodeIfPresent(String.self, forKey: .color) ?? defaults.color
    inactiveEnabled =
      try values.decodeIfPresent(Bool.self, forKey: .inactiveEnabled)
      ?? defaults.inactiveEnabled
    inactiveColor =
      try values.decodeIfPresent(String.self, forKey: .inactiveColor)
      ?? defaults.inactiveColor
    inactiveDim =
      try values.decodeIfPresent(Double.self, forKey: .inactiveDim)
      ?? defaults.inactiveDim
    captureEnabled =
      try values.decodeIfPresent(Bool.self, forKey: .captureEnabled)
      ?? defaults.captureEnabled
    placement =
      try values.decodeIfPresent(String.self, forKey: .placement)
      ?? defaults.placement
  }
}

public func parseBorderColor(_ value: String) -> UInt32? {
  let digits: Substring
  if value.hasPrefix("0x") || value.hasPrefix("0X") {
    digits = value.dropFirst(2)
  } else if value.hasPrefix("#") {
    digits = value.dropFirst()
  } else {
    return nil
  }
  guard digits.count == 8,
    digits.allSatisfy({ $0.isHexDigit }),
    let color = UInt32(digits, radix: 16)
  else {
    return nil
  }
  return color
}

public struct AnimationConfig: Codable, Equatable, Sendable {
  public var enabled: Bool
  /// Spring stiffness for a unit mass: higher moves faster.
  public var stiffness: Double
  /// 1 is critically damped; below 1 the motion arrives sooner and overshoots slightly.
  public var dampingRatio: Double

  public init(enabled: Bool = true, stiffness: Double = 800, dampingRatio: Double = 0.9) {
    self.enabled = enabled
    self.stiffness = stiffness
    self.dampingRatio = dampingRatio
  }

  enum CodingKeys: String, CodingKey {
    case enabled
    case stiffness
    case dampingRatio = "damping_ratio"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = AnimationConfig()
    enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
    stiffness = try values.decodeIfPresent(Double.self, forKey: .stiffness) ?? defaults.stiffness
    dampingRatio =
      try values.decodeIfPresent(Double.self, forKey: .dampingRatio) ?? defaults.dampingRatio
  }
}

public struct OverviewConfig: Codable, Equatable, Sendable {
  public var zoom: Double
  public var windowPreviews: Bool
  public var windowCornerRadius: Double
  public var searchBar: Bool
  public var freeScroll: Bool
  public var pinchZoom: Bool

  public init(
    zoom: Double = 0.5,
    windowPreviews: Bool = true,
    windowCornerRadius: Double = 12,
    searchBar: Bool = true,
    freeScroll: Bool = false,
    pinchZoom: Bool = false
  ) {
    self.zoom = zoom
    self.windowPreviews = windowPreviews
    self.windowCornerRadius = windowCornerRadius
    self.searchBar = searchBar
    self.freeScroll = freeScroll
    self.pinchZoom = pinchZoom
  }

  enum CodingKeys: String, CodingKey {
    case zoom
    case windowPreviews = "window_previews"
    case windowCornerRadius = "window_corner_radius"
    case searchBar = "search_bar"
    case freeScroll = "free_scroll"
    case pinchZoom = "pinch_zoom"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = OverviewConfig()
    zoom = try values.decodeIfPresent(Double.self, forKey: .zoom) ?? defaults.zoom
    windowPreviews =
      try values.decodeIfPresent(Bool.self, forKey: .windowPreviews) ?? defaults.windowPreviews
    windowCornerRadius =
      try values.decodeIfPresent(Double.self, forKey: .windowCornerRadius) ?? defaults.windowCornerRadius
    searchBar = try values.decodeIfPresent(Bool.self, forKey: .searchBar) ?? defaults.searchBar
    freeScroll = try values.decodeIfPresent(Bool.self, forKey: .freeScroll) ?? defaults.freeScroll
    pinchZoom = try values.decodeIfPresent(Bool.self, forKey: .pinchZoom) ?? defaults.pinchZoom
  }
}

public struct LayoutConfig: Codable, Equatable, Sendable {
  public var defaultColumnWidth: Double
  public var presetColumnWidths: [Double]
  public var presetWindowHeights: [Double]
  public var centerFocusedColumn: CenterFocusedColumn
  public var alwaysCenterSingleColumn: Bool
  public var defaultColumnDisplay: ColumnDisplay
  public var gaps: Double
  public var outerTopGap: Double?
  public var outerRightGap: Double?
  public var outerBottomGap: Double?
  public var outerLeftGap: Double?
  public var reservedTop: Double
  public var reservedBottom: Double
  /// Overrides keyed by display name, matched case-insensitively like `rules.monitor`.
  public var monitors: [String: MonitorLayoutConfig]

  public init(
    defaultColumnWidth: Double = LayoutSettings().defaultColumnWidth,
    presetColumnWidths: [Double] = LayoutSettings().presetColumnWidths,
    presetWindowHeights: [Double] = LayoutSettings().presetWindowHeights,
    centerFocusedColumn: CenterFocusedColumn = LayoutSettings().centerFocusedColumn,
    alwaysCenterSingleColumn: Bool = LayoutSettings().alwaysCenterSingleColumn,
    defaultColumnDisplay: ColumnDisplay = LayoutSettings().defaultColumnDisplay,
    gaps: Double = 8,
    outerTopGap: Double? = nil,
    outerRightGap: Double? = nil,
    outerBottomGap: Double? = nil,
    outerLeftGap: Double? = nil,
    reservedTop: Double = 0,
    reservedBottom: Double = 0,
    monitors: [String: MonitorLayoutConfig] = [:]
  ) {
    self.defaultColumnWidth = defaultColumnWidth
    self.presetColumnWidths = presetColumnWidths
    self.presetWindowHeights = presetWindowHeights
    self.centerFocusedColumn = centerFocusedColumn
    self.alwaysCenterSingleColumn = alwaysCenterSingleColumn
    self.defaultColumnDisplay = defaultColumnDisplay
    self.gaps = gaps
    self.outerTopGap = outerTopGap
    self.outerRightGap = outerRightGap
    self.outerBottomGap = outerBottomGap
    self.outerLeftGap = outerLeftGap
    self.reservedTop = reservedTop
    self.reservedBottom = reservedBottom
    self.monitors = monitors
  }

  enum CodingKeys: String, CodingKey {
    case defaultColumnWidth = "default_column_width"
    case presetColumnWidths = "preset_column_widths"
    case presetWindowHeights = "preset_window_heights"
    case centerFocusedColumn = "center_focused_column"
    case alwaysCenterSingleColumn = "always_center_single_column"
    case defaultColumnDisplay = "default_column_display"
    case gaps
    case outerTopGap = "outer_top_gap"
    case outerRightGap = "outer_right_gap"
    case outerBottomGap = "outer_bottom_gap"
    case outerLeftGap = "outer_left_gap"
    case reservedTop = "reserved_top"
    case reservedBottom = "reserved_bottom"
    case monitors
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = LayoutConfig()
    defaultColumnWidth =
      try values.decodeIfPresent(Double.self, forKey: .defaultColumnWidth) ?? defaults.defaultColumnWidth
    presetColumnWidths =
      try values.decodeIfPresent([Double].self, forKey: .presetColumnWidths)
      ?? defaults.presetColumnWidths
    presetWindowHeights =
      try values.decodeIfPresent([Double].self, forKey: .presetWindowHeights)
      ?? defaults.presetWindowHeights
    centerFocusedColumn =
      try values.decodeIfPresent(
        CenterFocusedColumn.self,
        forKey: .centerFocusedColumn
      ) ?? defaults.centerFocusedColumn
    alwaysCenterSingleColumn =
      try values.decodeIfPresent(Bool.self, forKey: .alwaysCenterSingleColumn)
      ?? defaults.alwaysCenterSingleColumn
    if values.contains(.defaultColumnDisplay) {
      guard let display = try? values.decode(ColumnDisplay.self, forKey: .defaultColumnDisplay) else {
        throw ConfigError.invalidValue("layout.default_column_display")
      }
      defaultColumnDisplay = display
    } else {
      defaultColumnDisplay = defaults.defaultColumnDisplay
    }
    gaps = try values.decodeIfPresent(Double.self, forKey: .gaps) ?? defaults.gaps
    outerTopGap = try values.decodeIfPresent(Double.self, forKey: .outerTopGap)
    outerRightGap = try values.decodeIfPresent(Double.self, forKey: .outerRightGap)
    outerBottomGap = try values.decodeIfPresent(Double.self, forKey: .outerBottomGap)
    outerLeftGap = try values.decodeIfPresent(Double.self, forKey: .outerLeftGap)
    reservedTop = try values.decodeIfPresent(Double.self, forKey: .reservedTop) ?? defaults.reservedTop
    reservedBottom = try values.decodeIfPresent(Double.self, forKey: .reservedBottom) ?? defaults.reservedBottom
    monitors =
      try values.decodeIfPresent([String: MonitorLayoutConfig].self, forKey: .monitors) ?? defaults.monitors
  }
}

/// `[layout]` keys one display can override; `nil` inherits the global value.
public struct MonitorLayoutConfig: Codable, Equatable, Sendable {
  public var defaultColumnWidth: Double?
  public var presetColumnWidths: [Double]?

  public init(defaultColumnWidth: Double? = nil, presetColumnWidths: [Double]? = nil) {
    self.defaultColumnWidth = defaultColumnWidth
    self.presetColumnWidths = presetColumnWidths
  }

  enum CodingKeys: String, CodingKey {
    case defaultColumnWidth = "default_column_width"
    case presetColumnWidths = "preset_column_widths"
  }
}

public enum WorkspaceLabelStyle: String, Codable, CaseIterable, Sendable {
  case name
  case icon
  case iconAndName = "icon_and_name"
  case number
  case none
}

public enum MenuBarIndicator: String, Codable, CaseIterable, Sendable {
  case dot
  case pill
  case box
  case circle
}

public enum MenuBarInactiveStyle: String, Codable, CaseIterable, Sendable {
  case filled
  case outlined
}

public enum MenuBarDisplays: String, Codable, CaseIterable, Sendable {
  case all
  case current
  case active
}

public struct MenuBarConfig: Codable, Equatable, Sendable {
  public var enabled: Bool

  public var workspaceStyle: WorkspaceLabelStyle
  public var indicator: MenuBarIndicator
  public var inactiveStyle: MenuBarInactiveStyle
  public var equalWidth: Bool
  public var show: MenuBarDisplays
  public var columns: Bool
  public var columnsWidth: Double

  public init(
    enabled: Bool = true, workspaceStyle: WorkspaceLabelStyle = .name,
    indicator: MenuBarIndicator = .dot, inactiveStyle: MenuBarInactiveStyle = .filled,
    equalWidth: Bool = true, show: MenuBarDisplays = .all, columns: Bool = false,
    columnsWidth: Double = 60
  ) {
    self.enabled = enabled
    self.workspaceStyle = workspaceStyle
    self.indicator = indicator
    self.inactiveStyle = inactiveStyle
    self.equalWidth = equalWidth
    self.show = show
    self.columns = columns
    self.columnsWidth = columnsWidth
  }

  enum CodingKeys: String, CodingKey {
    case enabled
    case workspaceStyle = "workspace_style"
    case indicator
    case inactiveStyle = "inactive_style"
    case equalWidth = "equal_width"
    case show
    case columns
    case columnsWidth = "columns_width"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = MenuBarConfig()
    enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
    workspaceStyle = try values.decodeIfPresent(WorkspaceLabelStyle.self, forKey: .workspaceStyle) ?? defaults.workspaceStyle
    indicator = try values.decodeIfPresent(MenuBarIndicator.self, forKey: .indicator) ?? defaults.indicator
    inactiveStyle = try values.decodeIfPresent(MenuBarInactiveStyle.self, forKey: .inactiveStyle) ?? defaults.inactiveStyle
    equalWidth = try values.decodeIfPresent(Bool.self, forKey: .equalWidth) ?? defaults.equalWidth
    show = try values.decodeIfPresent(MenuBarDisplays.self, forKey: .show) ?? defaults.show
    columns = try values.decodeIfPresent(Bool.self, forKey: .columns) ?? defaults.columns
    columnsWidth = try values.decodeIfPresent(Double.self, forKey: .columnsWidth) ?? defaults.columnsWidth
  }
}

public struct WorkspacesConfig: Codable, Equatable, Sendable {
  public var icons: [String: String]
  public var names: [String]
  public var defaultName: String?
  public var monitors: [String: Int]
  public var monitorIDs: [String: String]
  public var showNameOnSwitch: Bool

  public init(
    names: [String] = [],
    icons: [String: String] = [:],
    defaultName: String? = nil,
    monitors: [String: Int] = [:],
    monitorIDs: [String: String] = [:],
    showNameOnSwitch: Bool = false
  ) {
    self.showNameOnSwitch = showNameOnSwitch
    self.icons = icons
    self.names = names
    self.defaultName = defaultName ?? names.first
    self.monitors = monitors
    self.monitorIDs = monitorIDs
  }

  enum CodingKeys: String, CodingKey {
    case icons
    case names
    case defaultName = "default"
    case monitors
    case monitorIDs = "monitor_ids"
    case showNameOnSwitch = "show_name_on_switch"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = WorkspacesConfig()
    icons = try values.decodeIfPresent([String: String].self, forKey: .icons) ?? defaults.icons
    names =
      try values.decodeIfPresent([String].self, forKey: .names)
      ?? defaults.names
    defaultName =
      try values.decodeIfPresent(String.self, forKey: .defaultName)
      ?? names.first
    monitors =
      try values.decodeIfPresent([String: Int].self, forKey: .monitors)
      ?? defaults.monitors
    monitorIDs =
      try values.decodeIfPresent([String: String].self, forKey: .monitorIDs)
      ?? defaults.monitorIDs
    showNameOnSwitch =
      try values.decodeIfPresent(Bool.self, forKey: .showNameOnSwitch) ?? defaults.showNameOnSwitch
  }
}

public enum RuleWindow: String, Codable, Equatable, Sendable, CaseIterable {
  case forceFloating = "force-floating"
  /// Tiles even windows that automatic classification would float or ignore.
  case forceTiled = "force-tiled"
}

public struct Rule: Codable, Equatable, Sendable {
  public var appID: String?
  public var title: String?
  public var titleRegex: String?
  public var role: String?
  public var workspace: String?
  public var monitor: String?
  public var followFocus: Bool
  public var openFocused: Bool?
  public var window: RuleWindow?
  public var intrinsicSize: Bool
  public var initialColumnWidth: Double?
  public var includeInitialWidthInCycle: Bool
  public var pin: ColumnPin?

  public init(
    appID: String? = nil,
    title: String? = nil,
    titleRegex: String? = nil,
    role: String? = nil,
    workspace: String? = nil,
    monitor: String? = nil,
    followFocus: Bool = false,
    openFocused: Bool? = nil,
    window: RuleWindow? = nil,
    intrinsicSize: Bool = false,
    initialColumnWidth: Double? = nil,
    includeInitialWidthInCycle: Bool = false,
    pin: ColumnPin? = nil
  ) {
    self.appID = appID
    self.title = title
    self.titleRegex = titleRegex
    self.role = role
    self.workspace = workspace
    self.monitor = monitor
    self.followFocus = followFocus
    self.openFocused = openFocused
    self.window = window
    self.intrinsicSize = intrinsicSize
    self.initialColumnWidth = initialColumnWidth
    self.includeInitialWidthInCycle = includeInitialWidthInCycle
    self.pin = pin
  }

  enum CodingKeys: String, CodingKey {
    case appID = "app_id"
    case title
    case titleRegex = "title_regex"
    case role
    case workspace
    case monitor
    case followFocus = "follow_focus"
    case openFocused = "open_focused"
    case window
    case intrinsicSize = "intrinsic_size"
    case initialColumnWidth = "initial_column_width"
    case includeInitialWidthInCycle = "include_initial_width_in_cycle"
    case pin
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Rule()
    appID = try values.decodeIfPresent(String.self, forKey: .appID)
    title = try values.decodeIfPresent(String.self, forKey: .title)
    titleRegex = try values.decodeIfPresent(String.self, forKey: .titleRegex)
    role = try values.decodeIfPresent(String.self, forKey: .role)
    workspace = try values.decodeIfPresent(String.self, forKey: .workspace)
    if values.contains(.monitor) {
      guard let name = try? values.decode(String.self, forKey: .monitor) else {
        throw ConfigError.invalidValue("rules.monitor takes a display name")
      }
      monitor = name
    }
    followFocus = try values.decodeIfPresent(Bool.self, forKey: .followFocus) ?? defaults.followFocus
    openFocused = try values.decodeIfPresent(Bool.self, forKey: .openFocused)
    window = try values.decodeIfPresent(RuleWindow.self, forKey: .window)
    intrinsicSize = try values.decodeIfPresent(Bool.self, forKey: .intrinsicSize) ?? defaults.intrinsicSize
    initialColumnWidth = try values.decodeIfPresent(Double.self, forKey: .initialColumnWidth)
    includeInitialWidthInCycle =
      try values.decodeIfPresent(Bool.self, forKey: .includeInitialWidthInCycle) ?? false
    if values.contains(.pin) {
      guard let pin = try? values.decode(ColumnPin.self, forKey: .pin) else {
        throw ConfigError.invalidValue("rules.pin takes \"left\" or \"right\"")
      }
      self.pin = pin
    }
  }

  func matches(appID actualAppID: String, title actualTitle: String, role actualRole: String?)
    -> Bool
  {
    if let appID {
      let candidate = appID.lowercased()
      let actual = actualAppID.lowercased()
      guard
        actual == candidate
          || actual.hasSuffix(candidate)
          || candidate.hasSuffix(actual)
      else {
        return false
      }
    }
    if let title, !actualTitle.localizedCaseInsensitiveContains(title) {
      return false
    }
    if let titleRegex {
      // shortcut: compiles on each match; discovery is rare, cache if rules ever run per frame.
      guard let regex = Self.titleExpression(titleRegex),
        regex.firstMatch(
          in: actualTitle, range: NSRange(actualTitle.startIndex..., in: actualTitle)) != nil
      else { return false }
    }
    if let role, actualRole != role {
      return false
    }
    return appID != nil || title != nil || titleRegex != nil || role != nil
  }

  static func titleExpression(_ pattern: String) -> NSRegularExpression? {
    try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
  }
}

public struct RuleDecision: Equatable, Sendable {
  public var workspace: WorkspaceID?
  public var monitor: String?
  public var followFocus: Bool
  /// Unset keeps the default; `false` opens without focus, `true` forces focus.
  public var openFocused: Bool?
  public var floating: Bool
  public var forceTiling: Bool
  public var intrinsicSize: Bool
  public var initialColumnWidth: Double?
  public var includeInitialWidthInCycle: Bool
  /// The edge a new tiled window's column pins to, when that edge is free.
  public var pin: ColumnPin?

  public init(
    workspace: WorkspaceID? = nil,
    monitor: String? = nil,
    followFocus: Bool = false,
    openFocused: Bool? = nil,
    floating: Bool = false,
    forceTiling: Bool = false,
    intrinsicSize: Bool = false,
    initialColumnWidth: Double? = nil,
    includeInitialWidthInCycle: Bool = false,
    pin: ColumnPin? = nil
  ) {
    self.workspace = workspace
    self.monitor = monitor
    self.followFocus = followFocus
    self.openFocused = openFocused
    self.floating = floating
    self.forceTiling = forceTiling
    self.intrinsicSize = intrinsicSize
    self.initialColumnWidth = initialColumnWidth
    self.includeInitialWidthInCycle = includeInitialWidthInCycle
    self.pin = pin
  }
}
