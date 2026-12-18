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
      // The rest timer fires before a later deadline; the hit test then runs once.
      await withCheckedContinuation { done in
        NavigationActor.shared.queue.asyncAfter(deadline: .now() + .milliseconds(1)) { done.resume() }
      }
      await daemon.pointerHitTestTask?.value
      #expect(daemon.lastPointerWindowID == WindowID(rawValue: 2))
      #expect(daemon.pointerFocusObservedCount == 1)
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
