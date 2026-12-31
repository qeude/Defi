import DefiModel

public func insertNewWindow(
  _ windowID: WindowID,
  into workspace: inout Workspace,
  settings: LayoutSettings,
  focusInsertedWindow: Bool = true
) {
  insertNewWindow(
    windowID,
    width: .fraction(settings.defaultColumnWidth),
    into: &workspace,
    settings: settings,
    focusInsertedWindow: focusInsertedWindow
  )
}

public func insertNewWindow(
  _ windowID: WindowID,
  width: ColumnWidth,
  into workspace: inout Workspace,
  settings: LayoutSettings,
  focusInsertedWindow: Bool = true,
  recentlyOpened: Set<WindowID> = []
) {
  let column = Column(window: windowID, width: width, display: settings.newColumnDisplay)
  guard !workspace.columns.isEmpty else {
    workspace.columns.append(column)
    workspace.focusedColumn = 0
    return
  }

  // A new column joins the strip, never past the column pinned to the right.
  let focused = workspace.focusedColumn
  var index = workspace.columns.indices.contains(focused) && workspace.columns[focused].pin == .right
    ? focused : min(focused + 1, workspace.columns.count)
  // Windows opened together line up in their opening order, even one found after a later one.
  let later = firstColumnOpenedLater(than: windowID, among: recentlyOpened, in: workspace)
  if let later { index = later }
  while later == nil, !focusInsertedWindow, workspace.columns.indices.contains(index), workspace.columns[index].pin == nil,
    !recentlyOpened.isDisjoint(with: workspace.columns[index].windows)
  { index += 1 }
  workspace.columns.insert(column, at: index)
  guard focusInsertedWindow else {
    if index <= focused { workspace.focusedColumn += 1 }
    return
  }
  workspace.focusedColumn = index
  repairWorkspaceScroll(&workspace, settings: settings)
}

/// The first strip column holding a window of `recentlyOpened` that opened after `windowID`.
public func firstColumnOpenedLater(
  than windowID: WindowID, among recentlyOpened: Set<WindowID>, in workspace: Workspace
) -> Int? {
  workspace.columns.firstIndex { column in
    column.pin == nil && column.windows.contains { recentlyOpened.contains($0) && $0.rawValue > windowID.rawValue }
  }
}

public func focusColumn(
  _ direction: Direction,
  in workspace: inout Workspace,
  viewport: Rect = Rect(x: 0, y: 0, width: 1_000, height: 1),
  windows: [Window] = [],
  settings: LayoutSettings
) throws {
  guard !workspace.columns.isEmpty else {
    throw LayoutError.emptyWorkspace
  }
  if workspace.isPastLastColumn {
    if direction == .right || direction == .next { return }
    workspace.scrollFocus = nil
    if direction == .left || direction == .previous {
      repairWorkspaceScroll(&workspace, settings: settings)
      return
    }
  }
  let pins = pinnedColumnIndices(workspace.columns)
  if settings.scrollPastLastColumn, direction == .right || direction == .next, pins.isEmpty,
    workspace.focusedColumn == workspace.columns.count - 1, let anchor = workspace.focusedTiledWindowID
  {
    workspace.scrollFocus = ScrollFocus(windowID: anchor, centered: false, pastEnd: true)
    repairWorkspaceScroll(&workspace, settings: settings)
    return
  }
  // Leaving a pinned column enters the strip where it shows, not at its far end.
  let current = workspace
  let visible = { visibleStripColumns(
    current, viewport: viewport,
    windowsByID: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) }), settings: settings) }

  switch direction {
  case .right where pins[.left] == workspace.focusedColumn:
    workspace.focusedColumn = visible()?.first ?? min(workspace.focusedColumn + 1, workspace.columns.count - 1)
  case .left where pins[.right] == workspace.focusedColumn:
    workspace.focusedColumn = visible()?.last ?? max(workspace.focusedColumn - 1, 0)
  case .left, .previous:
    workspace.focusedColumn = max(workspace.focusedColumn - 1, 0)
  case .right, .next:
    workspace.focusedColumn = min(workspace.focusedColumn + 1, workspace.columns.count - 1)
  case .first:
    workspace.focusedColumn = 0
  case .last:
    workspace.focusedColumn = workspace.columns.count - 1
  case .up, .down:
    throw LayoutError.unsupportedDirection
  }
  repairWorkspaceScroll(&workspace, settings: settings)
}

