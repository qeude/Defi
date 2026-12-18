import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct OverviewRuntimeTests {
  let firstMonitor = mid(1), secondMonitor = mid(2)
  let firstWorkspace = WorkspaceID(rawValue: "1")
  let secondWorkspace = WorkspaceID(rawValue: "2")
  let remoteWorkspace = WorkspaceID(rawValue: "remote")
  let vp1 = Rect(x: 0, y: 0, width: 1_000, height: 800)
  let vp2 = Rect(x: 1_000, y: 0, width: 2_000, height: 1_200)

  @Test func overviewFloatingSelectionCannotEditAnUnrelatedTiledColumn() throws {
    var state = makeState()
    state.windows[wid(99)] = testWindow(99, title: "window", frame: Rect(x: 0, y: 0, width: 800, height: 800), monitorID: firstMonitor, floating: true)
    state.monitors[0].workspaces[0].floatingWindows = [wid(99)]
    let original = state
    #expect(throws: OverviewRuntimeError.invalidDropTarget) {
      try applyOverviewLayoutCommand(.cycleWidth(.next), intent: intent(for: wid(99)), viewports: [:], state: &state)
    }
    #expect(state == original)
  }

  @Test func overviewToggleFloatingCentersAndRemembersTheFloatingFrame() throws {
    var state = makeState()
    let id = wid(1)
    state.monitors[0].workspaces[0].columns = [Column(window: id, width: .fraction(0.5))]
    state.windows[id] = window(id, monitorID: firstMonitor)
    let tiledFrame = try #require(computeLayout(
      workspace: state.monitors[0].workspaces[0], viewport: vp1,
      windows: Array(state.windows.values), settings: state.layout(on: firstMonitor)
    ).first?.frame)
    state.windows[id]?.frame = tiledFrame

    let centered = try applyOverviewLayoutCommand(
      .toggleFloating, intent: intent(for: id), viewports: [firstMonitor: vp1], state: &state)
    let expected = Rect(
      x: vp1.x + (vp1.width - tiledFrame.width) / 2,
      y: vp1.y + (vp1.height - tiledFrame.height) / 2,
      width: tiledFrame.width,
      height: tiledFrame.height
    )
    #expect(centered[id] == expected)
    #expect(state.windows[id]?.frame == expected)

    let moved = Rect(x: 120, y: 90, width: 360, height: 280)
    state.windows[id]?.frame = moved
    _ = try applyOverviewLayoutCommand(
      .toggleFloating, intent: intent(for: id), viewports: [firstMonitor: vp1], state: &state)
    #expect(state.windows[id]?.floating == false)
    #expect(state.lastFloatingFrames[id] == moved)

    let restored = try applyOverviewLayoutCommand(
      .toggleFloating, intent: intent(for: id), viewports: [firstMonitor: vp1], state: &state)
    #expect(restored[id] == moved)
    #expect(state.windows[id]?.frame == moved)
  }

  @Test func overviewFloatingAfterResizeUsesEditedTileDimensions() throws {
    var state = makeState()
    let id = wid(1)
    state.monitors[0].workspaces[0].columns = [Column(window: id, width: .fraction(0.5))]
    state.windows[id] = window(id, monitorID: firstMonitor)
    let initialFrame = try #require(computeLayout(
      workspace: state.monitors[0].workspaces[0], viewport: vp1,
      windows: Array(state.windows.values), settings: state.layout(on: firstMonitor)
    ).first?.frame)
    state.windows[id]?.frame = initialFrame

    try applyOverviewLayoutCommand(
      .setColumnWidth(.set(.fraction(0.3))), intent: intent(for: id),
      viewports: [firstMonitor: vp1], state: &state)
    let editedWorkspace = state.monitors[0].workspaces[0]
    let editedFrame = try #require(computeLayout(
      workspace: editedWorkspace, viewport: vp1,
      windows: Array(state.windows.values), settings: state.layout(on: firstMonitor)
    ).first?.frame)
    #expect(editedFrame != initialFrame)
    #expect(state.windows[id]?.frame == initialFrame)

    let updates = try applyOverviewLayoutCommand(
      .toggleFloating, intent: intent(for: id), viewports: [firstMonitor: vp1], state: &state)
    let expected = centeredFloatingFrame(editedFrame, in: vp1)
    #expect(updates[id] == expected)
    #expect(state.windows[id]?.frame == expected)
  }

  @Test func overviewWidthEditClearsNativeFullscreenWidthReset() throws {
    var state = makeState()
    state.windows[wid(99)] = window(wid(99), monitorID: firstMonitor)
    state.monitors[0].workspaces[0].columns = [Column(window: wid(99), width: .fraction(0.5))]
    state.pendingNativeFullscreenWidthResetWindowIDs.insert(wid(99))
    try applyOverviewLayoutCommand(.cycleWidth(.next), intent: intent(for: wid(99)), viewports: [:], state: &state)
    #expect(!state.pendingNativeFullscreenWidthResetWindowIDs.contains(wid(99)))
  }

  @Test(arguments: [Command.cycleWidth(.next), .maximizeColumn, .moveColumn(.right), .unjoinWindows])
  func layoutEditUsesOverviewSelectionWithoutActivatingItsWorkspace(command: Command) throws {
    var state = makeState()
    let ids = [wid(11), wid(12), wid(13)]
    state.monitors[0].workspaces[1].columns = command == .unjoinWindows
      ? [Column(windows: [ids[0], ids[1]], focusedWindow: 0, width: .fraction(0.5)), Column(window: ids[2], width: .fraction(0.5))]
      : ids.map { Column(window: $0, width: .fraction(0.5)) }
    for id in ids { state.windows[id] = window(id, monitorID: firstMonitor) }
    let originalMonitor = state.monitors[0]
    let editIntent = OverviewWindowIntent(
      windowID: ids[1], expectedAppID: "app", sourceMonitorID: firstMonitor, sourceWorkspaceID: secondWorkspace)
    try applyOverviewLayoutCommand(command, intent: editIntent, viewports: [firstMonitor: vp1], state: &state)
    #expect(state.monitors[0].activeWorkspace == originalMonitor.activeWorkspace)
    #expect(state.monitors[0].workspaces[0] == originalMonitor.workspaces[0])
    #expect(state.monitors[1] == makeState().monitors[1])
    let edited = state.monitors[0].workspaces[1]
    if command == .moveColumn(.right) {
      #expect(edited.columns.map(\.windows) == [[ids[0]], [ids[2]], [ids[1]]])
    } else if command == .unjoinWindows {
      #expect(edited.columns.map(\.windows) == [[ids[0]], [ids[1]], [ids[2]]])
    } else {
      #expect(edited.columns[1].width != originalMonitor.workspaces[1].columns[1].width)
      #expect(edited.columns[0].width == originalMonitor.workspaces[1].columns[0].width)
    }
    let beforeStale = state
    #expect(throws: OverviewRuntimeError.staleWindow(ids[1])) {
      try applyOverviewLayoutCommand(
        command,
        intent: OverviewWindowIntent(windowID: ids[1], expectedAppID: "other", sourceMonitorID: firstMonitor, sourceWorkspaceID: secondWorkspace),
        viewports: [:], state: &state)
    }
    #expect(state == beforeStale)
  }

  @Test
  func `Commits overview ribbon positions once without touching other workspaces`() {
    var state = makeState()
    #expect(applyOverviewScrollOffsets([firstMonitor: [firstWorkspace: 0.5]], state: &state) == [firstMonitor])
    #expect(state.monitors[0].workspaces[0].scrollOffset == 0.5 && state.monitors[0].workspaces[0].targetScrollOffset == 0.5)
    #expect(state.monitors[0].workspaces[1].scrollOffset == 0 && state.monitors[1].workspaces[0].scrollOffset == 0)
    #expect(applyOverviewScrollOffsets([firstMonitor: [firstWorkspace: 0.5]], state: &state).isEmpty)
  }

  @Test
  func `Moves a tiled window to an exact stack atomically`() throws {
    var state = makeState()
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.8))]
    state.monitors[0].workspaces[1].columns = [Column(window: wid(2), width: .fraction(0.5))]
    state.windows = [wid(1): window(wid(1), monitorID: firstMonitor), wid(2): window(wid(2), monitorID: firstMonitor)]
    let result = try applyOverviewDrop(
      intent(for: wid(1)),
      target: .stack(monitorID: firstMonitor, workspaceID: secondWorkspace, columnIndex: 0, windowIndex: 1),
      viewports: [firstMonitor: vp1], state: &state)
    #expect(state.monitors[0].workspaces[0].columns.isEmpty)
    #expect(state.monitors[0].workspaces[1].columns[0].windows == [wid(2), wid(1)])
    #expect(state.monitors[0].activeWorkspace == secondWorkspace && result.focusedWindowID == wid(1))
    let zero = LayoutSettings(
      innerHorizontalGap: 0, innerVerticalGap: 0, outerTopGap: 0, outerRightGap: 0, outerBottomGap: 0, outerLeftGap: 0)
    let layout = computeLayout(
      workspace: state.monitors[0].workspaces[1], viewport: vp1, windows: Array(state.windows.values), settings: zero)
    #expect(layout.map(\.frame) == [Rect(x: 0, y: 0, width: 500, height: 400), Rect(x: 0, y: 400, width: 500, height: 400)])
  }

  @Test
  func `Dropping a sole window onto its own card keeps its column`() throws {
    var state = makeState()
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.8)), Column(window: wid(2), width: .fraction(0.5))]
    state.windows = [wid(1): window(wid(1), monitorID: firstMonitor), wid(2): window(wid(2), monitorID: firstMonitor)]
    _ = try applyOverviewDrop(
      intent(for: wid(1)),
      target: .stack(monitorID: firstMonitor, workspaceID: firstWorkspace, columnIndex: 0, windowIndex: 1),
      viewports: [firstMonitor: vp1], state: &state)
    #expect(state.monitors[0].workspaces[0].columns.map(\.windows) == [[wid(1)], [wid(2)]])
  }

  @Test
  func `Drop between strips inserts a workspace, past the last reuses the trailing one`() throws {
    var state = makeState()
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.8))]
    state.monitors[0].workspaces[0].floatingWindows = [wid(2)]
    state.monitors[0].workspaces[1].columns = [Column(window: wid(3), width: .fraction(0.5))]
    state.windows = [
      wid(1): window(wid(1), monitorID: firstMonitor),
      wid(2): testWindow(2, title: "window", frame: Rect(x: 100, y: 80, width: 300, height: 200),
        monitorID: firstMonitor, floating: true),
      wid(3): window(wid(3), monitorID: firstMonitor),
    ]
    #expect(state.monitors[0].workspaces.map(\.kind) == [.named, .named, .trailing])

    let tiled = try applyOverviewDrop(
      intent(for: wid(1)), target: .newWorkspace(monitorID: firstMonitor, index: 1),
      viewports: [firstMonitor: vp1], state: &state)
    var workspaces = state.monitors[0].workspaces
    #expect(workspaces.map(\.kind) == [.named, .ordinary, .named, .trailing])
    #expect(workspaces[1].id == tiled.workspaceID && workspaces[1].columns.map(\.windows) == [[wid(1)]])
    #expect(state.monitors[0].activeWorkspace == tiled.workspaceID && tiled.focusedWindowID == wid(1))

    let floating = try applyOverviewDrop(
      intent(for: wid(2)), target: .newWorkspace(monitorID: firstMonitor, index: 9),
      viewports: [firstMonitor: vp1], state: &state)
    workspaces = state.monitors[0].workspaces
    #expect(workspaces.map(\.kind) == [.named, .ordinary, .named, .ordinary, .trailing])
    #expect(workspaces[3].id == floating.workspaceID && workspaces[3].floatingWindows == [wid(2)])
    #expect(floating.floatingFrameUpdates[wid(2)] == Rect(x: 100, y: 80, width: 300, height: 200))

    // On another display it keeps its size, at the same relative place.
    let moved = try applyOverviewDrop(
      OverviewWindowIntent(windowID: wid(2), expectedAppID: "app", sourceMonitorID: firstMonitor,
        sourceWorkspaceID: floating.workspaceID),
      target: .newWorkspace(monitorID: secondMonitor, index: 0),
      viewports: [firstMonitor: vp1, secondMonitor: vp2], floatingFrames: [wid(2): Rect(x: 100, y: 80, width: 300, height: 200)],
      state: &state)
    let frame = try #require(moved.floatingFrameUpdates[wid(2)])
    #expect(abs(frame.x - 1_200) < 0.001 && abs(frame.y - 120) < 0.001)
    #expect(abs(frame.width - 300) < 0.001 && abs(frame.height - 200) < 0.001)
  }

  @Test
  func `Rejects stale and fullscreen drops without mutation`() {
    var state = makeState()
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.8))]
    state.windows[wid(1)] = window(wid(1), monitorID: firstMonitor)
    state.nativeFullscreenWindowIDs = [wid(1)]
    let before = state
    let dest = OverviewDropTarget.newColumn(monitorID: firstMonitor, workspaceID: secondWorkspace, columnIndex: 0)
    #expect(throws: OverviewRuntimeError.nativeFullscreen(wid(1))) {
      try applyOverviewDrop(intent(for: wid(1)), target: dest, viewports: [:], state: &state)
    }
    #expect(state == before)

    var stale = before; stale.nativeFullscreenWindowIDs = []
    let staleBefore = stale
    #expect(throws: OverviewRuntimeError.staleSource(wid(1))) {
      try applyOverviewDrop(
        OverviewWindowIntent(windowID: wid(1), expectedAppID: "app", sourceMonitorID: firstMonitor, sourceWorkspaceID: secondWorkspace),
        target: dest, viewports: [:], state: &stale)
    }
    #expect(stale == staleBefore)
    #expect(throws: OverviewRuntimeError.staleSource(wid(1))) {
      try applyOverviewDrop(
        OverviewWindowIntent(windowID: wid(1), expectedAppID: "app", sourceMonitorID: firstMonitor, sourceWorkspaceID: secondWorkspace),
        target: .newWorkspace(monitorID: firstMonitor, index: 0), viewports: [:], state: &stale)
    }
    #expect(stale == staleBefore)
  }

  @Test(arguments: [
    (Rect(x: 100, y: 100, width: 300, height: 200), false, Rect(x: 0.25, y: 0.25, width: 0.3, height: 0.25), Rect(x: 1_500, y: 300, width: 600, height: 300)),
    (Rect(x: -9_000, y: -9_000, width: 300, height: 200), true, Rect(x: 0.9, y: -0.2, width: 0.3, height: 0.25), Rect(x: 2_400, y: 0, width: 600, height: 300)),
  ])
  func `Floating cross monitor drop retains classification and clamps logical frame`(
    initialFrame: Rect, forceTiling: Bool, relativeFrame: Rect, expectedFrame: Rect
  ) throws {
    var state = makeState()
    state.monitors[0].workspaces[0].floatingWindows = [wid(1)]
    state.windows[wid(1)] = testWindow(
      1, title: "window", frame: initialFrame, monitorID: firstMonitor, floating: true, forceTiling: forceTiling)
    let result = try applyOverviewDrop(
      intent(for: wid(1)),
      target: .floating(monitorID: secondMonitor, workspaceID: remoteWorkspace, relativeFrame: relativeFrame),
      viewports: [firstMonitor: vp1, secondMonitor: vp2], state: &state)
    #expect(state.windows[wid(1)]?.floating == true && state.windows[wid(1)]?.monitorID == secondMonitor)
    #expect(state.monitors[1].workspaces[0].floatingWindows == [wid(1)])
    #expect(result.floatingFrameUpdates[wid(1)] == expectedFrame)
  }

  @Test
  func `Owner move carries its transient but transient cannot move alone`() throws {
    var state = makeState()
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.8))]
    state.monitors[0].workspaces[0].floatingWindows = [wid(2)]
    state.windows[wid(1)] = window(wid(1), monitorID: firstMonitor)
    state.windows[wid(2)] = testWindow(
      2, title: "dialog", frame: Rect(x: -9_000, y: -9_000, width: 300, height: 200),
      transientOwnerID: wid(1), monitorID: firstMonitor, floating: true)
    #expect(throws: OverviewRuntimeError.transientWindow(wid(2))) {
      try applyOverviewDrop(
        intent(for: wid(2)),
        target: .floating(monitorID: firstMonitor, workspaceID: secondWorkspace, relativeFrame: Rect(x: 0.2, y: 0.2, width: 0.3, height: 0.25)),
        viewports: [firstMonitor: vp1], state: &state)
    }
    let result = try applyOverviewDrop(
      intent(for: wid(1)),
      target: .newColumn(monitorID: firstMonitor, workspaceID: secondWorkspace, columnIndex: 0),
      viewports: [firstMonitor: vp1], floatingFrames: [wid(2): Rect(x: 200, y: 200, width: 300, height: 200)], state: &state)
    #expect(state.monitors[0].workspaces[1].columns[0].windows == [wid(1)])
    #expect(state.monitors[0].workspaces[1].floatingWindows == [wid(2)])
    #expect(result.floatingFrameUpdates[wid(2)] == Rect(x: 200, y: 200, width: 300, height: 200))
  }

  private func makeState() -> RuntimeState {
    makeTwoMonitorState(
      sourceID: firstMonitor, targetID: secondMonitor,
      config: Config(workspaces: WorkspacesConfig(names: ["1", "2", "remote"], defaultName: "1", monitors: ["remote": 2])))
  }

  private func window(_ id: WindowID, monitorID: MonitorID) -> Window {
    testWindow(id.rawValue, title: "window", frame: Rect(x: 0, y: 0, width: 800, height: 800), monitorID: monitorID)
  }

  private func intent(for id: WindowID) -> OverviewWindowIntent {
    OverviewWindowIntent(windowID: id, expectedAppID: "app", sourceMonitorID: firstMonitor, sourceWorkspaceID: firstWorkspace)
  }
}
