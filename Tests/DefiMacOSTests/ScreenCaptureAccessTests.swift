import Synchronization
import Testing
@testable import DefiMacOS

struct ScreenCaptureAccessTests {
  @Test func `A grant is trusted and rechecked off the caller once a second; a denial is checked live`() {
    let granted = Mutex(false), checks = Mutex(0)
    let pending = Mutex<[@Sendable () -> Void]>([])
    let access = ScreenCaptureAccess(
      check: { checks.withLock { $0 += 1 }; return granted.withLock { $0 } },
      recheck: { work in pending.withLock { $0.append(work) } })
    func runRechecks() { for work in pending.withLock({ let all = $0; $0 = []; return all }) { work() } }

    #expect(!access.isGranted(now: 0))
    #expect(!access.isGranted(now: 0.1))
    #expect(checks.withLock { $0 } == 2, "A denial is asked every time, so a grant counts at once")

    granted.withLock { $0 = true }
    #expect(access.isGranted(now: 0.2))
    #expect(access.isGranted(now: 0.5))
    #expect(access.isGranted(now: 1.1))
    #expect(checks.withLock { $0 } == 3, "Within a second of the last check, a grant is not asked again")

    #expect(access.isGranted(now: 1.3))
    #expect(access.isGranted(now: 1.4))
    #expect(pending.withLock { $0.count } == 1, "One recheck at a time, never on the caller")

    granted.withLock { $0 = false }
    runRechecks()
    #expect(!access.isGranted(now: 1.5), "A revocation counts once its recheck ran")
  }
}
