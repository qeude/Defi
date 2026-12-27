import DefiConfig
import DefiCore
import DefiModel
import Testing

@testable import DefiRuntime

struct RuntimeMonitorTests {
  private let monitorID = mid(1)
  private let externalID = mid(2)
  private var frames: [MonitorID: Rect] {
    [monitorID: Rect(x: 0, y: 0, width: 1_000, height: 800), externalID: Rect(x: 1_000, y: 0, width: 2_000, height: 1_000)]
  }

  @Test
  func singleWindowLocationMatchesBulkLookup() {
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: externalID, config: Config())
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(1))]
    state.monitors[1].workspaces[0].floatingWindows = [wid(2), wid(1)]
    let locations = state.windowLocationMap()
    for id in [wid(1), wid(2), wid(999)] {
      #expect(state.location(containing: id)?.monitorID == locations[id]?.monitorID)
      #expect(state.location(containing: id)?.workspaceID == locations[id]?.workspaceID)
    }
  }

  @Test
  func `Reserved edges are reduced per monitor`() throws {
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: externalID, config: Config())
    try reduce(.setReservedEdges([monitorID: ReservedEdges(top: 36, bottom: 12)]), state: &state)
    #expect(state.reservedEdgesByMonitor[monitorID] == ReservedEdges(top: 36, bottom: 12))
    #expect(state.reservedEdgesByMonitor[externalID] == nil)
    try reduce(.clearReservedEdges([monitorID]), state: &state)
    #expect(state.reservedEdgesByMonitor[monitorID] == nil)
  }

  @Test
  func `Display resize scales pixel and pre maximized widths`() {
    var state = makeSingleMonitorState(monitorID)
    state.monitors[0].workspaces[0].columns = [
      Column(windows: [wid(1)], focusedWindow: 0, width: .fraction(1), preMaximizedWidth: .pixels(800)),
      Column(window: wid(2), width: .pixels(1_000)),
    ]
    state.retainMonitors(
      [monitorID], previousViewports: [monitorID: Rect(x: 0, y: 0, width: 2_000, height: 1_000)],
      nextViewports: [monitorID: Rect(x: 0, y: 0, width: 1_000, height: 700)])
    #expect(state.monitors[0].workspaces[0].columns[0].preMaximizedWidth == .pixels(400))
  }

  @Test
  func `Disconnected monitor migrates and scales suspended placement`() {
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: externalID)
    let wsID = state.monitors[1].workspaces[0].id
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.5))]
    state.monitors[1].workspaces[0].columns = [Column(window: wid(9), width: .pixels(1_000))]
    state.suspendedTiledPlacements[wid(10)] = SuspendedTiledPlacement(
      monitorID: externalID, workspaceID: wsID, columnIndex: 1, windowIndex: 0,
      column: Column(windows: [wid(10)], focusedWindow: 0, width: .pixels(1_200), preMaximizedWidth: .pixels(800)))
    let pVP = Rect(x: 0, y: 0, width: 1_500, height: 900)
    state.retainMonitors(
      [monitorID], previousViewports: [monitorID: pVP, externalID: Rect(x: 1_500, y: 0, width: 3_000, height: 1_600)],
      nextViewports: [monitorID: pVP])
    #expect(state.suspendedTiledPlacements[wid(10)] == SuspendedTiledPlacement(
      monitorID: monitorID, workspaceID: wsID, columnIndex: 1, windowIndex: 0,
      column: Column(windows: [wid(10)], focusedWindow: 0, width: .pixels(600), preMaximizedWidth: .pixels(400))))
  }

  @Test
  func `Rebound focus monitor requires migrated window to remain selected`() throws {
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: externalID)
    let extWS = state.monitors[1].workspaces[0].id
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.5))]
    state.monitors[1].workspaces[0].columns = [Column(window: wid(9), width: .fraction(0.5))]
    let vp1 = Rect(x: 0, y: 0, width: 1_000, height: 800), vp2 = Rect(x: 1_000, y: 0, width: 1_000, height: 800)
    state.retainMonitors([monitorID], previousViewports: [monitorID: vp1, externalID: vp2], nextViewports: [monitorID: vp1])
    #expect(state.reboundFocusMonitorID(for: wid(9), requestedWorkspaceID: extWS) == nil)
    let idx = try #require(state.monitors[0].workspaces.firstIndex { $0.id == extWS })
    state.monitors[0].activeWorkspace = extWS
    state.monitors[0].workspaces[idx].focusedColumn = 0
    #expect(state.reboundFocusMonitorID(for: wid(9), requestedWorkspaceID: extWS) == monitorID)
  }

  @Test
  func `Each monitor owns a distinct trailing workspace`() throws {
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: externalID, config: Config())
    #expect(state.monitors[0].workspaces.map(\.kind) == [.trailing] && state.monitors[1].workspaces.map(\.kind) == [.trailing])
    #expect(state.monitors[0].workspaces[0].id != state.monitors[1].workspaces[0].id)
    try reduce(.focusWorkspace(.position(5)), on: externalID, state: &state)
    #expect(state.monitors[0].activeWorkspace == state.monitors[0].workspaces[0].id)
    #expect(state.monitors[1].activeWorkspace == state.monitors[1].workspaces[0].id)
  }

  @Test
  func `Move column to monitor keeps stack scales pixels and moves transient`() throws {
    let transientIDs = [12, 7, 14, 3, 11, 5, 13, 4].map { wid(UInt64($0)) }
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: externalID)
    state.monitors[0].workspaces[0].columns = [Column(windows: [wid(1), wid(2)], focusedWindow: 1, width: .pixels(1_000))]
    state.monitors[0].workspaces[0].floatingWindows = transientIDs
    state.monitors[1].workspaces[0].columns = [Column(window: wid(9), width: .fraction(0.5))]
    state.windows = [wid(1): testWindow(1, monitorID: monitorID), wid(2): testWindow(2, monitorID: monitorID),
                     wid(9): testWindow(9, monitorID: externalID)]
    for tID in transientIDs {
      state.windows[tID] = testWindow(
        tID.rawValue, title: "Dialog", frame: Rect(x: 100, y: 100, width: 300, height: 200),
        transientOwnerID: wid(1), monitorID: monitorID, floating: true, floatingOrigin: .automatic)
    }
    try reduce(.moveColumnToMonitor(.right), on: monitorID, state: &state, monitorFrames: frames, viewports: frames)
    #expect(state.monitors[0].workspaces[0].columns.isEmpty)
    #expect(state.monitors[1].workspaces[0].columns[1].windows == [wid(1), wid(2)])
    #expect(state.monitors[1].workspaces[0].columns[1].width == .pixels(2_000))
    #expect(state.monitors[1].workspaces[0].floatingWindows == transientIDs)
    #expect(state.selectedWindowID(on: externalID) == wid(2))
    #expect(transientIDs.allSatisfy { state.windows[$0]?.monitorID == externalID })
  }

  @Test
  func `Move window to monitor creates independent column`() throws {
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: externalID)
    state.monitors[0].workspaces[0].columns = [Column(windows: [wid(1), wid(2)], focusedWindow: 1, width: .fraction(0.6))]
    state.windows = [wid(1): testWindow(1, monitorID: monitorID), wid(2): testWindow(2, monitorID: monitorID)]
    try reduce(.moveWindowToMonitor(.right), on: monitorID, state: &state, monitorFrames: frames, viewports: frames)
    #expect(state.monitors[0].workspaces[0].columns[0].windows == [wid(1)])
    #expect(state.monitors[1].workspaces[0].columns[0].windows == [wid(2)])
    #expect(state.monitors[1].workspaces[0].columns[0].width == .fraction(0.6))
    #expect(state.selectedWindowID(on: externalID) == wid(2))
  }

  @Test
  func `Move to missing spatial monitor is strict no op`() throws {
    var state = makeTwoMonitorState(sourceID: monitorID, targetID: externalID)
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.5))]
    state.monitors[0].workspaces[0].floatingWindows = [wid(2)]
    state.monitors[0].workspaces[0].focusedLayer = .floating
    state.windows = [wid(1): testWindow(1, monitorID: monitorID), wid(2): testWindow(2, monitorID: monitorID)]
    #expect(try changedState(after: .moveColumnToMonitor(.left), on: monitorID, from: state, monitorFrames: frames) == nil)
  }
}

