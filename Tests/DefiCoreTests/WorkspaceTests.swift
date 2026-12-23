import DefiCore
import DefiModel
import Testing

struct WorkspaceTests {
  private let settings = LayoutSettings()

  @Test
  func `Insert, move, and remove maintain focus identity`() throws {
    var ws = makeWorkspace()
    insertNewWindow(wid(1), into: &ws, settings: settings)
    insertNewWindow(wid(2), into: &ws, settings: settings)
    ws.focusedColumn = 0
    insertNewWindow(wid(3), into: &ws, settings: settings)
    #expect(ws.columns.map(\.windows[0]) == [wid(1), wid(3), wid(2)] && ws.focusedColumn == 1)

    var swapped = makeWorkspace()
    insertNewWindow(wid(1), into: &swapped, settings: settings)
    insertNewWindow(wid(2), into: &swapped, settings: settings)
    try moveFocusedWindow(.left, in: &swapped, settings: settings)
    #expect(swapped.columns.map(\.windows[0]) == [wid(2), wid(1)] && swapped.focusedColumn == 0)

    #expect(removeWindow(wid(2), from: &swapped, settings: settings))
    #expect(swapped.columns.count == 1 && swapped.focusedColumn == 0)

    var before = makeWorkspace()
    for raw: UInt64 in [1, 2, 3, 8] { insertNewWindow(wid(raw), into: &before, settings: settings) }
    before.focusedColumn = 2
    before.columns[2].windows = [wid(3), wid(4), wid(5)]
    before.columns[2].focusedWindow = 2
    before.floatingWindows = [wid(6), wid(7), wid(9)]
    before.focusedFloatingWindow = 1
    #expect(removeWindow(wid(1), from: &before, settings: settings))
    #expect(removeWindow(wid(4), from: &before, settings: settings))
    #expect(removeWindow(wid(6), from: &before, settings: settings))
    #expect(before.columns[before.focusedColumn].windows == [wid(3), wid(5)] && before.columns[before.focusedColumn].focusedWindow == 1)
    #expect(before.floatingWindows[before.focusedFloatingWindow] == wid(7))
  }

  @Test
  func `Join, unjoin, and consume-or-expel manipulate stacks`() throws {
    var ws = makeWorkspace()
    insertNewWindow(wid(1), into: &ws, settings: settings)
    insertNewWindow(wid(2), into: &ws, settings: settings)
    try joinFocusedWindow(.left, in: &ws, settings: settings)
    #expect(ws.columns.count == 1 && ws.columns[0].windows == [wid(1), wid(2)] && ws.columns[0].focusedWindow == 1)
    try unjoinFocusedWindow(in: &ws, settings: settings)
    #expect(ws.columns.count == 2 && ws.columns[1].windows == [wid(2)] && ws.focusedColumn == 1)

    var lastRow = makeWorkspace()
    for id: UInt64 in 1...3 { insertNewWindow(wid(id), into: &lastRow, settings: settings) }
    lastRow.focusedColumn = 1
    try joinFocusedWindow(.left, in: &lastRow, settings: settings)
    try joinFocusedWindow(.right, in: &lastRow, settings: settings)
    #expect(lastRow.columns[0].windows == [wid(1)] && lastRow.columns[0].focusedWindow == 0)

    var ce = makeWorkspace()
    for id: UInt64 in 1...3 { insertNewWindow(wid(id), into: &ce, settings: settings) }
    ce.focusedColumn = 1
    try consumeOrExpelFocusedWindow(.right, in: &ce, settings: settings)
    #expect(ce.columns.map(\.windows) == [[wid(1)], [wid(3), wid(2)]] && ce.focusedColumn == 1 && ce.columns[1].focusedWindow == 1)
    try consumeOrExpelFocusedWindow(.left, in: &ce, settings: settings)
    #expect(ce.columns.map(\.windows) == [[wid(1)], [wid(2)], [wid(3)]] && ce.focusedColumn == 1)
    #expect(ce.columns[1].width == .fraction(settings.defaultColumnWidth))
    ce.focusedColumn = 0
    try consumeOrExpelFocusedWindow(.left, in: &ce, settings: settings)
    #expect(ce.columns.count == 3)
  }

