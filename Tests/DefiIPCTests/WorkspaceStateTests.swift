import DefiIPC
import DefiModel
import Foundation
import Testing

struct WorkspaceStateTests {
  @Test
  func snapshotPreservesDisplayOrderAndWorkspaceContents() throws {
    let firstMonitor = MonitorID(rawValue: 10)
    let secondMonitor = MonitorID(rawValue: 20)
    let dev = WorkspaceID(rawValue: "dev")
    let web = WorkspaceID(rawValue: "web")
    let windowID = WindowID(rawValue: 7)
    let floatingWindowID = WindowID(rawValue: 8)
    let monitors = [
      Monitor(
        id: firstMonitor,
        workspaces: [
          Workspace(id: dev, floatingWindows: [floatingWindowID], focusedLayer: .floating)
        ],
        activeWorkspace: dev
      ),
      Monitor(
        id: secondMonitor,
        workspaces: [
          Workspace(id: dev),
          Workspace(
            id: web,
            columns: [
              Column(window: windowID, width: .fraction(0.8))
            ]),
        ],
        activeWorkspace: web
      ),
    ]
    let windows = [
      windowID: Window(
        id: windowID,
        appID: "com.apple.Safari",
        title: "Web",
        frame: Rect(x: 0, y: 0, width: 800, height: 600)
      ),
      floatingWindowID: Window(
        id: floatingWindowID,
        appID: "com.apple.finder",
        title: "Files",
        frame: Rect(x: 0, y: 0, width: 800, height: 600),
        floating: true
      ),
    ]

    let snapshot = makeWorkspaceStateSnapshot(
      monitors: monitors,
      windows: windows,
      displayOrder: [secondMonitor, firstMonitor],
      focusedMonitorID: secondMonitor,
      workspaceIcons: ["web": "globe"],
      nativeFullscreenWindowIDs: [windowID]
    )

    #expect(snapshot.monitors.map(\.id) == [20, 10])
    #expect(snapshot.monitors.map(\.display) == [1, 2])
    #expect(!snapshot.overviewOpen)
    #expect(snapshot.monitors[0].focused)
    let webSnapshot = try #require(
      snapshot.monitors[0].workspaces.first(where: { $0.name == "web" })
    )
    #expect(webSnapshot.active)
    #expect(webSnapshot.id == "web")
    #expect(webSnapshot.position == 2)
    #expect(webSnapshot.kind == .named)
    #expect(webSnapshot.occupied)
    #expect(webSnapshot.windowCount == 1)
    #expect(webSnapshot.applications == ["com.apple.Safari"])
    #expect(webSnapshot.focusedApplication == "com.apple.Safari")

