import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

extension MacOSPlatform {

  public func invalidateFocusStateForDisplayChange() {
    focusRecoveryIntentGeneration &+= 1
    focusWriter.invalidate()
    focusRecoveryResolver.invalidate()
    submittedFocusRecoveryRequestID = nil
    submittedFocusRecoveryTimestamp = nil
    submittedFocusRecoveryGeneration = nil
    let now = ProcessInfo.processInfo.systemUptime
    snapshotEngine.withLockedStorage {
      $0.internalFocusSuppressions = $0.internalFocusSuppressions.filter { $0.value.deadline >= now }
    }
  }

  public func invalidateFocusRecovery() {
    invalidateFocusRecovery(recoveringTo: nil)
  }

  /// A newer focus-bearing command owns native focus: recovery from an older request
  /// must not re-activate the app being navigated away from during the motion.
  public func supersedeFocusRecovery() {
    invalidateFocusRecovery(recoveringTo: nil, preservingCompletedSuppressions: true)
  }

  public func invalidateFocusRecovery(recoveringTo windowID: WindowID?) {
    invalidateFocusRecovery(
      recoveringTo: windowID,
      preservingCompletedSuppressions: false
    )
  }

  private func invalidateFocusRecovery(
    recoveringTo windowID: WindowID?,
    preservingCompletedSuppressions: Bool
  ) {
    focusRecoveryIntentGeneration &+= 1
    focusRecoveryResolver.invalidate()
    let now = ProcessInfo.processInfo.systemUptime
    snapshotEngine.withLockedStorage {
      $0.internalFocusSuppressions = focusSuppressionsAfterRecoveryInvalidation(
        $0.internalFocusSuppressions,
        now: now,
        preservingCompleted: preservingCompletedSuppressions
      )
    }
    let fallback = windowID.flatMap { fallbackWindowID in
      processIDs[fallbackWindowID].map {
        NativeFocusRecoveryFallback(
          windowID: fallbackWindowID,
          processID: $0
        )
      }
    }
    if let requestID = submittedFocusRecoveryRequestID {
      _ = focusWriter.cancel(requestID)
      if let fallback,
        let timestamp = submittedFocusRecoveryTimestamp
      {
        submitFocusRecoveryFallback(
          fallback,
          timestamp: max(
            timestamp,
            userInputTracker.latestEventTimestamp
          )
        )
        return
      }
    }
    submittedFocusRecoveryRequestID = nil
    submittedFocusRecoveryTimestamp = nil
    submittedFocusRecoveryGeneration = nil
  }

  public func isWindowNativelyFocused(_ windowID: WindowID) -> Bool {
    guard let processID = processIDs[windowID] else { return false }
    return !nativeFocusEventPending && lastNativeFocusedWindowID == windowID
      && frontmostProcessID == processID
  }

