import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

/// Waits before each repeat of a parking check that failed its final read; then it gives up.
let parkingVerificationRetryDelays: [TimeInterval] = [0.4, 1.4, 4.0]

extension AXFrameCoordinator {
  /// Verification is background work: it runs on the app's own lane, never ahead of frame writes.
  func enqueueVerification(
    for processID: pid_t, after delay: TimeInterval = 0, _ operation: @escaping @Sendable () -> Void
  ) {
    enqueueProcessWrite(
      for: processID, qos: .utility, flags: .enforceQoS,
      after: delay > 0 ? .now() + delay : nil, operation: operation)
  }

  func scheduleParkingVerification(
    windowID: WindowID,
    processID: pid_t,
    expectedPoint: CGPoint,
    monitorFrames: [Rect]
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    let schedule = ParkingVerificationSchedule(
      expectedPoint: expectedPoint,
      deadline: now + 1.4,
      monitorFrames: monitorFrames
    )
    let scheduled = lock.withLock {
      guard parkingVerificationShouldSchedule(
        current: parkingVerificationSchedules[windowID], expectedPoint: expectedPoint, now: now
      ) else { return false }
      parkingVerificationSchedules[windowID] = schedule
      return true
    }
    guard scheduled else { return }
    for (index, delay) in [0.4, 1.4].enumerated() {
      enqueueVerification(for: processID, after: delay) { [weak self] in
        self?.verifyParkingTarget(
          windowID: windowID,
          expectedPoint: expectedPoint,
          schedule: schedule,
          isFinalCheck: index == 1
        )
      }
    }
  }

  func scheduleInitialSettlementVerification(
    windowID: WindowID,
    processID: pid_t,
    generation: UInt64,
    deadline: TimeInterval
  ) {
    for delay in [0.12, 0.25, 0.45, 0.75, 1.1, 1.5, 2.1] {
      enqueueVerification(for: processID, after: delay) { [weak self] in
        self?.verifyInitialSettlementTarget(windowID: windowID)
      }
    }
    let expirationDelay = max(
      deadline - ProcessInfo.processInfo.systemUptime,
      0
    )
    queue.asyncAfter(deadline: .now() + expirationDelay) { [weak self] in
      self?.clearInitialSettlementTarget(
        windowID: windowID,
        matchingGeneration: generation
      )
    }
  }

