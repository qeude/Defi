import ApplicationServices
import DefiConfig
import DefiModel
import DefiRuntime
import Synchronization
import Testing
@testable import DefiMacOS
@testable import DefiUI

struct ProcessDiscoveryRetryRegressionTests {
  @MainActor @Test(arguments: [0.095, 0.1, 0.15])
  func cgRetryDeadlineSurvivesLaterClockSample(tickTime: Double) {
    let platform = makeTestPlatform()
    let fixture = DiscoveryReadFixture()
    let engine = platform.snapshotEngine
    engine.discoveryMeasurementAccess = fixture.access()
    let identity = CGWindowDiscoveryIdentity(
      windowID: WindowID(rawValue: 90), processID: 42, ownerName: "Example", title: ""
    )
    var tracker = CGWindowDiscoveryRetryTracker()
    tracker.observe(observed: [identity], unresolved: [identity: "AX-no-window-match"], now: 0)
    engine.cgWindowDiscoveryRetries = tracker
    fixture.state.withLock { $0.now = tickTime + 0.01 }
    onNavigationActor {
      let deadline = platform.nextWindowDiscoveryRetryAt
      #expect(deadline == 0.1)
      let due = platform.dueWindowDiscoveryRetryProcessIDs(now: tickTime)
      #expect(due == (tickTime >= 0.1 ? [42] : []))
      let request = windowDiscoveryRefreshRequest(
        now: tickTime, globalDeadline: 10, interval: 1,
        retryDeadline: deadline, latestInputAt: -10, dueProcessIDs: due
      )
      #expect(request.due == (tickTime >= 0.1))
      #expect(request.targeted == (tickTime >= 0.1))
      #expect(!request.global)
    }
  }

  @Test func onlyWindowsOfAnUnreadableAppStayPendingUntilRetriesEnd() {
    let identity = { (id: UInt64, pid: pid_t) in
      CGWindowDiscoveryIdentity(windowID: WindowID(rawValue: id), processID: pid, ownerName: "App", title: "")
    }
    let unreadable = identity(1, 41), closed = identity(2, 42)
    var tracker = CGWindowDiscoveryRetryTracker()
    tracker.observe(
      observed: [unreadable, closed],
      unresolved: [
        unreadable: "AX-no-window-match;process-observations=AX-window-list-unavailable",
        closed: "AX-no-window-match",
      ],
      now: 0)
    #expect(tracker.pendingWindowIDs == [WindowID(rawValue: 1)])
    for now in [0.1, 0.4, 1.0] {
      tracker.completeRetries(
        processIDs: [41], now: now, unresolved: [unreadable: "AX-no-window-match;process-observations=AX-window-list-unavailable"])
    }
    #expect(tracker.pendingWindowIDs.isEmpty)
  }

  @Test func deadlinesPreserveEarliestAndRemoveTerminatedProcesses() {
    let engine = makeTestEngine()
    engine.applications = [41: AXUIElementCreateApplication(-41), 42: AXUIElementCreateApplication(-42)]
    engine.windowListReadRetryAttemptsByProcess = [41: 0, 42: 0]
    #expect(engine.nextProcessWindowRetryAt(now: 0) == 0.1)
    engine.recordWindowListRetryResult(processID: 41, succeeded: false, now: 0.05)
    engine.recordProcessWindowRetryRead(processID: 41, now: 0.05, retained: [])
    #expect(engine.windowListReadRetryAttemptsByProcess[41] == 0)
    #expect(engine.nextProcessWindowRetryAt(now: 0.05) == 0.1)
    engine.applications = [42: AXUIElementCreateApplication(-42)]
    #expect(engine.dueProcessWindowRetryIDs(now: 0.1) == [42])
    #expect(engine.processWindowRetryDeadlines[41] == nil)
    engine.recordWindowListRetryResult(processID: 42, succeeded: false, now: 0.1)
    #expect(engine.windowListReadRetryAttemptsByProcess[42] == 1)
    engine.recordWindowListRetryResult(processID: 42, succeeded: true, now: 0.1)
    engine.recordProcessWindowRetryRead(processID: 42, now: 0.1, retained: [])
    #expect(engine.nextProcessWindowRetryAt(now: 0.1) == nil)
  }

