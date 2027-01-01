import DefiConfig
import DefiCore
import DefiModel

public enum RuntimeCommand: Equatable, Sendable {
  case setReservedEdges([MonitorID: ReservedEdges])
  case clearReservedEdges([MonitorID])
}

public enum ReducerError: Error, Equatable, CustomStringConvertible, Sendable {
  case noMonitor
  case unknownMonitor(MonitorID)
  case unknownWorkspace(WorkspaceID)
  case noFocusedWindow
  case unknownWindow(WindowID)
  case layout(LayoutError)
  case stackConstraint(StackRejection)
  case pinnedColumnStays
  case noRoomToPin
  case scratchpadWindowStays

  public var description: String {
    switch self {
    case .noMonitor: "no monitor"
    case .unknownMonitor(let monitorID): "unknown monitor: \(monitorID)"
    case .unknownWorkspace(let id): "unknown workspace: \(id)"
    case .noFocusedWindow: "no focused window"
    case .unknownWindow(let id): "unknown window: \(id.rawValue)"
    case .layout(let error): "layout error: \(error)"
    case .stackConstraint(let rejection): "cannot join: \(rejection)"
    case .pinnedColumnStays: "the pinned column shows on every workspace; unpin it to move it"
    case .noRoomToPin: "the columns already pinned, here or on another workspace, leave no room for this one; narrow or unpin one first"
    case .scratchpadWindowStays:
      "scratchpad windows follow you to every workspace; take the window out of the scratchpad to move it"
    }
  }
}

public func reduce(
  _ command: RuntimeCommand,
  state: inout RuntimeState
) throws {
  let monitorIDs: [MonitorID]
  switch command {
  case .setReservedEdges(let edges):
    monitorIDs = Array(edges.keys)
  case .clearReservedEdges(let ids):
    monitorIDs = ids
  }
  for monitorID in monitorIDs {
    guard state.monitors.contains(where: { $0.id == monitorID }) else {
      throw ReducerError.unknownMonitor(monitorID)
    }
  }

  switch command {
  case .setReservedEdges(let edges):
    state.reservedEdgesByMonitor.merge(edges) { _, next in next }
  case .clearReservedEdges(let monitorIDs):
    for monitorID in monitorIDs {
      state.reservedEdgesByMonitor[monitorID] = nil
    }
  }
}

/// Binds a command whose meaning depends on the selection to the concrete command it
/// is in `state`. The daemon calls this before it classifies a command, because the
/// workspace transition and focus machinery read the concrete command. Idempotent.
public func resolvedCommand(
  _ command: Command,
  on monitorID: MonitorID?,
  state: RuntimeState,
  monitorFrames: [MonitorID: Rect] = [:]
) -> Command {
  if let monitor = state.monitors.first(where: { $0.id == monitorID }) ?? state.monitors.first,
    let workspace = monitor.workspaces.first(where: { $0.id == monitor.activeWorkspace }),
    let windowID = effectiveSelectedFloatingWindowID(in: workspace)
  {
    return resolvedFloatingCommand(command, windowID: windowID, in: workspace, state: state)
  }
  switch command {
  case .focusColumnOrMonitor(let direction):
    return columnOrMonitorCommand(
      inStrip: .focusColumn(direction), acrossMonitors: .focusMonitor(direction),
      direction: direction, on: monitorID, state: state, monitorFrames: monitorFrames)
  case .moveColumnOrToMonitor(let direction):
    return columnOrMonitorCommand(
      inStrip: .moveColumn(direction), acrossMonitors: .moveColumnToMonitor(direction),
      direction: direction, on: monitorID, state: state, monitorFrames: monitorFrames)
  default:
    break
  }
  let direction: Direction
  let inStack: Command
  let crossesWorkspace: Command
  switch command {
  case .focusWindowOrWorkspace(let value):
    direction = value
    inStack = .focusWindow(value)
    crossesWorkspace = .focusWorkspace(.relative(value))
  case .moveWindowOrToWorkspace(let value):
    direction = value
    inStack = .moveWindow(value)
    crossesWorkspace = .moveWindowToWorkspaceTarget(.relative(value), follow: true)
  default:
    return command
  }
  guard let monitor = state.monitors.first(where: { $0.id == monitorID }) ?? state.monitors.first
  else { return command }
  guard
    let workspace = monitor.workspaces.first(where: { $0.id == monitor.activeWorkspace }),
    workspace.columns.indices.contains(workspace.focusedColumn)
  else { return crossesWorkspace }
  let column = workspace.columns[workspace.focusedColumn]
  let atStackEnd =
    direction == .up
    ? column.focusedWindow <= 0
    : column.focusedWindow >= column.windows.count - 1
  return atStackEnd ? crossesWorkspace : inStack
}

/// Crosses to the neighbouring monitor on the desk only from the strip edge in
/// `direction`, or from an empty workspace; otherwise stays the in-strip command.
private func columnOrMonitorCommand(
  inStrip: Command,
  acrossMonitors: Command,
  direction: Direction,
  on monitorID: MonitorID?,
  state: RuntimeState,
  monitorFrames: [MonitorID: Rect]
) -> Command {
  guard
    let monitor = state.monitors.first(where: { $0.id == monitorID }) ?? state.monitors.first,
    spatialMonitor(from: monitor.id, toward: direction, frames: monitorFrames) != nil,
    let workspace = monitor.workspaces.first(where: { $0.id == monitor.activeWorkspace })
  else { return inStrip }
  guard workspace.columns.indices.contains(workspace.focusedColumn) else { return acrossMonitors }
  let atStripEdge =
    direction == .left
    ? workspace.focusedColumn == 0
    : workspace.focusedColumn == workspace.columns.count - 1
  return atStripEdge ? acrossMonitors : inStrip
}

