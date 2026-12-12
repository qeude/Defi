import DefiCore
import DefiModel
import Testing

struct StackConstraintsTests {
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 1_000)

  private func win(_ value: UInt64, minH: Double? = nil, maxH: Double? = nil) -> Window {
    coreWindow(value, appID: "test", title: "Window \(value)", minHeight: minH, maxHeight: maxH)
  }

  private func stack(_ values: [UInt64], focused: Int = 0) -> Column {
    Column(windows: values.map(wid), focusedWindow: focused, width: .fraction(0.5))
  }

  private func heights(_ values: [UInt64], windows: [Window] = [], settings: LayoutSettings = zeroGaps, viewport: Rect? = nil) -> [Double] {
    computeLayout(workspace: makeWorkspace([stack(values)]), viewport: viewport ?? self.viewport, windows: windows, settings: settings).map(\.frame.height)
  }

  @Test
  func `Unconstrained stacks, proportions, shares, and min/max bounds`() {
    #expect(heights([1, 2]) == [500, 500])
    #expect(heights([1, 2, 3], viewport: Rect(x: 0, y: 0, width: 1_000, height: 900)) == [300, 300, 300])
    #expect(heights([1, 2, 3, 4]) == [250, 250, 250, 250])

    func layout(_ proportions: [WindowID: Double], windows: [Window] = []) -> [Double] {
      var col = stack([1, 2, 3]); col.windowHeights = proportions
      return computeLayout(workspace: makeWorkspace([col]), viewport: viewport, windows: windows, settings: zeroGaps).map(\.frame.height)
    }
    #expect(layout([wid(1): 0.5, wid(2): 0.25, wid(3): 0.25]) == [500, 250, 250])
    #expect(layout([wid(1): 2, wid(2): 1]).map { $0.rounded() } == [444, 222, 333])
    #expect(layout([wid(1): 0.6, wid(2): 0.2, wid(3): 0.2], windows: [win(2, minH: 400)]) == [450, 400, 150])

    let even = [0.25, 0.25, 0.5]
    func permille(_ shares: [Double]) -> [Double] { shares.map { ($0 * 1_000).rounded() } }
    #expect(permille(stackShares(even, setting: 0, to: 0.5)) == [500, 173, 327])
    #expect(permille(stackShares(even, setting: 0, to: 0.4, absorber: 1)) == [400, 100, 500])
    #expect(permille(stackShares(even, setting: 0, to: 1, absorber: 1)) == [450, 50, 500])
    #expect(permille(stackShares(even, setting: 2, to: 1)) == [50, 50, 900])
    #expect(permille(stackShares(stackShares([1, 1, 1], setting: 1, to: 0.05), setting: 0, to: 0.9)) == [900, 50, 50])

    #expect(heights([1, 2, 3], windows: [win(2, minH: 500)]) == [250, 500, 250])
    #expect(heights([1, 2], windows: [win(1, maxH: 300)]) == [300, 700])
  }

  @Test
  func `Gaps, all-capped centering, infeasible slots, and oversized single window`() {
    let gapped = computeLayout(
      workspace: makeWorkspace([stack([1, 2, 3])]), viewport: Rect(x: 0, y: 0, width: 1_000, height: 900),
      windows: [win(2, minH: 500)], settings: LayoutSettings()).map(\.frame)
    #expect(gapped == [Rect(x: 8, y: 8, width: 488, height: 184), Rect(x: 8, y: 200, width: 488, height: 500), Rect(x: 8, y: 708, width: 488, height: 184)])

    let capped = computeLayout(
      workspace: makeWorkspace([stack([1, 2])]), viewport: viewport,
      windows: [win(1, maxH: 300), win(2, maxH: 300)], settings: zeroGaps).map(\.frame)
    #expect(capped.map(\.y) == [100, 600] && capped.map(\.height) == [300, 300])

    let infeasible = computeLayout(
      workspace: makeWorkspace([stack([1, 2])]), viewport: Rect(x: 0, y: 0, width: 1_000, height: 500),
      windows: [win(1, minH: 600), win(2, minH: 400)], settings: zeroGaps).map(\.frame)
    #expect(infeasible.map(\.y) == [0, 300] && infeasible.map(\.height) == [600, 400])

    let single = computeLayout(
      workspace: makeWorkspace([stack([1])]), viewport: viewport, windows: [win(1, minH: 1_200)], settings: LayoutSettings()).map(\.frame)
    #expect(single.map(\.y) == [8] && single.map(\.height) == [1_200])

    let clampedGap = computeLayout(
      workspace: makeWorkspace([stack([1, 2])]), viewport: viewport, windows: [win(1, maxH: 100)],
      settings: LayoutSettings(innerVerticalGap: 0, outerTopGap: 200, outerBottomGap: 0)).map(\.frame)
    #expect(clampedGap[0].height == 100)
  }

  @Test
  func `Stack fit checks minimums and single oversized windows`() {
    let windows = [wid(1): win(1, minH: 500), wid(2): win(2, minH: 600), wid(3): win(3)]
    #expect(stackFit([wid(1), wid(3)], windowsByID: windows, viewport: viewport, settings: zeroGaps) == .fits)
    let rej = StackRejection(requiredHeight: 1_100, availableHeight: 1_000)
    #expect(stackFit([wid(1), wid(2)], windowsByID: windows, viewport: viewport, settings: zeroGaps) == .rejected(rej))
    #expect(rej.description == "stack needs 1100pt but only 1000pt is available")

    let huge = [wid(1): win(1, minH: 5_000)]
    #expect(stackFit([wid(1)], windowsByID: huge, viewport: viewport, settings: zeroGaps) == .fits)
    #expect(heights([1], windows: Array(huge.values)) == [5_000])
  }

  @Test(arguments: [([450, 450], 924), ([880, nil], 964)] as [([Double?], Double)])
  func `Stack fit reserves gaps and the managed minimum height`(minimums: [Double?], required: Double) {
    let windows = [wid(1): win(1, minH: minimums[0]), wid(2): win(2, minH: minimums[1])]
    #expect(stackFit([wid(1), wid(2)], windowsByID: windows, viewport: Rect(x: 0, y: 0, width: 1_000, height: 900), settings: LayoutSettings())
      == .rejected(StackRejection(requiredHeight: required, availableHeight: 900)))
  }

  private func shrunkWorkspace(columns: [Column], focused: Int = 0, scroll: Double = 0) -> (Workspace, [WindowID: Window]) {
    let windows = Dictionary(uniqueKeysWithValues: (1...9 as ClosedRange<UInt64>).map {
      let w = win($0, minH: $0 <= 5 ? 400 : nil); return (w.id, w)
    })
    return (makeWorkspace(columns, focused: focused, scroll: scroll), windows)
  }

  @Test
  func `Separate infeasible stacks splits, anchors scroll, is idempotent, and diagnoses oversized`() {
    var (ws1, wins) = shrunkWorkspace(columns: [stack([1, 2, 3], focused: 2)])
    #expect(separateInfeasibleStacks(in: &ws1, viewport: viewport, windowsByID: wins, settings: zeroGaps))
    #expect(ws1.columns.map(\.windows) == [[wid(1), wid(2)], [wid(3)]] && ws1.columns.map(\.focusedWindow) == [1, 0])
    #expect(ws1.columns.map(\.width) == [.fraction(0.5), .fraction(0.5)] && ws1.focusedColumn == 1 && ws1.scrollOffset == 0)

    var (ws5, _) = shrunkWorkspace(columns: [stack([1, 2, 3, 4, 5])])
    separateInfeasibleStacks(in: &ws5, viewport: viewport, windowsByID: wins, settings: zeroGaps)
    #expect(ws5.columns.map(\.windows) == [[wid(1), wid(2)], [wid(3), wid(4)], [wid(5)]] && ws5.focusedColumn == 0)

    var (wsAnchor, _) = shrunkWorkspace(columns: [stack([1, 2, 3]), stack([6])], focused: 1, scroll: 0.5)
    separateInfeasibleStacks(in: &wsAnchor, viewport: viewport, windowsByID: wins, settings: zeroGaps)
    #expect(wsAnchor.columns.map(\.windows) == [[wid(1), wid(2)], [wid(3)], [wid(6)]])
    #expect(wsAnchor.focusedColumn == 2 && wsAnchor.scrollOffset == 1 && wsAnchor.targetScrollOffset == 1)

    let separated = ws1
    #expect(!separateInfeasibleStacks(in: &ws1, viewport: viewport, windowsByID: wins, settings: zeroGaps) && ws1 == separated)
    let tall = Rect(x: 0, y: 0, width: 1_000, height: 1_800)
    #expect(!separateInfeasibleStacks(in: &ws1, viewport: tall, windowsByID: wins, settings: zeroGaps))
    #expect(ws1.columns.map(\.windows) == [[wid(1), wid(2)], [wid(3)]])
    #expect(computeLayout(workspace: ws1, viewport: tall, windows: Array(wins.values), settings: zeroGaps).prefix(2).map(\.frame.height) == [900, 900])

    var (wsOver, winsOver) = shrunkWorkspace(columns: [stack([1]), stack([2, 3])])
    winsOver[wid(1)]?.minimumTiledHeight = 5_000
    let beforeOver = wsOver
    #expect(!separateInfeasibleStacks(in: &wsOver, viewport: viewport, windowsByID: winsOver, settings: zeroGaps) && wsOver == beforeOver)
    #expect(oversizedStackWindowIDs(in: wsOver, windowsByID: winsOver, viewport: viewport, settings: zeroGaps) == [wid(1)])

    var (wsExcl, _) = shrunkWorkspace(columns: [stack([1, 2, 3])])
    #expect(!separateInfeasibleStacks(in: &wsExcl, viewport: viewport, windowsByID: wins, settings: zeroGaps, excludingWindowIDs: [wid(2)]))
    #expect(wsExcl.columns.map(\.windows) == [[wid(1), wid(2), wid(3)]])

    let tight = [wid(1): win(1, minH: 450), wid(2): win(2, minH: 450), wid(3): win(3)]
    #expect(heights([1, 2, 3], windows: Array(tight.values)) == [450, 450, 100])
    var wsTight = makeWorkspace([stack([1, 2, 3])])
    #expect(separateInfeasibleStacks(in: &wsTight, viewport: Rect(x: 0, y: 0, width: 1_000, height: 950), windowsByID: tight, settings: zeroGaps))
    #expect(wsTight.columns.map(\.windows) == [[wid(1), wid(2)], [wid(3)]])
  }
}
