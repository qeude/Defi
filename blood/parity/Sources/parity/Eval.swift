import CDefi
import DefiCore
import DefiModel
import Foundation

/// Packs a case the way `eval.blood` reads it, and a Swift result the way it writes one.
struct Numbers {
  var out: [Double] = []
  mutating func add(_ v: Double...) { out += v }
  mutating func add(_ v: Int) { out.append(Double(v)) }
  mutating func add(_ v: Bool) { out.append(v ? 1 : 0) }
  mutating func add(_ v: Double?) { out.append(v ?? .nan) }
  mutating func add(_ v: WindowID) { out.append(Double(v.rawValue)) }
  mutating func add(_ v: WindowID?) { out.append(v.map { Double($0.rawValue) } ?? .nan) }
  mutating func add(_ v: Rect) { out += numbers(v) }
  mutating func add(ids: [WindowID]) { add(ids.count); for id in ids { add(id) } }
  mutating func add(_ d: Direction) { add(directions.firstIndex(of: d)!) }
  mutating func add(_ w: ColumnWidth) {
    switch w {
    case .fraction(let f): add(0, f)
    case .pixels(let p): add(1, p)
    }
  }
  mutating func add(_ pin: ColumnPin?) { add(pin == .left ? 1 : pin == .right ? 2 : 0) }
  mutating func gaps(_ s: LayoutSettings) {
    add(s.innerHorizontalGap, s.innerVerticalGap, s.outerTopGap, s.outerRightGap, s.outerBottomGap, s.outerLeftGap)
  }
  mutating func add(_ s: LayoutSettings) {
    gaps(s)
    add(s.defaultColumnWidth, s.centerFocusedColumn == .never ? 0 : s.centerFocusedColumn == .always ? 1 : 2)
    add(s.alwaysCenterSingleColumn)
    add(s.defaultColumnDisplay == .tabbed)
  }
  mutating func screen(_ viewport: Rect, _ windows: [Window], _ settings: LayoutSettings) {
    add(viewport)
    add(settings)
    add(windows.count)
    let none = Rect(x: 0, y: 0, width: 0, height: 0)
    for w in windows {
      add(w.id); add(w.frame); add(w.intrinsicSize)
      add(w.minimumTiledWidth); add(w.maximumTiledWidth); add(w.minimumTiledHeight); add(w.maximumTiledHeight)
      add(w.tiledSizeAcceptance != nil)
      add(w.tiledSizeAcceptance?.requested ?? none); add(w.tiledSizeAcceptance?.accepted ?? none)
    }
  }
  mutating func add(_ focus: ScrollFocus?) {
    add(focus != nil)
    guard let focus else { return }
    add(focus.windowID); add(focus.centered); add(focus.pinned == true); add(focus.free == true); add(focus.heldOffset)
  }
  /// `reading` writes the old width even without one, which the reader expects.
  mutating func add(_ w: Workspace, reading: Bool) {
    if reading { add(Double(w.id.rawValue)!); add(w.name != nil) }
    add(w.columns.count)
    for c in w.columns {
      add(c.windows.count)
      for id in c.windows { add(id); add(c.windowHeights?[id]) }
      add(c.focusedWindow)
      add(c.width)
      add(c.preMaximizedWidth != nil)
      if let old = c.preMaximizedWidth { add(old) } else if reading { add(ColumnWidth.fraction(0)) }
      add(c.pin)
      add(c.isTabbed)
    }
    add(ids: w.floatingWindows)
    add(w.focusedFloatingWindow)
    add(w.focusedLayer == .floating)
    add(w.focusedColumn)
    add(w.scrollOffset, w.targetScrollOffset)
    add(w.scrollFocus)
    add(ids: w.scratchpadWindows ?? [])
  }
}

let directions: [Direction] = [.left, .right, .up, .down, .next, .previous, .first, .last]

nonisolated(unsafe) var output = [Double](repeating: 0, count: 65_536)

