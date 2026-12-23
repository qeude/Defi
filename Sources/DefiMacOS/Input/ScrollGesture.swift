import AppKit
import ApplicationServices
import DefiModel
import Foundation

/// What a scroll gesture asks of the daemon. Travel is in scroll points along the pan's
/// axis, signed like the event: negative reveals what lies right (or below).
public enum ScrollGestureAction: Equatable, Sendable {
  /// A pan started at `location` (global top-left coordinates): sideways along the
  /// strip, or vertical through the workspaces.
  case panBegan(id: UInt64, vertical: Bool, location: CGPoint, timestamp: TimeInterval)
  /// The fingers lifted; `velocity` is the travel per second just before, as Niri tracks it.
  case panEnded(id: UInt64, travel: Double, velocity: Double, timestamp: TimeInterval)
  case focusColumn(Direction, timestamp: TimeInterval)
  case focusWorkspace(Direction, timestamp: TimeInterval)
}

/// One scroll event, normalized from its CGEvent fields.
struct ScrollGestureInput: Equatable {
  var phase: Int64 = 0
  var momentumPhase: Int64 = 0
  var dx = 0.0
  var dy = 0.0
  var lineX: Int64 = 0
  var lineY: Int64 = 0
  var modifierHeld = false
  var shiftHeld = false
  var location = CGPoint.zero
  /// In the hotkeys' convention, for ordering against other input.
  var timestamp: TimeInterval = 0
  /// Real seconds, for speeds and cooldowns; nil when `timestamp` already is.
  var seconds: TimeInterval?
  var clock: TimeInterval { seconds ?? timestamp }
}

/// Owns every gesture that starts with the modifier held, from the first touch through
/// its momentum, so the app under the pointer never sees half of it. A gesture that
/// starts without the modifier is never taken, even if the modifier is pressed later.
/// Like Niri's three-finger swipe: once it has moved 16 points it picks an axis for good,
/// and only then does the content start following the fingers.
struct ScrollGestureRecognizer {
  private struct Gesture {
    let id: UInt64
    var x = 0.0
    var y = 0.0
    var vertical: Bool?
    var travel = 0.0
    var history: [(time: TimeInterval, delta: Double)] = []
  }

  private static let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4, cancelled: Int64 = 8
  private static let mayBegin: Int64 = 128, momentumEnded: Int64 = 3
  /// GNOME Shell's and Niri's threshold before a swipe picks its axis.
  static let axisLock = 16.0
  /// The release velocity reads this much history, as AppKit's scroll views do: a longer
  /// window carried the slower start of a flick into its release.
  static let velocityHistory = 0.07
  /// Fingers resting this long before they lift release without momentum.
  static let liftPause = 0.05
  static let wheelWorkspaceCooldown = 0.15

  private var gesture: Gesture?
  private var swallowsMomentum = false
  private var nextID: UInt64 = 0
  private var lastWheelWorkspaceStep = -Double.infinity
  /// Whether the shift key itself is the gesture modifier: shift then cannot turn a wheel sideways.
  let modifierIncludesShift: Bool
  /// The axes a swipe may pan; a swipe locking onto another axis is left alone.
  var horizontal: Bool, vertical: Bool

  init(modifierIncludesShift: Bool = false, horizontal: Bool = true, vertical: Bool = true) {
    self.modifierIncludesShift = modifierIncludesShift
    self.horizontal = horizontal
    self.vertical = vertical
  }

  /// The running pan and its travel so far.
  var pan: (id: UInt64, travel: Double)? {
    gesture.flatMap { $0.vertical == nil ? nil : ($0.id, $0.travel) }
  }

