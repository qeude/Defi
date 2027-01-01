import DefiCore
import DefiModel

func moveFocusedSelectionToMonitor(
  _ direction: Direction,
  movesWholeColumn: Bool,
  sourceMonitorIndex: Int,
  monitorFrames: [MonitorID: Rect],
  viewports: [MonitorID: Rect],
  state: inout RuntimeState
) throws {
  let sourceMonitorID = state.monitors[sourceMonitorIndex].id
  guard
    let targetMonitorID = spatialMonitor(
      from: sourceMonitorID,
      toward: direction,
      frames: monitorFrames
    ),
    let targetMonitorIndex = state.monitors.firstIndex(where: {
      $0.id == targetMonitorID
    }),
    let sourceWorkspaceIndex = state.monitors[sourceMonitorIndex].workspaces.firstIndex(
      where: { $0.id == state.monitors[sourceMonitorIndex].activeWorkspace }
    ),
    let targetWorkspaceIndex = state.monitors[targetMonitorIndex].workspaces.firstIndex(
      where: { $0.id == state.monitors[targetMonitorIndex].activeWorkspace }
    )
  else { return }

  moveFocusedSelection(
    movesWholeColumn: movesWholeColumn,
    follow: true,
    preservesUserFloatingPlacement: true,
    sourceMonitorIndex: sourceMonitorIndex,
    sourceWorkspaceIndex: sourceWorkspaceIndex,
    targetMonitorIndex: targetMonitorIndex,
    targetWorkspaceIndex: targetWorkspaceIndex,
    monitorFrames: monitorFrames,
    viewports: viewports,
    state: &state
  )
}

func moveFocusedSelectionToWorkspace(
  _ target: WorkspaceTarget,
  movesWholeColumn: Bool,
  follow: Bool,
  sourceMonitorIndex: Int,
  viewports: [MonitorID: Rect],
  state: inout RuntimeState
) throws {
  guard
    let sourceWorkspaceIndex = state.monitors[sourceMonitorIndex].workspaces.firstIndex(
      where: { $0.id == state.monitors[sourceMonitorIndex].activeWorkspace }
    )
  else {
    throw ReducerError.unknownWorkspace(state.monitors[sourceMonitorIndex].activeWorkspace)
  }
  guard let destination = state.resolveWorkspaceTarget(target, on: sourceMonitorIndex) else {
    throw ReducerError.unknownWorkspace(workspaceID(for: target))
  }
  guard
    sourceMonitorIndex != destination.monitorIndex
      || sourceWorkspaceIndex != destination.workspaceIndex
  else { return }
  // A pinned column shows on every workspace, so it has none to move to.
  let source = state.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex]
  if source.focusedLayer == .tiled,
    source.columns.indices.contains(source.focusedColumn),
    source.columns[source.focusedColumn].pin?.staysOnWorkspace == false
  { throw ReducerError.pinnedColumnStays }
  if source.focusedLayer == .floating,
    source.focusedFloatingWindowID.map(state.scratchpadWindowIDs.contains) == true
  { throw ReducerError.scratchpadWindowStays }
  moveFocusedSelection(
    movesWholeColumn: movesWholeColumn,
    follow: follow,
    preservesUserFloatingPlacement: false,
    sourceMonitorIndex: sourceMonitorIndex,
    sourceWorkspaceIndex: sourceWorkspaceIndex,
    targetMonitorIndex: destination.monitorIndex,
    targetWorkspaceIndex: destination.workspaceIndex,
    monitorFrames: viewports,
    viewports: viewports,
    state: &state
  )
}

/// Focuses the column of a dialog's owner, so the strip shows it and the dialog lands beside it.
private func revealOwner(
  of windowID: WindowID, in workspaceIndex: Int, on monitorIndex: Int, state: inout RuntimeState
) {
  guard let ownerID = state.windows[windowID]?.transientOwnerID else { return }
  let columns = state.monitors[monitorIndex].workspaces[workspaceIndex].columns
  guard let columnIndex = columns.firstIndex(where: { $0.windows.contains(ownerID) }),
    let windowIndex = columns[columnIndex].windows.firstIndex(of: ownerID)
  else { return }
  state.monitors[monitorIndex].workspaces[workspaceIndex].focusedColumn = columnIndex
  state.monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex].focusedWindow = windowIndex
}

