import Foundation
import os

/// Brackets every animation in Points of Interest so `script/tools/fluidity_probe` judges render
/// gaps only while something moves; a still screen renders nothing and is not a dropped frame.
package enum MotionSignpost {
  private static let log = OSLog(subsystem: "com.qeude.defi", category: .pointsOfInterest)

  package static func begin(_ kind: StaticString, _ key: UInt64 = 0) {
    guard log.signpostsEnabled else { return }
    os_signpost(.event, log: log, name: "motion", "begin %{public}s %llu", String(describing: kind), key)
  }

  package static func end(_ kind: StaticString, _ key: UInt64 = 0) {
    guard log.signpostsEnabled else { return }
    os_signpost(.event, log: log, name: "motion", "end %{public}s %llu", String(describing: kind), key)
  }

  private static let spans = OSAllocatedUnfairLock(initialState: UInt64(0))

  /// An animation the render server runs for a known time. Each span has its own key, so
  /// overlapping spans each keep their own end.
  static package func span(_ kind: StaticString, _ seconds: TimeInterval, after lead: TimeInterval = 0) {
    guard log.signpostsEnabled, seconds > 0 else { return }
    let key = spans.withLock { $0 &+= 1; return $0 }
    if lead > 0 {
      DispatchQueue.main.asyncAfter(deadline: .now() + lead) { begin(kind, key) }
    } else {
      begin(kind, key)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + lead + seconds) { end(kind, key) }
  }

  /// Brackets work that can cost the compositor a frame, so the probe can name a late frame's cause.
  package static func beginCause(_ name: StaticString) -> OSSignpostID? {
    guard log.signpostsEnabled else { return nil }
    let id = OSSignpostID(log: log)
    os_signpost(.begin, log: log, name: name, signpostID: id)
    return id
  }

  package static func endCause(_ name: StaticString, _ id: OSSignpostID?) {
    guard let id else { return }
    os_signpost(.end, log: log, name: name, signpostID: id)
  }

  package static func cause<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
    let id = beginCause(name)
    defer { endCause(name, id) }
    return try body()
  }
}
