import Foundation

// MARK: - analysis

/// One camera row run: a fixture colour label and its x span, in points.
struct Run {
  let label: String
  let x0: JSON, x1: JSON
  var width: Double { x1.double - x0.double }
}

struct Frame {
  let t: Double
  let d: JSON
  let rows: [[Run]]
}

/// A window's x span on the middle row; equal as numbers, as Python tuples are.
struct Span: Equatable {
  let x0: JSON, x1: JSON
  subscript(edge: Int) -> Double { edge == 0 ? x0.double : x1.double }
  var json: JSON { [x0, x1] }
}

func load(_ url: URL) throws -> [JSON] {
  guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
  return try text.split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }.map { try JSON.parse(String($0)) }
}

func runs(_ rows: JSON) -> [[Run]] {
  rows.array.map { row in row.array.map { Run(label: $0[0].string ?? "", x0: $0[1], x1: $0[2]) } }
}

/// The window that wore this colour at that time: colours are reused once a window closes.
func windowOf(_ creates: [JSON], _ label: String, _ before: Double) -> JSON {
  creates.last { $0["label"].string == label && $0["t"].double <= before }?["window"] ?? .null
}

/// Widest overlap, in points, of a WindowServer frame [number,pid,layer,alpha,x,y,w,h] with a display.
func onscreen(_ row: JSON, _ displays: [JSON: [Double]]) -> Double {
  let x = row[4].double, y = row[5].double, w = row[6].double, h = row[7].double
  return displays.values.map { d in
    min(y + h, d[1] + d[3]) > max(y, d[1]) ? min(x + w, d[0] + d[2]) - max(x, d[0]) : 0
  }.max() ?? 0
}

final class Analysis {
  var counts: [(String, [(String, Int)])] = []
  var examples = JSONObject()
  var firstSteps: [Double] = []
  var stalls: [Int] = []

  func defect(_ scenario: String, _ kind: String, _ detail: KeyValuePairs<String, JSON>) {
    defect(scenario, kind, detail.map { ($0.key, $0.value) })
  }

  func defect(_ scenario: String, _ kind: String, _ detail: [(String, JSON)]) {
    count(scenario, kind)
    var list = examples[kind]?.array ?? []
    if list.count < 40 {
      var example = JSONObject()
      example["scenario"] = .string(scenario)
      for (key, value) in detail { example[key] = value }
      list.append(.object(example))
      examples[kind] = .array(list)
    }
  }

  func count(_ scenario: String, _ kind: String, by amount: Int = 1) {
    if !counts.contains(where: { $0.0 == scenario }) { counts.append((scenario, [])) }
    let s = counts.firstIndex { $0.0 == scenario }!
    if let k = counts[s].1.firstIndex(where: { $0.0 == kind }) {
      counts[s].1[k].1 += amount
    } else {
      counts[s].1.append((kind, amount))
    }
  }
}

