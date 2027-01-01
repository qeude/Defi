import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

/// One display refresh at 60 Hz, in seconds.
let frameRefreshInterval: Float = 0.016
/// A frame write longer than this misses the display's budget.
let slowFrameDurationMS = 16.67
/// How long an initial frame write may take to settle before it is reported as missed.
let initialSettlementHorizon: TimeInterval = 2.5
/// WindowServer still reports the old frame for this long after a write.
let borderWriteFreshnessWindow: TimeInterval = 0.2
/// The shortest readback Defi waits for before judging a frame.
let minimumFrameReadbackTimeout: Float = 0.025

/// What a frame write already learned about a window's accepted frame.
enum WriteReadback: Sendable {
  /// WindowServer observes the border independently; no Accessibility readback.
  case deferred
  case accepted(Rect, sampledAt: TimeInterval)
}

func completeSupersededFrame(_ frame: QueuedPositionFrame?) {
  guard let frame else { return }
  frame.completion?(
    FrameWriteCompletion(
      completedLatest: false,
      attemptedWindowIDs: Set(frame.writes.keys),
      successfulWindowIDs: []
    )
  )
}

final class AXFrameCoordinator: @unchecked Sendable {
  /// `attempted` counts the writes the batch sent.
  typealias BatchResult = (applied: Int, stale: Int, attempted: Int)
  weak var snapshotEngine: SnapshotEngine?

  init(
    accessibilityWriter: AXFrameAccessibilityWriter = AXFrameAccessibilityWriter(),
    messagingTimeoutAccess: AXMessagingTimeoutAccess = .shared
  ) {
    self.accessibilityWriter = accessibilityWriter
    self.messagingTimeoutAccess = messagingTimeoutAccess
  }

  /// Wakes the daemon when a write lands, so focus waiting on it need not poll.
  var writeSettledHandler: (@Sendable () -> Void)?

  /// Reports a parked window's size when its spot assumed another one.
  var parkedSizeHandler: (@Sendable (WindowID, CGSize) -> Void)?

  /// Reports completed geometry so borders cannot outrun window writes.
  var borderLiveGeometryHandler: (@Sendable ([WindowID: Rect]) -> Void)?

  var borderReadLanes: [pid_t: BorderGeometryReadLane] = [:]
  let borderGeometryReadGroup = DispatchGroup()
  var borderNativeFrameReader: @Sendable (WindowID) -> Rect? = { _ in nil }
  var borderBindingIsCurrent: @Sendable (BorderGeometryReadTarget) -> Bool = { _ in false }
  var borderReadFreshness: [WindowID: (ticket: BorderGeometryReadTicket, sampledAt: TimeInterval)] = [:]
  var borderObservationMailbox: [WindowID: BorderGeometryObservation] = [:]
  var borderObservationDeliveryScheduled = false
  var borderObservationHandler: (@MainActor @Sendable ([BorderGeometryObservation]) -> Void)?
  var borderObservationScheduler: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void = {
    DispatchQueue.main.async(execute: $0)
  }