public func moveFocusedWindow(
  _ direction: Direction,
  in workspace: inout Workspace,
  settings: LayoutSettings
) throws {
  guard !workspace.columns.isEmpty else {
    throw LayoutError.emptyWorkspace
  }
  let source = workspace.focusedColumn
  guard workspace.columns.indices.contains(source) else {
    throw LayoutError.focusOutOfBounds
  }

  if direction == .up || direction == .down {
    try moveFocusedWindowInStack(direction, workspace: &workspace)
    return
  }

  // Pinned columns keep their edge, and the strip moves between them.
  let pinned = Set(pinnedColumnIndices(workspace.columns).values)
  guard !pinned.contains(source) else { return }
  let strip = workspace.columns.indices.filter { !pinned.contains($0) }
  let target: Int
  switch direction {
  case .left, .previous:
    target = max(source - 1, strip[0])
  case .right, .next:
    target = min(source + 1, strip[strip.count - 1])
  case .first:
    target = strip[0]
  case .last:
    target = strip[strip.count - 1]
  case .up, .down:
    throw LayoutError.unsupportedDirection
  }
  guard source != target else { return }

  if direction == .first || direction == .last {
    let column = workspace.columns.remove(at: source)
    workspace.columns.insert(column, at: target)
  } else {
    workspace.columns.swapAt(source, target)
  }
  workspace.focusedColumn = target
  repairWorkspaceScroll(&workspace, settings: settings)
}

public func focusWindow(
  _ direction: Direction,
  in workspace: inout Workspace
) throws {
  guard workspace.columns.indices.contains(workspace.focusedColumn) else {
    throw LayoutError.emptyWorkspace
  }
  let index = workspace.focusedColumn
  guard !workspace.columns[index].windows.isEmpty else {
    throw LayoutError.emptyWorkspace
  }

  switch direction {
  case .up, .previous:
    workspace.columns[index].focusedWindow = max(workspace.columns[index].focusedWindow - 1, 0)
  case .down, .next:
    workspace.columns[index].focusedWindow = min(
      workspace.columns[index].focusedWindow + 1,
      workspace.columns[index].windows.count - 1
    )
  case .first:
    workspace.columns[index].focusedWindow = 0
  case .last:
    workspace.columns[index].focusedWindow = workspace.columns[index].windows.count - 1
  case .left, .right:
    throw LayoutError.unsupportedDirection
  }
}

@discardableResult
public func removeWindow(
  _ windowID: WindowID,
  from workspace: inout Workspace,
  settings: LayoutSettings,
  // shortcut: the default viewport keeps the view exactly for fractional widths only; pass the
  // monitor's viewport from moves, floating and fullscreen if pixel widths shift there.
  viewport: Rect = Rect(x: 0, y: 0, width: 1_000, height: 1),
  windowsByID: [WindowID: Window] = [:]
) -> Bool {
  if let index = workspace.scratchpadWindows?.firstIndex(of: windowID) {
    workspace.scratchpadWindows?.remove(at: index)
    if workspace.scratchpadWindows?.isEmpty == true { workspace.scratchpadWindows = nil }
    return true
  }
  if let index = workspace.floatingWindows.firstIndex(of: windowID) {
    workspace.floatingWindows.remove(at: index)
    if index < workspace.focusedFloatingWindow { workspace.focusedFloatingWindow -= 1 }
    if workspace.floatingWindows.isEmpty {
      workspace.focusedFloatingWindow = 0
      workspace.focusedLayer = .tiled
    } else {
      workspace.focusedFloatingWindow = min(
        workspace.focusedFloatingWindow,
        workspace.floatingWindows.count - 1
      )
    }
    return true
  }

  guard let columnIndex = workspace.columns.firstIndex(where: { $0.windows.contains(windowID) }),
    let windowIndex = workspace.columns[columnIndex].windows.firstIndex(of: windowID)
  else {
    return false
  }

  // A column leaving before the selected one leaves the columns in view where they show, as in Niri.
  // Measured with its window, whose own size may set the column's width.
  let shift =
    workspace.columns[columnIndex].windows.count == 1 && columnIndex < workspace.focusedColumn
    ? columnWidthsInViewports(
      workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings
    )[columnIndex]
    : 0
  workspace.columns[columnIndex].windows.remove(at: windowIndex)
  workspace.columns[columnIndex].windowHeights?[windowID] = nil
  if windowIndex < workspace.columns[columnIndex].focusedWindow {
    workspace.columns[columnIndex].focusedWindow -= 1
  }
  if workspace.columns[columnIndex].windows.isEmpty {
    workspace.scrollOffset -= shift
    workspace.targetScrollOffset -= shift
    workspace.scrollFocus?.heldOffset? -= shift
    workspace.columns.remove(at: columnIndex)
    if columnIndex < workspace.focusedColumn { workspace.focusedColumn -= 1 }
    workspace.focusedColumn =
      workspace.columns.isEmpty
      ? 0
      : min(workspace.focusedColumn, workspace.columns.count - 1)
  } else {
    workspace.columns[columnIndex].focusedWindow = min(
      workspace.columns[columnIndex].focusedWindow,
      workspace.columns[columnIndex].windows.count - 1
    )
  }
  repairWorkspaceScroll(&workspace, settings: settings)
  return true
}

