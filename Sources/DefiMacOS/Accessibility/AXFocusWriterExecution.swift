import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog


extension AXFocusWriter {
  func drain() {
    while true {
      guard let queued: QueuedFocusRequest = lock.withLock({
        guard let queued = pending else { running = false; return nil }
        pending = nil
        activeProcessID = queued.request.processID
        activeGeneration = queued.generation
        return queued
      }) else { return }

      let startedAt = operations.now()
      let request = queued.request
      guard isCurrent(queued) else {
        let generationCurrent = isCurrent(queued.generation)
        lock.withLock { activeProcessID = nil; activeGeneration = nil; cancelledCount += 1 }
        complete(queued, result: generationCurrent ? .cancelled : .superseded, generationCurrent: generationCurrent)
        continue
      }
      var usedFastPath = false
      var cancelled = false
      var retried = false
      var mainDurationMS = 0.0
      var raiseDurationMS = 0.0
      var activationDurationMS = 0.0
      var focusReadDurationMS = 0.0
      var frontmostWaitMS = 0.0
      var floatingRaiseMS = 0.0
      func readTargetIsFocused() -> Bool {
        let readStartedAt = operations.now()
        defer { focusReadDurationMS += (operations.now() - readStartedAt) * 1_000 }
        return operations.targetIsFocused(request.element, request.application)
      }
      var focusMutationApplied = false
      var windowSelectionSucceeded = false
      var selectsSpecificWindow = request.selectsSpecificWindow
      if selectsSpecificWindow || request.validatesSpecificWindowFocus {
        selectsSpecificWindow = specificWindowFocusWriteIsRequired(
          requested: selectsSpecificWindow,
          validatesCurrentFocus: request.validatesSpecificWindowFocus,
          targetIsFocused: readTargetIsFocused()
        )
      }
      // A covered pin shows through at once, so it is raised even when the target already has the keyboard.
      let pins = request.coveredPins?() ?? []
      let buried = (!request.buriedWindowElements.isEmpty
        && (!operations.applicationIsActive(request.processID) || !readTargetIsFocused())
        ? request.buriedWindowElements : []) + pins
      let raisesBuried = !buried.isEmpty
      if raisesBuried {
        selectsSpecificWindow = true
        let buriedStart = operations.now()
        defer { raiseDurationMS += (operations.now() - buriedStart) * 1_000 }
        for element in buried where isCurrent(queued) && inputGuardIsCurrent(request) {
          operations.withTimeout(frameRefreshInterval, [element]) {
            // One that timed out may still happen.
            if [.success, .cannotComplete].contains(operations.raise(element)) { focusMutationApplied = true }
          }
        }
      }
      if selectsSpecificWindow {
        func attemptSelection() -> (main: AXError, raise: AXError) {
          guard isCurrent(queued) else { cancelled = true; return (.cannotComplete, .cannotComplete) }
          let mainStart = operations.now()
          let main = operations.setMain(request.element)
          if main == .success { focusMutationApplied = true; windowSelectionSucceeded = true }
          mainDurationMS += (operations.now() - mainStart) * 1_000
          if !isCurrent(queued) { cancelled = true; return (main, .cannotComplete) }
          guard main != .success else { return (main, .cannotComplete) }
          let raiseStart = operations.now()
          let raise = operations.raise(request.element)
          if raise == .success { focusMutationApplied = true; windowSelectionSucceeded = true }
          raiseDurationMS += (operations.now() - raiseStart) * 1_000
          if !isCurrent(queued) { cancelled = true }
          return (main, raise)
        }
        operations.withTimeout(frameRefreshInterval, [request.application, request.element]) {
          let first = attemptSelection()
          if !cancelled, first.main != .success, first.raise != .success {
            retried = true
            operations.withTimeout(accessibilityReadTimeoutSeconds, [request.application, request.element]) {
              _ = attemptSelection()
            }
            cancelled = !isCurrent(queued)
          }
        }
      } else {
        usedFastPath = true
        windowSelectionSucceeded = true
      }
      var activationAttempted = false
      var activationSucceeded = true
      let activationRequired =
        cancelled || !isCurrent(queued)
        ? nil
        : activationRequirement(
          requested: request.activatesApplication
            || !operations.applicationIsActive(request.processID),
          generation: queued.generation
        )
      if activationRequired == true, isCurrent(queued) {
        activationAttempted = true
        activationSucceeded = false
        let activationStartedAt = operations.now()
        let activate = operations.prepareActivation()
        if isCurrent(queued) {
          let activationResult = activate(request.application)
          if activationResult == .success {
            activationSucceeded = true
          } else if isCurrent(queued) {
            activationSucceeded =
              operations.activateApplication(request.processID)
          }
        } else {
          cancelled = true
        }
        focusMutationApplied = focusMutationStateAfterActivation(
          priorMutationApplied: focusMutationApplied,
          activationSucceeded: activationSucceeded
        )
        activationDurationMS =
          (operations.now() - activationStartedAt) * 1_000
      } else if activationRequired == nil || !isCurrent(queued) {
        if activationRequired == true { markRecoveryActivationNeeded() }
        cancelled = true
      }
      if !cancelled,
        windowSelectionSucceeded,
        activationSucceeded,
        isCurrent(queued),
        inputGuardIsCurrent(request)
      {
        var foreground = request.foregroundWindowElements
        // Activation may also bring back the buried window raised above.
        let verifySelection = activationAttempted && (request.selectsSpecificWindow || raisesBuried)
        if verifySelection || activationAttempted && !foreground.isEmpty {
          // Activation may bring a sibling forward elsewhere. Only floating windows need local ordering.
          let display = foreground.isEmpty ? nil : request.targetDisplay
          let waitStartedAt = operations.now()
          operations.awaitFrontmostProcess(request.processID, display) {
            isCurrent(queued) && inputGuardIsCurrent(request)
          }
          frontmostWaitMS = (operations.now() - waitStartedAt) * 1_000
        }
        // Activation can restore the app's previous window even after AXMain succeeds.
        if verifySelection, isCurrent(queued),
          !readTargetIsFocused()
        {
          foreground.insert(request.element, at: 0)
        }
        for element in foreground {
          guard isCurrent(queued), inputGuardIsCurrent(request) else {
            cancelled = true
            break
          }
          let raiseStartedAt = operations.now()
          let isTarget = CFEqual(element, request.element)
          let outcome = performForegroundRaise(
            // A raise that timed out still happens once the app answers, so a busy floating app is asked once.
            retries: isTarget,
            isCurrent: {
              isCurrent(queued) && inputGuardIsCurrent(request)
            },
            attempt: { timeout in
              var result = AXError.cannotComplete
              operations.withTimeout(timeout, [element]) {
                guard isCurrent(queued) else {
                  cancelled = true
                  return
                }
                result = operations.raise(element)
              }
              return result
            }
          )
          let elapsedMS = (operations.now() - raiseStartedAt) * 1_000
          raiseDurationMS += elapsedMS
          retried = retried || outcome.retried
          if isTarget {
            windowSelectionSucceeded = outcome.succeeded
          } else {
            floatingRaiseMS += elapsedMS
          }
          if outcome.cancelled {
            cancelled = true
            break
          }
        }
      }
      if activationAttempted, !isCurrent(queued) {
        markRecoveryActivationNeeded()
        cancelled = true
      }
      let durationMS = (operations.now() - startedAt) * 1_000
      lock.withLock {
        lastDurationMS = durationMS
        if usedFastPath { fastPathCount += 1 }
        if cancelled { cancelledCount += 1 }
        if retried { retryCount += 1 }
        lastMainDurationMS = mainDurationMS
        lastRaiseDurationMS = raiseDurationMS
        lastActivationDurationMS = activationDurationMS
        activeProcessID = nil
        activeGeneration = nil
      }
      let generationCurrent = isCurrent(queued.generation)
      let inputCurrent = inputGuardIsCurrent(request) && !isExplicitlyCancelled(queued.generation)
      let result = resolvedNativeFocusResult(
        mutationApplied: focusMutationApplied, generationCurrent: generationCurrent,
        inputCurrent: inputCurrent, cancelled: cancelled,
        focusSucceeded: windowSelectionSucceeded && activationSucceeded
      )
      complete(queued, result: result, generationCurrent: generationCurrent, timing: NativeFocusTiming(
        submittedAt: queued.submittedAt, startedAt: startedAt,
        selectionMS: focusReadDurationMS + mainDurationMS + raiseDurationMS - floatingRaiseMS,
        activationMS: activationDurationMS, frontmostWaitMS: frontmostWaitMS,
        floatingRaiseMS: floatingRaiseMS))
    }
  }

