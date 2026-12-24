import DefiCore
import DefiModel

/// A width a command asked for, narrower than the window has refused before. Only the app
/// knows whether it still refuses, so the window is asked once while the layout stays.
public struct WidthRetry: Equatable, Sendable {
  public let windowID: WindowID
  public let workspaceID: WorkspaceID
  /// The window's own width, as the command would lay it out without the refused bound.
  public let width: Double
  public let refusedWidth: Double
  /// The column's width once the app accepts, and the one the command left it.
  public let columnWidth: ColumnWidth
  public let currentColumnWidth: ColumnWidth
  /// False for a width refused while the window opened: its column keeps its own, focused or not.
  public var followsCommand = true
}

/// The retry `command` calls for, given the states before and after it. Nil unless a learned
/// minimum alone stopped it. Of a stack, only the window with the largest minimum is asked,
/// down to what the others are known to accept.
public func widthRetry(
  after command: Command,
  on monitorID: MonitorID?,
  from state: RuntimeState,
  to next: RuntimeState,
  viewports: [MonitorID: Rect]
) -> WidthRetry? {
  switch command {
  case .setColumnWidth, .cycleWidth: break
  default: return nil
  }
  guard let monitorID = monitorID ?? next.monitors.first?.id, let viewport = viewports[monitorID],
    let column = next.focusedTiledColumn(on: monitorID),
    let widest = column.column.windows.compactMap({ next.windows[$0] })
      .max(by: { ($0.minimumTiledWidth ?? 0) < ($1.minimumTiledWidth ?? 0) }),
    let refused = widest.minimumTiledWidth, refused > (widest.declaredMinimumTiledWidth ?? 0) + 0.5,
    !next.nativeFullscreenWindowIDs.contains(widest.id), !widest.intrinsicSize
  else { return nil }

  func width(in state: RuntimeState) -> Double? {
    state.tiledWidth(of: widest.id, on: monitorID, viewport: viewport)
  }
  guard let kept = width(in: next), abs(kept - refused) < 1 else { return nil }

  var relaxed = state
  // A relative change counts from the width on screen, not the stored one the bound overrides.
  if case .setColumnWidth(.adjust) = command, let drawn = width(in: state),
    let (monitorIndex, workspaceIndex) = relaxed.workspaceLocation(for: column.workspaceID)
  {
    let gaps = columnHorizontalGaps(column.column, settings: state.layout(on: monitorID))
    relaxed.monitors[monitorIndex].workspaces[workspaceIndex].columns[column.index].width =
      .pixels(drawn + gaps)
  }
  relaxed.windows[widest.id]?.minimumTiledWidth = widest.declaredMinimumTiledWidth
  relaxed.windows[widest.id]?.tiledSizeAcceptance = nil
  guard (try? reduce(command, on: monitorID, state: &relaxed, viewports: viewports)) != nil,
    let asked = width(in: relaxed), asked < refused - 1,
    let relaxedColumn = relaxed.focusedTiledColumn(on: monitorID)
  else { return nil }
  return WidthRetry(
    windowID: widest.id, workspaceID: column.workspaceID, width: asked, refusedWidth: refused,
    columnWidth: relaxedColumn.column.width, currentColumnWidth: column.column.width)
}

/// The question for a width a window refused while it opened, as its app may only have been
/// loading. Nil once another width, workspace or neighbour in its column decides.
public func openingWidthRetry(
  for windowID: WindowID, state: RuntimeState, viewports: [MonitorID: Rect]
) -> WidthRetry? {
  guard let (monitorID, workspaceID) = state.location(containing: windowID), let viewport = viewports[monitorID],
    let column = state.tiledColumn(containing: windowID, on: monitorID)?.column,
    let window = state.windows[windowID], let refused = window.minimumTiledWidth,
    refused > (window.declaredMinimumTiledWidth ?? 0) + 0.5
  else { return nil }
  var relaxed = state
  relaxed.windows[windowID]?.minimumTiledWidth = window.declaredMinimumTiledWidth
  guard let asked = relaxed.tiledWidth(of: windowID, on: monitorID, viewport: viewport), asked < refused - 1
  else { return nil }
  let retry = WidthRetry(
    windowID: windowID, workspaceID: workspaceID, width: asked, refusedWidth: refused,
    columnWidth: column.width, currentColumnWidth: column.width, followsCommand: false)
  return widthRetryIsCurrent(retry, state: state) ? retry : nil
}