public func cycleWidth(
  of column: inout Column,
  direction: Direction,
  presets: [Double],
  minimumFraction: Double? = nil,
  maximumFraction: Double? = nil,
  viewportWidth: Double? = nil
) {
  guard !presets.isEmpty else { return }
  func effectiveWidth(_ preset: Double) -> Double {
    max(min(preset, maximumFraction ?? preset), minimumFraction ?? 0)
  }
  if column.preMaximizedWidth != nil {
    let matches: (Double) -> Bool = {
      abs($0 - 1) >= .ulpOfOne && abs(effectiveWidth($0) - effectiveWidth(1)) >= .ulpOfOne
    }
    let boundaryIndex: Int?
    switch direction {
    case .next, .right, .first: boundaryIndex = presets.firstIndex(where: matches)
    case .previous, .left, .last: boundaryIndex = presets.lastIndex(where: matches)
    case .up, .down: boundaryIndex = nil
    }
    guard let boundaryIndex else { return }
    column.width = .fraction(presets[boundaryIndex])
    column.preMaximizedWidth = nil
    return
  }
  let current: Double
  switch column.width {
  case .fraction(let fraction):
    current = fraction
  case .pixels(let width):
    guard let viewportWidth, viewportWidth > 0 else {
      column.width = .fraction(presets[0])
      column.preMaximizedWidth = nil
      return
    }
    current = width / viewportWidth
  }

  guard let currentIndex = presets.firstIndex(where: { abs($0 - current) < .ulpOfOne }) else {
    // A width off the presets, such as one set by a native resize, steps to the
    // nearest preset in the requested direction.
    let currentEffectiveWidth = effectiveWidth(current)
    let tolerance = viewportWidth.flatMap { $0 > 0 ? 1 / $0 : nil } ?? .ulpOfOne
    let wider = presets.filter { effectiveWidth($0) > currentEffectiveWidth + tolerance }
    let narrower = presets.filter { effectiveWidth($0) < currentEffectiveWidth - tolerance }
    let target: Double?
    switch direction {
    case .next, .right:
      target = wider.min() ?? narrower.min()
    case .previous, .left:
      target = narrower.max() ?? wider.max()
    case .first:
      target = presets.first
    case .last:
      target = presets.last
    case .up, .down:
      target = nil
    }
    guard let target else { return }
    column.width = .fraction(target)
    column.preMaximizedWidth = nil
    return
  }
  var nextIndex = currentIndex
  let step: Int
  switch direction {
  case .next, .right:
    step = 1
  case .previous, .left:
    step = -1
  case .first:
    step = 0
    nextIndex = 0
  case .last:
    step = 0
    nextIndex = presets.count - 1
  case .up, .down:
    step = 0
  }
  if step != 0 {
    nextIndex = (currentIndex + step + presets.count) % presets.count
    let currentEffectiveWidth = effectiveWidth(current)
    for _ in presets.indices {
      guard abs(effectiveWidth(presets[nextIndex]) - currentEffectiveWidth)
        < .ulpOfOne
      else {
        break
      }
      nextIndex = (nextIndex + step + presets.count) % presets.count
    }
    guard abs(effectiveWidth(presets[nextIndex]) - currentEffectiveWidth)
      >= .ulpOfOne
    else {
      return
    }
  }
  column.width = .fraction(presets[nextIndex])
  column.preMaximizedWidth = nil
}