@MainActor func compare(_ what: @autoclosure () -> String, _ input: Numbers, _ expected: Numbers) {
  let count = Int(defi_eval(input.out, input.out.count, &output, output.count))
  if count == 0, !expected.out.isEmpty { trapped(what()) }
  let got = output[..<count]
  // Bit for bit, but for the sign of zero and the kind of NaN, which nothing reads.
  let same = count == expected.out.count && zip(got, expected.out).allSatisfy { $0 == $1 || ($0.isNaN && $1.isNaN) }
  guard !same else { return }
  let at = zip(got, expected.out).enumerated().first { !($1.0 == $1.1 || ($1.0.isNaN && $1.1.isNaN)) }?.offset ?? -1
  fail("\(what()) differs at \(at)\nswift: \(expected.out)\nblood: \(Array(got))\ninput: \(input.out)")
}

extension Random {
  mutating func pick<T>(_ from: [T]) -> T { from.randomElement(using: &self)! }
  mutating func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
  mutating func real(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &self) }
  mutating func maybe(_ p: Double, _ range: ClosedRange<Double>) -> Double? { chance(p) ? real(range) : nil }
  mutating func width() -> ColumnWidth {
    chance(0.75) ? .fraction(pick([0.05, 0.25, 0.33, 0.5, 0.66, 0.8, 1])) : .pixels(points(60...2_500))
  }
}

