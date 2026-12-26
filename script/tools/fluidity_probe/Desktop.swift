// Fixture windows and daemon helpers for desktop probes run under script/desktop_lock.sh.
import CommonCrypto
import Darwin
import Foundation

struct ProbeError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

/// The repository, from this file at script/tools/fluidity_probe/; the probe runs on the machine that built it.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().path
let home = FileManager.default.homeDirectoryForCurrentUser.path
let cli = home + "/Applications/Defi.app/Contents/MacOS/defi"

func realpath(_ path: String) -> String? {
  guard let resolved = Darwin.realpath(path, nil) else { return nil }
  defer { free(resolved) }
  return String(cString: resolved)
}

// MARK: Clocks

/// time.time(): nanoseconds over 1e9, as CPython converts them.
func wallClock() -> Double { Double(clock_gettime_nsec_np(CLOCK_REALTIME)) / 1e9 }
func monotonic() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
func sleep(seconds: Double) { if seconds > 0 { Thread.sleep(forTimeInterval: seconds) } }

// MARK: Processes

final class Box<T>: @unchecked Sendable {
  var value: T
  init(_ value: T) { self.value = value }
}

enum Output {
  case inherit, capture, file(FileHandle)
}

enum Errors {
  case inherit, discard, merge
}

/// Runs a command found on PATH; throws on timeout (after killing it), returns status and stdout.
@discardableResult
func spawn(_ arguments: [String], output: Output = .capture, errors: Errors = .discard, cwd: String? = nil,
           environment: [String: String]? = nil, timeout: Double? = nil) throws -> (status: Int32, out: Data) {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = arguments
  if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
  if let environment { process.environment = environment }
  let pipe = Pipe()
  if errors == .discard { process.standardError = FileHandle.nullDevice }
  switch output {
  case .inherit: break
  case .capture:
    process.standardOutput = pipe
    if errors == .merge { process.standardError = pipe }
  case let .file(handle):
    process.standardOutput = handle
    if errors == .merge { process.standardError = handle }
  }
  let done = DispatchSemaphore(value: 0)
  process.terminationHandler = { _ in done.signal() }
  try process.run()
  let data = Box(Data())
  let drained = DispatchSemaphore(value: 0)
  if case .capture = output {
    let reader = pipe.fileHandleForReading
    DispatchQueue.global().async {
      data.value = reader.readDataToEndOfFile()
      drained.signal()
    }
  } else {
    drained.signal()
  }
  if let timeout, done.wait(timeout: .now() + timeout) == .timedOut {
    kill(process.processIdentifier, SIGKILL)
    done.wait()
    throw ProbeError("Command timed out after \(timeout)s: \(arguments)")
  } else if timeout == nil {
    done.wait()
  }
  drained.wait()
  return (process.terminationStatus, data.value)
}

/// subprocess.run(check=True, capture_output=True).
func check(_ arguments: [String], timeout: Double? = nil) throws -> Data {
  let (status, out) = try spawn(arguments, timeout: timeout)
  if status != 0 { throw ProbeError("Command failed (\(status)): \(arguments)") }
  return out
}

