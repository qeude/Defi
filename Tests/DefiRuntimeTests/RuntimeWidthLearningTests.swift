import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct RuntimeWidthConstraintTests {
  private let monitorID = mid(1)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
  private let zeroGaps = LayoutSettings(
    innerHorizontalGap: 0, innerVerticalGap: 0, outerTopGap: 0, outerRightGap: 0, outerBottomGap: 0, outerLeftGap: 0)

  @Test
  func initialWidthCyclingIsOptInAndUsesOnlyTheFocusedWindowRules() throws {
    var config = Config(rules: [Rule(appID: "device", initialColumnWidth: 0.44)])
    var state = makeSingleMonitorState(monitorID, config: config)
    let f = Rect(x: 0, y: 0, width: 824, height: 800)
    state.windows = [wid(1): testWindow(1, appID: "device", title: "device", frame: f, monitorID: nil),
                     wid(2): testWindow(2, appID: "other", title: "other", frame: f, monitorID: nil)]
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.33))]
    try reduce(.cycleWidth(.next), on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.5))

    config.rules[0].includeInitialWidthInCycle = true
    let changed = state.applyConfiguration(config); #expect(!changed)
    try reduce(.cycleWidth(.previous), on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.44))
    try reduce(.cycleWidth(.next), on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.5))
    #expect(state.layout.presetColumnWidths == [0.33, 0.5, 0.66, 0.8])

    state.monitors[0].workspaces[0].columns[0].windows.append(wid(2))
    state.monitors[0].workspaces[0].columns[0].focusedWindow = 1
    try reduce(.cycleWidth(.previous), on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.33))

    state.monitors[0].workspaces[0].columns[0].focusedWindow = 0
    config.rules[0].initialColumnWidth = 0.5
    let changed2 = state.applyConfiguration(config); #expect(!changed2)
    try reduce(.cycleWidth(.next), on: monitorID, state: &state)
    try reduce(.cycleWidth(.next), on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.66))

    config.rules[0].initialColumnWidth = nil
    config.layout.defaultColumnWidth = 0.44
    _ = state.applyConfiguration(config)
    state.monitors[0].workspaces[0].columns[0].width = .fraction(0.33)
    try reduce(.cycleWidth(.next), on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.5))

    config.layout.presetColumnWidths = [0.8, 0.33, 0.5]
    config.rules[0].initialColumnWidth = 0.44
    _ = state.applyConfiguration(config)
    state = RuntimeState(config: config, topology: state.topology)
    state.monitors[0].workspaces[0].columns[0].width = .fraction(0.44)
    try reduce(.cycleWidth(.next), on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.8))
    try reduce(.cycleWidth(.previous), on: monitorID, state: &state)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.44))
  }

  @Test
  func discoveredNativeConstraintsReplaceLearnedBounds() {
    var state = makeSingleMonitorState(monitorID)
    let f = Rect(x: 0, y: 0, width: 900, height: 700)
    state.windows[wid(1)] = testWindow(
      1, appID: "editor", title: "Editor", frame: f, monitorID: monitorID, minimumTiledWidth: 700, maximumTiledWidth: 1_000)
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.5))]
    let observed = testWindow(1, appID: "editor", title: "Editor", frame: f, monitorID: monitorID, minimumTiledWidth: 840)
    reconcileWindows([observed], config: Config(), state: &state)
    #expect(state.windows[wid(1)]?.minimumTiledWidth == 840 && state.windows[wid(1)]?.maximumTiledWidth == nil)

    state.windows[wid(1)]?.maximumTiledWidth = 1_000
    var heightOnly = observed; heightOnly.minimumTiledWidth = nil; heightOnly.maximumTiledHeight = 850
    reconcileWindows([heightOnly], config: Config(), state: &state)
    #expect(state.windows[wid(1)]?.minimumTiledWidth == 840)
    #expect(state.windows[wid(1)]?.maximumTiledWidth == 1_000)
    #expect(state.windows[wid(1)]?.maximumTiledHeight == 850)
  }

  @Test
  func `A width the app refuses beyond its native minimum stays learned and reflows`() throws {
    var state = makeSingleMonitorState(monitorID)
    state.layout = LayoutSettings()
    let finder = testWindow(
      1, appID: "com.apple.finder", title: "Finder", frame: Rect(x: 8, y: 8, width: 487, height: 684),
      monitorID: monitorID, minimumTiledWidth: 316)
    let following = testWindow(2, appID: "editor", title: "Editor", frame: Rect(x: 500, y: 8, width: 400, height: 684), monitorID: monitorID)
    state.windows = [wid(1): finder, wid(2): following]
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.2)), Column(window: wid(2), width: .fraction(0.4))]
    #expect(learnTiledWindowWidthConstraint(wid(1), actualFrame: finder.frame, state: &state, viewports: [monitorID: viewport]))
    reconcileWindows([finder, following], config: Config(), state: &state)
    #expect(state.windows[wid(1)]?.minimumTiledWidth == 487)
    let frames = layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport)
    let finderFrame = try #require(frames[wid(1)]), followingFrame = try #require(frames[wid(2)])
    #expect(finderFrame.width == 487 && followingFrame.x >= finderFrame.x + finderFrame.width)
  }

  @Test
  func cycleSkipsPresetWithTheSameEffectiveMinimumWidth() throws {
    var state = makeSingleMonitorState(monitorID)
    state.windows[wid(1)] = testWindow(
      1, appID: "editor", title: "Editor", frame: Rect(x: 0, y: 0, width: 560, height: 700), monitorID: nil, minimumTiledWidth: 560)
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.33))]
    try reduce(.cycleWidth(.next), on: monitorID, state: &state, viewports: [monitorID: viewport])
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.66))
  }

  @Test
  func acceptedMinimumWidthReflowsFollowingColumnWithoutReplacingPreset() throws {
    var state = makeSingleMonitorState(monitorID)
    state.layout = zeroGaps
    state.windows = [
      wid(1): testWindow(1, appID: "editor", title: "Editor", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: nil),
      wid(2): testWindow(2, appID: "calendar", title: "Calendar", frame: Rect(x: 800, y: 0, width: 500, height: 700), monitorID: nil),
    ]
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.33)), Column(window: wid(2), width: .fraction(0.5))]
    #expect(learnTiledWindowWidthConstraint(
      wid(1), actualFrame: Rect(x: 0, y: 0, width: 560, height: 700), state: &state, viewports: [monitorID: viewport]))
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.33))
    let frames = layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport)
    #expect(frames[wid(1)]?.width == 560 && frames[wid(2)]?.x == 560)
  }

  @Test
  func learnedWidthBoundsAreTheWindowsOwnWidthBetweenGaps() throws {
    var state = makeSingleMonitorState(monitorID)
    state.layout = LayoutSettings()
    state.windows = [
      wid(1): testWindow(1, appID: "settings", title: "Settings", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: nil),
      wid(2): testWindow(2, appID: "editor", title: "Editor", frame: Rect(x: 800, y: 0, width: 500, height: 700), monitorID: nil),
    ]
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.8)), Column(window: wid(2), width: .fraction(0.33))]
    #expect(learnTiledWindowWidthConstraint(
      wid(1), actualFrame: Rect(x: 8, y: 8, width: 560, height: 684), state: &state, viewports: [monitorID: viewport]))
    #expect(learnTiledWindowWidthConstraint(
      wid(2), actualFrame: Rect(x: 576, y: 8, width: 400, height: 684), state: &state, viewports: [monitorID: viewport]))
    #expect(state.windows[wid(1)]?.maximumTiledWidth == 560 && state.windows[wid(2)]?.minimumTiledWidth == 400)
    state.monitors[0].workspaces[0].columns.swapAt(0, 1)
    let frames = computeLayout(
      workspace: state.monitors[0].workspaces[0], viewport: viewport, windows: Array(state.windows.values), settings: state.layout)
    #expect(frames == [
      FrameAssignment(windowID: wid(2), frame: Rect(x: 8, y: 8, width: 400, height: 684)),
      FrameAssignment(windowID: wid(1), frame: Rect(x: 416, y: 8, width: 560, height: 684)),
    ])
  }

  @Test
  func acceptedMaximumWidthReflowsAndSkipsEquivalentPresets() throws {
    var state = makeSingleMonitorState(monitorID)
    state.layout = zeroGaps
    state.windows = [
      wid(1): testWindow(1, appID: "settings", title: "Settings", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: nil),
      wid(2): testWindow(2, appID: "editor", title: "Editor", frame: Rect(x: 800, y: 0, width: 500, height: 700), monitorID: nil),
    ]
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.8)), Column(window: wid(2), width: .fraction(0.5))]
    let vps = [monitorID: viewport]
    #expect(learnTiledWindowWidthConstraint(wid(1), actualFrame: Rect(x: 0, y: 0, width: 560, height: 700), state: &state, viewports: vps))
    let frames = layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport)
    #expect(frames[wid(1)]?.width == 560 && frames[wid(2)]?.x == 560)
    try reduce(.cycleWidth(.previous), on: monitorID, state: &state, viewports: vps)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.5))
    #expect(learnTiledWindowWidthConstraint(wid(1), actualFrame: Rect(x: 0, y: 0, width: 560, height: 700), state: &state, viewports: vps))
    try reduce(.cycleWidth(.next), on: monitorID, state: &state, viewports: vps)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.5))
  }

  @Test
  func stackedWindowsKeepIndependentWidthConstraints() throws {
    var state = makeSingleMonitorState(monitorID)
    state.layout = zeroGaps
    state.windows = [
      wid(1): testWindow(1, appID: "fixed", title: "Fixed", frame: Rect(x: 0, y: 0, width: 500, height: 350), monitorID: nil, maximumTiledWidth: 500),
      wid(2): testWindow(2, appID: "wide", title: "Wide", frame: Rect(x: 0, y: 350, width: 600, height: 350), monitorID: nil, minimumTiledWidth: 600),
      wid(3): testWindow(3, appID: "following", title: "Following", frame: Rect(x: 800, y: 0, width: 500, height: 700), monitorID: nil),
    ]
    state.monitors[0].workspaces[0].columns = [
      Column(windows: [wid(1), wid(2)], focusedWindow: 0, width: .fraction(0.8)),
      Column(window: wid(3), width: .fraction(0.5)),
    ]
    try reduce(.cycleWidth(.previous), on: monitorID, state: &state, viewports: [monitorID: viewport])
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.66))
    let frames = layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport)
    #expect(frames[wid(1)]?.width == 500 && frames[wid(2)]?.width == 660 && frames[wid(3)]?.x == 660)
  }
}