/// One workspace put through a series of edits, compared after each.
@MainActor func checkEdits(_ random: inout Random, seed: Int) {
  let start = LayoutCase(&random)
  var settings = start.settings
  settings.defaultColumnWidth = random.pick([0.33, 0.5, 0.8, 1])
  settings.centerFocusedColumn = random.pick([.never, .never, .always, .onOverflow])
  settings.alwaysCenterSingleColumn = random.chance(0.3)
  settings.defaultColumnDisplay = random.chance(0.2) ? .tabbed : .normal
  let viewport = start.viewport
  var windows = start.windows
  var w = start.workspace
  if !w.columns.isEmpty { w.focusedColumn = random.int(0...w.columns.count - 1) }
  for i in w.columns.indices { w.columns[i].focusedWindow = random.int(0...w.columns[i].windows.count - 1) }
  var next: UInt64 = 1_000
  func fresh() -> WindowID { defer { next += 1 }; return WindowID(rawValue: next) }
  w.targetScrollOffset = random.chance(0.6) ? w.scrollOffset : random.real(-0.5...3)
  for _ in 0..<(random.chance(0.3) ? random.int(1...3) : 0) { w.floatingWindows.append(fresh()) }
  if !w.floatingWindows.isEmpty {
    w.focusedFloatingWindow = random.int(0...w.floatingWindows.count - 1)
    w.focusedLayer = random.chance(0.5) ? .floating : .tiled
  }
  if random.chance(0.1) { w.scratchpadWindows = [fresh()] }
  if random.chance(0.7), let any = w.columns.flatMap(\.windows).randomElement(using: &random) {
    w.scrollFocus = ScrollFocus(
      windowID: random.chance(0.6) ? (w.focusedTiledWindowID ?? any) : any, centered: random.chance(0.4),
      pinned: random.chance(0.2) ? true : nil, free: random.chance(0.2) ? true : nil,
      heldOffset: random.maybe(0.2, -0.5...2))
  }

  for step in 0..<12 {
    let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
    readWorkspace(w, viewport, windows, settings, &random, "seed \(seed) step \(step) read")
    let op = random.int(0...16)
    var input = Numbers()
    input.add(0.0); input.add(op)
    input.screen(viewport, windows, settings)
    input.add(w, reading: true)
    let before = w
    var status = 0.0
    let direction = random.pick(directions)
    func attempt(_ body: () throws -> Void) {
      do { try body() } catch let e as LayoutError {
        status = e == .emptyWorkspace ? 1 : e == .unsupportedDirection ? 2 : 3
      } catch { status = 4 }
    }
    let fit = random.chance(0.6)
    let stackFits: ([WindowID]) -> StackFit = { ids in
      fit ? stackFit(ids, windowsByID: byID, viewport: viewport, settings: settings) : .fits
    }
    let column = w.columns.indices.contains(w.focusedColumn) ? w.focusedColumn : nil
    let lower = random.maybe(0.3, 0.05...0.7), upper = random.maybe(0.3, 0.3...1.2)
    switch op {
    case 0:
      let id = fresh(), width = random.width(), focus = random.chance(0.7)
      input.add(id); input.add(width); input.add(focus)
      insertNewWindow(id, width: width, into: &w, settings: settings, focusInsertedWindow: focus)
      if random.chance(0.8) {
        var window = Window(id: id, appID: "app", title: "", frame: random.rect(0...900, 0...900, 0...900, 0...900))
        if random.chance(0.4) { window.minimumTiledHeight = random.points(100...900) }
        if random.chance(0.4) { window.minimumTiledWidth = random.points(100...1_500) }
        windows.append(window)
      }
    case 1:
      input.add(direction)
      attempt { try focusColumn(direction, in: &w, viewport: viewport, windows: windows, settings: settings) }
      // Settling where it went, as the animation would.
      if random.chance(0.7), status == 0 { cover("focus moved the strip", w.targetScrollOffset != before.targetScrollOffset) }
    case 2:
      input.add(direction)
      attempt { try moveFocusedWindow(direction, in: &w, settings: settings) }
    case 3:
      input.add(direction)
      attempt { try focusWindow(direction, in: &w) }
    case 4:
      let all = w.columns.flatMap(\.windows) + w.floatingWindows + (w.scratchpadWindows ?? [])
      let id = random.chance(0.05) ? WindowID(rawValue: 9_999) : all.randomElement(using: &random) ?? WindowID(rawValue: 9_999)
      input.add(id)
      if !removeWindow(id, from: &w, settings: settings, viewport: viewport, windowsByID: byID) { status = 9 }
    case 5:
      let presets = random.pick([[0.33, 0.5, 0.66, 0.8], [0.5, 1], [0.8, 0.25, 0.5], [], [0.4]]), strip = random.maybe(0.7, 300...3_000)
      input.add(direction); input.add(lower); input.add(upper); input.add(strip)
      input.add(presets.count); input.out += presets
      if let column {
        cycleWidth(of: &w.columns[column], direction: direction, presets: presets, minimumFraction: lower, maximumFraction: upper, viewportWidth: strip)
        cover("width cycled", w != before)
      }
    case 6:
      let size: ColumnWidth = random.chance(0.5) ? .fraction(random.real(-0.6...1.2)) : .pixels(random.points(-900...2_000))
      let adjusts = random.chance(0.5), strip = random.chance(0.03) ? 0 : random.points(300...3_000), gaps = random.points(0...40)
      input.add(adjusts); input.add(size); input.add(strip, gaps); input.add(lower); input.add(upper)
      if let column {
        let bound = setWidth(of: &w.columns[column], adjusts ? .adjust(size) : .set(size), stripWidth: strip, gaps: gaps, minimumFraction: lower, maximumFraction: upper)
        status = bound == .lower ? 5 : bound == .upper ? 6 : 0
      }
    case 7:
      if let column { maximizeColumn(&w.columns[column], defaultWidth: settings.defaultColumnWidth) }
    case 8:
      input.add(direction); input.add(fit)
      attempt { try joinFocusedWindow(direction, in: &w, settings: settings, stackFit: stackFits) }
      cover("joined", w != before)
    case 9:
      input.add(direction)
      attempt { try unjoinFocusedWindow(toward: direction, in: &w, settings: settings) }
      cover("unjoined", w != before)
    case 10:
      input.add(direction); input.add(fit)
      attempt { try consumeOrExpelFocusedWindow(direction, in: &w, settings: settings, stackFit: stackFits) }
    case 11:
      input.add(direction); input.add(fit)
      attempt { try swapFocusedWindow(direction, in: &w, settings: settings, stackFit: stackFits) }
      cover("swapped", w != before)
    case 12:
      let edge: ColumnPin = random.chance(0.5) ? .left : .right
      input.add(edge)
      attempt { try togglePinnedColumn(edge, in: &w, viewport: viewport, windows: windows, settings: settings) }
      cover("pin toggled", w != before)
    case 13:
      let edge: ColumnPin = random.chance(0.5) ? .left : .right, again = random.chance(0.7)
      input.add(edge); input.add(again)
      if let taken = removePinnedColumn(edge, from: &w) {
        status = 7
        if again { insertPinnedColumn(taken, into: &w, settings: settings) }
      }
    case 14:
      normalizeColumnPins(&w)
    case 15:
      // Settling pins first, as the runtime does before any resize.
      let pins = pinnedColumnIndices(w.columns)
      guard let at = pins.values.sorted().randomElement(using: &random) else { continue }
      let size = random.width()
      input.add(at); input.add(size)
      w.columns[at].width = size
      followPinnedColumnResize(from: before, in: &w, viewport: viewport, windowsByID: byID, settings: settings)
      cover("pin resize followed", w.scrollOffset != before.scrollOffset)
    default:
      let excluded = random.chance(0.2) ? Array(w.columns.flatMap(\.windows).prefix(1)) : []
      input.add(ids: excluded)
      if separateInfeasibleStacks(in: &w, viewport: viewport, windowsByID: byID, settings: settings, excludingWindowIDs: Set(excluded)) { status = 8 }
      cover("stack separated", status == 8)
    }
    // Swift leaves the shares of the windows a separation moved out in both columns, where a later join
    // revives them; every other way out forgets them. Blood always forgets them.
    if op == 16 {
      for i in w.columns.indices {
        let ids = w.columns[i].windows
        w.columns[i].windowHeights = w.columns[i].windowHeights?.filter { ids.contains($0.key) }
      }
    }
    var expected = Numbers()
    expected.add(status)
    expected.add(w, reading: false)
    compare("seed \(seed) step \(step) edit \(op) \(direction)", input, expected)
    cover("stack refused", status == 4)
    if random.chance(0.5) { w.scrollOffset = w.targetScrollOffset }
    if random.chance(0.4) {
      w.scrollFocus = focusedColumnScrollTarget(workspace: w, viewport: viewport, windows: windows, settings: settings).focus
    }
    if random.chance(0.1), let c = w.columns.indices.randomElement(using: &random), let id = w.columns[c].windows.first {
      w.columns[c].windowHeights = [id: random.real(0.1...1)]
    }
  }
}

