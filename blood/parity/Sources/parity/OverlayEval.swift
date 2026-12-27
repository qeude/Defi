import AppKit
import DefiConfig
import DefiCore
import DefiModel
@testable import DefiMacOS

// Plain C functions of the overlay: numbers and rects travel in the same registers from Swift.
@_silgen_name("defi_spring_remaining") private func springRemaining(_ stiffness: Double, _ ratio: Double, _ at: Double, _ velocity: Double) -> Double
@_silgen_name("defi_spring_rate") private func springRate(_ stiffness: Double, _ ratio: Double, _ at: Double, _ velocity: Double) -> Double
@_silgen_name("defi_visual_stop") private func visualStop(_ travel: Double, _ velocity: Double, _ stiffness: Double, _ ratio: Double) -> Double
@_silgen_name("defi_rubber_band") private func rubberBand(_ value: Double, _ low: Double, _ high: Double, _ dimension: Double, _ stiffness: Double) -> Double
@_silgen_name("defi_strip_distance") private func stripDistance(_ frame: CGRect, _ area: CGRect) -> Double
@_silgen_name("defi_layer_shows") private func layerShows(_ frame: CGRect, _ bounds: CGRect) -> ObjCBool
@_silgen_name("defi_attached_place") private func attachedPlace(_ sheet: CGRect, _ now: CGRect, _ owner: CGRect) -> CGRect
@_silgen_name("defi_samples_add") private func samplesAdd(_ samples: UnsafeMutableRawPointer, _ travel: Double, _ at: Double, _ clock: Double)
@_silgen_name("defi_samples_travel") private func samplesTravel(_ samples: UnsafeRawPointer, _ clock: Double) -> Double
@_silgen_name("defi_landed") private func landed(_ native: NSDictionary, _ targets: NSDictionary) -> ObjCBool
@_silgen_name("defi_positioned") private func positioned(_ native: NSDictionary, _ targets: NSDictionary, _ starts: NSDictionary) -> ObjCBool
@_silgen_name("defi_was_resized") private func wasResized(_ old: CGSize, _ new: CGSize, _ opening: Bool) -> ObjCBool
@_silgen_name("defi_column_swap") private func columnSwap(_ selected: UInt64, _ windows: NSArray, _ area: CGRect, _ direction: UnsafeMutablePointer<Double>) -> UInt64
@_silgen_name("defi_pin_covers") private func pinCovers(_ windows: NSArray, _ area: CGRect, _ radius: @convention(block) (UInt64) -> Double, _ out: UnsafeMutablePointer<CGPoint>) -> Int32
@_silgen_name("defi_capture_budget") private func captureBudget(
  _ ids: UnsafePointer<UInt64>, _ bytes: UnsafePointer<UInt64>, _ shrinks: UnsafePointer<UInt8>, _ shown: UnsafePointer<Double>, _ count: Int, _ room: UInt64,
  _ what: UnsafeMutablePointer<UInt8>)
private struct ReachC { var pinned = false, left = false, maximum = 0.0, before = 0.0, after = 0.0 }
@_silgen_name("defi_stretched") private func stretched(_ window: CGRect, _ held: CGRect, _ base: CGRect, _ reach: UnsafePointer<ReachC>) -> CGRect
private struct FlightC { var from = CGRect.zero, drawn = CGRect.zero, velocity = CGPoint.zero, sizeVelocity = CGSize.zero, floats = false }
@_silgen_name("defi_entering_start") private func enteringStart(
  _ from: UnsafeMutablePointer<CGRect>, _ to: CGRect, _ drawn: UnsafePointer<FlightC>, _ count: Int, _ velocity: UnsafeMutablePointer<CGPoint>) -> ObjCBool

private func cg(_ r: Rect) -> CGRect { CGRect(x: r.x, y: r.y, width: r.width, height: r.height) }
private func rows(_ frames: [WindowID: Rect]) -> String {
  frames.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue),\(t($0.value))" }.joined(separator: ";")
}
private func list(_ ids: some Sequence<WindowID>) -> String { ids.map(\.rawValue).sorted().map { "\($0)" }.joined(separator: ",") }

@MainActor private func check(_ what: String, _ got: Double, _ expected: Double) {
  if abs(got - expected) > 1e-9 { fail("\(what): Blood's shim says \(got), Swift \(expected)") }
}

