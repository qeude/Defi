import DefiConfig
import DefiCore
import DefiModel
import Foundation
@testable import DefiMacOS

private func list(_ ids: some Sequence<WindowID>) -> String { ids.map(\.rawValue).sorted().map { "\($0)" }.joined(separator: ",") }
private func fixed(_ x: Double, _ decimals: Int) -> String { String(format: "%.\(decimals)f", x) }

@MainActor func checkBorders(_ random: inout Random) {
  let displays = random.chance(0.5) ? [Rect(x: 0, y: 0, width: 1512, height: 982)]
    : [Rect(x: 0, y: 0, width: 1512, height: 982), Rect(x: 1512, y: 0, width: 1920, height: 1080)]
  func frame(_ random: inout Random) -> Rect {
    Rect(x: random.pick([0.0, 8, 700, 700.5, 1500, 1520, 2300, -699, -900]), y: random.pick([30.0, 30, 500, 981]),
      width: random.pick([30.0, 692, 700, 800]), height: random.pick([40.0, 450, 900]))
  }
  let ids = (1...Int.random(in: 1...6, using: &random)).map { WindowID(rawValue: UInt64($0)) }
  func some(_ random: inout Random, _ p: Double) -> Set<WindowID> { Set(ids.filter { _ in random.chance(p) }) }
  let colors = ["#FF7FC8FF", "#007FC8FF", "0x80102030", "red"]
  let config = BordersConfig(
    enabled: random.chance(0.85), width: random.pick([0.0, 2, 4, 4, 2.5]), color: random.pick(colors),
    floatingColor: random.chance(0.5) ? random.pick(colors) : nil, inactiveEnabled: random.chance(0.4), inactiveColor: random.pick(colors),
    inactiveDim: random.pick([0.0, 0.1, 0.35, 0.9]), captureEnabled: random.chance(0.5), placement: random.pick(["inside", "outside"]))
  let contrast = random.chance(0.3), style = WindowBorderStyle(config: config, increaseContrast: contrast)
  let selected = random.chance(0.9) ? random.pick(ids) : nil
  // The daemon says a fullscreen or minimized window is gone, selected or not; the plan keeps a selected one that is only hidden.
  let hidden = some(&random, 0.2).subtracting([selected].compactMap(\.self)), gone = some(&random, 0.1).subtracting([selected].compactMap(\.self))
  let floating = some(&random, 0.25), others = some(&random, 0.2), pinned = some(&random, 0.2), dimmed = some(&random, 0.6)
  let known = Set(ids).subtracting(some(&random, 0.15))
  var frames = ids.map { FrameAssignment(windowID: $0, frame: frame(&random)) }
  frames.shuffle(using: &random)
  var expected: [String] = []
  for isFloating in [false, true] {
    for s in [style, style.ringingFocusedWindow(floating: isFloating)] {
      let focused = s.activeColor(floating: isFloating)
      expected.append("style \(s.drawsRings) \(s.drawsAnything) \(fixed(s.width, 2)) \(focused) \(fixed(Double(s.inactiveDim), 3)) \(s.captureEnabled) \(s.placement == .outside)")
      let plan = planWindowBorders(
        frames: frames, selectedWindowID: selected, hiddenWindowIDs: hidden.union(gone), monitorFrames: displays, floatingWindowIDs: floating,
        otherMonitorSelections: others, style: s)
      for w in plan.tracked {
        let ring = plan.active == w ? s.activeColor(floating: floating.contains(w.windowID)) : plan.inactive.contains(w) ? s.inactiveColor : 0
        expected.append("plan \(w.windowID.rawValue) \(t(w.frame)) \(ring) \(fixed(plan.dimmed.contains(w) ? Double(s.inactiveDim) : 0, 3))")
        cover("ring planned", ring != 0)
      }
      cover("dim planned", !plan.dimmed.isEmpty)
    }
  }
  // WindowServer's list, front to back: Defi is process 1, 2 has several windows.
  var entries = frames.filter { _ in random.chance(0.9) }.map {
    WindowStackEntry(windowID: $0.windowID, processID: random.pick([1, 2, 2, 3]), layer: random.pick([0, 0, 0, 0, 0, 0, 0, 1, 3]), frame: $0.frame)
  }
  for id in 20..<20 + Int.random(in: 0...3, using: &random) {
    entries.append(WindowStackEntry(windowID: WindowID(rawValue: UInt64(id)), processID: random.pick([1, 2, 4]), layer: random.pick([0, 1, 3, 3, 25]), frame: frame(&random)))
  }
  entries.shuffle(using: &random)
  let stack = windowBorderStacking(
    targetWindowID: selected, ownProcessID: 1, floatingLevel: 3, entries: entries, monitorFrames: displays, knownWindowIDs: known, hiddenWindowIDs: hidden)
  expected.append("stack " + (stack.activeWindowIsFrontmost ? "\(stack.upperBoundWindowID?.rawValue ?? 0) \(stack.upperBoundLevel ?? 0)" : "-"))
  cover("ring in front", stack.activeWindowIsFrontmost)
  cover("ring under a floating window", stack.upperBoundWindowID != nil)
  let raised = windowDimElevations(dimmed: dimmed, pinned: pinned, entries: entries, ownProcessID: 1, knownWindowIDs: known, hiddenWindowIDs: hidden)
  expected.append("raised \(list(raised))")
  cover("dim raised", !raised.isEmpty)
  cover("dim held", !dimmed.subtracting(raised).isEmpty)
  let card = random.rect(0...900, 0...500, 100...900, 100...600), chosen = random.chance(0.5), floats = random.chance(0.3)
  let scale = random.pick([0.0, 0.3, 0.5, 1]), radius = random.pick([0.0, 1, 12])
  if let ring = overviewWindowBorderAppearance(isSelected: chosen, isFloating: floats, style: style, scale: scale) {
    let at = overviewWindowBorderGeometry(cardFrame: card, cardRadius: radius, width: ring.width, placement: style.placement)
    expected.append("card \(ring.color) \(ring.width) \(t(at.frame)) \(at.radius)")
    cover("card ring", true)
  } else {
    expected.append("card -")
  }
  var audited: [String] = [], wanted: [WindowID: [UInt32: Rect]] = [:], actual: [UInt32: Rect] = [:]
  for number in 0..<UInt32(Int.random(in: 0...6, using: &random)) {
    let id = random.pick(ids), want = frame(&random)
    var got = want
    got.x += random.pick([0.0, 0, 1, 3]); got.height += random.pick([0.0, 0, -2.5])
    wanted[id, default: [:]][number] = want
    actual[number] = got
    audited.append("\(id.rawValue),\(t(want)),\(t(got))")
  }
  expected.append(windowBorderAuditReport(expected: wanted, actual: actual, backend: "appkit"))
  let rows: [String] = [
    "borders",
    ["\(config.enabled)", "\(config.width)", config.color, config.floatingColor ?? "-", "\(config.inactiveEnabled)", config.inactiveColor,
      "\(config.inactiveDim)", "\(config.captureEnabled)", config.placement, "\(contrast)"].joined(separator: ","),
    frames.map { "\($0.windowID.rawValue),\(t($0.frame))" }.joined(separator: ";"),
    selected.map { "\($0.rawValue)" } ?? "-", list(hidden), list(gone), list(floating), list(pinned), list(others), list(known),
    displays.map { t($0) }.joined(separator: ";"),
    entries.map { "\($0.windowID.rawValue),\($0.processID),\($0.layer),\(t($0.frame))" }.joined(separator: ";"),
    list(dimmed), "\(chosen),\(floats),\(scale),\(radius),\(t(card))", audited.joined(separator: ";"),
  ]
  expect(rows, blood(rows), expected.joined(separator: "\n"))
}
