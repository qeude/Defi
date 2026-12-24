import DefiCore
import DefiModel

func reconcileNativeFullscreenWindows(
  _ nextWindowIDs: Set<WindowID>,
  state: inout RuntimeState
) {
  let exiting = state.nativeFullscreenWindowIDs.subtracting(nextWindowIDs).sorted {
    let lhs = state.nativeFullscreenTiledPlacements[$0]
    let rhs = state.nativeFullscreenTiledPlacements[$1]
    return (lhs?.columnIndex ?? .max, lhs?.windowIndex ?? .max, $0.rawValue)
      < (rhs?.columnIndex ?? .max, rhs?.windowIndex ?? .max, $1.rawValue)
  }
  for windowID in exiting {
    state.pendingNativeFullscreenWidthResetWindowIDs.insert(windowID)
    state.nativeFullscreenWindowIDs.remove(windowID)
    resumeNativeFullscreenWindow(windowID, state: &state)
  }

  let entering = nextWindowIDs.subtracting(state.nativeFullscreenWindowIDs).sorted {
    nativeFullscreenEntryOrder($0, state: state)
      < nativeFullscreenEntryOrder($1, state: state)
  }
  for windowID in entering {
    state.pendingNativeFullscreenWidthResetWindowIDs.remove(windowID)
    suspendNativeFullscreenWindow(windowID, state: &state)
    state.nativeFullscreenWindowIDs.insert(windowID)
  }
  state.nativeFullscreenWindowIDs = nextWindowIDs.intersection(state.windows.keys)
  normalizeNativeFullscreenColumns(state: &state)
}

private func nativeFullscreenEntryOrder(
  _ windowID: WindowID,
  state: RuntimeState
) -> (Int, Int, Int, UInt64) {
  for (monitorIndex, monitor) in state.monitors.enumerated() {
    for (workspaceIndex, workspace) in monitor.workspaces.enumerated() {
      for (columnIndex, column) in workspace.columns.enumerated() {
        if let windowIndex = column.windows.firstIndex(of: windowID) {
          return (monitorIndex, workspaceIndex, columnIndex, UInt64(windowIndex))
        }
      }
    }
  }
  return (.max, .max, .max, windowID.rawValue)
}

private func suspendNativeFullscreenWindow(
  _ windowID: WindowID,
  state: inout RuntimeState
) {
  guard let location = state.location(containing: windowID),
    let monitorIndex = state.monitors.firstIndex(where: { $0.id == location.monitorID }),
    let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(
      where: { $0.id == location.workspaceID }
    )
  else { return }
  var workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
  let selectedWindowID = workspace.selectedWindowID
  let targetScrollOffset = workspace.targetScrollOffset
  if workspace.floatingWindows.contains(windowID) {
    let savedColumn = state.suspendedTiledPlacements[windowID]?.column
    let settings = state.layout(on: location.monitorID)
    removeWindow(windowID, from: &workspace, settings: settings)
    workspace.columns.append(
      Column(
        window: windowID,
        width: savedColumn?.width ?? .fraction(settings.defaultColumnWidth),
        preMaximizedWidth: savedColumn?.preMaximizedWidth
      )
    )
    state.nativeFullscreenFloatingWindowIDs.insert(windowID)
    state.nativeFullscreenWindowIDs.insert(windowID)
    normalizeNativeFullscreenColumns(
      &workspace,
      fullscreenWindowIDs: state.nativeFullscreenWindowIDs,
      placements: state.nativeFullscreenTiledPlacements
    )
    restoreSelection(selectedWindowID, in: &workspace)
    workspace.targetScrollOffset = targetScrollOffset
    state.monitors[monitorIndex].workspaces[workspaceIndex] = workspace
    return
  }
  guard
    let columnIndex = workspace.columns.firstIndex(where: {
      $0.windows.contains(windowID)
    }),
    let windowIndex = workspace.columns[columnIndex].windows.firstIndex(of: windowID)
  else { return }

  let priorPlacement = state.nativeFullscreenWindowIDs.compactMap {
    state.nativeFullscreenTiledPlacements[$0]
  }.first { $0.column.windows.contains(windowID) }
  let originalColumn = priorPlacement?.column ?? workspace.columns[columnIndex]
  state.nativeFullscreenTiledPlacements[windowID] =
    (priorPlacement
      ?? SuspendedTiledPlacement(
        monitorID: location.monitorID,
        workspaceID: location.workspaceID,
        columnIndex: columnIndex,
        windowIndex: windowIndex,
        column: originalColumn,
        scrollOffset: targetScrollOffset
      )).relocated(
        monitorID: location.monitorID,
        workspaceID: location.workspaceID,
        columnIndex: priorPlacement?.columnIndex ?? columnIndex,
        windowIndex: originalColumn.windows.firstIndex(of: windowID) ?? windowIndex,
        column: originalColumn
      )
  state.nativeFullscreenWindowIDs.insert(windowID)
  normalizeNativeFullscreenColumns(
    &workspace,
    fullscreenWindowIDs: state.nativeFullscreenWindowIDs,
    placements: state.nativeFullscreenTiledPlacements
  )
  restoreSelection(selectedWindowID, in: &workspace)
  workspace.targetScrollOffset = targetScrollOffset
  state.monitors[monitorIndex].workspaces[workspaceIndex] = workspace
}

