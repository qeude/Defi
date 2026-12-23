import DefiMacOS
import DefiModel
import Foundation
import Testing

@testable import DefiDaemon
@testable import DefiUI

struct DiagnosticRecorderTests {
  @Test
  func writesCommandAndMarkerWithoutWindowContent() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let recorder = DiagnosticRecorder(
      directoryURL: directory,
      maximumFileSize: 32_768,
      build: "test"
    )
    recorder.beginCommand(
      CommandDiagnosticMetadata(
        timestamp: Date(timeIntervalSince1970: 1),
        inputTimestamp: 10,
        command: "focus-column right",
        generation: 7,
        monitorID: MonitorID(rawValue: 2),
        workspaceID: WorkspaceID(rawValue: "dev"),
        windowID: WindowID(rawValue: 3),
        applicationID: "com.example.Editor",
        processID: 4
      )
    )
    recorder.record(
      CommandDiagnosticSample(
        generation: 7,
        inputTimestamp: 10,
        expectedWindowCount: 2,
        expectsFocus: true,
        planMS: 2,
        firstWriteMS: 3,
        firstObservationMS: 8,
        convergenceMS: 10,
        focusMS: 12,
        focusBreakdown: CommandFocusBreakdown(
          frameAcceptedMS: 3, submitMS: 4, startMS: 5, selectionMS: 6, activationMS: 7, frontmostWaitMS: 8, floatingRaiseMS: 9),
        outcome: .completed
      )
    )
    recorder.mark(status: "running", trace: "command-converged cg=7")
    recorder.flush()

    let contents = try String(contentsOf: recorder.currentFileURL, encoding: .utf8)
    let lines = contents.split(separator: "\n")
    #expect(lines.count == 2)
    #expect(contents.contains("\"applicationID\":\"com.example.Editor\""))
    #expect(contents.contains("\"kind\":\"marker\""))
    for field in ["focusFrameAcceptedMS\":3", "focusSubmitMS\":4", "focusStartMS\":5", "focusSelectionMS\":6", "focusActivationMS\":7", "focusFrontmostWaitMS\":8", "focusFloatingRaiseMS\":9"] {
      #expect(contents.contains(field))
    }
    #expect(contents.contains("windowTitle") == false)
    #expect(contents.contains("document") == false)
  }

  @Test
  func autoMarkPolicyTriggersOnSlowSamplesAndRateLimits() {
    func sample(firstWriteMS: Double?, focusMS: Double?) -> CommandDiagnosticSample {
      CommandDiagnosticSample(
        generation: 1, inputTimestamp: 0, expectedWindowCount: 1, expectsFocus: true,
        planMS: 1, firstWriteMS: firstWriteMS, firstObservationMS: nil,
        convergenceMS: nil, focusMS: focusMS, outcome: .completed
      )
    }
    #expect(AutoMarkPolicy.reason(for: sample(firstWriteMS: 120, focusMS: 400)) == nil)
    #expect(AutoMarkPolicy.reason(for: sample(firstWriteMS: 151, focusMS: nil)) == "firstWriteMS=151")
    #expect(AutoMarkPolicy.reason(for: sample(firstWriteMS: 10, focusMS: 501)) == "focusMS=501")

    var limiter = AutoMarkLimiter()
    var results = [limiter.allow(at: 100), limiter.allow(at: 129)]
    for index in 1..<AutoMarkLimiter.hourlyLimit {
      results.append(limiter.allow(at: 100 + Double(index) * 31))
    }
    results.append(limiter.allow(at: 100 + 20 * 31))
    results.append(limiter.allow(at: 100 + 3_600))
    #expect(results == [true, false] + Array(repeating: true, count: 19) + [false, true])
  }

  @Test
  func rotatesWithinTheConfiguredFileCountAndSize() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let recorder = DiagnosticRecorder(
      directoryURL: directory,
      maximumFileSize: 700,
      fileCount: 3,
      build: "test"
    )

    for index in 0..<20 {
      recorder.recordAnomaly(
        uptime: Double(index),
        event: "slow \(String(repeating: "x", count: 180))"
      )
    }
    recorder.flush()

    let files = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.fileSizeKey]
    )
    #expect(files.count == 3)
    for file in files {
      let values = try file.resourceValues(forKeys: [.fileSizeKey])
      #expect((values.fileSize ?? 0) <= 700)
    }
  }

  @Test
  func startsANewFileAfterTheLogsAreRemoved() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let recorder = DiagnosticRecorder(directoryURL: directory, build: "test")
    recorder.recordAnomaly(uptime: 1, event: "first")
    recorder.flush()
    try FileManager.default.removeItem(at: directory)
    recorder.recordAnomaly(uptime: 2, event: "second")
    recorder.flush()

    let contents = try String(contentsOf: recorder.currentFileURL, encoding: .utf8)
    #expect(contents.contains("second"))
    #expect(contents.contains("first") == false)
  }

  @Test
  func twoBuildsSharingTheLogKeepEachOthersRecords() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let builds = ["first", "second"].map { DiagnosticRecorder(directoryURL: directory, build: $0) }
    for index in 0..<4 {
      builds[index % 2].recordAnomaly(uptime: Double(index), event: "event-\(index)")
      builds[index % 2].flush()
    }

    let lines = try String(contentsOf: builds[0].currentFileURL, encoding: .utf8).split(separator: "\n")
    #expect(lines.count == 4)
    for (index, line) in lines.enumerated() {
      #expect(line.contains("event-\(index)"))
      #expect(throws: Never.self) { try JSONSerialization.jsonObject(with: Data(line.utf8)) }
    }

    // One build rotates the file while the other still holds it open.
    let current = builds[0].currentFileURL
    try FileManager.default.moveItem(at: current, to: directory.appending(path: "diagnostics.1.jsonl"))
    builds[1].recordAnomaly(uptime: 5, event: "after-rotation")
    builds[1].flush()
    #expect(try String(contentsOf: current, encoding: .utf8).contains("after-rotation"))
  }

  @Test
  func testDaemonsLeaveTheUsersDiagnosticsAlone() async throws {
    try await withTestDaemon { daemon in
      #expect(daemon.diagnostics.directoryURL != DiagnosticRecorder.defaultDirectoryURL)
    }
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appending(path: "defi-diagnostics-\(UUID().uuidString)", directoryHint: .isDirectory)
  }
}