  @discardableResult
  public func focus(
    _ windowID: WindowID,
    unlessUserInputAfter maximumUserInputTimestamp: TimeInterval? = nil,
    cancelledBy: FocusCancellingInput = .any,
    focusRecoveryFallbackWindowID: WindowID? = nil,
    cursorWarpUnlessPointerMovedAfter cursorWarpInputTimestamp: TimeInterval? = nil,
    cursorWarpPrefersTargetFrame: Bool = false,
    cursorWarpIsCurrent: (@NavigationActor @Sendable () -> Bool)? = nil,
    restoresPreviousFocusOnFailure: Bool = true,
    completion: (@NavigationActor @Sendable (NativeFocusResult) -> Void)? = nil
  ) -> NativeFocusRequestID? {
    if let simulatedBackend {
      if let maximumUserInputTimestamp,
        !FocusInputGuard(tracker: userInputTracker, maximumTimestamp: maximumUserInputTimestamp,
          cancelledBy: cancelledBy).isCurrent
      {
        completion?(.superseded)
        return nil
      }
      return simulatedBackend.focusWindow(windowID) { [weak self] result in
        self?.warpCursorAfterFocus(
          windowID, result: result, requestedTimestamp: cursorWarpInputTimestamp,
          prefersTargetFrame: cursorWarpPrefersTargetFrame, isCurrent: cursorWarpIsCurrent)
        completion?(result)
      }
    }
    let activatesNativeFullscreen = nativeFullscreenActivationWindowID == windowID
    if activatesNativeFullscreen { nativeFullscreenActivationWindowID = nil }
    // Restored by a restart while its Space was hidden, the window has no element yet:
    // activating its app opens that Space when it is the app's only window.
    if activatesNativeFullscreen, elements[windowID] == nil,
      let processID = snapshotEngine.nativeFullscreenProcessIDsByWindowID[windowID]
    {
      let activated = NSRunningApplication(processIdentifier: processID)?.activate() == true
      completion?(activated ? .completed : .failed)
      return nil
    }
    // HTML5 element fullscreen (such as Safari's WKFullScreenWindow) keeps the host window on the
    // desktop Space while the video lives in a fullscreen companion window on another Space.
    // Probe and raise any AXFullScreen companion off the navigation actor; when none is exposed
    // (Safari WebKit), leave the desktop host alone so it does not cover the placeholder.
    let targetCompanionIDs = Set(
      snapshotEngine.companionFullscreenHostByCompanionID.compactMap {
        $0.value == windowID ? $0.key : nil
      }
    )
    if activatesNativeFullscreen,
      !targetCompanionIDs.isEmpty,
      let processID = processIDs[windowID] ?? snapshotEngine.nativeFullscreenProcessIDsByWindowID[windowID],
      hasFullscreenCompanion(processID: processID, companionIDs: targetCompanionIDs)
    {
      invalidateFocusRecovery(recoveringTo: nil, preservingCompletedSuppressions: true)
      activateFullscreenCompanionAsync(
        processID: processID,
        windowID: windowID,
        companionIDs: targetCompanionIDs,
        intentGeneration: focusRecoveryIntentGeneration,
        unlessUserInputAfter: maximumUserInputTimestamp,
        completion: completion
      )
      return nil
    }
    guard activatesNativeFullscreen || !nativeFullscreenWindowIDs.contains(windowID) else {
      enqueuePresentation { $0.nativeFullscreenPlaceholderManager.focus(windowID) }
      completion?(.completedWithoutMutation)
      return nil
    }
    // A direct focus request is the new source of truth. Any asynchronous
    // recovery started by an older request must not be allowed to submit a
    // focus write after this one.
    invalidateFocusRecovery(
      recoveringTo: nil,
      preservingCompletedSuppressions: true
    )
    return submitFocus(
      windowID,
      unlessUserInputAfter: maximumUserInputTimestamp,
      cancelledBy: cancelledBy,
      suppressesNativeFocusEvent: true,
      focusRecoveryFallbackWindowID: focusRecoveryFallbackWindowID,
      cursorWarpUnlessPointerMovedAfter: cursorWarpInputTimestamp,
      cursorWarpPrefersTargetFrame: cursorWarpPrefersTargetFrame,
      cursorWarpIsCurrent: cursorWarpIsCurrent,
      restoresFallbackOnFailure: restoresPreviousFocusOnFailure,
      completion: completion
    )
  }

  private func warpCursorAfterFocus(
    _ windowID: WindowID,
    result: NativeFocusResult,
    requestedTimestamp: TimeInterval?,
    prefersTargetFrame: Bool,
    isCurrent: (@NavigationActor @Sendable () -> Bool)?
  ) {
    guard let timestamp = cursorWarpTimestampAfterNativeFocus(result: result, requestedTimestamp: requestedTimestamp),
      isCurrent?() ?? true
    else { return }
    warpCursor(to: windowID, unlessUserInputAfter: timestamp, preferringTargetFrame: prefersTargetFrame)
  }

  private func hasFullscreenCompanion(processID: pid_t, companionIDs: Set<WindowID>) -> Bool {
    guard let descriptions = cgWindowDescriptions(companionIDs.compactMap { CGWindowID(exactly: $0.rawValue) }) else {
      return false
    }
    return descriptions.contains { $0.cgWindowOwnerPID == processID }
  }

