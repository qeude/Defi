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
}
