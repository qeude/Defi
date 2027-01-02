import CoreGraphics
import Darwin
import DefiModel
import DefiPictureCapture
import Dispatch
import Foundation
import Synchronization

typealias WindowCaptureDirect = @Sendable ([CGWindowID]) -> [CGImage]?
typealias WindowCaptureComposite = @Sendable (CGWindowID, CGRect) -> CGImage?

private let windowListImage: WindowListImage? = windowListImageDirect.map { direct in
  guard let process = PictureProcess.shared else { return direct }
  return { process.picture($0, $1, $2, $3, otherwise: direct) }
}

/// What several pictures make, or nothing once the Overview opens: none starts during its zoom, which waits for the one
/// under way, and a result that misses some of them is worse than none.
func picturesUnlessOverviewOpens<Output>(_ capture: @escaping WindowListImage, store: RibbonProxyStore = .shared,
  _ make: (WindowListImage) -> Output?) -> Output? {
  let isRefused = Atomic(false)
  let output = make { rect, windows, windowID, image in
    let picture: CGImage?? = isRefused.load(ordering: .relaxed) ? nil
      : store.readUnlessOverviewOpens { .some(capture(rect, windows, windowID, image)) }
    if picture == nil { isRefused.store(true, ordering: .relaxed) }
    return picture ?? nil
  }
  return isRefused.load(ordering: .relaxed) ? nil : output
}

private let windowCaptureDirectRaw: (@Sendable ([CGWindowID]) -> [CGImage]?)? = windowListImage.map { capture in
  { @Sendable (windowIDs: [CGWindowID]) -> [CGImage]? in
    // Only windows WindowServer shows: macOS 27 draws an alert through a separate host
    // window, and capturing the alert's own hidden window blanks it until it redraws.
    let shown = onMainThread { ribbonProxyWindowDescriptions(windowIDs).filter(\.cgWindowIsOnscreen).compactMap(\.cgWindowID) }
    guard !shown.isEmpty else { return nil }
    return MotionSignpost.cause("capture") {
      picturesUnlessOverviewOpens(capture) { capture in
        // Without a rect, a parked window comes whole rather than as its one-point strip.
        shown.compactMap { capture(.null, .optionIncludingWindow, $0, [.boundsIgnoreFraming, .bestResolution]) }
      }
    }
  }
}

/// SkyLight holds a lock while the main thread's last screen update is under way: see docs/internals/runtime-isolation.md.
/// Never from the navigation actor, which must not wait for the main thread.
func onMainThread<Output: Sendable>(_ read: @Sendable () -> Output) -> Output {
  Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
}

/// Where WindowServer shows a window, nil while it does not.
let windowShownFrame: @Sendable (CGWindowID) -> Rect? = boundedCapture(deadline: { _ in windowCaptureDeadline }) { number in
  onMainThread { ribbonProxyWindowDescriptions([number]).first { $0.cgWindowIsOnscreen }?.cgWindowRect }
}

// Including the window with the onscreen content below it gives Liquid Glass
// its real backdrop; capturing the window alone flattens it to an opaque grey.
private let windowCaptureCompositeRaw: (@Sendable (CGWindowID, CGRect) -> CGImage?)? = windowListImage.map { capture in
  { @Sendable (windowID: CGWindowID, rect: CGRect) -> CGImage? in
    guard rect.width >= 1, rect.height >= 1 else { return nil }
    return capture(rect, [.optionOnScreenBelowWindow, .optionIncludingWindow], windowID, [.boundsIgnoreFraming, .bestResolution])
  }
}

/// A reader for the areas of one batch, which reads a window they share once. Lights no recording indicator.
private let windowCaptureAreaReader: (@Sendable () -> (WindowAreaRead) -> CGImage?)? = windowListImage.map { capture in
  { @Sendable () -> (WindowAreaRead) -> CGImage? in
    var known: [CGRect: [CGWindowID: CGImage]] = [:]
    return { read in
      picturesUnlessOverviewOpens(capture) { capture in
        windowAreaPicture(read, window: { windowID in
          if let picture = known[read.area]?[windowID] { return picture }
          let picture = capture(read.area, .optionIncludingWindow, windowID, .bestResolution)
          known[read.area, default: [:]][windowID] = picture
          return picture
        }, from: { capture(read.area, [.optionOnScreenBelowWindow, .optionIncludingWindow], $0, .bestResolution) })
      }
    }
  }
}

