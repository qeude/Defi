import ApplicationServices
import Darwin
import DefiCore
import DefiModel
import Synchronization
import Testing

@testable import DefiMacOS
@testable import DefiUI

struct FrameCommitTests {
  @Test func overviewExitAcceptsVerifiedParkingDespiteNativeVerticalClamping() {
    let visible = WindowID(rawValue: 1), parked = WindowID(rawValue: 2)
    let monitor = Rect(x: 0, y: 0, width: 1512, height: 910)
    let shown = Rect(x: 0, y: 37, width: 752, height: 902)
    let target = Rect(x: 1511, y: 37, width: 752, height: 902)
    let clamped = Rect(x: 1511, y: 30, width: 752, height: 902)
    func ready(_ actual: Rect, pending: Set<WindowID> = []) -> Bool {
      overviewExitFramesAreReady(windowIDs: [visible, parked], hiddenWindowIDs: [parked],
        pendingWriteWindowIDs: pending, unresolvedWindowIDs: [parked],
        targets: [visible: shown, parked: target], observed: [visible: shown, parked: actual],
        monitorFrames: [monitor])
    }
    #expect(ready(clamped), "A safe parked window must not disable the visible zoom handoff")
    #expect(!ready(shown), "A parking leak must still prevent uncovering native windows")
    #expect(!ready(clamped, pending: [parked]), "Outstanding writes must settle before uncovering")
    #expect(!overviewExitFramesAreReady(windowIDs: [visible], hiddenWindowIDs: [],
      pendingWriteWindowIDs: [], unresolvedWindowIDs: [visible], targets: [visible: shown],
      observed: [visible: shown], monitorFrames: [monitor]))
    #expect(!overviewExitFramesAreReady(windowIDs: [parked], hiddenWindowIDs: [parked],
      pendingWriteWindowIDs: [], unresolvedWindowIDs: [parked], targets: [parked: target],
      observed: [parked: clamped], monitorFrames: [monitor,
        Rect(x: 1512, y: 0, width: 1512, height: 910)]),
      "Parking must be safe on every monitor")
    #expect(!overviewExitFramesAreReady(windowIDs: [visible], hiddenWindowIDs: [],
      pendingWriteWindowIDs: [], unresolvedWindowIDs: [], targets: [visible: shown],
      observed: [visible: clamped], monitorFrames: [monitor]))
  }

  @Test
  func supersededOffscreenWriteDoesNotRetryAnObsoleteTarget() {
    let attempts = Mutex(0)
    var coordinator: AXFrameCoordinator!
    let writer = AXFrameAccessibilityWriter(
      positionWriter: { _, _ in
        attempts.withLock { $0 += 1 }
        coordinator.lock.lock()
        coordinator.latestGeneration = 2
        coordinator.lock.unlock()
        return true
      },
      positionReader: { _ in CGPoint(x: 2520, y: 40) },
    )
    coordinator = AXFrameCoordinator(accessibilityWriter: writer)
    coordinator.latestGeneration = 1
    let id = WindowID(rawValue: 1)
    let write = makeMotionWrite(fromX: 2568, toX: 1700, processID: -1, isParked: true)
    let frame = QueuedPositionFrame.test(source: "command-animation", writes: [id: write])
    _ = coordinator.applyBatch(
      ProcessWriteBatch(processID: -1, writes: [(key: id, value: write)]),
      frame: frame)
    #expect(attempts.withLock { $0 } == 1)
    #expect(coordinator.successfulFinalWritesByGeneration[1] == nil)
  }

  @Test
  func failedRetiredEnhancedUIRestoreRemainsRecoverable() {
    let attempts = Mutex(0)
    let coordinator = AXFrameCoordinator(accessibilityWriter: AXFrameAccessibilityWriter(
      enhancedUIWriter: { _, enabled in
        guard enabled else { return true }
        return attempts.withLock { $0 += 1; return $0 > 1 }
      }
    ))
    coordinator.processIsAlive = { _ in true }
    _ = coordinator.beginDeferredEnhancedUIRestore(
      processID: -1, application: AXUIElementCreateApplication(-1)
    )
    coordinator.pruneProcessLatencyState(liveProcessIDs: [])
    coordinator.enhancedUIRestoreGroup.wait()
    #expect(coordinator.hasDeferredEnhancedUIRestore(processID: -1))
    #expect(coordinator.processWriteQueues[-1] == nil)
    coordinator.invalidateAndWaitForWrites()
    #expect(attempts.withLock { $0 } == 2)
    #expect(!coordinator.hasDeferredEnhancedUIRestore(processID: -1))
  }

  @Test
  func terminatedApplicationIsNeverRestoredOrKept() {
    let enables = Mutex(0)
    let coordinator = AXFrameCoordinator(accessibilityWriter: AXFrameAccessibilityWriter(
      enhancedUIWriter: { _, enabled in
        if enabled { enables.withLock { $0 += 1 } }
        return !enabled
      }
    ))
    coordinator.processIsAlive = { _ in false }
    _ = coordinator.beginDeferredEnhancedUIRestore(
      processID: -1, application: AXUIElementCreateApplication(-1)
    )
    coordinator.pruneProcessLatencyState(liveProcessIDs: [])
    coordinator.enhancedUIRestoreGroup.wait()
    #expect(enables.withLock { $0 } == 0)
    #expect(!coordinator.hasDeferredEnhancedUIRestore(processID: -1))
    coordinator.pruneProcessLatencyState(liveProcessIDs: [])
    #expect(coordinator.enhancedUIRestoreGroup.wait(timeout: .now()) == .success)
    #expect(enables.withLock { $0 } == 0)
  }

  @Test
  func transientDiscoveryLossKeepsTheSameSerializedAXLane() {
    let enables = Mutex(0)
    let coordinator = AXFrameCoordinator(accessibilityWriter: AXFrameAccessibilityWriter(
      enhancedUIWriter: { _, enabled in
        if enabled { enables.withLock { $0 += 1 } }
        return true
      }
    ))
    coordinator.processIsAlive = { _ in true }
    _ = coordinator.beginDeferredEnhancedUIRestore(
      processID: 42, application: AXUIElementCreateApplication(-1)
    )
    let pendingReservation = coordinator.reserveProcessWriteQueue(for: 42)
    let original = pendingReservation.queue
    let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    original.async { started.signal(); release.wait() }
    #expect(started.wait(timeout: .now() + 1) == .success)
    defer {
      release.signal(); original.sync { }
      pendingReservation.release()
      #expect(enables.withLock { $0 } == 1)
    }
    coordinator.pruneProcessLatencyState(liveProcessIDs: [])
    #expect(coordinator.processWriteQueue(for: 42) === original)
    #expect(enables.withLock { $0 } == 0)
    #expect(coordinator.enhancedUIRestoreGroup.wait(timeout: .now()) == .timedOut)
    coordinator.pruneProcessLatencyState(liveProcessIDs: [42])
    let rediscoveredReservation = coordinator.reserveProcessWriteQueue(for: 42)
    #expect(rediscoveredReservation.queue === original)
    release.signal()
    original.sync { }
    pendingReservation.release()
    rediscoveredReservation.release()
    #expect(coordinator.processWriteQueues[42] === original)
    coordinator.pruneProcessLatencyState(liveProcessIDs: [])
    #expect(coordinator.processWriteQueues[42] == nil)
  }

  @Test
  func delayedProcessWorkKeepsItsQueueAcrossRetirementAndRediscovery() {
    let coordinator = AXFrameCoordinator()
    let workStarted = DispatchSemaphore(value: 0)
    let releaseWork = DispatchSemaphore(value: 0)
    let original = coordinator.processWriteQueue(for: 42)
    defer { releaseWork.signal() }

    coordinator.enqueueProcessWrite(for: 42, after: .now() + 0.1) {
      workStarted.signal()
      releaseWork.wait()
    }
    #expect(coordinator.processWriteQueueReservations[42] == 1)
    coordinator.pruneProcessLatencyState(liveProcessIDs: [])
    #expect(coordinator.processWriteQueue(for: 42) === original)
    coordinator.pruneProcessLatencyState(liveProcessIDs: [42])
    let rediscovered = coordinator.reserveProcessWriteQueue(for: 42)
    #expect(rediscovered.queue === original)

    #expect(workStarted.wait(timeout: .now() + 3) == .success)
    releaseWork.signal()
    original.sync { }
    rediscovered.release()
    #expect(coordinator.processWriteQueues[42] === original)

    coordinator.pruneProcessLatencyState(liveProcessIDs: [])
    #expect(coordinator.processWriteQueues[42] == nil)
  }

  @Test(arguments: [true, false])
  func shutdownRestoreRetriesAndRetainsAnUnrestoredApplication(recovers: Bool) {
    let enables = Mutex(0)
    let writer = AXFrameAccessibilityWriter(enhancedUIWriter: { _, enabled in
      guard enabled else { return true }
      return enables.withLock { $0 += 1; return recovers && $0 == 2 }
    })
    let coordinator = AXFrameCoordinator(accessibilityWriter: writer)
    _ = coordinator.beginDeferredEnhancedUIRestore(
      processID: -1, application: AXUIElementCreateApplication(-1)
    )
    coordinator.restoreDeferredEnhancedUserInterfaces()
    #expect(enables.withLock { $0 } == 2)
    #expect(coordinator.deferredEnhancedUIRestores.isEmpty == recovers)
  }

  @Test(arguments: [false, true])
  func oneWriteMovesTheWindowWithoutNativeStaging(independentObservation: Bool) {
    let writes = Mutex<[CGPoint]>([])
    let coordinator = AXFrameCoordinator(accessibilityWriter: AXFrameAccessibilityWriter(
      positionWriter: { _, point in writes.withLock { $0.append(point) }; return true },
      independentBorderObservationAvailable: { independentObservation }
    ))
    coordinator.running = true
    let id = WindowID(rawValue: 1)
    // Focus waiting on the write is woken, not polled, and finds it settled.
    let pendingAtWake = Mutex<[Set<WindowID>]>([])
    coordinator.writeSettledHandler = { [unowned coordinator] in
      pendingAtWake.withLock { $0.append(coordinator.pendingWindowIDs) }
    }
    coordinator.submit(
      [id: makeMotionWrite(fromX: 2568, toX: 1700, processID: -1)],
      source: "command-animation", monitorFrames: [Rect(x: 0, y: 0, width: 2560, height: 1440)])
    coordinator.drain()
    #expect(writes.withLock { $0 } == [CGPoint(x: 1700, y: 40)])
    #expect(pendingAtWake.withLock { $0.first } == [])
  }

  @Test
  func failedEnhancedUIRestoreRetriesWithoutLosingTheLatestToken() {
    let enables = Mutex(0)
    let restored = DispatchSemaphore(value: 0)
    let writer = AXFrameAccessibilityWriter(enhancedUIWriter: { _, enabled in
      guard enabled else { return true }
      let attempt = enables.withLock { $0 += 1; return $0 }
      if attempt == 2 { restored.signal() }
      return attempt == 2
    })
    let coordinator = AXFrameCoordinator(accessibilityWriter: writer)
    let application = AXUIElementCreateApplication(-1)
    let old = coordinator.beginDeferredEnhancedUIRestore(processID: -1, application: application)
    coordinator.scheduleEnhancedUIRestore(processID: -1, token: old)
    let latest = coordinator.beginDeferredEnhancedUIRestore(processID: -1, application: application)
    coordinator.scheduleEnhancedUIRestore(processID: -1, token: latest)
    #expect(restored.wait(timeout: .now() + 1) == .success)
    coordinator.processWriteQueue(for: -1).sync { }
    #expect(enables.withLock { $0 } == 2)
    #expect(coordinator.deferredEnhancedUIRestores.isEmpty)
  }

  @Test
  func retiredEnhancedUIRestoreInvalidatesARediscoveredDisable() {
    let disables = Mutex(0)
    let application = AXUIElementCreateApplication(-1)
    var coordinator: AXFrameCoordinator!
    let writer = AXFrameAccessibilityWriter(enhancedUIWriter: { _, enabled in
      if enabled {
        _ = coordinator.beginDeferredEnhancedUIRestore(processID: -1, application: application)
      } else { disables.withLock { $0 += 1 } }
      return true
    })
    coordinator = AXFrameCoordinator(accessibilityWriter: writer)
    coordinator.processIsAlive = { _ in true }
    _ = coordinator.beginDeferredEnhancedUIRestore(processID: -1, application: application)
    coordinator.pruneProcessLatencyState(liveProcessIDs: [])
    coordinator.processWriteQueue(for: -1).sync { }
    let rediscovered = coordinator.beginDeferredEnhancedUIRestore(processID: -1, application: application)
    #expect(disables.withLock { $0 } == 3)
    #expect(coordinator.deferredEnhancedUIRestores[-1]?.token == rediscovered)
  }

  @Test(arguments: [true, false])
  func continuousMotionDisablesEnhancedUIOnceButRetriesFailedDisables(succeeds: Bool) {
    let disables = Mutex(0)
    let writer = AXFrameAccessibilityWriter(enhancedUIWriter: { _, enabled in
      if !enabled { disables.withLock { $0 += 1 } }
      return succeeds
    })
    let coordinator = AXFrameCoordinator(accessibilityWriter: writer)
    let application = AXUIElementCreateApplication(-1)
    let first = coordinator.beginDeferredEnhancedUIRestore(processID: -1, application: application)
    let second = coordinator.beginDeferredEnhancedUIRestore(processID: -1, application: application)
    #expect(second > first)
    #expect(disables.withLock { $0 } == (succeeds ? 1 : 2))
  }

  @Test
  func horizontalMotionDoesNotWaitForIndependentBorderObservation() {
    let reads = Mutex(0)
    let coordinator = AXFrameCoordinator(accessibilityWriter: AXFrameAccessibilityWriter(
      positionWriter: { _, _ in true },
      positionReader: { _ in Issue.record("Unexpected AX fallback"); return nil },
      independentBorderObservationAvailable: { true }
    ))
    let id = WindowID(rawValue: 1)
    let before = Rect(x: 900, y: 40, width: 800, height: 700)
    coordinator.latestGeneration = 1
    coordinator.updateLiveBorderWindowID(id)
    coordinator.recordObservedBorderFrame(before, windowID: id, sampledAt: 0)
    let write = makeMotionWrite(fromX: 900, toX: 100)
    let frame = QueuedPositionFrame.test(source: "command-animation", writes: [id: write])
    _ = coordinator.applyBatch(
      ProcessWriteBatch(processID: 42, writes: [(key: id, value: write)]),
      frame: frame)
    #expect(reads.withLock { $0 } == 0)
    #expect(coordinator.completedPosition(for: id)?.x == 100)
    // A successful command point must not become an observed border frame.
    #expect(coordinator.latestBorderFrame(for: id)?.x == 900)
    let observed = Rect(x: 105, y: 40, width: 800, height: 700)
    // Right after an unverified write, a disagreeing sample may be WindowServer lag.
    coordinator.recordObservedBorderFrame(
      observed, windowID: id, sampledAt: ProcessInfo.processInfo.systemUptime
    )
    #expect(coordinator.latestBorderFrame(for: id)?.x == 900)
    coordinator.recordObservedBorderFrame(
      observed, windowID: id, sampledAt: ProcessInfo.processInfo.systemUptime + 0.25
    )
    #expect(coordinator.latestBorderFrame(for: id) == observed)
  }

  @Test
  func supersededSuccessfulWriteKeepsPhysicalPositionWithoutFinalReadiness() {
    var coordinator: AXFrameCoordinator!
    let writer = AXFrameAccessibilityWriter(positionWriter: { _, _ in
      coordinator.latestGeneration = 2
      return true
    })
    coordinator = AXFrameCoordinator(accessibilityWriter: writer)
    defer { coordinator = nil }
    coordinator.latestGeneration = 1
    let id = WindowID(rawValue: 1)
    let write = makeMotionWrite(fromX: 0, toX: 100, processID: -1)
    let frame = QueuedPositionFrame.test(source: "command-animation", writes: [id: write])
    let result = coordinator.applyBatch(
      ProcessWriteBatch(processID: -1, writes: [(id, write)]), frame: frame)
    #expect(result.stale == 1)
    #expect(coordinator.completedPositions[id]?.x == 100)
    #expect(coordinator.successfulFinalWritesByGeneration[1] == nil)
  }

  @Test(arguments: [(false, 1), (true, 2)])
  func parkedWriteIsRepeatedOnlyForAnAppThatAnswered(answers: Bool, expected: Int) {
    let attempts = Mutex(0)
    let writer = AXFrameAccessibilityWriter(
      positionWriter: { _, _ in attempts.withLock { $0 += 1 }; return answers },
      positionReader: { _ in .zero })
    let write = AsyncPositionWrite.test(
      processID: -1, fromPoint: .zero, point: CGPoint(x: 999, y: 40),
      fromSize: CGSize(width: 800, height: 700), size: CGSize(width: 800, height: 700),
      isParked: true)
    #expect(!writer.applyPosition(write, point: write.point))
    #expect(attempts.withLock { $0 } == expected)
  }

  @Test func supersededFramesSkipQueueAndEnhancedUISetup() {
    let coordinator = AXFrameCoordinator()
    coordinator.latestGeneration = 2
    let write = AsyncPositionWrite.test(
      processID: -1, fromPoint: CGPoint(x: 0, y: 40), point: CGPoint(x: 100, y: 40),
      fromSize: CGSize(width: 800, height: 700), size: CGSize(width: 800, height: 700),
      enhancedUIWasEnabled: true, timeoutSeconds: 0.016
    )
    let windowID = WindowID(rawValue: 1)
    let frame = QueuedPositionFrame.test(source: "stale-setup-test", writes: [windowID: write])
    let batch = coordinator.applyBatch(
      ProcessWriteBatch(processID: -1, writes: [(windowID, write)]), frame: frame)
    #expect(batch.applied == 0 && batch.stale == 1 && batch.attempted == 0)
    #expect(coordinator.deferredEnhancedUIRestores.isEmpty)
    let result = coordinator.applyFrame(frame, skippedProcesses: [])
    #expect(result.applied == 0 && result.stale == 1)
    #expect(coordinator.processWriteQueues.isEmpty)
    let excluded = coordinator.applyFrame(frame, skippedProcesses: [-1])
    #expect(excluded.stale == 0)
  }

  @Test func completedTargetDoesNotWaitForSlowSibling() {
    let target = WindowID(rawValue: 1)
    let sibling = WindowID(rawValue: 2)
    let coordinator = AXFrameCoordinator()
    coordinator.latestGeneration = 10
    coordinator.activeWindowIDs = [target, sibling]
    #expect(coordinator.pendingWindowIDs == [target, sibling])

    coordinator.successfulFinalWritesByGeneration[10] = [target]
    #expect(coordinator.pendingWindowIDs == [sibling])
    #expect(coordinator.isBusy(for: target) == false)
    #expect(coordinator.isBusy(for: sibling))

    // A final position must still wait for its deferred size write.
    coordinator.activeWrites[target] = makeMotionWrite(fromX: 900, toX: 100, sizeChanged: true)
    #expect(coordinator.pendingWindowIDs == [target, sibling])
    coordinator.recordCompletedActiveSizeWrite(windowID: target, generation: 10)
    #expect(coordinator.pendingWindowIDs == [sibling])

    // Completion of an older generation cannot release a replacement target.
    coordinator.latestGeneration = 11
    #expect(coordinator.pendingWindowIDs == [target, sibling])
  }

  /// An app too busy to answer delays its own windows, not the next frame of the others.
  @Test func busyAppDoesNotHoldTheNextFrameOfOtherApps() {
    let busyID = WindowID(rawValue: 1), freeID = WindowID(rawValue: 2)
    let busyAsked = DispatchSemaphore(value: 0), busyAnswers = DispatchSemaphore(value: 0)
    let freeMoved = DispatchSemaphore(value: 0), nextFrameDone = DispatchSemaphore(value: 0)
    let busyAnswered = Mutex(false)
    let coordinator = AXFrameCoordinator(accessibilityWriter: AXFrameAccessibilityWriter(
      positionWriter: { write, _ in
        guard write.processID == 41 else { freeMoved.signal(); return true }
        busyAsked.signal()
        busyAnswers.wait()
        busyAnswered.withLock { $0 = true }
        return true
      },
      positionReader: { _ in CGPoint(x: 1511, y: 40) }))
    let settled = Mutex<[Set<WindowID>]>([])
    coordinator.writeSettledHandler = { [unowned coordinator] in
      settled.withLock { $0.append(coordinator.pendingWindowIDs) }
    }
    let parked = makeMotionWrite(fromX: 0, toX: 1511, processID: 41, isParked: true)
    coordinator.submit([busyID: parked], source: "command-animation")
    #expect(busyAsked.wait(timeout: .now() + 3) == .success)

    coordinator.submit([freeID: makeMotionWrite(fromX: 900, toX: 0, processID: 42)], source: "command-animation",
      completion: { if $0.completedLatest, $0.successfulWindowIDs == [freeID] { nextFrameDone.signal() } })
    #expect(freeMoved.wait(timeout: .now() + 3) == .success)
    #expect(nextFrameDone.wait(timeout: .now() + 3) == .success)
    #expect(!busyAnswered.withLock { $0 })
    // Until the app answers, its window is still on its way.
    #expect(coordinator.pendingWindowIDs == [busyID] && coordinator.isBusy(for: busyID) && coordinator.isBusy)
    #expect(coordinator.frameMatchesPendingInternalWrite(
      windowID: busyID, actual: Rect(x: 1511, y: 40, width: 900, height: 700)))

    busyAnswers.signal()
    coordinator.invalidateAndWaitForWrites()
    #expect(busyAnswered.withLock { $0 }, "A restore must not start before the last write landed")
    #expect(!coordinator.isBusy && settled.withLock { $0.last } == [])
    #expect(coordinator.predictedProcessLatencyMS[41] != nil)
  }

  /// An app answers one message at a time, so its hidden windows wait behind the ones on screen.
  @Test func anAppsVisibleWritesPrecedeItsParkedOnes() {
    let parked = WindowID(rawValue: 1), shown = WindowID(rawValue: 2), other = WindowID(rawValue: 3)
    let writes = [
      parked: makeMotionWrite(fromX: 0, toX: 1511, isParked: true), shown: makeMotionWrite(fromX: 900, toX: 0),
      other: makeMotionWrite(fromX: 0, toX: 900, processID: 43),
    ]
    let batches = AXFrameCoordinator().processWriteBatches(writes, windowIDs: Set(writes.keys), skippedProcesses: [])
    #expect(batches.first { $0.processID == 42 }?.writes.map(\.key) == [shown, parked])
  }

  /// The write a newer frame overtook finishes later: the newer frame's own size is still owed.
  @Test func overtakenSizeWriteDoesNotSettleTheNextFrame() {
    let id = WindowID(rawValue: 1), coordinator = AXFrameCoordinator()
    coordinator.activeGeneration = 2
    coordinator.activeWrites[id] = makeMotionWrite(fromX: 0, toX: 100, sizeChanged: true)
    coordinator.recordCompletedActiveSizeWrite(windowID: id, generation: 1)
    #expect(coordinator.activeWrites[id] != nil)
    coordinator.recordCompletedActiveSizeWrite(windowID: id, generation: 2)
    #expect(coordinator.activeWrites[id] == nil)
  }

  @Test
  func `Only an in-flight write target matches a late frame`() {
    let windowID = WindowID(rawValue: 42)
    let coordinator = AXFrameCoordinator()
    let completed = Rect(x: 100, y: 40, width: 800, height: 700)
    coordinator.recordInternalFrameWrite(
      completed, windowID: windowID, positionChanged: true, sizeChanged: true, now: 0
    )
    coordinator.activeWindowIDs = [windowID]
    coordinator.activeWrites[windowID] = makeMotionWrite(fromX: 100, toX: 400, sizeChanged: true)

    #expect(coordinator.frameMatchesPendingInternalWrite(
      windowID: windowID, actual: Rect(x: 401, y: 40, width: 900, height: 700)))
    #expect(!coordinator.frameMatchesPendingInternalWrite(windowID: windowID, actual: completed))

    coordinator.recordCompletedActiveSizeWrite(windowID: windowID, generation: 1)
    #expect(!coordinator.frameMatchesPendingInternalWrite(
      windowID: windowID, actual: Rect(x: 400, y: 40, width: 900, height: 700)))

    coordinator.completedPositions[windowID] = CGPoint(x: 1_200, y: 40)
    coordinator.activeWrites[windowID] = makeMotionWrite(
      fromX: 100, toX: 400, sizeChanged: true, positionChanged: false)
    #expect(coordinator.frameMatchesPendingInternalWrite(
      windowID: windowID, actual: Rect(x: 1_200, y: 40, width: 900, height: 700)))
    #expect(!coordinator.frameMatchesPendingInternalWrite(
      windowID: windowID, actual: Rect(x: 400, y: 40, width: 900, height: 700)))
  }

  @Test
  func `Display invalidation rejects an old queued frame without replacing its parking target`() {
    let windowID = WindowID(rawValue: 42)
    let coordinator = AXFrameCoordinator()
    coordinator.nextGeneration = 7
    coordinator.latestGeneration = 7
    let oldWrite = makeMotionWrite(fromX: 900, toX: 100)
    let oldFrame = QueuedPositionFrame.test(generation: 7, source: "old-topology-parking", writes: [windowID: oldWrite])
    coordinator.activeWrites[windowID] = oldWrite
    coordinator.updateParkingTargets([windowID: oldWrite])
    coordinator.parkingVerificationSchedules[windowID] = ParkingVerificationSchedule(expectedPoint: oldWrite.point, deadline: 10)

    coordinator.invalidate(reason: "display-change")

    #expect(coordinator.latestGeneration != oldFrame.generation)
    #expect(coordinator.activeWrites.isEmpty)
    #expect(coordinator.parkingTargets.isEmpty)
    #expect(coordinator.parkingVerificationSchedules.isEmpty)

    let latestWrite = makeMotionWrite(fromX: 100, toX: 900)
    coordinator.updateParkingTargets([windowID: latestWrite])
    #expect(coordinator.parkingVerificationSchedules[windowID] == nil)

    let result = coordinator.applyFrame(oldFrame, skippedProcesses: [])
    #expect(result.stale == 1)
    #expect(result.applied == 0)
    #expect(coordinator.activeWrites.isEmpty)
    #expect(coordinator.parkingTargets[windowID]?.point == latestWrite.point)
  }

  @Test
  func unchangedParkingTargetsShareOneVerificationWindow() {
    let point = CGPoint(x: 100, y: 200)
    let pending = ParkingVerificationSchedule(expectedPoint: point, deadline: 10)
    #expect(!parkingVerificationShouldSchedule(current: pending, expectedPoint: point, now: 9))
    #expect(parkingVerificationShouldSchedule(current: pending, expectedPoint: CGPoint(x: 100, y: 201), now: 9))
    #expect(parkingVerificationShouldSchedule(current: pending, expectedPoint: point, now: 10))
  }

  @Test
  func failedFinalParkingReadKeepsVerificationScheduled() {
    let coordinator = AXFrameCoordinator(), windowID = WindowID(rawValue: 1), point = CGPoint(x: 100, y: 200)
    let schedule = ParkingVerificationSchedule(expectedPoint: point, deadline: ProcessInfo.processInfo.systemUptime + 1.4)
    coordinator.parkingTargets[windowID] = .test(
      processID: -1, fromPoint: point, point: point,
      fromSize: CGSize(width: 800, height: 700), size: CGSize(width: 800, height: 700),
      timeoutSeconds: 0.016, isParked: true
    )
    coordinator.parkingVerificationSchedules[windowID] = schedule
    coordinator.verifyParkingTarget(windowID: windowID, expectedPoint: point, schedule: schedule, isFinalCheck: true)
    #expect(coordinator.parkingVerificationSchedules[windowID] == schedule)
  }

  @Test func parkedFrameDriftCoversSidewaysMovesAndResizes() {
    let target = Rect(x: 2_559, y: 1_365, width: 1_270, height: 1_359)
    #expect(parkedFrameHolds(Rect(x: 2_559, y: 1_345, width: 1_270, height: 1_359), target: target))
    #expect(!parkedFrameHolds(Rect(x: 2_000, y: 1_365, width: 1_270, height: 1_359), target: target), "Moved sideways")
    #expect(!parkedFrameHolds(Rect(x: 2_559, y: 1_365, width: 800, height: 1_359), target: target), "Resized")
  }

  @Test(arguments: [(20.0, 0), (100.0, 1)])
  func parkedWindowStoppedByItsTitleBarNeedsNoRepair(raisedBy: Double, repairs: Int) {
    let point = CGPoint(x: 2_559, y: 1_365), writes = Mutex(0), windowID = WindowID(rawValue: 1)
    let coordinator = AXFrameCoordinator(accessibilityWriter: AXFrameAccessibilityWriter(
      positionWriter: { _, _ in writes.withLock { $0 += 1 }; return true },
      positionReader: { _ in CGPoint(x: point.x, y: point.y - raisedBy) }))
    let size = CGSize(width: 1_200, height: 900)
    coordinator.parkingTargets[windowID] = .test(
      processID: -1, fromPoint: point, point: point, fromSize: size, size: size, timeoutSeconds: 0.016, isParked: true)
    let schedule = ParkingVerificationSchedule(expectedPoint: point, deadline: ProcessInfo.processInfo.systemUptime + 1.4)
    coordinator.parkingVerificationSchedules[windowID] = schedule
    coordinator.verifyParkingTarget(windowID: windowID, expectedPoint: point, schedule: schedule, isFinalCheck: true)
    #expect(writes.withLock { $0 } == repairs * 2)
    #expect((coordinator.parkingVerificationSchedules[windowID] == nil) == (repairs == 0))
  }

  @Test(arguments: [
    // Left edge: a wider window keeps its right edge on the sliver.
    (CGPoint(x: -447, y: 42), CGPoint?(CGPoint(x: -486, y: 42))),
    // Right edge: the sliver is the left edge, which stays.
    (CGPoint(x: 1_439, y: 42), CGPoint?.none),
  ])
  func parkedWindowWiderThanItsSpotKeepsTheSliver(point: CGPoint, repaired: CGPoint?) {
    let display = Rect(x: 0, y: 0, width: 1_440, height: 900), position = Mutex(point), windowID = WindowID(rawValue: 1)
    let coordinator = AXFrameCoordinator(accessibilityWriter: AXFrameAccessibilityWriter(
      positionWriter: { _, written in position.withLock { $0 = written }; return true },
      sizeReader: { _ in CGSize(width: 487, height: 714) },
      positionReader: { _ in position.withLock { $0 } }))
    let size = CGSize(width: 448, height: 714)
    coordinator.parkingTargets[windowID] = .test(
      processID: -1, fromPoint: point, point: point, fromSize: size, size: size,
      timeoutSeconds: 0.016, isParked: true, requiresVerifiedOffscreenWrite: true)
    let schedule = ParkingVerificationSchedule(expectedPoint: point, deadline: ProcessInfo.processInfo.systemUptime + 1.4, monitorFrames: [display])
    coordinator.parkingVerificationSchedules[windowID] = schedule
    let reported = Mutex<[CGSize]>([])
    coordinator.parkedSizeHandler = { _, size in reported.withLock { $0.append(size) } }
    coordinator.verifyParkingTarget(windowID: windowID, expectedPoint: point, schedule: schedule, isFinalCheck: true)
    #expect(position.withLock { $0 } == repaired ?? point)
    #expect(reported.withLock { $0 } == [CGSize(width: 487, height: 714)], "The next spot must use the real size")
    #expect(coordinator.parkingVerificationSchedules[windowID] == nil)
  }

  @Test
  func interruptedRibbonDoesNotMistakeUncommittedParkingTargetForAppliedPosition() {
    let target = Rect(x: -1505, y: 37, width: 1506, height: 902)
    let actual = CGPoint(x: -231, y: 37)
    let reference = frameApplicationReference(
      pendingCorrection: nil, completedPosition: actual,
      previousTarget: target, prefersCompletedPosition: true, nativeReference: nil)
    #expect(reference?.x == Double(actual.x))
    #expect(frameWriteIntent(reference: reference!, target: target, positionsOnly: true).position)
    #expect(reference?.width == target.width)
  }

  @Test
  func ribbonAvoidsRepeatedVerticalWritesForNativeHeightClamping() {
    let native = Rect(x: -1505, y: 37, width: 1506, height: 902)
    let target = Rect(x: -1505, y: 41, width: 1506, height: 869)
    #expect(!frameWriteIntent(reference: native, target: target,
      positionsOnly: true, horizontalOnly: true).position)
    #expect(frameWriteIntent(reference: native, target: target,
      positionsOnly: true) == FrameWriteIntent(position: true, size: false))
    let start = CGPoint(x: -231, y: native.y)
    let destination = CGPoint(x: target.x, y: target.y)
    #expect(frameWritePosition(target: destination, from: start, horizontalOnly: true)
      == CGPoint(x: target.x, y: native.y))
    #expect(frameWritePosition(target: destination, from: start, horizontalOnly: false)
      == destination)
    let parked = CGPoint(x: 2_559, y: 1_439)
    #expect(frameWritePosition(target: destination, from: parked, horizontalOnly: true)
      == destination, "A column leaving its parked corner must reach the ribbon's height")
    #expect(frameWriteIntent(reference: Rect(x: 2_559, y: 1_439, width: 1506, height: 902),
      target: target, positionsOnly: true, horizontalOnly: true).position)
  }

  /// With two displays, a column moving within one keeps its clamped y; one crossing to the
  /// other (offset by the staircase) or leaving a parked spot takes the ribbon's.
  @Test
  func horizontalNavigationKeepsNativeYOnlyWithinOneDisplay() {
    let displays = [Rect(x: 0, y: 0, width: 1_000, height: 800), Rect(x: 1_000, y: 300, width: 1_000, height: 800)]
    let left = Rect(x: 100, y: 37, width: 400, height: 700)
    #expect(framesShareDisplay(left, Rect(x: 500, y: 41, width: 400, height: 700), displays: displays))
    #expect(!framesShareDisplay(left, Rect(x: 1_200, y: 341, width: 400, height: 700), displays: displays))
    #expect(!framesShareDisplay(Rect(x: -399, y: 37, width: 400, height: 700), left, displays: displays))
    #expect(framesShareDisplay(Rect(x: -399, y: 37, width: 400, height: 700), left, displays: [displays[0]]))
  }

  private func makeMotionWrite(
    fromX: Double, toX: Double, sizeChanged: Bool = false, processID: pid_t = 42,
    isParked: Bool = false, toY: Double = 40, positionChanged: Bool = true
  ) -> AsyncPositionWrite {
    // Handles only: these tests never read or mutate the real desktop.
    let element = AXUIElementCreateSystemWide()
    return .test(
      element: element, application: element, processID: processID,
      fromPoint: CGPoint(x: fromX, y: 40), point: CGPoint(x: toX, y: toY),
      fromSize: CGSize(width: 800, height: 700), size: CGSize(width: 900, height: 700),
      positionChanged: positionChanged, sizeChanged: sizeChanged,
      synchronousSizeWriteSucceeded: !sizeChanged, timeoutSeconds: 0.016, isParked: isParked
    )
  }

  @Test
  func `A pending correction is the application reference without a native read`() {
    var nativeFrameWasRead = false
    let pending = Rect(x: 100, y: 40, width: 800, height: 700)
    #expect(frameApplicationReference(pendingCorrection: pending, completedPosition: nil, previousTarget: nil,
      nativeReference: { nativeFrameWasRead = true; return Rect(x: 900, y: 40, width: 800, height: 700) }())
      == pending)
    #expect(!nativeFrameWasRead)
  }

  @Test
  func `Deferred frame correction survives snapshot rebuild`() {
    let windowID = WindowID(rawValue: 42)
    let deferred = Rect(x: 900, y: 40, width: 800, height: 700), fresh = Rect(x: 100, y: 40, width: 800, height: 700)
    #expect(frameCorrectionsPreservingDebt(existing: [windowID: deferred], observed: [:], debtWindowIDs: [windowID])[windowID] == deferred)
    #expect(frameCorrectionsPreservingDebt(existing: [windowID: deferred], observed: [windowID: fresh], debtWindowIDs: [windowID])[windowID] == fresh)
  }

  @Test
  func `The slow lane needs two slow samples to enter and leaves below the exit threshold`() {
    let coordinator = AXFrameCoordinator()
    var lane: [Bool] = []
    for (sample, alternating) in zip([90.0, 25, 0, 0, 0, 0], [20.0, 4, 20, 4, 20, 4]) {
      coordinator.recordProcessLatencySamples([42: sample, 43: alternating])
      lane.append(coordinator.latencySensitiveProcessIDs.contains(42))
      #expect(!coordinator.latencySensitiveProcessIDs.contains(43), "A fast sample resets the entry streak")
    }
    // Predictions 90, 57.5, 28.8, 14.4, 7.2, 3.6: entry needs a second slow sample, exit needs < 7 ms.
    #expect(lane == [false, true, true, true, true, false])
  }

  @Test
  func `Only attempted batches record a latency sample`() {
    let accumulator = FrameResultAccumulator()
    #expect(accumulator.add(applied: 0, stale: 1, processID: 42, processLatencyMS: 0.1, attempted: false))
    #expect(accumulator.add(applied: 2, stale: 0, processID: 43, processLatencyMS: 5, attempted: true))
    let result = accumulator.close()
    #expect(result.applied == 2)
    #expect(result.stale == 1)
    #expect(result.processLatencySamplesMS == [43: 5])
    #expect(!accumulator.add(applied: 1, stale: 0, processID: 44, processLatencyMS: 80, attempted: true))
  }

  @Test
  func `Cursor warp needs the target's successful write or observed convergence`() {
    let target = WindowID(rawValue: 2), sibling = WindowID(rawValue: 3)
    #expect(cursorWarpTimestampAfterFrameCompletion(requestedTimestamp: 10, targetWindowID: target,
      completion: FrameWriteCompletion(completedLatest: true, attemptedWindowIDs: [target, sibling],
        successfulWindowIDs: [sibling])) == nil)
    #expect(cursorWarpTimestampAfterFrameCompletion(requestedTimestamp: 10, targetWindowID: target,
      completion: FrameWriteCompletion(completedLatest: true, attemptedWindowIDs: [target, sibling],
        successfulWindowIDs: [target, sibling])) == 10)
    let frame = Rect(x: 100, y: 40, width: 800, height: 700)
    #expect(!cursorWarpFrameReadiness(latestWriteSucceeded: false,
      observedFrame: Rect(x: 900, y: 40, width: 800, height: 700), targetFrame: frame))
    #expect(cursorWarpFrameReadiness(latestWriteSucceeded: false, observedFrame: frame, targetFrame: frame))
  }

  // size changed, synchronous, asynchronous -> succeeded, asynchronous write required
  @Test(arguments: [
    (true, false, false, false, true), (true, true, false, true, false),
    (true, false, true, true, true), (false, false, false, true, false),
  ])
  func `A size write succeeds through either lane and only a failed synchronous write needs the async lane`(
    sizeChanged: Bool, synchronous: Bool, asynchronous: Bool, succeeded: Bool, requiresAsync: Bool
  ) {
    #expect(frameSizeWriteSucceeded(sizeChanged: sizeChanged, synchronousWriteSucceeded: synchronous,
      asynchronousWriteSucceeded: asynchronous) == succeeded)
    #expect(asynchronousSizeWriteIsRequired(sizeChanged: sizeChanged, synchronousWriteSucceeded: synchronous)
      == requiresAsync)
  }

  @Test
  func `Deferred focus waits for current input, selection, and the target frame`() {
    #expect(deferredFocusInputIsCurrent(requestedTimestamp: 10, latestUserInputTimestamp: 10))
    #expect(!deferredFocusInputIsCurrent(requestedTimestamp: 10, latestUserInputTimestamp: 11))
    #expect(deferredFocusInputIsCurrent(requestedTimestamp: nil, latestUserInputTimestamp: 11))
    let target = WindowID(rawValue: 42)
    #expect(shouldApplyDeferredFocus(targetWindowID: target, selectedWindowID: target))
    #expect(!shouldApplyDeferredFocus(targetWindowID: target, selectedWindowID: WindowID(rawValue: 2)))
    #expect(!deferredFocusFrameIsReady(targetWindowID: target, pendingFrameWindowIDs: [target]))
    #expect(deferredFocusFrameIsReady(targetWindowID: target, pendingFrameWindowIDs: []))
    let frame = Rect(x: 10, y: 20, width: 300, height: 400)
    func commitReady(pending: Set<WindowID>, successful: Set<WindowID>, observed: Rect?) -> Bool {
      deferredFocusFrameCommitIsReady(targetWindowID: target, pendingFrameWindowIDs: pending,
        successfulWindowIDs: successful, observedFrame: observed, targetFrame: frame)
    }
    #expect(!commitReady(pending: [], successful: [], observed: nil))
    #expect(commitReady(pending: [], successful: [target], observed: nil))
    #expect(commitReady(pending: [], successful: [], observed: frame))
    #expect(!commitReady(pending: [target], successful: [target], observed: frame))
  }

  @Test
  func `Displaced queued frame completes as superseded`() async {
    await confirmation { confirm in
      let frame = QueuedPositionFrame.test(writes: [:], completion: { result in
        #expect(!result.completedLatest && result.successfulWindowIDs.isEmpty)
        confirm()
      })
      completeSupersededFrame(frame)
    }
  }

  @Test
  func `Successful write reports the window that was written`() {
    let coordinator = AXFrameCoordinator()
    let firstWindowID = WindowID(rawValue: 42), secondWindowID = WindowID(rawValue: 43)
    let reportedWindowIDs = Mutex<[WindowID]>([])
    let frame = QueuedPositionFrame.test(writes: [:], successfulWrite: { windowID, _ in
      reportedWindowIDs.withLock { $0.append(windowID) }
    })
    coordinator.reportSuccessfulWrite(for: frame, windowID: firstWindowID, at: 10)
    coordinator.reportSuccessfulWrite(for: frame, windowID: firstWindowID, at: 11)
    coordinator.reportSuccessfulWrite(for: frame, windowID: secondWindowID, at: 12)
    #expect(reportedWindowIDs.withLock { $0 } == [firstWindowID, secondWindowID])
  }

  @Test
  func `Replacement frame preserves superseded async size write`() {
    let element = AXUIElementCreateSystemWide()
    func write(size: CGSize) -> AsyncPositionWrite {
      .test(element: element, application: element, point: .zero, size: size,
        positionChanged: false, sizeChanged: true, synchronousSizeWriteSucceeded: false, timeoutSeconds: 0.016)
    }
    let carried = WindowID(rawValue: 1), replacement = WindowID(rawValue: 2)
    let result = frameWritesPreservingSupersededAsyncSizes(
      active: [carried: write(size: CGSize(width: 900, height: 700))], pending: [:],
      replacement: [replacement: write(size: CGSize(width: 1_000, height: 700))])
    #expect(result[carried]?.size.width == 900)
    #expect(result[replacement]?.size.width == 1_000)
  }

  @Test
  func `Position only replacement retargets async size debt to latest plan`() {
    let element = AXUIElementCreateSystemWide(), windowID = WindowID(rawValue: 1)
    func write(point: CGPoint, size: CGSize, positionChanged: Bool, sizeChanged: Bool) -> AsyncPositionWrite {
      .test(element: element, application: element, point: point, size: size,
        positionChanged: positionChanged, sizeChanged: sizeChanged,
        synchronousSizeWriteSucceeded: !sizeChanged, timeoutSeconds: 0.016)
    }
    let replacement = write(point: CGPoint(x: 100, y: 40), size: CGSize(width: 800, height: 600), positionChanged: true, sizeChanged: false)
    let result = frameWritesPreservingSupersededAsyncSizes(
      active: [windowID: write(point: .zero, size: CGSize(width: 900, height: 700), positionChanged: false, sizeChanged: true)],
      pending: [:], replacement: [windowID: replacement])
    #expect(result[windowID]?.point == CGPoint(x: 100, y: 40))
    #expect(result[windowID]?.size == CGSize(width: 800, height: 600))
    #expect(result[windowID]?.positionChanged == true)
    #expect(result[windowID]?.sizeChanged == true)
    #expect(result[windowID]?.synchronousSizeWriteSucceeded != true)
  }

  @Test
  func `Recent internal write matches within the frame tolerance`() {
    let write = RecentInternalFrameWrite(frame: Rect(x: 100, y: 40, width: 900, height: 700),
      positionChanged: true, sizeChanged: true, deadline: 20)
    #expect(frameMatchesRecentInternalWrite(actual: write.frame, write: write))
    #expect(frameMatchesRecentInternalWrite(actual: Rect(x: 102, y: 42, width: 899, height: 701), write: write))
    #expect(!frameMatchesRecentInternalWrite(actual: Rect(x: 400, y: 200, width: 900, height: 700), write: write))
    #expect(!frameMatchesRecentInternalWrite(actual: Rect(x: 100, y: 40, width: 1_200, height: 800), write: write))
  }

  @Test
  func `Recent internal writes survive invalidation and expire or prune with their window`() {
    let coordinator = AXFrameCoordinator(), windowID = WindowID(rawValue: 42)
    let first = Rect(x: 100, y: 40, width: 900, height: 700), second = Rect(x: 300, y: 40, width: 900, height: 700)
    coordinator.recordInternalFrameWrite(first, windowID: windowID, positionChanged: true, sizeChanged: true, now: 10)
    coordinator.recordInternalFrameWrite(second, windowID: windowID, positionChanged: true, sizeChanged: false, now: 10.1)
    #expect(abs((coordinator.lastAcceptedWriteAt(for: windowID) ?? 0) - 10.1) < 0.001)
    let element = AXUIElementCreateSystemWide()
    coordinator.activeWrites[windowID] = .test(
      element: element, application: element, point: .zero, size: CGSize(width: 900, height: 700),
      positionChanged: false, sizeChanged: true, synchronousSizeWriteSucceeded: false, timeoutSeconds: 0.016)
    coordinator.invalidate(reason: "display-change")
    #expect(coordinator.activeWrites.isEmpty)
    #expect(coordinator.frameMatchesRecentInternalWrite(windowID: windowID, actual: first, now: 10.2))
    #expect(coordinator.frameMatchesRecentInternalWrite(windowID: windowID, actual: second, now: 10.2))
    #expect(coordinator.frameMatchesRecentInternalWrite(windowID: windowID, actual: first, now: 12.4))
    #expect(!coordinator.frameMatchesRecentInternalWrite(windowID: windowID, actual: first, now: 12.6))
    coordinator.pruneRecentInternalFrameWrites(liveWindowIDs: [], now: 10.2)
    #expect(!coordinator.frameMatchesRecentInternalWrite(windowID: windowID, actual: second, now: 10.2))
  }

  @Test
  func `Successful frame write intent keeps partial position write`() {
    #expect(successfulFrameWriteIntent(positionChanged: true, positionApplied: true, sizeChanged: true, sizeApplied: false)
      == FrameWriteIntent(position: true, size: false))
  }

  @Test
  func `Live border window requires accepted frame readback after position write`() {
    let liveWindowID = WindowID(rawValue: 42)
    #expect(acceptedFrameRequiresReadback(windowID: liveWindowID, sizeChanged: false, liveBorderWindowID: liveWindowID))
    #expect(!acceptedFrameRequiresReadback(windowID: WindowID(rawValue: 43), sizeChanged: false, liveBorderWindowID: liveWindowID))
  }

  @Test
  func `Initial settlement repairs only stable position or size drift`() {
    let target = Rect(x: 100, y: 40, width: 1_200, height: 900)
    #expect(!initialFrameNeedsRepair(actual: target, target: target))
    #expect(initialFrameNeedsRepair(actual: Rect(x: 140, y: 40, width: 1_200, height: 900), target: target))
    #expect(initialFrameNeedsRepair(actual: Rect(x: 100, y: 40, width: 900, height: 700), target: target))
    let first = InitialSettlementDriftSample(generation: 4, frame: Rect(x: 100, y: 40, width: 900, height: 700),
      observedAt: 10)
    #expect(!initialSettlementDriftIsStable(previous: first, generation: 4,
      actual: Rect(x: 100, y: 40, width: 1_000, height: 760), now: 10.1))
    #expect(!initialSettlementDriftIsStable(previous: first, generation: 4, actual: first.frame, now: 10.04))
    #expect(initialSettlementDriftIsStable(previous: first, generation: 4,
      actual: Rect(x: 101, y: 40, width: 900, height: 700), now: 10.08))
    let unchanged = updatedInitialSettlementDriftSample(previous: first, generation: 4,
      actual: Rect(x: 101, y: 40, width: 900, height: 700), now: 10.03)
    #expect(unchanged.observedAt == 10)
    #expect(updatedInitialSettlementDriftSample(previous: unchanged, generation: 4,
      actual: Rect(x: 100, y: 40, width: 1_000, height: 700), now: 10.04).observedAt == 10.04)
  }

  @Test
  func `Initial settlement stays armed until its deadline and repairs only when current and idle`() {
    let target = Rect(x: 100, y: 40, width: 1_200, height: 900)
    #expect(initialSettlementObservation(actual: target, target: target, now: 10, deadline: 12.5) == .stable)
    #expect(initialSettlementObservation(actual: target, target: target, now: 12.5, deadline: 12.5) == .expired)
    #expect(abs((initialSettlementFollowUpDelay(now: 12.1, deadline: 12.5) ?? 0) - 0.06) <= 0.000_1)
    #expect(initialSettlementFollowUpDelay(now: 12.48, deadline: 12.5) == nil)
    #expect(initialSettlementFollowUpDelay(now: 12.5, deadline: 12.5) == nil)
    func current(_ generation: UInt64, suspended: Bool = false, mouseDown: Bool = false) -> Bool {
      initialSettlementRepairIsCurrent(expectedGeneration: 4, currentGeneration: generation,
        repairsSuspended: suspended, leftMouseButtonDown: mouseDown)
    }
    #expect(current(4))
    #expect(!current(5))
    #expect(!current(4, suspended: true))
    #expect(!current(4, mouseDown: true))
  }

  struct IncrementalRefreshCase: CustomTestStringConvertible, Sendable {
    let name: String
    var hasCompletedSnapshot = true
    var eventPending = true
    var requiresFullSnapshot = false
    var processIDs: Set<pid_t> = [101, 202]
    var coalescedProcessIDs: Set<pid_t> = []
    var coalescedEventRequiresFullSnapshot = false
    var allowsCoalescedProcessRefresh = false
    var allowsCachedRefresh = false
    let expected: Set<pid_t>?

    var testDescription: String { name }
  }

  static let incrementalRefreshCases = [
    IncrementalRefreshCase(name: "pending event with stable PID context refreshes its processes", expected: [101, 202]),
    IncrementalRefreshCase(name: "missing completed snapshot uses full refresh", hasCompletedSnapshot: false, expected: nil),
    IncrementalRefreshCase(name: "required full snapshot uses full refresh", requiresFullSnapshot: true, expected: nil),
    IncrementalRefreshCase(name: "pending event without process IDs uses full refresh", processIDs: [], expected: nil),
    IncrementalRefreshCase(name: "incremental refresh includes coalesced frame process",
      processIDs: [101], coalescedProcessIDs: [202], expected: [101, 202]),
    IncrementalRefreshCase(name: "coalesced frame process during gesture does not require topology event",
      eventPending: false, processIDs: [], coalescedProcessIDs: [202], allowsCoalescedProcessRefresh: true, expected: [202]),
    IncrementalRefreshCase(name: "coalesced frame process outside gesture uses full refresh",
      eventPending: false, processIDs: [], coalescedProcessIDs: [202], expected: nil),
    IncrementalRefreshCase(name: "focus only synchronization reuses cached windows",
      eventPending: false, processIDs: [], allowsCachedRefresh: true, expected: []),
    IncrementalRefreshCase(name: "frame notification refreshes only affected process",
      eventPending: false, processIDs: [], coalescedProcessIDs: [202],
      allowsCoalescedProcessRefresh: true, allowsCachedRefresh: true, expected: [202]),
    IncrementalRefreshCase(name: "coalesced mouse resize forces full refresh",
      processIDs: [101], coalescedEventRequiresFullSnapshot: true, expected: nil),
  ]

  @Test(arguments: incrementalRefreshCases)
  func `Incremental window refresh process IDs follow snapshot and event context`(_ scenario: IncrementalRefreshCase) {
    #expect(incrementalWindowRefreshProcessIDs(
      hasCompletedSnapshot: scenario.hasCompletedSnapshot, eventPending: scenario.eventPending,
      requiresFullSnapshot: scenario.requiresFullSnapshot, processIDs: scenario.processIDs,
      coalescedProcessIDs: scenario.coalescedProcessIDs,
      coalescedEventRequiresFullSnapshot: scenario.coalescedEventRequiresFullSnapshot,
      allowsCoalescedProcessRefresh: scenario.allowsCoalescedProcessRefresh,
      allowsCachedRefresh: scenario.allowsCachedRefresh) == scenario.expected)
  }

  @Test
  func `Workspace switch places visible windows before parking old workspace`() {
    let visible = WindowID(rawValue: 1), parked = Set([WindowID(rawValue: 2), WindowID(rawValue: 3)])
    let all = parked.union([visible])
    #expect(positionWritePhases(windowIDs: all, parkedWindowIDs: parked, stagesVisibleBeforeParking: true) == [Set([visible]), parked])
    #expect(positionWritePhases(windowIDs: all, parkedWindowIDs: parked, stagesVisibleBeforeParking: false) == [all])
  }

  @Test
  func `Position writes defer enhanced UI restoration throughout navigation`() {
    #expect(defersEnhancedUIRestore(enhancedUIWasEnabled: true, positionChanged: true))
    #expect(!defersEnhancedUIRestore(enhancedUIWasEnabled: false, positionChanged: true))
    #expect(!defersEnhancedUIRestore(enhancedUIWasEnabled: true, positionChanged: false))
  }

  @Test
  func `One pixel strip anchors require verified offscreen writes unless a neighbor shows the window`() {
    let monitor = Rect(x: 0, y: 0, width: 1_512, height: 900)
    #expect(requiresVerifiedOffscreenWrite(frame: Rect(x: 1_511, y: 40, width: 1_204, height: 860), monitorFrames: [monitor]))
    #expect(requiresVerifiedOffscreenWrite(frame: Rect(x: -1_203, y: 40, width: 1_204, height: 860), monitorFrames: [monitor]))
    #expect(!requiresVerifiedOffscreenWrite(frame: Rect(x: -905, y: 40, width: 1_204, height: 860), monitorFrames: [monitor]))
    #expect(requiresVerifiedOffscreenWrite(frame: Rect(x: 0, y: 899, width: 1_204, height: 860), monitorFrames: [monitor]),
      "A window parked below its display shows one row")
    #expect(!requiresVerifiedOffscreenWrite(frame: Rect(x: 1_511, y: 40, width: 1_204, height: 860),
      monitorFrames: [monitor, Rect(x: 1_512, y: 0, width: 1_920, height: 1_080)]))
  }

  struct DeferredSizeCase: CustomTestStringConvertible, Sendable {
    let name: String
    let displays: [Rect]
    let source: Rect
    let target: Rect
    let defers: Bool
    var testDescription: String { name }
  }

  static let deferredSizeCases = [
    DeferredSizeCase(name: "vertical cross-display resize defers size",
      displays: [Rect(x: 0, y: 0, width: 1_000, height: 700), Rect(x: 0, y: 700, width: 1_000, height: 700)],
      source: Rect(x: 100, y: 100, width: 800, height: 500), target: Rect(x: 100, y: 800, width: 800, height: 500), defers: true),
    DeferredSizeCase(name: "same display movement keeps size on the movement timeline",
      displays: [Rect(x: 0, y: 0, width: 1_000, height: 700), Rect(x: 0, y: 700, width: 1_000, height: 700)],
      source: Rect(x: 100, y: 100, width: 800, height: 500), target: Rect(x: 100, y: 150, width: 800, height: 500), defers: false),
    DeferredSizeCase(name: "growth past the display edge at its start position defers size",
      displays: [Rect(x: 0, y: 0, width: 1_512, height: 982)],
      source: Rect(x: 756, y: 25, width: 756, height: 910), target: Rect(x: 0, y: 25, width: 1_512, height: 910), defers: true),
    DeferredSizeCase(name: "growth with a stale wide start size still defers size",
      displays: [Rect(x: 0, y: 0, width: 1_512, height: 982)],
      source: Rect(x: 756, y: 25, width: 1_512, height: 910), target: Rect(x: 0, y: 25, width: 1_512, height: 910), defers: true),
    DeferredSizeCase(name: "growth past the bottom edge defers size until the window moves up",
      displays: [Rect(x: 0, y: 0, width: 1_024, height: 768)],
      source: Rect(x: 169, y: 97, width: 640, height: 472), target: Rect(x: 0, y: 30, width: 640, height: 738), defers: true),
    DeferredSizeCase(name: "growth that fits at its start position commits before motion",
      displays: [Rect(x: 0, y: 0, width: 1_512, height: 982)],
      source: Rect(x: 0, y: 25, width: 756, height: 910), target: Rect(x: 0, y: 25, width: 1_512, height: 910), defers: false),
  ]

  @Test(arguments: deferredSizeCases)
  func `Animated size defers until movement completes across displays or past the display edge`(_ scenario: DeferredSizeCase) {
    #expect(shouldDeferAnimatedSizeUntilMovementCompletes(from: scenario.source, to: scenario.target, displayFrames: scenario.displays) == scenario.defers)
  }

  @Test
  func `Skipped window keeps previous target and parking state until settlement`() {
    let skipped = WindowID(rawValue: 1), fast = WindowID(rawValue: 2)
    let previous: [WindowID: Rect] = [skipped: Rect(x: 10, y: 0, width: 400, height: 700), fast: Rect(x: 420, y: 0, width: 400, height: 700)]
    let next = frameTargetsPreservingSkippedWindows(previous: previous, assignments: [
      FrameAssignment(windowID: skipped, frame: Rect(x: -390, y: 0, width: 400, height: 700)),
      FrameAssignment(windowID: fast, frame: Rect(x: 20, y: 0, width: 400, height: 700)),
    ], skippedWindowIDs: [skipped])
    #expect(next[skipped] == previous[skipped])
    #expect(next[fast] == Rect(x: 20, y: 0, width: 400, height: 700))
    #expect(hiddenWindowsPreservingSkippedWindows(previous: [skipped], desired: [fast], skippedWindowIDs: [skipped]) == [skipped, fast])
  }

  @Test
  func `Frame centers distinguish same-display and cross-display movement`() {
    let displays = [Rect(x: 0, y: 0, width: 1_000, height: 700), Rect(x: 1_000, y: 0, width: 1_000, height: 700)]
    let rect = { (x: Double) in Rect(x: x, y: 0, width: 800, height: 700) }
    for (fromX, toX, crosses) in [(100.0, 1_100.0, true), (100, 150, false), (100, 2_100, false), (600, 100, true), (-900, 100, false)] {
      #expect(frameCentersCrossDisplays(from: rect(fromX), to: rect(toX), displayFrames: displays) == crosses)
    }
  }

}