  @MainActor @Test func deferredReadsDoNotConsumeRetriesAndExhaustionKeepsBindings() {
    let platform = makeTestPlatform()
    let engine = platform.snapshotEngine
    let fixture = DiscoveryReadFixture()
    engine.discoveryMeasurementAccess = fixture.access()
    engine.primeCachedWindows(processIDs: [41], appID: { _ in "measurement" })
    engine.windowListReadRetryAttemptsByProcess = [41: 0]
    _ = engine.nextProcessWindowRetryAt(now: 0)
    fixture.state.withLock { $0.now = 0.1 }
    let deferred = engine.testDiscoverWindows(
      incrementalProcessIDs: [41], forceWindowListRefreshProcessIDs: [41], shouldReadProcess: { _ in false }
    )
    #expect(deferred.nextApplications[41] != nil)
    #expect(fixture.state.withLock { $0.listCalls[41] ?? 0 } == 0)
    #expect(engine.windowListReadRetryAttemptsByProcess[41] == 0)
    for index in 1...3 {
      let now = Double(index) / 10
      fixture.state.withLock { $0.now = now }
      #expect(engine.dueProcessWindowRetryIDs(now: now) == [41])
      _ = engine.testDiscoverWindows(incrementalProcessIDs: [41], forceWindowListRefreshProcessIDs: [41])
    }
    #expect(engine.windowListReadRetryAttemptsByProcess[41] == 3)
    #expect(engine.nextProcessWindowRetryAt(now: 0.3) == nil)
    #expect(engine.applications[41] != nil)
    #expect(fixture.state.withLock { $0.listCalls[41] } == 3)
  }

  @Test func retainedDeadlineIsIndependentOfExhaustedListRetry() {
    let engine = makeTestEngine()
    let id = WindowID(rawValue: 4101)
    let element = AXUIElementCreateApplication(-41)
    engine.applications = [41: element]
    engine.elements = [id: element]
    engine.processIDs = [id: 41]
    engine.retainedWindowIDs = [id]
    engine.retainedWindowDeadlines = [id: 0.05]
    engine.windowListReadRetryAttemptsByProcess = [41: 3]
    #expect(engine.nextProcessWindowRetryAt(now: 0) == 0.05)
    #expect(engine.dueProcessWindowRetryIDs(now: 0.05) == [41])
    #expect(engine.elements[id] != nil)
    engine.applications = [:]
    #expect(engine.nextProcessWindowRetryAt(now: 0.05) == nil)
  }
}

/// An app that stops answering Accessibility: 41, with ten windows. 42 stays healthy.
final class UnresponsiveApplicationTests: Sendable {
  private let config = Config(rules: [Rule(appID: "measurement", window: .forceTiled)])
  private let hung = Mutex(true)
  private let stateReads = Mutex(0)
  /// How long each failing read takes on the virtual clock.
  private let failureDuration = Mutex(0.05)
  private let reads = DiscoveryReadFixture()
  private let inventoryAvailable = Mutex(true)

