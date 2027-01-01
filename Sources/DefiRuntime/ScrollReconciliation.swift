import DefiCore
import DefiModel

@discardableResult
public func applyOverviewScrollOffsets(
  _ offsets: [MonitorID: [WorkspaceID: Double]],
  state: inout RuntimeState
) -> Set<MonitorID> {
  var changedMonitorIDs = Set<MonitorID>()
  for monitorIndex in state.monitors.indices {
    let monitorID = state.monitors[monitorIndex].id
    guard let workspaceOffsets = offsets[monitorID] else { continue }
    for workspaceIndex in state.monitors[monitorIndex].workspaces.indices {
      let workspaceID = state.monitors[monitorIndex].workspaces[workspaceIndex].id
      let workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
      guard let offset = workspaceOffsets[workspaceID], offset.isFinite else { continue }
      guard workspace.scrollOffset != offset || workspace.targetScrollOffset != offset else {
        continue
      }
      state.monitors[monitorIndex].workspaces[workspaceIndex].scrollOffset = offset
      state.monitors[monitorIndex].workspaces[workspaceIndex].targetScrollOffset = offset
      changedMonitorIDs.insert(monitorID)
    }
  }
  return changedMonitorIDs
}

@discardableResult
public func separateInfeasibleStacks(
  state: inout RuntimeState,
  viewports: [MonitorID: Rect]
) -> Bool {
  var changed = false
  for monitorIndex in state.monitors.indices {
    let monitorID = state.monitors[monitorIndex].id
    guard let viewport = viewports[monitorID] else { continue }
    let settings = state.layout(on: monitorID)
    // A workspace migrated after display loss keeps its stacks for when it returns.
    for workspaceIndex in state.monitors[monitorIndex].workspaces.indices
    where state.monitors[monitorIndex].workspaces[workspaceIndex].affinity.map({ $0 == monitorID }) ?? true {
      changed =
        separateInfeasibleStacks(
          in: &state.monitors[monitorIndex].workspaces[workspaceIndex],
          viewport: viewport,
          windowsByID: state.windows,
          settings: settings,
          excludingWindowIDs: state.nativeFullscreenWindowIDs
        ) || changed
    }
  }
  return changed
}

public func synchronizeScrollOffsets(
  state: inout RuntimeState,
  viewports: [MonitorID: Rect]
) {
  // Every command, snapshot, display and config reconciliation passes here, so
  // stacks converge everywhere without touching each caller.
  separateInfeasibleStacks(state: &state, viewports: viewports)
  releaseCrampedPins(state: &state, viewports: viewports)
  for monitorIndex in state.monitors.indices {
    let monitorID = state.monitors[monitorIndex].id
    guard let viewport = viewports[monitorID] else { continue }
    let settings = state.layout(on: monitorID)
    for workspaceIndex in state.monitors[monitorIndex].workspaces.indices {
      let workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
      let windows = workspace.columns
        .flatMap(\.windows)
        .compactMap { state.windows[$0] }
      let target = focusedColumnScrollTarget(
        workspace: workspace,
        viewport: viewport,
        windows: windows,
        settings: settings
      )
      state.monitors[monitorIndex].workspaces[workspaceIndex].targetScrollOffset =
        target.offset
      state.monitors[monitorIndex].workspaces[workspaceIndex].scrollFocus = target.focus
    }
  }
}

