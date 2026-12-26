import DefiIPC
import DefiModel
import Foundation

@main
struct DefiCLI {
  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let options: Options
    do {
      options = try Options(arguments: arguments)
    } catch {
      fail(CLIFailure.usage("\(error)"), json: arguments.contains("--json"))
    }
    do {
      try run(options)
    } catch let failure as CLIFailure {
      fail(failure, json: options.json)
    } catch {
      fail(CLIFailure.from(error), json: options.json)
    }
  }

  static func run(_ options: Options) throws {
    if let service = options.service {
      try ServiceManager.run(service)
      return
    }
    if options.triage {
      try Triage.run(options)
      return
    }
    if options.purge {
      try Uninstaller.purge()
      return
    }
    guard let name = options.command.first else {
      if options.json { throw CLIFailure.usage("expected a command; see defi help") }
      print(Help.overview)
      exit(options.showHelp ? 0 : 2)
    }
    let arguments = Array(options.command.dropFirst())
    switch name {
    case "help":
      try Help.run(arguments)
    case "commands":
      guard arguments.isEmpty else { throw CLIFailure.usage("expected commands [--json]") }
      try Help.listCommands(json: options.json)
    case "completions":
      guard arguments.count == 1 else { throw CLIFailure.usage("expected completions zsh|bash|fish") }
      print(try Completions.script(for: arguments[0]))
    case "version":
      try Version.run(options)
    case "doctor":
      try Doctor.run(options)
    case "config":
      try ConfigCommand.run(arguments, json: options.json)
    case subscribeCommand:
      try subscribe(arguments, options: options)
    case "uninstall":
      throw CLIFailure(code: "usage", message: "uninstall needs --purge", remedy: "defi uninstall --purge")
    default:
      try send(options)
    }
  }

  /// Sends a daemon command, then waits for Defi to settle when `--wait` asks.
  static func send(_ options: Options) throws {
    var line = options.command.joined(separator: " ")
    let verb: Verb
    do {
      verb = try parseVerb(line)
    } catch let error as CommandParseError {
      throw CLIFailure.parse(error, command: options.command[0])
    }
    let spec = verbSpec(named: options.command[0])
    if options.json, spec?.acceptsJSON == true, !options.command.contains("--json") {
      line += " --json"
    }
    if let windowID = options.windowID {
      guard case .layout = verb else {
        throw CLIFailure.usage("--window takes a layout command, such as set-column-width 50%")
      }
      line = "on-window \(windowID) \(line)"
    }
    if case .daemon(.waitIdle) = verb, options.command.count == 1, let timeout = options.timeout {
      line += " \(timeout)"
    }
    let response = try request(line, options: options)
    guard response.ok else { throw CLIFailure.daemon(response) }
    if options.wait, !isWaitIdle(verb), !isStop(verb) {
      let settled = try request("wait-idle \(options.timeout ?? defaultWaitIdleSeconds)", options: options)
      guard settled.ok else { throw CLIFailure.daemon(settled) }
    }
    Output.success(response.message, json: options.json)
  }

  /// The daemon is gone once it answers, so nothing is left to wait for.
  private static func isStop(_ verb: Verb) -> Bool {
    if case .daemon(.stop) = verb { return true }
    return false
  }

  private static func isWaitIdle(_ verb: Verb) -> Bool {
    if case .daemon(.waitIdle) = verb { return true }
    return false
  }

  static func request(_ line: String, options: Options) throws -> CommandResponse {
    do {
      return try sendCommand(line, monitorIndex: options.monitorIndex, to: options.socketURL)
    } catch {
      throw CLIFailure.from(error)
    }
  }

  /// `subscribe [--json] [--event <name>]...`: one JSON event per line.
  static func subscribe(_ arguments: [String], options: Options) throws {
    var events: Set<String> = []
    var index = 0
    while index < arguments.count {
      switch arguments[index] {
      case "--json": break
      case "--event":
        index += 1
        guard arguments.indices.contains(index) else { throw CLIFailure.usage("expected --event <name>") }
        events.insert(arguments[index])
      default:
        throw CLIFailure.usage("expected subscribe [--json] [--event <name>]...")
      }
      index += 1
    }
    var buffer = Data()
    do {
      try subscribeToEvents(to: options.socketURL) { chunk in
        guard !events.isEmpty else {
          FileHandle.standardOutput.write(chunk)
          return
        }
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
          let line = buffer[buffer.startIndex...newline]
          buffer.removeSubrange(buffer.startIndex...newline)
          let event = (try? JSONSerialization.jsonObject(with: line) as? [String: Any])?["event"] as? String
          if let event, events.contains(event) { FileHandle.standardOutput.write(Data(line)) }
        }
      }
    } catch {
      throw CLIFailure.from(error)
    }
  }

  static func fail(_ failure: CLIFailure, json: Bool) -> Never {
    Output.failure(failure, json: json)
    exit(failure.exitCode)
  }
}

