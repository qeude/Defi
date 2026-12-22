import Foundation

let hues = (0..<10).map { Double($0) / 10 }
let settleSeconds = 6.0
let home = FileManager.default.homeDirectoryForCurrentUser

func now() -> Double {
  Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9  // mach_absolute_time: the camera's and fixtures' clock
}

func nap(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

struct BenchError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

/// Ends the run without scoring it, as SystemExit did: a scenario does not catch it.
struct Abort: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

/// next(...) without a default: a missing element fails the scenario instead of the run.
func must<T>(_ value: T?, _ what: String = "StopIteration") throws -> T {
  guard let value else { throw BenchError(what) }
  return value
}

func process(_ arguments: [String]) -> Process {
  let process = Process()
  if arguments[0].hasPrefix("/") {
    process.executableURL = URL(fileURLWithPath: arguments[0])
    process.arguments = Array(arguments.dropFirst())
  } else {
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
  }
  return process
}

/// subprocess.run: stdout captured unless `capture` is false; a timeout kills the process and throws.
/// posix_spawn and waitpid, as subprocess does: Foundation's Process adds ~70 ms to every CLI call,
/// which would space the bench's commands wider than in older runs.
@discardableResult
func run(_ arguments: [String], capture: Bool = true, timeout: Double? = nil) throws -> (output: String, status: Int32) {
  var fds: [Int32] = [-1, -1]
  var actions: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&actions)
  defer { posix_spawn_file_actions_destroy(&actions) }
  if capture {
    guard pipe(&fds) == 0 else { throw BenchError("pipe: \(String(cString: strerror(errno)))") }
    posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO)
    posix_spawn_file_actions_addclose(&actions, fds[0])
    posix_spawn_file_actions_addclose(&actions, fds[1])
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
  }
  var argv = arguments.map { strdup($0) } + [nil]
  defer { argv.forEach { free($0) } }
  var pid: pid_t = 0
  let spawned = posix_spawnp(&pid, arguments[0], &actions, nil, &argv, environ)
  if capture { close(fds[1]) }
  guard spawned == 0 else {
    if capture { close(fds[0]) }
    throw BenchError("FileNotFoundError(\(arguments[0]): \(String(cString: strerror(spawned))))")
  }
  let finished = Flag(), timedOut = Flag()
  if let timeout {
    let child = pid
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
      if !finished.value { timedOut.set(); kill(child, SIGKILL) }
    }
  }
  var data = Data()
  if capture {
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
      let count = read(fds[0], &buffer, buffer.count)
      if count > 0 { data.append(contentsOf: buffer[..<count]) } else if count == 0 || errno != EINTR { break }
    }
    close(fds[0])
  }
  var status: Int32 = 0
  while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
  finished.set()
  if timedOut.value { throw BenchError("TimeoutExpired(\(arguments), \(timeout!))") }
  let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -(status & 0x7f)
  return (String(decoding: data, as: UTF8.self), code)
}

final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var raised = false
  func set() { lock.withLock { raised = true } }
  var value: Bool { lock.withLock { raised } }
}

/// Waits for a child to exit; false when it is still running at the deadline.
func wait(_ child: Process, timeout: Double) -> Bool {
  let deadline = now() + timeout
  while child.isRunning && now() < deadline { nap(0.01) }
  return !child.isRunning
}

/// Line-at-a-time reads from a child's stdout.
final class LineReader {
  private let handle: FileHandle
  private var buffer: [UInt8] = []

  init(_ handle: FileHandle) { self.handle = handle }

  func readLine() -> String? {
    while true {
      if let end = buffer.firstIndex(of: 0x0A) {
        let line = String(decoding: buffer[..<end], as: UTF8.self)
        buffer.removeSubrange(...end)
        return line
      }
      let chunk = handle.availableData
      if chunk.isEmpty {
        guard !buffer.isEmpty else { return nil }
        defer { buffer.removeAll() }
        return String(decoding: buffer, as: UTF8.self)
      }
      buffer += chunk
    }
  }
}

final class Fixture {
  let name: String
  let appID: String
  let executable: URL
  let log: FileHandle
  var child: Process!
  var input: FileHandle!
  var reader: LineReader!
  var seq = 0

