// What script/film.sh needs to film a before/after: a recorder, real input for its own windows, and the montage.
// Usage: defi-dev film-kit record OUT.mov      records the main display until stdin closes; prints "ready"
//        defi-dev film-kit rate                prints the frames a second it records on this display
//        defi-dev film-kit mark TEXT           shows TEXT above the picture from now on
//        defi-dev film-kit key mod-right       presses a shortcut as a person would
//        defi-dev film-kit click X Y           clicks; X and Y are fractions of the main display
//        defi-dev film-kit doubleclick X Y
//        defi-dev film-kit drag X Y X2 Y2 [MODIFIERS]
//        defi-dev film-kit scroll NOTCHES INTERVAL_MS MODIFIERS   turns the wheel sideways, right when positive
//        defi-dev film-kit montage BASE_DIR HEAD_DIR OUT_DIR
// Events go to $DEFI_FILM_EVENTS as "UPTIME<tab>KIND<tab>TEXT". Input is refused unless a window of a process
// in $DEFI_FILM_PIDS, or Defi, would receive it.
import AppKit
import AVFoundation
import Carbon.HIToolbox
import CoreImage
import ScreenCaptureKit

struct FilmError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

private let environment = ProcessInfo.processInfo.environment

func log(_ kind: String, _ text: String = "", at time: Double = ProcessInfo.processInfo.systemUptime) throws {
  guard let path = environment["DEFI_FILM_EVENTS"], let file = FileHandle(forWritingAtPath: path) else {
    throw FilmError("DEFI_FILM_EVENTS names no file: run this from the steps of script/dev.sh film")
  }
  try file.seekToEnd()
  try file.write(contentsOf: Data("\(time)\t\(kind)\t\(text)\n".utf8))
}

// MARK: - input

struct Chord: Equatable {
  var modifiers: [String] = []
  var key = ""

  /// `mod-shift-left`; `mod` is Defi's default, Control and Option.
  init(_ text: String) throws {
    for part in text.lowercased().split(separator: "-").map(String.init) {
      switch part {
      case "mod": modifiers += ["ctrl", "alt"]
      case "ctrl", "alt", "shift", "cmd": modifiers.append(part)
      default:
        guard key.isEmpty else { throw FilmError("\(text) names two keys") }
        key = part
      }
    }
  }

  var flags: CGEventFlags { modifiers.reduce(into: []) { $0.insert(modifierKeys[$1]!.flag) } }
}

private let modifierKeys: [String: (code: Int, flag: CGEventFlags)] = [
  "ctrl": (kVK_Control, .maskControl), "alt": (kVK_Option, .maskAlternate),
  "shift": (kVK_Shift, .maskShift), "cmd": (kVK_Command, .maskCommand),
]

private let namedKeys = [
  "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow, "tab": kVK_Tab,
  "return": kVK_Return, "escape": kVK_Escape, "space": kVK_Space, "home": kVK_Home, "end": kVK_End,
  "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
  "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6,
  "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
]
private let characterNames = [
  "minus": "-", "equal": "=", "slash": "/", "backslash": "\\", "comma": ",", "period": ".",
  "leftbracket": "[", "rightbracket": "]", "grave": "`", "semicolon": ";", "quote": "'",
]

/// The key that types this character on the current keyboard layout.
func keyCode(_ name: String) throws -> CGKeyCode {
  if let code = namedKeys[name] { return CGKeyCode(code) }
  let character = characterNames[name] ?? name
  guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
    let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { throw FilmError("no keyboard layout") }
  let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
  let match = data.withUnsafeBytes { bytes in
    (0..<UInt16(127)).first { code in
      var dead: UInt32 = 0, length = 0, typed = [UniChar](repeating: 0, count: 4)
      let layout = bytes.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self)
      UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
        OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &typed)
      return String(utf16CodeUnits: typed, count: length) == character
    }
  }
  guard let match else { throw FilmError("no key types \(name) on this keyboard layout") }
  return match
}

