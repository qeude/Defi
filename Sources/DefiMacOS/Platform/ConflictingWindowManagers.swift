import AppKit
import Darwin
import Foundation
import Synchronization

/// A running third-party window manager or snapper that competes with Defi over window frames.
public struct ConflictingWindowManager: Equatable, Hashable, Identifiable, Sendable {
  public let id: String
  public let name: String
  public let bundleIdentifier: String?
  public let processID: pid_t

  public init(name: String, bundleIdentifier: String? = nil, processID: pid_t) {
    if let bundleIdentifier, !bundleIdentifier.isEmpty {
      self.id = bundleIdentifier.lowercased()
      self.bundleIdentifier = bundleIdentifier
    } else {
      self.id = "process:\(name.lowercased())"
      self.bundleIdentifier = nil
    }
    self.name = name
    self.processID = processID
  }

  public struct RunningAppCandidate: Equatable, Sendable {
    public let bundleIdentifier: String?
    public let localizedName: String?
    public let processID: pid_t
    public let isTerminated: Bool

    public init(
      bundleIdentifier: String?,
      localizedName: String?,
      processID: pid_t,
      isTerminated: Bool = false
    ) {
      self.bundleIdentifier = bundleIdentifier
      self.localizedName = localizedName
      self.processID = processID
      self.isTerminated = isTerminated
    }
  }

  public struct RunningProcessCandidate: Equatable, Sendable {
    public let name: String
    public let processID: pid_t

    public init(name: String, processID: pid_t) {
      self.name = name
      self.processID = processID
    }
  }

  // Dedicated window managers and snappers only; multi-purpose launchers like Raycast or
  // BetterTouchTool are excluded to avoid false positives when their tiling features are unused.
  public static let knownBundleIdentifiers: [String: String] = [
    "com.crowdcafe.windowmagnet": "Magnet",
    "com.knollsoft.rectangle": "Rectangle",
    "com.knollsoft.hookshot": "Rectangle Pro",
    "bobko.aerospace": "AeroSpace",
    "com.amethyst.amethyst": "Amethyst",
    "com.mrkai77.loop": "Loop",
    "com.manytricks.moom": "Moom",
    "com.manytricks.moom-classic": "Moom",
    "com.manytricks.moom.direct": "Moom",
    "com.hegenberg.bettersnaptool": "BetterSnapTool",
    "co.highlyopinionated.swish": "Swish",
    "com.mizage.direct.divvy": "Divvy",
    "com.mizage.divvy": "Divvy",
    "com.divisiblebyzero.spectacle": "Spectacle",
    "com.sempliva.tiles": "Tiles",
    "org.shiftitapp.shiftit": "ShiftIt",
    "com.irradiatedsoftware.sizeup": "SizeUp",
    "com.irradiatedsoftware.cinch": "Cinch",
    "com.irradiatedsoftware.cinch-direct": "Cinch",
    "com.lightpillar.mosaic": "Mosaic",
    "com.lightpillar.mosaic-setapp": "Mosaic",
    "com.lightpillar.windowtidy": "WindowTidy",
    "com.bentobox.app": "BentoBox",
    "cool.wins.wins": "Wins",
    "com.heavylightapps.lasso": "Lasso",
    "com.app1piece.1piece": "1Piece",
    "com.cordlessdog.stay": "Stay",
    "com.funk-isoft.displaymaid": "Display Maid",
    "pl.wojciechkulik.flashspace": "FlashSpace",
    "com.koekeishiya.yabai": "yabai",
  ]

  // CLI-only window manager daemons that run without an .app bundle (so NSWorkspace does not list them).
  public static let knownProcessNames: [String: String] = [
    "yabai": "yabai",
    "paneru": "Paneru",
    "rift": "Rift",
  ]

