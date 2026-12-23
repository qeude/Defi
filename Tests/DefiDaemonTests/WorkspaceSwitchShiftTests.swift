import DefiModel
import DefiRuntime
import Testing

@testable import DefiDaemon
@testable import DefiUI

struct WorkspaceSwitchShiftTests {
  @Test func switchSlidesAlongTheMonitorsOwnStack() {
    let one = WorkspaceID(rawValue: "1"), two = WorkspaceID(rawValue: "2")
    let created = WorkspaceID(rawValue: "3")
    #expect(workspaceSwitchShift(from: one, to: two, order: [one, two], height: 900) == -900)
    #expect(workspaceSwitchShift(from: two, to: one, order: [one, two], height: 1_440) == 1_440)
    #expect(workspaceSwitchShift(from: two, to: created, order: [one, two], height: 900) == -900)
    #expect(workspaceSwitchShift(from: one, to: one, order: [one, two], height: 900) == nil)
  }

  @Test func sentWindowsTravelTowardTheirWorkspace() {
    let monitorID = MonitorID(rawValue: 1)
    let above = WorkspaceID(rawValue: "1"), active = WorkspaceID(rawValue: "2"), below = WorkspaceID(rawValue: "3")
    let up = WindowID(rawValue: 1), down = WindowID(rawValue: 2), kept = WindowID(rawValue: 3), far = WindowID(rawValue: 4)
    func workspace(_ id: WorkspaceID, _ windows: [WindowID], floating: [WindowID] = []) -> Workspace {
      var workspace = Workspace(id: id, columns: windows.map { Column(window: $0, width: .fraction(0.5)) })
      workspace.floatingWindows = floating
      return workspace
    }
    let monitor = Monitor(id: monitorID, workspaces: [workspace(above, [up]), workspace(active, [kept]),
      workspace(below, [far], floating: [down])], activeWorkspace: active)
    let before: WindowLocationMap = [up: (monitorID, active), down: (monitorID, active), kept: (monitorID, active),
      far: (monitorID, below)]
    #expect(sentWindowTravel(from: before, monitors: [monitor], heights: [monitorID: 900]) == [up: -900, down: 900])
  }

  @Test func onlyADisplaySeenBeforeSwitches() {
    let left = MonitorID(rawValue: 1), right = MonitorID(rawValue: 2)
    let one = WorkspaceID(rawValue: "1"), two = WorkspaceID(rawValue: "2")
    #expect(switchedMonitor(from: [:], to: [(left, one)], focused: left) == nil)
    #expect(switchedMonitor(from: [left: one], to: [(left, one), (right, two)], focused: right) == nil)
    #expect(switchedMonitor(from: [left: one], to: [(left, two)], focused: left) == left)
    #expect(switchedMonitor(from: [left: one, right: one], to: [(left, two), (right, two)], focused: right) == right)
  }
}
