@testable import DefiCore
import DefiModel
import Synchronization
import Testing

struct WorkspaceScrollingTests {
  private static let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)

  @Test
  func `Focus scrolls only enough for overflow`() throws {
    let compact = LayoutSettings(defaultColumnWidth: 0.72)
    var ws = makeWorkspace()
    insertNewWindow(wid(1), into: &ws, settings: compact)
    insertNewWindow(wid(2), into: &ws, settings: compact)
    try focusColumn(.right, in: &ws, settings: compact)
    ws.scrollOffset = ws.targetScrollOffset
    let diff = computeLayout(workspace: ws, viewport: Rect(x: 0, y: 0, width: 1_440, height: 900), settings: compact)
    #expect(abs(ws.targetScrollOffset - 0.44) <= 0.001)
    #expect(abs(diff[1].frame.x - 408.96) <= 0.001)
    #expect(abs(diff[1].frame.x + diff[1].frame.width - 1_432) <= 0.001)
  }

  @Test(arguments: [
    (CenterFocusedColumn.never, UInt64?.none, 2, 0.5),
    (.always, 2, 2, 0.75), (.always, nil, 0, -0.25), (.always, nil, 1, 0.25), (.always, nil, 2, 0.75), (.always, nil, 3, 1.25),
    (.onOverflow, nil, 2, 0.5), (.onOverflow, 2, 2, 0.5), (.onOverflow, 1, 2, 0.75),
    (.onOverflow, 4, 1, 0.25), (.onOverflow, 4, 0, 0.0), (.onOverflow, 1, 3, 1.0),
  ])
  func `Centering follows the prior and new selected columns`(
    mode: CenterFocusedColumn, previousWindow: UInt64?, focusedColumn: Int, expected: Double
  ) {
    var ws = makeWorkspace(fracCols(0.5, count: 4), focused: focusedColumn)
    ws.scrollFocus = previousWindow.map { ScrollFocus(windowID: wid($0), centered: false) }
    #expect(focusedColumnTargetScrollOffset(workspace: ws, viewport: Self.viewport, settings: LayoutSettings(centerFocusedColumn: mode)) == expected)
  }

  @Test(arguments: [
    (CenterFocusedColumn.onOverflow, ScrollFocus(windowID: wid(1), centered: false)),
    (.never, ScrollFocus(windowID: wid(2), centered: false, pinned: true)),
  ])
  func `An oversized column stays left-aligned on overflow and when pinned`(mode: CenterFocusedColumn, scrollFocus: ScrollFocus) {
    var ws = makeWorkspace([Column(window: wid(1), width: .fraction(0.5)), Column(window: wid(2), width: .pixels(1_500)),
                            Column(window: wid(3), width: .fraction(0.5))], focused: 1)
    ws.scrollFocus = scrollFocus
    #expect(focusedColumnTargetScrollOffset(workspace: ws, viewport: Self.viewport, settings: LayoutSettings(centerFocusedColumn: mode)) == 0.5)
  }

  @Test
  func `Switching centering modes keeps the on-overflow decision`() {
    var ws = makeWorkspace(fracCols(0.5, count: 4), focused: 2)
    ws.scrollFocus = ScrollFocus(windowID: wid(1), centered: false)
    let targets = [CenterFocusedColumn.never, .onOverflow].map { mode -> Double in
      let target = focusedColumnScrollTarget(workspace: ws, viewport: Self.viewport, settings: LayoutSettings(centerFocusedColumn: mode))
      ws.scrollFocus = target.focus
      return target.offset
    }
    #expect(targets == [0.5, 0.75] && ws.scrollFocus == ScrollFocus(windowID: wid(3), centered: true))
  }

  @Test(arguments: [
    (Column(window: wid(1), width: .fraction(0.5)), CenterFocusedColumn.never, true, -0.25),
    (Column(window: wid(1), width: .fraction(0.5)), .never, false, 0.0),
    (Column(window: wid(1), width: .fraction(0.5)), .always, false, -0.25),
    (Column(window: wid(1), width: .fraction(0.5)), .onOverflow, true, -0.25),
    (Column(window: wid(1), width: .fraction(1)), .never, true, 0.0),
    (Column(window: wid(1), width: .pixels(1_500)), .never, true, 0.0),
    (Column(window: wid(1), width: .pixels(1_500)), .always, false, 0.0),
  ])
  func `A lone column centers by the single-column setting or by always`(
    testCase: (column: Column, mode: CenterFocusedColumn, single: Bool, expected: Double)
  ) {
    let ws = makeWorkspace([testCase.column])
    #expect(focusedColumnTargetScrollOffset(
      workspace: ws, viewport: Self.viewport,
      settings: LayoutSettings(centerFocusedColumn: testCase.mode, alwaysCenterSingleColumn: testCase.single)) == testCase.expected)
  }

  @Test
  func `Single column centering positions in middle and ends with second column`() {
    let offset80 = focusedColumnTargetScrollOffset(
      workspace: makeWorkspace(fracCols(0.8, count: 1)), viewport: Self.viewport,
      settings: LayoutSettings(alwaysCenterSingleColumn: true))
    #expect(abs(offset80 - -0.1) <= 0.001)

    let centered = computeLayout(
      workspace: makeWorkspace(fracCols(0.5, count: 1), scroll: -0.25), viewport: Self.viewport,
      settings: LayoutSettings(innerHorizontalGap: 0, outerRightGap: 0, outerLeftGap: 0))
    #expect(abs(centered[0].frame.x + centered[0].frame.width / 2 - 500) <= 0.001)

    var two = makeWorkspace(fracCols(0.5, count: 2), focused: 1, scroll: -0.25)
    two.scrollFocus = ScrollFocus(windowID: wid(1), centered: false)
    #expect(focusedColumnTargetScrollOffset(
      workspace: two, viewport: Self.viewport, settings: LayoutSettings(alwaysCenterSingleColumn: true)) == 0.0)

    let empty = focusedColumnScrollTarget(
      workspace: makeWorkspace(), viewport: Self.viewport,
      settings: LayoutSettings(centerFocusedColumn: .always, alwaysCenterSingleColumn: true))
    #expect(empty.offset == 0.0 && empty.focus == nil)
  }

  @Test(arguments: [
    (CenterFocusedColumn.never, 0, UInt64(1), -0.25), (.never, 1, 2, 0.25),
    (.never, 3, 4, 1.25), (.onOverflow, 0, 1, -0.25),
  ])
  func `A pinned column is centered in every mode`(
    testCase: (mode: CenterFocusedColumn, column: Int, window: UInt64, expected: Double)
  ) {
    var ws = makeWorkspace(fracCols(0.5, count: 4), focused: testCase.column)
    ws.scrollFocus = ScrollFocus(windowID: wid(testCase.window), centered: false, pinned: true)
    #expect(focusedColumnTargetScrollOffset(
      workspace: ws, viewport: Self.viewport, settings: LayoutSettings(centerFocusedColumn: testCase.mode)) == testCase.expected)
  }

  @Test
  func `A pin persists while recomputed, survives stack focus, and drops when leaving column`() {
    var ws = makeWorkspace(fracCols(0.5, count: 4))
    ws.scrollFocus = ScrollFocus(windowID: wid(1), centered: false, pinned: true)
    let settings = LayoutSettings(centerFocusedColumn: .never)
    for _ in 0..<2 {
      let target = focusedColumnScrollTarget(workspace: ws, viewport: Self.viewport, settings: settings)
      ws.scrollFocus = target.focus
      #expect(target.offset == -0.25 && target.focus?.pinned == true)
    }
    ws.focusedColumn = 1; ws.scrollOffset = -0.25
    let left = focusedColumnScrollTarget(workspace: ws, viewport: Self.viewport, settings: settings)
    #expect(left.offset == 0.0 && left.focus?.pinned == nil)
    ws.focusedColumn = 0; ws.scrollFocus = left.focus; ws.scrollOffset = 0
    #expect(focusedColumnTargetScrollOffset(workspace: ws, viewport: Self.viewport, settings: settings) == 0.0)

    var stacked = makeWorkspace([
      Column(windows: [wid(1), wid(2)], focusedWindow: 1, width: .fraction(0.5)),
      Column(window: wid(3), width: .fraction(0.5)), Column(window: wid(4), width: .fraction(0.5)),
      Column(window: wid(5), width: .fraction(0.5)),
    ])
    stacked.scrollFocus = ScrollFocus(windowID: wid(1), centered: false, pinned: true)
    let stackTarget = focusedColumnScrollTarget(workspace: stacked, viewport: Self.viewport, settings: settings)
    #expect(stackTarget.offset == -0.25 && stackTarget.focus == ScrollFocus(windowID: wid(2), centered: false, pinned: true, heldOffset: -0.25))
  }
}

