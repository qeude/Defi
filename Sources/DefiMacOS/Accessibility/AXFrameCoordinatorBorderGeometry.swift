import ApplicationServices
import DefiModel
import Foundation

struct BorderGeometryReadTarget: Equatable, @unchecked Sendable {
  let windowID: WindowID
  let processID: pid_t
  let application: AXUIElement
  let element: AXUIElement
  let bindingRevision: UInt64

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.windowID == rhs.windowID && lhs.processID == rhs.processID
      && lhs.bindingRevision == rhs.bindingRevision
      && CFEqual(lhs.application, rhs.application) && CFEqual(lhs.element, rhs.element)
  }
}

struct BorderGeometryReadTicket: Equatable, Sendable {
  let target: BorderGeometryReadTarget
  let generation: UInt64
}

struct BorderGeometryObservation: Equatable, Sendable {
  let ticket: BorderGeometryReadTicket
  let sampledAt: TimeInterval
  let frame: Rect
  var windowID: WindowID { ticket.target.windowID }
}

struct BorderGeometryReadLane {
  var pending: [WindowID: BorderGeometryReadTicket] = [:]
  var order: [WindowID] = []
  var scheduled = false

  mutating func enqueue(_ ticket: BorderGeometryReadTicket) {
    if pending[ticket.target.windowID] == nil { order.append(ticket.target.windowID) }
    pending[ticket.target.windowID] = ticket
  }

  mutating func take() -> BorderGeometryReadTicket? {
    guard !order.isEmpty else { return nil }
    return pending.removeValue(forKey: order.removeFirst())
  }

  mutating func retain(_ windowIDs: Set<WindowID>) {
    pending = pending.filter { windowIDs.contains($0.key) }
    order.removeAll { !windowIDs.contains($0) }
  }
}

extension AXFrameCoordinator {
  func requestBorderGeometry(_ targets: [BorderGeometryReadTarget]) {
    let starts: [(pid_t, ProcessWriteQueueReservation)] = lock.withLock {
      var starts: [(pid_t, ProcessWriteQueueReservation)] = []
      for target in targets {
        var lane = borderReadLanes[target.processID] ?? BorderGeometryReadLane()
        lane.enqueue(BorderGeometryReadTicket(target: target, generation: latestGeneration))
        if !lane.scheduled {
          lane.scheduled = true
          borderGeometryReadGroup.enter()
          starts.append((target.processID, reserveProcessWriteQueueLocked(for: target.processID)))
        }
        borderReadLanes[target.processID] = lane
      }
      return starts
    }
    for (processID, reservation) in starts {
      enqueueBorderGeometryRead(processID: processID, reservation: reservation)
    }
  }

  private func enqueueBorderGeometryRead(
    processID: pid_t, reservation: ProcessWriteQueueReservation
  ) {
    reservation.queue.async { [self, reservation] in
      defer { reservation.release(); borderGeometryReadGroup.leave() }
      let ticket = lock.withLock { borderReadLanes[processID]?.take() }
      var observation: BorderGeometryObservation?
      if let ticket, isCurrent(generation: ticket.generation),
        borderBindingIsCurrent(ticket.target) {
        let sampledAt = ProcessInfo.processInfo.systemUptime
        let frame = borderNativeFrameReader(ticket.target.windowID).flatMap(validatedWindowFrame)
          ?? AXMessagingTimeoutAccess.shared.withTimeout(
            minimumFrameReadbackTimeout,
            elements: [ticket.target.element]
          ) { accessibilityWriter.readFrame(ticket.target.element) }
        if let frame, borderBindingIsCurrent(ticket.target) {
          observation = BorderGeometryObservation(ticket: ticket, sampledAt: sampledAt, frame: frame)
        }
      }
      let (needsDelivery, successor): (Bool, ProcessWriteQueueReservation?) = lock.withLock {
        var needsDelivery = false
        if let observation, observation.ticket.generation == latestGeneration,
          observation.sampledAt >= max(
            borderObservationMailbox[observation.windowID]?.sampledAt ?? -.infinity,
            borderReadFreshness[observation.windowID]?.sampledAt ?? -.infinity) {
          borderObservationMailbox[observation.windowID] = observation
          borderReadFreshness[observation.windowID] = (observation.ticket, observation.sampledAt)
          if !borderObservationDeliveryScheduled {
            borderObservationDeliveryScheduled = true
            needsDelivery = true
          }
        }
        var successor: ProcessWriteQueueReservation?
        if borderReadLanes[processID]?.pending.isEmpty == false {
          borderGeometryReadGroup.enter()
          successor = reserveProcessWriteQueueLocked(for: processID)
        } else {
          borderReadLanes[processID] = nil
        }
        return (needsDelivery, successor)
      }
      if needsDelivery { scheduleBorderObservationDelivery() }
      if let successor { enqueueBorderGeometryRead(processID: processID, reservation: successor) }
    }
  }

