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
  /// The swipe turned out to be another gesture: the content goes back to rest.
  case panCancelled(id: UInt64)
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
  /// Travel in points: a mouse whose driver scrolls smoothly, rather than notch by notch.
  var isContinuous = false
  var clock: TimeInterval { seconds ?? timestamp }
  /// Another finger may still land and make this another gesture: nothing moves on screen yet.
  var isLanding = false
  /// A cancelled phase because a finger more made it another gesture, not because macOS stopped the scroll.
  var isAnotherGesture = false
  /// When the first finger left, for fingers that lifted one after the other.
  var leftAt: TimeInterval?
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
    /// Whether the pan was announced: the axis can be known while fingers still land.
    var began = false
    var travel = 0.0
    /// Driven by a mouse wheel, which has no lift: releasing the modifier ends it.
    var isWheel = false
    /// Fingers that land one after the other move before the content may: the travel it still has to catch up with.
    var waits = false, owed = 0.0
    var caughtUp: Double { travel + ScrollGestureRecognizer.catchUp(owed, after: travel) }
    /// All the fingers did, for a swipe that ends before the content caught up.
    var whole: Double { travel + owed }
    var history: [(time: TimeInterval, delta: Double)] = []
  }

  private static let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4, cancelled: Int64 = 8
  private static let mayBegin: Int64 = 128, momentumEnded: Int64 = 3
  /// GNOME Shell's and Niri's threshold before a swipe picks its axis.
  static let axisLock = 16.0
  /// Farther when up and down are the Overview's: fingers often lean about a millimeter another way as they set off.
  /// Any diagonal reaches it before `OverviewSwipe.start`, which counts height unscaled, on trackpads up to 1.75 times as wide as tall.
  static let sharedAxisLock = 56.0
  /// The release velocity reads this much history, as AppKit's scroll views do: a longer
  /// window carried the slower start of a flick into its release.
  static let velocityHistory = 0.07
  /// Fingers resting this long before they lift release without momentum.
  static let liftPause = 0.05
  static let wheelWorkspaceCooldown = 0.15

  /// The content gains on the fingers from rest, fastest at first, over three times what it owes them.
  private static func catchUp(_ owed: Double, after travel: Double) -> Double {
    guard owed != 0 else { return 0 }
    let share = min(max(travel / (3 * owed), 0), 1)
    return owed * share * (2 - share)
  }

  private var gesture: Gesture?
  private var swallowsMomentum = false
  private var nextID: UInt64
  private var lastWheelWorkspaceStep = -Double.infinity
  /// Wheel notches turned towards the next column, signed by direction.
  private var columnNotches = 0
  let notchesPerColumn: Int
  /// Travel per scroll point of a wheel that moves the strip continuously; nil steps by columns.
  let wheelGlide: Double?
  /// The scroll points of a wheel notch: a fifteenth of the display, about what a notch scrolls a web page.
  static let notchTravel = 100.0
  /// Whether the shift key itself is the gesture modifier: shift then cannot turn a wheel sideways.
  let modifierIncludesShift: Bool
  /// The axes a swipe may pan; a swipe locking onto another axis is left alone.
  var horizontal: Bool, vertical: Bool
  /// The Overview's swipe has the same fingers and takes them up and down.
  var sharesVertical = false
  /// Whether the overlay can draw the strip between columns; without it, a gliding wheel steps instead.
  var glides = true

  init(modifierIncludesShift: Bool = false, horizontal: Bool = true, vertical: Bool = true, notchesPerColumn: Int = 1,
    wheelGlide: Double? = nil, lastID: UInt64 = 0) {
    nextID = lastID
    self.wheelGlide = wheelGlide
    self.notchesPerColumn = notchesPerColumn
    self.modifierIncludesShift = modifierIncludesShift
    self.horizontal = horizontal
    self.vertical = vertical
  }

  /// The running pan and its travel so far.
  var pan: (id: UInt64, travel: Double)? {
    gesture.flatMap { $0.began ? ($0.id, $0.caughtUp) : nil }
  }

  /// The wheel's pan under way, if any.
  var wheelPan: (id: UInt64, travel: Double)? { gesture?.isWheel == true ? pan : nil }

  /// The strip ends there, so turning back moves it at once. Nil when the daemon already gave the pan up:
  /// the next notch starts another.
  mutating func limitWheel(to travel: Double?) {
    guard gesture?.isWheel == true else { return }
    if let travel { gesture?.travel = travel } else { gesture = nil }
  }

  /// The modifier is up, or another input takes over: the strip settles.
  mutating func releaseWheel(at timestamp: TimeInterval) -> [ScrollGestureAction] {
    guard let pan = wheelPan else { return [] }
    gesture = nil
    return [.panEnded(id: pan.id, travel: pan.travel, velocity: 0, timestamp: timestamp)]
  }

  /// Another gesture took the fingers before this one began to pan.
  mutating func yield() {
    if gesture?.began == false { gesture = nil }
  }

  /// Returns whether the event is consumed, and what it asks for.
  mutating func handle(_ input: ScrollGestureInput, enabled: Bool) -> (consumed: Bool, actions: [ScrollGestureAction]) {
    let phase = input.phase
    if phase == Self.mayBegin || phase == Self.began {
      swallowsMomentum = false
      // mayBegin then began: the same touch.
      if phase == Self.began, let current = gesture, current.vertical == nil { return (true, []) }
      // A gesture whose end was lost (the tap was disabled) ends here.
      let stale = gesture.flatMap { $0.began ? $0 : nil }.map {
        ScrollGestureAction.panEnded(id: $0.id, travel: $0.whole, velocity: 0, timestamp: input.timestamp)
      }
      gesture = nil
      guard enabled, input.modifierHeld else { return (false, stale.map { [$0] } ?? []) }
      nextID &+= 1
      gesture = Gesture(id: nextID, waits: input.isLanding)
      return (true, stale.map { [$0] } ?? [])
    }
    if phase == Self.changed {
      guard var current = gesture else { return (false, []) }
      var actions: [ScrollGestureAction] = []
      if let vertical = current.vertical {
        let before = current.caughtUp
        current.travel += vertical ? input.dy : input.dx
        if current.travel * current.owed < 0 {
          // Fingers that turn back undo what the content still owed them first.
          let left = current.owed + current.travel
          (current.owed, current.travel) = left * current.owed > 0 ? (left, 0) : (0, left)
        }
        Self.push(current.caughtUp - before, at: input.clock, to: &current.history)
      } else {
        current.x += input.dx
        current.y += input.dy
        // The decision distance is not applied: the content starts from rest, without a jump.
        let distance = hypot(current.x, current.y)
        if distance >= (sharesVertical ? Self.sharedAxisLock : Self.axisLock) {
          let vertical = abs(current.y) > abs(current.x)
          // The Overview has not answered yet: the fingers may still turn sideways.
          if sharesVertical, vertical, distance < OverviewSwipe.start {
            gesture = current
            return (true, [])
          }
          // macOS owns that axis for this swipe.
          guard vertical ? self.vertical && !sharesVertical : horizontal else {
            gesture = nil
            return (true, [])
          }
          current.vertical = vertical
          if current.waits || sharesVertical {
            current.travel = (vertical ? current.y : current.x) * (1 - Self.axisLock / distance)
          }
          Self.push(0, at: input.clock, to: &current.history)
        }
      }
      if let vertical = current.vertical, !current.began, !input.isLanding {
        current.began = true
        (current.owed, current.travel) = (current.travel, 0)
        actions.append(.panBegan(id: current.id, vertical: vertical, location: input.location,
          timestamp: input.timestamp))
      }
      gesture = current
      return (true, actions)
    }
    if phase == Self.ended || phase == Self.cancelled {
      guard let current = gesture else { return (false, []) }
      gesture = nil
      swallowsMomentum = true
      guard let vertical = current.vertical else { return (true, []) }
      if input.isAnotherGesture { return (true, current.began ? [.panCancelled(id: current.id)] : []) }
      // A flick over before the fingers had settled still counts, whole.
      let began: [ScrollGestureAction] = current.began ? [] : [.panBegan(id: current.id, vertical: vertical,
        location: input.location, timestamp: input.timestamp)]
      return (true, began + [.panEnded(id: current.id, travel: current.whole,
        velocity: phase == Self.ended ? Self.velocity(current.history, leftAt: input.leftAt ?? input.clock) : 0,
        timestamp: input.timestamp)])
    }
    if input.momentumPhase != 0 {
      guard swallowsMomentum else { return (false, []) }
      if input.momentumPhase == Self.momentumEnded { swallowsMomentum = false }
      return (true, [])
    }
    // A wheel, or a smooth device without phases, like Niri's Mod+Wheel binds: columns step every
    // `notchesPerColumn` events, workspaces at most once per 150 ms.
    guard enabled, input.modifierHeld, gesture == nil || gesture?.isWheel == true else {
      columnNotches = 0
      return (false, releaseWheel(at: input.timestamp))
    }
    if let wheelGlide, glides || gesture != nil {
      let turned = input.shiftHeld && !modifierIncludesShift
      let points = input.isContinuous ? (input.dx == 0 && turned ? input.dy : input.dx)
        : Double(input.lineX == 0 && turned ? input.lineY : input.lineX) * Self.notchTravel
      if points != 0 {
        var actions: [ScrollGestureAction] = []
        if gesture == nil {
          nextID &+= 1
          gesture = Gesture(id: nextID, vertical: false, began: true, isWheel: true)
          actions = [.panBegan(id: nextID, vertical: false, location: input.location, timestamp: input.timestamp)]
        }
        gesture?.travel += points * wheelGlide
        return (true, actions)
      }
    }
    let lineX = input.lineX != 0 || modifierIncludesShift || !input.shiftHeld ? input.lineX : input.lineY
    if lineX != 0 {
      let notch = lineX < 0 ? -1 : 1
      // Turning back starts over, as in Niri's scroll tracker.
      columnNotches = columnNotches * notch < 0 ? notch : columnNotches + notch
      guard abs(columnNotches) >= notchesPerColumn else { return (true, []) }
      columnNotches = 0
      return (true, [.focusColumn(lineX < 0 ? .right : .left, timestamp: input.timestamp)])
    }
    guard input.lineY != 0 else { return (true, []) }
    guard input.clock - lastWheelWorkspaceStep >= Self.wheelWorkspaceCooldown else { return (true, []) }
    lastWheelWorkspaceStep = input.clock
    return (true, releaseWheel(at: input.timestamp)
      + [.focusWorkspace(input.lineY < 0 ? .down : .up, timestamp: input.timestamp)])
  }

  fileprivate static func push(_ delta: Double, at time: TimeInterval,
    to history: inout [(time: TimeInterval, delta: Double)]) {
    if let last = history.last, time < last.time { return }
    history.append((time, delta))
    history.removeAll { time > $0.time + velocityHistory + FingerSwipe.slip }
  }

  /// Niri's swipe tracker: the travel over the kept history divided by its duration.
  /// Idle time before the lift counts, as in Niri: a pause releases without momentum. Fingers that turn back
  /// while the last ones leave say more than the speed the first one left at.
  fileprivate static func velocity(_ history: [(time: TimeInterval, delta: Double)], leftAt left: TimeInterval,
    over window: TimeInterval = velocityHistory) -> Double {
    func speed(at lift: TimeInterval) -> Double {
      let recent = history.filter { $0.time <= lift && lift <= $0.time + window }
      guard let moved = recent.last(where: { $0.delta != 0 }), lift - moved.time <= liftPause,
        let first = recent.first, lift > first.time else { return 0 }
      return recent.reduce(0) { $0 + $1.delta } / (lift - first.time)
    }
    let leaving = speed(at: left)
    guard let last = history.last, last.time > left else { return leaving }
    let after = history.reduce(0) { $1.time > left ? $0 + $1.delta : $0 }
    return after * leaving < 0 ? speed(at: last.time) : leaving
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
    let held = sidedModifierBits(event.flags) | announcedModifierBits
    modifierHeld = held & modifierBits == modifierBits
    shiftHeld = event.flags.contains(.maskShift)
    isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
    location = event.location
    timestamp = Double(event.timestamp) / 1_000_000_000
    seconds = eventSeconds(event.timestamp)
  }
}

