import AppKit
import CoreMedia
import CoreVideo
import DefiConfig
import DefiCore
import DefiModel
import OSLog
import QuartzCore
import ScreenCaptureKit
import Synchronization
import VideoToolbox

@inline(__always)
func withoutCAAnimation<T>(_ body: () throws -> T) rethrows -> T {
  CATransaction.begin()
  CATransaction.setDisableActions(true)
  defer { CATransaction.commit() }
  return try body()
}


struct RibbonProxyWindow {
  let id: WindowID
  let appID: String
  let processID: Int32
  var from: Rect
  var to: Rect
  /// Just opened: it grows in its slot while its app draws it there under the overlay.
  var appears = false
  /// The size macOS gave a window just opened: it waits, unseen, for its app to draw it at another one.
  var placed: CGSize? = nil
  /// Drawn by Defi (a native fullscreen placeholder): never captured, no native window to land.
  var card: NativeFullscreenPlaceholderCard? = nil
  /// In a pinned column: drawn above the strip scrolling beneath it.
  var pinned = false
  /// That column stands on the right: a wide one at the left edge puts its neighbor past the middle.
  var pinnedRight = false
  /// Just pinned or unpinned: it presses into place, and leans this many points.
  var dockingLean: CGFloat? = nil
  /// A scratchpad sliding in or out: above the strip, as its native windows are.
  var floats = false
  /// A tab sent behind the shown one: under every other window until the overlay lifts.
  var tucked = false
  /// Visible window Defi does not manage, drawn still on the overlay.
  var unmanaged = false
}

/// The managed window each candidate hangs from, through its chain of parents: macOS 27
/// attaches an alert's window to a hidden host window, itself the sheet of the managed one.
func ribbonProxyAttachedOwners(
  _ candidates: [WindowID], managed: Set<WindowID>, parents: ([UInt32]) -> [UInt32: UInt32]
) -> [WindowID: WindowID] {
  var owners: [WindowID: WindowID] = [:]
  var pending = Dictionary(candidates.compactMap { id in UInt32(exactly: id.rawValue).map { (id, $0) } },
    uniquingKeysWith: { first, _ in first })
  for _ in 0..<4 where !pending.isEmpty {
    let found = parents(Array(Set(pending.values)))
    var next: [WindowID: UInt32] = [:]
    for (id, current) in pending {
      guard let parent = found[current] else { continue }
      if managed.contains(WindowID(rawValue: UInt64(parent))) {
        owners[id] = WindowID(rawValue: UInt64(parent))
      } else {
        next[id] = parent
      }
    }
    pending = next
  }
  return owners
}

/// Where a window attached to a moving one travels: centred on it and at the same depth
/// below its top, as macOS keeps a sheet.
func ribbonProxyAttachedPath(_ native: Rect, ownerNative: Rect, ownerFrom: Rect, ownerTo: Rect)
  -> (from: Rect, to: Rect)
{
  func place(_ owner: Rect) -> Rect {
    Rect(x: owner.x + owner.width / 2 + (native.x + native.width / 2 - ownerNative.x - ownerNative.width / 2)
      - native.width / 2,
      y: owner.y + native.y - ownerNative.y, width: native.width, height: native.height)
  }
  return (place(ownerFrom), place(ownerTo))
}

/// Pictures stay valid only for the native size they were captured at.
package func ribbonProxyPictureMatches(captured: CGSize, native: Rect) -> Bool {
  abs(captured.width - native.width) < 3 && abs(captured.height - native.height) < 3
}

/// Beyond this age the app may have redrawn: the picture no longer shows its window.
let ribbonProxyPictureFreshness: TimeInterval = 3.0
/// A display's wallpaper capture older than this is retaken while the user is active.
let ribbonProxyBackgroundMaxAge: TimeInterval = 60

/// A held screen shows pictures in place of live windows that do not move: only a
/// sharp picture at the window's size looks the same. An old one is recaptured at once.
func ribbonProxyPictureShowsWindow(captured: CGSize, reduced: Bool, native: Rect) -> Bool {
  !reduced && ribbonProxyPictureMatches(captured: captured, native: native)
}

