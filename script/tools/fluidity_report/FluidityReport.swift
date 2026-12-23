// Tables a fluidity_probe run: per action and build, the median over trials and the trial range.
// Noise comes from every trial of the base build across earlier runs (--pool, results.json files): a
// difference counts only when every candidate trial lies beyond every base trial, pooled and in this run. Spikes over 30 ms are shown, never judged.
// --native adds the trials of a `fluidity_probe --native` run as a column of macOS's own animations.
// When the trials carry cause signposts, a second table counts late gaps per overlapping Defi work.
// Without the base build in RUN, the verdict rests on the pooled base trials alone. The default pool,
// ~/Library/Caches/defi-dev/bench/*/results.json, holds every fluidity_probe run from any worktree; RUN's own copy is skipped.
// Usage: script/dev.sh fluidity-report RUN --base LABEL [--pool 'dist/bench/*/results.json'] [--native RUN]
import Darwin
import Foundation

struct Key: Hashable, Comparable {
  let action: String, metric: String
  // Python compares str by code point.
  static func < (a: Key, b: Key) -> Bool {
    if a.action != b.action { return a.action.unicodeScalars.lexicographicallyPrecedes(b.action.unicodeScalars) }
    return a.metric.unicodeScalars.lexicographicallyPrecedes(b.metric.unicodeScalars)
  }
}

private func perEvent(_ name: String) -> @Sendable (Object) -> Double? {
  { a in (a["events"]?.truthy ?? false) ? a[name].map { $0.number! / a["events"]!.number! } : nil }
}

// (name, better when, per-trial value)
let metrics: [(String, String, @Sendable (Object) -> Double?)] = [
  ("first_ms", "lower", { a in (a["first_ms"]?.truthy ?? false) ? median(a["first_ms"]!.array!.map { $0.number! }) : nil }),
  ("smooth_pct", "higher", { a in (a["gaps"]?.truthy ?? false) ? 100 * a["smooth"]!.number! / a["gaps"]!.number! : nil }),
  ("worst_ms", "lower", { a in (a["gaps"]?.truthy ?? false) ? a["worst_ms"]?.number : nil }),
  ("spikes", "lower", { a in a["spikes"]?.number }),
  ("severe_gaps", "lower", { a in a["severe_gaps"]?.number }),
  ("hitch_time_ms", "lower", { a in a["hitch_time_ms"]?.number }),
  ("hitches", "lower", { a in (a["events"]?.truthy ?? false) && a["hitches"] != nil ? a["hitches"]!.number! / a["events"]!.number! : nil }),
  ("cpu_ms", "lower", perEvent("cpu_ms")),
  ("minstr", "lower", perEvent("minstr")),
  ("wakeups", "lower", perEvent("wakeups")),
  ("ax_writes", "lower", perEvent("ax_writes")),
]
let trialMetrics = [("idle_cpu_pct", "lower"), ("idle_wakeups_per_s", "lower"), ("footprint_mib", "lower")]

func median(_ series: [Double]) -> Double {
  let s = series.sorted()
  let n = s.count
  return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
}

/// A dict that remembers insertion order, as Python's does.
struct Ordered<V> {
  var keys: [String] = []
  var values: [String: V] = [:]
  subscript(key: String) -> V? {
    get { values[key] }
    set {
      if values[key] == nil { keys.append(key) }
      values[key] = newValue
    }
  }
}

/// {build: {(action, metric): [per-trial values]}}
func values(_ results: [Object]) -> Ordered<[Key: [Double]]> {
  var table = Ordered<[Key: [Double]]>()
  for result in results {
    let name = result["build"]!.string!
    var build = table[name] ?? [:]
    for (action, entry) in result["actions"]!.object!.pairs {
      for (metric, _, get) in metrics {
        if let value = get(entry.object!) { build[Key(action: action, metric: metric), default: []].append(value) }
      }
    }
    for (metric, _) in trialMetrics {
      if let value = result[metric] { build[Key(action: "idle", metric: metric), default: []].append(value.number!) }
    }
    table[name] = build
  }
  return table
}

func cell(_ series: [Double]?) -> String {
  guard let series, !series.isEmpty else { return "—" }
  return String(format: "%.2f [%.2f–%.2f]", median(series), series.min()!, series.max()!)
}