  func verifyInitialSettlementTarget(windowID: WindowID) {
    let leftMouseButtonDown = leftMouseButtonIsDown()
    guard let settlementTarget: InitialSettlementTarget = lock.withLock({
      guard let target = initialSettlementTargets[windowID],
        ProcessInfo.processInfo.systemUptime < target.deadline,
        initialSettlementRepairIsCurrent(
          expectedGeneration: target.generation, currentGeneration: target.generation,
          repairsSuspended: initialSettlementRepairsSuspended,
          leftMouseButtonDown: leftMouseButtonDown
        )
      else { return nil }
      return target
    }) else { return }
    let write = settlementTarget.write

    let target = Rect(
      x: write.point.x,
      y: write.point.y,
      width: write.size.width,
      height: write.size.height
    )
    // WindowServer already showing the target settles it without a message to the app.
    let observedFrame: Rect?
    if let native = borderNativeFrameReader(windowID).flatMap(validatedWindowFrame),
      initialSettlementObservation(actual: native, target: target,
        now: ProcessInfo.processInfo.systemUptime, deadline: settlementTarget.deadline) == .stable
    {
      observedFrame = native
    } else {
      observedFrame = AXMessagingTimeoutAccess.shared.withTimeout(
        minimumFrameReadbackTimeout, elements: [write.element]
      ) { accessibilityWriter.readFrame(write.element) }
    }
    guard let actual = observedFrame else { return }
    lock.withLock { completedInitialSettlementChecks += 1 }
    switch initialSettlementObservation(
      actual: actual, target: target,
      now: ProcessInfo.processInfo.systemUptime, deadline: settlementTarget.deadline
    ) {
    case .expired:
      clearInitialSettlementTarget(windowID: windowID, matchingGeneration: settlementTarget.generation)
      return
    case .stable:
      lock.withLock {
        initialSettlementDriftSamples[windowID] = nil
        initialSettlementTargets[windowID]?.refusal = nil
      }
      return
    case .drifted:
      break
    }
    let observationTime = ProcessInfo.processInfo.systemUptime
    let driftIsStable = lock.withLock {
      let previousDrift = initialSettlementDriftSamples[windowID]
      initialSettlementDriftSamples[windowID] = updatedInitialSettlementDriftSample(
        previous: previousDrift, generation: settlementTarget.generation,
        actual: actual, now: observationTime
      )
      return initialSettlementDriftIsStable(
        previous: previousDrift, generation: settlementTarget.generation,
        actual: actual, now: observationTime
      )
    }
    guard driftIsStable else {
      if let delay = initialSettlementFollowUpDelay(
        now: observationTime,
        deadline: settlementTarget.deadline
      ) {
        enqueueVerification(for: write.processID, after: delay) { [weak self] in
          self?.verifyInitialSettlementTarget(windowID: windowID)
        }
      }
      return
    }
    guard isInitialSettlementTargetCurrent(
      windowID: windowID,
      generation: settlementTarget.generation
    ) else { return }

    let sizeChanged = (abs(actual.width - target.width) > 1 || abs(actual.height - target.height) > 1)
      && !initialSettlementSizeIsRefused(settlementTarget.refusal, actual: actual, now: observationTime)
    let positionChanged = abs(actual.x - target.x) > 1
      || abs(actual.y - target.y) > 1
    guard sizeChanged || positionChanged else { return }
    let repairSucceeded = AXMessagingTimeoutAccess.shared.withTimeout(
      minimumFrameReadbackTimeout,
      elements: [write.application, write.element]
    ) { [self] in
      if sizeChanged {
        guard isInitialSettlementTargetCurrent(
          windowID: windowID,
          generation: settlementTarget.generation
        ), accessibilityWriter.applySize(write, size: write.size, shouldApply: {
          self.isInitialSettlementTargetCurrent(windowID: windowID, generation: settlementTarget.generation)
        })
        else { return false }
      }
      if positionChanged {
        guard isInitialSettlementTargetCurrent(
          windowID: windowID,
          generation: settlementTarget.generation
        ), accessibilityWriter.applyPosition(write, point: write.point, shouldApply: {
          self.isInitialSettlementTargetCurrent(windowID: windowID, generation: settlementTarget.generation)
        })
        else { return false }
      }
      return true
    }
    guard repairSucceeded else { return }
    guard isInitialSettlementTargetCurrent(
      windowID: windowID,
      generation: settlementTarget.generation
    ) else {
      requestInitialSettlementVerification(windowID: windowID)
      return
    }
    if positionChanged {
      recordCompletedPosition(write.point, windowID: windowID)
    }
    if sizeChanged {
      recordCompletedSize(
        write.size,
        windowID: windowID,
        incrementWriteCount: true,
        sizeWasReadBack: false
      )
    }
    lock.withLock {
      initialSettlementDriftSamples[windowID] = nil
      if sizeChanged, initialSettlementTargets[windowID]?.generation == settlementTarget.generation {
        initialSettlementTargets[windowID]?.refusal = updatedInitialSettlementRefusal(
          settlementTarget.refusal, actual: actual, now: observationTime)
      }
      repairedInitialSettlementDrifts += 1
      appendTraceLocked(
        "initial-repair wid=\(windowID.rawValue) dx=\(String(format: "%.1f", actual.x - target.x)) dy=\(String(format: "%.1f", actual.y - target.y)) dw=\(String(format: "%.1f", actual.width - target.width)) dh=\(String(format: "%.1f", actual.height - target.height))"
      )
    }
  }

  func clearInitialSettlementTarget(
    windowID: WindowID,
    matchingGeneration expectedGeneration: UInt64
  ) {
    lock.withLock {
      if initialSettlementTargets[windowID]?.generation == expectedGeneration {
        initialSettlementTargets[windowID] = nil
        initialSettlementDriftSamples[windowID] = nil
      }
    }
  }