private func requireOwn(_ pid: pid_t?) throws {
  let own = (environment["DEFI_FILM_PIDS"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "")
    .split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
  let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
  guard environment["DEFI_DESKTOP_LOCK"] != nil, let pid, own.contains(pid) || app?.bundleIdentifier == "com.qeude.defi" else {
    throw FilmError("\(app?.localizedName ?? "no app") would receive this input, not a window opened by the film")
  }
}

private func owner(at point: CGPoint) -> pid_t? {
  let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  return infos.first { info in
    let name = info[kCGWindowOwnerName as String] as? String
    // Defi's border panels ignore the mouse; a permission alert floats above every window and takes the click.
    return (info[kCGWindowLayer as String] as? Int == 0 && name != "Defi" || name == "UserNotificationCenter")
      && (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }?.contains(point) == true
  }?[kCGWindowOwnerPID as String] as? pid_t
}

/// Holds the modifiers around `body`. An interrupted film must not leave a key or the button down.
private func holding(_ chord: Chord, _ body: () -> Void) {
  signal(SIGTERM, SIG_IGN)
  signal(SIGINT, SIG_IGN)
  var flags: CGEventFlags = []
  func post(_ name: String, _ down: Bool) {
    let (code, flag) = modifierKeys[name]!
    if down { flags.insert(flag) } else { flags.remove(flag) }
    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)
    event?.flags = flags
    event?.post(tap: .cghidEventTap)
    usleep(20_000)
  }
  for name in chord.modifiers { post(name, true) }
  body()
  for name in chord.modifiers.reversed() { post(name, false) }
}

private func press(_ chord: Chord) throws {
  let code = try keyCode(chord.key)
  try requireOwn(NSWorkspace.shared.frontmostApplication?.processIdentifier)
  holding(chord) {
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
      event?.flags = chord.flags
      event?.post(tap: .cghidEventTap)
      usleep(50_000)
    }
  }
}

private func scroll(_ notches: Int, every interval: Int, _ chord: Chord) throws {
  // The wheel goes to the window under the pointer.
  let screen = CGDisplayBounds(CGMainDisplayID()), center = CGPoint(x: screen.midX, y: screen.midY)
  try requireOwn(owner(at: center))
  CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: .left)?.post(tap: .cghidEventTap)
  usleep(50_000)
  holding(chord) {
    for _ in 0..<notches.magnitude {
      let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: notches > 0 ? -1 : 1, wheel3: 0)
      event?.flags = chord.flags
      event?.post(tap: .cghidEventTap)
      usleep(UInt32(interval) * 1_000)
    }
  }
}

private func drag(_ points: [Double], _ chord: Chord, clicks: Int64 = 1) throws {
  let screen = CGDisplayBounds(CGMainDisplayID())
  func at(_ i: Int) -> CGPoint { CGPoint(x: screen.width * points[i], y: screen.height * points[i + 1]) }
  let from = at(0), to = points.count == 4 ? at(2) : from
  try requireOwn(owner(at: from))
  func post(_ type: CGEventType, _ point: CGPoint, click: Int64 = 1) {
    let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.setIntegerValueField(.mouseEventClickState, value: click)
    event?.flags = chord.flags
    event?.post(tap: .cghidEventTap)
  }
  post(.mouseMoved, from)
  usleep(200_000)
  holding(chord) {
    for click in 1..<clicks {
      post(.leftMouseDown, from, click: click)
      usleep(50_000)
      post(.leftMouseUp, from, click: click)
      usleep(80_000)
    }
    post(.leftMouseDown, from, click: clicks)
    usleep(80_000)
    if to != from {
      for step in 1...72 {
        let t = Double(step) / 72, ease = t * t * (3 - 2 * t)
        post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * ease, y: from.y + (to.y - from.y) * ease))
        usleep(14_000)
      }
      usleep(300_000)
    }
    post(.leftMouseUp, to, click: clicks)
    usleep(50_000)
  }
}

/// The main display's refresh rate, up to 120 frames a second.
private func frameRate() -> Int { min(120, max(60, NSScreen.screens.first?.maximumFramesPerSecond ?? 60)) }

// MARK: - recorder

