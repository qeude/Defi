import DefiModel
import Foundation
import TOMLDecoder

private extension KeyedDecodingContainer {
  func decode<T: Decodable>(_ key: Key, default fallback: T) throws -> T {
    try decodeIfPresent(T.self, forKey: key) ?? fallback
  }
}

public struct InputConfig: Codable, Equatable, Sendable {
  public var focusFollowsMouse: Bool
  public var focusFollowsMouseMaxScrollAmount: Double?
  public var focusFollowsMouseDelayMS: Int
  public var mouseFollowsFocus: Bool
  /// Holding the `[keys]` modifier and dragging anywhere in a window moves it.
  public var modDragMovesWindows: Bool
  public var scrollGestures: Bool
  /// Held to scroll the strip; nil uses the `[keys]` modifier, "none" holds nothing.
  public var scrollGestureModifier: String?
  /// Fingers that swipe the strip: two scroll, three or four swipe.
  public var scrollGestureFingers: Int
  /// Multiplies how far the strip moves for the same finger travel.
  public var scrollGestureSpeed: Double
  /// Mouse wheel notches, modifier held, that move the focus one column.
  public var scrollGestureWheelNotches: Int
  /// Whether the wheel moves the strip continuously, until the modifier is released, instead of by columns.
  public var scrollGestureWheelSmooth: Bool
  /// Multiplies how far a notch moves the strip then.
  public var scrollGestureWheelSpeed: Double
  /// Whether a released swipe rests on a column as a key press would place it.
  public var scrollGestureSnap: Bool
  /// Light trackpad taps as a swipe or a dragged window crosses a column.
  public var haptics: Bool
  /// Swiping up opens the Overview and down closes it, as Niri's four-finger swipe.
  public var overviewGesture: Bool
  /// Three or four.
  public var overviewGestureFingers: Int
  /// Swiping down focuses the window under the pointer, as in Mission Control.
  public var overviewGestureFocusesHovered: Bool

  public init(
    focusFollowsMouse: Bool = false,
    focusFollowsMouseMaxScrollAmount: Double? = 0,
    focusFollowsMouseDelayMS: Int = 50,
    mouseFollowsFocus: Bool = false,
    modDragMovesWindows: Bool = true,
    scrollGestures: Bool = false,
    scrollGestureModifier: String? = nil,
    scrollGestureFingers: Int = 2,
    scrollGestureSpeed: Double = 1,
    scrollGestureWheelNotches: Int = 1,
    scrollGestureWheelSmooth: Bool = false,
    scrollGestureWheelSpeed: Double = 1,
    scrollGestureSnap: Bool = true,
    haptics: Bool = true,
    overviewGesture: Bool = false,
    overviewGestureFingers: Int = 4,
    overviewGestureFocusesHovered: Bool = false
  ) {
    self.focusFollowsMouse = focusFollowsMouse
    self.focusFollowsMouseMaxScrollAmount = focusFollowsMouseMaxScrollAmount
    self.focusFollowsMouseDelayMS = focusFollowsMouseDelayMS
    self.mouseFollowsFocus = mouseFollowsFocus
    self.modDragMovesWindows = modDragMovesWindows
    self.scrollGestures = scrollGestures
    self.scrollGestureModifier = scrollGestureModifier
    self.scrollGestureFingers = scrollGestureFingers
    self.scrollGestureSpeed = scrollGestureSpeed
    self.scrollGestureWheelNotches = scrollGestureWheelNotches
    self.scrollGestureWheelSmooth = scrollGestureWheelSmooth
    self.scrollGestureWheelSpeed = scrollGestureWheelSpeed
    self.scrollGestureSnap = scrollGestureSnap
    self.haptics = haptics
    self.overviewGesture = overviewGesture
    self.overviewGestureFingers = overviewGestureFingers
    self.overviewGestureFocusesHovered = overviewGestureFocusesHovered
  }

