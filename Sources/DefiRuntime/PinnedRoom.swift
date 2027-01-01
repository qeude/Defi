import DefiCore
import DefiModel

extension RuntimeState {
  /// The pinned columns each workspace of a monitor shows once active: its own beside the display's.
  fileprivate func pinnedColumns(onMonitorAt monitorIndex: Int) -> [[Column]] {
    let monitor = monitors[monitorIndex]
    let pinned = monitor.workspaces.map { workspace in
      pinnedColumnIndices(workspace.columns).sorted { $0.value < $1.value }.map { workspace.columns[$0.value] }
    }
    let carried = monitor.workspaces.firstIndex { $0.id == monitor.activeWorkspace }.map { active in
      pinned[active].filter { $0.pin?.staysOnWorkspace == false }
    } ?? []
    return pinned.map { columns in carried + columns.filter { $0.pin?.staysOnWorkspace == true } }
  }

  /// Whether every workspace of the monitor keeps room for its own pinned columns and its strip.
  func pinsFit(onMonitorAt monitorIndex: Int, viewport: Rect) -> Bool {
    let settings = layout(on: monitors[monitorIndex].id)
    return pinnedColumns(onMonitorAt: monitorIndex).allSatisfy {
      workspacePinsFit($0, viewport: viewport, windowsByID: windows, settings: settings)
    }
  }

  /// The widest slot, in points, the display's pinned `column` gets before a workspace of its
  /// monitor loses the room for its own. Nil when none has one.
  public func displayPinRoom(_ column: Column, viewport: Rect) -> Double? {
    guard column.pin?.staysOnWorkspace == false,
      let monitorIndex = monitors.firstIndex(where: {
        $0.workspaces.contains { $0.columns.contains { $0.windows == column.windows } }
      })
    else { return nil }
    let settings = layout(on: monitors[monitorIndex].id)
    return pinnedColumns(onMonitorAt: monitorIndex).compactMap {
      DefiCore.displayPinRoom(column, in: $0, viewport: viewport, windowsByID: windows, settings: settings)
    }.min()
  }
}

/// Returns a workspace's pinned column to its strip where the display's leave it no room, as after
/// a move to another display or a rule that pinned a window. Back on a wider display, it is pinned again.
func releaseCrampedPins(state: inout RuntimeState, viewports: [MonitorID: Rect]) {
  for monitorIndex in state.monitors.indices {
    guard let viewport = viewports[state.monitors[monitorIndex].id] else { continue }
    restoreCrampedPins(onMonitorAt: monitorIndex, viewport: viewport, state: &state)
    // The focused column gives way first: it may be the one that just came.
    for pin in [nil, ColumnPin.workspaceRight, .workspaceLeft] where !state.pinsFit(onMonitorAt: monitorIndex, viewport: viewport) {
      let settings = state.layout(on: state.monitors[monitorIndex].id)
      for (index, columns) in state.pinnedColumns(onMonitorAt: monitorIndex).enumerated()
      where !workspacePinsFit(columns, viewport: viewport, windowsByID: state.windows, settings: settings) {
        let workspace = state.monitors[monitorIndex].workspaces[index]
        guard let column = pin.map({ pinnedColumnIndices(workspace.columns)[$0] }) ?? workspace.focusedColumn,
          workspace.columns.indices.contains(column), let released = workspace.columns[column].pin, released.staysOnWorkspace
        else { continue }
        state.monitors[monitorIndex].workspaces[index].columns[column].pin = nil
        state.monitors[monitorIndex].workspaces[index].columns[column].crampedPin =
          CrampedPin(pin: released, displayWidth: viewport.width)
      }
    }
  }
}

private func restoreCrampedPins(onMonitorAt monitorIndex: Int, viewport: Rect, state: inout RuntimeState) {
  for index in state.monitors[monitorIndex].workspaces.indices {
    for cramped in state.monitors[monitorIndex].workspaces[index].columns.compactMap(\.crampedPin)
    where viewport.width > cramped.displayWidth {
      let before = state
      var workspace = state.monitors[monitorIndex].workspaces[index]
      guard let from = workspace.columns.firstIndex(where: { $0.crampedPin == cramped }) else { continue }
      if pinnedColumnIndices(workspace.columns)[cramped.pin] != nil {
        state.monitors[monitorIndex].workspaces[index].columns[from].crampedPin = nil
        continue
      }
      let focused = workspace.columns.indices.contains(workspace.focusedColumn)
        ? workspace.columns[workspace.focusedColumn].windows : nil
      var column = workspace.columns.remove(at: from)
      column.pin = cramped.pin
      let display = pinnedColumnIndices(workspace.columns)
      let place = cramped.pin.isLeft ? display[.left].map { $0 + 1 } ?? 0 : display[.right] ?? workspace.columns.count
      workspace.columns.insert(column, at: place)
      workspace.focusedColumn = focused.flatMap { windows in workspace.columns.firstIndex { $0.windows == windows } }
        ?? workspace.focusedColumn
      state.monitors[monitorIndex].workspaces[index] = workspace
      if !state.pinsFit(onMonitorAt: monitorIndex, viewport: viewport) { state = before }
    }
  }
}