private final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  let writer: AVAssetWriter
  let input: AVAssetWriterInput
  let queue = DispatchQueue(label: "film")
  var stream: SCStream?
  var started = false

  init(url: URL, width: Int, height: Int) throws {
    try? FileManager.default.removeItem(at: url)
    writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
      AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 40_000_000],
    ])
    input.expectsMediaDataInRealTime = true
    writer.add(input)
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
    // Idle frames carry no picture: ScreenCaptureKit only sends one when the display changed.
    guard type == .screen, CMSampleBufferGetImageBuffer(sample) != nil else { return }
    if !started {
      started = true
      writer.startWriting()
      writer.startSession(atSourceTime: sample.presentationTimeStamp)
      do { try log("video", at: sample.presentationTimeStamp.seconds) } catch { fail(error) }
      FileHandle.standardOutput.write(Data("ready\n".utf8))
    }
    if input.isReadyForMoreMediaData { input.append(sample) }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) { fail(error) }

  func start() async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { throw FilmError("no main display") }
    // Notifications are private, and a permission alert is the maintainer's to answer: neither belongs in a film.
    let alerts = content.applications.filter { ["com.apple.notificationcenterui", "com.apple.UserNotificationCenter"].contains($0.bundleIdentifier) }
    let configuration = SCStreamConfiguration()
    configuration.width = display.width & ~1
    configuration.height = display.height & ~1
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(frameRate()))
    configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    configuration.queueDepth = 6
    let stream = SCStream(filter: SCContentFilter(display: display, excludingApplications: alerts, exceptingWindows: []), configuration: configuration, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    try await stream.startCapture()
    self.stream = stream
  }

  func stop() async {
    try? await stream?.stopCapture()
    queue.sync {
      input.markAsFinished()
      writer.endSession(atSourceTime: CMClockGetTime(CMClockGetHostTimeClock()))
    }
    await writer.finishWriting()
    if let error = writer.error { fail(error) }
  }
}

private func fail(_ error: Error) -> Never {
  FileHandle.standardError.write(Data("film-kit: \(error)\n".utf8))
  exit(1)
}

private func record(_ path: String) throws -> Never {
  let bounds = CGDisplayBounds(CGMainDisplayID())
  let recorder = try Recorder(url: URL(fileURLWithPath: path), width: Int(bounds.width) & ~1, height: Int(bounds.height) & ~1)
  // The script ends the film by closing stdin: an interruption stops the whole run.
  Thread.detachNewThread {
    while readLine() != nil {}
    Task { await recorder.stop(); exit(0) }
  }
  Task { do { try await recorder.start() } catch { fail(error) } }
  dispatchMain()
}

// MARK: - montage

struct Event: Equatable { let time: Double, kind: String, text: String }

/// One side of the film, its times counted from half a second before the first step.
struct Side {
  let label: String, asset: AVURLAsset
  let start: Double, length: Double
  let actions: [Event]

  init(_ label: String, movie: URL, events text: String) throws {
    let events = text.split(separator: "\n").compactMap { line -> Event? in
      let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
      return parts.count == 3 ? Double(parts[0]).map { Event(time: $0, kind: parts[1], text: parts[2]) } : nil
    }
    guard let video = events.first(where: { $0.kind == "video" })?.time, let begin = events.first(where: { $0.kind == "begin" })?.time,
      let end = events.last(where: { $0.kind == "end" })?.time else { throw FilmError("\(label): the film stopped before its end") }
    self.label = label
    asset = AVURLAsset(url: movie)
    start = max(0, begin - 0.5 - video)
    length = end - video - start
    actions = events.filter { $0.kind == "action" }.map { [start] in Event(time: $0.time - video - start, kind: $0.kind, text: $0.text) }
  }

  func caption(at time: Double) -> String {
    actions.last { $0.time <= time }.map { "\(label) : \($0.text)" } ?? label
  }
}

private func bar(_ text: String, width: Int, height: Int) -> CGImage {
  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.setFillColor(CGColor(gray: 0.1, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
    .font: NSFont.systemFont(ofSize: CGFloat(height) * 0.5, weight: .semibold), .foregroundColor: NSColor.white,
  ]))
  context.textPosition = CGPoint(x: Double(height) * 0.4, y: Double(height) * 0.32)
  CTLineDraw(line, context)
  return context.makeImage()!
}

/// Reads a movie forward: the picture on screen at each time asked for.
private final class Player {
  let output: AVAssetReaderTrackOutput, reader: AVAssetReader
  var shown: CIImage?
  var next: (time: Double, image: CIImage)?