  public var sharesSwipeFingers: Bool {
    scrollGestures && overviewGesture && scrollGestureFingers == overviewGestureFingers
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case focusFollowsMouse = "focus_follows_mouse"
    case focusFollowsMouseMaxScrollAmount =
      "focus_follows_mouse_max_scroll_amount"
    case focusFollowsMouseDelayMS = "focus_follows_mouse_delay_ms"
    case mouseFollowsFocus = "mouse_follows_focus"
    case modDragMovesWindows = "mod_drag_moves_windows"
    case scrollGestures = "scroll_gestures"
    case scrollGestureModifier = "scroll_gesture_modifier"
    case scrollGestureFingers = "scroll_gesture_fingers"
    case scrollGestureSpeed = "scroll_gesture_speed"
    case scrollGestureWheelNotches = "scroll_gesture_wheel_notches"
    case scrollGestureWheelSmooth = "scroll_gesture_wheel_smooth"
    case scrollGestureWheelSpeed = "scroll_gesture_wheel_speed"
    case scrollGestureSnap = "scroll_gesture_snap"
    case haptics
    case overviewGesture = "overview_gesture"
    case overviewGestureFingers = "overview_gesture_fingers"
    case overviewGestureFocusesHovered = "overview_gesture_focuses_hovered"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let d = InputConfig()
    focusFollowsMouse = try values.decode(.focusFollowsMouse, default: d.focusFollowsMouse)
    focusFollowsMouseMaxScrollAmount = try values.decode(.focusFollowsMouseMaxScrollAmount, default: d.focusFollowsMouseMaxScrollAmount)
    focusFollowsMouseDelayMS = try values.decode(.focusFollowsMouseDelayMS, default: d.focusFollowsMouseDelayMS)
    mouseFollowsFocus = try values.decode(.mouseFollowsFocus, default: d.mouseFollowsFocus)
    modDragMovesWindows = try values.decode(.modDragMovesWindows, default: d.modDragMovesWindows)
    scrollGestures = try values.decode(.scrollGestures, default: d.scrollGestures)
    scrollGestureModifier = try values.decodeIfPresent(String.self, forKey: .scrollGestureModifier)
    scrollGestureFingers = try values.decode(.scrollGestureFingers, default: d.scrollGestureFingers)
    scrollGestureSpeed = try values.decode(.scrollGestureSpeed, default: d.scrollGestureSpeed)
    scrollGestureWheelNotches = try values.decode(.scrollGestureWheelNotches, default: d.scrollGestureWheelNotches)
    scrollGestureWheelSmooth = try values.decode(.scrollGestureWheelSmooth, default: d.scrollGestureWheelSmooth)
    scrollGestureWheelSpeed = try values.decode(.scrollGestureWheelSpeed, default: d.scrollGestureWheelSpeed)
    scrollGestureSnap = try values.decode(.scrollGestureSnap, default: d.scrollGestureSnap)
    haptics = try values.decode(.haptics, default: d.haptics)
    overviewGesture = try values.decode(.overviewGesture, default: d.overviewGesture)
    overviewGestureFingers = try values.decode(.overviewGestureFingers, default: d.overviewGestureFingers)
    overviewGestureFocusesHovered = try values.decode(.overviewGestureFocusesHovered, default: d.overviewGestureFocusesHovered)
  }
}

public struct DecorationsConfig: Codable, Equatable, Sendable {
  public var borders: BordersConfig

  public init(borders: BordersConfig = BordersConfig()) {
    self.borders = borders
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case borders
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    borders = try values.decode(.borders, default: BordersConfig())
  }
}

public struct BordersConfig: Codable, Equatable, Sendable {
  public var enabled: Bool
  public var width: Double
  public var color: String
  /// Focused floating-window border color; nil follows `color`.
  public var floatingColor: String?
  public var inactiveEnabled: Bool
  public var inactiveColor: String
  /// Black laid over unfocused tiled windows, from 0 (off) to 0.9.
  public var inactiveDim: Double
  public var captureEnabled: Bool
  public var placement: String