@discardableResult
func analyze(_ out: URL) throws -> JSON {
  let events = try load(out.appendingPathComponent("events.jsonl"))
  let checks = try load(out.appendingPathComponent("checks.jsonl"))
  let camera = try load(out.appendingPathComponent("camera.jsonl"))
  var displays: [JSON: [Double]] = [:]
  for c in camera where c.has("frame") { displays[c["display"]] = c["frame"].array.map(\.double) }
  var frames: [Frame] = []
  var last: [JSON: [[Run]]] = [:]
  // Where each display's capture stopped (its shutdown record): the end of a final action's bare stretch.
  var captureEnd: [JSON: Double] = [:]
  for c in camera where c.has("frames") && c.has("display") { captureEnd[c["display"]] = c["t"].double }
  for c in camera {
    if c.has("rows") {
      let rows = runs(c["rows"])
      last[c["d"]] = rows
      frames.append(Frame(t: c["t"].double, d: c["d"], rows: rows))
    } else if c.has("same"), let rows = last[c["d"]] {
      frames.append(Frame(t: c["t"].double, d: c["d"], rows: rows))
    }
  }
  let windowRecords = camera.filter { $0.has("windows") }
  let a = Analysis()

  for check in checks {
    let scenario = check["scenario"].string ?? ""
    a.count(scenario, "checks")
    if !check["ok"].truthy {
      a.defect(scenario, check["check"].string ?? "",
               check.object!.pairs.filter { $0.0 != "ok" && $0.0 != "scenario" })
    }
  }

  // Setup opens fixtures at arbitrary frames: only scenarios are scored.
  let skipped: Set = ["mode", "create", "settled", "column-burst-step", "workspace-burst-step", "burst-end"]
  let actions = events.filter { $0["scenario"].string != "setup" && !skipped.contains($0["action"].string ?? "") }
  let starts = actions.map { $0["t"].double } + [.infinity]
  let creates = events.filter { $0["action"].string == "create" }
  let settledEvents = events.filter { $0["action"].string == "settled" }
  let instant = events.contains { $0["action"].string == "mode" && $0["instant"].truthy }
  var blind = 0
  for (index, action) in actions.enumerated() {
    let t0 = action["t"].double
    // A window opened between actions changes the layout on its own: it ends this action's span.
    let t1 = ([starts[index + 1]] + creates.map { $0["t"].double }.filter { t0 < $0 && $0 < starts[index + 1] }).min()!
    let span = frames.filter { t0 - 0.05 <= $0.t && $0.t < t1 }
    if span.isEmpty {
      // No frame means the camera was down, unless the action wrote nothing, such as focus-column left at the edge.
      let counters = settledEvents.first { t0 <= $0["t"].double && $0["t"].double < t1 }?["counters"]
      if counters?["posWrites"].int != 0 || counters?["sizeWrites"].int != 0 { blind += 1 }
      continue
    }
    var byDisplay: [(JSON, [Frame])] = []
    for f in span {
      if let i = byDisplay.firstIndex(where: { $0.0 == f.d }) { byDisplay[i].1.append(f) } else { byDisplay.append((f.d, [f])) }
    }
    let settled = settledEvents.first { t0 <= $0["t"].double && $0["t"].double < t1 }
    let before = settledEvents.last { $0["t"].double < t0 }
    // A window hidden on both sides of the action does not move on screen: its colour there is another app's.
    let stillHidden: Set<String> = if let settled, let before {
      Set(settled["visible"]["hidden"].array.compactMap(\.string))
        .intersection(before["visible"]["hidden"].array.compactMap(\.string))
    } else { [] }
    for (display, displayFrames) in byDisplay {
      let width = (displays[display] ?? [0, 0, 1024, 768])[2]
      let seq = displayFrames.map { f in
        Frame(t: f.t, d: f.d, rows: f.rows.map { row in row.filter { !stillHidden.contains($0.label) } })
      }
      judgeMotion(action, seq, width, a, instant)
      if (action["action"].string ?? "").hasPrefix("tab-") {
        let prior = frames.last { $0.d == display && $0.t < t0 - 0.05 }.map { [$0] } ?? []
        judgeTabGap(action, prior + seq, creates, a)
      }
      if action["action"].string == "app-switch" {
        // The camera logs changes only: the last frame before the action shows what was on screen.
        let prior = frames.last { $0.d == display && $0.t < t0 - 0.05 }.map { [$0] } ?? []
        judgeBareDesk(action, prior + seq, a, end: min(t1, captureEnd[display] ?? seq.last!.t))
      }
    }
    // Parking leak: a hidden window shows once its action settled.
    if let settled {
      let settledAt = settled["t"].double
      let hidden = Set(settled["visible"]["hidden"].array.compactMap(\.string))
      let after = span.filter { $0.t >= settledAt }
      // Under 30 pt is an app's coloured icon, not a window: a parked one leaves no visible sliver.
      var leaked = Set(after.flatMap { $0.rows.joined() }.filter { hidden.contains($0.label) && $0.width >= 30 }.map(\.label))
      // Another app can show the same colour: WindowServer must also put the window on a display.
      // Bounds are logged only when they change: carry the last record before settling.
      let samples = (windowRecords.last { $0["t"].double <= settledAt }.map { [$0] } ?? [])
        + windowRecords.filter { settledAt < $0["t"].double && $0["t"].double < t1 }
      leaked = leaked.filter { label in
        let window = windowOf(creates, label, t0)
        return samples.contains { c in c["windows"].array.contains { $0[0] == window && onscreen($0, displays) > 2 } }
      }
      if !leaked.isEmpty {
        a.defect(action["scenario"].string ?? "", "parking_leak",
                 ["action": action["action"], "labels": JSON(leaked.sorted()), "t": action["t"]])
      }
      placeholders(action, settled, windowRecords.filter { settledAt <= $0["t"].double && $0["t"].double < t1 },
                   after, a)
    }
    if action["action"].string == "close-hidden" && displays.count == 1 {
      viewShift(action, frames, t1, a)
    }
  }
  // Seams are 2 pt marks seen at half resolution for one frame: reported, not scored.
  var scenarios = JSONObject()
  for (scenario, kinds) in a.counts {
    var object = JSONObject()
    for (kind, value) in kinds { object[kind] = JSON(value) }
    object["defects"] = JSON(kinds.filter { !["checks", "seam", "defects"].contains($0.0) }.map(\.1).reduce(0, +))
    scenarios[scenario] = .object(object)
  }
  // Counter deltas summed per scenario: near-deterministic, so one trial per build judges them.
  var counters = JSONObject()
  for event in settledEvents where event["scenario"].string != "setup" {
    guard let delta = event["counters"].object, let scenario = event["scenario"].string else { continue }
    var totals = counters[scenario]?.object ?? JSONObject()
    for (name, value) in delta.pairs { totals[name] = JSON((totals[name]?.int ?? 0) + (value.int ?? 0)) }
    counters[scenario] = .object(totals)
  }
  let ordered = a.firstSteps.sorted()
  let stalls = a.stalls.sorted()
  let upper = Array(stalls[(stalls.count / 2)...])
  let stride = max(1, stalls.count / 10)
  let summary = JSON([
    "scenarios": .object(scenarios),
    "counters": .object(counters),
    "examples": .object(a.examples),
    "blind_actions": JSON(blind),
    "stall_ms": JSON(Swift.stride(from: 0, to: upper.count, by: stride).map { upper[$0] }),
    "start_fraction": JSON([
      "n": JSON(ordered.count),
      "p50": ordered.isEmpty ? .null : JSON(ordered[ordered.count / 2]),
      "p90": ordered.isEmpty ? .null : JSON(ordered[Int(Double(ordered.count) * 0.9)]),
    ]),
    "camera_errors": .array(Array(camera.filter { $0.has("error") }.prefix(5))),
    "frames": camera.map { $0.has("frames") ? $0["frames"] : 0 }.reduce(JSON(0)) { sum($0, $1) },
  ])
  try summary.encoded(indent: 1).write(to: out.appendingPathComponent("summary.json"), atomically: true, encoding: .utf8)
  return summary
}