/// subprocess.check_output(text=True).strip()
func output(_ arguments: [String], timeout: Double? = nil) throws -> String {
  let (status, out) = try spawn(arguments, errors: .inherit, timeout: timeout)
  if status != 0 { throw ProbeError("Command failed (\(status)): \(arguments)") }
  return String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

let idleS = 10.0

func locked() throws -> Bool {
  try spawn([root + "/script/desktop_lock.sh", "--check"], output: .inherit, errors: .inherit).status == 0
}

/// checkpoint, restore or start through script/desktop_session.sh.
func session(_ mode: String, _ directory: String? = nil) throws {
  let status = try spawn([root + "/script/desktop_session.sh", mode] + (directory.map { [$0] } ?? []), output: .inherit,
                          errors: .inherit).status
  if status != 0 { throw ProbeError("desktop_session.sh \(mode) failed (\(status))") }
}

func command(_ arguments: String...) throws -> String { try command(arguments) }
func command(_ arguments: [String]) throws -> String { try output([cli] + arguments, timeout: 15) }

func daemonCount() throws -> Int {
  guard let n = Int(try output([root + "/script/desktop_session.sh", "daemons"])) else { throw ProbeError("bad daemon count") }
  return n
}

@discardableResult
func run(_ arguments: [String], log: String? = nil, timeout: Double = 600) throws -> String {
  var raw: String
  let status: Int32
  if let log {
    FileManager.default.createFile(atPath: log, contents: nil)
    let handle = FileHandle(forWritingAtPath: log)!
    defer { try? handle.close() }
    status = try spawn(arguments, output: .file(handle), errors: .merge, cwd: root, timeout: timeout).status
    raw = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
  } else {
    let result = try spawn(arguments, errors: .merge, cwd: root, timeout: timeout)
    status = result.status
    raw = String(decoding: result.out, as: UTF8.self)
  }
  if status != 0 {
    throw ProbeError("Command failed (\(status)): \(arguments); log=\(log ?? "None")\n\(String(raw.suffix(2000)))")
  }
  return raw.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Reads lines from a pipe with a deadline, as selectors and readline do.
final class LineReader {
  let fd: Int32
  var buffer: [UInt8] = []
  init(_ handle: FileHandle) { fd = handle.fileDescriptor }

  /// A line without its newline, nil when the deadline passes first; throws at end of file.
  func line(before deadline: Double) throws -> String? {
    while true {
      if let newline = buffer.firstIndex(of: 0x0A) {
        let line = String(decoding: buffer[..<newline], as: UTF8.self)
        buffer.removeSubrange(...newline)
        return line
      }
      let remaining = deadline - monotonic()
      if remaining <= 0 { return nil }
      var poll = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let ready = Darwin.poll(&poll, 1, Int32(min(remaining * 1000, 1e9)) + 1)
      if ready < 0 && errno == EINTR { continue }
      if ready <= 0 { continue }
      var chunk = [UInt8](repeating: 0, count: 65536)
      let n = read(fd, &chunk, chunk.count)
      if n < 0 && errno == EINTR { continue }
      if n <= 0 { throw ProbeError("end of file") }
      buffer += chunk[..<n]
    }
  }
}

func sha256Hex(_ text: String) -> String {
  var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
  let bytes = Array(text.utf8)
  CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
  return digest.map { String(format: "%02x", $0) }.joined()
}

final class Fixture {
  let applicationID: String
  let process = Process()
  let input: FileHandle
  let reader: LineReader
  let log: FileHandle
  var sequence = 0
  var pid: Int32 { process.processIdentifier }

  init(_ binary: String, _ logPath: String) throws {
    let logURL = URL(fileURLWithPath: logPath)
    let contents = logURL.deletingPathExtension().appendingPathExtension("app").appendingPathComponent("Contents")
    let executable = contents.appendingPathComponent("MacOS/PerformanceFixture")
    if FileManager.default.fileExists(atPath: executable.deletingLastPathComponent().path) {
      throw ProbeError("File exists: \(executable.deletingLastPathComponent().path)")
    }
    try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(atPath: binary, toPath: executable.path)
    let resolved = (realpath(logURL.deletingLastPathComponent().path) ?? logURL.deletingLastPathComponent().path)
      + "/" + logURL.lastPathComponent
    applicationID = "com.qeude.defi.performancefixture." + sha256Hex(resolved).prefix(12)
    let plist: [String: String] = [
      "CFBundleIdentifier": applicationID, "CFBundlePackageType": "APPL", "CFBundleExecutable": "PerformanceFixture",
      "NSPrincipalClass": "NSApplication",
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    FileManager.default.createFile(atPath: logPath, contents: nil)
    log = FileHandle(forWritingAtPath: logPath)!
    let stdin = Pipe(), stdout = Pipe()
    process.executableURL = executable
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = log
    try process.run()
    input = stdin.fileHandleForWriting
    reader = LineReader(stdout.fileHandleForReading)
  }

  @discardableResult
  func ask(_ command: String = "report", _ fields: [(String, JSON)] = []) throws -> Object {
    sequence += 1
    let request = JSON.object(Object([("seq", .int(sequence)), ("command", .string(command))] + fields))
    try input.write(contentsOf: Data((request.dumps() + "\n").utf8))
    let deadline = monotonic() + 15
    while monotonic() < deadline {
      do {
        guard let line = try reader.line(before: deadline) else { break }
        try log.write(contentsOf: Data((line + "\n").utf8))
        guard let report = try JSON.parse(line).object else { throw ProbeError("Fixture error: " + line) }
        if report["errors"]?.truthy ?? false || report["error"]?.truthy ?? false {
          throw ProbeError("Fixture error: " + line)
        }
        if report["seq"] == .int(sequence) { return report }
      } catch let error as ProbeError where error.description == "end of file" {
        throw ProbeError("Fixture exited before completing operation")
      }
    }
    throw ProbeError("Fixture response timed out")
  }

  func close() {
    try? input.close()
    func wait(_ seconds: Double) -> Bool {
      let deadline = monotonic() + seconds
      while process.isRunning && monotonic() < deadline { usleep(10_000) }
      return !process.isRunning
    }
    if !wait(5) {
      process.terminate()
      if !wait(5) {
        kill(pid, SIGKILL)
        process.waitUntilExit()
      }
    }
    try? log.close()
  }
}

func idleSeconds() throws -> Double {
  let text = try output(["ioreg", "-c", "IOHIDSystem", "-d", "4"])
  guard let range = text.range(of: #""HIDIdleTime" = (\d+)"#, options: .regularExpression),
        let value = Double(text[range].split(separator: " ").last!)
  else { throw ProbeError("no HIDIdleTime") }
  return value / 1e9
}

func waitForIdle(_ seconds: Double = idleS, timeout: Double? = nil) throws {
  let started = monotonic()
  var announced = false
  while try idleSeconds() < seconds {
    if let timeout, monotonic() - started >= timeout {
      throw ProbeError("Desktop stayed active while waiting to start the probe")
    }
    if !announced {
      print(String(format: "waiting for %.0fs without keyboard or mouse input", seconds))
      fflush(stdout)
      announced = true
    }
    sleep(seconds: 1)
  }
}

func activate(_ pid: Int32) throws {
  // Cooperative activation lets the frontmost app refuse an app's own activation request.
  try run(["osascript", "-e", "tell application \"System Events\" to set frontmost of (first process whose unix id is \(pid)) to true"])
}

func alertCount() throws -> Int {
  let (status, out) = try spawn(["osascript", "-e", "tell application \"System Events\" to count windows of "
    + "(processes whose name is \"UserNotificationCenter\")"], timeout: 10)
  guard status == 0 else { return 0 }
  let text = String(decoding: out, as: UTF8.self)
  return text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.reduce(0, +)
}

func waitForQuietAlerts(_ quiet: Double = 5) throws {
  // A daemon start can raise a system permission alert that steals focus when it appears;
  // alerts already on screen are left for the user.
  var since = monotonic(), count = try alertCount()
  while monotonic() - since < quiet {
    sleep(seconds: 0.5)
    let current = try alertCount()
    if current > count { since = monotonic() }
    count = current
  }
}

func settled(_ status: String) -> Bool {
  ["axPending=false", "focusPending=false", "animating=false", "drift=0[", "settling=0 "].allSatisfy(status.contains)
}

func firstMatch(_ pattern: String, _ text: String) -> [String]? {
  let regex = try! NSRegularExpression(pattern: pattern)
  let ns = text as NSString
  guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
  return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
}

typealias Expected = (fixture: Int, id: String, number: Int)

func ownedObservation(_ fixtures: [Fixture], _ expected: [Expected], _ workspace: String, _ status: String,
                      _ state: Object, _ reports: [Object], _ discovered: Set<Int>, requireFocus: Bool = true,
                      selected: Int? = nil) throws -> JSON {
  let windows = reports.enumerated().flatMap { i, report in report["windows"]!.array!.map { (i, $0.object!) } }
  let actual = windows.map { i, w in (i, w["id"]!.string ?? "", Int(w["windowNumber"]!.number!)) }
  let ownedIDs = Set(expected.map(\.number))
  let apps = Set(expected.map { fixtures[$0.fixture].applicationID })
  let workspaces = state["workspaces"]!.array!.map { $0.object! }
  let active = workspaces.first { $0["active"]?.truthy ?? false }
  let sortedExpected = expected.sorted { a, b in
    a.fixture != b.fixture ? a.fixture < b.fixture : a.id != b.id ? comparePython(a.id, b.id) : a.number < b.number
  }
  func strings(_ w: Object) -> Set<String> { Set(w["applications"]!.array!.compactMap(\.string)) }
  let sameWindows = actual.count == sortedExpected.count
    && zip(actual, sortedExpected).allSatisfy { $0.0 == $1.fixture && $0.1 == $1.id && $0.2 == $1.number }
  guard !expected.isEmpty, sameWindows, ownedIDs.count == expected.count, ownedIDs.isSubset(of: discovered),
        let active, active["id"]?.string == workspace, active["windowCount"]?.number == Double(expected.count),
        strings(active) == apps,
        !workspaces.contains(where: { !($0["active"]?.truthy ?? false) && !apps.isDisjoint(with: strings($0)) })
  else { throw ProbeError("Missed owned discovery, foreign window or workspace change") }
  if reports.map({ $0["completed"]!.number! }).reduce(0, +) != Double(expected.count)
    || reports.contains(where: { $0["pending"]?.truthy ?? false }) {
    throw ProbeError("Incomplete fixture operations")
  }
  let focused = firstMatch(#"\bfocused=(\d+)"#, status).flatMap { Int($0[1]) }
  guard let target = windows.first(where: { $0.1["windowNumber"]?.number == focused.map(Double.init) }),
        selected == nil || focused == selected
  else { throw ProbeError("Wrong logical focus") }
  let (i, window) = target
  if requireFocus && (!(window["key"]?.truthy ?? false) || !(reports[i]["active"]?.truthy ?? false)
    || reports[i]["frontmostPID"]?.number != Double(fixtures[i].pid)) {
    throw ProbeError("Wrong native focus; command focus is only writer completion")
  }
  if !settled(status) { throw ProbeError("Unsettled native frames") }
  for (_, w) in windows {
    let frame = w["frame"]!.array!.map { $0.number! }
    if !frame.allSatisfy(\.isFinite) || frame[2...].min()! <= 0 { throw ProbeError("Invalid native frame") }
  }
  return .object(Object([("focus", [.int(i), window["id"]!]),
                         ("windows", .array(windows.map { i, w in [.int(i), w["id"]!, w["frame"]!] }))]))
}

func waitOwned(_ fixtures: [Fixture], _ expected: [Expected], _ workspace: String, _ discovered: inout Set<Int>,
               requireFocus: Bool = true, selected: Int? = nil, timeout: Double = 15) throws {
  let deadline = monotonic() + timeout
  var stableSince: Double?, previous: JSON?
  var error = "No observation"
  let snapshot = try! NSRegularExpression(pattern: #"window-snapshot .*?discovered=\d+\[([\d,]*)\]"#)
  while monotonic() < deadline {
    let status = try command("status")
    // The workload lives on its workspace's monitor; other displays only stay as they are.
    let monitors = try JSON.parse(try command("list-workspaces", "--json"))["monitors"]!.array!.map { $0.object! }
      .filter { $0["workspaces"]!.array!.contains { $0["id"]?.string == workspace } }
    if monitors.count != 1 { throw ProbeError("Frozen native workload requires its workspace on one monitor") }
    let trace = try command("trace") as NSString
    for m in snapshot.matches(in: trace as String, range: NSRange(location: 0, length: trace.length)) {
      for value in trace.substring(with: m.range(at: 1)).split(separator: ",") { if let v = Int(value) { discovered.insert(v) } }
    }
    let reports = try fixtures.map { try $0.ask() }
    do {
      let observation = try ownedObservation(fixtures, expected, workspace, status, monitors[0], reports, discovered,
                                             requireFocus: requireFocus, selected: selected)
      let now = monotonic()
      if observation != previous { stableSince = now; previous = observation }
      if now - stableSince! >= 0.30 { return }
    } catch let failure as ProbeError {
      error = failure.description
      stableSince = nil
      previous = nil
    }
    sleep(seconds: 0.05)
  }
  throw ProbeError("Owned readiness/native focus did not converge within \(Int(timeout))s: \(error)")
}

// MARK: Daemon cost

/// CPU ms, instructions, wakeups and footprint MiB of a process, read without spawning one.
func usage(_ pid: Int32) throws -> (cpuMS: Double, instructions: Int, wakeups: Int, footprintMiB: Double, residentMiB: Double) {
  var info = rusage_info_v4()
  let status = withUnsafeMutablePointer(to: &info) {
    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
  }
  if status != 0 { throw ProbeError("proc_pid_rusage \(pid)") }
  var timebase = mach_timebase_info_data_t()
  mach_timebase_info(&timebase)
  // Python divides the integers exactly; both fit a double, so one division rounds the same.
  let ticks = Double((info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer)) / Double(timebase.denom)
  return (ticks / 1e6, Int(info.ri_instructions), Int(info.ri_pkg_idle_wkups + info.ri_interrupt_wkups),
          Double(info.ri_phys_footprint) / 1048576, Double(info.ri_resident_size) / 1048576)
}
