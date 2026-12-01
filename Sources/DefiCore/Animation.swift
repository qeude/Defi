import Foundation

public func animatedScalar(
  from: Double,
  to: Double,
  elapsed: TimeInterval,
  duration: TimeInterval
) -> Double {
  guard duration > 0 else { return to }
  let progress = min(max(elapsed / duration, 0), 1)
  let inverse = 1 - progress
  let eased = 1 - inverse * inverse * inverse
  return from + (to - from) * eased
}
