import Foundation

public struct Column: Equatable, Codable, Sendable {
  public var windows: [WindowID]
  public var focusedWindow: Int
  public var width: ColumnWidth
  public var preMaximizedWidth: ColumnWidth?
  /// Relative height of each stacked window, from a height command or a native resize.
  /// `nil` splits the column evenly; a window missing here takes the mean of the others.
  public var windowHeights: [WindowID: Double]?
  /// The screen edge the column stays at while the rest of the strip scrolls.
  public var pin: ColumnPin? {
    get { workspacePin ?? displayPin }
    set {
      (displayPin, workspacePin) = ColumnPin.saved(newValue)
      crampedPin = nil
    }
  }
  private var displayPin: ColumnPin?
  private var workspacePin: ColumnPin?
  /// The pin a smaller display took away, and that display's width: a wider one gives it back.
  public var crampedPin: CrampedPin?
  /// Optional so stores written before it existed still decode; nil shows every window.
  public var display: ColumnDisplay?

  private enum CodingKeys: String, CodingKey {
    case windows, focusedWindow, width, preMaximizedWidth, windowHeights, workspacePin, crampedPin, display
    case displayPin = "pin"
  }

  /// One window shows at a time, at the full column height; the others are parked.
  public var isTabbed: Bool { display == .tabbed }

  public init(
    window: WindowID,
    width: ColumnWidth,
    focusedWindow: Int = 0,
    preMaximizedWidth: ColumnWidth? = nil,
    display: ColumnDisplay? = nil
  ) {
    self.windows = [window]
    self.focusedWindow = focusedWindow
    self.width = width
    self.preMaximizedWidth = preMaximizedWidth
    self.display = display
  }

  public init(
    windows: [WindowID],
    focusedWindow: Int,
    width: ColumnWidth,
    preMaximizedWidth: ColumnWidth? = nil,
    display: ColumnDisplay? = nil
  ) {
    self.windows = windows
    self.focusedWindow = focusedWindow
    self.width = width
    self.preMaximizedWidth = preMaximizedWidth
    self.display = display
  }
}

/// How a column shows its windows: stacked one above the other, or as tabs.
public enum ColumnDisplay: String, Equatable, Codable, Sendable, CaseIterable {
  case normal
  case tabbed
}

public struct CrampedPin: Equatable, Codable, Sendable {
  public var pin: ColumnPin
  public var displayWidth: Double

  public init(pin: ColumnPin, displayWidth: Double) {
    self.pin = pin
    self.displayWidth = displayWidth
  }
}

public enum ColumnPin: String, Equatable, Codable, Sendable, CaseIterable {
  /// At the edge of the display, on every workspace.
  case left
  case right
  /// On one workspace only, just inside the display's own pinned column.
  case workspaceLeft = "workspace-left"
  case workspaceRight = "workspace-right"

  /// A session saves a workspace's pin under a key of its own: a build older than these pins refuses
  /// the whole session over a `pin` it does not know.
  public static func saved(_ pin: ColumnPin?) -> (display: ColumnPin?, workspace: ColumnPin?) {
    pin?.staysOnWorkspace == true ? (nil, pin) : (pin, nil)
  }

  /// The pins that ride the active workspace.
  public static let display: [ColumnPin] = [.left, .right]

  public var isLeft: Bool { self == .left || self == .workspaceLeft }
  public var staysOnWorkspace: Bool { self == .workspaceLeft || self == .workspaceRight }
  /// `left` or `right`, as the pin commands take it.
  public var edgeName: String { isLeft ? "left" : "right" }
}

