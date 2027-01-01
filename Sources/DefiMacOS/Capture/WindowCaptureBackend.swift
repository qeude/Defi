import CoreGraphics
import Darwin
import DefiModel
import Dispatch
import Foundation
import Synchronization

typealias WindowCaptureDirect = @Sendable ([CGWindowID]) -> [CGImage]?
typealias WindowCaptureComposite = @Sendable (CGWindowID, CGRect) -> CGImage?

// Private, read-only and optional: SkyLight's window capture reads the window's
// own buffer in tens of milliseconds where a ScreenCaptureKit screenshot costs
// about a second here. Missing symbols leave ScreenCaptureKit as the only path.
private let windowCaptureDirectRaw: (@Sendable ([CGWindowID]) -> [CGImage]?)? = {
  typealias Capture = @convention(c) (Int32, UnsafeMutablePointer<CGWindowID>, UInt32, UInt32)
    -> Unmanaged<CFArray>?
  guard let connection = SkyLight.mainConnectionID,
    let capture: Capture = SkyLight.symbol("CGSHWCaptureWindowList", "SLSHWCaptureWindowList")
  else { return nil }
  let connectionID = connection()
  return { windowIDs in
    // Only windows WindowServer shows: macOS 27 draws an alert through a separate host
    // window, and capturing the alert's own hidden window blanks it until it redraws.
    var windowIDs = ribbonProxyWindowDescriptions(windowIDs)
      .filter { ($0[kCGWindowIsOnscreen as String] as? Bool) == true }
      .compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
    guard !windowIDs.isEmpty else { return nil }
    // Ignore the global clip shape; bit 15 keeps the parts beyond the display, so a
    // parked window comes whole rather than as its one-point strip.
    // Full backing resolution (no nominal-resolution flag): crisp text on Retina.
    return MotionSignpost.cause("capture") {
      capture(connectionID, &windowIDs, UInt32(windowIDs.count), 1 << 11 | 1 << 15)?
        .takeRetainedValue() as? [CGImage]
    }
  }
}()