@MainActor func checkOverlay(_ random: inout Random) {
  let viewport = Rect(x: random.pick([0.0, 1512]), y: 25, width: 1000, height: 775)
  let ids = (1...8).map { WindowID(rawValue: UInt64($0)) }
  func some(_ random: inout Random, _ p: Double) -> Set<WindowID> { Set(ids.filter { _ in random.chance(p) }) }
  func frame(_ random: inout Random) -> Rect {
    Rect(x: viewport.x + random.pick([-700.0, -300, 0, 0.5, 300, 700, 999, 1000]), y: random.pick([30.0, 30, 34, 430, 799]),
      width: random.pick([300.0, 400, 401.5, 700]), height: random.pick([370.0, 760, 760, 770]))
  }
  let scroll = random.pick([0.0, 0, 300, -400]), uneven = random.chance(0.3)
  var strip: [WindowID: Rect] = [:], others: [WindowID: Rect] = [:], before: [WindowID: Rect] = [:], seen: [WindowID: Rect] = [:]
  for id in ids {
    let to = frame(&random)
    if random.chance(0.6) { strip[id] = to } else if random.chance(0.7) { others[id] = to }
    if random.chance(0.6) { before[id] = Rect(x: to.x + (uneven ? random.pick([scroll, 0, 50]) : scroll), y: to.y, width: random.chance(0.8) ? to.width : 500, height: to.height) }
    if random.chance(0.9) {
      let at = random.chance(0.7) ? before[id] ?? to : frame(&random)
      seen[id] = random.chance(0.4) ? Rect(x: at.x, y: at.y + 4, width: at.width, height: at.height - 6) : at
    }
  }
  // A layout that leaves the strip where it was.
  if random.chance(0.2) { before = strip }
  let slide = random.chance(0.25) ? random.pick([800.0, -800]) : nil
  var asked: [String] = [], settled: [WindowID: RibbonProxySettle] = [:]
  for id in ids where random.chance(0.4) {
    let target = strip[id] ?? frame(&random)
    let native = Rect(x: target.x + random.pick([0.0, 1, 41]), y: target.y + random.pick([0.0, 4]), width: target.width, height: target.height - random.pick([0.0, 6]))
    asked.append("\(id.rawValue),\(t(target)),\(t(native))")
    settled[id] = RibbonProxySettle(target: target, native: native)
  }
  let dropped = random.chance(0.2) ? random.pick(ids) : nil, opened = some(&random, 0.12), skipped = some(&random, 0.2)
  let sent = Dictionary(uniqueKeysWithValues: some(&random, 0.15).map { ($0, random.pick([800.0, -800])) })
  let docked = some(&random, 0.1), floating = some(&random, 0.4)
  let columns = random.chance(0.4) ? [Array(ids.shuffled(using: &random).prefix(3))] : []
  let tabs = columns.map { TabIndicator(tabs: $0, selected: 1) }
  let split = some(&random, 0.7), monitors = (random.chance(0.5) ? [Set(ids)] : [split, Set(ids).subtracting(split)]).map {
    WindowProxyMonitor(viewport: viewport, windowIDs: $0, workspaceShift: slide, laidOut: random.chance(0.8))
  }
  let slot = frame(&random), placed = random.chance(0.5) ? frame(&random) : nil, covered = random.chance(0.5)
  let source = random.pick(["window-lifecycle-animation", "mouse-drop-animation", "command-animation", "command-layout-animation", "workspace-transition", "native-focus-animation", "sync"])
  let animated = random.chance(0.8), hasStrip = random.chance(0.8), layer = random.pick([0, 0, 0, 3]), alpha = random.pick([0.0, 1, 1])
  let traits: (tags: UInt64, parentID: UInt32)? = random.chance(0.9)
    ? (random.pick([0x300_0001_0048_2001, 0x1_0048_2001, 0x300_0000_0000_0000]), random.pick([0, 0, 7])) : nil

  let floats = windowProxyMovedFloats(others, floating: floating, observed: seen, previousRibbon: before, viewport: viewport)
  var expected = ["floats \(list(floats))"]
  let plan = windowProxyMotion(ribbonTargets: strip, otherTargets: others, previousLogical: before, observed: seen, verticalShift: slide, settled: settled,
    dropped: dropped, opened: opened, movedFloats: floats, sent: sent, viewport: viewport)
  for (id, from, to) in plan.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
    expected.append("\(id.rawValue) \(t(from)) \(t(to)) \(windowProxyDockingLean(pinned: docked.contains(id), from: from, to: to, viewport: viewport))")
  }
  let tucked = windowProxyTuckedTabs(Dictionary(uniqueKeysWithValues: tabs.map { ($0.selectedWindowID, $0) }), ribbonTargets: strip, previousRibbonFrames: before)
  for id in tucked.keys.sorted(by: { $0.rawValue < $1.rawValue }) { expected.append("tucked \(id.rawValue) \(t(tucked[id]))") }
  let placements = strip.map { FrameAssignment(windowID: $0.key, frame: $0.value) }
  expected.append("deferred \(list(windowProxyDeferredMoves(placements, previous: before, skipped: skipped)))")
  let history = windowProxyRibbonHistory(placements, previous: before, monitors: monitors)
  for id in history.keys.sorted(by: { $0.rawValue < $1.rawValue }) { expected.append("history \(id.rawValue) \(t(history[id]))") }
  for monitor in monitors {
    let moves = windowProxyDisplayMoves(monitor, displayCount: monitors.count, ribbonTargets: strip, previousRibbonFrames: before, opened: opened,
      dropped: dropped, skipped: skipped, movedFloats: floats, docked: docked)
    expected.append("moves \(moves)")
    cover("display left still", !moves)
  }
  let opening = windowProxyOpening(slot, placed: placed, covered: covered), drop = windowProxyScratchpadSlide(shows: covered, shown: slot, viewport: viewport)
  expected.append("opening \(t(opening.from)) \(opening.appears)")
  expected.append("scratchpad \(t(drop.from)) \(t(drop.to))")
  expected.append("draws \(slide != nil || windowProxySources.contains(source) && animated && hasStrip)")
  let opens = shownWindowOpensColumn(layer: layer, frame: slot, alpha: alpha, traits: traits)
  expected.append("column \(opens)")
  cover("motion settled", plan.contains { settled[$0.id] != nil }); cover("tab tucked", !tucked.isEmpty)
  cover("floating window carried", !floats.isEmpty); cover("window opens a column", opens)

  // Swift picks any known window for the shared motion: where they moved apart, only what rides it differs.
  let targets = others.merging(strip) { $1 }
  let shifts = Set(targets.compactMap { id, to in sent[id] != nil ? nil : before[id].map { "\(to.x - $0.x) \(to.y - $0.y)" } })
  let rides = slide != nil || shifts.count < 2 ? [] : strip.filter { id, to in
    before[id] == nil && !strip.contains { before[$0.key] != nil && $0.value.x + $0.value.width <= to.x + 1 }
  }.map { "\($0.key.rawValue) " }
  func kept(_ lines: [String]) -> String { lines.filter { line in !rides.contains { line.hasPrefix($0) } }.joined(separator: "\n") }

  let sentRows = sent.map { "\($0.key.rawValue),\($0.value)" }.joined(separator: ";")
  let tabRows = tabs.map { rail -> String in "\(rail.selected)," + rail.tabs.map { "\($0.rawValue)" }.joined(separator: ",") }.joined(separator: ";")
  let monitorRows = monitors.map { m -> String in "1,\(m.laidOut)" + m.windowIDs.map { ",\($0.rawValue)" }.joined() }.joined(separator: ";")
  var fields: [String] = ["overlay", rows(strip), rows(others), rows(before), rows(seen), t(slide), asked.joined(separator: ";"), t(dropped), list(opened)]
  fields += [sentRows, t(viewport), list(skipped), list(docked), list(floating), tabRows, monitorRows, t(slot), t(placed), "\(covered)", source]
  fields += ["\(animated)", "\(hasStrip)", "\(layer)", "\(alpha)", traits.map { "\($0.tags)" } ?? "-"]
  fields.append(traits.map { $0.parentID == 0 ? "-" : "\($0.parentID)" } ?? "-")
  expect(fields, kept(blood(fields).components(separatedBy: "\n")), kept(expected))
  checkOverlayShim(&random, viewport: viewport, targets: targets, seen: seen, before: before)
}

