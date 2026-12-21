import Darwin
import DefiIPC
import DefiModel
import Foundation

/// Commands the CLI answers itself, without the daemon.
let clientCommands = [
  "help", "commands", "completions", "version", "doctor", "config", subscribeCommand, "service", "uninstall",
  "triage",
]

/// A failure with a stable code; `--json` prints it on stdout, otherwise stderr gets the text.
struct CLIFailure: Error, Equatable {
  let code: String
  let message: String
  var remedy: String?
  var suggestions: [String] = []

  /// 0 done, 1 Defi refused or failed, 2 bad usage, 3 Defi not running, 4 timed out.
  var exitCode: Int32 {
    switch code {
    case "usage", "unknown-command", "invalid-argument": 2
    case "unavailable": 3
    case "timeout": 4
    default: 1
    }
  }

  static func usage(_ message: String) -> CLIFailure {
    CLIFailure(code: "usage", message: message, remedy: "defi help")
  }

  static func parse(_ error: CommandParseError, command: String) -> CLIFailure {
    var failure = CLIFailure(code: error.code, message: error.description)
    if case .unknownCommand(let name) = error {
      failure.suggestions = verbSuggestions(for: name, among: verbSpecs.map(\.name) + clientCommands)
      failure.remedy = "defi commands"
    } else {
      failure.remedy = "defi help \(command)"
    }
    return failure
  }

  static func daemon(_ response: CommandResponse) -> CLIFailure {
    let code = response.code ?? "failed"
    var failure = CLIFailure(code: code, message: response.message)
    switch code {
    case "timeout": failure.remedy = "defi status --json | grep pending, or a longer --timeout"
    case "overview-open": failure.remedy = "defi toggle-overview"
    default: break
    }
    return failure
  }

  static func from(_ error: Error) -> CLIFailure {
    switch error {
    case let failure as CLIFailure:
      return failure
    case CLIError.usage:
      return CLIFailure(code: "usage", message: Help.overview)
    case IPCError.systemCall(let call, let number) where call == "connect" && [ENOENT, ECONNREFUSED].contains(number):
      return CLIFailure(code: "unavailable", message: "Defi is not running", remedy: "defi service start")
    case IPCError.readTimeout:
      return CLIFailure(code: "timeout", message: "Defi did not answer in time", remedy: "defi doctor")
    case IPCError.rejected(let message):
      return CLIFailure(code: "failed", message: message)
    default:
      return CLIFailure(code: "failed", message: String(describing: error))
    }
  }
}

enum Output {
  static func success(_ message: String, json: Bool) {
    guard json else {
      print(message)
      return
    }
    if let first = message.first, first == "{" || first == "[",
      (try? JSONSerialization.jsonObject(with: Data(message.utf8))) != nil
    {
      print(message)
    } else {
      printJSON(["ok": true, "message": message])
    }
  }

  static func failure(_ failure: CLIFailure, json: Bool) {
    if json {
      var object: [String: Any] = ["ok": false, "code": failure.code, "message": failure.message]
      if let remedy = failure.remedy { object["remedy"] = remedy }
      if !failure.suggestions.isEmpty { object["suggestions"] = failure.suggestions }
      printJSON(object)
      return
    }
    var text = failure.code == "usage" && failure.message == Help.overview
      ? failure.message : "defi: \(failure.message)"
    if !failure.suggestions.isEmpty {
      text += "\ndid you mean: \(failure.suggestions.joined(separator: ", "))?"
    }
    if let remedy = failure.remedy { text += "\nremedy: \(remedy)" }
    FileHandle.standardError.write(Data((text + "\n").utf8))
  }

  static func printJSON(_ object: Any) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
  }

  static func printEncoded(_ value: some Encodable) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
  }
}