  let queue = DispatchQueue(
    label: "com.qeude.defi.ax-frame-coordinator",
    qos: .userInteractive
  )
  let enhancedUIRestoreGroup = DispatchGroup()
  let lock = NSLock()
  let accessibilityWriter: AXFrameAccessibilityWriter
  let messagingTimeoutAccess: AXMessagingTimeoutAccess
  var pending: QueuedPositionFrame?
  var nextGeneration: UInt64 = 0
  var latestGeneration: UInt64 = 0
  var running = false
  var activeWindowIDs = Set<WindowID>()
  var activeWrites: [WindowID: AsyncPositionWrite] = [:]
  var activeGeneration: UInt64 = 0
  var activeLanes: FrameLanes?
  /// Writes an app has not answered yet, which a newer frame may have overtaken.
  var inFlightWrites: [WindowID: AsyncPositionWrite] = [:]
  let frameWriteGroup = DispatchGroup()
  var activeFrameStagesVisibleBeforeParking = false
  var completedWrites = 0
  var completedAsynchronousSizeWrites = 0
  var skippedStaleWrites = 0
  var droppedFrameCount = 0
  var completedPositions: [WindowID: CGPoint] = [:]
  /// The last position sent without a confirmation since; a slow app can still apply it.
  var unconfirmedPositions: [WindowID: CGPoint] = [:]
  var borderGeometryWrittenAt: [WindowID: TimeInterval] = [:]
  /// Where a confirmed write moved each window from, which a late sample can still report.
  var positionsBeforeWrite: [WindowID: CGPoint] = [:]
  var borderGeometries: [WindowID: (frame: Rect, sampledAt: TimeInterval)] = [:]
  var completedSizes: [WindowID: CGSize] = [:]
  /// The last resize an app took and answered with another size.
  var refusedSizes: [WindowID: (asked: CGSize, kept: CGSize)] = [:]
  /// Windows whose last resize the app did not answer.
  var unansweredSizes: Set<WindowID> = []
  var recentInternalFrameWrites: [WindowID: [RecentInternalFrameWrite]] = [:]
  var successfulFinalWritesByGeneration: [UInt64: Set<WindowID>] = [:]
  var reportedSuccessfulWriteWindowIDsByGeneration:
    [UInt64: Set<WindowID>] = [:]
  var latestWriteSucceededByWindowID: [WindowID: Bool] = [:]
  var traceEntries: [String] = []
  /// The oldest entry once `traceEntries` holds `traceCapacity`.
  var traceStart = 0
  let traceCapacity = 512
  var lastFrameDurationMS = 0.0
  var maximumFrameDurationMS = 0.0
  var slowFrameCount = 0
  var parkingTargets: [WindowID: AsyncPositionWrite] = [:]
  var parkingVerificationSchedules: [WindowID: ParkingVerificationSchedule] = [:]
  var completedParkingChecks = 0
  var repairedParkingDrifts = 0
  var initialSettlementTargets: [WindowID: InitialSettlementTarget] = [:]
  var initialSettlementDriftSamples: [WindowID: InitialSettlementDriftSample] = [:]
  var nextInitialSettlementGeneration: UInt64 = 0
  var initialSettlementRepairsSuspended = false
  var pendingInitialSettlementEventChecks = Set<WindowID>()
  var diagnosticAnomalyHandler:
    (@Sendable (TimeInterval, String) -> Void)?
  var completedInitialSettlementChecks = 0
  var repairedInitialSettlementDrifts = 0
  var predictedProcessLatencyMS: [pid_t: Double] = [:]
  var latencySensitiveProcessIDs = Set<pid_t>()
  var processLatencyStreaks: [pid_t: ProcessLatencyStreak] = [:]
  var processWriteQueues: [pid_t: DispatchQueue] = [:]
  var processWriteQueueReservations: [pid_t: Int] = [:]
  var processWriteQueueRetirementRequested = Set<pid_t>()
  var nextEnhancedUIRestoreToken: UInt64 = 0
  var deferredEnhancedUIRestores:
    [pid_t: (token: UInt64, application: AXUIElement, disabled: Bool)] = [:]
  var immediateReadbackProcessDeadlines: [pid_t: TimeInterval] = [:]
  var liveBorderWindowID: WindowID?
  var writeReadbacksByGeneration: [UInt64: [WindowID: WriteReadback]] = [:]
  /// A terminated app has no interface left to restore.
  var processIsAlive: @Sendable (pid_t) -> Bool = processIsRunning

  func updateLiveBorderWindowID(_ windowID: WindowID?) {
    lock.withLock { liveBorderWindowID = windowID }
  }

  func currentLiveBorderWindowID() -> WindowID? {
    lock.withLock { liveBorderWindowID }
  }

  func processNeedsImmediateReadback(_ processID: pid_t) -> Bool {
    lock.withLock {
      guard let deadline = immediateReadbackProcessDeadlines[processID] else { return false }
      if deadline < ProcessInfo.processInfo.systemUptime {
        immediateReadbackProcessDeadlines[processID] = nil
        return false
      }
      return true
    }
  }

  func markProcessNeedsImmediateReadback(_ processID: pid_t, duration: TimeInterval = 30) {
    lock.withLock {
      immediateReadbackProcessDeadlines[processID] = ProcessInfo.processInfo.systemUptime + duration
    }
  }