/// The overlay may lift once every visible native window sits on its target.
func ribbonProxyLanded(native: [WindowID: Rect], targets: [WindowID: Rect]) -> Bool {
  targets.allSatisfy { id, target in
    // Closed: nothing left to land, and its picture must not linger.
    guard let frame = native[id] else { return true }
    // Apps may snap their vertical extent (Ghostty sits 4 px lower on its cell grid);
    // the horizontal placement is what the ribbon controls exactly.
    return abs(frame.x - target.x) < 3 && abs(frame.width - target.width) < 3
      && abs(frame.y - target.y) < 12 && abs(frame.height - target.height) < 12
  }
}

/// Every visible native window is at its target position and has applied any requested size change
/// (even if clamped to its own min/max, e.g. Safari's 504 pt minimum width). A window still at its
/// pre-motion size while a resize is pending keeps waiting so slow apps do not land early and pop.
func ribbonProxyPositioned(native: [WindowID: Rect], targets: [WindowID: Rect],
  starts: [WindowID: Rect] = [:]) -> Bool {
  targets.allSatisfy { id, target in
    guard let frame = native[id] else { return true }
    guard abs(frame.x - target.x) < 3 && abs(frame.y - target.y) < 12 else { return false }
    guard let start = starts[id] else { return true }
    let wantsWidth = abs(target.width - start.width) >= 2
    let wantsHeight = abs(target.height - start.height) >= 2
    if wantsWidth, abs(frame.width - target.width) >= 3, abs(frame.width - start.width) < 2 {
      return false
    }
    if wantsHeight, abs(frame.height - target.height) >= 12, abs(frame.height - start.height) < 2 {
      return false
    }
    return true
  }
}

/// The native targets a landing waits for. A target showing at most a sliver (an
/// offscreen column's anchor) is out of view like a leaving window, and macOS may keep
/// it a title bar higher than asked.
func ribbonProxyLandingTargets(_ targets: [WindowID: Rect], area: Rect) -> [WindowID: Rect] {
  targets.filter { windowProxyVisibleOverlap($0.value, area) > 2 }
}

/// A window leaving view, landing at most a sliver like the targets a landing skips: the
/// overlay waits until it is gone.
func ribbonProxyLeaves(from: Rect, to: Rect, area: Rect) -> Bool {
  from.ribbonIntersects(area) && windowProxyVisibleOverlap(to, area) <= 2
}

/// How an app adjusted a window Defi asked for at a target of `size` (its own clamp,
/// cell grid or minimum size): learned at each landing.
struct RibbonProxySettle: Sendable, Equatable {
  let size: CGSize
  let delta: Rect

  /// The adjustment, if small, between where a window was asked to go and where it went.
  init?(target: Rect, native: Rect) {
    let delta = Rect(x: native.x - target.x, y: native.y - target.y,
      width: native.width - target.width, height: native.height - target.height)
    guard [delta.x, delta.y, delta.width, delta.height].allSatisfy({ abs($0) < 40 }),
      [delta.x, delta.y, delta.width, delta.height].contains(where: { abs($0) >= 0.5 }) else { return nil }
    size = CGSize(width: target.width, height: target.height)
    self.delta = delta
  }

  /// A reflow rounding a column a point narrower keeps the app's placement.
  func matches(_ target: Rect) -> Bool {
    abs(target.width - size.width) < 3 && abs(target.height - size.height) < 3
  }

  /// Position always shifts; the size change only applies to the learned size.
  func apply(to frame: Rect) -> Rect {
    let sized = matches(frame)
    return Rect(x: frame.x + delta.x, y: frame.y + delta.y,
      width: frame.width + (sized ? delta.width : 0), height: frame.height + (sized ? delta.height : 0))
  }
}

/// Whether a layer frame shows more than a sliver: parked windows keep a 1-point strip
/// at the screen edge, which must not count as being on screen.
func ribbonProxyShows(_ frame: CGRect, in bounds: CGRect) -> Bool {
  let visible = frame.intersection(bounds)
  return visible.width > 4 && visible.height > 4
}

