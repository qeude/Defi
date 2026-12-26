import DefiConfig
import DefiIPC
import Foundation
import Testing

@testable import DefiCLI

struct ScriptingTests {
  @Test
  func `Global options precede the command and --json and --wait may follow it`() throws {
    let options = try Options(
      arguments: ["--window", "42", "--timeout", "2", "set-column-width", "50%", "--wait", "--json"],
      environment: [:])
    #expect(options.windowID == 42 && options.timeout == 2 && options.wait && options.json)
    #expect(options.command == ["set-column-width", "50%"])
    #expect(try Options(arguments: ["list-windows", "--json"], environment: [:]).command == ["list-windows", "--json"])
    let onWindow = try Options(arguments: ["on-window", "42", "set-column-width", "50%", "--wait"], environment: [:])
    #expect(onWindow.wait && onWindow.command == ["on-window", "42", "set-column-width", "50%"])
    let doctor = try Options(arguments: ["doctor", "--json"], environment: [:])
    #expect(doctor.json && doctor.command == ["doctor"])
    let config = try Options(arguments: ["config", "get", "layout.gaps", "--json"], environment: [:])
    #expect(config.json && config.command == ["config", "get", "layout.gaps"])
  }

  @Test
  func `A shell command keeps its own flags`() throws {
    let options = try Options(arguments: ["spawn-sh", "ls", "--json"], environment: [:])
    #expect(!options.json && options.command == ["spawn-sh", "ls", "--json"])
  }

  @Test
  func `Help and version forms route to their commands`() throws {
    #expect(try Options(arguments: ["--help"], environment: [:]).command == ["help"])
    #expect(try Options(arguments: ["focus-column", "--help"], environment: [:]).command == ["help", "focus-column"])
    for arguments in [["config", "--help"], ["config", "check", "--help"], ["config", "--file", "x.toml", "set", "-h"]] {
      #expect(try Options(arguments: arguments, environment: [:]).command == ["help", "config"])
    }
    let shortcut = ["config", "set", "keys.mod-t", "spawn-sh", "ls", "--help"]
    #expect(try Options(arguments: shortcut, environment: [:]).command == shortcut)
    #expect(try Options(arguments: ["--version"], environment: [:]).command == ["version"])
    #expect(try Options(arguments: [], environment: ["DEFI_SOCKET": "/tmp/s.sock"]).socketURL.path == "/tmp/s.sock")
  }

  @Test(arguments: [["--window", "abc", "quit"], ["--timeout", "0", "wait-idle"], ["--timeout", "90", "wait-idle"]])
  func `Rejects malformed option values`(arguments: [String]) {
    #expect(throws: CLIError.usage) { try Options(arguments: arguments, environment: [:]) }
  }

  @Test
  func `Failures map to stable exit codes`() {
    #expect(CLIFailure.from(IPCError.systemCall("connect", ENOENT)).exitCode == 3)
    #expect(CLIFailure.from(IPCError.readTimeout).exitCode == 4)
    #expect(CLIFailure.daemon(.failure("busy", code: "timeout")).exitCode == 4)
    #expect(CLIFailure.daemon(.failure("no")).exitCode == 1)
    #expect(CLIFailure.daemon(CommandResponse(ok: false, message: "old daemon")).code == "failed")
    #expect(CLIFailure.parse(.unknownCommand("wokspace"), command: "wokspace").suggestions.first == "workspace")
    #expect(CLIFailure.parse(.invalidDirection("up"), command: "focus-column").exitCode == 2)
  }

