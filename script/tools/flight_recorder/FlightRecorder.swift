// Keeps the last seconds of every display in memory and writes them out at each diagnostics marker.
import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit
import VideoToolbox

struct RecorderError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

struct Options {
  var seconds = 60.0
  var autoSeconds = 10.0
  var maxMB = 500
  var scale = 0.25
  var bitRate = 3_000_000
  var diagnostics = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Logs/Defi/Diagnostics/diagnostics.jsonl").path
  var output = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Logs/Defi/FlightRecorder").path

  init(_ arguments: [String]) throws {
    var rest = arguments[...]
    while let flag = rest.popFirst() {
      guard let value = rest.popFirst() else { throw RecorderError("\(flag) needs a value") }
      switch flag {
      case "--seconds": seconds = try Self.number(flag, value)
      case "--auto-seconds": autoSeconds = try Self.number(flag, value)
      case "--max-mb": maxMB = Int(try Self.number(flag, value))
      case "--scale": scale = try Self.number(flag, value)
      case "--bitrate-mbps": bitRate = Int(try Self.number(flag, value) * 1_000_000)
      case "--diagnostics": diagnostics = value
      case "--out": output = value
      default: throw RecorderError("unknown option \(flag)")
      }
    }
  }

  static func number(_ flag: String, _ value: String) throws -> Double {
    guard let number = Double(value), number > 0 else { throw RecorderError("\(flag) expects a positive number") }
    return number
  }
}

struct Marker {
  let uptime: Double
  let auto: Bool
  let label: String
  let line: String

  init?(_ line: String) {
    guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
      object["kind"] as? String == "marker", let uptime = object["uptimeSeconds"] as? Double
    else { return nil }
    self.uptime = uptime
    auto = object["event"] as? String == "auto"
    label = auto ? (object["reason"] as? String ?? "auto") : "manual"
    self.line = line
  }
}

/// Frames to write for [from, to]: from the last keyframe at or before `from`, so the clip decodes.
func clipRange(_ frames: [(time: Double, sync: Bool)], from: Double, to: Double) -> Range<Int>? {
  guard let end = frames.lastIndex(where: { $0.time <= to }) else { return nil }
  let start = frames[...end].lastIndex(where: { $0.sync && $0.time <= from })
    ?? frames[...end].firstIndex(where: \.sync)
  guard let start else { return nil }
  return start..<(end + 1)
}

final class DisplayRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  let displayID: CGDirectDisplayID
  private let keep: Double
  private let lock = NSLock()
  private var frames: [(time: Double, sync: Bool, sample: CMSampleBuffer)] = []
  private var session: VTCompressionSession?
  private var stream: SCStream?
  private let queue = DispatchQueue(label: "flight-recorder.capture", qos: .utility)

  init(display: SCDisplay, options: Options) throws {
    displayID = display.displayID
    keep = max(options.seconds, options.autoSeconds) + 2
    super.init()
    let mode = CGDisplayCopyDisplayMode(display.displayID)
    let width = Int(Double(mode?.pixelWidth ?? display.width) * options.scale) & ~1
    let height = Int(Double(mode?.pixelHeight ?? display.height) * options.scale) & ~1

    var created: VTCompressionSession?
    let status = VTCompressionSessionCreate(
      allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
      encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary,
      imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
      compressionSessionOut: &created)
    guard status == noErr, let created else { throw RecorderError("no hardware HEVC encoder (\(status))") }
    let properties: [CFString: Any] = [
      kVTCompressionPropertyKey_RealTime: true,
      kVTCompressionPropertyKey_AllowFrameReordering: false,
      kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 1,
      kVTCompressionPropertyKey_AverageBitRate: options.bitRate,
    ]
    for (key, value) in properties { VTSessionSetProperty(created, key: key, value: value as CFTypeRef) }
    session = created

    let configuration = SCStreamConfiguration()
    configuration.width = width
    configuration.height = height
    // Full display rate: a glitch can last one frame.
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
    configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    configuration.showsCursor = true
    configuration.queueDepth = 5
    let stream = SCStream(
      filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    self.stream = stream
  }

  func start() async throws { try await stream?.startCapture() }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    // Idle frames carry no picture: ScreenCaptureKit only sends one when the display changed.
    guard type == .screen, let session, let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    VTCompressionSessionEncodeFrame(
      session, imageBuffer: image, presentationTimeStamp: sampleBuffer.presentationTimeStamp,
      duration: .invalid, frameProperties: nil, infoFlagsOut: nil
    ) { [weak self] status, _, encoded in
      guard status == noErr, let encoded, let self else { return }
      let attachments = CMSampleBufferGetSampleAttachmentsArray(encoded, createIfNecessary: false) as? [[CFString: Any]]
      let sync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
      let time = encoded.presentationTimeStamp.seconds
      lock.withLock {
        frames.append((time, sync, encoded))
        // Drop whole seconds from the front, then up to the next keyframe, so the buffer always decodes.
        let cutoff = time - keep
        if let first = frames.firstIndex(where: { $0.time >= cutoff }), first > 0 {
          frames.removeFirst(first)
          if let sync = frames.firstIndex(where: \.sync) { frames.removeFirst(sync) }
        }
      }
    }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    FileHandle.standardError.write(Data("display \(displayID) capture stopped: \(error)\n".utf8))
    exit(1)
  }

  /// Writes [from, to] (host-clock seconds) to `url`; returns the clip's first frame time.
  func write(from: Double, to: Double, url: URL) async throws -> Double? {
    let clip: [CMSampleBuffer] = lock.withLock {
      guard let range = clipRange(frames.map { ($0.time, $0.sync) }, from: from, to: to) else { return [] }
      return frames[range].map(\.sample)
    }
    guard let first = clip.first, let format = first.formatDescription else { return nil }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? RecorderError("cannot write \(url.path)") }
    writer.startSession(atSourceTime: first.presentationTimeStamp)
    for sample in clip {
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
      input.append(sample)
    }
    input.markAsFinished()
    await writer.finishWriting()
    if let error = writer.error { throw error }
    return first.presentationTimeStamp.seconds
  }
}

