// Fluidity probe: A/B comparison of Defi builds per user action on the real display.
// Fixture windows only: column and workspace navigation, window open and close, app launch and
// quit, activation (Command-Tab's native path, within one workspace: Defi refuses a scripted activation
// that would switch workspace; `glitch_bench`'s app-switch scenario covers that), Overview, cheatsheet, scratchpad. DEFI_PROBE_TIMELINES=1 adds each animation's render offsets in ms.
// DEFI_PROBE_REST=4 leaves four seconds between commands, as daily use does: a second apart, starts that are late
// after a rest read as on time. Screen capture cannot judge
// 120 Hz: a light Instruments recording (Hitches and Points of Interest, ~30 MB) attached to the daemon
// gives the compositor's renders, and Defi's `motion` signposts say when something animates.
// Per action and trial: time from the action to its first render, share of render gaps <= 10 ms inside animations, worst gap (spikes over
// SYSTEM_SPIKE_MS, which macOS shows with Defi stopped, are counted apart), hitches, daemon CPU,
// instructions in millions (`minstr`, which the load of the Mac barely moves) and wakeups (proc_pid_rusage), AX writes; per trial: idle CPU, idle wakeups and memory.
// Builds alternate ABBA... so drift hits both; run A against A first to learn each metric's noise.
// Each late gap (over LATE_MS) inside a motion lists the Defi work that overlapped it (`cause` signposts:
// AX writes, captures, commits, border panels, snapshots, landing polls), or "no Defi event".
// --native measures macOS's own animations instead, with the installed build left in place: Mission
// Control opened and closed with `open -a`, and a floating fixture window minimized and restored by the
// fixture itself. A native Space switch is not measured: every trigger is a keystroke or a private call.
// The renders come from the render server's kdebug events for every process, so attaching to the daemon
// suffices. Each native animation runs from the first render within NATIVE_SPAN_S of its mark to the last
// render before NATIVE_QUIET_S without one; `defi_motions` counts Defi motions that started meanwhile.
// Usage (under the desktop lock): script/dev.sh fluidity-probe OUT --bundle LABEL=path [...] [--trials N]
// or script/dev.sh fluidity-probe OUT --native [--trials N]. Restores the original bundle and session.
// Each run's results.json is also copied to ~/Library/Caches/defi-dev/bench/, the pool fluidity-report shares across worktrees.
// Offline, for tests: --analyze DIR [--native] reanalyzes a trial's kept exports and marks.json;
// --attribute and --motion-windows read their inputs as JSON on stdin; --profile-summary PATH.
import Darwin
import Foundation

let environment = ProcessInfo.processInfo.environment
let timelines = !(environment["DEFI_PROBE_TIMELINES"] ?? "").isEmpty

func glob(_ pattern: String) -> Set<String> {
  var g = glob_t()
  defer { globfree(&g) }
  guard Darwin.glob(pattern, 0, nil, &g) == 0 else { return [] }
  return Set((0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } })
}

func write(_ json: JSON, _ path: String, indent: Int? = 1) throws {
  try Data(json.dumps(indent: indent).utf8).write(to: URL(fileURLWithPath: path))
}

func printJSON(_ json: JSON) {
  print(json.dumps())
  fflush(stdout)
}

