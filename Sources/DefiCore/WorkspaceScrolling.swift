import DefiModel

public func focusedColumnLeftScrollOffset(
  workspace: Workspace,
  viewport: Rect = Rect(x: 0, y: 0, width: 1_000, height: 1),
  windows: [Window] = [],
  settings: LayoutSettings = LayoutSettings()
) -> Double {
  let windowsByID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
  let widths = columnWidthsInViewports(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings
  )
  let totalWidth = widths.reduce(0, +)
  // A pinned column has no place in the strip, which stays where it is heading.
  let focusedLeft = pinnedColumnIndices(workspace.columns).values.contains(workspace.focusedColumn)
    ? workspace.targetScrollOffset : widths.prefix(workspace.focusedColumn).reduce(0, +)
  return min(max(focusedLeft, 0), max(totalWidth - 1, 0))
}

public func focusedColumnTargetScrollOffset(
  workspace: Workspace,
  viewport: Rect = Rect(x: 0, y: 0, width: 1_000, height: 1),
  windows: [Window] = [],
  settings: LayoutSettings
) -> Double {
  focusedColumnScrollTarget(
    workspace: workspace,
    viewport: viewport,
    windows: windows,
    settings: settings
  ).offset
}

/// The target scroll offset and the scroll focus to record with it. On-overflow
/// decides once, when the selected window changes, so later recomputation keeps
/// that decision.
public func focusedColumnScrollTarget(
  workspace: Workspace,
  viewport: Rect = Rect(x: 0, y: 0, width: 1_000, height: 1),
  windows: [Window] = [],
  settings: LayoutSettings
) -> (offset: Double, focus: ScrollFocus?) {
  focusedColumnScrollTarget(
    workspace: workspace,
    strip: StripMeasures(workspace.columns, viewport: viewport, windows: windows, settings: settings),
    settings: settings)
}

/// What the scroll policy reads of the columns, whichever is selected: a gesture measures
/// them once for all its resting places.
private struct StripMeasures {
  /// In strip widths.
  let widths: [Double]
  /// Where each column starts, then where the last one ends.
  let lefts: [Double]
  let pinned: Set<Int>
  let desktopOffset: Double?

  init(_ columns: [Column], viewport: Rect, windows: [Window], settings: LayoutSettings) {
    widths = columnWidthsInViewports(
      columns, viewport: viewport,
      windowsByID: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) }), settings: settings)
    var lefts = [0.0]
    lefts.reserveCapacity(widths.count + 1)
    for width in widths { lefts.append(lefts[lefts.count - 1] + width) }
    self.lefts = lefts
    pinned = Set(pinnedColumnIndices(columns).values)
    if settings.scrollPastLastColumn, pinned.isEmpty, !columns.isEmpty {
      let strip = stripViewport(viewport, settings: settings)
      desktopOffset = lefts[columns.count] + max(strip.x - viewport.x, 0) / strip.width
    } else {
      desktopOffset = nil
    }
  }
}

