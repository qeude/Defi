import DefiConfig
import DefiCore
import DefiModel

@discardableResult
func relocateTransientIfNeeded(
  _ windowID: WindowID,
  viewports: [MonitorID: Rect],
  locations: inout WindowLocationMap,
  state: inout RuntimeState
) -> Bool {
  guard let window = state.windows[windowID],
    let current = locations[windowID] ?? state.location(containing: windowID),
    let target = transientPlacementLocation(
      for: window,
      state: state,
      locations: locations
    ),
    current.monitorID != target.monitorID || current.workspaceID != target.workspaceID,
    let targetMonitorIndex = state.monitors.firstIndex(where: {
      $0.id == target.monitorID
    }),
    let targetWorkspaceIndex = state.monitors[targetMonitorIndex].workspaces.firstIndex(
      where: { $0.id == target.workspaceID }
    )
  else { return false }

  let wasSelected = state.selectedWindowID(on: current.monitorID) == windowID
  let widthScale = state.displayWidthScale(
    from: current.monitorID, to: target.monitorID,
    sourceViewport: viewports[current.monitorID], targetViewport: viewports[target.monitorID])
  var relocatedTiledColumn = state.monitors.first {
    $0.id == current.monitorID
  }?.workspaces.first {
    $0.id == current.workspaceID
  }?.columns.first {
    $0.windows.contains(windowID)
  }.map {
    Column(
      window: windowID,
      width: $0.width,
      preMaximizedWidth: $0.preMaximizedWidth
    )
  }
  if var column = relocatedTiledColumn {
    widthScale.apply(to: &column)
    relocatedTiledColumn = column
  }
  removeWindowFromEveryWorkspace(windowID, state: &state)
  if window.floating && !window.forceTiling {
    state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .floatingWindows.append(windowID)
    if wasSelected {
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .focusedFloatingWindow = state.monitors[targetMonitorIndex]
        .workspaces[targetWorkspaceIndex].floatingWindows.count - 1
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .focusedLayer = .floating
    }
  } else {
    let settings = state.layout(on: target.monitorID)
    insertNewWindow(
      windowID,
      width: relocatedTiledColumn?.width
        ?? .fraction(settings.defaultColumnWidth),
      into: &state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex],
      settings: settings,
      focusInsertedWindow: wasSelected
    )
    if let preMaximizedWidth = relocatedTiledColumn?.preMaximizedWidth,
      let columnIndex = state.monitors[targetMonitorIndex]
        .workspaces[targetWorkspaceIndex].columns.firstIndex(where: {
          $0.windows.contains(windowID)
        })
    {
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .columns[columnIndex].preMaximizedWidth = preMaximizedWidth
    }
    if wasSelected {
      state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .focusedLayer = .tiled
    }
  }
  if wasSelected {
    state.monitors[targetMonitorIndex].activeWorkspace = target.workspaceID
  }
  if let placement = state.suspendedTiledPlacements[windowID] {
    var column = placement.column
    widthScale.apply(to: &column)
    state.suspendedTiledPlacements[windowID] = placement.relocated(
      monitorID: target.monitorID,
      workspaceID: target.workspaceID,
      column: column
    )
  }
  state.windows[windowID]?.monitorID = target.monitorID
  locations[windowID] = (target.monitorID, target.workspaceID)
  return true
}

/// The windows of each column, without a floating window in native fullscreen: its column is temporary.
private func columnWindows(_ workspace: Workspace, state: RuntimeState) -> [[WindowID]] {
  workspace.columns.map { $0.windows.filter { !state.nativeFullscreenFloatingWindowIDs.contains($0) } }
}

