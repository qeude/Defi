// Summarize a script/perf_release.sh run: per-build P50/P95/P99, the PERFORMANCE.md budgets, and
// regressions of the candidate against the base beyond run-to-run noise.
// Usage: script/dev.sh perf-report RUN_DIR BASE_LABEL CANDIDATE_LABEL  (writes RUN_DIR/results.json and report.md)
import Foundation

// (key, status field or nil when measured by the fixture, P95 budget in ms or nil), in PERFORMANCE.md order.
let metrics: [(key: String, field: String?, budget: Double?)] = [
  ("plan", "inputPlan", 4.0), ("write", "inputWrite", nil), ("first_move", nil, 16.7),
  ("last_move", nil, 50.0), ("focus", "inputFocus", nil),
]
let labels = [
  "plan": "input to planned update", "write": "input to first AX write",
  "first_move": "input to first window move", "last_move": "input to last window move",
  "focus": "input to confirmed focus",
]
// A shift is a regression only when all three hold; see PERFORMANCE.md "Release performance check".
let relative = 0.25
let absoluteMs = 1.0
let gated = ["p50", "p95"]  // P99 of ~120 samples is the second-worst sample: reported, never flagged.
let percentiles = ["p50", "p95", "p99"]

// Accessibility work per round. These are counts, not percentiles: the same scenario does the same number
// of writes, load barely changes position writes, and a shift means the daemon asks the platform for more
// work. Only position writes are gated: size writes are a handful per round, and attribute reads follow the
// snapshot estimator, which load and caching move a lot.
let work: [(key: String, label: String, gated: Bool, pattern: String)] = [
  ("posWrites", "AX position writes", true, #"\bposWrites=(\d+)"#),
  ("sizeWrites", "AX size writes", false, #"\bsizeWrites=(\d+)"#),
  ("axReads", "AX attribute reads", false, #"\baxReads=(\d+)/(\d+)"#),
]
let workRelative = 0.10

struct ReportError: Error, CustomStringConvertible { let description: String }

struct Percentiles { var n: Int; var p: [String: Double] }

struct Round {
  var metrics: [String: Percentiles] = [:]
  var work: [String: Int] = [:]
  var idleCPUPercent: Double?
  var rssMiB: Double?
  var displayHz: String?

  var json: JSON {
    var fields = metrics.sorted { a, b in metricIndex(a.key) < metricIndex(b.key) }.map { key, value in
      (key, JSON.object([("n", .int(value.n))] + percentiles.map { ($0, JSON.double(value.p[$0]!)) }))
    }
    fields += workKeys.compactMap { key in self.work[key].map { (key, JSON.int($0)) } }
    if let idleCPUPercent, let rssMiB {
      fields += [("idle_cpu_percent", .double(idleCPUPercent)), ("rss_mib", .double(rssMiB))]
    }
    if let displayHz { fields.append(("display_hz", .string(displayHz))) }
    return .object(fields)
  }
}

let workKeys = work.map(\.key)
func metricIndex(_ key: String) -> Int { metrics.firstIndex { $0.key == key }! }

func groups(_ pattern: String, in text: String) -> [String]? {
  let regex = try! NSRegularExpression(pattern: pattern)
  let range = NSRange(text.startIndex..., in: text)
  guard let match = regex.firstMatch(in: text, range: range) else { return nil }
  return (1..<match.numberOfRanges).map { String(text[Range(match.range(at: $0), in: text)!]) }
}

func parseStatus(_ text: String) throws -> [String: Percentiles] {
  var values: [String: Percentiles] = [:]
  for case let (key, field?, _) in metrics {
    guard let g = groups(#"\b"# + field + #"N/P50/P95/P99=(\d+)/([\d.]+)/([\d.]+)/([\d.]+)"#, in: text) else {
      throw ReportError(description: "status lacks \(field)")
    }
    let p = try g.dropFirst().map { value in
      guard let number = Double(value) else { throw ReportError(description: "could not convert string to float: '\(value)'") }
      return number
    }
    values[key] = Percentiles(n: Int(g[0])!, p: Dictionary(uniqueKeysWithValues: zip(percentiles, p)))
  }
  return values
}

/// The daemon's percentile: the sample at rank ceil((n - 1) * p), 0 without samples.
func latencyPercentiles(_ samples: [Double]) -> Percentiles {
  let sorted = samples.sorted()
  let ranks = ["p50": 0.50, "p95": 0.95, "p99": 0.99]
  return Percentiles(n: sorted.count, p: ranks.mapValues { sorted.isEmpty ? 0 : sorted[Int((Double(sorted.count - 1) * $0).rounded(.up))] })
}

// Microsecond precision: uptimes are seconds, and the subtraction leaves binary noise in the last digits.
func milliseconds(_ seconds: Double) -> Double { (seconds * 1_000_000).rounded() / 1000 }

/// Times from each `focus-column` input, read from the daemon's diagnostics, to the first and last move the
/// fixture saw before the next command. The daemon's own observed metrics wait for its next frame read.
/// A command that moves no window gives no sample.
func parseMoves(commands: String, fixture: String) throws -> [String: Percentiles] {
  let inputs = commands.split(separator: "\n").compactMap { line -> Double? in
    guard let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
      record["kind"] as? String == "command", (record["command"] as? String)?.hasPrefix("focus-column") == true
    else { return nil }
    return record["uptimeSeconds"] as? Double
  }.sorted()
  guard let report = try? JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any],
    let events = report["events"] as? [[String: Any]]
  else { throw ReportError(description: "malformed fixture report") }
  let moves = events.compactMap { $0["kind"] as? String == "move" ? $0["at"] as? Double : nil }.sorted()
  var first: [Double] = [], last: [Double] = []
  for (index, input) in inputs.enumerated() {
    let end = index + 1 < inputs.count ? inputs[index + 1] : .infinity
    let inside = moves.filter { $0 >= input && $0 < end }
    guard let a = inside.first, let b = inside.last else { continue }
    first.append(milliseconds(a - input))
    last.append(milliseconds(b - input))
  }
  return ["first_move": latencyPercentiles(first), "last_move": latencyPercentiles(last)]
}

// Python's round(x, digits): the decimal nearest to the exact binary value, read back as a double.
func roundPy(_ value: Double, _ digits: Int) -> Double { Double(String(format: "%.\(digits)f", value))! }

func parseIdle(_ text: String, into round: inout Round) throws {
  let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
  guard parts.count == 3, let before = Double(parts[0]), let after = Double(parts[1]), let rssKB = Int(parts[2]) else {
    throw ReportError(description: "malformed idle sample: \(text)")
  }
  round.idleCPUPercent = roundPy((after - before) / 10 * 100, 2)
  round.rssMiB = roundPy(Double(rssKB) / 1024, 1)
}

func parseWork(_ text: String) -> [String: Int] {
  var counts: [String: Int] = [:]
  for item in work {
    if let g = groups(item.pattern, in: text) { counts[item.key] = g.reduce(0) { $0 + Int($1)! } }
  }
  return counts
}

/// Rounds of a build, and the stems of rounds left out because the daemon planned no command in them.
func loadRounds(_ out: URL, _ label: String) throws -> (rounds: [Round], empty: [String]) {
  // A plain glob would let label v0.8.0 also match v0.8.0-3-gabc-1.status.
  let stemPattern = try! NSRegularExpression(pattern: "^" + NSRegularExpression.escapedPattern(for: label) + #"-\d+$"#)
  let names = (try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []
  let stems = names.filter { $0.hasSuffix(".status") }.map { String($0.dropLast(".status".count)) }
    .filter { stemPattern.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
    .sorted { Int($0.split(separator: "-").last!)! < Int($1.split(separator: "-").last!)! }
  var rounds: [Round] = [], empty: [String] = []
  for stem in stems {
    func read(_ suffix: String) throws -> String {
      try String(contentsOf: out.appendingPathComponent(stem + suffix), encoding: .utf8)
    }
    let text = try read(".status")
    var round = Round(metrics: try parseStatus(text), work: parseWork(text))
    if round.metrics["plan"]!.n == 0 {
      empty.append(stem)
      continue
    }
    round.metrics.merge(try parseMoves(commands: read(".commands"), fixture: read(".fixture"))) { $1 }
    let idle = out.appendingPathComponent(stem + ".idle")
    if FileManager.default.fileExists(atPath: idle.path) {
      try parseIdle(try String(contentsOf: idle, encoding: .utf8), into: &round)
    }
    round.displayHz = groups(#"\bdisplayHz=(\S+)"#, in: text)?[0]
    rounds.append(round)
  }
  if rounds.isEmpty { throw ReportError(description: "no rounds for \(label)") }
  return (rounds, empty)
}

// statistics.median: the middle value, or the mean of the two middle values.
func median(_ values: [Double]) -> Double {
  let sorted = values.sorted()
  let mid = sorted.count / 2
  return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}

// statistics.median of ints stays an int for an odd count; JSON keeps that distinction.
func medianJSON(_ values: [Int]) -> JSON {
  values.count % 2 == 1 ? .int(values.sorted()[values.count / 2]) : .double(median(values.map(Double.init)))
}

struct Summary { var median: Double; var min: Double; var max: Double }

func summary(_ rounds: [Round], _ key: String, _ percentile: String) throws -> Summary {
  // The daemon prints 0.00 for a metric without samples; that round says nothing about it.
  let values = rounds.compactMap { $0.metrics[key]!.n != 0 ? $0.metrics[key]!.p[percentile]! : nil }
  if values.isEmpty { throw ReportError(description: "no \(key) samples in any round") }
  return Summary(median: median(values), min: values.min()!, max: values.max()!)
}

typealias Shift = (key: String, percentile: String, base: Double, candidate: Double)

/// Gated percentiles whose candidate shift exceeds noise.
func compare(_ base: [Round], _ candidate: [Round]) throws -> [Shift] {
  var found: [Shift] = []
  for (key, _, _) in metrics {
    for percentile in gated {
      let b = try summary(base, key, percentile), c = try summary(candidate, key, percentile)
      if c.median > b.median * (1 + relative) && c.median - b.median > absoluteMs && c.min > b.max {
        found.append((key, percentile, b.median, c.median))
      }
    }
  }
  return found
}

typealias WorkShift = (key: String, label: String, base: [Int], candidate: [Int])

/// Counts whose every candidate round is higher than every base round, by more than workRelative.
func compareWork(_ base: [Round], _ candidate: [Round]) -> [WorkShift] {
  var found: [WorkShift] = []
  for item in work where item.gated {
    let b = base.compactMap { $0.work[item.key] }, c = candidate.compactMap { $0.work[item.key] }
    if b.isEmpty || c.isEmpty { continue }
    if c.min()! > b.max()!
      && median(c.map(Double.init)) > median(b.map(Double.init)) * (1 + workRelative)
    {
      found.append((item.key, item.label, b, c))
    }
  }
  return found
}

// Python's format(x, 'g'), which matches C's %g for finite values.
func g(_ value: Double) -> String { String(format: "%g", value) }
func g(_ value: Int) -> String { g(Double(value)) }
func f2(_ value: Double) -> String { String(format: "%.2f", value) }

func workRows(_ builds: [String: [Round]], _ base: String, _ candidate: String) -> [String] {
  var rows: [String] = []
  for item in work {
    let values = [base, candidate].map { build in builds[build]!.compactMap { $0.work[item.key] } }
    if values.contains(where: \.isEmpty) { continue }
    let cells = values.map { g(median($0.map(Double.init))) }
    rows.append(
      "| \(item.label) | \(cells[0]) | \(cells[1]) | "
        + "\(g(values[0].min()!))–\(g(values[0].max()!)) → \(g(values[1].min()!))–\(g(values[1].max()!)) |")
  }
  return rows
}

/// What no rule gates but still rose by more than workRelative: a "no regression" verdict must not hide it.
func ungatedRises(_ base: [Round], _ candidate: [Round]) -> [String] {
  var rows: [(label: String, base: [Double], candidate: [Double], unit: String)] = [
    ("Idle CPU", base.compactMap(\.idleCPUPercent), candidate.compactMap(\.idleCPUPercent), " %")
  ]
  for item in work where !item.gated {
    rows.append((item.label, base.compactMap { $0.work[item.key].map(Double.init) },
                 candidate.compactMap { $0.work[item.key].map(Double.init) }, ""))
  }
  return rows.compactMap { row in
    guard !row.base.isEmpty, !row.candidate.isEmpty, median(row.candidate) > median(row.base) * (1 + workRelative) else { return nil }
    let apart = row.candidate.min()! > row.base.max()! ? "every candidate round is above every base round" : "rounds overlap"
    return "- \(row.label): \(g(median(row.base))) → \(g(median(row.candidate)))\(row.unit) (\(apart))"
  }
}

func report(
  _ meta: [(String, JSON)], _ builds: [String: [Round]], _ base: String, _ candidate: String, empty: [String]
) throws -> (
  String, [Shift], [WorkShift]
) {
  let metaText = Dictionary(meta.map { ($0.0, $0.1.text) }, uniquingKeysWith: { $1 })
  for key in ["measured_at", "host", "rounds", "navigations", "windows"] where metaText[key] == nil {
    throw ReportError(description: "meta.json lacks \(key)")
  }
  func m(_ key: String) -> String { metaText[key]! }
  let bRounds = builds[base]!, cRounds = builds[candidate]!
  let regressions = try compare(bRounds, cRounds)
  // compare() returns (key, percentile, worse, better) here, so swap back to base → candidate.
  let improvements = try compare(cRounds, bRounds).map { ($0.key, $0.percentile, $0.candidate, $0.base) as Shift }
  var lines = [
    "# Release performance: \(candidate) vs \(base)", "",
    "Measured \(m("measured_at")) on \(m("host")), "
      + "\(m("rounds")) alternating rounds per build of \(m("navigations")) `focus-column` "
      + "navigations across \(m("windows")) fixture windows. Values are medians of per-round "
      + "percentiles in ms, with the per-round range for P95. Input is IPC receipt, not a hardware event. "
      + "Window moves are the fixture's own `windowDidMove` times.", "",
    "| Metric | P95 budget | \(base) P50 / P95 / P99 | \(candidate) P50 / P95 / P99 | P95 range base → candidate | Samples per round |",
    "| --- | ---: | ---: | ---: | ---: | ---: |",
  ]
  var over: [String] = []
  for (key, _, budget) in metrics {
    let cells = try [bRounds, cRounds].map { rounds in
      try percentiles.map { f2(try summary(rounds, key, $0).median) }.joined(separator: " / ")
    }
    let bp = try summary(bRounds, key, "p95"), cp = try summary(cRounds, key, "p95")
    if let budget, cp.median > budget {
      over.append("\(labels[key]!) P95 \(f2(cp.median)) ms > \(g(budget)) ms")
    }
    let samples = median((bRounds + cRounds).map { Double($0.metrics[key]!.n) })
    let budgetCell = budget.flatMap { $0 != 0 ? "≤ \(g($0))" : nil } ?? "—"
    lines.append(
      "| \(labels[key]!) | \(budgetCell) | \(cells[0]) | \(cells[1]) | "
        + "\(f2(bp.min))–\(f2(bp.max)) → \(f2(cp.min))–\(f2(cp.max)) | \(g(samples)) |")
  }
  lines += ["", "| Idle after settling (10 s) | CPU % | RSS MiB |", "| --- | ---: | ---: |"]
  for label in [base, candidate] {
    let rounds = builds[label]!.filter { $0.idleCPUPercent != nil }
    if !rounds.isEmpty {
      lines.append(
        "| \(label) | \(f2(median(rounds.map { $0.idleCPUPercent! }))) | "
          + "\(String(format: "%.1f", median(rounds.map { $0.rssMiB! }))) |")
    }
  }
  let rows = workRows(builds, base, candidate)
  if !rows.isEmpty {
    lines += ["", "| Accessibility work per round | \(base) | \(candidate) | Range base → candidate |",
              "| --- | ---: | ---: | --- |"] + rows
  }
  if !empty.isEmpty {
    lines += ["", "Left out, because the daemon planned no command in them: \(empty.joined(separator: ", "))."]
  }
  lines += ["", "## Verdict", ""]
  func describe(_ items: [Shift]) -> [String] {
    items.map { "- \(labels[$0.key]!) \($0.percentile.uppercased()): \(f2($0.base)) → \(f2($0.candidate)) ms" }
  }
  lines += regressions.isEmpty
    ? ["No regression beyond noise."]
    : ["**Regression beyond noise** (blocks promotion until explained):"] + describe(regressions)
  if !improvements.isEmpty { lines += ["", "Improvements beyond noise:"] + describe(improvements) }
  lines += ["", over.isEmpty ? "The candidate meets every P95 budget." : "Over budget for the candidate:"]
    + over.map { "- \($0)" }
  let workShift = compareWork(bRounds, cRounds)
  if !workShift.isEmpty {
    lines += ["", "**More Accessibility work per round than the base** (blocks promotion until explained):"]
      + workShift.map { "- \($0.label): \(g(median($0.base.map(Double.init)))) → \(g(median($0.candidate.map(Double.init))))" }
  }
  let rises = ungatedRises(bRounds, cRounds)
  if !rises.isEmpty {
    lines += ["", "**Higher than the base, and not covered by the verdict** (report them first):"] + rises
  }
  lines += ["", "Noise rule: a P50 or P95 shift counts only when the median moves by more than "
    + "\(String(format: "%.0f%%", relative * 100)) and \(g(absoluteMs)) ms and every candidate round is worse than every base round. "
    + "A position-write count counts only when it moves by more than \(String(format: "%.0f%%", workRelative * 100)) "
    + "and every candidate round is above every base round."]
  return (lines.joined(separator: "\n") + "\n", regressions, workShift)
}

public enum PerfReport {
  public static func main(_ arguments: [String]) {
    let args = ["perf_report"] + arguments
    guard args.count == 4 else {
      FileHandle.standardError.write(Data("Usage: perf_report RUN_DIR BASE_LABEL CANDIDATE_LABEL  (writes RUN_DIR/results.json and report.md)\n".utf8))
      exit(1)
    }
    do { try run(URL(fileURLWithPath: args[1]), args[2], args[3]) } catch {
      FileHandle.standardError.write(Data("perf_report: \(error)\n".utf8))
      exit(1)
    }
  }

  static func run(_ run: URL, _ base: String, _ candidate: String) throws {
    guard case .object(var meta) = try JSON.parse(try String(contentsOf: run.appendingPathComponent("meta.json"), encoding: .utf8)),
      let buildsIndex = meta.firstIndex(where: { $0.0 == "builds" }), case .object(var buildFields) = meta[buildsIndex].1
    else { throw ReportError(description: "meta.json lacks builds") }
    meta.remove(at: buildsIndex)
    var builds: [String: [Round]] = [:], empty: [String] = []
    for (index, (label, info)) in buildFields.enumerated() {
      guard case .object(let fields) = info else { throw ReportError(description: "build \(label) is not an object") }
      let (rounds, emptyRounds) = try loadRounds(run.appendingPathComponent("out"), label)
      empty += emptyRounds
      builds[label] = rounds
      buildFields[index].1 = .object(fields.filter { $0.0 != "rounds" } + [("rounds", .array(rounds.map(\.json)))])
    }
    guard builds[base] != nil, builds[candidate] != nil else {
      throw ReportError(description: "meta.json has no build \(builds[base] == nil ? base : candidate)")
    }
    let (text, regressions, workShift) = try report(meta, builds, base, candidate, empty: empty)
    var results: [(String, JSON)] = [("schema", .int(1))]
    for (key, value) in meta + [("base", .string(base)), ("candidate", .string(candidate)), ("builds", .object(buildFields))] {
      // A dict merge keeps a repeated key at its first position.
      if let index = results.firstIndex(where: { $0.0 == key }) { results[index].1 = value } else { results.append((key, value)) }
    }
    results += [
      ("empty_rounds", .array(empty.map(JSON.string))),
      ("noise", .object([("relative", .double(relative)), ("absolute_ms", .double(absoluteMs)),
                         ("gated", .array(gated.map(JSON.string))), ("work_relative", .double(workRelative))])),
      ("regressions", .array(regressions.map {
        .object([("metric", .string($0.key)), ("percentile", .string($0.percentile)),
                 ("base_ms", .double($0.base)), ("candidate_ms", .double($0.candidate))])
      })),
      ("work_shifts", .array(workShift.map {
        .object([("metric", .string($0.key)), ("base", medianJSON($0.base)), ("candidate", medianJSON($0.candidate))])
      })),
    ]
    try (JSON.object(results).dump() + "\n").write(to: run.appendingPathComponent("results.json"), atomically: true, encoding: .utf8)
    try text.write(to: run.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
    print(text)
  }
}
