import DefiConfig
import DefiCore
import DefiModel
import Testing

@testable import DefiRuntime

struct NativeFullscreenRuntimeTests {
  private let monitorID = mid(1)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 800)
  private var vp: [MonitorID: Rect] { [monitorID: viewport] }

  @Test
  func `Entry and exit keep the target's slot and width without changing selection`() throws {
    var state = try makeState()
    state.monitors[0].workspaces[0].columns[0].width = .pixels(500)
    state.monitors[0].workspaces[0].columns[1].width = .pixels(420)
    state.monitors[0].workspaces[0].columns[2].width = .pixels(400)
    let frames = { (s: RuntimeState) in
      layoutFrames(for: s.monitors[0].workspaces[0], in: s, viewport: self.viewport).filter { $0.key != wid(2) }
    }
    let before = frames(state)
    state.windows[wid(2)]?.minimumTiledWidth = 900

    reconcile(&state, fullscreen: [2])
    #expect(colIDs(state) == [[1], [2], [3]])
    #expect(state.nativeFullscreenWindowIDs == [wid(2)] && state.windows[wid(2)]?.minimumTiledWidth == nil)
    #expect(state.nativeFullscreenTiledPlacements[wid(2)]?.columnIndex == 1)
    #expect(state.nativeFullscreenTiledPlacements[wid(2)]?.column.width == .pixels(420))
    #expect(state.monitors[0].workspaces[0].columns[1].width == .pixels(420))
    #expect(frames(state) == before)

    _ = focusWindow(wid(3), state: &state)
    synchronizeScrollOffsets(state: &state, viewports: vp)
    try reduce(.centerVisibleColumns, on: monitorID, state: &state, viewports: vp)
    synchronizeScrollOffsets(state: &state, viewports: vp)
    let scrolled = state.monitors[0].workspaces[0]

    reconcile(&state)
    #expect(colIDs(state) == [[1], [2], [3]])
    synchronizeScrollOffsets(state: &state, viewports: vp)
    #expect(state.monitors[0].workspaces[0].scrollFocus == scrolled.scrollFocus)
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == scrolled.targetScrollOffset)
    #expect(state.monitors[0].workspaces[0].scrollOffset == scrolled.scrollOffset)
    #expect(state.monitors[0].workspaces[0].columns[1].width == .pixels(420))
    #expect(state.selectedWindowID(on: monitorID) == wid(3))
    #expect(state.nativeFullscreenTiledPlacements[wid(2)] == nil)
    #expect(state.pendingNativeFullscreenWidthResetWindowIDs == [wid(2)])
  }

  @Test
  func `A pinned window pins again after native fullscreen`() throws {
    var state = try makeState()
    state.monitors[0].workspaces[0].columns[1].pin = .left
    state.maintainWorkspaceLifecycle()
    reconcile(&state, fullscreen: [2])
    reconcile(&state)
    #expect(colIDs(state).first == [2])
    #expect(state.monitors[0].workspaces[0].columns.map(\.pin) == [.left, nil, nil])
  }

  @Test
  func `Late fullscreen observation preserves windows hidden by its space`() throws {
    var state = try makeState()
    reconcile(&state, windows: [try #require(state.windows[wid(2)])], fullscreen: [2])
    #expect(Set(state.windows.keys) == [wid(1), wid(2), wid(3)] && colIDs(state) == [[1], [2], [3]])
  }

  @Test
  func `Explicit window closure is applied while a fullscreen space hides discovery`() throws {
    var state = try makeState()
    reconcile(&state, windows: [try #require(state.windows[wid(2)]), try #require(state.windows[wid(3)])], fullscreen: [2], removed: [1])
    #expect(Set(state.windows.keys) == [wid(2), wid(3)] && state.location(containing: wid(1)) == nil)
    #expect(state.nativeFullscreenWindowIDs == [wid(2)])

    reconcile(&state, windows: [try #require(state.windows[wid(3)])], removed: [2])
    #expect(Set(state.windows.keys) == [wid(3)] && state.nativeFullscreenWindowIDs.isEmpty)
    #expect(state.nativeFullscreenTiledPlacements.isEmpty && state.pendingNativeFullscreenWidthResetWindowIDs.isEmpty)
    #expect(state.location(containing: wid(2)) == nil)
  }

  @Test
  func `Relocating a fullscreen placement keeps its return scroll offset and order`() throws {
    var state = try makeState()
    state.monitors[0].workspaces[0].targetScrollOffset = 120
    reconcile(&state, fullscreen: [2])
    #expect(state.nativeFullscreenTiledPlacements[wid(2)]?.scrollOffset == 120)
    let remaining = [try #require(state.windows[wid(2)]), try #require(state.windows[wid(3)])]
    reconcile(&state, windows: remaining, fullscreen: [2], removed: [1])
    #expect(colIDs(state) == [[2], [3]])
    #expect(state.nativeFullscreenTiledPlacements[wid(2)]?.scrollOffset == 120)
    reconcile(&state, windows: remaining)
    #expect(colIDs(state) == [[2], [3]])
  }

  @Test
  func `Fullscreen exit preserves the latest workspace and focus intent`() throws {
    let config = Config(workspaces: WorkspacesConfig(names: ["home", "other"], defaultName: "home"))
    var state = try makeState(config: config)
    let homeID = WorkspaceID(rawValue: "home"), otherID = WorkspaceID(rawValue: "other")
    try discoverWindow(
      testWindow(4, appID: "other-app", title: "Other workspace", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: monitorID),
      decision: RuleDecision(workspace: otherID), state: &state)
    reconcile(&state, config: config, fullscreen: [2])
    _ = focusWindow(wid(1), state: &state)
    try reduce(.switchWorkspace(otherID), on: monitorID, state: &state)
    _ = focusWindow(wid(4), state: &state)
    reconcile(&state, config: config)
    #expect(state.monitors[0].activeWorkspace == otherID && state.selectedWindowID(on: monitorID) == wid(4))
    #expect(state.location(containing: wid(2))?.workspaceID == homeID && colIDs(state) == [[1], [2], [3]])
  }

  @Test
  func `Fullscreen placement migrates with its workspace when its monitor disconnects`() throws {
    var state = try makeState()
    let fallback = mid(2)
    state.monitors[0].workspaces[0].columns[1].width = .pixels(420)
    state.attachMonitor(fallback)
    reconcile(&state, fullscreen: [2])
    state.retainMonitors(
      [fallback],
      previousViewports: [monitorID: viewport, fallback: Rect(x: 1_000, y: 0, width: 1_000, height: 800)],
      nextViewports: [fallback: Rect(x: 1_000, y: 0, width: 1_200, height: 900)])
    #expect(state.nativeFullscreenTiledPlacements[wid(2)]?.monitorID == fallback)
    reconcile(&state)
    #expect(state.monitorID(containing: wid(2)) == fallback && colIDs(state) == [[1], [2], [3]])
    #expect(state.monitors[0].workspaces[0].columns[1].width == .pixels(504))
    #expect(state.nativeFullscreenTiledPlacements[wid(2)] == nil)
  }

  @Test
  func `Fullscreen does not consume an automatic float placement`() throws {
    var state = try makeState()
    let placement = SuspendedTiledPlacement(
      monitorID: monitorID, workspaceID: state.monitors[0].workspaces[0].id,
      columnIndex: 1, windowIndex: 0, column: state.monitors[0].workspaces[0].columns[1])
    state.suspendedTiledPlacements[wid(2)] = placement
    removeWindow(wid(2), from: &state.monitors[0].workspaces[0], settings: state.layout)
    state.monitors[0].workspaces[0].floatingWindows.append(wid(2))
    state.windows[wid(2)]?.floating = true
    state.windows[wid(2)]?.floatingOrigin = .automatic
    reconcile(&state, fullscreen: [2])
    #expect(state.monitors[0].workspaces[0].floatingWindows.isEmpty && colIDs(state) == [[1], [3], [2]])
    #expect(state.nativeFullscreenFloatingWindowIDs == [wid(2)])
    reconcile(&state)
    #expect(state.suspendedTiledPlacements[wid(2)] == placement && state.nativeFullscreenTiledPlacements[wid(2)] == nil)
    #expect(state.nativeFullscreenFloatingWindowIDs.isEmpty && state.monitors[0].workspaces[0].floatingWindows.contains(wid(2)))
  }

  @Test
  func `Fullscreen target remains navigable but cannot be mutated`() throws {
    var state = try makeState()
    reconcile(&state, fullscreen: [2])
    _ = focusWindow(wid(1), state: &state)
    try reduce(.focusColumn(.right), on: monitorID, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(2))
    let before = state
    try reduce(.maximizeColumn, on: monitorID, state: &state)
    #expect(state == before)
    try reduce(.focusColumn(.left), on: monitorID, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(1))
  }

  @Test
  func `Fullscreen placeholder drives ribbon scroll and keeps scroll across round trip`() throws {
    var state = try makeState()
    reconcile(&state, fullscreen: [2])
    _ = focusWindow(wid(2), state: &state)
    synchronizeScrollOffsets(state: &state, viewports: vp)
    var ws = state.monitors[0].workspaces[0]
    #expect(ws.targetScrollOffset > 0)
    ws.scrollOffset = ws.targetScrollOffset
    let placeholder = try #require(layoutFrames(for: ws, in: state, viewport: viewport)[wid(2)])
    #expect(placeholder.x < viewport.width && placeholder.x + placeholder.width > viewport.x)

    var roundTrip = try makeState()
    _ = focusWindow(wid(2), state: &roundTrip)
    synchronizeScrollOffsets(state: &roundTrip, viewports: vp)
    let scroll = roundTrip.monitors[0].workspaces[0].targetScrollOffset
    reconcile(&roundTrip, fullscreen: [2])
    synchronizeScrollOffsets(state: &roundTrip, viewports: vp)
    #expect(roundTrip.monitors[0].workspaces[0].targetScrollOffset == scroll)
    reconcile(&roundTrip)
    synchronizeScrollOffsets(state: &roundTrip, viewports: vp)
    #expect(roundTrip.monitors[0].workspaces[0].targetScrollOffset == scroll)
  }

  @Test
  func `First width cycle after fullscreen reevaluates the window minimum`() throws {
    var state = try makeState()
    reconcile(&state, fullscreen: [2])
    reconcile(&state)
    _ = focusWindow(wid(2), state: &state)
    state.windows[wid(2)]?.minimumTiledWidth = 900
    try reduce(.cycleWidth(.next), on: monitorID, state: &state, viewports: vp)
    #expect(state.windows[wid(2)]?.minimumTiledWidth == nil && state.pendingNativeFullscreenWidthResetWindowIDs.isEmpty)
  }

  @Test
  func `Multiple fullscreen targets keep original order`() throws {
    var state = try makeState()
    reconcile(&state, fullscreen: [3, 1])
    #expect(colIDs(state) == [[1], [2], [3]])
  }

  @Test
  func `Stacked window returns to its exact position`() throws {
    var state = try makeState()
    state.monitors[0].workspaces[0].columns = [
      Column(windows: [wid(1), wid(2)], focusedWindow: 0, width: .pixels(480)),
      Column(window: wid(3), width: .fraction(0.5)),
    ]
    reconcile(&state, fullscreen: [2])
    #expect(colIDs(state) == [[1], [2], [3]])
    reconcile(&state)
    #expect(colIDs(state) == [[1, 2], [3]] && state.monitors[0].workspaces[0].columns[0].width == .pixels(480))
  }

  @Test
  func `Join, consume, and swap leave a fullscreen neighbor alone while expel proceeds`() throws {
    var joinState = try makeState()
    reconcile(&joinState, fullscreen: [2])
    _ = focusWindow(wid(3), state: &joinState)
    let beforeJoin = joinState
    try reduce(.joinWindow(.right), on: monitorID, state: &joinState)
    #expect(joinState == beforeJoin)

    var state = try makeState(windowCount: 4)
    reconcile(&state, fullscreen: [3])
    #expect(colIDs(state) == [[1], [2], [3], [4]])
    _ = focusWindow(wid(2), state: &state)
    let before = state
    try reduce(.consumeOrExpelWindow(.right), on: monitorID, state: &state)
    try reduce(.swapWindow(.right), on: monitorID, state: &state)
    #expect(state == before)
    try reduce(.joinWindow(.left), on: monitorID, state: &state)
    try reduce(.consumeOrExpelWindow(.right), on: monitorID, state: &state)
    #expect(colIDs(state) == [[1], [2], [3], [4]])
  }

  @Test(arguments: [1, 2, 3, 4], [[], [1], [3], [1, 3], [1, 2, 3, 4]])
  func `Closure uses logical column order with multiple fullscreen windows`(closed: Int, nextFullscreen: [Int]) throws {
    var state = try makeState(windowCount: 4)
    let closedID = UInt64(closed)
    reconcile(&state, fullscreen: [1, 3])
    reconcile(
      &state, windows: orderedWindows(in: state).filter { $0.id != wid(closedID) },
      fullscreen: Set(nextFullscreen.map(UInt64.init)), removed: [closedID])
    reconcile(&state)
    #expect(colIDs(state) == (1...4).filter { $0 != closed }.map { [UInt64($0)] })
  }

  @Test(arguments: [1, 2], [false, true])
  func `Closing a sibling keeps its column in the logical order`(closed: Int, bothFullscreen: Bool) throws {
    var state = try makeState(windowCount: 5)
    state.monitors[0].workspaces[0].columns[0].windows.append(wid(2))
    state.monitors[0].workspaces[0].columns.remove(at: 1)
    let fs: Set<UInt64> = bothFullscreen ? [1, 2, 3] : [1, 3]
    let closedID = UInt64(closed)
    reconcile(&state, fullscreen: [3])
    reconcile(&state, fullscreen: fs)
    reconcile(&state, windows: orderedWindows(in: state).filter { $0.id != wid(closedID) }, fullscreen: fs, removed: [closedID])
    reconcile(&state)
    #expect(colIDs(state) == [[UInt64(closed == 1 ? 2 : 1)], [3], [4], [5]])
  }

  @Test
  func `A fullscreen window sent to another display by its dialog returns there, scaled to it`() throws {
    let other = mid(2)
    let frames = [monitorID: viewport, other: Rect(x: 1_000, y: 0, width: 2_000, height: 800)]
    var state = makeTwoMonitorState()
    state.retainMonitors([monitorID, other], nextViewports: frames)
    var windows = [testWindow(1, processID: 1)]
    reconcile(&state, windows: windows)
    state.monitors[0].workspaces[0].columns[0].width = .pixels(400)
    reconcile(&state, windows: windows, fullscreen: [1])
    windows.append(testWindow(2, processID: 1, transientOwnerID: wid(1), isModal: true, floating: true, floatingOrigin: .automatic))
    reconcile(&state, windows: windows, fullscreen: [1])
    _ = focusWindow(wid(2), state: &state)
    try reduce(.moveWindowToMonitor(.right), on: monitorID, state: &state, monitorFrames: frames, viewports: frames)
    reconcile(&state, windows: windows.map { var window = $0; window.monitorID = other; return window })

    let destination = try #require(state.monitors.first { $0.id == other })
    #expect(homes(of: wid(1), in: state) == [destination.activeWorkspace])
    let column = destination.workspaces.flatMap(\.columns).first { $0.windows == [wid(1)] }
    #expect(column?.width == .pixels(800))
  }

  private func reconcile(
    _ state: inout RuntimeState, windows: [Window]? = nil, config: Config = Config(),
    fullscreen: Set<UInt64> = [], removed: Set<UInt64> = []
  ) {
    reconcileWindows(
      windows ?? orderedWindows(in: state), config: config,
      nativeFullscreenWindowIDs: Set(fullscreen.map(wid)),
      explicitlyRemovedWindowIDs: Set(removed.map(wid)), state: &state)
  }

  private func makeState(config: Config = Config(), windowCount: Int = 3) throws -> RuntimeState {
    var state = makeSingleMonitorState(monitorID, config: config)
    for id: UInt64 in 1...UInt64(windowCount) {
      try discoverWindow(
        testWindow(id, appID: "app-\(id)", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: monitorID),
        decision: RuleDecision(), isFrontmostAppSpawn: true, state: &state)
    }
    return state
  }

  private func orderedWindows(in state: RuntimeState) -> [Window] {
    state.windows.values.sorted { $0.id.rawValue < $1.id.rawValue }
  }

  private func colIDs(_ state: RuntimeState) -> [[UInt64]] {
    state.monitors[0].workspaces[0].columns.map { $0.windows.map(\.rawValue) }
  }
}