@MainActor func readWorkspace(
  _ w: Workspace, _ viewport: Rect, _ windows: [Window], _ settings: LayoutSettings, _ random: inout Random, _ what: String
) {
  let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
  let current = random.chance(0.3) ? w.scrollOffset : random.real(-0.5...3)
  let projected = random.chance(0.2) ? current : current + random.real(-1.5...1.5), maximum = random.maybe(0.3, 0.3...1)
  var input = Numbers()
  input.add(1.0)
  input.screen(viewport, windows, settings)
  input.add(w, reading: true)
  input.add(current, projected); input.add(maximum)

  var o = Numbers()
  o.add(focusedColumnLeftScrollOffset(workspace: w, viewport: viewport, windows: windows, settings: settings))
  let target = focusedColumnScrollTarget(workspace: w, viewport: viewport, windows: windows, settings: settings)
  o.add(target.offset); o.add(target.focus)
  let grown = focusedColumnAvailableWidth(workspace: w, viewport: viewport, windows: windows, settings: settings, maximumWidth: maximum)
  o.add(grown != nil)
  if let grown { o.add(grown.width, grown.offset) }
  cover("available width", grown != nil)
  let centered = visibleColumnsCenteredOffset(workspace: w, viewport: viewport, windows: windows, settings: settings)
  o.add(centered)
  cover("centered offset", centered != nil)
  for extent in scrollGestureExtents(workspace: w, viewport: viewport, windows: windows, settings: settings) {
    o.add(extent.lowerBound, extent.upperBound)
  }
  let snaps = ScrollGestureSnapRests(workspace: w, viewport: viewport, windows: windows, settings: settings, rest: w.scrollOffset)
  o.add(snaps != nil)
  if let snaps {
    let at = snaps.snap(current: current, projected: projected)!
    o.add(at.column); o.add(at.offset); o.add(at.focus); o.add(snaps.landing(current: current))
  }
  let rest = scrollGestureFreeRest(workspace: w, viewport: viewport, windows: windows, settings: settings, current: current, projected: projected)
  o.add(rest != nil)
  if let rest { o.add(rest.column); o.add(rest.offset); o.add(rest.focus) }
  let slots = columnSlots(w, viewport: viewport, windowsByID: byID, settings: settings)
  for (i, column) in w.columns.enumerated() {
    o.add(columnWidthLimit(i, in: w.columns, viewport: viewport, windowsByID: byID, settings: settings))
    o.add(slots[i].x, slots[i].width)
    for height in [viewport, nil] {
      o.out += stackWindowShares(column.windows, proportions: column.windowHeights, windowsByID: byID, viewport: height, settings: settings)
    }
  }
  let reaches = pinnedColumnReaches(w, viewport: viewport, windowsByID: byID, settings: settings)
  for edge in ColumnPin.allCases {
    o.add(reaches[edge] != nil)
    if let r = reaches[edge] {
      o.add(r.maximumWidth, r.before, r.after, r.stripShift(innerEdge: current * 100), r.stripShift(innerEdge: -projected * 100))
    }
  }
  o.add(ids: oversizedStackWindowIDs(in: w, windowsByID: byID, viewport: viewport, settings: settings))
  let inactive = inactiveTabWindowIDs(w.columns)
  o.add(ids: w.columns.flatMap(\.windows).filter(inactive.contains))
  compare(what, input, o)
}

