import AppKit
import CoreGraphics
import DefiModel
import Foundation
import Synchronization
import Testing
@testable import DefiMacOS
@testable import DefiUI

struct ScrollGestureTests {
  private func touch(_ phase: Int64, dx: Double = 0, dy: Double = 0, held: Bool = true,
    at time: TimeInterval) -> ScrollGestureInput {
    ScrollGestureInput(phase: phase, dx: dx, dy: dy, modifierHeld: held, timestamp: time)
  }

  private func momentum(_ phase: Int64, at time: TimeInterval) -> ScrollGestureInput {
    ScrollGestureInput(momentumPhase: phase, dx: -30, modifierHeld: false, timestamp: time)
  }

  @Test
  func `A modified swipe is owned from touch to the end of its momentum`() {
    var recognizer = ScrollGestureRecognizer()
    #expect(recognizer.handle(touch(128, at: 0), enabled: true) == (true, []))
    #expect(recognizer.handle(touch(1, at: 0.01), enabled: true).consumed)
    #expect(recognizer.handle(touch(2, dx: -10, at: 0.02), enabled: true) == (true, []))
    // 16 points decide the axis; the content then starts from rest.
    let lock = recognizer.handle(touch(2, dx: -10, held: false, at: 0.03), enabled: true)
    #expect(lock == (true, [.panBegan(id: 1, vertical: false, location: .zero, timestamp: 0.03)]))
    #expect(recognizer.pan?.travel == 0)
    _ = recognizer.handle(touch(2, dx: -20, at: 0.04), enabled: true)
    _ = recognizer.handle(touch(2, dx: -20, at: 0.05), enabled: true)
    #expect(recognizer.pan?.travel == -40)
    let end = recognizer.handle(touch(4, at: 0.05), enabled: true)
    #expect(end.consumed)
    // Niri's tracker: 40 points over the 20 ms of kept history.
    guard case .panEnded(1, -40, let velocity, 0.05)? = end.actions.first else {
      Issue.record("expected the pan to end, got \(end.actions)")
      return
    }
    #expect(abs(velocity + 2_000) < 0.01)
    #expect(recognizer.handle(momentum(1, at: 0.06), enabled: true).consumed)
    #expect(recognizer.handle(momentum(2, at: 0.07), enabled: true).consumed)
    #expect(recognizer.handle(momentum(3, at: 0.08), enabled: true).consumed)
    #expect(!recognizer.handle(momentum(2, at: 0.09), enabled: true).consumed)
  }

  @Test
  func `Fingers that rest before lifting release without momentum`() {
    var recognizer = ScrollGestureRecognizer()
    _ = recognizer.handle(touch(1, at: 0), enabled: true)
    _ = recognizer.handle(touch(2, dx: -20, at: 0.01), enabled: true)
    _ = recognizer.handle(touch(2, dx: -20, at: 0.02), enabled: true)
    _ = recognizer.handle(touch(2, dx: -20, at: 0.03), enabled: true)
    // 60 ms of rest: a 150 ms window still read a drift of several hundred points per second.
    let end = recognizer.handle(touch(4, at: 0.09), enabled: true)
    #expect(end.actions == [.panEnded(id: 1, travel: -40, velocity: 0, timestamp: 0.09)])
  }

  @Test
  func `Three fingers swipe by how far they moved, through a finger slipping, until they lift`() {
    var swipe = FingerSwipe(fingers: 3)
    let at = { (x: Double, ids: [Int]) in ids.map { (id: $0, position: CGPoint(x: x, y: 0.5)) } }
    let tenth = { (step: (phase: Int64, dx: Double, dy: Double)?) in
      step.map { $0.phase == 2 && abs($0.dx + FingerSwipe.travelPerWidth / 10) < 1e-6 && $0.dy == 0 } == true
    }
    #expect(swipe.update(at(0.5, [1, 2]), time: 0) == nil)
    #expect(swipe.update(at(0.5, [1, 2, 3]), time: 0)! == (1, 0, 0))
    // Fingers moving left reveal what lies right: negative, a tenth of the trackpad.
    #expect(tenth(swipe.update(at(0.4, [1, 2, 3]), time: 0.01)))
    // A finger swapped for another: no jump.
    #expect(swipe.update(at(0.4, [1, 2]) + at(0.9, [4]), time: 0.02) == nil)
    // A finger slipping off for a moment keeps the swipe, which follows those that stayed.
    #expect(tenth(swipe.update(at(0.3, [1, 2]), time: 0.03)))
    #expect(swipe.update(at(0.3, [1, 2]) + at(0.7, [5]), time: 0.04) == nil)
    #expect(tenth(swipe.update(at(0.2, [1, 2]), time: 0.05)))
    // One gone for longer ends the swipe.
    #expect(swipe.update(at(0.2, [1, 2]), time: 0.06) == nil)
    #expect(swipe.update(at(0.2, [1, 2]), time: 0.06 + FingerSwipe.slip)! == (4, 0, 0))
    #expect(swipe.update(at(0.2, [1]), time: 0.3) == nil)
    // Another finger soon after is another gesture, such as the Overview's: it cancels the swipe at once, and
    // none begins while its fingers lift, until they all have.
    _ = swipe.update(at(0.5, [1, 2, 3]), time: 0.35)
    #expect(swipe.update(at(0.5, [1, 2, 3, 4]), time: 0.36)! == (8, 0, 0))
    #expect(swipe.update(at(0.4, [1, 2, 3, 4]), time: 0.37) == nil)
    #expect(swipe.update(at(0.3, [1, 2, 3]), time: 0.38) == nil)
    #expect(swipe.update(at(0.2, [1, 2]), time: 0.39) == nil)
    #expect(swipe.update([], time: 0.395) == nil)
    // Lifting them all ends it at once, even one after the other.
    _ = swipe.update(at(0.5, [1, 2, 3]), time: 0.4)
    #expect(swipe.update([], time: 0.41)! == (4, 0, 0))
    _ = swipe.update(at(0.5, [1, 2, 3]), time: 0.5)
    #expect(swipe.update(at(0.5, [1]), time: 0.51) == nil)
    #expect(swipe.update([], time: 0.52)! == (4, 0, 0))
    // Fingers that have not moved yet still wait for one more, however late it lands.
    _ = swipe.update(at(0.5, [1, 2, 3]), time: 1)
    #expect(swipe.update(at(0.5, [1, 2, 3, 4]), time: 1.4)! == (8, 0, 0))
    _ = swipe.update([], time: 1.5)
    // A thumb brushing a swipe under way neither ends it nor slows it, and lifting around it starts no other.
    _ = swipe.update(at(0.6, [1, 2, 3]), time: 2)
    #expect(tenth(swipe.update(at(0.5, [1, 2, 3]), time: 2.1)))
    let thumb = at(0.9, [4])
    #expect(tenth(swipe.update(at(0.4, [1, 2, 3]) + thumb, time: 2.2)))
    #expect(tenth(swipe.update(at(0.3, [1, 2, 3]) + thumb, time: 2.21)))
    #expect(swipe.update(at(0.3, [1, 2]) + thumb, time: 2.22) == nil)
    #expect(swipe.update(at(0.3, [1, 2]) + thumb, time: 2.22 + FingerSwipe.slip)! == (4, 0, 0))
    #expect(swipe.update(at(0.2, [1, 2]) + thumb, time: 2.4) == nil)
    _ = swipe.update([], time: 2.5)
    // Fingers whose lift was never seen are not the next swipe's.
    _ = swipe.update(at(0.5, [1, 2, 3]), time: 3)
    #expect(swipe.update(at(0.9, [5, 6, 7]), time: 4)! == (4, 0, 0))
    #expect(swipe.update(at(0.9, [5, 6, 7]), time: 4.01)! == (1, 0, 0))
  }

  /// One finger count per 8 ms, moving 0.6% of the trackpad times the direction vector, or resting when negative.
  struct Hand: CustomTestStringConvertible, Sendable {
    let testDescription: String
    let strip: Int, overview: Int
    let fingers: [Int]
    /// A thumb rests on the trackpad from the first finger to the last.
    var thumb = false
    var direction = CGPoint(x: 0, y: 1)
    var aspect = 1.0
    var overviewOpen = false
    var missionControl = false
    /// How the hand moves for its first steps, before `direction`.
    var lead: (steps: Int, direction: CGPoint)?
    let asks: [String]
  }

