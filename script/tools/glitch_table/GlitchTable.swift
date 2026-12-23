// Prints defect counts and daemon counters per scenario for glitch_bench runs side by side.
// Usage: script/dev.sh glitch-table [--floors FILE] BASE=RUN_DIR CAND=RUN_DIR [...]   (RUN_DIR holds summary.json)
//        script/dev.sh glitch-table noise [--out FILE] RUN_DIR RUN_DIR [...]
// `noise` reads A/A runs (one build, several trials) and writes each scenario's spread of every defect kind
// and counter to FILE, by default ~/Library/Caches/defi-dev/floors/glitch-desktop.json: one file per machine,
// shared by every worktree. With floors (that file when present), each candidate gets a verdict against the
// first run from a single trial each: worse or better only beyond the floor and outside the A/A range, so derive
// floors from the current base (6 or more runs: 3 flagged noise as regressions). A kind or counter never seen
// in the A/A runs has a floor of 0. Runs whose hostload.txt (script/glitch.sh) rose above the host's
// core count get a warning: other agents' builds load the host and inflate defects.
import Foundation

public enum GlitchTable {
  static let defaultFloors = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Caches/defi-dev/floors/glitch-desktop.json").path

  public static func main(_ arguments: [String]) throws {
    var args = arguments
    let noise = args.first == "noise"
    if noise { args.removeFirst() }
    var floorsPath: String?
    var paths: [String] = []
    while !args.isEmpty {
      let arg = args.removeFirst()
      if arg == "--floors" || arg == "--out" {
        guard !args.isEmpty else { throw TableError("\(arg) needs a file") }
        floorsPath = args.removeFirst()
      } else {
        paths.append(arg)
      }
    }
    if noise {
      guard paths.count >= 2 else { throw TableError("noise needs two or more A/A run directories") }
      try writeFloors(paths.map { try Run(label: URL(fileURLWithPath: $0).lastPathComponent, directory: $0) }, to: floorsPath ?? defaultFloors)
      return
    }
    let runs = try paths.map { argument in
      let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
      guard parts.count == 2 else { throw TableError("expected LABEL=RUN_DIR, got \(argument)") }
      return try Run(label: parts[0], directory: parts[1])
    }
    let path = floorsPath ?? defaultFloors
    let floors: Floors? = floorsPath != nil || FileManager.default.fileExists(atPath: path) ? try Floors(path) : nil
    table(runs, floors)
    if let floors { print("\nfloors: \(path) (\(floors.runs) A/A runs)") } else if runs.count > 1 {
      print("\nno verdict: no floors; run `script/dev.sh glitch-table noise RUN_DIR...` on A/A runs first")
    }
    warnLoad(runs)
  }

  static func table(_ runs: [Run], _ floors: Floors?) {
    let verdicts = floors != nil && runs.count > 1
    print("| scenario | metric | " + runs.map(\.label).joined(separator: " | ") + " |" + (verdicts ? " floor | verdict |" : ""))
    print("|---|---|" + String(repeating: "---:|", count: runs.count) + (verdicts ? "---:|---|" : ""))
    var worse: [String: [String]] = [:]
    for scenario in Set(runs.flatMap { $0.scenarios.keys }).sorted() {
      let kinds = Set(runs.flatMap { $0.scenarios[scenario]?.keys.map { $0 } ?? [] }).subtracting(["checks", "defects"]).sorted()
      let names = Set(runs.flatMap { $0.counters[scenario]?.keys.map { $0 } ?? [] }).sorted()
      for metric in kinds + ["defects"] + names.map({ "counter " + $0 }) {
        let values = runs.map { $0.value(scenario, metric) }
        guard values.contains(where: { ($0 ?? 0) != 0 }) else { continue }
        var row = "| \(scenario) | \(metric) | " + values.map { $0.map(String.init) ?? "—" }.joined(separator: " | ") + " |"
        if verdicts, let range = floors!.range(scenario, metric) {
          let floor = range[1] - range[0]
          var notes: [String] = []
          for (run, value) in zip(runs, values).dropFirst() {
            guard let base = values[0], let value else { continue }
            let delta = value - base
            if delta > floor && value > range[1] {
              notes.append("\(run.label) worse")
              if metric != "defects" { worse[run.label, default: []].append("\(scenario) \(metric) +\(delta)") }
            } else if -delta > floor && value < range[0] {
              notes.append("\(run.label) better")
            }
          }
          row += " \(floor) | \(notes.joined(separator: ", ")) |"
        } else if verdicts {
          row += " — | |"
        }
        print(row)
      }
    }
    print("| all | start p50/p90 | " + runs.map { run in
      let start = run.summary["start_fraction"] as? [String: Any] ?? [:]
      return "\(text(start["p50"]))/\(text(start["p90"]))"
    }
      .joined(separator: " | ") + " |")
    print("| all | blind actions | " + runs.map { text($0.summary["blind_actions"]) }.joined(separator: " | ") + " |")
    guard verdicts else { return }
    for run in runs.dropFirst() {
      let regressions = worse[run.label] ?? []
      print("\n\(run.label) vs \(runs[0].label): " + (regressions.isEmpty ? "no regression beyond the floors"
        : "REGRESSION " + regressions.joined(separator: ", ")))
    }
  }

