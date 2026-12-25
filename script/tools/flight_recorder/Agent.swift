// Runs the recorder at login on the developer's Mac; never part of Defi.app.
import Foundation

enum Agent {
  static let label = "com.qeude.defi.flight-recorder"
  static let home = FileManager.default.homeDirectoryForCurrentUser
  static let binary = home.appending(path: "Library/Application Support/DefiDev/defi-dev")
  static let plist = home.appending(path: "Library/LaunchAgents/\(label).plist")
  static let log = home.appending(path: "Library/Logs/Defi/FlightRecorder/recorder.log")
  /// The checkout `install` runs in; worktrees share one build, so a path recorded by the compiler may name another.
  static let root = URL(fileURLWithPath: (Bundle.main.executablePath ?? "").components(separatedBy: "/script/tools/.build/")[0])
  static var domain: String { "gui/\(getuid())" }

  @discardableResult
  static func run(_ arguments: [String], check: Bool = true) throws -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    process.standardOutput = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    if check, process.terminationStatus != 0 {
      throw RecorderError("\(arguments.joined(separator: " ")) failed (\(process.terminationStatus))")
    }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func install() throws {
    let manager = FileManager.default
    // Screen Recording follows the designated requirement: keep the identifier an earlier copy was granted under.
    let identifier = previousIdentifier() ?? label
    let identity = try run([root.appending(path: "script/resolve_signing_identity.sh").path])
    try run(["launchctl", "bootout", "\(domain)/\(label)"], check: false)
    try manager.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
    try manager.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
    let source = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    if source.standardizedFileURL != binary.standardizedFileURL {
      try? manager.removeItem(at: binary)
      try manager.copyItem(at: source, to: binary)
    }
    try run(["codesign", "--force", "-s", identity, "-i", identifier, binary.path])
    let agent: [String: Any] = [
      "Label": label,
      "ProgramArguments": [binary.path, "flight-recorder"],
      "RunAtLoad": true,
      "KeepAlive": true,
      "ThrottleInterval": 60,
      "StandardOutPath": log.path,
      "StandardErrorPath": log.path,
    ]
    try manager.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0).write(to: plist)
    try run(["launchctl", "bootstrap", domain, plist.path])
    print("installed \(label) (signed \(identifier)); allow Screen Recording for \(binary.path) if macOS asks")
  }

  static func previousIdentifier() -> String? {
    guard FileManager.default.fileExists(atPath: binary.path),
      let output = try? run(["sh", "-c", "codesign -dv \"$0\" 2>&1", binary.path]) else { return nil }
    return output.split(separator: "\n").first { $0.hasPrefix("Identifier=") }.map { String($0.dropFirst(11)) }
  }

  static func stop() throws {
    try run(["launchctl", "bootout", "\(domain)/\(label)"], check: false)
    print("stopped \(label) until the next login; `start` resumes it")
  }

  static func start() throws {
    guard FileManager.default.fileExists(atPath: plist.path) else { throw RecorderError("not installed; run `flight-recorder install`") }
    try run(["launchctl", "bootout", "\(domain)/\(label)"], check: false)
    try run(["launchctl", "bootstrap", domain, plist.path])
    print("started \(label)")
  }

  static func uninstall() throws {
    try run(["launchctl", "bootout", "\(domain)/\(label)"], check: false)
    try? FileManager.default.removeItem(at: plist)
    try? FileManager.default.removeItem(at: binary)
    print("uninstalled \(label); clips stay in \(log.deletingLastPathComponent().path)")
  }
}