@MainActor func checkShares(_ random: inout Random, seed: Int) {
  let count = random.int(1...5), index = random.int(0...count - 1)
  let current = (0..<count).map { _ in random.chance(0.05) ? 0 : random.real(0.02...1) }
  let share = random.chance(0.02) ? .infinity : random.real(-0.3...1.4)
  let absorber = random.chance(0.4) ? random.int(0...count) : nil
  let settings = LayoutSettings(outerTopGap: random.points(-4...30))
  var input = Numbers()
  input.add(2.0); input.add(index); input.add(share); input.add(absorber.map(Double.init))
  input.gaps(settings); input.add(count); input.out += current
  var o = Numbers()
  o.out += stackShares(current, setting: index, to: share, absorber: absorber)
  o.add(stackWindowShare(height: share * 1_000, index: index, count: count, viewportHeight: 1_000, settings: settings))
  o.add(clampedStackWindowShare(share, count: count))
  o.add(rubberBanded(share, bounds: 0...1, dimension: 1))
  o.add(animatedScalar(from: share, to: 3, elapsed: share, duration: 0.7))
  compare("seed \(seed) shares", input, o)
}

@MainActor func checkFloating(_ random: inout Random, seed: Int) {
  let frame = random.rect(-2_000...3_000, -800...1_500, 40...2_500, 30...1_600)
  let viewport = random.rect(-500...500, 0...60, 800...2_560, 500...1_440)
  let other = random.rect(-2_000...3_000, -800...1_500, 100...2_500, 60...1_600)
  let direction = random.pick(directions), tiled = random.chance(0.5), last = random.chance(0.5)
  let others = (0..<random.int(0...2)).map { _ in
    random.chance(0.6)
      ? Rect(x: viewport.x + viewport.width, y: viewport.y, width: 1_500, height: 900)
      : random.rect(-3_000...3_000, -1_500...1_500, 800...2_000, 600...1_500)
  }
  var input = Numbers()
  input.add(3.0); input.add(frame); input.add(viewport); input.add(other); input.add(direction)
  input.add(tiled); input.add(last); input.add(others.count); for o in others { input.add(o) }
  var o = Numbers()
  o.add(constrainedFloatingFrame(frame, to: viewport))
  o.add(centeredFloatingFrame(frame, in: viewport))
  o.add(toggledFloatingFrame(currentFrame: frame, tiledFrame: tiled ? other : nil, lastFloatingFrame: last ? other : nil, viewport: viewport))
  o.add(movedFloatingFrame(frame, toward: direction, in: viewport, otherDisplays: others))
  o.add(rebasedFloatingFrame(frame, from: viewport, to: other))
  o.add(viewportByApplyingReservedEdges(viewport, edges: ReservedEdges(top: frame.x, bottom: frame.y)))
  compare("seed \(seed) floating", input, o)
}

