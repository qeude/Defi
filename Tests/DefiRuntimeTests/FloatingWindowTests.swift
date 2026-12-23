import DefiConfig
import DefiModel
import Foundation
import Testing

@testable import DefiRuntime

struct FloatingWindowTests {
  private let monitorID = mid(1)
  private let tools = WorkspaceID(rawValue: "tools")

  @Test
  func `Floating layer activation and cycling wrap`() throws {
    var state = try makeState([window(40), window(41, floating: true), window(42, floating: true)])
    #expect(state.selectedWindowID(on: monitorID) == wid(40))
    try reduce(.activateFloating, on: monitorID, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(41))
    try reduce(.focusFloating(.previous), on: monitorID, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(42))
    try reduce(.focusFloating(.next), on: monitorID, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(41))
  }

  enum FloaterKind: CaseIterable { case plain, dialog, scratchpad }

  @Test(arguments: FloaterKind.allCases)
  func `Activate floating again returns to the exact column and stacked window`(kind: FloaterKind) throws {
    var state = try makeState([window(45), window(46), window(47), window(48)])
    try reduce(.focusWindowID(wid(47)), on: monitorID, state: &state)
    try reduce(.joinWindow(.right), on: monitorID, state: &state)
    var floaters = [window(49, floating: true), window(50, floating: true)]
    if kind == .dialog { for index in floaters.indices { floaters[index].transientOwnerID = wid(45) } }
    for floater in floaters { try discoverWindow(floater, decision: RuleDecision(), state: &state) }
    if kind == .scratchpad { state.scratchpadWindowIDs = floaters.map(\.id) }
    try reduce(.focusWindowID(wid(46)), on: monitorID, state: &state)
    let left = state.monitors[0].workspaces[0]
    #expect(left.focusedColumn > 0 && Set(left.columns[left.focusedColumn].windows) == [wid(46), wid(47)])

    try reduce(.activateFloating, on: monitorID, state: &state)
    try reduce(.focusFloating(.next), on: monitorID, state: &state)
    let floating = try #require(state.selectedWindowID(on: monitorID))
    #expect(floaters.map(\.id).contains(floating))
    try reduce(.activateFloating, on: monitorID, state: &state)
    let returned = state.monitors[0].workspaces[0]
    #expect(state.selectedWindowID(on: monitorID) == wid(46))
    #expect(returned.columns == left.columns && returned.focusedColumn == left.focusedColumn)
    #expect(returned.targetScrollOffset == left.targetScrollOffset)

    try reduce(.activateFloating, on: monitorID, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == floating)
  }

  @Test
  func `Activate floating returns to a column in native fullscreen`() throws {
    var state = try makeState([window(45), window(46), window(47, floating: true)])
    try reduce(.focusWindowID(wid(45)), on: monitorID, state: &state)
    state.nativeFullscreenWindowIDs = [wid(45)]
    try reduce(.activateFloating, on: monitorID, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(47))
    try reduce(.activateFloating, on: monitorID, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(45))
  }

  @Test(arguments: [Command.focusColumn(.next), .focusWindow(.next), .cycleWidth(.next), .maximizeColumn])
  func `Tiled commands preserve focused floater without columns`(command: Command) throws {
    var state = try makeState([window(43, floating: true), window(44, floating: true)])
    try reduce(.activateFloating, on: monitorID, state: &state)
    try reduce(.focusFloating(.next), on: monitorID, state: &state)
    try reduce(command, on: monitorID, state: &state)
    #expect(state.selectedWindowID(on: monitorID) == wid(44) && state.monitors[0].workspaces[0].focusedLayer == .floating)
  }

  @Test
  func `Toggle floating uses fallback selected floater and clamps remaining selection`() throws {
    var state = try makeState([window(50, floating: true), window(51, floating: true)])
    state.monitors[0].workspaces[0].focusedLayer = .tiled
    state.monitors[0].workspaces[0].focusedFloatingWindow = 1
    try reduce(.toggleFloating, on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].floatingWindows == [wid(50)])
    #expect(state.monitors[0].workspaces[0].columns[0].windows == [wid(51)])
    #expect(state.windows[wid(51)]?.floatingOrigin == .user)

