import ApplicationServices
import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Synchronization
import Testing
@testable import DefiMacOS
@testable import DefiUI

struct FrameSettlementVerificationTests {
  private let target = Rect(x: 2, y: 37, width: 752, height: 902)
  private let rollback = Rect(x: 25, y: 37, width: 752, height: 902)

  /// A slow app past the messaging timeout: the write reports failure, yet the app moves.
  private final class MessagingTimeout: Sendable {
    let active = Mutex(false)
    /// Runs after the app moved a window, outside the fixture lock; a non-nil result is the write's.
    let afterMove = Mutex<(@Sendable (WindowID, CGPoint) -> Bool?)?>(nil)
    /// The widths the app takes; it keeps the nearest one.
    let widths = Mutex<ClosedRange<Double>?>(nil)
    let askedWidths = Mutex<[Double]>([])
    let answersSizes = Mutex(true)
  }

  private nonisolated func accessibilityWriter(reads: DiscoveryReadFixture,
    timeout: MessagingTimeout = MessagingTimeout()) -> AXFrameAccessibilityWriter {
    AXFrameAccessibilityWriter(
      positionWriter: { @Sendable write, point in
        let moved: WindowID? = reads.state.withLock { state in
          let hash = CFHash(write.element)
          guard var window = state.windowsByHash[hash] else { return nil }
          window.frame.x = point.x
          window.frame.y = point.y
          state.windowsByHash[hash] = window
          return window.id
        }
        guard let moved else { return false }
        if let result = timeout.afterMove.withLock({ $0 })?(moved, point) { return result }
        return !timeout.active.withLock { $0 }
      },
      sizeWriter: { @Sendable write, size in
        timeout.askedWidths.withLock { $0.append(size.width) }
        guard timeout.answersSizes.withLock({ $0 }) else { return false }
        let taken = timeout.widths.withLock { $0 }.map { min(max(size.width, $0.lowerBound), $0.upperBound) }
        return reads.state.withLock { state in
          let hash = CFHash(write.element)
          guard var window = state.windowsByHash[hash] else { return false }
          window.frame.width = taken ?? size.width
          window.frame.height = size.height
          state.windowsByHash[hash] = window
          return true
        }
      },
      sizeReader: { @Sendable element in
        reads.state.withLock { state in
          state.windowsByHash[CFHash(element)].map { CGSize(width: $0.frame.width, height: $0.frame.height) }
        }
      },
      positionReader: { @Sendable element in
        reads.state.withLock { state in
          state.windowsByHash[CFHash(element)].map { CGPoint(x: $0.frame.x, y: $0.frame.y) }
        }
      },
      frameReader: { @Sendable element in reads.state.withLock { $0.windowsByHash[CFHash(element)]?.frame } },
      enhancedUIWriter: { @Sendable _, _ in true },
    )
  }

  @MainActor private func fixture(timeout: MessagingTimeout = MessagingTimeout()) async
    -> (MacOSPlatform, DiscoveryReadFixture, WindowID, Double) {
    let reads = DiscoveryReadFixture()
    reads.revealsNewWindow = false
    reads.failsProcess = nil
    let coordinator = AXFrameCoordinator(accessibilityWriter: accessibilityWriter(reads: reads, timeout: timeout))
    let platform = makeTestPlatform(frameCoordinator: coordinator)
    let engine = platform.snapshotEngine
    let start = ProcessInfo.processInfo.systemUptime
    reads.state.withLock { $0.now = start }
    let id = WindowID(rawValue: 4101)
    var windows: [Window] = []
    for index in 1...3 {
      let pid: pid_t = index == 3 ? 42 : 41
      let windowID = WindowID(rawValue: 4100 + UInt64(index))
      let element = AXUIElementCreateApplication(-61000 - Int32(index))
      let window = Window(id: windowID, appID: "measurement", title: "known-\(index)",
        frame: Rect(x: Double(index * 1000), y: 37, width: 752, height: 902),
        role: kAXWindowRole, subrole: kAXStandardWindowSubrole, processID: pid)
      windows.append(window)
      engine.elements[windowID] = element
      engine.processIDs[windowID] = pid
      reads.windowLists[pid, default: []].append(element)
      reads.windowsByHash[CFHash(element)] = window
    }
    engine.applications = [41: AXUIElementCreateApplication(-41), 42: AXUIElementCreateApplication(-42)]
    engine.applicationIDsByProcess = [41: "measurement", 42: "measurement"]
    engine.enhancedUIByProcess = [41: false, 42: false]
    engine.hasCompletedWindowSnapshot = true
    engine.overviewPresentationActive = true
    engine.lastApplicationWindowElements = reads.windowLists
    engine.lastSnapshotWindows = windows
    engine.latestObservedFrames = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
    var access = reads.access()
    access.snapshotCGWindows = {
      reads.state.withLock { state in
        state.windowsByHash.values.map {
          CGWindowRecord(id: UInt32($0.id.rawValue), processID: $0.processID!, layer: 0,
            title: $0.title, frame: $0.frame, isOnscreen: true)
        }
      }
    }
    access.nativeFocus = { _ in nil }
    // The mod-drag tests press the process-wide button while these run.
    access.leftMouseButtonDown = { false }
    engine.discoveryMeasurementAccess = access
    engine.lastMonitorFrames = [Rect(x: 0, y: 0, width: 4000, height: 1200)]
    await apply(target, id: id, platform: platform)
    return (platform, reads, id, start)
  }