    let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot))
    let root = try #require(json as? [String: Any])
    #expect(root["overviewOpen"] as? Bool == false)
    let encodedMonitors = try #require(root["monitors"] as? [[String: Any]])
    let encodedWorkspaces = try #require(
      encodedMonitors[0]["workspaces"] as? [[String: Any]]
    )
    let encodedWeb = try #require(
      encodedWorkspaces.first(where: { $0["name"] as? String == "web" })
    )
    #expect(encodedWeb["occupied"] as? Bool == true)
    #expect(encodedWeb["icon"] as? String == "globe")
    #expect(encodedWeb["selectedWindowID"] as? UInt64 == 7)
    let tiled = try #require((encodedWeb["windows"] as? [[String: Any]])?.first)
    #expect(tiled["id"] as? UInt64 == 7)
    #expect(tiled["appID"] as? String == "com.apple.Safari")
    #expect(tiled["column"] as? Int == 1)
    #expect(tiled["row"] as? Int == 1)
    #expect(tiled["floating"] as? Bool == false)
    #expect(tiled["selected"] as? Bool == true)
    #expect(tiled["nativeFullscreen"] as? Bool == true)
    // Any process in the session can read the distributed notification.
    #expect(tiled["title"] == nil)

    let otherWorkspace = try #require(
      (encodedMonitors[1]["workspaces"] as? [[String: Any]])?.first
    )
    #expect(otherWorkspace["selectedWindowID"] as? UInt64 == 8)
    let floating = try #require((otherWorkspace["windows"] as? [[String: Any]])?.first)
    #expect(floating["floating"] as? Bool == true)
    #expect(floating["selected"] as? Bool == true)
    #expect(floating["nativeFullscreen"] as? Bool == false)
    #expect(floating["column"] == nil)
    #expect(floating["row"] == nil)

    let encodedDev = try #require(
      encodedWorkspaces.first(where: { $0["name"] as? String == "dev" })
    )
    #expect(encodedDev["icon"] == nil)
    #expect(encodedDev["selectedWindowID"] == nil)
    #expect((encodedDev["windows"] as? [[String: Any]])?.isEmpty == true)

    var pinnedColumn = Column(window: windowID, width: .fraction(0.3))
    pinnedColumn.pin = .left
    let pinned = makeWorkspaceStateSnapshot(
      monitors: [Monitor(id: firstMonitor, workspaces: [Workspace(id: dev, columns: [pinnedColumn])],
        activeWorkspace: dev)],
      windows: windows, displayOrder: [firstMonitor], focusedMonitorID: nil
    ).monitors[0].workspaces[0]
    #expect(pinned.windows.map(\.pinned) == [true])
    #expect(pinned.windows.map(\.pinEdge) == ["left"] && pinned.windows.map(\.columnWidth) == ["30%"])
    #expect(!pinned.occupied)
    #expect(pinned.applications.isEmpty)
    pinnedColumn.pin = .workspaceLeft
    let own = makeWorkspaceStateSnapshot(
      monitors: [Monitor(id: firstMonitor, workspaces: [Workspace(id: dev, columns: [pinnedColumn])],
        activeWorkspace: dev)],
      windows: windows, displayOrder: [firstMonitor], focusedMonitorID: nil
    ).monitors[0].workspaces[0]
    #expect(own.occupied && own.windows.map(\.pinEdge) == ["left"] && own.windows.map(\.pinScope) == ["workspace"])
    #expect(pinned.windows.map(\.tab) == [nil])
    #expect(tiled["tab"] == nil)

    let tabbed = makeWorkspaceStateSnapshot(
      monitors: [Monitor(id: firstMonitor, workspaces: [Workspace(id: dev, columns: [
        Column(windows: [windowID, floatingWindowID], focusedWindow: 1, width: .fraction(0.5), display: .tabbed),
      ])], activeWorkspace: dev)],
      windows: windows, displayOrder: [firstMonitor], focusedMonitorID: nil
    ).monitors[0].workspaces[0]
    #expect(tabbed.windows.map(\.tab) == ["hidden", "shown"])
  }

  @Test
  func snapshotReportsScratchpadMembershipAndVisibility() throws {
    let firstMonitor = MonitorID(rawValue: 10)
    let secondMonitor = MonitorID(rawValue: 20)
    let dev = WorkspaceID(rawValue: "dev")
    let web = WorkspaceID(rawValue: "web")
    let shownScratchpad = WindowID(rawValue: 1)
    let ordinaryFloating = WindowID(rawValue: 2)
    let parkedScratchpad = WindowID(rawValue: 3)
    var webWorkspace = Workspace(id: web)
    webWorkspace.scratchpadWindows = [parkedScratchpad]
    let monitors = [
      Monitor(
        id: firstMonitor,
        workspaces: [
          Workspace(
            id: dev, floatingWindows: [shownScratchpad, ordinaryFloating], focusedLayer: .floating)
        ],
        activeWorkspace: dev
      ),
      Monitor(id: secondMonitor, workspaces: [webWorkspace], activeWorkspace: web),
    ]
    let windows = [
      shownScratchpad: Window(
        id: shownScratchpad,
        appID: "com.example.notes",
        title: "Notes",
        frame: Rect(x: 0, y: 0, width: 800, height: 600),
        floating: true
      ),
      ordinaryFloating: Window(
        id: ordinaryFloating,
        appID: "com.example.finder",
        title: "Files",
        frame: Rect(x: 0, y: 0, width: 800, height: 600),
        floating: true
      ),
      parkedScratchpad: Window(
        id: parkedScratchpad,
        appID: "com.example.terminal",
        title: "Terminal",
        frame: Rect(x: 0, y: 0, width: 800, height: 600),
        floating: true
      ),
    ]

    let snapshot = makeWorkspaceStateSnapshot(
      monitors: monitors,
      windows: windows,
      displayOrder: [firstMonitor, secondMonitor],
      focusedMonitorID: firstMonitor,
      scratchpadWindowIDs: [shownScratchpad, parkedScratchpad]
    )

    #expect(snapshot.monitors.map(\.scratchpadShown) == [true, false])
    let devSnapshot = snapshot.monitors[0].workspaces[0]
    #expect(devSnapshot.windows.map(\.id) == [1, 2])
    #expect(devSnapshot.windows.map(\.scratchpad) == [true, false])
    #expect(devSnapshot.windowCount == 1)
    #expect(devSnapshot.occupied)
    #expect(devSnapshot.applications == ["com.example.finder"])
    #expect(devSnapshot.selectedWindowID == 1)

    let webSnapshot = snapshot.monitors[1].workspaces[0]
    #expect(webSnapshot.windows.map(\.id) == [3])
    #expect(webSnapshot.windows.map(\.scratchpad) == [true])
    #expect(webSnapshot.windowCount == 0)
    #expect(!webSnapshot.occupied)
    #expect(webSnapshot.applications.isEmpty)

    let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot))
    let root = try #require(json as? [String: Any])
    let encodedMonitors = try #require(root["monitors"] as? [[String: Any]])
    #expect(encodedMonitors.map { $0["scratchpadShown"] as? Bool } == [true, false])
    let encodedDev = try #require(
      (encodedMonitors[0]["workspaces"] as? [[String: Any]])?.first
    )
    let encodedWindows = try #require(encodedDev["windows"] as? [[String: Any]])
    #expect(encodedWindows.map { $0["scratchpad"] as? Bool } == [true, false])
  }

  @Test
  func snapshotReportsOverviewOpen() throws {
    let monitorID = MonitorID(rawValue: 1)
    let workspaceID = WorkspaceID(rawValue: "a")
    let monitors = [
      Monitor(
        id: monitorID, workspaces: [Workspace(id: workspaceID)], activeWorkspace: workspaceID)
    ]
    let snapshot = makeWorkspaceStateSnapshot(
      monitors: monitors,
      windows: [:],
      displayOrder: [monitorID],
      focusedMonitorID: monitorID,
      overviewOpen: true
    )

    let data = try JSONEncoder().encode(snapshot)
    let json = try JSONSerialization.jsonObject(with: data)
    #expect((json as? [String: Any])?["overviewOpen"] as? Bool == true)
  }
}
