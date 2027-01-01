// Render cadence, hitches and causes per action, from xctrace exports and the workload's marks.
import Foundation

let systemSpikeMS = 30.0
let smoothMS = 10.0
/// One refresh interval when the renders do not show the display's rate.
let defaultFrameMS = 1000 / 120.0
let nativeSpanS = 1.5
let nativeQuietS = 0.1

/// (seconds, action); a nil action ends the workload step before it.
typealias Mark = (at: Double, action: String?)
typealias Span = (start: Double, end: Double)
typealias Cause = (name: String, begin: Double, end: Double)

// MARK: XML

/// An element as ElementTree sees it: `text` is the text before its first child.
final class Node {
  let name: String
  let attributes: [String: String]
  var text: String?
  var children: [Node] = []
  init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }

  /// ElementTree's iter(name): this element and its descendants in document order.
  func iter(_ name: String) -> [Node] {
    var found: [Node] = []
    func walk(_ node: Node) {
      if node.name == name { found.append(node) }
      node.children.forEach(walk)
    }
    walk(self)
    return found
  }

  func allDescendants() -> [Node] {
    var found: [Node] = []
    func walk(_ node: Node) { found.append(node); node.children.forEach(walk) }
    walk(self)
    return found
  }

  func find(_ name: String) -> Node? { children.first { $0.name == name } }
  subscript(attribute: String) -> String? { attributes[attribute] }
}

final class TreeBuilder: NSObject, XMLParserDelegate {
  var stack: [Node] = []
  var root: Node?

  func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
              attributes: [String: String] = [:]) {
    let node = Node(name, attributes)
    stack.last?.children.append(node)
    if root == nil { root = node }
    stack.append(node)
  }

  func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
    stack.removeLast()
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    guard let node = stack.last, node.children.isEmpty else { return }
    node.text = (node.text ?? "") + string
  }
}

func parseXML(_ path: String) throws -> Node {
  guard let parser = XMLParser(contentsOf: URL(fileURLWithPath: path)) else { throw ProbeError("cannot read \(path)") }
  let builder = TreeBuilder()
  parser.delegate = builder
  guard parser.parse(), let root = builder.root else {
    throw ProbeError("\(path): \(parser.parserError?.localizedDescription ?? "not XML")")
  }
  return root
}

/// An exported xctrace table's rows as dicts, resolving its id/ref sharing.
func rows(_ path: String) throws -> [[String: Node]] {
  let root = try parseXML(path)
  let columns = root.iter("col").map { $0.find("mnemonic").map { $0.text ?? "" } }
  var ids: [String: Node] = [:]
  var result: [[String: Node]] = []
  for row in root.iter("row") {
    for element in row.allDescendants() {
      if let id = element["id"] { ids[id] = element }
    }
    let values = try row.children.map { e in
      guard let ref = e["ref"] else { return e }
      guard let target = ids[ref] else { throw ProbeError("\(path): unknown ref \(ref)") }
      return target
    }
    var dict: [String: Node] = [:]
    for (column, value) in zip(columns, values) { if let column { dict[column] = value } }
    result.append(dict)
  }
  return result
}

// MARK: Analysis

func comparePython(_ a: String, _ b: String) -> Bool {
  a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars)
}

/// Union of [begin, end] spans from (seconds, 'begin'|'end', key) signposts, sorted by time.
func motionWindows(_ signposts: [(at: Double, edge: String, key: String)]) -> [Span] {
  var spans: [Span] = []
  var openAt: [String: Double] = [:]
  let sorted = signposts.sorted { a, b in
    if a.at != b.at { return a.at < b.at }
    if a.edge != b.edge { return comparePython(a.edge, b.edge) }
    return comparePython(a.key, b.key)
  }
  for (at, edge, key) in sorted {
    if edge == "begin" {
      if openAt[key] == nil { openAt[key] = at }
    } else if let start = openAt.removeValue(forKey: key) {
      spans.append((start, at))
    }
  }
  var merged: [Span] = []
  for (start, end) in spans.sorted(by: { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }) {
    if let last = merged.last, start <= last.end {
      merged[merged.count - 1] = (last.start, max(last.end, end))
    } else {
      merged.append((start, end))
    }
  }
  return merged
}