struct Options {
  let socketURL: URL
  let monitorIndex: Int?
  let windowID: UInt64?
  let json: Bool
  let wait: Bool
  let timeout: Double?
  let showHelp: Bool
  let command: [String]
  let service: String?
  let purge: Bool
  let triage: Bool
  let triageAgent: String?

  /// Options come before the command; `--json` and `--wait` may also follow a daemon command.
  init(arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) throws {
    var socketURL = environment["DEFI_SOCKET"].map { URL(filePath: $0) } ?? SocketPath.defaultURL
    var monitorIndex: Int?
    var windowID: UInt64?
    var json = false
    var wait = false
    var timeout: Double?
    var showHelp = false
    var showVersion = false
    var index = 0
    func value() throws -> String {
      index += 1
      guard arguments.indices.contains(index) else { throw CLIError.usage }
      return arguments[index]
    }
    parsing: while index < arguments.count {
      switch arguments[index] {
      case "--socket": socketURL = URL(filePath: try value())
      case "--monitor":
        guard let parsed = Int(try value()), parsed > 0 else { throw CLIError.usage }
        monitorIndex = parsed
      case "--window":
        guard let parsed = UInt64(try value()) else { throw CLIError.usage }
        windowID = parsed
      case "--timeout":
        guard let parsed = Double(try value()), parsed > 0, parsed <= maximumWaitIdleSeconds else {
          throw CLIError.usage
        }
        timeout = parsed
      case "--json": json = true
      case "--wait": wait = true
      case "-h", "--help": showHelp = true
      case "--version": showVersion = true
      default: break parsing
      }
      index += 1
    }
    var remaining = Array(arguments[min(index, arguments.count)...])
    if showVersion { remaining = ["version"] }
    // Trailing `--json`, `--wait`, and `--help` after a command, never inside a shell command.
    if let name = remaining.first, verbSpec(named: name) != nil, name != "spawn-sh" {
      if remaining.dropFirst().contains(where: { $0 == "--help" || $0 == "-h" }) {
        showHelp = true
        remaining = [name]
      }
      if remaining.dropFirst().contains("--wait") {
        wait = true
        remaining.removeAll { $0 == "--wait" }
      }
      if remaining.dropFirst().contains("--json") {
        json = true
        if verbSpec(named: name)?.acceptsJSON != true { remaining.removeAll { $0 == "--json" } }
      }
    }
    if ["commands", "version", "doctor", "config"].contains(remaining.first), remaining.count > 1,
      remaining.last == "--json"
    {
      json = true
      remaining.removeLast()
    }
    if remaining.first == "config" {
      // `config set <key>` takes the rest of the line as its value, which may hold a command's own flags.
      let valueStart = (remaining.firstIndex(of: "set") ?? remaining.count) + 2
      if remaining.prefix(valueStart).contains(where: { $0 == "--help" || $0 == "-h" }) {
        showHelp = true
        remaining = ["config"]
      }
    }
    if showHelp { remaining = ["help"] + remaining }

    var triage = false
    var triageAgent: String?
    if remaining == ["uninstall", "--purge"] {
      purge = true
      service = nil
      command = []
    } else if remaining.first == "service" {
      guard remaining.count == 2 else { throw CLIError.usage }
      purge = false
      service = remaining[1]
      command = []
    } else if remaining.first == "triage" {
      switch remaining.count {
      case 1: break
      case 3 where remaining[1] == "--agent":
        guard !remaining[2].isEmpty, !remaining[2].hasPrefix("-") else { throw CLIError.usage }
        triageAgent = remaining[2]
      default: throw CLIError.usage
      }
      triage = true
      purge = false
      service = nil
      command = []
    } else {
      purge = false
      service = nil
      command = remaining
    }
    self.triage = triage
    self.triageAgent = triageAgent
    self.socketURL = socketURL
    self.monitorIndex = monitorIndex
    self.windowID = windowID
    self.json = json
    self.wait = wait
    self.timeout = timeout
    self.showHelp = showHelp
  }
}

enum CLIError: Error, Equatable, CustomStringConvertible {
  case usage

  var description: String { Help.overview }
}