struct MonitorMoveFocusTests {
  private let sourceID = MonitorID(rawValue: 1)
  private let targetID = MonitorID(rawValue: 2)
  private var equalFrames: [MonitorID: Rect] {
    [sourceID: Rect(x: 0, y: 0, width: 1_000, height: 800), targetID: Rect(x: 1_000, y: 0, width: 1_000, height: 800)]
  }

  @Test
  func crossMonitorMoveIsFocusBearingWhenSelectionIdentityIsUnchanged() {
    let windowID = WindowID(rawValue: 1)
    #expect(commandShouldFocusWindow(.moveWindowToMonitor(.right),
      previousSelectedWindowID: windowID, selectedWindowID: windowID,
      selectedFloatingWindowID: nil, movesAcrossMonitors: true))
  }

  @Test
  func columnTransferMovesTheFocusedFloatingWindow() throws {
    let (tiledID, floatingID) = (WindowID(rawValue: 1), WindowID(rawValue: 2))
    var state = makeTwoMonitorState(sourceID: sourceID, targetID: targetID)
    state.monitors[0].workspaces[0].columns = [Column(window: tiledID, width: .fraction(0.5))]
    state.monitors[0].workspaces[0].floatingWindows = [floatingID]
    state.monitors[0].workspaces[0].focusedLayer = .floating
    state.windows = [
      tiledID: testWindow(1, title: "Tiled", monitorID: sourceID),
      floatingID: testWindow(2, title: "Floating", frame: Rect(x: 100, y: 100, width: 300, height: 200),
        monitorID: sourceID, floating: true, floatingOrigin: .user),
    ]
    try reduce(.moveColumnToMonitor(.right), on: sourceID, state: &state, monitorFrames: equalFrames)
    #expect(state.monitors[0].workspaces[0].columns.flatMap(\.windows) == [tiledID])
    #expect(state.monitors[0].workspaces[0].floatingWindows.isEmpty)
    #expect(state.monitors[1].workspaces[0].floatingWindows == [floatingID])
  }

  @Test
  func columnTransferPreservesTheFocusedStackWhenATransientHasAnotherOwner() throws {
    let (ownerID, stackMateID, transientID) = (WindowID(rawValue: 1), WindowID(rawValue: 2), WindowID(rawValue: 3))
    var state = makeTwoMonitorState(sourceID: sourceID, targetID: targetID)
    state.monitors[0].workspaces[0].columns = [
      Column(window: ownerID, width: .fraction(0.5)),
      Column(windows: [stackMateID, transientID], focusedWindow: 1, width: .pixels(700)),
    ]
    state.monitors[0].workspaces[0].focusedColumn = 1
    state.windows = [
      ownerID: testWindow(1, title: "Owner", monitorID: sourceID),
      stackMateID: testWindow(2, title: "Stack mate", monitorID: sourceID),
      transientID: testWindow(3, title: "Dialog", transientOwnerID: ownerID, monitorID: sourceID, forceTiling: true),
    ]
    try reduce(.moveColumnToMonitor(.right), on: sourceID, state: &state, monitorFrames: equalFrames)
    #expect(state.monitors[1].workspaces[0].columns.first
      == Column(windows: [stackMateID, transientID], focusedWindow: 1, width: .pixels(700)))
    #expect(state.monitors[1].workspaces[0].columns.flatMap(\.windows).contains(ownerID))
    #expect(state.selectedWindowID(on: targetID) == transientID)
  }

  @Test
  func movingOwnerKeepsForceTiledTransientColumnMetadata() throws {
    let (ownerID, transientID) = (WindowID(rawValue: 1), WindowID(rawValue: 2))
    var state = makeTwoMonitorState(sourceID: sourceID, targetID: targetID)
    state.monitors[0].workspaces[0].columns = [
      Column(window: ownerID, width: .fraction(0.5)),
      Column(window: transientID, width: .pixels(700), preMaximizedWidth: .pixels(400)),
    ]
    state.windows = [
      ownerID: testWindow(1, title: "Owner", monitorID: sourceID),
      transientID: testWindow(2, title: "Dialog", transientOwnerID: ownerID, monitorID: sourceID, forceTiling: true),
    ]
    let frames = [sourceID: Rect(x: 0, y: 0, width: 1_000, height: 800), targetID: Rect(x: 1_000, y: 0, width: 2_000, height: 800)]
    try reduce(.moveColumnToMonitor(.right), on: sourceID, state: &state, monitorFrames: frames, viewports: frames)
    let transientColumn = try #require(state.monitors[1].workspaces[0].columns.first { $0.windows.contains(transientID) })
    #expect(transientColumn.width == .pixels(1_400))
    #expect(transientColumn.preMaximizedWidth == .pixels(800))
    #expect(state.monitors[1].workspaces[0].floatingWindows.contains(transientID) == false)
  }

  @Test(arguments: [false, true])
  func `An owner takes its tiled dialog from another workspace at its width`(inOverview: Bool) throws {
    var state = makeTwoMonitorState(sourceID: sourceID, targetID: targetID)
    state.windows = [
      wid(1): testWindow(1, monitorID: sourceID),
      wid(2): testWindow(2, transientOwnerID: wid(1), monitorID: sourceID, forceTiling: true),
      wid(3): testWindow(3, monitorID: sourceID),
    ]
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.5))]
    state.monitors[0].workspaces[1].columns = [
      Column(windows: [wid(2), wid(3)], focusedWindow: 0, width: .fraction(1), preMaximizedWidth: .pixels(400))
    ]
    let frames = [sourceID: Rect(x: 0, y: 0, width: 1_000, height: 800), targetID: Rect(x: 1_000, y: 0, width: 2_000, height: 800)]
    if inOverview {
      _ = try applyOverviewDrop(
        OverviewWindowIntent(
          windowID: wid(1), expectedAppID: "app", sourceMonitorID: sourceID,
          sourceWorkspaceID: state.monitors[0].workspaces[0].id),
        target: .newColumn(monitorID: targetID, workspaceID: state.monitors[1].activeWorkspace, columnIndex: 0),
        viewports: frames, state: &state)
    } else {
      try reduce(.moveColumnToMonitor(.right), on: sourceID, state: &state, monitorFrames: frames, viewports: frames)
    }
    #expect(state.monitors[1].workspaces[0].columns == [
      Column(window: wid(1), width: .fraction(0.5)),
      Column(window: wid(2), width: .fraction(1), preMaximizedWidth: .pixels(800)),
    ])
  }

  @Test
  func movingOwnerPreservesStackedForceTiledTransients() throws {
    let ownerID = WindowID(rawValue: 1)
    let stackedTransientIDs = [WindowID(rawValue: 2), WindowID(rawValue: 3)]
    let trailingTransientID = WindowID(rawValue: 4)
    var state = makeTwoMonitorState(sourceID: sourceID, targetID: targetID)
    state.monitors[0].workspaces[0].columns = [
      Column(window: ownerID, width: .fraction(0.5)),
      Column(windows: stackedTransientIDs, focusedWindow: 1, width: .pixels(700), preMaximizedWidth: .pixels(400)),
      Column(window: trailingTransientID, width: .fraction(0.4)),
    ]
    state.windows[ownerID] = testWindow(1, title: "Owner", monitorID: sourceID)
    for id in stackedTransientIDs + [trailingTransientID] {
      state.windows[id] = testWindow(id.rawValue, title: "Dialog", frame: Rect(x: 0, y: 0, width: 500, height: 350),
        transientOwnerID: ownerID, monitorID: sourceID, forceTiling: true)
    }
    try reduce(.moveColumnToMonitor(.right), on: sourceID, state: &state, monitorFrames: equalFrames)
    #expect(state.monitors[1].workspaces[0].columns == [
      Column(window: ownerID, width: .fraction(0.5)),
      Column(windows: stackedTransientIDs, focusedWindow: 1, width: .pixels(700), preMaximizedWidth: .pixels(400)),
      Column(window: trailingTransientID, width: .fraction(0.4)),
    ])
  }

  @Test
  func movingOwnerPreservesAutomaticTransientStackPlacement() throws {
    let workspaceID = WorkspaceID(rawValue: "dev")
    let (ownerID, transientID) = (WindowID(rawValue: 1), WindowID(rawValue: 2))
    let config = Config(workspaces: WorkspacesConfig(names: [workspaceID.rawValue]))
    var state = makeTwoMonitorState(sourceID: sourceID, targetID: targetID, config: config)
    let targetWorkspaceID = state.monitors[1].activeWorkspace
    state.monitors[0].workspaces[0].columns = [Column(window: ownerID, width: .pixels(500))]
    state.monitors[0].workspaces[0].floatingWindows = [transientID]
    state.windows = [
      ownerID: testWindow(1, title: "Owner", monitorID: sourceID),
      transientID: testWindow(2, title: "Dialog", frame: Rect(x: 100, y: 100, width: 300, height: 200),
        transientOwnerID: ownerID, monitorID: sourceID, floating: true, floatingOrigin: .automatic),
    ]
    state.suspendedTiledPlacements[transientID] = SuspendedTiledPlacement(
      monitorID: sourceID, workspaceID: workspaceID, columnIndex: 0, windowIndex: 1,
      column: Column(windows: [ownerID, transientID], focusedWindow: 0, width: .pixels(500))
    )
    let frames = [sourceID: Rect(x: 0, y: 0, width: 1_000, height: 800), targetID: Rect(x: 1_000, y: 0, width: 2_000, height: 1_000)]
    try reduce(.moveColumnToMonitor(.right), on: sourceID, state: &state, monitorFrames: frames, viewports: frames)
    let placement = try #require(state.suspendedTiledPlacements[transientID])
    #expect(placement.monitorID == targetID)
    #expect(placement.workspaceID == targetWorkspaceID)
    #expect(placement.columnIndex == 0)
    #expect(placement.column.width == .pixels(1_000))
    var observedTransient = try #require(state.windows[transientID])
    observedTransient.floating = false
    _ = reconcileWindows([try #require(state.windows[ownerID]), observedTransient], config: config, state: &state)
    #expect(state.monitors[1].workspaces[0].columns == [
      Column(windows: [ownerID, transientID], focusedWindow: 0, width: .pixels(1_000))
    ])
  }

  @Test(arguments: [false, true], [true, false])
  func `A dialog lands beside its owner, which keeps its place`(onOtherDisplay: Bool, dialogFloats: Bool) throws {
    var state = makeTwoMonitorState(sourceID: sourceID, targetID: targetID)
    let command: Command
    let home: (monitor: Int, workspace: Int)
    if onOtherDisplay {
      (command, home) = (.moveWindowToMonitor(.right), (1, 0))
    } else {
      (command, home) = (.moveWindowToWorkspaceTarget(.position(2), follow: true), (0, 1))
    }
    let homeID = state.monitors[home.monitor].id
    let strip = [Column(window: wid(1), width: .fraction(0.7)), Column(window: wid(2), width: .fraction(0.5)), Column(window: wid(3), width: .fraction(0.5))]
    state.monitors[home.monitor].workspaces[home.workspace].columns = strip
    state.monitors[home.monitor].workspaces[home.workspace].focusedColumn = 1
    state.monitors[0].activeWorkspace = state.monitors[0].workspaces[0].id
    let dialog = wid(4)
    if dialogFloats {
      state.monitors[0].workspaces[0].floatingWindows = [dialog]
      state.monitors[0].workspaces[0].focusedLayer = .floating
    } else {
      state.monitors[0].workspaces[0].columns = [Column(window: dialog, width: .fraction(0.4))]
    }
    for id: UInt64 in 1...3 { state.windows[wid(id)] = testWindow(id, monitorID: homeID) }
    state.windows[dialog] = testWindow(
      4, transientOwnerID: wid(1), monitorID: sourceID, floating: dialogFloats, floatingOrigin: dialogFloats ? .user : nil)
    let homeWorkspace = state.monitors[home.monitor].workspaces[home.workspace].id

    try reduce(command, on: sourceID, state: &state, monitorFrames: equalFrames, viewports: equalFrames)

    #expect(homes(of: dialog, in: state) == [homeWorkspace])
    let landed = try #require(state.monitors.flatMap(\.workspaces).first { $0.id == homeWorkspace })
    #expect(landed.columns == (dialogFloats ? strip : [strip[0], Column(window: dialog, width: .fraction(0.4))] + strip[1...]))
    #expect(landed.focusedColumn == (dialogFloats ? 0 : 1))
    #expect(landed.floatingWindows == (dialogFloats ? [dialog] : []))
    #expect(state.selectedWindowID(on: homeID) == dialog)
  }

  @Test
  func `A dialog brings its owner from a third workspace once, at its width`() throws {
    var state = makeTwoMonitorState(sourceID: sourceID, targetID: targetID)
    state.monitors[0].activeWorkspace = state.monitors[0].workspaces[0].id
    state.monitors[0].workspaces[0].floatingWindows = [wid(2)]
    state.monitors[0].workspaces[0].focusedLayer = .floating
    state.monitors[0].workspaces[1].columns = [Column(window: wid(1), width: .fraction(0.7))]
    let strip = [Column(window: wid(3), width: .fraction(0.5)), Column(window: wid(4), width: .fraction(0.5))]
    state.monitors[1].workspaces[0].columns = strip
    state.windows = [
      wid(1): testWindow(1, monitorID: sourceID),
      wid(2): testWindow(2, transientOwnerID: wid(1), monitorID: sourceID, floating: true, floatingOrigin: .user),
      wid(3): testWindow(3, monitorID: targetID), wid(4): testWindow(4, monitorID: targetID),
    ]
    try reduce(.moveWindowToMonitor(.right), on: sourceID, state: &state, monitorFrames: equalFrames, viewports: equalFrames)
    #expect(homes(of: wid(1), in: state) == [state.monitors[1].activeWorkspace])
    #expect(state.monitors[1].workspaces[0].columns == [strip[0], Column(window: wid(1), width: .fraction(0.7)), strip[1]])
    #expect(state.monitors[1].workspaces[0].focusedColumn == 1)
    #expect(state.selectedWindowID(on: targetID) == wid(2))
  }
}