  func updateParkingTargets(_ targets: [WindowID: AsyncPositionWrite]) {
    lock.withLock {
      parkingTargets = targets
      parkingVerificationSchedules = parkingVerificationSchedules.filter {
        targets[$0.key]?.point == $0.value.expectedPoint
      }
    }
  }

  func updateInitialSettlementTargets(
    _ targets: [WindowID: AsyncPositionWrite],
    deadlines: [WindowID: TimeInterval],
    repairsSuspended: Bool
  ) {
    let changedTargets: [(WindowID, InitialSettlementTarget)] = lock.withLock {
      let wasSuspended = initialSettlementRepairsSuspended
      initialSettlementRepairsSuspended = repairsSuspended
      var nextTargets: [WindowID: InitialSettlementTarget] = [:]
      var changed: [(WindowID, InitialSettlementTarget)] = []
      for (windowID, write) in targets {
        guard let deadline = deadlines[windowID] else { continue }
        if let previous = initialSettlementTargets[windowID],
          sameFrameTarget(previous.write, write), previous.deadline == deadline
        {
          nextTargets[windowID] = InitialSettlementTarget(
            generation: previous.generation, write: write, deadline: deadline
          )
        } else {
          nextInitialSettlementGeneration &+= 1
          let target = InitialSettlementTarget(
            generation: nextInitialSettlementGeneration, write: write, deadline: deadline
          )
          nextTargets[windowID] = target
          changed.append((windowID, target))
        }
      }
      initialSettlementTargets = nextTargets
      initialSettlementDriftSamples = initialSettlementDriftSamples.filter {
        nextTargets[$0.key]?.generation == $0.value.generation
      }
      return wasSuspended && !repairsSuspended ? Array(nextTargets) : changed
    }
    for (windowID, target) in changedTargets {
      scheduleInitialSettlementVerification(
        windowID: windowID, processID: target.write.processID,
        generation: target.generation, deadline: target.deadline
      )
    }
  }

  func suspendInitialSettlementRepairs() {
    lock.withLock { initialSettlementRepairsSuspended = true }
  }

  func requestInitialSettlementVerification(windowID: WindowID) {
    let processID: pid_t? = lock.withLock {
      guard !initialSettlementRepairsSuspended,
        let processID = initialSettlementTargets[windowID]?.write.processID,
        pendingInitialSettlementEventChecks.insert(windowID).inserted
      else { return nil }
      return processID
    }
    guard let processID else { return }
    enqueueVerification(for: processID) { [weak self] in
      guard let self else { return }
      _ = self.lock.withLock { self.pendingInitialSettlementEventChecks.remove(windowID) }
      self.recordTrace("initial-event-check wid=\(windowID.rawValue)")
      self.verifyInitialSettlementTarget(windowID: windowID)
    }
  }

  func invalidate(reason: String) {
    let displacedFrame: QueuedPositionFrame? = lock.withLock {
      let displaced = pending
      nextGeneration &+= 1
      latestGeneration = nextGeneration
      pending = nil
      activeLanes?.overtake()
      for processID in Array(borderReadLanes.keys) { borderReadLanes[processID]?.retain([]) }
      borderObservationMailbox.removeAll(keepingCapacity: true)
      borderReadFreshness.removeAll(keepingCapacity: true)
      // The generation reset invalidates in-flight geometry too.
      activeWrites.removeAll(keepingCapacity: true)
      completedPositions.removeAll(keepingCapacity: true)
      unconfirmedPositions.removeAll(keepingCapacity: true)
      borderGeometries.removeAll(keepingCapacity: true)
      borderGeometryWrittenAt.removeAll(keepingCapacity: true)
      positionsBeforeWrite.removeAll(keepingCapacity: true)
      completedSizes.removeAll(keepingCapacity: true)
      refusedSizes.removeAll(keepingCapacity: true)
      unansweredSizes.removeAll(keepingCapacity: true)
      writeReadbacksByGeneration.removeAll(keepingCapacity: true)
      successfulFinalWritesByGeneration.removeAll(keepingCapacity: true)
      reportedSuccessfulWriteWindowIDsByGeneration.removeAll(keepingCapacity: true)
      latestWriteSucceededByWindowID.removeAll(keepingCapacity: true)
      parkingTargets.removeAll(keepingCapacity: true)
      parkingVerificationSchedules.removeAll(keepingCapacity: true)
      initialSettlementTargets.removeAll(keepingCapacity: true)
      initialSettlementDriftSamples.removeAll(keepingCapacity: true)
      initialSettlementRepairsSuspended = false
      pendingInitialSettlementEventChecks.removeAll(keepingCapacity: true)
      retireIdleProcessWriteQueuesLocked()
      appendTraceLocked("invalidate g=\(nextGeneration) reason=\(reason)")
      return displaced
    }
    completeSupersededFrame(displacedFrame)
  }