  @Test
  func `Swap exchanges rows, clamps to shorter neighbor, and rejects overflowing stack`() throws {
    var ws = makeWorkspace([
      Column(windows: [wid(1), wid(2), wid(3)], focusedWindow: 2, width: .fraction(0.5)),
      Column(windows: [wid(4), wid(5)], focusedWindow: 0, width: .pixels(300)),
    ])
    try swapFocusedWindow(.right, in: &ws, settings: settings)
    #expect(ws.columns.map(\.windows) == [[wid(1), wid(2), wid(5)], [wid(4), wid(3)]])
    #expect(ws.columns.map(\.width) == [.fraction(0.5), .pixels(300)] && ws.focusedColumn == 1 && ws.columns[1].focusedWindow == 1)
    try swapFocusedWindow(.right, in: &ws, settings: settings)
    #expect(ws.focusedColumn == 1 && ws.columns[1].windows == [wid(4), wid(3)])

    var rejWS = makeWorkspace([
      Column(windows: [wid(1), wid(2)], focusedWindow: 0, width: .fraction(0.5)),
      Column(window: wid(3), width: .fraction(0.5)),
    ])
    let before = rejWS, rejection = StackRejection(requiredHeight: 900, availableHeight: 800)
    #expect(throws: rejection) {
      try swapFocusedWindow(.right, in: &rejWS, settings: settings,
        stackFit: { $0.contains(wid(3)) && $0.count > 1 ? .rejected(rejection) : .fits })
    }
    #expect(rejWS == before)
  }

  @Test(arguments: [
    Column(windows: [wid(1), wid(2)], focusedWindow: 1, width: .fraction(0.5)),
    Column(windows: [wid(1), wid(2)], focusedWindow: 1, width: .pixels(420)),
    Column(windows: [wid(1), wid(2)], focusedWindow: 1, width: .fraction(1), preMaximizedWidth: .fraction(0.5)),
    Column(windows: [wid(1), wid(2)], focusedWindow: 1, width: .fraction(0.5), display: .tabbed),
  ], [ColumnPin?.none, .left, .right])
  func `A window leaving a column keeps its width`(column: Column, pin: ColumnPin?) throws {
    var source = column
    source.pin = pin
    for direction in [Direction.left, .right] {
      var ws = makeWorkspace([source])
      try consumeOrExpelFocusedWindow(direction, in: &ws, settings: settings)
      let expelled = ws.columns[ws.focusedColumn]
      #expect(expelled == Column(window: wid(2), width: source.width, preMaximizedWidth: source.preMaximizedWidth))
      let left = try #require(ws.columns.first { $0.windows == [wid(1)] })
      #expect(left.width == source.width && left.preMaximizedWidth == source.preMaximizedWidth && left.pin == pin)
    }
  }

  @Test
  func `Maximized column restores pixel width`() {
    var col = Column(window: wid(1), width: .pixels(420))
    maximizeColumn(&col, defaultWidth: 0.8)
    #expect(col.width == .fraction(1) && col.preMaximizedWidth == .pixels(420))
    maximizeColumn(&col, defaultWidth: 0.8)
    #expect(col.width == .pixels(420) && col.preMaximizedWidth == nil)
  }

  @Test(arguments: [
    (Direction.next, ColumnWidth.pixels(700), ColumnWidth.fraction(0.75)),
    (.previous, .pixels(700), .fraction(0.5)),
    (.next, .pixels(1_100), .fraction(0.25)),
    (.previous, .pixels(200), .fraction(1)),
    (.next, .fraction(0.6), .fraction(0.75)),
    (.previous, .fraction(0.6), .fraction(0.5)),
  ])
  func `Cycling from a width off the presets steps from the real width`(
    direction: Direction, width: ColumnWidth, expected: ColumnWidth
  ) {
    var col = Column(window: wid(1), width: width)
    cycleWidth(of: &col, direction: direction, presets: [0.25, 0.5, 0.75, 1], viewportWidth: 1_000)
    #expect(col.width == expected)
  }

  @Test(arguments: [
    (Direction.next, [1.0, 0.33, 0.5, 0.66, 0.8], ColumnWidth.fraction(0.33), ColumnWidth?.none),
    (.previous, [0.33, 0.5, 0.66, 0.8, 1.0], .fraction(0.8), nil),
    (.previous, [1.0], .fraction(1), .fraction(0.5)),
  ])
  func `Cycling from maximized selects the expected preset`(
    direction: Direction, presets: [Double], expectedWidth: ColumnWidth, expectedPrev: ColumnWidth?
  ) {
    var col = Column(window: wid(1), width: .fraction(0.5))
    maximizeColumn(&col, defaultWidth: 0.8)
    cycleWidth(of: &col, direction: direction, presets: presets)
    #expect(col.width == expectedWidth && col.preMaximizedWidth == expectedPrev)
  }
}