  /// Probes an HTML5 fullscreen companion window (such as WebKit's `WKFullScreenWindow`) off the
  /// navigation actor with bounded AX timeouts, then re-validates focus intent and user input on
  /// `@NavigationActor` before mutating native focus or presentation so stale completions never
  /// steal focus. When no `AXFullScreen` window is exposed (Safari WebKit), leaves the desktop
  /// host alone, keeps the placeholder card selected, and reports `.completedWithoutMutation`.
  private func activateFullscreenCompanionAsync(
    processID: pid_t,
    windowID: WindowID,
    companionIDs: Set<WindowID>,
    intentGeneration: UInt64,
    unlessUserInputAfter maximumUserInputTimestamp: TimeInterval?,
    completion: (@NavigationActor @Sendable (NativeFocusResult) -> Void)?
  ) {
    let windowIDProvider = self.windowIDProvider
    let userInputTracker = self.userInputTracker
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let appElement = AXUIElementCreateApplication(processID)
      var matched: AXUIElement?
      var rawWindows: CFTypeRef?
      let listRead = AXMessagingTimeoutAccess.shared.withTimeout(
        accessibilityReadTimeoutSeconds,
        elements: [appElement]
      ) {
        AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &rawWindows)
      }
      if listRead == .success, let axWindows = rawWindows as? [AXUIElement] {
        for candidate in axWindows {
          guard let rawID = windowIDProvider.probedWindowID(for: candidate),
            companionIDs.contains(WindowID(rawValue: UInt64(rawID)))
          else { continue }
          var fsValue: CFTypeRef?
          let isFS = AXMessagingTimeoutAccess.shared.withTimeout(
            accessibilityReadTimeoutSeconds,
            elements: [candidate]
          ) {
            AXUIElementCopyAttributeValue(candidate, "AXFullScreen" as CFString, &fsValue)
          } == .success && (fsValue as? Bool == true)
          if isFS {
            matched = candidate
            break
          }
        }
      }
      let probedCandidate = AssumedThreadSafe(matched)
      NavigationActor.enqueue { [weak self] in
        guard let self else {
          completion?(.superseded)
          return
        }
        let supersededByInput = maximumUserInputTimestamp.map {
          userInputTracker.latestEventTimestamp > $0
        } ?? false
        guard self.focusRecoveryIntentGeneration == intentGeneration, !supersededByInput else {
          completion?(.superseded)
          return
        }
        guard let candidate = probedCandidate.value else {
          self.enqueuePresentation { $0.nativeFullscreenPlaceholderManager.focus(windowID) }
          completion?(.completedWithoutMutation)
          return
        }
        let candidateRef = AssumedThreadSafe(candidate)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
          AXMessagingTimeoutAccess.shared.withTimeout(
            accessibilityReadTimeoutSeconds,
            elements: [candidateRef.value]
          ) {
            _ = AXUIElementSetAttributeValue(candidateRef.value, kAXMainAttribute as CFString, kCFBooleanTrue)
            _ = AXUIElementPerformAction(candidateRef.value, kAXRaiseAction as CFString)
          }
          NavigationActor.enqueue { [weak self] in
            guard let self else {
              completion?(.superseded)
              return
            }
            let inputArrivedDuringWrite = maximumUserInputTimestamp.map {
              userInputTracker.latestEventTimestamp > $0
            } ?? false
            guard self.focusRecoveryIntentGeneration == intentGeneration, !inputArrivedDuringWrite else {
              completion?(.superseded)
              return
            }
            _ = NSRunningApplication(processIdentifier: processID)?.activate()
            completion?(.completed)
          }
        }
      }
    }
  }

  @discardableResult
  private func submitFocus(
    _ windowID: WindowID,
    unlessUserInputAfter maximumUserInputTimestamp: TimeInterval?,
    cancelledBy: FocusCancellingInput = .any,
    suppressesNativeFocusEvent: Bool,
    focusRecoveryFallbackWindowID: WindowID? = nil,
    cursorWarpUnlessPointerMovedAfter cursorWarpInputTimestamp: TimeInterval? = nil,
    cursorWarpPrefersTargetFrame: Bool = false,
    cursorWarpIsCurrent: (@NavigationActor @Sendable () -> Bool)? = nil,
    focusRecoveryFallback providedFocusRecoveryFallback:
      NativeFocusRecoveryFallback? = nil,
    restoresFallbackOnFailure: Bool = true,
    createsRecoveryRequest: Bool = true,
    completion: (@NavigationActor @Sendable (NativeFocusResult) -> Void)? = nil
  ) -> NativeFocusRequestID? {
    guard let element = elements[windowID],
      let processID = processIDs[windowID],
      let application = applications[processID]
    else {
      completion?(.failed)
      return nil
    }
    let focusRecoveryFallback = maximumUserInputTimestamp.flatMap { _ in
      providedFocusRecoveryFallback
        ?? focusRecoveryFallbackWindowID.flatMap { fallbackWindowID in
          processIDs[fallbackWindowID].map {
            NativeFocusRecoveryFallback(
              windowID: fallbackWindowID,
              processID: $0
            )
          }
        }
        ?? capturedNativeFocusRecoveryFallback()
    }
    let focusRecoveryRequest = createsRecoveryRequest ? maximumUserInputTimestamp.map {
      NativeFocusRecoveryRequest(
        timestamp: $0,
        excludingWindowID: windowID,
        excludingProcessID: processID,
        fallback: focusRecoveryFallback,
        restoresFallbackOnFailure: restoresFallbackOnFailure
      )
    } : nil
    let internalFocusRequestID: UInt64?
    if suppressesNativeFocusEvent {
      let requestInputTimestamp = maximumUserInputTimestamp
        ?? userInputTracker.latestEventTimestamp
      let suppressionDeadline = ProcessInfo.processInfo.systemUptime + 2
      let extendsSuppressions = focusWriter.isBusy
      nextInternalFocusRequestID &+= 1
      let requestID = nextInternalFocusRequestID
      internalFocusRequestID = requestID
      snapshotEngine.withLockedStorage {
        if extendsSuppressions {
          $0.internalFocusSuppressions = $0.internalFocusSuppressions.mapValues {
            extendingInternalFocusSuppression($0, through: requestInputTimestamp, deadline: suppressionDeadline)
          }
        }
        $0.internalFocusSuppressions[windowID] = InternalFocusSuppression(
          requestID: requestID,
          deadline: suppressionDeadline,
          maximumInputTimestamp: requestInputTimestamp
        )
      }
    } else {
      internalFocusRequestID = nil
    }
    let focusWritePending = focusWriter.isBusy
    let activatesApplication =
      focusWriter.hasInFlightRequest(forDifferentProcess: processID)
      || frontmostProcessID != processID
    let trackedWindowCount = processIDs.values.lazy.filter { $0 == processID }.count
    let hasMultipleManagedWindows = trackedWindowCount > 1
    let hasTrackedAuxiliaryWindows = floatingWindowIDs.contains {
      processIDs[$0] == processID
    }
    let hasUnmanagedAuxiliaryWindows =
      (applicationWindowCounts[processID] ?? 0)
      > trackedWindowCount
      || hasTrackedAuxiliaryWindows
    let selectsSpecificWindow = shouldSelectSpecificWindow(
      activatesApplication: activatesApplication,
      hasUnmanagedAuxiliaryWindows: hasUnmanagedAuxiliaryWindows,
      hasMultipleManagedWindows: hasMultipleManagedWindows,
      focusWritePending: focusWritePending,
      targetWasLastFocused: lastFocusedWindowByProcess[processID] == windowID
    )
    if ParkingCoverManager.coversNow.load(ordering: .relaxed) {
      enqueuePresentation { _ in ParkingCoverManager.shared.focusMoves(to: windowID, raisesOnly: !activatesApplication) }
    }
    let recoveryIntentGeneration = focusRecoveryIntentGeneration
    let frameAcceptedAt = frameCoordinator.lastAcceptedWriteAt(for: windowID)
    let raisesTarget = windowIDRaisedByNextFocus == windowID
    windowIDRaisedByNextFocus = nil
    let pins = pinnedWindows(besides: windowID, ofSameApp: true)
    return focusWriter.submit(
      AsyncFocusRequest(
        element: element,
        application: application,
        processID: processID,
        selectsSpecificWindow: selectsSpecificWindow,
        validatesSpecificWindowFocus: !selectsSpecificWindow,
        activatesApplication: activatesApplication,
        buriedWindowElements: buriedWindowElements(under: windowID),
        coveredPins: pins.isEmpty ? nil : coveredPins(pins),
        foregroundWindowElements: (raisesTarget ? [element] : []) + foregroundWindowElements(above: windowID, without: pins),
        inputGuard: maximumUserInputTimestamp.map {
          FocusInputGuard(
            tracker: userInputTracker,
            maximumTimestamp: $0,
            cancelledBy: cancelledBy
          )
        },
        recoveryRequest: focusRecoveryRequest,
        targetDisplay: focusDisplay(for: windowID)
      )
    ) { [weak self] nativeCompletion in
      NavigationActor.enqueue { [weak self] in
        let result = nativeCompletion.result
        if let internalFocusRequestID, let self {
          self.snapshotEngine.withLockedStorage {
            $0.internalFocusSuppressions[windowID] = internalFocusSuppressionAfterCompletion(
              $0.internalFocusSuppressions[windowID],
              requestID: internalFocusRequestID,
              result: result
            )
          }
        }
        if let recoveryRequest = nativeCompletion.recoveryRequest,
          let self,
          recoveryIntentGeneration == self.focusRecoveryIntentGeneration
        {
          self.recoverUserFocus(
            recoveryRequest,
            intentGeneration: recoveryIntentGeneration
          )
        }
        switch result {
        case .completed, .completedWithoutMutation:
          guard self?.focusRecoveryIntentGeneration == recoveryIntentGeneration else {
            completion?(.superseded)
            return
          }
          self?.verifiedNativeFocusedWindowID = windowID
          // Native full-screen detection falls back on this before AX reports the new frame.
          self?.snapshotEngine.withLockedStorage { $0.lastFocusedWindowByProcess[processID] = windowID }
          let raisedPins = self?.pinnedWindowIDsOverStrip ?? []
          self?.enqueuePresentation {
            $0.borderManager.orderDimsAgain(over: raisedPins)
            $0.presentScheduleWindowBorderStackingRefresh()
            $0.presentRevealWindowBordersIfReady()
          }
          self?.warpCursorAfterFocus(
            windowID, result: result, requestedTimestamp: cursorWarpInputTimestamp,
            prefersTargetFrame: cursorWarpPrefersTargetFrame, isCurrent: cursorWarpIsCurrent)
        case .frameSuperseded, .superseded, .supersededAfterMutation,
          .cancelled:
          break
        case .cancelledAfterMutation:
          break
        case .cancelledAfterInputMutation:
          break
        case .failed:
          break
        case .failedAfterMutation:
          break
        }
        self?.completingFocusTiming = nativeCompletion.timing
        self?.completingFocusTiming?.frameAcceptedAt = frameAcceptedAt
        completion?(result)
        self?.completingFocusTiming = nil
      }
    }
  }

  @discardableResult
  public func cancelFocus(
    _ requestID: NativeFocusRequestID,
    recoveringTo windowID: WindowID? = nil
  ) -> Bool {
    if let simulatedBackend { return simulatedBackend.cancelFocus(requestID) }
    let fallback = windowID.flatMap { fallbackWindowID in
      processIDs[fallbackWindowID].map {
        NativeFocusRecoveryFallback(
          windowID: fallbackWindowID,
          processID: $0
        )
      }
    }
    return focusWriter.cancel(requestID, recoveryFallback: fallback)
  }

  private func recoverUserFocus(
    _ request: NativeFocusRecoveryRequest,
    intentGeneration: UInt64
  ) {
    guard intentGeneration == focusRecoveryIntentGeneration else { return }
    let target = userInputTracker.focusRecoveryTarget(
      after: request.timestamp,
      excludingWindowID: request.excludingWindowID,
      excludingProcessID: request.excludingProcessID,
      fallbackWindowID: request.fallback?.windowID,
      fallbackProcessID: request.fallback?.processID
    ) ?? nativeFocusRecoveryFallbackTarget(
      request,
      latestEventTimestamp: userInputTracker.latestEventTimestamp
    )
    guard let target,
      userInputTracker.latestEventTimestamp <= target.timestamp
    else { return }
    if let windowID = target.windowID, elements[windowID] != nil {
      frameCoordinator.recordTrace(
        "focus-recovery window=\(windowID.rawValue)"
      )
      nextFocusRecoveryGeneration &+= 1
      let recoveryGeneration = nextFocusRecoveryGeneration
      let requestID = submitFocus(
        windowID,
        unlessUserInputAfter: target.timestamp,
        suppressesNativeFocusEvent: false,
        completion: { [weak self] _ in
          guard let self,
            self.submittedFocusRecoveryGeneration == recoveryGeneration
          else { return }
          self.submittedFocusRecoveryRequestID = nil
          self.submittedFocusRecoveryTimestamp = nil
          self.submittedFocusRecoveryGeneration = nil
        }
      )
      submittedFocusRecoveryRequestID = requestID
      submittedFocusRecoveryTimestamp =
        requestID == nil ? nil : target.timestamp
      submittedFocusRecoveryGeneration =
        requestID == nil ? nil : recoveryGeneration
      return
    }
    guard userInputTracker.latestEventTimestamp <= target.timestamp else { return }
    if let windowID = target.windowID {
      focusRecoveryResolver.resolve(
        windowID: windowID,
        processID: target.processID
      ) { [weak self] processID, resolution in
        NavigationActor.enqueue { [weak self] in
          guard let self, let processID,
            intentGeneration == self.focusRecoveryIntentGeneration,
            self.userInputTracker.latestEventTimestamp <= target.timestamp
          else {
            return
          }
          guard let resolution else {
            self.activateFocusRecoveryProcess(processID)
            return
          }
          self.submitAuxiliaryFocusRecovery(
            element: resolution.element,
            windowID: windowID,
            processID: processID,
            application: resolution.application,
            timestamp: target.timestamp,
            intentGeneration: intentGeneration
          )
        }
      }
      return
    }
    if let processID = target.processID { activateFocusRecoveryProcess(processID) }
  }

  private func submitAuxiliaryFocusRecovery(
    element: AXUIElement,
    windowID: WindowID,
    processID: pid_t,
    application: AXUIElement,
    timestamp: TimeInterval,
    intentGeneration: UInt64
  ) {
    frameCoordinator.recordTrace(
      "focus-recovery auxiliary-window=\(windowID.rawValue)"
    )
    nextFocusRecoveryGeneration &+= 1
    let recoveryGeneration = nextFocusRecoveryGeneration
    let recoveryRequest = NativeFocusRecoveryRequest(
      timestamp: timestamp,
      excludingWindowID: windowID,
      excludingProcessID: processID,
      fallback: nil
    )
    let requestID = focusWriter.submit(
      AsyncFocusRequest(
        element: element,
        application: application,
        processID: processID,
        selectsSpecificWindow: true,
        validatesSpecificWindowFocus: false,
        activatesApplication:
          frontmostProcessID
          != processID,
        foregroundWindowElements: [],
        inputGuard: FocusInputGuard(
          tracker: userInputTracker,
          maximumTimestamp: timestamp
        ),
        recoveryRequest: recoveryRequest
      )
    ) { [weak self] completion in
      NavigationActor.enqueue { [weak self] in
        guard let self else { return }
        if self.submittedFocusRecoveryGeneration == recoveryGeneration {
          self.submittedFocusRecoveryRequestID = nil
          self.submittedFocusRecoveryTimestamp = nil
          self.submittedFocusRecoveryGeneration = nil
        }
        if let recoveryRequest = completion.recoveryRequest,
          intentGeneration == self.focusRecoveryIntentGeneration
        {
          self.recoverUserFocus(
            recoveryRequest,
            intentGeneration: intentGeneration
          )
        }
      }
    }
    submittedFocusRecoveryRequestID = requestID
    submittedFocusRecoveryTimestamp = timestamp
    submittedFocusRecoveryGeneration = recoveryGeneration
  }

  /// Where a window is headed: a window moving to another display is raised on that one.
  private func focusFrame(_ windowID: WindowID) -> Rect? {
    targetFrames[windowID] ?? latestObservedFrames[windowID]
      ?? lastSnapshotWindows.first(where: { $0.id == windowID })?.frame
  }

  private func focusDisplay(for windowID: WindowID) -> Rect? {
    focusFrame(windowID).flatMap { frame in lastMonitorFrames.first { targetIntersects(frame, monitor: $0) } }
  }

  /// What stays above the strip once `targetWindowID` has the focus: the pinned windows it passes
  /// under, on every display since an app comes forward on all of them, then the floating ones.
  private func foregroundWindowElements(
    above targetWindowID: WindowID, without excluded: [(id: WindowID, element: AXUIElement)] = []
  ) -> [AXUIElement] {
    let pinned = pinnedWindows(besides: targetWindowID, ofSameApp: nil)
      .filter { pin in !excluded.contains { $0.id == pin.id } }.map(\.element)
    let floatingWindowIDs = floatingWindowIDs.union(layoutFloatingWindowIDs)
    // The pinned windows come forward, then the floating target over them.
    if floatingWindowIDs.contains(targetWindowID) {
      return pinned.isEmpty ? [] : pinned + [elements[targetWindowID]].compactMap { $0 }
    }
    guard let targetMonitor = focusDisplay(for: targetWindowID) else { return pinned }

    var remaining = floatingWindowIDsRaised(over: targetWindowID, floating: floatingWindowIDs,
      scratchpad: scratchpadWindowIDs, processIDs: processIDs
    ).subtracting(lastHiddenWindowIDs).filter {
      windowID in
      focusFrame(windowID).map {
        targetIntersects($0, monitor: targetMonitor)
      } == true
    }
    var ordered = (snapshotEngine.lastCGWindowInventory ?? []).reversed()
      .compactMap { record -> WindowID? in
        let windowID = WindowID(rawValue: UInt64(record.id))
        return remaining.remove(windowID) == nil ? nil : windowID
      }
    ordered.append(contentsOf: remaining.sorted { $0.rawValue < $1.rawValue })
    return pinned + ordered.compactMap { elements[$0] }
  }

  private func pinnedWindows(besides targetWindowID: WindowID, ofSameApp: Bool?) -> [(id: WindowID, element: AXUIElement)] {
    pinnedWindowIDsOverStrip.subtracting([targetWindowID]).sorted { $0.rawValue < $1.rawValue }
      .filter { ofSameApp == nil || (processIDs[$0] == processIDs[targetWindowID]) == ofSameApp }
      .compactMap { id in elements[id].map { (id, $0) } }
  }

  /// macOS hands the keyboard to the last window raised of the app in front, so the pinned windows of the
  /// focused app come forward before its focused window, which they never cover, and only when they must.
  private func coveredPins(_ pins: [(id: WindowID, element: AXUIElement)]) -> @Sendable () -> [AXUIElement] {
    let strip = stripWindowIDsUnderPins, pins = AssumedThreadSafe(pins)
    return {
      let order = copyCGWindows(options: [.optionOnScreenOnly, .excludeDesktopElements]).map { WindowID(rawValue: UInt64($0.id)) }
      let covered = pinsCovered(pins.value.map(\.id), by: strip, frontToBack: order)
      return pins.value.filter { covered.contains($0.id) }.map(\.element)
    }
  }

  private func buriedWindowElements(under targetWindowID: WindowID) -> [AXUIElement] {
    guard ParkingCoverManager.coversNow.load(ordering: .relaxed), let processID = processIDs[targetWindowID] else { return [] }
    let order = (snapshotEngine.lastCGWindowInventory ?? []).map { WindowID(rawValue: UInt64($0.id)) }
      .filter { processIDs[$0] != nil }
    let displays = lastMonitorFrames
    let shown = Set(order.filter { id in
      focusFrame(id).map { frame in displays.contains { targetIntersects(frame, monitor: $0) && !isParkedSliver(frame, on: $0) } } == true
    })
    return windowIDsBuried(order, shown: shown, target: targetWindowID)
      .filter { processIDs[$0] == processID }.compactMap { elements[$0] }
  }

  private func submitFocusRecoveryFallback(
    _ fallback: NativeFocusRecoveryFallback,
    timestamp: TimeInterval
  ) {
    guard let windowID = fallback.windowID else {
      submittedFocusRecoveryRequestID = nil
      submittedFocusRecoveryTimestamp = nil
      submittedFocusRecoveryGeneration = nil
      return
    }
    nextFocusRecoveryGeneration &+= 1
    let recoveryGeneration = nextFocusRecoveryGeneration
    let requestID = submitFocus(
      windowID,
      unlessUserInputAfter: timestamp,
      suppressesNativeFocusEvent: false,
      focusRecoveryFallback: fallback,
      createsRecoveryRequest: false,
      completion: { [weak self] _ in
        guard let self,
          self.submittedFocusRecoveryGeneration == recoveryGeneration
        else { return }
        self.submittedFocusRecoveryRequestID = nil
        self.submittedFocusRecoveryTimestamp = nil
        self.submittedFocusRecoveryGeneration = nil
      }
    )
    submittedFocusRecoveryRequestID = requestID
    submittedFocusRecoveryTimestamp = requestID == nil ? nil : timestamp
    submittedFocusRecoveryGeneration =
      requestID == nil ? nil : recoveryGeneration
  }

  private func activateFocusRecoveryProcess(_ processID: pid_t) {
    frameCoordinator.recordTrace("focus-recovery pid=\(processID)")
    let application = applications[processID] ?? AXUIElementCreateApplication(processID)
    nextFocusRecoveryGeneration &+= 1
    let generation = nextFocusRecoveryGeneration
    let timestamp = userInputTracker.latestEventTimestamp
    submittedFocusRecoveryRequestID = focusWriter.submit(
      AsyncFocusRequest(element: application, application: application, processID: processID,
        selectsSpecificWindow: false, validatesSpecificWindowFocus: false,
        activatesApplication: true, foregroundWindowElements: [],
        inputGuard: FocusInputGuard(tracker: userInputTracker,
          maximumTimestamp: timestamp), recoveryRequest: nil)
    ) { [weak self] _ in
      NavigationActor.enqueue {
        guard let self, self.submittedFocusRecoveryGeneration == generation else { return }
        self.submittedFocusRecoveryRequestID = nil
        self.submittedFocusRecoveryTimestamp = nil
        self.submittedFocusRecoveryGeneration = nil
      }
    }
    submittedFocusRecoveryTimestamp = timestamp
    submittedFocusRecoveryGeneration = generation
  }

  private func capturedNativeFocusRecoveryFallback()
    -> NativeFocusRecoveryFallback?
  {
    let processID = frontmostProcessID
    let windowID = lastNativeFocusedWindowID.flatMap { windowID in
      processIDs[windowID] == processID ? windowID : nil
    }
    guard windowID != nil || processID != nil else { return nil }
    return NativeFocusRecoveryFallback(
      windowID: windowID,
      processID: processID
    )
  }

}