@discardableResult
public func learnTiledWindowWidth(
  _ windowID: WindowID,
  actualFrame: Rect,
  state: inout RuntimeState,
  viewports: [MonitorID: Rect]
) -> Bool {
  // A frame that already matches its bounded target carries no user width.
  guard let bounded = tiledWindowWidthLearning(
    windowID,
    actualFrame: actualFrame,
    state: state,
    viewports: viewports,
    allowsMaximized: true
  ) else { return false }
  // The real frame proves the window accepts this width; drop only contradicted bounds,
  // even when the column already has this width.
  // Bounds are the window's own width; the layout adds its column's gaps.
  if let minimum = state.windows[windowID]?.minimumTiledWidth, actualFrame.width < minimum - 0.5 {
    state.windows[windowID]?.minimumTiledWidth = nil
  }
  if let maximum = state.windows[windowID]?.maximumTiledWidth, actualFrame.width > maximum + 0.5 {
    state.windows[windowID]?.maximumTiledWidth = nil
  }
  // Ignore the window's own bounds so the gap allowance maps the observed frame to its slot.
  var unbounded = state
  unbounded.monitors[bounded.monitorIndex].workspaces[bounded.workspaceIndex]
    .columns[bounded.columnIndex].width = .pixels(bounded.requestedWidth)
  unbounded.windows[windowID]?.minimumTiledWidth = nil
  unbounded.windows[windowID]?.maximumTiledWidth = nil
  // The user chose this width: a settled snap is stale, and an app that does snap
  // settles again after the next write.
  unbounded.windows[windowID]?.tiledSizeAcceptance = nil
  guard let learned = tiledWindowWidthLearning(
    windowID,
    actualFrame: actualFrame,
    state: unbounded,
    viewports: viewports,
    allowsMaximized: true
  ) else { return false }
  state.windows[windowID]?.tiledSizeAcceptance = nil
  let previous = state.monitors[learned.monitorIndex].workspaces[learned.workspaceIndex]
  let pinRoom = viewports[state.monitors[learned.monitorIndex].id].flatMap {
    state.displayPinRoom(previous.columns[learned.columnIndex], viewport: $0)
  }
  state.monitors[learned.monitorIndex].workspaces[learned.workspaceIndex]
    .columns[learned.columnIndex].width = .pixels(min(learned.width, pinRoom ?? .infinity))
  // A dragged edge ends the maximize: the user chose this width.
  state.monitors[learned.monitorIndex].workspaces[learned.workspaceIndex]
    .columns[learned.columnIndex].preMaximizedWidth = nil
  // A dragged left edge keeps the window where it was released: the ribbon before it
  // scrolls by the same amount, as the overlay showed during the drag.
  // A pinned column stays at its edge, and the strip follows its inner one.
  if previous.columns[learned.columnIndex].pin != nil,
    let viewport = viewports[state.monitors[learned.monitorIndex].id]
  {
    followPinnedColumnResize(
      from: previous, in: &state.monitors[learned.monitorIndex].workspaces[learned.workspaceIndex],
      viewport: viewport, windowsByID: state.windows,
      settings: state.layout(on: state.monitors[learned.monitorIndex].id))
  }
  let leftEdgeShift = learned.targetX - actualFrame.x
  let workspace = state.monitors[learned.monitorIndex].workspaces[learned.workspaceIndex]
  if abs(leftEdgeShift) >= 1, workspace.columns[learned.columnIndex].pin == nil,
    let viewport = viewports[state.monitors[learned.monitorIndex].id]
  {
    state.monitors[learned.monitorIndex].workspaces[learned.workspaceIndex].scrollOffset +=
      leftEdgeShift / scrollingStripWidth(
        workspace.columns, viewport: viewport, windowsByID: state.windows,
        settings: state.layout(on: state.monitors[learned.monitorIndex].id))
  }
  synchronizeScrollOffsets(state: &state, viewports: viewports)
  return true
}

