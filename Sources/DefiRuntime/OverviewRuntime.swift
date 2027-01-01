import DefiCore
import DefiModel

public struct OverviewWindowIntent: Equatable, Sendable {
  public let windowID: WindowID
  public let expectedAppID: String
  public let sourceMonitorID: MonitorID
  public let sourceWorkspaceID: WorkspaceID

  public init(
    windowID: WindowID,
    expectedAppID: String,
    sourceMonitorID: MonitorID,
    sourceWorkspaceID: WorkspaceID
  ) {
    self.windowID = windowID
    self.expectedAppID = expectedAppID
    self.sourceMonitorID = sourceMonitorID
    self.sourceWorkspaceID = sourceWorkspaceID
  }
}

public struct OverviewDropResult: Equatable, Sendable {
  public let monitorID: MonitorID
  public let workspaceID: WorkspaceID
  public let focusedWindowID: WindowID
  public let floatingFrameUpdates: [WindowID: Rect]

  public init(
    monitorID: MonitorID,
    workspaceID: WorkspaceID,
    focusedWindowID: WindowID,
    floatingFrameUpdates: [WindowID: Rect] = [:]
  ) {
    self.monitorID = monitorID
    self.workspaceID = workspaceID
    self.focusedWindowID = focusedWindowID
    self.floatingFrameUpdates = floatingFrameUpdates
  }
}

public enum OverviewRuntimeError: Error, Equatable, Sendable {
  case staleWindow(WindowID)
  case staleSource(WindowID)
  case transientWindow(WindowID)
  case nativeFullscreen(WindowID)
  case unknownMonitor(MonitorID)
  case unknownWorkspace(WorkspaceID)
  case invalidDropTarget
  case classificationChanged(WindowID)
}

