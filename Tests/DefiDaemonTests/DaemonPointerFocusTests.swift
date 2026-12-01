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
    let directory = URL(filePath: "/tmp/defi-pointer-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let daemon = try await makeDaemon(in: directory)
    defer { daemon.flushPendingTopologyWrite() }
    daemon.displayArrangementStatus = arrangement

    let target = WindowID(rawValue: 2)
    daemon.applyPointerMotion(
      PointerMotionInvocation(windowID: target, timestamp: .greatestFiniteMagnitude),
      pointerWindowID: target
    )

    #expect((daemon.lastPointerWindowID == target) == follows)
  }

  @Test
  @NavigationActor
  func aBurstOfMotionsFocusesOnceTheWindowUnderTheLast() async throws {
    let directory = URL(filePath: "/tmp/defi-pointer-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let daemon = try await makeDaemon(in: directory, delayMS: 0)
    defer { daemon.flushPendingTopologyWrite() }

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

  @NavigationActor
  private func makeDaemon(in directory: URL, delayMS: Int = 50) async throws -> Daemon {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configURL = directory.appending(path: "config.toml")
    try "[input]\nfocus_follows_mouse = true\nfocus_follows_mouse_delay_ms = \(delayMS)\n[animation]\nenabled = false\n"
      .write(to: configURL, atomically: true, encoding: .utf8)
    let menuBar = await MainActor.run { MenuBarState(accessibilityTrusted: { false }) }
    let daemon = try Daemon(
      options: DaemonOptions(arguments: [
        "--config", configURL.path, "--socket", directory.appending(path: "daemon.sock").path,
      ]),
      menuBar: menuBar,
      instanceLockURL: directory.appending(path: "daemon.lock"),
      topologyStore: WorkspaceTopologyStore(url: directory.appending(path: "topology.json")),
      workspaceStatePublisher: { _ in },
      desktopSnapshotOverviewUpdater: { _ in }
    )
    let monitorID = MonitorID(rawValue: 1)
    let frame = Rect(x: 0, y: 0, width: 1_000, height: 700)
    daemon.latestMonitors = [MonitorSnapshot(id: monitorID, frame: frame)]
    daemon.activeMonitorID = monitorID
    daemon.state.attachMonitor(monitorID)
    for id in 1...2 {
      try discoverWindow(
        Window(
          id: WindowID(rawValue: UInt64(id)), appID: "app-\(id)", title: "Window \(id)",
          frame: Rect(x: Double(id - 1) * 500, y: 0, width: 500, height: 700), monitorID: monitorID
        ),
        decision: RuleDecision(followFocus: true), isNativelyFocused: id == 1, state: &daemon.state
      )
    }
    focusWindow(WindowID(rawValue: 1), state: &daemon.state)
    return daemon
  }
}