private func focusedColumnScrollTarget(
  workspace: Workspace,
  strip: StripMeasures,
  settings: LayoutSettings
) -> (offset: Double, focus: ScrollFocus?) {
  let selectedColumn = workspace.columns.indices.contains(workspace.focusedColumn)
    ? workspace.columns[workspace.focusedColumn] : nil
  let selectedWindowID = selectedColumn.flatMap {
    $0.windows.indices.contains($0.focusedWindow) ? $0.windows[$0.focusedWindow] : nil
  }
  if workspace.isPastLastColumn, let offset = strip.desktopOffset {
    return (offset, workspace.scrollFocus)
  }
  let recordedFocus = workspace.scrollFocus
  let widths = strip.widths
  let left = { (index: Int) in strip.lefts[min(index, widths.count)] }
  let maxContentScroll = max(left(widths.count) - 1, 0)
  let pinnedColumns = strip.pinned
  // A pinned column is always in view, so selecting it leaves the strip where it is heading.
  if pinnedColumns.contains(workspace.focusedColumn) {
    return (
      recordedFocus?.heldOffset ?? min(max(workspace.targetScrollOffset, 0), maxContentScroll), recordedFocus)
  }
  let focusedLeft = left(workspace.focusedColumn)
  let focusedWidth =
    widths.indices.contains(workspace.focusedColumn) ? widths[workspace.focusedColumn] : 0
  let focusedRight = focusedLeft + focusedWidth
  let minimumScroll = max(focusedRight - 1, 0)
  let maximumScroll = min(focusedLeft, maxContentScroll)
  let centered = min(
    max(focusedLeft + focusedWidth / 2 - 0.5, minimumScroll),
    maximumScroll
  )
  let revealed =
    minimumScroll > maximumScroll
    ? maximumScroll
    : min(max(workspace.scrollOffset, minimumScroll), maximumScroll)

  // The on-overflow decision is recorded in every mode, so switching modes keeps it.
  let overflows: Bool
  if let recordedFocus, recordedFocus.windowID == selectedWindowID {
    overflows = recordedFocus.centered
  } else if let previousWindowID = recordedFocus?.windowID,
    let previous = workspace.columns.firstIndex(where: {
      $0.windows.contains(previousWindowID)
    })
  {
    // Column slots include their gaps, so slots spanning exactly one viewport fit.
    let span =
      max(left(previous) + widths[previous], focusedRight)
      - min(left(previous), focusedLeft)
    overflows = span > 1 + 1e-9
  } else {
    overflows = false
  }
  // A pin belongs to its column, so selecting another column drops it.
  let pinned =
    recordedFocus.map { $0.pinned == true && selectedColumn?.windows.contains($0.windowID) == true }
    ?? false
  let free =
    recordedFocus.map { $0.free == true && selectedColumn?.windows.contains($0.windowID) == true }
    ?? false
  // A centered column hands its offset on: the next selection keeps it while fully in view.
  let handsOn = recordedFocus?.pinned != true || settings.centerFocusedColumn != .always
  let held = pinned || !handsOn ? nil : recordedFocus.flatMap { recorded in
    recorded.heldOffset.flatMap { held in
      if selectedColumn?.windows.contains(recorded.windowID) == true {
        // Width changes may move the strip only as far as keeps the column in view.
        return min(max(held, focusedRight - 1), focusedLeft)
      }
      // Another selected column keeps the strip while it is fully in view.
      let inView = selectedColumn != nil
        && focusedLeft >= held - 1e-9 && focusedRight <= held + 1 + 1e-9
      return inView ? held : nil
    }
  }
  // Exact centering may leave edge space; an oversized column stays left-aligned.
  let exactCenter =
    widths.indices.contains(workspace.focusedColumn) && focusedWidth <= 1 + 1e-9
    ? focusedLeft + focusedWidth / 2 - 0.5 : focusedLeft
  var offset: Double
  if let held {
    offset = held
  } else if free {
    offset = revealed
  } else if pinned || settings.centerFocusedColumn == .always
    || (settings.alwaysCenterSingleColumn && workspace.columns.count - pinnedColumns.count == 1)
  {
    offset = exactCenter
  } else if settings.centerFocusedColumn == .onOverflow, overflows {
    offset = centered
  } else {
    offset = revealed
  }

  return (
    offset,
    selectedWindowID.map {
      ScrollFocus(
        windowID: $0, centered: overflows, pinned: pinned ? true : nil, free: free ? true : nil,
        // Not read back from the target: commands repair that without the display's size.
        heldOffset: pinned || held != nil ? offset : nil)
    }
  )
}