func reclassifyTiledWindowAsAutomaticFloater(
  _ windowID: WindowID,
  state: inout RuntimeState
) {
  guard let location = state.location(containing: windowID),
    let monitorIndex = state.monitors.firstIndex(where: { $0.id == location.monitorID }),
    let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(
      where: { $0.id == location.workspaceID }
    )
  else {
    return
  }

  var workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
  guard let columnIndex = workspace.columns.firstIndex(where: {
    $0.windows.contains(windowID)
  }),
    let windowIndex = workspace.columns[columnIndex].windows.firstIndex(of: windowID)
  else { return }
  let priorPlacement = state.suspendedTiledPlacements.values.first {
    $0.monitorID == location.monitorID
      && $0.workspaceID == location.workspaceID
      && $0.column.windows.contains(windowID)
  }
  let originalColumn = priorPlacement?.column ?? workspace.columns[columnIndex]
  let liftedIDs = state.suspendedTiledPlacements.filter {
    $0.value.monitorID == location.monitorID && $0.value.workspaceID == location.workspaceID
  }.map(\.key).sorted { $0.rawValue < $1.rawValue }
  var columnOrder = columnWindows(workspace, state: state)
  for liftedID in liftedIDs where !columnOrder.contains(where: { $0.contains(liftedID) }) {
    guard let placement = state.suspendedTiledPlacements[liftedID] else { continue }
    if let index = columnOrder.firstIndex(where: { $0.contains(where: placement.column.windows.contains) }) {
      columnOrder[index].append(liftedID)
    } else {
      let index = placement.columnOrder.map { insertionIndex(of: liftedID, in: columnOrder, order: $0) }
        ?? min(placement.columnIndex, columnOrder.count)
      columnOrder.insert([liftedID], at: index)
    }
  }
  let originalColumnIndex = columnOrder.firstIndex { $0.contains(windowID) } ?? columnIndex
  state.suspendedTiledPlacements[windowID] =
    (priorPlacement
      ?? SuspendedTiledPlacement(
        monitorID: location.monitorID,
        workspaceID: location.workspaceID,
        columnIndex: originalColumnIndex,
        windowIndex: windowIndex,
        column: originalColumn
      )).relocated(
        monitorID: location.monitorID,
        workspaceID: location.workspaceID,
        columnIndex: priorPlacement?.columnIndex ?? originalColumnIndex,
        windowIndex: originalColumn.windows.firstIndex(of: windowID) ?? windowIndex,
        column: originalColumn
      )
  // One order for them all: those lifted earlier learn of the columns opened since.
  for id in liftedIDs + [windowID] { state.suspendedTiledPlacements[id]?.columnOrder = columnOrder }
  let selectedTiledWindowID = workspace.columns.indices.contains(workspace.focusedColumn)
    && workspace.columns[workspace.focusedColumn].windows.indices.contains(
      workspace.columns[workspace.focusedColumn].focusedWindow
    )
    ? workspace.columns[workspace.focusedColumn].windows[
      workspace.columns[workspace.focusedColumn].focusedWindow
    ]
    : nil
  let wasFocused = workspace.focusedLayer == .tiled
    && selectedTiledWindowID == windowID
  let previousTargetScrollOffset = workspace.targetScrollOffset
  removeWindow(windowID, from: &workspace, settings: state.layout(on: location.monitorID))
  workspace.floatingWindows.append(windowID)
  if wasFocused {
    workspace.focusedFloatingWindow = workspace.floatingWindows.count - 1
    workspace.focusedLayer = .floating
  } else if let selectedTiledWindowID,
    let columnIndex = workspace.columns.firstIndex(where: {
      $0.windows.contains(selectedTiledWindowID)
    }),
    let windowIndex = workspace.columns[columnIndex].windows.firstIndex(
      of: selectedTiledWindowID
    )
  {
    workspace.focusedColumn = columnIndex
    workspace.columns[columnIndex].focusedWindow = windowIndex
    workspace.targetScrollOffset = previousTargetScrollOffset
  }
  state.monitors[monitorIndex].workspaces[workspaceIndex] = workspace
}

private func focusedWindowAfterSuspension(
  _ placement: SuspendedTiledPlacement,
  windowID: WindowID
) -> WindowID? {
  let survivingWindows = placement.column.windows.filter { $0 != windowID }
  guard !survivingWindows.isEmpty else { return nil }
  guard placement.column.windows.indices.contains(placement.column.focusedWindow) else {
    return survivingWindows[0]
  }
  let savedFocusedWindowID = placement.column.windows[placement.column.focusedWindow]
  guard savedFocusedWindowID == windowID else {
    return savedFocusedWindowID
  }
  return survivingWindows[
    min(placement.column.focusedWindow, survivingWindows.count - 1)
  ]
}

