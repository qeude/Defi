import DefiModel

/// The tab rail's width, and the room between it and the column's windows.
public let tabIndicatorWidth = 20.0
public let tabIndicatorSpacing = 4.0

/// What a tabbed column keeps left of its windows for its indicator, inside the column.
public let tabIndicatorReserve = tabIndicatorWidth + tabIndicatorSpacing

/// Width a column keeps beside its windows: both inner gaps, and the indicator of a tabbed one.
public func columnHorizontalGaps(_ column: Column, settings: LayoutSettings) -> Double {
  horizontalGaps(settings: settings) + (column.isTabbed ? tabIndicatorReserve : 0)
}

/// The stacks a column lays out: all its windows together, or each tab on its own.
func layoutStacks(_ column: Column) -> [[WindowID]] {
  column.isTabbed ? column.windows.map { [$0] } : [column.windows]
}

/// The windows of tabbed columns other than their selected tab: they stay parked.
public func inactiveTabWindowIDs(_ columns: [Column]) -> Set<WindowID> {
  Set(columns.filter(\.isTabbed).flatMap { column in
    column.windows.enumerated().compactMap { $0.offset == column.focusedWindow ? nil : $0.element }
  })
}

/// What the indicator of a tabbed column shows: its tabs, and which one is on screen.
public struct TabIndicator: Equatable, Sendable {
  public let tabs: [WindowID]
  public let selected: Int

  public init(tabs: [WindowID], selected: Int) {
    self.tabs = tabs
    self.selected = selected
  }

  public var selectedWindowID: WindowID { tabs[selected] }
}

/// The indicators of a workspace's tabbed columns, keyed by their selected tab.
public func tabIndicators(_ columns: [Column]) -> [WindowID: TabIndicator] {
  Dictionary(uniqueKeysWithValues: columns.compactMap { column in
    guard column.isTabbed, column.windows.indices.contains(column.focusedWindow) else { return nil }
    let indicator = TabIndicator(tabs: column.windows, selected: column.focusedWindow)
    return (indicator.selectedWindowID, indicator)
  })
}
