import Foundation

/// A wheel pan's travel at any display refresh. A wheel jumps by whole notches, tens of milliseconds apart: a
/// critically damped spring carries the strip from one to the next, and keeps its speed when another arrives.
struct WheelGlide {
  /// Per second: nine tenths of a notch are drawn after 130 ms.
  static let rate = 30.0
  var target = 0.0
  private var travel = 0.0, velocity = 0.0
  /// The refresh drawn last.
  private var time: TimeInterval?
  private(set) var isDrawn = false

  /// `now` is nil while the overlay comes up: the clock starts with the first refresh, 45 ms later, or the strip jumps.
  mutating func advance(to now: TimeInterval?) -> Double {
    isDrawn = true
    guard let now else { return travel }
    let elapsed = max(now - (time ?? now), 0)
    time = max(now, time ?? now)
    let offset = travel - target, pull = velocity + Self.rate * offset, decay = exp(-Self.rate * elapsed)
    travel = target + (offset + pull * elapsed) * decay
    velocity = (velocity - Self.rate * pull * elapsed) * decay
    // At rest exactly: the same travel again commits no frame.
    if abs(travel - target) < 0.1, abs(velocity) < 1 { (travel, velocity) = (target, 0) }
    return travel
  }
}
