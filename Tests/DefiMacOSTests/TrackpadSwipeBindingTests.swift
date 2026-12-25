import CoreGraphics
import DefiModel
import Foundation
import Synchronization
import Testing
@testable import DefiMacOS

/// Swipes go through the same entry points as the event tap, with the touches already read.
struct TrackpadSwipeBindingTests {
  private final class Log<Element: Sendable>: Sendable {
    private let elements = Mutex<[Element]>([])
    func append(_ element: Element) { elements.withLock { $0.append(element) } }
    var all: [Element] { elements.withLock { $0 } }
  }

  private final class Fixture: @unchecked Sendable {
    let commands = Log<String>()
    private let stripFingers: Int?
    let overview = Log<OverviewSwipeEvent>()
    let pans = Log<ScrollGestureAction>()
    let tracker = UserInputTracker()
    private(set) var monitor: InputMonitor!
    private let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    private var milliseconds: UInt64 = 0

    init(_ bindings: [String: String], stripFingers: Int? = nil, overviewFingers: Int? = nil,
      system: (horizontal: Bool, vertical: Bool) = (false, false), captured: Bool = false) throws {
      self.stripFingers = stripFingers
      let bound = try bindings.map { accelerator, command in
        (try #require(TrackpadSwipeKey(accelerator: accelerator, aliases: ["mod": "ctrl+alt"])), command)
      }
      monitor = InputMonitor(
        bindings: [:], swipeBindings: TrackpadSwipeBindings(Dictionary(uniqueKeysWithValues: bound)),
        systemSwipes: { _ in system }, userInputTracker: tracker, pointerMotionTracker: PointerMotionTracker(),
        tracksPointerWindowTransitions: false, scrollGestureModifierBits: stripFingers == nil ? nil : 0,
        scrollGestureFingers: stripFingers ?? 2, overviewGestureFingers: overviewFingers,
        deliverOverviewSwipe: { [overview] event in overview.append(event) },
        deliverScrollGesture: { [pans] action in pans.append(action) },
        deliver: { [commands] invocation in commands.append(invocation.command) },
        deliverOverview: { _ in }, deliverPointerMotion: { _ in },
        tapReenabled: { _ in }, keyboardCaptured: { captured })
    }

    func touch(_ fingers: Int, _ x: Double = 0.5, _ y: Double = 0.5, flags: CGEventFlags = []) throws {
      milliseconds += 10
      let event = try #require(CGEvent(source: nil))
      event.flags = flags
      event.timestamp = start + milliseconds * 1_000_000
      let touches = (0..<fingers).map { (id: $0, position: CGPoint(x: x, y: y)) }
      monitor.runBoundSwipes(event, touches: touches, aspect: 1, announcedModifierBits: 0)
      if stripFingers != nil {
        monitor.swipe(event, touches: touches, aspect: 1, modifierBits: 0, announcedModifierBits: 0)
      }
      monitor.swipeOverview(event, touches: touches, announcedModifierBits: 0)
    }

    func swipe(_ fingers: Int, dx: Double = 0, dy: Double = 0, flags: CGEventFlags = []) throws {
      for step in 0...4 {
        try touch(fingers, 0.5 + dx * Double(step) / 4, 0.5 + dy * Double(step) / 4, flags: flags)
      }
      try touch(0)
    }

    func activeTapTakesScroll(phase: Int64, flags: CGEventFlags = []) throws -> Bool {
      let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 1, wheel2: 0, wheel3: 0))
      event.flags = flags
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      event.timestamp = start + milliseconds * 1_000_000
      return monitor.intercept(type: .scrollWheel, event: event) == nil
    }
  }

  @Test(arguments: [(3, -0.3, 0.0, "swipe3left"), (3, 0.3, 0, "swipe3right"), (4, 0, 0.3, "swipe4up"), (4, 0, -0.3, "swipe4down")])
  func `A swipe runs its command once, in the direction the fingers move`(fingers: Int, dx: Double, dy: Double, name: String) throws {
    let names = ["swipe3left", "swipe3right", "swipe4up", "swipe4down"]
    let fixture = try Fixture(Dictionary(uniqueKeysWithValues: names.map { ($0, "spawn-sh \($0)") }))
    try fixture.swipe(fingers, dx: dx, dy: dy)
    #expect(fixture.commands.all == ["spawn-sh \(name)"])
    try fixture.swipe(fingers, dx: dx, dy: dy)
    #expect(fixture.commands.all.count == 2)
    #expect(fixture.tracker.latestEventTimestamp > 0)
  }

  @Test
  func `A brush, another finger count, other modifiers, macOS's own swipe and a captured keyboard run nothing`() throws {
    let bindings = ["swipe3up": "focus-window up"]
    let fixture = try Fixture(bindings)
    try fixture.swipe(3, dy: 0.05)
    try fixture.swipe(4, dy: 0.3)
    try fixture.swipe(3, dy: 0.3, flags: .maskCommand)
    #expect(fixture.commands.all.isEmpty)
    for blocked in [try Fixture(bindings, system: (false, true)), try Fixture(bindings, captured: true)] {
      try blocked.swipe(3, dy: 0.3)
      #expect(blocked.commands.all.isEmpty)
    }
    fixture.monitor.setMouseButtonsEnabled(false)
    try fixture.swipe(3, dy: 0.3)
    #expect(fixture.commands.all.isEmpty)
  }

  @Test
  func `A bound swipe comes before the strip's and leaves it the other axis`() throws {
    let fixture = try Fixture(["swipe3up": "focus-window up"], stripFingers: 3)
    try fixture.swipe(3, dy: 0.3)
    #expect(fixture.commands.all == ["focus-window up"])
    #expect(fixture.pans.all.isEmpty)
    try fixture.swipe(3, dx: 0.3)
    #expect(fixture.pans.all.count == 2)
    #expect(fixture.commands.all.count == 1)
  }

  @Test
  func `A bound swipe up comes before the Overview's, which keeps its fingers once open`() throws {
    let fixture = try Fixture(["swipe4up": "focus-window up", "swipe4down": "focus-window down"], overviewFingers: 4)
    try fixture.swipe(4, dy: 0.3)
    #expect(fixture.commands.all == ["focus-window up"])
    #expect(fixture.overview.all.isEmpty)
    fixture.monitor.setOverviewModeEnabled(true)
    try fixture.swipe(4, dy: -0.3)
    #expect(fixture.commands.all.count == 1)
    #expect(fixture.overview.all.first == .began(opening: false))
  }

  @Test
  func `The app under the pointer does not scroll with a bound swipe, and keeps every other scroll`() throws {
    let fixture = try Fixture(["mod-swipe3up": "focus-window up"])
    let mod: CGEventFlags = [.maskControl, .maskAlternate]
    try fixture.touch(3)
    #expect(try !fixture.activeTapTakesScroll(phase: 1))
    try fixture.touch(0)
    try fixture.touch(3, flags: mod)
    #expect(try fixture.activeTapTakesScroll(phase: 1, flags: mod))
    try fixture.touch(0)
    #expect(try !fixture.activeTapTakesScroll(phase: 1, flags: mod))
  }
}