  init(binary: URL, directory: URL, name: String) throws {
    let contents = directory.appendingPathComponent("\(name).app/Contents")
    let fileManager = FileManager.default
    try fileManager.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    executable = contents.appendingPathComponent("MacOS/PerformanceFixture")
    // A new file, not the old inode rewritten: macOS kills a process whose signed pages change.
    try? fileManager.removeItem(at: executable)
    try fileManager.copyItem(at: binary, to: executable)
    try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    appID = "com.qeude.defi.glitchfixture.\(name)"
    try ("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>"
      + "<key>CFBundleIdentifier</key><string>\(appID)</string>"
      + "<key>CFBundlePackageType</key><string>APPL</string>"
      + "<key>CFBundleExecutable</key><string>PerformanceFixture</string>"
      + "<key>NSPrincipalClass</key><string>NSApplication</string></dict></plist>")
      .write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
    self.name = name
    let logURL = directory.appendingPathComponent("\(name).log")
    if !fileManager.fileExists(atPath: logURL.path) { fileManager.createFile(atPath: logURL.path, contents: nil) }
    log = try FileHandle(forWritingTo: logURL)
    log.seekToEndOfFile()
    try start()
  }

  func start() throws {
    child = process([executable.path])
    let stdin = Pipe(), stdout = Pipe()
    child.standardInput = stdin
    child.standardOutput = stdout
    child.standardError = log
    try child.run()
    input = stdin.fileHandleForWriting
    reader = LineReader(stdout.fileHandleForReading)
    seq = 0
  }

  var pid: Int { Int(child.processIdentifier) }
  var alive: Bool { child.isRunning }

  func ask(_ command: String = "report", _ fields: KeyValuePairs<String, JSON> = [:]) throws -> JSON {
    try ask(command, fields.map { ($0.key, $0.value) })
  }

  func ask(_ command: String, _ fields: [(String, JSON)]) throws -> JSON {
    seq += 1
    var request = JSON(["seq": JSON(seq), "command": JSON(command)])
    for (key, value) in fields { request[key] = value }
    try input.write(contentsOf: Data((request.encoded() + "\n").utf8))
    while true {
      guard let line = reader.readLine() else { throw BenchError("fixture \(name) exited") }
      let report = try JSON.parse(line)
      // A launch error answers with seq -1: waiting for our seq would hang the run.
      if report["error"].truthy && (report["seq"] == JSON(seq) || report["seq"] == -1) {
        throw BenchError("fixture \(name): \(report["error"].string ?? report["error"].encoded())")
      }
      if report["seq"] == JSON(seq) { return report }
    }
  }

  func windows() throws -> [JSON] { try ask()["windows"].array }

  func quit() {
    try? input.close()
    if !wait(child, timeout: 5) {
      kill(child.processIdentifier, SIGKILL)
      child.waitUntilExit()
    }
  }
}

func parseStatus(_ text: String) -> [String: String] {
  var fields: [String: String] = [:]
  for token in text.split(whereSeparator: \.isWhitespace) {
    if let equals = token.firstIndex(of: "=") {
      fields[String(token[..<equals])] = String(token[token.index(after: equals)...])
    }
  }
  return fields
}

func settled(_ status: [String: String]) -> Bool {
  status["axPending"] == "false" && status["focusPending"] == "false" && status["animating"] == "false"
    && (status["drift"] ?? "").hasPrefix("0[") && status["settling"] == "0"
}

func digits(_ value: String?) -> Int? {
  guard let value, !value.isEmpty, value.allSatisfy(\.isASCII), value.allSatisfy(\.isNumber) else { return nil }
  return Int(value)
}

/// Daemon counters of motion cost, from `defi status`; a restarted daemon starts them again at 0. Left out: cached and
/// incremental snapshots, stale positions, focus retries and dropped frames, which vary across A/A runs as much as defects.
let counterNames = ["posWrites", "sizeWrites", "snapshotsFull", "appInventories", "parkingChecks", "parkingRepairs", "borderGeometry"]

func counters(_ status: [String: String]) -> [String: Int] {
  var fields = status
  fields["snapshotsFull"] = (status["snapshots"] ?? "").split(separator: "/").first.map(String.init)  // full/incremental/cached
  return Dictionary(uniqueKeysWithValues: counterNames.compactMap { name in digits(fields[name]).map { (name, $0) } })
}

final class Bench {
  let app: String
  let config: String
  let cli: String
  let out: URL
  let tools: URL
  let events: FileHandle
  let checks: FileHandle
  var fixtures: [Fixture] = []
  var hueOf: [Int: String] = [:]
  var scenario = ""
  var nextHue = 0
  var instant = false
  var homeWorkspace = ""
  var otherWorkspace = ""
  var main: [Int] = []
  var other: [Int] = []
  /// Counter totals at the last settled action: each settled event logs what changed since.
  var lastCounters: [String: Int] = [:]

