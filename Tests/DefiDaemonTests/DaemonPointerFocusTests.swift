import DefiConfig
import DefiModel
import DefiRuntime
import Foundation
import Testing

@testable import DefiDaemon
@testable import DefiMacOS
@testable import DefiUI

struct DaemonPointerFocusTests {
  @Test(arguments: [("isolated", true), ("suspended", false)])
  @NavigationActor
  func pointerFocusWaitsWhileSystemSettingsLiftsTheStaircase(
    arrangement: String, follows: Bool
  ) async throws {
    try await withPointerDaemon { daemon in
      daemon.displayArrangementStatus = arrangement
      let target = WindowID(rawValue: 2)
      daemon.applyPointerMotion(
        PointerMotionInvocation(windowID: target, timestamp: .greatestFiniteMagnitude),
        pointerWindowID: target
      )
      #expect((daemon.lastPointerWindowID == target) == follows)
    }
  }

  @Test @NavigationActor
  func aBurstOfMotionsFocusesOnceTheWindowUnderTheLast() async throws {
    try await withPointerDaemon(delayMS: 0) { daemon in
      for id in [1, 2, 1, 2] {
        daemon.handlePointerMotion(
          PointerMotionInvocation(windowID: WindowID(rawValue: UInt64(id)), timestamp: .greatestFiniteMagnitude))
      }
      await pointerRests()
      await daemon.pointerHitTestTask?.value
      #expect(daemon.lastPointerWindowID == WindowID(rawValue: 2))
      #expect(daemon.pointerFocusObservedCount == 1)
    }
  }

  @Test @NavigationActor
  func aRestInsideTheSameManagedWindowReadsNoWindowList() async throws {
    try await withPointerDaemon(delayMS: 0) { daemon in
      // Window 9 is not managed: an overlay can hide a change of window beneath it.
      for (id, testsAgain) in [(2, false), (9, true)] {
        let motion = PointerMotionInvocation(
          windowID: WindowID(rawValue: UInt64(id)), timestamp: .greatestFiniteMagnitude)
        daemon.handlePointerMotion(motion)
        await pointerRests()
        await daemon.pointerHitTestTask?.value
        #expect(daemon.lastPointerWindowID == motion.windowID)

        daemon.pointerHitTestTask = nil
        daemon.handlePointerMotion(motion)
        await pointerRests()
        #expect((daemon.pointerHitTestTask != nil) == testsAgain)
        await daemon.pointerHitTestTask?.value
      }
      #expect(daemon.pointerFocusObservedCount == 4)
    }
  }

  @Test @NavigationActor
  func aRestOverAWindowDefiDoesNotManageLeavesNothingToDo() async throws {
    try await withPointerDaemon { daemon in
      daemon.windowManagementStarted = true
      daemon.needsDesktopSync = false
      let panel = WindowID(rawValue: 9)
      daemon.applyPointerMotion(
        PointerMotionInvocation(windowID: panel, timestamp: .greatestFiniteMagnitude), pointerWindowID: panel)
      #expect(daemon.pendingWork == [])
      let later = ProcessInfo.processInfo.systemUptime + 60
      daemon.nextPeriodicWindowRefreshAt = later
      daemon.nextWindowListRefreshAt = later
      daemon.nextApplicationInventoryRefreshAt = later
      daemon.tick()
      #expect(daemon.timerFrequencyHz == 0)

      // A window that has just opened takes the keyboard once Defi manages it.
      let monitorID = try #require(daemon.activeMonitorID)
      let opened = Window(id: panel, appID: "app-9", title: "Window 9",
        frame: Rect(x: 0, y: 0, width: 500, height: 700), monitorID: monitorID)
      daemon.scheduleIdleTick()
      daemon.tickScheduled = false
      daemon.applyDesktopSnapshot(
        DesktopSnapshot(monitors: daemon.latestMonitors, windows: daemon.state.windows.values + [opened], focusedWindowID: nil),
        nativeFocusWasPending: false, forceFullWindowRefresh: false, forceWindowListRefresh: false,
        forceApplicationInventoryRefresh: false, targetedWindowRetryRefresh: false,
        consumePeriodicWindowRefresh: false)
      #expect(daemon.pendingWork.contains("focus") && daemon.tickScheduled)
    }
  }

  @Test @NavigationActor
  func aWaitingPointerFocusEndsWithNewerInput() async throws {
    try await withPointerDaemon { daemon in
      let target = WindowID(rawValue: 2), platform = daemon.platform
      let restedAt = ProcessInfo.processInfo.systemUptime
      platform.targetFrames[target] = Rect(x: 500, y: 0, width: 500, height: 700)
      platform.pendingFrameDebtWindowIDs = [target]
      daemon.applyPointerMotion(
        PointerMotionInvocation(windowID: target, timestamp: restedAt), pointerWindowID: target)
      #expect(daemon.focus.pendingPointerFocus?.windowID == target)

      // The window it waits for may never settle.
      platform.userInputTracker.record(timestamp: restedAt + 1)
      daemon.finishPendingPointerFocusIfReady()
      await daemon.pointerResumeTask?.value
      #expect(daemon.focus.pendingPointerFocus == nil && daemon.lastPointerWindowID == nil)
      #expect(platform.userInputTracker.latestEventTimestamp == restedAt + 1)
    }
  }

  /// The rest timer fires before a later deadline.
  @NavigationActor
  private func pointerRests() async {
    await withCheckedContinuation { done in
      NavigationActor.shared.queue.asyncAfter(deadline: .now() + .milliseconds(1)) { done.resume() }
    }
  }

  @NavigationActor
  private func withPointerDaemon(delayMS: Int = 50, body: @NavigationActor (Daemon) async throws -> Void) async throws {
    let config = "[input]\nfocus_follows_mouse = true\nfocus_follows_mouse_delay_ms = \(delayMS)\n[animation]\nenabled = false\n"
    try await withTestDaemon(prefix: "defi-pointer", config: config) { daemon in
      let monitorID = MonitorID(rawValue: 1)
      daemon.latestMonitors = [MonitorSnapshot(id: monitorID, frame: Rect(x: 0, y: 0, width: 1_000, height: 700))]
      daemon.activeMonitorID = monitorID
      daemon.state.attachMonitor(monitorID)
      for id in 1...2 {
        try discoverWindow(
          Window(id: WindowID(rawValue: UInt64(id)), appID: "app-\(id)", title: "Window \(id)",
            frame: Rect(x: Double(id - 1) * 500, y: 0, width: 500, height: 700), monitorID: monitorID),
          decision: RuleDecision(followFocus: true), isNativelyFocused: id == 1, state: &daemon.state
        )
      }
      focusWindow(WindowID(rawValue: 1), state: &daemon.state)
      try await body(daemon)
    }
  }
}