private func sum(_ a: JSON, _ b: JSON) -> JSON { .number(a.double + b.double, isInt: a.isInteger && b.isInteger) }

/// Fixture labels at least 40 pt wide across the middle row.
func shown(_ frame: Frame) -> Set<String> {
  Set(frame.rows[1].filter { $0.label.hasPrefix("w") && $0.width >= 40 }.map(\.label))
}

/// Closing a hidden window changes nothing in view.
func viewShift(_ action: JSON, _ frames: [Frame], _ t1: Double, _ a: Analysis) {
  let before = frames.last { $0.t < action["t"].double }
  let after = frames.last { $0.t < t1 }
  guard let before, let after else { return }
  var was = shown(before)
  if let label = action["label"].string { was.remove(label) }
  let now = shown(after)
  if was != now {
    a.defect(action["scenario"].string ?? "", "view_shift",
             ["action": action["action"], "t": action["t"], "before": JSON(was.sorted()), "after": JSON(now.sorted())])
  }
}

/// A tabbed column always shows a tab: where the shown tab lands, the desk never shows for more than a frame.
func judgeTabGap(_ action: JSON, _ frames: [Frame], _ creates: [JSON], _ a: Analysis) {
  guard let label = creates.last(where: { $0["window"] == action["expect"] })?["label"].string,
    let landed = frames.last?.rows[1].filter({ $0.label == label && $0.width >= 30 }).max(by: { $0.width < $1.width })
  else { return }
  let x = (landed.x0.double + landed.x1.double) / 2
  var gap = 0.0, bareSince: Double?
  for f in frames {
    if f.rows[1].contains(where: { $0.width >= 30 && $0.x0.double <= x && x <= $0.x1.double }) {
      if let since = bareSince { gap = max(gap, f.t - since); bareSince = nil }
    } else if bareSince == nil {
      bareSince = f.t
    }
  }
  if gap > 0.02 {
    a.defect(action["scenario"].string ?? "", "tab_gap",
             ["action": action["action"], "t": action["t"], "ms": JSON(pythonRound(gap * 1000))])
  }
}

/// Both workspaces are occupied: between the last frame showing a window and the next, the desk
/// shows bare for more than 50 ms only if the switch hid one workspace before the other arrived.
func judgeBareDesk(_ action: JSON, _ frames: [Frame], _ a: Analysis, end: Double) {
  // The camera logs changed frames only: a bare stretch lasts from its first frame to the next window.
  // Under 30 pt is an icon or a border fragment, not a window. A display that showed no window
  // before is not the one switching.
  var gap = 0.0, bareSince: Double?, showed = false
  for f in frames {
    if !f.rows.joined().contains(where: { $0.width >= 30 }) {
      if showed && bareSince == nil { bareSince = f.t }
    } else {
      showed = true
      if let since = bareSince { gap = max(gap, f.t - since); bareSince = nil }
    }
  }
  if let since = bareSince { gap = max(gap, end - since) }
  if gap > 0.05 {
    a.defect(action["scenario"].string ?? "", "bare_desk",
             ["action": action["action"], "t": action["t"], "ms": JSON(pythonRound(gap * 1000))])
  }
}