  /// Returns whether the event is consumed, and what it asks for.
  mutating func handle(_ input: ScrollGestureInput, enabled: Bool) -> (consumed: Bool, actions: [ScrollGestureAction]) {
    let phase = input.phase
    if phase == Self.mayBegin || phase == Self.began {
      swallowsMomentum = false
      // mayBegin then began: the same touch.
      if phase == Self.began, let current = gesture, current.vertical == nil { return (true, []) }
      // A gesture whose end was lost (the tap was disabled) ends here.
      let stale = gesture.flatMap { $0.vertical == nil ? nil : $0 }.map {
        ScrollGestureAction.panEnded(id: $0.id, travel: $0.travel, velocity: 0, timestamp: input.timestamp)
      }
      gesture = nil
      guard enabled, input.modifierHeld else { return (false, stale.map { [$0] } ?? []) }
      nextID &+= 1
      gesture = Gesture(id: nextID)
      return (true, stale.map { [$0] } ?? [])
    }
    if phase == Self.changed {
      guard var current = gesture else { return (false, []) }
      var actions: [ScrollGestureAction] = []
      if let vertical = current.vertical {
        let delta = vertical ? input.dy : input.dx
        current.travel += delta
        Self.push(delta, at: input.clock, to: &current.history)
      } else {
        current.x += input.dx
        current.y += input.dy
        // The decision distance is not applied: the content starts from rest, without a jump.
        if current.x * current.x + current.y * current.y >= Self.axisLock * Self.axisLock {
          let vertical = abs(current.y) > abs(current.x)
          // macOS owns that axis for this swipe.
          guard vertical ? self.vertical : horizontal else {
            gesture = nil
            return (true, [])
          }
          current.vertical = vertical
          Self.push(0, at: input.clock, to: &current.history)
          actions.append(.panBegan(id: current.id, vertical: vertical, location: input.location,
            timestamp: input.timestamp))
        }
      }
      gesture = current
      return (true, actions)
    }
    if phase == Self.ended || phase == Self.cancelled {
      guard var current = gesture else { return (false, []) }
      gesture = nil
      swallowsMomentum = true
      guard current.vertical != nil else { return (true, []) }
      // Idle time before the lift counts, as in Niri: a pause releases without momentum.
      Self.push(0, at: input.clock, to: &current.history)
      return (true, [.panEnded(id: current.id, travel: current.travel,
        velocity: phase == Self.ended ? Self.velocity(current.history, liftedAt: input.clock) : 0,
        timestamp: input.timestamp)])
    }
    if input.momentumPhase != 0 {
      guard swallowsMomentum else { return (false, []) }
      if input.momentumPhase == Self.momentumEnded { swallowsMomentum = false }
      return (true, [])
    }
    // A wheel, or a smooth device without phases: one step per line, like Niri's
    // Mod+Wheel binds (workspaces rate-limited to one per 150 ms).
    guard enabled, input.modifierHeld, gesture == nil else { return (false, []) }
    let lineX = input.lineX != 0 || modifierIncludesShift || !input.shiftHeld ? input.lineX : input.lineY
    if lineX != 0 {
      return (true, [.focusColumn(lineX < 0 ? .right : .left, timestamp: input.timestamp)])
    }
    guard input.lineY != 0 else { return (true, []) }
    guard input.clock - lastWheelWorkspaceStep >= Self.wheelWorkspaceCooldown else { return (true, []) }
    lastWheelWorkspaceStep = input.clock
    return (true, [.focusWorkspace(input.lineY < 0 ? .down : .up, timestamp: input.timestamp)])
  }

  private static func push(_ delta: Double, at time: TimeInterval,
    to history: inout [(time: TimeInterval, delta: Double)]) {
    if let last = history.last, time < last.time { return }
    history.append((time, delta))
    history.removeAll { time > $0.time + velocityHistory }
  }

  /// Niri's swipe tracker: the travel over the kept history divided by its duration.
  private static func velocity(_ history: [(time: TimeInterval, delta: Double)], liftedAt lift: TimeInterval) -> Double {
    guard let moved = history.last(where: { $0.delta != 0 }), lift - moved.time <= liftPause,
      let first = history.first, let last = history.last, last.time > first.time else { return 0 }
    return history.reduce(0) { $0 + $1.delta } / (last.time - first.time)
  }
}

extension ScrollGestureInput {
  init(_ event: CGEvent, modifierBits: UInt64, announcedModifierBits: UInt64 = 0) {
    phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
    momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
    dx = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
    dy = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
    lineX = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
    lineY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
    let held = hotKeyModifierBits(event.flags) | announcedModifierBits
    modifierHeld = held & modifierBits == modifierBits
    shiftHeld = event.flags.contains(.maskShift)
    location = event.location
    timestamp = Double(event.timestamp) / 1_000_000_000
    seconds = eventSeconds(event.timestamp)
  }
}

