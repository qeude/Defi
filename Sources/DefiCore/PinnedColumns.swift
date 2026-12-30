import DefiModel

/// The pinned columns, keyed by their edge: the first column that claims each. A later claim
/// stays in the strip until `normalizeColumnPins` clears it.
public func pinnedColumnIndices(_ columns: [Column]) -> [ColumnPin: Int] {
  var pins: [ColumnPin: Int] = [:]
  for (index, column) in columns.enumerated() {
    if let pin = column.pin, pins[pin] == nil { pins[pin] = index }
  }
  return pins
}

/// Removes the pinned columns, left then right, keeping the focused column where it is when possible.
public func removePinnedColumns(from workspace: inout Workspace) -> [Column] {
  ColumnPin.allCases.compactMap { removePinnedColumn($0, from: &workspace) }
}

/// Removes the column pinned to `edge`, keeping the focused column where it is when possible.
public func removePinnedColumn(_ edge: ColumnPin, from workspace: inout Workspace) -> Column? {
  guard let index = pinnedColumnIndices(workspace.columns)[edge] else { return nil }
  let column = workspace.columns.remove(at: index)
  if workspace.focusedColumn > index { workspace.focusedColumn -= 1 }
  workspace.focusedColumn = min(workspace.focusedColumn, max(workspace.columns.count - 1, 0))
  return column
}

/// Adds a pinned column at its edge, keeping the focused column, and settles the strip
/// beside it at once.
public func insertPinnedColumn(
  _ column: Column,
  into workspace: inout Workspace,
  settings: LayoutSettings
) {
  if column.pin == .left {
    workspace.columns.insert(column, at: 0)
    if workspace.columns.count > 1 { workspace.focusedColumn += 1 }
  } else {
    workspace.columns.append(column)
  }
  repairWorkspaceScroll(&workspace, settings: settings)
  workspace.scrollOffset = workspace.targetScrollOffset
}

/// The windows of the pinned columns, which stay put while the strip scrolls.
public func pinnedWindowIDs(_ columns: [Column]) -> Set<WindowID> {
  Set(pinnedColumnIndices(columns).values.flatMap { columns[$0].windows })
}

/// The widest a pinned column of `columns` gets, in whole-strip widths, so the strip keeps
/// room to scroll: half alone, a third when both edges have one.
public func maximumPinnedColumnFraction(in columns: [Column]) -> Double {
  pinnedColumnIndices(columns).count > 1 ? 1.0 / 3 : 0.5
}

