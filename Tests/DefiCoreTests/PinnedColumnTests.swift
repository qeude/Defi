import DefiCore
import DefiModel
import Testing

struct PinnedColumnTests {
  private let settings = LayoutSettings()
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 800)

  private func col(_ raw: UInt64, _ width: Double, pin: ColumnPin? = nil) -> Column {
    var c = Column(window: wid(raw), width: .fraction(width)); c.pin = pin; return c
  }

  private func frames(_ ws: Workspace, windows: [Window] = []) -> [UInt64: Rect] {
    Dictionary(uniqueKeysWithValues: computeLayout(
      workspace: ws, viewport: viewport, windows: windows, settings: settings).map { ($0.windowID.rawValue, $0.frame) })
  }

  @Test
  func `Pinning moves the other columns without resizing them`() {
    let cols = [col(2, 0.5), col(3, 0.3), col(4, 1)]
    let unpinned = frames(makeWorkspace(cols))
    let pinned = frames(makeWorkspace([col(1, 0.25, pin: .left)] + cols))
    #expect(pinned[1] == Rect(x: 8, y: 8, width: 240, height: 784))
    #expect(pinned[2]!.width == unpinned[2]!.width && pinned[3]!.width == unpinned[3]!.width && pinned[2]!.x == 256)
    #expect(pinned[4]!.width == 992 - 248 - 8)
    #expect(frames(makeWorkspace([Column(window: wid(5), width: .pixels(1_500))]))[5]!.width > 1_000)
    #expect(scrollingViewport([col(1, 0.5), col(2, 0.5)], viewport: viewport, settings: settings) == viewport)
  }

  @Test(arguments: [ColumnPin.left, .right])
  func `A pinned column stays at its edge while the strip scrolls`(edge: ColumnPin) {
    var ws = makeWorkspace([col(2, 0.5), col(3, 0.5), col(4, 0.5)])
    insertPinnedColumn(col(1, 0.25, pin: edge), into: &ws, settings: settings)
    ws.scrollOffset = 0
    let still = frames(ws)
    ws.scrollOffset = (still[3]!.x - still[2]!.x) / scrollingStripWidth(ws.columns, viewport: viewport, settings: settings)
    let scrolled = frames(ws)
    #expect(scrolled[1] == still[1])
    #expect(edge == .left ? still[1]!.x == 8 : still[1]!.x + still[1]!.width == 992)
    #expect(abs(scrolled[3]!.x - still[2]!.x) < 0.001)
  }

  @Test
  func `Widening, selecting, and leaving a pinned column`() throws {
    var wide = makeWorkspace([col(1, 0.25, pin: .left), col(2, 0.4)])
    let w = frames(wide)[2]!.width
    wide.columns[0].width = .fraction(0.5); #expect(frames(wide)[2]!.width == w)
    wide.columns[1].width = .fraction(0.8); #expect(frames(wide)[2]!.width == 992 - 496 - 8)

    var ws = makeWorkspace([col(1, 0.25, pin: .left), col(2, 0.6), col(3, 0.6), col(4, 0.6)], focused: 3)
    repairWorkspaceScroll(&ws, settings: settings)
    let offset = ws.targetScrollOffset
    #expect(offset > 0)
    ws.focusedColumn = 0; repairWorkspaceScroll(&ws, settings: settings)
    #expect(ws.targetScrollOffset == offset)

    ws.focusedColumn = 3; ws.scrollOffset = ws.targetScrollOffset
    try focusColumn(.first, in: &ws, settings: settings); #expect(ws.focusedColumn == 0)
    try focusColumn(.right, in: &ws, settings: settings); #expect(ws.focusedColumn == 3)
    ws.focusedColumn = 1
    try focusColumn(.left, in: &ws, settings: settings); #expect(ws.focusedColumn == 0)
  }

  @Test
  func `Pinning and unpinning keep the strip in view`() throws {
    var ws = makeWorkspace(fracCols(0.5, count: 4), focused: 2, scroll: 1)
    try togglePinnedColumn(.left, in: &ws, settings: settings)
    #expect(ws.columns.map(\.windows[0].rawValue) == [3, 1, 2, 4] && ws.columns.map(\.pin) == [.left, nil, nil, nil])
    #expect(ws.focusedColumn == 0 && ws.scrollOffset == ws.targetScrollOffset)
    #expect(frames(ws)[4].map { $0.x + $0.width } == 992)

    try togglePinnedColumn(.left, in: &ws, settings: settings)
    #expect(ws.columns.map(\.windows[0].rawValue) == [1, 2, 3, 4] && ws.columns.allSatisfy { $0.pin == nil })
    #expect(ws.focusedColumn == 2 && frames(ws)[3]?.x == 8)
  }

  @Test
  func `Reordering the columns keeps the pin one waits to get back`() {
    var waiting = col(1, 0.25)
    waiting.crampedPin = CrampedPin(pin: .workspaceLeft, displayWidth: 800)
    var ws = makeWorkspace([waiting, col(2, 0.25, pin: .workspaceRight), col(3, 0.5)])
    normalizeColumnPins(&ws)
    #expect(ws.columns.map(\.windows[0].rawValue) == [1, 3, 2])
    #expect(ws.columns[0].crampedPin == waiting.crampedPin)
  }

  @Test
  func `A workspace's pinned column sits inside the display's without resizing it`() throws {
    let alone = frames(makeWorkspace([col(1, 0.25, pin: .left), col(3, 0.5)]))
    var ws = makeWorkspace([col(1, 0.25, pin: .left), col(2, 0.25), col(3, 0.5), col(4, 0.5)], focused: 1)
    try togglePinnedColumn(.workspaceLeft, in: &ws, viewport: viewport, settings: settings)
    #expect(ws.columns.map(\.pin) == [.left, .workspaceLeft, nil, nil] && ws.focusedColumn == 1)
    let both = frames(ws)
    #expect(both[1] == alone[1] && both[2]!.x == both[1]!.x + both[1]!.width + 8)
    ws.scrollOffset += 0.3
    #expect(frames(ws)[1] == both[1] && frames(ws)[2] == both[2] && frames(ws)[3] != both[3])

    // Out of the inner pin, then across both on the way back.
    try focusColumn(.right, in: &ws, viewport: viewport, settings: settings); #expect(ws.focusedColumn == 2)
    try focusColumn(.left, in: &ws, viewport: viewport, settings: settings); #expect(ws.focusedColumn == 1)
    try focusColumn(.left, in: &ws, viewport: viewport, settings: settings); #expect(ws.focusedColumn == 0)
    try focusColumn(.right, in: &ws, viewport: viewport, settings: settings); #expect(ws.focusedColumn == 1)

    // The other command on the same column changes places with the display's.
    try togglePinnedColumn(.left, in: &ws, viewport: viewport, settings: settings)
    #expect(ws.columns.map(\.windows[0].rawValue) == [2, 1, 3, 4] && ws.columns.map(\.pin) == [.left, .workspaceLeft, nil, nil])
    try togglePinnedColumn(.left, in: &ws, viewport: viewport, settings: settings)
    #expect(ws.columns.filter { $0.pin != nil }.map(\.windows[0].rawValue) == [1])
  }

  @Test
  func `Pinned columns leave the strip a third, and one without room is refused`() throws {
    var ws = makeWorkspace([col(1, 0.25, pin: .left), col(2, 0.5, pin: .workspaceLeft), col(3, 0.5, pin: .workspaceRight)])
    let strip = stripViewport(viewport, settings: settings).width
    #expect(scrollingStripWidth(ws.columns, viewport: viewport, settings: settings) >= strip / 3 - 1)

    ws = makeWorkspace([col(1, 0.5, pin: .left), col(2, 0.5), col(3, 0.5, pin: .right)], focused: 1)
    let before = ws
    #expect(throws: LayoutError.noRoomToPin) {
      try togglePinnedColumn(.workspaceLeft, in: &ws, viewport: viewport, settings: settings)
    }
    #expect(ws == before)

    // A window that keeps its own size takes its real width from the room, whatever its column asks for.
    let window = Window(
      id: wid(1), appID: "app", title: "", frame: Rect(x: 0, y: 0, width: 450, height: 700), intrinsicSize: true)
    var fixed = [col(1, 0.1, pin: .left), col(2, 0.2, pin: .workspaceLeft), col(3, 0.2, pin: .workspaceRight)]
    #expect(!workspacePinsFit(fixed, viewport: viewport, windowsByID: [window.id: window], settings: settings))
    fixed[0].width = .fraction(0.5)
    var capped = coreWindow(1, appID: "app", frame: viewport)
    capped.maximumTiledWidth = 200
    #expect(workspacePinsFit(fixed, viewport: viewport, windowsByID: [capped.id: capped], settings: settings))
  }

  @Test(arguments: [(0, 2), (1, 2), (2, 3), (3, 3)])
  func `A new column opens between the pinned ones`(focused: Int, index: Int) {
    var ws = makeWorkspace(
      [col(1, 0.2, pin: .left), col(2, 0.2, pin: .workspaceLeft), col(3, 0.3), col(4, 0.2, pin: .right)], focused: focused)
    insertNewWindow(wid(9), width: .fraction(0.3), into: &ws, settings: settings)
    #expect(ws.columns.firstIndex { $0.windows == [wid(9)] } == index)
  }

  @Test
  func `Pinning at an edge replaces only the column pinned there`() throws {
    var ws = makeWorkspace([col(1, 0.25, pin: .left), col(2, 0.5), col(3, 0.5), col(4, 0.5)], focused: 3)
    let ids = { (ws: Workspace) in ws.columns.map(\.windows[0].rawValue) }
    try togglePinnedColumn(.right, in: &ws, settings: settings)
    #expect(ids(ws) == [1, 2, 3, 4] && ws.columns.map(\.pin) == [.left, nil, nil, .right])
    ws.focusedColumn = 1
    try togglePinnedColumn(.left, in: &ws, settings: settings)
    #expect(ids(ws) == [2, 1, 3, 4] && ws.columns.map(\.pin) == [.left, nil, nil, .right])
    // Sent to the other edge, it trades places with the column there.
    try togglePinnedColumn(.right, in: &ws, settings: settings)
    #expect(ids(ws) == [4, 1, 3, 2] && ws.columns.map(\.pin) == [.left, nil, nil, .right] && ws.focusedColumn == 3)
  }

  @Test
  func `The other columns pass under the pinned ones, which leaves no hole beside them`() throws {
    var ws = makeWorkspace(
      [col(1, 0.23, pin: .left)] + (2...5).map { col($0, 0.23) } + [col(6, 0.23, pin: .right)], focused: 1)
    let windows = (1...6).map { coreWindow($0, appID: "app\($0)", frame: viewport) }
    let pinned = pinnedWindowIDs(ws.columns)
    for dir in [Direction.right, .right, .right, .left, .left, .left] {
      try focusColumn(dir, in: &ws, viewport: viewport, windows: windows, settings: settings)
      ws.scrollOffset = ws.targetScrollOffset
      let layout = computeLayout(workspace: ws, viewport: viewport, windows: windows, settings: settings)
      let room = scrollingViewport(ws.columns, viewport: viewport, settings: settings)
      let plan = continuousStripFramesForActiveWorkspace(layout, viewport: room, pinned: pinned) { _ in
        Rect(x: -999, y: 0, width: 1, height: 1)
      }
      let shown = plan.frames.filter { plan.visibilityByWindowID[$0.windowID] == .visible && !pinned.contains($0.windowID) }
        .map(\.frame).sorted { $0.x < $1.x }
      #expect(shown.count == 3 && shown[0].x <= room.x + 8 && shown[2].x + shown[2].width >= room.x + room.width - 8)
      #expect(zip(shown, shown.dropFirst()).allSatisfy { abs($1.x - $0.x - $0.width - 8) < 0.001 })
      // Raised above the columns passing under them, at whichever edge that is.
      let over = pinnedWindowsOverStrip(plan, pinned: pinned)
      #expect(over.pinned.count == 1 && over.beneath.count == 1)
    }
  }

  @Test
  func `Two pinned columns leave the strip a third of the screen`() {
    let ws = makeWorkspace([col(1, 0.5, pin: .left), col(2, 1), col(3, 0.5, pin: .right)], focused: 1)
    let all = frames(ws)
    for id: UInt64 in [1, 2, 3] { #expect(abs(all[id]!.width - (992.0 / 3 - 8)) < 0.001) }
    // Unless their apps refuse to be that narrow: the column between them takes what is left.
    let wide = [1, 3].map { coreWindow($0, frame: viewport, minWidth: 450) }
    #expect(frames(ws, windows: wide)[2]!.width < 80)
  }

  @Test
  func `Move, join, swap, and unjoin respect pinned columns`() throws {
    var moved = makeWorkspace([col(1, 0.25, pin: .left), col(2, 0.5), col(3, 0.5)])
    let beforeMove = moved.columns
    try moveFocusedWindow(.right, in: &moved, settings: settings); #expect(moved.columns == beforeMove)
    moved.focusedColumn = 1
    try moveFocusedWindow(.left, in: &moved, settings: settings); #expect(moved.columns == beforeMove)
    try moveFocusedWindow(.last, in: &moved, settings: settings)
    #expect(moved.columns.map(\.windows[0].rawValue) == [1, 3, 2] && moved.focusedColumn == 2)

    var ws = makeWorkspace([col(1, 0.25, pin: .left), col(2, 0.5), col(3, 0.5, pin: .right)], focused: 1)
    let before = ws.columns
    for dir in [Direction.left, .right] {
      try joinFocusedWindow(dir, in: &ws, settings: settings)
      try swapFocusedWindow(dir, in: &ws, settings: settings)
    }
    #expect(ws.columns == before)
    ws.columns[0].windows.append(wid(4)); ws.columns[2].windows.append(wid(5))
    ws.focusedColumn = 0; try unjoinFocusedWindow(toward: .left, in: &ws, settings: settings)
    ws.focusedColumn = 3; try unjoinFocusedWindow(toward: .right, in: &ws, settings: settings)
    #expect(ws.columns.map(\.pin) == [.left, nil, nil, nil, .right])
  }

  @Test(arguments: [true, false])
  func `A new window joins the strip before the right pinned column`(focuses: Bool) {
    var ws = makeWorkspace([col(1, 0.5), col(2, 0.25, pin: .right)], focused: 1)
    insertNewWindow(wid(3), into: &ws, settings: settings, focusInsertedWindow: focuses)
    #expect(ws.columns.map(\.windows[0].rawValue) == [1, 3, 2] && ws.focusedColumn == (focuses ? 1 : 2))
  }

  @Test
  func `Minimum width, normalization, and closing columns preserve pin invariants`() {
    let minFrames = frames(
      makeWorkspace([col(1, 0.5, pin: .left), col(2, 0.3)]),
      windows: [coreWindow(1, appID: "a", frame: viewport, minWidth: 700), coreWindow(2, appID: "b", frame: viewport)])
    #expect(minFrames[1]!.width >= 700 && minFrames[2]!.x >= minFrames[1]!.x + minFrames[1]!.width)

    var norm = makeWorkspace([col(1, 0.5), col(2, 0.25, pin: .right), col(3, 0.5, pin: .left), col(4, 0.5, pin: .left)], focused: 1)
    normalizeColumnPins(&norm)
    #expect(norm.columns.map(\.windows[0].rawValue) == [3, 1, 4, 2] && norm.columns.map(\.pin) == [.left, nil, nil, .right] && norm.focusedColumn == 3)

    var ws = makeWorkspace([col(1, 0.25, pin: .left), col(2, 0.5), col(3, 0.5), col(4, 0.5)], focused: 3, scroll: 0.8)
    let before = frames(ws)
    var closedStrip = ws
    removeWindow(wid(2), from: &closedStrip, settings: settings, viewport: viewport)
    #expect(abs(frames(closedStrip)[4]!.x - before[4]!.x) < 0.001)
    removeWindow(wid(1), from: &ws, settings: settings, viewport: viewport)
    #expect(ws.scrollOffset == 0.8)
  }

  @Test(arguments: [ColumnPin.left, .right], [0, 0.3, 1])
  func `Resizing a pinned column moves the strip as the overlay draws it, with no gap beside it`(
    edge: ColumnPin, scrolled: Double
  ) throws {
    let columns = (2...6).map { col(UInt64($0), 0.3) }
    for width in [0.15, 0.35] {
      var ws = makeWorkspace(columns)
      insertPinnedColumn(col(1, 0.25, pin: edge), into: &ws, settings: settings)
      ws.focusedColumn = pinnedColumnIndices(ws.columns)[edge]!
      let end = 5 * 0.3 * 992 / scrollingStripWidth(ws.columns, viewport: viewport, settings: settings) - 1
      ws.scrollOffset = scrolled * end
      ws.targetScrollOffset = ws.scrollOffset
      let before = frames(ws), previous = ws
      ws.columns[ws.focusedColumn].width = .fraction(width)
      followPinnedColumnResize(
        from: previous, in: &ws, viewport: viewport, windowsByID: [:], settings: settings)
      #expect(ws.scrollOffset == ws.targetScrollOffset)
      let after = frames(ws)
      let innerEdge = { (frame: Rect) in edge == .left ? frame.x + frame.width : frame.x }
      let reach = try #require(pinnedColumnReaches(
        previous, viewport: viewport, windowsByID: [:], settings: settings)[edge])
      let shift = reach.stripShift(innerEdge: innerEdge(after[1]!) - innerEdge(before[1]!))
      for id in UInt64(2)...6 { #expect(abs(after[id]!.x - before[id]!.x - shift) < 0.001) }
      let last = after[6]!.x + after[6]!.width
      #expect(after[2]!.x <= (edge == .left ? innerEdge(after[1]!) + 8 : 8) + 0.001)
      #expect(last >= (edge == .left ? 992 : innerEdge(after[1]!) - 8) - 0.001)
    }
  }

  @Test(arguments: [ColumnPin.left, .right], [[ColumnPin.workspaceLeft], [.workspaceRight], [.workspaceLeft, .workspaceRight]])
  func `A workspace's pinned columns yield to the display's as the overlay draws them`(edge: ColumnPin, own: [ColumnPin]) throws {
    for (width, resized) in [(0.2, 0.3), (0.3, 0.45), (0.45, 0.2)] {
      let pins = own.enumerated().map { col(UInt64(10 + $0), 0.35, pin: $1) } + [col(1, width, pin: edge)]
      var ws = makeWorkspace(pins + (2...6).map { col(UInt64($0), 0.2) })
      normalizeColumnPins(&ws)
      let before = frames(ws), previous = ws
      let held = try #require(pinnedColumnIndices(ws.columns)[edge])
      ws.columns[held].width = .fraction(resized)
      followPinnedColumnResize(from: previous, in: &ws, viewport: viewport, windowsByID: [:], settings: settings)
      let after = frames(ws)
      let reach = try #require(pinnedColumnReaches(
        previous, viewport: viewport, windowsByID: [:], settings: settings)[edge])
      let delta = (after[1]!.width - before[1]!.width) * (edge == .left ? 1 : -1)
      for (index, pin) in own.enumerated() {
        let id = UInt64(10 + index), drawn = reach.yieldingFrame(before[id]!, at: pin, innerEdge: delta)
        #expect(reach.yieldingPin(of: wid(id)) == pin)
        #expect(abs(drawn.x - after[id]!.x) < 0.001 && abs(drawn.width - after[id]!.width) < 0.001)
      }
      #expect(abs(after[2]!.x - before[2]!.x - reach.stripShift(innerEdge: delta)) < 0.001)
      // The wallpaper between the pins and the strip follows the last one on that side.
      let innermost = own.firstIndex { $0.isLeft == edge.isLeft }.map { UInt64(10 + $0) } ?? 1
      let inner = { (frame: Rect) in edge.isLeft ? frame.x + frame.width : frame.x }
      #expect(abs(inner(after[innermost]!) - inner(before[innermost]!) - reach.innermostShift(innerEdge: delta)) < 0.001)
    }
  }

  @Test(arguments: [ColumnPin.left, .right], [0.2, 0.4])
  func `A strip of full-width columns at its end stays there when its pin is resized`(
    edge: ColumnPin, width: Double
  ) {
    var ws = makeWorkspace((2...4).map { col(UInt64($0), 1) })
    insertPinnedColumn(col(1, 0.3, pin: edge), into: &ws, settings: settings)
    ws.scrollOffset = 2
    ws.targetScrollOffset = 2
    let previous = ws
    ws.columns[pinnedColumnIndices(ws.columns)[edge]!].width = .fraction(width)
    followPinnedColumnResize(from: previous, in: &ws, viewport: viewport, windowsByID: [:], settings: settings)
    #expect(abs(ws.targetScrollOffset - 2) < 0.001 && abs(ws.scrollOffset - 2) < 0.001)
  }
}