/// Turns the touches of trackpad gesture events into the phases of a scroll gesture,
/// for swipes with three or four fingers, which send no scroll events.
struct FingerSwipe {
  /// Scroll points per trackpad width: a swipe across the whole trackpad moves the
  /// strip two displays at the default speed, whatever the trackpad's size.
  static let travelPerWidth = 3000.0
  /// How long a finger may slip off before the swipe counts as ended.
  static let slip = 0.12
  let fingers: Int
  private var touches: [Int: CGPoint]?
  private var slippedAt: TimeInterval?
  /// More fingers touched: theirs is another gesture until every finger lifts, whatever count it passes on the way.
  private var waitsForLift = false
  /// The direction macOS scrolls in, read as a swipe begins: without natural scrolling the strip moves against the fingers.
  var natural = true

  var isSlipping: Bool { slippedAt != nil }

  init(fingers: Int) { self.fingers = fingers }

  private var takesMomentum = false

  /// How long after the lift a new trackpad scroll is still the swipe's leftover: fingers rarely
  /// leave together, and macOS scrolls with the last ones.
  static let leftoverScroll = 0.25
  private var liftedAt: TimeInterval?
  private var leavesScroll = false

  /// Whether a trackpad scroll comes from the swipe's own fingers, so it is no newer input that
  /// would cancel the focus the swipe asked for. A wheel step, which has no phase, never is.
  mutating func leftScroll(scrollPhase: Int64, momentumPhase: Int64, time: TimeInterval) -> Bool {
    guard scrollPhase != 0 || momentumPhase != 0 else { return false }
    if scrollPhase == 1 || scrollPhase == 128 {
      leavesScroll = liftedAt.map { time - $0 < Self.leftoverScroll } ?? false
    }
    return leavesScroll
  }

  /// macOS also scrolls with fingers its swipes leave free: while they rest on the trackpad,
  /// momentum included, that scroll belongs to the swipe, not to what lies under the pointer.
  /// A wheel step, which has no phase, never does: macOS may have kept the fingers' lift from Defi.
  mutating func takesScroll(scrollPhase: Int64, momentumPhase: Int64) -> Bool {
    if touches != nil, scrollPhase != 0 || momentumPhase != 0 {
      takesMomentum = true
      // Fingers that stay down past the slip scroll on: the active tap took this scroll's start.
      leavesScroll = true
      return true
    }
    // The scroll's own end may come after the lift reaches Defi; a new scroll or a wheel step ends the taking.
    guard takesMomentum, momentumPhase != 0 || scrollPhase == 4 || scrollPhase == 8 else {
      takesMomentum = false
      return false
    }
    if momentumPhase == 3 { takesMomentum = false }
    return true
  }

  /// The scroll phase and travel since the previous event, or nil when the fingers did not move.
  /// `current` are the identities and normalized positions (origin bottom-left) of the
  /// fingers on the trackpad, and `time` the event's, which times a slip.
  mutating func update(_ current: [(id: Int, position: CGPoint)], time: TimeInterval)
    -> (phase: Int64, dx: Double, dy: Double)? {
    if current.isEmpty { waitsForLift = false } else if current.count > fingers { waitsForLift = true }
    guard let previous = touches else {
      guard current.count == fingers, !waitsForLift else { return nil }
      touches = Dictionary(current.map { ($0.id, $0.position) }) { $1 }
      return (1, 0, 0)
    }
    if current.count == fingers {
      slippedAt = nil
    } else {
      // A fast swipe drops a finger for a moment; lifting them all, or a finger more (another gesture), ends it at once.
      let slipped = slippedAt ?? time
      slippedAt = slipped
      if !(1..<fingers).contains(current.count) || time - slipped >= Self.slip {
        (touches, slippedAt) = (nil, nil)
        liftedAt = time
        return (4, 0, 0)
      }
    }
    touches = Dictionary(current.map { ($0.id, $0.position) }) { $1 }
    // The fingers that stayed carry the swipe: one that slips, returns or is swapped makes no jump.
    let moves = current.compactMap { touch in previous[touch.id].map { (from: $0, to: touch.position) } }
    guard !moves.isEmpty else { return nil }
    let dx = moves.reduce(0) { $0 + $1.to.x - $1.from.x } / Double(moves.count)
    let dy = moves.reduce(0) { $0 + $1.from.y - $1.to.y } / Double(moves.count)
    guard dx != 0 || dy != 0 else { return nil }
    return (2, dx * Self.travelPerWidth, dy * Self.travelPerWidth)
  }
}

