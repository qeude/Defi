import DefiCore
import DefiModel
import Testing

struct ParkingTests {
  private struct Display {
    let frame: Rect
    let visible: Rect
  }

  private let window = Rect(x: 300, y: 40, width: 1_200, height: 900)
  private let external = Display(
    frame: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
    visible: Rect(x: 0, y: 30, width: 2_560, height: 1_367))
  private let builtInRight = Display(
    frame: Rect(x: 2_560, y: 0, width: 1_512, height: 982),
    visible: Rect(x: 2_560, y: 33, width: 1_512, height: 949))
  private let builtInStaircase = Display(
    frame: Rect(x: 2_560, y: -982, width: 1_512, height: 982),
    visible: Rect(x: 2_560, y: -949, width: 1_512, height: 949))

  private func park(_ frame: Rect, on display: Display, among others: [Display]) -> Rect {
    parkedFrame(frame, display: display.frame, visibleFrame: display.visible,
      otherDisplays: others.map(\.frame))
  }

  static let externalFrame = Rect(x: 0, y: 0, width: 2_560, height: 1_440)
  static let externalVisible = Rect(x: 0, y: 30, width: 2_560, height: 1_367)
  static let rightFrame = Rect(x: 2_560, y: 0, width: 1_512, height: 982)
  static let rightVisible = Rect(x: 2_560, y: 33, width: 1_512, height: 949)
  static let stairFrame = Rect(x: 2_560, y: -982, width: 1_512, height: 982)
  static let stairVisible = Rect(x: 2_560, y: -949, width: 1_512, height: 949)
  static let sideFrame = Rect(x: 2_560, y: 390, width: 1_512, height: 982)
  static let sideVisible = Rect(x: 2_560, y: 423, width: 1_512, height: 949)