/// Turns a native vertical resize of a stacked window into the stack's proportions.
/// The neighbour across the dragged edge absorbs the difference; a window moved as a
/// whole, an outer edge of the stack, a single window, or one on an inactive workspace
/// carries no height.
@discardableResult
public func learnStackedWindowHeight(
  _ windowID: WindowID,
  actualFrame: Rect,
  state: inout RuntimeState,
  viewports: [MonitorID: Rect]
) -> Bool {
  guard state.windows[windowID]?.intrinsicSize != true,
    let location = state.location(containing: windowID),
    let (monitorIndex, workspaceIndex) = state.workspaceLocation(for: location.workspaceID),
    state.monitors[monitorIndex].activeWorkspace == location.workspaceID,
    let viewport = viewports[location.monitorID], viewport.height > 0
  else { return false }
  let settings = state.layout(on: location.monitorID)
  let workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
  guard let columnIndex = workspace.columns.firstIndex(where: { $0.windows.contains(windowID) })
  else { return false }
  let column = workspace.columns[columnIndex]
  let windowIDs = column.windows.filter { !state.nativeFullscreenWindowIDs.contains($0) }
  guard !column.isTabbed, windowIDs.count > 1, let index = windowIDs.firstIndex(of: windowID),
    let target = computeLayout(
      workspace: workspace,
      viewport: viewport,
      windows: workspace.columns.flatMap(\.windows).compactMap { state.windows[$0] },
      settings: settings
    ).first(where: { $0.windowID == windowID })?.frame
  else { return false }
  let delta = actualFrame.height - target.height
  let topMoved = abs(actualFrame.y - target.y) >= 1
  let bottomMoved = abs(actualFrame.y + actualFrame.height - target.y - target.height) >= 1
  // The stack's own top and bottom edges stay at the column edges.
  let absorber = bottomMoved ? index + 1 : index - 1
  guard abs(delta) >= 1, topMoved != bottomMoved, windowIDs.indices.contains(absorber)
  else { return false }
  let current = stackWindowShares(
    windowIDs, proportions: column.windowHeights,
    windowsByID: state.windows, viewport: viewport, settings: settings
  )
  // The slot that holds the observed frame, also when a maximum height capped the frame.
  let share = stackWindowShare(
    height: actualFrame.height, index: index, count: windowIDs.count,
    viewportHeight: viewport.height, settings: settings
  )
  let shares = stackShares(current, setting: index, to: share, absorber: absorber)
  state.monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex].windowHeights =
    Dictionary(uniqueKeysWithValues: zip(windowIDs, shares))
  // The user chose this height: a settled snap is stale.
  state.windows[windowID]?.tiledSizeAcceptance = nil
  return true
}

@discardableResult
public func learnTiledWindowWidthConstraint(
  _ windowID: WindowID,
  actualFrame: Rect,
  state: inout RuntimeState,
  viewports: [MonitorID: Rect]
) -> Bool {
  guard let learned = tiledWindowWidthLearning(
    windowID,
    actualFrame: actualFrame,
    state: state,
    viewports: viewports,
    allowsMaximized: false
  ) else { return false }
  // Bounds are the window's own width; the layout adds its column's gaps.
  let width = actualFrame.width
  if learned.width > learned.requestedWidth + 0.5,
    width > (state.windows[windowID]?.minimumTiledWidth ?? 0) + 0.5
  {
    state.windows[windowID]?.minimumTiledWidth = width
    if let maximum = state.windows[windowID]?.maximumTiledWidth,
      maximum < width
    {
      state.windows[windowID]?.maximumTiledWidth = nil
    }
  } else if learned.width < learned.requestedWidth - 0.5,
    width < (state.windows[windowID]?.maximumTiledWidth ?? .infinity) - 0.5
  {
    state.windows[windowID]?.maximumTiledWidth = width
    if let minimum = state.windows[windowID]?.minimumTiledWidth,
      minimum > width
    {
      state.windows[windowID]?.minimumTiledWidth = nil
    }
  } else {
    return false
  }
  synchronizeScrollOffsets(state: &state, viewports: viewports)
  return true
}