/// The desktop hides the sliver and shadow of a parked window (`ParkingCoverManager`): a layer frame
/// that shows only them moves out of reach.
func ribbonProxyClearOfEdge(_ frame: CGRect, in bounds: CGRect) -> CGRect {
  let visible = frame.intersection(bounds)
  guard !visible.isEmpty, min(visible.width, visible.height) <= 1.5 else { return frame }
  guard visible.width <= visible.height else { return frame.offsetBy(dx: 0, dy: frame.midY < bounds.midY ? -parkingCoverWidth : parkingCoverWidth) }
  return frame.offsetBy(dx: frame.midX < bounds.midX ? -parkingCoverWidth : parkingCoverWidth, dy: 0)
}

/// A window the layout keeps parked (another workspace's) moves with a released gesture's
/// stack, not to its parking slot: retargeted there, it crossed the screen.
func ribbonProxySettlesWithStack(_ from: CGRect, _ to: CGRect, in bounds: CGRect) -> Bool {
  from == to && !ribbonProxyShows(to, in: bounds)
}

func ribbonProxyDistance(_ frame: Rect, _ area: Rect) -> Double {
  let gap = max(area.x - frame.x - frame.width, frame.x - area.x - area.width, 0)
  guard gap == 0 else { return gap }
  // A parked window's sliver, or a window above or below, is not in view: as far as another
  // workspace's. Counted in view, every landing recaptured it and the cap reduced it again.
  let visibleHeight = min(frame.y + frame.height, area.y + area.height) - max(frame.y, area.y)
  let visibleWidth = min(frame.x + frame.width, area.x + area.width) - max(frame.x, area.x)
  if visibleHeight <= 4 { return 100_000 }
  // Touching the edge without entering: the next column.
  if visibleWidth <= 0 { return 1 }
  return visibleWidth <= 4 ? 100_000 : 0
}


package struct RibbonProxyScreen: Sendable {
  package let displayID: CGDirectDisplayID
  // Top-left global coordinates, matching Accessibility and CGWindowList.
  package let frame: Rect
  package let visibleFrame: Rect
  package let scale: Double
  package let refreshRate: Double
  package let cornerRadius: Double

  package var frameInterval: CFTimeInterval { 1 / max(refreshRate, 1) }

  /// The overlay's surface: the whole screen below the menu bar. No window goes under the
  /// menu bar, and a surface there turned the transparent menu bar opaque.
  package var overlayArea: Rect {
    let top = max(visibleFrame.y, frame.y)
    return Rect(x: frame.x, y: top, width: frame.width, height: frame.y + frame.height - top)
  }

  package init(displayID: CGDirectDisplayID, frame: Rect, visibleFrame: Rect, scale: Double,
    refreshRate: Double = 60, cornerRadius: Double = 0) {
    self.displayID = displayID
    self.cornerRadius = cornerRadius
    self.frame = frame
    self.visibleFrame = visibleFrame
    self.scale = scale
    self.refreshRate = refreshRate
  }
}

/// Asks for the display's own refresh, with ProMotion's 80 Hz floor where the display goes that
/// high: without a preference the compositor may settle for 60 Hz.
package func ribbonProxyFrameRateRange(_ refreshRate: Double) -> CAFrameRateRange {
  let rate = Float(max(refreshRate, 1))
  return CAFrameRateRange(minimum: min(80, rate), maximum: rate, preferred: rate)
}

/// The frame rate for a panel animation on `screen`.
@MainActor
package func displayFrameRateRange(_ screen: NSScreen?) -> CAFrameRateRange {
  ribbonProxyFrameRateRange(Double(screen?.maximumFramesPerSecond ?? 120))
}

/// The key on each overlay root holding its display's refresh rate, which every animation under
/// it asks for.
let ribbonProxyRefreshRateKey = "defiRefreshRate"