func moveFocusedSelection(
  movesWholeColumn: Bool,
  follow: Bool,
  preservesUserFloatingPlacement: Bool,
  revealsOwner: Bool = true,
  sourceMonitorIndex: Int,
  sourceWorkspaceIndex: Int,
  targetMonitorIndex: Int,
  targetWorkspaceIndex: Int,
  monitorFrames: [MonitorID: Rect],
  viewports: [MonitorID: Rect],
  state: inout RuntimeState
) {
  let sourceMonitorID = state.monitors[sourceMonitorIndex].id
  let targetMonitorID = state.monitors[targetMonitorIndex].id
  let sourceSettings = state.layout(on: sourceMonitorID)
  let targetSettings = state.layout(on: targetMonitorID)

  let sourceWorkspace = state.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex]
  // A floating window has no column, so a column move carries the window alone.
  let movesWholeColumn = movesWholeColumn && sourceWorkspace.focusedLayer != .floating
  guard
    let selectedWindowID = movesWholeColumn
      ? state.selectedTiledWindowID(on: sourceMonitorID)
      : state.selectedWindowID(on: sourceMonitorID)
  else { return }
  let rootWindowID = transientRootWindowID(selectedWindowID, windows: state.windows)
  let rootColumnIndex = sourceWorkspace.columns.firstIndex {
    $0.windows.contains(rootWindowID)
  }
  let movedColumnIndex =
    movesWholeColumn
    ? sourceWorkspace.columns.firstIndex {
      $0.windows.contains(selectedWindowID)
    }
    : nil
  var transferredColumn: Column?
  if let movedColumnIndex {
    transferredColumn = sourceWorkspace.columns[movedColumnIndex]
  } else if let rootColumnIndex {
    transferredColumn = sourceWorkspace.columns[rootColumnIndex].splittingOff(rootWindowID, settings: targetSettings)
  }
  let transferredWindowIDs = Set(transferredColumn?.windows ?? [])
  let chainWindowIDs = transferredWindowIDs.union(
    transferredWindowIDs.map { transientRootWindowID($0, windows: state.windows) } + [rootWindowID]
  )
  // An owner or a dialog already there keeps its place, as in Niri.
  let targetWorkspace = state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
  let settledWindowIDs = targetWorkspace.columns.flatMap(\.windows) + targetWorkspace.floatingWindows
    + (targetWorkspace.scratchpadWindows ?? [])
  let movedWindowIDs = transientDescendants(
    of: chainWindowIDs,
    windows: state.windows
  ).union(chainWindowIDs).subtracting(settledWindowIDs)
  let auxiliaryTiledColumns = groupedTiledColumns(
    moving: movedWindowIDs,
    excluding: transferredWindowIDs,
    to: targetMonitorID,
    viewports: viewports.merging(monitorFrames) { viewport, _ in viewport },
    state: state
  )
  let topologyWindowIDs = state.monitors.flatMap(\.workspaces).flatMap {
    $0.columns.flatMap(\.windows) + $0.floatingWindows
  }
  let orderedMovedWindowIDs =
    topologyWindowIDs.filter(movedWindowIDs.contains)
      + movedWindowIDs.subtracting(topologyWindowIDs).sorted {
        $0.rawValue < $1.rawValue
      }

  if let movedColumnIndex {
    state.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex]
      .columns.remove(at: movedColumnIndex)
    let remainingColumnCount = state.monitors[sourceMonitorIndex]
      .workspaces[sourceWorkspaceIndex].columns.count
    state.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex]
      .focusedColumn =
      remainingColumnCount == 0
        ? 0
        : min(
          state.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex]
            .focusedColumn,
          remainingColumnCount - 1
        )
    repairWorkspaceScroll(
      &state.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex],
      settings: sourceSettings
    )
  } else if rootColumnIndex != nil {
    removeWindow(
      rootWindowID,
      from: &state.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex],
      settings: sourceSettings
    )
  }
  for windowID in orderedMovedWindowIDs where !transferredWindowIDs.contains(windowID) {
    removeWindowFromEveryWorkspace(windowID, state: &state)
  }

  if revealsOwner {
    revealOwner(of: selectedWindowID, in: targetWorkspaceIndex, on: targetMonitorIndex, state: &state)
  }
  let sourceViewport = viewports[sourceMonitorID] ?? monitorFrames[sourceMonitorID]
  let targetViewport = viewports[targetMonitorID] ?? monitorFrames[targetMonitorID]
  let widthScale = state.displayWidthScale(
    from: sourceMonitorID, to: targetMonitorID,
    sourceViewport: sourceViewport, targetViewport: targetViewport)
  var transferredColumnIndex: Int?
  if var column = transferredColumn {
    widthScale.apply(to: &column)
    // The target monitor's own column pinned to that edge keeps its place.
    if let pin = column.pin, pinnedColumnIndices(
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex].columns)[pin] != nil
    {
      column.pin = nil
    }
    let insertionIndex = min(
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .focusedColumn + 1,
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .columns.count
    )
    state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .columns.insert(column, at: insertionIndex)
    state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .focusedColumn = insertionIndex
    state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .focusedLayer = .tiled
    transferredColumnIndex = insertionIndex
  }

  let auxiliaryWindowIDs = orderedMovedWindowIDs.filter {
    !transferredWindowIDs.contains($0)
  }
  var auxiliaryColumnInsertionIndex = transferredColumnIndex.map { $0 + 1 }
  for windowID in auxiliaryWindowIDs {
    if state.windows[windowID]?.floating == true
      && state.windows[windowID]?.forceTiling != true
    {
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .floatingWindows.append(windowID)
    } else if let column = auxiliaryTiledColumns.byFirstWindowID[windowID] {
      let insertionIndex = min(
        auxiliaryColumnInsertionIndex
          ?? state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
            .focusedColumn + 1,
        state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
          .columns.count
      )
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .columns.insert(column, at: insertionIndex)
      auxiliaryColumnInsertionIndex = insertionIndex + 1
      if column.windows.contains(selectedWindowID) {
        state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
          .focusedColumn = insertionIndex
      }
    } else if auxiliaryTiledColumns.windowIDs.contains(windowID) {
      continue
    } else {
      insertNewWindow(
        windowID,
        into: &state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex],
        settings: targetSettings,
        focusInsertedWindow: windowID == selectedWindowID
      )
    }
  }
  if auxiliaryWindowIDs.contains(selectedWindowID),
    let selectedIndex = state.monitors[targetMonitorIndex]
      .workspaces[targetWorkspaceIndex].floatingWindows.firstIndex(of: selectedWindowID)
  {
    state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .focusedFloatingWindow = selectedIndex
    state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .focusedLayer = .floating
    // An owner the dialog brought along only has its column now.
    revealOwner(of: selectedWindowID, in: targetWorkspaceIndex, on: targetMonitorIndex, state: &state)
  } else if auxiliaryWindowIDs.contains(selectedWindowID) {
    state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .focusedLayer = .tiled
  }
  if follow {
    state.monitors[targetMonitorIndex].activeWorkspace =
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex].id
  }
  repairWorkspaceScroll(
    &state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex],
    settings: targetSettings
  )
  for windowID in orderedMovedWindowIDs {
    if let placement = state.suspendedTiledPlacements[windowID] {
      if preservesUserFloatingPlacement
        || state.windows[windowID]?.floatingOrigin == .automatic
      {
        var column = placement.column
        widthScale.apply(to: &column)
        state.suspendedTiledPlacements[windowID] = placement.relocated(
          monitorID: targetMonitorID,
          workspaceID: state.monitors[targetMonitorIndex]
            .workspaces[targetWorkspaceIndex].id,
          columnIndex: transferredColumnIndex ?? placement.columnIndex,
          column: column
        )
      } else {
        state.suspendedTiledPlacements[windowID] = nil
      }
    }
    if let placement = state.nativeFullscreenTiledPlacements[windowID] {
      var column = placement.column
      widthScale.apply(to: &column)
      var moved = placement.relocated(
        monitorID: targetMonitorID,
        workspaceID: state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex].id,
        columnIndex: transferredColumnIndex,
        column: column
      )
      // The offset belongs to the strip it left.
      moved.scrollOffset = nil
      state.nativeFullscreenTiledPlacements[windowID] = moved
    }
    state.windows[windowID]?.monitorID = targetMonitorID
    if state.windows[windowID]?.floating == true,
      let sourceViewport,
      let targetViewport,
      let frame = state.windows[windowID]?.frame
    {
      state.windows[windowID]?.frame = rebasedFloatingFrame(
        frame,
        from: sourceViewport,
        to: targetViewport
      )
    }
  }
  state.maintainWorkspaceLifecycle()
}

