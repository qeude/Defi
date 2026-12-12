import DefiCore
import DefiModel
import Testing

struct WindowLayoutTests {
  private let settings = LayoutSettings()
  private let wideViewport = Rect(x: 0, y: 0, width: 2_560, height: 1_400)

  @Test
  func `Intrinsic size window stays centered in tile`() {
    var ws = makeWorkspace()
    insertNewWindow(wid(1), width: .pixels(500), into: &ws, settings: settings)
    let w = coreWindow(1, appID: "Simulator", title: "iPhone", frame: Rect(x: 0, y: 0, width: 320, height: 640), intrinsicSize: true)
    let diff = computeLayout(workspace: ws, viewport: Rect(x: 0, y: 0, width: 1_000, height: 800), windows: [w], settings: settings)
    #expect(diff[0] == FrameAssignment(windowID: wid(1), frame: Rect(x: 8, y: 88, width: 312, height: 624)))
  }

  @Test
  func `Two half columns fit the screen even when the app rounds its width up`() {
    let windows = [1, 2 as UInt64].map {
      coreWindow($0, appID: "ghostty", frame: Rect(x: 0, y: 0, width: 1_272, height: 1_360), minWidth: 1_272)
    }
    let frames = computeLayout(workspace: makeWorkspace(fracCols(0.5, count: 2)), viewport: wideViewport, windows: windows, settings: settings).map(\.frame)
    #expect(frames.map(\.width) == [frames[0].width, frames[0].width])
    #expect(frames[1].x + frames[1].width <= 2_560 - Double(settings.outerRightGap))
  }