  private static func hands() -> [Hand] {
    func hold(_ count: Int, _ steps: Int) -> [Int] { Array(repeating: count, count: steps) }
    return [
      Hand(testDescription: "four shared fingers up", strip: 4, overview: 4, fingers: hold(4, 20) + [0],
        asks: ["open", "settle"]),
      Hand(testDescription: "four shared fingers down in Overview", strip: 4, overview: 4, fingers: hold(4, 20) + [0],
        direction: CGPoint(x: 0, y: -1), overviewOpen: true, asks: ["close", "settle"]),
      Hand(testDescription: "four shared fingers flick sideways on a wide trackpad", strip: 4, overview: 4, fingers: hold(4, 5) + [0],
        direction: CGPoint(x: 4, y: 4.8), aspect: 0.6, asks: ["pan", "release"]),
      Hand(testDescription: "four shared fingers just short of a diagonal on a wide trackpad", strip: 4, overview: 4,
        fingers: hold(4, 30) + [0], direction: CGPoint(x: 0.24, y: 0.377), aspect: 0.6, asks: ["pan", "release"]),
      Hand(testDescription: "four shared fingers sideways after dipping up", strip: 4, overview: 4, fingers: hold(4, 20) + [0],
        direction: CGPoint(x: 1, y: 0), lead: (2, CGPoint(x: 0, y: 1)), asks: ["pan", "release"]),
      Hand(testDescription: "four shared fingers sideways after dipping down", strip: 4, overview: 4, fingers: hold(4, 20) + [0],
        direction: CGPoint(x: 1, y: 0), lead: (2, CGPoint(x: 0, y: -1)), asks: ["pan", "release"]),
      Hand(testDescription: "four shared fingers up after leaning sideways", strip: 4, overview: 4, fingers: hold(4, 30) + [0],
        aspect: 0.6, lead: (2, CGPoint(x: 1, y: 0)), asks: ["open", "settle"]),
      Hand(testDescription: "four shared fingers turning sideways once the Overview follows", strip: 4, overview: 4,
        fingers: hold(4, 30) + [0], direction: CGPoint(x: 1, y: 0), aspect: 0.6, lead: (5, CGPoint(x: 0, y: 1)),
        asks: ["open", "settle"]),
      Hand(testDescription: "four shared fingers sideways in Overview after dipping down", strip: 4, overview: 4,
        fingers: hold(4, 20) + [0], direction: CGPoint(x: 1, y: 0), overviewOpen: true, lead: (2, CGPoint(x: 0, y: -1)),
        asks: ["scroll"]),
      Hand(testDescription: "four shared fingers down in Overview after leaning sideways", strip: 4, overview: 4,
        fingers: hold(4, 30) + [0], direction: CGPoint(x: 0, y: -1), aspect: 0.6, overviewOpen: true,
        lead: (2, CGPoint(x: 1, y: 0)), asks: ["close", "settle"]),
      Hand(testDescription: "macOS owns four fingers up", strip: 4, overview: 4, fingers: hold(4, 20) + [0],
        missionControl: true, asks: []),
      Hand(testDescription: "four shared fingers sideways after dipping up, which macOS owns", strip: 4, overview: 4,
        fingers: hold(4, 20) + [0], direction: CGPoint(x: 1, y: 0), missionControl: true, lead: (2, CGPoint(x: 0, y: 1)),
        asks: ["pan", "release"]),
      Hand(testDescription: "three shared fingers down outside Overview", strip: 3, overview: 3, fingers: hold(3, 20) + [0],
        direction: CGPoint(x: 0, y: -1), asks: []),
      Hand(testDescription: "three fingers", strip: 3, overview: 4, fingers: hold(3, 20) + [0],
        asks: ["pan", "release"]),
      Hand(testDescription: "a three-finger flick", strip: 3, overview: 4, fingers: hold(3, 9) + [2, 0],
        asks: ["pan", "release"]),
      Hand(testDescription: "a flick over before its fingers settled", strip: 3, overview: 4, fingers: hold(3, 4) + [0],
        asks: ["pan", "release"]),
      Hand(testDescription: "that flick, whose lift macOS leaves out", strip: 3, overview: 4, fingers: hold(3, 4),
        asks: ["pan", "release"]),
      Hand(testDescription: "four fingers landing 32 ms apart", strip: 3, overview: 4, fingers: [1, 2] + hold(3, 4) + hold(4, 20) + [2, 0],
        asks: ["open", "settle"]),
      Hand(testDescription: "four fingers landing 80 ms apart", strip: 3, overview: 4, fingers: hold(3, 10) + hold(4, 20) + [0],
        asks: ["pan", "return", "open", "settle"]),
      Hand(testDescription: "a fourth finger joining three at rest", strip: 3, overview: 4, fingers: hold(-3, 40) + hold(4, 20) + [0],
        asks: ["open", "settle"]),
      Hand(testDescription: "a thumb brushing a three-finger swipe", strip: 3, overview: 4, fingers: hold(3, 25) + hold(4, 10) + hold(3, 10) + [0],
        asks: ["pan", "release"]),
      Hand(testDescription: "four fingers, the Overview on three", strip: 4, overview: 3, fingers: hold(3, 4) + hold(4, 20) + [3, 0],
        asks: ["pan", "release"]),
      Hand(testDescription: "a thumb brushing the Overview's three", strip: 4, overview: 3, fingers: hold(3, 25) + hold(4, 20) + [0],
        asks: ["open", "settle"]),
      Hand(testDescription: "four fingers beside a resting thumb", strip: 3, overview: 4, fingers: [1, 2, 3] + hold(4, 30) + [0], thumb: true,
        asks: ["open", "settle"]),
      Hand(testDescription: "three fingers beside a resting thumb", strip: 3, overview: 4, fingers: [1, 2] + hold(3, 30) + [0], thumb: true,
        asks: ["pan", "release"]),
      Hand(testDescription: "two fingers scrolling beside a resting thumb", strip: 3, overview: 4, fingers: hold(2, 30) + [0], thumb: true,
        asks: []),
      Hand(testDescription: "the Overview's three beside a resting thumb", strip: 4, overview: 3, fingers: [1, 2] + hold(3, 30) + [0], thumb: true,
        asks: ["open", "settle"]),
      Hand(testDescription: "two fingers resting after the third lifts", strip: 3, overview: 4, fingers: hold(3, 20) + [-2],
        asks: ["pan", "release"]),
    ]
  }