  init(app: String, out: URL, tools: URL, config: String) throws {
    self.app = app
    self.config = config
    cli = URL(fileURLWithPath: app).appendingPathComponent("Contents/MacOS/defi").path
    self.out = out
    self.tools = tools
    events = try Bench.append(out.appendingPathComponent("events.jsonl"))
    checks = try Bench.append(out.appendingPathComponent("checks.jsonl"))
  }

  static func append(_ url: URL) throws -> FileHandle {
    if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
    let handle = try FileHandle(forWritingTo: url)
    handle.seekToEndOfFile()
    return handle
  }

  // MARK: daemon

  func cliRun(_ arguments: String..., timeout: Double = 20) throws -> (output: String, latency: Double, status: Int32) {
    let started = now()
    let result = try run([cli] + arguments, timeout: timeout)
    return (result.output.trimmingCharacters(in: .whitespacesAndNewlines), now() - started, result.status)
  }

  @discardableResult
  func command(_ arguments: [String]) throws -> Double {
    let started = now()
    _ = try run([cli] + arguments, timeout: 20)
    return now() - started
  }

  @discardableResult
  func command(_ arguments: String...) throws -> Double { try command(arguments) }

  /// `defi service restart`, except that the new daemon keeps the scratch config.
  func restartDaemon() throws {
    _ = try cliRun("handoff")
    let deadline = now() + 20
    while try now() < deadline && !daemons().isEmpty { nap(0.02) }
    while now() < deadline {
      // LaunchServices can refuse an open (-600) just after the previous daemon quits.
      if try run(["open", app, "--args", "--config", config]).status == 0 { return }
      nap(0.2)
    }
    throw BenchError("the daemon did not start again")
  }

  func trace() throws -> String { try cliRun("trace").output }
  func status() throws -> [String: String] { parseStatus(try cliRun("status").output) }
  func layout() throws -> JSON { try JSON.parse(try cliRun("list-workspaces", "--json").output) }
  func focused() throws -> Int? { digits(try status()["focused"]) }

  func windowIDs() throws -> Set<Int> {
    Set(try layout()["monitors"].array.flatMap { $0["workspaces"].array }.flatMap { $0["windows"].array }.compactMap { $0["id"].int })
  }

  func daemons() throws -> [Int] {
    try run(["pgrep", "-U", String(getuid()), "-x", "defi-daemon"]).output.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
  }

  func waitSettled(_ timeout: Double = settleSeconds) throws -> ([String: String], Bool) {
    let deadline = now() + timeout
    while now() < deadline {
      let status = try status()
      if settled(status) { return (status, true) }
      nap(0.05)
    }
    return (try status(), false)
  }

  // MARK: fixtures

  func fixture(_ name: String) throws -> Fixture {
    if let fixture = fixtures.first(where: { $0.name == name }) { return fixture }
    let fixture = try Fixture(binary: tools.appendingPathComponent("PerformanceFixture"),
                              directory: out.appendingPathComponent("fixtures"), name: name)
    fixtures.append(fixture)
    return fixture
  }

  var live: [Fixture] { fixtures.filter(\.alive) }

  @discardableResult
  func create(_ fixtureName: String, _ windowID: String, frame: [Int]? = nil) throws -> Int {
    // A colour no live window wears: a reused one reads as that window leaking.
    // Live per the fixtures themselves: Defi may not have discovered a window opened just before.
    var openNumbers = Set<Int>()
    for fixture in live { for window in try fixture.windows() { if let n = window["windowNumber"].int { openNumbers.insert(n) } } }
    let worn = Set(openNumbers.compactMap { hueOf[$0] })
    let index = hues.indices.first { !worn.contains("w\($0)") } ?? nextHue % hues.count
    nextHue += 1
    var fields: [(String, JSON)] = [("id", JSON(windowID)), ("hue", JSON(hues[index]))]
    if let frame, !frame.isEmpty { fields.append(("frame", JSON(frame))) }
    let report = try fixture(fixtureName).ask("create", fields)
    let number = try must(report["windows"].array.first { $0["id"].string == windowID }?["windowNumber"].int)
    hueOf[number] = "w\(index)"
    logEvent("create", ["window": JSON(number), "label": JSON(hueOf[number]!), "fixture": JSON(fixtureName)])
    return number
  }

  /// The window number holding the keyboard among fixture windows, and the frontmost pid.
  func keyWindow() throws -> (key: Int?, front: Int?) {
    var key: Int?, front: Int?
    for fixture in live {
      let report = try fixture.ask()
      front = report["frontmostPID"].int
      for window in report["windows"].array where window["key"].truthy && report["active"].truthy {
        key = window["windowNumber"].int
      }
    }
    return (key, front)
  }

