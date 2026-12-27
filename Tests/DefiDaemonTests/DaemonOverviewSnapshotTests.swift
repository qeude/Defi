import DefiConfig
import DefiCore
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import Testing

@testable import DefiDaemon
@testable import DefiUI

struct DaemonOverviewSnapshotTests {
  @Test
  func statusReportsTheScreenRecordingGrantBeforeTheFirstOverview() {
    func status(_ overview: OverviewPreviewPermissionState?, previews: Bool = true, granted: Bool) -> String {
      screenRecordingStatus(previewsEnabled: previews, overview: overview, isGranted: { granted }).rawValue
    }
    // The controller exists, unopened, from the daemon's first layout on, and knows nothing yet.
    #expect(status(.disabled, granted: true) == "granted" && status(nil, granted: true) == "granted")
    #expect(status(.disabled, granted: false) == "not-determined")
    #expect(status(.denied, granted: true) == "denied" && status(.granted, granted: false) == "granted")
    #expect(status(.granted, previews: false, granted: true) == "disabled")
  }

  @Test @NavigationActor
  func overviewShowsFullscreenPlaceholderWhereTheStripDoes() async throws {
    try await withTestDaemon(prefix: "defi-overview", flushTopology: false) { daemon in
      let monitorID = MonitorID(rawValue: 1)
      daemon.state.attachMonitor(monitorID)
      let windows = (1...3).map {
        Window(id: WindowID(rawValue: $0), appID: "app", title: "Window",
          frame: Rect(x: 0, y: 0, width: 500, height: 700), monitorID: monitorID)
      }
      reconcileWindows(windows, config: Config(), state: &daemon.state)
      reconcileWindows(
        windows, config: Config(), nativeFullscreenWindowIDs: [WindowID(rawValue: 1)],
        state: &daemon.state)
      let strip = daemon.state.monitors[0].workspaces[0].columns.map(\.windows)
      #expect(strip.first == [WindowID(rawValue: 1)])
      #expect(daemon.makeOverviewSnapshot().monitors[0].workspaces[0].columns.map(\.windows) == strip)
    }
  }

  @Test @NavigationActor
  func overviewCardsMatchTheWindowsBetweenReservedEdges() async throws {
    try await withTestDaemon(prefix: "defi-overview", config: "[layout]\nreserved_top = 200\n", flushTopology: false) { daemon in
      let ids = [MonitorID(rawValue: 1), MonitorID(rawValue: 2)]
      daemon.latestMonitors = ids.enumerated().map {
        MonitorSnapshot(id: $1, frame: Rect(x: Double($0) * 1_600, y: 25, width: 1_600, height: 1_000))
      }
      ids.forEach { daemon.state.attachMonitor($0) }
      reconcileWindows(ids.map {
        Window(id: WindowID(rawValue: $0.rawValue), appID: "app", title: "Window",
          frame: Rect(x: 0, y: 25, width: 500, height: 700), monitorID: $0)
      }, config: daemon.config, state: &daemon.state)
      // One display follows the config, the other the command.
      try reduce(.setReservedEdges([ids[1]: ReservedEdges(top: 0, bottom: 300)]), state: &daemon.state)

      let snapshot = daemon.makeOverviewSnapshot()
      let free = [Rect(x: 0, y: 225, width: 1_600, height: 800), Rect(x: 1_600, y: 25, width: 1_600, height: 700)]
      for (index, id) in ids.enumerated() {
        let layout = daemon.state.layout(on: id)
        // The close zooms the cards to frames laid out in this rectangle.
        #expect(snapshot.monitorFrames[id] == free[index])
        let window = try #require(computeLayout(workspace: daemon.state.monitors[index].workspaces[0],
          viewport: free[index], windows: Array(daemon.state.windows.values), settings: layout).first?.frame)
        let card = try #require(projectOverview(snapshot: snapshot, monitorID: id,
          bounds: Rect(x: 0, y: 0, width: 1_600, height: 1_000), viewport: OverviewViewport(),
          layout: layout).workspaces[0].windows.first?.frame)
        #expect(abs(card.width / card.height - window.width / window.height) < 0.001)
      }
    }
  }
}