func reclassifyAutomaticWindow(
  _ windowID: WindowID,
  observedFloating: Bool,
  state: inout RuntimeState
) {
  guard !observedFloating,
    let location = state.location(containing: windowID),
    let monitorIndex = state.monitors.firstIndex(where: { $0.id == location.monitorID }),
    let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(
      where: { $0.id == location.workspaceID }
    )
  else {
    return
  }

  var workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
  let wasFocused = workspace.focusedLayer == .floating
    && workspace.floatingWindows.indices.contains(workspace.focusedFloatingWindow)
    && workspace.floatingWindows[workspace.focusedFloatingWindow] == windowID
  let previouslySelectedTiledWindowID = workspace.columns.indices.contains(
    workspace.focusedColumn
  ) && workspace.columns[workspace.focusedColumn].windows.indices.contains(
    workspace.columns[workspace.focusedColumn].focusedWindow
  )
    ? workspace.columns[workspace.focusedColumn].windows[
      workspace.columns[workspace.focusedColumn].focusedWindow
    ]
    : nil
  let previousTargetScrollOffset = workspace.targetScrollOffset
  removeWindow(windowID, from: &workspace, settings: state.layout(on: location.monitorID))
  let suspendedPlacement = state.suspendedTiledPlacements.removeValue(forKey: windowID)
  if let placement = suspendedPlacement,
    placement.monitorID == location.monitorID,
    placement.workspaceID == location.workspaceID
  {
    let siblings = Set(placement.column.windows.filter { $0 != windowID })
    if let columnIndex = workspace.columns.firstIndex(where: {
      !$0.windows.allSatisfy { !siblings.contains($0) }
    }) {
      let focusedWindowID = placement.column.windows.indices.contains(
        placement.column.focusedWindow
      ) ? placement.column.windows[placement.column.focusedWindow] : nil
      let expectedFocusedWindowID = focusedWindowAfterSuspension(
        placement,
        windowID: windowID
      )
      let currentFocusedWindowID = workspace.columns[columnIndex].windows.indices.contains(
        workspace.columns[columnIndex].focusedWindow
      ) ? workspace.columns[columnIndex].windows[
        workspace.columns[columnIndex].focusedWindow
      ] : nil
      let insertionIndex = workspace.columns[columnIndex].windows.firstIndex { siblingID in
        guard let siblingIndex = placement.column.windows.firstIndex(of: siblingID) else {
          return false
        }
        return siblingIndex > placement.windowIndex
      } ?? workspace.columns[columnIndex].windows.count
      workspace.columns[columnIndex].windows.insert(
        windowID,
        at: insertionIndex
      )
      if let height = placement.column.windowHeights?[windowID] {
        workspace.columns[columnIndex].windowHeights?[windowID] = height
      }
      if let currentFocusedWindowID,
        let currentFocusedWindow = workspace.columns[columnIndex].windows.firstIndex(
          of: currentFocusedWindowID
        )
      {
        workspace.columns[columnIndex].focusedWindow = currentFocusedWindow
        if currentFocusedWindowID == expectedFocusedWindowID,
          let focusedWindowID,
          let focusedWindow = workspace.columns[columnIndex].windows.firstIndex(
            of: focusedWindowID
          )
        {
          workspace.columns[columnIndex].focusedWindow = focusedWindow
        }
      } else if let focusedWindowID,
        let focusedWindow = workspace.columns[columnIndex].windows.firstIndex(
          of: focusedWindowID
        )
      {
        workspace.columns[columnIndex].focusedWindow = focusedWindow
      }
    } else {
      var column = placement.column
      column.windows = [windowID]
      column.focusedWindow = 0
      // One pinned column per edge: one pinned meanwhile keeps it.
      if let pin = column.pin, pinnedColumnIndices(workspace.columns)[pin] != nil { column.pin = nil }
      workspace.columns.insert(
        column,
        at: placement.columnOrder.map {
          insertionIndex(of: windowID, in: columnWindows(workspace, state: state), order: $0)
        } ?? min(placement.columnIndex, workspace.columns.count)
      )
    }
  } else {
    insertNewWindow(windowID, into: &workspace, settings: state.layout(on: location.monitorID))
  }
  if wasFocused {
    workspace.focusedLayer = .tiled
    if let columnIndex = workspace.columns.firstIndex(where: {
      $0.windows.contains(windowID)
    }),
      let windowIndex = workspace.columns[columnIndex].windows.firstIndex(of: windowID)
    {
      workspace.focusedColumn = columnIndex
      workspace.columns[columnIndex].focusedWindow = windowIndex
    }
  } else if let previouslySelectedTiledWindowID,
    let columnIndex = workspace.columns.firstIndex(where: {
      $0.windows.contains(previouslySelectedTiledWindowID)
    }),
    let windowIndex = workspace.columns[columnIndex].windows.firstIndex(
      of: previouslySelectedTiledWindowID
    )
  {
    workspace.focusedColumn = columnIndex
    workspace.columns[columnIndex].focusedWindow = windowIndex
    workspace.targetScrollOffset = previousTargetScrollOffset
  }
  state.monitors[monitorIndex].workspaces[workspaceIndex] = workspace
}

