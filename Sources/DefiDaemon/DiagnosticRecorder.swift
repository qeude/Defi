import DefiMacOS
import DefiModel
import Foundation
import OSLog
import os

private let diagnosticLogger = Logger(
  subsystem: "com.qeude.defi",
  category: "Diagnostics"
)

struct CommandDiagnosticMetadata: Sendable {
  let timestamp: Date
  let inputTimestamp: TimeInterval
  let command: String
  let generation: UInt64
  let monitorID: MonitorID?
  let workspaceID: WorkspaceID?
  let windowID: WindowID?
  let applicationID: String?
  let processID: Int32?
  var queueWaitMS: Double?
}

private struct PersistentDiagnosticRecord: Encodable {
  let schemaVersion = 2
  let kind: String
  let timestamp: Date
  let uptimeSeconds: TimeInterval
  let sessionID: String
  let build: String
  var command: String?
  var generation: UInt64?
  var monitorID: UInt64?
  var workspaceID: String?
  var windowID: UInt64?
  var applicationID: String?
  var processID: Int32?
  var outcome: String?
  var expectedWindowCount: Int?
  var expectsFocus: Bool?
  var planMS: Double?
  var queueWaitMS: Double?
  var firstWriteMS: Double?
  var lastWriteMS: Double?
  var firstObservationMS: Double?
  /// Ends at the snapshot that saw the frames, so it also counts the motion and the wait for that snapshot.
  var snapshotConvergenceMS: Double?
  var focusMS: Double?
  var focusFrameAcceptedMS: Double?
  var focusSubmitMS: Double?
  var focusStartMS: Double?
  var focusSelectionMS: Double?
  var focusActivationMS: Double?
  var focusFrontmostWaitMS: Double?
  var focusFloatingRaiseMS: Double?
  var event: String?
  var reason: String?
  var status: String?
  var trace: String?
}

final class DiagnosticRecorder: @unchecked Sendable {
  static let defaultDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Logs/Defi/Diagnostics", directoryHint: .isDirectory)

  let directoryURL: URL
  let maximumFileSize: Int
  let fileCount: Int

  private let queue = DispatchQueue(
    label: "com.qeude.defi.diagnostics",
    qos: .utility
  )
  private let sessionID = UUID().uuidString
  private let build: String
  // Configured once; all encoding stays on the serial diagnostics queue.
  private let encoder: JSONEncoder
  private var commands: [UInt64: CommandDiagnosticMetadata] = [:]
  // Open on the diagnostics queue; a stat and an open per record cost more than the record.
  private var handle: FileHandle?
  private var handleSize = 0
  // Records wait here up to a second (or 32 records): one write for many commands.
  private var pending: [Data] = []
  private var pendingWriteScheduled = false
  private let autoMarkLimiter = OSAllocatedUnfairLock(initialState: AutoMarkLimiter())

  init(
    directoryURL: URL = DiagnosticRecorder.defaultDirectoryURL,
    maximumFileSize: Int = 10 * 1_024 * 1_024,
    fileCount: Int = 3,
    build: String = DiagnosticRecorder.currentBuild
  ) {
    self.directoryURL = directoryURL
    self.maximumFileSize = maximumFileSize
    self.fileCount = fileCount
    self.build = build
    encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
  }

  func beginCommand(_ metadata: CommandDiagnosticMetadata) {
    queue.async { [self] in
      commands[metadata.generation] = metadata
    }
  }

  func record(_ sample: CommandDiagnosticSample) {
    queue.async { [self] in
      let metadata = commands.removeValue(forKey: sample.generation)
      var record = makeRecord(
        kind: "command",
        timestamp: metadata?.timestamp ?? Date(),
        uptime: sample.inputTimestamp,
        metadata: metadata
      )
      record.generation = sample.generation
      record.outcome = sample.outcome.rawValue
      record.expectedWindowCount = sample.expectedWindowCount
      record.expectsFocus = sample.expectsFocus
      record.planMS = sample.planMS
      record.firstWriteMS = sample.firstWriteMS
      record.lastWriteMS = sample.lastWriteMS
      record.firstObservationMS = sample.firstObservationMS
      record.snapshotConvergenceMS = sample.convergenceMS
      record.focusMS = sample.focusMS
      record.focusFrameAcceptedMS = sample.focusBreakdown?.frameAcceptedMS
      record.focusSubmitMS = sample.focusBreakdown?.submitMS
      record.focusStartMS = sample.focusBreakdown?.startMS
      record.focusSelectionMS = sample.focusBreakdown?.selectionMS
      record.focusActivationMS = sample.focusBreakdown?.activationMS
      record.focusFrontmostWaitMS = sample.focusBreakdown?.frontmostWaitMS
      record.focusFloatingRaiseMS = sample.focusBreakdown?.floatingRaiseMS
      append(record)
    }
  }

  func recordNoOp(
    _ metadata: CommandDiagnosticMetadata,
    durationMS: Double,
    refusal: String? = nil
  ) {
    queue.async { [self] in
      var record = makeRecord(
        kind: "command",
        timestamp: metadata.timestamp,
        uptime: metadata.inputTimestamp,
        metadata: metadata
      )
      record.generation = metadata.generation
      record.outcome = "no-op"
      record.event = refusal
      record.expectedWindowCount = 0
      record.expectsFocus = false
      record.planMS = durationMS
      record.snapshotConvergenceMS = durationMS
      append(record)
    }
  }

  func recordAnomaly(uptime: TimeInterval, event: String) {
    queue.async { [self] in
      var record = makeRecord(kind: "anomaly", timestamp: Date(), uptime: uptime)
      record.event = event
      append(record, immediately: true)
    }
  }