public enum OverviewSwipeEvent: Equatable, Sendable {
  /// The swipe chose the vertical axis toward opening or closing the Overview.
  case began(opening: Bool)
  /// How far the fingers took the transition, from 0 to 1.
  case changed(progress: Double)
  /// `velocity` is the progress per second toward finishing the swipe, 0 when the fingers rested first.
  case ended(commit: Bool, velocity: Double = 0)
  /// The strip's swipe, while the Overview is open: travel in scroll points, on one axis.
  case scrolled(dx: Double, dy: Double)
  /// A pinch while the Overview is open: the zoom's relative change, as `NSEvent.magnification`.
  case magnified(Double)
}

/// Niri moves the view one working-area width per 1,200 touchpad units, and one workspace per
/// 300. macOS scroll points are larger: one width per 1,500 points follows the fingers about
/// 1:1 on a 1,512-point laptop display, and the same finger travel crosses the same share of
/// every display.
public let scrollPanWidthTravel = 1_500.0
public let scrollPanWorkspaceTravel = scrollPanWidthTravel / 4

/// The strip's swipe in the Overview: the same axis lock, then travel along that axis only.
struct OverviewStripSwipe {
  private var recognizer = ScrollGestureRecognizer()
  private var vertical = false

  /// The travel since the previous step, or nil. `system` is read as the swipe begins.
  mutating func update(_ input: ScrollGestureInput,
    system: @autoclosure () -> (horizontal: Bool, vertical: Bool)) -> (dx: Double, dy: Double)? {
    var input = input
    // The Overview is Defi's own: its swipe needs no modifier.
    input.modifierHeld = true
    if input.phase == 1 {
      let system = system()
      (recognizer.horizontal, recognizer.vertical) = (!system.horizontal, !system.vertical)
    }
    let before = recognizer.pan
    if case .panBegan(_, let vertical, _, _)? = recognizer.handle(input, enabled: true).actions.first {
      self.vertical = vertical
    }
    guard let before, let pan = recognizer.pan, pan.id == before.id, pan.travel != before.travel else { return nil }
    let delta = pan.travel - before.travel
    return vertical ? (0, delta) : (delta, 0)
  }
}

/// Niri's four-finger vertical swipe: the Overview follows the fingers, and the release
/// finishes the way they were moving, or past halfway when they had stopped.
struct OverviewSwipe {
  /// The travel of a whole transition: a little over a fifth of the trackpad's height.
  static let travel = 650.0
  /// Vertical travel before the Overview starts to follow, about two millimeters: a brushed trackpad shows nothing.
  static let start = 80.0
  /// Slower releases settle by distance alone.
  static let flickSpeed = 500.0
  /// A flick finishes only a swipe already this far along, so a twitch of the fingers opens nothing.
  static let flickProgress = 0.15
  private enum Stage { case waiting, ignored, opening, closing }
  private var swipe: FingerSwipe
  private var x = 0.0, y = 0.0
  private var velocity = 0.0, lastMove = 0.0
  private var stage = Stage.ignored
  /// Where each finger touched down.
  private var origins: [Int: CGPoint] = [:]

  init(fingers: Int) { swipe = FingerSwipe(fingers: fingers) }

  var fingers: Int { swipe.fingers }
  var isSlipping: Bool { swipe.isSlipping }

  /// Ends a slipped swipe when no further trackpad event arrives after `FingerSwipe.slip`.
  mutating func finishSlip(at time: TimeInterval, overviewOpen: Bool) -> OverviewSwipeEvent? {
    guard swipe.isSlipping else { return nil }
    return update([], time: time, overviewOpen: overviewOpen)
  }

