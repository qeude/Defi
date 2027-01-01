import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

/// Newer input that makes a pending focus write obsolete.
public enum FocusCancellingInput: Sendable {
  case any
  /// Input that can ask for another window, as `UserInputTracker.Snapshot.latestSwitchInput` defines it.
  case switching
  /// A click, Command-Tab, a close, or a Defi command: the keys of a quit leave the request standing.
  case requests
}

struct FocusInputGuard: @unchecked Sendable {
  let tracker: UserInputTracker
  let maximumTimestamp: TimeInterval
  var cancelledBy = FocusCancellingInput.any

  var isCurrent: Bool {
    let latest = switch cancelledBy {
    case .any: tracker.latestEventTimestamp
    case .switching: tracker.snapshot.latestSwitchInput
    case .requests: tracker.latestRequestTimestamp
    }
    return guardedFocusIsCurrent(latestInputTimestamp: latest, maximumInputTimestamp: maximumTimestamp)
  }

  /// A window clicked since then, which took the keyboard itself.
  var windowWasClicked: Bool {
    guard let intent = tracker.snapshot.latestFocusIntent, intent.timestamp > maximumTimestamp,
      case .mouse(windowID: _?) = intent.source else { return false }
    return true
  }
}

struct AsyncFocusRequest: @unchecked Sendable {
  let element: AXUIElement
  let application: AXUIElement
  let processID: pid_t
  let selectsSpecificWindow: Bool
  let validatesSpecificWindowFocus: Bool
  let activatesApplication: Bool
  /// Shown windows of the target's app that parked ones cover, back to front: raised before the target takes the keyboard,
  /// since raising one afterwards hands it the keyboard for a moment.
  var buriedWindowElements: [AXUIElement] = []
  /// Pinned windows of the target's app that a strip window covers, read once the request runs; raised with the buried ones.
  var coveredPins: (@Sendable () -> [AXUIElement])? = nil
  let foregroundWindowElements: [AXUIElement]
  let inputGuard: FocusInputGuard?
  let recoveryRequest: NativeFocusRecoveryRequest?
  /// The display the target lands on, which bounds the wait for the app's windows to come forward.
  var targetDisplay: Rect? = nil
}

public struct NativeFocusRequestID: Equatable, Sendable {
  let rawValue: UInt64
}

func focusRequestCanBeCancelled(
  requestGeneration: UInt64,
  latestGeneration: UInt64,
  pendingGeneration: UInt64?,
  activeGeneration: UInt64?
) -> Bool {
  requestGeneration == latestGeneration
    && (pendingGeneration == requestGeneration
      || activeGeneration == requestGeneration)
}

struct NativeFocusRecoveryFallback: Equatable, Sendable {
  let windowID: WindowID?
  let processID: pid_t?
}

struct NativeFocusRecoveryRequest: Equatable, Sendable {
  let timestamp: TimeInterval
  let excludingWindowID: WindowID
  let excludingProcessID: pid_t
  let fallback: NativeFocusRecoveryFallback?
  let fallbackOnlyIfNoNewerInput: Bool
  /// False when the caller keeps its requested selection after a failed write, so
  /// native focus must not return to the fallback without newer input (issue #210).
  let restoresFallbackOnFailure: Bool

  init(
    timestamp: TimeInterval,
    excludingWindowID: WindowID,
    excludingProcessID: pid_t,
    fallback: NativeFocusRecoveryFallback?,
    fallbackOnlyIfNoNewerInput: Bool = false,
    restoresFallbackOnFailure: Bool = true
  ) {
    self.timestamp = timestamp
    self.excludingWindowID = excludingWindowID
    self.excludingProcessID = excludingProcessID
    self.fallback = fallback
    self.fallbackOnlyIfNoNewerInput = fallbackOnlyIfNoNewerInput
    self.restoresFallbackOnFailure = restoresFallbackOnFailure
  }
}

func nativeFocusRecoveryFallbackTarget(
  _ request: NativeFocusRecoveryRequest,
  latestEventTimestamp: TimeInterval
) -> UserInputTracker.FocusRecoveryTarget? {
  guard request.fallbackOnlyIfNoNewerInput,
    let fallback = request.fallback,
    latestEventTimestamp <= request.timestamp
  else {
    return nil
  }
  return UserInputTracker.FocusRecoveryTarget(
    timestamp: request.timestamp,
    windowID: fallback.windowID,
    processID: fallback.processID
  )
}

/// Where one focus write spent its time.
struct NativeFocusTiming: Equatable, Sendable {
  let submittedAt: TimeInterval
  let startedAt: TimeInterval
  /// Accessibility calls answered by the application: reading its focus, selecting and raising its window.
  var selectionMS = 0.0
  var activationMS = 0.0
  /// Waiting for the application's window to come to the front after its activation.
  var frontmostWaitMS = 0.0
  /// Raising floating windows, often of other applications, back above the target.
  var floatingRaiseMS = 0.0
  /// When the application accepted the window's last move, which the request waits for.
  var frameAcceptedAt: TimeInterval? = nil
}

