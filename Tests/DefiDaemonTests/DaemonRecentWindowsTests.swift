import AppKit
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

  /// Shows the entries without ordering the panel in, and returns its scroll view and pixels.
  @MainActor
  private func render(_ entries: [RecentWindowsEntry], selection: Int, in controller: RecentWindowsController)
    throws -> (scrollView: NSScrollView, pixels: Data) {
    func scrollView(in view: NSView) -> NSScrollView? {
      view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView).first
    }
    controller.orderFront = { _ in }
    controller.show(entries, selection: selection, on: nil, previews: false)
    #expect(!controller.isVisible)
    let hosting = try #require(controller.hosting)
    hosting.layoutSubtreeIfNeeded()
    let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    return (try #require(scrollView(in: hosting)), try #require(bitmap.tiffRepresentation))
  }

  @Test(.enabled("needs a display") { await MainActor.run { NSScreen.main != nil } }) @MainActor
  func titleChangeKeepsTheOpenSwitchersScrollView() async throws {
    func entries(_ title: String, count: UInt64 = 30) -> [RecentWindowsEntry] {
      (1...count).map {
        RecentWindowsEntry(id: WindowID(rawValue: $0), title: $0 == 26 ? title : "Window \($0)",
          processID: ProcessInfo.processInfo.processIdentifier)
      }
    }
    let controller = RecentWindowsController()
    let opened = try render(entries("before"), selection: 25, in: controller)
    let offset = opened.scrollView.documentVisibleRect.minX
    #expect(offset > 0)

    let retitled = try render(entries("after"), selection: 25, in: controller)
    #expect(retitled.scrollView === opened.scrollView)
    #expect(retitled.scrollView.documentVisibleRect.minX == offset)
    #expect(retitled.pixels != opened.pixels)
    let fresh = try render(entries("after"), selection: 25, in: RecentWindowsController())
    #expect(retitled.pixels == fresh.pixels)

    // A closed window or a new opening still starts centered on its selection.
    let shorter = try render(entries("after", count: 29), selection: 25, in: controller)
    #expect(shorter.scrollView !== opened.scrollView)
    controller.close()
    let reopened = try render(entries("after", count: 29), selection: 0, in: controller)
    #expect(reopened.scrollView !== shorter.scrollView)
    #expect(reopened.scrollView.documentVisibleRect.minX == 0)

    // At rest, the window goes with what AppKit keeps about each scroll view.
    let delay = RecentWindowsController.releaseDelay
    defer { RecentWindowsController.releaseDelay = delay }
    RecentWindowsController.releaseDelay = .zero
    controller.close()
    await controller.release?.value
    #expect(controller.hosting == nil)
    _ = try render(entries("after"), selection: 0, in: controller)
  }
}