extension MacOSPlatform {
  /// Brings the windows forward in order, the last on top, off the input path and without
  /// activating their applications.
  public func raiseWindows(_ windowIDs: [WindowID]) {
    raise(windowIDs.compactMap { elements[$0] })
  }

  /// Brings visible windows, back to front, over the parked ones macOS stacks above them, then
  /// the window that has the focus and what belongs over it. Another window of the app in front would take the
  /// keyboard for a moment: it waits for the next focus, and the guard shows its corner meanwhile.
  func raiseVisibleWindows(_ windowIDs: [WindowID]) {
    let selected = desiredSelectedWindowID
    let front = Set([frontmostProcessID, selected.flatMap { processIDs[$0] }].compactMap { $0 })
    let shown = windowIDs.filter { id in
      id != selected && !lastHiddenWindowIDs.contains(id) && processIDs[id].map(front.contains) != true
    }
    guard !shown.isEmpty || selected.map(windowIDs.contains) == true else { return }
    let target = selected.flatMap { elements[$0] }, over = selected.map { foregroundWindowElements(above: $0) } ?? []
    // Raised over the selected window, another one of its app keeps the keyboard; under it, it disappears.
    guard !over.contains(where: { element in
      var processID: pid_t = 0
      return AXUIElementGetPid(element, &processID) == .success && front.contains(processID)
        && target.map { !CFEqual(element, $0) } == true
    }) else { return }
    focusWriter.raise(shown.compactMap { elements[$0] } + [target].compactMap { $0 } + over,
      while: FocusInputGuard(tracker: userInputTracker, maximumTimestamp: userInputTracker.snapshot.latestSwitchInput,
        cancelledBy: .switching))
    let pins = pinnedWindowIDsOverStrip
    guard !pins.isEmpty else { return }
    focusWriter.queue.async { [weak self] in self?.enqueuePresentation { $0.borderManager.orderDimsAgain(over: pins) } }
  }