/// Applies a local layout edit without activating the overview's selected workspace.
@discardableResult
public func applyOverviewLayoutCommand(
  _ command: Command,
  intent: OverviewWindowIntent,
  viewports: [MonitorID: Rect],
  displays: [MonitorID: Rect] = [:],
  floatingFrames currentFloatingFrames: [WindowID: Rect] = [:],
  state: inout RuntimeState
) throws -> [WindowID: Rect] {
  guard command.editsSelectedLayout else { throw OverviewRuntimeError.invalidDropTarget }
  _ = try validateOverviewWindow(intent, state: state)
  guard state.windows[intent.windowID]?.transientOwnerID == nil else {
    throw OverviewRuntimeError.transientWindow(intent.windowID)
  }
  guard !state.nativeFullscreenWindowIDs.contains(intent.windowID) else {
    throw OverviewRuntimeError.nativeFullscreen(intent.windowID)
  }
  guard state.windows[intent.windowID]?.floating != true || command == .toggleFloating || command.editsFloatingFrame
  else {
    throw OverviewRuntimeError.invalidDropTarget
  }
  var next = state
  // A parked window's observed frame is not the one it shows at.
  if command.editsFloatingFrame, let frame = currentFloatingFrames[intent.windowID],
    state.windows[intent.windowID]?.floating == true
  {
    next.updateWindowFrame(frame, for: intent.windowID)
  }
  let previousFrame = next.windows[intent.windowID]?.frame
  _ = focusWindow(intent.windowID, state: &next)
  try reduce(command, on: intent.sourceMonitorID, state: &next, viewports: viewports, displays: displays)
  guard let source = state.workspaceLocation(for: intent.sourceWorkspaceID),
    let destination = next.workspaceLocation(for: intent.sourceWorkspaceID)
  else { throw OverviewRuntimeError.unknownWorkspace(intent.sourceWorkspaceID) }
  var floatingFrames: [WindowID: Rect] = [:]
  if command == .toggleFloating, state.windows[intent.windowID]?.floating == false,
    let frame = next.windows[intent.windowID]?.frame
  {
    floatingFrames[intent.windowID] = frame
  }
  if command.editsFloatingFrame, state.windows[intent.windowID]?.floating == true,
    let frame = next.windows[intent.windowID]?.frame, frame != previousFrame
  {
    floatingFrames[intent.windowID] = frame
  }
  // Local edits cannot transfer windows or workspaces. Preserve the original
  // topology and activation, including an active empty trailing workspace.
  let original = state.monitors[source.monitorIndex].workspaces[source.workspaceIndex]
  var edited = next.monitors[destination.monitorIndex].workspaces[destination.workspaceIndex]
  // Selecting a window on an inactive workspace activates it in `next`, which carries the
  // monitor's pinned columns and shown scratchpad there; they stay where they were.
  let originalWindows = Set(
    original.columns.flatMap(\.windows) + original.floatingWindows + (original.scratchpadWindows ?? []))
  for edge in ColumnPin.display {
    if let pinned = pinnedColumnIndices(edited.columns)[edge],
      !edited.columns[pinned].windows.contains(where: { originalWindows.contains($0) || $0 == intent.windowID })
    {
      _ = removePinnedColumn(edge, from: &edited)
    }
  }
  // Pinning the edited column put the carried one back in this strip.
  for windowID in edited.columns.flatMap(\.windows) where !originalWindows.contains(windowID) {
    removeWindow(windowID, from: &edited, settings: next.layout(on: intent.sourceMonitorID))
  }
  let selectedFloating = edited.focusedFloatingWindowID
  edited.floatingWindows.removeAll { !originalWindows.contains($0) && $0 != intent.windowID }
  edited.focusedFloatingWindow = selectedFloating.flatMap(edited.floatingWindows.firstIndex(of:)) ?? 0
  let parked = edited.scratchpadWindows?.filter(originalWindows.contains) ?? []
  edited.scratchpadWindows = parked.isEmpty ? nil : parked
  // An edge has one pinned column: the edited one takes over from the active workspace's.
  if original.id != state.monitors[source.monitorIndex].activeWorkspace,
    let active = state.workspaceLocation(for: state.monitors[source.monitorIndex].activeWorkspace)
  {
    for edge in pinnedColumnIndices(edited.columns).keys where !edge.staysOnWorkspace {
      if let pinned = pinnedColumnIndices(
        state.monitors[active.monitorIndex].workspaces[active.workspaceIndex].columns)[edge]
      {
        state.monitors[active.monitorIndex].workspaces[active.workspaceIndex].columns[pinned].pin = nil
      }
    }
  }
  state.monitors[source.monitorIndex].workspaces[source.workspaceIndex] = edited
  state.windows = next.windows
  state.pendingNativeFullscreenWidthResetWindowIDs = next.pendingNativeFullscreenWidthResetWindowIDs
  state.suspendedTiledPlacements[intent.windowID] = next.suspendedTiledPlacements[intent.windowID]
  state.lastFloatingFrames = next.lastFloatingFrames
  state.maintainWorkspaceLifecycle()
  return floatingFrames
}