func workspaceID(for target: WorkspaceTarget) -> WorkspaceID {
  switch target {
  case .named(let name):
    WorkspaceID(rawValue: name)
  case .position(let position):
    WorkspaceID(rawValue: "position-\(position)")
  case .relative(let direction):
    WorkspaceID(rawValue: direction.rawValue)
  case .lastActive:
    WorkspaceID(rawValue: "previous")
  }
}

func reorderActiveWorkspace(
  _ direction: Direction,
  monitorIndex: Int,
  state: inout RuntimeState
) throws {
  guard
    let sourceIndex = state.monitors[monitorIndex].workspaces.firstIndex(where: {
      $0.id == state.monitors[monitorIndex].activeWorkspace
    })
  else {
    throw ReducerError.unknownWorkspace(state.monitors[monitorIndex].activeWorkspace)
  }
  guard state.monitors[monitorIndex].workspaces[sourceIndex].kind != .trailing else { return }
  let targetIndex: Int
  switch direction {
  case .up:
    targetIndex = sourceIndex - 1
  case .down:
    targetIndex = sourceIndex + 1
  default:
    return
  }
  guard targetIndex >= 0,
    targetIndex < state.monitors[monitorIndex].workspaces.count,
    state.monitors[monitorIndex].workspaces[targetIndex].kind != .trailing
  else { return }
  state.monitors[monitorIndex].workspaces.swapAt(sourceIndex, targetIndex)
  state.refreshAffinityPositions(on: monitorIndex)
}

