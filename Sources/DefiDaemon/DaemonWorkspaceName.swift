import DefiModel
import Foundation
import DefiUI

/// The display whose active workspace changed since `previous`, the focused one first. A display
/// absent from `previous`, at startup or reconnection, did not switch.
func switchedMonitor(
  from previous: [MonitorID: WorkspaceID], to active: [(MonitorID, WorkspaceID)], focused: MonitorID?
) -> MonitorID? {
  let switched = active.filter { monitor, workspace in previous[monitor].map { $0 != workspace } ?? false }.map(\.0)
  return switched.first { $0 == focused } ?? switched.first
}

@NavigationActor
extension Daemon {
  func announceWorkspaceSwitch() {
    let active = state.monitors.map { ($0.id, $0.activeWorkspace) }
    let switched = switchedMonitor(
      from: lastActiveWorkspaces, to: active, focused: activeMonitorID ?? state.monitors.first?.id)
    lastActiveWorkspaces = Dictionary(active, uniquingKeysWith: { $1 })
    guard config.workspaces.showNameOnSwitch, desktopSessionActive, !overviewState.isOpen,
      let monitorID = switched,
      let monitor = state.monitors.first(where: { $0.id == monitorID }),
      let index = monitor.workspaces.firstIndex(where: { $0.id == monitor.activeWorkspace })
    else { return }
    let name = monitor.workspaces[index].name ?? String(index + 1)
    let animates = config.animation.enabled
    DispatchQueue.main.async { [self] in
      // The Overview opens on the main actor before `overviewState` hears of it.
      guard overviewController?.isOpen != true else { return }
      let controller = workspaceNameController ?? WorkspaceNameController()
      workspaceNameController = controller
      controller.show(name, on: monitorID, animates: animates)
    }
  }
}