/// Applies a layout edit to `windowID` as if it were selected, then hands the selection back
/// to the window that held it, so focus, the active workspace, the shown tabs, and the strip's
/// position stay as they were.
@discardableResult
public func applyLayoutCommand(
  _ command: Command,
  toWindow windowID: WindowID,
  viewports: [MonitorID: Rect],
  displays: [MonitorID: Rect] = [:],
  floatingFrames: [WindowID: Rect] = [:],
  state: inout RuntimeState
) throws -> [WindowID: Rect] {
  guard let window = state.windows[windowID], let location = state.location(containing: windowID),
    let source = state.workspaceLocation(for: location.workspaceID)
  else { throw OverviewRuntimeError.staleWindow(windowID) }
  let previous = state.monitors[source.monitorIndex].workspaces[source.workspaceIndex]
  let frames = try applyOverviewLayoutCommand(command, intent: OverviewWindowIntent(
    windowID: windowID, expectedAppID: window.appID,
    sourceMonitorID: location.monitorID, sourceWorkspaceID: location.workspaceID
  ), viewports: viewports, displays: displays, floatingFrames: floatingFrames, state: &state)
  guard let selected = previous.selectedWindowID, selected != windowID,
    let edited = state.workspaceLocation(for: location.workspaceID)
  else { return frames }
  var workspace = state.monitors[edited.monitorIndex].workspaces[edited.workspaceIndex]
  let shown = previous.columns.map { column in
    column.windows.indices.contains(column.focusedWindow) ? column.windows[column.focusedWindow] : nil
  }
  for index in workspace.columns.indices {
    // A swap brings another column's shown window here: the column's own comes first.
    let candidates = (shown.indices.contains(index) ? [shown[index]] : []) + shown
    let windows = workspace.columns[index].windows
    if let window = candidates.compactMap({ $0 }).first(where: { $0 != windowID && windows.contains($0) }),
      let row = windows.firstIndex(of: window)
    {
      workspace.columns[index].focusedWindow = row
    }
  }
  // Behind a floating selection, the column stays selected when the edited window leaves it.
  if let focused = previous.focusedTiledWindowID {
    let candidates = [focused] + previous.columns[previous.focusedColumn].windows
    let anchor = candidates.first { $0 != windowID } ?? focused
    if let column = workspace.columns.firstIndex(where: { $0.windows.contains(anchor) }) {
      workspace.focusedColumn = column
    }
  }
  if let floatingIndex = workspace.floatingWindows.firstIndex(of: selected) {
    workspace.focusedLayer = .floating
    workspace.focusedFloatingWindow = floatingIndex
  } else if let column = workspace.columns.firstIndex(where: { $0.windows.contains(selected) }),
    let row = workspace.columns[column].windows.firstIndex(of: selected)
  {
    workspace.focusedLayer = .tiled
    workspace.focusedColumn = column
    workspace.columns[column].focusedWindow = row
  }
  workspace.scrollOffset = previous.scrollOffset
  workspace.targetScrollOffset = previous.targetScrollOffset
  workspace.scrollFocus = previous.scrollFocus
  workspace.focusReturn = previous.focusReturn
  state.monitors[edited.monitorIndex].workspaces[edited.workspaceIndex] = workspace
  return frames
}

@discardableResult
public func focusOverviewWindow(
  _ intent: OverviewWindowIntent,
  state: inout RuntimeState
) throws -> MonitorID {
  let location = try validateOverviewWindow(intent, state: state)
  _ = focusWindow(intent.windowID, state: &state)
  return location.monitorID
}

@discardableResult
public func focusOverviewWorkspace(
  monitorID: MonitorID,
  workspaceID: WorkspaceID,
  state: inout RuntimeState
) throws -> WindowID? {
  guard let monitorIndex = state.monitors.firstIndex(where: { $0.id == monitorID })
  else { throw OverviewRuntimeError.unknownMonitor(monitorID) }
  guard
    state.monitors[monitorIndex].workspaces.contains(where: {
    $0.id == workspaceID
    })
  else { throw OverviewRuntimeError.unknownWorkspace(workspaceID) }
  state.monitors[monitorIndex].activeWorkspace = workspaceID
  state.maintainWorkspaceLifecycle()
  return state.selectedWindowID(on: monitorID)
}