  private func setFrame(_ frame: Rect, id: WindowID, reads: DiscoveryReadFixture) {
    reads.state.withLock { state in
      for hash in state.windowsByHash.keys where state.windowsByHash[hash]?.id == id {
        state.windowsByHash[hash]?.frame = frame
      }
    }
  }

  private func setNow(_ now: Double, reads: DiscoveryReadFixture) {
    reads.state.withLock { $0.now = now }
  }

  private func frame(of id: WindowID, in reads: DiscoveryReadFixture) -> Rect? {
    reads.windowsByHash.values.first { $0.id == id }?.frame
  }

  private func snap(_ engine: SnapshotEngine, force: Bool = false) -> DesktopSnapshot {
    engine.snapshot(config: Config(), forceFullWindowRefresh: force)
  }

  @MainActor private func apply(
    _ assignments: [FrameAssignment], platform: MacOSPlatform,
    positionsOnly: Bool = true, hiddenWindowIDs: Set<WindowID> = [], drain: Bool = true
  ) async {
    platform.frameCoordinator.running = true
    await platform.apply(assignments, hiddenWindowIDs: hiddenWindowIDs,
      positionsOnly: positionsOnly, updateVisibility: false)
    if drain { platform.frameCoordinator.drain() }
  }

  @MainActor private func apply(_ frame: Rect, id: WindowID, platform: MacOSPlatform) async {
    await apply([FrameAssignment(windowID: id, frame: frame)], platform: platform)
  }

  /// Two reads far enough apart to call a drift stable: the second one repairs it.
  private func settle(_ id: WindowID, on coordinator: AXFrameCoordinator) {
    coordinator.verifyInitialSettlementTarget(windowID: id)
    coordinator.lock.withLock {
      coordinator.initialSettlementDriftSamples[id] = coordinator.initialSettlementDriftSamples[id].map {
        InitialSettlementDriftSample(generation: $0.generation, frame: $0.frame, observedAt: $0.observedAt - 1)
      }
    }
    coordinator.verifyInitialSettlementTarget(windowID: id)
  }

  /// A parked window waits at its own size, which its parked frame may not know yet.
  @MainActor @Test func settlementResizesAWindowOnlyOnceItIsShown() async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    platform.snapshotEngine.initialFrameSettlementDeadlines[id] = start + 60
    await apply([FrameAssignment(windowID: id, frame: Rect(x: 3999, y: 37, width: 640, height: 440))],
      platform: platform, hiddenWindowIDs: [id])
    let real = Rect(x: 3999, y: 37, width: 1515, height: 1100)
    setFrame(real, id: id, reads: reads)
    settle(id, on: platform.frameCoordinator)
    #expect(frame(of: id, in: reads) == real)