@MainActor func checkDisplays(_ random: inout Random, seed: Int) {
  var desk: [(MonitorID, Rect)] = []
  for i in 0..<random.int(1...4) {
    var frame = Rect(x: 0, y: 0, width: random.pick([1_440.0, 1_920, 2_560]), height: random.pick([900.0, 1_080, 1_440]))
    if let base = desk.randomElement(using: &random)?.1 {
      let slide = random.chance(0.5) ? 0 : random.points(-700...700)
      switch random.int(0...3) {
      case 0: frame.x = base.x + base.width; frame.y = base.y + slide
      case 1: frame.x = base.x - frame.width; frame.y = base.y + slide
      case 2: frame.y = base.y + base.height; frame.x = base.x + slide
      default: frame.y = base.y - frame.height; frame.x = base.x + slide
      }
    }
    desk.append((MonitorID(rawValue: UInt64(10 - i)), frame))
  }
  let frames = Dictionary(uniqueKeysWithValues: desk)
  let primary = random.chance(0.05) ? MonitorID(rawValue: 99) : random.pick(desk).0
  let direction = random.pick(directions)
  let technical = isolatedDisplayArrangement(frames, primary: primary)
  let on = technical[random.pick(desk).0]!
  let edge = random.int(0...4), over = random.points(-2...6)
  let x = edge == 0 ? on.x + over : edge == 1 ? on.x + on.width - 1 + over : on.x + random.points(0...on.width)
  let y = edge == 2 ? on.y + over : edge == 3 ? on.y + on.height - 1 + over : on.y + random.points(0...on.height)
  let dx = random.points(-40...40), dy = random.points(-40...40)
  var input = Numbers()
  input.add(4.0); input.add(desk.count)
  for (id, frame) in desk { input.add(Int(id.rawValue)); input.add(frame) }
  input.add(Int(primary.rawValue)); input.add(direction); input.add(x, y, dx, dy)
  var o = Numbers()
  for (id, _) in desk { o.add(technical[id]!) }
  o.add(isDisplayStaircase(frames, primary: primary))
  o.add(isDisplayStaircase(technical, primary: primary))
  for (id, _) in desk { o.add(spatialMonitor(from: id, toward: direction, frames: frames).map { Double($0.rawValue) }) }
  let to = displayPointerDestination(x: x, y: y, deltaX: dx, deltaY: dy, technical: technical, desk: frames)
  o.add(to != nil)
  if let to { o.add(Int(to.monitorID.rawValue)); o.add(to.x, to.y) }
  cover("pointer crossed", to != nil)
  cover("staircase", technical != frames)
  compare("seed \(seed) displays", input, o)
}

@MainActor func checkStrip(_ random: inout Random, seed: Int) {
  let viewport = random.rect(-100...100, 0...50, 800...2_000, 600...1_200)
  let frames = (0..<random.int(0...6)).map { i in
    FrameAssignment(windowID: WindowID(rawValue: UInt64(i + 1)), frame: random.rect(-1_500...3_000, 0...50, 200...1_800, 500...1_200))
  }
  let ids = frames.map(\.windowID)
  let pinned = ids.filter { _ in random.chance(0.3) }, hidden = ids.filter { _ in random.chance(0.15) }
  var input = Numbers()
  input.add(5.0); input.add(viewport); input.add(ids: pinned); input.add(ids: hidden); input.add(frames.count)
  for f in frames { input.add(f.windowID); input.add(f.frame) }
  let plan = continuousStripFramesForActiveWorkspace(frames, viewport: viewport, pinned: Set(pinned), hidden: Set(hidden)) { $0.frame }
  let over = pinnedWindowsOverStrip(plan, pinned: Set(pinned))
  var o = Numbers()
  for f in frames { o.add(plan.visibilityByWindowID[f.windowID] == .parked) }
  o.add(ids: over.pinned.sorted { $0.rawValue < $1.rawValue }); o.add(ids: over.beneath.sorted { $0.rawValue < $1.rawValue })
  cover("window under a pin", !over.pinned.isEmpty)
  compare("seed \(seed) strip", input, o)
}