public enum WidthBound: Equatable, Sendable { case lower, upper }

/// Applies a `set-column-width` request within the usable strip and the windows'
/// verified bounds, in strip widths. A percentage stays a fraction of the strip and a
/// point width stays in points. Like a preset, it ends a maximized state. Returns the
/// bound that clamped the request, if any.
@discardableResult
public func setWidth(
  of column: inout Column,
  _ change: ColumnWidthChange,
  stripWidth: Double,
  gaps: Double,
  minimumFraction: Double? = nil,
  maximumFraction: Double? = nil
) -> WidthBound? {
  guard stripWidth > 0 else { return nil }
  let upper = min(maximumFraction ?? 1, 1)
  // The narrowest width configuration accepts; a window's own minimum still wins, as in layout.
  let lower = max(minimumFraction ?? 0, 0.05)
  let stored: Double
  switch column.width {
  case .fraction(let fraction): stored = fraction
  case .pixels(let width): stored = width / stripWidth
  }
  // Adjust from the width the layout draws, not a stored width the bounds override.
  let current = max(min(stored, upper), lower)
  let requested: Double
  let inPoints: Bool
  switch change {
  case .set(.fraction(let fraction)): (requested, inPoints) = (fraction, false)
  case .set(.pixels(let width)): (requested, inPoints) = ((width + gaps) / stripWidth, true)
  case .adjust(.fraction(let delta)): (requested, inPoints) = (current + delta, false)
  case .adjust(.pixels(let delta)): (requested, inPoints) = (current + delta / stripWidth, true)
  }
  let fraction = max(min(requested, upper), lower)
  column.width = inPoints ? .pixels(fraction * stripWidth) : .fraction(fraction)
  column.preMaximizedWidth = nil
  if requested > upper { return .upper }
  if requested < lower { return .lower }
  return nil
}

public func maximizeColumn(_ column: inout Column, defaultWidth: Double) {
  if case .fraction(let value) = column.width, abs(value - 1) < .ulpOfOne {
    column.width = column.preMaximizedWidth ?? .fraction(defaultWidth)
    column.preMaximizedWidth = nil
  } else {
    column.preMaximizedWidth = column.width
    column.width = .fraction(1)
  }
}