  func keyEvents(since: Double) throws -> [(at: Double, fixture: String, id: JSON)] {
    var events: [(at: Double, fixture: String, id: JSON)] = []
    for fixture in live {
      for event in try fixture.ask()["events"].array
      where event["kind"].string == "key" && event["key"].truthy && event["at"].double >= since {
        events.append((event["at"].double, fixture.name, event["id"]))
      }
    }
    return events.sorted { ($0.at, $0.fixture, $0.id.encoded()) < ($1.at, $1.fixture, $1.id.encoded()) }
  }

  // MARK: logging

  @discardableResult
  func logEvent(_ action: String, _ fields: KeyValuePairs<String, JSON> = [:]) -> JSON {
    var record = JSON(["t": JSON(now()), "scenario": JSON(scenario), "action": JSON(action)])
    for (key, value) in fields { record[key] = value }
    events.write(Data((record.encoded() + "\n").utf8))
    return record
  }

  func check(_ kind: String, _ ok: Bool, _ fields: KeyValuePairs<String, JSON> = [:]) {
    var record = JSON(["t": JSON(now()), "scenario": JSON(scenario), "check": JSON(kind), "ok": JSON(ok)])
    for (key, value) in fields { record[key] = value }
    checks.write(Data((record.encoded() + "\n").utf8))
    if !ok { print("DEFECT", record.encoded()) }
  }

  // MARK: expectations

  func monitor(_ layout: JSON? = nil) throws -> JSON {
    try must((try layout ?? self.layout())["monitors"].array.first { $0["focused"].truthy })
  }

  func active(_ layout: JSON? = nil) throws -> JSON {
    try must(try monitor(layout)["workspaces"].array.first { $0["active"].truthy })
  }

  func activeID() throws -> String { try active()["id"].string ?? "" }

  func columns(_ workspace: JSON) -> [[Int]] {
    var columns: [JSON: [Int]] = [:]
    for window in workspace["windows"].array where window.has("column") {
      columns[window["column"], default: []].append(window["id"].int ?? 0)
    }
    return columns.keys.sorted { $0.double < $1.double }.map { columns[$0]! }
  }

  @discardableResult
  func act(_ action: String, _ args: [String], expect: Int? = nil, direction: String? = nil, settle: Bool = true,
           pause: Double = 0) throws -> JSON
  {
    let before = try daemons()
    let start = now()
    let latency = try command(args)
    // Stamped when the command was sent: Defi can start moving before the CLI returns.
    let record = logEvent(action, ["t": JSON(start), "completed": JSON(pythonRound(now(), 4)), "args": JSON(args),
                                   "latency": JSON(pythonRound(latency, 4)), "direction": JSON(direction),
                                   "expect": JSON(expect)])
    if latency > 0.5 {
      check("slow_command", false, ["action": JSON(action), "latency": JSON(pythonRound(latency, 3))])
    }
    if settle {
      nap(0.25)  // status reads settled until the daemon starts on the command
      try judge(action, start, expect, before)
    }
    if pause > 0 { nap(pause) }
    return record
  }