  public init(
    enabled: Bool = true,
    width: Double = 4,
    color: String = "#FF7FC8FF",
    floatingColor: String? = nil,
    inactiveEnabled: Bool = false,
    inactiveColor: String = "#667FC8FF",
    inactiveDim: Double = 0,
    captureEnabled: Bool = false,
    placement: String = "outside"
  ) {
    self.enabled = enabled
    self.width = width
    self.color = color
    self.floatingColor = floatingColor
    self.inactiveEnabled = inactiveEnabled
    self.inactiveColor = inactiveColor
    self.inactiveDim = inactiveDim
    self.captureEnabled = captureEnabled
    self.placement = placement
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case enabled
    case width
    case color
    case floatingColor = "floating_color"
    case inactiveEnabled = "inactive_enabled"
    case inactiveColor = "inactive_color"
    case inactiveDim = "inactive_dim"
    case captureEnabled = "capture_enabled"
    case placement
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let d = BordersConfig()
    enabled = try values.decode(.enabled, default: d.enabled)
    width = try values.decode(.width, default: d.width)
    color = try values.decode(.color, default: d.color)
    floatingColor = try values.decode(.floatingColor, default: d.floatingColor)
    inactiveEnabled = try values.decode(.inactiveEnabled, default: d.inactiveEnabled)
    inactiveColor = try values.decode(.inactiveColor, default: d.inactiveColor)
    inactiveDim = try values.decode(.inactiveDim, default: d.inactiveDim)
    captureEnabled = try values.decode(.captureEnabled, default: d.captureEnabled)
    placement = try values.decode(.placement, default: d.placement)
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

  enum CodingKeys: String, CodingKey, CaseIterable {
    case enabled
    case stiffness
    case dampingRatio = "damping_ratio"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let d = AnimationConfig()
    enabled = try values.decode(.enabled, default: d.enabled)
    stiffness = try values.decode(.stiffness, default: d.stiffness)
    dampingRatio = try values.decode(.dampingRatio, default: d.dampingRatio)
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

  enum CodingKeys: String, CodingKey, CaseIterable {
    case zoom
    case windowPreviews = "window_previews"
    case windowCornerRadius = "window_corner_radius"
    case searchBar = "search_bar"
    case freeScroll = "free_scroll"
    case pinchZoom = "pinch_zoom"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let d = OverviewConfig()
    zoom = try values.decode(.zoom, default: d.zoom)
    windowPreviews = try values.decode(.windowPreviews, default: d.windowPreviews)
    windowCornerRadius = try values.decode(.windowCornerRadius, default: d.windowCornerRadius)
    searchBar = try values.decode(.searchBar, default: d.searchBar)
    freeScroll = try values.decode(.freeScroll, default: d.freeScroll)
    pinchZoom = try values.decode(.pinchZoom, default: d.pinchZoom)
  }
}

public struct LayoutConfig: Codable, Equatable, Sendable {
  public var defaultColumnWidth: Double
  public var presetColumnWidths: [Double]
  public var presetWindowHeights: [Double]
  public var centerFocusedColumn: CenterFocusedColumn
  public var alwaysCenterSingleColumn: Bool
  public var scrollPastLastColumn: Bool
  public var defaultColumnDisplay: ColumnDisplay
  public var gaps: Double
  public var outerTopGap: Double?
  public var outerRightGap: Double?
  public var outerBottomGap: Double?
  public var outerLeftGap: Double?
  public var reservedTop: Double
  public var reservedBottom: Double
  /// The wallpaper over the slivers and shadows parked windows leave, or a black 1 pt line without Screen Recording.
  public var hideParkedEdges: Bool
  /// Parks hidden windows at the bottom corners, so their shadows do not add up along a side edge.
  public var parkInCorners: Bool
  /// Overrides keyed by display name, matched case-insensitively like `rules.monitor`.
  public var monitors: [String: MonitorLayoutConfig]

  public init(
    defaultColumnWidth: Double = LayoutSettings().defaultColumnWidth,
    presetColumnWidths: [Double] = LayoutSettings().presetColumnWidths,
    presetWindowHeights: [Double] = LayoutSettings().presetWindowHeights,
    centerFocusedColumn: CenterFocusedColumn = LayoutSettings().centerFocusedColumn,
    alwaysCenterSingleColumn: Bool = LayoutSettings().alwaysCenterSingleColumn,
    scrollPastLastColumn: Bool = LayoutSettings().scrollPastLastColumn,
    defaultColumnDisplay: ColumnDisplay = LayoutSettings().defaultColumnDisplay,
    gaps: Double = 8,
    outerTopGap: Double? = nil,
    outerRightGap: Double? = nil,
    outerBottomGap: Double? = nil,
    outerLeftGap: Double? = nil,
    reservedTop: Double = 0,
    reservedBottom: Double = 0,
    hideParkedEdges: Bool = true,
    parkInCorners: Bool = true,
    monitors: [String: MonitorLayoutConfig] = [:]
  ) {
    self.defaultColumnWidth = defaultColumnWidth
    self.presetColumnWidths = presetColumnWidths
    self.presetWindowHeights = presetWindowHeights
    self.centerFocusedColumn = centerFocusedColumn
    self.alwaysCenterSingleColumn = alwaysCenterSingleColumn
    self.scrollPastLastColumn = scrollPastLastColumn
    self.defaultColumnDisplay = defaultColumnDisplay
    self.gaps = gaps
    self.outerTopGap = outerTopGap
    self.outerRightGap = outerRightGap
    self.outerBottomGap = outerBottomGap
    self.outerLeftGap = outerLeftGap
    self.reservedTop = reservedTop
    self.reservedBottom = reservedBottom
    self.hideParkedEdges = hideParkedEdges
    self.parkInCorners = parkInCorners
    self.monitors = monitors
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case defaultColumnWidth = "default_column_width"
    case presetColumnWidths = "preset_column_widths"
    case presetWindowHeights = "preset_window_heights"
    case centerFocusedColumn = "center_focused_column"
    case alwaysCenterSingleColumn = "always_center_single_column"
    case scrollPastLastColumn = "scroll_past_last_column"
    case defaultColumnDisplay = "default_column_display"
    case gaps
    case outerTopGap = "outer_top_gap"
    case outerRightGap = "outer_right_gap"
    case outerBottomGap = "outer_bottom_gap"
    case outerLeftGap = "outer_left_gap"
    case reservedTop = "reserved_top"
    case reservedBottom = "reserved_bottom"
    case hideParkedEdges = "hide_parked_edges"
    case parkInCorners = "park_in_corners"
    case monitors
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let d = LayoutConfig()
    defaultColumnWidth = try values.decode(.defaultColumnWidth, default: d.defaultColumnWidth)
    presetColumnWidths = try values.decode(.presetColumnWidths, default: d.presetColumnWidths)
    presetWindowHeights = try values.decode(.presetWindowHeights, default: d.presetWindowHeights)
    centerFocusedColumn = try values.decode(.centerFocusedColumn, default: d.centerFocusedColumn)
    alwaysCenterSingleColumn = try values.decode(.alwaysCenterSingleColumn, default: d.alwaysCenterSingleColumn)
    scrollPastLastColumn = try values.decode(.scrollPastLastColumn, default: d.scrollPastLastColumn)
    if values.contains(.defaultColumnDisplay) {
      guard let display = try? values.decode(ColumnDisplay.self, forKey: .defaultColumnDisplay) else {
        throw ConfigError.invalidValue("layout.default_column_display")
      }
      defaultColumnDisplay = display
    } else {
      defaultColumnDisplay = d.defaultColumnDisplay
    }
    gaps = try values.decode(.gaps, default: d.gaps)
    outerTopGap = try values.decodeIfPresent(Double.self, forKey: .outerTopGap)
    outerRightGap = try values.decodeIfPresent(Double.self, forKey: .outerRightGap)
    outerBottomGap = try values.decodeIfPresent(Double.self, forKey: .outerBottomGap)
    outerLeftGap = try values.decodeIfPresent(Double.self, forKey: .outerLeftGap)
    reservedTop = try values.decode(.reservedTop, default: d.reservedTop)
    reservedBottom = try values.decode(.reservedBottom, default: d.reservedBottom)
    hideParkedEdges = try values.decode(.hideParkedEdges, default: d.hideParkedEdges)
    parkInCorners = try values.decode(.parkInCorners, default: d.parkInCorners)
    monitors = try values.decode(.monitors, default: d.monitors)
  }
}

/// `[layout]` keys one display can override; `nil` inherits the global value.
public struct MonitorLayoutConfig: Codable, Equatable, Sendable {
  public var defaultColumnWidth: Double?
  public var presetColumnWidths: [Double]?
  public var outerTopGap: Double?
  public var outerRightGap: Double?
  public var outerBottomGap: Double?
  public var outerLeftGap: Double?

  public init(
    defaultColumnWidth: Double? = nil,
    presetColumnWidths: [Double]? = nil,
    outerTopGap: Double? = nil,
    outerRightGap: Double? = nil,
    outerBottomGap: Double? = nil,
    outerLeftGap: Double? = nil
  ) {
    self.defaultColumnWidth = defaultColumnWidth
    self.presetColumnWidths = presetColumnWidths
    self.outerTopGap = outerTopGap
    self.outerRightGap = outerRightGap
    self.outerBottomGap = outerBottomGap
    self.outerLeftGap = outerLeftGap
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case defaultColumnWidth = "default_column_width"
    case presetColumnWidths = "preset_column_widths"
    case outerTopGap = "outer_top_gap"
    case outerRightGap = "outer_right_gap"
    case outerBottomGap = "outer_bottom_gap"
    case outerLeftGap = "outer_left_gap"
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

public enum MenuBarColumnsStyle: String, Codable, CaseIterable, Sendable {
  case bars
  case icons
}

public struct MenuBarConfig: Codable, Equatable, Sendable {
  public var enabled: Bool

  public var workspaceStyle: WorkspaceLabelStyle
  public var indicator: MenuBarIndicator
  public var inactiveStyle: MenuBarInactiveStyle
  public var equalWidth: Bool
  public var show: MenuBarDisplays
  public var columns: Bool
  public var columnsStyle: MenuBarColumnsStyle
  public var columnsAppColors: Bool
  public var columnsWidth: Double

  public init(
    enabled: Bool = true, workspaceStyle: WorkspaceLabelStyle = .name,
    indicator: MenuBarIndicator = .dot, inactiveStyle: MenuBarInactiveStyle = .filled,
    equalWidth: Bool = true, show: MenuBarDisplays = .current, columns: Bool = false,
    columnsStyle: MenuBarColumnsStyle = .bars, columnsAppColors: Bool = false, columnsWidth: Double = 60
  ) {
    self.enabled = enabled
    self.workspaceStyle = workspaceStyle
    self.indicator = indicator
    self.inactiveStyle = inactiveStyle
    self.equalWidth = equalWidth
    self.show = show
    self.columns = columns
    self.columnsStyle = columnsStyle
    self.columnsAppColors = columnsAppColors
    self.columnsWidth = columnsWidth
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case enabled
    case workspaceStyle = "workspace_style"
    case indicator
    case inactiveStyle = "inactive_style"
    case equalWidth = "equal_width"
    case show
    case columns
    case columnsStyle = "columns_style"
    case columnsAppColors = "columns_app_colors"
    case columnsWidth = "columns_width"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let d = MenuBarConfig()
    enabled = try values.decode(.enabled, default: d.enabled)
    workspaceStyle = try values.decode(.workspaceStyle, default: d.workspaceStyle)
    indicator = try values.decode(.indicator, default: d.indicator)
    inactiveStyle = try values.decode(.inactiveStyle, default: d.inactiveStyle)
    equalWidth = try values.decode(.equalWidth, default: d.equalWidth)
    show = try values.decode(.show, default: d.show)
    columns = try values.decode(.columns, default: d.columns)
    columnsStyle = try values.decode(.columnsStyle, default: d.columnsStyle)
    columnsAppColors = try values.decode(.columnsAppColors, default: d.columnsAppColors)
    // Icons need more room than bars.
    columnsWidth = try values.decode(.columnsWidth, default: columnsStyle == .icons ? 80 : d.columnsWidth)
  }
}

public struct WorkspacesConfig: Codable, Equatable, Sendable {
  public var icons: [String: String]
  public var names: [String]
  public var defaultName: String?
  public var monitors: [String: Int]
  /// Ordered display UUIDs per workspace; the first connected one hosts it.
  public var monitorIDs: [String: [String]]
  public var showNameOnSwitch: Bool

  public init(
    names: [String] = [],
    icons: [String: String] = [:],
    defaultName: String? = nil,
    monitors: [String: Int] = [:],
    monitorIDs: [String: [String]] = [:],
    showNameOnSwitch: Bool = false
  ) {
    self.showNameOnSwitch = showNameOnSwitch
    self.icons = icons
    self.names = names
    self.defaultName = defaultName ?? names.first
    self.monitors = monitors
    self.monitorIDs = monitorIDs
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case icons
    case names
    case defaultName = "default"
    case monitors
    case monitorIDs = "monitor_ids"
    case showNameOnSwitch = "show_name_on_switch"
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let d = WorkspacesConfig()
    icons = try values.decode(.icons, default: d.icons)
    names = try values.decode(.names, default: d.names)
    defaultName = try values.decode(.defaultName, default: names.first)
    monitors = try values.decode(.monitors, default: d.monitors)
    if values.contains(.monitorIDs) {
      monitorIDs = try values.decode([String: StringOrStringList].self, forKey: .monitorIDs)
        .mapValues(\.values)
    } else {
      monitorIDs = d.monitorIDs
    }
    showNameOnSwitch = try values.decode(.showNameOnSwitch, default: d.showNameOnSwitch)
  }
}

private struct StringOrStringList: Decodable {
  var values: [String]

  init(from decoder: Decoder) throws {
    if let single = try? decoder.singleValueContainer(),
      let value = try? single.decode(String.self)
    {
      values = [value]
      return
    }
    var values: [String] = []
    var container = try decoder.unkeyedContainer()
    while !container.isAtEnd {
      values.append(try container.decode(String.self))
    }
    self.values = values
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
  public var subrole: String?
  public var workspace: String?
  /// The rule applies only while this display is connected, and opens windows there unless `workspace` is set.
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
    subrole: String? = nil,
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
    self.subrole = subrole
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

  enum CodingKeys: String, CodingKey, CaseIterable {
    case appID = "app_id"
    case title
    case titleRegex = "title_regex"
    case role
    case subrole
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
    subrole = try values.decodeIfPresent(String.self, forKey: .subrole)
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

  func matches(appID actualAppID: String, title actualTitle: String, role actualRole: String?, subrole actualSubrole: String?)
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
    if let subrole, actualSubrole != subrole {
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
  /// The connected display whose rules are in effect.
  public var display: String?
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
    display: String? = nil,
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
    self.display = display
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
