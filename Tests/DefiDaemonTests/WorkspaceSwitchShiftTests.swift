import DefiModel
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

  @Test func onlyADisplaySeenBeforeSwitches() {
    let left = MonitorID(rawValue: 1), right = MonitorID(rawValue: 2)
    let one = WorkspaceID(rawValue: "1"), two = WorkspaceID(rawValue: "2")
    #expect(switchedMonitor(from: [:], to: [(left, one)], focused: left) == nil)
    #expect(switchedMonitor(from: [left: one], to: [(left, one), (right, two)], focused: right) == nil)
    #expect(switchedMonitor(from: [left: one], to: [(left, two)], focused: left) == left)
    #expect(switchedMonitor(from: [left: one, right: one], to: [(left, two), (right, two)], focused: right) == right)
  }
}
