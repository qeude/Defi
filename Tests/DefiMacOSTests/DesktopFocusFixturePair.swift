import AppKit
import DefiConfig
import DefiModel
import XCTest

@testable import DefiMacOS
@testable import DefiUI

/// Two fixture apps that live for the whole suite, since launching them costs more than most tests.
/// Each test gets new windows in them.
@MainActor
final class DesktopFocusFixturePair {
  enum Failure: Error {
    case unsupported(String)
  }

  private struct App {
    let process: Process
    let input: Pipe
    let id: String

    func send(_ line: String) { input.fileHandleForWriting.write(Data("\(line)\n".utf8)) }
  }

  private static var apps: [App] = []
  private static var directory: URL?

  let tiledProcess: Process
  let floatingProcess: Process
  let tiledAppID: String
  let floatingAppID: String
  let tiledWindowID: WindowID
  let floatingWindowID: WindowID

  init(platform: MacOSPlatform) throws {
    if Self.apps.isEmpty || !Self.apps.allSatisfy(\.process.isRunning) {
      try Self.stop()
      try Self.launch()
    }
    let apps = Self.apps
    let token = UUID().uuidString.lowercased()
    let titles = ["Defi tiled fixture \(token)", "Defi floating fixture \(token)"]
    for (app, title) in zip(apps, titles) { app.send("window \(title)") }
    var discovered: [Window] = []
    // A loaded Mac launches apps slowly; this budget covers setup, not Defi's behavior.
    let discoveryBudget = ProcessInfo.processInfo.environment["DEFI_E2E_FIXTURE_DISCOVERY_SECONDS"]
      .flatMap(TimeInterval.init) ?? 2
    let ready = Self.pump(until: {
      let snapshot = platform.snapshot(config: Config())
      discovered = zip(apps, titles).compactMap { app, title in
        snapshot.windows.first {
          $0.processID == app.process.processIdentifier && $0.appID == app.id && $0.title == title
        }
      }
      return discovered.count == 2
    }, timeout: discoveryBudget)
    guard ready, discovered[0].id != discovered[1].id,
      apps.allSatisfy({
        NSRunningApplication(processIdentifier: $0.process.processIdentifier)?.activationPolicy == .regular
      })
    else {
      try Self.stop()
      throw Failure.unsupported("Ordinary AppKit fixture windows were not discovered with distinct native identities")
    }
    (tiledProcess, floatingProcess) = (apps[0].process, apps[1].process)
    (tiledAppID, floatingAppID) = (apps[0].id, apps[1].id)
    (tiledWindowID, floatingWindowID) = (discovered[0].id, discovered[1].id)
  }

  /// Lets the test runner become the active app; only the frontmost fixture's yield applies.
  func yieldActivation(to processID: pid_t) {
    for app in Self.apps { app.send("yield \(processID)") }
  }

  func close() throws {
    for app in Self.apps { app.send("close") }
    let ids = [tiledWindowID, floatingWindowID].map { CGWindowID($0.rawValue) }
    guard Self.pump(until: {
      !copyCGWindows(options: [.optionOnScreenOnly]).contains { ids.contains($0.id) }
    }, timeout: 2) else {
      try Self.stop()
      throw Failure.unsupported("Fixture windows did not close")
    }
  }

  private static func launch() throws {
    guard let binary = ProcessInfo.processInfo.environment["DEFI_DESKTOP_FIXTURE_BINARY"],
      binary.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: binary)
    else { throw Failure.unsupported("DEFI_DESKTOP_FIXTURE_BINARY must name an executable absolute path") }
    let token = UUID().uuidString.lowercased()
    let directory = FileManager.default.temporaryDirectory.appending(path: "DefiFocusFixtures-\(token)")
    Self.directory = directory
    for role in ["tiled", "floating"] {
      let contents = directory.appending(path: "\(role).app/Contents")
      let executable = contents.appending(path: "MacOS/DefiDesktopFocusFixture")
      try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(),
        withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: URL(fileURLWithPath: binary), to: executable)
      let app = App(process: Process(), input: Pipe(), id: "com.qeude.defi.desktop-fixture.\(role).\(token)")
      let info = ["CFBundleIdentifier": app.id, "CFBundlePackageType": "APPL",
        "CFBundleExecutable": "DefiDesktopFocusFixture", "NSPrincipalClass": "NSApplication"]
      try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: contents.appending(path: "Info.plist"))
      app.process.executableURL = executable
      app.process.standardInput = app.input
      try app.process.run()
      apps.append(app)
    }
  }

  /// Ends both apps; the end of their input stops them even when the test runner dies.
  static func stop() throws {
    let processes = apps.map(\.process)
    for app in apps { try? app.input.fileHandleForWriting.close() }
    func exited() -> Bool { processes.allSatisfy { !$0.isRunning } }
    if !pump(until: exited, timeout: 1) {
      for process in processes where process.isRunning { process.terminate() }
      if !pump(until: exited, timeout: 1) {
        for process in processes where process.isRunning { kill(process.processIdentifier, SIGKILL) }
        _ = pump(until: exited, timeout: 1)
      }
    }
    guard exited() else {
      throw Failure.unsupported("Fixture children did not exit after EOF, SIGTERM, and SIGKILL")
    }
    apps = []
    if let directory { try FileManager.default.removeItem(at: directory) }
    directory = nil
  }

  private static func pump(until condition: () -> Bool, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { // real-time: fixture apps are other processes
      RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.01)))
    }
    return condition()
  }
}
