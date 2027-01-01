import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

struct QueuedFocusRequest: @unchecked Sendable {
  let generation: UInt64
  let request: AsyncFocusRequest
  let submittedAt: TimeInterval
  let completion: @Sendable (NativeFocusCompletion) -> Void
}

final class AXFocusWriter: @unchecked Sendable {
  var operations: AXFocusOperations

  init(operations: AXFocusOperations = AXFocusOperations()) {
    self.operations = operations
  }

  let queue = DispatchQueue(
    label: "com.qeude.defi.ax-focus",
    qos: .userInitiated
  )
  let lock = NSLock()
  var pending: QueuedFocusRequest?
  var explicitlyCancelledGenerations = Set<UInt64>()
  var explicitCancellationFallbacks:
    [UInt64: NativeFocusRecoveryFallback] = [:]
  var activeProcessID: pid_t?
  var activeGeneration: UInt64?
  var needsRecoveryActivation = false
  var carriedFocusRecovery: NativeFocusRecoveryRequest?
  var latestGeneration: UInt64 = 0
  var minimumRecoveryGeneration: UInt64 = 0
  var appliedRecoveryResetGeneration: UInt64 = 0
  var running = false
  var lastDurationMS = 0.0
  var fastPathCount = 0
  var cancelledCount = 0
  var retryCount = 0
  var lastMainDurationMS = 0.0
  var lastRaiseDurationMS = 0.0
  var lastActivationDurationMS = 0.0

  @discardableResult
  func submit(
    _ request: AsyncFocusRequest,
    completion: @escaping @Sendable (NativeFocusCompletion) -> Void
  ) -> NativeFocusRequestID {
    let submittedAt = operations.now()
    let (generation, replaced, shouldStart): (UInt64, QueuedFocusRequest?, Bool) = lock.withLock {
      let replaced = pending
      if replaced != nil { cancelledCount += 1 }
      latestGeneration &+= 1
      let generation = latestGeneration
      pending = QueuedFocusRequest(
        generation: generation, request: request, submittedAt: submittedAt, completion: completion)
      let start = !running
      if start { running = true }
      if let replaced {
        explicitlyCancelledGenerations.remove(replaced.generation)
        explicitCancellationFallbacks.removeValue(forKey: replaced.generation)
      }
      return (generation, replaced, start)
    }
    replaced?.completion(NativeFocusCompletion(result: .superseded, recoveryRequest: nil))
    if shouldStart { queue.async { [self] in drain() } }
    return NativeFocusRequestID(rawValue: generation)
  }

  /// Brings windows forward, the last on top, until a newer focus request or input that may ask for one: raised after it, an older
  /// window would take the keyboard back. On the focus queue, a raise under way ends before that request starts.
  func raise(_ elements: [AXUIElement], while inputGuard: FocusInputGuard) {
    let elements = AssumedThreadSafe(elements)
    raise({ elements.value.map { [$0] } }, while: inputGuard)
  }

  /// `groups` is read on the focus queue, once the requests before it ran. The last window of a group gives the
  /// keyboard back to the one that had it, so only a window the user clicks meanwhile leaves a group half raised.
  func raise(_ groups: @escaping @Sendable () -> [[AXUIElement]], while inputGuard: FocusInputGuard) {
    let generation = lock.withLock { latestGeneration }
    queue.async { [self] in
      for group in groups() {
        guard lock.withLock({ latestGeneration == generation }), inputGuard.isCurrent else { return }
        for element in group {
          guard !inputGuard.windowWasClicked else { return }
          operations.withTimeout(frameRefreshInterval, [element]) { _ = operations.raise(element) }
        }
      }
    }
  }

  @discardableResult
  func cancel(
    _ requestID: NativeFocusRequestID,
    recoveryFallback: NativeFocusRecoveryFallback? = nil
  ) -> Bool {
    lock.withLock {
      guard focusRequestCanBeCancelled(
        requestGeneration: requestID.rawValue, latestGeneration: latestGeneration,
        pendingGeneration: pending?.generation, activeGeneration: activeGeneration
      ) else { return false }
      explicitlyCancelledGenerations.insert(requestID.rawValue)
      if let recoveryFallback { explicitCancellationFallbacks[requestID.rawValue] = recoveryFallback }
      if pending?.generation == requestID.rawValue { cancelledCount += 1 }
      return true
    }
  }

  func invalidate() {
    let replaced: QueuedFocusRequest? = lock.withLock {
      let replaced = pending
      pending = nil
      latestGeneration &+= 1
      minimumRecoveryGeneration = latestGeneration
      if let replaced {
        explicitlyCancelledGenerations.remove(replaced.generation)
        explicitCancellationFallbacks.removeValue(forKey: replaced.generation)
        cancelledCount += 1
      }
      return replaced
    }
    replaced?.completion(NativeFocusCompletion(result: .superseded, recoveryRequest: nil))
  }

  var isBusy: Bool { lock.withLock { running || pending != nil } }

  func hasInFlightRequest(forDifferentProcess processID: pid_t) -> Bool {
    lock.withLock {
      activeProcessID.map { $0 != processID } == true
        || pending.map { $0.request.processID != processID } == true
    }
  }

  var performance: (
    durationMS: Double, fastPaths: Int, cancelled: Int, retries: Int,
    mainDurationMS: Double, raiseDurationMS: Double, activationDurationMS: Double
  ) {
    lock.withLock {
      (lastDurationMS, fastPathCount, cancelledCount, retryCount,
       lastMainDurationMS, lastRaiseDurationMS, lastActivationDurationMS)
    }
  }

}