/// Per window, ms gaps from its start to each render inside it, with the ms offset of each
/// gap's end from the window start, and its first render or nil; renders merged within 2 ms.
func renderGaps(_ windows: [Span], _ renders: [Double]) -> [(start: Double, gaps: [(gap: Double, offset: Double)], first: Double?)] {
  let renders = renders.sorted()
  let merged = renders.indices.filter { $0 == 0 || renders[$0] - renders[$0 - 1] > 0.002 }.map { renders[$0] }
  return windows.map { start, end in
    let inside = merged.filter { start <= $0 && $0 <= end }
    // The motion's end closes the last gap: renders that stop early are missing frames.
    let tail = inside.isEmpty || end - inside.last! > 0.002 ? [end] : []
    let points = [start] + inside.filter { $0 > start } + tail
    let gaps = zip(points, points.dropFirst()).map { a, b in ((b - a) * 1e3, (b - start) * 1e3) }
    return (start, gaps, inside.first)
  }
}

/// The median render gap, when it reads as a refresh rate between 60 and 240 Hz.
func frameInterval(_ gaps: [Double]) -> Double {
  guard gaps.count >= 8 else { return defaultFrameMS }
  let sorted = gaps.sorted()
  let median = sorted[sorted.count / 2]
  return (1000 / 240.0 ... 1000 / 60.0).contains(median) ? median : defaultFrameMS
}

/// Per native action mark, its animation: from the first render within NATIVE_SPAN_S to the last
/// render before NATIVE_QUIET_S without one.
func nativeWindows(_ marks: [Mark], _ renders: [Double]) -> [Span] {
  let renders = renders.sorted()
  var windows: [Span] = []
  for (at, action) in marks {
    let inside = renders.filter { at <= $0 && $0 <= at + nativeSpanS }
    if action == nil || inside.isEmpty { continue }
    let end = zip(inside, inside.dropFirst()).first { a, b in b - a > nativeQuietS }?.0 ?? inside.last!
    windows.append((inside[0], end))
  }
  return windows
}

/// Names of the (name, begin, end) intervals that overlap [start, end], in their first order.
func overlapping(_ causes: [Cause], _ start: Double, _ end: Double) -> [String] {
  var names: [String] = []
  for cause in causes where cause.begin <= end && cause.end >= start && !names.contains(cause.name) {
    names.append(cause.name)
  }
  return names
}

/// The action whose mark is the latest at or before `at`.
func owner(_ marks: [Mark], _ at: Double) -> String? {
  var name: String?
  for (when, action) in marks {
    if when > at { break }
    name = action
  }
  return name
}

func sortedMarks(_ marks: [Mark]) -> [Mark] {
  // Python's stable sort on the time alone.
  marks.enumerated().sorted { $0.element.at != $1.element.at ? $0.element.at < $1.element.at : $0.offset < $1.offset }
    .map(\.element)
}

private func increment(_ entry: inout Object, _ key: String, by n: Int = 1) {
  if case let .int(v)? = entry[key] { entry[key] = .int(v + n) } else { entry[key] = .int(n) }
}

private func append(_ entry: inout Object, _ key: String, _ value: JSON) {
  entry[key] = .array((entry[key]?.array ?? []) + [value])
}

