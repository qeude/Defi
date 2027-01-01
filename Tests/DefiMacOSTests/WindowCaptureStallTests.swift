import CoreGraphics
import Dispatch
import Foundation
import Synchronization
import Testing
@testable import DefiMacOS
import DefiRuntime
import DefiModel
import DefiPictureCapture
@testable import DefiUI

struct WindowCaptureStallTests {
  /// macOS can hold the WindowServer capture for minutes. Blocked on worker threads, such
  /// captures starved the threads that answer IPC and read windows.
  @Test func `Captures that never return leave status and window reads answering`() async {
    let release = DispatchSemaphore(value: 0), calls = Mutex(0), stalling = Mutex(true)
    let stalls = 4 * ProcessInfo.processInfo.activeProcessorCount
    let capture = ribbonProxyBoundedCapture(deadline: 0.1) { _ in
      calls.withLock { $0 += 1 }
      if stalling.withLock({ $0 }) { release.wait() }
      return []
    }
    // As many at once as a landing, a window opening and the desktop refresh can start.
    let callers = (0..<stalls).map { id in
      Task.detached(priority: .userInitiated) { capture([CGWindowID(id)]) }
    }
    for caller in callers { #expect(await caller.value == nil) }
    #expect(capture([99]) == nil)
    let started = calls.withLock { $0 }
    #expect(started < stalls, "No capture starts while one is stalled")

    // `status` goes through a dispatch worker to the navigation queue; window reads use
    // dispatch workers, and the ribbon refresh uses Swift tasks.
    #expect(statusAnswers(within: 2), "IPC requests time out after two seconds")
    let task = Task.detached(priority: .userInitiated) { true }
    #expect(await task.value)

    stalling.withLock { $0 = false }
    for _ in 0..<started { release.signal() }
    var resumed: [CGImage]?
    for _ in 0..<100 where resumed == nil {
      // real-time: real capture workers resume on their own queues
      try? await Task.sleep(for: .milliseconds(20))
      resumed = capture([100])
    }
    #expect(resumed == [], "Captures resume once the stalled ones return")
  }

  /// macOS asks the user about direct access to the screen when a process exits during a capture.
  @Test func `Quitting waits for a window capture its caller gave up on, and starts no other`() {
    let reads = ScreenReads(), calls = Mutex(0)
    let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let capture = ribbonProxyBoundedCapture(deadline: 0.01, reads: reads) { _ in
      calls.withLock { $0 += 1 }
      started.signal()
      release.wait()
      return []
    }
    #expect(capture([1]) == nil)
    started.wait()
    #expect(!reads.stopAndWait(atMost: 0), "The process would exit during the capture")
    release.signal()
    #expect(reads.stopAndWait(atMost: 5))
    let other = ribbonProxyBoundedCapture(deadline: 5, reads: reads) { _ in
      calls.withLock { $0 += 1 }
      return []
    }
    #expect(other([2]) == nil)
    #expect(calls.withLock { $0 } == 1)
  }

  /// Quit in the app menu waits on the main thread.
  @MainActor @Test func `Quitting waits for a ScreenCaptureKit capture, and starts no other`() async throws {
    let reads = ScreenReads(), handler = Mutex<(@Sendable (Int?, (any Error)?) -> Void)?>(nil)
    let capture = Task { try await reads.read { end in handler.withLock { $0 = end } }.value }
    while handler.withLock({ $0 == nil }) { await Task.yield() }
    #expect(!reads.stopAndWait(atMost: 0), "The process would exit during the capture")
    DispatchQueue.global().async { handler.withLock { $0 }?(7, nil) }
    #expect(reads.stopAndWait(atMost: 5))
    #expect(try await capture.value == 7)
    await #expect(throws: CancellationError.self) {
      _ = try await reads.read { (_: @escaping @Sendable (Int?, (any Error)?) -> Void) in
        Issue.record("Started while quitting")
      }
    }
  }