struct ScrollGestureSnapTests {
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
  private func workspace(focusedColumn: Int = 0) -> Workspace { makeWorkspace(fracCols(0.5, count: 4), focused: focusedColumn) }

  @Test(arguments: [
    (0.0, 0.1, 1, 0.0), (0.1, 0.05, 0, 0.0), (0.2, 0.3, 2, 0.5),
    (0.4, 0.3, 2, 0.5), (0.0, 9.0, 2, 0.5), (1.0, -2.0, 2, 0.5), (0.6, 9.0, 3, 1.0),
  ])
  func `A released gesture rests on the nearest column edge`(current: Double, projected: Double, column: Int, offset: Double) throws {
    let snap = try #require(scrollGestureSnap(
      workspace: workspace(), viewport: viewport, settings: LayoutSettings(), rest: 0, current: current, projected: projected))
    #expect(snap.column == column && abs(snap.offset - offset) < 1e-9)
  }

  @Test(arguments: [CenterFocusedColumn.never, .always, .onOverflow], [0.0, 0.5])
  func `A gesture's landing at each frame matches its release without momentum`(center: CenterFocusedColumn, rest: Double) throws {
    var settings = LayoutSettings(); settings.centerFocusedColumn = center
    for focused in 0..<4 {
      let rests = try #require(ScrollGestureSnapRests(
        workspace: workspace(focusedColumn: focused), viewport: viewport, settings: settings, rest: rest))
      for current in stride(from: -0.8, through: 2.2, by: 0.01) {
        #expect(rests.landing(current: current) == rests.snap(current: current, projected: current)?.column)
      }
    }
  }

  @Test(arguments: [
    (CenterFocusedColumn.never, 0, 0.3, 0.645, 1), (.never, 0, 0.05, 0.1, 1), (.never, 0, 0.3, 0.2, 0),
    (.never, 1, -0.3, -0.645, 0), (.never, 1, 0.3, 0.645, 1), (.onOverflow, 0, 0.3, 0.645, 1),
    (.onOverflow, 1, -0.05, -0.1, 0), (.always, 0, 0.395, 0.5, 1), (.always, 0, -0.2, -0.15, 0),
  ])
  func `A swipe moves focus between two columns that fit together`(
    centering: CenterFocusedColumn, focused: Int, released: Double, projected: Double, column: Int
  ) throws {
    let settings = LayoutSettings(centerFocusedColumn: centering)
    let two = makeWorkspace(fracCols(0.5, count: 2), focused: focused)
    let rest = focusedColumnScrollTarget(workspace: two, viewport: viewport, settings: settings).offset
    let snap = try #require(scrollGestureSnap(
      workspace: two, viewport: viewport, settings: settings, rest: rest, current: rest + released, projected: rest + projected))
    #expect(snap.column == column)
  }

  @Test
  func `Swipes match key presses on overflow and stepping`() throws {
    let settings = LayoutSettings(centerFocusedColumn: .onOverflow)
    var wide = makeWorkspace(fracCols(0.8, count: 3))
    wide.scrollFocus = ScrollFocus(windowID: wid(1), centered: false)
    let snap = try #require(scrollGestureSnap(workspace: wide, viewport: viewport, settings: settings, rest: 0, current: 0.5, projected: 0.6))
    var pressed = wide; pressed.focusedColumn = 1
    let key = focusedColumnScrollTarget(workspace: pressed, viewport: viewport, settings: settings)
    #expect(snap.column == 1 && abs(snap.offset - key.offset) < 1e-9 && snap.focus == key.focus && snap.focus?.centered == true)

    var half = workspace(); half.scrollFocus = ScrollFocus(windowID: wid(1), centered: false)
    let step = try #require(scrollGestureSnap(workspace: half, viewport: viewport, settings: settings, rest: 0, current: 0.3, projected: 2))
    #expect(step.column == 2 && abs(step.offset - 0.5) < 1e-9)
  }

  @Test(arguments: [(0.3, 1, 0.3), (0.7, 2, 0.7), (-1.0, 0, 0.0), (9.0, 3, 1.0)])
  func `An unsnapped swipe rests where it stops, focusing the column nearest the middle`(projected: Double, column: Int, offset: Double) throws {
    let rest = try #require(scrollGestureFreeRest(
      workspace: workspace(), viewport: viewport, settings: LayoutSettings(centerFocusedColumn: .always), current: 0, projected: projected))
    #expect(rest.column == column && abs(rest.offset - offset) < 1e-9 && rest.focus?.free == true)
  }

  @Test
  func `Free rest, centering extents, empty workspace, and rubber band`() throws {
    let quarters = makeWorkspace(fracCols(0.25, count: 6))
    let qRest = try #require(scrollGestureFreeRest(workspace: quarters, viewport: viewport, settings: LayoutSettings(), current: 0, projected: 0.1))
    #expect(qRest.column == 2 && abs(qRest.offset - 0.1) < 1e-9)

    let always = LayoutSettings(centerFocusedColumn: .always)
    var free = workspace(focusedColumn: 1); free.scrollOffset = 0.3
    free.scrollFocus = ScrollFocus(windowID: wid(2), centered: false, free: true)
    #expect(focusedColumnScrollTarget(workspace: free, viewport: viewport, settings: always).offset == 0.3)
    free.focusedColumn = 2
    #expect(focusedColumnScrollTarget(workspace: free, viewport: viewport, settings: always).offset == 0.75)

    #expect(scrollGestureExtents(workspace: workspace(), viewport: viewport, settings: always)
      == [-0.25 ... -0.25, 0.25...0.25, 0.75...0.75, 1.25...1.25])
    #expect(scrollGestureSnap(workspace: workspace(), viewport: viewport, settings: always, rest: 0, current: 0, projected: 0.3)?.column == 1)
    #expect(scrollGestureSnap(workspace: makeWorkspace(), viewport: viewport, settings: LayoutSettings(), rest: 0, current: 0, projected: 0) == nil)

    #expect(rubberBanded(50, bounds: 0...100, dimension: 1_000) == 50)
    let past = rubberBanded(200, bounds: 0...100, dimension: 1_000)
    #expect(past > 100 && past < 200 && rubberBanded(1e9, bounds: 0...100, dimension: 1_000) < 1_100)
    let before = rubberBanded(-100, bounds: 0...100, dimension: 1_000)
    #expect(before < 0 && before > -100)
  }
}