  @discardableResult
  func judge(_ action: String, _ start: Double, _ expectFocus: Int?, _ beforePIDs: [Int]?, writesQuiet: Bool = true,
             until: (() throws -> Bool)? = nil) throws -> JSON
  {
    if let until {
      // An event-driven action: wait for the daemon to see it before judging the state it leaves.
      let deadline = now() + 4
      while try now() < deadline && !until() { nap(0.05) }
      check("event_seen", try until(), ["action": JSON(action)])
    }
    let (settledStatus, ok) = try waitSettled()
    var status = settledStatus
    let reported = JSONObject.from(["axPending", "focusPending", "animating", "drift", "settling"].map { ($0, JSON(status[$0])) })
    check("unsettled", ok, ["action": JSON(action), "status": .object(reported)])
    if ok && writesQuiet {
      let writes = (Int(status["posWrites"] ?? "0") ?? 0, Int(status["sizeWrites"] ?? "0") ?? 0)
      nap(0.3)
      let later = try self.status()
      let delta = [(Int(later["posWrites"] ?? "0") ?? 0) - writes.0, (Int(later["sizeWrites"] ?? "0") ?? 0) - writes.1]
      check("endless_writes", delta == [0, 0], ["action": JSON(action), "delta": JSON(delta)])
      status = later
    }
    let focused = digits(status["focused"])
    if let expectFocus {
      check("logical_focus", focused == expectFocus,
            ["action": JSON(action), "focused": JSON(focused), "expected": JSON(expectFocus)])
      // Native focus: the expected fixture window holds the keyboard, unless it is in fullscreen elsewhere.
      let (key, front) = try keyWindow()
      // A fullscreen window's slot hands the keyboard to Defi's placeholder.
      var placeholder = fullscreenWindows(try layout()).contains(expectFocus)
      if placeholder { placeholder = try front.map { try daemons().contains($0) } ?? false }
      check("native_focus", key == expectFocus || placeholder,
            ["action": JSON(action), "key": JSON(key), "expected": JSON(expectFocus), "front": JSON(front)])
    }
    // Coherence: Defi's focused window is the one taking the keyboard, whatever was asked.
    let (key, front) = try keyWindow()
    let fixturePIDs = Set(live.map(\.pid))
    if let front, fixturePIDs.contains(front), let key, let focused {
      check("focus_coherence", key == focused, ["action": JSON(action), "key": JSON(key), "focused": JSON(focused)])
    }
    let flips = try keyEvents(since: start)
    let gained = flips.map(\.id)
    // Oscillation: one window gains the keyboard, loses it and gains it again within one action.
    let oscillating = gained.indices.contains { i in
      (i + 2..<max(i + 2, gained.count)).contains { j in gained[i] == gained[j] && gained[i] != gained[i + 1] }
    }
    if action != "workspace-burst" {  // its targets alternate on purpose
      check("focus_oscillation", !oscillating,
            ["action": JSON(action), "gained": .array(gained), "at": .array(flips.map { JSON(pythonRound($0.at, 3)) })])
      if oscillating {
        try trace().write(to: out.appendingPathComponent("oscillation-\(pythonRepr(pythonRound(start, 1)))-trace.txt"),
                          atomically: true, encoding: .utf8)
      }
    }
    let pids = try daemons()
    check("daemon_count", pids.count == 1, ["action": JSON(action), "pids": JSON(pids)])
    // Settled with frames off target: Defi knows a window is not where it should be.
    let drift = try self.status()["drift"] ?? "0"
    let driftCount = drift.split(separator: "[", omittingEmptySubsequences: false)[0]
    check("converged", driftCount == "0", ["action": JSON(action), "drift": JSON(drift)])
    if driftCount != "0" {
      try trace().write(to: out.appendingPathComponent("drift-\(pythonRepr(pythonRound(start, 1)))-trace.txt"),
                        atomically: true, encoding: .utf8)
    }
    if let beforePIDs, action != "restart" {
      check("crash", pids == beforePIDs, ["action": JSON(action), "before": JSON(beforePIDs), "after": JSON(pids)])
    }
    let totals = counters(status)
    let delta = JSONObject.from(counterNames.compactMap { name in
      totals[name].map { total in
        let last = lastCounters[name] ?? 0
        return (name, JSON(action != "restart" && total >= last ? total - last : total))  // a new daemon counts from 0
      }
    })
    lastCounters = totals
    let layout = try layout()
    logEvent("settled", ["of": JSON(action), "settled": JSON(ok), "focused": JSON(focused),
                         "visible": expectedHidden(layout), "fullscreen": JSON(fullscreenWindows(layout)),
                         "counters": .object(delta)])
    return layout
  }

  /// Labels that must not show: windows of every inactive workspace, and tabs behind another.
  func expectedHidden(_ layout: JSON) -> JSON {
    var hidden: [String] = []
    for monitor in layout["monitors"].array {
      for workspace in monitor["workspaces"].array {
        let windows = workspace["active"].truthy
          ? workspace["windows"].array.filter { $0["tab"].string == "hidden" } : workspace["windows"].array
        hidden += windows.compactMap { $0["id"].int.flatMap { hueOf[$0] } }
      }
    }
    return JSON(["hidden": JSON(hidden)])
  }

  func fullscreenWindows(_ layout: JSON) -> [Int] {
    layout["monitors"].array.flatMap { $0["workspaces"].array }.filter { $0["active"].truthy }
      .flatMap { $0["windows"].array }.filter { $0["nativeFullscreen"].truthy }.compactMap { $0["id"].int }
  }

  func neighbour(_ direction: String) throws -> Int? {
    let workspace = try active()
    let columns = columns(workspace)
    let selected = workspace["selectedWindowID"].int
    var index = columns.firstIndex { selected != nil && $0.contains(selected!) } ?? 0
    index = max(0, min(columns.count - 1, index + (direction == "right" ? 1 : -1)))
    return columns.isEmpty ? nil : columns[index][0]
  }

  func writeTrace(_ name: String) throws {
    try trace().write(to: out.appendingPathComponent(name), atomically: true, encoding: .utf8)
  }
}

extension JSONObject {
  static func from(_ pairs: [(String, JSON)]) -> JSONObject {
    var object = JSONObject()
    for (key, value) in pairs { object[key] = value }
    return object
  }
}