/// Each pinned column's width, gaps included. A pinned column resolves its width against the
/// whole strip, up to `maximumPinnedColumnFraction(in:)`; the scrolling columns share what it leaves.
func pinnedColumnWidths(
  _ columns: [Column],
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> [ColumnPin: Double] {
  let limit = stripViewport(viewport, settings: settings).width * maximumPinnedColumnFraction(in: columns)
  return pinnedColumnIndices(columns).mapValues {
    min(
      columnLayoutWidths(
        [columns[$0]], viewport: viewport, windowsByID: windowsByID, settings: settings)[0],
      max(limit, minimumSlotWidth(columns[$0], windowsByID: windowsByID, settings: settings)))
  }
}

/// The widest slot a column gets beside pinned ones, gaps included: its own limit when it is
/// pinned, else the room they leave. Nil without a pinned column.
public func columnWidthLimit(
  _ index: Int,
  in columns: [Column],
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> Double? {
  let pins = pinnedColumnIndices(columns)
  guard !pins.isEmpty else { return nil }
  let limit = pins.values.contains(index)
    ? stripViewport(viewport, settings: settings).width * maximumPinnedColumnFraction(in: columns)
    : scrollingStripWidth(columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  return max(limit, minimumSlotWidth(columns[index], windowsByID: windowsByID, settings: settings))
}

/// The part of `viewport` the scrolling columns keep beside the pinned ones. Their
/// fractions and the scroll offset count in its strip.
public func scrollingViewport(
  _ columns: [Column],
  viewport: Rect,
  windowsByID: [WindowID: Window] = [:],
  settings: LayoutSettings
) -> Rect {
  let widths = pinnedColumnWidths(
    columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let left = widths[.left] ?? 0
  var scrolling = viewport
  scrolling.x += left
  scrolling.width = max(viewport.width - left - (widths[.right] ?? 0), 1)
  return scrolling
}

/// The width of the strip the columns scroll in, in which scroll offsets count.
public func scrollingStripWidth(
  _ columns: [Column],
  viewport: Rect,
  windowsByID: [WindowID: Window] = [:],
  settings: LayoutSettings
) -> Double {
  stripViewport(
    scrollingViewport(columns, viewport: viewport, windowsByID: windowsByID, settings: settings),
    settings: settings
  ).width
}

/// Each column's slot, gaps included, at the workspace's scroll offset: a pinned column at
/// its edge of the whole strip, the others scrolling beside it.
public func columnSlots(
  _ workspace: Workspace,
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> [(x: Double, width: Double)] {
  let pins = pinnedColumnIndices(workspace.columns)
  let pinnedWidths = pinnedColumnWidths(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  var stripWidths = scrollingColumnWidths(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings
  ).makeIterator()
  let wholeStrip = stripViewport(viewport, settings: settings)
  let strip = stripViewport(
    scrollingViewport(workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings),
    settings: settings)
  var stripX = strip.x - workspace.scrollOffset * strip.width
  return workspace.columns.indices.map { index in
    if pins[.left] == index, let width = pinnedWidths[.left] { return (wholeStrip.x, width) }
    if pins[.right] == index, let width = pinnedWidths[.right] {
      return (wholeStrip.x + wholeStrip.width - width, width)
    }
    let width = stripWidths.next()!
    defer { stripX += width }
    return (stripX, width)
  }
}

/// The scrolling columns' widths in points, gaps included: their fractions count in the whole
/// strip, as without a pin, and none grows past the room the pinned columns leave.
func scrollingColumnWidths(
  _ columns: [Column],
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> [Double] {
  let pinned = Set(pinnedColumnIndices(columns).values)
  // Without a pin no column is capped: a wider column scrolls as on main.
  guard !pinned.isEmpty else {
    return columnLayoutWidths(columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  }
  let room = scrollingStripWidth(columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let strip = columns.indices.filter { !pinned.contains($0) }.map { columns[$0] }
  return zip(strip, columnLayoutWidths(strip, viewport: viewport, windowsByID: windowsByID, settings: settings))
    .map { min($1, max(room, minimumSlotWidth($0, windowsByID: windowsByID, settings: settings))) }
}

/// The narrowest slot a column's windows accept, gaps included: a cap never goes below it,
/// or the window would overflow its slot onto its neighbour.
private func minimumSlotWidth(
  _ column: Column, windowsByID: [WindowID: Window], settings: LayoutSettings
) -> Double {
  column.windows.compactMap { windowsByID[$0]?.minimumTiledWidth }.max()
    .map { $0 + columnHorizontalGaps(column, settings: settings) } ?? 0
}

/// Moves each pinned column to its end of the columns and returns any other claim to the
/// strip, keeping the focused column.
public func normalizeColumnPins(_ workspace: inout Workspace) {
  let pins = pinnedColumnIndices(workspace.columns)
  let order =
    (pins[.left].map { [$0] } ?? [])
    + workspace.columns.indices.filter { !pins.values.contains($0) }
    + (pins[.right].map { [$0] } ?? [])
  let pinned = Set(pins.values)
  guard order != Array(workspace.columns.indices)
    || workspace.columns.indices.contains(where: {
      workspace.columns[$0].pin != nil && !pinned.contains($0)
    })
  else { return }
  workspace.columns = order.map {
    var column = workspace.columns[$0]
    if !pinned.contains($0) { column.pin = nil }
    return column
  }
  workspace.focusedColumn = order.firstIndex(of: workspace.focusedColumn) ?? 0
}

/// Pins the focused column to `edge`, or returns it to the strip when it is already there.
/// A column already at that edge takes the focused column's place, in the strip or at the
/// other edge; the column pinned to the other edge stays. An
/// unpinned column returns at the edge of the view it was pinned to. The strip keeps
/// its first visible column in place.
public func togglePinnedColumn(
  _ edge: ColumnPin,
  in workspace: inout Workspace,
  viewport: Rect = Rect(x: 0, y: 0, width: 1_000, height: 1),
  windows: [Window] = [],
  settings: LayoutSettings
) throws {
  guard workspace.columns.indices.contains(workspace.focusedColumn) else {
    throw LayoutError.emptyWorkspace
  }
  normalizeColumnPins(&workspace)
  let windowsByID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
  let visible = visibleStripColumns(workspace, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let pins = pinnedColumnIndices(workspace.columns)
  var slots: [ColumnPin: Column] = pins.mapValues { workspace.columns[$0] }
  var strip = workspace.columns.indices.filter { !pins.values.contains($0) }.map { workspace.columns[$0] }
  // Strip positions of the first and last visible columns.
  let firstVisible = visible.map { visible in strip.firstIndex { $0 == workspace.columns[visible.first] }! }
  let lastVisible = visible.map { visible in strip.firstIndex { $0 == workspace.columns[visible.last] }! }
  var anchor = firstVisible ?? 0
  func insert(_ column: Column, at index: Int) {
    var column = column
    column.pin = nil
    strip.insert(column, at: index)
    if index < anchor { anchor += 1 }
  }
  func returnToStrip(_ column: Column, from pin: ColumnPin) {
    insert(column, at: pin == .left ? anchor : min((lastVisible ?? strip.count - 1) + 1, strip.count))
  }

  var focused = workspace.columns[workspace.focusedColumn]
  if let pin = focused.pin {
    slots[pin] = nil
    if pin == edge {
      returnToStrip(focused, from: pin)
    } else {
      focused.pin = edge
      if var occupant = slots[edge] {
        occupant.pin = pin
        slots[pin] = occupant
      }
      slots[edge] = focused
    }
  } else {
    let position = strip.firstIndex(of: focused)!
    strip.remove(at: position)
    if position < anchor { anchor -= 1 }
    if let occupant = slots[edge] { insert(occupant, at: position) }
    focused.pin = edge
    slots[edge] = focused
  }

  let focusedWindows = focused.windows
  workspace.columns = (slots[.left].map { [$0] } ?? []) + strip + (slots[.right].map { [$0] } ?? [])
  workspace.focusedColumn = workspace.columns.firstIndex { $0.windows == focusedWindows } ?? 0
  let widths = columnWidthsInViewports(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let anchorLeft = strip.indices.contains(anchor)
    ? widths.prefix(workspace.columns.firstIndex(of: strip[anchor])!).reduce(0, +) : 0
  let offset = min(anchorLeft, max(widths.reduce(0, +) - 1, 0))
  workspace.scrollOffset = offset
  workspace.targetScrollOffset = offset
  // Counted in the strip width from before the pin.
  workspace.scrollFocus?.heldOffset = nil
  workspace.targetScrollOffset = focusedColumnTargetScrollOffset(
    workspace: workspace, viewport: viewport, windows: windows, settings: settings)
}

/// What a pinned column's resize may do: how wide its slot gets, and how far, in points, the
/// strip scrolls from where it is heading before its first and after its last column.
public struct PinnedColumnReach: Equatable, Sendable {
  public let edge: ColumnPin
  public let maximumWidth: Double
  public let before: Double
  public let after: Double

  public init(edge: ColumnPin, maximumWidth: Double, before: Double, after: Double) {
    self.edge = edge
    self.maximumWidth = maximumWidth
    self.before = before
    self.after = after
  }

  /// How many points the strip scrolls back when the column leaves it `room` more points: none,
  /// unless a gap would open past its last column. A strip at its end stays there.
  func scrollsBack(room: Double) -> Double {
    if room > 0 { return min(max(room - after, 0), max(before, 0)) }
    return edge == .right && before > 0.5 && abs(after) < 0.5 ? room : 0
  }

  /// How far the strip moves on screen when the column's inner edge moves by `delta`.
  public func stripShift(innerEdge delta: Double) -> Double {
    edge == .left ? delta + scrollsBack(room: -delta) : scrollsBack(room: delta)
  }
}

public func pinnedColumnReaches(
  _ workspace: Workspace,
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> [ColumnPin: PinnedColumnReach] {
  let pins = pinnedColumnIndices(workspace.columns)
  guard !pins.isEmpty else { return [:] }
  let limit = stripViewport(viewport, settings: settings).width
    * maximumPinnedColumnFraction(in: workspace.columns)
  let strip = scrollingStripWidth(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let content = scrollingColumnWidths(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings).reduce(0, +)
  let before = workspace.targetScrollOffset * strip
  return Dictionary(uniqueKeysWithValues: pins.map { edge, index in
    (edge, PinnedColumnReach(
      edge: edge,
      maximumWidth: max(limit, minimumSlotWidth(
        workspace.columns[index], windowsByID: windowsByID, settings: settings)),
      before: before, after: content - strip - before))
  })
}

/// Keeps the strip against a pinned column whose width changed since `previous`, as against
/// an edge of the screen: scroll offsets count in the strip's width, which changed with it.
public func followPinnedColumnResize(
  from previous: Workspace,
  in workspace: inout Workspace,
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) {
  let columns = workspace.columns
  guard let edge = pinnedColumnIndices(columns).first(where: { edge, index in
    pinnedColumnIndices(previous.columns)[edge].map { previous.columns[$0].width != columns[index].width } ?? false
  })?.key,
    let reach = pinnedColumnReaches(
      previous, viewport: viewport, windowsByID: windowsByID, settings: settings)[edge]
  else { return }
  let old = scrollingStripWidth(
    previous.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let new = scrollingStripWidth(
    columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  // Columns held to the room between the pins change width with it: the strip keeps its place in them.
  let oldWidths = scrollingColumnWidths(
    previous.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let newWidths = scrollingColumnWidths(
    columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  func followed(_ offset: Double) -> Double {
    var left = offset * old, place = 0.0
    for (width, changed) in zip(oldWidths, newWidths) where left > 0 && width > 0 {
      let part = min(left / width, 1)
      place += part * changed
      left -= part * width
    }
    return place + left
  }
  // Counted in the new widths, which the end of the strip follows too.
  let target = followed(workspace.targetScrollOffset)
  let after = newWidths.reduce(0, +) - new - target
  let staysAtEnd = reach.scrollsBack(room: new - old) < 0
  let back = new > old ? min(max(-after, 0), max(target, 0)) : staysAtEnd ? -after : 0
  workspace.scrollOffset = (followed(workspace.scrollOffset) - back) / new
  workspace.targetScrollOffset = (target - back) / new
  if let held = workspace.scrollFocus?.heldOffset { workspace.scrollFocus?.heldOffset = (followed(held) - back) / new }
}

/// The first and last scrolling columns in view at the target offset: fully in view when
/// any is, else partly.
func visibleStripColumns(
  _ workspace: Workspace,
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> (first: Int, last: Int)? {
  let pinned = Set(pinnedColumnIndices(workspace.columns).values)
  let widths = columnWidthsInViewports(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let offset = workspace.targetScrollOffset
  let lefts = widths.indices.map { widths.prefix($0).reduce(0, +) }
  let strip = workspace.columns.indices.filter { !pinned.contains($0) }
  let full = strip.filter { lefts[$0] >= offset - 1e-9 && lefts[$0] + widths[$0] <= offset + 1 + 1e-9 }
  let partial = strip.filter { lefts[$0] + widths[$0] > offset + 1e-9 && lefts[$0] < offset + 1 - 1e-9 }
  let inView = full.isEmpty ? partial : full
  guard let first = inView.first, let last = inView.last else { return nil }
  return (first, last)
}