  /// Finishes an active swipe when the event tap is temporarily disabled so the Overview never freezes mid-zoom.
  mutating func cancelIfActive(at time: TimeInterval, overviewOpen: Bool) -> OverviewSwipeEvent? {
    guard stage == .opening || stage == .closing else { return nil }
    return update([], time: time, overviewOpen: overviewOpen)
  }

  mutating func takesScroll(scrollPhase: Int64, momentumPhase: Int64) -> Bool {
    swipe.takesScroll(scrollPhase: scrollPhase, momentumPhase: momentumPhase)
  }

  /// Leaves the rest of this swipe alone.
  mutating func ignore() { stage = .ignored }

  mutating func update(_ touches: [(id: Int, position: CGPoint)], time: TimeInterval,
    overviewOpen: Bool) -> OverviewSwipeEvent? {
    guard let step = swipe.update(touches, time: time) else { return nil }
    guard step.phase == 2 else {
      origins = Dictionary(touches.map { ($0.id, $0.position) }) { $1 }
      defer { (x, y, velocity, stage) = (0, 0, 0, step.phase == 1 ? .waiting : .ignored) }
      guard stage == .opening || stage == .closing else { return nil }
      // Fingers that rested before lifting have no speed left.
      let speed = time - lastMove > 0.05 ? 0 : (stage == .opening ? -velocity : velocity)
      let flicked = abs(speed) >= Self.flickSpeed
      return .ended(commit: flicked ? speed > 0 && progress >= Self.flickProgress : progress >= 0.5,
        velocity: speed / Self.travel)
    }
    x += step.dx
    y += step.dy
    let elapsed = time - lastMove
    if elapsed > 0 { velocity = elapsed > 0.05 ? 0 : velocity * 0.5 + step.dy / elapsed * 0.5 }
    lastMove = time
    switch stage {
    case .waiting:
      guard x * x + y * y >= Self.start * Self.start else { return nil }
      // Like the strip's swipes, the first points pick the axis; up opens, down closes.
      guard abs(y) > abs(x), (y < 0) != overviewOpen else {
        stage = .ignored
        return nil
      }
      // A resting palm or thumb never moves: wait until every contact has moved the swipe's way, held at
      // the start on the picked axis meanwhile, so a lagging finger opens from rest.
      let up = y < 0
      guard touches.allSatisfy({ touch in
        origins[touch.id].map { (touch.position.y - $0.y) * (up ? 1 : -1) * FingerSwipe.travelPerWidth >= Self.start / 2 }
          ?? true
      }) else {
        (x, y) = (0, up ? -Self.start : Self.start)
        return nil
      }
      stage = overviewOpen ? .closing : .opening
      return .began(opening: !overviewOpen)
    case .opening, .closing: return .changed(progress: progress)
    case .ignored: return nil
    }
  }

  private var progress: Double { min(max(((stage == .opening ? -y : y) - Self.start) / Self.travel, 0), 1) }
}

/// The fingers touching the trackpad in a gesture event, or nil for one about no touch at all,
/// such as macOS starting its own scroll mid-swipe, or fewer than `minFingers` while no
/// multi-finger gesture is active. Lifted fingers still come, as ended touches.
/// `aspect` is the trackpad's height over its width, 1 when it does not say.
/// AppKit returns no touches off the main thread.
func trackpadTouches(
  _ event: CGEvent,
  minFingers: Int = 1,
  active: inout Bool,
  cachedAspect: inout Double
) -> (touches: [(id: Int, position: CGPoint)], aspect: Double)? {
  precondition(Thread.isMainThread)
  guard let event = NSEvent(cgEvent: event) else { return nil }
  let touching = event.touches(matching: .touching, in: nil)
  if !active {
    guard touching.count >= minFingers else { return nil }
    active = true
  } else if touching.isEmpty {
    guard !event.touches(matching: .any, in: nil).isEmpty else { return nil }
    active = false
  }
  if let size = touching.first?.deviceSize, size.width > 0, size.height > 0 {
    cachedAspect = size.height / size.width
  }
  return (touching.map { (($0.identity as AnyObject).hash, $0.normalizedPosition) }, cachedAspect)
}