/// Backtracks, jumps, blinks and two-step landings of each window's run on the middle row.
func judgeMotion(_ action: JSON, _ frames: [Frame], _ width: Double, _ a: Analysis, _ instant: Bool = false) {
  let scenario = action["scenario"].string ?? "", name = action["action"].string ?? ""
  let direction = action["direction"].string
  let horizontal = direction == "left" || direction == "right"
  var tracks: [String: [(Double, Span?)]] = [:]
  var seams = Set<String>(), changes: [Double] = [], previousSeen: [String: Span]?, seenAt: [(Double, [String: Span])] = []
  for f in frames {
    var seen: [String: Span] = [:], merged: [Run] = []
    for run in f.rows[1] {
      // A gap under 8 pt inside one window is a seam drawn over it, not another window.
      if let previous = merged.last, previous.label == run.label, run.x0.double - previous.x1.double < 8 {
        seams.insert(run.label)
        merged[merged.count - 1] = Run(label: run.label, x0: previous.x0, x1: run.x1)
      } else {
        merged.append(run)
      }
    }
    for run in merged {
      // The widest run: another window or a border fragment can cover or mimic part of it.
      if run.width >= 30 && (seen[run.label].map { run.width > $0[1] - $0[0] } ?? true) {
        seen[run.label] = Span(x0: run.x0, x1: run.x1)
      }
    }
    for label in Set(tracks.keys).union(seen.keys) { tracks[label, default: []].append((f.t, seen[label])) }
    if let previousSeen, seen != previousSeen { changes.append(f.t) }
    previousSeen = seen
    seenAt.append((f.t, seen))
  }
  // A freeze mid-motion: nothing on the row changes for longer than the camera's own gaps.
  // Once every window is within 4 pt of where it ends, later 2 pt adjustments are not a frozen motion.
  let finalSeen = seenAt.last?.1 ?? [:]
  let landed = seenAt.first { _, seen in
    Set(seen.keys) == Set(finalSeen.keys) && finalSeen.allSatisfy { key, span in
      abs(seen[key]![0] - span[0]) <= 4 && abs(seen[key]![1] - span[1]) <= 4
    }
  }?.0
  let moving = changes.filter { landed == nil || $0 <= landed! }
  let times = frames.map(\.t)

  func seenThrough(_ start: Double, _ end: Double) -> Bool {
    // The camera delivered frames all through the gap: a capture gap is not a frozen motion.
    let points = [start] + times.filter { start < $0 && $0 < end } + [end]
    return zip(points, points.dropFirst()).allSatisfy { $1 - $0 < 0.05 }
  }

  let seenGaps = zip(moving, moving.dropFirst()).filter { seenThrough($0, $1) }.map { $1 - $0 }
  if horizontal && moving.count > 2 && !seenGaps.isEmpty && !instant {
    let gap = seenGaps.max()!
    a.stalls.append(pythonRound(gap * 1000))
    if gap > 0.12 {
      a.defect(scenario, "stall", ["action": JSON(name), "at": JSON(changes[0]), "ms": JSON(pythonRound(gap * 1000))])
    }
  }
  // Sorted, so the examples kept (40 per kind) do not change from one scoring to the next.
  for label in seams.sorted() {
    a.defect(scenario, "seam", ["action": JSON(name), "label": JSON(label), "t": action["t"]])
  }
  let noBlink: Set = ["overview-open", "overview-close", "fs-overview-open", "fs-overview-close", "workspace",
                      "fs-workspace", "workspace-burst", "restart", "fs-return", "fs-enter", "fs-exit", "fs-activate"]
  for label in tracks.keys.sorted() {
    let track = tracks[label]!
    let present = track.map { $0.1 != nil }
    // Blink: shown before and after, missing in between while nothing else hides it.
    if present.first! && present.last! && present.contains(false) && !noBlink.contains(name) {
      let gaps = track.filter { $0.1 == nil }.map(\.0)
      a.defect(scenario, "blink", ["action": JSON(name), "label": JSON(label), "at": JSON(gaps[0]), "frames": JSON(gaps.count)])
    }
    let positions = track.compactMap { t, p in p.map { (t, $0) } }
    if horizontal && positions.count > 2 && !instant {
      // The first visible step of a motion: a spring frame covers about 8 % of the travel at
      // 60 Hz; a quarter or more means the clock ran while nothing was drawn.
      let start = positions[0].1
      let edge = start[0] > 1 ? 0 : 1
      let travel = positions.last!.1[edge] - start[edge]
      if abs(travel) > 100, let moved = positions.first(where: { $0.1[edge] != start[edge] }) {
        let fraction = (moved.1[edge] - start[edge]) / travel
        a.firstSteps.append(pythonRound(fraction, 3))
        if fraction > 0.25 {
          a.defect(scenario, "start_jump", ["action": JSON(name), "label": JSON(label),
                                             "fraction": JSON(pythonRound(fraction, 2)), "at": JSON(moved.0)])
        }
      }
    }
    if horizontal {
      let sign = direction == "right" ? -1.0 : 1.0
      for ((ta, a0), (tb, b0)) in zip(positions, positions.dropFirst()) {
        for edge in [0, 1] {
          let clipped = a0[edge] <= 1 || a0[edge] >= width - 1 || b0[edge] <= 1 || b0[edge] >= width - 1
          let moved = b0[edge] - a0[edge]
          let movedJSON = (edge == 0 ? b0.x0 : b0.x1) - (edge == 0 ? a0.x0 : a0.x1)
          if !clipped && moved * sign < -3 {
            a.defect(scenario, "backtrack", ["action": JSON(name), "label": JSON(label), "at": JSON(tb), "dx": movedJSON])
            break
          }
          // Per display frame: the camera itself skips frames under load.
          if !clipped && !instant && abs(moved) / Double(max(1, pythonRound((tb - ta) * 60))) > width * 0.3 {
            a.defect(scenario, "jump", ["action": JSON(name), "label": JSON(label), "at": JSON(tb), "dx": movedJSON])
            break
          }
        }
      }
    }
    // Two-step: the window rests 60 ms or more short of where it lands, then moves on by itself.
    // macOS draws its own fullscreen zoom when a window enters a Space.
    // Without the overlay each step of a burst lands for real: its intermediate rests are expected.
    if positions.count > 2 && !["overview-open", "fs-overview-open", "fs-enter"].contains(name)
      && !(instant && name.hasSuffix("burst"))
    {
      let final = positions.last!.1
      let moves = (1..<positions.count).filter { positions[$0].1 != positions[$0 - 1].1 }
      for i in moves {
        let previous = positions[i - 1].1
        // Frames that held this position while the screen changed elsewhere.
        let held = positions.filter { $0.1 == previous && $0.0 <= positions[i - 1].0 }.map(\.0)
        let first = positions[..<i].last { $0.1 != previous }?.0 ?? positions[0].0
        let rest = positions[i].0 - first
        if rest >= 0.06 && held.filter({ $0 > first }).count >= 3 && previous != final && i - 1 > 0
          && abs(previous[0] - final[0]) > 4 && positions[i - 1].0 > action["t"].double + 0.05
        {
          let shift = max(abs(previous[0] - final[0]), abs(previous[1] - final[1]))
          a.defect(scenario, shift > 12 ? "two_step" : "nudge",
                   ["action": JSON(name), "label": JSON(label), "at": JSON(positions[i].0),
                    "rest": JSON(pythonRound(rest, 3)), "resting": previous.json, "final": final.json])
          break
        }
      }
    }
  }
}

/// Exactly one placeholder card per fullscreen window while the desktop shows; none without one.
func placeholders(_ action: JSON, _ settled: JSON, _ windowSamples: [JSON], _ frames: [Frame], _ a: Analysis) {
  let fullscreen = settled["fullscreen"].array
  let scenario = action["scenario"].string ?? "", name = action["action"].string ?? ""
  if frames.isEmpty && windowSamples.isEmpty { return }
  func cards(_ f: Frame) -> Int { f.rows[0].filter { $0.label == "ph" && $0.width > 40 }.count }
  let shown = frames.map(cards)
  let desktop = frames.filter { !$0.rows[1].contains { $0.label != "ph" && $0.width >= 1000 } }
  if fullscreen.isEmpty && shown.contains(where: { $0 != 0 }) {
    a.defect(scenario, "placeholder_orphan", ["action": JSON(name), "t": settled["t"], "cards": JSON(shown.max()!)])
  }
  if !fullscreen.isEmpty && !desktop.isEmpty, let most = desktop.map(cards).max(), most > fullscreen.count {
    a.defect(scenario, "placeholder_duplicate", ["action": JSON(name), "t": settled["t"], "cards": JSON(most)])
  }
}