struct NativeFocusCompletion: Equatable, Sendable {
  let result: NativeFocusResult
  let recoveryRequest: NativeFocusRecoveryRequest?
  /// Nil when the write never ran to its end.
  var timing: NativeFocusTiming? = nil
}

struct ForegroundRaiseOutcome: Equatable {
  let succeeded: Bool
  let retried: Bool
  let cancelled: Bool
}

func performForegroundRaise(
  retries: Bool = true,
  isCurrent: () -> Bool,
  attempt: (Float) -> AXError
) -> ForegroundRaiseOutcome {
  guard isCurrent() else {
    return ForegroundRaiseOutcome(
      succeeded: false,
      retried: false,
      cancelled: true
    )
  }
  let initialResult = attempt(frameRefreshInterval)
  guard isCurrent() else {
    return ForegroundRaiseOutcome(
      succeeded: false,
      retried: false,
      cancelled: true
    )
  }
  guard initialResult != .success, retries else {
    return ForegroundRaiseOutcome(
      succeeded: initialResult == .success,
      retried: false,
      cancelled: false
    )
  }
  let retryResult = attempt(accessibilityReadTimeoutSeconds)
  return ForegroundRaiseOutcome(
    succeeded: retryResult == .success,
    retried: true,
    cancelled: !isCurrent()
  )
}

struct NativeFocusRecoveryTransfer: Equatable, Sendable {
  let carried: NativeFocusRecoveryRequest?
  let recovery: NativeFocusRecoveryRequest?
}

func transferredNativeFocusRecovery(
  carried: NativeFocusRecoveryRequest?,
  request: NativeFocusRecoveryRequest?,
  result: NativeFocusResult,
  generationCurrent: Bool
) -> NativeFocusRecoveryTransfer {
  switch result {
  case .supersededAfterMutation, .cancelledAfterMutation:
    return NativeFocusRecoveryTransfer(
      carried: carried ?? request,
      recovery: nil
    )
  case .cancelledAfterInputMutation:
    guard generationCurrent else {
      return NativeFocusRecoveryTransfer(carried: carried, recovery: nil)
    }
    return NativeFocusRecoveryTransfer(
      carried: nil,
      recovery: carried ?? request
    )
  case .frameSuperseded, .superseded, .cancelled, .failed,
    .failedAfterMutation:
    guard generationCurrent else {
      return NativeFocusRecoveryTransfer(carried: carried, recovery: nil)
    }
    return NativeFocusRecoveryTransfer(
      carried: nil,
      recovery: result == .failedAfterMutation
        ? carried ?? request
        : carried
    )
  case .completed, .completedWithoutMutation:
    guard generationCurrent else {
      return NativeFocusRecoveryTransfer(carried: carried, recovery: nil)
    }
    return NativeFocusRecoveryTransfer(carried: nil, recovery: nil)
  }
}

func resolvedNativeFocusResult(
  mutationApplied: Bool,
  generationCurrent: Bool,
  inputCurrent: Bool,
  cancelled: Bool,
  focusSucceeded: Bool
) -> NativeFocusResult {
  if mutationApplied && generationCurrent && !inputCurrent {
    return .cancelledAfterInputMutation
  }
  if mutationApplied && !generationCurrent {
    return .supersededAfterMutation
  }
  if mutationApplied && (cancelled || !generationCurrent || !inputCurrent) {
    return .cancelledAfterMutation
  }
  if !generationCurrent {
    return .superseded
  }
  if !cancelled && generationCurrent && inputCurrent {
    if focusSucceeded {
      return mutationApplied ? .completed : .completedWithoutMutation
    }
    return mutationApplied ? .failedAfterMutation : .failed
  }
  return .cancelled
}

func nativeFocusRecoveryRequestForCompletion(
  _ request: NativeFocusRecoveryRequest?,
  result: NativeFocusResult,
  explicitFallback: NativeFocusRecoveryFallback?
) -> NativeFocusRecoveryRequest? {
  guard let request else { return nil }
  let fallback = explicitFallback ?? request.fallback
  return NativeFocusRecoveryRequest(
    timestamp: request.timestamp,
    excludingWindowID: request.excludingWindowID,
    excludingProcessID: request.excludingProcessID,
    fallback: fallback,
    fallbackOnlyIfNoNewerInput:
      request.fallbackOnlyIfNoNewerInput
      || explicitFallback != nil
      || (result == .failedAfterMutation && request.restoresFallbackOnFailure),
    restoresFallbackOnFailure: request.restoresFallbackOnFailure
  )
}

func focusMutationStateAfterActivation(
  priorMutationApplied: Bool,
  activationSucceeded: Bool
) -> Bool {
  priorMutationApplied || activationSucceeded
}

func specificWindowFocusWriteIsRequired(
  requested: Bool,
  validatesCurrentFocus: Bool,
  targetIsFocused: Bool
) -> Bool {
  (requested || validatesCurrentFocus) && !targetIsFocused
}
