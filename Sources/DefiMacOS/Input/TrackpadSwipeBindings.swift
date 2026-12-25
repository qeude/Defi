import ApplicationServices
import DefiConfig
import DefiModel

struct TrackpadSwipeKey: Hashable, Sendable {
  let swipe: TrackpadSwipe
  let modifierBits: UInt64

  init?(accelerator: String, aliases: [String: String]) {
    guard let (name, bits) = pointerBinding(accelerator, aliases: aliases), let swipe = TrackpadSwipe(name: name)
    else { return nil }
    self.swipe = swipe
    modifierBits = bits
  }
}

struct TrackpadSwipeBindings: Sendable {
  private let commands: [TrackpadSwipeKey: String]
  private let sides: ModifierSides

  init(_ commands: [TrackpadSwipeKey: String]) {
    self.commands = commands
    sides = ModifierSides(commands.keys.map(\.modifierBits))
  }

  var isEmpty: Bool { commands.isEmpty }
  var fingers: Set<Int> { Set(commands.keys.map(\.swipe.fingers)) }

  /// The commands of the swipes with this many fingers under exactly the held modifiers.
  func bound(fingers: Int, held: UInt64) -> (commands: [Direction: String], modifierBits: UInt64) {
    let candidates = commands.filter { $0.key.swipe.fingers == fingers }
    let bits = sides.boundBits(CGEventFlags(rawValue: held)) { bits in
      candidates.keys.contains { $0.modifierBits == bits }
    }
    return (Dictionary(uniqueKeysWithValues: candidates.filter { $0.key.modifierBits == bits }
      .map { ($0.key.swipe.direction, $0.value) }), bits)
  }
}

/// Fires once per swipe, as soon as the fingers have traveled far enough, whatever they do before they lift.
struct BoundSwipe {
  /// Scroll points: a twelfth of the trackpad's width.
  static let travel = FingerSwipe.travelPerWidth / 12
  private(set) var swipe: FingerSwipe
  /// Whether the scroll macOS may start with these fingers belongs to a binding, decided where it begins.
  private var ownsScroll = false
  private var x = 0.0, y = 0.0
  private var waiting = false
  /// The modifiers held as the swipe began.
  private(set) var held: UInt64 = 0

  init(fingers: Int) { swipe = FingerSwipe(fingers: fingers) }

  mutating func update(_ touches: [(id: Int, position: CGPoint)], aspect: Double, time: TimeInterval,
    held: UInt64) -> Direction? {
    guard let step = swipe.update(touches, time: time) else { return nil }
    guard step.phase == 2 else {
      (x, y, waiting) = (0, 0, step.phase == 1)
      if waiting { self.held = held }
      return nil
    }
    guard waiting else { return nil }
    x += step.dx
    y += step.dy * aspect
    guard max(abs(x), abs(y)) >= Self.travel else { return nil }
    waiting = false
    return abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .up : .down)
  }

  mutating func takesScroll(scrollPhase: Int64, momentumPhase: Int64, isBound: @autoclosure () -> Bool) -> Bool {
    if scrollPhase == 1 || scrollPhase == 128 { ownsScroll = isBound() }
    return ownsScroll && swipe.takesScroll(scrollPhase: scrollPhase, momentumPhase: momentumPhase)
  }

  mutating func leftScroll(scrollPhase: Int64, momentumPhase: Int64, time: TimeInterval) -> Bool {
    ownsScroll && swipe.leftScroll(scrollPhase: scrollPhase, momentumPhase: momentumPhase, time: time)
  }
}