  func invalidateAndWaitForWrites() {
    invalidate(reason: "synchronous-restore")
    queue.sync {}
    frameWriteGroup.wait()
    enhancedUIRestoreGroup.wait()
    borderGeometryReadGroup.wait()
    restoreDeferredEnhancedUserInterfaces()
  }

  func submit(
    _ writes: [WindowID: AsyncPositionWrite],
    source: String,
    monitorFrames: [Rect] = [],
    stagesVisibleBeforeParking: Bool = false,
    successfulWrite: (@Sendable (WindowID, TimeInterval) -> Void)? = nil,
    cursorWarpAfterWindowCommit:
      (@Sendable (WindowID, UInt64) -> Void)? = nil,
    completion: (@Sendable (FrameWriteCompletion) -> Void)? = nil
  ) {
    guard !writes.isEmpty else { return }
    let (displacedFrame, shouldStart): (QueuedPositionFrame?, Bool) = lock.withLock {
      let displaced = pending
      nextGeneration &+= 1
      latestGeneration = nextGeneration
      if pending != nil { droppedFrameCount += 1 }
      let preservedWrites = frameWritesPreservingSupersededAsyncSizes(
        active: activeWrites, pending: displaced?.writes ?? [:], replacement: writes
      )
      pending = QueuedPositionFrame(
        generation: nextGeneration,
        source: source,
        writes: preservedWrites,
        monitorFrames: monitorFrames,
        // A replaced frame's arrivals, or an active frame's still being written, still go first.
        stagesVisibleBeforeParking: stagesVisibleBeforeParking
          || displaced?.stagesVisibleBeforeParking == true
          || activeFrameStagesVisibleBeforeParking,
        successfulWrite: successfulWrite,
        completion: completion,
        cursorWarpAfterWindowCommit: cursorWarpAfterWindowCommit
      )
      successfulFinalWritesByGeneration[nextGeneration] = []
      if let displaced { successfulFinalWritesByGeneration[displaced.generation] = nil }
      let writeIDs = preservedWrites.keys.sorted { $0.rawValue < $1.rawValue }
        .map { String($0.rawValue) }.joined(separator: ",")
      let parkedCount = preservedWrites.values.filter(\.isParked).count
      appendTraceLocked(
        "submit g=\(nextGeneration) source=\(source) windows=\(preservedWrites.count)[\(writeIDs)] parked=\(parkedCount)"
      )
      activeLanes?.overtake()
      let start = !running
      if start { running = true }
      return (displaced, start)
    }
    completeSupersededFrame(displacedFrame)
    if shouldStart { queue.async { [self] in drain() } }
  }

  func reportSuccessfulWrite(
    for frame: QueuedPositionFrame,
    windowID: WindowID,
    at timestamp: TimeInterval
  ) {
    let isFirst = lock.withLock {
      reportedSuccessfulWriteWindowIDsByGeneration[frame.generation, default: []].insert(windowID).inserted
    }
    if isFirst { frame.successfulWrite?(windowID, timestamp) }
  }

  var isBusy: Bool { lock.withLock { running || pending != nil || !inFlightWrites.isEmpty } }

  func isBusy(for windowID: WindowID) -> Bool { lock.withLock { isBusyLocked(for: windowID) } }