/// Runs the workload; returns marks and per-action CPU, wakeups and AX writes.
func scenario(_ out: String, _ label: String, _ rounds: Int, _ onReady: () throws -> Void, _ only: String?) throws
  -> ([Mark], Object)
{
  var marks: [Mark] = []
  var costs = Object()
  let pid = try daemonPID()

  func counters() throws -> [(String, Int)] {
    let status = try command("status")
    func field(_ name: String) throws -> Int {
      guard let m = firstMatch(#"\b"# + name + #"=(\d+)"#, status), let v = Int(m[1]) else { throw ProbeError("status lacks \(name)") }
      return v
    }
    guard let snapshots = firstMatch(#"\bsnapshots=(\d+)/(\d+)/(\d+)"#, status) else { throw ProbeError("status lacks snapshots") }
    return [("ax_writes", try field("posWrites") + field("sizeWrites")), ("full_snapshots", Int(snapshots[1])!),
            ("snapshots", Int(snapshots[2])!), ("inventories", try field("appInventories"))]
  }

  func act(_ name: String, _ pause: Double, _ body: () throws -> Void) throws {
    if interrupted != 0 { throw ProbeError("interrupted") }
    let counted = try counters()
    let before = try usage(pid)
    marks.append((wallClock(), name))
    try body()
    sleep(seconds: pause)
    let after = try usage(pid)  // before the status read, whose cost is not the action's
    var entry = costs[name]?.object ?? Object([("cpu_ms", 0.0), ("minstr", 0.0), ("wakeups", 0)])
    entry["cpu_ms"] = .double(entry["cpu_ms"]!.number! + (after.cpuMS - before.cpuMS))
    entry["minstr"] = .double(entry["minstr"]!.number! + Double(after.instructions - before.instructions) / 1e6)
    entry["wakeups"] = .int(Int(entry["wakeups"]!.number!) + after.wakeups - before.wakeups)
    for ((key, value), (_, old)) in zip(try counters(), counted) {
      entry[key] = .int(Int(entry[key]?.number ?? 0) + value - old)
    }
    costs[name] = .object(entry)
    // Unmarked steps until the next action (an activation, a window to set up) are not this one's.
    marks.append((wallClock(), nil))
  }

  let rest = Double(environment["DEFI_PROBE_REST"] ?? "0") ?? 0
  func or(_ value: Double) -> Double { rest != 0 ? rest : value }

  func go(_ name: String, _ arguments: String..., pause: Double? = nil) throws {
    try act(name, pause ?? or(0.9)) { _ = try check([cli] + arguments) }
  }

  let fixtureBinary = out + "/PerformanceFixture"
  let fixture = try Fixture(fixtureBinary, out + "/\(label)-fixture.jsonl")
  let other: Fixture
  do { other = try Fixture(fixtureBinary, out + "/\(label)-other.jsonl") } catch { fixture.close(); throw error }
  defer {
    other.close()
    fixture.close()
  }
  func windowNumber(_ report: Object, _ id: String) -> Int {
    Int(report["windows"]!.array!.first { $0["id"]?.string == id }!["windowNumber"]!.number!)
  }
  do {
    try fixture.ask()
    try other.ask()
    try activate(fixture.pid)
    let monitor = try JSON.parse(try command("list-workspaces", "--json"))["monitors"]!.array![0]
    guard let empty = monitor["workspaces"]!.array!.first(where: { $0["windowCount"]?.number == 0 }),
          let emptyID = empty["id"]?.string
    else { throw ProbeError("no empty workspace") }
    _ = try command("workspace", emptyID)
    sleep(seconds: 1)
    var expected: [Expected] = []
    var discovered = Set<Int>()
    for n in 0..<5 {
      let report = try fixture.ask("create", [("id", .string("w\(n)"))])
      expected.append((0, "w\(n)", windowNumber(report, "w\(n)")))
      try waitOwned([fixture], expected, emptyID, &discovered)
    }
    _ = try command("focus-column", "first")
    sleep(seconds: 1.5)
    try onReady()

    func launchAndQuit() throws {
      var launched: Fixture?
      try act("launch", 1.5) {
        let app = try Fixture(fixtureBinary, out + "/\(label)-launch-\(marks.count).jsonl")
        launched = app
        try app.ask()  // registered with LaunchServices: activation can find it
        try activate(app.pid)
        try app.ask("create", [("id", "only")])
      }
      try act("quit", 1.2) { launched!.close() }
    }

    func setUp(_ id: String, then toggle: String) throws {
      let pad = try fixture.ask("create", [("id", .string(id))])
      expected.append((0, id, windowNumber(pad, id)))
      try waitOwned([fixture], expected, emptyID, &discovered)
      _ = try command("focus-window-id", String(expected.last!.number))
      sleep(seconds: 0.8)
      _ = try command(toggle)
      sleep(seconds: 1.2)
    }

    if only == "native" {
      try setUp("float", then: "toggle-floating")  // out of the columns: minimizing it reflows nothing
    }

    func missionControl() throws {
      _ = try check(["open", "-a", "Mission Control"])  // toggles; no keystroke
    }

    if only == "scratchpad" {
      try setUp("pad", then: "toggle-scratchpad-window")  // parks it: the scratchpad starts hidden
    }

    if only == "fullscreen" {
      // w1's slot between two windows. DEFI_PROBE_WINDOWED=1 leaves it a window: the same commands without a slot.
      // Wide columns: with two in view, selecting the slot would move nothing.
      for id in ["w0", "w1", "w2"] {
        _ = try command("focus-window-id", String(windowNumber(try fixture.ask(), id)))
        _ = try command("set-column-width", "80%")
        sleep(seconds: 0.8)
      }
      if (environment["DEFI_PROBE_WINDOWED"] ?? "").isEmpty {
        _ = try command("focus-window-id", String(windowNumber(try fixture.ask(), "w1")))
        sleep(seconds: 0.8)
        try fixture.ask("fullscreen", [("id", "w1")])
        sleep(seconds: 3)
      }
      _ = try command("focus-window-id", String(windowNumber(try fixture.ask(), "w0")))
      sleep(seconds: 2)
    }

    if only == "pin" {
      // Two apps in turn: the columns beside the focused one pass under the pinned ones.
      for n in 0..<4 {
        _ = try command("focus-window-id", String(expected[n].number))
        sleep(seconds: 0.8)
        let report = try other.ask("create", [("id", .string("o\(n)"))])
        expected.append((1, "o\(n)", windowNumber(report, "o\(n)")))
        try waitOwned([fixture, other], expected, emptyID, &discovered)
      }
      _ = try command("focus-column", "first")
      sleep(seconds: 1.5)
    }

    func openAndClose(_ count: Int) throws {
      for n in 0..<count {
        try act("open", 1.2) { try fixture.ask("create", [("id", .string("extra\(n)-\(wallClock())"))]) }
      }
      for window in try fixture.ask()["windows"]!.array! where (window["id"]?.string ?? "").hasPrefix("extra") {
        try act("close", 1.2) { try fixture.ask("close", [("id", window["id"]!)]) }
      }
    }

    for _ in 0..<rounds {
      switch only {
      case "native":
        for _ in 0..<4 {
          try act("mission-control-open", or(1.5), missionControl)
          try act("mission-control-close", or(1.5), missionControl)
        }
        for _ in 0..<4 {
          try act("minimize", or(1.5)) { try fixture.ask("minimize", [("id", "float")]) }
          try act("unminimize", or(1.5)) { try fixture.ask("unminimize", [("id", "float")]) }
        }
        continue
      case "scratchpad":
        for _ in 0..<8 {
          try go("scratchpad-show", "toggle-scratchpad", pause: 1)
          try go("scratchpad-hide", "toggle-scratchpad", pause: 1)
        }
        continue
      case "overview":
        for _ in 0..<8 {
          try go("overview-open", "toggle-overview", pause: or(1))
          try go("overview-close", "toggle-overview", pause: or(1))
        }
        continue
      case "fullscreen":
        for _ in 0..<4 {
          try go("slot-select", "focus-column", "right")
          try go("slot-leave", "focus-column", "right")
          try go("slot-select", "focus-column", "left")
          try go("slot-leave", "focus-column", "left")
        }
        for _ in 0..<4 {
          try act("slot-burst", 1.2) {
            for direction in ["right", "right", "left", "right", "left", "left"] {
              _ = try command("focus-column", direction)
              sleep(seconds: 0.12)
            }
          }
        }
        _ = try command("focus-column", "right")  // the slot, which each switch leaves and comes back to
        sleep(seconds: 1.2)
        for direction in Array(repeating: ["down", "up"], count: 4).flatMap({ $0 }) {
          try go("slot-workspace", "focus-workspace", direction)
        }
        _ = try command("focus-column", "left")
        sleep(seconds: 1.2)
        continue
      case "window":
        try openAndClose(4)
        continue
      case "workspace":
        for direction in Array(repeating: ["down", "up"], count: 4).flatMap({ $0 }) {
          try go("workspace", "focus-workspace", direction)
        }
        continue
      case "drag":
        func drag(_ windowID: String, _ direction: Double) throws {
          let frame = try fixture.ask()["windows"]!.array!.first { $0["id"]?.string == windowID }!["frame"]!.array!
            .map { $0.number! }
          let x = frame[0] + frame[2] / 2, y = frame[1] + 12  // the title bar
          let size = try JSON.parse(check(["cua-driver", "call", "get_screen_size", "{}"]))
          let scale = size["scale_factor"]!.number!  // desktop scope is in pixels
          // The real pointer, as a person drags: Defi reads the drag from its event tap.
          let request = JSON.object(Object([
            ("scope", "desktop"), ("from_x", .double(x * scale)), ("from_y", .double(y * scale)),
            ("to_x", .double((x + direction * frame[2]) * scale)), ("to_y", .double(y * scale)),
            ("duration_ms", 900), ("steps", 108), ("post_action_wait", "none"), ("delivery_mode", "foreground"),
          ]))
          let done = try spawn(["cua-driver", "call", "drag", request.dumps()], errors: .merge)
          if done.status != 0 { throw ProbeError("drag failed: \(String(decoding: done.out, as: UTF8.self))") }
        }
        if let busy = environment["DEFI_PROBE_BUSY"], !busy.isEmpty {
          // A slow app, like an Electron window mid-drag: Accessibility and redraws wait.
          guard let delay = Double(busy) else { throw ProbeError("DEFI_PROBE_BUSY is not a number") }
          try fixture.ask("set-busy", [("delay", .double(delay)), ("period", 0.1)])
        }
        if !(environment["DEFI_PROBE_DROP_RESIZE"] ?? "").isEmpty {
          // Out of a stack into its own column: the drop changes the window's height.
          let w1 = windowNumber(try fixture.ask(), "w1")
          for _ in 0..<4 {
            _ = try command("focus-window-id", String(w1))
            sleep(seconds: 0.8)
            _ = try command("consume-or-expel-window", "left")
            sleep(seconds: 1.5)
            try act("drop-resize", or(1.5)) { try drag("w1", 1) }
          }
          continue
        }
        for _ in 0..<4 {
          try act("drag", or(1.5)) { try drag("w0", 1) }
          try act("drag", or(1.5)) { try drag("w0", -1) }
        }
        continue
      case "pin":
        // DEFI_PROBE_PINS=display|both (none: the same windows, unpinned): narrow pinned columns on the left, the second on its workspace only, then
        // columns passing under them and workspace switches.
        if let pins = environment["DEFI_PROBE_PINS"], !pins.isEmpty {
          let commands = pins == "none" ? [] : ["pin-column"] + (pins == "both" ? ["pin-column-to-workspace"] : [])
          for (n, pin) in commands.enumerated() {
            _ = try command("focus-window-id", String(expected[n].number))
            sleep(seconds: 1)
            _ = try command("set-column-width", "20%")
            sleep(seconds: 1)
            try go(pin, pin, "left")
          }
          for direction in Array(repeating: "right", count: 4) + Array(repeating: "left", count: 4) {
            try go("pinned-column", "focus-column", direction)
          }
          for direction in Array(repeating: ["down", "up"], count: 4).flatMap({ $0 }) {
            try go("pinned-workspace-\(direction)", "focus-workspace", direction)
          }
          for (n, pin) in commands.enumerated() {
            _ = try command("focus-window-id", String(expected[n].number))
            sleep(seconds: 1.2)
            try go("un" + pin, pin, "left")
          }
          continue
        }
        for edge in ["left", "right"] {
          try go("pin", "pin-column", edge)
          // Off the pinned column, so the next one is not it.
          try go("pinned-column", "focus-column", edge == "left" ? "last" : "first")
        }
        for direction in Array(repeating: "right", count: 4) + Array(repeating: "left", count: 4) {
          try go("pinned-column", "focus-column", direction)
        }
        for (end, edge) in [("last", "right"), ("first", "left")] {
          _ = try command("focus-column", end)
          sleep(seconds: 1.2)
          try go("unpin", "pin-column", edge)
        }
        continue
      case "resize":
        for _ in 0..<4 {
          try go("maximize", "maximize-column", pause: or(1))
          try go("maximize", "maximize-column", pause: or(1))
          try go("move-column", "move-column", "right", pause: or(1))
          try go("move-column", "move-column", "left", pause: or(1))
        }
        continue
      case "cheatsheet":
        for _ in 0..<8 {
          try go("cheatsheet-open", "toggle-cheatsheet", pause: or(0.8))
          try go("cheatsheet-close", "toggle-cheatsheet", pause: or(0.8))
        }
        continue
      default: break
      }
      for direction in Array(repeating: "right", count: 3) + Array(repeating: "left", count: 3) {
        try go("column", "focus-column", direction)
      }
      if only == "column" { continue }
      for direction in ["down", "up", "down", "up"] {
        try go("workspace", "focus-workspace", direction)
      }
      try openAndClose(2)
      try launchAndQuit()
      try activate(other.pid)
      try other.ask("create", [("id", .string("activate-\(wallClock())"))])
      sleep(seconds: 1.2)
      for target in [fixture.pid, other.pid, fixture.pid, other.pid] {
        try act("activate", 0.9) { try activate(target) }
      }
      try activate(fixture.pid)
      sleep(seconds: 0.6)
      for _ in 0..<2 {
        try go("overview-open", "toggle-overview", pause: or(1))
        try go("overview-close", "toggle-overview", pause: or(1))
        try go("cheatsheet-open", "toggle-cheatsheet", pause: or(0.8))
        try go("cheatsheet-close", "toggle-cheatsheet", pause: or(0.8))
      }
    }
  } catch {
    marks.append((wallClock(), nil))
    throw error
  }
  marks.append((wallClock(), nil))
  return (marks, costs)
}

func daemonPID() throws -> Int32 {
  let pids = String(decoding: try spawn(["pgrep", "-x", "defi-daemon"]).out, as: UTF8.self).split(whereSeparator: \.isWhitespace)
  guard pids.count == 1, let pid = Int32(pids[0]) else { throw ProbeError("expected one defi-daemon, found \(pids)") }
  return pid
}

func export(_ trace: String, _ schema: String, _ path: String) throws {
  try check(["xcrun", "xctrace", "export", "--input", trace, "--xpath",
             "/trace-toc/run[@number=\"1\"]/data/table[@schema=\"\(schema)\"]"])
    .write(to: URL(fileURLWithPath: path))
}

let ktracePattern = (environment["TMPDIR"] ?? "/tmp") + "/instruments*.ktrace"

func removeNewKtraces(_ existing: Set<String>) {
  for path in glob(ktracePattern).subtracting(existing) {
    if (try? spawn(["lsof", path]).status) != 0 { try? FileManager.default.removeItem(atPath: path) }
  }
}

func measureIdle(_ pid: Int32) throws -> [(String, JSON)] {
  sleep(seconds: 3)
  let before = try usage(pid), started = monotonic()
  sleep(seconds: idleS)
  let after = try usage(pid)
  let elapsed = monotonic() - started
  var result: [(String, JSON)] = [("footprint_mib", .double(pyRound(after.footprintMiB, 1))),
                                  ("resident_mib", .double(pyRound(after.residentMiB, 1)))]
  if try idleSeconds() < elapsed {
    result.append(("idle_invalid", "keyboard or mouse input"))
  } else {
    result.append(("idle_cpu_pct", .double(pyRound((after.cpuMS - before.cpuMS) / elapsed / 10, 3))))
    result.append(("idle_wakeups_per_s", .double(pyRound(Double(after.wakeups - before.wakeups) / elapsed, 1))))
  }
  return result
}

func marksJSON(_ marks: [Mark]) -> JSON {
  .array(marks.map { [.double($0.at), $0.action.map(JSON.string) ?? .null] })
}

func readMarks(_ json: JSON) -> [Mark] {
  json.array!.map { ($0.array![0].number!, $0.array![1].string) }
}

func trial(_ out: String, _ label: String, _ rounds: Int, _ only: String?, profile: Bool, costOnly: Bool) throws -> Object {
  let directory = out + "/" + label, trace = out + "/\(label).trace"
  try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
  let pid = try daemonPID()
  if costOnly {
    let (marks, costs0) = try scenario(out, label, rounds, {}, only)
    var costs = costs0
    for (_, action) in marks {
      guard let action, var entry = costs[action]?.object else { continue }
      entry["events"] = .int(Int(entry["events"]?.number ?? 0) + 1)
      costs[action] = .object(entry)
    }
    let result = Object([("label", .string(label)), ("actions", .object(costs))] + (try measureIdle(pid)))
    try write(.object(result), directory + "/result.json")
    return result
  }
  var recorders: [Process] = []
  let existing = glob(ktracePattern)

  func startTrace() throws {
    let instruments = profile ? ["Time Profiler"] : ["Hitches", "Points of Interest"]
    let recorder = Process()
    recorder.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    recorder.arguments = ["xctrace", "record"] + instruments.flatMap { ["--instrument", $0] }
      + ["--attach", String(pid), "--output", trace]
    let pipe = Pipe()
    recorder.standardOutput = pipe
    recorder.standardError = pipe
    try recorder.run()
    recorders.append(recorder)
    let reader = LineReader(pipe.fileHandleForReading)
    while let line = try? reader.line(before: .infinity), !line.contains("Starting recording") {}
    sleep(seconds: 2)
  }

  let marks: [Mark], costs: Object
  do {
    defer {
      for recorder in recorders {
        kill(recorder.processIdentifier, SIGINT)  // never KILL: a killed recorder leaves its ktrace behind
        let deadline = monotonic() + 120
        while recorder.isRunning && monotonic() < deadline { usleep(50_000) }
        if recorder.isRunning {
          recorder.terminate()
          recorder.waitUntilExit()
        }
      }
      removeNewKtraces(existing)
    }
    (marks, costs) = try scenario(out, label, rounds, startTrace, only)
  }
  if profile {
    var summary: Object
    do {
      defer {
        try? FileManager.default.removeItem(atPath: trace)
        removeNewKtraces(existing)
      }
      try export(trace, "time-profile", directory + "/profile.xml")
      summary = try profileSummary(directory + "/profile.xml")  // profile.xml kept for callee analysis; delete it once read
    }
    summary["costs"] = .object(costs)
    try write(.object(summary), directory + "/profile.json")
    return Object([("label", .string(label)), ("profile", .string(directory + "/profile.json")), ("actions", .object(costs))])
  }
  do {
    defer {
      try? FileManager.default.removeItem(atPath: trace)
      removeNewKtraces(existing)
    }
    try check(["xcrun", "xctrace", "export", "--input", trace, "--toc"]).write(to: URL(fileURLWithPath: directory + "/toc.xml"))
    try export(trace, "hitches-renders", directory + "/renders.xml")
    try export(trace, "hitches", directory + "/hitches.xml")
    try export(trace, "os-signpost", directory + "/signposts.xml")
  }
  try write(marksJSON(marks), directory + "/marks.json", indent: nil)
  var (actions, signposts) = try analyze(directory, marks, native: only == "native", timelines: timelines)
  for (name, cost) in costs.pairs {
    var entry = actions[name]?.object ?? Object()
    for (key, value) in cost.object!.pairs {
      if case let .double(v) = value { entry[key] = .double(pyRound(v, 1)) } else { entry[key] = value }
    }
    actions[name] = .object(entry)
  }
  for name in ["renders.xml", "hitches.xml", "signposts.xml"] {
    try FileManager.default.removeItem(atPath: directory + "/" + name)
  }
  let result = Object([("label", .string(label)), ("signposts", .int(signposts)), ("actions", .object(actions))]
    + (try measureIdle(pid)))
  try write(.object(result), directory + "/result.json")
  return result
}

let usageText = """
  usage: fluidity_probe [-h] [--bundle BUNDLE] [--trials TRIALS] [--rounds ROUNDS]
                        [--only {column,overview,cheatsheet,workspace,window,scratchpad,resize,drag,fullscreen,pin}]
                        [--native | --profile | --cost-only]
                        output
  """

func usageError(_ message: String) -> Never {
  FileHandle.standardError.write(Data((usageText + "\nfluidity_probe: error: \(message)\n").utf8))
  exit(2)
}

// Ctrl-C ends the trials but still reinstalls the original bundle and restores the session, as Python did.
nonisolated(unsafe) var interrupted: sig_atomic_t = 0

func probe(_ arguments: [String]) throws {
  var output: String?, bundles: [String] = [], trials = 2, rounds = 1, only: String?
  var native = false, profile = false, costOnly = false
  var args = arguments
  let choices = ["column", "overview", "cheatsheet", "workspace", "window", "scratchpad", "resize", "drag", "fullscreen", "pin"]
  while !args.isEmpty {
    var arg = args.removeFirst()
    var inline: String?
    if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") {
      inline = String(arg[arg.index(after: eq)...])
      arg = String(arg[..<eq])
    }
    func value() -> String {
      if let inline { return inline }
      guard !args.isEmpty else { usageError("argument \(arg): expected one argument") }
      return args.removeFirst()
    }
    func integer() -> Int {
      let text = value()
      guard let n = Int(text) else { usageError("argument \(arg): invalid int value: '\(text)'") }
      return n
    }
    func exclusive() {
      if native || profile || costOnly { usageError("argument \(arg): not allowed with another mode") }
    }
    switch arg {
    case "-h", "--help": print(usageText); exit(0)
    case "--bundle": bundles.append(value())
    case "--trials": trials = integer()
    case "--rounds": rounds = integer()
    case "--only":
      let choice = value()
      guard choices.contains(choice) else { usageError("argument --only: invalid choice: '\(choice)'") }
      only = choice
    case "--native": exclusive(); native = true
    case "--profile": exclusive(); profile = true
    case "--cost-only": exclusive(); costOnly = true
    default:
      if arg.hasPrefix("-") || output != nil { usageError("unrecognized arguments: \(arg)") }
      output = arg
    }
  }
  guard let output else { usageError("the following arguments are required: output") }
  if bundles.isEmpty != native { usageError("give --bundle, or --native alone") }
  let pairs: [(String, String?)] = try bundles.map {
    guard let eq = $0.firstIndex(of: "=") else { throw ProbeError("--bundle wants LABEL=path, got \($0)") }
    return (String($0[..<eq]), String($0[$0.index(after: eq)...]))
  }
  if try !locked() { usageError("run under script/desktop_lock.sh --idle --wait") }
  try waitForIdle(timeout: 60)
  let absolute = URL(fileURLWithPath: output).standardizedFileURL.path
  if FileManager.default.fileExists(atPath: absolute) { throw ProbeError("File exists: \(absolute)") }
  try FileManager.default.createDirectory(atPath: absolute, withIntermediateDirectories: true)
  let out = realpath(absolute) ?? absolute
  let installed = home + "/Applications/Defi.app"
  let original = out + "/original.app"
  if !native { try run(["ditto", installed, original]) }
  try run(["swiftc", "-parse-as-library", root + "/Tests/Fixtures/PerformanceFixture.swift", "-o", out + "/PerformanceFixture"])
  let builds: [(String, String?)] = pairs.isEmpty ? [("native", nil)] : pairs

  func install(_ bundle: String) throws {
    try run([root + "/script/check_signing.sh", installed, bundle])
    try run([root + "/script/build_and_run.sh", "--install-staged", bundle, "--verify"], timeout: 120)
    try session("start")
    try waitForQuietAlerts()
  }

  let checkpoint = out + "/checkpoint"
  try session("checkpoint", checkpoint)
  try session("start")
  var results: [JSON] = []
  signal(SIGINT) { _ in interrupted = 1 }
  signal(SIGTERM) { _ in interrupted = 1 }  // desktop_lock.sh --idle, when someone comes back
  var failure: Error?
  do {
    for index in 0..<trials {
      for (label, path) in index % 2 == 0 ? builds : builds.reversed() {
        if interrupted != 0 { throw ProbeError("interrupted") }
        if let path { try install(realpath(path) ?? URL(fileURLWithPath: path).standardizedFileURL.path) }
        try waitForIdle(timeout: 60)
        var result = try trial(out, "\(label)-\(index)", rounds, native ? "native" : only, profile: profile, costOnly: costOnly)
        result["build"] = .string(label)
        results.append(.object(result))
        printJSON(.object(result))
        try write(.array(results), out + "/results.json")
      }
    }
  } catch {
    failure = error
  }
  do {
    if !native {
      try install(original)
      // Kept when the reinstall fails: it is the only copy to retry from.
      try? FileManager.default.removeItem(atPath: original)
    }
  } catch {
    failure = failure ?? error
  }
  try session("restore", checkpoint)
  print("daemons", try daemonCount())
  if !results.isEmpty {  // fluidity-report pools every worktree's runs from here
    let name = URL(fileURLWithPath: out).lastPathComponent + "-\(Int(Date().timeIntervalSince1970))"
    let shared = home + "/Library/Caches/defi-dev/bench/" + name
    try? FileManager.default.createDirectory(atPath: shared, withIntermediateDirectories: true)
    try? FileManager.default.copyItem(atPath: out + "/results.json", toPath: shared + "/results.json")
  }
  fflush(stdout)
  if let failure { throw failure }
}

func stdinJSON() throws -> JSON { try JSON.parse(FileHandle.standardInput.readDataToEndOfFile()) }

func spans(_ json: JSON?) -> [Span] { (json?.array ?? []).map { ($0.array![0].number!, $0.array![1].number!) } }

public enum FluidityProbe {
  public static func main(_ arguments: [String]) {
    signal(SIGPIPE, SIG_IGN)
    do {
      switch arguments.first {
      case "--analyze":
        guard arguments.count >= 2 else { usageError("--analyze DIR [--native]") }
        let directory = arguments[1]
        let marks = readMarks(try JSON.load(directory + "/marks.json"))
        let (actions, signposts) = try analyze(directory, marks, native: arguments.contains("--native"), timelines: timelines)
        printJSON(.object(Object([("signposts", .int(signposts)), ("actions", .object(actions))])))
      case "--attribute":
        let input = try stdinJSON()
        let causes = input["causes"]?.array.map { $0.map { c in
          (c.array![0].string!, c.array![1].number!, c.array![2].number!) } }
        printJSON(.object(attribute(readMarks(input["marks"]!), spans(input["windows"]),
                                    input["renders"]!.array!.map { $0.number! },
                                    spans(input["hitches"]).map { ($0.start, $0.end) }, causes, timelines: timelines)))
      case "--motion-windows":
        let signposts = try stdinJSON().array!.map { ($0.array![0].number!, $0.array![1].string!, $0.array![2].string!) }
        printJSON(.array(motionWindows(signposts).map { [.double($0.start), .double($0.end)] }))
      case "--profile-summary":
        guard arguments.count == 2 else { usageError("--profile-summary PATH") }
        print(JSON.object(try profileSummary(arguments[1])).dumps(indent: 1))
      default:
        try probe(arguments)
      }
    } catch {
      FileHandle.standardError.write(Data("fluidity_probe: \(error)\n".utf8))
      exit(1)
    }
  }
}