  func isInitialSettlementTargetCurrent(
    windowID: WindowID,
    generation: UInt64
  ) -> Bool {
    let leftMouseButtonDown = leftMouseButtonIsDown()
    return lock.withLock {
      guard let currentTarget = initialSettlementTargets[windowID],
        ProcessInfo.processInfo.systemUptime < currentTarget.deadline
      else { return false }
      return initialSettlementRepairIsCurrent(
        expectedGeneration: generation, currentGeneration: currentTarget.generation,
        repairsSuspended: initialSettlementRepairsSuspended, leftMouseButtonDown: leftMouseButtonDown
      )
    }
  }

  func sameFrameTarget(
    _ lhs: AsyncPositionWrite,
    _ rhs: AsyncPositionWrite
  ) -> Bool {
    accessibilityWriter.pointDistance(lhs.point, rhs.point) <= 0.1
      && abs(lhs.size.width - rhs.size.width) <= 0.1
      && abs(lhs.size.height - rhs.size.height) <= 0.1
  }

  func verifyParkingTarget(
    windowID: WindowID,
    expectedPoint: CGPoint,
    schedule: ParkingVerificationSchedule,
    isFinalCheck: Bool,
    retry: Int = 0
  ) {
    guard let write: AsyncPositionWrite = lock.withLock({
      guard parkingVerificationSchedules[windowID] == schedule,
        let write = parkingTargets[windowID],
        accessibilityWriter.pointDistance(write.point, expectedPoint) <= 0.1
      else { return nil }
      return write
    }) else { return }
    var verified = false
    defer {
      if isFinalCheck {
        let retries = lock.withLock { () -> Bool in
          guard parkingVerificationSchedules[windowID] == schedule else { return false }
          if verified {
            parkingVerificationSchedules[windowID] = nil
          } else if retry < parkingVerificationRetryDelays.count {
            return true
          } else {
            // An app that never answers or keeps pulling the window back is not retried forever.
            parkingVerificationSchedules[windowID] = nil
            appendTraceLocked("parking-unverified wid=\(windowID.rawValue)")
          }
          return false
        }
        if retries {
          enqueueVerification(for: write.processID, after: parkingVerificationRetryDelays[retry]) { [weak self] in
            self?.verifyParkingTarget(
              windowID: windowID, expectedPoint: expectedPoint, schedule: schedule,
              isFinalCheck: true, retry: retry + 1)
          }
        }
      }
    }
    // WindowServer already showing the window parked settles it without a message to the app.
    if let native = borderNativeFrameReader(windowID).flatMap(validatedWindowFrame),
      parkedPositionHolds(CGPoint(x: native.x, y: native.y), target: parkedPointKeepingSliver(
        expectedPoint, spotSize: write.size, actualSize: CGSize(width: native.width, height: native.height),
        monitorFrames: schedule.monitorFrames)),
      parkingVerificationIsCurrent(windowID: windowID, expectedPoint: expectedPoint, schedule: schedule)
    {
      lock.withLock { completedParkingChecks += 1 }
      reportParkedSize(CGSize(width: native.width, height: native.height), write: write, windowID: windowID)
      verified = true
      return
    }
    AXMessagingTimeoutAccess.shared.withTimeout(max(write.timeoutSeconds, minimumFrameReadbackTimeout), elements: [write.application, write.element]) {
      guard let actual = accessibilityWriter.readPosition(write.element) else { return }
      // The spot assumed the window's last known size; an app that sized it otherwise shows more.
      let actualSize = accessibilityWriter.readSize(write.element) ?? write.size
      let target = parkedPointKeepingSliver(
        expectedPoint, spotSize: write.size, actualSize: actualSize, monitorFrames: schedule.monitorFrames)
      guard parkingVerificationIsCurrent(windowID: windowID, expectedPoint: expectedPoint, schedule: schedule)
      else { return }
      lock.withLock { completedParkingChecks += 1 }
      reportParkedSize(actualSize, write: write, windowID: windowID)
      guard !parkedPositionHolds(actual, target: target) else {
        verified = true
        return
      }
      guard parkingVerificationIsCurrent(windowID: windowID, expectedPoint: expectedPoint, schedule: schedule)
      else { return }
      markProcessNeedsImmediateReadback(write.processID)
      let repair = accessibilityWriter.applyPositionReadingBack(
        write, point: target, forceOffscreenAccess: write.requiresVerifiedOffscreenWrite,
        shouldApply: {
          self.parkingVerificationIsCurrent(windowID: windowID, expectedPoint: expectedPoint, schedule: schedule)
        }
      )
      guard repair.applied,
        let repaired = repair.verifiedPosition ?? accessibilityWriter.readPosition(write.element),
        parkedPositionHolds(repaired, target: target),
        parkingVerificationIsCurrent(windowID: windowID, expectedPoint: expectedPoint, schedule: schedule)
      else { return }
      recordCompletedPosition(repaired, windowID: windowID)
      verified = true
      lock.withLock {
        repairedParkingDrifts += 1
        appendTraceLocked(
          "parking-repair wid=\(windowID.rawValue) sliver=\(write.requiresVerifiedOffscreenWrite ? 1 : 0) dx=\(String(format: "%.1f", actual.x - target.x)) dy=\(String(format: "%.1f", actual.y - target.y))"
        )
      }
    }
  }