  @Test
  func `A window is asked for exactly its own minimum or maximum width, its gaps outside it`() {
    let windows = [
      coreWindow(1, appID: "a", frame: Rect(x: 0, y: 0, width: 1_500, height: 1_384), minWidth: 1_500),
      coreWindow(2, appID: "b", frame: Rect(x: 0, y: 0, width: 740, height: 1_384), maxWidth: 740),
      coreWindow(3, appID: "c", frame: Rect(x: 0, y: 0, width: 1_500, height: 1_384), minWidth: 1_500),
    ]
    let frames = computeLayout(workspace: makeWorkspace(fracCols(0.5, count: 3)), viewport: wideViewport, windows: windows, settings: settings).map(\.frame)
    #expect(frames == [
      Rect(x: 8, y: 8, width: 1_500, height: 1_384),
      Rect(x: 1_516, y: 8, width: 740, height: 1_384),
      Rect(x: 2_264, y: 8, width: 1_500, height: 1_384),
    ])
  }

  private func halfColumns(settled: [Int: Double]) -> [Rect] {
    let windows = [1, 2].map { i in
      let x = i == 1 ? 8.0 : 1_284.0
      return coreWindow(
        UInt64(i), frame: Rect(x: 0, y: 0, width: 1_268, height: 1_384),
        accepted: settled[i].map {
          TiledSizeAcceptance(requested: Rect(x: x, y: 8, width: 1_268, height: 1_384), accepted: Rect(x: x, y: 8, width: $0, height: 1_384))
        })
    }
    return computeLayout(workspace: makeWorkspace(fracCols(0.5, count: 2)), viewport: wideViewport, windows: windows, settings: settings).map(\.frame)
  }

  @Test(arguments: [
    ([1: 1_266], [Rect(x: 8, y: 8, width: 1_266, height: 1_384), Rect(x: 1_282, y: 8, width: 1_270, height: 1_384)]),
    ([2: 1_266], [Rect(x: 8, y: 8, width: 1_270, height: 1_384), Rect(x: 1_286, y: 8, width: 1_266, height: 1_384)]),
    ([1: 1_271], [Rect(x: 8, y: 8, width: 1_271, height: 1_384), Rect(x: 1_287, y: 8, width: 1_265, height: 1_384)]),
    ([1: 1_266, 2: 1_266], [Rect(x: 8, y: 8, width: 1_266, height: 1_384), Rect(x: 1_282, y: 8, width: 1_266, height: 1_384)]),
  ] as [([Int: Double], [Rect])])
  func `A column that snaps keeps its gaps and its neighbour absorbs the difference`(settled: [Int: Double], frames: [Rect]) {
    #expect(halfColumns(settled: settled) == frames)
  }

  @Test
  func `A neighbour that settled its own height does not absorb`() {
    let windows = [
      coreWindow(1, frame: Rect(x: 0, y: 0, width: 1_268, height: 1_384), accepted: TiledSizeAcceptance(
        requested: Rect(x: 8, y: 8, width: 1_268, height: 1_384), accepted: Rect(x: 8, y: 8, width: 1_266, height: 1_384))),
      coreWindow(2, frame: Rect(x: 0, y: 0, width: 1_268, height: 1_384), accepted: TiledSizeAcceptance(
        requested: Rect(x: 1_284, y: 8, width: 1_268, height: 1_384), accepted: Rect(x: 1_284, y: 8, width: 1_268, height: 1_380))),
    ]
    let frames = computeLayout(workspace: makeWorkspace(fracCols(0.5, count: 2)), viewport: wideViewport, windows: windows, settings: settings).map(\.frame)
    #expect(frames == [Rect(x: 8, y: 8, width: 1_266, height: 1_384), Rect(x: 1_282, y: 10, width: 1_268, height: 1_380)])
  }

  @Test
  func `Each viewport produces its own monitor sized layout`() {
    let noGaps = LayoutSettings(
      defaultColumnWidth: 0.8, innerHorizontalGap: 0, innerVerticalGap: 0,
      outerTopGap: 0, outerRightGap: 0, outerBottomGap: 0, outerLeftGap: 0)
    let ws = makeWorkspace(fracCols([0.8]))
    #expect(computeLayout(workspace: ws, viewport: Rect(x: 0, y: 0, width: 1_500, height: 900), settings: noGaps)[0].frame
      == Rect(x: 0, y: 0, width: 1_200, height: 900))
    #expect(computeLayout(workspace: ws, viewport: Rect(x: 1_500, y: 30, width: 2_560, height: 1_362), settings: noGaps)[0].frame
      == Rect(x: 1_500, y: 30, width: 2_048, height: 1_362))
  }

  @Test
  func `Accepted compact size shrinks its column and scroll extent`() {
    let ws = makeWorkspace(fracCols([0.44, 0.5, 0.5]), focused: 1)
    let compact = coreWindow(
      1, appID: "device-hub", title: "Devices", frame: Rect(x: 161.5, y: 311.5, width: 338, height: 748),
      minWidth: 196, maxWidth: 661, maxHeight: 1_371)
    var accepted = compact
    accepted.tiledSizeAcceptance = TiledSizeAcceptance(requested: Rect(x: 0, y: 0, width: 661, height: 1_371), accepted: compact.frame)
    let neighbor = coreWindow(2, appID: "neighbor", title: "Neighbor", frame: Rect(x: 0, y: 0, width: 1_280, height: 1_371))
    let last = coreWindow(3, appID: "last", title: "Last", frame: Rect(x: 0, y: 0, width: 1_280, height: 1_371))
    let vp = Rect(x: 0, y: 0, width: 2_560, height: 1_371)

    let compactLayout = computeLayout(workspace: ws, viewport: vp, windows: [accepted, neighbor, last], settings: zeroGaps)
    #expect(compactLayout[0].frame == Rect(x: 0, y: 311.5, width: 338, height: 748) && compactLayout[1].frame.x == 338)
    #expect(focusedColumnLeftScrollOffset(workspace: ws, viewport: vp, windows: [accepted, neighbor, last], settings: zeroGaps) == 338.0 / 2_560.0)

    let normalLayout = computeLayout(workspace: ws, viewport: vp, windows: [compact, neighbor, last], settings: zeroGaps)
    #expect(normalLayout[0].frame.width == 661 && normalLayout[1].frame.x == 661)
  }

  @Test(arguments: [(0.0, true), (4.0, false)])
  func `Accepted compact size survives only its own width request`(shift: Double, reused: Bool) {
    let gaps = LayoutSettings(innerHorizontalGap: 4, innerVerticalGap: 4, outerTopGap: 8, outerRightGap: 8, outerBottomGap: 8, outerLeftGap: 8)
    let frame = Rect(x: 0, y: 0, width: 385, height: 841)
    let device = coreWindow(
      1, appID: "com.apple.dt.Devices", title: "Simulator", frame: frame, maxHeight: 1_368,
      accepted: TiledSizeAcceptance(requested: Rect(x: 0, y: 0, width: 1_114.88 + shift, height: 1_352), accepted: frame))
    let others = [2, 3 as UInt64].map { coreWindow($0, appID: "other", title: "Other", frame: Rect(x: 0, y: 0, width: 1_280, height: 1_368)) }
    let ws = makeWorkspace([
      Column(window: wid(2), width: .fraction(0.5)), Column(window: wid(1), width: .fraction(0.44)), Column(window: wid(3), width: .fraction(0.5)),
    ], focused: 1)
    let frames = computeLayout(workspace: ws, viewport: Rect(x: 0, y: 0, width: 2_560, height: 1_368), windows: [others[0], device, others[1]], settings: gaps)
    #expect((frames.first { $0.windowID == wid(1) }!.frame.width == 385) == reused)
  }

  @Test
  func `Unbounded window ignores a stale accepted compact size`() {
    let ws = makeWorkspace([Column(window: wid(1), width: .pixels(500)), Column(window: wid(2), width: .pixels(500))])
    let frame = Rect(x: 0, y: 0, width: 600, height: 738)
    let clamped = coreWindow(
      1, appID: "clamped", title: "Clamped", frame: frame,
      accepted: TiledSizeAcceptance(requested: Rect(x: 0, y: 0, width: 500, height: 800), accepted: frame))
    let neighbor = coreWindow(2, appID: "neighbor", title: "Neighbor", frame: Rect(x: 0, y: 0, width: 500, height: 800))
    let frames = computeLayout(workspace: ws, viewport: Rect(x: 0, y: 0, width: 1_200, height: 800), windows: [clamped, neighbor], settings: zeroGaps)
    #expect(frames[0].frame == Rect(x: 0, y: 0, width: 500, height: 800) && frames[1].frame.x == 500)
  }
}