  static func writeFloors(_ runs: [Run], to path: String) throws {
    var scenarios: [String: [String: [Int]]] = [:]
    for scenario in Set(runs.flatMap { $0.scenarios.keys }) {
      let metrics = Set(runs.flatMap { run in
        (run.scenarios[scenario]?.keys.map { $0 } ?? []) + (run.counters[scenario]?.keys.map { "counter " + $0 } ?? [])
      }).subtracting(["checks"])
      for metric in metrics {
        let values = runs.compactMap { $0.value(scenario, metric) }
        scenarios[scenario, default: [:]][metric] = [values.min()!, values.max()!]
      }
    }
    let file: [String: Any] = ["runs": runs.count, "created": ISO8601DateFormatter().string(from: Date()),
                               "host_load_max": runs.compactMap(\.hostLoad).max() ?? 0, "scenarios": scenarios]
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: path))
    print("| scenario | metric | " + runs.map(\.label).joined(separator: " | ") + " | floor |")
    print("|---|---|" + String(repeating: "---:|", count: runs.count + 1))
    for scenario in scenarios.keys.sorted() {
      for (metric, range) in scenarios[scenario]!.sorted(by: { $0.key < $1.key }) where range[1] != 0 {
        print("| \(scenario) | \(metric) | " + runs.map { $0.value(scenario, metric).map(String.init) ?? "—" }.joined(separator: " | ")
          + " | \(range[1] - range[0]) |")
      }
    }
    print("\nwrote \(path)")
    if runs.count < 6 { print("warning: \(runs.count) runs: floors this narrow flag noise as regressions; take 6 or more") }
    warnLoad(runs)
  }

  static func warnLoad(_ runs: [Run]) {
    let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
    for run in runs {
      if let load = run.hostLoad, load > cores {
        print("warning: \(run.label) ran with a host load up to \(load) on \(Int(cores)) cores: expect inflated defects")
      }
    }
  }

  // str() of a JSON number or null, as Python prints it.
  static func text(_ value: Any?) -> String {
    guard let number = value as? NSNumber else { return "None" }
    return CFNumberIsFloatType(number) ? "\(number.doubleValue)" : "\(number.intValue)"
  }
}

struct TableError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

struct Run {
  let label: String
  let summary: [String: Any]
  let scenarios: [String: [String: Int]]
  let counters: [String: [String: Int]]
  let hostLoad: Double?

  init(label: String, directory: String) throws {
    self.label = label
    let data = try Data(contentsOf: URL(fileURLWithPath: directory + "/summary.json"))
    summary = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    scenarios = summary["scenarios"] as? [String: [String: Int]] ?? [:]
    counters = summary["counters"] as? [String: [String: Int]] ?? [:]
    hostLoad = (try? String(contentsOfFile: directory + "/hostload.txt", encoding: .utf8))?
      .split(whereSeparator: \.isNewline).compactMap { Double($0) }.max()
  }

  /// A defect kind, "defects", or "counter NAME"; nil when the run has no such scenario or counters.
  func value(_ scenario: String, _ metric: String) -> Int? {
    if metric.hasPrefix("counter ") {
      return counters[scenario].map { $0[String(metric.dropFirst(8))] ?? 0 }
    }
    return scenarios[scenario].map { $0[metric] ?? 0 }
  }
}

struct Floors {
  let runs: Int
  let scenarios: [String: [String: [Int]]]

  init(_ path: String) throws {
    let file = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any] ?? [:]
    runs = file["runs"] as? Int ?? 0
    scenarios = file["scenarios"] as? [String: [String: [Int]]] ?? [:]
  }

  /// The A/A [min, max]; [0, 0] for a metric the A/A runs never saw, nil for a scenario they did not run.
  func range(_ scenario: String, _ metric: String) -> [Int]? {
    scenarios[scenario].map { $0[metric] ?? [0, 0] }
  }
}