/// `monitorFrames` is the desk the user arranged, which monitor commands follow; `displays`
/// is where macOS has the displays now, which a floating window must not spill onto.
public func reduce(
  _ command: Command,
  on requestedMonitorID: MonitorID?,
  state: inout RuntimeState,
  monitorFrames: [MonitorID: Rect] = [:],
  viewports: [MonitorID: Rect] = [:],
  displays: [MonitorID: Rect] = [:]
) throws {
  guard !state.monitors.isEmpty else {
    throw ReducerError.noMonitor
  }
  let monitorIndex =
    requestedMonitorID.flatMap { requestedID in
      state.monitors.firstIndex(where: { $0.id == requestedID })
    } ?? 0
  let layout = state.layout(on: state.monitors[monitorIndex].id)
  let command = resolvedCommand(
    command, on: state.monitors[monitorIndex].id, state: state, monitorFrames: monitorFrames)

  if let selectedWindowID = state.selectedWindowID(on: state.monitors[monitorIndex].id),
    state.nativeFullscreenWindowIDs.contains(selectedWindowID),
    commandMutatesNativeFullscreenSelection(command)
  {
    return
  }

  func workspaceIndex(_ monitor: Monitor) throws -> Int {
    guard
      let index = monitor.workspaces.firstIndex(
        where: { $0.id == monitor.activeWorkspace }
      )
    else {
      throw ReducerError.unknownWorkspace(monitor.activeWorkspace)
    }
    return index
  }

  // macOS orders the focused window of another app above a shown scratchpad, so a focused one
  // keeps the focus as it rides a workspace switch.
  let monitorID = state.monitors[monitorIndex].id
  let defaultViewport = viewports[monitorID] ?? Rect(x: 0, y: 0, width: 1_000, height: 1)
  let focusedScratchpadWindowID = state.selectedWindowID(on: monitorID)
    .flatMap { state.scratchpadWindowIDs.contains($0) ? $0 : nil }
  func tiledWindows(in workspace: Workspace, from windows: [WindowID: Window]) -> [Window] {
    workspace.columns.flatMap(\.windows).compactMap { windows[$0] }
  }
  if let index = try? workspaceIndex(state.monitors[monitorIndex]),
    let windowID = effectiveSelectedFloatingWindowID(in: state.monitors[monitorIndex].workspaces[index]),
    applyToFloatingWindow(windowID, command, monitorIndex: monitorIndex, workspaceIndex: index,
      viewport: viewports[monitorID], displays: displays, state: &state)
  {
    return
  }
  switch command {
  case .cycleWidth, .maximizeColumn, .setColumnWidth, .expandColumnToAvailableWidth:
    let workspace = state.monitors[monitorIndex].workspaces[try workspaceIndex(state.monitors[monitorIndex])]
    if let windowID = effectiveSelectedFloatingWindowID(in: workspace) {
      if command.resizesFloatingWindow, let viewport = viewports[monitorID] {
        resizeFloatingWindow(windowID, command, viewport: viewport, presets: layout.presetColumnWidths, state: &state)
      }
      return
    }
  default: break
  }
  do {
    switch command {
    case .focusColumn(let direction):
      let index = try workspaceIndex(state.monitors[monitorIndex])
      if !state.monitors[monitorIndex].workspaces[index].columns.isEmpty {
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
        let windows = tiledWindows(in: state.monitors[monitorIndex].workspaces[index], from: state.windows)
        try focusColumn(direction, in: &state.monitors[monitorIndex].workspaces[index],
          viewport: defaultViewport, windows: windows, settings: layout)
      }
    case .pinColumn(let edge):
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let workspace = state.monitors[monitorIndex].workspaces[index]
      if workspace.columns.indices.contains(workspace.focusedColumn) {
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
        let before = state, fits = state.pinsFit(onMonitorAt: monitorIndex, viewport: defaultViewport)
        try togglePinnedColumn(edge, in: &state.monitors[monitorIndex].workspaces[index],
          viewport: defaultViewport, windows: tiledWindows(in: workspace, from: state.windows), settings: layout)
        // A display's pinned column shows on every workspace, beside the ones they have.
        // Unpinning is never refused: a pin it leaves no room, as the other one widens, goes to its strip.
        let after = state.monitors[monitorIndex].workspaces[index]
        if fits, after.columns[after.focusedColumn].pin != nil,
          !state.pinsFit(onMonitorAt: monitorIndex, viewport: defaultViewport) {
          state = before
          throw LayoutError.noRoomToPin
        }
      }
    case .toggleColumnTabbedDisplay:
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let workspace = state.monitors[monitorIndex].workspaces[index]
      if workspace.columns.indices.contains(workspace.focusedColumn) {
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
        // Stack heights stay stored, so the stack comes back as it was.
        state.monitors[monitorIndex].workspaces[index].columns[workspace.focusedColumn].display =
          workspace.columns[workspace.focusedColumn].isTabbed ? nil : .tabbed
      }
    case .moveColumn(let direction), .moveWindow(let direction):
      let index = try workspaceIndex(state.monitors[monitorIndex])
      if !state.monitors[monitorIndex].workspaces[index].columns.isEmpty {
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
        try moveFocusedWindow(direction, in: &state.monitors[monitorIndex].workspaces[index], settings: layout)
      }
    case .moveColumnToMonitor(let direction):
      try moveFocusedSelectionToMonitor(direction, movesWholeColumn: true, sourceMonitorIndex: monitorIndex,
        monitorFrames: monitorFrames, viewports: viewports, state: &state)
    case .moveWindowToMonitor(let direction):
      try moveFocusedSelectionToMonitor(direction, movesWholeColumn: false, sourceMonitorIndex: monitorIndex,
        monitorFrames: monitorFrames, viewports: viewports, state: &state)
    case .focusWindow(let direction):
      let index = try workspaceIndex(state.monitors[monitorIndex])
      if !state.monitors[monitorIndex].workspaces[index].columns.isEmpty {
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
        try focusWindow(direction, in: &state.monitors[monitorIndex].workspaces[index])
      }
    case .cycleWidth(let direction):
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let columnIndex = state.monitors[monitorIndex].workspaces[index].focusedColumn
      if state.monitors[monitorIndex].workspaces[index].columns.indices.contains(columnIndex) {
        let before = state.monitors[monitorIndex].workspaces[index].columns[columnIndex]
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
        let stripWidth = viewports[monitorID].map { stripViewport($0, settings: layout).width }
        let (minimumFraction, maximumFraction) = columnWidthBounds(
          before, in: state.monitors[monitorIndex].workspaces[index].columns, stripWidth: stripWidth,
          gaps: columnHorizontalGaps(before, settings: layout), viewport: viewports[monitorID], settings: layout, state: &state)
        var presets = layout.presetColumnWidths
        if before.windows.indices.contains(before.focusedWindow),
          let window = state.windows[before.windows[before.focusedWindow]]
        {
          let decision = Config.decision(
            appID: window.appID, title: window.title, role: window.role, subrole: window.subrole, rules: state.windowRules,
            displays: state.displayNames
          )
          if decision.includeInitialWidthInCycle, let width = decision.initialColumnWidth, !presets.contains(width) {
            presets.insert(width, at: presets.firstIndex(where: { $0 > width }) ?? presets.endIndex)
          }
        }
        cycleWidth(of: &state.monitors[monitorIndex].workspaces[index].columns[columnIndex],
          direction: direction, presets: presets, minimumFraction: minimumFraction,
          maximumFraction: maximumFraction, viewportWidth: stripWidth)
        // A preset past the room the workspaces' own pins leave would push them out.
        if let maximumFraction, let viewport = viewports[monitorID], state.displayPinRoom(before, viewport: viewport) != nil,
          case .fraction(let width) = state.monitors[monitorIndex].workspaces[index].columns[columnIndex].width, width > maximumFraction
        {
          state.monitors[monitorIndex].workspaces[index].columns[columnIndex].width = .fraction(maximumFraction)
        }
        scrollToResizedColumn(from: before, in: &state.monitors[monitorIndex].workspaces[index],
          viewport: viewports[monitorID], windows: state.windows, settings: layout)
      }
    case .maximizeColumn:
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let columnIndex = state.monitors[monitorIndex].workspaces[index].focusedColumn
      // A pinned column never fills the screen: the strip keeps its side.
      if state.monitors[monitorIndex].workspaces[index].columns.indices.contains(columnIndex),
        state.monitors[monitorIndex].workspaces[index].columns[columnIndex].pin == nil
      {
        let before = state.monitors[monitorIndex].workspaces[index].columns[columnIndex]
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
        maximizeColumn(&state.monitors[monitorIndex].workspaces[index].columns[columnIndex],
          defaultWidth: layout.defaultColumnWidth)
        scrollToResizedColumn(from: before, in: &state.monitors[monitorIndex].workspaces[index],
          viewport: viewports[monitorID], windows: state.windows, settings: layout)
      }
    case .setColumnWidth(let change):
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let columnIndex = state.monitors[monitorIndex].workspaces[index].focusedColumn
      if state.monitors[monitorIndex].workspaces[index].columns.indices.contains(columnIndex),
        let viewport = viewports[monitorID]
      {
        let before = state.monitors[monitorIndex].workspaces[index].columns[columnIndex]
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
        let stripWidth = stripViewport(viewport, settings: layout).width
        let (minimumFraction, maximumFraction) = columnWidthBounds(
          before, in: state.monitors[monitorIndex].workspaces[index].columns, stripWidth: stripWidth,
          gaps: columnHorizontalGaps(before, settings: layout), viewport: viewports[monitorID], settings: layout, state: &state)
        // Adjust from the width drawn beside pinned columns, not the wider one the column keeps.
        if case .adjust = change,
          let limit = columnWidthLimit(
            columnIndex, in: state.monitors[monitorIndex].workspaces[index].columns, viewport: viewport,
            windowsByID: state.windows, settings: layout),
          points(before.width, of: stripWidth) > limit
        {
          state.monitors[monitorIndex].workspaces[index].columns[columnIndex].width = .pixels(limit)
        }
        setWidth(of: &state.monitors[monitorIndex].workspaces[index].columns[columnIndex], change,
          stripWidth: stripWidth, gaps: columnHorizontalGaps(before, settings: layout),
          minimumFraction: minimumFraction, maximumFraction: maximumFraction)
        scrollToResizedColumn(from: before, in: &state.monitors[monitorIndex].workspaces[index],
          viewport: viewport, windows: state.windows, settings: layout)
      }
    case .expandColumnToAvailableWidth:
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let columnIndex = state.monitors[monitorIndex].workspaces[index].focusedColumn
      if state.monitors[monitorIndex].workspaces[index].columns.indices.contains(columnIndex),
        let viewport = viewports[monitorID]
      {
        let column = state.monitors[monitorIndex].workspaces[index].columns[columnIndex]
        let stripWidth = stripViewport(viewport, settings: layout).width
        let (_, maximumFraction) = columnWidthBounds(
          column, in: state.monitors[monitorIndex].workspaces[index].columns, stripWidth: stripWidth,
          gaps: columnHorizontalGaps(column, settings: layout), viewport: viewports[monitorID], settings: layout, state: &state)
        let workspace = state.monitors[monitorIndex].workspaces[index]
        // The available width counts in the room pinned columns leave; fractions count
        // in the whole strip.
        let room = scrollingStripWidth(
          workspace.columns, viewport: viewport, windowsByID: state.windows, settings: layout) / stripWidth
        if column.windows.indices.contains(column.focusedWindow),
          let available = focusedColumnAvailableWidth(
            workspace: workspace, viewport: viewport,
            windows: tiledWindows(in: workspace, from: state.windows),
            settings: layout, maximumWidth: maximumFraction.map { $0 / room })
        {
          state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
          state.monitors[monitorIndex].workspaces[index].columns[columnIndex].width =
            .fraction(available.width * room)
          state.monitors[monitorIndex].workspaces[index].columns[columnIndex].preMaximizedWidth = nil
          // The visible columns stay in view: a free scroll focus keeps the strip there
          // while the column remains in view, whatever the centring policy.
          state.monitors[monitorIndex].workspaces[index].scrollOffset = available.offset
          state.monitors[monitorIndex].workspaces[index].targetScrollOffset = available.offset
          state.monitors[monitorIndex].workspaces[index].scrollFocus = ScrollFocus(
            windowID: column.windows[column.focusedWindow], centered: false, free: true)
        }
      }
    case .setWindowHeight, .resetWindowHeight, .switchPresetWindowHeight:
      let index = try workspaceIndex(state.monitors[monitorIndex])
      setFocusedWindowHeight(command, workspace: &state.monitors[monitorIndex].workspaces[index],
        viewport: viewports[monitorID], settings: layout, state: state)
    case .centerColumn:
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let workspace = state.monitors[monitorIndex].workspaces[index]
      if workspace.columns.indices.contains(workspace.focusedColumn),
        // A pinned column always shows: the strip has no place to centre it in.
        workspace.columns[workspace.focusedColumn].pin == nil,
        case let column = workspace.columns[workspace.focusedColumn],
        column.windows.indices.contains(column.focusedWindow)
      {
        let windowID = column.windows[column.focusedWindow]
        let recorded = workspace.scrollFocus
        state.monitors[monitorIndex].workspaces[index].scrollFocus = ScrollFocus(
          windowID: windowID, centered: recorded?.windowID == windowID && recorded?.centered == true, pinned: true,
          heldOffset: recorded?.windowID == windowID && recorded?.pinned == true ? recorded?.heldOffset : nil)
      }
    case .centerVisibleColumns:
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let workspace = state.monitors[monitorIndex].workspaces[index]
      if workspace.columns.indices.contains(workspace.focusedColumn),
        case let column = workspace.columns[workspace.focusedColumn],
        column.windows.indices.contains(column.focusedWindow),
        let offset = visibleColumnsCenteredOffset(
          workspace: workspace, viewport: defaultViewport,
          windows: tiledWindows(in: workspace, from: state.windows), settings: layout)
      {
        let windowID = column.windows[column.focusedWindow]
        state.monitors[monitorIndex].workspaces[index].targetScrollOffset = offset
        let recorded = workspace.scrollFocus
        state.monitors[monitorIndex].workspaces[index].scrollFocus = ScrollFocus(
          windowID: windowID, centered: recorded?.windowID == windowID && recorded?.centered == true, heldOffset: offset)
      }
    case .switchWorkspace(let workspaceID):
      guard let target = state.workspaceLocation(for: workspaceID) else {
        throw ReducerError.unknownWorkspace(workspaceID)
      }
      state.monitors[target.monitorIndex].activeWorkspace = workspaceID
    case .focusWorkspace(let target):
      guard let destination = state.resolveWorkspaceTarget(target, on: monitorIndex) else {
        throw ReducerError.unknownWorkspace(workspaceID(for: target))
      }
      state.monitors[destination.monitorIndex].activeWorkspace =
        state.monitors[destination.monitorIndex].workspaces[destination.workspaceIndex].id
    case .moveWindowToWorkspace(let workspaceID):
      try moveFocusedSelectionToWorkspace(
        .named(workspaceID.rawValue),
        movesWholeColumn: false,
        follow: true,
        sourceMonitorIndex: monitorIndex,
        viewports: viewports,
        state: &state
      )
    case .sendWindowToWorkspace(let workspaceID):
      try moveFocusedSelectionToWorkspace(
        .named(workspaceID.rawValue),
        movesWholeColumn: false,
        follow: false,
        sourceMonitorIndex: monitorIndex,
        viewports: viewports,
        state: &state
      )
    case .moveColumnToWorkspace(let target, let follow):
      try moveFocusedSelectionToWorkspace(
        target,
        movesWholeColumn: true,
        follow: follow,
        sourceMonitorIndex: monitorIndex,
        viewports: viewports,
        state: &state
      )
    case .moveWindowToWorkspaceTarget(let target, let follow):
      try moveFocusedSelectionToWorkspace(
        target,
        movesWholeColumn: false,
        follow: follow,
        sourceMonitorIndex: monitorIndex,
        viewports: viewports,
        state: &state
      )
    case .reorderWorkspace(let direction):
      try reorderActiveWorkspace(
        direction,
        monitorIndex: monitorIndex,
        state: &state
      )
    case .moveWorkspaceToMonitor(let direction):
      try moveActiveWorkspaceToMonitor(
        direction,
        sourceMonitorIndex: monitorIndex,
        monitorFrames: monitorFrames,
        viewports: viewports,
        state: &state
      )
    case .focusWindowPrevious:
      if let windowID = state.previousFocusedWindowTarget {
        focusWindow(windowID, state: &state)
      }
    case .focusWindowID(let windowID):
      guard state.monitorID(containing: windowID) != nil else {
        throw ReducerError.unknownWindow(windowID)
      }
      focusWindow(windowID, state: &state)
    case .focusMonitor, .focusWindowOrWorkspace, .moveWindowOrToWorkspace, .focusColumnOrMonitor,
      .moveColumnOrToMonitor:
      break
    case .joinWindow(let direction), .consumeOrExpelWindow(let direction),
      .swapWindow(let direction):
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let workspace = state.monitors[monitorIndex].workspaces[index]
      guard !workspace.columns.isEmpty else { break }
      let expels =
        command == .consumeOrExpelWindow(direction)
        && workspace.columns.indices.contains(workspace.focusedColumn)
        && workspace.columns[workspace.focusedColumn].windows.count > 1
      // Only an expel leaves the neighboring column untouched.
      if !expels,
        joinTargetsNativeFullscreenColumn(
          direction,
          workspace: workspace,
          nativeFullscreenWindowIDs: state.nativeFullscreenWindowIDs
        )
      {
        break
      }
      let windowsByID = state.windows
      let viewport = viewports[state.monitors[monitorIndex].id]
      let fit: ([WindowID]) -> StackFit = { windowIDs in
        viewport.map {
          stackFit(windowIDs, windowsByID: windowsByID, viewport: $0, settings: layout)
        } ?? .fits
      }
      switch command {
      case .consumeOrExpelWindow:
        try consumeOrExpelFocusedWindow(
          direction,
          in: &state.monitors[monitorIndex].workspaces[index],
          settings: layout,
          stackFit: fit
        )
      case .swapWindow:
        try swapFocusedWindow(
          direction,
          in: &state.monitors[monitorIndex].workspaces[index],
          settings: layout,
          stackFit: fit
        )
      default:
        try joinFocusedWindow(
          direction,
          in: &state.monitors[monitorIndex].workspaces[index],
          settings: layout,
          stackFit: fit
        )
      }
      state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
    case .unjoinWindows:
      let index = try workspaceIndex(state.monitors[monitorIndex])
      if !state.monitors[monitorIndex].workspaces[index].columns.isEmpty {
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
        try unjoinFocusedWindow(
          in: &state.monitors[monitorIndex].workspaces[index],
          settings: layout
        )
      }
    case .toggleFloating:
      try toggleFocusedFloating(
        monitorIndex: monitorIndex, viewport: viewports[monitorID], state: &state)
    case .toggleScratchpadWindow:
      try toggleScratchpadWindow(monitorIndex: monitorIndex, state: &state)
    case .toggleScratchpad:
      try toggleScratchpad(monitorIndex: monitorIndex, state: &state)
    case .focusFloating(let direction):
      let index = try workspaceIndex(state.monitors[monitorIndex])
      focusFloating(direction, workspace: &state.monitors[monitorIndex].workspaces[index])
    case .activateFloating:
      let index = try workspaceIndex(state.monitors[monitorIndex])
      let workspace = state.monitors[monitorIndex].workspaces[index]
      if workspace.focusedLayer == .floating, workspace.focusedTiledWindowID != nil {
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .tiled
      } else if !workspace.floatingWindows.isEmpty {
        state.monitors[monitorIndex].workspaces[index].focusedLayer = .floating
      }
    case .activateWindow, .toggleOverview, .toggleCheatsheet, .openSettings, .recentWindows:
      break
    case .spawnShell, .closeWindow:
      break
    }
  } catch LayoutError.noRoomToPin {
    throw ReducerError.noRoomToPin
  } catch let error as LayoutError {
    throw ReducerError.layout(error)
  } catch let rejection as StackRejection {
    throw ReducerError.stackConstraint(rejection)
  }
  state.maintainWorkspaceLifecycle()
  switch command {
  case .switchWorkspace, .focusWorkspace:
    // Only when it rode along: a switch to another monitor's workspace leaves it behind.
    if let focusedScratchpadWindowID,
      state.monitors[monitorIndex].workspaces.contains(where: {
        $0.id == state.monitors[monitorIndex].activeWorkspace && $0.floatingWindows.contains(focusedScratchpadWindowID)
      })
    {
      focusWindow(focusedScratchpadWindowID, state: &state)
    }
  default: break
  }
  normalizeNativeFullscreenColumns(state: &state)
}