  // display, visible frame, other displays -> parked origin of a 1200 x 900 window
  @Test(arguments: [
    // a single display parks at the side edge nearest the window, at its height
    (externalFrame, externalVisible, [], -1_199.0, 40.0),
    (externalFrame, externalVisible, [rightFrame], -1_199, 40),
    // the near edge touches the other display, so the far edge takes it
    (rightFrame, rightVisible, [externalFrame], 4_071, 40),
    // the staircase keeps each display on a free side edge, inside its own rows
    (externalFrame, externalVisible, [stairFrame], -1_199, 40),
    (stairFrame, stairVisible, [externalFrame], 4_071, -32),
    // the measured side-by-side arrangement parks where macOS keeps the windows
    (externalFrame, externalVisible, [sideFrame], -1_199, 40),
    (sideFrame, sideVisible, [externalFrame], 4_071, 423),
    (externalFrame, externalVisible, [Rect(x: 0, y: 1_440, width: 1_512, height: 982)], -1_199, 40),
    // macOS keeps a window clear of a side Dock, so the edge away from it takes it
    (externalFrame, Rect(x: 46, y: 30, width: 2_514, height: 1_367), [], 2_559, 40),
    // when the far edge touches another display, the Dock edge still beats the bottom edge
    (externalFrame, Rect(x: 46, y: 30, width: 2_514, height: 1_367), [Rect(x: 2_560, y: 0, width: 2_560, height: 1_440)],
      -1_199, 40),
    (externalFrame, Rect(x: 0, y: 30, width: 2_514, height: 1_367), [Rect(x: -2_560, y: 0, width: 2_560, height: 1_440)],
      2_559, 40),
    // a corner wholly below a shorter neighbour is free, so it beats the Dock edge
    (externalFrame, Rect(x: 46, y: 30, width: 2_514, height: 1_367), [rightFrame], 2_559, 1_365),
    // a display below the far edge, clear of the window's rows, leaves that edge free
    (externalFrame, Rect(x: 0, y: 30, width: 2_514, height: 1_367), [Rect(x: -1_512, y: 1_440, width: 1_512, height: 982)],
      -1_199, 40),
  ] as [(Rect, Rect, [Rect], Double, Double)])
  func `Each display parks at a free side edge`(display: Rect, visible: Rect, others: [Rect], x: Double,
    y: Double) {
    #expect(parkedFrame(window, display: display, visibleFrame: visible, otherDisplays: others)
      == Rect(x: x, y: y, width: 1_200, height: 900))
  }

  // display, visible frame, other displays, window x -> parked origin with `inCorners`
  @Test(arguments: [
    // the bottom corner nearest the window, with a title bar's height above the visible bottom
    (externalFrame, externalVisible, [], 300.0, -1_199.0, 1_365.0),
    (externalFrame, externalVisible, [], 2_000, 2_559, 1_365),
    // the near corner touches the other display, so the far one takes it
    (rightFrame, rightVisible, [externalFrame], 2_600, 4_071, 950),
    // both bottom corners would show on a display below, so the side edge takes it as before
    (externalFrame, externalVisible, [Rect(x: -1_280, y: 1_440, width: 5_120, height: 982)], 300, -1_199, 40),
    // a corner away from a side Dock comes first
    (externalFrame, Rect(x: 46, y: 30, width: 2_514, height: 1_367), [], 300, 2_559, 1_365),
  ] as [(Rect, Rect, [Rect], Double, Double, Double)])
  func `Parking in corners takes a free bottom corner first`(display: Rect, visible: Rect, others: [Rect],
    windowX: Double, x: Double, y: Double) {
    let frame = Rect(x: windowX, y: 40, width: 1_200, height: 900)
    #expect(parkedFrame(frame, display: display, visibleFrame: visible, otherDisplays: others, inCorners: true)
      == Rect(x: x, y: y, width: 1_200, height: 900))
  }

  @Test
  func `A window on the right half parks at the right edge`() {
    #expect(park(Rect(x: 2_000, y: 40, width: 1_200, height: 900), on: external, among: [])
      == Rect(x: 2_559, y: 40, width: 1_200, height: 900))
  }

  @Test
  func `A free corner beats the edge under a side Dock`() {
    // Measured: the staircase puts the second display below-left and moves the Dock to the right.
    let main = Display(frame: Rect(x: 0, y: 0, width: 1_024, height: 768), visible: Rect(x: 0, y: 30, width: 978, height: 738))
    let below = Rect(x: -1_280, y: 768, width: 1_280, height: 800)
    #expect(park(Rect(x: 169, y: 114, width: 640, height: 714), on: main, among: [Display(frame: below, visible: below)])
      == Rect(x: -639, y: 30, width: 640, height: 714))
  }

  // The maintainer's L3 centered under a wider Mono4K: the side edges lie under the Mono4K's
  // width but wholly below its rows.
  @Test(arguments: [(642.0, -316.0), (1_601, 2_559)])
  func `A display centered under a wider one parks at its side edges`(windowX: Double, x: Double) {
    let lower = Rect(x: 640, y: 1_800, width: 1_920, height: 860)
    let upper = Rect(x: 0, y: 0, width: 3_200, height: 1_800)
    #expect(park(Rect(x: windowX, y: 1_802, width: 957, height: 856),
      on: Display(frame: lower, visible: lower), among: [Display(frame: upper, visible: upper)])
      == Rect(x: x, y: 1_802, width: 957, height: 856))
  }

  @Test
  func `A built-in on the left is isolated into the same staircase`() throws {
    let externalID = MonitorID(rawValue: 1), builtInID = MonitorID(rawValue: 2)
    let technical = isolatedDisplayArrangement([
      externalID: external.frame,
      builtInID: Rect(x: -1_512, y: 323, width: 1_512, height: 982),
    ], primary: externalID)
    #expect(technical == [externalID: external.frame, builtInID: builtInStaircase.frame],
      "so it parks like the staircase rows of the corner table")
  }

  @Test
  func `A boxed in display takes the candidate with the least overlap`() {
    func square(_ x: Double, _ y: Double) -> Display {
      let frame = Rect(x: x, y: y, width: 1_000, height: 1_000)
      return Display(frame: frame, visible: frame)
    }
    let neighbors = [
      square(0, 1_000), square(2_000, 1_000), square(1_000, 0),
      square(1_000, 2_000), square(2_000, 2_000),
    ]
    #expect(park(Rect(x: 0, y: 0, width: 500, height: 400),
      on: square(1_000, 1_000), among: neighbors)
      == Rect(x: 1_000, y: 1_968, width: 500, height: 400))
  }

  @Test
  func `Parked columns keep one place whatever the scroll offset`() {
    let id = WindowID(rawValue: 1)
    let parked = [-5_000.0, -1_200, 2_560, 9_000].map { x in
      continuousStripFramesForActiveWorkspace(
        [FrameAssignment(windowID: id, frame: Rect(x: x, y: 40, width: 1_200, height: 900))],
        viewport: external.visible,
        park: { park($0.frame, on: external, among: [builtInRight]) }
      ).frames[0].frame
    }
    #expect(parked == Array(
      repeating: Rect(x: -1_199, y: 40, width: 1_200, height: 900), count: 4))
  }

  @Test(arguments: [0.0, 1.0, 1.5])
  func `Columns showing more than a sliver stay in the strip`(overlap: Double) {
    let id = WindowID(rawValue: 1)
    let frame = Rect(x: -1_200 + overlap, y: 40, width: 1_200, height: 900)
    let plan = continuousStripFramesForActiveWorkspace(
      [FrameAssignment(windowID: id, frame: frame)],
      viewport: external.frame, park: { park($0.frame, on: external, among: []) }
    )
    #expect(plan.frames[0].frame == (overlap > 1
      ? frame : Rect(x: -1_199, y: 40, width: 1_200, height: 900)))
    #expect(plan.parkedWindowIDs == (overlap > 1 ? [] : [id]))
  }

  @Test
  func `Hidden windows park even in full view, a pinned one too`() {
    let ids = [WindowID(rawValue: 1), WindowID(rawValue: 2)]
    let frame = Rect(x: 100, y: 40, width: 1_200, height: 900)
    let plan = continuousStripFramesForActiveWorkspace(
      ids.map { FrameAssignment(windowID: $0, frame: frame) },
      viewport: external.frame, pinned: Set(ids), hidden: [ids[1]],
      park: { park($0.frame, on: external, among: []) }
    )
    #expect(plan.parkedWindowIDs == [ids[1]])
    #expect(plan.frames[0].frame == frame)
  }
}