    var clamp = try makeState([window(52, floating: true), window(53, floating: true)])
    try reduce(.activateFloating, on: monitorID, state: &clamp)
    try reduce(.focusFloating(.next), on: monitorID, state: &clamp)
    try reduce(.toggleFloating, on: monitorID, state: &clamp)
    try reduce(.activateFloating, on: monitorID, state: &clamp)
    #expect(clamp.monitors[0].workspaces[0].focusedFloatingWindow == 0 && clamp.selectedWindowID(on: monitorID) == wid(52))
  }

  @Test
  func `Floating focus command requires valid floating selection`() {
    #expect(!commandShouldFocusWindow(
      .activateFloating, previousSelectedWindowID: wid(70), selectedWindowID: wid(70), selectedFloatingWindowID: nil))
    #expect(commandShouldFocusWindow(
      .focusFloating(.next), previousSelectedWindowID: wid(71), selectedWindowID: wid(71), selectedFloatingWindowID: wid(71)))
  }

  @Test
  func `Native floating focus activates its workspace`() throws {
    var state = makeToolsState()
    try discoverWindow(window(60, floating: true), decision: RuleDecision(workspace: tools), state: &state)
    #expect(focusWindow(wid(60), state: &state))
    #expect(state.monitors[0].activeWorkspace == tools && state.selectedWindowID(on: monitorID) == wid(60))
  }

  @Test
  func `Move focused floater preserves layer and clears suspended placement`() throws {
    var state = try makeState([window(61, floating: true)], config: toolsConfig)
    try reduce(.activateFloating, on: monitorID, state: &state)
    state.suspendedTiledPlacements[wid(61)] = SuspendedTiledPlacement(
      monitorID: monitorID, workspaceID: state.monitors[0].activeWorkspace,
      columnIndex: 0, windowIndex: 0, column: Column(window: wid(61), width: .pixels(900)))
    try reduce(.moveWindowToWorkspace(tools), on: monitorID, state: &state)
    #expect(state.monitors[0].activeWorkspace == tools && state.monitors[0].workspaces[1].floatingWindows == [wid(61)])
    #expect(state.selectedWindowID(on: monitorID) == wid(61) && state.suspendedTiledPlacements[wid(61)] == nil)
  }

  @Test
  func `Column move carries the focused floater and leaves the strip`() throws {
    var state = try makeState([window(65), window(66, floating: true)], config: toolsConfig)
    try reduce(.activateFloating, on: monitorID, state: &state)
    try reduce(.moveColumnToWorkspace(.named(tools.rawValue), follow: true), on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].columns.flatMap(\.windows) == [wid(65)])
    #expect(state.monitors[0].workspaces[1].floatingWindows == [wid(66)] && state.selectedWindowID(on: monitorID) == wid(66))
  }

  @Test
  func `Move focused tile selects tiled layer in target workspace`() throws {
    var state = try makeState([window(68)], config: toolsConfig)
    try discoverWindow(
      window(69, floating: true), decision: RuleDecision(workspace: tools, followFocus: true),
      isNativelyFocused: true, state: &state)
    try reduce(.switchWorkspace(WorkspaceID(rawValue: "dev")), on: monitorID, state: &state)
    try reduce(.moveWindowToWorkspace(tools), on: monitorID, state: &state)
    #expect(state.monitors[0].activeWorkspace == tools && state.monitors[0].workspaces[1].focusedLayer == .tiled)
    #expect(state.selectedWindowID(on: monitorID) == wid(68))
  }

  @Test
  func `Move fallback selected floater without columns`() throws {
    var state = try makeState([window(62, floating: true)], config: toolsConfig)
    #expect(state.monitors[0].workspaces[0].focusedLayer == .tiled)
    try reduce(.moveWindowToWorkspace(tools), on: monitorID, state: &state)
    #expect(state.monitors[0].activeWorkspace == tools && state.monitors[0].workspaces[0].floatingWindows.isEmpty)
    #expect(state.monitors[0].workspaces[1].floatingWindows == [wid(62)] && state.selectedWindowID(on: monitorID) == wid(62))
  }

  @Test
  func `Follow focus selects new floating or tiled window`() throws {
    var floatState = makeToolsState()
    try discoverWindow(window(63, floating: true), decision: RuleDecision(workspace: tools), state: &floatState)
    try discoverWindow(
      window(64, floating: true), decision: RuleDecision(workspace: tools, followFocus: true),
      isNativelyFocused: true, state: &floatState)
    #expect(floatState.monitors[0].activeWorkspace == tools && floatState.monitors[0].workspaces[1].focusedLayer == .floating)
    #expect(floatState.selectedWindowID(on: monitorID) == wid(64))

    var tileState = makeToolsState()
    try discoverWindow(
      window(65, floating: true), decision: RuleDecision(workspace: tools, followFocus: true),
      isNativelyFocused: true, state: &tileState)
    try discoverWindow(
      window(66), decision: RuleDecision(workspace: tools, followFocus: true), isNativelyFocused: true, state: &tileState)
    #expect(tileState.monitors[0].activeWorkspace == tools && tileState.monitors[0].workspaces[1].focusedLayer == .tiled)
    #expect(tileState.selectedWindowID(on: monitorID) == wid(66))
  }

  @Test(arguments: [false, true])
  func `Automatic floater reclassifies as tiled without stealing focus`(automaticWasFocused: Bool) throws {
    let selectedTile = window(72)
    var automatic = window(73, floating: true); automatic.floatingOrigin = .automatic
    var state = try makeState([selectedTile, automatic])
    if automaticWasFocused { focusWindow(automatic.id, state: &state) }
    var observed = automatic; observed.floating = false; observed.floatingOrigin = nil
    reconcileWindows([selectedTile, observed], config: Config(), state: &state)
    let ws = state.monitors[0].workspaces[0]
    #expect(ws.floatingWindows.isEmpty && ws.columns.flatMap(\.windows) == [selectedTile.id, automatic.id])
    #expect(state.windows[automatic.id]?.floating == false && state.windows[automatic.id]?.floatingOrigin == nil)
    #expect(ws.focusedLayer == .tiled && state.selectedWindowID(on: monitorID) == (automaticWasFocused ? automatic.id : selectedTile.id))
  }

  @Test(arguments: [false, true])
  func `A tile becoming modal turns into an automatic floater and keeps the selection`(modalFocused: Bool) throws {
    let selectedTile = window(77), modalTile = window(78)
    var state = try makeState([selectedTile, modalTile])
    focusWindow(modalFocused ? modalTile.id : selectedTile.id, state: &state)
    reconcileWindows([selectedTile, automaticFloater(modalTile)], config: Config(), state: &state)
    let ws = state.monitors[0].workspaces[0]
    #expect(ws.floatingWindows == [modalTile.id] && ws.columns.flatMap(\.windows) == [selectedTile.id])
    #expect(state.windows[modalTile.id]?.floatingOrigin == .automatic)
    #expect(ws.focusedLayer == (modalFocused ? .floating : .tiled))
    #expect(state.selectedWindowID(on: monitorID) == (modalFocused ? modalTile.id : selectedTile.id))
  }

  @Test
  func `Temporary modals restore their stack, order, and width without undoing sibling edits`() throws {
    let config = Config()
    let sibling = window(82), modal = window(83)
    var stacked = try makeState([sibling, modal])
    let origCol = Column(windows: [sibling.id, modal.id], focusedWindow: 0, width: .pixels(913), preMaximizedWidth: .fraction(0.7))
    stacked.monitors[0].workspaces[0].columns = [origCol]
    reconcileWindows([sibling, automaticFloater(modal)], config: config, state: &stacked)
    var edited = stacked
    reconcileWindows([sibling, modal], config: config, state: &stacked)
    #expect(stacked.monitors[0].workspaces[0].columns == [origCol])
    edited.monitors[0].workspaces[0].columns[0].width = .pixels(950)
    reconcileWindows([sibling, modal], config: config, state: &edited)
    #expect(edited.monitors[0].workspaces[0].columns[0].width == .pixels(950), "a sibling width edit survives")

    let three = [window(90), window(91), window(92)]
    var concurrent = try makeState(three)
    concurrent.monitors[0].workspaces[0].columns = [Column(windows: three.map(\.id), focusedWindow: 0, width: .fraction(0.8))]
    reconcileWindows([automaticFloater(three[0]), three[1], three[2]], config: config, state: &concurrent)
    reconcileWindows([automaticFloater(three[0]), automaticFloater(three[1]), three[2]], config: config, state: &concurrent)
    reconcileWindows([three[0], automaticFloater(three[1]), three[2]], config: config, state: &concurrent)
    reconcileWindows(three, config: config, state: &concurrent)
    #expect(concurrent.monitors[0].workspaces[0].columns[0].windows == three.map(\.id))

    let standalone = [window(94), window(95), window(96)]
    var columns = try makeState(standalone)
    columns.monitors[0].workspaces[0].columns = standalone.map { Column(window: $0.id, width: .pixels(900)) }
    reconcileWindows([automaticFloater(standalone[0]), automaticFloater(standalone[1]), standalone[2]], config: config, state: &columns)
    reconcileWindows([standalone[0], automaticFloater(standalone[1]), standalone[2]], config: config, state: &columns)
    reconcileWindows(standalone, config: config, state: &columns)
    #expect(columns.monitors[0].workspaces[0].columns.map(\.windows) == standalone.map { [$0.id] })
  }

  @Test
  func `A restored modal keeps the focus that is current when it returns`() throws {
    let config = Config()
    let inactive = [window(97), window(98), window(99)]
    var inactiveCol = try makeState(inactive)
    inactiveCol.monitors[0].workspaces[0].columns = [
      Column(window: inactive[0].id, width: .pixels(900)),
      Column(windows: [inactive[1].id, inactive[2].id], focusedWindow: 1, width: .pixels(900)),
    ]
    inactiveCol.monitors[0].workspaces[0].focusedColumn = 0
    var modal = automaticFloater(inactive[2])
    reconcileWindows([inactive[0], inactive[1], modal], config: config, state: &inactiveCol)
    modal.floating = false
    reconcileWindows([inactive[0], inactive[1], modal], config: config, state: &inactiveCol)
    #expect(inactiveCol.monitors[0].workspaces[0].columns[1].focusedWindow == 1)
    #expect(inactiveCol.selectedWindowID(on: monitorID) == inactive[0].id)

    let stack = [window(100), window(101), window(102)]
    var newer = try makeState(stack)
    newer.monitors[0].workspaces[0].columns = [Column(windows: stack.map(\.id), focusedWindow: 0, width: .pixels(900))]
    newer.monitors[0].workspaces[0].focusedColumn = 0
    reconcileWindows([automaticFloater(stack[0]), stack[1], stack[2]], config: config, state: &newer)
    newer.monitors[0].workspaces[0].focusedLayer = .tiled
    newer.monitors[0].workspaces[0].columns[0].focusedWindow = 1
    reconcileWindows(stack, config: config, state: &newer)
    #expect(newer.monitors[0].workspaces[0].columns[0].focusedWindow == 2, "the newer focus moved with the stack")
    #expect(newer.selectedWindowID(on: monitorID) == stack[2].id)

    let shifted = window(86), selected = window(87)
    var shift = try makeState([shifted, selected])
    focusWindow(selected.id, state: &shift)
    reconcileWindows([automaticFloater(shifted), selected], config: config, state: &shift)
    reconcileWindows([shifted, selected], config: config, state: &shift)
    #expect(shift.selectedWindowID(on: monitorID) == selected.id, "focus identity survives the column shift")
    #expect(shift.monitors[0].workspaces[0].columns.flatMap(\.windows) == [shifted.id, selected.id])
  }

  @Test
  func `Manual tiling clears suspended modal placement`() throws {
    var modal = window(93, floating: true); modal.floatingOrigin = .automatic
    var state = try makeState([modal])
    state.suspendedTiledPlacements[modal.id] = SuspendedTiledPlacement(
      monitorID: monitorID, workspaceID: state.monitors[0].activeWorkspace,
      columnIndex: 0, windowIndex: 0, column: Column(window: modal.id, width: .pixels(900)))
    try reduce(.toggleFloating, on: monitorID, state: &state)
    #expect(state.suspendedTiledPlacements[modal.id] == nil && state.windows[modal.id]?.floatingOrigin == .user)
  }

  @Test
  func `Manual tile, forced tile, and user floating overrides survive opposite observations`() throws {
    let config = Config()
    var manualTile = window(80); manualTile.floatingOrigin = .user
    var s1 = try makeState([manualTile])
    reconcileWindows([automaticFloater(manualTile)], config: config, state: &s1)
    #expect(s1.monitors[0].workspaces[0].floatingWindows.isEmpty)
    #expect(s1.monitors[0].workspaces[0].columns.flatMap(\.windows) == [manualTile.id])
    #expect(s1.windows[manualTile.id]?.floating == false && s1.windows[manualTile.id]?.floatingOrigin == .user)

    var forcedTile = window(81); forcedTile.forceTiling = true
    var s2 = makeSingleMonitorState(monitorID, config: config)
    try discoverWindow(forcedTile, decision: RuleDecision(forceTiling: true), state: &s2)
    reconcileWindows([automaticFloater(forcedTile)], config: config, state: &s2)
    #expect(s2.monitors[0].workspaces[0].floatingWindows.isEmpty)
    #expect(s2.monitors[0].workspaces[0].columns.flatMap(\.windows) == [forcedTile.id])
    #expect(s2.windows[forcedTile.id]?.floating == false && s2.windows[forcedTile.id]?.forceTiling == true)

    var userFloater = window(76, floating: true); userFloater.floatingOrigin = .user
    var s3 = try makeState([userFloater])
    var tiledObs = userFloater; tiledObs.floating = false; tiledObs.floatingOrigin = nil
    reconcileWindows([tiledObs], config: config, state: &s3)
    #expect(s3.monitors[0].workspaces[0].floatingWindows == [userFloater.id])
    #expect(s3.windows[userFloater.id]?.floating == true && s3.windows[userFloater.id]?.floatingOrigin == .user)
  }

  @Test
  func `Toggling a tiled window to floating centers it in the viewport`() throws {
    let viewport = Rect(x: 100, y: 40, width: 1_000, height: 800)
    var state = try makeState([window(110), window(111)])
    let tiledFrames = layoutFrames(
      for: state.monitors[0].workspaces[0], in: state, viewport: viewport)
    for id in [wid(110), wid(111)] {
      state.windows[id]?.frame = try #require(tiledFrames[id])
    }
    state.monitors[0].workspaces[0].focusedColumn = 1
    let tiledFrame = try #require(tiledFrames[wid(111)])

    try reduce(
      .toggleFloating, on: monitorID, state: &state, viewports: [monitorID: viewport])

    #expect(state.windows[wid(111)]?.floating == true)
    #expect(state.monitors[0].workspaces[0].floatingWindows == [wid(111)])
    #expect(state.monitors[0].workspaces[0].columns.flatMap(\.windows) == [wid(110)])
    #expect(
      state.windows[wid(111)]?.frame
        == Rect(
          x: viewport.x + (viewport.width - tiledFrame.width) / 2,
          y: viewport.y + (viewport.height - tiledFrame.height) / 2,
          width: tiledFrame.width,
          height: tiledFrame.height))
  }

  @Test
  func `Toggling a window back to floating restores its last floating frame`() throws {
    let viewport = Rect(x: 0, y: 0, width: 1_000, height: 800)
    var state = try makeState([window(112, floating: true)])
    try reduce(.activateFloating, on: monitorID, state: &state)
    let remembered = Rect(x: 620, y: 80, width: 300, height: 420)
    state.windows[wid(112)]?.frame = remembered

    try reduce(.toggleFloating, on: monitorID, state: &state)

    #expect(state.windows[wid(112)]?.floating == false)
    #expect(state.lastFloatingFrames[wid(112)] == remembered)
    state.windows[wid(112)]?.frame = Rect(x: 40, y: 40, width: 900, height: 720)

    try reduce(
      .toggleFloating, on: monitorID, state: &state, viewports: [monitorID: viewport])

    #expect(state.windows[wid(112)]?.floating == true)
    #expect(state.windows[wid(112)]?.frame == remembered)
  }

  @Test
  func `A remembered floating frame outside the current display centers instead`() throws {
    let viewport = Rect(x: 0, y: 0, width: 1_000, height: 800)
    var state = try makeState([window(113)])
    let tiledFrame = try #require(
      layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport)[wid(113)])
    state.windows[wid(113)]?.frame = tiledFrame
    state.lastFloatingFrames[wid(113)] = Rect(x: 1_500, y: 100, width: 400, height: 300)

    try reduce(
      .toggleFloating, on: monitorID, state: &state, viewports: [monitorID: viewport])

    #expect(
      state.windows[wid(113)]?.frame
        == Rect(
          x: viewport.x + (viewport.width - tiledFrame.width) / 2,
          y: viewport.y + (viewport.height - tiledFrame.height) / 2,
          width: tiledFrame.width,
          height: tiledFrame.height))
  }

  @Test
  func `Remembered floating frames survive a topology round trip`() throws {
    var state = try makeState([window(114, floating: true)])
    try reduce(.activateFloating, on: monitorID, state: &state)
    let remembered = Rect(x: 310, y: 120, width: 420, height: 360)
    state.windows[wid(114)]?.frame = remembered
    try reduce(.toggleFloating, on: monitorID, state: &state)

    let data = try JSONEncoder().encode(state.topology)
    let restored = RuntimeState(
      config: Config(), topology: try JSONDecoder().decode(WorkspaceTopology.self, from: data))
    #expect(restored.lastFloatingFrames[wid(114)] == remembered)
  }

  @Test
  func `Dragged floater moves to target monitor active workspace`() throws {
    let external = mid(2)
    var state = makeTwoMonitorState(
      sourceID: monitorID, targetID: external,
      config: Config(workspaces: WorkspacesConfig(names: ["dev", tools.rawValue], monitors: [tools.rawValue: 2])))
    state.monitors[1].activeWorkspace = tools
    let floater = window(67, floating: true)
    try discoverWindow(floater, decision: RuleDecision(), state: &state)
    state.suspendedTiledPlacements[floater.id] = SuspendedTiledPlacement(
      monitorID: monitorID, workspaceID: state.monitors[0].activeWorkspace,
      columnIndex: 0, windowIndex: 0, column: Column(window: floater.id, width: .pixels(900)))
    #expect(moveFloatingWindow(floater.id, to: external, state: &state))
    #expect(state.monitors[0].workspaces[0].floatingWindows.isEmpty && state.monitors[0].workspaces[0].focusedLayer == .tiled)
    #expect(state.monitors[1].workspaces[0].floatingWindows == [floater.id] && state.monitors[1].workspaces[0].focusedLayer == .floating)
    #expect(state.selectedWindowID(on: external) == floater.id && state.windows[floater.id]?.monitorID == external)
    #expect(state.suspendedTiledPlacements[floater.id] == nil)
  }

  /// Shares count in the whole visible frame, as in Niri's floating layer: 1,000 points here.
  @Test(arguments: [
    (Command.setColumnWidth(.set(.fraction(0.3))), 300, 200),
    (.setColumnWidth(.set(.pixels(640))), 640, 30),
    (.setColumnWidth(.adjust(.fraction(0.1))), 600, 50),
    (.setColumnWidth(.adjust(.pixels(-40))), 460, 120),
    // It keeps its centre, and moves only to stay on its display.
    (.setColumnWidth(.set(.fraction(0.95))), 950, 0),
    (.setColumnWidth(.set(.pixels(5_000))), 1_000, 0),
    (.setColumnWidth(.adjust(.fraction(-2))), 50, 325),
    (.cycleWidth(.next), 660, 20),
    (.cycleWidth(.previous), 330, 185),
    (.maximizeColumn, 500, 100),
    (.expandColumnToAvailableWidth, 500, 100),
  ] as [(Command, Double, Double)])
  func `Width commands resize the focused floater and leave the strip alone`(
    command: Command, width: Double, x: Double
  ) throws {
    var state = try makeState([window(80), window(81, floating: true)])
    state.monitors[0].workspaces[0].columns[0].width = .fraction(0.4)
    try reduce(.activateFloating, on: monitorID, state: &state)
    let workspace = state.monitors[0].workspaces[0]
    try reduce(command, on: monitorID, state: &state, viewports: viewports)
    #expect(state.windows[wid(81)]?.frame == Rect(x: x, y: 100, width: width, height: 300))
    #expect(state.monitors[0].workspaces[0] == workspace)
    #expect(state.selectedWindowID(on: monitorID) == wid(81))
  }

  @Test
  func `Resizing a floater back and forth does not drift`() throws {
    var state = try makeState([window(86, floating: true)])
    try reduce(.activateFloating, on: monitorID, state: &state)
    var origins: [Double?] = []
    for width in [401.0, 500, 401, 500, 401] {
      try reduce(.setColumnWidth(.set(.pixels(width))), on: monitorID, state: &state, viewports: viewports)
      origins.append(state.windows[wid(86)]?.frame.x)
    }
    #expect(origins == [150, 100, 150, 100, 150])
  }

  @Test
  func `Cycling a floater wraps through the presets of its display`() throws {
    var state = try makeState([window(82, floating: true)])
    try reduce(.activateFloating, on: monitorID, state: &state)
    var widths: [Double?] = []
    for _ in 0..<4 {
      try reduce(.cycleWidth(.next), on: monitorID, state: &state, viewports: viewports)
      widths.append(state.windows[wid(82)]?.frame.width)
    }
    #expect(widths == [660, 800, 330, 500])
  }

  @Test(arguments: [
    (500, 500, .setColumnWidth(.set(.fraction(0.3))), .windowWidth),
    (500, 500, .cycleWidth(.next), .windowWidth),
    (500, nil, .setColumnWidth(.adjust(.fraction(-0.1))), .windowWidth),
    (nil, nil, .setColumnWidth(.set(.fraction(0.5))), nil),
    (nil, nil, .maximizeColumn, nil),
  ] as [(Double?, Double?, Command, ResizeRefusal?)])
  func `A width command that leaves a floater unchanged names the limit it hit`(
    minimum: Double?, maximum: Double?, command: Command, expected: ResizeRefusal?
  ) throws {
    var state = try makeState([window(83), window(84, floating: true)])
    state.windows[wid(84)]?.minimumTiledWidth = minimum
    state.windows[wid(84)]?.maximumTiledWidth = maximum
    try reduce(.activateFloating, on: monitorID, state: &state)
    #expect(try changedState(after: command, on: monitorID, from: state, viewports: viewports) == nil)
    #expect(resizeRefusal(command, on: monitorID, state: state, viewports: viewports) == expected)
  }

  @Test
  func `Cycling steps past a preset the app snapped a few points off`() throws {
    var state = try makeState([window(85, floating: true)])
    try reduce(.activateFloating, on: monitorID, state: &state)
    try reduce(.cycleWidth(.next), on: monitorID, state: &state, viewports: viewports)
    state.windows[wid(85)]?.frame.width = 652
    state.settleFloatingWidth(of: wid(85), at: 652, userResized: false)
    // A relative width counts from the window, as in Niri, not from the preset it missed.
    let stepped = try changedState(
      after: .setColumnWidth(.adjust(.pixels(20))), on: monitorID, from: state, viewports: viewports)
    #expect(stepped?.windows[wid(85)]?.frame.width == 672)
    try reduce(.cycleWidth(.next), on: monitorID, state: &state, viewports: viewports)
    #expect(state.windows[wid(85)]?.frame.width == 800)
  }

  private var viewports: [MonitorID: Rect] { [monitorID: Rect(x: 0, y: 0, width: 1_000, height: 800)] }
  private var toolsConfig: Config { Config(workspaces: WorkspacesConfig(names: ["dev", tools.rawValue])) }
  private func makeToolsState() -> RuntimeState { makeSingleMonitorState(monitorID, config: toolsConfig) }

  private func makeState(_ windows: [Window], config: Config = Config()) throws -> RuntimeState {
    var state = makeSingleMonitorState(monitorID, config: config)
    for w in windows { try discoverWindow(w, decision: RuleDecision(), state: &state) }
    return state
  }

  private func automaticFloater(_ w: Window) -> Window {
    var o = w; o.floating = true; o.floatingOrigin = .automatic; return o
  }

  private func window(_ rawValue: UInt64, floating: Bool = false) -> Window {
    testWindow(
      rawValue, appID: "app-\(rawValue)", frame: Rect(x: 100, y: 100, width: 500, height: 300),
      monitorID: monitorID, floating: floating)
  }
}