/// A refused width change leaves the strip where it is, so the command reads as a no-op.
func scrollToResizedColumn(
  from before: Column, in workspace: inout Workspace, viewport: Rect?,
  windows: [WindowID: Window], settings: LayoutSettings
) {
  guard workspace.columns[workspace.focusedColumn] != before else { return }
  if before.pin != nil, let viewport {
    var previous = workspace
    previous.columns[workspace.focusedColumn] = before
    followPinnedColumnResize(from: previous, in: &workspace, viewport: viewport,
      windowsByID: windows, settings: settings)
  }
  workspace.targetScrollOffset = focusedColumnLeftScrollOffset(
    workspace: workspace, viewport: viewport ?? Rect(x: 0, y: 0, width: 1_000, height: 1),
    windows: workspace.columns.flatMap(\.windows).compactMap { windows[$0] }, settings: settings)
}

/// A floating window as a column without gaps: as in Niri's floating layer, its widths count
/// in the whole working area, outer gaps included.
private func floatingWidthColumn(
  _ windowID: WindowID, for command: Command, areaWidth: Double, state: inout RuntimeState
) -> (column: Column, minimum: Double?, maximum: Double?)? {
  guard let window = state.windows[windowID], areaWidth > 0 else { return nil }
  var column = Column(window: windowID, width: .pixels(window.frame.width))
  var (minimum, maximum) = columnWidthBounds(column, in: [], stripWidth: areaWidth, gaps: 0, settings: LayoutSettings(), state: &state)
  if let request = window.floatingWidthRequest, let accepted = request.accepted,
    abs(accepted - window.frame.width) < 1
  {
    if abs(accepted - request.requested) <= tiledWidthRoundingLimit {
      // Presets step from the width asked for, so an app that snaps its size does not hold them up.
      if case .cycleWidth = command { column.width = .pixels(request.requested) }
    } else if accepted > request.requested {
      minimum = max(minimum ?? 0, accepted / areaWidth)
    } else {
      maximum = min(maximum ?? .infinity, accepted / areaWidth)
    }
  }
  return (column, minimum, maximum)
}