func moveActiveWorkspaceToMonitor(
  _ direction: Direction,
  sourceMonitorIndex: Int,
  monitorFrames: [MonitorID: Rect],
  viewports: [MonitorID: Rect],
  state: inout RuntimeState
) throws {
  let sourceMonitorID = state.monitors[sourceMonitorIndex].id
  guard
    let targetMonitorID = spatialMonitor(
      from: sourceMonitorID,
      toward: direction,
      frames: monitorFrames
    ),
    let targetMonitorIndex = state.monitors.firstIndex(where: {
      $0.id == targetMonitorID
    }),
    let sourceWorkspaceIndex = state.monitors[sourceMonitorIndex].workspaces.firstIndex(where: {
      $0.id == state.monitors[sourceMonitorIndex].activeWorkspace
    }),
    state.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex].kind != .trailing
  else { return }

  var workspace = state.monitors[sourceMonitorIndex].workspaces.remove(
    at: sourceWorkspaceIndex
  )
  // The display's pinned columns stay behind.
  let pinned = removeDisplayPinnedColumns(from: &workspace)
  let sourceViewport = viewports[sourceMonitorID] ?? monitorFrames[sourceMonitorID]
  let targetViewport = viewports[targetMonitorID] ?? monitorFrames[targetMonitorID]
  let widthScale = state.displayWidthScale(
    from: sourceMonitorID, to: targetMonitorID,
    sourceViewport: sourceViewport, targetViewport: targetViewport)
  widthScale.apply(to: &workspace)
  workspace.affinity = targetMonitorID
  workspace.affinityPosition = state.monitors[targetMonitorIndex].workspaces.count - 1
  let targetWorkspaceIndex =
    state.monitors[targetMonitorIndex].workspaces.firstIndex(where: {
      $0.kind == .trailing
    }) ?? state.monitors[targetMonitorIndex].workspaces.count
  state.monitors[targetMonitorIndex].workspaces.insert(workspace, at: targetWorkspaceIndex)
  state.monitors[targetMonitorIndex].activeWorkspace = workspace.id
  if !state.monitors[sourceMonitorIndex].workspaces.isEmpty {
    let activeIndex = min(sourceWorkspaceIndex, state.monitors[sourceMonitorIndex].workspaces.count - 1)
    state.monitors[sourceMonitorIndex].activeWorkspace =
      state.monitors[sourceMonitorIndex].workspaces[activeIndex].id
    for column in pinned {
      insertPinnedColumn(
        column, into: &state.monitors[sourceMonitorIndex].workspaces[activeIndex],
        settings: state.layout(on: sourceMonitorID))
    }
  }
  let movedWindowIDs = workspace.columns.flatMap(\.windows) + workspace.floatingWindows
  for windowID in movedWindowIDs {
    state.windows[windowID]?.monitorID = targetMonitorID
    if state.windows[windowID]?.floating == true,
      let sourceViewport, let targetViewport,
      let frame = state.windows[windowID]?.frame
    {
      state.windows[windowID]?.frame = rebasedFloatingFrame(
        frame, from: sourceViewport, to: targetViewport
      )
    }
    if let placement = state.suspendedTiledPlacements[windowID] {
      var column = placement.column
      widthScale.apply(to: &column)
      state.suspendedTiledPlacements[windowID] = placement.relocated(
        monitorID: targetMonitorID,
        workspaceID: workspace.id,
        column: column
      )
    }
    if let placement = state.nativeFullscreenTiledPlacements[windowID] {
      var column = placement.column
      widthScale.apply(to: &column)
      state.nativeFullscreenTiledPlacements[windowID] = placement.relocated(
        monitorID: targetMonitorID,
        workspaceID: workspace.id,
        column: column
      )
    }
  }
  state.refreshAffinityPositions(on: sourceMonitorIndex)
  state.refreshAffinityPositions(on: targetMonitorIndex)
  state.maintainWorkspaceLifecycle()
}