  private func isBusyLocked(for windowID: WindowID) -> Bool {
    activeWriteIsPendingLocked(for: windowID) || pending?.writes[windowID] != nil || inFlightWrites[windowID] != nil
  }

  /// Where the app agreed to put the window with its last write, or nil when a write is still due, failed or
  /// went unanswered, or while it is parked. `seen` once a later sample shows the window there.
  func settledPosition(for windowID: WindowID) -> (point: CGPoint, seen: Bool)? {
    lock.withLock {
      guard !isBusyLocked(for: windowID), let point = completedPositions[windowID],
        // An overtaken frame leaves the frame's result behind; a write it lost is still unconfirmed.
        unconfirmedPositions[windowID] == nil, latestWriteSucceededByWindowID[windowID] != false,
        parkingTargets[windowID] == nil
      else { return nil }
      let seen = borderGeometries[windowID].map {
        $0.sampledAt > borderGeometryWrittenAt[windowID] ?? -.infinity
          && accessibilityWriter.pointDistance(CGPoint(x: $0.frame.x, y: $0.frame.y), point) <= 1
      }
      return (point, seen ?? false)
    }
  }

  private func activeWriteIsPendingLocked(for windowID: WindowID) -> Bool {
    guard activeWindowIDs.contains(windowID) else { return false }
    if let write = activeWrites[windowID], asynchronousSizeWriteIsRequired(
      sizeChanged: write.sizeChanged,
      synchronousWriteSucceeded: write.synchronousSizeWriteSucceeded
    ) { return true }
    return successfulFinalWritesByGeneration[latestGeneration]?.contains(windowID) != true
  }

  var pendingWindowIDs: Set<WindowID> {
    lock.withLock {
      // A completed target must not wait for another application's AX lane.
      var windowIDs = activeWindowIDs.filter { activeWriteIsPendingLocked(for: $0) }
      if let pending { windowIDs.formUnion(pending.writes.keys) }
      windowIDs.formUnion(inFlightWrites.keys)
      return windowIDs
    }
  }

  var writeCount: Int { lock.withLock { completedWrites } }
  var asynchronousSizeWriteCount: Int { lock.withLock { completedAsynchronousSizeWrites } }
  var staleWriteCount: Int { lock.withLock { skippedStaleWrites } }
  var droppedCount: Int { lock.withLock { droppedFrameCount } }

  // Use the start of the native read, not callback delivery time: a slow
  // snapshot may finish after a newer write or frame notification.
  func recordObservedBorderFrame(_ frame: Rect, windowID: WindowID, sampledAt: TimeInterval) {
    lock.withLock {
      guard sampledAt >= max(
        borderGeometries[windowID]?.sampledAt ?? -.infinity,
        borderGeometryWrittenAt[windowID] ?? -.infinity
      ), !observationContradictsRecentWriteLocked(frame, windowID: windowID, sampledAt: sampledAt)
      else { return }
      borderGeometries[windowID] = (frame, sampledAt)
    }
  }

  func latestBorderFrame(for windowID: WindowID) -> Rect? {
    lock.withLock { borderGeometries[windowID]?.frame }
  }

  // Display-only: never feed this back into observed frames.
  func latestDisplayedBorderFrame(for windowID: WindowID) -> Rect? {
    lock.withLock {
      let written = completedPositions[windowID].flatMap { point in
        borderGeometryWrittenAt[windowID].map { (point, completedSizes[windowID], $0) }
      }
      return displayedWindowBorderFrame(observed: borderGeometries[windowID], written: written)
    }
  }

  /// WindowServer can still report a slow app's previous position for a few
  /// frames after its AX write returns; a native sample this soon is not proof.
  func borderWriteIsRecent(for windowID: WindowID, within seconds: TimeInterval = borderWriteFreshnessWindow) -> Bool {
    lock.withLock {
      (borderGeometryWrittenAt[windowID] ?? -.infinity) > ProcessInfo.processInfo.systemUptime - seconds
    }
  }