public func joinFocusedWindow(
  _ direction: Direction,
  in workspace: inout Workspace,
  settings: LayoutSettings,
  stackFit: ([WindowID]) -> StackFit = { _ in .fits }
) throws {
  let sourceColumnIndex = workspace.focusedColumn
  guard workspace.columns.indices.contains(sourceColumnIndex) else {
    throw LayoutError.emptyWorkspace
  }

  let targetColumnIndex: Int?
  switch direction {
  case .left, .previous:
    targetColumnIndex = sourceColumnIndex > 0 ? sourceColumnIndex - 1 : nil
  case .right, .next:
    targetColumnIndex =
      sourceColumnIndex + 1 < workspace.columns.count
      ? sourceColumnIndex + 1
      : nil
  case .up, .down, .first, .last:
    throw LayoutError.unsupportedDirection
  }
  // Windows cross a pinned column's edge only through pin commands, as moves do.
  guard let targetColumnIndex, workspace.columns[sourceColumnIndex].pin == nil,
    workspace.columns[targetColumnIndex].pin == nil
  else { return }

  let sourceWindowIndex = workspace.columns[sourceColumnIndex].focusedWindow
  guard workspace.columns[sourceColumnIndex].windows.indices.contains(sourceWindowIndex) else {
    throw LayoutError.emptyWorkspace
  }
  // Reject before mutating so a refused join leaves membership, focus and scroll intact.
  // Tabs each fill the column, so a tabbed column takes any window.
  if !workspace.columns[targetColumnIndex].isTabbed, case .rejected(let rejection) = stackFit(
    workspace.columns[targetColumnIndex].windows
      + [workspace.columns[sourceColumnIndex].windows[sourceWindowIndex]]
  ) {
    throw rejection
  }
  let windowID = workspace.columns[sourceColumnIndex].windows.remove(at: sourceWindowIndex)
  workspace.columns[sourceColumnIndex].windowHeights?[windowID] = nil

  let targetIndex: Int
  if workspace.columns[sourceColumnIndex].windows.isEmpty {
    workspace.columns.remove(at: sourceColumnIndex)
    targetIndex = sourceColumnIndex < targetColumnIndex ? targetColumnIndex - 1 : targetColumnIndex
  } else {
    workspace.columns[sourceColumnIndex].focusedWindow = min(
      sourceWindowIndex, workspace.columns[sourceColumnIndex].windows.count - 1
    )
    targetIndex = targetColumnIndex
  }
  workspace.columns[targetIndex].windows.append(windowID)
  workspace.columns[targetIndex].focusedWindow = workspace.columns[targetIndex].windows.count - 1
  workspace.focusedColumn = targetIndex

  repairWorkspaceScroll(&workspace, settings: settings)
}

extension Column {
  /// The column a window gets when it leaves this one, as in Niri: the same width and, when
  /// maximized, the same width to return to. `settings` are those of the display it lands on.
  public func splittingOff(_ windowID: WindowID, settings: LayoutSettings) -> Column {
    Column(
      window: windowID, width: width, preMaximizedWidth: preMaximizedWidth,
      display: windows.count == 1 ? display : settings.newColumnDisplay)
  }
}

public func unjoinFocusedWindow(
  toward direction: Direction = .right,
  in workspace: inout Workspace,
  settings: LayoutSettings
) throws {
  let columnIndex = workspace.focusedColumn
  guard workspace.columns.indices.contains(columnIndex) else {
    throw LayoutError.emptyWorkspace
  }
  var insertionIndex: Int
  switch direction {
  case .left, .previous:
    insertionIndex = columnIndex
  case .right, .next:
    insertionIndex = columnIndex + 1
  case .up, .down, .first, .last:
    throw LayoutError.unsupportedDirection
  }
  // A window leaving a pinned stack joins the strip beside it, never past its edge.
  switch workspace.columns[columnIndex].pin {
  case .left: insertionIndex = columnIndex + 1
  case .right: insertionIndex = columnIndex
  case nil: break
  }
  guard workspace.columns[columnIndex].windows.count > 1 else { return }

  let windowIndex = workspace.columns[columnIndex].focusedWindow
  guard workspace.columns[columnIndex].windows.indices.contains(windowIndex) else {
    throw LayoutError.emptyWorkspace
  }
  let windowID = workspace.columns[columnIndex].windows[windowIndex]
  let column = workspace.columns[columnIndex].splittingOff(windowID, settings: settings)
  workspace.columns[columnIndex].windows.remove(at: windowIndex)
  workspace.columns[columnIndex].windowHeights?[windowID] = nil
  workspace.columns[columnIndex].focusedWindow = min(
    workspace.columns[columnIndex].focusedWindow,
    workspace.columns[columnIndex].windows.count - 1
  )
  workspace.columns.insert(column, at: insertionIndex)
  workspace.focusedColumn = insertionIndex
  repairWorkspaceScroll(&workspace, settings: settings)
}

/// Joins a lone window into the neighboring stack, or expels a stacked window
/// into a new column on that side.
public func consumeOrExpelFocusedWindow(
  _ direction: Direction,
  in workspace: inout Workspace,
  settings: LayoutSettings,
  stackFit: ([WindowID]) -> StackFit = { _ in .fits }
) throws {
  guard workspace.columns.indices.contains(workspace.focusedColumn) else {
    throw LayoutError.emptyWorkspace
  }
  if workspace.columns[workspace.focusedColumn].windows.count > 1 {
    try unjoinFocusedWindow(toward: direction, in: &workspace, settings: settings)
  } else {
    try joinFocusedWindow(direction, in: &workspace, settings: settings, stackFit: stackFit)
  }
}