  @Test(arguments: hands())
  func `A hand on the trackpad gets one gesture, from its landing to its lift`(hand: Hand) throws {
    let asks = Mutex<[String]>([])
    let clock = TouchClock()
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: 0, scrollGestureFingers: hand.strip,
      systemSwipes: { _ in (false, hand.missionControl) }, overviewGestureFingers: hand.overview,
      deliverOverviewSwipe: { swipe in
        switch swipe {
        case .began(let opening): asks.withLock { $0.append(opening ? "open" : "close") }
        case .scrolled: asks.withLock { if $0.last != "scroll" { $0.append("scroll") } }
        case .ended: asks.withLock { $0.append("settle") }
        default: break
        }
      },
      deliverScrollGesture: { action in
        switch action {
        // The display it moves is the pointer's.
        case .panBegan(_, _, let location, _): asks.withLock { $0.append(location == CGPoint(x: 700, y: 300) ? "pan" : "pan at \(location)") }
        case .panEnded: asks.withLock { $0.append("release") }
        case .panCancelled: asks.withLock { $0.append("return") }
        default: asks.withLock { $0.append("step") }
        }
      },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in }, uptime: { clock.uptime }, afterPendingTouches: clock.after)
    monitor.setOverviewModeEnabled(hand.overviewOpen)
    var position = CGPoint(x: 0.3, y: 0.2)
    for (step, count) in hand.fingers.enumerated() {
      clock.advance(by: 0.008)
      if count > 0 {
        // The first step lands the fingers.
        let direction = hand.lead.flatMap { step <= $0.steps ? $0.direction : nil } ?? hand.direction
        position.x += 0.006 * direction.x
        position.y += 0.006 * direction.y
      }
      let event = try #require(CGEvent(source: nil))
      event.timestamp = clock.stamp
      event.location = CGPoint(x: 700, y: 300)
      let thumb = hand.thumb && count != 0 ? [(id: 9, position: CGPoint(x: 0.2, y: 0.1))] : []
      monitor.follow(event, touches: thumb + (0..<abs(count)).map { (id: $0, position: CGPoint(x: position.x + Double($0) * 0.1, y: position.y)) },
        aspect: hand.aspect, modifierBits: 0, announcedModifierBits: 0)
    }
    clock.advance(by: 1)
    #expect(asks.withLock { $0 } == hand.asks)
  }

  /// Time for a lift the trackpad leaves unsaid: `advance` runs what the monitor put off until then.
  private final class TouchClock: @unchecked Sendable {
    let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    private(set) var now = 0.0
    private var pending: [(due: Double, body: () -> Void)] = []
    var stamp: UInt64 { start + UInt64(now * 1_000_000_000) }
    var uptime: Double { Double(stamp) / 1_000_000_000 }

    func after(_ delay: TimeInterval, _ body: @escaping () -> Void) { pending.append((now + delay, body)) }

    func advance(by seconds: Double) {
      let end = now + seconds
      while let next = pending.indices.min(by: { pending[$0].due < pending[$1].due }), pending[next].due <= end {
        let (due, body) = pending.remove(at: next)
        now = max(now, due)
        body()
      }
      now = end
    }
  }

  /// macOS reports the touches of a hand until it lifts, then nothing: in a recording of 24 swipes, one had an empty touch event.
  @Test
  func `A swipe ends as its fingers leave, though macOS never says so`() throws {
    let events = Mutex<[OverviewSwipeEvent]>([])
    let clock = TouchClock()
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, systemSwipes: { _ in (false, false) }, overviewGestureFingers: 3,
      deliverOverviewSwipe: { event in events.withLock { $0.append(event) } },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in },
      uptime: { clock.uptime }, afterPendingTouches: clock.after)
    var y = 0.2
    /// One report every 8 ms, `step` further up each time.
    func touch(_ fingers: Int, reports: Int, step: Double) throws {
      for _ in 0..<reports {
        clock.advance(by: 0.008)
        y += step
        let event = try #require(CGEvent(source: nil))
        event.timestamp = clock.stamp
        monitor.follow(event, touches: (0..<fingers).map { (id: $0, position: CGPoint(x: 0.3 + Double($0) * 0.1, y: y)) },
          aspect: 1, modifierBits: nil, announcedModifierBits: 0)
      }
    }
    func scrollEnds() throws {
      let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0))
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 4)
      event.timestamp = clock.stamp
      _ = monitor.intercept(type: .scrollWheel, event: event)
    }
    /// How the swipe ended since the last call, nil while it runs.
    func end() -> (commit: Bool, velocity: Double)? {
      let last = events.withLock { events in defer { events = [] }; return events.last }
      if case .ended(let commit, let velocity)? = last { return (commit, velocity) }
      return nil
    }
    // All three leave at once: the end of macOS's own scroll ends the flick, at the speed it had.
    try touch(3, reports: 12, step: 0.01)
    clock.advance(by: 0.01)
    try scrollEnds()
    clock.advance(by: 0.07)
    let flick = try #require(end())
    #expect(flick.commit)
    #expect(flick.velocity > 1)
    // One was seen leaving, just before that scroll ended or just after: nothing is left to wait for.
    for scrollFirst in [false, true] {
      clock.advance(by: 1)
      try touch(3, reports: 12, step: 0.01)
      if scrollFirst { try scrollEnds() }
      try touch(1, reports: 1, step: 0)
      if !scrollFirst { try scrollEnds() }
      clock.advance(by: 0)
      let uneven = try #require(end())
      #expect(uneven.commit)
      #expect(uneven.velocity > 1)
    }
    // That scroll also ends under fingers that stay: the Overview keeps following them.
    clock.advance(by: 1)
    try touch(3, reports: 12, step: 0.006)
    try scrollEnds()
    try touch(3, reports: 20, step: 0.0001)
    #expect(end() == nil)
    // Without it, silence ends the swipe instead of leaving the Overview halfway.
    clock.advance(by: 0.51)
    #expect(end()?.commit == false)
    // A hand set aside for its fourth finger does not take the next one with it.
    try touch(4, reports: 10, step: 0.01)
    try scrollEnds()
    clock.advance(by: 0.3)
    #expect(end() == nil)
    try touch(2, reports: 1, step: 0)
    try touch(3, reports: 12, step: 0.01)
    try scrollEnds()
    clock.advance(by: 0.07)
    #expect(end()?.commit == true)
  }

  /// Recorded on a trackpad: the momentum of a fast swipe outlives the lift, and the last finger to leave
  /// announces another scroll, phase 128, in the middle of it.
  @Test(arguments: [true, false])
  func `The momentum of an Overview swipe stays out of the Overview`(scrollEndsFirst: Bool) throws {
    let clock = TouchClock()
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, systemSwipes: { _ in (false, false) }, overviewGestureFingers: 3,
      deliverOverviewSwipe: { _ in },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in },
      uptime: { clock.uptime }, afterPendingTouches: clock.after)
    func touch(_ fingers: Int, reports: Int, step: CGVector) throws {
      for report in 1...reports {
        clock.advance(by: 0.008)
        let event = try #require(CGEvent(source: nil))
        event.timestamp = clock.stamp
        let position = CGPoint(x: 0.3 + step.dx * Double(report), y: 0.2 + step.dy * Double(report))
        monitor.follow(event, touches: (0..<fingers).map { (id: $0, position: CGPoint(x: position.x + Double($0) * 0.1, y: position.y)) },
          aspect: 1, modifierBits: nil, announcedModifierBits: 0)
      }
    }
    func reachesOverview(_ phase: Int64, momentum: Int64 = 0) throws -> Bool {
      clock.advance(by: 0.008)
      let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 9, wheel2: 0, wheel3: 0))
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
      event.timestamp = clock.stamp
      return monitor.intercept(type: .scrollWheel, event: event) != nil
    }
    func reachingAfterLift() throws -> [Bool] {
      if scrollEndsFirst { #expect(try !reachesOverview(4)) }
      try touch(2, reports: 1, step: .zero)
      if !scrollEndsFirst { #expect(try !reachesOverview(4)) }
      return try [reachesOverview(0, momentum: 1), reachesOverview(0, momentum: 2), reachesOverview(128),
        reachesOverview(0, momentum: 2), reachesOverview(0, momentum: 3)]
    }
    try touch(3, reports: 12, step: CGVector(dx: 0, dy: 0.01))
    #expect(try !reachesOverview(2))
    #expect(try reachingAfterLift() == Array(repeating: false, count: 5))
    // Nor does the momentum of another swipe up, which has nothing left to open.
    monitor.setOverviewModeEnabled(true)
    clock.advance(by: 1)
    try touch(3, reports: 12, step: CGVector(dx: 0, dy: 0.01))
    #expect(try reachingAfterLift() == Array(repeating: false, count: 5))
    monitor.setOverviewModeEnabled(false)
    // A wheel step and a scroll begun later are the user's.
    #expect(try reachesOverview(0))
    clock.advance(by: 0.3)
    #expect(try reachesOverview(1))
    #expect(try reachesOverview(2))
    #expect(try reachesOverview(0, momentum: 2))
    // Two fingers that stay past the slip scroll on with the scroll the swipe took.
    clock.advance(by: 1)
    try touch(3, reports: 12, step: CGVector(dx: 0, dy: 0.01))
    try touch(2, reports: 1, step: .zero)
    #expect(try !reachesOverview(1))
    clock.advance(by: 0.3)
    #expect(try !reachesOverview(2))
    // A sideways swipe is not the Overview's.
    clock.advance(by: 1)
    try touch(3, reports: 12, step: CGVector(dx: 0.02, dy: 0))
    #expect(try reachingAfterLift() == [false, false, true, true, true])
  }

  @Test
  func `The Overview follows fingers up and down, and the release finishes their way`() {
    let at = { (y: Double, x: Double, count: Int) in
      (1...count).map { (id: $0, position: CGPoint(x: x, y: y)) } }
    var swipe = OverviewSwipe(fingers: 4)
    var time = 0.0
    func move(_ y: Double, _ x: Double = 0.5, count: Int = 4, open: Bool = false, after: Double = 0.01)
      -> OverviewSwipeEvent? {
      time += after
      return swipe.update(at(y, x, count), time: time, overviewOpen: open)
    }
    func progress(_ event: OverviewSwipeEvent?) -> Double? {
      if case .changed(let progress) = event { progress } else { nil }
    }
    func ended(_ event: OverviewSwipeEvent?) -> (commit: Bool, velocity: Double)? {
      if case .ended(let commit, let velocity) = event { (commit, velocity) } else { nil }
    }
    func lift(open: Bool = false, after: Double = 0.01) -> OverviewSwipeEvent? {
      time += after
      return swipe.update([], time: time, overviewOpen: open)
    }
    let along = { (travel: Double) in (travel - OverviewSwipe.start) / OverviewSwipe.travel }
    // Up begins opening once the axis is picked, then follows the fingers.
    #expect(move(0.5) == nil)
    #expect(move(0.502) == nil)
    #expect(move(0.51) == nil)
    #expect(move(0.53) == .began(opening: true))
    #expect(progress(move(0.55)).map { abs($0 - along(150)) < 1e-9 } == true)
    #expect(move(0.9) == .changed(progress: 1))
    // Still moving up: a flick finishes it, and hands its speed to the rest of the zoom.
    let flick = ended(lift())
    #expect(flick?.commit == true)
    #expect((flick?.velocity ?? 0) > 1)
    // A short swipe up that stops before halfway goes back.
    _ = move(0.5); _ = move(0.53); _ = move(0.55)
    #expect(lift(after: 0.2) == .ended(commit: false))
    // Fingers that rested over 50 ms before lifting hand over no speed.
    _ = move(0.5); _ = move(0.53); _ = move(0.7)
    #expect(lift(after: 0.06) == .ended(commit: true, velocity: 0))
    // A twitch flicked up goes back too: too little of the swipe to finish.
    _ = move(0.5); _ = move(0.53); _ = move(0.535)
    #expect(ended(lift())?.commit == false)
    // Even past the end, fingers flicked back down go back.
    for y in [0.5, 0.53, 0.75, 0.73, 0.71, 0.69, 0.67] { _ = move(y) }
    let back = ended(lift())
    #expect(back?.commit == false)
    #expect((back?.velocity ?? 0) < 0)
    // A finger slipping off for a moment keeps the swipe following; one gone for longer ends it.
    _ = move(0.5); _ = move(0.53); _ = move(0.6)
    #expect(progress(move(0.62, count: 2)).map { abs($0 - along(360)) < 1e-9 } == true)
    #expect(progress(move(0.64)).map { abs($0 - along(420)) < 1e-9 } == true)
    #expect(progress(move(0.66)).map { abs($0 - along(480)) < 1e-9 } == true)
    #expect(progress(move(0.68, count: 2)).map { abs($0 - along(540)) < 1e-9 } == true)
    #expect(move(0.68, count: 2, after: FingerSwipe.slip + 0.01) == .ended(commit: true))
    _ = lift()
    // Fingers that rest through the rest of a slip release without momentum: short of halfway, it goes back.
    _ = move(0.5); _ = move(0.53); _ = move(0.56)
    _ = move(0.59, count: 3); _ = move(0.6, count: 3)
    #expect(move(0.6, count: 3, after: FingerSwipe.slip) == .ended(commit: false))
    _ = lift()
    // Fingers that leave one after the other keep the speed they had as the first one left.
    _ = move(0.5); _ = move(0.53); _ = move(0.56)
    _ = move(0.56, count: 3, after: 0.02); _ = move(0.56, count: 1, after: 0.03)
    let uneven = ended(lift(after: 0.03))
    #expect(uneven?.commit == true)
    #expect((uneven?.velocity ?? 0) > 1)
    // Down closes an open Overview; down while closed asks nothing.
    _ = move(0.5, open: true)
    #expect(move(0.47, open: true) == .began(opening: false))
    #expect(progress(move(0.4, open: true)).map { abs($0 - along(300)) < 1e-9 } == true)
    #expect(ended(lift(open: true))?.commit == true)
    _ = move(0.5)
    #expect(move(0.4) == nil)
    #expect(lift() == nil)
    // A sideways swipe asks nothing, even if it later turns vertical.
    _ = move(0.5)
    #expect(move(0.5, 0.6) == nil)
    #expect(move(0.7, 0.6) == nil)
    #expect(lift() == nil)
    // Fingers that lean sideways or dip as they land still open it, from rest.
    for (x, y) in [(0.53, 0.5), (0.5, 0.47)] {
      _ = move(0.5)
      #expect(move(y, x) == nil)
      #expect(move(0.56, x) == .began(opening: true))
      #expect(progress(move(0.58, x)).map { abs($0 - along(140)) < 1e-9 } == true)
      _ = lift()
    }
    // A palm resting beside fingers that swipe up opens nothing: it never moves.
    let palm = (id: 4, position: CGPoint(x: 0.9, y: 0.02))
    func moveBeside(_ y: Double, _ x: Double = 0.5, still: (id: Int, position: CGPoint)) -> OverviewSwipeEvent? {
      time += 0.01
      return swipe.update(at(y, x, 3) + [still], time: time, overviewOpen: false)
    }
    for y in [0.5, 0.55, 0.6, 0.7] { #expect(moveBeside(y, still: palm) == nil) }
    #expect(lift() == nil)
    // A finger that starts late opens once it follows, from rest, even after the others drifted sideways.
    let late = { (y: Double) in (id: 4, position: CGPoint(x: 0.9, y: y)) }
    #expect(moveBeside(0.5, still: late(0.5)) == nil)
    #expect(moveBeside(0.6, still: late(0.5)) == nil)
    for x in [0.51, 0.52, 0.53, 0.54] { #expect(moveBeside(0.6, x, still: late(0.5)) == nil) }
    #expect(moveBeside(0.62, 0.54, still: late(0.52)) == .began(opening: true))
    #expect(progress(moveBeside(0.64, 0.54, still: late(0.54))).map { abs($0 - along(200)) < 1e-9 } == true)
    _ = lift()
    // A finger more makes it another gesture: the Overview goes back, however fast or far the swipe was.
    _ = move(0.5); _ = move(0.53); _ = move(0.8)
    #expect(move(0.82, count: 5) == .ended(commit: false))
    _ = lift()
    // Three fingers are not the Overview's, unless it is set to three.
    #expect(move(0.5, count: 3) == nil)
    #expect(move(0.7, count: 3) == nil)
    var three = OverviewSwipe(fingers: 3)
    _ = three.update(at(0.5, 0.5, 3), time: 0, overviewOpen: false)
    // A fourth finger may still land: the Overview opens once it would have, from rest.
    #expect(three.update(at(0.6, 0.5, 3), time: 0.01, overviewOpen: false) == nil)
    #expect(three.update(at(0.61, 0.5, 3), time: FingerSwipe.landing, overviewOpen: false) == .began(opening: true))
    #expect(progress(three.update(at(0.62, 0.5, 3), time: 0.05, overviewOpen: false)).map { abs($0 - along(140)) < 1e-9 } == true)
    // Told apart from a resting thumb after a slow start, it opens from rest, and that start is no flick.
    var beside = OverviewSwipe(fingers: 3)
    beside.restart(at: 0)
    _ = beside.update(at(0.5, 0.5, 3), time: 0, overviewOpen: false)
    #expect(beside.update(at(0.55, 0.5, 3), time: 0.25, overviewOpen: false) == .began(opening: true))
    #expect(progress(beside.update(at(0.552, 0.5, 3), time: 0.26, overviewOpen: false)).map { abs($0 - along(86)) < 1e-9 } == true)
    #expect(ended(beside.update([], time: 0.27, overviewOpen: false)).map { $0.velocity < 1 } == true)
    // That start was another count's: the next swipe follows from its first step.
    beside.restart(at: 0.3)
    #expect(beside.update(at(0.5, 0.5, 4), time: 0.3, overviewOpen: false) == nil)
    _ = beside.update([], time: 0.4, overviewOpen: false)
    _ = beside.update(at(0.5, 0.5, 3), time: 0.5, overviewOpen: false)
    #expect(beside.update(at(0.55, 0.5, 3), time: 0.55, overviewOpen: false) == .began(opening: true))
    #expect(progress(beside.update(at(0.56, 0.5, 3), time: 0.56, overviewOpen: false)).map { abs($0 - along(180)) < 1e-9 } == true)
  }

  /// What a three-finger swipe to the left asks for, one step per `milliseconds`, at 6 points a millisecond.
  private func leftSwipe(_ milliseconds: [Double], lifting: [Int] = [0])
    -> (actions: [ScrollGestureAction], travels: [Double]) {
    var swipe = FingerSwipe(fingers: 3), recognizer = ScrollGestureRecognizer()
    let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    var x = 0.9, last = 0.0, actions: [ScrollGestureAction] = [], travels: [Double] = []
    func step(_ ids: [Int], at milliseconds: Double) {
      guard let event = CGEvent(source: nil) else { return }
      event.timestamp = start + UInt64(milliseconds * 1_000_000)
      guard let input = ScrollGestureInput(gesture: event, touches: ids.map { (id: $0, position: CGPoint(x: x, y: 0.5)) },
        aspect: 1, swipe: &swipe, natural: true, modifierBits: 0, announcedModifierBits: 0) else { return }
      actions += recognizer.handle(input, enabled: true).actions
      if let pan = recognizer.pan { travels.append(pan.travel) }
    }
    for time in milliseconds {
      x -= (time - last) * 6 / FingerSwipe.travelPerWidth
      last = time
      step([0, 1, 2], at: time)
    }
    for (index, count) in lifting.enumerated() { step(Array(0..<count), at: last + Double(index) * 25) }
    return (actions, travels)
  }

  @Test
  func `The strip catches up with fingers that moved while they landed, without a jump`() {
    let travels = leftSwipe(stride(from: 0, through: 200, by: 8).map { $0 }).travels
    // It starts from rest, and never moves twice as fast as the fingers.
    #expect(travels.first == 0)
    #expect(zip(travels, travels.dropFirst()).allSatisfy { $1 < $0 && $0 - $1 < 2 * 48 })
    // In the end only the travel that picked the axis is left out.
    #expect(abs((travels.last ?? 0) + 200 * 6 - ScrollGestureRecognizer.axisLock) < 1)
    // However short the swipe, it ends as far as the fingers went.
    for length in [24.0, 48, 64, 88, 200] {
      guard case .panEnded(_, let travel, _, _)? = leftSwipe(Array(stride(from: 0, through: length, by: 8))).actions.last else {
        Issue.record("a \(length) ms swipe must end its pan")
        continue
      }
      #expect(abs(travel + length * 6 - ScrollGestureRecognizer.axisLock) < 1, "\(length) ms")
    }
    // Fingers that turn back undo what it still owed them first: it ends where it was drawn.
    var recognizer = ScrollGestureRecognizer(), drawn = 0.0
    for (index, dx) in [0.0, -30, -30, -30, 0, 30, 30, 30].enumerated() {
      var input = ScrollGestureInput(phase: index == 0 ? 1 : 2, dx: dx, modifierHeld: true, timestamp: Double(index) * 0.008)
      input.isLanding = index < 4
      _ = recognizer.handle(input, enabled: true)
      drawn = recognizer.pan?.travel ?? 0
    }
    #expect(drawn == ScrollGestureRecognizer.axisLock)
    #expect(recognizer.handle(ScrollGestureInput(phase: 4, modifierHeld: true, timestamp: 0.064), enabled: true).actions
      .contains { if case .panEnded(_, drawn, _, _) = $0 { true } else { false } })
  }

  @Test
  func `A swipe beside a resting thumb needs the modifier as its fingers land`() throws {
    let bits = CGEventFlags.maskControl.rawValue
    func pans(heldFor held: Range<Int>) throws -> Bool {
      let panned = Mutex(false)
      let monitor = InputMonitor(
        bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
        tracksPointerWindowTransitions: false, scrollGestureModifierBits: bits, scrollGestureFingers: 3,
        systemSwipes: { _ in (false, false) },
        deliverScrollGesture: { if case .panBegan = $0 { panned.withLock { $0 = true } } },
        deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
      let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      for step in 0...30 {
        let event = try #require(CGEvent(source: nil))
        event.timestamp = start + UInt64(step) * 8_000_000
        event.flags = held.contains(step) ? .maskControl : []
        let fingers = (0..<3).map { (id: $0, position: CGPoint(x: 0.9 - Double(step) * 0.01, y: 0.3 + Double($0) * 0.1)) }
        monitor.follow(event, touches: fingers + [(id: 9, position: CGPoint(x: 0.1, y: 0.1))], aspect: 1,
          modifierBits: bits, announcedModifierBits: 0)
      }
      return panned.withLock { $0 }
    }
    #expect(try pans(heldFor: 0..<2))
    #expect(try !pans(heldFor: 2..<31))
  }

  @Test
  func `An Overview closed under a swipe that scrolls it opens again with the next`() throws {
    let events = Mutex<[OverviewSwipeEvent]>([])
    let clock = TouchClock()
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: 0, scrollGestureFingers: 4,
      systemSwipes: { _ in (false, false) }, overviewGestureFingers: 3,
      deliverOverviewSwipe: { event in events.withLock { $0.append(event) } },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in },
      uptime: { clock.uptime }, afterPendingTouches: clock.after)
    var y = 0.2
    func touch(_ fingers: Int, reports: Int) throws {
      for _ in 0..<reports {
        clock.advance(by: 0.008)
        y += 0.01
        let event = try #require(CGEvent(source: nil))
        event.timestamp = clock.stamp
        monitor.follow(event, touches: (0..<fingers).map { (id: $0, position: CGPoint(x: 0.3 + Double($0) * 0.1, y: y)) },
          aspect: 1, modifierBits: 0, announcedModifierBits: 0)
      }
    }
    monitor.setOverviewModeEnabled(true)
    try touch(4, reports: 20)
    #expect(events.withLock { $0.contains { if case .scrolled = $0 { true } else { false } } })
    monitor.setOverviewModeEnabled(false)
    clock.advance(by: 1)
    try touch(3, reports: 12)
    #expect(events.withLock { $0.contains(.began(opening: true)) })
  }

  /// A thumb that lands on a running swipe is set aside without replaying the start, which would send it back.
  @Test
  func `A thumb brushing a running swipe leaves its travel steady`() throws {
    let asked = Mutex<[ScrollGestureAction]>([])
    func swipe(thumb: Int?) throws -> [String] {
      asked.withLock { $0 = [] }
      let monitor = InputMonitor(
        bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
        tracksPointerWindowTransitions: false, scrollGestureModifierBits: 0, scrollGestureFingers: 3,
        systemSwipes: { _ in (false, false) }, deliverScrollGesture: { action in asked.withLock { $0.append(action) } },
        deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
      let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      for step in 0...50 {
        let event = try #require(CGEvent(source: nil))
        event.timestamp = start + UInt64(step) * 8_000_000
        var touches = (0..<3).map { (id: $0, position: CGPoint(x: 0.9 - Double(step) * 0.01, y: 0.3 + Double($0) * 0.1)) }
        if let thumb, step >= thumb { touches.append((id: 9, position: CGPoint(x: 0.1, y: 0.1))) }
        monitor.follow(event, touches: step == 50 ? [] : touches, aspect: 1, modifierBits: 0, announcedModifierBits: 0)
      }
      return asked.withLock { $0.map { action in
        switch action {
        case .panBegan: "began"
        case .panEnded(_, let travel, let velocity, _): "ended \(travel.rounded()) at \(velocity.rounded())"
        default: "other"
        }
      } }
    }
    let alone = try swipe(thumb: nil)
    #expect(alone.count == 2)
    for step in 25..<50 { #expect(try swipe(thumb: step) == alone, "thumb at report \(step)") }
  }

  @Test
  func `Fingers leaving the strip one after the other hand over the speed the first one left at`() {
    func speed(_ actions: [ScrollGestureAction]) -> Double? {
      if case .panEnded(_, _, let velocity, _) = actions.last { velocity } else { nil }
    }
    let steps = stride(from: 0.0, through: 200, by: 8).map { $0 }
    let together = speed(leftSwipe(steps).actions) ?? 0
    #expect(together < -5_000)
    #expect(speed(leftSwipe(steps, lifting: [2, 1, 1, 0]).actions).map { abs($0 - together) < 600 } == true)
  }

  @Test
  func `The same finger travel counts the same sideways and vertically, whatever the trackpad's shape`() throws {
    let event = try #require(CGEvent(source: nil))
    var swipe = FingerSwipe(fingers: 3)
    func step(_ x: Double, _ y: Double) -> ScrollGestureInput? {
      ScrollGestureInput(gesture: event, touches: (1...3).map { (id: $0, position: CGPoint(x: x, y: y)) },
        aspect: 0.5, swipe: &swipe, natural: true, modifierBits: 0, announcedModifierBits: 0)
    }
    _ = step(0.5, 0.5)
    // A trackpad twice as wide as tall: a fifth of its height is a tenth of its width.
    let input = try #require(step(0.4, 0.3))
    #expect(abs(input.dx + FingerSwipe.travelPerWidth / 10) < 1e-6)
    #expect(abs(input.dy - FingerSwipe.travelPerWidth / 10) < 1e-6)
  }

  @Test
  func `Without natural scrolling a finger swipe moves the other way, as macOS's direction stood when it began`() throws {
    let event = try #require(CGEvent(source: nil))
    var swipe = FingerSwipe(fingers: 3)
    var natural = false
    func step(_ x: Double, _ y: Double) -> ScrollGestureInput? {
      ScrollGestureInput(gesture: event, touches: (1...3).map { (id: $0, position: CGPoint(x: x, y: y)) },
        aspect: 1, swipe: &swipe, natural: natural, modifierBits: 0, announcedModifierBits: 0)
    }
    _ = step(0.5, 0.5)
    natural = true
    let input = try #require(step(0.6, 0.6))
    #expect(input.dx < 0 && input.dy > 0)
  }

  @Test func aScrollLeftByLiftingFingersIsNotNewerInput() {
    let at = { (count: Int) in (1...count).map { (id: $0, position: CGPoint(x: 0.5, y: 0.5)) } }
    var swipe = FingerSwipe(fingers: 3)
    // As the taps do: a scroll the active one takes never reaches the passive one, which counts input.
    func isInput(_ phase: Int64, _ time: TimeInterval) -> Bool {
      !swipe.takesScroll(scrollPhase: phase, momentumPhase: 0)
        && !swipe.leftScroll(scrollPhase: phase, momentumPhase: 0, time: time)
    }
    #expect(isInput(1, 0))
    _ = swipe.update(at(3), time: 1)
    #expect(!isInput(2, 1.05))
    _ = swipe.update([], time: 1.1)
    #expect(!isInput(1, 1.12))
    #expect(!isInput(4, 1.5))
    // A wheel step, and a scroll begun later, are the user's.
    #expect(isInput(0, 1.12))
    #expect(isInput(1, 1.6))
    #expect(isInput(2, 1.7))
    // Two fingers stay after the third lifts: their scroll begins within the slip and outlasts it.
    _ = swipe.update(at(3), time: 2)
    _ = swipe.update(at(2), time: 2.1)
    #expect(!isInput(1, 2.15))
    #expect(swipe.update(at(2), time: 2.23)?.phase == 4)
    #expect(!isInput(2, 2.24))
    #expect(!isInput(2, 2.6))
    #expect(isInput(1, 2.7))
  }

  /// The same scroll through both taps, in the order they run: only the wheel step is newer input.
  @Test
  func `The scroll of fingers lifting one at a time is no user input`() throws {
    let tracker = UserInputTracker()
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: tracker, pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: 0, scrollGestureFingers: 3,
      deliverScrollGesture: { _ in }, deliver: { _ in }, deliverOverview: { _ in },
      deliverPointerMotion: { _ in }, tapReenabled: { _ in })
    let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    let stamp = { (milliseconds: UInt64) in start + milliseconds * 1_000_000 }
    func touch(_ fingers: Int, at milliseconds: UInt64) throws {
      let event = try #require(CGEvent(source: nil))
      event.timestamp = stamp(milliseconds)
      monitor.swipe(event, touches: (1...fingers).map { (id: $0, position: CGPoint(x: 0.5, y: 0.5)) },
        aspect: 1, modifierBits: 0, announcedModifierBits: 0)
    }
    /// Whether the active tap let the scroll through to the passive one.
    func scroll(phase: Int64, at milliseconds: UInt64) throws -> Bool {
      let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 1, wheel2: 0, wheel3: 0))
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      event.timestamp = stamp(milliseconds)
      guard monitor.intercept(type: .scrollWheel, event: event) != nil else { return false }
      _ = monitor.handle(type: .scrollWheel, event: event)
      return true
    }
    try touch(3, at: 0)
    try touch(2, at: 100)
    #expect(try !scroll(phase: 1, at: 150))
    try touch(2, at: 230)
    #expect(try scroll(phase: 2, at: 240))
    #expect(tracker.latestEventTimestamp == 0)
    #expect(try scroll(phase: 0, at: 250))
    #expect(tracker.latestEventTimestamp > 0)
  }

  @Test
  func `A three- or four-finger swipe keeps its scroll and momentum from what lies under the pointer`() {
    let at = { (count: Int) in (1...count).map { (id: $0, position: CGPoint(x: 0.5, y: 0.5)) } }
    var swipe = FingerSwipe(fingers: 3)
    func takes(_ momentumPhase: Int64, phase: Int64 = 0) -> Bool {
      swipe.takesScroll(scrollPhase: phase, momentumPhase: momentumPhase)
    }
    #expect(!takes(0))
    _ = swipe.update(at(2), time: 0)
    #expect(!takes(0))
    _ = swipe.update(at(3), time: 0)
    #expect(takes(0, phase: 2))
    #expect(!takes(0), "A wheel turned while the fingers rest, or after a lift Defi never saw, still scrolls")
    #expect(takes(0, phase: 2))
    _ = swipe.update([], time: 0)
    // The scroll's end can reach Defi after the lift; its momentum stays the swipe's.
    #expect(takes(0, phase: 4))
    #expect(takes(1))
    #expect(takes(3))
    #expect(!takes(2))
    // A new scroll, or a wheel step, after a swipe without momentum reaches the app again.
    _ = swipe.update(at(3), time: 0)
    _ = swipe.update([], time: 0)
    #expect(!takes(0, phase: 128))
    _ = swipe.update(at(3), time: 0)
    _ = swipe.update([], time: 0)
    #expect(!takes(0))
  }

  /// The input monitor's tap runs on its own thread; AppKit gives a gesture's touches only on the main one.
  @MainActor
  @Test(.enabled(if: TrackpadGesture() != nil, "needs a trackpad"), arguments: [false, true])
  func `Three fingers seen on the tap thread pan the strip`(vertical: Bool) throws {
    let trackpad = try #require(TrackpadGesture())
    let actions = Mutex<[ScrollGestureAction]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: 0, scrollGestureFingers: 3,
      systemSwipes: { _ in (false, false) },
      deliverScrollGesture: { action in actions.withLock { $0.append(action) } },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
    let type = try #require(CGEventType(rawValue: gestureEventType))
    nonisolated(unsafe) let events = trackpad.swipe(vertical: vertical)
    let tap = Thread {
      for event in events { _ = monitor.handle(type: type, event: event) }
      let deadline = Date().addingTimeInterval(2)
      // A timer keeps the run loop alive for the touches handed back from the main thread.
      RunLoop.current.add(Timer(timeInterval: 2, repeats: false) { _ in }, forMode: .common)
      // real-time: trackpad touches are handed back through a live run loop
      while actions.withLock({ $0.count }) < 2, Date() < deadline { RunLoop.current.run(until: Date() + 0.01) }
    }
    tap.start()
    let deadline = Date().addingTimeInterval(2)
    // real-time: trackpad touches are handed back through a live run loop
    while actions.withLock({ $0.count }) < 2, Date() < deadline { RunLoop.main.run(until: Date() + 0.01) }
    let seen = actions.withLock { $0 }
    guard seen.count == 2, case .panBegan(_, vertical, _, _) = seen[0], case .panEnded(_, let travel, _, _) = seen[1]
    else {
      Issue.record("a three-finger swipe must begin and end one pan, got \(seen)")
      return
    }
    #expect(travel != 0)
  }

  /// Issue #762: waking the Mac can drop the trackpad from AppKit's list, which then reads no touch in any gesture.
  @MainActor
  @Test(.enabled(if: TrackpadGesture() != nil, "needs a trackpad"))
  func `A swipe still pans the strip once AppKit forgot the trackpad`() throws {
    let trackpad = try #require(TrackpadGesture())
    let actions = Mutex<[ScrollGestureAction]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: 0, scrollGestureFingers: 3,
      systemSwipes: { _ in (false, false) },
      deliverScrollGesture: { action in actions.withLock { $0.append(action) } },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
    let type = try #require(CGEventType(rawValue: gestureEventType))
    TrackpadGesture.withTrackpadsForgotten {
      handOnTapThread(trackpad.swipe(vertical: false), to: monitor, type: type)
    }
    let seen = actions.withLock { $0 }
    guard seen.count == 2, case .panBegan = seen[0], case .panEnded(_, let travel, _, _) = seen[1] else {
      Issue.record("the swipe must begin and end one pan, got \(seen)")
      return
    }
    #expect(travel != 0)
  }

  /// The mask bits are IOHIDFamily's: range 1, touch 2, position 4, resting 512.
  @MainActor
  @Test(.enabled(if: TrackpadGesture() != nil, "needs a trackpad"), arguments: [
    (touching: true, mask: 4), (true, 7), (false, 3), (true, 4 | 512), (true, 7 | 512),
  ] as [(touching: Bool, mask: UInt32)])
  func `Fingers read from the event are the ones AppKit reports`(last: (touching: Bool, mask: UInt32)) throws {
    let trackpad = try #require(TrackpadGesture())
    let event = try #require(trackpad.event(at: CGPoint(x: 0.2, y: 0.1), fingers: 4, flags: [], lastFinger: last))
    let contacts = try #require(TrackpadContacts(event))
    let touches = try #require(NSEvent(cgEvent: event)).touches(matching: .touching, in: nil)
    let sorted = { (points: [CGPoint]) in points.sorted { $0.x < $1.x } }
    let read = sorted(contacts.touching.map(\.position)), reported = sorted(touches.map { $0.normalizedPosition })
    #expect(read.count == reported.count && !read.isEmpty)
    #expect(zip(read, reported).allSatisfy { abs($0.x - $1.x) < 1e-4 && abs($0.y - $1.y) < 1e-4 })
    let size = try #require(touches.first).deviceSize
    let aspect = try #require(TrackpadContacts.aspect(ofDevice: contacts.device))
    #expect(abs(aspect - size.height / size.width) < 1e-6)
  }

  /// In the Overview the strip's swipe scrolls the Overview and never pans the strip behind it.
  @MainActor
  @Test(.enabled(if: TrackpadGesture() != nil, "needs a trackpad"), arguments: [false, true])
  func `Three fingers in the Overview scroll it, not the strip`(vertical: Bool) throws {
    let trackpad = try #require(TrackpadGesture())
    let pans = Mutex<[ScrollGestureAction]>([]), scrolls = Mutex<[OverviewSwipeEvent]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: CGEventFlags.maskControl.rawValue,
      scrollGestureFingers: 3, systemSwipes: { _ in (false, false) }, scrollGestureSpeed: 2,
      deliverOverviewSwipe: { swipe in scrolls.withLock { $0.append(swipe) } },
      deliverScrollGesture: { action in pans.withLock { $0.append(action) } },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
    monitor.setOverviewModeEnabled(true)
    let type = try #require(CGEventType(rawValue: gestureEventType))
    handOnTapThread(trackpad.swipe(vertical: vertical), to: monitor, type: type)
    #expect(pans.withLock { $0 }.isEmpty)
    let travel = scrolls.withLock { $0 }.compactMap { event -> (Double, Double)? in
      guard case .scrolled(let dx, let dy) = event else { return nil }
      return (dx, dy)
    }
    #expect(!travel.isEmpty)
    // The modifier is not held, and the axis stays locked.
    #expect(travel.allSatisfy { vertical ? $0.0 == 0 && $0.1 != 0 : $0.1 == 0 && $0.0 != 0 })
  }

  /// A finger slipping off for a moment keeps one pan; a fourth finger landing right after three is
  /// another gesture, such as macOS's, and the strip leaves it alone.
  @MainActor
  @Test(.enabled(if: TrackpadGesture() != nil, "needs a trackpad"), arguments: [false, true])
  func `Trackpad touches keep a swipe through a slip, and leave a fourth finger's swipe alone`(vertical: Bool) throws {
    let trackpad = try #require(TrackpadGesture())
    let type = try #require(CGEventType(rawValue: gestureEventType))
    var timebase = mach_timebase_info()
    mach_timebase_info(&timebase)
    let nanosecondsPerTick = Double(timebase.numer) / Double(timebase.denom)
    // One event per finger count, 8 ms apart along the free axis, a fiftieth of the trackpad each, then the lift.
    func pans(_ fingers: [Int]) -> [ScrollGestureAction] {
      let start = mach_absolute_time()
      let ticks = { (step: Int) in start + UInt64(Double(step) * 0.008e9 / nanosecondsPerTick) }
      nonisolated(unsafe) let events = fingers.enumerated().compactMap { step, count -> CGEvent? in
        let along = 0.6 - Double(step) * 0.02
        let event = trackpad.event(at: vertical ? CGPoint(x: 0.3, y: along) : CGPoint(x: along, y: 0.5),
          fingers: count, flags: [])
        event?.timestamp = ticks(step)
        return event
      } + [trackpad.event(at: CGPoint(x: 0.3, y: 0.3), touching: false, flags: [])].compactMap { event -> CGEvent? in
        event?.timestamp = ticks(fingers.count)
        return event
      }
      let actions = Mutex<[ScrollGestureAction]>([])
      let monitor = InputMonitor(
        bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
        tracksPointerWindowTransitions: false, scrollGestureModifierBits: 0, scrollGestureFingers: 3,
      systemSwipes: { _ in (false, false) },
        deliverScrollGesture: { action in actions.withLock { $0.append(action) } },
        deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
      handOnTapThread(events, to: monitor, type: type)
      return actions.withLock { $0 }
    }
    let slipped = pans([3, 3, 3, 3, 2, 2, 3, 3, 3, 3, 3, 3])
    guard slipped.count == 2, case .panBegan = slipped[0], case .panEnded(_, let travel, _, _) = slipped[1] else {
      Issue.record("a swipe through a slip must be one pan, got \(slipped)")
      return
    }
    // The fingers that stayed carry the slip: the pan travels as far as without one.
    guard case .panEnded(_, let whole, _, _)? = pans(Array(repeating: 3, count: 12)).last else {
      Issue.record("a swipe without a slip must end its pan")
      return
    }
    #expect(abs(travel - whole) < 1e-6 && travel != 0)
    #expect(pans([3, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4]).isEmpty)
    // Lifted one at a time, they pass three on the way down: still not a swipe of the strip.
    #expect(pans([4, 4, 4, 3, 2, 2, 1, 1]).isEmpty)
  }

  /// The Overview hears of the swipe before the toggle that opens it, then follows it to the lift.
  @MainActor
  @Test(.enabled(if: TrackpadGesture() != nil, "needs a trackpad"))
  func `Three fingers swiped up open the Overview, follow it, and settle by the lift`() throws {
    let trackpad = try #require(TrackpadGesture())
    let seen = Mutex<[String]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, systemSwipes: { _ in (false, false) }, overviewGestureFingers: 3,
      deliverOverviewSwipe: { swipe in
        let name = switch swipe {
        case .began(let opening): "began(\(opening))"
        case .changed: "changed"
        case .ended(let commit, _): "ended(\(commit))"
        case .scrolled: "scrolled"
        case .magnified: "magnified"
        }
        seen.withLock { $0.append(name) }
      },
      deliver: { invocation in seen.withLock { $0.append(invocation.command) } },
      deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
    let type = try #require(CGEventType(rawValue: gestureEventType))
    // Fingers up a third of the way, 10 ms apart, then lifted after resting 200 ms. The digitizer's
    // origin is at the top, AppKit's at the bottom. Stamped in mach ticks, like the trackpad's events.
    var timebase = mach_timebase_info()
    mach_timebase_info(&timebase)
    let start = mach_absolute_time(), nanosecondsPerTick = Double(timebase.numer) / Double(timebase.denom)
    let ticks = { (seconds: Double) in start + UInt64(seconds * 1e9 / nanosecondsPerTick) }
    nonisolated(unsafe) let events = (0...10).compactMap { step -> CGEvent? in
      let event = trackpad.event(at: CGPoint(x: 0.3, y: 0.7 - Double(step) * 0.01), flags: [])
      event?.timestamp = ticks(Double(step) * 0.01)
      return event
    } + [trackpad.event(at: CGPoint(x: 0.3, y: 0.6), touching: false, flags: [])].compactMap { event -> CGEvent? in
      event?.timestamp = ticks(0.3)
      return event
    }
    let done: @Sendable () -> Bool = { seen.withLock { $0.last?.hasPrefix("ended") == true } }
    let tap = Thread {
      for event in events { _ = monitor.handle(type: type, event: event) }
      let deadline = Date().addingTimeInterval(2)
      RunLoop.current.add(Timer(timeInterval: 2, repeats: false) { _ in }, forMode: .common)
      // real-time: trackpad touches are handed back through a live run loop
      while !done(), Date() < deadline { RunLoop.current.run(until: Date() + 0.01) }
    }
    tap.start()
    let deadline = Date().addingTimeInterval(2)
    // real-time: trackpad touches are handed back through a live run loop
    while !done(), Date() < deadline { RunLoop.main.run(until: Date() + 0.01) }
    let names = seen.withLock { $0 }
    #expect(names.first == "began(true)")
    #expect(names.dropFirst().first == "toggle-overview")
    #expect(names.contains("changed"))
    // Stopped short of halfway: it goes back.
    #expect(names.last == "ended(false)")
  }

  @Test
  func `macOS keeps the swipe directions its trackpad settings give the chosen finger count`() {
    // The user's settings: three-finger Mission Control, four-finger Spaces and Mission Control.
    let settings = ["TrackpadThreeFingerVertSwipeGesture": 2, "TrackpadThreeFingerHorizSwipeGesture": 0,
      "TrackpadFourFingerHorizSwipeGesture": 2, "TrackpadFourFingerVertSwipeGesture": 2,
      "TrackpadThreeFingerDrag": 0]
    let read = { (key: String, domain: String) in
      domain == "com.apple.AppleMultitouchTrackpad" ? settings[key] : nil }
    #expect(systemTrackpadSwipes(fingers: 2, read: read) == (false, false))
    #expect(systemTrackpadSwipes(fingers: 3, read: read) == (false, true))
    #expect(systemTrackpadSwipes(fingers: 4, read: read) == (true, true))
    // Settings never written keep macOS's defaults, which take every swipe.
    #expect(systemTrackpadSwipes(fingers: 3, read: { _, _ in nil }) == (true, true))
    // The built-in trackpad's copy wins; the Bluetooth one stands in when it is missing.
    let bluetooth = { (key: String, domain: String) -> Int? in
      domain.contains("Bluetooth") ? (key == "TrackpadThreeFingerDrag" ? 1 : 0) : nil }
    #expect(systemTrackpadSwipes(fingers: 3, read: bluetooth) == (true, true))
    #expect(systemTrackpadSwipes(fingers: 4, read: bluetooth) == (false, false))
  }

  @Test
  func `A swipe on an axis macOS owns is left alone`() {
    var recognizer = ScrollGestureRecognizer(vertical: false)
    #expect(recognizer.handle(touch(1, at: 0), enabled: true).consumed)
    #expect(recognizer.handle(touch(2, dy: -20, at: 0.01), enabled: true) == (true, []))
    #expect(recognizer.pan == nil)
    #expect(recognizer.handle(touch(4, at: 0.02), enabled: true).actions.isEmpty)
  }

  @Test
  func `Event times are read in whichever clock the event used`() {
    // Hardware stamps mach ticks (24 MHz), software nanoseconds; both read 10 s here.
    let ticks: UInt64 = 240_000_000, nanoseconds: UInt64 = 10_000_000_000
    #expect(abs(eventSeconds(ticks, ticks: ticks, nanoseconds: nanoseconds, scale: 125.0 / 3) - 10) < 1e-9)
    #expect(abs(eventSeconds(nanoseconds, ticks: ticks, nanoseconds: nanoseconds, scale: 125.0 / 3) - 10) < 1e-9)
  }

  @Test
  func `A swipe started without the modifier stays the app's`() {
    var recognizer = ScrollGestureRecognizer()
    #expect(!recognizer.handle(touch(1, held: false, at: 0), enabled: true).consumed)
    #expect(!recognizer.handle(touch(2, dx: -40, at: 0.01), enabled: true).consumed)
    #expect(!recognizer.handle(touch(4, at: 0.02), enabled: true).consumed)
    #expect(!recognizer.handle(momentum(1, at: 0.03), enabled: true).consumed)
    #expect(recognizer.pan == nil)
  }

  @Test
  func `Nothing is taken while gestures are disabled, as in the overview`() {
    var recognizer = ScrollGestureRecognizer()
    #expect(!recognizer.handle(touch(1, at: 0), enabled: false).consumed)
    #expect(!recognizer.handle(ScrollGestureInput(lineY: -1, modifierHeld: true), enabled: false).consumed)
  }

  @Test
  func `In the Overview the strip swipe scrolls on its locked axis, without the modifier, unless macOS owns it`() {
    var swipe = OverviewStripSwipe()
    let free = (horizontal: false, vertical: false)
    #expect(swipe.update(touch(1, held: false, at: 0), system: free) == nil)
    #expect(swipe.update(touch(2, dx: 3, dy: -20, held: false, at: 0.01), system: free) == nil)
    #expect(swipe.update(touch(2, dx: 50, dy: -30, held: false, at: 0.02), system: free).map { [$0.dx, $0.dy] } == [0, -30])
    #expect(swipe.update(touch(4, at: 0.03), system: free) == nil)
    #expect(swipe.update(touch(1, at: 1), system: (horizontal: true, vertical: false)) == nil)
    #expect(swipe.update(touch(2, dx: -40, at: 1.01), system: free) == nil)
    #expect(swipe.update(touch(2, dx: -40, at: 1.02), system: free) == nil)
    // One the Overview closed under leaves nothing to the next.
    for var landing in [touch(1, at: 1.5), touch(2, dy: -56, at: 1.51), touch(2, dy: -1, at: 1.55)] {
      landing.isLanding = landing.timestamp < 1.55
      _ = swipe.update(landing, system: free)
    }
    #expect(swipe.update(touch(1, at: 1.9), system: free) == nil)
    _ = swipe.update(touch(4, at: 1.95), system: free)
    // A flick over before its fingers settled scrolls whole as they lift.
    for var landing in [touch(1, at: 2), touch(2, dy: -56, at: 2.01)] {
      landing.isLanding = true
      #expect(swipe.update(landing, system: free) == nil)
    }
    #expect(swipe.update(touch(4, at: 2.02), system: free).map { [$0.dx, $0.dy] } == [0, -40])
  }

  @Test
  func `A vertical swipe pans the workspaces, a lift without travel nothing`() {
    var recognizer = ScrollGestureRecognizer()
    _ = recognizer.handle(touch(1, at: 0), enabled: true)
    #expect(recognizer.handle(touch(2, dx: 3, dy: -20, at: 0.01), enabled: true).actions
      == [.panBegan(id: 1, vertical: true, location: .zero, timestamp: 0.01)])
    _ = recognizer.handle(touch(2, dx: 50, dy: -30, at: 0.02), enabled: true)
    #expect(recognizer.pan?.travel == -30)
    #expect(recognizer.handle(touch(4, at: 0.3), enabled: true).actions
      == [.panEnded(id: 1, travel: -30, velocity: 0, timestamp: 0.3)])
    _ = recognizer.handle(touch(128, at: 1), enabled: true)
    #expect(recognizer.handle(touch(8, at: 1.1), enabled: true) == (true, []))
  }

  @Test
  func `A lift after a pause carries no momentum`() {
    var recognizer = ScrollGestureRecognizer()
    _ = recognizer.handle(touch(1, at: 0), enabled: true)
    _ = recognizer.handle(touch(2, dx: 20, at: 0.01), enabled: true)
    _ = recognizer.handle(touch(2, dx: 40, at: 0.02), enabled: true)
    let end = recognizer.handle(touch(4, at: 0.3), enabled: true)
    #expect(end.actions == [.panEnded(id: 1, travel: 40, velocity: 0, timestamp: 0.3)])
  }

  @Test
  func `A new touch ends a pan whose lift was lost`() {
    var recognizer = ScrollGestureRecognizer()
    _ = recognizer.handle(touch(1, at: 0), enabled: true)
    _ = recognizer.handle(touch(2, dx: 20, at: 0.01), enabled: true)
    _ = recognizer.handle(touch(2, dx: 20, at: 0.02), enabled: true)
    let next = recognizer.handle(touch(1, held: false, at: 1), enabled: true)
    #expect(next == (false, [.panEnded(id: 1, travel: 20, velocity: 0, timestamp: 1)]))
    #expect(recognizer.pan == nil)
  }

  @Test
  func `A modified wheel steps columns sideways and workspaces vertically`() {
    var recognizer = ScrollGestureRecognizer()
    #expect(recognizer.handle(ScrollGestureInput(lineX: -1, modifierHeld: true, timestamp: 0), enabled: true)
      == (true, [.focusColumn(.right, timestamp: 0)]))
    #expect(recognizer.handle(
      ScrollGestureInput(lineY: 1, modifierHeld: true, shiftHeld: true, timestamp: 0.01), enabled: true)
      == (true, [.focusColumn(.left, timestamp: 0.01)]))
    #expect(recognizer.handle(ScrollGestureInput(lineY: -1, modifierHeld: true, timestamp: 0.02), enabled: true)
      == (true, [.focusWorkspace(.down, timestamp: 0.02)]))
    // A spinning wheel switches at most one workspace per cooldown, as Niri's cooldown-ms=150.
    #expect(recognizer.handle(ScrollGestureInput(lineY: -1, modifierHeld: true, timestamp: 0.05), enabled: true)
      == (true, []))
    #expect(!recognizer.handle(ScrollGestureInput(lineY: -1, timestamp: 0.3), enabled: true).consumed)
  }

  @Test
  func `More wheel notches per column slow the columns and leave workspaces alone`() {
    var recognizer = ScrollGestureRecognizer(notchesPerColumn: 3), time = 0.0
    func turn(x: Int64 = 0, y: Int64 = 0, held: Bool = true) -> [ScrollGestureAction] {
      time += 1
      return recognizer.handle(
        ScrollGestureInput(lineX: x, lineY: y, modifierHeld: held, timestamp: time), enabled: true).actions
    }
    // A fast wheel reports several lines for one notch.
    #expect([-1, -5, -1, -1, -1].map { turn(x: $0) } == [[], [], [.focusColumn(.right, timestamp: 3)], [], []])
    // Turning back starts over.
    #expect([1, 1, 1].map { turn(x: $0) } == [[], [], [.focusColumn(.left, timestamp: 8)]])
    // So does scrolling without the modifier.
    #expect(turn(x: 1).isEmpty && turn(x: 1).isEmpty && turn(x: 1, held: false).isEmpty && turn(x: 1).isEmpty)
    #expect(turn(y: -1) == [.focusWorkspace(.down, timestamp: 13)])
  }

  /// Through the event taps: the strip follows the wheel, and settles as the modifier goes up.
  @Test(arguments: [true, false])
  func `A gliding wheel pans until its modifier is released, and steps without the overlay`(glides: Bool) throws {
    let bits = CGEventFlags([.maskControl, .maskAlternate]).rawValue
    let actions = Mutex<[ScrollGestureAction]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: bits, wheelGlide: 0.5, lastPanID: 40,
      stripGlides: { glides }, deliverScrollGesture: { action in actions.withLock { $0.append(action) } },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
    var stamp: UInt64 = 1_000_000_000
    func turn(_ lines: Int32) throws {
      stamp += 1_000_000_000
      let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: lines, wheel3: 0))
      event.flags = [.maskControl, .maskAlternate, .maskShift]
      event.location = .zero
      event.timestamp = stamp
      #expect(monitor.intercept(type: .scrollWheel, event: event) == nil)
    }
    try turn(-1)
    try turn(-2)
    let release = try #require(CGEvent(source: nil))
    release.type = .flagsChanged
    release.flags = .maskAlternate
    release.timestamp = 4_000_000_000
    _ = monitor.handle(type: .flagsChanged, event: release)
    #expect(actions.withLock { $0 } == (glides
      ? [.panBegan(id: 41, vertical: false, location: .zero, timestamp: 2),
        .panEnded(id: 41, travel: -150, velocity: 0, timestamp: 4)]
      : [.focusColumn(.right, timestamp: 2), .focusColumn(.right, timestamp: 3)]))
  }

  @Test
  func `A wheel whose pan cannot be drawn steps by columns until its modifier is released`() throws {
    let bits = CGEventFlags([.maskControl, .maskAlternate]).rawValue
    let actions = Mutex<[ScrollGestureAction]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: bits, wheelGlide: 1, lastPanID: 90,
      stripGlides: { true }, deliverScrollGesture: { action in actions.withLock { $0.append(action) } },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
    func turn(_ second: UInt64) throws {
      let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: -1, wheel3: 0))
      (event.flags, event.location, event.timestamp) = ([.maskControl, .maskAlternate], .zero, second * 1_000_000_000)
      _ = monitor.intercept(type: .scrollWheel, event: event)
    }
    try turn(1)
    RibbonProxyPointerTrack.shared.refusePan(91)
    try turn(2)
    try turn(3)
    let release = try #require(CGEvent(source: nil))
    (release.type, release.flags, release.timestamp) = (.flagsChanged, [], 4_000_000_000)
    _ = monitor.handle(type: .flagsChanged, event: release)
    try turn(5)
    #expect(actions.withLock { $0 } == [
      .panBegan(id: 91, vertical: false, location: .zero, timestamp: 1), .panCancelled(id: 91),
      .focusColumn(.right, timestamp: 2), .focusColumn(.right, timestamp: 3),
      .panBegan(id: 92, vertical: false, location: .zero, timestamp: 5),
    ])
  }

  /// The keys of the modifier go up after it: newer input would drop the focus the strip asked for.
  @Test
  func `A key press ends a gliding wheel, and letting its modifier go is no newer input`() throws {
    // Shift turns the wheel sideways, and goes up last.
    let bits = CGEventFlags([.maskControl, .maskAlternate]).rawValue, tracker = UserInputTracker()
    let held: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]
    let ended = Mutex<TimeInterval?>(nil)
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: tracker, pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: bits, wheelGlide: 1,
      stripGlides: { true },
      deliverScrollGesture: { if case .panEnded(_, _, _, let time) = $0 { ended.withLock { $0 = time } } },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
    let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: -1, wheel3: 0))
    (wheel.flags, wheel.timestamp) = (held, 1_000_000_000)
    _ = monitor.intercept(type: .scrollWheel, event: wheel)
    for (second, type, flags) in [(2, CGEventType.keyDown, held), (3, .flagsChanged, [.maskAlternate, .maskShift]), (4, .flagsChanged, .maskShift), (5, .flagsChanged, [])] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
      (event.type, event.flags, event.timestamp) = (type, flags, UInt64(second) * 1_000_000_000)
      // Both taps see a key press.
      if type == .keyDown { _ = monitor.intercept(type: type, event: event) }
      _ = monitor.handle(type: type, event: event)
    }
    #expect(ended.withLock { $0 } == 2)
    #expect(tracker.snapshot.latestEventTimestamp == 2)
  }

  @Test
  func `A gliding wheel gives way to a workspace step, and starts again once its pan is gone`() {
    var recognizer = ScrollGestureRecognizer(notchesPerColumn: 3, wheelGlide: 1)
    func turn(_ input: ScrollGestureInput) -> [ScrollGestureAction] {
      var input = input
      input.modifierHeld = true
      return recognizer.handle(input, enabled: true).actions
    }
    #expect(turn(ScrollGestureInput(dx: -7, lineX: -1, timestamp: 1, isContinuous: true))
      == [.panBegan(id: 1, vertical: false, location: .zero, timestamp: 1)])
    #expect(turn(ScrollGestureInput(lineY: -1, timestamp: 2))
      == [.panEnded(id: 1, travel: -7, velocity: 0, timestamp: 2), .focusWorkspace(.down, timestamp: 2)])
    _ = turn(ScrollGestureInput(lineX: 1, timestamp: 3))
    recognizer.limitWheel(to: 40)
    #expect(recognizer.wheelPan?.travel == 40)
    recognizer.limitWheel(to: nil)
    #expect(turn(ScrollGestureInput(lineX: 1, timestamp: 4))
      == [.panBegan(id: 3, vertical: false, location: .zero, timestamp: 4)])
  }

  @Test
  func `A software Hyper announced by flags events arms a trackpad swipe without flags`() throws {
    let hyper = CGEventFlags([.maskControl, .maskAlternate, .maskCommand]).rawValue
    let event = try #require(CGEvent(
      scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -4, wheel3: 0))
    // A sourceless event copies the modifiers held on the machine running the tests.
    event.flags = []
    #expect(!ScrollGestureInput(event, modifierBits: hyper).modifierHeld)
    #expect(ScrollGestureInput(event, modifierBits: hyper, announcedModifierBits: hyper).modifierHeld)
  }

  @Test
  func `Shift in the modifier keeps the wheel vertical`() {
    var recognizer = ScrollGestureRecognizer(modifierIncludesShift: true)
    #expect(recognizer.handle(
      ScrollGestureInput(lineY: 1, modifierHeld: true, shiftHeld: true, timestamp: 0), enabled: true)
      == (true, [.focusWorkspace(.up, timestamp: 0)]))
  }
}