private func resizeFloatingWindow(
  _ windowID: WindowID, _ command: Command, viewport: Rect, presets: [Double], state: inout RuntimeState
) {
  guard let floating = floatingWidthColumn(windowID, for: command, areaWidth: viewport.width, state: &state),
    var frame = state.windows[windowID]?.frame
  else { return }
  var column = floating.column
  let (minimum, maximum) = (floating.minimum, floating.maximum)
  let current = points(column.width, of: viewport.width)
  switch command {
  case .setColumnWidth(let change):
    setWidth(of: &column, change, stripWidth: viewport.width, gaps: 0,
      minimumFraction: minimum, maximumFraction: maximum)
  case .cycleWidth(let direction):
    cycleWidth(of: &column, direction: direction, presets: presets,
      minimumFraction: minimum, maximumFraction: maximum, viewportWidth: viewport.width)
  default: return
  }
  let bounded = max(min(points(column.width, of: viewport.width), (maximum ?? 1) * viewport.width), (minimum ?? 0) * viewport.width)
  let width = bounded.rounded()
  guard abs(width - current) >= 1, !appKeptWidth(windowID, asked: width, state: state) else { return }
  let centerX = frame.x + frame.width / 2
  frame = resizedFloatingFrame(frame, width: width, centeredAt: centerX, in: viewport)
  state.windows[windowID]?.frame = frame
  state.windows[windowID]?.floatingWidthRequest = FloatingWidthRequest(requested: width, centerX: centerX)
}

