import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog


extension AXFrameCoordinator {
  func drain() {
    while true {
      let lanes = FrameLanes()
      guard let frame: QueuedPositionFrame = lock.withLock({
        guard let frame = pending else { running = false; return nil }
        pending = nil
        let applicationCount = Set(frame.writes.values.map(\.processID)).count
        activeWindowIDs = Set(frame.writes.keys)
        activeWrites = frame.writes
        activeGeneration = frame.generation
        activeLanes = lanes
        activeFrameStagesVisibleBeforeParking = frame.stagesVisibleBeforeParking
        appendTraceLocked("start g=\(frame.generation) apps=\(applicationCount)")
        return frame
      }) else { return }

      let startedAt = ProcessInfo.processInfo.systemUptime
      let result = applyFrame(frame, skippedProcesses: [], lanes: lanes)
      let aborted = !isCurrent(generation: frame.generation)
      let elapsedMS = (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
      let (successfulWindowIDs, readbacks): (Set<WindowID>, [WindowID: WriteReadback]) = lock.withLock {
        completedWrites += result.applied
        skippedStaleWrites += result.stale
        lastFrameDurationMS = elapsedMS
        maximumFrameDurationMS = max(maximumFrameDurationMS, elapsedMS)
        if elapsedMS > slowFrameDurationMS { slowFrameCount += 1 }
        appendTraceLocked(
          "\(aborted ? "abort" : "complete") g=\(frame.generation) applied=\(result.applied) ms=\(String(format: "%.2f", elapsedMS))"
        )
        let successful = successfulFinalWritesByGeneration.removeValue(forKey: frame.generation) ?? []
        reportedSuccessfulWriteWindowIDsByGeneration[frame.generation] = nil
        let readbacks = writeReadbacksByGeneration.removeValue(forKey: frame.generation) ?? [:]
        if !aborted {
          for windowID in frame.writes.keys {
            latestWriteSucceededByWindowID[windowID] = successful.contains(windowID)
          }
        }
        activeWindowIDs.removeAll(keepingCapacity: true)
        activeWrites.removeAll(keepingCapacity: true)
        activeFrameStagesVisibleBeforeParking = false
        retireIdleProcessWriteQueuesLocked()
        return (successful, readbacks)
      }
      // Nobody consumes readbacks of a superseded frame or one without a completion.
      let acceptedObservations = aborted || frame.completion == nil
        ? [] : readAcceptedFrames(
          for: frame, successfulWindowIDs: successfulWindowIDs, readbacks: readbacks, lanes: lanes)
      let completedLatest = !aborted && isCurrent(generation: frame.generation)
      frame.completion?(
        FrameWriteCompletion(
          completedLatest: completedLatest,
          attemptedWindowIDs: Set(frame.writes.keys),
          successfulWindowIDs: successfulWindowIDs,
          acceptedObservations: completedLatest ? acceptedObservations : []
        )
      )
      writeSettledHandler?()
    }
  }

  /// A frame starts from where the last write really left each window, known only once its app's lane is free.
  func rebasedToCompletedFrame(_ write: AsyncPositionWrite, windowID: WindowID) -> AsyncPositionWrite {
    let (point, size) = lock.withLock { (completedPositions[windowID], completedSizes[windowID]) }
    var rebased = write
    if let point, accessibilityWriter.pointDistance(point, write.fromPoint) >= 0.5 { rebased.fromPoint = point }
    if let size, abs(size.width - write.fromSize.width) >= 0.5 || abs(size.height - write.fromSize.height) >= 0.5 {
      rebased.fromSize = size
    }
    return rebased
  }
}