/// The selected window a scroll target was last resolved for, and whether it
/// overflowed the screen together with the previous selection when it became selected.
public struct ScrollFocus: Equatable, Codable, Sendable {
  public var windowID: WindowID
  public var centered: Bool
  /// `true` after `center-column`, until selection leaves the column. Never `false`:
  /// optional so stores written before it existed still decode.
  public var pinned: Bool?
  /// `true` where an unsnapped swipe left the strip, until selection leaves the column:
  /// the strip stays put while the column is in view. Never `false`, like `pinned`.
  public var free: Bool?
  /// Where `center-column` or `center-visible-columns` left the strip. The strip rests there while the
  /// selected column is fully in view; a selected column outside it drops the offset.
  public var heldOffset: Double?

  public init(
    windowID: WindowID, centered: Bool, pinned: Bool? = nil, free: Bool? = nil,
    heldOffset: Double? = nil
  ) {
    self.windowID = windowID
    self.centered = centered
    self.pinned = pinned
    self.free = free
    self.heldOffset = heldOffset
  }
}

public struct Workspace: Equatable, Codable, Sendable {
  public let id: WorkspaceID
  public var kind: WorkspaceKind
  public var name: String?
  public var affinity: MonitorID?
  public var affinityPosition: Int
  public var columns: [Column]
  public var floatingWindows: [WindowID]
  public var focusedFloatingWindow: Int
  public var focusedLayer: WindowFocusLayer
  public var focusedColumn: Int
  public var scrollOffset: Double
  public var targetScrollOffset: Double
  public var scrollFocus: ScrollFocus? = nil
  /// Closing `opened` before the selection leaves it selects `previous` again.
  public var focusReturn: FocusReturn? = nil
  /// Scratchpad windows parked while the scratchpad is hidden; the shown ones are floating
  /// windows. Optional so stores written before it existed still decode.
  public var scratchpadWindows: [WindowID]? = nil

  public init(
    id: WorkspaceID,
    kind: WorkspaceKind = .named,
    name: String? = nil,
    affinity: MonitorID? = nil,
    affinityPosition: Int = 0,
    columns: [Column] = [],
    floatingWindows: [WindowID] = [],
    focusedFloatingWindow: Int = 0,
    focusedLayer: WindowFocusLayer = .tiled,
    focusedColumn: Int = 0,
    scrollOffset: Double = 0,
    targetScrollOffset: Double = 0
  ) {
    self.id = id
    self.kind = kind
    self.name = name ?? (kind == .named ? id.rawValue : nil)
    self.affinity = affinity
    self.affinityPosition = affinityPosition
    self.columns = columns
    self.floatingWindows = floatingWindows
    self.focusedFloatingWindow = focusedFloatingWindow
    self.focusedLayer = focusedLayer
    self.focusedColumn = focusedColumn
    self.scrollOffset = scrollOffset
    self.targetScrollOffset = targetScrollOffset
  }

  public var isEmpty: Bool {
    columns.isEmpty && floatingWindows.isEmpty
  }

}

extension Workspace {
  public var focusedFloatingWindowID: WindowID? {
    floatingWindows.indices.contains(focusedFloatingWindow)
      ? floatingWindows[focusedFloatingWindow] : nil
  }

  public var focusedTiledWindowID: WindowID? {
    guard columns.indices.contains(focusedColumn) else { return nil }
    let column = columns[focusedColumn]
    return column.windows.indices.contains(column.focusedWindow)
      ? column.windows[column.focusedWindow] : nil
  }

  public var selectedWindowID: WindowID? {
    // A floating layer whose index no longer resolves falls back to the tiled selection, so a
    // stale index never drops focus from a snapshot or a fullscreen reconciliation.
    focusedLayer == .floating ? (focusedFloatingWindowID ?? focusedTiledWindowID) : focusedTiledWindowID
  }
}

public struct FocusReturn: Equatable, Codable, Sendable {
  public var opened: WindowID
  public var previous: WindowID

  public init(opened: WindowID, previous: WindowID) {
    self.opened = opened
    self.previous = previous
  }
}

public enum WorkspaceKind: String, Equatable, Codable, Sendable {
  case named
  case ordinary
  case trailing
}

public enum WindowFocusLayer: String, Equatable, Codable, Sendable {
  case tiled
  case floating
}
