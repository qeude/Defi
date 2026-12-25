import DefiModel

/// A three- or four-finger swipe `[keys]` can bind, such as `swipe3left`. The direction is the fingers'.
public struct TrackpadSwipe: Hashable, Sendable {
  public static let fingerCounts = [3, 4]
  public static let directions: [Direction] = [.left, .right, .up, .down]

  public let fingers: Int
  public let direction: Direction

  public init(fingers: Int, direction: Direction) {
    self.fingers = fingers
    self.direction = direction
  }

  public init?(name: String) {
    let all = Self.fingerCounts.flatMap { fingers in
      Self.directions.map { TrackpadSwipe(fingers: fingers, direction: $0) }
    }
    guard let swipe = all.first(where: { $0.name == name }) else { return nil }
    self = swipe
  }

  public var name: String { "swipe\(fingers)\(direction.rawValue)" }
  public var isVertical: Bool { direction == .up || direction == .down }
}