@MainActor private func checkOverlayShim(_ random: inout Random, viewport: Rect, targets: [WindowID: Rect], seen: [WindowID: Rect], before: [WindowID: Rect]) {
  let spring = AnimationConfig(stiffness: random.pick([200.0, 800, 1500]), dampingRatio: random.pick([0.6, 0.9, 1, 1.0]))
  let at = random.real(0...0.6), velocity = random.pick([0.0, 5, -20, 28])
  check("spring", springRemaining(spring.stiffness, spring.dampingRatio, at, velocity), spring.remaining(after: at, velocity: velocity))
  check("spring rate", springRate(spring.stiffness, spring.dampingRatio, at, velocity), spring.rate(after: at, velocity: velocity))
  if random.chance(0.1) {
    let travel = random.real(0...3000)
    check("visual stop", visualStop(travel, velocity, spring.stiffness, spring.dampingRatio), ribbonProxyVisualStop(travel: travel, velocity: velocity, spring: spring))
  }
  let value = random.real(-900...900)
  check("rubber band", rubberBand(value, -300, 200, 1000, 0.55), rubberBanded(value, bounds: -300...200, dimension: 1000, stiffness: 0.55))

  // Reports late, early and repeated, as a trackpad sends them.
  var swift = PanResampler(), samples = [UInt64](repeating: 0, count: 20), clock = 100.0, travel = 0.0
  for _ in 0..<random.int(1...12) {
    clock += random.pick([0.0, 0.004, 0.0166, 0.02, 0.06])
    travel += random.real(-20...20)
    let time = clock - random.pick([0.0, 0.003, 0.009, 0.05])
    swift.add(travel, time: time, now: clock)
    samplesAdd(&samples, travel, time, clock)
    let read = clock + random.pick([0.0, 0.004, 0.02, 0.05])
    check("swipe", samplesTravel(samples, read), swift.travel(at: read))
  }

  let frames = Array(targets.values), a = random.pick(frames + [viewport]), b = random.pick(Array(seen.values) + [viewport]), c = random.pick(Array(before.values) + [viewport])
  check("strip distance", stripDistance(cg(a), cg(viewport)), ribbonProxyDistance(a, viewport))
  if layerShows(cg(a), cg(viewport)).boolValue != ribbonProxyShows(cg(a), in: cg(viewport)) { fail("layer shows \(a)") }
  let sheet = attachedPlace(cg(a), cg(b), cg(c)), path = ribbonProxyAttachedPath(a, ownerNative: b, ownerFrom: c, ownerTo: c).from
  check("sheet", sheet.minX, path.x); check("sheet", sheet.minY, path.y)

  let held = Rect(x: b.x - random.pick([0.0, 40, -30]), y: b.y, width: b.width + random.pick([0.0, 60, -50]), height: b.height)
  let reach = random.chance(0.5) ? PinnedColumnReach(edge: random.pick([.left, .right]), maximumWidth: 900, before: random.pick([0.0, 100]), after: random.pick([0.0, 30, 400])) : nil
  var reachC = reach.map { ReachC(pinned: true, left: $0.edge == .left, maximum: $0.maximumWidth, before: $0.before, after: $0.after) } ?? ReachC()
  let got = stretched(cg(a), cg(held), cg(b), &reachC), wanted = ribbonStretchWindowRect(a, held: held, originalBase: b, pin: reach)
  check("stretched", got.minX, wanted.x); check("stretched width", got.width, wanted.width)

  var flights: [FlightC] = [], drawn: [RibbonProxyDrawn] = []
  for frame in before.values {
    let now = cg(frame).offsetBy(dx: random.real(-300...300), dy: 0), v = CGPoint(x: random.real(-9...9), y: 0)
    flights.append(FlightC(from: cg(frame), drawn: now, velocity: v))
    drawn.append((cg(frame), now, v, .zero, false))
  }
  var start = cg(b), launch = CGPoint.zero
  let enters = enteringStart(&start, cg(a), flights, flights.count, &launch).boolValue, swiftStart = ribbonProxyEnteringStart(cg(b), to: cg(a), beside: drawn)
  if enters != (swiftStart != nil) { fail("entering start") }
  if let swiftStart { check("entering", start.minX, swiftStart.from.minX); check("entering velocity", launch.x, swiftStart.velocity.x); cover("entered mid-flight", true) }

  func boxed(_ frames: [WindowID: Rect]) -> NSDictionary {
    NSDictionary(dictionary: Dictionary(uniqueKeysWithValues: frames.map { (NSNumber(value: $0.key.rawValue), NSValue(rect: cg($0.value))) }))
  }
  // A native window at its target, close to it, or still where it was.
  let native = Dictionary(uniqueKeysWithValues: targets.compactMap { id, to -> (WindowID, Rect)? in
    let place = random.pick([0, 0, 0, 0, 0, 0, 1, 2, 3])
    if place == 3 { return nil }
    if place == 2, let old = before[id] { return (id, old) }
    return (id, Rect(x: to.x + 2, y: to.y + random.pick([0.0, 11]), width: to.width + (place == 1 ? 12 : 0), height: to.height))
  })
  let done = ribbonProxyLanded(native: native, targets: targets), placed = ribbonProxyPositioned(native: native, targets: targets, starts: before)
  if landed(boxed(native), boxed(targets)).boolValue != done { fail("landed") }
  if positioned(boxed(native), boxed(targets), boxed(before)).boolValue != placed { fail("positioned") }
  cover("landed", done); cover("positioned only", placed && !done)
  let opening = random.chance(0.5)
  if wasResized(cg(a).size, cg(b).size, opening).boolValue != ribbonProxyResized(cg(a).size, to: cg(b).size, opening: opening) { fail("resized") }

  let entries = (1...random.int(1...9)).map {
    WindowCaptureBudgetEntry(id: WindowID(rawValue: UInt64($0)), bytes: random.int(0...40), reducible: random.chance(0.6), shownAt: Double(random.int(0...4)))
  }
  var what = [UInt8](repeating: 0, count: entries.count)
  captureBudget(entries.map(\.id.rawValue), entries.map { UInt64($0.bytes) }, entries.map { $0.reducible ? 1 : 0 }, entries.map(\.shownAt), entries.count, 90, &what)
  let budget = windowCaptureBudgetPlan(entries, limit: 90)
  for (entry, answer) in zip(entries, what) where answer != (budget.reduce.contains(entry.id) ? 1 : budget.drop.contains(entry.id) ? 2 : 0) { fail("budget") }
  cover("picture dropped", !budget.drop.isEmpty)

  let type = NSClassFromString("OverlayProxy") as! NSObject.Type
  var windows: [RibbonProxyWindow] = [], proxies: [NSObject] = []
  for id in 1...5 {
    let wide = random.chance(0.4), from = wide ? viewport : a, x = viewport.x + random.pick([-1000.0, 0, 0, 600, 1000])
    let end = Rect(x: x, y: from.y, width: from.width, height: from.height)
    let begin = Rect(x: random.chance(0.5) ? x : viewport.x + random.pick([-1000.0, 1000]), y: from.y, width: from.width - random.pick([0.0, 0, 30]), height: from.height)
    let window = RibbonProxyWindow(id: WindowID(rawValue: UInt64(id)), appID: "", processID: 1, from: begin, to: end, pinned: random.chance(0.3),
      floats: random.chance(0.1), tucked: random.chance(0.1))
    windows.append(window)
    let proxy = type.init()
    proxy.setValue(id, forKey: "id"); proxy.setValue(NSValue(rect: cg(begin)), forKey: "from"); proxy.setValue(NSValue(rect: cg(end)), forKey: "to")
    proxy.setValue(window.pinned, forKey: "pinned"); proxy.setValue(window.floats, forKey: "floats"); proxy.setValue(window.tucked, forKey: "tucked")
    proxies.append(proxy)
  }
  var direction = 0.0
  let swapped = columnSwap(1, proxies as NSArray, cg(viewport), &direction), swiftSwap = ribbonColumnSwap(selected: WindowID(rawValue: 1), windows: windows, area: viewport)
  if swapped != swiftSwap?.neighbor.rawValue ?? 0 || swiftSwap.map({ $0.direction != direction }) == true { fail("column swap \(swapped) \(String(describing: swiftSwap))") }
  cover("columns swapped", swapped != 0)
  var spans = [CGPoint.zero, .zero]
  let count = pinCovers(proxies as NSArray, cg(viewport), { Double($0) * 2 }, &spans)
  let swiftSpans = ribbonProxyPinCovers(windows, area: viewport, cornerRadii: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, Double($0.id.rawValue) * 2) }))
  if spans.prefix(Int(count)).map({ $0.x...$0.y }) != swiftSpans.map({ CGFloat($0.lowerBound)...CGFloat($0.upperBound) }) { fail("pin covers \(spans) \(swiftSpans)") }
  cover("strip under a pin", count > 0)
}