/// The width, in strip widths, that gives the selected column the space the other fully
/// visible columns leave free, and the offset that keeps those columns in view: the first
/// stays put and the ones after the selected column slide right by its growth.
/// A verified `maximumWidth` caps it. Nil when the selected column is not fully in view
/// or it would grow less than a point.
public func focusedColumnAvailableWidth(
  workspace: Workspace,
  viewport: Rect,
  windows: [Window] = [],
  settings: LayoutSettings,
  maximumWidth: Double? = nil
) -> (width: Double, offset: Double)? {
  let pinned = Set(pinnedColumnIndices(workspace.columns).values)
  guard workspace.columns.indices.contains(workspace.focusedColumn),
    !pinned.contains(workspace.focusedColumn)
  else { return nil }
  let windowsByID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
  let widths = columnWidthsInViewports(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let point = 1 / stripViewport(
    scrollingViewport(workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings),
    settings: settings).width
  let lefts = widths.indices.map { widths.prefix($0).reduce(0, +) }
  // Where the strip is heading, so a resize right after navigation sees the new view.
  let start = workspace.targetScrollOffset
  let visible = widths.indices.filter {
    !pinned.contains($0)
      && lefts[$0] >= start - point && lefts[$0] + widths[$0] <= start + 1 + point
  }
  guard visible.contains(workspace.focusedColumn), let first = visible.first else { return nil }
  let current = widths[workspace.focusedColumn]
  let width = min(current + 1 - visible.map { widths[$0] }.reduce(0, +), maximumWidth ?? 1)
  guard width >= current + point else { return nil }
  return (width, lefts[first])
}

/// Where `center-visible-columns` scrolls: the columns fully in view at the target
/// offset, centered together as one group. Nil when the mode already centers the focused
/// column, when the focused column is not fully in view, when the group fills the screen,
/// or when it is already centered.
public func visibleColumnsCenteredOffset(
  workspace: Workspace,
  viewport: Rect = Rect(x: 0, y: 0, width: 1_000, height: 1),
  windows: [Window] = [],
  settings: LayoutSettings
) -> Double? {
  let offset = workspace.targetScrollOffset
  let pinned = Set(pinnedColumnIndices(workspace.columns).values)
  guard settings.centerFocusedColumn != .always,
    !(settings.alwaysCenterSingleColumn && workspace.columns.count - pinned.count <= 1),
    !pinned.contains(workspace.focusedColumn)
  else { return nil }
  let widths = columnWidthsInViewports(
    workspace.columns, viewport: viewport,
    windowsByID: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) }), settings: settings
  )
  let lefts = widths.indices.map { widths.prefix($0).reduce(0, +) }
  // Column slots include their gaps, so a slot spanning exactly the screen is in view.
  let inView = widths.indices.filter {
    !pinned.contains($0) && lefts[$0] >= offset - 1e-9 && lefts[$0] + widths[$0] <= offset + 1 + 1e-9
  }
  guard inView.contains(workspace.focusedColumn), let first = inView.first, let last = inView.last
  else { return nil }
  let left = lefts[first]
  let right = lefts[last] + widths[last]
  guard right - left < 1 - 1e-9 else { return nil }
  let centered = (left + right) / 2 - 0.5
  return abs(centered - offset) > 1e-9 ? centered : nil
}

#if DEBUG
/// Lets a test count how often column widths are computed.
enum ColumnWidthProbe {
  @TaskLocal static var onCompute: (@Sendable () -> Void)?
}
#endif