/// Whether the column still waits for this answer: on screen, at the width it had when asked,
/// and focused if a command asked.
public func widthRetryIsCurrent(_ retry: WidthRetry, state: RuntimeState) -> Bool {
  guard let monitorIndex = state.workspaceLocation(for: retry.workspaceID)?.monitorIndex,
    case let monitorID = state.monitors[monitorIndex].id,
    let (workspaceID, index, column) = state.tiledColumn(containing: retry.windowID, on: monitorID),
    !retry.followsCommand || state.focusedTiledColumn(on: monitorID)?.index == index
  else { return false }
  return workspaceID == retry.workspaceID
    && column.width == retry.currentColumnWidth
    && column.preMaximizedWidth == nil
    && state.windows[retry.windowID]?.minimumTiledWidth == retry.refusedWidth
    && !state.nativeFullscreenWindowIDs.contains(retry.windowID)
}

/// Gives the column its new width once the app took a narrower one. A width between the asked
/// and the refused one is the new minimum. Returns false, changing nothing, on a refusal.
public func acceptWidthRetry(
  _ retry: WidthRetry, actualWidth: Double, state: inout RuntimeState, viewports: [MonitorID: Rect]
) -> Bool {
  guard actualWidth < retry.refusedWidth - 0.5, widthRetryIsCurrent(retry, state: state),
    let (monitorIndex, workspaceIndex) = state.workspaceLocation(for: retry.workspaceID),
    case let monitorID = state.monitors[monitorIndex].id,
    let (_, index, before) = state.tiledColumn(containing: retry.windowID, on: monitorID)
  else { return false }
  let declared = state.windows[retry.windowID]?.declaredMinimumTiledWidth
  // A few points off is the app snapping to its grid, not a bound.
  state.windows[retry.windowID]?.minimumTiledWidth =
    actualWidth <= retry.width + tiledWidthRoundingLimit ? declared : max(declared ?? 0, actualWidth)
  state.windows[retry.windowID]?.tiledSizeAcceptance = nil
  if retry.followsCommand {
    state.monitors[monitorIndex].workspaces[workspaceIndex].columns[index].width = retry.columnWidth
    scrollToResizedColumn(
      from: before, in: &state.monitors[monitorIndex].workspaces[workspaceIndex],
      viewport: viewports[monitorID], windows: state.windows, settings: state.layout(on: monitorID))
  }
  synchronizeScrollOffsets(state: &state, viewports: viewports)
  return true
}

extension RuntimeState {
  fileprivate func focusedTiledColumn(
    on monitorID: MonitorID
  ) -> (workspaceID: WorkspaceID, index: Int, column: Column)? {
    guard let workspace = activeWorkspace(on: monitorID), workspace.focusedLayer == .tiled,
      workspace.columns.indices.contains(workspace.focusedColumn)
    else { return nil }
    return (workspace.id, workspace.focusedColumn, workspace.columns[workspace.focusedColumn])
  }

  fileprivate func tiledColumn(
    containing windowID: WindowID, on monitorID: MonitorID
  ) -> (workspaceID: WorkspaceID, index: Int, column: Column)? {
    guard let workspace = activeWorkspace(on: monitorID),
      let index = workspace.columns.firstIndex(where: { $0.windows.contains(windowID) })
    else { return nil }
    return (workspace.id, index, workspace.columns[index])
  }

  fileprivate func tiledWidth(of windowID: WindowID, on monitorID: MonitorID, viewport: Rect) -> Double? {
    guard let workspace = activeWorkspace(on: monitorID) else { return nil }
    return computeLayout(
      workspace: workspace, viewport: viewport,
      windows: workspace.columns.flatMap(\.windows).compactMap { windows[$0] },
      settings: layout(on: monitorID)
    ).first { $0.windowID == windowID }?.frame.width
  }
}