private func tiledWindowWidthLearning(
  _ windowID: WindowID,
  actualFrame: Rect,
  state: RuntimeState,
  viewports: [MonitorID: Rect],
  allowsMaximized: Bool
) -> (
  monitorIndex: Int,
  workspaceIndex: Int,
  columnIndex: Int,
  requestedWidth: Double,
  width: Double,
  targetX: Double
)? {
  guard state.windows[windowID]?.intrinsicSize != true else { return nil }
  for monitorIndex in state.monitors.indices {
    let monitorID = state.monitors[monitorIndex].id
    guard let viewport = viewports[monitorID] else { continue }
    let settings = state.layout(on: monitorID)
    for workspaceIndex in state.monitors[monitorIndex].workspaces.indices {
      let workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
      guard
        let columnIndex = workspace.columns.firstIndex(
          where: { $0.windows.contains(windowID) }
        )
      else {
        continue
      }
      guard workspace.id == state.monitors[monitorIndex].activeWorkspace,
        allowsMaximized || workspace.columns[columnIndex].preMaximizedWidth == nil
      else {
        return nil
      }

      let windows = workspace.columns
        .flatMap(\.windows)
        .compactMap { state.windows[$0] }
      let target = computeLayout(
        workspace: workspace,
        viewport: viewport,
        windows: windows,
        settings: settings
      ).first(where: { $0.windowID == windowID })?.frame
      guard let target else { return nil }

      let configuredSlotWidth: Double
      switch workspace.columns[columnIndex].width {
      case .fraction(let fraction):
        configuredSlotWidth = stripViewport(viewport, settings: settings).width * fraction
      case .pixels(let width):
        configuredSlotWidth = width
      }
      let gaps = columnHorizontalGaps(workspace.columns[columnIndex], settings: settings)
      let minimumTiledWidth = workspace.columns[columnIndex].windows.compactMap {
        state.windows[$0]?.minimumTiledWidth
      }.max().map { $0 + gaps } ?? 0
      let maximumTiledWidths = workspace.columns[columnIndex].windows.compactMap {
        state.windows[$0]?.maximumTiledWidth
      }
      let maximumTiledWidth =
        maximumTiledWidths.count == workspace.columns[columnIndex].windows.count
        ? maximumTiledWidths.max().map { $0 + gaps }
        : nil
      // Beside pinned columns, a column may be drawn narrower than the width it keeps.
      let widthLimit = columnWidthLimit(
        columnIndex, in: workspace.columns, viewport: viewport, windowsByID: state.windows, settings: settings)
      let currentSlotWidth = min(max(
        min(configuredSlotWidth, maximumTiledWidth ?? configuredSlotWidth),
        minimumTiledWidth
      ), widthLimit ?? .infinity)
      let learnedWidth = max(currentSlotWidth + actualFrame.width - target.width, minimumPixelColumnWidth)
      guard abs(learnedWidth - currentSlotWidth) >= 1 else { return nil }
      return (
        monitorIndex,
        workspaceIndex,
        columnIndex,
        currentSlotWidth,
        learnedWidth,
        target.x
      )
    }
  }
  return nil
}

/// Selects the column a scroll gesture settled on, resting at `offset`. Returns false
/// when the workspace is no longer active or the column is gone.
@discardableResult
public func settleScrollGesture(
  monitorID: MonitorID,
  workspaceID: WorkspaceID,
  column: Int,
  offset: Double,
  focus: ScrollFocus?,
  state: inout RuntimeState
) -> Bool {
  guard offset.isFinite,
    let monitorIndex = state.monitors.firstIndex(where: { $0.id == monitorID }),
    state.monitors[monitorIndex].activeWorkspace == workspaceID,
    let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(where: { $0.id == workspaceID }),
    state.monitors[monitorIndex].workspaces[workspaceIndex].columns.indices.contains(column)
  else { return false }
  state.monitors[monitorIndex].workspaces[workspaceIndex].focusedColumn = column
  state.monitors[monitorIndex].workspaces[workspaceIndex].focusedLayer = .tiled
  state.monitors[monitorIndex].workspaces[workspaceIndex].scrollOffset = offset
  state.monitors[monitorIndex].workspaces[workspaceIndex].targetScrollOffset = offset
  // Recorded as a key press records it, so later layouts keep the same placement.
  state.monitors[monitorIndex].workspaces[workspaceIndex].scrollFocus = focus
  return true
}