/// Tells the fingers of a swipe from a thumb or palm resting beside them, which macOS leaves out of its own swipes.
struct RestingTouches {
  /// How far the fingers go, in scroll points, before a contact that stayed put is no part of their swipe.
  static let travel = 120.0
  /// A contact that went this far takes part.
  static let still = 12.0
  private var origins: [Int: CGPoint] = [:]
  /// Where each contact was when the latest one landed, so a finger landing late has time to follow.
  private var sinceLanding: [Int: CGPoint] = [:]
  private(set) var landedAt: UInt64 = 0
  private var moved: Set<Int> = [], resting: Set<Int> = []

  /// The touches that swipe. `began` says where and when they landed, once the other contacts are found to
  /// rest. `counts` are the fingers Defi's swipes take.
  mutating func swiping(_ touches: [(id: Int, position: CGPoint)], at stamp: UInt64, counts: [Int])
    -> (touches: [(id: Int, position: CGPoint)], began: (touches: [(id: Int, position: CGPoint)], stamp: UInt64)?) {
    let ids = Set(touches.map(\.id))
    if !ids.isSubset(of: origins.keys) {
      sinceLanding = Dictionary(touches.map { ($0.id, $0.position) }) { $1 }
      landedAt = stamp
    }
    origins = Dictionary(touches.map { ($0.id, origins[$0.id] ?? $0.position) }) { $1 }
    moved.formIntersection(ids)
    resting.formIntersection(ids)
    func travel(_ touch: (id: Int, position: CGPoint), from: [Int: CGPoint]) -> Double {
      from[touch.id].map { hypot(touch.position.x - $0.x, touch.position.y - $0.y) * FingerSwipe.travelPerWidth } ?? 0
    }
    moved.formUnion(touches.filter { travel($0, from: origins) >= Self.still }.map(\.id))
    let candidates = touches.filter { !resting.contains($0.id) }
    let movers = candidates.filter { moved.contains($0.id) }
    guard movers.count < candidates.count, counts.contains(movers.count),
      movers.allSatisfy({ travel($0, from: sinceLanding) >= Self.travel }) else { return (candidates, nil) }
    resting.formUnion(Set(candidates.map(\.id)).subtracting(moved))
    return (movers, (movers.map { ($0.id, sinceLanding[$0.id] ?? $0.position) }, landedAt))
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
  /// The fingers of a hand land a few hundredths of a second apart. Nothing moves on screen until a
  /// fourth would have landed; four fingers wait for no fifth.
  static let landing = 0.04
  /// A finger more makes it another gesture this long after the fingers landed. Later, the swipe
  /// keeps its fingers until they lift, and a thumb brushing the trackpad changes nothing.
  static let undecided = 0.15
  let fingers: Int
  private var touches: [Int: CGPoint]?
  private var startedAt = 0.0
  private var travelled = CGPoint.zero, hasMoved = false
  /// Fingers that landed on a swipe under way.
  private var bystanders: Set<Int> = []
  /// Where each finger landed, until it moves. One that never does is a resting thumb: no swipe with this many fingers.
  private var still: [Int: CGPoint] = [:]
  /// Every finger landed and moved: the content may follow.
  private var isSettled = false
  var isLanding: Bool { touches != nil && !isSettled }
  private var slippedAt: TimeInterval?
  /// When the first finger left, for a swipe whose fingers all lifted within `slip`.
  private(set) var leftAt: TimeInterval?
  /// The fingers left belong to another gesture until every one lifts, whatever count they pass on the way.
  private var waitsForLift = false
  /// The direction macOS scrolls in, read as a swipe begins: without natural scrolling the strip moves against the fingers.
  var natural = true

  var isSlipping: Bool { slippedAt != nil }
  /// Fingers this swipe follows, or waits to see lift.
  var isDown: Bool { touches != nil || waitsForLift }

  init(fingers: Int) { self.fingers = fingers }

  /// The fingers left are this swipe's after all: the others only rest.
  mutating func restart() { waitsForLift = false }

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
    if current.isEmpty { waitsForLift = false }
    guard let previous = touches else {
      if current.count > fingers { waitsForLift = true }
      guard current.count == fingers, !waitsForLift else { return nil }
      touches = Dictionary(current.map { ($0.id, $0.position) }) { $1 }
      (startedAt, travelled, hasMoved, bystanders) = (time, .zero, false, [])
      (still, isSettled) = (touches ?? [:], false)
      return (1, 0, 0)
    }
    let stayed = current.filter { previous[$0.id] != nil }
    let landed = current.filter { previous[$0.id] == nil && !bystanders.contains($0.id) }
    // A finger that slipped off comes back, or another takes its place.
    let joined = landed.prefix(fingers - stayed.count)
    if landed.count > joined.count {
      guard hasMoved, time - startedAt >= Self.undecided else {
        (touches, slippedAt, liftedAt, waitsForLift) = (nil, nil, time, true)
        return (8, 0, 0)
      }
      bystanders.formUnion(landed.dropFirst(joined.count).map(\.id))
    }
    for touch in stayed where still[touch.id].map({
      hypot(touch.position.x - $0.x, touch.position.y - $0.y) * Self.travelPerWidth >= RestingTouches.still
    }) == true { still[touch.id] = nil }
    // A finger that takes another's place moves for it.
    if !joined.isEmpty { still = still.filter { id, _ in stayed.contains { $0.id == id } } }
    let swiping = stayed + joined
    if swiping.count == fingers, !stayed.isEmpty {
      slippedAt = nil
      if still.isEmpty, fingers >= 4 || time - startedAt >= Self.landing { isSettled = true }
    } else {
      // A fast swipe drops a finger for a moment; lifting them all ends it at once.
      let slipped = slippedAt ?? time
      slippedAt = slipped
      if stayed.isEmpty || time - slipped >= Self.slip {
        leftAt = current.isEmpty && time - slipped < Self.slip ? slipped : nil
        (touches, slippedAt, liftedAt) = (nil, nil, time)
        waitsForLift = !bystanders.isEmpty && !current.isEmpty
        return (hasMoved && !still.isEmpty ? 8 : 4, 0, 0)
      }
    }
    touches = Dictionary(swiping.map { ($0.id, $0.position) }) { $1 }
    // The fingers that stayed carry the swipe: one that slips, returns or is swapped makes no jump.
    let moves = stayed.compactMap { touch in previous[touch.id].map { (from: $0, to: touch.position) } }
    let dx = moves.reduce(0) { $0 + $1.to.x - $1.from.x } / Double(moves.count)
    let dy = moves.reduce(0) { $0 + $1.from.y - $1.to.y } / Double(moves.count)
    guard dx != 0 || dy != 0 else { return nil }
    travelled = CGPoint(x: travelled.x + dx, y: travelled.y + dy)
    if hypot(travelled.x, travelled.y) * Self.travelPerWidth >= ScrollGestureRecognizer.axisLock { hasMoved = true }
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
  var isPanning: Bool { recognizer.pan != nil }

  mutating func yield() { recognizer.yield() }

  /// The travel since the previous step, or nil. `system` is read as the swipe begins.
  mutating func update(_ input: ScrollGestureInput, sharesVertical: Bool = false,
    system: @autoclosure () -> (horizontal: Bool, vertical: Bool)) -> (dx: Double, dy: Double)? {
    var input = input
    // The Overview is Defi's own: its swipe needs no modifier.
    input.modifierHeld = true
    if input.phase == 1 {
      let system = system()
      (recognizer.horizontal, recognizer.vertical) = (!system.horizontal, !system.vertical)
      recognizer.sharesVertical = sharesVertical
    }
    let before = recognizer.pan
    let actions = recognizer.handle(input, enabled: true).actions
    // A swipe the Overview closed under ends here: its rest is not this one's.
    guard input.phase != 1 else { return nil }
    if case .panBegan(_, let vertical, _, _)? = actions.first { self.vertical = vertical }
    let delta: Double
    if case .panEnded(_, let travel, _, _)? = actions.last {
      // What the fingers did before the scroll followed, for a flick over by then.
      delta = travel - (before?.travel ?? 0)
    } else if let before, let pan = recognizer.pan, pan.id == before.id {
      delta = pan.travel - before.travel
    } else {
      return nil
    }
    guard delta != 0 else { return nil }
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
  /// A swipe this far along another way is not the Overview's, even if it turns.
  static let otherWay = 240.0
  /// Shorter than the strip's: fingers that turn back undo the zoom at once.
  static let velocityHistory = 0.045
  /// Slower releases settle by distance alone.
  static let flickSpeed = 500.0
  /// A flick finishes only a swipe already this far along, so a twitch of the fingers opens nothing.
  static let flickProgress = 0.1
  private enum Stage { case waiting, ignored, opening, closing }
  private var swipe: FingerSwipe
  private var x = 0.0, y = 0.0
  private var history: [(time: TimeInterval, delta: Double)] = []
  private var stage = Stage.ignored
  /// The latest swipe went up or down, even with nothing to open or close.
  private var isVertical = false
  /// The fingers first went another way.
  private var turned = false
  /// The landing of a swipe that began over, without a contact that only rests, until its first step.
  private var restartedAt: TimeInterval?
  /// Where each finger touched down.
  private var origins: [Int: CGPoint] = [:]

  init(fingers: Int) { swipe = FingerSwipe(fingers: fingers) }

  var fingers: Int { swipe.fingers }
  var isSlipping: Bool { swipe.isSlipping }
  var isDown: Bool { swipe.isDown }

  /// Every finger left, `time` being when they were last seen.
  mutating func lift(at time: TimeInterval, overviewOpen: Bool) -> OverviewSwipeEvent? {
    guard swipe.isDown else { return nil }
    return update([], time: time, overviewOpen: overviewOpen)
  }

  /// Finishes an active swipe when the event tap is temporarily disabled so the Overview never freezes mid-zoom.
  mutating func cancelIfActive(at time: TimeInterval, overviewOpen: Bool) -> OverviewSwipeEvent? {
    guard isActive else { return nil }
    return update([], time: time, overviewOpen: overviewOpen)
  }

  /// As the last fingers leave a swipe up or down they announce a scroll: the momentum of the swipe goes on
  /// after it, and would move the open Overview.
  mutating func takesScroll(scrollPhase: Int64, momentumPhase: Int64, time: TimeInterval) -> Bool {
    let left = swipe.leftScroll(scrollPhase: scrollPhase, momentumPhase: momentumPhase, time: time)
    return swipe.takesScroll(scrollPhase: scrollPhase, momentumPhase: momentumPhase) || left && isVertical
  }

  /// Whether the Overview follows the fingers.
  var isActive: Bool { stage == .opening || stage == .closing }

  mutating func restart(at time: TimeInterval) {
    swipe.restart()
    restartedAt = time
  }

  /// Leaves the rest of this swipe alone.
  mutating func ignore() { stage = .ignored }

  mutating func update(_ touches: [(id: Int, position: CGPoint)], time: TimeInterval,
    overviewOpen: Bool) -> OverviewSwipeEvent? {
    guard let step = swipe.update(touches, time: time) else { return nil }
    guard step.phase == 2 else {
      if step.phase != 1 || time != restartedAt { restartedAt = nil }
      if step.phase == 1 { isVertical = false }
      origins = Dictionary(touches.map { ($0.id, $0.position) }) { $1 }
      defer { (x, y, history, turned, stage) = (0, 0, [], false, step.phase == 1 ? .waiting : .ignored) }
      guard isActive else { return nil }
      if step.phase == 8 { return .ended(commit: false) }
      let left = ScrollGestureRecognizer.velocity(history, leftAt: swipe.leftAt ?? time, over: Self.velocityHistory)
      let speed = stage == .opening ? -left : left
      let flicked = abs(speed) >= Self.flickSpeed
      return .ended(commit: flicked ? speed > 0 && progress >= Self.flickProgress : progress >= 0.5,
        velocity: speed / Self.travel)
    }
    x += step.dx
    y += step.dy
    // All the travel until the resting contact was told apart: it has no speed, and nothing followed it yet.
    let isReplay = restartedAt != nil
    restartedAt = nil
    ScrollGestureRecognizer.push(isReplay ? 0 : step.dy, at: time, to: &history)
    switch stage {
    case .waiting:
      guard x * x + y * y >= Self.start * Self.start else { return nil }
      if abs(y) > abs(x) { isVertical = true }
      // Up opens, down closes. Landing fingers may lean or dip a little first: the Overview then opens from rest.
      guard abs(y) > abs(x), (y < 0) != overviewOpen else {
        if x * x + y * y >= Self.otherWay * Self.otherWay { stage = .ignored }
        turned = true
        return nil
      }
      if turned || isReplay { y = y < 0 ? -Self.start : Self.start }
      // A resting palm or thumb never moves: wait until every contact has moved the swipe's way, held at
      // the start on the picked axis meanwhile, so a lagging finger opens from rest.
      let up = y < 0
      guard !swipe.isLanding, touches.allSatisfy({ touch in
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
/// Without `TrackpadContacts`, AppKit reads them, and only on the main thread.
func trackpadTouches(
  _ event: CGEvent,
  minFingers: Int = 1,
  active: inout Bool,
  cachedAspect: inout (device: UInt64, value: Double)
) -> (touches: [(id: Int, position: CGPoint)], aspect: Double)? {
  precondition(Thread.isMainThread)
  if let contacts = TrackpadContacts(event) {
    if !active {
      guard contacts.touching.count >= minFingers else { return nil }
      active = true
    } else if contacts.touching.isEmpty {
      active = false
    }
    if contacts.device != cachedAspect.device {
      cachedAspect = (contacts.device, TrackpadContacts.aspect(ofDevice: contacts.device) ?? cachedAspect.value)
    }
    return (contacts.touching, cachedAspect.value)
  }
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
    cachedAspect.value = size.height / size.width
  }
  return (touching.map { (($0.identity as AnyObject).hash, $0.normalizedPosition) }, cachedAspect.value)
}

extension ScrollGestureInput {
  /// A gesture event's touches as one step of a finger swipe, or nil when it is none.
  init?(gesture event: CGEvent, touches: [(id: Int, position: CGPoint)], aspect: Double,
    swipe: inout FingerSwipe, natural: @autoclosure () -> Bool, modifierBits: UInt64, announcedModifierBits: UInt64) {
    guard let step = swipe.update(touches, time: eventSeconds(event.timestamp)) else { return nil }
    if step.phase == 1 { swipe.natural = natural() }
    let sign = swipe.natural ? 1.0 : -1.0
    phase = step.phase
    isLanding = swipe.isLanding
    isAnotherGesture = step.phase == 8
    leftAt = step.phase == 4 ? swipe.leftAt : nil
    dx = step.dx * sign
    // Positions are shares of the trackpad's width and height: the same finger travel counts the same on both axes.
    dy = step.dy * aspect * sign
    let held = sidedModifierBits(event.flags) | announcedModifierBits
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
  private var travel: (id: UInt64, travel: Double)?, taps = true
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
  /// `taps` is false for a wheel: no finger is on the trackpad to feel them.
  func setTravel(_ travel: (id: UInt64, travel: Double), taps: Bool = true) {
    lock.withLock { (self.travel, self.taps) = (travel, taps) }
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
      self.pan?.id == pan.id && self.taps && detent.update(landing: landing, at: ProcessInfo.processInfo.systemUptime)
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