struct RuntimeWidthLearningTests {
  private let monitorID = mid(1)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
  private var vp: [MonitorID: Rect] { [monitorID: viewport] }

  @Test
  func `Mouse resize does not overwrite intrinsic width`() throws {
    var state = makeSingleMonitorState(monitorID)
    let w = testWindow(1, appID: "simulator", title: "Phone", frame: Rect(x: 8, y: 8, width: 304, height: 684), monitorID: monitorID)
    try discoverWindow(w, decision: RuleDecision(intrinsicSize: true), state: &state)
    #expect(!learnTiledWindowWidth(w.id, actualFrame: Rect(x: 8, y: 8, width: 404, height: 684), state: &state, viewports: vp))
  }

  @Test
  func `Mouse resize ends a maximize; app clamps do not`() throws {
    var state = makeSingleMonitorState(monitorID)
    let w = testWindow(1, appID: "editor", title: "Editor", frame: Rect(x: 8, y: 8, width: 784, height: 684), monitorID: monitorID)
    try discoverWindow(w, decision: RuleDecision(), state: &state)
    try reduce(.maximizeColumn, on: monitorID, state: &state)
    let dragged = Rect(x: 8, y: 8, width: 600, height: 684)
    #expect(!learnTiledWindowWidthConstraint(w.id, actualFrame: dragged, state: &state, viewports: vp))
    #expect(state.windows[w.id]?.maximumTiledWidth == nil)
    #expect(state.monitors[0].workspaces[0].columns[0].preMaximizedWidth == .fraction(0.8))
    #expect(learnTiledWindowWidth(w.id, actualFrame: dragged, state: &state, viewports: vp))
    #expect(state.monitors[0].workspaces[0].columns[0].width == .pixels(616))
    #expect(state.monitors[0].workspaces[0].columns[0].preMaximizedWidth == nil)
  }