public enum FlightRecorder {
  public static func main(_ arguments: [String]) throws {
    switch arguments.first {
    case "self-test": return try selfTest()
    case "install": return try Agent.install()
    case "uninstall": return try Agent.uninstall()
    case "stop": return try Agent.stop()
    case "start": return try Agent.start()
    default: break
    }
    let options = try Options(arguments)
    setvbuf(stdout, nil, _IOLBF, 0)
    Task {
      do { try await run(options) } catch {
        FileHandle.standardError.write(Data("flight-recorder: \(error)\n".utf8))
        exit(1)
      }
    }
    dispatchMain()
  }

  static func run(_ options: Options) async throws {
    guard CGPreflightScreenCaptureAccess() else {
      CGRequestScreenCaptureAccess()
      // Under launchd, an immediate exit would bring the prompt back at every restart.
      try await Task.sleep(for: .seconds(600))
      throw RecorderError("grant Screen Recording in System Settings to the app that runs this (the terminal, or defi-dev itself under launchd)")
    }
    // A display change ends the run, so a supervisor (launchd) restarts it with the new displays.
    CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
      if !flags.contains(.beginConfigurationFlag) {
        print("displays changed; exiting for a restart")
        exit(0)
      }
    }, nil)
    let displays = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays
    let recorders = try displays.map { try DisplayRecorder(display: $0, options: options) }
    for recorder in recorders { try await recorder.start() }
    // Markers carry the daemon's uptime; frames carry the host clock.
    let hostOffset = CMClockGetTime(CMClockGetHostTimeClock()).seconds - ProcessInfo.processInfo.systemUptime
    print("recording \(recorders.count) display(s), keeping \(Int(options.seconds)) s in memory; clips go to \(options.output)")

    var offset = (try? FileManager.default.attributesOfItem(atPath: options.diagnostics)[.size] as? Int) ?? 0
    var pending = ""
    while true {
      try await Task.sleep(for: .milliseconds(500))
      guard let handle = FileHandle(forReadingAtPath: options.diagnostics) else { continue }
      let size = Int((try? handle.seekToEnd()) ?? 0)
      if size < offset { offset = 0; pending = "" }  // rotated
      try handle.seek(toOffset: UInt64(offset))
      let data = handle.readDataToEndOfFile()
      try? handle.close()
      offset += data.count
      pending += String(decoding: data, as: UTF8.self)
      var lines = pending.components(separatedBy: "\n")
      pending = lines.removeLast()
      for marker in lines.compactMap(Marker.init) {
        let time = marker.uptime + hostOffset
        let (from, to, after) = marker.auto
          ? (time - options.autoSeconds + 2, time + 2, 2.0) : (time - options.seconds, time + 0.5, 0.5)
        Task {
          try? await Task.sleep(for: .seconds(after))
          do { try await save(marker, recorders, from: from, to: to, hostOffset: hostOffset, options: options) } catch {
            FileHandle.standardError.write(Data("flight-recorder: clip failed: \(error)\n".utf8))
          }
        }
      }
    }
  }

  static func save(
    _ marker: Marker, _ recorders: [DisplayRecorder], from: Double, to: Double, hostOffset: Double, options: Options
  ) async throws {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss.SSS"
    let name = formatter.string(from: Date()) + "-" + marker.label.replacingOccurrences(of: "=", with: "-")
    let directory = URL(filePath: options.output).appending(path: name, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var notes = ["marker at uptime \(marker.uptime); trace lines start with the same uptime"]
    for recorder in recorders {
      let file = "display-\(recorder.displayID).mp4"
      if let start = try await recorder.write(from: from, to: to, url: directory.appending(path: file)) {
        notes.append("\(file) starts at uptime \(String(format: "%.3f", start - hostOffset))")
      }
    }
    try (notes.joined(separator: "\n") + "\n").write(to: directory.appending(path: "clip.txt"), atomically: true, encoding: .utf8)
    try (marker.line + "\n").write(to: directory.appending(path: "marker.json"), atomically: true, encoding: .utf8)
    print("saved \(directory.path)")
    try prune(URL(filePath: options.output), maxBytes: options.maxMB * 1_048_576, keeping: directory)
  }

  /// Deletes the oldest clips until the folder fits; the folder names sort by date.
  static func prune(_ root: URL, maxBytes: Int, keeping: URL) throws {
    let manager = FileManager.default
    let clips = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      // Only folders this recorder wrote: `--out` may point at a folder holding other things.
      .filter { manager.fileExists(atPath: $0.appending(path: "marker.json").path) }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    func size(_ url: URL) -> Int {
      (manager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL] ?? [])
        .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    var sizes = clips.map(size)
    var total = sizes.reduce(0, +)
    for (index, clip) in clips.enumerated() where total > maxBytes && clip.standardizedFileURL != keeping.standardizedFileURL {
      try manager.removeItem(at: clip)
      total -= sizes[index]
      sizes[index] = 0
    }
  }

  static func selfTest() throws {
    func check(_ condition: Bool, _ message: String) throws { if !condition { throw RecorderError("self-test: \(message)") } }
    let frames: [(time: Double, sync: Bool)] = [(0, true), (0.5, false), (1, true), (1.5, false), (2, true), (2.5, false)]
    try check(clipRange(frames, from: 1.2, to: 2.2) == 2..<5, "starts at the keyframe before from")
    try check(clipRange(frames, from: -5, to: 10) == 0..<6, "whole buffer")
    try check(clipRange(frames, from: 0, to: -1) == nil, "nothing before the buffer")
    try check(clipRange([(0, false), (1, true)], from: 0, to: 1) == 1..<2, "skips frames before the first keyframe")
    let manual = Marker(#"{"kind":"marker","uptimeSeconds":12.5,"status":"x"}"#)
    try check(manual?.auto == false && manual?.uptime == 12.5, "manual marker")
    try check(Marker(#"{"kind":"marker","event":"auto","reason":"focusMS=521","uptimeSeconds":1}"#)?.label == "focusMS=521", "auto marker")
    try check(Marker(#"{"kind":"anomaly","uptimeSeconds":1}"#) == nil, "anomalies are not markers")
    let root = FileManager.default.temporaryDirectory.appending(path: "flight-recorder-self-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    for (folder, file) in [("Other", "keep.txt"), ("2026-01-01T00-00-00.000-manual", "marker.json"), ("2026-01-02T00-00-00.000-manual", "marker.json")] {
      let directory = root.appending(path: folder)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data("x".utf8).write(to: directory.appending(path: file))
    }
    try prune(root, maxBytes: 0, keeping: root.appending(path: "2026-01-02T00-00-00.000-manual"))
    let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    try check(left == ["2026-01-02T00-00-00.000-manual", "Other"], "prune deletes only older clips, never other folders: \(left)")
    print("self-test passed")
  }
}
