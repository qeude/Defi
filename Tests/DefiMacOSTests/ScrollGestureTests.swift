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
    // A finger more is another gesture, such as the Overview's: it ends the swipe at once, and none begins
    // while its fingers lift, until they all have.
    _ = swipe.update(at(0.5, [1, 2, 3]), time: 0.35)
    #expect(swipe.update(at(0.5, [1, 2, 3, 4]), time: 0.36)! == (4, 0, 0))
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
    // Down closes an open Overview; down while closed asks nothing.
    _ = move(0.5, open: true)
    #expect(move(0.47, open: true) == .began(opening: false))
    #expect(progress(move(0.4, open: true)).map { abs($0 - along(300)) < 1e-9 } == true)
    #expect(ended(lift(open: true))?.commit == true)
    _ = move(0.5)
    #expect(move(0.48) == nil)
    #expect(lift() == nil)
    // A sideways swipe asks nothing, even if it later turns vertical.
    _ = move(0.5)
    #expect(move(0.5, 0.53) == nil)
    #expect(move(0.7, 0.53) == nil)
    #expect(lift() == nil)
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
    // Three fingers are not the Overview's, unless it is set to three.
    #expect(move(0.5, count: 3) == nil)
    #expect(move(0.7, count: 3) == nil)
    var three = OverviewSwipe(fingers: 3)
    _ = three.update(at(0.5, 0.5, 3), time: 0, overviewOpen: false)
    #expect(three.update(at(0.6, 0.5, 3), time: 0.01, overviewOpen: false) == .began(opening: true))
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
  @Test(.enabled(if: TrackpadGesture.freeAxis != nil, "needs a trackpad with a three-finger axis left free"))
  func `Three fingers seen on the tap thread pan the strip`() throws {
    let trackpad = try #require(TrackpadGesture()), vertical = try #require(TrackpadGesture.freeAxis as Bool?)
    let actions = Mutex<[ScrollGestureAction]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: 0, scrollGestureFingers: 3,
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

  /// In the Overview the strip's swipe scrolls the Overview and never pans the strip behind it.
  @MainActor
  @Test(.enabled(if: TrackpadGesture.freeAxis != nil, "needs a trackpad with a three-finger axis left free"))
  func `Three fingers in the Overview scroll it, not the strip`() throws {
    let trackpad = try #require(TrackpadGesture()), vertical = try #require(TrackpadGesture.freeAxis as Bool?)
    let pans = Mutex<[ScrollGestureAction]>([]), scrolls = Mutex<[OverviewSwipeEvent]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: CGEventFlags.maskControl.rawValue,
      scrollGestureFingers: 3, scrollGestureSpeed: 2,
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

  /// A finger slipping off for a moment keeps one pan; a fourth finger landing after three is
  /// another gesture, such as macOS's, and the strip leaves it alone.
  @MainActor
  @Test(.enabled(if: TrackpadGesture.freeAxis != nil, "needs a trackpad with a three-finger axis left free"))
  func `Trackpad touches keep a swipe through a slip, and leave a fourth finger's swipe alone`() throws {
    let trackpad = try #require(TrackpadGesture()), vertical = try #require(TrackpadGesture.freeAxis as Bool?)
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
  @Test(.enabled(if: TrackpadGesture() != nil && !systemTrackpadSwipes(fingers: 3).vertical,
    "needs a trackpad with the three-finger vertical swipe left free"))
  func `Three fingers swiped up open the Overview, follow it, and settle by the lift`() throws {
    let trackpad = try #require(TrackpadGesture())
    let seen = Mutex<[String]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, overviewGestureFingers: 3,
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
  func `A software Hyper announced by key events arms a trackpad swipe without flags`() throws {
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
