import Darwin
import DefiConfig
import DefiIPC
import Foundation

/// The version of the app this CLI ships in.
var cliVersion: VersionInfo {
  let bundle = Bundle.main.executableURL.flatMap(appBundleURL(from:)).flatMap(Bundle.init(url:))
  return VersionInfo(bundle: bundle ?? .main)
}

enum DaemonVersion {
  case notRunning
  /// Something listens on the socket, but no usable reply came back.
  case unresponsive
  /// A daemon from before `version` existed.
  case older
  case known(VersionInfo)
}

func daemonVersion(_ options: Options) -> DaemonVersion {
  let response: CommandResponse
  do {
    response = try sendCommand("version", to: options.socketURL)
  } catch IPCError.systemCall("connect", ENOENT), IPCError.systemCall("connect", ECONNREFUSED) {
    return .notRunning
  } catch {
    return .unresponsive
  }
  guard response.ok, let info = try? JSONDecoder().decode(VersionInfo.self, from: Data(response.message.utf8)) else {
    return .older
  }
  return .known(info)
}

enum Version {
  struct Report: Encodable {
    let cli: VersionInfo
    let daemon: VersionInfo?
    let running: Bool
    let matches: Bool
  }

  static func run(_ options: Options) throws {
    let cli = cliVersion
    let state = daemonVersion(options)
    var daemon: VersionInfo?
    if case .known(let info) = state { daemon = info }
    let running = if case .notRunning = state { false } else { true }
    let answers = if case .unresponsive = state { false } else { running }
    let matches = daemon == cli
    if options.json {
      Output.printEncoded(Report(cli: cli, daemon: daemon, running: running, matches: matches))
      return
    }
    print("defi \(cli.description)")
    switch state {
    case .notRunning: print("daemon not running")
    case .unresponsive: print("daemon running but not answering; see defi doctor")
    case .older: print("daemon: an older build that cannot report its version")
    case .known(let info): print("daemon \(info.description)")
    }
    if !matches, answers { print("The daemon runs another build; restart it with: defi service restart") }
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
      print(report(checks))
    }
    if checks.contains(where: { $0.status == "fail" }) { exit(1) }
  }

  static func report(_ checks: [Check]) -> String {
    let width = checks.map(\.name.count).max() ?? 0
    return checks.map { check in
      let name = check.name.padding(toLength: width, withPad: " ", startingAt: 0)
      let line = "\(check.status.padding(toLength: 4, withPad: " ", startingAt: 0)) \(name)  \(check.detail)"
      guard let remedy = check.remedy else { return line }
      return "\(line)\n     \(String(repeating: " ", count: width))  remedy: \(remedy)"
    }.joined(separator: "\n")
  }

  static func checks(_ options: Options) -> [Check] {
    var checks: [Check] = []
    let cli = cliVersion
    let processes = processIDs(named: "defi-daemon").count
    switch daemonVersion(options) {
    case .notRunning:
      checks.append(Check(
        name: "daemon", status: "fail", detail: "Defi is not running", remedy: "defi service start"))
      checks.append(configCheck(path: Config.defaultURL.path, daemonError: nil))
      return checks
    case .unresponsive:
      checks.append(Check(
        name: "daemon", status: "fail", detail: "Defi is running but does not answer",
        remedy: "killall -9 defi-daemon; defi service start"))
      checks.append(instancesCheck(processes))
      checks.append(configCheck(path: Config.defaultURL.path, daemonError: nil))
      return checks
    case .older:
      checks.append(Check(name: "daemon", status: "ok", detail: "Defi is running"))
      checks.append(Check(name: "version", status: "warn", detail: "the daemon is older than this CLI (\(cli.description))",
        remedy: "defi service restart"))
    case .known(let daemon):
      checks.append(Check(name: "daemon", status: "ok", detail: "Defi \(daemon.description) is running"))
      checks.append(daemon == cli
        ? Check(name: "version", status: "ok", detail: "the CLI and the daemon are the same build")
        : Check(name: "version", status: "warn", detail: "CLI \(cli.description), daemon \(daemon.description)",
          remedy: "defi service restart"))
    }
    checks.append(instancesCheck(processes))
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
        remedy: accessibilityRemedy))
    default:
      checks.append(Check(name: "accessibility", status: "fail", detail: "denied: Defi cannot move windows",
        remedy: accessibilityRemedy))
    }
    if let check = windowManagementCheck(status) { checks.append(check) }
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

  private static func instancesCheck(_ processes: Int) -> Check {
    processes > 1
      ? Check(name: "instances", status: "fail", detail: "\(processes) defi-daemon processes fight over windows",
        remedy: "defi service restart")
      : Check(name: "instances", status: "ok", detail: "one defi-daemon")
  }

  private static var accessibilityRemedy: String {
    if #available(macOS 27.3, *) {
      "System Settings › Privacy & Security › System & App Protection Override"
    } else {
      "System Settings › Privacy & Security › Accessibility"
    }
  }

  /// Nil when the daemon is too old to say whether it manages windows.
  static func windowManagementCheck(_ status: [String: Any]) -> Check? {
    let name = "window-management"
    guard let active = status["windowManagement"] as? Bool else { return nil }
    if active { return Check(name: name, status: "ok", detail: "Defi arranges windows") }
    switch status["windowManagementBlockedBy"] as? String {
    case "welcome-window":
      return Check(name: name, status: "fail", detail: "off until the welcome window is closed",
        remedy: "finish or skip the welcome window")
    case "accessibility":
      return Check(name: name, status: "fail", detail: "off until Defi may control every app", remedy: accessibilityRemedy)
    default:
      return Check(name: name, status: "fail", detail: "off", remedy: "finish the welcome window and grant the permissions")
    }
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
    if let notice = Config.unknownKeysNotice(Config.unknownKeys(at: URL(filePath: path))) {
      return Check(name: "config", status: "warn", detail: "\(path) is valid, but \(notice)", remedy: "defi config edit")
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
  static let usage =
    "expected config [--file <path>] path|check|get <key>|set <key> <value>|unset <key>|edit|workspace add|rename|remove"
  static let workspaceUsage =
    "expected config workspace add <name>|rename <old> <new>|remove <name> [--clear-rules]"

  static func run(_ arguments: [String], json: Bool) throws {
    var arguments = arguments
    var url = Config.defaultURL
    var isNamed = false
    if arguments.first == "--file" {
      guard arguments.count >= 2 else { throw CLIFailure.usage(usage) }
      url = URL(filePath: arguments[1])
      isNamed = true
      arguments.removeFirst(2)
    }
    switch arguments.first {
    case "path":
      guard arguments.count == 1 else { throw CLIFailure.usage(usage) }
      Output.success(url.path, json: json)
    case "check":
      guard arguments.count <= 2 else { throw CLIFailure.usage(usage) }
      if arguments.count == 2 {
        url = URL(filePath: arguments[1])
        isNamed = true
      }
      Output.success(try check(url, isNamed: isNamed), json: json)
    case "get":
      guard arguments.count == 2 else { throw CLIFailure.usage(usage) }
      let path = try split(arguments[1])
      if isNamed { try requireFile(url) }
      guard let value = try document(at: url).value(table: path.table, key: path.key, occurrence: path.occurrence) else {
        throw CLIFailure(code: "not-found", message: "\(arguments[1]) is not set in \(url.path); the default applies")
      }
      Output.success(value, json: json)
    case "set":
      guard arguments.count >= 3 else { throw CLIFailure.usage(usage) }
      try write(url, key: arguments[1], value: tomlValue(arguments.dropFirst(2).joined(separator: " ")))
      Output.success("set \(arguments[1])", json: json)
    case "unset":
      guard arguments.count == 2 else { throw CLIFailure.usage(usage) }
      if isNamed { try requireFile(url) }
      let path = try split(arguments[1])
      let document = try document(at: url)
      let isSet = path.key.isEmpty
        || document.value(table: path.table, key: path.key, occurrence: path.occurrence) != nil
      guard isSet || !document.defines(table: path.table, key: path.key) else {
        throw CLIFailure(
          code: "failed", message: "\(arguments[1]) is set as a dotted key or in an inline table; remove it from \(url.path) by hand")
      }
      try write(url, key: arguments[1], value: nil)
      Output.success(isSet ? "unset \(arguments[1])" : "\(arguments[1]) was not set", json: json)
    case "workspace":
      Output.success(try workspace(url, Array(arguments.dropFirst())), json: json)
    case "edit":
      guard arguments.count == 1 else { throw CLIFailure.usage(usage) }
      try edit(url)
      Output.success(try check(url, isNamed: isNamed), json: json)
    default:
      throw CLIFailure.usage(usage)
    }
  }

  /// The default config may be absent; a file the user named must exist.
  static func check(_ url: URL, isNamed: Bool) throws -> String {
    if isNamed { try requireFile(url) }
    do {
      _ = try Config.load(from: url)
    } catch {
      throw CLIFailure(code: "invalid-config", message: "\(url.path): \(error)")
    }
    guard FileManager.default.fileExists(atPath: url.path) else { return "no config file at \(url.path); defaults apply" }
    return "\(url.path) is valid" + (Config.unknownKeysNotice(Config.unknownKeys(at: url)).map { ", but \($0)" } ?? "")
  }

  private static func requireFile(_ url: URL) throws {
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw CLIFailure(code: "not-found", message: "\(url.path) does not exist")
    }
  }

  struct KeyPath: Equatable {
    var table: String
    var key: String
    /// Which `[[rules]]` entry, 0-based; 0 for an ordinary table.
    var occurrence = 0
  }

  /// `layout.gaps` names key `gaps` in table `layout`; a key without a dot is top-level.
  /// A quoted part keeps its dots, and `rules.2.app_id` names a key of the second rule.
  static func split(_ path: String) throws -> KeyPath {
    var parts: [String] = []
    var current = ""
    var quote: Character?
    for character in path {
      if let open = quote {
        if character == open { quote = nil }
        current.append(character)
      } else if character == "." {
        parts.append(current)
        current = ""
      } else {
        if character == "\"" || character == "'" { quote = character }
        current.append(character)
      }
    }
    parts.append(current)
    guard quote == nil, !parts.contains(where: \.isEmpty) else {
      throw CLIFailure(code: "invalid-argument", message: "'\(path)' is not a key such as layout.gaps")
    }
    if parts.first == "rules" {
      guard parts.count <= 3, parts.count >= 2, let index = Int(parts[1]), index >= 1 else {
        throw CLIFailure(code: "invalid-argument", message: "rules keys look like rules.<n>.<key>, n from 1")
      }
      return KeyPath(table: "rules", key: parts.count == 3 ? unquoted(parts[2]) : "", occurrence: index - 1)
    }
    let key = unquoted(parts.removeLast())
    return KeyPath(table: parts.joined(separator: "."), key: key)
  }

  private static func unquoted(_ part: String) -> String {
    guard part.count >= 2, let first = part.first, first == part.last, first == "\"" || first == "'" else { return part }
    return String(part.dropFirst().dropLast())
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

  private static func document(at url: URL) throws -> LosslessTOMLDocument {
    LosslessTOMLDocument(try source(of: try contents(of: url), at: url))
  }

  /// The file's bytes, or nil when it does not exist; any other read error stops the command.
  private static func contents(of url: URL) throws -> Data? {
    do {
      return try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      throw CLIFailure(code: "failed", message: "cannot read \(url.path): \(error.localizedDescription); it was left unchanged")
    }
  }

  private static func source(of data: Data?, at url: URL) throws -> String {
    guard let source = data.map({ String(data: $0, encoding: .utf8) }) ?? "" else {
      throw CLIFailure(code: "invalid-config", message: "\(url.path) is not UTF-8; it was left unchanged")
    }
    return source
  }

  /// Writes only a file Defi accepts; on any error the file is left as it was.
  static func write(_ url: URL, key: String, value: String?) throws {
    let path = try split(key)
    try commit(url, describing: key) { document, _ in
      let rules = document.arrayTableCount("rules")
      switch (path.table, path.key, value) {
      case ("rules", "", .some):
        throw CLIFailure(code: "invalid-argument", message: "set a key of the rule, such as rules.\(path.occurrence + 1).app_id")
      case ("rules", "", nil):
        guard path.occurrence < rules else { throw ruleNotFound(path, rules) }
        document.removeArrayTable("rules", occurrence: path.occurrence)
      case ("rules", _, .some(let value)) where path.occurrence == rules:
        document.appendArrayTable("rules", values: [(path.key, value)])
      case ("rules", _, _) where path.occurrence > rules || (value == nil && path.occurrence == rules):
        throw ruleNotFound(path, rules)
      default:
        document.set(table: path.table, key: path.key, value: value, occurrence: path.occurrence)
      }
    }
  }

  /// Adds, renames, or removes a named workspace with everything that refers to it, as Settings does.
  @discardableResult
  static func workspace(_ url: URL, _ arguments: [String]) throws -> String {
    try commit(url, describing: "workspaces") { document, decoded in
      // The cascade reads the current config, so it cannot start from a file Defi rejects.
      guard case .success(let config) = decoded else {
        throw CLIFailure(code: "invalid-config", message: "\(url.path) is invalid; fix it first", remedy: "defi config check")
      }
      do {
        let names = arguments.dropFirst()
        switch (arguments.first, names.count) {
        case ("add", 1):
          return "added workspace \(try document.addWorkspace(names[1], in: config))"
        case ("rename", 2):
          return "renamed workspace \(names[1]) to \(try document.renameWorkspace(names[1], to: names[2], in: config))"
        case ("remove", 1...2) where names.count == 1 || names.last == "--clear-rules":
          try document.removeWorkspace(names[1], in: config, clearingRules: names.count == 2)
          return "removed workspace \(names[1])"
        default:
          throw CLIFailure.usage(workspaceUsage)
        }
      } catch let error as WorkspaceEditError {
        throw failure(error, url: url)
      }
    }
  }

  private static func failure(_ error: WorkspaceEditError, url: URL) -> CLIFailure {
    switch error {
    case .unknown(let name):
      CLIFailure(code: "not-found", message: "\(url.path) names no workspace '\(name)'", remedy: "defi config get workspaces.names")
    case .exists(let name):
      CLIFailure(code: "refused", message: "a workspace named '\(name)' already exists")
    case .invalid(let name):
      CLIFailure(code: "invalid-argument",
        message: "'\(name)' cannot name a workspace: use one word without spaces or Defi's reserved prefix")
    case .referencedByRules(let rules):
      CLIFailure(code: "refused",
        message: "rules \(rules.map { String($0 + 1) }.joined(separator: ", ")) assign this workspace",
        remedy: "add --clear-rules to remove those assignments")
    case .referencedByShortcuts(let accelerators):
      CLIFailure(code: "refused", message: "shortcuts \(accelerators.joined(separator: ", ")) refer to this workspace",
        remedy: "change them with defi config set keys.<accelerator> <command>")
    }
  }

  /// Applies `edit` to the file and writes the result only if Defi accepts it.
  @discardableResult
  private static func commit<Value>(
    _ url: URL, describing subject: String,
    _ edit: (inout LosslessTOMLDocument, Result<Config, any Error>) throws -> Value
  ) throws -> Value {
    let original = try contents(of: url)
    let source = try source(of: original, at: url)
    let config = Result { try original.map(Config.decode) ?? Config() }
    var document = LosslessTOMLDocument(source)
    let result = try edit(&document, config)
    let updated = Data(document.render().utf8)
    do {
      _ = try Config.decode(updated)
    } catch {
      throw CLIFailure(code: "invalid-config", message: "\(subject): \(error); \(url.path) was left unchanged")
    }
    guard updated != original ?? Data() else { return result }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    // An atomic write to a link would replace it with a plain file.
    try updated.write(to: url.resolvingSymlinksInPath(), options: .atomic)
    return result
  }

  private static func ruleNotFound(_ path: KeyPath, _ count: Int) -> CLIFailure {
    CLIFailure(code: "not-found", message: "there is no rule \(path.occurrence + 1); the file has \(count), and rules.\(count + 1) adds one")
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
