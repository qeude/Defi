import CoreGraphics
import Foundation
import Synchronization

/// While granted, `CGPreflightScreenCaptureAccess` asks TCC on every call (10-30 ms) and it ran
/// on the main thread at every landing and Overview opening. A grant is trusted and rechecked off
/// the caller at most once a second; a denial is checked live, so a new grant counts at once.
package final class ScreenCaptureAccess: Sendable {
  package static let shared = ScreenCaptureAccess()

  private struct State {
    var granted = false
    var checkedAt = -TimeInterval.infinity
    var checking = false
  }

  private let state = Mutex(State())
  private let check: @Sendable () -> Bool
  private let recheck: @Sendable (@escaping @Sendable () -> Void) -> Void

  package init(
    check: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() },
    recheck: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = {
      DispatchQueue.global(qos: .utility).async(execute: $0)
    }
  ) {
    self.check = check
    self.recheck = recheck
  }

  package func isGranted(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
    let (granted, due) = state.withLock { state -> (Bool, Bool) in
      guard state.granted else { return (false, false) }
      let due = !state.checking && now - state.checkedAt >= 1
      if due { state.checking = true }
      return (true, due)
    }
    guard granted else {
      let live = check()
      state.withLock { $0.granted = live; $0.checkedAt = now }
      return live
    }
    if due {
      recheck { [self] in
        let live = check()
        state.withLock { $0.granted = live; $0.checkedAt = now; $0.checking = false }
      }
    }
    return true
  }
}