  init(_ side: Side, track: AVAssetTrack) throws {
    reader = try AVAssetReader(asset: side.asset)
    output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? FilmError("\(side.label): unreadable film") }
    advance()
  }

  private func advance() {
    next = nil
    while next == nil, let sample = output.copyNextSampleBuffer() {
      if let buffer = CMSampleBufferGetImageBuffer(sample) { next = (sample.presentationTimeStamp.seconds, CIImage(cvPixelBuffer: buffer)) }
    }
  }

  func picture(at time: Double) -> CIImage? {
    while let frame = next, frame.time <= time || shown == nil {
      shown = frame.image
      advance()
    }
    return shown
  }
}

private func montage(_ sides: [Side], to url: URL) async throws {
  let context = CIContext()
  let cell = 1280.0, barHeight = 56.0
  var players: [Player] = [], height = 0.0
  for side in sides {
    guard let track = try await side.asset.loadTracks(withMediaType: .video).first else { throw FilmError("\(side.label): empty film") }
    let size = try await track.load(.naturalSize)
    height = Double(Int(cell * size.height / size.width) & ~1)
    players.append(try Player(side, track: track))
  }
  let frame = CGRect(x: 0, y: 0, width: cell * 2, height: height + barHeight)
  try? FileManager.default.removeItem(at: url)
  let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
  let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(frame.width), AVVideoHeightKey: Int(frame.height),
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 16_000_000],
  ])
  let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: Int(frame.width), kCVPixelBufferHeightKey as String: Int(frame.height),
  ])
  writer.add(input)
  guard writer.startWriting() else { throw writer.error ?? FilmError("cannot write \(url.path)") }
  writer.startSession(atSourceTime: .zero)
  var bars: [String: CIImage] = [:]
  let rate = frameRate()
  for tick in 0..<Int((sides.map(\.length).max() ?? 0) * Double(rate)) {
    let time = Double(tick) / Double(rate)
    var image = CIImage(color: .black).cropped(to: frame)
    for (index, side) in sides.enumerated() {
      let x = cell * Double(index)
      // The nearest frame, not the last one: a frame a hair late would show the one before twice.
      if let picture = players[index].picture(at: side.start + min(time, side.length) + 0.5 / Double(rate)) {
        let scale = cell / picture.extent.width
        image = picture.transformed(by: CGAffineTransform(scaleX: scale, y: scale).concatenating(.init(translationX: x, y: 0)))
          .cropped(to: CGRect(x: x, y: 0, width: cell, height: height)).composited(over: image)
      }
      let caption = side.caption(at: time)
      let title = bars[caption] ?? CIImage(cgImage: bar(caption, width: Int(cell), height: Int(barHeight)))
      bars[caption] = title
      image = title.transformed(by: .init(translationX: x, y: height)).composited(over: image)
    }
    while !input.isReadyForMoreMediaData {
      guard writer.status == .writing else { throw writer.error ?? FilmError("the montage stopped") }
      try await Task.sleep(for: .milliseconds(2))
    }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
    guard let buffer else { throw FilmError("no pixel buffer") }
    context.render(image, to: buffer)
    adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(tick), timescale: CMTimeScale(rate)))
  }
  input.markAsFinished()
  await writer.finishWriting()
  if let error = writer.error { throw error }
}

let sheetOffsets = [0.0, 0.1, 0.2, 0.35, 0.6, 1.2]

/// Three actions a sheet, each side on its own row, so an agent can look at every motion.
private func sheets(_ sides: [Side], in directory: URL) async throws {
  let width = 420, barHeight = 28
  let generators = sides.map { side in
    let generator = AVAssetImageGenerator(asset: side.asset)
    generator.maximumSize = CGSize(width: width * 2, height: 0)
    (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
    return generator
  }
  let count = sides.map(\.actions.count).max() ?? 0
  for first in stride(from: 0, to: count, by: 3) {
    var rows: [(title: String, images: [CGImage])] = []
    for action in first..<min(first + 3, count) {
      for (side, generator) in zip(sides, generators) where action < side.actions.count {
        let event = side.actions[action]
        var images: [CGImage] = []
        for offset in sheetOffsets {
          let time = side.start + min(event.time + offset, side.length - 0.02)
          images.append(try await generator.image(at: CMTime(seconds: time, preferredTimescale: 6000)).image)
        }
        rows.append((side.caption(at: event.time) + "   " + sheetOffsets.map { "+\(Int($0 * 1000)) ms" }.joined(separator: " · "), images))
      }
    }
    guard let sample = rows.first?.images.first else { continue }
    let height = width * sample.height / sample.width, row = height + barHeight
    let context = CGContext(data: nil, width: width * sheetOffsets.count, height: row * rows.count, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (index, content) in rows.enumerated() {
      let y = row * (rows.count - 1 - index)
      context.draw(bar(content.title, width: context.width, height: barHeight), in: CGRect(x: 0, y: y + height, width: context.width, height: barHeight))
      for (column, image) in content.images.enumerated() {
        context.draw(image, in: CGRect(x: width * column, y: y, width: width - 4, height: height - 4))
      }
    }
    let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])
    try png?.write(to: directory.appending(path: "sheet-\(first / 3 + 1).png"))
  }
}

