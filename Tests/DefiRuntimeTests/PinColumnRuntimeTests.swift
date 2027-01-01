import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct PinColumnRuntimeTests {
  private let monitorID = MonitorID(rawValue: 1)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
  private var viewports: [MonitorID: Rect] { [monitorID: viewport] }

  @Test
  func `The same pin command pins the focused column and returns it to the strip`() throws {
    var state = try makeState(windowCount: 3)
    try reduce(.pinColumn(.right), on: monitorID, state: &state, viewports: viewports)
    var workspace = state.monitors[0].workspaces[0]
    #expect(workspace.columns.map(\.pin) == [nil, nil, .right])
    #expect(workspace.selectedWindowID == WindowID(rawValue: 3))

    // One pinned column per edge: pinning at the left leaves the right one alone.
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    workspace = state.monitors[0].workspaces[0]
    #expect(workspace.columns.map(\.pin) == [.left, nil, .right])
    #expect(workspace.columns[0].windows == [WindowID(rawValue: 1)])

    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces[0].columns.map(\.pin) == [nil, nil, .right])
  }

  @Test(arguments: [ColumnPin.left, .right])
  func `The pinned column shows on every workspace and keeps the trailing one empty`(
    edge: ColumnPin
  ) throws {
    var state = try makeState(windowCount: 2)
    try reduce(.pinColumn(edge), on: monitorID, state: &state, viewports: viewports)
    let pinned = WindowID(rawValue: 2)
    let home = state.monitors[0].activeWorkspace

    try reduce(.focusWorkspace(.relative(.down)), on: monitorID, state: &state, viewports: viewports)
    let trailing = state.monitors[0].workspaces.last!
    #expect(state.monitors[0].activeWorkspace == trailing.id)
    #expect(trailing.kind == .trailing)
    #expect(trailing.columns.map(\.windows) == [[pinned]])
    #expect(state.monitors[0].workspaces.count == 2)
    #expect(!state.monitors[0].workspaces[0].columns.contains { $0.windows.contains(pinned) })

    try reduce(.focusWorkspace(.relative(.up)), on: monitorID, state: &state, viewports: viewports)
    let back = state.monitors[0].workspaces[0]
    #expect(back.id == home)
    #expect(back.columns.map(\.pin) == (edge == .left ? [.left, nil] : [nil, .right]))
    #expect(state.monitors[0].workspaces.last!.isEmpty)
  }

  @Test
  func `Both pinned columns follow the active workspace and leave the trailing one empty`() throws {
    var state = try makeState(windowCount: 3)
    try reduce(.pinColumn(.right), on: monitorID, state: &state, viewports: viewports)
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)

    try reduce(.focusWorkspace(.relative(.down)), on: monitorID, state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces.map(\.kind) == [.ordinary, .trailing])
    #expect(state.monitors[0].workspaces[1].columns.map(\.windows) == [[wid(1)], [wid(3)]])
    #expect(state.monitors[0].workspaces[1].columns.map(\.pin) == [.left, .right])

    try reduce(.focusWorkspace(.relative(.up)), on: monitorID, state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces[0].columns.map(\.pin) == [.left, nil, .right])
  }

  @Test
  func `A workspace's pinned column stays in it while the display's follows`() throws {
    var state = try makeState(windowCount: 3)
    try reduce(.setColumnWidth(.set(.fraction(0.25))), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    try reduce(.focusColumn(.last), on: monitorID, state: &state, viewports: viewports)
    try reduce(.setColumnWidth(.set(.fraction(0.25))), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.workspaceLeft), on: monitorID, state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces[0].columns.map(\.pin) == [.left, .workspaceLeft, nil])
    let local = state.monitors[0].workspaces[0].columns[1].windows

    try reduce(.focusWorkspace(.relative(.down)), on: monitorID, state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces.map(\.kind) == [.ordinary, .trailing])
    #expect(state.monitors[0].workspaces[1].columns.map(\.pin) == [.left])
    #expect(state.monitors[0].workspaces[0].columns.map(\.pin) == [.workspaceLeft, nil])

    try reduce(.focusWorkspace(.relative(.up)), on: monitorID, state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces[0].columns.map(\.pin) == [.left, .workspaceLeft, nil])
    #expect(state.monitors[0].workspaces[0].columns[1].windows == local)
  }

  @Test
  func `A display's pinned column leaves every workspace room for its own`() throws {
    var state = try makeState(windowCount: 3)
    func run(_ command: Command) throws { try reduce(command, on: monitorID, state: &state, viewports: viewports) }
    try run(.setColumnWidth(.set(.fraction(0.25))))
    try run(.pinColumn(.workspaceLeft))
    try run(.focusWorkspace(.relative(.down)))
    for id: UInt64 in [4, 5] {
      try discoverWindow(
        testWindow(id, monitorID: monitorID), decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &state)
    }
    try run(.setColumnWidth(.set(.fraction(0.25))))
    try run(.pinColumn(.left))
    let pinned = state.monitors[0].workspaces[1].columns[0]
    try run(.setColumnWidth(.set(.fraction(0.5))))
    let room = try #require(state.displayPinRoom(pinned, viewport: viewport))
    // Alone it would get half; the workspace above keeps 15% for its own.
    #expect(abs(room / stripViewport(viewport, settings: state.layout).width - (2.0 / 3 - 0.15)) < 0.001)

    // A second one leaves none: refused here, for the workspace above.
    try run(.focusColumn(.last))
    let before = state
    #expect(throws: ReducerError.noRoomToPin) { try run(.pinColumn(.right)) }
    #expect(state == before)

    // What no command asked for returns the workspace's column to its strip instead.
    state.windows[pinned.windows[0]]?.minimumTiledWidth = 600
    synchronizeScrollOffsets(state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces[0].columns.allSatisfy { $0.pin == nil })
    #expect(state.monitors[0].workspaces[1].columns.map(\.pin) == [.left, nil])
  }

  @Test
  func `Cycling the width of a display's pinned column stops where a workspace's own keep their room`() throws {
    var state = try makeState(windowCount: 3)
    func run(_ command: Command) throws { try reduce(command, on: monitorID, state: &state, viewports: viewports) }
    for (focus, pin) in [(Direction.first, ColumnPin.workspaceLeft), (.last, .workspaceRight)] {
      try run(.focusColumn(focus))
      try run(.setColumnWidth(.set(.fraction(0.15))))
      try run(.pinColumn(pin))
    }
    try run(.focusWindowID(wid(2)))
    try run(.setColumnWidth(.set(.fraction(0.2))))
    try run(.pinColumn(.left))
    for _ in 0..<6 {
      try run(.cycleWidth(.next))
      synchronizeScrollOffsets(state: &state, viewports: viewports)
      #expect(state.monitors[0].workspaces[0].columns.compactMap(\.pin) == [.left, .workspaceLeft, .workspaceRight])
    }
  }

  /// The column pinned at the other edge widens, and leaves the workspace's no room.
  @Test
  func `A display's pinned column always returns to the strip`() throws {
    var state = try makeState(windowCount: 4)
    func run(_ command: Command) throws { try reduce(command, on: monitorID, state: &state, viewports: viewports) }
    for (id, width, pin) in [(UInt64(1), 0.5, ColumnPin.left), (4, 0.1, .right), (2, 0.2, .workspaceLeft)] {
      try run(.focusWindowID(wid(id)))
      try run(.setColumnWidth(.set(.fraction(width))))
      try run(.pinColumn(pin))
    }
    state.windows[wid(2)]?.minimumTiledWidth = 200
    try run(.focusWindowID(wid(4)))
    try run(.pinColumn(.right))
    synchronizeScrollOffsets(state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces[0].columns.compactMap(\.pin) == [.left])
  }

  /// Two apps that refuse to narrow: unplugging the wide display must not unpin them for good.
  @Test
  func `A pinned column a smaller display had no room for comes back on the wider one`() throws {
    let wide = [monitorID: Rect(x: 0, y: 0, width: 2_560, height: 1_400)], narrow = viewports
    var state = try makeState(windowCount: 3)
    for id: UInt64 in [1, 3] { state.windows[wid(id)]?.minimumTiledWidth = viewport.width * 0.45 }
    try reduce(.pinColumn(.workspaceRight), on: monitorID, state: &state, viewports: wide)
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: wide)
    try reduce(.pinColumn(.workspaceLeft), on: monitorID, state: &state, viewports: wide)
    synchronizeScrollOffsets(state: &state, viewports: wide)
    let pinned = state.monitors[0].workspaces[0].columns
    #expect(pinned.map(\.pin) == [.workspaceLeft, nil, .workspaceRight])

    synchronizeScrollOffsets(state: &state, viewports: narrow)
    #expect(state.monitors[0].workspaces[0].columns.compactMap(\.pin) == [.workspaceRight])
    try reduce(.moveColumn(.right), on: monitorID, state: &state, viewports: narrow)
    synchronizeScrollOffsets(state: &state, viewports: wide)
    #expect(state.monitors[0].workspaces[0].columns == pinned)
    #expect(state.selectedWindowID(on: monitorID) == wid(1))
  }

  @Test
  func `A workspace holding only its own pinned column is kept`() throws {
    var state = try makeState(windowCount: 1)
    try reduce(.pinColumn(.workspaceRight), on: monitorID, state: &state, viewports: viewports)
    let home = state.monitors[0].activeWorkspace
    try reduce(.focusWorkspace(.relative(.down)), on: monitorID, state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces.map(\.kind) == [.ordinary, .trailing])
    #expect(state.monitors[0].workspaces[0].id == home && state.monitors[0].workspaces[1].columns.isEmpty)

    // Sent to another workspace, it is pinned there.
    try reduce(.focusWorkspace(.relative(.up)), on: monitorID, state: &state, viewports: viewports)
    try reduce(.moveColumnToWorkspace(.relative(.down), follow: true), on: monitorID, state: &state, viewports: viewports)
    let active = state.monitors[0].activeWorkspace
    #expect(active != home)
    #expect(state.monitors[0].workspaces.first { $0.id == active }?.columns.map(\.pin) == [.workspaceRight])
  }

  @Test
  func `A rule pins at its own edge unless a column is there`() throws {
    var state = try makeState(windowCount: 2)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    let decision = Config.decision(appID: "x", title: "", role: nil, rules: [Rule(appID: "x", pin: .right)])
    for id: UInt64 in [3, 4] {
      try discoverWindow(
        Window(id: wid(id), appID: "x", title: "", frame: viewport, monitorID: monitorID), decision: decision,
        state: &state)
    }
    let pins = Dictionary(uniqueKeysWithValues: state.monitors[0].workspaces[0].columns.compactMap { column in
      column.pin.map { ($0, column.windows) }
    })
    #expect(pins == [.left: [wid(2)], .right: [wid(3)]])
  }

  @Test
  func `Two pinned columns take a third each at most and say so`() throws {
    var state = try makeState(windowCount: 3)
    try reduce(.setColumnWidth(.set(.fraction(0.5))), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.right), on: monitorID, state: &state, viewports: viewports)
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    let widen = Command.setColumnWidth(.set(.fraction(0.9)))
    try reduce(widen, on: monitorID, state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .fraction(1.0 / 3))
    #expect(resizeRefusal(widen, on: monitorID, state: state, viewports: viewports) == .sharedPinnedWidth)
  }

  @Test
  func `Moving the pinned column to another workspace is refused`() throws {
    var state = try makeState(windowCount: 2)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    let before = state.monitors[0]
    for command in [
      Command.moveColumnToWorkspace(.relative(.down), follow: true),
      .moveWindowToWorkspace(state.monitors[0].workspaces.last!.id),
    ] {
      #expect(throws: ReducerError.pinnedColumnStays) {
        try reduce(command, on: monitorID, state: &state, viewports: viewports)
      }
      #expect(state.monitors[0] == before)
    }
  }

  @Test
  func `Expanding beside a pinned column fills the room it leaves, not the whole screen`() throws {
    var state = try makeState(windowCount: 3)
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    try reduce(.setColumnWidth(.set(.fraction(0.3))), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    for (index, width) in [(1, 0.3), (2, 0.2)] {
      state.monitors[0].workspaces[0].columns[index].width = .fraction(width)
    }
    state.monitors[0].workspaces[0].focusedColumn = 1
    state.monitors[0].workspaces[0].scrollOffset = 0
    state.monitors[0].workspaces[0].targetScrollOffset = 0

    try reduce(.expandColumnToAvailableWidth, on: monitorID, state: &state, viewports: viewports)

    let workspace = state.monitors[0].workspaces[0]
    let pinned = try frame(workspace.columns[0].windows[0], state)
    let last = try frame(workspace.columns[2].windows[0], state)
    // The outer gap mirrors the pinned column's at the other edge.
    #expect(abs(last.x + last.width - (viewport.width - pinned.x)) < 0.5)
  }

  @Test
  func `The pin survives a restart and display loss`() throws {
    var state = try makeState(windowCount: 2)
    try reduce(.pinColumn(.right), on: monitorID, state: &state, viewports: viewports)
    var restored = RuntimeState(config: Config(), topology: state.topology)
    restored.maintainWorkspaceLifecycle()
    #expect(restored.monitors[0].workspaces[0].columns.map(\.pin) == [nil, .right])

    let other = MonitorID(rawValue: 2)
    state.attachMonitor(other)
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    let frames = [monitorID: viewport, other: Rect(x: 1_000, y: 0, width: 1_000, height: 700)]
    try reduce(.moveColumnToMonitor(.right), on: monitorID, state: &state, monitorFrames: frames,
      viewports: frames)
    state.retainMonitors([other])
    let pins = state.monitors[0].workspaces.flatMap(\.columns).compactMap(\.pin)
    #expect(pins == [.right])
    let active = state.monitors[0].workspaces.first { $0.id == state.monitors[0].activeWorkspace }!
    #expect(active.columns.contains { $0.pin == .right })
  }

  @Test
  func `move-column refuses a pinned column`() throws {
    var state = try makeState(windowCount: 3)
    try reduce(.pinColumn(.right), on: monitorID, state: &state, viewports: viewports)
    let before = state.monitors[0].workspaces[0].columns
    try reduce(.moveColumn(.left), on: monitorID, state: &state, viewports: viewports)
    #expect(state.monitors[0].workspaces[0].columns == before)
  }

  // At its own place or further into the strip.
  @Test(arguments: [0, 2])
  func `Dropping a pinned column into the strip unpins it`(index: Int) throws {
    var state = try makeState(windowCount: 3)
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    let dragged = WindowID(rawValue: 1)
    #expect(applyMouseDrop(dragged, .column(index: index), state: &state, viewports: viewports))
    let workspace = state.monitors[0].workspaces[0]
    #expect(workspace.columns.allSatisfy { $0.pin == nil })
    #expect(workspace.columns[index].windows == [dragged])
  }

  @Test
  func `Point width changes count in the whole strip for every column`() throws {
    var state = try makeState(windowCount: 2)
    try reduce(.setColumnWidth(.set(.fraction(0.25))), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    for column in [0, 1] {
      if column == 1 {
        try reduce(.focusColumn(.right), on: monitorID, state: &state, viewports: viewports)
        // Room to grow beside the pinned column, which caps the strip columns.
        try reduce(.setColumnWidth(.set(.fraction(0.25))), on: monitorID, state: &state, viewports: viewports)
      }
      let windowID = state.monitors[0].workspaces[0].columns[column].windows[0]
      let before = try frame(windowID, state)
      try reduce(.setColumnWidth(.adjust(.pixels(100))), on: monitorID, state: &state, viewports: viewports)
      #expect(abs(try frame(windowID, state).width - before.width - 100) < 0.001)
    }
  }

  @Test(arguments: [false, true])
  func `Resizing a pinned column keeps the scrolled strip against it`(byMouse: Bool) throws {
    var state = try makeState(windowCount: 6)
    let index = state.monitors[0].workspaces.firstIndex { $0.id == state.monitors[0].activeWorkspace }!
    for column in 0..<6 { state.monitors[0].workspaces[index].columns[column].width = .fraction(0.3) }
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    let first = state.monitors[0].workspaces[index].columns[3].windows[0]
    let strip = scrollingStripWidth(state.monitors[0].workspaces[index].columns, viewport: viewport,
      windowsByID: state.windows, settings: state.layout(on: monitorID))
    state.monitors[0].workspaces[index].scrollOffset = 0
    // The third column rests against the pinned one, where the first did.
    let start = try frame(state.monitors[0].workspaces[index].columns[1].windows[0], state).x
    let offset = (try frame(first, state).x - start) / strip
    state.monitors[0].workspaces[index].scrollOffset = offset
    state.monitors[0].workspaces[index].targetScrollOffset = offset
    let pin = try frame(WindowID(rawValue: 1), state), gap = try frame(first, state).x - pin.x - pin.width
    #expect(gap > 0 && gap < 20)
    if byMouse {
      #expect(learnTiledWindowWidth(WindowID(rawValue: 1),
        actualFrame: Rect(x: pin.x, y: pin.y, width: pin.width + 100, height: pin.height),
        state: &state, viewports: viewports))
    } else {
      try reduce(.setColumnWidth(.adjust(.pixels(100))), on: monitorID, state: &state, viewports: viewports)
      synchronizeScrollOffsets(state: &state, viewports: viewports)
    }
    state.monitors[0].workspaces[index].scrollOffset = state.monitors[0].workspaces[index].targetScrollOffset
    let widened = try frame(WindowID(rawValue: 1), state)
    #expect(abs(widened.width - pin.width - 100) < 0.001)
    #expect(abs(try frame(first, state).x - widened.x - widened.width - gap) < 0.001)
  }

  @Test(arguments: [1, 2], [false, true])
  func `Resizing a column the pins hold narrower starts from the width it shows`(id: UInt64, byMouse: Bool) throws {
    var state = try makeState(windowCount: 3)
    for column in 0..<3 { state.monitors[0].workspaces[0].columns[column].width = .fraction(0.5) }
    try reduce(.pinColumn(.right), on: monitorID, state: &state, viewports: viewports)
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    if id == 2 { try reduce(.focusColumn(.right), on: monitorID, state: &state, viewports: viewports) }
    let shown = try frame(wid(id), state)
    if byMouse {
      #expect(learnTiledWindowWidth(wid(id),
        actualFrame: Rect(x: shown.x, y: shown.y, width: shown.width - 40, height: shown.height),
        state: &state, viewports: viewports))
    } else {
      try reduce(.setColumnWidth(.adjust(.pixels(-40))), on: monitorID, state: &state, viewports: viewports)
    }
    #expect(abs(try frame(wid(id), state).width - shown.width + 40) < 0.001)
  }

  @Test
  func `Widening a pin keeps the columns it narrows against it`() throws {
    var state = try makeState(windowCount: 5)
    for column in 0..<5 { state.monitors[0].workspaces[0].columns[column].width = .fraction(0.9) }
    state.monitors[0].workspaces[0].columns[0].width = .fraction(0.2)
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    state.monitors[0].workspaces[0].scrollOffset = 1
    state.monitors[0].workspaces[0].targetScrollOffset = 1
    let third = state.monitors[0].workspaces[0].columns[2].windows[0]
    let pin = try frame(wid(1), state), gap = try frame(third, state).x - pin.x - pin.width
    #expect(learnTiledWindowWidth(wid(1),
      actualFrame: Rect(x: pin.x, y: pin.y, width: pin.width + 100, height: pin.height),
      state: &state, viewports: viewports))
    state.monitors[0].workspaces[0].scrollOffset = state.monitors[0].workspaces[0].targetScrollOffset
    let widened = try frame(wid(1), state)
    #expect(abs(try frame(third, state).x - widened.x - widened.width - gap) < 0.001)
  }

  @Test
  func `Pinned column width limit uses the display's outer gaps`() throws {
    let config = Config(
      layout: LayoutConfig(
        gaps: 8, monitors: ["Built-in": MonitorLayoutConfig(outerRightGap: 120, outerLeftGap: 120)]),
      decorations: DecorationsConfig(borders: BordersConfig(enabled: false)))
    var state = try makeRuntimeState(windowCount: 2, monitorID: monitorID, config: config)
    state.retainMonitors([monitorID], names: [monitorID: "Built-in"])
    try reduce(.setColumnWidth(.set(.fraction(1))), on: monitorID, state: &state, viewports: viewports)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    let workspace = state.monitors[0].workspaces[0]
    let settings = state.layout(on: monitorID)
    let frame = try #require(computeLayout(
      workspace: workspace, viewport: viewport,
      windows: workspace.columns.flatMap(\.windows).compactMap { state.windows[$0] },
      settings: settings
    ).first { $0.windowID == WindowID(rawValue: 2) }?.frame)
    let strip = stripViewport(viewport, settings: settings)
    let slotWidth = strip.width * maximumPinnedColumnFraction(
        .left, in: workspace.columns, stripWidth: 1_000, windowsByID: [:], settings: LayoutSettings())
    #expect(abs(frame.width - (slotWidth - 2 * settings.innerHorizontalGap)) < 0.001)
    #expect(abs(frame.x - settings.outerLeftGap) < 0.001)
  }

  private func frame(_ windowID: WindowID, _ state: RuntimeState) throws -> Rect {
    let workspace = state.monitors[0].workspaces[0]
    return try #require(computeLayout(
      workspace: workspace, viewport: viewport,
      windows: workspace.columns.flatMap(\.windows).compactMap { state.windows[$0] },
      settings: state.layout
    ).first { $0.windowID == windowID }?.frame)
  }

  @Test
  func `A pinned window leaves fullscreen on the workspace it was carried to`() throws {
    var state = try makeState(windowCount: 2)
    let pinned = wid(2)
    let windows = [1, 2].compactMap { state.windows[wid($0)] }
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    reconcileWindows(windows, config: Config(), nativeFullscreenWindowIDs: [pinned], state: &state)
    try reduce(.focusWorkspace(.relative(.down)), on: monitorID, state: &state, viewports: viewports)
    reconcileWindows(windows, config: Config(), state: &state)

    #expect(homes(of: pinned, in: state) == [state.monitors[0].activeWorkspace])
    let active = try #require(state.monitors[0].workspaces.first { $0.id == state.monitors[0].activeWorkspace })
    #expect(active.columns.map(\.pin) == [.left])
  }

  @Test
  func `Pinning a window of an inactive workspace takes over from the pinned column`() throws {
    var state = try makeState(windowCount: 3)
    let taken = wid(1), previous = wid(3), active = state.monitors[0].activeWorkspace
    try reduce(.focusColumn(.first), on: monitorID, state: &state, viewports: viewports)
    try reduce(
      .moveWindowToWorkspaceTarget(.relative(.down), follow: false), on: monitorID, state: &state, viewports: viewports)
    _ = focusWindow(previous, state: &state)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)

    try applyLayoutCommand(.pinColumn(.left), toWindow: taken, viewports: viewports, state: &state)

    #expect(state.monitors[0].activeWorkspace == active)
    for window in [taken, wid(2), previous] { #expect(homes(of: window, in: state) == [active]) }
    let columns = state.monitors[0].workspaces[0].columns
    #expect(columns.filter { $0.pin != nil }.map(\.windows) == [[taken]])
    #expect(state.monitors[0].workspaces.map(\.kind) == [.ordinary, .trailing])
  }

  @Test
  func `Unpinning a named window over the empty workspace leaves another empty one below`() throws {
    var state = try makeState(windowCount: 1)
    try reduce(.pinColumn(.left), on: monitorID, state: &state, viewports: viewports)
    try reduce(.focusWorkspace(.relative(.down)), on: monitorID, state: &state, viewports: viewports)

    try applyLayoutCommand(.pinColumn(.left), toWindow: wid(1), viewports: viewports, state: &state)

    #expect(state.monitors[0].workspaces.map(\.kind) == [.ordinary, .trailing])
  }

  private static let dialogReturns = [ColumnPin.left, .right].flatMap { edge in
    (0...2).flatMap { others in [false, true].map { (edge: edge, others: others, restarts: $0) } }
  }

  /// Window 1, pinned to `edge`, becomes a dialog and then a normal window again. Window 2 may take the edge meanwhile.
  private func windowsPinnedAfterDialog(
    edge: ColumnPin, others: Int, restarts: Bool, edgeTaken: Bool
  ) throws -> [ColumnPin: [WindowID]] {
    var state = try makeState(windowCount: 2 + others)
    let windows = (1...UInt64(2 + others)).compactMap { state.windows[wid($0)] }
    _ = focusWindow(wid(1), state: &state)
    try reduce(.pinColumn(edge), on: monitorID, state: &state, viewports: viewports)
    var asDialog = windows
    asDialog[0].floating = true
    asDialog[0].floatingOrigin = .automatic
    reconcileWindows(asDialog, config: Config(), state: &state)
    #expect(state.monitors[0].workspaces[0].floatingWindows == [wid(1)])
    if edgeTaken {
      _ = focusWindow(wid(2), state: &state)
      try reduce(.pinColumn(edge), on: monitorID, state: &state, viewports: viewports)
    }
    if restarts {
      state = RuntimeState(config: Config(), topology: state.topology)
      reconcileWindows(asDialog, config: Config(), state: &state)
    }
    reconcileWindows(windows, config: Config(), state: &state)
    #expect(state.monitors[0].workspaces[0].floatingWindows.isEmpty)
    let columns = state.monitors[0].workspaces[0].columns
    #expect(columns.count == windows.count)
    return Dictionary(uniqueKeysWithValues: columns.compactMap { column in column.pin.map { ($0, column.windows) } })
  }

  @Test(arguments: dialogReturns)
  func `A window back from being a dialog leaves its edge to the one pinned since`(
    edge: ColumnPin, others: Int, restarts: Bool
  ) throws {
    let pinned = try windowsPinnedAfterDialog(edge: edge, others: others, restarts: restarts, edgeTaken: true)
    #expect(pinned == [edge: [wid(2)]])
  }

  @Test(arguments: dialogReturns)
  func `A window back from being a dialog pins again when its edge is free`(
    edge: ColumnPin, others: Int, restarts: Bool
  ) throws {
    let pinned = try windowsPinnedAfterDialog(edge: edge, others: others, restarts: restarts, edgeTaken: false)
    #expect(pinned == [edge: [wid(1)]])
  }

  private func makeState(windowCount: Int) throws -> RuntimeState {
    try makeRuntimeState(windowCount: windowCount, monitorID: monitorID)
  }
}
