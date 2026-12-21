import Darwin
import DefiConfig
import DefiIPC
import Foundation

/// The version of the app this CLI ships in.
var cliVersion: VersionInfo {
  let bundle = Bundle.main.executableURL.flatMap(appBundleURL(from:)).flatMap(Bundle.init(url:))
  return VersionInfo(bundle: bundle ?? .main)
}

func daemonVersion(_ options: Options) -> VersionInfo? {
  guard let response = try? sendCommand("version", to: options.socketURL), response.ok else { return nil }
  return try? JSONDecoder().decode(VersionInfo.self, from: Data(response.message.utf8))
}

enum Version {
  struct Report: Encodable {
    let cli: VersionInfo
    let daemon: VersionInfo?
    let matches: Bool
  }

  static func run(_ options: Options) throws {
    let cli = cliVersion
    let daemon = daemonVersion(options)
    let matches = daemon.map { $0 == cli } ?? false
    if options.json {
      Output.printEncoded(Report(cli: cli, daemon: daemon, matches: matches))
      return
    }
    print("defi \(cli.description)")
    guard let daemon else {
      print("daemon not running")
      return
    }
    print("daemon \(daemon.description)")
    if !matches { print("The daemon runs another build; restart it with: defi service restart") }
  }
}

enum Doctor {
  struct Check: Encodable {
    let name: String
    let status: String
    let detail: String
    var remedy: String?
  }

  static func run(_ options: Options) throws {
    let checks = self.checks(options)
    if options.json {
      Output.printEncoded(checks)
    } else {
      let width = checks.map(\.name.count).max() ?? 0
      for check in checks {
        let name = check.name.padding(toLength: width, withPad: " ", startingAt: 0)
        print("\(check.status.padding(toLength: 4, withPad: " ", startingAt: 0)) \(name)  \(check.detail)")
        if let remedy = check.remedy { print("     \(String(repeating: " ", count: width))  remedy: \(remedy)") }
      }
    }
    if checks.contains(where: { $0.status == "fail" }) { exit(1) }
  }

  static func checks(_ options: Options) -> [Check] {
    var checks: [Check] = []
    let cli = cliVersion
    let processes = processIDs(named: "defi-daemon").count
    guard let daemon = daemonVersion(options) else {
      checks.append(Check(
        name: "daemon", status: "fail", detail: "Defi is not running", remedy: "defi service start"))
      checks.append(configCheck(path: Config.defaultURL.path, daemonError: nil))
      return checks
    }
    checks.append(Check(name: "daemon", status: "ok", detail: "Defi \(daemon.description) is running"))
    checks.append(daemon == cli
      ? Check(name: "version", status: "ok", detail: "the CLI and the daemon are the same build")
      : Check(name: "version", status: "warn", detail: "CLI \(cli.description), daemon \(daemon.description)",
        remedy: "defi service restart"))
    checks.append(processes > 1
      ? Check(name: "instances", status: "fail", detail: "\(processes) defi-daemon processes fight over windows",
        remedy: "defi service restart")
      : Check(name: "instances", status: "ok", detail: "one defi-daemon"))
    guard let response = try? sendCommand("status --json", to: options.socketURL), response.ok,
      let status = try? JSONSerialization.jsonObject(with: Data(response.message.utf8)) as? [String: Any]
    else {
      checks.append(Check(name: "status", status: "warn", detail: "the daemon gave no status report"))
      return checks
    }
    switch status["accessibility"] as? String {
    case "granted":
      checks.append(Check(name: "accessibility", status: "ok", detail: "granted"))
    case "limited":
      checks.append(Check(name: "accessibility", status: "warn", detail: "granted for some apps only",
        remedy: "System Settings › Privacy & Security › System & App Protection Override"))
    default:
      checks.append(Check(name: "accessibility", status: "fail", detail: "denied: Defi cannot move windows",
        remedy: "System Settings › Privacy & Security › Accessibility"))
    }
    switch status["screenRecording"] as? String {
    case "granted": checks.append(Check(name: "screen-recording", status: "ok", detail: "granted"))
    case "disabled": checks.append(Check(name: "screen-recording", status: "ok", detail: "window previews are off"))
    default:
      checks.append(Check(name: "screen-recording", status: "warn",
        detail: "not granted: the Overview shows cards and windows move without the overlay",
        remedy: "System Settings › Privacy & Security › Screen & System Audio Recording"))
    }
    let arrangement = status["displayArrangement"] as? String ?? "unknown"
    checks.append(arrangement == "ambiguous" || arrangement.hasPrefix("failed")
      ? Check(name: "displays", status: "warn", detail: "display arrangement \(arrangement)",
        remedy: "rearrange the displays in System Settings › Displays")
      : Check(name: "displays", status: "ok", detail: "display arrangement \(arrangement)"))
    let conflicts = status["conflictingWindowManagers"] as? [String] ?? []
    checks.append(conflicts.isEmpty
      ? Check(name: "conflicts", status: "ok", detail: "no other window manager is running")
      : Check(name: "conflicts", status: "warn", detail: "also running: \(conflicts.joined(separator: ", "))",
        remedy: "defi quit-conflicting-window-managers"))
    if status["session"] as? String == "inactive" {
      checks.append(Check(name: "session", status: "warn", detail: "the screen is locked or asleep"))
    }
    checks.append(configCheck(
      path: status["configPath"] as? String ?? Config.defaultURL.path, daemonError: status["configError"] as? String))
    return checks
  }