  private func scheduleBorderObservationDelivery() {
    borderObservationScheduler { [self] in
      let observations = takeBorderGeometryObservations()
      if !observations.isEmpty { borderObservationHandler?(observations) }
    }
  }

  private func takeBorderGeometryObservations() -> [BorderGeometryObservation] {
    lock.withLock {
      let observations = Array(borderObservationMailbox.values)
      borderObservationMailbox.removeAll(keepingCapacity: true)
      borderObservationDeliveryScheduled = false
      return observations
    }
  }

  func forgetBorderGeometry(for windowIDs: Set<WindowID>) {
    guard !windowIDs.isEmpty else { return }
    lock.withLock {
      for processID in Array(borderReadLanes.keys) {
        let retained = Set(borderReadLanes[processID]?.pending.keys.map { $0 } ?? [])
          .subtracting(windowIDs)
        borderReadLanes[processID]?.retain(retained)
      }
      for windowID in windowIDs {
        borderObservationMailbox[windowID] = nil
        borderReadFreshness[windowID] = nil
        borderGeometries[windowID] = nil
        borderGeometryWrittenAt[windowID] = nil
        positionsBeforeWrite[windowID] = nil
        completedPositions[windowID] = nil
        unconfirmedPositions[windowID] = nil
        completedSizes[windowID] = nil
      }
    }
  }

  func observationIsCurrentLocked(_ observation: BorderGeometryObservation) -> Bool {
    let pending = borderReadFreshness[observation.windowID]
    let pendingSampledAt = pending?.ticket == observation.ticket ? pending?.sampledAt : nil
    return observation.ticket.generation == latestGeneration
      && observation.sampledAt >= max(
        max(borderGeometries[observation.windowID]?.sampledAt ?? -.infinity,
          borderGeometryWrittenAt[observation.windowID] ?? -.infinity),
        pendingSampledAt ?? -.infinity)
  }

  /// WindowServer can report a slow app's previous position for a few frames
  /// after its AX write returns; such a sample must not replace the written point.
  func observationContradictsRecentWriteLocked(
    _ frame: Rect, windowID: WindowID, sampledAt: TimeInterval, within seconds: TimeInterval = borderWriteFreshnessWindow
  ) -> Bool {
    guard let writtenAt = borderGeometryWrittenAt[windowID], sampledAt - writtenAt < seconds,
      let point = completedPositions[windowID]
    else { return false }
    func isAway(from place: CGPoint) -> Bool { abs(frame.x - place.x) >= 1 || abs(frame.y - place.y) >= 1 }
    let observedAt = borderGeometries[windowID]?.sampledAt ?? -.infinity
    // Read-back writes store geometry at writtenAt: only the place they moved the window from is
    // lag, any other is a real move.
    if observedAt == writtenAt {
      return positionsBeforeWrite[windowID].map { !isAway(from: $0) && isAway(from: point) } ?? false
    }
    return observedAt < writtenAt && isAway(from: point)
  }

  func notePositionBeforeWriteLocked(_ windowID: WindowID, movedTo point: CGPoint) {
    guard let frame = borderGeometries[windowID]?.frame,
      abs(frame.x - point.x) >= 1 || abs(frame.y - point.y) >= 1 else { return }
    positionsBeforeWrite[windowID] = CGPoint(x: frame.x, y: frame.y)
  }

  func acceptBorderObservationLocked(_ observation: BorderGeometryObservation,
    completingWrite: Bool = false) -> Bool {
    guard observationIsCurrentLocked(observation),
      completingWrite || !observationContradictsRecentWriteLocked(
        observation.frame, windowID: observation.windowID, sampledAt: observation.sampledAt)
    else { return false }
    let windowID = observation.windowID
    if completingWrite { notePositionBeforeWriteLocked(windowID, movedTo: CGPoint(x: observation.frame.x, y: observation.frame.y)) }
    borderGeometries[windowID] = (observation.frame, observation.sampledAt)
    if completingWrite {
      completedPositions[windowID] = CGPoint(x: observation.frame.x, y: observation.frame.y)
      completedSizes[windowID] = CGSize(width: observation.frame.width, height: observation.frame.height)
      borderGeometryWrittenAt[windowID] = observation.sampledAt
    }
    return true
  }
}