  /// Claims one automatic mark; false while rate-limited.
  func reserveAutoMark() -> Bool {
    autoMarkLimiter.withLock {
      $0.allow(at: ProcessInfo.processInfo.systemUptime)
    }
  }

  func mark(status: String, trace: String, autoReason: String? = nil) {
    queue.async { [self] in
      var record = makeRecord(
        kind: "marker",
        timestamp: Date(),
        uptime: ProcessInfo.processInfo.systemUptime
      )
      if let autoReason {
        record.event = "auto"
        record.reason = autoReason
      }
      record.status = status
      record.trace = trace
      append(record, immediately: true)
    }
  }

  func flush() {
    queue.sync { writePending() }
  }

  var currentFileURL: URL {
    fileURL(at: 0)
  }

  private func makeRecord(
    kind: String,
    timestamp: Date,
    uptime: TimeInterval,
    metadata: CommandDiagnosticMetadata? = nil
  ) -> PersistentDiagnosticRecord {
    var record = PersistentDiagnosticRecord(
      kind: kind,
      timestamp: timestamp,
      uptimeSeconds: uptime,
      sessionID: sessionID,
      build: build
    )
    record.command = metadata?.command
    record.monitorID = metadata?.monitorID?.rawValue
    record.workspaceID = metadata?.workspaceID?.rawValue
    record.windowID = metadata?.windowID?.rawValue
    record.applicationID = metadata?.applicationID
    record.processID = metadata?.processID
    record.queueWaitMS = metadata?.queueWaitMS
    return record
  }

  /// Markers and anomalies go out at once: they are what someone reads right after.
  private func append(_ record: PersistentDiagnosticRecord, immediately: Bool = false) {
    do {
      var data = try encoder.encode(record)
      data.append(0x0A)
      guard data.count <= maximumFileSize else {
        diagnosticLogger.error("Diagnostic record exceeds the file size limit")
        return
      }
      pending.append(data)
    } catch {
      diagnosticLogger.error("Unable to encode diagnostics: \(error.localizedDescription)")
    }
    if immediately || pending.count >= 32 {
      writePending()
    } else if !pendingWriteScheduled {
      pendingWriteScheduled = true
      queue.asyncAfter(deadline: .now() + 1) { [self] in
        pendingWriteScheduled = false
        writePending()
      }
    }
  }

  private func writePending() {
    guard !pending.isEmpty else { return }
    let records = pending
    pending.removeAll(keepingCapacity: true)
    do {
      var handle = try openHandle()
      var chunk = Data()
      for data in records {
        if handleSize + chunk.count + data.count > maximumFileSize {
          try handle.write(contentsOf: chunk)
          chunk.removeAll(keepingCapacity: true)
          closeHandle()
          try rotate()
          handle = try openHandle()
        }
        chunk.append(data)
      }
      try handle.write(contentsOf: chunk)
      handleSize += chunk.count
    } catch {
      closeHandle()
      diagnosticLogger.error("Unable to write diagnostics: \(error.localizedDescription)")
    }
  }

  private func openHandle() throws -> FileHandle {
    let path = currentFileURL.path
    if let handle {
      var opened = stat(), current = stat()
      // The logs can be removed, or rotated by another build, while this one holds them open.
      if fstat(handle.fileDescriptor, &opened) == 0, stat(path, &current) == 0, opened.st_ino == current.st_ino {
        handleSize = Int(opened.st_size)
        return handle
      }
      closeHandle()
    }
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    // Several builds share the file: appending keeps one from writing over another's records.
    let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    handleSize = Int(try handle.seekToEnd())
    self.handle = handle
    return handle
  }

  private func closeHandle() {
    try? handle?.close()
    handle = nil
  }

  private func rotate() throws {
    guard fileCount > 1 else {
      try? FileManager.default.removeItem(at: currentFileURL)
      return
    }
    for index in stride(from: fileCount - 1, through: 1, by: -1) {
      let source = fileURL(at: index - 1)
      let destination = fileURL(at: index)
      try? FileManager.default.removeItem(at: destination)
      if FileManager.default.fileExists(atPath: source.path) {
        try FileManager.default.moveItem(at: source, to: destination)
      }
    }
  }

  private func fileURL(at index: Int) -> URL {
    let name = index == 0 ? "diagnostics.jsonl" : "diagnostics.\(index).jsonl"
    return directoryURL.appending(path: name)
  }

  static var bundleVersion: (version: String, build: String) {
    (
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "development",
      Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    )
  }

  private static var currentBuild: String {
    let (version, build) = bundleVersion
    return "\(version) (\(build))"
  }
}

/// Slow-command thresholds sit just above the p99 of real-session samples
/// (first write ~121 ms, focus ~397 ms) so only genuinely slow commands mark.
enum AutoMarkPolicy {
  static let firstWriteMS = 150.0
  static let focusMS = 500.0

  static func reason(for sample: CommandDiagnosticSample) -> String? {
    if let value = sample.firstWriteMS, value > firstWriteMS {
      return "firstWriteMS=\(Int(value))"
    }
    if let value = sample.focusMS, value > focusMS {
      return "focusMS=\(Int(value))"
    }
    return nil
  }
}

/// At most one automatic mark per `minimumInterval` and `hourlyLimit` per hour.
struct AutoMarkLimiter: Sendable {
  static let minimumInterval: TimeInterval = 30
  static let hourlyLimit = 20

  private var accepted: [TimeInterval] = []

  mutating func allow(at now: TimeInterval) -> Bool {
    accepted.removeAll { now - $0 >= 3_600 }
    if let last = accepted.last, now - last < Self.minimumInterval { return false }
    guard accepted.count < Self.hourlyLimit else { return false }
    accepted.append(now)
    return true
  }
}
