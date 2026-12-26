import DefiCore
import DefiModel

/// What a column or window command does while a floating window is selected, as in Niri's
/// `Workspace`: the columns behind never change. Returns false for a command it leaves alone.
func applyToFloatingWindow(
  _ windowID: WindowID, _ command: Command, monitorIndex: Int, workspaceIndex: Int,
  viewport: Rect?, displays: [MonitorID: Rect], state: inout RuntimeState
) -> Bool {
  let workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
  switch command {
  case .focusColumn, .focusWindow:
    if let target = floatingFocusTarget(command, from: windowID, in: workspace, state: state),
      let index = workspace.floatingWindows.firstIndex(of: target)
    {
      state.monitors[monitorIndex].workspaces[workspaceIndex].focusedLayer = .floating
      state.monitors[monitorIndex].workspaces[workspaceIndex].focusedFloatingWindow = index
    }
  case .moveColumn(let direction), .moveWindow(let direction):
    guard let viewport, let frame = state.windows[windowID]?.frame else { break }
    let monitorID = state.monitors[monitorIndex].id
    state.windows[windowID]?.frame = movedFloatingFrame(
      frame, toward: direction, in: viewport, otherDisplays: displays.filter { $0.key != monitorID }.map(\.value))
  case .centerColumn:
    guard let viewport, let frame = state.windows[windowID]?.frame else { break }
    let centered = centeredFloatingFrame(frame, in: viewport)
    state.windows[windowID]?.frame.x = centered.x.rounded()
    state.windows[windowID]?.frame.y = centered.y.rounded()
  case .centerVisibleColumns:
    break
  default:
    return false
  }
  // A width the app has yet to settle centers the window where it is now.
  if command.movesFloatingWindow || command == .centerColumn, let frame = state.windows[windowID]?.frame {
    state.windows[windowID]?.floatingWidthRequest?.centerX = frame.x + frame.width / 2
  }
  return true
}

/// An `…-or-monitor` or `…-or-workspace` command on a selected floating window: focus crosses
/// when no floating window is on that side, except from the scratchpad, and a move never does.
func resolvedFloatingCommand(
  _ command: Command, windowID: WindowID, in workspace: Workspace, state: RuntimeState
) -> Command {
  let stays = isScratchpadFamily(windowID, in: state)
  func focus(_ inLayer: Command, orElse crossing: Command) -> Command {
    !stays && floatingFocusTarget(inLayer, from: windowID, in: workspace, state: state) == nil ? crossing : inLayer
  }
  return switch command {
  case .focusColumnOrMonitor(let direction): focus(.focusColumn(direction), orElse: .focusMonitor(direction))
  case .focusWindowOrWorkspace(let direction):
    focus(.focusWindow(direction), orElse: .focusWorkspace(.relative(direction)))
  case .moveColumnOrToMonitor(let direction): .moveColumn(direction)
  case .moveWindowOrToWorkspace(let direction): .moveWindow(direction)
  default: command
  }
}

/// A scratchpad window, or a dialog opened from one, however deep.
private func isScratchpadFamily(_ windowID: WindowID, in state: RuntimeState) -> Bool {
  state.scratchpadWindowIDs.contains(windowID)
    || state.scratchpadWindowIDs.contains(transientRootWindowID(windowID, windows: state.windows))
}

/// The floating window with the nearest center on that side, or the outermost one by its left
/// or top edge for `first` and `last`. Among equals, the one used last, which is on top. From the
/// scratchpad, only its own windows count.
private func floatingFocusTarget(
  _ command: Command, from windowID: WindowID, in workspace: Workspace, state: RuntimeState
) -> WindowID? {
  let direction: Direction
  let center: (Rect) -> Double
  let edge: (Rect) -> Double
  switch command {
  case .focusColumn(let value): (direction, center, edge) = (value, { $0.x + $0.width / 2 }, { $0.x })
  case .focusWindow(let value): (direction, center, edge) = (value, { $0.y + $0.height / 2 }, { $0.y })
  default: return nil
  }
  let candidates = isScratchpadFamily(windowID, in: state)
    ? workspace.floatingWindows.filter { isScratchpadFamily($0, in: state) } : workspace.floatingWindows
  let topFirst = state.recentWindowIDs.filter(candidates.contains) + candidates
  let frames = topFirst.compactMap { id in state.windows[id].map { (id: id, frame: $0.frame) } }
  switch direction {
  case .first: return frames.min { edge($0.frame) < edge($1.frame) }?.id
  case .last: return frames.min { edge($0.frame) > edge($1.frame) }?.id
  case .left, .right, .up, .down, .previous, .next:
    guard let origin = state.windows[windowID].map({ center($0.frame) }) else { return nil }
    let sign: Double = [.left, .up, .previous].contains(direction) ? -1 : 1
    return frames.map { (id: $0.id, distance: sign * (center($0.frame) - origin)) }
      .filter { $0.distance > 0 }.min { $0.distance < $1.distance }?.id
  }
}
