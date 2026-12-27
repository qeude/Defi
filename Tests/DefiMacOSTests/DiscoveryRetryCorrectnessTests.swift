import ApplicationServices
import DefiConfig
import DefiModel
import DefiRuntime
import Synchronization
import Testing
@testable import DefiMacOS
@testable import DefiUI

extension DiscoveryRetryPerformanceTests {
  @MainActor
  private func retryPlatform(_ fixture: DiscoveryReadFixture, pids: Set<pid_t> = [41]) -> MacOSPlatform {
    let platform = makeTestPlatform()
    let engine = platform.snapshotEngine
    engine.discoveryMeasurementAccess = fixture.access()
    engine.primeCachedWindows(processIDs: pids)
    return platform
  }

  @MainActor @discardableResult
  private func discoverRetry(_ engine: SnapshotEngine, fixture: DiscoveryReadFixture, now: Double,
    pids: Set<pid_t> = [41], global: Bool = false, shouldRead: (pid_t) -> Bool = { _ in true }
  ) -> SnapshotWindowDiscoveryResult {
    fixture.state.withLock { $0.now = now }
    let result = engine.testDiscoverWindows(
      incrementalProcessIDs: global ? nil : pids, forceWindowListRefresh: global,
      forceWindowListRefreshProcessIDs: pids, shouldReadProcess: shouldRead
    )
    engine.applyDiscoveryResult(result)
    return result
  }

  /// Two pinned columns can leave a column less than the 80 points a new window needs.
  @MainActor @Test(arguments: ["listed", "resumed", "hidden", "tab", "resumed by another app"])
  func `A managed window squeezed below the smallest new window stays managed`(known state: String) {
    let fixture = DiscoveryReadFixture()
    fixture.failsProcess = nil
    fixture.revealsNewWindow = false
    let known = AXUIElementCreateApplication(-42002), id = WindowID(rawValue: 42002)
    let squeezed = Rect(x: 700, y: 40, width: 60, height: 600), nearby = Rect(x: 730, y: 40, width: 60, height: 600)
    fixture.windowLists = [41: [known, fixture.newElement]]
    fixture.windowsByHash = [known, fixture.newElement].reduce(into: [:]) {
      $0[CFHash($1)] = Window(id: id, appID: "app-41", title: $1 == known ? "known" : "new", frame: $1 == known ? squeezed : nearby, processID: 41)
    }
    let platform = makeTestPlatform()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    engine.discoveryMeasurementAccess = fixture.access()
    let wide = Window(id: id, appID: "app-41", title: "known", frame: Rect(x: 700, y: 40, width: 500, height: 600), processID: 41)
    engine.primeCachedWindows(
      processIDs: [41], windows: state == "listed" ? [wide] : [], elementsByID: state == "listed" ? [id: known] : [:])
    if state.hasPrefix("resumed") {
      onNavigationActor { platform.resumeWindows([id: state == "resumed" ? 41 : 43]) }
    }
    if state == "hidden" { onNavigationActor { platform.restoreHiddenWindows([id]) } }
    if state == "tab" { engine.nativeTabHiddenMembersByWindowID = [WindowID(rawValue: 42003): [id]] }
    let result = engine.testDiscoverWindows(
      config: Config(rules: [Rule(appID: "app-41", window: .forceTiled)]), forceWindowListRefresh: true,
      publicCGWindows: { [CGWindowRecord.test(id: 42001, processID: 41, title: "new", frame: nearby),
        CGWindowRecord.test(id: 42002, processID: 41, title: "known", frame: Rect(x: 702, y: 41, width: 60, height: 600))] })
    let kept = state == "resumed by another app" ? [] : [id]
    #expect(result.windows.map(\.id) == kept, "A new window this narrow still stays out")
  }

  @MainActor @Test
  func successfulEmptyListRetiresEligibleUnmatchedObligation() {
    let fixture = DiscoveryReadFixture()
    fixture.failsProcess = nil
    fixture.revealsNewWindow = false
    fixture.windowLists = [41: [fixture.newElement]]
    let platform = retryPlatform(fixture)
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    discoverRetry(engine, fixture: fixture, now: 0)
    #expect(engine.unmatchedWindowElementsByProcess[41]?.count == 1)
    #expect(engine.nextProcessWindowRetryAt(now: 0) == 0.1)
    fixture.windowLists = [41: []]
    discoverRetry(engine, fixture: fixture, now: 0.1)
    #expect(engine.unmatchedWindowElementsByProcess[41] == nil)
    #expect(engine.unmatchedWindowRetryAttemptsByProcess[41] == 1)
    #expect(engine.nextProcessWindowRetryAt(now: 0.1) == nil)
    #expect(engine.dueProcessWindowRetryIDs(now: 1).isEmpty)
    #expect(fixture.state.withLock { $0.listCalls[41] } == 2)
  }