/// The frame rate for an animation on `layer`, from the display its overlay is on.
func ribbonProxyFrameRateRange(for layer: CALayer) -> CAFrameRateRange {
  // Stops at the overlay root: the layers above it are AppKit's, off this thread.
  var current: CALayer? = layer
  while let next = current {
    if let rate = next.value(forKey: ribbonProxyRefreshRateKey) as? Double { return ribbonProxyFrameRateRange(rate) }
    current = next.superlayer
  }
  return ribbonProxyFrameRateRange(120)
}

package struct RibbonProxyRefresh: Sendable {
  package let id: WindowID
  package let appID: String
  package let processID: Int32
  package let frame: Rect
  // Distance from the viewport along the ribbon; 0 means visible.
  package let distance: Double
  /// A sheet or child window riding a managed window: its backdrop moves with it.
  package var attached = false

  package init(id: WindowID, appID: String, processID: Int32, frame: Rect, distance: Double) {
    self.id = id
    self.appID = appID
    self.processID = processID
    self.frame = frame
    self.distance = distance
  }
}

/// An app that quits at once has its window drawn 8 to 60 ms after it left, so it still leaves with the
/// motion; one that says so 100 ms late, 118 ms or more (macOS 27.3).
let ribbonProxyLeftGrace: TimeInterval = 0.08