/// Per action: render gaps inside its animations and hitches after its mark, and with `causes`
/// ((name, begin, end) intervals) the Defi work overlapping each late gap.
/// `marks` are (seconds, action); everything shares one clock.
func attribute(_ marks: [Mark], _ windows: [Span], _ renders: [Double], _ hitches: [(start: Double, ms: Double)],
               _ causes: [Cause]? = nil, timelines: Bool) -> Object {
  let marks = sortedMarks(marks)
  // A nil mark ends the workload: fixture teardown after it belongs to no action.
  var result = Object()
  for (_, action) in marks {
    guard let action else { continue }
    result[action] = .object(Object([("events", 0), ("gaps", 0), ("smooth", 0), ("spikes", 0), ("worst_ms", 0.0),
                                     ("hitches", 0), ("animations", 0), ("severe_gaps", 0), ("hitch_time_ms", 0.0)]))
  }
  for (_, action) in marks {
    guard let action else { continue }
    var entry = result[action]!.object!
    increment(&entry, "events")
    result[action] = .object(entry)
  }
  let cadence = renderGaps(windows, renders)
  let frameMS = frameInterval(cadence.flatMap { $0.gaps.map(\.gap) })
  // Two refresh intervals: one dropped frame.
  let lateMS = 2 * frameMS
  for (start, gaps, first) in cadence {
    guard let action = owner(marks, start) else { continue }
    var entry = result[action]!.object!
    increment(&entry, "animations")
    // From the action's mark, not the signpost: a motion that starts late must not look on time.
    if let first {
      let marked = marks.filter { $0.at <= start }.map(\.at).max()!
      append(&entry, "first_ms", .double(pyRound((first - marked) * 1e3, 1)))
    }
    if timelines {
      append(&entry, "timelines", .array(gaps.map { .double(pyRound($0.offset, 1)) }))
    }
    for (gap, offset) in gaps {
      if timelines, gap > lateMS {
        // [from, to, "cause from-to", ...] in ms after the motion began.
        let end = start + offset / 1e3, begin = end - gap / 1e3
        let during = (causes ?? []).filter { $0.begin <= end && $0.end >= begin }.map {
          JSON.string("\($0.name) \(Int((($0.begin - start) * 1e3).rounded()))-\(Int((($0.end - start) * 1e3).rounded()))")
        }
        append(&entry, "late", .array([.double(pyRound(offset - gap, 1)), .double(pyRound(offset, 1))] + during))
      }
      if gap > lateMS {
        entry["hitch_time_ms"] = .double(pyRound(entry["hitch_time_ms"]!.number! + gap - frameMS, 2))
      }
      if let causes, gap > lateMS {
        var late = entry["late_causes"]?.object ?? Object()
        let at = start + offset / 1e3
        let names = overlapping(causes, at - gap / 1e3, at)
        // A spike under Defi's own work is a stall Defi caused, not the system noise `spikes` counts.
        if gap > systemSpikeMS, !names.isEmpty { increment(&entry, "severe_gaps") }
        for name in names.isEmpty ? ["no Defi event"] : names { increment(&late, name) }
        entry["late_causes"] = .object(late)
        increment(&entry, "late_gaps")
      }
      if gap > smoothMS { append(&entry, "late_at_ms", .int(pyRound(offset))) }
      if gap > systemSpikeMS {
        increment(&entry, "spikes")
        append(&entry, "spikes_at", [.double(pyRound(gap, 1)), .int(pyRound(offset))])
        continue
      }
      increment(&entry, "gaps")
      increment(&entry, "smooth", by: gap <= smoothMS ? 1 : 0)
      entry["worst_ms"] = .double(pyRound(max(entry["worst_ms"]!.number!, gap), 2))
    }
    result[action] = .object(entry)
  }
  for (start, duration) in hitches {
    if let action = owner(marks, start), !action.isEmpty, duration <= systemSpikeMS {
      var entry = result[action]!.object!
      increment(&entry, "hitches")
      result[action] = .object(entry)
    }
  }
  return result
}