public func applyOverviewDrop(
  _ intent: OverviewWindowIntent,
  target: OverviewDropTarget,
  viewports: [MonitorID: Rect],
  floatingFrames: [WindowID: Rect] = [:],
  state: inout RuntimeState
) throws -> OverviewDropResult {
  if case .newWorkspace(let monitorID, let index) = target {
    guard let monitorIndex = state.monitors.firstIndex(where: { $0.id == monitorID })
    else { throw OverviewRuntimeError.unknownMonitor(monitorID) }
    guard index >= 0 else { throw OverviewRuntimeError.invalidDropTarget }
    var next = state
    let workspaceID = next.insertOrdinaryWorkspace(at: index, on: monitorIndex)
    let resolved: OverviewDropTarget
    if state.monitors.contains(where: { $0.workspaces.contains { $0.floatingWindows.contains(intent.windowID) } }) {
      // A floating window keeps its size and its relative place on the screen.
      guard let viewport = viewports[intent.sourceMonitorID], let target = viewports[monitorID],
        let frame = floatingFrames[intent.windowID] ?? state.windows[intent.windowID]?.frame,
        viewport.width > 0, viewport.height > 0, target.width > 0, target.height > 0
      else { throw OverviewRuntimeError.invalidDropTarget }
      let width = min(frame.width / target.width, 1), height = min(frame.height / target.height, 1)
      resolved = .floating(monitorID: monitorID, workspaceID: workspaceID, relativeFrame: Rect(
        x: min((frame.x - viewport.x) / viewport.width, 1 - width),
        y: min((frame.y - viewport.y) / viewport.height, 1 - height),
        width: width, height: height))
    } else {
      resolved = .newColumn(monitorID: monitorID, workspaceID: workspaceID, columnIndex: 0)
    }
    let result = try applyOverviewDrop(
      intent, target: resolved, viewports: viewports, floatingFrames: floatingFrames, state: &next)
    state = next
    return result
  }
  let sourceLocation = try validateOverviewWindow(intent, state: state)
  guard state.windows[intent.windowID]?.transientOwnerID == nil else {
    throw OverviewRuntimeError.transientWindow(intent.windowID)
  }
  let rootWindowID = transientRootWindowID(intent.windowID, windows: state.windows)
  guard rootWindowID == intent.windowID else {
    throw OverviewRuntimeError.transientWindow(intent.windowID)
  }
  let movedWindowIDs = transientDescendants(
    of: [rootWindowID],
    windows: state.windows
  ).union([rootWindowID])
  if let fullscreenID = movedWindowIDs.first(where: {
    state.nativeFullscreenWindowIDs.contains($0)
  }) {
    throw OverviewRuntimeError.nativeFullscreen(fullscreenID)
  }

  let destination = try validatedDestination(target, state: state)
  let sourceFloatingWindowIDs = Set(
    state.monitors.flatMap(\.workspaces).flatMap(\.floatingWindows)
  )
  let sourceIsFloating = sourceFloatingWindowIDs.contains(intent.windowID)
  if sourceIsFloating {
    guard case .floating = target else {
      throw OverviewRuntimeError.classificationChanged(intent.windowID)
    }
  } else if case .floating = target {
    throw OverviewRuntimeError.classificationChanged(intent.windowID)
  }

  var next = state
  guard let sourceMonitorIndex = next.monitors.firstIndex(where: {
    $0.id == sourceLocation.monitorID
  }),
    let sourceWorkspaceIndex = next.monitors[sourceMonitorIndex].workspaces.firstIndex(
      where: { $0.id == sourceLocation.workspaceID }
    )
  else { throw OverviewRuntimeError.staleSource(intent.windowID) }
  let sourceWorkspace = next.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex]
  let sourceColumnIndex = sourceWorkspace.columns.firstIndex {
    $0.windows.contains(intent.windowID)
  }
  let sourceWindowIndex = sourceColumnIndex.flatMap {
    sourceWorkspace.columns[$0].windows.firstIndex(of: intent.windowID)
  }
  let sourceColumn = sourceColumnIndex.map { sourceWorkspace.columns[$0] }
  let orderedMovedWindowIDs = next.monitors.flatMap(\.workspaces).flatMap {
    $0.columns.flatMap(\.windows) + $0.floatingWindows
  }.filter(movedWindowIDs.contains)
  let movedTiledColumns = groupedTiledColumns(
    moving: movedWindowIDs,
    excluding: [intent.windowID],
    to: destination.monitorID,
    viewports: viewports,
    state: state
  )

  for windowID in orderedMovedWindowIDs {
    removeWindowFromEveryWorkspace(windowID, state: &next)
  }

  guard let targetMonitorIndex = next.monitors.firstIndex(where: {
    $0.id == destination.monitorID
  }),
    let targetWorkspaceIndex = next.monitors[targetMonitorIndex].workspaces.firstIndex(
      where: { $0.id == destination.workspaceID }
    )
  else { throw OverviewRuntimeError.invalidDropTarget }

  let sameWorkspace = sourceLocation.monitorID == destination.monitorID
    && sourceLocation.workspaceID == destination.workspaceID
  let sourceColumnWasRemoved = sourceColumn?.windows.count == 1
  let sourceViewport = viewports[sourceLocation.monitorID]
  let targetViewport = viewports[destination.monitorID]
  let widthScale = next.displayWidthScale(
    from: sourceLocation.monitorID, to: destination.monitorID,
    sourceViewport: sourceViewport, targetViewport: targetViewport)
  var floatingFrameUpdates: [WindowID: Rect] = [:]

  switch target {
  case .newColumn(_, _, let requestedIndex):
    var insertionIndex = requestedIndex
    if sameWorkspace, sourceColumnWasRemoved,
      let sourceColumnIndex, sourceColumnIndex < insertionIndex
    {
      insertionIndex -= 1
    }
    guard (0...next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .columns.count).contains(insertionIndex)
    else { throw OverviewRuntimeError.invalidDropTarget }
    var column = Column(
      window: intent.windowID,
      width: sourceColumn?.width ?? .fraction(next.layout(on: destination.monitorID).defaultColumnWidth),
      preMaximizedWidth: sourceColumn?.preMaximizedWidth,
      display: sourceColumnWasRemoved ? sourceColumn?.display : next.layout(on: destination.monitorID).newColumnDisplay
    )
    if sourceColumn != nil { widthScale.apply(to: &column) }
    next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .columns.insert(column, at: insertionIndex)
  case .stack(_, _, let requestedColumnIndex, let requestedWindowIndex):
    if sameWorkspace, sourceColumnWasRemoved,
      sourceColumnIndex == requestedColumnIndex, let sourceColumn
    {
      guard (0...next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .columns.count).contains(requestedColumnIndex)
      else { throw OverviewRuntimeError.invalidDropTarget }
      next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .columns.insert(sourceColumn, at: requestedColumnIndex)
      break
    }
    var columnIndex = requestedColumnIndex
    if sameWorkspace, sourceColumnWasRemoved,
      let sourceColumnIndex, sourceColumnIndex < columnIndex
    {
      columnIndex -= 1
    }
    guard next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .columns.indices.contains(columnIndex)
    else { throw OverviewRuntimeError.invalidDropTarget }
    var windowIndex = requestedWindowIndex
    if sameWorkspace, sourceColumnWasRemoved == false,
      sourceColumnIndex == requestedColumnIndex,
      let sourceWindowIndex
    {
      if next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .columns[columnIndex].isTabbed
      {
        windowIndex = sourceWindowIndex
      } else if sourceWindowIndex < windowIndex {
        windowIndex -= 1
      }
    }
    guard (0...next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .columns[columnIndex].windows.count).contains(windowIndex)
    else { throw OverviewRuntimeError.invalidDropTarget }
    next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .columns[columnIndex].windows.insert(intent.windowID, at: windowIndex)
  case .floating(_, _, let relativeFrame):
    guard let viewport = targetViewport,
      relativeFrame.x.isFinite,
      relativeFrame.y.isFinite,
      relativeFrame.width.isFinite,
      relativeFrame.height.isFinite,
      relativeFrame.width > 0,
      relativeFrame.height > 0
    else { throw OverviewRuntimeError.invalidDropTarget }
    let width = min(relativeFrame.width * viewport.width, viewport.width)
    let height = min(relativeFrame.height * viewport.height, viewport.height)
    let frame = Rect(
      x: min(
        max(viewport.x + relativeFrame.x * viewport.width, viewport.x),
        viewport.x + viewport.width - width
      ),
      y: min(
        max(viewport.y + relativeFrame.y * viewport.height, viewport.y),
        viewport.y + viewport.height - height
      ),
      width: width,
      height: height
    )
    next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
      .floatingWindows.append(intent.windowID)
    floatingFrameUpdates[intent.windowID] = frame
    next.windows[intent.windowID]?.frame = frame
  case .newWorkspace:
    throw OverviewRuntimeError.invalidDropTarget
  }

  var auxiliaryColumnInsertionIndex = next.monitors[targetMonitorIndex]
    .workspaces[targetWorkspaceIndex].columns.count
  for windowID in orderedMovedWindowIDs where windowID != intent.windowID {
    if sourceFloatingWindowIDs.contains(windowID) {
      next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .floatingWindows.append(windowID)
      if let previousFrame = floatingFrames[windowID] ?? state.windows[windowID]?.frame,
        let sourceViewport,
        let targetViewport
      {
        let frame = rebasedFloatingFrame(
          previousFrame,
          from: sourceViewport,
          to: targetViewport
        )
        next.windows[windowID]?.frame = frame
        floatingFrameUpdates[windowID] = frame
      }
    } else if let column = movedTiledColumns.byFirstWindowID[windowID] {
      next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex]
        .columns.insert(column, at: auxiliaryColumnInsertionIndex)
      auxiliaryColumnInsertionIndex += 1
    }
  }

  for windowID in orderedMovedWindowIDs {
    next.windows[windowID]?.monitorID = destination.monitorID
    if let placement = next.suspendedTiledPlacements[windowID] {
      if next.windows[windowID]?.floatingOrigin == .automatic {
        var column = placement.column
        widthScale.apply(to: &column)
        next.suspendedTiledPlacements[windowID] = placement.relocated(
          monitorID: destination.monitorID,
          workspaceID: destination.workspaceID,
          column: column
        )
      } else {
        next.suspendedTiledPlacements[windowID] = nil
      }
    }
  }
  repairWorkspaceScroll(
    &next.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex],
    settings: next.layout(on: sourceLocation.monitorID)
  )
  repairWorkspaceScroll(
    &next.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex],
    settings: next.layout(on: destination.monitorID)
  )
  _ = focusWindow(intent.windowID, state: &next)
  next.monitors[targetMonitorIndex].activeWorkspace = destination.workspaceID
  next.maintainWorkspaceLifecycle()
  state = next
  return OverviewDropResult(
    monitorID: destination.monitorID,
    workspaceID: destination.workspaceID,
    focusedWindowID: intent.windowID,
    floatingFrameUpdates: floatingFrameUpdates
  )
}

