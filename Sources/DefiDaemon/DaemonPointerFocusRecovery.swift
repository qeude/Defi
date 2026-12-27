import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation

struct SubmittedFocusSlot {
  var requestID: NativeFocusRequestID?
  var timestamp: TimeInterval?
  var recoveryGeneration: UInt64?
  var nextRecoveryGeneration: UInt64 = 0

  mutating func record(_ requestID: NativeFocusRequestID?, timestamp: TimeInterval) {
    self.requestID = requestID
    self.timestamp = requestID == nil ? nil : timestamp
    recoveryGeneration = nil
  }

  mutating func clear() {
    requestID = nil
    timestamp = nil
    recoveryGeneration = nil
  }

  mutating func clearIfGeneration(_ generation: UInt64) {
    if recoveryGeneration == generation { clear() }
  }

  mutating func nextGeneration() -> UInt64 {
    nextRecoveryGeneration &+= 1
    return nextRecoveryGeneration
  }

  mutating func recordRecovery(
    _ requestID: NativeFocusRequestID?,
    timestamp: TimeInterval,
    generation: UInt64
  ) {
    self.requestID = requestID
    self.timestamp = requestID == nil ? nil : timestamp
    recoveryGeneration = requestID == nil ? nil : generation
  }
}

private enum FocusSlotKind: Sendable {
  case command, workspace, pointerRecovery
}

@NavigationActor
extension Daemon {
  func rebindFocusRequests(using replacements: [WindowID: WindowID]) {
    if let opened = openingFocus?.windowID, let replacement = replacements[opened] { openingFocus?.windowID = replacement }
    let recovery = focus.rebind(
      using: replacements,
      workspaceWritePending: submittedWorkspaceFocusSlot.requestID != nil
    )
    if let windowID = recovery.command { invalidateSubmittedCommandFocus(recoveringTo: windowID) }
    if let windowID = recovery.workspace { invalidateSubmittedWorkspaceFocus(recoveringTo: windowID) }
  }

  func rearmPointerFocusTransition() {
    focus.rearmPointer()
    lastRawPointerWindowID = nil
    hotKeys?.resetPointerWindowTransition()
  }

  func invalidateSubmittedCommandFocus(recoveringTo windowID: WindowID? = nil) {
    let timestamp = focus.submittedCommandFocus?.focusInputTimestamp
    focus.cancelSubmittedCommand()
    invalidateFocusSlot(.command, fallbackTimestamp: timestamp, recoveringTo: windowID)
  }

  func invalidateSubmittedWorkspaceFocus(recoveringTo windowID: WindowID? = nil) {
    let timestamp = focus.pendingWorkspaceFocus?.focusInputTimestamp
    focus.cancelSubmittedWorkspace()
    invalidateFocusSlot(.workspace, fallbackTimestamp: timestamp, recoveringTo: windowID)
  }

  func invalidatePointerFocusIntent(recoveringTo windowID: WindowID? = nil) {
    focus.invalidatePointer()
    cancelSubmittedPointerFocus(recoveringTo: windowID)
  }

  func cancelSubmittedPointerFocus(recoveringTo windowID: WindowID? = nil) {
    invalidateFocusSlot(.pointerRecovery, fallbackTimestamp: nil, recoveringTo: windowID)
    if let submittedPointerFocusRequestID {
      let timestamp = submittedPointerFocusTimestamp
      let cancelled = platform.cancelFocus(submittedPointerFocusRequestID, recoveringTo: windowID)
      if let recoveryWindowID = pointerFocusRecoveryTargetAfterCancellation(
        cancellationSucceeded: cancelled,
        logicalFocusWindowID: windowID
      ), let timestamp {
        recoverPointerFocus(to: recoveryWindowID, unlessUserInputAfter: timestamp)
      }
      self.submittedPointerFocusRequestID = nil
      self.submittedPointerFocusTimestamp = nil
    }
  }

  func recoverPointerFocus(to windowID: WindowID?, unlessUserInputAfter timestamp: TimeInterval) {
    guard let windowID else { return }
    startFocusRecovery(in: .pointerRecovery, to: windowID, unlessUserInputAfter: timestamp)
  }

  func pointerFocusIsReady(for windowID: WindowID) -> Bool {
    guard let targetMonitorID = state.monitorID(containing: windowID) else { return false }
    return focusMonitorIsReady(
      targetMonitorID: targetMonitorID,
      pendingFrameMonitorIDs: Set(platform.pendingFrameWindowIDs.compactMap { state.monitorID(containing: $0) })
    )
  }

  private func withFocusSlot<T>(_ kind: FocusSlotKind, _ body: (inout SubmittedFocusSlot) -> T) -> T {
    switch kind {
    case .command: body(&submittedCommandFocusSlot)
    case .workspace: body(&submittedWorkspaceFocusSlot)
    case .pointerRecovery: body(&submittedPointerFocusRecoverySlot)
    }
  }

  private func startFocusRecovery(
    in kind: FocusSlotKind,
    to windowID: WindowID,
    unlessUserInputAfter timestamp: TimeInterval
  ) {
    let generation = withFocusSlot(kind) { $0.nextGeneration() }
    let recoveryID = platform.focus(
      windowID,
      unlessUserInputAfter: timestamp,
      completion: { [weak self] _ in
        self?.withFocusSlot(kind) { $0.clearIfGeneration(generation) }
      }
    )
    withFocusSlot(kind) { $0.recordRecovery(recoveryID, timestamp: timestamp, generation: generation) }
  }

  private func invalidateFocusSlot(
    _ kind: FocusSlotKind,
    fallbackTimestamp: TimeInterval?,
    recoveringTo windowID: WindowID?
  ) {
    let slot = withFocusSlot(kind) { $0 }
    let timestamp = fallbackTimestamp ?? slot.timestamp
    guard let requestID = slot.requestID else {
      withFocusSlot(kind) { $0.clear() }
      return
    }
    let cancelled = platform.cancelFocus(requestID, recoveringTo: windowID)
    if !cancelled, let windowID, let timestamp {
      startFocusRecovery(in: kind, to: windowID, unlessUserInputAfter: timestamp)
    } else {
      withFocusSlot(kind) { $0.clear() }
    }
  }
}
