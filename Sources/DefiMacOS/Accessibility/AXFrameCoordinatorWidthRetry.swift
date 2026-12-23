import ApplicationServices
import DefiModel
import Foundation

/// Reads an app's answer to a narrower width: settled once narrower and still for a moment,
/// as an app can clamp after its write returned; refused once patience runs out.
struct WidthAnswer {
  static let stillness: TimeInterval = 0.1
  let refusedWidth: Double
  let deadline: TimeInterval
  private(set) var frame: Rect?
  private var narrowerSince: TimeInterval?

  init(refusedWidth: Double, deadline: TimeInterval) {
    self.refusedWidth = refusedWidth
    self.deadline = deadline
  }

  /// Returns true once `frame` is the answer. An unreadable frame says nothing.
  mutating func observe(_ next: Rect?, at now: TimeInterval) -> Bool {
    if let next {
      let unchanged = frame.map { abs($0.width - next.width) < 1 } ?? false
      frame = next
      if next.width >= refusedWidth - 0.5 {
        narrowerSince = nil
      } else if !unchanged || narrowerSince == nil {
        narrowerSince = now
      }
    }
    if let narrowerSince {
      // Still resizing at the deadline: a bounded wait for it to stop.
      return now - narrowerSince >= Self.stillness || now >= deadline + 0.25
    }
    return now >= deadline
  }
}

extension AXFrameCoordinator {
  /// One size write on the app's own queue, then reads until it answers. A newer layout
  /// write cancels it.
  func askWidth(
    _ width: Double, refusedWidth: Double, binding: BorderGeometryReadTarget, enhancedUIWasEnabled: Bool,
    completion: @escaping @Sendable (Rect?) -> Void
  ) {
    let generation = lock.withLock { latestGeneration }
    enqueueProcessWrite(for: binding.processID, qos: .userInteractive) { [self] in
      let applied: Bool? = messagingTimeoutAccess.withTimeout(0.05, elements: [binding.application, binding.element]) {
        guard let frame = accessibilityWriter.readFrame(binding.element), isCurrent(generation: generation)
        else { return nil }
        let point = CGPoint(x: frame.x, y: frame.y)
        let size = CGSize(width: width, height: frame.height)
        let write = AsyncPositionWrite(
          element: binding.element, application: binding.application, processID: binding.processID,
          fromPoint: point, point: point, fromSize: CGSize(width: frame.width, height: frame.height), size: size,
          positionChanged: false, sizeChanged: true, synchronousSizeWriteSucceeded: false,
          enhancedUIWasEnabled: enhancedUIWasEnabled, timeoutSeconds: 0.05, isParked: false,
          requiresVerifiedOffscreenWrite: false, binding: binding)
        recordInternalFrameWrite(
          Rect(x: frame.x, y: frame.y, width: width, height: frame.height), windowID: binding.windowID,
          positionChanged: false, sizeChanged: true, now: ProcessInfo.processInfo.systemUptime)
        return accessibilityWriter.applySize(
          write, size: size, shouldApply: { self.isCurrent(generation: generation) })
      }
      guard let applied else { return completion(nil) }
      // A write that timed out can still be applied: a slow app gets longer to answer.
      let patience = applied && !slowProcessIDs.contains(binding.processID) ? 0.25 : 1
      readWidthAnswer(
        WidthAnswer(refusedWidth: refusedWidth, deadline: ProcessInfo.processInfo.systemUptime + patience),
        binding: binding, completion: completion)
    }
  }

  private func readWidthAnswer(
    _ answer: WidthAnswer, binding: BorderGeometryReadTarget,
    completion: @escaping @Sendable (Rect?) -> Void
  ) {
    var answer = answer
    let frame = messagingTimeoutAccess.withTimeout(0.05, elements: [binding.application, binding.element]) {
      accessibilityWriter.readFrame(binding.element)
    }
    if answer.observe(frame, at: ProcessInfo.processInfo.systemUptime) {
      if let frame = answer.frame {
        // Later writes diff against this size.
        recordCompletedSize(
          CGSize(width: frame.width, height: frame.height), windowID: binding.windowID,
          incrementWriteCount: false, sizeWasReadBack: true)
      }
      return completion(answer.frame)
    }
    let next = answer
    // Between reads the queue is free for the app's other writes.
    enqueueProcessWrite(for: binding.processID, qos: .userInteractive, after: .now() + 0.03) { [self] in
      readWidthAnswer(next, binding: binding, completion: completion)
    }
  }
}