  @MainActor @Test
  func unmatchedRetryPreservesEligibilityExhaustionAndWatchdog() {
    let fixture = DiscoveryReadFixture()
    fixture.failsProcess = nil
    fixture.revealsNewWindow = false
    fixture.windowLists = [41: [fixture.newElement], 42: [AXUIElementCreateApplication(-42002)]]
    let platform = retryPlatform(fixture, pids: [41, 42])
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    discoverRetry(engine, fixture: fixture, now: 0, pids: [41, 42])
    discoverRetry(engine, fixture: fixture, now: 0.05)
    #expect(engine.unmatchedWindowRetryAttemptsByProcess[41] == 0)
    #expect(fixture.state.withLock { $0.attributeCalls } == 2)
    discoverRetry(engine, fixture: fixture, now: 0.1, shouldRead: { _ in false })
    #expect(engine.unmatchedWindowRetryAttemptsByProcess[41] == 0)
    discoverRetry(engine, fixture: fixture, now: 0.1)
    #expect(engine.unmatchedWindowRetryAttemptsByProcess[41] == 1)
    #expect(engine.unmatchedWindowRetryAttemptsByProcess[42] == 0)
    #expect(engine.processWindowRetryDeadlines[42] == 0.1)
    discoverRetry(engine, fixture: fixture, now: 0.2)
    discoverRetry(engine, fixture: fixture, now: 0.3)
    #expect(engine.unmatchedWindowRetryAttemptsByProcess[41] == 3)
    #expect(!engine.dueProcessWindowRetryIDs(now: 1).contains(41))
    let before = fixture.state.withLock { $0.attributeCalls }
    discoverRetry(engine, fixture: fixture, now: 5, pids: [], global: true)
    #expect(fixture.state.withLock { $0.attributeCalls } == before + 2)
    #expect(engine.unmatchedWindowRetryAttemptsByProcess[41] == 3)
    #expect(!engine.dueProcessWindowRetryIDs(now: 5).contains(41))
  }