private final class Calls: Sendable {
  let count = Atomic(0)
}

/// Every column's resting place matches the one-column policy asked column by column.
struct ScrollGestureMeasureTests {
  private struct Strip {
    var workspace: Workspace
    var windows: [Window]
    var viewport: Rect
    var settings: LayoutSettings
  }

  /// Mixed widths, stacks, an empty column, unknown windows and size limits; `variant` picks the rest.
  private func strip(_ count: Int, _ mode: CenterFocusedColumn, variant: Int) -> Strip {
    let widths: [ColumnWidth] = [.fraction(0.33), .fraction(0.8), .pixels(700), .fraction(1), .pixels(2_500), .fraction(0.1)]
    var columns = (0..<count).map { index -> Column in
      let first = UInt64(index * 3 + 1)
      let ids = index % 7 == 4 ? [] : index % 5 == 2 ? [wid(first), wid(first + 1), wid(first + 2)] : [wid(first)]
      return Column(
        windows: ids, focusedWindow: max(ids.count - 1, 0), width: widths[(index + variant) % widths.count],
        preMaximizedWidth: index % 4 == 3 ? .fraction(0.5) : nil, display: index % 10 == 7 ? .tabbed : nil)
    }
    if variant & 1 != 0 { columns[0].pin = .left }
    if variant & 2 != 0 { columns[count - 1].pin = .right }
    let floating = wid(10_000)
    let windows = columns.flatMap(\.windows).filter { $0.rawValue % 11 != 0 }.map {
      coreWindow($0.rawValue, minWidth: $0.rawValue % 13 == 0 ? 900 : nil, maxWidth: $0.rawValue % 17 == 0 ? 300 : nil)
    } + [coreWindow(floating.rawValue)]
    var workspace = makeWorkspace(columns, focused: variant % count, scroll: Double(variant % 4) * 0.4)
    workspace.floatingWindows = [floating]
    workspace.focusedLayer = variant % 3 == 0 ? .floating : .tiled
    if let window = columns[workspace.focusedColumn].windows.last {
      workspace.scrollFocus = [
        nil, ScrollFocus(windowID: window, centered: true), ScrollFocus(windowID: window, centered: false, pinned: true),
        ScrollFocus(windowID: window, centered: false, free: true),
        ScrollFocus(windowID: window, centered: false, heldOffset: 0.2),
      ][variant % 5]
    }
    var settings = variant % 4 < 2 ? zeroGaps : LayoutSettings()
    settings.centerFocusedColumn = mode
    settings.alwaysCenterSingleColumn = variant & 4 != 0
    let viewport = variant % 3 == 1 ? Rect(x: -1_080, y: 25, width: 1_080, height: 1_895)
      : Rect(x: 0, y: 30, width: 2_560, height: 1_410)
    return Strip(workspace: workspace, windows: windows, viewport: viewport, settings: settings)
  }