    let column = Rect(x: 8, y: 37, width: 1515, height: 902)
    await apply(column, id: id, platform: platform)
    settle(id, on: platform.frameCoordinator)
    #expect(frame(of: id, in: reads) == column)
  }

  @MainActor @Test(arguments: [false, true])
  func silentRollbackIsReadAfterQuarantine(earlyMatch: Bool) async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    setNow(start + 0.2, reads: reads)
    setFrame(earlyMatch ? target : rollback, id: id, reads: reads)
    engine.recordObservation(.frame, processID: 41, windowID: id)
    let early = snap(engine)
    #expect(early.windows.first { $0.id == id }?.frame == (earlyMatch ? target : rollback))
    #expect(early.targetMismatches.isEmpty && platform.nextFrameCommitVerificationAt == start + 0.8)
    setFrame(rollback, id: id, reads: reads)
    setNow(start + 0.9, reads: reads)
    #expect(platform.requestDueFrameCommitVerification(now: start + 0.9))
    #expect(!platform.requestDueFrameCommitVerification(now: start + 0.9))
    let final = snap(engine)
    #expect(final.freshFrameObservationIDs.contains(id) && final.externallyChangedFrames.isEmpty)
    #expect(final.targetMismatches == [FrameMismatch(windowID: id, actual: rollback, target: target)])
    #expect(engine.pendingFrameCorrections[id] == rollback)
    let cached = snap(engine)
    #expect(cached.windows.first { $0.id == id }?.frame == rollback)
    #expect(engine.pendingFrameCorrections[id] == rollback && engine.pendingFrameDebtWindowIDs.contains(id))
    await apply(target, id: id, platform: platform)
    setNow(start + 1.8, reads: reads)
    let verified = snap(engine)
    #expect(verified.windows.first { $0.id == id }?.frame == target && verified.targetMismatches.isEmpty)
    #expect(engine.frameCommitExpectations[id] == nil && !engine.pendingFrameDebtWindowIDs.contains(id))
  }

  /// A workspace switch moves a window without resizing it, and macOS can stop it short of its place.
  /// The layout that follows may hold it back for a pending focus: a later one still resizes it.
  @MainActor @Test func aHeldBackWindowIsResizedOnceReleased() async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    let column = Rect(x: target.x + 100, y: 37, width: 1200, height: 902)
    let assignments = [FrameAssignment(windowID: id, frame: column)]
    await apply(assignments, platform: platform)
    let pulledBack = Rect(x: column.x + 300, y: 37, width: target.width, height: 902)
    setFrame(pulledBack, id: id, reads: reads)
    setNow(start + 0.2, reads: reads)
    engine.recordObservation(.frame, processID: 41, windowID: id)
    #expect(snap(engine).targetMismatches == [FrameMismatch(windowID: id, actual: pulledBack, target: column)])
    await platform.apply(assignments, skipping: [id], updateVisibility: false)
    await platform.keepFrameCorrections(of: [id])
    setNow(start + 0.4, reads: reads)
    _ = snap(engine)
    #expect(frame(of: id, in: reads) == pulledBack)
    await apply(assignments, platform: platform, positionsOnly: false)
    #expect(frame(of: id, in: reads) == column)
  }

  @MainActor @Test func writtenWindowIsVerifiedBeforeQuarantineAndAgainAtDeadline() async throws {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    let early = try #require(platform.nextFrameCommitVerificationAt)
    #expect(early < start + 0.8)
    setNow(early, reads: reads)
    #expect(snap(engine).freshFrameObservationIDs.contains(id))
    #expect(engine.observedFrameCommitCount == 1 && engine.frameCommitExpectations[id]?.verificationAttempts == 0)
    #expect(platform.nextFrameCommitVerificationAt == start + 0.8)
  }

  @MainActor @Test func widthChangeAndSilentSiblingRollbackConvergeTogether() async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine, sibling = WindowID(rawValue: 4102)
    let resized = Rect(x: 2, y: 37, width: 600, height: 902)
    let siblingTarget = Rect(x: 618, y: 37, width: 752, height: 902)
    let siblingRollback = Rect(x: 641, y: 37, width: 752, height: 902)
    let assignments = [FrameAssignment(windowID: id, frame: resized),
      FrameAssignment(windowID: sibling, frame: siblingTarget)]
    setNow(start + 0.1, reads: reads)
    await apply(assignments, platform: platform, positionsOnly: false)
    #expect(frame(of: id, in: reads) == resized && frame(of: sibling, in: reads) == siblingTarget)
    setFrame(siblingRollback, id: sibling, reads: reads)
    setNow(start + 0.3, reads: reads)
    engine.recordObservation(.frame, processID: 41, windowID: sibling)
    let early = snap(engine)
    #expect(early.windows.first { $0.id == sibling }?.frame == siblingRollback && early.targetMismatches.isEmpty)
    setNow(start + 1, reads: reads)
    let final = snap(engine)
    #expect(final.windows.first { $0.id == id }?.frame == resized)
    #expect(final.targetMismatches == [FrameMismatch(windowID: sibling, actual: siblingRollback, target: siblingTarget)])
    #expect(engine.pendingFrameCorrections == [sibling: siblingRollback] && engine.pendingFrameDebtWindowIDs == [sibling])
    await apply(assignments, platform: platform, positionsOnly: false)
    setNow(start + 2, reads: reads)
    let corrected = snap(engine)
    #expect(corrected.windows.first { $0.id == id }?.frame == resized)
    #expect(corrected.windows.first { $0.id == sibling }?.frame == siblingTarget)
    #expect(corrected.targetMismatches.isEmpty && engine.pendingFrameCorrections.isEmpty)
    #expect(engine.pendingFrameDebtWindowIDs.isEmpty && engine.frameCommitExpectations.isEmpty)
  }

  @MainActor @Test(arguments: [true, false])
  func silentFinalMatchRecordsFirstObservationAndRetiresDebt(earlyObservation: Bool) async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    if earlyObservation {
      setNow(start + 0.2, reads: reads)
      engine.recordObservation(.frame, processID: 41, windowID: id)
      #expect(snap(engine).windows.first { $0.id == id }?.frame == target && engine.frameCommitExpectations[id] != nil)
    }
    setNow(start + 0.9, reads: reads)
    let final = snap(engine)
    #expect(final.windows.first { $0.id == id }?.frame == target && final.freshFrameObservationIDs == [id])
    #expect(final.targetMismatches.isEmpty && engine.observedFrameCommitCount == 1)
    #expect(engine.frameCommitExpectations[id] == nil && !engine.pendingFrameDebtWindowIDs.contains(id))
  }

  @MainActor @Test func readStartingBeforeDeadlineCannotVerifyAfterDeadline() async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    var access = reads.access()
    let original = access.windowAttributes
    access.snapshotCGWindows = engine.discoveryMeasurementAccess?.snapshotCGWindows
    access.nativeFocus = { _ in nil }
    access.windowAttributes = { element, pid in
      let result = original(element, pid)
      reads.state.withLock { $0.now = start + 0.9 }
      return result
    }
    engine.discoveryMeasurementAccess = access
    setNow(start + 0.7, reads: reads)
    engine.recordObservation(.frame, processID: 41, windowID: id)
    #expect(snap(engine).windows.first { $0.id == id }?.frame == target && engine.frameCommitExpectations[id] != nil)
    setFrame(rollback, id: id, reads: reads)
    #expect(snap(engine).targetMismatches == [FrameMismatch(windowID: id, actual: rollback, target: target)])
  }

  /// Chromium can omit an on-screen window from its AX list or fail its attribute reads.
  @MainActor @Test(arguments: [false, true], [false, true])
  func retainedWindowSettlesFromWindowServer(unlisted: Bool, moved: Bool) async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    if unlisted {
      let element = engine.elements[id]!
      reads.windowLists[41]?.removeAll { CFEqual($0, element) }
    } else {
      var failedAccess = engine.discoveryMeasurementAccess!
      failedAccess.windowAttributes = { _, _ in AXWindowAttributes(minimized: nil, frame: nil, title: "", role: nil, subrole: nil) }
      engine.discoveryMeasurementAccess = failedAccess
    }
    if !moved { setFrame(rollback, id: id, reads: reads) }
    setNow(start + 0.9, reads: reads)
    engine.recordObservation(.windows, processID: 41)
    let retained = snap(engine)
    #expect(retained.windows.first { $0.id == id }?.frame == (moved ? target : rollback))
    #expect(!retained.freshFrameObservationIDs.contains(id) && engine.frameCommitExpectations[id] == nil)
    #expect(engine.pendingFrameCorrections[id] == (moved ? nil : rollback))
    #expect(engine.pendingFrameDebtWindowIDs.contains(id) == !moved)
  }

  @MainActor @Test func unattemptedVerificationStillExhaustsAfterTheDeadline() async throws {
    let (platform, _, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    for time in [0.9, 1.0, 1.1] {
      #expect(engine.requestDueFrameCommitVerification(now: start + time))
      let read = try #require(engine.captureFrameCommitReads()[id])
      engine.finishFrameCommitReads([id: read], attemptedWindowIDs: [], now: start + time)
    }
    #expect(engine.frameCommitExpectations[id]?.verificationAttempts == 0 && platform.nextFrameCommitVerificationAt != nil)
    #expect(engine.requestDueFrameCommitVerification(now: start + 5))
    let late = try #require(engine.captureFrameCommitReads()[id])
    engine.finishFrameCommitReads([id: late], attemptedWindowIDs: [], now: start + 5)
    #expect(engine.frameCommitExpectations[id]?.verification == .watchdog && platform.nextFrameCommitVerificationAt == nil)
  }

  @MainActor @Test func exhaustedVerificationDoesNotForceUnrelatedSnapshots() async throws {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    for time in [0.9, 1.3, 1.8] {
      #expect(engine.requestDueFrameCommitVerification(now: start + time))
      let read = try #require(engine.captureFrameCommitReads()[id])
      engine.finishFrameCommitReads([id: read], attemptedWindowIDs: [id], now: start + time)
    }
    #expect(engine.frameCommitExpectations[id]?.verificationAttempts == 3 && platform.nextFrameCommitVerificationAt == nil)
    #expect(engine.retainedWindowIDs.isEmpty)
    setFrame(rollback, id: id, reads: reads)
    let calls = reads.state.withLock { $0.attributeCalls }
    setNow(start + 2.3, reads: reads)
    let cached = snap(engine)
    #expect(cached.windows.first { $0.id == id }?.frame == Rect(x: 1000, y: 37, width: 752, height: 902))
    #expect(cached.freshFrameObservationIDs.isEmpty && reads.state.withLock { $0.attributeCalls } == calls)
    #expect(engine.frameCommitExpectations[id]?.verification == .watchdog)
    setNow(start + 30, reads: reads)
    let watchdog = snap(engine, force: true)
    #expect(watchdog.windows.first { $0.id == id }?.frame == rollback)
    #expect(watchdog.targetMismatches == [FrameMismatch(windowID: id, actual: rollback, target: target)])
    #expect(engine.pendingFrameCorrections[id] == rollback && engine.pendingFrameDebtWindowIDs.contains(id))
  }

  @MainActor @Test func deferredReadDoesNotSpendVerificationAttempts() async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    setFrame(rollback, id: id, reads: reads)
    setNow(start + 0.9, reads: reads)
    let moving = Mutex(true)
    engine.overlayMoving = { moving.withLock { $0 } }
    let deferred = snap(engine)
    #expect(deferred.windows.first { $0.id == id }?.frame == Rect(x: 1000, y: 37, width: 752, height: 902))
    #expect(engine.frameCommitExpectations[id]?.verificationAttempts == 0)
    moving.withLock { $0 = false }
    setNow(start + 1.2, reads: reads)
    #expect(snap(engine).targetMismatches == [FrameMismatch(windowID: id, actual: rollback, target: target)])
  }

  @MainActor @Test func reissuedTargetAgainstAMinimumWidthIsOnlyObservedAtItsDeadline() async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine, clamped = Rect(x: 2, y: 37, width: 772, height: 902)
    setFrame(clamped, id: id, reads: reads)
    setNow(start + 0.9, reads: reads)
    #expect(snap(engine).targetMismatches == [FrameMismatch(windowID: id, actual: clamped, target: target)])
    setNow(start + 1, reads: reads)
    await apply([FrameAssignment(windowID: id, frame: target)], platform: platform, positionsOnly: false)
    setFrame(clamped, id: id, reads: reads)
    setNow(start + 1.2, reads: reads)
    engine.recordObservation(.frame, processID: 41, windowID: id)
    let early = snap(engine)
    #expect(early.targetMismatches.isEmpty && early.freshFrameObservationIDs.isEmpty)
    setNow(start + 1.9, reads: reads)
    let deadline = snap(engine)
    #expect(deadline.freshFrameObservationIDs == [id])
    #expect(deadline.targetMismatches == [FrameMismatch(windowID: id, actual: clamped, target: target)])
  }

  @MainActor @Test func anotherProcessCommitDoesNotCancelOrRefreshThisWindowsSibling() async {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine, other = WindowID(rawValue: 4103)
    let otherTarget = Rect(x: 3000, y: 37, width: 752, height: 902)
    engine.targetFrames[other] = otherTarget
    engine.registerFrameCommit(FrameCommitExpectation(commitID: 999, from: otherTarget,
      target: otherTarget, issuedAt: start + 0.1, deadline: start + 2, observedAt: nil), for: other)
    setFrame(rollback, id: id, reads: reads)
    setNow(start + 0.9, reads: reads)
    let first = snap(engine)
    #expect(first.freshFrameObservationIDs == [id])
    #expect(first.targetMismatches == [FrameMismatch(windowID: id, actual: rollback, target: target)])
    #expect(engine.frameCommitExpectations[other]?.target == otherTarget)
    #expect(first.windows.first { $0.id.rawValue == 4102 }?.frame == Rect(x: 2000, y: 37, width: 752, height: 902))
    setNow(start + 2.1, reads: reads)
    let second = snap(engine)
    #expect(second.freshFrameObservationIDs == [other] && second.windows.first { $0.id == other }?.frame == otherTarget)
    #expect(engine.frameCommitExpectations[other] == nil && engine.pendingFrameCorrections[id] == rollback)
  }

  @MainActor @Test func pendingWriteDefersVerificationWithoutSpendingRetryAndSiblingStillSettles() async {
    let (platform, reads, id, start) = await fixture()
    defer { platform.frameCoordinator.drain() }
    let engine = platform.snapshotEngine, sibling = WindowID(rawValue: 4102)
    let siblingTarget = Rect(x: 2000, y: 37, width: 752, height: 902)
    let nextTarget = Rect(x: 8, y: 37, width: 752, height: 902)
    setNow(start + 0.1, reads: reads)
    await apply([FrameAssignment(windowID: id, frame: nextTarget),
      FrameAssignment(windowID: sibling, frame: siblingTarget)], platform: platform, drain: false)
    engine.registerFrameCommit(FrameCommitExpectation(commitID: 999, from: siblingTarget,
      target: siblingTarget, issuedAt: start, deadline: start + 0.8, observedAt: nil), for: sibling)
    #expect(platform.frameCoordinator.pendingWindowIDs == [id])
    setNow(start + 1, reads: reads)
    let waiting = snap(engine)
    #expect(waiting.windows.first { $0.id == id }?.frame == target && waiting.windows.first { $0.id == sibling }?.frame == siblingTarget)
    #expect(waiting.targetMismatches.isEmpty && engine.frameCommitExpectations[id]?.verificationAttempts == 0)
    #expect(engine.frameCommitExpectations[sibling] == nil)
    platform.frameCoordinator.drain()
    setNow(start + 1.5, reads: reads)
    let final = snap(engine)
    #expect(final.windows.first { $0.id == id }?.frame == nextTarget)
    #expect(engine.frameCommitExpectations[id] == nil && !engine.pendingFrameDebtWindowIDs.contains(id))
  }

  /// A slow app moves its window after the write timed out: the next horizontal move must
  /// not diff against the place the window left and skip parking it on screen.
  @MainActor @Test func timedOutWriteDoesNotHideTheNextMove() async {
    let timeout = MessagingTimeout()
    let (platform, reads, id, _) = await fixture(timeout: timeout)
    defer { withExtendedLifetime(platform) {} }
    let parked = Rect(x: 3999, y: 37, width: 752, height: 902), shown = Rect(x: 760, y: 37, width: 752, height: 902)
    func move(_ frame: Rect) async {
      platform.frameCoordinator.running = true
      await platform.apply([FrameAssignment(windowID: id, frame: frame)],
        ribbonFrames: [FrameAssignment(windowID: id, frame: frame)], positionsOnly: true,
        updateVisibility: false, source: "command-animation")
      platform.frameCoordinator.drain()
    }
    await move(parked)
    timeout.active.withLock { $0 = true }; await move(shown); timeout.active.withLock { $0 = false }
    #expect(frame(of: id, in: reads) == shown)
    await move(parked)
    #expect(frame(of: id, in: reads) == parked)
  }

  /// Niri sends a client the same size once; an app here gets a few chances, since a busy one can drop a resize.
  @MainActor @Test(arguments: [false, true])
  func aRefusedWidthIsAskedAFewTimesThenLeftAlone(parked: Bool) async throws {
    let app = MessagingTimeout()
    let (platform, reads, id, start) = await fixture(timeout: app)
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    let display = try #require(snap(engine).monitors.first?.frame)
    engine.lastMonitorFrames = [display]
    var now = start
    func rounds(_ count: Int, _ frame: Rect, upTo asks: Int = .max) async -> [Double] {
      app.askedWidths.withLock { $0.removeAll() }
      // As the daemon does: a read soon after the write, then one once it had its time.
      for _ in 0..<count {
        for wait in [0.12, 0.88] where app.askedWidths.withLock({ $0.count }) < asks {
          await apply([FrameAssignment(windowID: id, frame: frame)], platform: platform,
            positionsOnly: false, hiddenWindowIDs: parked ? [id] : [])
          now += wait
          setNow(now, reads: reads)
          _ = platform.requestDueFrameCommitVerification(now: now)
          engine.recordObservation(.frame, processID: 41, windowID: id)
          _ = snap(engine)
        }
      }
      return app.askedWidths.withLock { $0 }
    }
    /// A window parked left of the display shows its right edge.
    func column(_ width: Double) -> Rect {
      Rect(x: display.x + (parked ? 1 - width : 40), y: display.y, width: width, height: 502)
    }

    // macOS pulls a window left wholly off the display back in by more than a sliver.
    app.afterMove.withLock {
      $0 = { moved, point in
        guard let width = self.frame(of: moved, in: reads)?.width, point.x + width <= display.x else { return nil }
        self.setFrame(Rect(x: display.x + 40 - width, y: point.y, width: width, height: 502), id: moved, reads: reads)
        return nil
      }
    }
    app.widths.withLock { $0 = 850...900 }
    // Four asks; the first, which also moves a visible window, writes the size again after the move.
    let writes = parked ? 4 : 5
    #expect(await rounds(5, column(1298)) == Array(repeating: 1298, count: writes))
    #expect(await rounds(8, column(1298)).isEmpty)
    #expect(frame(of: id, in: reads) == column(900))
    #expect(await !platform.hasPendingFrameDebt)
    #expect(await platform.pendingFrameWindowIDs.isEmpty)

    // Still moved, without another resize.
    var moved = column(1298)
    moved.y += 20
    #expect(await rounds(2, moved).isEmpty)
    #expect(frame(of: id, in: reads)?.y == moved.y)

    // Another width, or an app that changed its own, is a new question.
    #expect(await rounds(5, column(1400)) == Array(repeating: 1400, count: writes))
    app.widths.withLock { $0 = nil }
    setFrame(column(870), id: id, reads: reads)
    engine.recordObservation(.frame, processID: 41, windowID: id)
    _ = snap(engine)
    #expect(await rounds(3, column(1400)) == [1400])
    #expect(frame(of: id, in: reads) == column(1400))

    // Asked for the size it kept, then for the refused one again: that is a new question.
    app.widths.withLock { $0 = 850...900 }
    _ = await rounds(5, column(1298))
    #expect(await rounds(2, column(1298)).isEmpty)
    #expect(await rounds(2, column(900)).isEmpty)
    #expect(await !rounds(1, column(1298)).isEmpty)

    // An app that stops answering at the last ask has not refused again.
    _ = await rounds(2, column(900))
    #expect(await rounds(5, column(1200), upTo: 3).count == 3)
    app.answersSizes.withLock { $0 = false }
    #expect(await rounds(5, column(1200), upTo: 1) == [1200])
    // Taking a move is no answer about the size.
    moved = column(1200)
    moved.y += 20
    await apply([FrameAssignment(windowID: id, frame: moved)], platform: platform,
      positionsOnly: true, hiddenWindowIDs: parked ? [id] : [])
    #expect(await !rounds(2, moved).isEmpty)
  }

  /// A slow app applies a superseded write after it timed out, and the layout parking the
  /// window again is itself superseded before reaching it: the next layout keeping that
  /// parked target must still write it, not trust where the window was last confirmed.
  @MainActor @Test func lateSupersededWriteIsRepairedWhenTheNextLayoutKeepsItsTarget() async {
    let timeout = MessagingTimeout()
    let (platform, reads, sibling, _) = await fixture(timeout: timeout)
    defer { withExtendedLifetime(platform) {} }
    let id = WindowID(rawValue: 4102), parked = Rect(x: 3999, y: 37, width: 752, height: 902)
    let shown = Rect(x: 760, y: 37, width: 752, height: 902), siblingMoved = Rect(x: 1520, y: 37, width: 752, height: 902)
    @Sendable func layout(_ siblingFrame: Rect, _ frame: Rect) {
      onNavigationActor {
        platform.apply([FrameAssignment(windowID: sibling, frame: siblingFrame), FrameAssignment(windowID: id, frame: frame)],
          hiddenWindowIDs: frame == parked ? [id] : [], positionsOnly: true, updateVisibility: false)
      }
    }
    await apply([FrameAssignment(windowID: sibling, frame: target), FrameAssignment(windowID: id, frame: parked)],
      platform: platform, hiddenWindowIDs: [id])
    #expect(frame(of: id, in: reads) == parked)

    let planned = Mutex(Set<WindowID>())
    timeout.afterMove.withLock {
      $0 = { moved, point in
        guard planned.withLock({ $0.insert(moved).inserted }) else { return nil }
        if moved == id, point.x == shown.x { layout(siblingMoved, parked); return false }
        if moved == sibling, point.x == siblingMoved.x { layout(siblingMoved, parked); return true }
        return nil
      }
    }
    await apply([FrameAssignment(windowID: sibling, frame: target), FrameAssignment(windowID: id, frame: shown)],
      platform: platform)
    #expect(planned.withLock { $0 } == [id, sibling])
    #expect(frame(of: sibling, in: reads) == siblingMoved && frame(of: id, in: reads) == parked)
  }

  /// A window entering the strip whose queued write a newer layout superseded keeps
  /// that target; the newer layout must still move it instead of leaving it parked.
  @MainActor @Test func supersededWriteIsReissuedWhenTheNextLayoutKeepsItsTarget() async {
    let (platform, reads, id, _) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let sibling = WindowID(rawValue: 4102), entered = Rect(x: 760, y: 37, width: 752, height: 902)
    await apply([FrameAssignment(windowID: id, frame: entered),
      FrameAssignment(windowID: sibling, frame: Rect(x: 1520, y: 37, width: 752, height: 902))], platform: platform, drain: false)
    await apply([FrameAssignment(windowID: id, frame: entered),
      FrameAssignment(windowID: sibling, frame: Rect(x: 1530, y: 37, width: 752, height: 902))], platform: platform)
    #expect(frame(of: id, in: reads) == entered)
  }

  /// A layout turning back before the queued write ran must still write the target it returns to.
  @MainActor @Test func reversalBeforeAQueuedWriteRunsWritesTheReturnTarget() async {
    let (platform, reads, id, _) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let sibling = Rect(x: 1520, y: 37, width: 752, height: 902), shown = Rect(x: 760, y: 37, width: 752, height: 902)
    let away = Rect(x: 8, y: 37, width: 752, height: 902)
    await apply([FrameAssignment(windowID: id, frame: shown),
      FrameAssignment(windowID: WindowID(rawValue: 4102), frame: sibling)], platform: platform)
    for rect in [away, shown] {
      await apply([FrameAssignment(windowID: id, frame: rect),
        FrameAssignment(windowID: WindowID(rawValue: 4102), frame: sibling)], platform: platform, drain: false)
    }
    platform.frameCoordinator.drain()
    #expect(frame(of: id, in: reads) == shown)
  }

  @MainActor @Test(arguments: ["input", "process-event", "same-target", "new-target"])
  func supersededReadCannotRetireOrCorrectCurrentCommit(cause: String) async throws {
    let (platform, reads, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine, originalExpectation = try #require(engine.frameCommitExpectations[id])
    let nextTarget = cause == "new-target" ? Rect(x: 8, y: 37, width: 752, height: 902) : target
    let once = Mutex(false)
    var access = engine.discoveryMeasurementAccess!
    let attributes = access.windowAttributes
    access.windowAttributes = { @Sendable element, pid in
      let result = attributes(element, pid)
      if once.withLock({ value in let first = !value; value = true; return first }) {
        switch cause {
        case "input": engine.userInputTracker.invalidate(at: start + 1)
        case "process-event": engine.recordObservation(.frame, processID: pid, windowID: id)
        default:
          engine.targetFrames[id] = nextTarget
          engine.registerFrameCommit(FrameCommitExpectation(commitID: originalExpectation.commitID + 1,
            from: originalExpectation.from, target: nextTarget, issuedAt: originalExpectation.issuedAt,
            deadline: start + 1.7, observedAt: nil), for: id)
        }
      }
      return result
    }
    engine.discoveryMeasurementAccess = access
    setFrame(rollback, id: id, reads: reads)
    setNow(start + 0.9, reads: reads)
    #expect(snap(engine).targetMismatches.isEmpty && engine.pendingFrameCorrections[id] == nil)
    #expect(engine.frameCommitExpectations[id]?.target == nextTarget && engine.frameCommitExpectations[id]?.verificationAttempts == 0)
    setNow(start + 1.8, reads: reads)
    #expect(snap(engine).targetMismatches == [FrameMismatch(windowID: id, actual: rollback, target: nextTarget)])
    #expect(engine.pendingFrameCorrections[id] == rollback && engine.pendingFrameDebtWindowIDs.contains(id))
  }

  @MainActor @Test(arguments: ["withdraw", "element", "pid", "application", "hidden", "destroy", "terminate", "session", "display"])
  func invalidatedCommitCannotReintroduceDebt(cause: String) async throws {
    let (platform, _, id, start) = await fixture()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    let read = try #require(engine.captureFrameCommitReads()[id])
    switch cause {
    case "withdraw": engine.targetFrames[id] = nil
    case "element": engine.elements[id] = AXUIElementCreateApplication(-999)
    case "pid": engine.processIDs[id] = 99
    case "application": engine.applications[41] = AXUIElementCreateApplication(-999)
    case "hidden": engine.lastHiddenWindowIDs = [id]
    case "destroy": engine.recordObservation(.windows, processID: 41, windowID: id)
    case "terminate": engine.recordObservation(.applicationTerminated, processID: 41)
    case "session": engine.invalidateAccessibilitySession()
    default: await platform.invalidateFrameStateForDisplayChange()
    }
    #expect(engine.frameCommitExpectations[id] == nil)
    if case .stale = engine.observeFrameCommit(read, actual: rollback, sampledAt: start + 0.9,
      now: start + 0.9, externalGesture: false) {} else { Issue.record("Invalidated read was accepted") }
    engine.finishFrameCommitReads([id: read], attemptedWindowIDs: [id], now: start + 0.9)
    #expect(engine.pendingFrameCorrections[id] == nil)
    #expect(!engine.pendingFrameDebtWindowIDs.contains(id))
    #expect(engine.frameCommitExpectations[id] == nil)
  }

}