/// Python's datetime.fromisoformat(text with Z as +00:00).timestamp(), for xctrace's start-date.
func isoTimestamp(_ text: String) throws -> Double {
  let pattern = #"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:\d{2})$"#
  let regex = try NSRegularExpression(pattern: pattern)
  let ns = text as NSString
  guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
    throw ProbeError("unexpected start-date \(text)")
  }
  func group(_ i: Int) -> String? {
    m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i))
  }
  let (y, mo, d) = (Int(group(1)!)!, Int(group(2)!)!, Int(group(3)!)!)
  // Days from the civil date (Howard Hinnant's algorithm).
  let yy = mo <= 2 ? y - 1 : y
  let era = (yy >= 0 ? yy : yy - 399) / 400
  let yoe = yy - era * 400
  let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
  let days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
  var seconds = days * 86400 + Int(group(4)!)! * 3600 + Int(group(5)!)! * 60 + Int(group(6)!)!
  let zone = group(8)!
  if zone != "Z" {
    let sign = zone.hasPrefix("-") ? -1 : 1
    let parts = zone.dropFirst().split(separator: ":").map { Int($0)! }
    seconds -= sign * (parts[0] * 3600 + parts[1] * 60)
  }
  let fraction = (group(7) ?? "").padding(toLength: 6, withPad: "0", startingAt: 0)
  // Exact microseconds, then one correctly rounded division, as timedelta.total_seconds() does.
  return Double(seconds * 1_000_000 + Int(fraction)!) / 1e6
}

func analyze(_ directory: String, _ marks: [Mark], native: Bool = false, timelines: Bool) throws -> (Object, Int) {
  let toc = try parseXML(directory + "/toc.xml")
  guard let date = toc.iter("start-date").first?.text else { throw ProbeError("no start-date in toc.xml") }
  let base = try isoTimestamp(date)
  var signposts: [(at: Double, edge: String, key: String)] = []
  var causes: [Cause] = []
  var opened: [String: Double] = [:]
  let message = try NSRegularExpression(pattern: #"(begin|end) (\S+ \d+)"#)
  func time(_ node: Node?) throws -> Int {
    guard let text = node?.text, let value = Int(text) else { throw ProbeError("bad time in \(directory)") }
    return value
  }
  for row in try rows(directory + "/signposts.xml") {
    let at = Double(try time(row["time"])) / 1e9 + base
    let kind = row["event-type"]?["fmt"] ?? "", name = row["name"]?["fmt"] ?? "", subsystem = row["subsystem"]?["fmt"] ?? ""
    if ["begin", "end"].contains(kind.lowercased()) {
      // The Hitches template also records other processes' State Reporting intervals.
      guard let identifier = row["identifier"] else { throw ProbeError("signpost without identifier") }
      let key = name + "\u{0}" + (identifier["fmt"] ?? "\u{1}")
      if subsystem != "com.qeude.defi" {
      } else if kind.lowercased() == "begin" {
        opened[key] = at
      } else if let begin = opened.removeValue(forKey: key) {
        causes.append((name, begin, at))
      }
      continue
    }
    let text = row["message"]?["fmt"] ?? ""
    let range = NSRange(location: 0, length: (text as NSString).length)
    if let m = message.firstMatch(in: text, options: .anchored, range: range) {
      let ns = text as NSString
      signposts.append((at, ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2))))
    }
  }
  var byDisplay: [(display: String?, times: [Double])] = []
  for row in try rows(directory + "/renders.xml") {
    let display = row["display"]?["fmt"]
    let at = Double(try time(row["start"])) / 1e9 + base
    if let i = byDisplay.firstIndex(where: { $0.display == display }) { byDisplay[i].times.append(at) }
    else { byDisplay.append((display, [at])) }
  }
  let windows = motionWindows(signposts)
  let spans = native ? marks.filter { !($0.action ?? "").isEmpty }.map { ($0.at, $0.at + nativeSpanS) } : windows
  func inside(_ times: [Double]) -> Int { times.filter { t in spans.contains { $0.0 <= t && t <= $0.1 } }.count }
  // shortcut: the display that renders most during motions, right for the one-display runs the
  // probe makes; match the workload display's ID once two-display runs are measured.
  var renders: [Double] = []
  var best = -1
  for (_, times) in byDisplay {
    let n = inside(times)
    if n > best { best = n; renders = times }
  }
  var hitchStarts: [Int] = []
  var hitchMS: [Int: Double] = [:]
  for row in try rows(directory + "/hitches.xml") {
    let start = try time(row["start"])
    if hitchMS[start] == nil { hitchStarts.append(start) }
    hitchMS[start] = Double(try time(row["duration"])) / 1e6
  }
  let hitches = hitchStarts.map { (Double($0) / 1e9 + base, hitchMS[$0]!) }
  // Old builds emit no cause signposts: every late gap would read "no Defi event".
  var result = attribute(marks, native ? nativeWindows(marks, renders) : windows, renders, hitches,
                         causes.isEmpty ? nil : causes, timelines: timelines)
  if native {
    let sorted = sortedMarks(marks)
    for (start, _) in windows {
      if let action = owner(sorted, start), var entry = result[action]?.object {
        increment(&entry, "defi_motions")
        result[action] = .object(entry)
      }
    }
  }
  return (result, signposts.count)
}