/// Hands `events` to the monitor on a tap thread, as the event tap does, and returns once every
/// touch has made its round trip through the main thread: no pan is also an outcome.
@MainActor
private func handOnTapThread(_ events: [CGEvent], to monitor: InputMonitor, type: CGEventType) {
  nonisolated(unsafe) let events = events
  let done = Mutex(false)
  let tap = Thread {
    for event in events { _ = monitor.handle(type: type, event: event) }
    // Each run loop performs its blocks in order, so this marker returns after every touch's reply.
    let runLoop = CFRunLoopGetCurrent()!, main = CFRunLoopGetMain()!
    CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) {
      CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { done.withLock { $0 = true } }
      CFRunLoopWakeUp(runLoop)
    }
    CFRunLoopWakeUp(main)
    RunLoop.current.add(Timer(timeInterval: 60, repeats: false) { _ in }, forMode: .common)
    // real-time: trackpad touches are handed back through a live run loop
    while !done.withLock({ $0 }) { RunLoop.current.run(until: Date() + 0.01) }
  }
  tap.start()
  // real-time: trackpad touches are handed back through a live run loop
  while !done.withLock({ $0 }) { RunLoop.main.run(until: Date() + 0.01) }
}

struct ScrollPanDetentTests {
  /// Feeds landings at the given times and returns those that tapped.
  private func taps(_ samples: [(landing: Int?, at: TimeInterval)]) -> [Int] {
    var detent = ScrollPanDetent()
    return samples.compactMap { detent.update(landing: $0.landing, at: $0.at) ? $0.landing : nil }
  }

  @Test
  func `Each change of landing taps once, never the start`() {
    #expect(taps([(0, 0), (0, 0.1), (1, 0.2), (1, 0.3), (2, 0.4), (1, 0.5)]) == [1, 2, 1])
    #expect(taps([(0, 0), (nil, 0.1), (0, 0.2)]) == [])
  }

  @Test
  func `A flick across columns taps once, and the next change after the pause taps again`() {
    let gap = ScrollPanDetent.minimumInterval
    #expect(taps([(0, 0), (1, 1), (2, 1 + gap / 3), (3, 1 + 2 * gap / 3), (3, 1 + gap), (4, 1 + gap)])
      == [1, 4])
  }
}