  @Test func `An area that stalls leaves those read before it`() throws {
    let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    let image = try #require(context?.makeImage()), release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let capture = boundedAreaCaptures(deadline: 0.1) {
      { read in
        if read.windows == [2] { release.wait() }
        return image
      }
    }
    let images = capture([1, 2, 3].map { WindowAreaRead(windows: [$0], area: .zero) })
    #expect(images.map { $0 != nil } == [true, false, false])
  }

  /// WindowServer never frees 16 KB of a picture made from several windows.
  @Test func `Windows are read one by one, each once, and stacked over the desktop`() throws {
    let clear = try #require(pixel(0, alpha: 0)), white = try #require(pixel(1)), black = try #require(pixel(0))
    let shade = try #require(pixel(0, alpha: 0.5))
    func picture(_ windows: [CGWindowID], over desktop: WindowAreaRead.Desktop?) throws -> (read: [CGWindowID], level: UInt8) {
      var read: [CGWindowID] = []
      let image = windowAreaPicture(WindowAreaRead(windows: windows, area: .zero, desktop: desktop),
        window: { read.append($0); return [1: clear, 2: shade, 3: black][$0] }, from: { _ in white })
      let bytes = try #require(image?.dataProvider?.data as Data?)
      return (read.sorted(), bytes[1])
    }
    #expect(try picture([], over: .from(9)) == ([], 255))
    let once = try picture([1, 2], over: .picture(white))
    #expect(once.read == [1, 2] && (120...135).contains(once.level))
    let twice = try picture([2, 2], over: .from(9))
    #expect(twice.read == [2] && (60...68).contains(twice.level))
    #expect(try picture([3, 2], over: .from(9)).level == 0)
    #expect(windowAreaPicture(WindowAreaRead(windows: [3], area: .zero, desktop: .from(9)), window: { _ in black }, from: { _ in nil }) == nil,
      "A desktop that could not be read")
  }

  @Test func `Defi captures by itself when the picture process cannot be reached`() throws {
    let image = try #require(pixel(1)), process = PictureProcess(serviceName: "com.qeude.defi.absent")
    #expect(process.picture(.zero, [], 1, [], otherwise: { _, _, _, _ in image }) === image)
  }

  @Test func `A picture from the other process keeps its pixels, transparency and colours`() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    // 3 points wide: the rows of a surface are longer than the picture.
    let context = try #require(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 12, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
    for (x, alpha) in [0.0, 0.5, 1].enumerated() {
      context.setFillColor(red: 0.9, green: 0.4, blue: 0.1, alpha: alpha)
      context.fill(CGRect(x: x, y: 0, width: 1, height: 1))
    }
    let sent = try #require(context.makeImage()), (surface, profile) = try #require(pictureSurface(sent))
    let received = try #require(CGColorSpace(iccData: profile as CFData).flatMap { pictureImage(surface, $0) })
    #expect(received.colorSpace?.copyICCData() == space.copyICCData())
    let wanted = try #require(sent.dataProvider?.data as Data?), bytes = try #require(received.dataProvider?.data as Data?)
    for row in 0..<2 {
      #expect(bytes[row * received.bytesPerRow..<row * received.bytesPerRow + 12] == wanted[row * 12..<row * 12 + 12])
    }
    #expect(sent.copy(colorSpace: CGColorSpaceCreateDeviceRGB()).flatMap(pictureSurface) != nil, "A colour space without a profile")
  }

  @Test(arguments: [(999, 60, false), (1000, 60, true), (5000, 14, false)])
  func `The picture process is replaced once worn, never sooner than launchd restarts it`(made: Int, seconds: Int, isWorn: Bool) {
    #expect(pictureProcessIsWorn(made: made, age: .seconds(seconds)) == isWorn)
  }
}

private func pixel(_ gray: CGFloat, alpha: CGFloat = 1) -> CGImage? {
  let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  context?.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: alpha))
  context?.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
  return context?.makeImage()
}

private func statusAnswers(within seconds: Double) -> Bool {
  let answered = DispatchSemaphore(value: 0)
  DispatchQueue.global(qos: .userInitiated).async {
    NavigationActor.shared.queue.sync {}
    answered.signal()
  }
  return answered.wait(timeout: .now() + seconds) == .success
}