  /// Brings the pinned windows back over the strip, and the floating ones back over them.
  public func raisePinnedWindows(selected windowID: WindowID?) {
    guard !pinnedWindowIDsOverStrip.isEmpty else { return }
    guard let windowID, let selected = elements[windowID] else {
      return raise(pinnedWindowIDsOverStrip.compactMap { elements[$0] })
    }
    let pins = pinnedWindows(besides: windowID, ofSameApp: true)
    let over = foregroundWindowElements(above: windowID, without: pins)
    guard !pins.isEmpty else { return raise(over) }
    let covered = coveredPins(pins), then = AssumedThreadSafe((selected: selected, over: over))
    focusWriter.raise({
      let pins = covered()
      return (pins.isEmpty ? [] : [pins + [then.value.selected]]) + then.value.over.map { [$0] }
    }, while: FocusInputGuard(tracker: userInputTracker, maximumTimestamp: userInputTracker.snapshot.latestSwitchInput,
      cancelledBy: .switching))
    let raisedPins = pinnedWindowIDsOverStrip
    focusWriter.queue.async { [weak self] in self?.enqueuePresentation { $0.borderManager.orderDimsAgain(over: raisedPins) } }
  }

  private func raise(_ elements: [AXUIElement]) {
    guard !elements.isEmpty else { return }
    let windows = AssumedThreadSafe(elements)
    let raisedPins = pinnedWindowIDsOverStrip
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      for element in windows.value {
        _ = AXMessagingTimeoutAccess.shared.withTimeout(frameRefreshInterval, elements: [element]) { () -> AXError in
          performAccessibilityWrite(on: element) { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
        }
      }
      if !raisedPins.isEmpty { self?.enqueuePresentation { $0.borderManager.orderDimsAgain(over: raisedPins) } }
    }
  }