/// A floating window at another width: its centre stays, unless it would leave its display.
public func resizedFloatingFrame(_ frame: Rect, width: Double, centeredAt centerX: Double, in viewport: Rect) -> Rect {
  let x = centerX - width / 2
  // Rounded one way for odd widths and the other for even ones, so going back and forth does not drift.
  let whole = width.truncatingRemainder(dividingBy: 2) == 0 ? x.rounded(.down) : x.rounded(.up)
  return Rect(
    x: max(min(whole, viewport.x + viewport.width - width), viewport.x), y: frame.y, width: width, height: frame.height)
}

private func points(_ width: ColumnWidth, of areaWidth: Double) -> Double {
  switch width {
  case .fraction(let fraction): fraction * areaWidth
  case .pixels(let points): points
  }
}

/// Whether the app already answered this same width by keeping the one it has now.
private func appKeptWidth(_ windowID: WindowID, asked width: Double, state: RuntimeState) -> Bool {
  guard let window = state.windows[windowID], let request = window.floatingWidthRequest,
    let accepted = request.accepted
  else { return false }
  return abs(accepted - window.frame.width) < 1 && abs(request.requested - width) < 1
}

/// Why a width command left the focused column or floating window unchanged.
public enum ResizeRefusal: String, Equatable, Sendable {
  case fullWidth = "already fills the screen"
  case minimumWidth = "already at its narrowest"
  case windowWidth = "window keeps its width"
  case pinnedWidth = "a pinned column takes half the screen at most"
  case sharedPinnedWidth = "two pinned columns take a third of the screen each at most"
  case workspacePinnedWidth = "pinned columns take two thirds of the screen together at most"
}