private func validateOverviewWindow(
  _ intent: OverviewWindowIntent,
  state: RuntimeState
) throws -> (monitorID: MonitorID, workspaceID: WorkspaceID) {
  guard let window = state.windows[intent.windowID],
    window.appID == intent.expectedAppID
  else { throw OverviewRuntimeError.staleWindow(intent.windowID) }
  guard let location = state.location(containing: intent.windowID),
    location.monitorID == intent.sourceMonitorID,
    location.workspaceID == intent.sourceWorkspaceID
  else { throw OverviewRuntimeError.staleSource(intent.windowID) }
  return location
}

private func validatedDestination(
  _ target: OverviewDropTarget,
  state: RuntimeState
) throws -> (monitorID: MonitorID, workspaceID: WorkspaceID) {
  let monitorID: MonitorID
  let workspaceID: WorkspaceID
  switch target {
  case .newColumn(let monitor, let workspace, _),
    .stack(let monitor, let workspace, _, _),
    .floating(let monitor, let workspace, _):
    monitorID = monitor
    workspaceID = workspace
  case .newWorkspace:
    throw OverviewRuntimeError.invalidDropTarget
  }
  guard let monitor = state.monitors.first(where: { $0.id == monitorID })
  else { throw OverviewRuntimeError.unknownMonitor(monitorID) }
  guard monitor.workspaces.contains(where: { $0.id == workspaceID })
  else { throw OverviewRuntimeError.unknownWorkspace(workspaceID) }
  return (monitorID, workspaceID)
}