  func retainBorderGeometry(for windowIDs: Set<WindowID>) {
    lock.withLock {
      for processID in Array(borderReadLanes.keys) { borderReadLanes[processID]?.retain(windowIDs) }
      borderObservationMailbox = borderObservationMailbox.filter { windowIDs.contains($0.key) }
      borderReadFreshness = borderReadFreshness.filter { windowIDs.contains($0.key) }
      borderGeometries = borderGeometries.filter { windowIDs.contains($0.key) }
      borderGeometryWrittenAt = borderGeometryWrittenAt.filter { windowIDs.contains($0.key) }
      positionsBeforeWrite = positionsBeforeWrite.filter { windowIDs.contains($0.key) }
      completedPositions = completedPositions.filter { windowIDs.contains($0.key) }
      unconfirmedPositions = unconfirmedPositions.filter { windowIDs.contains($0.key) }
      completedSizes = completedSizes.filter { windowIDs.contains($0.key) }
      refusedSizes = refusedSizes.filter { windowIDs.contains($0.key) }
      unansweredSizes.formIntersection(windowIDs)
      latestWriteSucceededByWindowID = latestWriteSucceededByWindowID.filter { windowIDs.contains($0.key) }
    }
  }

  /// Every window's write history under one lock, for a layout that reads it per window.
  func writeHistory() -> (completedPositions: [WindowID: CGPoint], completedSizes: [WindowID: CGSize],
    unconfirmedPositions: [WindowID: CGPoint], latestWriteSucceeded: [WindowID: Bool],
    unansweredSizes: Set<WindowID>) {
    lock.withLock {
      (completedPositions, completedSizes, unconfirmedPositions, latestWriteSucceededByWindowID, unansweredSizes)
    }
  }

  func completedPosition(for windowID: WindowID) -> CGPoint? { lock.withLock { completedPositions[windowID] } }
  func unconfirmedPosition(for windowID: WindowID) -> CGPoint? { lock.withLock { unconfirmedPositions[windowID] } }
  func completedSize(for windowID: WindowID) -> CGSize? { lock.withLock { completedSizes[windowID] } }

  func appRefusedWidth(of mismatch: FrameMismatch) -> Bool {
    guard let refused = lock.withLock({ refusedSizes[mismatch.windowID] }) else { return false }
    return abs(refused.asked.width - mismatch.target.width) < 1 && abs(refused.kept.width - mismatch.actual.width) <= 1
  }
  func latestWriteSucceeded(for windowID: WindowID) -> Bool? { lock.withLock { latestWriteSucceededByWindowID[windowID] } }
  func predictedProcessLatency(processID: pid_t) -> Double { lock.withLock { predictedProcessLatencyMS[processID] ?? 8.0 } }

  func frameMatchesRecentInternalWrite(windowID: WindowID, actual: Rect, now: TimeInterval) -> Bool {
    lock.withLock {
      recentInternalFrameWrites[windowID]?.contains {
        $0.deadline >= now && DefiMacOS.frameMatchesRecentInternalWrite(actual: actual, write: $0)
      } == true
    }
  }

  func frameMatchesPendingInternalWrite(windowID: WindowID, actual: Rect) -> Bool {
    lock.withLock {
      let inFlight = [
        pending?.writes[windowID],
        activeWriteIsPendingLocked(for: windowID) ? activeWrites[windowID] : nil,
        inFlightWrites[windowID],
      ].compactMap { $0 }
      return inFlight.contains { write in
        // Size-only writes leave the window at its completed origin, as the recorder assumes.
        let origin = write.positionChanged ? write.point : completedPositions[windowID] ?? write.fromPoint
        return DefiMacOS.frameMatchesRecentInternalWrite(
          actual: actual,
          write: RecentInternalFrameWrite(
            frame: Rect(x: origin.x, y: origin.y, width: write.size.width, height: write.size.height),
            positionChanged: write.positionChanged, sizeChanged: write.sizeChanged, deadline: .infinity
          )
        )
      }
    }
  }

  var trace: String {
    lock.withLock { (traceEntries[traceStart...] + traceEntries[..<traceStart]).joined(separator: "\n") }
  }

  func recordTrace(_ event: String) { lock.withLock { appendTraceLocked(event) } }