/// Screen and motion state shared between the main thread and the navigation
/// presenter, so a navigation never waits for the main thread.
final package class RibbonProxyStore: @unchecked Sendable {
  var pictures = WindowCaptureStore.shared
  package static let shared = RibbonProxyStore()
  private let lock = NSLock()
  private var screens: [RibbonProxyScreen] = []
  private var authorized = false
  private var reducesMotion = false
  private var motionTokens: [CGDirectDisplayID: UInt64] = [:]
  /// The presentation currently on each display; older landing checks stop reporting.
  func currentMotion(_ display: CGDirectDisplayID) -> UInt64 { locked { motionTokens[display] ?? 0 } }
  func setCurrentMotion(_ token: UInt64, _ display: CGDirectDisplayID) { locked { motionTokens[display] = token } }
  var reduceMotion: Bool {
    get { locked { reducesMotion } }
    set { locked { reducesMotion = newValue } }
  }
  private var springConfig = AnimationConfig()
  /// The configured overlay spring, read by every proxy motion.
  package var spring: AnimationConfig {
    get { locked { springConfig } }
    set { locked { springConfig = newValue } }
  }
  private var movingDisplays: Set<CGDirectDisplayID> = []
  private var zoomingOverviews: Set<MonitorID> = []
  private var movingOverviews: Set<MonitorID> = []
  private var onScreenCache: [RibbonProxyOnScreenWindow] = []
  private var settles: [WindowID: RibbonProxySettle] = [:]
  var settled: [WindowID: RibbonProxySettle] { locked { settles } }
  func retainSettles(_ ids: Set<WindowID>) { locked { settles = settles.filter { ids.contains($0.key) } } }
  func learnSettles(targets: [WindowID: Rect], native: [WindowID: Rect]) {
    locked {
      for (id, target) in targets {
        guard let frame = native[id] else { continue }
        settles[id] = RibbonProxySettle(target: target, native: frame)
      }
    }
  }
  /// The WindowServer list can stall for tens of milliseconds while it is busy, so
  /// navigation reads the last one, refreshed after each landing and every second.
  var onScreen: [RibbonProxyOnScreenWindow] {
    get { locked { onScreenCache } }
    set { locked { onScreenCache = newValue } }
  }
  private var leftAt: [WindowID: TimeInterval] = [:]
  func noteLeft(_ windowID: WindowID, at time: TimeInterval, managed: Set<WindowID>) {
    locked { leftAt = leftAt.filter { managed.contains($0.key) }.merging([windowID: time]) { first, _ in first } }
  }
  func noteReturned(_ windowID: WindowID) { locked { leftAt[windowID] = nil } }
  /// Windows gone from the screen long enough to see the desktop in their place, though their app
  /// has not said so: a motion that drew them would bring them back.
  func leftWindowIDs(
    after grace: TimeInterval = ribbonProxyLeftGrace, now: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> Set<WindowID> {
    locked { Set(leftAt.filter { now - $0.value >= grace }.keys) }
  }
  /// Captures load the WindowServer, which also composites the motion: none run while
  /// any display moves.
  package var isMoving: Bool { locked { movingLocked } }
  func covers(_ displayID: CGDirectDisplayID) -> Bool { locked { movingDisplays.contains(displayID) } }
  private var movingLocked: Bool { !movingDisplays.isEmpty || !zoomingOverviews.isEmpty || !movingOverviews.isEmpty }
  private var stillWaiters: [@Sendable () -> Void] = []
  /// Returns once nothing moves, woken by the change itself rather than a poll.
  package func untilStill() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let still = locked {
        guard movingLocked else { return true }
        stillWaiters.append { continuation.resume() }
        return false
      }
      if still { continuation.resume() }
    }
  }
  /// Called when the last motion of any display or Overview ends.
  var onStill: (@Sendable () -> Void)? { get { locked { stillHandler } } set { locked { stillHandler = newValue } } }
  private var stillHandler: (@Sendable () -> Void)?
  private func change(_ body: () -> Void) {
    let waiters: [@Sendable () -> Void] = locked {
      let wasMoving = movingLocked
      body()
      guard !movingLocked else { return [] }
      defer { stillWaiters.removeAll() }
      return stillWaiters + (wasMoving ? [stillHandler].compactMap { $0 } : [])
    }
    for waiter in waiters { waiter() }
  }
  func setMoving(_ moving: Bool, _ display: CGDirectDisplayID) {
    change { if moving { movingDisplays.insert(display) } else { movingDisplays.remove(display) } }
  }
  /// The Overview's opening zoom is a motion too, kept apart so neither clears the other.
  package func setOverviewZooming(_ zooming: Bool, _ monitorID: MonitorID) {
    change { if zooming { zoomingOverviews.insert(monitorID) } else { zoomingOverviews.remove(monitorID) } }
    if zooming { _ = serverReads.wait(timeout: .now() + 0.05) }
  }
  /// Captures and window reads off the main thread. One that starts as the Overview is ordered in waits for the main thread's
  /// transaction, which waits for it: both froze for half a second, until WindowServer gave up (macOS 27.3). So none starts
  /// during the zoom, and the zoom first lets those under way end.
  func readUnlessOverviewOpens<Output>(_ read: () -> Output?) -> Output? {
    guard locked({ if zoomingOverviews.isEmpty { serverReads.enter() }; return zoomingOverviews.isEmpty }) else { return nil }
    defer { serverReads.leave() }
    return read()
  }
  private let serverReads = DispatchGroup()
  package func setOverviewMoving(_ moving: Bool, _ monitorID: MonitorID) {
    change { if moving { movingOverviews.insert(monitorID) } else { movingOverviews.remove(monitorID) } }
  }

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock(); defer { lock.unlock() }
    return body()
  }

  func screen(containing area: Rect) -> RibbonProxyScreen? {
    let x = area.x + area.width / 2, y = area.y + area.height / 2
    return locked {
      screens.first {
        x >= $0.frame.x && x < $0.frame.x + $0.frame.width
          && y >= $0.frame.y && y < $0.frame.y + $0.frame.height
      }
    }
  }
  var isAuthorized: Bool { locked { authorized } }
  var allScreens: [RibbonProxyScreen] { locked { screens } }
  func update(screens: [RibbonProxyScreen], authorized: Bool) {
    let ids = Set(screens.map(\.displayID))
    change {
      self.screens = screens; self.authorized = authorized
      movingDisplays.formIntersection(ids)
    }
    pictures.retainBackgrounds(ids)
    pictures.fit(screens)
  }
}

struct RibbonProxyLayers: @unchecked Sendable {
  let root: CALayer
  let backdrop: CALayer
  /// Opaque below the pictures, but for points where the windows show.
  let backing: CALayer
  /// Moves unseen to wake the display before a motion.
  let warmth: CALayer
  let area: Rect
}