  public static func detect(
    in applications: [RunningAppCandidate],
    processes: [RunningProcessCandidate] = []
  ) -> [ConflictingWindowManager] {
    var seenNames: Set<String> = []
    var detected: [ConflictingWindowManager] = []
    for app in applications where !app.isTerminated {
      guard let rawBundleID = app.bundleIdentifier, !rawBundleID.isEmpty else { continue }
      let key = rawBundleID.lowercased()
      guard let knownName = knownBundleIdentifiers[key] else { continue }
      guard seenNames.insert(knownName.lowercased()).inserted else { continue }
      let displayName = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = (displayName?.isEmpty == false ? displayName! : knownName)
      detected.append(
        ConflictingWindowManager(
          name: name,
          bundleIdentifier: rawBundleID,
          processID: app.processID
        )
      )
    }
    for process in processes {
      let key = process.name.lowercased()
      guard let knownName = knownProcessNames[key] else { continue }
      guard seenNames.insert(knownName.lowercased()).inserted else { continue }
      detected.append(
        ConflictingWindowManager(
          name: knownName,
          bundleIdentifier: nil,
          processID: process.processID
        )
      )
    }
    return detected.sorted {
      $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
    }
  }

  private static let knownIdentifiers = Mutex<[NSRunningApplication: String]>([:])

  public static func running() -> [ConflictingWindowManager] {
    // Each app's identifier and name are slow requests to Launch Services: `defi status` asked for all of them
    // at every call. An identifier is read once per launch, and only the window managers are asked their name.
    let applications = NSWorkspace.shared.runningApplications
    let identifiers = knownIdentifiers.withLock { known in
      // An app still launching may have none yet: asked again next time.
      known = Dictionary(applications.compactMap { app in (known[app] ?? app.bundleIdentifier).map { (app, $0) } }) { first, _ in first }
      return known
    }
    let candidates = applications.compactMap { app -> RunningAppCandidate? in
      guard let bundleIdentifier = identifiers[app], knownBundleIdentifiers[bundleIdentifier.lowercased()] != nil
      else { return nil }
      return RunningAppCandidate(
        bundleIdentifier: bundleIdentifier,
        localizedName: app.localizedName,
        processID: app.processIdentifier,
        isTerminated: app.isTerminated
      )
    }
    return detect(in: candidates, processes: runningProcesses())
  }

  @discardableResult
  public static func quit(_ manager: ConflictingWindowManager) -> Bool {
    if let bundleIdentifier = manager.bundleIdentifier {
      let expected = bundleIdentifier.lowercased()
      if let app = NSRunningApplication(processIdentifier: manager.processID),
        !app.isTerminated,
        app.bundleIdentifier?.lowercased() == expected
      {
        return app.terminate()
      }
      let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
      return matches.contains { !$0.isTerminated && $0.terminate() }
    }
    guard manager.processID > 0,
      let currentName = processName(for: manager.processID),
      knownProcessNames[currentName.lowercased()]?.lowercased() == manager.name.lowercased()
    else {
      return false
    }
    return Darwin.kill(manager.processID, SIGTERM) == 0
  }

  private static func runningProcesses() -> [RunningProcessCandidate] {
    var results: [RunningProcessCandidate] = []
    for pid in runningProcessIDs() where pid > 0 {
      guard let name = processName(for: pid), knownProcessNames[name.lowercased()] != nil else {
        continue
      }
      results.append(RunningProcessCandidate(name: name, processID: pid))
    }
    return results
  }

  private static func processName(for pid: pid_t) -> String? {
    var nameBuffer = [CChar](repeating: 0, count: 256)
    let length = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
    guard length > 0 else { return nil }
    let bytes = nameBuffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
  }

  static func runningProcessIDs() -> [pid_t] {
    // proc_listallpids returns a PID count, while bufferSize is in bytes.
    let estimatedCount = proc_listallpids(nil, 0)
    guard estimatedCount > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(estimatedCount) + 64)
    let actualCount = pids.withUnsafeMutableBytes { buffer in
      proc_listallpids(buffer.baseAddress, Int32(buffer.count))
    }
    guard actualCount > 0 else { return [] }
    return Array(pids.prefix(min(Int(actualCount), pids.count)))
  }
}
