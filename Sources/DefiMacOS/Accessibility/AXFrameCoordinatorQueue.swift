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
      guard let frame: QueuedPositionFrame = lock.withLock({
        guard let queuedFrame = pending else { running = false; return nil }
        pending = nil
        let (frame, rebasedWindowCount) = rebaseFrameToCompletedPositionsLocked(queuedFrame)
        let applicationCount = Set(frame.writes.values.map(\.processID)).count
        activeWindowIDs = Set(frame.writes.keys)
        activeWrites = frame.writes
        activeFrameStagesVisibleBeforeParking = frame.stagesVisibleBeforeParking
        appendTraceLocked("start g=\(frame.generation) apps=\(applicationCount) rebased=\(rebasedWindowCount)")
        return frame
      }) else { return }

      let startedAt = ProcessInfo.processInfo.systemUptime
      let result = applyFrame(frame, skippedProcesses: [])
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
        ? [] : readAcceptedFrames(for: frame, successfulWindowIDs: successfulWindowIDs, readbacks: readbacks)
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

  func rebaseFrameToCompletedPositionsLocked(
    _ frame: QueuedPositionFrame
  ) -> (frame: QueuedPositionFrame, count: Int) {
    var writes = frame.writes
    var count = 0
    for (windowID, write) in frame.writes {
      let completedPoint = completedPositions[windowID]
      let completedSize = completedSizes[windowID]
      let rebasesPosition =
        completedPoint.map {
          accessibilityWriter.pointDistance($0, write.fromPoint) >= 0.5
        } ?? false
      let rebasesSize =
        completedSize.map {
          abs($0.width - write.fromSize.width) >= 0.5
            || abs($0.height - write.fromSize.height) >= 0.5
        } ?? false
      guard rebasesPosition || rebasesSize else { continue }
      var rebased = write
      rebased.fromPoint = completedPoint ?? write.fromPoint
      rebased.fromSize = completedSize ?? write.fromSize
      writes[windowID] = rebased
      count += 1
    }
    guard count > 0 else { return (frame, 0) }
    var rebasedFrame = frame
    rebasedFrame.writes = writes
    return (rebasedFrame, count)
  }
}