/// Self and inclusive sample counts per function, and inclusive counts of Defi's own functions.
func profileSummary(_ path: String, top: Int = 60) throws -> Object {
  let root = try parseXML(path)
  var binaries: [String: String] = [:]
  for b in root.iter("binary") { if let id = b["id"], !id.isEmpty { binaries[id] = b["name"] } }
  var names: [String: String] = [:]
  var owned = Set<String>()
  for frame in root.iter("frame") {
    guard let id = frame["id"], !id.isEmpty else { continue }
    names[id] = [frame["name"], frame["addr"]].compactMap { $0 }.first { !$0.isEmpty } ?? "?"
    if let binary = frame.find("binary"), let key = binary["ref"].flatMap({ $0.isEmpty ? nil : $0 }) ?? binary["id"],
       binaries[key] == "defi-daemon" {
      owned.insert(id)
    }
  }
  var stacks: [String: Node] = [:]
  for b in root.iter("tagged-backtrace") { if let id = b["id"], !id.isEmpty { stacks[id] = b } }
  var leaf = Ordered(), total = Ordered(), own = Ordered()
  for row in root.iter("row") {
    guard var stack = row.find("tagged-backtrace") else { continue }
    if let ref = stack["ref"], !ref.isEmpty {
      guard let target = stacks[ref] else { continue }
      stack = target
    }
    let ids: [String?] = stack.iter("frame").map { f in f["ref"].flatMap { $0.isEmpty ? nil : $0 } ?? f["id"] }
    guard let first = ids.first else { continue }
    leaf.add(first.flatMap { names[$0] } ?? "?")
    var seen = Set<String>()
    for id in ids {
      let name = id.flatMap { names[$0] } ?? "?"
      if seen.insert(name).inserted { total.add(name) }
    }
    seen = []
    for case let id? in ids where owned.contains(id) && !names[id]!.contains("thunk") {
      if seen.insert(names[id]!).inserted { own.add(names[id]!) }
    }
  }
  return Object([("samples", .int(leaf.counts.values.reduce(0, +))), ("self", leaf.top(top)),
                 ("inclusive", total.top(top)), ("defi", own.top(top))])
}

/// Counts in first-seen order; top(n) sorts by count, ties in that order.
struct Ordered {
  var keys: [String] = []
  var counts: [String: Int] = [:]
  mutating func add(_ key: String) {
    if counts[key] == nil { keys.append(key) }
    counts[key, default: 0] += 1
  }
  func top(_ n: Int) -> JSON {
    let order = keys.enumerated().sorted { a, b in
      counts[a.element]! != counts[b.element]! ? counts[a.element]! > counts[b.element]! : a.offset < b.offset
    }
    return .array(order.prefix(n).map { [.string($0.element), .int(counts[$0.element]!)] })
  }
}