/// The limit a width command that changed nothing ran into; nil when it asked for no
/// change. Call it only for a command that left `state` unchanged.
public func resizeRefusal(
  _ command: Command,
  on monitorID: MonitorID?,
  state: RuntimeState,
  viewports: [MonitorID: Rect]
) -> ResizeRefusal? {
  switch command {
  case .setColumnWidth, .cycleWidth: break
  default: return nil
  }
  guard let monitor = state.monitors.first(where: { $0.id == monitorID }) ?? state.monitors.first,
    let workspace = monitor.workspaces.first(where: { $0.id == monitor.activeWorkspace }),
    let viewport = viewports[monitor.id]
  else { return nil }
  let layout = state.layout(on: monitor.id)
  var scratch = state
  var column: Column
  let stripWidth: Double, gaps: Double, minimum: Double?, maximum: Double?
  if let windowID = effectiveSelectedFloatingWindowID(in: workspace) {
    guard let floating = floatingWidthColumn(windowID, for: command, areaWidth: viewport.width, state: &scratch) else { return nil }
    (column, minimum, maximum) = floating
    (stripWidth, gaps) = (viewport.width, 0)
  } else {
    guard workspace.columns.indices.contains(workspace.focusedColumn) else { return nil }
    column = workspace.columns[workspace.focusedColumn]
    stripWidth = stripViewport(viewport, settings: layout).width
    gaps = columnHorizontalGaps(column, settings: layout)
    (minimum, maximum) = columnWidthBounds(
      column, in: workspace.columns, stripWidth: stripWidth, gaps: gaps, viewport: viewport, settings: layout, state: &scratch)
  }
  switch command {
  case .setColumnWidth(let change):
    switch setWidth(
      of: &column, change, stripWidth: stripWidth, gaps: gaps,
      minimumFraction: minimum, maximumFraction: maximum)
    {
    case .upper:
      if let pin = column.pin, !pin.staysOnWorkspace, let maximum,
        let room = state.displayPinRoom(column, viewport: viewport), maximum == room / stripWidth
      {
        return .workspacePinnedWidth
      }
      if let pin = column.pin, maximum == maximumPinnedColumnFraction(
        pin, in: workspace.columns, stripWidth: stripWidth, windowsByID: state.windows, settings: layout)
      {
        let pins = pinnedColumnIndices(workspace.columns)
        if pin.staysOnWorkspace, pins.keys.contains(where: { !$0.staysOnWorkspace }) { return .workspacePinnedWidth }
        return pins.keys.filter { $0.staysOnWorkspace == pin.staysOnWorkspace }.count > 1 ? .sharedPinnedWidth : .pinnedWidth
      }
      return (maximum ?? 1) < 1 ? .windowWidth : .fullWidth
    case .lower: return (minimum ?? 0) > 0.05 ? .windowWidth : .minimumWidth
    case nil:
      guard case .adjust = change,
        let windowID = effectiveSelectedFloatingWindowID(in: workspace),
        appKeptWidth(windowID, asked: points(column.width, of: stripWidth).rounded(), state: state)
      else { return nil }
      return .windowWidth
    }
  case .cycleWidth:
    // Presets only collapse onto one width when the window's own bounds pin it.
    return minimum != nil || maximum != nil ? .windowWidth : nil
  default:
    return nil
  }
}

/// The verified width bounds of a column of `columns` in strip widths, gaps included. Bounds a native
/// fullscreen exit left pending are dropped first, as the next explicit resize retries them.
private func columnWidthBounds(
  _ column: Column,
  in columns: [Column],
  stripWidth: Double?,
  gaps: Double,
  viewport: Rect? = nil,
  settings: LayoutSettings,
  state: inout RuntimeState
) -> (minimum: Double?, maximum: Double?) {
  for windowID in column.windows
  where state.pendingNativeFullscreenWidthResetWindowIDs.remove(windowID) != nil {
    state.windows[windowID]?.minimumTiledWidth = nil
    state.windows[windowID]?.maximumTiledWidth = nil
  }
  guard let stripWidth else { return (nil, nil) }
  let minimum = column.windows.compactMap { state.windows[$0]?.minimumTiledWidth }.max()
  let maximumWidths = column.windows.compactMap { state.windows[$0]?.maximumTiledWidth }
  // One unbounded window leaves the column unbounded.
  let maximum = maximumWidths.count == column.windows.count ? maximumWidths.max() : nil
  var fraction = maximum.map { ($0 + gaps) / stripWidth }
  if let room = viewport.flatMap({ state.displayPinRoom(column, viewport: $0) }) {
    fraction = min(fraction ?? 1, max(room, (minimum ?? 0) + gaps) / stripWidth)
  }
  return (
    minimum.map { ($0 + gaps) / stripWidth },
    column.pin.map {
      min(fraction ?? 1, maximumPinnedColumnFraction(
        $0, in: columns, stripWidth: stripWidth, windowsByID: state.windows, settings: settings))
    } ?? fraction)
}

