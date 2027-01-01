import DefiModel

/// The pinned columns, keyed by their place: the first column that claims each. A later claim
/// stays in the strip until `normalizeColumnPins` clears it.
public func pinnedColumnIndices(_ columns: [Column]) -> [ColumnPin: Int] {
  var pins: [ColumnPin: Int] = [:]
  for (index, column) in columns.enumerated() {
    if let pin = column.pin, pins[pin] == nil { pins[pin] = index }
  }
  return pins
}

/// The indices of the columns pinned on the left, then on the right, each from the left.
func pinnedColumnSides(_ columns: [Column]) -> (left: [Int], right: [Int]) {
  let pins = pinnedColumnIndices(columns)
  return ([.left, .workspaceLeft].compactMap { pins[$0] }, [.workspaceRight, .right].compactMap { pins[$0] })
}

/// Removes the display's pinned columns, left then right, keeping the focused column where it is when
/// possible. The workspace's own stay in it.
public func removeDisplayPinnedColumns(from workspace: inout Workspace) -> [Column] {
  ColumnPin.display.compactMap { removePinnedColumn($0, from: &workspace) }
}

/// Removes the column pinned to `edge`, keeping the focused column where it is when possible.
public func removePinnedColumn(_ edge: ColumnPin, from workspace: inout Workspace) -> Column? {
  guard let index = pinnedColumnIndices(workspace.columns)[edge] else { return nil }
  let column = workspace.columns.remove(at: index)
  if workspace.focusedColumn > index { workspace.focusedColumn -= 1 }
  workspace.focusedColumn = min(workspace.focusedColumn, max(workspace.columns.count - 1, 0))
  return column
}

/// Adds a display's pinned column at its edge, keeping the focused column, and settles the strip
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

/// The windows of the display's pinned columns, which also stay put from one workspace to the next.
public func displayPinnedWindowIDs(_ columns: [Column]) -> Set<WindowID> {
  let pins = pinnedColumnIndices(columns)
  return Set(ColumnPin.display.compactMap { pins[$0] }.flatMap { columns[$0].windows })
}

/// The narrowest share of the strip a workspace's pinned column is worth pinning at.
private let minimumWorkspacePinFraction = 0.15

