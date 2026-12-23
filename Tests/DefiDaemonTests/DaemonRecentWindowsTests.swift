import DefiConfig
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import Testing

@testable import DefiDaemon
@testable import DefiUI

struct DaemonRecentWindowsTests {
  @NavigationActor
  private func withSingleWindowDaemon(body: @NavigationActor (Daemon) async throws -> Void) async throws {
    try await withTestDaemon(prefix: "defi-recent", flushTopology: false) { daemon in
      daemon.restorationInFlight = true
      let monitorID = MonitorID(rawValue: 1)
      daemon.activeMonitorID = monitorID
      daemon.state.attachMonitor(monitorID)
      try discoverWindow(
        Window(id: WindowID(rawValue: 1), appID: "app", title: "Window",
          frame: Rect(x: 0, y: 0, width: 500, height: 700), monitorID: monitorID),
        decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      try await body(daemon)
    }
  }

  @Test @NavigationActor
  func switcherClosesWhenEveryListedWindowCloses() async throws {
    try await withSingleWindowDaemon { daemon in
      #expect(daemon.handleRecentWindows(.next).ok)
      #expect(daemon.recentWindowsShowTask != nil)
      daemon.state.monitors[0].workspaces[0].columns = []
      daemon.refreshRecentWindowsIfOpen()
      #expect(!daemon.recentWindows.isOpen)
      #expect(daemon.recentWindowsShowTask == nil)
    }
  }

  @Test @NavigationActor
  func scopeCommandsReachTheSwitcher() async throws {
    try await withSingleWindowDaemon { daemon in
      #expect(daemon.handleRecentWindows(.scopeAll).ok && !daemon.recentWindows.isOpen)
      #expect(daemon.handleRecentWindows(.nextInApp).ok && daemon.recentWindows.scope == .all)
      #expect(daemon.handleRecentWindows(.scopeWorkspace).ok && daemon.recentWindows.scope == .workspace)
      #expect(daemon.handleRecentWindows(.scopeAll).ok)
      #expect(daemon.recentWindows.scope == .all && daemon.recentWindows.isOpen)
      daemon.closeRecentWindows()
      // No window: refused, and the release that follows changes nothing.
      daemon.state.monitors[0].workspaces[0].columns = []
      #expect(!daemon.handleRecentWindows(.next).ok && !daemon.recentWindows.isOpen)
      #expect(daemon.handleRecentWindows(.confirm).ok)
    }
  }

  @Test @NavigationActor
  func displayEventWithoutChangeKeepsTheSwitcherOpen() async throws {
    try await withSingleWindowDaemon { daemon in
      #expect(daemon.handleRecentWindows(.next).ok)
      // macOS posts screen-parameter changes when nothing about the displays changed.
      daemon.scheduleDisplayReconciliation()
      #expect(daemon.recentWindows.isOpen)
    }
  }

  @Test @NavigationActor
  func displayGeometryChangeClosesTheSwitcher() async throws {
    try await withTestDaemon(prefix: "defi-recent", flushTopology: false) { daemon in
      daemon.restorationInFlight = true
      let window = Window(id: WindowID(rawValue: 1), appID: "app", title: "Window",
        frame: Rect(x: 0, y: 0, width: 500, height: 700), monitorID: MonitorID(rawValue: 1))
      @NavigationActor func apply(width: Double) {
        daemon.applySnapshot(DesktopSnapshot(
          monitors: [MonitorSnapshot(id: MonitorID(rawValue: 1), frame: Rect(x: 0, y: 0, width: width, height: 700))],
          windows: [window], focusedWindowID: window.id))
      }
      apply(width: 1_000)
      #expect(daemon.handleRecentWindows(.next).ok)
      apply(width: 1_000)
      #expect(daemon.recentWindows.isOpen)
      // A resolution change with one display: the arrangement applies nothing, the snapshot sees it.
      apply(width: 1_200)
      #expect(!daemon.recentWindows.isOpen)
    }
  }
}