/// Height commands act on the focused tiled window of a stack; a single window keeps
/// filling the column, so they change nothing there.
private func setFocusedWindowHeight(
  _ command: Command,
  workspace: inout Workspace,
  viewport: Rect?,
  settings: LayoutSettings,
  state: RuntimeState
) {
  guard workspace.focusedLayer == .tiled,
    workspace.columns.indices.contains(workspace.focusedColumn)
  else { return }
  var column = workspace.columns[workspace.focusedColumn]
  // Each tab fills the column.
  guard !column.isTabbed, column.windows.indices.contains(column.focusedWindow) else { return }
  let focusedID = column.windows[column.focusedWindow]
  // Native fullscreen windows leave the stack while fullscreen.
  let windowIDs = column.windows.filter { !state.nativeFullscreenWindowIDs.contains($0) }
  guard windowIDs.count > 1, let index = windowIDs.firstIndex(of: focusedID) else { return }
  let current = stackWindowShares(
    windowIDs, proportions: column.windowHeights,
    windowsByID: state.windows, viewport: viewport, settings: settings
  )
  let share: Double
  switch command {
  case .resetWindowHeight:
    column.windowHeights = nil
    workspace.columns[workspace.focusedColumn] = column
    return
  case .setWindowHeight(.share(let value)):
    share = value
  case .setWindowHeight(.adjust(let delta)):
    share = current[index] + delta
  case .setWindowHeight(.points(let points)):
    guard let viewport, viewport.height > 0 else { return }
    share = stackWindowShare(
      height: points, index: index, count: windowIDs.count,
      viewportHeight: viewport.height, settings: settings
    )
  case .switchPresetWindowHeight:
    let presets = settings.presetWindowHeights
    guard !presets.isEmpty else { return }
    // Match what was asked for, not what constraints allowed, and each preset as the
    // stack can hold it, so cycling never sticks.
    let requested = stackWindowShares(
      windowIDs, proportions: column.windowHeights,
      windowsByID: state.windows, viewport: nil, settings: settings
    )[index]
    let reachable = presets.map { clampedStackWindowShare($0, count: windowIDs.count) }
    let tolerance = 0.005
    if let match = reachable.firstIndex(where: { abs($0 - requested) < tolerance }) {
      share = reachable[(match + 1) % reachable.count]
    } else {
      share = reachable.filter { $0 > requested + tolerance }.min() ?? reachable[0]
    }
  default:
    return
  }
  let shares = stackShares(current, setting: index, to: share)
  column.windowHeights = Dictionary(uniqueKeysWithValues: zip(windowIDs, shares))
  workspace.columns[workspace.focusedColumn] = column
}

private func joinTargetsNativeFullscreenColumn(
  _ direction: Direction,
  workspace: Workspace,
  nativeFullscreenWindowIDs: Set<WindowID>
) -> Bool {
  let targetColumnIndex: Int?
  switch direction {
  case .left, .previous:
    targetColumnIndex = workspace.focusedColumn > 0 ? workspace.focusedColumn - 1 : nil
  case .right, .next:
    targetColumnIndex =
      workspace.focusedColumn + 1 < workspace.columns.count
      ? workspace.focusedColumn + 1
      : nil
  case .up, .down, .first, .last:
    return false
  }
  guard let targetColumnIndex else { return false }
  return workspace.columns[targetColumnIndex].windows.contains {
    nativeFullscreenWindowIDs.contains($0)
  }
}

private func commandMutatesNativeFullscreenSelection(_ command: Command) -> Bool {
  switch command {
  case .moveColumn, .moveWindow, .moveColumnToMonitor, .moveColumnOrToMonitor, .moveWindowToMonitor,
    .moveWindowToWorkspace, .sendWindowToWorkspace, .cycleWidth,
    .moveColumnToWorkspace, .moveWindowToWorkspaceTarget, .moveWindowOrToWorkspace,
    .reorderWorkspace, .moveWorkspaceToMonitor,
    .maximizeColumn, .setColumnWidth, .expandColumnToAvailableWidth, .centerColumn, .centerVisibleColumns,
    .pinColumn, .toggleColumnTabbedDisplay,
    .toggleFloating, .toggleScratchpadWindow, .joinWindow, .unjoinWindows, .consumeOrExpelWindow,
    .swapWindow, .setWindowHeight, .resetWindowHeight, .switchPresetWindowHeight:
    true
  case .focusColumn, .focusColumnOrMonitor, .focusFloating, .focusWindow, .focusWindowOrWorkspace,
    .focusWindowPrevious, .focusWindowID, .switchWorkspace, .focusWorkspace, .focusMonitor,
    .activateFloating, .activateWindow, .toggleOverview, .toggleCheatsheet, .openSettings,
    .recentWindows, .spawnShell, .closeWindow, .toggleScratchpad:
    false
  }
}

public func changedState(
  after command: Command,
  on monitorID: MonitorID?,
  from state: RuntimeState,
  monitorFrames: [MonitorID: Rect] = [:],
  viewports: [MonitorID: Rect] = [:],
  displays: [MonitorID: Rect] = [:]
) throws -> RuntimeState? {
  var next = state
  try reduce(
    command,
    on: monitorID,
    state: &next,
    monitorFrames: monitorFrames,
    viewports: viewports,
    displays: displays
  )
  return next == state ? nil : next
}

func transientRootWindowID(
  _ windowID: WindowID,
  windows: [WindowID: Window]
) -> WindowID {
  var root = windowID
  var visited = Set<WindowID>()
  while visited.insert(root).inserted,
    let owner = windows[root]?.transientOwnerID,
    windows[owner] != nil
  {
    root = owner
  }
  return root
}

func transientDescendants(
  of ownerWindowIDs: Set<WindowID>,
  windows: [WindowID: Window]
) -> Set<WindowID> {
  var descendants = Set<WindowID>()
  var owners = ownerWindowIDs
  while true {
    let next = Set(
      windows.compactMap { windowID, window in
        window.transientOwnerID.map(owners.contains) == true
          && !ownerWindowIDs.contains(windowID)
          && !descendants.contains(windowID)
          ? windowID
          : nil
      }
    )
    guard !next.isEmpty else { return descendants }
    descendants.formUnion(next)
    owners = next
  }
}