  @MainActor private func fixture() -> (platform: MacOSPlatform, windowIDs: Set<WindowID>) {
    let platform = makeTestPlatform()
    let engine = platform.snapshotEngine
    reads.revealsNewWindow = false
    reads.failsProcess = nil
    var elements: [WindowID: AXUIElement] = [:]
    var windows: [Window] = []
    for index in 0..<11 {
      let id = WindowID(rawValue: 4100 + UInt64(index))
      let element = AXUIElementCreateApplication(-61000 - Int32(index))
      elements[id] = element
      windows.append(Window(id: id, appID: "measurement", title: "known-\(index)",
        frame: Rect(x: Double(index * 500), y: 40, width: 400, height: 300), role: kAXWindowRole,
        subrole: kAXStandardWindowSubrole, processID: index == 10 ? 42 : 41))
      reads.windowsByHash[CFHash(element)] = windows[index]
    }
    let hungElements = windows.prefix(10).map { elements[$0.id]! }
    let lists: [pid_t: [AXUIElement]] = [41: hungElements, 42: [elements[windows[10].id]!]]
    reads.windowLists = lists
    let records = windows.map {
      CGWindowRecord.test(id: CGWindowID($0.id.rawValue), processID: $0.processID!, title: $0.title, frame: $0.frame)
    }
    var access = reads.access()
    let hungList = AssumedThreadSafe(hungElements), list = access.applicationWindows
    let fixture = AssumedThreadSafe(self)
    // The list arrives without its windows, then each window read times out.
    access.applicationWindows = { element, pid in
      let listed = list(element, pid)
      return pid == 41 ? (fixture.value.hung.withLock { $0 } ? [] : hungList.value) : listed
    }
    access.cachedWindowState = { _ in
      fixture.value.stateReads.withLock { $0 += 1 }
      fixture.value.spendFailedRead()
      return (.cannotComplete, nil)
    }
    access.snapshotCGWindows = { fixture.value.inventoryAvailable.withLock { $0 } ? records : nil }
    access.nativeFocus = { _ in nil }
    access.leftMouseButtonDown = { false }
    engine.discoveryMeasurementAccess = access
    engine.readApplicationFacts = { _, _ in
      RunningApplicationFacts(terminated: false, regular: true, bundleIdentifier: "measurement", localizedName: nil)
    }
    engine.primeCachedWindows(
      processIDs: [41, 42], appID: { _ in "measurement" }, windows: windows,
      elementsByID: elements, applicationWindows: lists)
    engine.overviewPresentationActive = true
    return (platform, Set(windows.map(\.id)))
  }

  private func snap(_ engine: SnapshotEngine, at now: Double) -> Set<WindowID> {
    reads.state.withLock { $0.now = now }
    return Set(engine.snapshot(config: config, forceFullWindowRefresh: false).windows.map(\.id))
  }

  private func spendFailedRead() {
    let duration = failureDuration.withLock { $0 }
    reads.state.withLock { $0.now += duration }
  }

  private var clock: Double { reads.state.withLock { $0.now } }

  private var hungListReads: Int { reads.state.withLock { $0.listCalls[41] ?? 0 } }

  /// Runs each retry when it falls due; returns the time of the last one.
  @MainActor private func backOff(_ engine: SnapshotEngine, passes: Int) -> Double {
    engine.recordObservation(.windows, processID: 41)
    _ = snap(engine, at: 0)
    var now = 0.0
    for _ in 1..<passes {
      now = engine.processWindowRetryDeadlines[41] ?? now
      _ = snap(engine, at: now)
    }
    return now
  }

  @MainActor @Test func aTimeoutEndsThePassForThatAppAndSpacesItsRetries() {
    let (platform, windowIDs) = fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    engine.recordObservation(.windows, processID: 41)
    var now = 0.0
    var delays: [Double] = []
    for pass in 1...7 {
      #expect(snap(engine, at: now) == windowIDs)
      #expect(stateReads.withLock { $0 } == pass)
      #expect(engine.retainedWindowIDs.count == 10)
      let next = engine.processWindowRetryDeadlines[41] ?? now
      delays.append(((next - clock) * 1_000).rounded() / 1_000)
      now = next
    }
    #expect(delays == [0.1, 0.2, 0.4, 0.5, 0.5, 0.5, 0.5])
    // The window inventory missing at one late retry closes nothing.
    inventoryAvailable.withLock { $0 = false }
    #expect(snap(engine, at: now) == windowIDs)
  }

  /// A launching app refuses within 10 ms, for seconds, and no event is certain to follow.
  @MainActor @Test func anImmediateRefusalKeepsTheShortRetry() {
    let (platform, windowIDs) = fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    failureDuration.withLock { $0 = 0.005 }
    engine.recordObservation(.windows, processID: 41)
    var now = 0.0
    for pass in 1...6 {
      #expect(snap(engine, at: now) == windowIDs)
      #expect(stateReads.withLock { $0 } == pass * 10)
      let next = engine.processWindowRetryDeadlines[41] ?? now
      #expect(abs(next - clock - 0.1) < 0.000001)
      now = next
    }
    hung.withLock { $0 = false }
    #expect(snap(engine, at: now) == windowIDs)
    #expect(engine.retainedWindowIDs.isEmpty)
    #expect(engine.processWindowRetryDeadlines[41] == nil)
  }