  private func singleWindowState(
    minimum: Double? = nil, maximum: Double? = nil, width: ColumnWidth = .fraction(0.5)
  ) throws -> (RuntimeState, WindowID) {
    var state = makeSingleMonitorState(monitorID)
    let w = testWindow(
      1, appID: "editor", title: "Editor", frame: Rect(x: 12, y: 12, width: 476, height: 676),
      monitorID: monitorID, minimumTiledWidth: minimum, maximumTiledWidth: maximum)
    try discoverWindow(w, decision: RuleDecision(), state: &state)
    state.monitors[0].workspaces[0].columns[0].width = width
    return (state, w.id)
  }

  private func targets(_ state: RuntimeState) -> [WindowID: Rect] {
    layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport)
  }

  @Test(arguments: [
    (300.0, 900.0, ColumnWidth.fraction(0.5), 576.0, ColumnWidth.pixels(592), 300.0, 900.0),
    (550, 900, .fraction(0.5), 476, .pixels(492), nil, 900),
    (300, 550, .fraction(0.8), 676, .pixels(692), 300, nil),
    (376, nil, .fraction(0.5), 376, .pixels(392), 376, nil),
    (576, nil, .fraction(0.5), 576, .fraction(0.5), 576, nil),
  ] as [(Double?, Double?, ColumnWidth, Double, ColumnWidth, Double?, Double?)])
  func `Mouse resize keeps only the bounds the observed frame does not contradict`(
    minimum: Double?, maximum: Double?, width: ColumnWidth, released: Double,
    learned: ColumnWidth, learnedMinimum: Double?, learnedMaximum: Double?
  ) throws {
    var (state, id) = try singleWindowState(minimum: minimum, maximum: maximum, width: width)
    #expect(learnTiledWindowWidth(
      id, actualFrame: Rect(x: 12, y: 12, width: released, height: 676), state: &state, viewports: vp) == (learned != width))
    #expect(state.monitors[0].workspaces[0].columns[0].width == learned)
    #expect(state.windows[id]?.minimumTiledWidth == learnedMinimum)
    #expect(state.windows[id]?.maximumTiledWidth == learnedMaximum)
    #expect(targets(state)[id]?.width == released)
  }

  @Test
  func `Height only resize learns nothing and keeps automatic heights`() throws {
    var (state, id) = try singleWindowState(minimum: 300)
    #expect(!learnTiledWindowWidth(id, actualFrame: Rect(x: 12, y: 12, width: 480, height: 400), state: &state, viewports: vp))
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.5))
    #expect(state.windows[id]?.minimumTiledWidth == 300 && state.windows[id]?.maximumTiledWidth == nil)
    #expect(targets(state)[id] == Rect(x: 12, y: 12, width: 480, height: 676))
  }

  @Test(arguments: [false, true])
  func `Dragged left edge keeps the window where it was released`(pinned: Bool) throws {
    var (state, _) = try singleWindowState()
    let sibling = testWindow(2, appID: "terminal", title: "Terminal", frame: Rect(x: 512, y: 12, width: 476, height: 676), monitorID: monitorID)
    try discoverWindow(sibling, decision: RuleDecision(), state: &state)
    if pinned {
      var col = Column(window: wid(3), width: .fraction(0.25)); col.pin = .left
      state.windows[wid(3)] = testWindow(3, appID: "notes", title: "Notes", frame: viewport, monitorID: monitorID)
      state.monitors[0].workspaces[0].columns.insert(col, at: 0)
      state.monitors[0].workspaces[0].columns[2].width = .fraction(0.4)
    }
    state.monitors[0].workspaces[0].focusedColumn = pinned ? 2 : 1
    let before = try #require(targets(state)[sibling.id])
    #expect(learnTiledWindowWidth(
      sibling.id, actualFrame: Rect(x: before.x - 100, y: before.y, width: before.width + 100, height: before.height),
      state: &state, viewports: vp))
    let after = try #require(targets(state)[sibling.id])
    #expect(after.x == before.x - 100 && after.width == before.width + 100)
  }

  @Test
  func `Stacked column applies the learned width to siblings within their bounds`() throws {
    var (state, id) = try singleWindowState()
    let sibling = testWindow(2, appID: "terminal", title: "Terminal", frame: Rect(x: 512, y: 12, width: 476, height: 676), monitorID: monitorID)
    try discoverWindow(sibling, decision: RuleDecision(), state: &state)
    state.monitors[0].workspaces[0].columns.removeLast()
    state.monitors[0].workspaces[0].columns[0].windows.append(sibling.id)
    state.windows[sibling.id]?.maximumTiledWidth = 426
    #expect(learnTiledWindowWidth(id, actualFrame: Rect(x: 12, y: 12, width: 576, height: 332), state: &state, viewports: vp))
    #expect(state.monitors[0].workspaces[0].columns[0].width == .pixels(592))
    #expect(state.windows[sibling.id]?.maximumTiledWidth == 426)
    let frames = targets(state)
    #expect(frames[id]?.width == 576 && frames[sibling.id]?.width == 426)

    state.windows[sibling.id]?.maximumTiledWidth = nil
    state.windows[sibling.id]?.minimumTiledWidth = 676
    #expect(learnTiledWindowWidth(id, actualFrame: Rect(x: 12, y: 12, width: 476, height: 332), state: &state, viewports: vp))
    #expect(state.monitors[0].workspaces[0].columns[0].width == .pixels(492))
    #expect(targets(state)[id]?.width == 676)
  }

  @Test
  func `Mouse resize forgets the settled snap`() throws {
    var (state, id) = try singleWindowState()
    state.windows[id]?.tiledSizeAcceptance = TiledSizeAcceptance(
      requested: Rect(x: 12, y: 12, width: 576, height: 676), accepted: Rect(x: 12, y: 12, width: 572, height: 676))
    #expect(learnTiledWindowWidth(id, actualFrame: Rect(x: 12, y: 12, width: 576, height: 676), state: &state, viewports: vp))
    #expect(state.windows[id]?.tiledSizeAcceptance == nil)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .pixels(592) && targets(state)[id]?.width == 576)
  }

  @Test
  func `Stacked window resized past its maximum to the column width drops the maximum`() throws {
    var (state, id) = try singleWindowState()
    let sibling = testWindow(2, appID: "terminal", title: "Terminal", frame: Rect(x: 512, y: 12, width: 476, height: 676), monitorID: monitorID)
    try discoverWindow(sibling, decision: RuleDecision(), state: &state)
    state.monitors[0].workspaces[0].columns.removeLast()
    state.monitors[0].workspaces[0].columns[0].windows.append(sibling.id)
    state.windows[id]?.maximumTiledWidth = 426
    #expect(targets(state)[id]?.width == 426)
    #expect(!learnTiledWindowWidth(id, actualFrame: Rect(x: 12, y: 12, width: 480, height: 332), state: &state, viewports: vp))
    #expect(state.windows[id]?.maximumTiledWidth == nil && targets(state)[id]?.width == 480)
  }

  @Test(arguments: [
    (ColumnWidth.fraction(1), nil, nil, Command.setColumnWidth(.adjust(.fraction(0.1))), ResizeRefusal.fullWidth),
    (.fraction(0.05), nil, nil, .setColumnWidth(.adjust(.fraction(-0.1))), .minimumWidth),
    (.fraction(0.5), nil, 500, .setColumnWidth(.adjust(.fraction(0.1))), .windowWidth),
    (.fraction(0.5), 600, nil, .setColumnWidth(.adjust(.pixels(-100))), .windowWidth),
    (.fraction(0.5), 500, 500, .cycleWidth(.next), .windowWidth),
    (.fraction(0.5), nil, nil, .setColumnWidth(.set(.fraction(0.5))), nil),
  ] as [(ColumnWidth, Double?, Double?, Command, ResizeRefusal?)])
  func `A width command that changes nothing names the limit it hit`(
    width: ColumnWidth, minimum: Double?, maximum: Double?, command: Command, expected: ResizeRefusal?
  ) throws {
    var (state, _) = try singleWindowState(minimum: minimum, maximum: maximum, width: width)
    try reduce(command, on: monitorID, state: &state, viewports: vp)
    #expect(try changedState(after: command, on: monitorID, from: state, viewports: vp) == nil)
    #expect(resizeRefusal(command, on: monitorID, state: state, viewports: vp) == expected)
  }

  @Test
  func `A refused resize leaves the strip where it is on any monitor width`() throws {
    var (state, _) = try singleWindowState(width: .pixels(300))
    try discoverWindow(
      testWindow(2, appID: "terminal", title: "Terminal", frame: Rect(x: 512, y: 12, width: 476, height: 676), monitorID: monitorID),
      decision: RuleDecision(), state: &state)
    state.monitors[0].workspaces[0].columns[1].width = .fraction(1)
    state.monitors[0].workspaces[0].focusedColumn = 1
    let wide = Rect(x: 0, y: 0, width: 2_000, height: 700)
    state.monitors[0].workspaces[0].targetScrollOffset = focusedColumnLeftScrollOffset(
      workspace: state.monitors[0].workspaces[0], viewport: wide, windows: Array(state.windows.values), settings: state.layout)
    #expect(try changedState(
      after: .setColumnWidth(.adjust(.fraction(0.1))), on: monitorID, from: state, viewports: [monitorID: wide]) == nil)
  }

  // refused: a width the app enforced beyond the one it declares.
  private func refusedState(width: ColumnWidth = .fraction(0.5)) throws -> (RuntimeState, WindowID) {
    var (state, id) = try singleWindowState(minimum: 200, width: width)
    state.windows[id]?.minimumTiledWidth = 600
    return (state, id)
  }

  @Test(arguments: [
    (.setColumnWidth(.set(.fraction(0.3))), true),
    // From the widest preset, the next one wraps to the narrowest.
    (.cycleWidth(.next), true),
    // From the 600 points on screen, not from the half the column stores.
    (.setColumnWidth(.adjust(.pixels(-50))), true),
    (.setColumnWidth(.set(.fraction(0.9))), false),
    (.focusColumn(.right), false),
  ] as [(Command, Bool)])
  func `Only a width below the refused one asks the app again`(command: Command, asks: Bool) throws {
    let (state, id) = try refusedState(width: command == .cycleWidth(.next) ? .fraction(0.8) : .fraction(0.5))
    var next = state
    try reduce(command, on: monitorID, state: &next, viewports: vp)
    let retry = widthRetry(after: command, on: monitorID, from: state, to: next, viewports: vp)
    #expect((retry != nil) == asks)
    if let retry { #expect(retry.windowID == id && retry.refusedWidth == 600 && retry.width < 600) }
    if case .setColumnWidth(.adjust) = command { #expect(retry?.width == 550) }

    var declared = state
    declared.windows[id]?.declaredMinimumTiledWidth = 600
    #expect(widthRetry(after: command, on: monitorID, from: declared, to: declared, viewports: vp) == nil)
  }

  @Test(arguments: [
    (0.0, 200.0), (7, 200), (100, 0), (400, nil),
  ] as [(Double, Double?)])
  func `An app's answer clears, lowers, or keeps the refused width`(beyondAsked: Double, minimum: Double?) throws {
    var (state, id) = try refusedState()
    let command = Command.setColumnWidth(.set(.fraction(0.3)))
    let retry = try #require(widthRetry(after: command, on: monitorID, from: state, to: state, viewports: vp))
    let before = state, actual = min(retry.width + beyondAsked, 600)
    let accepted = acceptWidthRetry(retry, actualWidth: actual, state: &state, viewports: vp)
    guard let minimum else {
      #expect(!accepted && state == before)
      return
    }
    // 0: the app stopped at a new minimum, the width it took.
    #expect(accepted && state.windows[id]?.minimumTiledWidth == (minimum == 0 ? actual : minimum))
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(0.3))
  }

  @Test
  func `A stack asks only its widest window, down to what the others accept`() throws {
    var (state, id) = try refusedState()
    let other = testWindow(
      2, appID: "terminal", title: "Terminal", frame: Rect(x: 12, y: 350, width: 600, height: 300),
      monitorID: monitorID, minimumTiledWidth: 450)
    try discoverWindow(other, decision: RuleDecision(), state: &state)
    state.monitors[0].workspaces[0].columns = [
      Column(windows: [id, other.id], focusedWindow: 1, width: .fraction(0.5))
    ]
    state.monitors[0].workspaces[0].focusedColumn = 0
    let command = Command.setColumnWidth(.set(.fraction(0.2)))
    let retry = try #require(widthRetry(after: command, on: monitorID, from: state, to: state, viewports: vp))
    #expect(retry.windowID == id && retry.width == 450)
    #expect(acceptWidthRetry(retry, actualWidth: 450, state: &state, viewports: vp))
    #expect(targets(state).values.allSatisfy { $0.width == 450 })
  }
}