/// The columns the moved windows take to `targetMonitorID`, from any workspace, at the widths they get there.
func groupedTiledColumns(
  moving movedWindowIDs: Set<WindowID>,
  excluding excludedWindowIDs: Set<WindowID>,
  to targetMonitorID: MonitorID,
  viewports: [MonitorID: Rect],
  state: RuntimeState
) -> (byFirstWindowID: [WindowID: Column], windowIDs: Set<WindowID>) {
  var columns: [WindowID: Column] = [:]
  var tiledWindowIDs = Set<WindowID>()
  for monitor in state.monitors {
    let widthScale = state.displayWidthScale(
      from: monitor.id, to: targetMonitorID,
      sourceViewport: viewports[monitor.id], targetViewport: viewports[targetMonitorID])
    for column in monitor.workspaces.flatMap(\.columns) {
      let windows = column.windows.filter {
        movedWindowIDs.contains($0) && !excludedWindowIDs.contains($0)
      }
      guard let firstWindowID = windows.first else { continue }
      let focusedWindowID =
        column.windows.indices.contains(column.focusedWindow)
          ? column.windows[column.focusedWindow]
          : nil
      var grouped = Column(
        windows: windows,
        focusedWindow: focusedWindowID.flatMap(windows.firstIndex(of:))
          ?? min(column.focusedWindow, windows.count - 1),
        width: column.width,
        preMaximizedWidth: column.preMaximizedWidth,
        display: column.display
      )
      widthScale.apply(to: &grouped)
      columns[firstWindowID] = grouped
      tiledWindowIDs.formUnion(windows)
    }
  }
  return (columns, tiledWindowIDs)
}

func removeWindowFromEveryWorkspace(
  _ windowID: WindowID,
  viewports: [MonitorID: Rect] = [:],
  state: inout RuntimeState
) {
  for monitorIndex in state.monitors.indices {
    let monitorID = state.monitors[monitorIndex].id
    let settings = state.layout(on: monitorID)
    let viewport = viewports[monitorID] ?? Rect(x: 0, y: 0, width: 1_000, height: 1)
    for workspaceIndex in state.monitors[monitorIndex].workspaces.indices {
      removeWindow(
        windowID,
        from: &state.monitors[monitorIndex].workspaces[workspaceIndex],
        settings: settings,
        viewport: viewport,
        // Window bounds are in points: on the default viewport they would overstate the shift.
        windowsByID: viewports[monitorID] == nil ? [:] : state.windows
      )
    }
  }
}

private func toggleFocusedFloating(
  monitorIndex: Int,
  viewport: Rect?,
  state: inout RuntimeState
) throws {
  let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(
    where: { $0.id == state.monitors[monitorIndex].activeWorkspace }
  )
  guard let workspaceIndex else { throw ReducerError.noMonitor }
  var workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
  let settings = state.layout(on: state.monitors[monitorIndex].id)
  if let windowID = effectiveSelectedFloatingWindowID(in: workspace) {
    tileFloatingWindow(windowID, in: &workspace, settings: settings, state: &state)
  } else if workspace.columns.indices.contains(workspace.focusedColumn) {
    let column = workspace.columns[workspace.focusedColumn]
    guard column.windows.indices.contains(column.focusedWindow) else {
      throw ReducerError.noFocusedWindow
    }
    let windowID = column.windows[column.focusedWindow]
    let tiledFrame = viewport.flatMap { viewport in
      computeLayout(
        workspace: workspace, viewport: viewport, windows: Array(state.windows.values),
        settings: settings
      ).first(where: { $0.windowID == windowID })?.frame
    }
    state.suspendedTiledPlacements[windowID] = nil
    removeWindow(windowID, from: &workspace, settings: settings)
    workspace.floatingWindows.append(windowID)
    workspace.focusedFloatingWindow = workspace.floatingWindows.count - 1
    state.windows[windowID]?.floating = true
    state.windows[windowID]?.floatingOrigin = .user
    if let viewport, let currentFrame = state.windows[windowID]?.frame {
      state.windows[windowID]?.frame = toggledFloatingFrame(
        currentFrame: currentFrame,
        tiledFrame: tiledFrame,
        lastFloatingFrame: state.lastFloatingFrames[windowID],
        viewport: viewport
      )
    }
    workspace.focusedLayer = .floating
  } else {
    throw ReducerError.noFocusedWindow
  }
  state.monitors[monitorIndex].workspaces[workspaceIndex] = workspace
}

/// Puts a floating window in a column of its own beside the focused one, and selects it.
func tileFloatingWindow(
  _ windowID: WindowID, in workspace: inout Workspace, settings: LayoutSettings, state: inout RuntimeState
) {
  if let frame = state.windows[windowID]?.frame {
    state.lastFloatingFrames[windowID] = frame
  }
  state.suspendedTiledPlacements[windowID] = nil
  removeWindow(windowID, from: &workspace, settings: settings)
  insertNewWindow(windowID, into: &workspace, settings: settings)
  state.windows[windowID]?.floating = false
  state.windows[windowID]?.floatingOrigin = .user
  workspace.focusedLayer = .tiled
}

func effectiveSelectedFloatingWindowID(in workspace: Workspace) -> WindowID? {
  guard workspace.floatingWindows.indices.contains(workspace.focusedFloatingWindow) else {
    return nil
  }
  if workspace.focusedLayer == .floating {
    return workspace.floatingWindows[workspace.focusedFloatingWindow]
  }
  guard workspace.columns.indices.contains(workspace.focusedColumn) else {
    return workspace.floatingWindows[workspace.focusedFloatingWindow]
  }
  let column = workspace.columns[workspace.focusedColumn]
  guard column.windows.indices.contains(column.focusedWindow) else {
    return workspace.floatingWindows[workspace.focusedFloatingWindow]
  }
  return nil
}

private func focusFloating(_ direction: Direction, workspace: inout Workspace) {
  guard !workspace.floatingWindows.isEmpty else { return }
  workspace.focusedLayer = .floating
  switch direction {
  case .left, .up, .previous:
    workspace.focusedFloatingWindow =
      (workspace.focusedFloatingWindow - 1 + workspace.floatingWindows.count)
      % workspace.floatingWindows.count
  case .right, .down, .next:
    workspace.focusedFloatingWindow =
      (workspace.focusedFloatingWindow + 1) % workspace.floatingWindows.count
  case .first:
    workspace.focusedFloatingWindow = 0
  case .last:
    workspace.focusedFloatingWindow = workspace.floatingWindows.count - 1
  }
}