  private func complete(
    _ queued: QueuedFocusRequest,
    result: NativeFocusResult,
    generationCurrent: Bool,
    timing: NativeFocusTiming? = nil
  ) {
    let (explicitCancellationFallback, recoveryResetGeneration) = lock.withLock {
      explicitlyCancelledGenerations.remove(queued.generation)
      return (explicitCancellationFallbacks.removeValue(forKey: queued.generation), minimumRecoveryGeneration)
    }
    if appliedRecoveryResetGeneration < recoveryResetGeneration {
      carriedFocusRecovery = nil
      appliedRecoveryResetGeneration = recoveryResetGeneration
    }
    if queued.generation < recoveryResetGeneration {
      carriedFocusRecovery = nil
      queued.completion(NativeFocusCompletion(result: result, recoveryRequest: nil))
      return
    }
    let recoveryRequest = nativeFocusRecoveryRequestForCompletion(
      queued.request.recoveryRequest, result: result, explicitFallback: explicitCancellationFallback
    )
    let recoveryTransfer = transferredNativeFocusRecovery(
      carried: carriedFocusRecovery, request: recoveryRequest,
      result: result, generationCurrent: generationCurrent
    )
    carriedFocusRecovery = recoveryTransfer.carried
    queued.completion(NativeFocusCompletion(
      result: result, recoveryRequest: recoveryTransfer.recovery, timing: timing))
  }

  private func isCurrent(_ generation: UInt64) -> Bool {
    lock.withLock { latestGeneration == generation }
  }

  private func isCurrent(_ queued: QueuedFocusRequest) -> Bool {
    lock.withLock { !explicitlyCancelledGenerations.contains(queued.generation) && latestGeneration == queued.generation }
      && inputGuardIsCurrent(queued.request)
  }

  private func isExplicitlyCancelled(_ generation: UInt64) -> Bool {
    lock.withLock { explicitlyCancelledGenerations.contains(generation) }
  }

  private func inputGuardIsCurrent(_ request: AsyncFocusRequest) -> Bool {
    request.inputGuard?.isCurrent ?? true
  }

  private func activationRequirement(requested: Bool, generation: UInt64) -> Bool? {
    lock.withLock {
      guard latestGeneration == generation else { return nil }
      let required = requested || needsRecoveryActivation
      needsRecoveryActivation = false
      return required
    }
  }

  private func markRecoveryActivationNeeded() {
    lock.withLock { needsRecoveryActivation = true }
  }

}