  private func reportParkedSize(_ size: CGSize, write: AsyncPositionWrite, windowID: WindowID) {
    guard abs(size.width - write.size.width) >= 1 || abs(size.height - write.size.height) >= 1 else { return }
    parkedSizeHandler?(windowID, size)
  }

  func parkingVerificationIsCurrent(
    windowID: WindowID,
    expectedPoint: CGPoint,
    schedule: ParkingVerificationSchedule
  ) -> Bool {
    lock.withLock {
      guard parkingVerificationSchedules[windowID] == schedule,
        let current = parkingTargets[windowID]
      else { return false }
      return accessibilityWriter.pointDistance(current.point, expectedPoint) <= 0.1
    }
  }

  func isCurrent(generation: UInt64) -> Bool {
    lock.withLock { latestGeneration == generation }
  }

  func recordCompletedPosition(
    _ point: CGPoint,
    windowID: WindowID,
    positionWasReadBack: Bool = true
  ) {
    lock.withLock {
      completedPositions[windowID] = point
      unconfirmedPositions[windowID] = nil
      let now = ProcessInfo.processInfo.systemUptime
      borderGeometryWrittenAt[windowID] = now
      if positionWasReadBack, let geometry = borderGeometries[windowID] {
        notePositionBeforeWriteLocked(windowID, movedTo: point)
        borderGeometries[windowID] = (
          Rect(x: point.x, y: point.y, width: geometry.frame.width, height: geometry.frame.height),
          now
        )
      }
    }
  }

  func appendTraceLocked(_ event: String) {
    let uptime = ProcessInfo.processInfo.systemUptime
    let entry = String(format: "%.6f %@", uptime, event)
    // A ring: once full, the oldest entry is overwritten in place.
    if traceEntries.count < traceCapacity {
      traceEntries.append(entry)
    } else {
      traceEntries[traceStart] = entry
      traceStart = (traceStart + 1) % traceCapacity
    }
    // Delivered outside the coordinator's lock, which every caller here holds.
    if traceEventIsDiagnosticAnomaly(event), let handler = diagnosticAnomalyHandler {
      DispatchQueue.global(qos: .utility).async { handler(uptime, event) }
    }
  }
}

func traceEventIsDiagnosticAnomaly(_ event: String) -> Bool {
  [
    "command-focus-exhausted ",
    "focus-recovery ",
    "initial-repair ",
    "parking-repair ",
    "parking-unverified ",
    "slow ",
    "slow-lane ",
    "stale-completion ",
  ].contains { event.hasPrefix($0) }
}