/// The widest the column at `pin` gets, in whole-strip widths, so the strip keeps room to scroll:
/// half alone, a third when both edges have one. The display's pinned columns never depend on the
/// workspace's, so a switch resizes none; the workspace's share what those leave of two thirds.
public func maximumPinnedColumnFraction(
  _ pin: ColumnPin,
  in columns: [Column],
  stripWidth: Double,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> Double {
  guard let share = workspacePinShare(
    pin, in: columns, stripWidth: stripWidth, windowsByID: windowsByID, settings: settings)
  else { return displayPinLimit(columns) }
  return max(share, minimumWorkspacePinFraction)
}

private func displayPinLimit(_ columns: [Column]) -> Double {
  let pins = pinnedColumnIndices(columns)
  return pins[.left] != nil && pins[.right] != nil ? 1.0 / 3 : 0.5
}

/// What a pinned column of the workspace would get, before its minimum. Nil for a display's pin.
private func workspacePinShare(
  _ pin: ColumnPin, in columns: [Column], stripWidth: Double, windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> Double? {
  guard pin.staysOnWorkspace else { return nil }
  let pins = pinnedColumnIndices(columns)
  let count = pins.keys.filter(\.staysOnWorkspace).count
  let display = ColumnPin.display.compactMap { pins[$0] }.map { columns[$0] }
  guard !display.isEmpty else { return count > 1 ? 1.0 / 3 : 0.5 }
  let limit = displayPinLimit(columns)
  let strip = Rect(x: 0, y: 0, width: stripWidth, height: 1)
  let taken = display.map { column in
    let width = preferredColumnLayoutWidth(
      column, viewport: strip, windowsByID: windowsByID, gaps: columnHorizontalGaps(column, settings: settings))
    return max(
      min(width / stripWidth, limit), minimumSlotWidth(column, windowsByID: windowsByID, settings: settings) / stripWidth)
  }
  return (2.0 / 3 - taken.reduce(0, +)) / Double(max(count, 1))
}

/// The widest slot, in points, the display's pinned `column` gets before the workspace's own in
/// `columns` lose their room. Nil when it has none.
public func displayPinRoom(
  _ column: Column, in columns: [Column], viewport: Rect, windowsByID: [WindowID: Window], settings: LayoutSettings
) -> Double? {
  let pins = pinnedColumnIndices(columns)
  let own = pins.filter { $0.key.staysOnWorkspace }.map { columns[$0.value] }
  guard !own.isEmpty else { return nil }
  let stripWidth = stripViewport(viewport, settings: settings).width
  let widths = pinnedColumnWidths(columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let others = pins.keys.filter { !$0.staysOnWorkspace && $0 != column.pin }.compactMap { widths[$0] }
  // Sharing equally, each gets what the widest needs.
  let needed = own.map {
    max(minimumWorkspacePinFraction * stripWidth, minimumSlotWidth($0, windowsByID: windowsByID, settings: settings))
  }.max()! * Double(own.count)
  return stripWidth * 2 / 3 - others.reduce(0, +) - needed
}

/// Whether every pinned column of the workspace is wide enough to use, without squeezing the strip.
public func workspacePinsFit(
  _ columns: [Column], viewport: Rect, windowsByID: [WindowID: Window], settings: LayoutSettings
) -> Bool {
  let stripWidth = stripViewport(viewport, settings: settings).width
  return pinnedColumnIndices(columns).allSatisfy { pin, index in
    guard let share = workspacePinShare(
      pin, in: columns, stripWidth: stripWidth, windowsByID: windowsByID, settings: settings)
    else { return true }
    let minimum = minimumSlotWidth(columns[index], windowsByID: windowsByID, settings: settings) / stripWidth
    return share >= max(minimumWorkspacePinFraction, minimum) - 1e-6
  }
}

/// Each pinned column's width, gaps included. A pinned column resolves its width against the
/// whole strip, up to `maximumPinnedColumnFraction`; the scrolling columns share what it leaves.
func pinnedColumnWidths(
  _ columns: [Column],
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> [ColumnPin: Double] {
  Dictionary(uniqueKeysWithValues: pinnedColumnIndices(columns).map { pin, index in
    (pin, min(
      columnLayoutWidths(
        [columns[index]], viewport: viewport, windowsByID: windowsByID, settings: settings)[0],
      pinnedSlotLimit(
        pin, columns[index], in: columns, viewport: viewport, windowsByID: windowsByID, settings: settings)))
  })
}

/// The widest slot, in points, of a column pinned at `pin`.
private func pinnedSlotLimit(
  _ pin: ColumnPin, _ column: Column, in columns: [Column], viewport: Rect,
  windowsByID: [WindowID: Window], settings: LayoutSettings
) -> Double {
  let stripWidth = stripViewport(viewport, settings: settings).width
  return max(
    stripWidth * maximumPinnedColumnFraction(
      pin, in: columns, stripWidth: stripWidth, windowsByID: windowsByID, settings: settings),
    minimumSlotWidth(column, windowsByID: windowsByID, settings: settings))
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
  if let pin = pins.first(where: { $0.value == index })?.key {
    return pinnedSlotLimit(
      pin, columns[index], in: columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  }
  let limit = scrollingStripWidth(columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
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
  let left = (widths[.left] ?? 0) + (widths[.workspaceLeft] ?? 0)
  let right = (widths[.right] ?? 0) + (widths[.workspaceRight] ?? 0)
  var scrolling = viewport
  scrolling.x += left
  scrolling.width = max(viewport.width - left - right, 1)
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
/// its edge of the whole strip, a workspace's inside the display's, the others scrolling beside it.
public func columnSlots(
  _ workspace: Workspace,
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> [(x: Double, width: Double)] {
  let pins = Dictionary(uniqueKeysWithValues: pinnedColumnIndices(workspace.columns).map { ($1, $0) })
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
    if let pin = pins[index], let width = pinnedWidths[pin] {
      let outer = pin.staysOnWorkspace ? pinnedWidths[pin.isLeft ? .left : .right] ?? 0 : 0
      return (pin.isLeft ? wholeStrip.x + outer : wholeStrip.x + wholeStrip.width - outer - width, width)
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
  let sides = pinnedColumnSides(workspace.columns)
  let order = sides.left + workspace.columns.indices.filter { !pins.values.contains($0) } + sides.right
  let pinned = Set(pins.values)
  guard order != Array(workspace.columns.indices)
    || workspace.columns.indices.contains(where: {
      workspace.columns[$0].pin != nil && !pinned.contains($0)
    })
  else { return }
  workspace.columns = order.map {
    var column = workspace.columns[$0]
    // Setting a pin forgets the cramped one.
    if !pinned.contains($0), column.pin != nil { column.pin = nil }
    return column
  }
  workspace.focusedColumn = order.firstIndex(of: workspace.focusedColumn) ?? 0
}

/// Pins the focused column at `place`, or returns it to the strip when it is already there.
/// A column already there takes the focused column's place, in the strip or at the
/// pin it leaves; the other pinned columns stay. An
/// unpinned column returns at the edge of the view it was pinned to. The strip keeps
/// its first visible column in place.
public func togglePinnedColumn(
  _ place: ColumnPin,
  in workspace: inout Workspace,
  viewport: Rect = Rect(x: 0, y: 0, width: 1_000, height: 1),
  windows: [Window] = [],
  settings: LayoutSettings
) throws {
  guard workspace.columns.indices.contains(workspace.focusedColumn) else {
    throw LayoutError.emptyWorkspace
  }
  let original = workspace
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
    insert(column, at: pin.isLeft ? anchor : min((lastVisible ?? strip.count - 1) + 1, strip.count))
  }

  var focused = workspace.columns[workspace.focusedColumn]
  if let pin = focused.pin {
    slots[pin] = nil
    if pin == place {
      returnToStrip(focused, from: pin)
    } else {
      focused.pin = place
      if var occupant = slots[place] {
        occupant.pin = pin
        slots[pin] = occupant
      }
      slots[place] = focused
    }
  } else {
    let position = strip.firstIndex(of: focused)!
    strip.remove(at: position)
    if position < anchor { anchor -= 1 }
    if let occupant = slots[place] { insert(occupant, at: position) }
    focused.pin = place
    slots[place] = focused
  }

  let focusedWindows = focused.windows
  workspace.columns = [.left, .workspaceLeft].compactMap { slots[$0] } + strip
    + [.workspaceRight, .right].compactMap { slots[$0] }
  guard workspace.columns.first(where: { $0.windows == focusedWindows })?.pin == nil
    || workspacePinsFit(
      workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  else {
    workspace = original
    throw LayoutError.noRoomToPin
  }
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
  /// The workspace's own pinned columns, which a display's one narrows as it widens.
  public let yielding: [ColumnPin: YieldingPin]

  public init(
    edge: ColumnPin, maximumWidth: Double, before: Double, after: Double, yielding: [ColumnPin: YieldingPin] = [:]
  ) {
    self.edge = edge
    self.maximumWidth = maximumWidth
    self.before = before
    self.after = after
    self.yielding = yielding
  }

  /// The pin of the workspace's own column holding `window`, when the resize may change its width.
  public func yieldingPin(of window: WindowID) -> ColumnPin? {
    yielding.first { $0.value.windows.contains(window) }?.key
  }

  /// How many points the strip scrolls back when the column leaves it `room` more points: none,
  /// unless a gap would open past its last column. A strip at its end stays there.
  func scrollsBack(room: Double) -> Double {
    if room > 0 { return min(max(room - after, 0), max(before, 0)) }
    return !edge.isLeft && before > 0.5 && abs(after) < 0.5 ? room : 0
  }

  /// How far the inner edge of the last pinned column on the resized one's side moves with it.
  public func innermostShift(innerEdge delta: Double) -> Double {
    edge.isLeft
      ? delta + (yielding[.workspaceLeft]?.change(beside: delta) ?? 0)
      : delta - (yielding[.workspaceRight]?.change(beside: -delta) ?? 0)
  }

  /// How far the strip moves on screen when the column's inner edge moves by `delta`.
  public func stripShift(innerEdge delta: Double) -> Double {
    let widening = edge.isLeft ? delta : -delta
    let left = (edge.isLeft ? widening : 0) + (yielding[.workspaceLeft]?.change(beside: widening) ?? 0)
    let right = (edge.isLeft ? 0 : widening) + (yielding[.workspaceRight]?.change(beside: widening) ?? 0)
    return left + scrollsBack(room: -left - right)
  }

  /// Where the workspace's own column at `pin` is drawn when the resized one's inner edge moves by `delta`.
  public func yieldingFrame(_ frame: Rect, at pin: ColumnPin, innerEdge delta: Double) -> Rect {
    let change = yielding[pin]?.change(beside: edge.isLeft ? delta : -delta) ?? 0
    return Rect(
      x: frame.x + (pin.isLeft == edge.isLeft ? delta : 0) - (pin.isLeft ? 0 : change), y: frame.y,
      width: frame.width + change, height: frame.height)
  }
}

/// A workspace's own pinned column beside a display's one being resized, in slot points.
public struct YieldingPin: Equatable, Sendable {
  let windows: Set<WindowID>
  let preferred: Double
  let minimum: Double
  /// What it shares with the workspace's other one, and between how many.
  let room: Double
  let count: Double

  /// How much wider it gets when the display's column widens by `widening`.
  func change(beside widening: Double) -> Double {
    func width(_ room: Double) -> Double { min(preferred, max(room / count, minimum)) }
    return width(room - widening) - width(room)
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
  let strip = scrollingStripWidth(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
  let content = scrollingColumnWidths(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings).reduce(0, +)
  let before = workspace.targetScrollOffset * strip
  let whole = stripViewport(viewport, settings: settings).width
  let own = pins.filter { $0.key.staysOnWorkspace }
  let yielding = own.reduce(into: [ColumnPin: YieldingPin]()) { yielding, entry in
    let column = workspace.columns[entry.value]
    guard let share = workspacePinShare(
      entry.key, in: workspace.columns, stripWidth: whole, windowsByID: windowsByID, settings: settings) else { return }
    yielding[entry.key] = YieldingPin(
      windows: Set(column.windows),
      preferred: columnLayoutWidths([column], viewport: viewport, windowsByID: windowsByID, settings: settings)[0],
      minimum: max(
        minimumWorkspacePinFraction * whole, minimumSlotWidth(column, windowsByID: windowsByID, settings: settings)),
      room: share * Double(own.count) * whole, count: Double(own.count))
  }
  return Dictionary(uniqueKeysWithValues: pins.map { edge, index in
    (edge, PinnedColumnReach(
      edge: edge,
      maximumWidth: pinnedSlotLimit(
        edge, workspace.columns[index], in: workspace.columns, viewport: viewport,
        windowsByID: windowsByID, settings: settings),
      before: before, after: content - strip - before, yielding: edge.staysOnWorkspace ? [:] : yielding))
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