  func setDiagnosticAnomalyHandler(_ handler: @escaping @Sendable (TimeInterval, String) -> Void) {
    lock.withLock { diagnosticAnomalyHandler = handler }
  }

  func recordCommitObservation(deferred: Int, settled: Int, maximumLatencyMS: Double) {
    guard deferred > 0 || settled > 0 else { return }
    lock.withLock {
      appendTraceLocked("commit-observed settled=\(settled) deferred=\(deferred) maxMs=\(String(format: "%.2f", maximumLatencyMS))")
    }
  }

  var performance: (lastDurationMS: Double, maximumDurationMS: Double, slowFrames: Int) {
    lock.withLock { (lastFrameDurationMS, maximumFrameDurationMS, slowFrameCount) }
  }

  var parkingPerformance: (checks: Int, repairs: Int) {
    lock.withLock { (completedParkingChecks, repairedParkingDrifts) }
  }

  var initialSettlementPerformance: (checks: Int, repairs: Int) {
    lock.withLock { (completedInitialSettlementChecks, repairedInitialSettlementDrifts) }
  }

  var slowProcessIDs: Set<pid_t> { lock.withLock { latencySensitiveProcessIDs } }

  var slowProcessLatenciesMS: [pid_t: Double] {
    lock.withLock { predictedProcessLatencyMS.filter { latencySensitiveProcessIDs.contains($0.key) } }
  }

  var processLatenciesMS: [pid_t: Double] { lock.withLock { predictedProcessLatencyMS } }

  func pruneProcessLatencyState(liveProcessIDs: Set<pid_t>) {
    let (retiredEnhancedUIRestores, restoreReservations) = lock.withLock {
      predictedProcessLatencyMS = predictedProcessLatencyMS.filter { liveProcessIDs.contains($0.key) }
      latencySensitiveProcessIDs.formIntersection(liveProcessIDs)
      processLatencyStreaks = processLatencyStreaks.filter { liveProcessIDs.contains($0.key) }
      immediateReadbackProcessDeadlines = immediateReadbackProcessDeadlines.filter { liveProcessIDs.contains($0.key) }
      processWriteQueueRetirementRequested.formUnion(processWriteQueues.keys.filter { !liveProcessIDs.contains($0) })
      processWriteQueueRetirementRequested.subtract(liveProcessIDs)
      let retired = deferredEnhancedUIRestores.filter { !liveProcessIDs.contains($0.key) }
      var reservations: [pid_t: ProcessWriteQueueReservation] = [:]
      for processID in retired.keys {
        enhancedUIRestoreGroup.enter()
        processWriteQueueRetirementRequested.insert(processID)
        deferredEnhancedUIRestores[processID] = nil
        reservations[processID] = reserveProcessWriteQueueLocked(for: processID)
      }
      retireIdleProcessWriteQueuesLocked()
      return (retired, reservations)
    }
    for (processID, restore) in retiredEnhancedUIRestores {
      guard let reservation = restoreReservations[processID] else { continue }
      let token = restore.token
      reservation.queue.async(qos: .utility, flags: .enforceQoS) { [self, reservation] in
        defer {
          reservation.release()
          enhancedUIRestoreGroup.leave()
        }
        guard !lock.withLock({ deferredEnhancedUIRestores[processID] != nil }),
          processIsAlive(processID) else { return }
        // AXUIElement isn't Sendable; an application element is fully identified by its pid.
        let application = AXUIElementCreateApplication(processID)
        let restored = AXMessagingTimeoutAccess.shared.withTimeout(frameRefreshInterval, elements: [application]) {
          accessibilityWriter.setEnhancedUserInterface(true, application: application)
        }
        lock.withLock {
          deferredEnhancedUIRestores[processID]?.disabled = false
          if !restored {
            // Keep a failed retirement recoverable by rediscovery or shutdown, unless the app is gone.
            if deferredEnhancedUIRestores[processID] == nil, processIsAlive(processID) {
              deferredEnhancedUIRestores[processID] = (token, application, false)
            }
            appendTraceLocked("enhanced-ui-restore-failed pid=\(processID) token=\(token) retired=1")
          }
        }
      }
    }
  }

}