public enum FilmKit {
  static func selfTest() throws {
    func check(_ condition: Bool, _ message: String) throws { if !condition { throw FilmError("self-test: \(message)") } }
    let chord = try Chord("mod-shift-left")
    try check(chord.modifiers == ["ctrl", "alt", "shift"] && chord.key == "left", "mod is Control-Option")
    try check((try? Chord("mod-a-b")) == nil, "a shortcut has one key")
    let events = "10.0\tvideo\t\n11.0\tbegin\t\n11.2\taction\tmod-r\n13.0\tend\t\n"
    let side = try Side("Avant", movie: URL(fileURLWithPath: "/dev/null"), events: events)
    try check(side.start == 0.5 && side.length == 2.5, "a side runs from half a second before its first step to its end")
    try check(side.caption(at: 0.5) == "Avant" && side.caption(at: 0.8) == "Avant : mod-r", "a caption starts with its action")
    try check((try? Side("Avant", movie: URL(fileURLWithPath: "/dev/null"), events: "10.0\tvideo\t\n")) == nil, "a cut film is refused")
    print("self-test passed")
  }

  public static func main(_ arguments: [String]) throws {
    let rest = Array(arguments.dropFirst())
    switch (arguments.first, rest.count) {
    case ("self-test", 0): try selfTest()
    case ("record", 1): try record(rest[0])
    case ("rate", 0): print(frameRate())
    case ("begin", 0), ("end", 0): try log(arguments[0])
    case ("mark", 1): try log("action", rest[0])
    case ("key", 1):
      let chord = try Chord(rest[0])
      try log("action", rest[0])
      try press(chord)
    case ("scroll", 3):
      guard let notches = Int(rest[0]), let interval = Int(rest[1]), (0...1_000).contains(interval) else {
        throw FilmError("scroll takes a number of notches, and the milliseconds between two")
      }
      try log("action", "\(rest[2])-wheel \(notches)")
      try scroll(notches, every: interval, Chord(rest[2]))
    case ("click", 2), ("doubleclick", 2), ("drag", 4), ("drag", 5):
      let points = rest.prefix(4).compactMap(Double.init).filter { (0...1).contains($0) }
      guard points.count == min(rest.count, 4) else { throw FilmError("points are fractions of the display, from 0 to 1") }
      let chord = try Chord(rest.count == 5 ? rest[4] : "")
      try log("action", (rest.count == 5 ? "\(rest[4])-" : "") + arguments[0])
      try drag(points, chord, clicks: arguments[0] == "doubleclick" ? 2 : 1)
    case ("montage", 3):
      let sides = try zip(["Avant", "Après"], rest).map { label, path in
        let directory = URL(fileURLWithPath: path)
        return try Side(label, movie: directory.appending(path: "film.mov"),
          events: String(contentsOf: directory.appending(path: "events.tsv"), encoding: .utf8))
      }
      let out = URL(fileURLWithPath: rest[2])
      Task {
        do {
          async let movie: Void = montage(sides, to: out.appending(path: "before-after.mp4"))
          try await sheets(sides, in: out)
          try await movie
          exit(0)
        } catch { fail(error) }
      }
      dispatchMain()
    default: throw FilmError("usage: defi-dev film-kit record|rate|mark|key|click|doubleclick|drag|scroll|montage ...; see script/dev.sh film")
    }
  }
}