extension ScrollGestureInput {
  /// A gesture event's touches as one step of a finger swipe, or nil when it is none.
  init?(gesture event: CGEvent, touches: [(id: Int, position: CGPoint)], aspect: Double,
    swipe: inout FingerSwipe, natural: @autoclosure () -> Bool, modifierBits: UInt64, announcedModifierBits: UInt64) {
    guard let step = swipe.update(touches, time: eventSeconds(event.timestamp)) else { return nil }
    if step.phase == 1 { swipe.natural = natural() }
    let sign = swipe.natural ? 1.0 : -1.0
    phase = step.phase
    dx = step.dx * sign
    // Positions are shares of the trackpad's width and height: the same finger travel counts the same on both axes.
    dy = step.dy * aspect * sign
    let held = hotKeyModifierBits(event.flags) | announcedModifierBits
    modifierHeld = held & modifierBits == modifierBits
    location = event.location
    timestamp = Double(event.timestamp) / 1_000_000_000
    seconds = eventSeconds(event.timestamp)
  }
}

/// Which axes macOS already gives to a swipe with this many fingers, from the trackpad
/// settings, so that Defi leaves those swipes to it.
public func systemTrackpadSwipes(
  fingers: Int,
  read: (_ key: String, _ domain: String) -> Int? = {
    CFPreferencesCopyAppValue($0 as CFString, $1 as CFString) as? Int
  }
) -> (horizontal: Bool, vertical: Bool) {
  guard fingers >= 3 else { return (false, false) }
  let domains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
  // Drops this process's cached copy, so a change in System Settings shows up.
  for domain in domains { CFPreferencesAppSynchronize(domain as CFString) }
  // System Settings writes the same value for the built-in and the Bluetooth trackpad.
  // A key never written keeps macOS's default: swipes taken, three-finger drag off.
  func enabled(_ key: String) -> Bool {
    let value = read(key, domains[0]) ?? read(key, domains[1])
    return (value ?? (key.hasSuffix("Drag") ? 0 : 2)) != 0
  }
  let name = fingers == 3 ? "Three" : "Four"
  let drag = fingers == 3 && enabled("TrackpadThreeFingerDrag")
  return (drag || enabled("Trackpad\(name)FingerHorizSwipeGesture"),
    drag || enabled("Trackpad\(name)FingerVertSwipeGesture"))
}

/// Whether macOS scrolls naturally, its default, as two-finger scrolls already arrive.
func systemNaturalScrolling() -> Bool {
  let key = "com.apple.swipescrolldirection" as CFString
  // Drops this process's cached copy, so a change in System Settings shows up.
  CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
  return CFPreferencesCopyAppValue(key, kCFPreferencesAnyApplication) as? Bool ?? true
}

/// The trackpad settings the event tap reads, kept off its thread: each read synchronizes with
/// cfprefsd over XPC, which a swipe must never wait for. They change in System Settings, so
/// they are read again whenever it stops being the active app.
final class SystemTrackpadSettings: @unchecked Sendable {
  static let shared = SystemTrackpadSettings()
  private let lock = NSLock()
  private var natural = true
  private var swipes: [Int: (horizontal: Bool, vertical: Bool)] = [:]

  private init() {
    refresh()
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: nil
    ) { notification in
      let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      guard application?.bundleIdentifier == "com.apple.systempreferences" else { return }
      DispatchQueue.global(qos: .utility).async { SystemTrackpadSettings.shared.refresh() }
    }
  }

  func refresh() {
    let natural = systemNaturalScrolling()
    let swipes = Dictionary(uniqueKeysWithValues: [3, 4].map { ($0, systemTrackpadSwipes(fingers: $0)) })
    lock.withLock { (self.natural, self.swipes) = (natural, swipes) }
  }

  var naturalScrolling: Bool { lock.withLock { natural } }
  func swipes(fingers: Int) -> (horizontal: Bool, vertical: Bool) { lock.withLock { swipes[fingers] } ?? (false, false) }
}

private let machNanoseconds: Double = {
  var info = mach_timebase_info_data_t()
  mach_timebase_info(&info)
  return Double(info.numer) / Double(info.denom)
}()