private func resumeNativeFullscreenWindow(
  _ windowID: WindowID,
  state: inout RuntimeState
) {
  if state.nativeFullscreenFloatingWindowIDs.remove(windowID) != nil {
    guard state.windows[windowID]?.floating == true,
      let location = state.location(containing: windowID),
      let monitorIndex = state.monitors.firstIndex(where: { $0.id == location.monitorID }),
      let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(
        where: { $0.id == location.workspaceID }
      )
    else { return }
    var workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
    let selectedWindowID = workspace.selectedWindowID
    let targetScrollOffset = workspace.targetScrollOffset
    removeWindow(windowID, from: &workspace, settings: state.layout(on: location.monitorID))
    workspace.floatingWindows.append(windowID)
    restoreSelection(selectedWindowID, in: &workspace)
    workspace.targetScrollOffset = targetScrollOffset
    state.monitors[monitorIndex].workspaces[workspaceIndex] = workspace
    return
  }
  guard var placement = state.nativeFullscreenTiledPlacements.removeValue(forKey: windowID) else { return }
  // The window can change workspace while fullscreen: its pinned column rides the active one.
  if let location = state.location(containing: windowID), location.workspaceID != placement.workspaceID {
    placement = placement.relocated(monitorID: location.monitorID, workspaceID: location.workspaceID)
    placement.scrollOffset = nil
  }
  guard let monitorIndex = state.monitors.firstIndex(where: { $0.id == placement.monitorID }),
    let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(
      where: { $0.id == placement.workspaceID }
    )
  else { return }
  var workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
  let selectedWindowID = workspace.selectedWindowID
  let scroll = (offset: workspace.scrollOffset, target: workspace.targetScrollOffset, focus: workspace.scrollFocus)
  let columnCount = workspace.columns.count
  let slot = workspace.columns.firstIndex { $0.windows.contains(windowID) }
  removeWindow(windowID, from: &workspace, settings: state.layout(on: placement.monitorID))
  normalizeNativeFullscreenColumns(
    &workspace,
    fullscreenWindowIDs: state.nativeFullscreenWindowIDs,
    placements: state.nativeFullscreenTiledPlacements
  )

  let visibleSiblings = placement.column.windows.filter {
    $0 != windowID && !state.nativeFullscreenWindowIDs.contains($0)
  }
  if let columnIndex = workspace.columns.firstIndex(where: { column in
    column.windows.contains(where: visibleSiblings.contains)
  }) {
    let insertionIndex =
      workspace.columns[columnIndex].windows.firstIndex { siblingID in
        guard let siblingIndex = placement.column.windows.firstIndex(of: siblingID) else {
          return false
        }
        return siblingIndex > placement.windowIndex
      } ?? workspace.columns[columnIndex].windows.count
    workspace.columns[columnIndex].windows.insert(windowID, at: insertionIndex)
    workspace.columns[columnIndex].width = placement.column.width
    workspace.columns[columnIndex].preMaximizedWidth = placement.column.preMaximizedWidth
  } else {
    let insertionIndex = min(slot ?? workspace.columns.count, workspace.columns.count)
    var column = Column(
      window: windowID,
      width: placement.column.width,
      preMaximizedWidth: placement.column.preMaximizedWidth,
      display: placement.column.display
    )
    // A pinned window leaving fullscreen pins again unless another column took its edge since.
    if let pin = placement.column.pin, pinnedColumnIndices(workspace.columns)[pin] == nil {
      column.pin = pin
    }
    workspace.columns.insert(column, at: insertionIndex)
  }
  normalizeNativeFullscreenColumns(
    &workspace,
    fullscreenWindowIDs: state.nativeFullscreenWindowIDs,
    placements: state.nativeFullscreenTiledPlacements
  )
  restoreSelection(selectedWindowID, in: &workspace)
  // Back in its own slot, the window undoes the shift its removal made; rejoining siblings keeps it.
  if workspace.columns.count == columnCount {
    (workspace.scrollOffset, workspace.targetScrollOffset, workspace.scrollFocus) = scroll
  }
  // macOS puts the window back on the desk it left; the strip returns there too.
  if selectedWindowID == windowID, let offset = placement.scrollOffset { workspace.targetScrollOffset = offset }
  state.monitors[monitorIndex].workspaces[workspaceIndex] = workspace
}

func normalizeNativeFullscreenColumns(state: inout RuntimeState) {
  guard !state.nativeFullscreenWindowIDs.isEmpty else { return }
  for monitorIndex in state.monitors.indices {
    for workspaceIndex in state.monitors[monitorIndex].workspaces.indices {
      normalizeNativeFullscreenColumns(
        &state.monitors[monitorIndex].workspaces[workspaceIndex],
        fullscreenWindowIDs: state.nativeFullscreenWindowIDs,
        placements: state.nativeFullscreenTiledPlacements
      )
    }
  }
}

private func normalizeNativeFullscreenColumns(
  _ workspace: inout Workspace,
  fullscreenWindowIDs: Set<WindowID>,
  placements: [WindowID: SuspendedTiledPlacement]
) {
  let selectedWindowID = workspace.selectedWindowID
  var columns: [Column] = []
  for column in workspace.columns {
    let visibleWindowIDs = column.windows.filter { !fullscreenWindowIDs.contains($0) }
    if !visibleWindowIDs.isEmpty {
      var visible = column
      visible.windows = visibleWindowIDs
      visible.focusedWindow = min(visible.focusedWindow, visibleWindowIDs.count - 1)
      columns.append(visible)
    }
    // The placeholder holds the window's slot at the width it returns to, beside its stacked siblings.
    for windowID in column.windows where fullscreenWindowIDs.contains(windowID) {
      var placeholder = visibleWindowIDs.isEmpty && column.windows.count == 1 ? column : Column(window: windowID, width: column.width)
      placeholder.width = placements[windowID]?.column.width ?? column.width
      columns.append(placeholder)
    }
  }
  workspace.columns = columns
  restoreSelection(selectedWindowID, in: &workspace)
}