  private func expectSamePolicy(_ strip: Strip) {
    func target(_ workspace: Workspace) -> (offset: Double, focus: ScrollFocus?) {
      focusedColumnScrollTarget(
        workspace: workspace, viewport: strip.viewport, windows: strip.windows, settings: strip.settings)
    }
    let extents = strip.workspace.columns.indices.map { column in
      var candidate = strip.workspace
      candidate.focusedColumn = column
      candidate.focusedLayer = .tiled
      candidate.scrollFocus = nil
      let offsets = [-1e9, 1e9].map { start in
        candidate.scrollOffset = start
        return target(candidate).offset
      }
      return offsets.min()!...offsets.max()!
    }
    #expect(scrollGestureExtents(
      workspace: strip.workspace, viewport: strip.viewport, windows: strip.windows, settings: strip.settings) == extents)

    let rest = strip.workspace.targetScrollOffset, focused = strip.workspace.focusedColumn
    let pinned = Set(pinnedColumnIndices(strip.workspace.columns).values)
    var keyed: [Int: (offset: Double, focus: ScrollFocus?)] = [:]
    for path in [Array(stride(from: focused - 1, through: 0, by: -1)), Array(focused..<strip.workspace.columns.count)] {
      var stepped = strip.workspace
      stepped.focusedLayer = .tiled
      stepped.scrollOffset = rest
      for column in path where !pinned.contains(column) {
        stepped.focusedColumn = column
        let place = target(stepped)
        keyed[column] = place
        if column == focused { continue }
        stepped.scrollOffset = place.offset
        stepped.scrollFocus = place.focus
      }
    }
    let rests = ScrollGestureSnapRests(
      workspace: strip.workspace, viewport: strip.viewport, windows: strip.windows, settings: strip.settings, rest: rest)
    #expect((rests == nil) == keyed.isEmpty)
    for place in keyed.values {
      let snap = rests?.snap(current: place.offset, projected: place.offset)
      #expect(snap != nil && abs(snap!.offset - place.offset) < 1e-6)
      #expect(snap.map { $0.offset == keyed[$0.column]?.offset && $0.focus == keyed[$0.column]?.focus } == true)
    }
  }

  private static let modes = [CenterFocusedColumn.never, .always, .onOverflow]

  @Test(arguments: 0..<6)
  func `Gesture rests match the one-column policy up to sixty columns`(part: Int) {
    for count in stride(from: part + 1, through: 60, by: 6) {
      expectSamePolicy(strip(count, Self.modes[count / 6 % 3], variant: count * 7))
    }
  }

  @Test(arguments: modes, 1...4)
  func `Gesture rests match the one-column policy in every variant of a short strip`(mode: CenterFocusedColumn, count: Int) {
    for variant in 0..<60 { expectSamePolicy(strip(count, mode, variant: variant)) }
  }

  @Test(arguments: [1, 10, 60])
  func `A gesture computes the column widths once, however many columns there are`(count: Int) {
    let strip = strip(count, .onOverflow, variant: 0)
    func computations(_ body: () -> Void) -> Int {
      let calls = Calls()
      ColumnWidthProbe.$onCompute.withValue({ calls.count.add(1, ordering: .relaxed) }, operation: body)
      return calls.count.load(ordering: .relaxed)
    }
    #expect(computations {
      _ = scrollGestureExtents(
        workspace: strip.workspace, viewport: strip.viewport, windows: strip.windows, settings: strip.settings)
    } == 1)
    #expect(computations {
      _ = ScrollGestureSnapRests(
        workspace: strip.workspace, viewport: strip.viewport, windows: strip.windows, settings: strip.settings, rest: 0)
    } == 1)
  }
}