// Public CoreGraphics capture, resolved dynamically because newer SDKs mark the symbol
// unavailable. Including the window with the onscreen content below it gives Liquid Glass
// its real backdrop; capturing the window alone flattens it to an opaque grey.
private let windowCaptureCompositeRaw: (@Sendable (CGWindowID, CGRect) -> CGImage?)? = {
  typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  guard let coreGraphics = dlopen(
    "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
    let symbol = dlsym(coreGraphics, "CGWindowListCreateImage")
  else { return nil }
  let capture = unsafeBitCast(symbol, to: Capture.self)
  let listOptions: UInt32 = (1 << 2) | (1 << 3)
  let imageOptions: UInt32 = (1 << 0) | (1 << 3)
  return { windowID, rect in
    guard rect.width >= 1, rect.height >= 1 else { return nil }
    return capture(rect, listOptions, windowID, imageOptions)?.takeRetainedValue()
  }
}()

/// The windows given, front to back, as WindowServer composes them in an area: pixel for pixel what the
/// screen shows without the others. Public CoreGraphics too, and it lights no recording indicator.
private let windowCaptureAreaRaw: (@Sendable ([CGWindowID], CGRect) -> CGImage?)? = {
  typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
  guard let coreGraphics = dlopen(
    "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
    let symbol = dlsym(coreGraphics, "CGWindowListCreateImageFromArray")
  else { return nil }
  let capture = unsafeBitCast(symbol, to: Capture.self)
  let bestResolution: UInt32 = 1 << 3
  return { windowIDs, area in
    // Raw window numbers, not boxed objects.
    var numbers = windowIDs.map { UnsafeRawPointer(bitPattern: Int($0)) }
    guard let list = CFArrayCreate(nil, &numbers, numbers.count, nil) else { return nil }
    return RibbonProxyStore.shared.readUnlessOverviewOpens { capture(area, list, bestResolution)?.takeRetainedValue() }
  }
}()

/// The captures under way. macOS asks the user about direct access to the screen when a process exits during
/// one (macOS 27.3): it no longer finds which app asked for the picture.
final class ScreenReads: Sendable {
  private let stopped = Mutex(false)
  private let running = DispatchGroup()

  var isStopped: Bool { stopped.withLock { $0 } }

  func read<Output>(_ capture: () -> Output?) -> Output? {
    guard enter() else { return nil }
    defer { running.leave() }
    return capture()
  }

  /// The capture ends in its own handler: a quit that waits on the main thread holds up every main actor task.
  @MainActor
  func read<Output>(
    _ capture: (@escaping @Sendable (Output?, (any Error)?) -> Void) -> Void
  ) async throws -> UncheckedSendable<Output> {
    try await withCheckedThrowingContinuation { continuation in
      guard enter() else { return continuation.resume(throwing: CancellationError()) }
      capture { [running] output, error in
        running.leave()
        if let output {
          continuation.resume(returning: UncheckedSendable(value: output))
        } else {
          continuation.resume(throwing: error ?? CancellationError())
        }
      }
    }
  }

  private func enter() -> Bool { stopped.withLock { if !$0 { running.enter() }; return !$0 } }

  func stop() { stopped.withLock { $0 = true } }

  /// False when one is still stalled past the deadline.
  @discardableResult
  func stopAndWait(atMost seconds: TimeInterval) -> Bool {
    stop()
    return running.wait(timeout: .now() + seconds) == .success
  }
}

let screenReads = ScreenReads()

/// Right before the process exits.
public func endScreenReads() { screenReads.stopAndWait(atMost: windowCaptureDeadline * 2) }

/// macOS asks the user to confirm direct access to the screen at the first capture after Screen Recording is
/// granted (macOS 27.3). Reading one point of the desktop under Defi's window asks while the user still knows
/// why; a picture of that window alone asks nothing.
package func askForDirectScreenAccess(below window: CGWindowID) {
  _ = windowCaptureComposite?(window, CGRect(x: 0, y: 0, width: 1, height: 1))
}

/// A capture takes tens of milliseconds; one still running past this has stalled.
let windowCaptureDeadline: TimeInterval = 0.25

let windowCaptureDirect = windowCaptureDirectRaw.map { capture in
  ribbonProxyBoundedCapture(deadline: windowCaptureDeadline) { windows in
    RibbonProxyStore.shared.readUnlessOverviewOpens { capture(windows) }
  }
}

/// Runs on the navigation actor: a busy WindowServer must not hold key intake.
let windowCaptureDirectSpawned = windowCaptureDirectRaw.map { capture in
  ribbonProxyBoundedCapture(deadline: 0.035) { windows in
    RibbonProxyStore.shared.readUnlessOverviewOpens { capture(windows) }
  }
}

let windowCaptureComposite: (@Sendable (CGWindowID, CGRect) -> CGImage?)? = windowCaptureCompositeRaw.map { capture in
  boundedCompositeCapture(deadline: windowCaptureDeadline) { window, area in
    RibbonProxyStore.shared.readUnlessOverviewOpens { capture(window, area) }
  }
}

struct WindowAreaRead: Sendable { let windows: [CGWindowID], area: CGRect }

/// One thread for several areas: each new one opens its own connection to WindowServer.
let windowCaptureAreas = windowCaptureAreaRaw.map { boundedAreaCaptures(deadline: windowCaptureDeadline, $0) }

/// `deadline` is for one area. An area that stalls costs the ones after it, never those already read.
func boundedAreaCaptures(deadline: TimeInterval, reads: ScreenReads = screenReads,
  _ capture: @escaping @Sendable ([CGWindowID], CGRect) -> CGImage?) -> @Sendable ([WindowAreaRead]) -> [CGImage?] {
  let bounded = boundedCapture(deadline: { deadline * Double($0.reads.count) }, reads: reads) { (batch: WindowAreaBatch) -> Void? in
    for (index, read) in batch.reads.enumerated() where !read.windows.isEmpty && !reads.isStopped {
      let image = capture(read.windows, read.area)
      batch.images.withLock { $0[index] = image }
    }
    return ()
  }
  return { reads in
    let batch = WindowAreaBatch(reads)
    if !reads.isEmpty { _ = bounded(batch) }
    return batch.images.withLock { $0 }
  }
}

private final class WindowAreaBatch: Sendable {
  let reads: [WindowAreaRead]
  let images: Mutex<[CGImage?]>

  init(_ reads: [WindowAreaRead]) {
    self.reads = reads
    images = Mutex(.init(repeating: nil, count: reads.count))
  }
}

let windowCaptureArea: (@Sendable ([CGWindowID], CGRect) -> CGImage?)? = windowCaptureAreas.map { capture in
  { @Sendable (windowIDs: [CGWindowID], area: CGRect) -> CGImage? in capture([WindowAreaRead(windows: windowIDs, area: area)])[0] }
}

private func boundedCompositeCapture(
  deadline: TimeInterval,
  _ capture: @escaping @Sendable (CGWindowID, CGRect) -> CGImage?
) -> @Sendable (CGWindowID, CGRect) -> CGImage? {
  let bounded = boundedCapture(deadline: { _ in deadline }) { (input: (CGWindowID, CGRect)) in
    capture(input.0, input.1)
  }
  return { number, rect in bounded((number, rect)) }
}

/// macOS can hold the WindowServer capture for minutes (it waits on the screen capture
/// service, e.g. after a cold boot). Callers run on Swift concurrency and dispatch worker
/// threads; blocked there, they starved the threads IPC and window discovery run on.
/// Each call runs on its own thread and is abandoned (nil) past `deadline`; while an
/// abandoned call is still running, every call returns nil at once, so callers fall back.
func ribbonProxyBoundedCapture(deadline: TimeInterval, reads: ScreenReads = screenReads,
  _ capture: @escaping @Sendable ([CGWindowID]) -> [CGImage]?) -> @Sendable ([CGWindowID]) -> [CGImage]? {
  let bounded = boundedCapture(deadline: { _ in deadline }, reads: reads) { (windowIDs: [CGWindowID]) in capture(windowIDs) }
  return { windowIDs in bounded(windowIDs) }
}

private func boundedCapture<Input: Sendable, Output: Sendable>(
  deadline: @escaping @Sendable (Input) -> TimeInterval, reads: ScreenReads = screenReads,
  _ capture: @escaping @Sendable (Input) -> Output?
) -> @Sendable (Input) -> Output? {
  let stalled = Mutex(0)
  return { input in
    guard stalled.withLock({ $0 == 0 }) else { return nil }
    let call = Mutex<(finished: Bool, abandoned: Bool, output: Output?)>((false, false, nil))
    let done = DispatchSemaphore(value: 0)
    // A plain thread, not a worker: a stalled one never counts against any pool.
    let thread = Thread {
      let output = reads.read { capture(input) }
      let abandoned = call.withLock { state in
        state.finished = true
        state.output = output
        return state.abandoned
      }
      if abandoned {
        stalled.withLock { $0 -= 1 }
        ribbonProxyLogger.notice("capture-recovered")
      }
      done.signal()
    }
    thread.qualityOfService = .userInitiated
    thread.start()
    guard done.wait(timeout: .now() + deadline(input)) == .timedOut else { return call.withLock { $0.output } }
    // The count rises under the call's lock, so its late completion can only lower it after.
    return call.withLock { state in
      guard !state.finished else { return state.output }
      state.abandoned = true
      stalled.withLock { $0 += 1 }
      ribbonProxyLogger.error("capture-stalled")
      return nil
    }
  }
}

package func ribbonProxyWindowDescriptions(_ numbers: [CGWindowID]) -> [NSDictionary] {
  cgWindowDescriptions(numbers) ?? []
}

func ribbonProxyNativeFrames(_ ids: Set<WindowID>) -> [WindowID: Rect] {
  var result: [WindowID: Rect] = [:]
  for info in ribbonProxyWindowDescriptions(ids.compactMap { CGWindowID(exactly: $0.rawValue) }) {
    guard let id = info.cgWindowNumber, let frame = info.cgWindowRect else { continue }
    result[id] = frame
  }
  return result
}