/// Late gaps inside motions per overlapping Defi work, summed over trials and actions; a gap
/// overlapping several kinds of work counts once for each.
func causes(_ results: [Object]) {
  var counts = Ordered<Ordered<Int>>()
  var builds: [String] = []
  for result in results {
    let build = result["build"]!.string!
    for (_, entry) in result["actions"]!.object!.pairs {
      guard let entry = entry.object, let late = entry["late_gaps"] else { continue }
      if !builds.contains(build) { builds.append(build) }
      for (name, n) in [("late gaps", late)] + entry["late_causes"]!.object!.pairs {
        var row = counts[name] ?? Ordered<Int>()
        row[build] = (row[build] ?? 0) + Int(n.number!)
        counts[name] = row
      }
    }
  }
  if builds.isEmpty { return }
  print("\n| cause | \(builds.joined(separator: " | ")) |")
  print("|---|" + String(repeating: "---|", count: builds.count))
  func total(_ name: String) -> Int { counts[name]!.values.values.reduce(0, +) }
  // Stable sort by (not "late gaps", is "no Defi event", -total), ties in insertion order.
  let order = counts.keys.enumerated().sorted { x, y in
    let a = (x.element != "late gaps" ? 1 : 0, x.element == "no Defi event" ? 1 : 0, -total(x.element), x.offset)
    let b = (y.element != "late gaps" ? 1 : 0, y.element == "no Defi event" ? 1 : 0, -total(y.element), y.offset)
    return a < b
  }.map(\.element)
  for name in order {
    print("| \(name) | \(builds.map { String(counts[name]![$0] ?? 0) }.joined(separator: " | ")) |")
  }
}

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("fluidity_report: error: \(message)\n".utf8))
  exit(2)
}

func glob(_ pattern: String) -> [String] {
  var g = glob_t()
  defer { globfree(&g) }
  guard Darwin.glob(pattern, 0, nil, &g) == 0 else { return [] }
  return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
}

func load(_ path: String) -> [Object] {
  do { return try JSON.load(path).array!.map { $0.object! } } catch { fail("\(path): \(error.localizedDescription)") }
}

public enum FluidityReport {
  public static func main(_ arguments: [String]) {
    var run: String?, base = "base", poolLabels: String?, native: String?
    var pool = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Caches/defi-dev/bench/*/results.json"
    var args = arguments
    let usage = "usage: fluidity_report [-h] [--base BASE] [--pool POOL] [--pool-labels POOL_LABELS] [--native NATIVE] run"
    while !args.isEmpty {
      var arg = args.removeFirst()
      var inline: String?
      if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") {
        inline = String(arg[arg.index(after: eq)...])
        arg = String(arg[..<eq])
      }
      func value() -> String {
        if let inline { return inline }
        guard !args.isEmpty else { fail("argument \(arg): expected one argument") }
        return args.removeFirst()
      }
      switch arg {
      case "-h", "--help": print(usage); exit(0)
      case "--base": base = value()
      case "--pool": pool = value()
      case "--pool-labels": poolLabels = value()
      case "--native": native = value()
      default:
        if arg.hasPrefix("-") || run != nil { fail("unrecognized arguments: \(arg)") }
        run = arg
      }
    }
    guard let run else { fail("the following arguments are required: run") }

    let results = load(run + "/results.json")
    let nativeResults = native.map { load($0 + "/results.json") } ?? []
    func asNative(_ r: Object) -> Object { var r = r; r["build"] = "native"; return r }
    let table = values(results + nativeResults.map(asNative))
    let labels = Set((poolLabels ?? base).split(separator: ",", omittingEmptySubsequences: false).map(String.init))
    var pooled: [Key: [Double]] = [:]
    let own = try? Data(contentsOf: URL(fileURLWithPath: run + "/results.json"))
    for path in glob(pool) where (try? Data(contentsOf: URL(fileURLWithPath: path))) != own {
      for result in load(path) where labels.contains(result["build"]!.string!) && result["profile"] == nil {
        var result = result
        result["build"] = "pool"
        for (key, series) in values([result])["pool"]! { pooled[key, default: []] += series }
      }
    }
    guard let candidate = table.keys.first(where: { $0 != base && $0 != "native" }) else { fail("no candidate build") }
    if table[base] == nil {
      guard !pooled.isEmpty else { fail("no \(base) build in \(run) and no pooled \(base) trials in \(pool)") }
      print("No \(base) build in this run: verdicts rest on the pooled \(base) trials alone.\n")
    }
    let better = Dictionary(uniqueKeysWithValues: metrics.map { ($0.0, $0.1) } + trialMetrics)
    let keys = Set(table.values.values.flatMap(\.keys)).sorted()
    let showNative = !nativeResults.isEmpty
    let extra = showNative ? " native |" : ""
    print("| action | metric | pooled base median [range, n] | \(base) | \(candidate) |\(extra) verdict |")
    print("|---|---|---|---|---|---|" + (showNative ? "---|" : ""))
    for key in keys {
      let poolSeries = pooled[key] ?? []
      var verdict = ""
      let reference = poolSeries + (table[base]?[key] ?? [])
      if key.metric != "spikes", !reference.isEmpty, let trials = table[candidate]![key] {
        // Every candidate trial beyond every base trial, pooled and in this run.
        let lower = trials.max()! < reference.min()!, higher = trials.min()! > reference.max()!
        if lower || higher { verdict = lower == (better[key.metric] == "lower") ? "GAIN" : "LOSS" }
      }
      let nativeCell = showNative ? " \(cell(table["native"]![key])) |" : ""
      print("| \(key.action) | \(key.metric) | \(cell(poolSeries)), \(poolSeries.count) | \(cell(table[base]?[key])) | "
        + "\(cell(table[candidate]![key])) |\(nativeCell) \(verdict) |")
    }
    causes(results + nativeResults.map(asNative))
  }
}