/// Column widths in scrolling strip widths. Pinned columns take no room in the strip.
func columnWidthsInViewports(
  _ columns: [Column],
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> [Double] {
  #if DEBUG
  ColumnWidthProbe.onCompute?()
  #endif
  let pinned = Set(pinnedColumnIndices(columns).values)
  let stripWidth = scrollingStripWidth(
    columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  var widths = scrollingColumnWidths(
    columns, viewport: viewport, windowsByID: windowsByID, settings: settings
  ).makeIterator()
  return columns.indices.map { pinned.contains($0) ? 0 : widths.next()! / stripWidth }
}

/// The scroll offset one column takes, as `removeWindow` measures the one it removes.
public func columnViewportWidth(
  at index: Int, in columns: [Column], viewport: Rect, windowsByID: [WindowID: Window], settings: LayoutSettings
) -> Double {
  columnWidthsInViewports(columns, viewport: viewport, windowsByID: windowsByID, settings: settings)[index]
}

public func repairWorkspaceScroll(
  _ workspace: inout Workspace,
  settings: LayoutSettings
) {
  workspace.targetScrollOffset = focusedColumnTargetScrollOffset(
    workspace: workspace,
    settings: settings
  )
}


/// Where a scroll gesture released at `projected` settles: on the column whose resting
/// place lies nearest, each placed as key presses stepping to it from the view before the
/// gesture (`rest`) would place it under the centring policy. A flick reaches the next
/// resting place at most. Offsets are in strip widths.
public func scrollGestureSnap(
  workspace: Workspace,
  viewport: Rect,
  windows: [Window] = [],
  settings: LayoutSettings,
  rest: Double,
  current: Double,
  projected: Double
) -> (column: Int, offset: Double, focus: ScrollFocus?)? {
  ScrollGestureSnapRests(workspace: workspace, viewport: viewport, windows: windows, settings: settings, rest: rest)?
    .snap(current: current, projected: projected)
}

/// The resting places a snapping scroll gesture chooses from. They depend only on the view
/// before the gesture, so a gesture reads them once and each of its frames then finds where
/// a release would land by bisection.
public struct ScrollGestureSnapRests: Sendable {
  /// By column.
  private let rests: [(column: Int, offset: Double, focus: ScrollFocus?)]
  /// The same, by offset then column.
  private let byOffset: [(offset: Double, column: Int)]
  private let focusedColumn: Int
  private let rest: Double

  public init?(workspace: Workspace, viewport: Rect, windows: [Window] = [], settings: LayoutSettings, rest: Double) {
    // Each column as successive key presses from the selected one would leave it. Starting
    // from the released view instead would leave any column already fully in view where the
    // fingers stopped, half-cut neighbours included.
    guard workspace.columns.indices.contains(workspace.focusedColumn) else { return nil }
    let strip = StripMeasures(workspace.columns, viewport: viewport, windows: windows, settings: settings)
    let pinned = strip.pinned
    var rests: [(column: Int, offset: Double, focus: ScrollFocus?)] = []
    for direction in [-1, 1] {
      var stepped = workspace
      if stepped.isPastLastColumn { stepped.scrollFocus = nil }
      stepped.focusedLayer = .tiled
      stepped.scrollOffset = rest
      var column = workspace.focusedColumn
      if direction == 1, !pinned.contains(column) {
        let target = focusedColumnScrollTarget(workspace: stepped, strip: strip, settings: settings)
        rests.append((column, target.offset, target.focus))
      }
      while workspace.columns.indices.contains(column + direction) {
        column += direction
        stepped.focusedColumn = column
        guard !pinned.contains(column) else { continue }
        let target = focusedColumnScrollTarget(workspace: stepped, strip: strip, settings: settings)
        stepped.scrollOffset = target.offset
        stepped.scrollFocus = target.focus
        rests.append((column, target.offset, target.focus))
      }
    }
    guard !rests.isEmpty else { return nil }
    rests.sort { $0.column < $1.column }
    if let offset = strip.desktopOffset, let anchor = rests.last?.focus?.windowID {
      rests.append((workspace.columns.count - 1, offset, ScrollFocus(windowID: anchor, centered: false, pastEnd: true)))
    }
    self.rests = rests
    byOffset = rests.map {
      ($0.offset, $0.focus?.pastEnd == true ? workspace.columns.count : $0.column)
    }.sorted { ($0.offset, $0.column) < ($1.offset, $1.column) }
    focusedColumn = workspace.focusedColumn
    self.rest = rest
  }

  public func snap(current: Double, projected: Double) -> (column: Int, offset: Double, focus: ScrollFocus?)? {
    let offsets = byOffset.map(\.offset)
    // A flick carries to the next resting place at most, never several columns at once:
    // macOS's accelerated scroll speeds would otherwise make the landing hard to predict.
    let forward = projected >= current
    let limit = forward
      ? offsets.first { $0 > current + 1e-6 } ?? offsets.last
      : offsets.last { $0 < current - 1e-6 } ?? offsets.first
    let projected = limit.map { forward ? min(projected, $0) : max(projected, $0) } ?? projected
    guard let nearest = rests.min(by: { abs($0.offset - projected) < abs($1.offset - projected) - 1e-9 })
    else { return nil }
    // Columns resting at the same place are all in view there: as in Niri, the furthest in the
    // gesture's direction takes focus, even when the strip springs back. A gesture that has not
    // moved keeps the selection.
    let tied = rests.filter { abs($0.offset - nearest.offset) < 1e-6 }
    let chosen: (column: Int, offset: Double, focus: ScrollFocus?)?
    if abs(projected - current) > 1e-6 {
      chosen = forward ? tied.last : tied.first
    } else if abs(current - rest) > 1e-6 {
      chosen = current > rest ? tied.last : tied.first
    } else {
      chosen = tied.first { $0.column == focusedColumn } ?? tied.first
    }
    guard let chosen else { return nil }
    return (chosen.column, chosen.offset, chosen.focus)
  }

  /// The haptic stop at `current`, without allocating per frame. The desktop is stop `columns.count`.
  public func landing(current: Double) -> Int {
    // The first resting place at or past `current`, and the one before it.
    var low = 0, high = byOffset.count
    while low < high {
      let middle = (low + high) / 2
      if byOffset[middle].offset < current { low = middle + 1 } else { high = middle }
    }
    let after = min(low, byOffset.count - 1), before = max(low - 1, 0)
    let pick = abs(byOffset[before].offset - current) <= abs(byOffset[after].offset - current) + 1e-9 ? before : after
    let target = byOffset[pick].offset
    var first = pick
    while first > 0, abs(byOffset[first - 1].offset - target) < 1e-6 { first -= 1 }
    var lowest = Int.max, highest = Int.min, keepsFocus = false
    var index = first
    while index < byOffset.count, abs(byOffset[index].offset - target) < 1e-6 {
      let column = byOffset[index].column
      lowest = min(lowest, column); highest = max(highest, column)
      keepsFocus = keepsFocus || column == focusedColumn
      index += 1
    }
    // Past the last resting place, the release is held back to it, moving forward.
    if target < current - 1e-6, byOffset[byOffset.count - 1].offset <= current + 1e-6 { return highest }
    if abs(current - rest) > 1e-6 { return current > rest ? highest : lowest }
    return keepsFocus ? focusedColumn : lowest
  }
}

/// Where an unsnapped scroll gesture released at `projected` rests: there, within the strip,
/// with focus on the column fully in view nearest the middle, the one further in the
/// gesture's direction (from `current`) on a tie. When none is fully in view, the strip
/// slides just enough to show the nearest one. Offsets are in strip widths.
public func scrollGestureFreeRest(
  workspace: Workspace,
  viewport: Rect,
  windows: [Window] = [],
  settings: LayoutSettings,
  current: Double,
  projected: Double
) -> (column: Int, offset: Double, focus: ScrollFocus?)? {
  ScrollGestureFreeRests(workspace: workspace, viewport: viewport, windows: windows, settings: settings)?
    .rest(current: current, projected: projected)
}

/// What an unsnapped scroll gesture rests against, read once per gesture: where each column
/// is fully in view and where its middle lies.
public struct ScrollGestureFreeRests: Sendable {
  private let workspace: Workspace
  /// Each column's middle, in strip widths from the strip's start.
  private let middles: [Double]
  private let extents: [ClosedRange<Double>]
  private let pinned: Set<Int>
  private let range: ClosedRange<Double>
  private let desktopOffset: Double?

  public init?(workspace: Workspace, viewport: Rect, windows: [Window] = [], settings: LayoutSettings) {
    // Where each column is fully in view, whatever the centring policy.
    var revealing = settings
    revealing.centerFocusedColumn = .never
    revealing.alwaysCenterSingleColumn = false
    let strip = StripMeasures(workspace.columns, viewport: viewport, windows: windows, settings: revealing)
    let extents = scrollGestureExtents(workspace: workspace, strip: strip, settings: revealing)
    desktopOffset = strip.desktopOffset
    guard let lowest = extents.map(\.lowerBound).min(), let highest = extents.map(\.upperBound).max()
    else { return nil }
    self.workspace = workspace
    self.extents = extents
    range = lowest...highest
    var left = 0.0
    middles = strip.widths.map { width in
      defer { left += width }
      return left + width / 2
    }
    pinned = strip.pinned
  }

  /// The haptic stop after the last column is distinct from the column that anchors it.
  public func landing(current: Double, projected: Double) -> Int? {
    if let desktopOffset, projected > (range.upperBound + desktopOffset) / 2 {
      return workspace.columns.count
    }
    return column(current: current, projected: projected)
  }

  public func column(current: Double, projected: Double) -> Int? {
    let wanted = min(max(projected, range.lowerBound), range.upperBound)
    let forward = projected >= current
    func distance(_ column: Int) -> (Double, Double, Int) {
      (max(extents[column].lowerBound - wanted, wanted - extents[column].upperBound, 0),
        abs(middles[column] - (wanted + 0.5)), forward ? -column : column)
    }
    var best: (column: Int, distance: (Double, Double, Int))?
    for column in workspace.columns.indices where !pinned.contains(column) {
      let candidate = distance(column)
      if best.map({ candidate < $0.distance }) ?? true { best = (column, candidate) }
    }
    return best?.column
  }

  public func rest(current: Double, projected: Double) -> (column: Int, offset: Double, focus: ScrollFocus?)? {
    guard let column = landing(current: current, projected: projected) else { return nil }
    if column == workspace.columns.count {
      guard let desktopOffset, let last = workspace.columns.last,
        last.windows.indices.contains(last.focusedWindow) else { return nil }
      let focus = ScrollFocus(windowID: last.windows[last.focusedWindow], centered: false, pastEnd: true)
      return (column - 1, desktopOffset, focus)
    }
    let wanted = min(max(projected, range.lowerBound), range.upperBound)
    let extent = extents[column]
    let rows = workspace.columns[column]
    let windowID = rows.windows.indices.contains(rows.focusedWindow) ? rows.windows[rows.focusedWindow] : nil
    let offset = min(max(wanted, extent.lowerBound), extent.upperBound)
    return (column, offset, windowID.map { ScrollFocus(windowID: $0, centered: false, free: true) })
  }
}

/// Dragging needs a real column under the pointer. Only a swipe can rest beyond the strip.
public func scrollGestureBounds(
  workspace: Workspace, viewport: Rect, windows: [Window], settings: LayoutSettings
) -> ClosedRange<Double>? {
  let strip = StripMeasures(workspace.columns, viewport: viewport, windows: windows, settings: settings)
  let extents = scrollGestureExtents(workspace: workspace, strip: strip, settings: settings)
  guard let low = extents.map(\.lowerBound).min(), let high = extents.map(\.upperBound).max() else { return nil }
  return low...(strip.desktopOffset ?? high)
}

/// Each column's resting offsets: the focus policy pushed from the right, then from the
/// left. The column is fully in view anywhere between them.
public func scrollGestureExtents(
  workspace: Workspace,
  viewport: Rect,
  windows: [Window] = [],
  settings: LayoutSettings
) -> [ClosedRange<Double>] {
  let strip = StripMeasures(workspace.columns, viewport: viewport, windows: windows, settings: settings)
  return scrollGestureExtents(workspace: workspace, strip: strip, settings: settings)
}

private func scrollGestureExtents(
  workspace: Workspace, strip: StripMeasures, settings: LayoutSettings
) -> [ClosedRange<Double>] {
  return workspace.columns.indices.map { column in
    var candidate = workspace
    candidate.focusedColumn = column
    candidate.focusedLayer = .tiled
    candidate.scrollFocus = nil
    let offsets = [-1e9, 1e9].map { start in
      candidate.scrollOffset = start
      return focusedColumnScrollTarget(workspace: candidate, strip: strip, settings: settings).offset
    }
    return min(offsets[0], offsets[1])...max(offsets[0], offsets[1])
  }
}

/// A rubber band: past `bounds`, travel meets growing resistance and never exceeds
/// `dimension`. macOS's stiffness by default.
public func rubberBanded(
  _ value: Double, bounds: ClosedRange<Double>, dimension: Double, stiffness: Double = 0.55
) -> Double {
  func resist(_ overshoot: Double) -> Double {
    (1 - 1 / (overshoot * stiffness / dimension + 1)) * dimension
  }
  if value < bounds.lowerBound { return bounds.lowerBound - resist(bounds.lowerBound - value) }
  if value > bounds.upperBound { return bounds.upperBound + resist(value - bounds.upperBound) }
  return value
}