/// Hardware events carry mach ticks, events posted by software nanoseconds: whichever clock
/// reads nearer now is the event's.
func eventSeconds(_ stamp: UInt64, ticks: UInt64 = mach_absolute_time(),
  nanoseconds: UInt64 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), scale: Double = machNanoseconds) -> TimeInterval {
  let fromTicks = abs(Double(stamp) - Double(ticks)), fromNanoseconds = abs(Double(stamp) - Double(nanoseconds))
  return Double(stamp) * (fromTicks < fromNanoseconds ? scale : 1) / 1_000_000_000
}

/// Decides when a scroll gesture taps the trackpad: each time the column (or workspace) a
/// release would land on changes, at most once per `minimumInterval`, so a fast flick across
/// many columns taps once instead of buzzing.
struct ScrollPanDetent {
  static let minimumInterval = 0.05
  private var landing: Int?
  private var lastTap = -Double.infinity

  /// The first landing is where the gesture starts, so it never taps.
  mutating func update(landing: Int?, at time: TimeInterval) -> Bool {
    guard let landing, landing != self.landing else { return false }
    defer { self.landing = landing }
    guard self.landing != nil, time - lastTap >= Self.minimumInterval else { return false }
    lastTap = time
    return true
  }
}

/// Runs `ScrollPanDetent` for the running pan on the main queue, off the input thread: the
/// tap only stores the latest travel, and one main-queue hop at a time reads it.
final class ScrollPanDetents: @unchecked Sendable {
  static let shared = ScrollPanDetents()
  private let lock = NSLock()
  private typealias Pan = (
    id: UInt64,
    haptics: Bool,
    strongHaptics: Bool,
    landing: @Sendable (Double) -> Int?,
    onTravel: (@MainActor @Sendable (Double) -> Void)?,
    trace: @Sendable (String) -> Void
  )
  private var pan: Pan?
  private var travel: (id: UInt64, travel: Double)?
  private var scheduled = false
  private var detent = ScrollPanDetent()

  func begin(
    _ id: UInt64,
    haptics: Bool = true,
    strongHaptics: Bool = false,
    landing: @escaping @Sendable (Double) -> Int?,
    onTravel: (@MainActor @Sendable (Double) -> Void)? = nil,
    trace: @escaping @Sendable (String) -> Void
  ) {
    lock.withLock {
      pan = (id, haptics, strongHaptics, landing, onTravel, trace)
      detent = ScrollPanDetent()
    }
    schedule()
  }

  func end() { lock.withLock { pan = nil } }

  /// From the input thread, as the fingers move.
  func setTravel(_ travel: (id: UInt64, travel: Double)) {
    lock.withLock { self.travel = travel }
    schedule()
  }

  private func schedule() {
    let hop = lock.withLock {
      guard !scheduled, let pan, travel?.id == pan.id else { return false }
      scheduled = true
      return true
    }
    guard hop else { return }
    DispatchQueue.main.async { MainActor.assumeIsolated { self.evaluate() } }
  }

  @MainActor private func evaluate() {
    let current = lock.withLock { () -> (Pan, Double)? in
      scheduled = false
      guard let pan, let travel, travel.id == pan.id else { return nil }
      return (pan, travel.travel)
    }
    guard let (pan, travel) = current else { return }
    pan.onTravel?(travel)
    guard pan.haptics else { return }
    let landing = pan.landing(travel)
    let taps = lock.withLock {
      self.pan?.id == pan.id && detent.update(landing: landing, at: ProcessInfo.processInfo.systemUptime)
    }
    guard taps, let landing else { return }
    pan.trace("scroll-pan-haptic id=\(pan.id) landing=\(landing)")
    playScrollDetentHaptic(strong: pan.strongHaptics)
  }
}

/// A light trackpad tap, as macOS gives when something snaps into place.
@MainActor func playAlignmentHaptic() {
  NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
}

/// `.generic` gives a firmer tap for blind fullscreen swipes; `.alignment` stays subtle on the desktop.
@MainActor func playScrollDetentHaptic(strong: Bool) {
  NSHapticFeedbackManager.defaultPerformer.perform(strong ? .generic : .alignment, performanceTime: .now)
}

/// How much a pinch zooms, or nil for any other gesture event.
func overviewPinchMagnification(_ event: CGEvent) -> Double? {
  precondition(Thread.isMainThread)
  guard let event = NSEvent(cgEvent: event), event.type == .magnify, event.magnification != 0 else { return nil }
  return event.magnification
}