  @Test
  func `Doctor tells a daemon that does not answer from one that does not run`() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "defi-\(UUID().uuidString.prefix(8)).sock")
    defer { unlink(url.path) }
    let options = try Options(arguments: ["--socket", url.path, "doctor"], environment: [:])
    func daemonCheck() throws -> Doctor.Check { try #require(Doctor.checks(options).first { $0.name == "daemon" }) }
    #expect(try daemonCheck().detail == "Defi is not running")

    // A listener that hangs up without a reply stands in for a stuck daemon.
    let server = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(server) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: url.path.utf8) }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    try #require(bound == 0 && listen(server, 4) == 0)
    Thread.detachNewThread { close(accept(server, nil, nil)) }
    let check = try daemonCheck()
    #expect(check.status == "fail" && check.detail == "Defi is running but does not answer")
  }

  @Test
  func `Doctor names what keeps Defi from arranging windows`() throws {
    let welcome = try #require(
      Doctor.windowManagementCheck(["windowManagement": false, "windowManagementBlockedBy": "welcome-window"]))
    #expect(welcome.status == "fail" && welcome.remedy?.contains("welcome window") == true)
    let permission = try #require(
      Doctor.windowManagementCheck(["windowManagement": false, "windowManagementBlockedBy": "accessibility"]))
    #expect(permission.status == "fail" && permission.remedy?.contains("System Settings") == true)
    #expect(Doctor.windowManagementCheck(["windowManagement": true])?.status == "ok")
    #expect(Doctor.windowManagementCheck(["accessibility": "granted"]) == nil, "an older daemon has no such field")
  }

  @Test
  func `Config set quotes bare words and keeps TOML values`() throws {
    #expect(ConfigCommand.tomlValue("ctrl+alt") == "\"ctrl+alt\"")
    #expect(ConfigCommand.tomlValue("12") == "12")
    #expect(ConfigCommand.tomlValue("false") == "false")
    #expect(ConfigCommand.tomlValue("[\"a\", \"b\"]") == "[\"a\", \"b\"]")
    #expect(try ConfigCommand.split("mod") == .init(table: "", key: "mod"))
    #expect(try ConfigCommand.split("keys.\"mod-.\"") == .init(table: "keys", key: "mod-."))
    #expect(try ConfigCommand.split("layout.monitors.\"A.B\".gaps") == .init(table: "layout.monitors.\"A.B\"", key: "gaps"))
    #expect(throws: CLIFailure.self) { try ConfigCommand.split("rules.0.app_id") }
    #expect(throws: CLIFailure.self) { try ConfigCommand.split("keys.\"open") }
  }

  @Test
  func `Config writes only a file Defi accepts`() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "defi-cli-\(UUID().uuidString).toml")
    defer { try? FileManager.default.removeItem(at: url) }
    try "# mine\n[layout]\ngaps = 8 # spacing\n".write(to: url, atomically: true, encoding: .utf8)

    try ConfigCommand.write(url, key: "layout.gaps", value: "12")
    #expect(try String(contentsOf: url, encoding: .utf8) == "# mine\n[layout]\ngaps = 12 # spacing\n")
    #expect(throws: CLIFailure.self) { try ConfigCommand.write(url, key: "layout.gaps", value: "\"wide\"") }
    #expect(try String(contentsOf: url, encoding: .utf8).contains("gaps = 12"))
    try ConfigCommand.write(url, key: "layout.gaps", value: nil)
    #expect(try !String(contentsOf: url, encoding: .utf8).contains("gaps"))

    let link = url.appendingPathExtension("link")
    defer { try? FileManager.default.removeItem(at: link) }
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
    try ConfigCommand.write(link, key: "layout.gaps", value: "14")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == url.path)
    #expect(try String(contentsOf: url, encoding: .utf8).contains("gaps = 14"))
    try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: url.path)
    #expect(throws: CLIFailure.self) { try ConfigCommand.write(url, key: "mod", value: "\"ctrl\"") }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    #expect(try String(contentsOf: url, encoding: .utf8).hasPrefix("# mine"))

    try ConfigCommand.write(url, key: "keys.\"mod-.\"", value: "\"focus-column right\"")
    try ConfigCommand.write(url, key: "rules.1.app_id", value: "\"com.apple.Safari\"")
    try ConfigCommand.write(url, key: "rules.1.window", value: "\"force-floating\"")
    try ConfigCommand.write(url, key: "rules.2.app_id", value: "\"com.apple.Notes\"")
    #expect(throws: CLIFailure.self) { try ConfigCommand.write(url, key: "rules.4.app_id", value: "\"x\"") }
    var config = try Config.load(from: url)
    #expect(config.keyOverrides["mod-."] == "focus-column right")
    #expect(config.rules.map(\.appID) == ["com.apple.Safari", "com.apple.Notes"])
    try ConfigCommand.write(url, key: "rules.1", value: nil)
    config = try Config.load(from: url)
    #expect(config.rules.map(\.appID) == ["com.apple.Notes"])
  }

  @Test
  func `Config reports a named file that does not exist and only set creates it`() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "defi-cli-\(UUID().uuidString).toml")
    defer { try? FileManager.default.removeItem(at: url) }
    let missing = CLIFailure(code: "not-found", message: "\(url.path) does not exist")
    for arguments in [
      ["check", url.path], ["--file", url.path, "check"], ["--file", url.path, "get", "mod"],
      ["--file", url.path, "unset", "mod"],
    ] {
      #expect(throws: missing) { try ConfigCommand.run(arguments, json: true) }
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    try ConfigCommand.write(url, key: "mod", value: nil)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(try ConfigCommand.check(url, isNamed: false) == "no config file at \(url.path); defaults apply")

    try ConfigCommand.run(["--file", url.path, "set", "layout.gaps", "12"], json: true)
    #expect(try ConfigCommand.check(url, isNamed: true) == "\(url.path) is valid")
    #expect(try Config.load(from: url).layout.gaps == 12)

    try "[layout]\ngaps = 12\ngap = 4\n".write(to: url, atomically: true, encoding: .utf8)
    #expect(try ConfigCommand.check(url, isNamed: true)
      == "\(url.path) is valid, but Defi ignores unknown keys: layout.gap")
  }

  @Test(arguments: ["animation.enabled = true\n", "animation = { enabled = true }\n"])
  func `Config unset refuses a key it cannot remove instead of calling it unset`(toml: String) throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "defi-cli-\(UUID().uuidString).toml")
    defer { try? FileManager.default.removeItem(at: url) }
    try toml.write(to: url, atomically: true, encoding: .utf8)
    #expect(throws: CLIFailure.self) {
      try ConfigCommand.run(["--file", url.path, "unset", "animation.enabled"], json: true)
    }
    try ConfigCommand.run(["--file", url.path, "unset", "layout.gaps"], json: true)
    #expect(try String(contentsOf: url, encoding: .utf8) == toml)
  }

  @Test
  func `Config renames and removes a workspace everywhere it is named`() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "defi-cli-\(UUID().uuidString).toml")
    defer { try? FileManager.default.removeItem(at: url) }
    try """
      [workspaces]
      names = ["dev", "web"]
      icons = { dev = "hammer" }

      [keys]
      "mod-1" = "workspace dev"
      "mod-2" = "move-column-to-workspace web"

      mouseback = "focus-workspace-name dev"
      mouseforward = "move-column-to-workspace web"

      [[rules]]
      app_id = "com.apple.dt.Xcode"
      workspace = "dev"
      """.write(to: url, atomically: true, encoding: .utf8)

    #expect(try ConfigCommand.workspace(url, ["rename", "dev", "code"]) == "renamed workspace dev to code")
    var config = try Config.load(from: url)
    #expect(config.workspaces.names == ["code", "web"])
    #expect(config.workspaces.icons == ["code": "hammer"])
    #expect(config.keyOverrides["mod-1"] == "workspace code")
    #expect(config.mouseBindings["mouseback"] == "focus-workspace-name code")
    #expect(config.rules.first?.workspace == "code")

    try ConfigCommand.workspace(url, ["rename", "web", "up"])
    #expect(try Config.load(from: url).keyOverrides["mod-2"] == "move-column-to-workspace-name up")
    #expect(try Config.load(from: url).mouseBindings["mouseforward"] == "move-column-to-workspace-name up")
    #expect(throws: CLIFailure.self) { try ConfigCommand.workspace(url, ["rename", "up", "code"]) }
    #expect(throws: CLIFailure.self) { try ConfigCommand.workspace(url, ["add", "two words"]) }
    #expect(throws: CLIFailure.self) { try ConfigCommand.workspace(url, ["remove", "code", "--clear-rules"]) }
    try ConfigCommand.write(url, key: "keys.mod-1", value: nil)
    #expect(throws: CLIFailure.self) { try ConfigCommand.workspace(url, ["remove", "code", "--clear-rules"]) }
    #expect(try Config.load(from: url).mouseBindings["mouseback"] == "focus-workspace-name code")
    try ConfigCommand.write(url, key: "keys.mouseback", value: nil)
    #expect(throws: CLIFailure.self) { try ConfigCommand.workspace(url, ["remove", "code"]) }
    try ConfigCommand.workspace(url, ["remove", "code", "--clear-rules"])
    try ConfigCommand.workspace(url, ["add", "chat"])
    config = try Config.load(from: url)
    #expect(config.workspaces.names == ["up", "chat"])
    #expect(config.workspaces.icons.isEmpty && config.rules.isEmpty)
  }

  @Test(arguments: ["zsh", "bash", "fish"])
  func `Completions name every command once`(shell: String) throws {
    let script = try Completions.script(for: shell)
    #expect(script.contains("place-window") && script.contains("doctor"))
    let service = try #require(script.split(separator: "\n").first { $0.contains("restart status") })
    #expect(service.contains("service") && service.contains("enable disable start stop"))
    let focusWindow = try #require(script.split(separator: "\n").first { $0.contains("up down previous next first last") })
    #expect(focusWindow.contains("focus-window"))
    if shell != "fish" { #expect(script.components(separatedBy: " wait-idle ").count == 3) }
  }

  @Test
  func `Uninstall without purge says which command removes Defi`() throws {
    let error = #expect(throws: CLIFailure.self) { try DefiCLI.run(Options(arguments: ["uninstall"], environment: [:])) }
    #expect(error?.remedy == "defi uninstall --purge")
  }
}