  @MainActor @Test
  func concurrentQueriesPreserveRecordedDeadlineAndEligibleAttempts() {
    let fixture = DiscoveryReadFixture()
    fixture.revealsNewWindow = false
    let platform = retryPlatform(fixture)
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    discoverRetry(engine, fixture: fixture, now: 0)
    #expect(engine.windowListReadRetryAttemptsByProcess[41] == 0)
    #expect(engine.nextProcessWindowRetryAt(now: 0) == 0.1)
    let queryNow = Mutex(0.1)
    let running = Mutex(true)
    let group = DispatchGroup()
    let started = DispatchSemaphore(value: 0)
    // Threads of their own: on a few cores, these loops would hold every shared queue thread, and the
    // discovery that another test runs on the main thread would wait for one forever.
    for _ in 0..<4 {
      group.enter()
      Thread.detachNewThread {
        started.signal()
        while running.withLock({ $0 }) {
          let now = queryNow.withLock { $0 }
          _ = engine.nextProcessWindowRetryAt(now: now)
          _ = engine.dueProcessWindowRetryIDs(now: now)
          sched_yield()
        }
        group.leave()
      }
    }
    for _ in 0..<4 { started.wait() }
    var rolledBack = 0
    var consumedEarly = 0
    // A query that mutates retry state would show in almost every round, so a few dozen suffice.
    for index in 1...50 {
      let now = Double(index)
      queryNow.withLock { $0 = now }
      engine.windowListReadRetryAttemptsByProcess = [41: 0]
      engine.processWindowRetryDeadlines = [41: now]
      discoverRetry(engine, fixture: fixture, now: now)
      for _ in 0..<10 { _ = engine.nextProcessWindowRetryAt(now: now) }
      if engine.processWindowRetryDeadlines[41] != now + 0.1 { rolledBack += 1 }
      discoverRetry(engine, fixture: fixture, now: now + 0.05)
      if engine.windowListReadRetryAttemptsByProcess[41] != 1 { consumedEarly += 1 }
    }
    running.withLock { $0 = false }
    group.wait()
    #expect(rolledBack == 0)
    #expect(consumedEarly == 0)
    #expect(engine.windowListReadRetryAttemptsByProcess[41] == 1)
    #expect(engine.processWindowRetryDeadlines[41] == 50.1)
    #expect(fixture.state.withLock { $0.listCalls[41] } == 101)
  }
  @MainActor @Test
  func unpublishedProcessDeadlineSurvivesQueriesAndApplicationPublication() {
    let fixture = DiscoveryReadFixture()
    fixture.failsProcess = 42
    fixture.revealsNewWindow = false
    let platform = retryPlatform(fixture)
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    engine.applicationIDsByProcess[42] = "app-42"
    engine.enhancedUIByProcess[42] = false
    let reads = fixture.access()
    engine.discoveryMeasurementAccess = DiscoveryMeasurementAccess(
      now: reads.now,
      applicationWindows: { element, pid in
        fixture.state.withLock { $0.now = max($0.now, 10.2) }
        return reads.applicationWindows(element, pid)
      }, windowAttributes: reads.windowAttributes, relationships: reads.relationships)
    #expect(engine.applications[42] == nil)
    let result = discoverRetry(engine, fixture: fixture, now: 10, pids: [42])
    #expect(result.nextApplications[42] != nil)
    #expect(engine.applications[42] == nil)
    #expect(engine.windowListReadRetryAttemptsByProcess[42] == 0)
    #expect(abs((engine.processWindowRetryDeadlines[42] ?? -1) - 10.3) < 0.000001)
    #expect(abs((engine.nextProcessWindowRetryAt(now: 10.21) ?? -1) - 10.3) < 0.000001)
    #expect(engine.dueProcessWindowRetryIDs(now: 10.21).isEmpty)
    engine.applications = result.nextApplications
    engine.applicationIDsByProcess = result.nextApplicationIDs
    engine.synchronizeProcessWindowRetryDeadlines(now: 10)
    #expect(abs((engine.processWindowRetryDeadlines[42] ?? -1) - 10.3) < 0.000001)
    discoverRetry(engine, fixture: fixture, now: 10.22, pids: [42])
    #expect(engine.windowListReadRetryAttemptsByProcess[42] == 0)
    #expect(abs((engine.processWindowRetryDeadlines[42] ?? -1) - 10.3) < 0.000001)
    #expect(fixture.state.withLock { $0.listCalls[42] } == 2)
  }

  @MainActor @Test
  func applicationPublicationRetiresAbsentProcessRetryObligations() {
    let fixture = DiscoveryReadFixture()
    fixture.failsProcess = 42
    fixture.revealsNewWindow = false
    fixture.windowLists = [43: [fixture.newElement]]
    let platform = retryPlatform(fixture)
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    engine.applicationIDsByProcess.merge([42: "app-42", 43: "app-43"]) { _, new in new }
    engine.enhancedUIByProcess.merge([42: false, 43: false]) { _, new in new }
    let result = discoverRetry(engine, fixture: fixture, now: 20, pids: [42, 43])
    #expect(Set(result.nextApplications.keys) == [41, 42, 43])
    #expect(engine.windowListReadRetryAttemptsByProcess[42] == 0)
    #expect(engine.unmatchedWindowElementsByProcess[43]?.count == 1)
    #expect(abs((engine.nextProcessWindowRetryAt(now: 20.05) ?? -1) - 20.1) < 0.000001)
    #expect(engine.dueProcessWindowRetryIDs(now: 20.1) == [42, 43])
    let retiredWindow = WindowID(rawValue: 42001)
    engine.processIDs[retiredWindow] = 42
    engine.retainedWindowIDs = [retiredWindow]
    engine.retainedWindowDeadlines[retiredWindow] = 20.15
    engine.applications = result.nextApplications.filter { $0.key == 41 }
    #expect(engine.windowListReadRetryAttemptsByProcess[42] == nil)
    #expect(engine.unmatchedWindowElementsByProcess[43] == nil)
    #expect(engine.unmatchedWindowRetryAttemptsByProcess[43] == nil)
    #expect(engine.nextProcessWindowRetryAt(now: 20.2) == nil)
    #expect(engine.dueProcessWindowRetryIDs(now: 25).isEmpty)
    #expect(engine.processWindowRetryDeadlines.isEmpty)
    #expect(fixture.state.withLock { $0.listCalls } == [42: 1, 43: 1])
  }

}