/// Swaps the focused window with the window at the same row of the neighboring
/// column, or with its last window when that column is shorter. Columns keep
/// their widths and focus follows the moved window.
public func swapFocusedWindow(
  _ direction: Direction,
  in workspace: inout Workspace,
  settings: LayoutSettings,
  stackFit: ([WindowID]) -> StackFit = { _ in .fits }
) throws {
  let sourceColumnIndex = workspace.focusedColumn
  guard workspace.columns.indices.contains(sourceColumnIndex) else {
    throw LayoutError.emptyWorkspace
  }
  let targetColumnIndex: Int
  switch direction {
  case .left, .previous:
    targetColumnIndex = sourceColumnIndex - 1
  case .right, .next:
    targetColumnIndex = sourceColumnIndex + 1
  case .up, .down, .first, .last:
    throw LayoutError.unsupportedDirection
  }
  guard workspace.columns.indices.contains(targetColumnIndex),
    !workspace.columns[targetColumnIndex].windows.isEmpty,
    workspace.columns[sourceColumnIndex].pin == nil, workspace.columns[targetColumnIndex].pin == nil
  else { return }
  let sourceRow = workspace.columns[sourceColumnIndex].focusedWindow
  guard workspace.columns[sourceColumnIndex].windows.indices.contains(sourceRow) else {
    throw LayoutError.emptyWorkspace
  }
  let target = workspace.columns[targetColumnIndex]
  // Into a tabbed column, the window trades places with the tab on screen.
  let targetRow = target.isTabbed ? min(target.focusedWindow, target.windows.count - 1) : min(sourceRow, target.windows.count - 1)

  var sourceWindows = workspace.columns[sourceColumnIndex].windows
  var targetWindows = workspace.columns[targetColumnIndex].windows
  (sourceWindows[sourceRow], targetWindows[targetRow]) =
    (targetWindows[targetRow], sourceWindows[sourceRow])
  // Reject before mutating, as join-window does, when either new stack would not fit.
  for (index, windows) in [(sourceColumnIndex, sourceWindows), (targetColumnIndex, targetWindows)]
  where !workspace.columns[index].isTabbed {
    if case .rejected(let rejection) = stackFit(windows) { throw rejection }
  }
  // Each window takes over the other's height share, as each column keeps its width.
  let (outgoing, incoming) = (targetWindows[targetRow], sourceWindows[sourceRow])
  for (index, old, new) in [
    (sourceColumnIndex, outgoing, incoming), (targetColumnIndex, incoming, outgoing),
  ] {
    if let share = workspace.columns[index].windowHeights?.removeValue(forKey: old) {
      workspace.columns[index].windowHeights?[new] = share
    }
  }
  workspace.columns[sourceColumnIndex].windows = sourceWindows
  workspace.columns[targetColumnIndex].windows = targetWindows
  workspace.columns[targetColumnIndex].focusedWindow = targetRow
  workspace.focusedColumn = targetColumnIndex
  repairWorkspaceScroll(&workspace, settings: settings)
}

private func moveFocusedWindowInStack(
  _ direction: Direction,
  workspace: inout Workspace
) throws {
  let columnIndex = workspace.focusedColumn
  guard workspace.columns.indices.contains(columnIndex),
    !workspace.columns[columnIndex].windows.isEmpty
  else {
    throw LayoutError.emptyWorkspace
  }
  let source = workspace.columns[columnIndex].focusedWindow
  let target: Int
  switch direction {
  case .up:
    target = max(source - 1, 0)
  case .down:
    target = min(source + 1, workspace.columns[columnIndex].windows.count - 1)
  default:
    throw LayoutError.unsupportedDirection
  }
  workspace.columns[columnIndex].windows.swapAt(source, target)
  workspace.columns[columnIndex].focusedWindow = target
}