  /// Presses the window's close button off the input path. The window leaves the model only when
  /// macOS reports it destroyed: an app may answer with a sheet and keep it.
  public func pressCloseButton(_ windowID: WindowID) -> Bool {
    if let simulatedBackend { return simulatedBackend.pressCloseButton(windowID) }
    guard let element = elements[windowID] else { return false }
    let window = PreparedAXWindowElement(
      windowID: windowID, processID: processIDs[windowID] ?? 0, element: element, usesBatchedAttributeReads: false)
    pressCloseButton(window, retries: [0.1, 0.25, 0.5])
    return true
  }

  /// Sends the quit request off the input path, never a forced one: the app may ask to save, or refuse.
  public func quitApplication(_ processID: pid_t) -> Bool {
    if let simulatedBackend { return simulatedBackend.quitApplication(processID) }
    guard let application = NSRunningApplication(processIdentifier: processID), !application.isTerminated else { return false }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let sent = application.terminate()
      NavigationActor.enqueue { self?.recordPerformanceTrace("quit-app pid=\(processID) sent=\(sent)") }
    }
    return true
  }

  // An app still handling a frame change or launch answers cannotComplete; a later press lands.
  private func pressCloseButton(_ window: PreparedAXWindowElement, retries: ArraySlice<TimeInterval>) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let element = window.element
      let result = AXMessagingTimeoutAccess.shared.withTimeout(1, elements: [element]) { () -> AXError in
        var button: CFTypeRef?
        let read = AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &button)
        guard read == .success, let button, CFGetTypeID(button) == AXUIElementGetTypeID() else {
          return read == .success ? .attributeUnsupported : read
        }
        let closeButton = unsafeDowncast(button, to: AXUIElement.self)
        return performAccessibilityWrite(on: closeButton) {
          AXUIElementPerformAction(closeButton, kAXPressAction as CFString)
        }
      }
      NavigationActor.enqueue {
        guard let self else { return }
        self.recordPerformanceTrace("close-window window=\(window.windowID.rawValue) result=\(result.rawValue)")
        guard result == .cannotComplete, let delay = retries.first else { return }
        NavigationActor.shared.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
          NavigationActor.assumeIsolated { self?.pressCloseButton(window, retries: retries.dropFirst()) }
        }
      }
    }
  }
}