  @MainActor @Test func aHungAppStaysOutOfOtherAppsPasses() {
    let (platform, windowIDs) = fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    let now = backOff(engine, passes: 4)
    let before = hungListReads
    for step in 1...5 {
      engine.recordObservation(.windows, processID: 42)
      #expect(snap(engine, at: now + Double(step) / 20) == windowIDs)
    }
    #expect(hungListReads == before)
    #expect(reads.state.withLock { $0.listCalls[42] } == 5)
    #expect(engine.retainedWindowIDs.count == 10)
  }

  @MainActor @Test(arguments: [PlatformEventKind.focus, .windows, .frame])
  func anEventFromTheAppCutsItsBackoffShort(kind: PlatformEventKind) {
    let (platform, windowIDs) = fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    let now = backOff(engine, passes: 5)
    let before = hungListReads
    hung.withLock { $0 = false }
    engine.recordObservation(kind, processID: 41)
    #expect(snap(engine, at: now + 0.01) == windowIDs)
    #expect(hungListReads == before + 1)
    #expect(engine.retainedWindowIDs.isEmpty)
    #expect(engine.processWindowRetryDeadlines[41] == nil)
    // One later timeout starts over at the shortest delay.
    hung.withLock { $0 = true }
    engine.recordObservation(.windows, processID: 41)
    _ = snap(engine, at: now + 1)
    #expect(abs((engine.processWindowRetryDeadlines[41] ?? 0) - now - 1.15) < 0.000001)
  }

  @MainActor @Test func quittingOrANewSessionForgetsTheHang() {
    let (platform, windowIDs) = fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    let now = backOff(engine, passes: 5)
    engine.recordObservation(.applicationTerminated, processID: 41)
    #expect(snap(engine, at: now + 0.01).count == windowIDs.count - 10)
    #expect(engine.processWindowRetryDeadlines[41] == nil)
    #expect(engine.unresponsiveRetries.isEmpty)
    engine.unresponsiveRetries = [42: (5, 100)]
    engine.invalidateAccessibilitySession()
    _ = engine.consumeObservations()
    #expect(engine.unresponsiveRetries.isEmpty)
  }

  @MainActor @Test func timeoutsAndRefusalsNeverDisableBatchedReads() {
    let (platform, _) = fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    let element = AXUIElementCreateApplication(-61000)
    let calls = Mutex(0), error = Mutex(AXError.cannotComplete)
    let fixture = AssumedThreadSafe(self)
    engine.discoveryMeasurementAccess?.batchedAttributeReadError = { _ in
      calls.withLock { $0 += 1 }
      fixture.value.spendFailedRead()
      return error.withLock { $0 }
    }
    for pass in 1...5 {
      engine.unresponsiveProcessIDs = []
      for _ in 0..<3 { _ = engine.windowAttributes(element, processID: 41) }
      #expect(calls.withLock { $0 } == pass)
    }
    failureDuration.withLock { $0 = 0.005 }
    engine.unresponsiveProcessIDs = []
    for _ in 0..<5 { _ = engine.windowAttributes(element, processID: 41) }
    #expect(calls.withLock { $0 } == 10)
    #expect(engine.multipleAttributeReadsSupportedByProcess[41] == nil)
    #expect(engine.fallbackWindowAttributeReadCount == 0)
    engine.unresponsiveProcessIDs = []
    error.withLock { $0 = .notImplemented }
    _ = engine.windowAttributes(element, processID: 41)
    #expect(engine.multipleAttributeReadsSupportedByProcess[41] == false)
    // Reads made one by one are watched for a hang too.
    engine.unresponsiveProcessIDs = []
    let samples = Mutex(0)
    engine.discoveryMeasurementAccess?.now = { samples.withLock { $0 += 1 }; return 1000 }
    _ = engine.windowAttributes(element, processID: 41)
    #expect(samples.withLock { $0 } > 0)
  }
}