  private static func configCheck(path: String, daemonError: String?) -> Check {
    do {
      _ = try Config.load(from: URL(filePath: path))
    } catch {
      return Check(name: "config", status: "fail", detail: "\(path): \(error)", remedy: "defi config edit")
    }
    if let daemonError {
      return Check(name: "config", status: "warn", detail: "the daemon kept its previous config: \(daemonError)",
        remedy: "save \(path) again")
    }
    return Check(name: "config", status: "ok", detail: FileManager.default.fileExists(atPath: path)
      ? "\(path) is valid" : "no config file; defaults apply")
  }

  static func processIDs(named name: String) -> [pid_t] {
    let count = proc_listallpids(nil, 0)
    guard count > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(count) + 16)
    let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    guard filled > 0 else { return [] }
    return pids.prefix(Int(filled)).filter { pid in
      guard pid > 0 else { return false }
      var buffer = [UInt8](repeating: 0, count: 256)
      let length = proc_name(pid, &buffer, UInt32(buffer.count))
      guard length > 0 else { return false }
      return String(decoding: buffer.prefix(Int(length)), as: UTF8.self) == name
    }
  }
}

enum ConfigCommand {
  static let usage = "expected config [--file <path>] path|check|get <key>|set <key> <value>|unset <key>|edit"

  static func run(_ arguments: [String], json: Bool) throws {
    var arguments = arguments
    var url = Config.defaultURL
    if arguments.first == "--file" {
      guard arguments.count >= 2 else { throw CLIFailure.usage(usage) }
      url = URL(filePath: arguments[1])
      arguments.removeFirst(2)
    }
    switch arguments.first {
    case "path":
      print(url.path)
    case "check":
      guard arguments.count <= 2 else { throw CLIFailure.usage(usage) }
      let target = arguments.count == 2 ? URL(filePath: arguments[1]) : url
      try check(target)
      Output.success("\(target.path) is valid", json: json)
    case "get":
      guard arguments.count == 2 else { throw CLIFailure.usage(usage) }
      let (table, key) = split(arguments[1])
      guard let value = document(at: url).value(table: table, key: key) else {
        throw CLIFailure(code: "not-found", message: "\(arguments[1]) is not set in \(url.path); the default applies")
      }
      Output.success(value, json: json)
    case "set":
      guard arguments.count >= 3 else { throw CLIFailure.usage(usage) }
      try write(url, key: arguments[1], value: tomlValue(arguments.dropFirst(2).joined(separator: " ")))
      Output.success("set \(arguments[1])", json: json)
    case "unset":
      guard arguments.count == 2 else { throw CLIFailure.usage(usage) }
      try write(url, key: arguments[1], value: nil)
      Output.success("unset \(arguments[1])", json: json)
    case "edit":
      guard arguments.count == 1 else { throw CLIFailure.usage(usage) }
      try edit(url)
      try check(url)
      Output.success("\(url.path) is valid", json: json)
    default:
      throw CLIFailure.usage(usage)
    }
  }

  private static func check(_ url: URL) throws {
    do {
      _ = try Config.load(from: url)
    } catch {
      throw CLIFailure(code: "invalid-config", message: "\(url.path): \(error)")
    }
  }

  /// `layout.gaps` names key `gaps` in table `layout`; a key without a dot is top-level.
  static func split(_ path: String) -> (table: String, key: String) {
    guard let dot = path.lastIndex(of: ".") else { return ("", path) }
    return (String(path[..<dot]), String(path[path.index(after: dot)...]))
  }

  /// Keeps TOML values as written and quotes a bare word, so `set mod ctrl+alt` works.
  static func tomlValue(_ input: String) -> String {
    let trimmed = input.trimmingCharacters(in: .whitespaces)
    if ["true", "false"].contains(trimmed) || Double(trimmed) != nil
      || ["\"", "'", "[", "{"].contains(where: trimmed.hasPrefix)
    {
      return trimmed
    }
    let escaped = trimmed.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "\"\(escaped)\""
  }

  private static func document(at url: URL) -> LosslessTOMLDocument {
    LosslessTOMLDocument((try? String(contentsOf: url, encoding: .utf8)) ?? "")
  }

  /// Writes only a file Defi accepts; on any error the file is left as it was.
  static func write(_ url: URL, key: String, value: String?) throws {
    let original = try? Data(contentsOf: url)
    guard original.map({ String(data: $0, encoding: .utf8) != nil }) ?? true else {
      throw CLIFailure(code: "invalid-config", message: "\(url.path) is not UTF-8; it was left unchanged")
    }
    var document = document(at: url)
    let (table, name) = split(key)
    document.set(table: table, key: name, value: value)
    let updated = Data(document.render().utf8)
    do {
      _ = try Config.decode(updated)
    } catch {
      throw CLIFailure(code: "invalid-config", message: "\(key): \(error); \(url.path) was left unchanged")
    }
    guard updated != original else { return }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try updated.write(to: url, options: .atomic)
  }

  private static func edit(_ url: URL) throws {
    let environment = ProcessInfo.processInfo.environment
    let editor = environment["VISUAL"] ?? environment["EDITOR"] ?? "vi"
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", "\(editor) \"$1\"", "defi-config-edit", url.path]
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw CLIFailure(code: "failed", message: "\(editor) exited with status \(process.terminationStatus)")
    }
  }
}