/// The shown windows that a parked one covers, back to front.
func windowIDsBuried(_ frontToBack: [WindowID], shown: Set<WindowID>, target: WindowID) -> [WindowID] {
  guard let parked = frontToBack.firstIndex(where: { !shown.contains($0) && $0 != target }) else { return [] }
  return frontToBack[parked...].filter { shown.contains($0) && $0 != target }.reversed()
}

private func isParkedSliver(_ frame: Rect, on display: Rect) -> Bool {
  min(frame.x + frame.width, display.x + display.width) - max(frame.x, display.x) <= 4
}

/// A scratchpad stays in front only while it has the focus. macOS puts a raised window above its app's
/// other windows, so raised with a window of its app, it would flash over the one just focused.
func floatingWindowIDsRaised(
  over target: WindowID, floating: Set<WindowID>, scratchpad: Set<WindowID>, processIDs: [WindowID: pid_t]
) -> Set<WindowID> {
  floating.filter { !scratchpad.contains($0) || processIDs[$0] != processIDs[target] }
}

/// The pinned windows behind one of the strip windows passing under them.
func pinsCovered(_ pins: [WindowID], by strip: Set<WindowID>, frontToBack: [WindowID]) -> Set<WindowID> {
  guard let front = frontToBack.firstIndex(where: strip.contains) else { return [] }
  return Set(frontToBack[front...]).intersection(pins)
}