/// What the screen shows in an area without the rest, shadows included, within 4 levels out of 255 of what
/// WindowServer composes itself.
func windowAreaPicture(_ read: WindowAreaRead, window: (CGWindowID) -> CGImage?, from: (CGWindowID) -> CGImage?) -> CGImage? {
  var desktop: CGImage?
  switch read.desktop {
  case .picture(let picture): desktop = picture
  case .from(let windowID):
    desktop = from(windowID)
    // Windows over nothing are no picture of the screen. One that just closed is only left out.
    if desktop == nil { return nil }
  case nil: break
  }
  guard !read.windows.isEmpty else { return desktop }
  var pictures: [CGWindowID: CGImage] = [:]
  for windowID in Set(read.windows) { pictures[windowID] = window(windowID) }
  let layers = (read.windows.map { pictures[$0] } + [desktop]).compactMap { $0 }
  guard let first = layers.first, layers.count > 1 else { return layers.first }
  let bounds = CGRect(x: 0, y: 0, width: first.width, height: first.height)
  let context = CGContext(data: nil, width: first.width, height: first.height, bitsPerComponent: 8, bytesPerRow: 0,
    space: first.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
  for layer in layers.reversed() { context?.draw(layer, in: bounds) }
  return context?.makeImage()
}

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

let windowCaptureDirect = windowCaptureDirectRaw.map {
  ribbonProxyBoundedCapture(deadline: windowCaptureDeadline, $0)
}

/// Runs on the navigation actor: a busy WindowServer must not hold key intake.
let windowCaptureDirectSpawned = windowCaptureDirectRaw.map {
  ribbonProxyBoundedCapture(deadline: 0.035, $0)
}

let windowCaptureComposite: (@Sendable (CGWindowID, CGRect) -> CGImage?)? = windowCaptureCompositeRaw.map { capture in
  boundedCompositeCapture(deadline: windowCaptureDeadline) { window, area in
    RibbonProxyStore.shared.readUnlessOverviewOpens { capture(window, area) }
  }
}

struct WindowAreaRead: @unchecked Sendable {
  enum Desktop {
    case picture(CGImage)
    /// That window, the frontmost of the desktop, and all under it.
    case from(CGWindowID)
  }
  /// Front to back; one named twice is read once and drawn twice.
  var windows: [CGWindowID] = []
  let area: CGRect
  var desktop: Desktop?

  /// About 16 ms each: WindowServer serves them one at a time.
  var captures: Int {
    let readsDesktop = if case .from = desktop { true } else { false }
    return Set(windows).count + (readsDesktop ? 1 : 0)
  }
  var isEmpty: Bool { windows.isEmpty && desktop == nil }
}

/// One thread for several areas: each new one opens its own connection to WindowServer.
let windowCaptureAreas = windowCaptureAreaReader.map { boundedAreaCaptures(deadline: windowCaptureDeadline, $0) }

/// `deadline` is for one window of an area. An area that stalls costs the ones after it, never those already read.
func boundedAreaCaptures(deadline: TimeInterval, reads: ScreenReads = screenReads,
  _ reader: @escaping @Sendable () -> (WindowAreaRead) -> CGImage?) -> @Sendable ([WindowAreaRead]) -> [CGImage?] {
  let bounded = boundedCapture(
    deadline: { deadline * Double($0.reads.reduce(0) { $0 + max($1.captures, 1) }) }, reads: reads
  ) { (batch: WindowAreaBatch) -> Void? in
    let capture = reader()
    for (index, read) in batch.reads.enumerated() where !read.isEmpty && !reads.isStopped {
      let image = capture(read)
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
