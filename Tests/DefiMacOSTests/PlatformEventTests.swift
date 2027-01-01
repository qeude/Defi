import DefiConfig
import DefiRuntime
import AppKit
import ApplicationServices
import DefiCore
import DefiModel
import Foundation
import Testing
import Synchronization

@testable import DefiMacOS
@testable import DefiUI

private final class TestAXElement: @unchecked Sendable {
  let value: AXUIElement

  init(_ value: AXUIElement) {
    self.value = value
  }
}

struct PlatformEventTests {
  @Test @NavigationActor
  func fullscreenRetiresQueuedFrameAndCursorCompletionsEvenWithIdleWriter() {
    let platform = MacOSPlatform()
    let frameGeneration = platform.frameSubmissionGeneration
    let warpGeneration = platform.cursorWarpGeneration.withLock { $0 }
    #expect(!platform.hasPendingFrameWrites)
    platform.updateNativeFullscreenWindowIDs([WindowID(rawValue: 42)])
    #expect(platform.frameSubmissionGeneration != frameGeneration)
    #expect(platform.cursorWarpGeneration.withLock { $0 } != warpGeneration)
    let nextWarpGeneration = platform.cursorWarpGeneration.withLock { $0 }
    platform.invalidateFocusRecovery()
    #expect(platform.cursorWarpGeneration.withLock { $0 } != nextWarpGeneration)
  }

  /// A snapshot asked for during a motion waits a frame first.
  @Test(arguments: [false, true]) @NavigationActor
  func `A snapshot under way keeps its platform`(waitsForMotion: Bool) async {
    let moving = Mutex(waitsForMotion)
    await withCheckedContinuation { continuation in
      let platform = MacOSPlatform()
      platform.snapshotEngine.overlayMoving = { moving.withLock { defer { $0 = false }; return $0 } }
      platform.beginSnapshot(config: Config(), forceFullWindowRefresh: false, forceWindowListRefresh: false,
        forceApplicationInventoryRefresh: false) { _ in continuation.resume() }
    }
  }

  @Test @NavigationActor
  func navigationSupersedesOlderFocusRecoveryButKeepsCompletedEchoSuppression() {
    let platform = MacOSPlatform()
    let window = WindowID(rawValue: 7)
    let now = ProcessInfo.processInfo.systemUptime
    platform.internalFocusSuppressions[window] = InternalFocusSuppression(
      requestID: 1, deadline: now + 2, maximumInputTimestamp: 0, completedAt: now)
    let olderRequestGeneration = platform.focusRecoveryIntentGeneration
    platform.supersedeFocusRecovery()
    #expect(olderRequestGeneration != platform.focusRecoveryIntentGeneration)
    #expect(platform.internalFocusSuppressions[window] != nil)
  }

  @Test @MainActor
  func delayedTapPresentationDoesNotInvalidateNewerInput() async {
    let platform = await MacOSPlatform()
    await platform.invalidateInputAfterEventTapReenabled(at: 10)
    platform.userInputTracker.record(timestamp: 11, focusIntent: .keyboard)
    platform.pointerMotionTracker.record(timestamp: 11)
    platform.presentInvalidateInputAfterEventTapReenabled(at: 10)
    #expect(platform.userInputTracker.latestEventTimestamp == 11)
    #expect(platform.pointerMotionTracker.latestTimestamp == 11)
  }

  @Test
  func siblingActivationCannotRestoreFocusWithoutNewFocusIntent() {
    let engine = makeTestEngine()
    let target = WindowID(rawValue: 1), sibling = WindowID(rawValue: 2)
    engine.internalFocusSuppressions[target] = InternalFocusSuppression(
      requestID: 1, deadline: 30, maximumInputTimestamp: 10, completedAt: 12)
    let tracker = engine.userInputTracker
    func flags(at timestamp: TimeInterval) -> (Bool, Bool) {
      tracker.recordApplicationActivation(processID: 20, at: timestamp)
      return engine.nativeFocusFlags(
        targetMatched: true, isActivation: true, activation: tracker.snapshot.applicationActivation,
        focusedWindowID: sibling, processIDs: [target: 20, sibling: 20], userInput: tracker.snapshot)
    }
    #expect(flags(at: 10.5) == (false, false))
    tracker.record(timestamp: 11, focusIntent: .keyboard)
    tracker.record(timestamp: 13, typing: true)
    #expect(flags(at: 13.5) == (false, false))
    #expect(tracker.snapshot.applicationActivation == nil)
    tracker.record(timestamp: 14, focusIntent: .mouse(windowID: sibling))
    #expect(flags(at: 14.5) == (true, true))
  }

  @Test
  func activationOnlyQueriesFrontmostForLiveIntentAndRejectsSupersededReads() {
    let tracker = UserInputTracker()
    var queries = 0
    func frontmost() -> pid_t? {
      queries += 1
      return 20
    }
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: frontmost(), at: 10) == nil)
    #expect(queries == 0)
    tracker.recordApplicationActivation(processID: 20, at: 10)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: frontmost(), at: 13) == nil)
    #expect(queries == 0)
    tracker.recordApplicationActivation(processID: 20, at: 14)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: frontmost(), at: 15)?.processID == 20)
    #expect(queries == 1)
    func supersededFrontmost() -> pid_t? {
      tracker.recordApplicationActivation(processID: 30, at: 15.5)
      return 20
    }
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: supersededFrontmost(), at: 15) == nil)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: 30, at: 16)?.processID == 30)
  }

  @Test(arguments: [0.0, 2.1, 60.0])
  func applicationActivationResolvesOnceFrontmostCatchesUpWhateverTheClickAge(clickAge: TimeInterval) {
    let tracker = UserInputTracker()
    tracker.record(timestamp: 100 - clickAge, focusIntent: .mouse(windowID: WindowID(rawValue: 1)))
    tracker.consumeFocusIntent(at: 100 - clickAge)
    tracker.recordApplicationActivation(processID: 20, at: 100)
    #expect(tracker.snapshot.activatedProcessID == 20)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: 42, at: 100.1) == nil)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: 20, at: 100.2)?.processID == 20)
  }

  @Test(arguments: [9.0, 10.0, 10.1])
  func capturedCommandDuringActivationLookupRevalidatesResult(commandTimestamp: TimeInterval) {
    let tracker = UserInputTracker()
    tracker.recordApplicationActivation(processID: 20, at: 10)
    func frontmost() -> pid_t? {
      tracker.recordCapturedCommand(at: commandTimestamp)
      return 20
    }
    let activation = tracker.pendingApplicationActivation(
      frontmostProcessID: frontmost(), at: 10.2
    )
    #expect(activation?.processID == (commandTimestamp < 10 ? 20 : nil))
    #expect((tracker.snapshot.applicationActivation != nil) == (commandTimestamp < 10))
  }

  @Test
  func delayedActivationIgnoresPointerActivityButNotNewFocusIntent() {
    let tracker = UserInputTracker()
    tracker.record(timestamp: 10.1)
    #expect(delayedApplicationActivationIsCurrent(startedAt: 10, input: tracker.snapshot))
    tracker.record(timestamp: 10.2, focusIntent: .mouse(windowID: nil))
    #expect(!delayedApplicationActivationIsCurrent(startedAt: 10, input: tracker.snapshot))
    let closingTracker = UserInputTracker()
    closingTracker.record(timestamp: 10.1, closeIntent: true)
    #expect(!delayedApplicationActivationIsCurrent(
      startedAt: 10, input: closingTracker.snapshot
    ))
  }

  @Test(arguments: [9.0, 10.0, 10.1])
  func delayedActivationRejectsNewerCapturedCommand(commandTimestamp: TimeInterval) {
    let tracker = UserInputTracker()
    tracker.recordCapturedCommand(at: commandTimestamp)
    tracker.record(timestamp: 10.2)
    #expect(delayedApplicationActivationIsCurrent(
      startedAt: 10, input: tracker.snapshot
    ) == (commandTimestamp <= 10))
  }

  @Test @NavigationActor
  func sessionChangeDiscardsCachedAXConnectionsBeforeNextDiscovery() {
    let platform = MacOSPlatform()
    let engine = platform.snapshotEngine
    let stale = AXUIElementCreateApplication(42)
    engine.applications = [42: stale]
    engine.lastApplicationWindowElements = [42: [stale]]
    engine.unmatchedWindowElementsByProcess = [42: [stale]]
    engine.windowListReadRetryAttemptsByProcess = [42: 3]
    engine.hasCompletedWindowSnapshot = true
    engine.elements = [WindowID(rawValue: 1): stale]
    engine.recordObservation(.windowCreated, processID: 42, createdElement: stale)
    platform.invalidateStateForDesktopSessionChange()
    // A snapshot already running during suspension may still publish its caches.
    engine.lastApplicationWindowElements = [42: [stale]]
    let observations = engine.consumeObservations()
    #expect(observations.createdElements.isEmpty)
    #expect(engine.applications.isEmpty)
    #expect(engine.lastApplicationWindowElements.isEmpty)
    #expect(engine.unmatchedWindowElementsByProcess.isEmpty)
    #expect(engine.windowListReadRetryAttemptsByProcess.isEmpty)
    #expect(!engine.hasCompletedWindowSnapshot)
    #expect(engine.elements[WindowID(rawValue: 1)] != nil)
    engine.applications = [42: AXUIElementCreateApplication(42)]
    _ = engine.consumeObservations()
    #expect(engine.applications[42] != nil)
  }

  @Test(arguments: [(false, false), (true, false), (true, true)])
  func delayedInternalActivationCannotBorrowNewerInput(keyboard: Bool, inFlight: Bool) throws {
    let tracker = UserInputTracker()
    let oldTarget = WindowID(rawValue: 2)
    let request = InternalFocusSuppression(
      requestID: 1, deadline: 30, maximumInputTimestamp: 10
    )
    tracker.record(timestamp: 11, focusIntent: keyboard ? .keyboard : .mouse(windowID: WindowID(rawValue: 3)))
    let suppression = try #require(inFlight ? request : internalFocusSuppressionAfterCompletion(
      request, requestID: 1, result: .completed, at: 11.5
    ))
    tracker.recordApplicationActivation(processID: 20, at: 12)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: 20, at: 12.1)?.processID == 20)
    #expect(internalFocusSuppressionConsumesEvent(
      suppression, suppressedWindowID: oldTarget,
      latestFocusIntent: tracker.snapshot.latestFocusIntent,
      applicationActivation: true
    ))
  }

  @Test(arguments: [10.5, 11.0, 12.0])
  func keyboardActivationAfterCompletedFocusIsNotConsumed(inputTimestamp: TimeInterval) throws {
    let tracker = UserInputTracker()
    tracker.record(timestamp: 10, focusIntent: .keyboard)
    let completed = try #require(internalFocusSuppressionAfterCompletion(
      InternalFocusSuppression(requestID: 1, deadline: 30, maximumInputTimestamp: 10),
      requestID: 1,
      result: .completed,
      at: 11
    ))
    tracker.record(timestamp: inputTimestamp, focusIntent: .keyboard)
    tracker.recordApplicationActivation(processID: 20, at: 13)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: 20, at: 13.1)?.processID == 20)
    #expect(internalFocusSuppressionConsumesEvent(
      completed,
      suppressedWindowID: WindowID(rawValue: 2),
      latestFocusIntent: tracker.snapshot.latestFocusIntent,
      applicationActivation: true
    ) == (inputTimestamp <= 11))
  }

  @Test
  func commandTabBackAfterCompletedInternalFocusTakesTheFastPath() throws {
    let window = WindowID(rawValue: 2)
    let completed = try #require(internalFocusSuppressionAfterCompletion(
      InternalFocusSuppression(requestID: 1, deadline: 30, maximumInputTimestamp: 10),
      requestID: 1, result: .completed, at: 11))
    let echoes = { (suppression: InternalFocusSuppression, intent: UserInputTracker.FocusIntent?) in
      activationEchoesInternalFocus(processID: 20, suppressions: [window: suppression], owners: [window: 20],
        latestFocusIntent: intent, now: 12)
    }
    let tracker = UserInputTracker()
    #expect(echoes(completed, nil), "Without newer input the activation is Defi's own echo")
    tracker.record(timestamp: 11.5, focusIntent: .keyboard)
    #expect(!echoes(completed, tracker.snapshot.latestFocusIntent), "Command-Tab after the focus completed")
    #expect(echoes(InternalFocusSuppression(requestID: 1, deadline: 30, maximumInputTimestamp: 10),
      tracker.snapshot.latestFocusIntent), "A write still in flight cannot tell its echo apart")
    #expect(!activationEchoesInternalFocus(processID: 21, suppressions: [window: completed], owners: [window: 20],
      latestFocusIntent: nil, now: 12))
  }

  @Test
  func applicationActivationResolutionIsBoundedAndLatestWins() {
    let tracker = UserInputTracker()
    tracker.recordApplicationActivation(processID: 20, at: 10)
    tracker.record(timestamp: 10.1) // Typing does not invalidate native activation.
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: 20, at: 11)?.processID == 20)
    #expect(tracker.snapshot.latestCapturedCommandTimestamp == 0)
    tracker.recordApplicationActivation(processID: 30, at: 11)
    tracker.consumeApplicationActivation(processID: 20, at: 10)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: 30, at: 11.1)?.processID == 30)
    tracker.recordApplicationActivation(processID: 30, at: 11.2)
    tracker.consumeApplicationActivation(processID: 30, at: 11)
    #expect(tracker.snapshot.applicationActivation?.timestamp == 11.2)
    tracker.consumeApplicationActivation(processID: 30, at: 11.2)
    #expect(tracker.snapshot.activatedProcessID == nil)
    tracker.recordApplicationActivation(processID: 30, at: 12)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: 30, at: 14.1) == nil)
    tracker.recordApplicationActivation(processID: 30, at: 15)
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: 20, at: 15.1) == nil)
    tracker.recordApplicationActivation(processID: 30, at: 16)
    tracker.record(timestamp: 16.1, focusIntent: .keyboard)
    #expect(tracker.snapshot.activatedProcessID == nil)
    tracker.recordApplicationActivation(processID: 30, at: 16)
    #expect(tracker.snapshot.activatedProcessID == nil)
    tracker.recordApplicationActivation(processID: 30, at: 17)
    tracker.invalidate(at: 17.1)
    #expect(tracker.snapshot.activatedProcessID == nil)
  }

  @Test
  func capturedCommandTimestampIgnoresOrdinaryInput() {
    let tracker = UserInputTracker()
    tracker.recordApplicationActivation(processID: 20, at: 10)
    tracker.record(timestamp: 10.1)
    #expect(tracker.snapshot.latestCapturedCommandTimestamp == 0)
    #expect(nativeFocusMutationIsReady(nativeFocusChanged: true, mouseInteractionEnded: false,
      leftMouseButtonDown: false, mouseReleaseFocusIntentCurrent: false, keyboardFocusIntentCurrent: false,
      applicationActivationTimestamp: 10, latestCommandInputTimestamp: tracker.snapshot.latestCapturedCommandTimestamp))
    tracker.recordCapturedCommand(at: 10.2)
    let latestCommand = tracker.snapshot.latestCapturedCommandTimestamp
    #expect(latestCommand == 10.2)
    let keyboardCurrent = keyboardFocusIntentIsCurrent(keyboardFocusIntentTimestamp: 10, latestCommandInputTimestamp: latestCommand)
    #expect(!nativeFocusMutationIsReady(nativeFocusChanged: true, mouseInteractionEnded: false,
      leftMouseButtonDown: false, mouseReleaseFocusIntentCurrent: false, keyboardFocusIntentCurrent: keyboardCurrent,
      applicationActivationTimestamp: 10, latestCommandInputTimestamp: latestCommand))
  }

  @Test
  func onlyDirectClickOnSuppressedTargetOverridesItsActivationEcho() {
    let tracker = UserInputTracker()
    let suppression = InternalFocusSuppression(requestID: 1, deadline: 30, maximumInputTimestamp: 10)
    let consumes = { (activation: Bool) in
      internalFocusSuppressionConsumesEvent(suppression, suppressedWindowID: WindowID(rawValue: 2),
        latestFocusIntent: tracker.snapshot.latestFocusIntent, applicationActivation: activation)
    }
    tracker.record(timestamp: 11, focusIntent: .mouse(windowID: WindowID(rawValue: 1)))
    #expect(consumes(true))
    #expect(consumes(false))
    tracker.record(timestamp: 12, focusIntent: .mouse(windowID: WindowID(rawValue: 2)))
    #expect(!consumes(true))
    tracker.consumeFocusIntent(at: 12)
    #expect(consumes(true))
  }

  @Test
  func desktopSessionOnlyReactivatesAfterEveryWakeSignal() {
    var normalizer = DesktopSessionEventNormalizer()
    let events: [DesktopSessionEvent] = [.sessionDidResignActive, .screensDidSleep, .screensDidWake, .sessionDidBecomeActive, .sessionDidBecomeActive]
    #expect(events.map { normalizer.consume($0) } == [.becameInactive, nil, nil, .becameActive, nil])
  }

  @Test
  func systemWakeDoesNotReactivateBeforeSleepingScreensWake() {
    var normalizer = DesktopSessionEventNormalizer()
    let events: [DesktopSessionEvent] = [.willSleep, .screensDidSleep, .didWake, .screensDidWake]
    #expect(events.map { normalizer.consume($0) } == [.becameInactive, nil, nil, .becameActive])
  }

  @Test @MainActor
  func workspaceSessionNotificationsUseTheNormalizedSequence() {
    var changes: [DesktopSessionActivityChange] = []
    let monitor = PlatformEventMonitor(handler: { _, _ in }, desktopSessionHandler: { changes.append($0) },
      desktopSessionStateProvider: { .active })
    monitor.start()
    defer { monitor.stop() }
    let center = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification,
      NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
      center.post(name: name, object: nil)
    }
    #expect(changes == [.becameInactive, .becameActive])
  }

  @Test @MainActor
  func inactiveStartupPausesUntilTheMissingWakeSignalArrives() {
    var changes: [DesktopSessionActivityChange] = []
    let monitor = PlatformEventMonitor(handler: { _, _ in }, desktopSessionHandler: { changes.append($0) },
      desktopSessionStateProvider: { DesktopSessionState(systemAwake: true, screensAwake: false, sessionActive: true) })
    monitor.start()
    defer { monitor.stop() }
    #expect(changes == [.becameInactive])
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
    #expect(changes == [.becameInactive, .becameActive])
  }

  @Test
  func preparedAXRelationshipsResolveTransientOwners() {
    let ownerID = WindowID(rawValue: 1), parentChildID = WindowID(rawValue: 2), sheetChildID = WindowID(rawValue: 3)
    let owner = AXUIElementCreateApplication(101), parentChild = AXUIElementCreateApplication(102), sheetChild = AXUIElementCreateApplication(103)
    #expect(transientOwnerWindowIDsFromPreparedRelationships(
      elements: [ownerID: owner, parentChildID: parentChild, sheetChildID: sheetChild],
      parents: [parentChildID: owner], sheets: [ownerID: [sheetChild]]
    ) == [parentChildID: ownerID, sheetChildID: ownerID])
  }

  @Test
  func forceTiledWindowIsAnOwnerCandidateWithoutPreparedRelationship() {
    let childID = WindowID(rawValue: 1), frame = Rect(x: 0, y: 0, width: 500, height: 700)
    let child = Window(id: childID, appID: "app", title: "Panel", frame: frame, forceTiling: true)
    let unrelated = Window(id: WindowID(rawValue: 2), appID: "app", title: "Window", frame: frame)
    #expect(transientOwnerResolutionCandidateIDs(windows: [child, unrelated], relationshipChildIDs: []) == [childID])
  }

  @Test
  func topologyEventsRevalidateTransientOwnersFromAffectedProcesses() {
    let affected = WindowID(rawValue: 1), unaffected = WindowID(rawValue: 2)
    #expect(transientOwnerWindowIDsToRevalidate(
      candidateIDs: [affected, unaffected], processIDs: [affected: 100, unaffected: 200], topologyProcessIDs: [100]
    ) == [affected])
  }

  @Test
  func unresolvedTransientOwnershipBacksOffThenReturnsToIdleAndClearsItsOwner() {
    #expect((1...8).map { transientOwnerResolutionRetryDeadline(afterAttempt: $0, now: 10) }
      == [10, 11, 12, 14, 15, 15, 15, nil])
    #expect((1...8).map { transientOwnerResolutionShouldClearCachedOwner(afterAttempt: $0) }
      == [false, false, false, false, false, false, false, true])
    func due(known: Bool, attempts: Int = 1, retryAfter: TimeInterval? = 12, now: TimeInterval) -> Bool {
      transientOwnerResolutionIsDue(ownerKnown: known, attempts: attempts, retryAfter: retryAfter, now: now)
    }
    #expect([due(known: false, now: 11), due(known: false, now: 12), due(known: true, now: 11),
      due(known: true, now: 12), due(known: false, attempts: 8, retryAfter: nil, now: 10)]
      == [false, true, false, true, false])
  }


  @Test
  func applicationLifecycleRetriesTopologyAfterDelayedWindowCreation() {
    #expect(!applicationLifecycleRefreshDelays(for: .application).isEmpty)
    #expect(applicationLifecycleRefreshDelays(for: .applicationTerminated) == [50, 150, 350, 700])
    #expect(applicationLifecycleRefreshDelays(for: .focus).isEmpty)
    #expect(!applicationLifecycleRefreshDelays(for: .space).isEmpty)
    #expect(applicationLifecycleRetryInvalidation(for: .application, processID: 7, knownWindowCount: nil) == .process(7))
    #expect(applicationLifecycleRetryInvalidation(for: .application, processID: 7, knownWindowCount: 0) == .process(7))
    #expect(applicationLifecycleRetryInvalidation(for: .application, processID: 7, knownWindowCount: 1) == .none)
    #expect(applicationLifecycleRetryInvalidation(for: .application, processID: nil, knownWindowCount: nil) == .full)
    #expect(applicationLifecycleRetryInvalidation(for: .applicationTerminated, processID: 7, knownWindowCount: nil) == .process(7))
    #expect(applicationLifecycleRefreshDelays(for: .applicationVisibility) == [50, 150, 350, 700])
    #expect(nativeFocusRefreshDelays.last == 3_500)
    #expect(applicationLifecycleRetryInvalidation(for: .applicationVisibility, processID: 7, knownWindowCount: 3) == .process(7))
    #expect(applicationLifecycleRetryInvalidation(for: .applicationVisibility, processID: nil, knownWindowCount: nil) == .full)
    #expect(!windowTopologyRefreshDelays(for: .windowCreated).isEmpty)
    #expect(windowTopologyRefreshDelays(for: .windows).isEmpty)
    #expect(windowTopologyRefreshDelays(for: .focus).isEmpty)
  }

  @Test @NavigationActor
  func targetedTopologyRefreshPreservesItsInputTimestamp() {
    let platform = MacOSPlatform()

    platform.requestWindowTopologyRefresh(processID: 101, inputTimestamp: 12)
    platform.requestWindowTopologyRefresh(processID: 101, inputTimestamp: 10)

    #expect(platform.hasPendingWindowTopologyEvent)
    #expect(platform.snapshotEngine.pendingObservations.topologyProcessIDs == [101])
    #expect(platform.snapshotEngine.pendingObservations.topologyInputTimestamp == 12)
  }

  @Test
  func contendedAXTimeoutAccessDoesNotWaitForTheOwner() throws {
    let element = TestAXElement(AXUIElementCreateSystemWide())
    let secondary = TestAXElement(
      AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
    )
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
      _ = AXMessagingTimeoutAccess.shared.withTimeout(
        0.05,
        elements: [element.value]
      ) {
        entered.signal()
        release.wait()
        return true
      }
    }
    defer { release.signal() }
    #expect(entered.wait(timeout: .now() + 1) == .success)
    let returnedWhileFirstHeld = AXMessagingTimeoutAccess.shared.withTimeout(
      0.05,
      elements: [element.value, secondary.value]
    ) {
      true
    }
    #expect(returnedWhileFirstHeld)
  }

  @Test
  func timeoutResetDoesNotSerializeUnrelatedElementsOrEraseANewTimeout() {
    let first = TestAXElement(AXUIElementCreateApplication(-100))
    let second = TestAXElement(AXUIElementCreateApplication(-101))
    let resetStarted = DispatchSemaphore(value: 0)
    let releaseReset = DispatchSemaphore(value: 0)
    let unrelatedFinished = DispatchSemaphore(value: 0)
    let sameElementStarted = DispatchSemaphore(value: 0)
    let sameElementEntered = DispatchSemaphore(value: 0)
    let group = DispatchGroup()
    let transitions = Mutex<[Float]>([])
    defer { releaseReset.signal() }
    let access = AXMessagingTimeoutAccess(timeoutSetter: { element, timeout in
      guard CFEqual(element, first.value) else { return }
      if timeout == 0, transitions.withLock({ $0.count == 1 }) {
        resetStarted.signal()
        releaseReset.wait()
      }
      transitions.withLock { $0.append(timeout) }
    })
    group.enter()
    Thread.detachNewThread {
      access.withTimeout(0.05, elements: [first.value]) {}
      group.leave()
    }
    #expect(resetStarted.wait(timeout: .now() + 3) == .success)
    group.enter()
    Thread.detachNewThread {
      _ = access.withTimeout(0.016, elements: [second.value]) { unrelatedFinished.signal() }
      group.leave()
    }
    group.enter()
    Thread.detachNewThread {
      sameElementStarted.signal()
      _ = access.withTimeout(0.016, elements: [first.value]) { sameElementEntered.signal() }
      group.leave()
    }
    #expect(unrelatedFinished.wait(timeout: .now() + 3) == .success)
    #expect(sameElementStarted.wait(timeout: .now() + 3) == .success)
    #expect(sameElementEntered.wait(timeout: .now() + 0.1) == .timedOut)
    releaseReset.signal()
    #expect(group.wait(timeout: .now() + 3) == .success)
    #expect(transitions.withLock { $0 } == [0.05, 0, 0.016, 0])
  }

  // event -> physical pointer motion, mouse button down, general user input
  @Test(arguments: [
    (.mouseMoved, true, false, false), (.leftMouseDragged, true, false, false),
    (.rightMouseDragged, true, false, false), (.otherMouseDragged, true, false, false),
    (.leftMouseDown, false, true, true), (.rightMouseDown, false, true, true), (.otherMouseDown, false, true, true),
    (.leftMouseUp, false, false, false), (.scrollWheel, false, false, true), (.keyDown, false, false, true),
    (.flagsChanged, false, false, true),
  ] as [(CGEventType, Bool, Bool, Bool)])
  func inputTrackingClassifiesEvents(type: CGEventType, pointerMotion: Bool, buttonDown: Bool, general: Bool) {
    #expect(eventTracksPhysicalPointerMotion(type) == pointerMotion)
    #expect(eventIsMouseButtonDown(type) == buttonDown)
    #expect(eventTracksGeneralUserInput(type) == general)
  }

  @Test
  func foregroundRaiseRetriesOnceAndStopsWhenStale() {
    var current = true
    var timeouts: [Float] = []
    let recovered = performForegroundRaise(
      isCurrent: { current },
      attempt: { timeout in
        timeouts.append(timeout)
        return timeouts.count == 1 ? .cannotComplete : .success
      }
    )
    #expect(recovered.succeeded)
    #expect(recovered.retried)
    #expect(recovered.cancelled == false)
    #expect(timeouts == [0.016, 0.05])

    timeouts = []
    let stale = performForegroundRaise(
      isCurrent: { current },
      attempt: { timeout in
        timeouts.append(timeout)
        current = false
        return .cannotComplete
      }
    )
    #expect(stale.cancelled)
    #expect(stale.retried == false)
    #expect(timeouts == [0.016])
  }

  @Test
  func focusedExplicitTargetSkipsNoOpNativeWrite() {
    #expect(!specificWindowFocusWriteIsRequired(requested: true, validatesCurrentFocus: false, targetIsFocused: true))
    #expect(specificWindowFocusWriteIsRequired(requested: true, validatesCurrentFocus: false, targetIsFocused: false))
  }

  @Test
  func nativeFocusFastPathRequiresKeyboardFocus() {
    var consultedApplication = false
    #expect(targetWindowFocusIsConfirmed(true) { consultedApplication = true; return false })
    #expect(!consultedApplication)
    #expect(targetWindowFocusIsConfirmed(false) { true })
    #expect(!targetWindowFocusIsConfirmed(nil) { false })
  }

  @Test
  func staleGuardedFocusReportsMutationForRecovery() {
    #expect(resolvedNativeFocusResult(mutationApplied: true, generationCurrent: true, inputCurrent: false,
      cancelled: true, focusSucceeded: true) == .cancelledAfterInputMutation)
    #expect(resolvedNativeFocusResult(mutationApplied: true, generationCurrent: false, inputCurrent: false,
      cancelled: true, focusSucceeded: true) == .supersededAfterMutation)
  }

  @Test
  func supersededMutationTransfersRecoveryToUnmutatedReplacement() throws {
    let original = NativeFocusRecoveryRequest(timestamp: 10, excludingWindowID: WindowID(rawValue: 2),
      excludingProcessID: 20, fallback: NativeFocusRecoveryFallback(windowID: WindowID(rawValue: 1), processID: 10))
    let transferred = transferredNativeFocusRecovery(carried: nil, request: original,
      result: .supersededAfterMutation, generationCurrent: false)
    #expect(transferred.carried == original)
    #expect(transferred.recovery == nil)
    let replacement = transferredNativeFocusRecovery(carried: transferred.carried,
      request: NativeFocusRecoveryRequest(timestamp: 11, excludingWindowID: WindowID(rawValue: 3),
        excludingProcessID: 30, fallback: nil),
      result: .cancelled, generationCurrent: true)
    #expect(replacement.carried == nil)
    #expect(replacement.recovery == original)
    let failedReplacement = transferredNativeFocusRecovery(carried: original, request: nil,
      result: .failedAfterMutation, generationCurrent: true)
    #expect(failedReplacement.carried == nil)
    #expect(failedReplacement.recovery == original)
  }

  @Test
  func failedMutationRecoveryUsesFallbackWithoutNewerInput() throws {
    let original = NativeFocusRecoveryRequest(timestamp: 10, excludingWindowID: WindowID(rawValue: 2),
      excludingProcessID: 20, fallback: NativeFocusRecoveryFallback(windowID: WindowID(rawValue: 1), processID: 10))
    let request = try #require(nativeFocusRecoveryRequestForCompletion(original, result: .failedAfterMutation, explicitFallback: nil))
    #expect(request.fallback == original.fallback)
    #expect(request.fallbackOnlyIfNoNewerInput)
    #expect(transferredNativeFocusRecovery(carried: nil, request: request, result: .failedAfterMutation,
      generationCurrent: true).recovery == request)
    // A command keeps its requested selection after a failure (issue #210): native focus
    // returns to the window it left only for newer input, never on its own.
    let kept = try #require(nativeFocusRecoveryRequestForCompletion(
      NativeFocusRecoveryRequest(timestamp: 10, excludingWindowID: WindowID(rawValue: 2), excludingProcessID: 20,
        fallback: original.fallback, restoresFallbackOnFailure: false),
      result: .failedAfterMutation, explicitFallback: nil))
    #expect(kept.fallback == original.fallback)
    #expect(nativeFocusRecoveryFallbackTarget(kept, latestEventTimestamp: 10) == nil)
    #expect(nativeFocusRecoveryFallbackTarget(request, latestEventTimestamp: 10)?.windowID == WindowID(rawValue: 1))
    #expect(nativeFocusRecoveryFallbackTarget(request, latestEventTimestamp: 11) == nil)
  }

  @Test
  func failedActivationDoesNotReportAnUnappliedMutation() {
    #expect(!focusMutationStateAfterActivation(priorMutationApplied: false, activationSucceeded: false))
    #expect(focusMutationStateAfterActivation(priorMutationApplied: true, activationSucceeded: false))
    #expect(focusMutationStateAfterActivation(priorMutationApplied: false, activationSucceeded: true))
  }

  @Test
  func pointerCancellationCannotCancelANewerFocusRequest() {
    #expect(focusRequestCanBeCancelled(requestGeneration: 4, latestGeneration: 4, pendingGeneration: nil, activeGeneration: 4))
    #expect(focusRequestCanBeCancelled(requestGeneration: 4, latestGeneration: 4, pendingGeneration: 4, activeGeneration: nil))
    #expect(!focusRequestCanBeCancelled(requestGeneration: 4, latestGeneration: 5, pendingGeneration: nil, activeGeneration: 5))
  }

  @Test
  func abandonedFocusClearsOnlyItsOwnUnmutatedSuppression() {
    let current = InternalFocusSuppression(requestID: 7, deadline: 20, maximumInputTimestamp: 10)
    for result: NativeFocusResult in [.completedWithoutMutation, .cancelled] {
      #expect(internalFocusSuppressionAfterCompletion(current, requestID: 7, result: result) == nil)
    }
    let retained: [(UInt64, NativeFocusResult)] = [
      (7, .failed), (6, .cancelled), (7, .supersededAfterMutation), (7, .cancelledAfterMutation),
      (7, .cancelledAfterInputMutation), (7, .failedAfterMutation),
    ]
    for (requestID, result) in retained {
      #expect(internalFocusSuppressionAfterCompletion(current, requestID: requestID, result: result) == current)
    }
  }

  @Test
  func supersededSuppressionConsumesOnlyThroughReplacementInput() {
    let original = InternalFocusSuppression(requestID: 7, deadline: 20, maximumInputTimestamp: 10)
    let extended = extendingInternalFocusSuppression(original, through: 12, deadline: 22)
    #expect(extended.maximumInputTimestamp == 12)
    #expect(extended.deadline == 22)
    let cases: [(UserInputTracker.FocusIntent?, Bool)] = [
      (.init(timestamp: 12, source: .mouse(windowID: WindowID(rawValue: 3))), true),
      (.init(timestamp: 13, source: .mouse(windowID: WindowID(rawValue: 2))), false),
      (nil, true),
      (.init(timestamp: 13, source: .keyboard), false),
    ]
    for (intent, expected) in cases {
      #expect(internalFocusSuppressionConsumesEvent(extended, suppressedWindowID: WindowID(rawValue: 2),
        latestFocusIntent: intent) == expected)
    }
  }

  @Test
  func inputAndPointerTimestampsStayMonotonicAcrossDuplicateDelivery() {
    let tracker = UserInputTracker()
    for timestamp in [12.0, 8, 12] { tracker.record(timestamp: timestamp) }
    #expect(tracker.latestEventTimestamp == 12)
    #expect(!userInputOccurredAfterWindowTopology(topologyInputTimestamp: 12,
      latestInputTimestamp: tracker.latestEventTimestamp))
    tracker.record(timestamp: 13)
    #expect(userInputOccurredAfterWindowTopology(topologyInputTimestamp: 12,
      latestInputTimestamp: tracker.latestEventTimestamp))
    let pointer = PointerMotionTracker()
    pointer.record(timestamp: 12)
    pointer.record(timestamp: 10)
    #expect(pointer.latestTimestamp == 12)
  }

  struct TopologyInputEvent: Sendable {
    let timestamp: Double
    var focusIntent: UserInputTracker.FocusIntentSource?
    var closeIntent = false
    var typing = false
    var scrollOrShift = false
    static func close(_ timestamp: Double) -> Self { Self(timestamp: timestamp, closeIntent: true) }
    static func keyboard(_ timestamp: Double) -> Self { Self(timestamp: timestamp, focusIntent: .keyboard) }
    static func mouse(_ timestamp: Double, window: WindowID?) -> Self { Self(timestamp: timestamp, focusIntent: .mouse(windowID: window)) }
    static func input(_ timestamp: Double) -> Self { Self(timestamp: timestamp) }
    static func typing(_ timestamp: Double) -> Self { Self(timestamp: timestamp, typing: true) }
    static func scroll(_ timestamp: Double) -> Self { Self(timestamp: timestamp, scrollOrShift: true) }
  }

  struct TopologyInputCase: CustomTestStringConvertible, Sendable {
    let name: String
    let events: [TopologyInputEvent]
    var topologyAfterEventCount: Int?
    var removedWindowIDs: Set<WindowID> = []
    let inputOccurredAfterTopology: Bool
    var testDescription: String { name }
  }

  static let topologyInputCases = [
    TopologyInputCase(name: "command-tab after close wins before topology notification",
      events: [.close(20), .keyboard(21)], inputOccurredAfterTopology: true),
    TopologyInputCase(name: "command-tab between two closes still wins first removal reconciliation",
      events: [.close(20), .keyboard(21), .close(22)], topologyAfterEventCount: 1, inputOccurredAfterTopology: true),
    TopologyInputCase(name: "mouse click after close wins before topology notification",
      events: [.close(20), .mouse(21, window: WindowID(rawValue: 30))],
      removedWindowIDs: [WindowID(rawValue: 10)], inputOccurredAfterTopology: true),
    TopologyInputCase(name: "unresolved background click after close wins before topology notification",
      events: [.close(20), .mouse(21, window: nil)],
      removedWindowIDs: [WindowID(rawValue: 10)], inputOccurredAfterTopology: true),
    TopologyInputCase(name: "close button click does not masquerade as focus intent",
      events: [.mouse(20, window: WindowID(rawValue: 10))],
      removedWindowIDs: [WindowID(rawValue: 10)], inputOccurredAfterTopology: false),
    TopologyInputCase(name: "input after removed window click cancels removal focus recovery",
      events: [.mouse(20, window: WindowID(rawValue: 10)), .input(21)], topologyAfterEventCount: 1,
      removedWindowIDs: [WindowID(rawValue: 10)], inputOccurredAfterTopology: true),
    TopologyInputCase(name: "typing and scrolling through a close ask for no other window",
      events: [.close(20), .typing(21), .scroll(22)], topologyAfterEventCount: 1, inputOccurredAfterTopology: false),
    TopologyInputCase(name: "close intent does not masquerade as explicit focus",
      events: [.keyboard(19), .close(20)], inputOccurredAfterTopology: false),
    TopologyInputCase(name: "consecutive close intents remain one removal transaction",
      events: [.close(20), .close(21)], topologyAfterEventCount: 1,
      removedWindowIDs: [WindowID(rawValue: 10), WindowID(rawValue: 11)], inputOccurredAfterTopology: false),
    TopologyInputCase(name: "consecutive close button clicks on removed windows remain one transaction",
      events: [.mouse(20, window: WindowID(rawValue: 10)), .mouse(21, window: WindowID(rawValue: 11))],
      topologyAfterEventCount: 1, removedWindowIDs: [WindowID(rawValue: 10), WindowID(rawValue: 11)],
      inputOccurredAfterTopology: false),
  ]

  @Test(arguments: topologyInputCases)
  func userInputAfterWindowTopologyDistinguishesRemovalIntents(_ scenario: TopologyInputCase) {
    let tracker = UserInputTracker()
    var topologyInputTimestamp: Double?
    for (index, event) in scenario.events.enumerated() {
      tracker.record(timestamp: event.timestamp, focusIntent: event.focusIntent, closeIntent: event.closeIntent,
        typing: event.typing, scrollOrShift: event.scrollOrShift)
      if index + 1 == scenario.topologyAfterEventCount { topologyInputTimestamp = tracker.latestEventTimestamp }
    }
    let input = tracker.snapshot
    #expect(userInputOccurredAfterWindowTopology(
      topologyInputTimestamp: topologyInputTimestamp ?? input.latestEventTimestamp,
      latestInputTimestamp: input.latestSwitchInput, latestFocusIntent: input.latestFocusIntent,
      latestCloseIntentTimestamp: input.latestCloseIntent, removedWindowIDs: scenario.removedWindowIDs
    ) == scenario.inputOccurredAfterTopology)
  }

  @Test
  func newFocusPreservesCompletedSuppressionUntilItsDelayedEventArrives() {
    let windowID = WindowID(rawValue: 1)
    let completed = InternalFocusSuppression(requestID: 7, deadline: 20, maximumInputTimestamp: 10, completedAt: 11)
    #expect(focusSuppressionsAfterRecoveryInvalidation([windowID: completed], now: 12, preservingCompleted: true)[windowID] == completed)
    #expect(focusSuppressionsAfterRecoveryInvalidation([windowID: completed], now: 12, preservingCompleted: false).isEmpty)
  }

  @Test
  func guardedFocusCancelsOnlyForNewerInput() {
    #expect(guardedFocusIsCurrent(latestInputTimestamp: 10, maximumInputTimestamp: 10))
    #expect(!guardedFocusIsCurrent(latestInputTimestamp: 11, maximumInputTimestamp: 10))
  }

  @Test(arguments: [
    (Set<pid_t>([42]), false, pid_t?(42), true), ([42], false, 7, false),
    ([-1], false, -1, false), ([], true, nil, false), ([], true, 7, true),
  ] as [(Set<pid_t>, Bool, pid_t?, Bool)])
  func nativeFocusEventRequiresMatchingFocusedProcess(
    eventProcessIDs: Set<pid_t>, hasUnknownEventProcess: Bool, focusedProcessID: pid_t?, matches: Bool
  ) {
    #expect(nativeFocusEventMatchesTarget(eventPending: true, eventProcessIDs: eventProcessIDs,
      hasUnknownEventProcess: hasUnknownEventProcess, focusedProcessID: focusedProcessID) == matches)
  }

  @Test
  func unresolvedNativeFocusEventRemainsPendingUntilTargetMatchesOrExpires() {
    func remains(
      pending: Bool = true, matched: Bool = false, age: TimeInterval, frontmost: Bool
    ) -> Bool {
      nativeFocusEventShouldRemainPending(
        eventPending: pending, targetMatched: matched,
        eventAge: age, sourceIsFrontmost: frontmost
      )
    }
    #expect(remains(age: 1.9, frontmost: true))
    #expect(remains(matched: true, age: 0.1, frontmost: true) == false)
    #expect(remains(pending: false, age: 0.1, frontmost: true) == false)
    #expect(remains(age: 2, frontmost: true) == false, "Bounded like an application activation")
    #expect(remains(age: 0.1, frontmost: false), "Frontmost update may lag the focus event")
    #expect(remains(age: 0.25, frontmost: false) == false, "Background app focus never resolves")
  }

  struct RecoveryTarget: Equatable, Sendable {
    let timestamp: Double
    let windowID: UInt64?
    let processID: pid_t?
  }

  struct FocusRecoveryCase: CustomTestStringConvertible, Sendable {
    let name: String
    // timestamp, focus intent, close intent
    let inputs: [(Double, UserInputTracker.FocusIntentSource?, Bool)]
    var observed: [(UInt64?, pid_t)] = []
    var commands: [Double] = []
    var after: Double = 10
    var excluding: (UInt64?, pid_t?) = (nil, nil)
    var fallback: (UInt64?, pid_t?) = (nil, nil)
    let target: RecoveryTarget?

    var testDescription: String { name }
  }

  static let mouse42 = UserInputTracker.FocusIntentSource.mouse(windowID: WindowID(rawValue: 42))
  static let focusRecoveryCases = [
    FocusRecoveryCase(name: "a click names its window", inputs: [(11, mouse42, false)],
      target: RecoveryTarget(timestamp: 11, windowID: 42, processID: nil)),
    FocusRecoveryCase(name: "a later keyboard intent uses the observed process",
      inputs: [(11, mouse42, false), (12, .keyboard, false)], observed: [(nil, 900)], after: 11,
      target: RecoveryTarget(timestamp: 12, windowID: nil, processID: 900)),
    FocusRecoveryCase(name: "ordinary input after the intent advances the timestamp",
      inputs: [(11, mouse42, false), (12, .keyboard, false), (13, nil, false)], observed: [(nil, 900)], after: 11,
      target: RecoveryTarget(timestamp: 13, windowID: nil, processID: 900)),
    FocusRecoveryCase(name: "a click without a window uses the observed process",
      inputs: [(11, .mouse(windowID: nil), false)], observed: [(nil, 900)],
      target: RecoveryTarget(timestamp: 11, windowID: nil, processID: 900)),
    FocusRecoveryCase(name: "observed focus beats the clicked system surface", inputs: [(11, mouse42, false)],
      observed: [(99, 900)], target: RecoveryTarget(timestamp: 11, windowID: 99, processID: 900)),
    FocusRecoveryCase(name: "an invalid process never becomes observed focus", inputs: [(11, .keyboard, false)],
      observed: [(nil, -1)], target: nil),
    FocusRecoveryCase(name: "a guarded fallback observation is excluded", inputs: [(12, .keyboard, false)],
      observed: [(50, 400), (40, 400)], after: 11, excluding: (40, 400),
      target: RecoveryTarget(timestamp: 12, windowID: 50, processID: 400)),
    FocusRecoveryCase(name: "a pid-only fallback observation is excluded", inputs: [(12, .keyboard, false)],
      observed: [(50, 500), (nil, 400)], after: 11, excluding: (40, 400),
      target: RecoveryTarget(timestamp: 12, windowID: 50, processID: 500)),
    FocusRecoveryCase(name: "ordinary input recovers to the fallback", inputs: [(12, nil, false)],
      excluding: (50, 500), fallback: (42, 400), target: RecoveryTarget(timestamp: 12, windowID: 42, processID: 400)),
    FocusRecoveryCase(name: "an unresolved explicit focus does not fall back", inputs: [(12, .keyboard, false)],
      fallback: (42, 400), target: nil),
    FocusRecoveryCase(name: "the fallback cannot be the excluded target", inputs: [(12, nil, false)],
      excluding: (42, nil), fallback: (42, 400), target: nil),
    FocusRecoveryCase(name: "a close intent never falls back", inputs: [(12, nil, true)], fallback: (42, 400),
      target: nil),
    FocusRecoveryCase(name: "a newer command owns focus and never falls back", inputs: [], commands: [12],
      fallback: (42, 400), target: nil),
    FocusRecoveryCase(name: "typing after a command still falls back", inputs: [(13, nil, false)], commands: [12],
      fallback: (42, 400), target: RecoveryTarget(timestamp: 13, windowID: 42, processID: 400)),
  ]

  @Test(arguments: focusRecoveryCases)
  func focusRecoveryTargetFollowsIntentObservationAndFallback(_ scenario: FocusRecoveryCase) {
    let tracker = UserInputTracker()
    for (timestamp, intent, close) in scenario.inputs {
      tracker.record(timestamp: timestamp, focusIntent: intent, closeIntent: close)
    }
    for timestamp in scenario.commands { tracker.recordCapturedCommand(at: timestamp) }
    for (windowID, processID) in scenario.observed {
      tracker.recordObservedFocus(windowID: windowID.map(WindowID.init(rawValue:)), processID: processID)
    }
    let target = tracker.focusRecoveryTarget(after: scenario.after,
      excludingWindowID: scenario.excluding.0.map(WindowID.init(rawValue:)), excludingProcessID: scenario.excluding.1,
      fallbackWindowID: scenario.fallback.0.map(WindowID.init(rawValue:)), fallbackProcessID: scenario.fallback.1)
    #expect(target.map { RecoveryTarget(timestamp: $0.timestamp, windowID: $0.windowID?.rawValue,
      processID: $0.processID) } == scenario.target)
  }

  @Test
  func eventTapReenableInvalidatesGuardedInput() {
    let tracker = UserInputTracker()
    tracker.record(timestamp: 10, focusIntent: .keyboard)
    tracker.invalidate(at: 10)
    #expect(tracker.latestEventTimestamp > 10)
    #expect(tracker.snapshot.latestFocusIntent == nil)
    #expect(tracker.focusRecoveryTarget(after: 10) == nil)
    let pointerTracker = PointerMotionTracker()
    pointerTracker.record(timestamp: 10)
    pointerTracker.invalidate(at: 10)
    #expect(pointerTracker.latestTimestamp > 10)
  }

  @Test
  func acceptedKeyboardFocusConsumesItsIntent() {
    let tracker = UserInputTracker()
    tracker.record(timestamp: 21, focusIntent: .keyboard)
    tracker.consumeFocusIntent(at: 21)
    #expect(tracker.snapshot.latestFocusIntent == nil)
    #expect(tracker.latestEventTimestamp == 21)
  }

  @Test
  func globalMouseFallbackRetainsTargetWindowIdentity() {
    #expect(mouseFocusIntentWindowID(rawWindowID: 0) == nil)
  }

  @Test
  func primaryMouseButtonDownCreatesFocusIntent() {
    #expect(mouseFocusIntent(eventType: .leftMouseDown, rawWindowID: 42) == .mouse(windowID: WindowID(rawValue: 42)))
    for type: CGEventType in [.rightMouseDown, .otherMouseDown, .scrollWheel] {
      #expect(mouseFocusIntent(eventType: type, rawWindowID: 42) == nil)
    }
  }

  @Test
  func momentumScrollDoesNotSupersedeKeyboardFocus() {
    #expect([0, 1, 2].map { eventTracksGeneralUserInput(.scrollWheel, scrollMomentumPhase: $0) } == [true, false, false])
  }

  @Test
  func pointerWindowTransitionsDeduplicateUntilReset() {
    var state = PointerWindowTransitionState()
    #expect([42, 42, 0, 0, 42].map { state.changed(to: $0) } == [true, false, true, false, true])
    state.reset()
    let rearmed = state.changed(to: 42)
    #expect(rearmed, "A reset re-arms the transition inside the same window")
  }

  @Test
  func pointerMotionDeliveryIsRefreshBoundedWithATrailingDelivery() {
    func delay(at timestamp: TimeInterval, last: TimeInterval?) -> TimeInterval {
      pointerMotionDeliveryDelay(eventTimestamp: timestamp, lastDeliveryTimestamp: last, maximumFrequencyHz: 100)
    }
    #expect(delay(at: 12, last: nil) == 0)
    #expect(abs(delay(at: 12.001, last: 12) - 0.009) < 1e-9)
    #expect(delay(at: 12.02, last: 12) == 0)
    #expect(pointerMotionDeliveryPlan(rawWindowChanged: false, refreshDelay: 0.007, deliveryScheduled: false)
      == PointerMotionDeliveryPlan(shouldSchedule: true, delay: 0.007))
    #expect(pointerMotionDeliveryPlan(rawWindowChanged: false, refreshDelay: 0.007, deliveryScheduled: true)
      == PointerMotionDeliveryPlan(shouldSchedule: false, delay: 0.007))
  }

  @Test
  func laterWindowTopologyEventRefreshesInputTimestamp() {
    #expect(updatedWindowTopologyInputTimestamp(for: .windows, latestInputTimestamp: 20, previousTimestamp: 10) == 20)
    #expect(updatedWindowTopologyInputTimestamp(for: .focus, latestInputTimestamp: 30, previousTimestamp: 20) == 20)
  }

  @Test
  func nativeFocusEventInvalidatesCachedFocusedWindow() {
    let windowID = WindowID(rawValue: 42)
    #expect(nativeFocusedWindowIDAfterEvent(.focus, cachedWindowID: windowID) == nil)
    #expect(nativeFocusedWindowIDAfterEvent(.frame, cachedWindowID: windowID) == windowID)
    #expect(nativeFocusedWindowIDAfterEvent(.space, cachedWindowID: windowID) == windowID)
  }

  @Test
  func reliableObservationWatchdogsWaitForIdleButFallbacksStayImmediate() {
    #expect(reliableObservationRefreshInterval(reliableObservation: true)
      > reliableObservationRefreshInterval(reliableObservation: false))
    #expect(observationWatchdogReadyAt(deadline: 100, interval: 30, latestInputAt: 90) == 100)
    #expect(observationWatchdogReadyAt(deadline: 100, interval: 30, latestInputAt: 110) == 115)
    #expect(observationWatchdogReadyAt(deadline: 100, interval: 30, latestInputAt: 500) == 220)
    #expect(observationWatchdogReadyAt(deadline: 100, interval: 0.3, latestInputAt: 110) == 100)
  }

  @Test
  func watchdogsRestOnlyWhileNothingHappens() {
    var rest = ObservationWatchdogRest()
    var refreshes: [TimeInterval] = []
    func tick(until end: TimeInterval, changesAt: TimeInterval? = nil, eventCount: Int = 0, inputAt: TimeInterval = -1) {
      var now = (refreshes.last ?? 0) + 30
      while now <= end {
        if !rest.holds(at: now, eventCount: eventCount, latestInputAt: inputAt) {
          rest.recordRefresh(at: now, foundChange: now == changesAt, eventCount: eventCount, latestInputAt: inputAt)
          refreshes.append(now)
        }
        now += 30
      }
    }
    tick(until: 1_200)
    #expect(refreshes == [30, 60, 120, 240, 480, 780, 1_080])
    // Input, an event, or a change found brings the usual pace back.
    tick(until: 1_200, inputAt: 1_085)
    #expect(refreshes.suffix(3) == [1_110, 1_140, 1_170])
    tick(until: 1_350, inputAt: 1_085)
    #expect(refreshes.suffix(2) == [1_230, 1_350])
    tick(until: 1_410, eventCount: 1, inputAt: 1_085)
    #expect(refreshes.suffix(2) == [1_380, 1_410])
    tick(until: 1_530, changesAt: 1_440, eventCount: 1, inputAt: 1_085)
    #expect(refreshes.suffix(3) == [1_440, 1_470, 1_500])
  }

  @Test
  func unreliableCoverageImmediatelyClampsSnapshotWatchdogs() {
    #expect(boundedSnapshotRefreshDeadline(current: 15, now: 10, interval: 0.3, reset: false) == 10.3)
    #expect(boundedSnapshotRefreshDeadline(current: 10.1, now: 10, interval: 0.3, reset: false) == 10.1)
    #expect(boundedSnapshotRefreshDeadline(current: 10.1, now: 10, interval: 5, reset: true) == 15)
    #expect(boundedSnapshotRefreshDeadline(current: 9.9, now: 10, interval: 0.3, reset: true) == 10.3)
  }

  @Test
  func windowDiscoveryGetsThreeShortRetriesThenClearsOnSuccess() {
    #expect((0...3).map { unmatchedWindowRetryIsPending(attempts: $0) } == [true, true, true, false])
    var attempts: Int? = nil
    var history: [Int?] = []
    for _ in 0..<5 {
      attempts = updatedWindowListReadRetryAttempts(previousAttempts: attempts, readSucceeded: false)
      history.append(attempts)
    }
    #expect(history == [0, 1, 2, 3, 3])
    #expect(updatedWindowListReadRetryAttempts(previousAttempts: 3, readSucceeded: true) == nil)
    #expect(windowListRefreshInterval(hasPendingShortRetry: true, reliableTopologyObservation: true)
      < windowListRefreshInterval(hasPendingShortRetry: false, reliableTopologyObservation: false))
    #expect(windowListRefreshInterval(hasPendingShortRetry: false, reliableTopologyObservation: false)
      < windowListRefreshInterval(hasPendingShortRetry: false, reliableTopologyObservation: true))
  }

  @Test
  func partialNotificationBatchRollsBackSuccessfulRegistrations() {
    var removed: [String] = []
    let registered = registerNotificationBatch(notifications: ["moved", "resized"],
      add: { $0 == "moved" ? .success : .cannotComplete }, remove: { removed.append($0) })
    #expect(registered == .cannotComplete)
    #expect(removed == ["moved"])
  }

  @Test(arguments: [AXError.cannotComplete, .invalidUIElement]) @MainActor
  func windowObservationRecoversAfterTransientFailures(error: AXError) {
    let pid = ProcessInfo.processInfo.processIdentifier
    let watchdog = reliableObservationWatchdogInterval
    let window = AXUIElementCreateApplication(pid)
    var time: TimeInterval = 0
    var unavailable = true
    var frameAttempts = 0
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, _, notification, _ in
        if notification as String == kAXMovedNotification {
          frameAttempts += 1
          if unavailable { return error }
        }
        return .success
      },
      removeNotification: { _, _, _ in .success }
    )
    defer { monitor.stop() }
    for _ in 0..<notificationObservationMaxAttempts(for: .frame) {
      monitor.refresh(applications: [pid: [window]])
    }
    #expect(frameAttempts == notificationObservationMaxAttempts(for: .frame))
    #expect(monitor.hasReliableFrameCoverage() == false)
    #expect(monitor.observationCoverage.topologyWindows == 1)
    time = watchdog - 1
    monitor.refresh(applications: [pid: [window]])
    #expect(frameAttempts == notificationObservationMaxAttempts(for: .frame))
    time = watchdog
    monitor.refresh(applications: [pid: [window]])
    #expect(frameAttempts == notificationObservationMaxAttempts(for: .frame) + 1)
    unavailable = false
    time = watchdog + 1
    for _ in 0..<10 { monitor.refresh(applications: [pid: [window]]) }
    #expect(frameAttempts == notificationObservationMaxAttempts(for: .frame) + 1)
    time = 2 * watchdog
    monitor.refresh(applications: [pid: [window]])
    #expect(monitor.hasReliableFrameCoverage())
    #expect(frameAttempts == notificationObservationMaxAttempts(for: .frame) + 2)
    #expect(monitor.incompatibleNotificationProcessIDs.isEmpty)
  }

  @Test @MainActor
  func unsupportedWindowObservationDoesNotDisableItsSiblingOrKeepRetrying() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let unsupported = AXUIElementCreateApplication(-1)
    let sibling = AXUIElementCreateApplication(pid)
    var time: TimeInterval = 0
    var attempts = 0
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, element, notification, _ in
        if CFEqual(element, unsupported), notification as String == kAXMovedNotification {
          attempts += 1
          return .notificationUnsupported
        }
        return .success
      },
      removeNotification: { _, _, _ in .success }
    )
    defer { monitor.stop() }
    for _ in 0..<notificationObservationMaxAttempts(for: .frame) {
      monitor.refresh(applications: [pid: [unsupported, sibling]])
    }
    time = 300
    monitor.refresh(applications: [pid: [unsupported, sibling]])
    #expect(attempts == 1)
    #expect(monitor.observationCoverage.frameWindows == 1)
    #expect(monitor.observationCoverage.topologyWindows == 2)
    #expect(monitor.notificationObservationErrors(kind: .frame, processID: pid)
      == [AXError.notificationUnsupported.rawValue])
    monitor.refresh(applications: [pid: [sibling]])
    #expect(monitor.hasReliableFrameCoverage())
    #expect(monitor.incompatibleNotificationProcessIDs.isEmpty)
    #expect(monitor.notificationObservationFailureCountsValue.isEmpty)
  }

  @Test @MainActor
  func applicationObservationAlsoRecoversAfterBackoff() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let watchdog = reliableObservationWatchdogInterval
    let application = AXUIElementCreateApplication(pid)
    var time: TimeInterval = 0
    var attempts = 0
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, _, notification, _ in
        if notification as String == kAXFocusedWindowChangedNotification {
          attempts += 1
          if time < watchdog { return .cannotComplete }
        }
        return .success
      },
      removeNotification: { _, _, _ in .success }
    )
    defer { monitor.stop() }
    for delay in [0] + notificationObservationRetryDelays(for: .applicationTopology) {
      time += delay
      monitor.prepareForWindowDiscovery(processID: pid, application: application)
      monitor.refresh(applications: [pid: []])
    }
    #expect(attempts == notificationObservationMaxAttempts(for: .applicationTopology))
    #expect(monitor.observationCoverage.applicationObservers == 0)
    time += watchdog
    monitor.refresh(applications: [pid: []])
    #expect(monitor.observationCoverage.applicationObservers == 1)
    #expect(monitor.notificationObservationFailureCountsValue.isEmpty)
  }

  @Test @MainActor
  func applicationObservationOutlastsALaunchingAppNotReadyForAccessibility() {
    // Measured: launched apps refuse the subscription with cannotComplete for a few seconds.
    let pid = ProcessInfo.processInfo.processIdentifier
    let application = AXUIElementCreateApplication(pid)
    var time: TimeInterval = 0
    var attempts = 0
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, _, notification, _ in
        if notification as String == kAXFocusedWindowChangedNotification {
          attempts += 1
          if time < 3 { return .cannotComplete }
        }
        return .success
      },
      removeNotification: { _, _, _ in .success }
    )
    defer { monitor.stop() }
    while time < 5, monitor.observationCoverage.applicationObservers == 0 {
      monitor.prepareForWindowDiscovery(processID: pid, application: application)
      time += 0.05
    }
    #expect(monitor.observationCoverage.applicationObservers == 1)
    #expect(time < 4)
    #expect(attempts <= notificationObservationMaxAttempts(for: .applicationTopology))
  }

  @Test @MainActor
  func observationOfAnUnresponsiveApplicationIsBoundedByTheReadTimeout() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let window = AXUIElementCreateApplication(-2)
    let defaultTimeout: TimeInterval = 1.5
    var timeouts: [CFHashCode: Float] = [:]
    var time: TimeInterval = 0
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, element, _, _ in
        // A stopped app answers nothing: each call waits out the element's messaging timeout.
        let timeout = timeouts[CFHash(element)] ?? 0
        time += timeout > 0 ? TimeInterval(timeout) : defaultTimeout
        return .cannotComplete
      },
      removeNotification: { _, _, _ in .success },
      messagingTimeoutAccess: AXMessagingTimeoutAccess { timeouts[CFHash($0)] = $1 }
    )
    defer { monitor.stop() }
    monitor.refresh(applications: [pid: [window]])
    // One application, one topology and one frame subscription, each failing at the first call.
    #expect(time <= 3 * TimeInterval(observerSubscriptionTimeoutSeconds) + 0.001)
  }

  @Test @MainActor
  func unansweredApplicationIsAskedOncePerRetryAndFullyObservedAfterRecovery() {
    let hung = ProcessInfo.processInfo.processIdentifier
    let healthy = getppid()
    let windows = (1...10).map { AXUIElementCreateApplication(pid_t(-$0)) }
    let healthyWindow = AXUIElementCreateApplication(-100)
    let healthyElements = [AXUIElementCreateApplication(healthy), healthyWindow]
    var time: TimeInterval = 0
    var answers = false
    var calls = 0
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, element, _, _ in
        guard !healthyElements.contains(element) else { return .success }
        calls += 1
        if answers { return .success }
        time += TimeInterval(observerSubscriptionTimeoutSeconds)
        return .cannotComplete
      },
      removeNotification: { _, _, _ in .success },
      awaitAnswer: { _, _ in }
    )
    defer { monitor.stop() }
    let applications = [hung: windows, healthy: [healthyWindow]]
    monitor.refresh(applications: applications)
    #expect(calls == 1)
    #expect(monitor.processIDsWithoutReliableTopologyCoverage(activeProcessIDs: [hung, healthy]) == [hung])
    #expect(monitor.processIDsWithoutReliableFrameCoverage == [hung])
    #expect(monitor.incompatibleNotificationProcessIDs.isEmpty)
    while time < 30 {
      monitor.prepareForWindowDiscovery(processID: hung, application: AXUIElementCreateApplication(hung))
      monitor.refresh(applications: applications)
      time += 0.3
    }
    #expect(calls == notificationObservationMaxAttempts(for: .applicationTopology))
    // Only the application was asked: no window counts as failing.
    #expect(Set(monitor.notificationObservationFailureCountsValue.keys) == [.applicationTopology])

    answers = true
    time += reliableObservationWatchdogInterval
    monitor.refresh(applications: applications)
    #expect(monitor.processIDsWithoutReliableTopologyCoverage(activeProcessIDs: [hung, healthy]).isEmpty)
    #expect(monitor.hasReliableFrameCoverage())
    #expect(monitor.observationCoverage.topologyWindows == 11)
    #expect(monitor.incompatibleNotificationProcessIDs.isEmpty)
  }

  /// Discovery waits off the main thread for a launching app to answer. One that never does must not make
  /// the main thread wait too, nor hold the other apps' discovery for the full launch wait each time.
  @Test @MainActor
  func applicationThatLetTheLaunchWaitRunOutIsNotAskedOnTheMainThread() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let application = AXUIElementCreateApplication(pid)
    var time: TimeInterval = 0
    var calls = 0
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, _, _, _ in calls += 1; return .success },
      removeNotification: { _, _, _ in .success }, awaitAnswer: { _, _ in })
    defer { monitor.stop() }
    @MainActor func discover(_ answer: AXError, waited: TimeInterval) {
      monitor.recordWindowDiscoveryAnswer(answer, waited: waited, processID: pid, application: application)
      monitor.prepareForWindowDiscovery(processID: pid, application: application)
    }
    #expect(monitor.windowDiscoveryAnswerTimeout(pid) == launchAnswerTimeoutSeconds)
    time = 0.5
    discover(.cannotComplete, waited: 0.5)
    #expect(calls == 0 && monitor.windowDiscoveryAnswerTimeout(pid) == nil)
    time += notificationObservationRetryDelays(for: .applicationTopology)[0]
    #expect(monitor.windowDiscoveryAnswerTimeout(pid) == observerSubscriptionTimeoutSeconds)
    // It answers at last; an app refusing at once only launches, and is subscribed to as before.
    discover(.cannotComplete, waited: 0.01)
    #expect(calls == 3 && monitor.observationCoverage.applicationObservers == 1)
    #expect(monitor.notificationObservationFailureCountsValue.isEmpty)
  }

  @Test @MainActor
  func applicationThatHangsOnceObservedIsNotAskedForItsOtherWindows() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let windows = (1...6).map { AXUIElementCreateApplication(pid_t(-$0)) }
    var time: TimeInterval = 0
    var answers = true
    var added: [AXUIElement] = []
    var removed: [AXUIElement] = []
    func answer() -> AXError {
      if answers { return .success }
      time += TimeInterval(observerSubscriptionTimeoutSeconds)
      return .cannotComplete
    }
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, element, _, _ in added.append(element); return answer() },
      removeNotification: { _, element, _ in removed.append(element); return answer() }
    )
    defer { monitor.stop() }
    monitor.refresh(applications: [pid: Array(windows[..<3])])
    answers = false
    added = []
    // Three new windows to observe, three old ones no longer needing frames.
    func refresh() {
      monitor.refresh(applications: [pid: windows], requiredFrameWindows: [pid: Array(windows[3...])])
    }
    refresh()
    #expect(added == [windows[3]])
    #expect(removed.isEmpty)
    // Past its three attempts the first new window waits for the watchdog interval.
    while added.count < 3 { time += 0.3; refresh() }
    #expect(added == Array(repeating: windows[3], count: 3))
    #expect(monitor.processIDsWithoutReliableFrameCoverage == [pid])

    answers = true
    // Recovery is noticed at the next retry, and the window that timed out is asked again right after.
    for _ in 0..<2 { time += 1; refresh() }
    #expect(monitor.hasReliableFrameCoverage())
    #expect(monitor.observationCoverage.topologyWindows == 6)
    #expect(monitor.notificationObservationFailureCountsValue.isEmpty)
    #expect(Set(removed) == Set(windows[..<3]))
  }

  @Test @MainActor
  func timeoutInTheMiddleOfABatchStopsEveryFurtherCall() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let window = AXUIElementCreateApplication(-1)
    var time: TimeInterval = 0
    var hung = true
    var calls: [String] = []
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, _, notification, _ in
        calls.append(notification as String)
        guard hung, notification as String == kAXMainWindowChangedNotification else { return .success }
        time += TimeInterval(observerSubscriptionTimeoutSeconds)
        return .cannotComplete
      },
      removeNotification: { _, _, _ in calls.append("removed"); return .success }
    )
    defer { monitor.stop() }
    monitor.refresh(applications: [pid: [window]])
    #expect(calls == [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification])
    #expect(monitor.observationCoverage.applicationObservers == 0)
    hung = false
    time += 0.25
    monitor.refresh(applications: [pid: [window]])
    #expect(monitor.observationCoverage.applicationObservers == 1)
    #expect(monitor.hasReliableFrameCoverage())
  }

  /// Apps hang, answer slowly, refuse, recover, open and close windows and quit in a fixed random order.
  /// A call that timed out still lands once the app runs again, as measured on a stopped process.
  @Test(arguments: [6, 7, 9, 11] as [UInt64]) @MainActor
  func observationStaysTruthfulWhileAppsHangRecoverAndQuit(seed: UInt64) {
    enum State { case prompt, slow, refusing, hung }
    struct Registration: Hashable { let element: AXUIElement; let name: String }
    var state = seed
    func random(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
    let timeout = TimeInterval(observerSubscriptionTimeoutSeconds)
    let retryDelays = notificationObservationRetryDelays(for: .applicationTopology) + [reliableObservationWatchdogInterval]
    let topology = [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification]
    let frame = [kAXMovedNotification, kAXResizedNotification]
    let application = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification]
    var time: TimeInterval = 100
    var states: [pid_t: State] = [900_001: .prompt, 900_002: .prompt, 900_003: .prompt]
    var windows: [pid_t: [AXUIElement]] = [:]
    var framed: [pid_t: Set<AXUIElement>] = [:]
    var owners: [AXUIElement: pid_t] = [:]
    var registered = Set<Registration>()
    var undelivered: [pid_t: [(add: Bool, Registration)]] = [:]
    var hangTimeouts: [pid_t: Int] = [:]
    var notBefore: [pid_t: TimeInterval] = [:]
    var answersSince: [pid_t: TimeInterval] = [:]
    var nextWindow: pid_t = -2
    var awaited: [pid_t: [(until: TimeInterval, answered: @MainActor @Sendable () -> Void)]] = [:]
    for processID in states.keys {
      owners[AXUIElementCreateApplication(processID)] = processID
      answersSince[processID] = time
    }
    func call(_ element: AXUIElement, _ name: CFString, add: Bool) -> AXError {
      let processID = owners[element]!, registration = Registration(element: element, name: name as String)
      #expect(time >= notBefore[processID] ?? 0, "seed \(seed): \(processID) asked before its retry")
      func land() { if add { registered.insert(registration) } else { registered.remove(registration) } }
      switch states[processID]! {
      case .refusing: return .cannotComplete
      case .slow, .prompt:
        if states[processID] == .slow { time += 0.1 }
        let known = registered.contains(registration)
        land()
        return add ? (known ? .notificationAlreadyRegistered : .success) : (known ? .success : .notificationNotRegistered)
      case .hung:
        time += timeout
        undelivered[processID, default: []].append((add, registration))
        // Earlier hangs may only lengthen this wait.
        notBefore[processID] = time + retryDelays[min(hangTimeouts[processID] ?? 0, retryDelays.count - 1)]
        hangTimeouts[processID, default: 0] += 1
        return .cannotComplete
      }
    }
    func change(_ processID: pid_t, to new: State) {
      if states[processID] == .hung, new != .hung {
        for (add, registration) in undelivered.removeValue(forKey: processID) ?? [] {
          if add { registered.insert(registration) } else { registered.remove(registration) }
        }
        notBefore[processID] = nil
        hangTimeouts[processID] = nil
      }
      let answered = states[processID] == .prompt || states[processID] == .slow
      let answers = new == .prompt || new == .slow
      states[processID] = new
      if !answers { answersSince[processID] = nil } else if !answered { answersSince[processID] = time }
    }
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, desktopSessionStateProvider: { .active }, now: { time },
      addNotification: { _, element, name, _ in call(element, name, add: true) },
      removeNotification: { _, element, name in call(element, name, add: false) },
      awaitAnswer: { awaited[$0, default: []].append((time + reliableObservationWatchdogInterval, $1)) }
    )
    defer { monitor.stop() }
    var running = Set(states.keys)
    func complete(_ element: AXUIElement, _ names: [String]) -> Bool {
      names.allSatisfy { registered.contains(Registration(element: element, name: $0)) }
    }
    func check() {
      let uncoveredTopology = monitor.processIDsWithoutReliableTopologyCoverage(activeProcessIDs: running)
      let uncoveredFrames = monitor.processIDsWithoutReliableFrameCoverage
      var actual = (applications: 0, topology: 0, frames: 0)
      for processID in running {
        let element = AXUIElementCreateApplication(processID)
        let own = windows[processID] ?? [], ownFramed = framed[processID] ?? []
        let topologyDone = own.filter { complete($0, topology) }.count
        let framesDone = ownFramed.filter { complete($0, frame) }.count
        actual.applications += complete(element, application) ? 1 : 0
        actual.topology += topologyDone
        actual.frames += framesDone
        if !uncoveredTopology.contains(processID) {
          #expect(complete(element, application) && topologyDone == own.count, "seed \(seed): false topology coverage")
        }
        if !uncoveredFrames.contains(processID) {
          #expect(framesDone == ownFramed.count, "seed \(seed): false frame coverage")
        }
        // Main's own bound: the longest retry, then the refresh that follows.
        if let since = answersSince[processID], time - since > reliableObservationWatchdogInterval + 3 {
          #expect(!uncoveredTopology.contains(processID) && !uncoveredFrames.contains(processID),
            "seed \(seed): \(processID) still uncovered \(time - since) s after it answered")
          let obsolete = own.filter { window in
            !ownFramed.contains(window)
              && frame.contains { registered.contains(Registration(element: window, name: $0)) }
          }
          #expect(obsolete.isEmpty, "seed \(seed): obsolete registration kept")
        }
      }
      let reported = monitor.observationCoverage
      #expect(reported.applicationObservers <= actual.applications)
      #expect(reported.topologyWindows <= actual.topology)
      #expect(reported.frameWindows <= actual.frames)
    }
    func step(_ changes: Bool) {
      for processID in running where states[processID] != .hung {
        for request in awaited.removeValue(forKey: processID) ?? []
        where answersSince[processID] != nil && time < request.until {
          notBefore[processID] = nil
          request.answered()
        }
      }
      if changes {
        let processID = pid_t(900_001 + random(3))
        switch random(40) {
        case 0...3: change(processID, to: .hung)
        case 4: change(processID, to: .slow)
        case 5: change(processID, to: .refusing)
        case 6...9: change(processID, to: .prompt)
        case 10...13:
          let window = AXUIElementCreateApplication(nextWindow)
          nextWindow -= 1
          owners[window] = processID
          windows[processID, default: []].append(window)
          framed[processID, default: []].insert(window)
        case 14, 15:
          guard let window = windows[processID]?.popLast() else { break }
          framed[processID]?.remove(window)
          registered = registered.filter { $0.element != window }
        case 16...23:
          guard let all = windows[processID], !all.isEmpty else { break }
          let window = all[random(all.count)]
          if framed[processID]?.remove(window) == nil { framed[processID, default: []].insert(window) }
        case 24:
          // The app quits, then a new process starts under its identifier.
          for window in windows.removeValue(forKey: processID) ?? [] {
            registered = registered.filter { $0.element != window }
          }
          let element = AXUIElementCreateApplication(processID)
          registered = registered.filter { $0.element != element }
          framed[processID] = nil
          undelivered[processID] = nil
          awaited[processID] = nil
          running.remove(processID)
          refresh()
          change(processID, to: .prompt)
          answersSince[processID] = time
          running.insert(processID)
        case 25:
          monitor.resetAccessibilityObservers()
          registered = []
          undelivered = [:]
          notBefore = [:]
          hangTimeouts = [:]
          for processID in answersSince.keys { answersSince[processID] = time }
        default: break
        }
        monitor.prepareForWindowDiscovery(processID: processID, application: AXUIElementCreateApplication(processID))
      }
      refresh()
      check()
      time += 0.3
    }
    func refresh() {
      monitor.refresh(
        applications: Dictionary(uniqueKeysWithValues: running.map { ($0, windows[$0] ?? []) }),
        requiredFrameWindows: Dictionary(uniqueKeysWithValues: running.map { ($0, Array(framed[$0] ?? [])) }))
    }
    for round in 0..<10 {
      for _ in 0..<40 { step(true) }
      for processID in states.keys { change(processID, to: .prompt) }
      // The first round refreshes all along the longest retry; the others jump over it.
      if round != 0 {
        for _ in 0..<5 { step(false) }
        time += reliableObservationWatchdogInterval
      }
      for _ in 0..<(round == 0 ? 120 : 15) { step(false) }
    }
    #expect(monitor.hasReliableFrameCoverage())
    #expect(monitor.processIDsWithoutReliableTopologyCoverage(activeProcessIDs: running).isEmpty)
  }

  @Test @MainActor
  func windowRequiredAgainWhileItsRemovalWaitsStaysRegistered() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let window = AXUIElementCreateApplication(-1)
    var time: TimeInterval = 0
    var hung = false
    var calls: [String] = []
    func answer(_ call: String) -> AXError {
      calls.append(call)
      if hung { time += TimeInterval(observerSubscriptionTimeoutSeconds) }
      return hung ? .cannotComplete : .success
    }
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, _, name, _ in answer("add \(name)") },
      removeNotification: { _, _, name in answer("remove \(name)") }
    )
    defer { monitor.stop() }
    monitor.refresh(applications: [pid: [window]])
    calls = []
    hung = true
    monitor.refresh(applications: [pid: [window]], requiredFrameWindows: [pid: []])
    #expect(calls == ["remove \(kAXMovedNotification)"])
    monitor.refresh(applications: [pid: [window]])
    #expect(!monitor.hasReliableFrameCoverage())
    hung = false
    for _ in 0..<5 {
      time += 1
      monitor.refresh(applications: [pid: [window]])
    }
    #expect(monitor.hasReliableFrameCoverage())
    #expect(calls.dropFirst() == ["add \(kAXMovedNotification)", "add \(kAXResizedNotification)"])
  }

  @Test @MainActor
  func answerEndsTheLongRetryAtOnceButNeverTwiceInARow() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let window = AXUIElementCreateApplication(-1)
    var time: TimeInterval = 0
    var hung = true
    var calls = 0
    var events = 0
    var awaited: [@MainActor @Sendable () -> Void] = []
    let monitor = PlatformEventMonitor(
      handler: { kind, processID in if kind == .windows, processID == pid { events += 1 } }, now: { time },
      addNotification: { _, _, _, _ in
        calls += 1
        if hung { time += TimeInterval(observerSubscriptionTimeoutSeconds) }
        return hung ? .cannotComplete : .success
      },
      removeNotification: { _, _, _ in .success },
      awaitAnswer: { awaited.append($1) }
    )
    defer { monitor.stop() }
    func refresh(for duration: TimeInterval) {
      let end = time + duration
      while time < end {
        time += 0.3
        monitor.refresh(applications: [pid: [window]])
      }
    }
    refresh(for: 12)
    #expect(awaited.count == 1)
    calls = 0
    // The app answers the request, yet subscribing still times out: one early retry, then the full wait.
    awaited.removeFirst()()
    refresh(for: 20)
    #expect(calls == 1)
    #expect(awaited.isEmpty)
    refresh(for: 12)
    #expect(calls == 2)
    hung = false
    awaited.removeFirst()()
    #expect(events == 2)
    refresh(for: 0.3)
    #expect(monitor.hasReliableFrameCoverage())
    #expect(monitor.observationCoverage.applicationObservers == 1)
  }

  @Test @MainActor
  func aHangEndedWithoutANewSubscriptionLeavesTheNextOneItsShortRetries() throws {
    let pid = ProcessInfo.processInfo.processIdentifier
    let window = AXUIElementCreateApplication(-1), opened = AXUIElementCreateApplication(-2)
    var time: TimeInterval = 0
    var hung = false
    var awaited: [@MainActor @Sendable () -> Void] = []
    func answer() -> AXError {
      if hung { time += TimeInterval(observerSubscriptionTimeoutSeconds) }
      return hung ? .cannotComplete : .success
    }
    let monitor = PlatformEventMonitor(
      handler: { _, _ in }, now: { time },
      addNotification: { _, _, _, _ in answer() },
      removeNotification: { _, _, _ in answer() },
      awaitAnswer: { awaited.append($1) }
    )
    defer { monitor.stop() }
    monitor.refresh(applications: [pid: [window]])
    // The app hangs with nothing left to ask but an obsolete frame subscription to remove.
    hung = true
    for _ in 0..<100 where awaited.isEmpty {
      time += 0.3
      monitor.refresh(applications: [pid: [window]], requiredFrameWindows: [pid: []])
    }
    hung = false
    let answered = try #require(awaited.first)
    answered()
    monitor.refresh(applications: [pid: [window]], requiredFrameWindows: [pid: []])

    hung = true
    monitor.refresh(applications: [pid: [window, opened]], requiredFrameWindows: [pid: []])
    hung = false
    time += 1
    monitor.refresh(applications: [pid: [window, opened]], requiredFrameWindows: [pid: []])
    #expect(monitor.observationCoverage.topologyWindows == 2)
  }

  @Test @MainActor
  func busyApplicationStillSubscribesWithinTheSubscriptionTimeout() {
    let pid = ProcessInfo.processInfo.processIdentifier
    var timeouts: [CFHashCode: Float] = [:]
    let monitor = PlatformEventMonitor(
      handler: { _, _ in },
      addNotification: { _, element, _, _ in
        // A busy but live app answers after 100 ms.
        (timeouts[CFHash(element)] ?? 0) >= 0.1 ? .success : .cannotComplete
      },
      removeNotification: { _, _, _ in .success },
      messagingTimeoutAccess: AXMessagingTimeoutAccess { timeouts[CFHash($0)] = $1 }
    )
    defer { monitor.stop() }
    monitor.refresh(applications: [pid: []])
    #expect(monitor.observationCoverage.applicationObservers == 1)
  }

  /// A fullscreen slot takes the keyboard by bringing Defi to the front. Read as a focus change, it waited
  /// up to 2 s for a managed window to confirm it, reading the desktop all along.
  @Test @MainActor
  func defiInFrontForItsOwnCardLeavesNoFocusToResolve() {
    _ = NSApplication.shared  // Without it macOS gives this process no NSRunningApplication identity.
    var events: [PlatformEventKind] = [], ownActivations = 0
    let tracker = UserInputTracker()
    let monitor = PlatformEventMonitor(handler: { kind, _ in events.append(kind) }, userInputTracker: tracker,
      ownActivationHandler: { ownActivations += 1 })
    monitor.start()
    defer { monitor.stop() }
    events = []
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
      userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
    #expect(events.isEmpty && ownActivations == 1)
    #expect(tracker.activeProcessID == getpid())
    #expect(tracker.pendingApplicationActivation(frontmostProcessID: getpid()) == nil)
  }

  @Test
  func applicationObserverIsPreparedBeforeInitialWindowDiscovery() {
    var actions: [String] = []
    let windows = applicationWindowsAfterPreparingTopologyObservation(
      prepareObservation: { actions.append("observe") },
      copyWindows: { actions.append("copy"); return [] })
    #expect(actions == ["observe", "copy"])
    #expect(windows?.isEmpty == true)
  }

  @Test
  func topologyCoverageIncludesFirstSeenMinimizedWindows() {
    let current = AXUIElementCreateApplication(101), minimized = AXUIElementCreateApplication(202)
    let firstSeenMinimized = AXUIElementCreateApplication(303), unmanagedAuxiliary = AXUIElementCreateApplication(404)
    let required = requiredTopologyWindows(
      applicationWindows: [7: [current, minimized, firstSeenMinimized, unmanagedAuxiliary]],
      managedWindows: [7: [current]], previouslyManagedWindows: [7: [current, minimized]],
      minimizedWindows: [7: [minimized, firstSeenMinimized]])[7] ?? []
    #expect(required.count == 3)
    for element in [current, minimized, firstSeenMinimized] { #expect(required.contains { CFEqual($0, element) }) }
    #expect(!required.contains { CFEqual($0, unmanagedAuxiliary) })
  }

  @Test
  func topologyCoverageRetainsUnobservedWindowUntilResolvedOrRemoved() {
    let current = AXUIElementCreateApplication(101), minimized = AXUIElementCreateApplication(202)
    let unresolved = topologyWindowsRequiringCoverage(requested: [current], previouslyRequired: [current, minimized],
      observed: [current], applicationWindows: [current, minimized])
    #expect(unresolved.count == 2 && unresolved.contains { CFEqual($0, minimized) })
    let resolved = topologyWindowsRequiringCoverage(requested: [current], previouslyRequired: unresolved,
      observed: [current, minimized], applicationWindows: [current, minimized])
    #expect(resolved.count == 1 && resolved.contains { CFEqual($0, current) })
    let removed = topologyWindowsRequiringCoverage(requested: [current], previouslyRequired: unresolved,
      observed: [current], applicationWindows: [current])
    #expect(removed.count == 1 && removed.contains { CFEqual($0, current) })
  }

  @Test
  func frameCoverageIncludesFirstSeenTransientGeometry() {
    let current = AXUIElementCreateApplication(101), transient = AXUIElementCreateApplication(202)
    let neverManaged = AXUIElementCreateApplication(303)
    let required = frameWindowsRequiringCoverage(requested: [current], transientGeometry: [transient, neverManaged],
      applicationWindows: [current, transient, neverManaged])
    #expect(required.count == 3)
    for element in [current, transient, neverManaged] { #expect(required.contains { CFEqual($0, element) }) }
    let noLongerTransient = frameWindowsRequiringCoverage(requested: [current], transientGeometry: [],
      applicationWindows: [current, transient, neverManaged])
    #expect(noLongerTransient.count == 1 && noLongerTransient.contains { CFEqual($0, current) })
  }

  @Test(arguments: [true, false]) @NavigationActor
  func frameRefreshTargetsTheOwningProcessOrFallsBackToAFullSnapshot(known: Bool) {
    let platform = MacOSPlatform()
    let windowID = WindowID(rawValue: 42)
    if known { platform.processIDs[windowID] = 101 }
    platform.requestFrameRefresh(for: windowID)
    let pending = platform.snapshotEngine.pendingObservations
    #expect(pending.framePending)
    #expect(pending.frameProcessIDs == (known ? [101] : []))
    #expect(pending.frameWindowIDs == [windowID])
    #expect(pending.frameRequiresFullSnapshot == !known)
    #expect(!pending.frameIncludesUnscopedRefresh)
  }

  @Test(arguments: [false, true]) @MainActor
  func resumingFrameNotificationsForcesFreshProcessReads(unknownScope: Bool) async {
    let platform = await MacOSPlatform()
    let eventMonitor = PlatformEventMonitor(handler: { _, _ in })
    platform.eventMonitor = eventMonitor
    platform.lastSnapshotProcessIDs = [101, 202]
    let windowID = WindowID(rawValue: 42)
    platform.processIDs[windowID] = 101
    platform.frameCommitExpectations[windowID] = FrameCommitExpectation(
      from: Rect(x: 0, y: 0, width: 100, height: 100),
      target: Rect(x: 100, y: 0, width: 100, height: 100),
      issuedAt: 1,
      deadline: 2,
      observedAt: nil
    )
    platform.presentSetFrameNotificationsEnabled(false)
    let revisions = platform.snapshotEngine.preparedWindowReadRevisions
    eventMonitor.recordSuppressedFrameNotification(processID: 202)
    if unknownScope { eventMonitor.recordSuppressedFrameNotification(processID: nil) }

    platform.presentSetFrameNotificationsEnabled(true)

    #expect(platform.snapshotEngine.pendingObservations.framePending)
    #expect(platform.snapshotEngine.pendingObservations.frameProcessIDs == [101, 202])
    #expect(platform.snapshotEngine.pendingObservations.frameRequiresFullSnapshot == unknownScope)
    #expect(platform.snapshotEngine.pendingObservations.frameWindowIDs == [windowID])
    #expect(platform.snapshotEngine.preparedWindowReadRevisions.invalidatedProcessIDs(
      since: revisions, candidates: [101, 202, 303]
    ) == (unknownScope ? [101, 202, 303] : [101, 202]))
  }

  @Test
  func applicationFactsReadDuringATerminationAreNotKept() {
    let engine = makeTestEngine()
    let alive = RunningApplicationFacts(terminated: false, regular: true, bundleIdentifier: "app", localizedName: "App")
    var reads = 0
    engine.readApplicationFacts = { processID, _ in
      reads += 1
      // The process quits while the snapshot reads it.
      if reads == 1 { engine.recordObservation(.applicationTerminated, processID: processID) }
      return alive
    }
    _ = engine.applicationFacts(42, nil, refresh: false)
    _ = engine.applicationFacts(42, nil, refresh: false)
    #expect(reads == 2)
  }

  @Test
  func processesThatQuitAreForgotten() {
    let engine = makeTestEngine(), own = ProcessInfo.processInfo.processIdentifier
    // Past the largest process ID macOS gives.
    for processID in pid_t(200_000)..<200_256 {
      _ = engine.applicationFacts(processID, nil, refresh: false)
      engine.recordObservation(.applicationTerminated, processID: processID + 1000)
    }
    _ = engine.applicationFacts(own, .current, refresh: false)
    engine.withLockedStorage {
      #expect(Set($0.applicationFacts.keys) == [own])
      #expect($0.terminatedProcessIDs == [201_255])
    }
    let input = UserInputTracker()
    for processID in [own, 200_001, 200_002, 200_003] { input.activeProcessID = processID }
    #expect(Set(input.snapshot.activeSince.keys) == [own, 200_002, 200_003])
  }

  @Test
  func applicationFactsStayUntilAnEventNamesTheProcess() throws {
    let engine = makeTestEngine()
    let own = getpid()
    let other = try #require(NSWorkspace.shared.runningApplications.first { $0.processIdentifier != own })
    let first = engine.applicationFacts(own, .current, refresh: false)
    // Cached: another application object for the same process is not read.
    #expect(engine.applicationFacts(own, other, refresh: false) == first)
    engine.recordObservation(.frame, processID: own)
    #expect(engine.applicationFacts(own, other, refresh: false) == first)
    #expect(engine.applicationFacts(own, other, refresh: true)?.bundleIdentifier == other.bundleIdentifier)
    engine.recordObservation(.focus, processID: own)
    #expect(engine.applicationFacts(own, .current, refresh: false) == first)
  }

  @Test
  func enhancedUserInterfaceIsReadAgainOnceAnEventNamesTheProcess() {
    let engine = makeTestEngine()
    engine.enhancedUIByProcess = [41: false, 42: false]
    engine.recordObservation(.frame, processID: 41)
    #expect(engine.enhancedUIByProcess == [41: false, 42: false])
    // An assistive app turns the flag on as an app activates, after Defi read it.
    engine.recordObservation(.focus, processID: 41)
    #expect(engine.enhancedUIByProcess == [42: false])
    // Defi turned the flag off for its own frame write and will turn it back on.
    engine.enhancedUIByProcess[43] = true
    engine.frameCoordinator.deferredEnhancedUIRestores[43] = (1, AXUIElementCreateApplication(43), true)
    engine.recordObservation(.focus, processID: 43)
    engine.recordObservation(.focus, processID: nil)
    #expect(engine.enhancedUIByProcess == [43: true])
  }

  @Test
  func unscopedFrameEventCannotBeNarrowedByALaterWindowEvent() {
    let engine = makeTestEngine()
    engine.recordObservation(.frame, processID: 101)
    engine.recordObservation(.frame, processID: 101, windowID: WindowID(rawValue: 42))
    #expect(engine.consumeObservations().frameIncludesUnscopedRefresh)
    #expect(!engine.pendingObservations.frameIncludesUnscopedRefresh)
  }

  @Test(arguments: [PlatformEventKind.focus, .mainWindow])
  func ownFocusEchoLeavesTheApplicationWindowListAlone(kind: PlatformEventKind) {
    let engine = makeTestEngine()
    let focused = WindowID(rawValue: 42)
    engine.internalFocusSuppressions[focused] = InternalFocusSuppression(
      requestID: 1, deadline: .infinity, maximumInputTimestamp: 0)
    engine.recordObservation(kind, processID: 7, windowID: focused)
    #expect(!engine.consumeObservations().topologyPending)
    engine.recordObservation(kind, processID: 7, windowID: WindowID(rawValue: 43))
    #expect(engine.consumeObservations().topologyProcessIDs == [7])
    engine.lastHiddenWindowIDs = [focused]
    engine.recordObservation(kind, processID: 7, windowID: focused)
    #expect(engine.consumeObservations().topologyPending)
  }

  @Test(
    arguments: [
      (PlatformEventKind.applicationTerminated, pid_t(42), WindowSnapshotInvalidation.process(42)),
      (.applicationTerminated, nil, .full),
      (.windows, 7, .process(7)),
      (.windows, nil, .full),
      (.mainWindow, 7, .process(7)),
      (.application, 7, .process(7)),
      (.application, nil, .full),
      (.applicationVisibility, 7, .process(7)),
      (.applicationVisibility, nil, .full),
      (.focus, 7, .process(7)),
      (.focus, nil, .full),
      (.space, nil, .full),
    ] as [(PlatformEventKind, pid_t?, WindowSnapshotInvalidation)]
  )
  func windowTopologyUsesPIDButGeneralApplicationEventsStayGlobal(
    kind: PlatformEventKind,
    processID: pid_t?,
    expected: WindowSnapshotInvalidation
  ) {
    #expect(windowSnapshotInvalidation(for: kind, processID: processID) == expected)
  }

  @Test @MainActor
  func onlyPointerTravelBeyondAClickJitterCountsAsADrag() throws {
    let monitor = PlatformEventMonitor(handler: { _, _ in })
    func travelled() -> Bool { leftPressPointerTravelled.load(ordering: .relaxed) }
    func send(_ type: NSEvent.EventType, x: Double) throws {
      monitor.handleMouseEvent(try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 500),
        modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
    }
    try send(.leftMouseDown, x: 500)
    try send(.leftMouseDragged, x: 500 + leftPressDragThreshold - 1)
    #expect(!travelled(), "A click's jitter is no drag")
    try send(.leftMouseDragged, x: 500 + leftPressDragThreshold + 1)
    try send(.leftMouseUp, x: 500 + leftPressDragThreshold + 1)
    #expect(travelled(), "The release still sees the drag")
    try send(.leftMouseDown, x: 500)
    #expect(!travelled(), "The next press starts afresh")
  }

  @Test @MainActor
  func onlyTheSecondPressOfAPlainDoubleClickIsReported() throws {
    var reported: [WindowID] = []
    let monitor = PlatformEventMonitor(handler: { _, _ in }, doubleClickHandler: { id, _ in reported.append(id) })
    func press(_ clicks: Int, _ modifiers: NSEvent.ModifierFlags = []) throws {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: modifiers,
          timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)?.cgEvent)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: 42)
        monitor.handleMouseEvent(try #require(NSEvent(cgEvent: event)))
      }
    }
    try press(1)
    try press(2, .command)
    try press(3)
    #expect(reported.isEmpty)
    try press(2)
    #expect(reported == [WindowID(rawValue: 42)])
  }

  @Test @MainActor
  func aDragThatMovesNoWindowSynchronizesAtABoundedRate() throws {
    var clock = 100.0, movesWindow = false
    var events: [PlatformEventKind] = []
    let monitor = PlatformEventMonitor(handler: { kind, _ in events.append(kind) }, now: { clock })
    monitor.leftPressMovesWindow = { movesWindow }
    func send(_ type: NSEvent.EventType) throws {
      monitor.handleMouseEvent(try #require(NSEvent.mouseEvent(with: type, location: .zero,
        modifierFlags: [], timestamp: clock, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
    }
    func drag(events count: Int, hz: Double = 120, reporting extra: PlatformEventKind? = nil) throws {
      for _ in 0..<count {
        clock += 1 / hz
        if let extra { monitor.handler(extra, 7) }
        try send(.leftMouseDragged)
      }
    }
    func count(_ kind: PlatformEventKind) -> Int { events.count { $0 == kind } }

    try send(.leftMouseDown)
    try drag(events: 1)
    #expect(events == [.mouse], "The first drag event synchronizes at once")
    try drag(events: 240)
    #expect((36...41).contains(count(.mouse)), "2 s at 120 Hz: \(count(.mouse))")
    try drag(events: 1)
    events = []
    try send(.leftMouseUp)
    #expect(events == [.mouse, .mouseRelease], "The release synchronizes, however recent the last one")

    // Two quick drags: the second starts within the interval of the first.
    clock += 0.004
    try send(.leftMouseDown)
    events = []
    try drag(events: 1)
    #expect(events == [.mouse])

    // An app's own reports are never held back.
    events = []
    try drag(events: 12, reporting: .frame)
    #expect(count(.frame) == 12 && count(.mouse) <= 3)

    events = []
    movesWindow = true
    try drag(events: 120)
    #expect(count(.mouse) == 120, "Every event from the moment the window is known to move")
  }

  @Test
  func mouseGestureSynchronizesOnlyWhileDraggingAndEndsOnRelease() {
    typealias Actions = MouseGestureEventNormalizer.Actions
    var click = MouseGestureEventNormalizer()
    let press = click.actions(for: .leftMouseDown)
    #expect(press == Actions(refreshBorderStacking: true, startsGesture: true))
    let clickUp = click.actions(for: .leftMouseUp)
    #expect(!clickUp.needsGestureSynchronization)
    #expect(clickUp.endsFocusInteraction)
    #expect(!platformEventCancelsMouseAnimation(.mouseRelease))
    #expect(platformEventCancelsMouseAnimation(.mouse))

    var drag = MouseGestureEventNormalizer()
    _ = drag.actions(for: .leftMouseDown)
    let synchronizes = [drag.actions(for: .leftMouseDragged), drag.actions(for: .leftMouseDragged),
      drag.actions(for: .leftMouseUp)].map(\.needsGestureSynchronization)
    #expect(synchronizes == [true, true, true])
    let secondRelease = drag.actions(for: .leftMouseUp)
    #expect(secondRelease == Actions(), "A second release is ignored")
    let next = drag.actions(for: .leftMouseDown)
    #expect(next.startsGesture)
    #expect(!next.needsGestureSynchronization, "The next press starts a fresh gesture")

    #expect([NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp]
      .map(eventStartsMouseFocusInteraction) == [true, true, true, false, false, false])
  }

  @Test
  func mouseInteractionEndsOnlyWhenEveryHeldButtonIsReleasedOrReset() {
    var held = MouseGestureEventNormalizer()
    _ = held.actions(for: .leftMouseDown)
    _ = held.actions(for: .rightMouseDown, buttonNumber: 1)
    let releases = [held.actions(for: .otherMouseUp, buttonNumber: 2), held.actions(for: .leftMouseUp),
      held.actions(for: .rightMouseUp, buttonNumber: 1)]
    #expect(releases[0] == MouseGestureEventNormalizer.Actions(), "An unrelated button is ignored")
    #expect(releases.map(\.endsFocusInteraction) == [false, false, true])

    var reset = MouseGestureEventNormalizer()
    _ = reset.actions(for: .leftMouseDown)
    let resets = [reset.reset(), reset.reset()]
    #expect(resets == [true, false], "Only a held gesture requests a synthetic release")
    let release = reset.actions(for: .leftMouseUp)
    #expect(release == MouseGestureEventNormalizer.Actions())
  }

  @Test
  func mouseGestureRefreshesTheClickedThenFocusedProcess() {
    let clicked = WindowID(rawValue: 10), focused = WindowID(rawValue: 20)
    let intent = UserInputTracker.FocusIntent(timestamp: 1, source: .mouse(windowID: clicked))
    #expect(mouseGestureRefreshProcessID(latestFocusIntent: intent, focusedWindowID: focused,
      processIDs: [clicked: 100, focused: 200]) == 100)
    #expect(mouseGestureRefreshProcessID(latestFocusIntent: intent, focusedWindowID: focused,
      processIDs: [focused: 200]) == 200)
    #expect(mouseGestureRefreshProcessID(latestFocusIntent: nil, focusedWindowID: focused, processIDs: [:]) == nil)
  }

  @Test
  func borderStackingRefreshIsLatestSelectionWins() throws {
    var state = WindowBorderStackingRefreshState()
    let firstWindow = WindowID(rawValue: 1), secondWindow = WindowID(rawValue: 2)
    let first = try #require(Optional(state.request(for: firstWindow)).flatMap { $0 })
    let second = try #require(Optional(state.request(for: secondWindow)).flatMap { $0 })
    #expect(!state.shouldApply(first, activeWindowID: firstWindow))
    #expect(!state.shouldApply(second, activeWindowID: firstWindow))
    #expect(state.shouldApply(second, activeWindowID: secondWindow))
  }

  @Test
  func borderRevealRequiresCurrentFocusAndExactStacking() {
    let windowID = WindowID(rawValue: 1)
    let stacking = WindowBorderStacking(targetWindowID: windowID, activeWindowIsFrontmost: true,
      upperBoundWindowID: nil, upperBoundLevel: nil)
    #expect(windowBorderStackingIsReadyForReveal(stacking, selectedWindowID: windowID, activeWindowID: windowID, nativeFocusedWindowID: windowID))
    #expect(windowBorderStackingIsReadyForReveal(.inactive(for: windowID), selectedWindowID: windowID, activeWindowID: windowID, nativeFocusedWindowID: windowID))
    #expect(!windowBorderStackingIsReadyForReveal(stacking, selectedWindowID: windowID, activeWindowID: WindowID(rawValue: 2), nativeFocusedWindowID: windowID))
  }

  struct BorderOccluderCase: CustomTestStringConvertible, Sendable {
    let name: String
    // Windows above the focused window (id 9), front to back.
    let above: [WindowStackEntry]
    var focused = WindowStackEntry(windowID: WindowID(rawValue: 9), processID: 8, layer: normal,
      frame: Rect(x: 514, y: 34, width: 2_042, height: 1_354))
    var monitors: [Rect] = [Rect(x: 0, y: 0, width: 2_560, height: 1_440)]
    var known: Set<WindowID> = []
    let frontmost: Bool
    var upperBound: UInt64? = nil
    var hidden: Set<WindowID> = []

    var testDescription: String { name }
  }

  static let normal = NSWindow.Level.normal.rawValue
  static let floating = NSWindow.Level.floating.rawValue

  static func entry(_ id: UInt64, _ processID: pid_t, _ layer: Int, _ frame: Rect) -> WindowStackEntry {
    WindowStackEntry(windowID: WindowID(rawValue: id), processID: processID, layer: layer, frame: frame)
  }

  static let borderOccluderCases = [
    BorderOccluderCase(name: "a tiny auxiliary window does not occlude",
      above: [entry(1, 7, normal, Rect(x: 520, y: 40, width: 66, height: 20))], frontmost: true),
    BorderOccluderCase(name: "a dialog stays ahead of the focused window",
      above: [entry(1, 7, normal, Rect(x: 900, y: 400, width: 640, height: 480))], frontmost: false),
    BorderOccluderCase(name: "a same-app sibling above without overlap does not occlude",
      above: [entry(1, 8, normal, Rect(x: 2, y: 34, width: 500, height: 1_354))],
      focused: entry(9, 8, normal, Rect(x: 514, y: 34, width: 900, height: 1_354)), known: [WindowID(rawValue: 1)],
      frontmost: true),
    BorderOccluderCase(name: "a floating picture in picture bounds the border",
      above: [entry(1, 7, floating, Rect(x: 1_400, y: 700, width: 420, height: 390))], frontmost: true, upperBound: 1),
    BorderOccluderCase(name: "the backmost floating window bounds the border; Defi's own surfaces are ignored",
      above: [entry(1, 7, floating, Rect(x: 600, y: 200, width: 400, height: 300)),
        entry(2, 8, floating, Rect(x: 900, y: 600, width: 400, height: 300)),
        entry(3, 99, floating, Rect(x: 514, y: 34, width: 20, height: 1_354))], frontmost: true, upperBound: 2),
    BorderOccluderCase(name: "a higher-level system window needs no floating bound",
      above: [entry(1, 7, NSWindow.Level.statusBar.rawValue, Rect(x: 0, y: 0, width: 2_560, height: 30))],
      frontmost: true),
    BorderOccluderCase(name: "an offscreen auxiliary window cannot demote a picture in picture bound",
      above: [entry(1, 7, floating, Rect(x: 1_819, y: 981, width: 418, height: 390)),
        entry(2, 8, normal, Rect(x: 4_283, y: 469, width: 360, height: 287))], frontmost: true, upperBound: 1),
    BorderOccluderCase(name: "an untracked same-process auxiliary window cannot demote a picture in picture bound",
      above: [entry(1, 8, floating, Rect(x: 357, y: 730, width: 418, height: 390)),
        entry(2, 8, normal, Rect(x: 2_200, y: 469, width: 360, height: 287))], frontmost: true, upperBound: 1),
    BorderOccluderCase(name: "a tracked same-process dialog stays above the border",
      above: [entry(1, 8, normal, Rect(x: 900, y: 400, width: 640, height: 480))],
      known: [WindowID(rawValue: 1), WindowID(rawValue: 9)], frontmost: false),
    BorderOccluderCase(name: "Defi's own Settings window takes the border above Defi's surfaces",
      above: [entry(1, 99, normal, Rect(x: 514, y: 34, width: 2_042, height: 1_354))],
      focused: entry(9, 99, normal, Rect(x: 514, y: 34, width: 900, height: 1_354)), frontmost: true),
    BorderOccluderCase(name: "a window on another monitor cannot demote the border",
      above: [entry(1, 7, normal, Rect(x: 2_600, y: 40, width: 1_800, height: 1_000))],
      monitors: [Rect(x: 0, y: 0, width: 2_560, height: 1_440), Rect(x: 2_560, y: 0, width: 1_920, height: 1_080)],
      frontmost: true),
    BorderOccluderCase(name: "an outgoing hidden tab above the incoming tab cannot demote the border",
      above: [entry(1, 8, normal, Rect(x: 514, y: 34, width: 900, height: 1_354))],
      focused: entry(9, 8, normal, Rect(x: 514, y: 34, width: 900, height: 1_354)),
      known: [WindowID(rawValue: 1), WindowID(rawValue: 9)], frontmost: true, hidden: [WindowID(rawValue: 1)]),
  ]

  @Test(arguments: borderOccluderCases)
  func borderStackingFindsTheOccludersThatMatter(_ scenario: BorderOccluderCase) {
    let result = windowBorderStacking(targetWindowID: scenario.focused.windowID, ownProcessID: 99,
      floatingLevel: Self.floating, entries: scenario.above + [scenario.focused], monitorFrames: scenario.monitors,
      knownWindowIDs: scenario.known, hiddenWindowIDs: scenario.hidden)
    #expect(result.activeWindowIsFrontmost == scenario.frontmost)
    #expect(result.upperBoundWindowID == scenario.upperBound.map(WindowID.init(rawValue:)))
    #expect(result.upperBoundLevel == (scenario.upperBound == nil ? nil : Self.floating))
  }

  @Test func dimRisesAboveNormalWindowsOnlyWhereNothingOverlapsItsWindow() {
    // Two tiled windows side by side, one of them over a parked window's sliver, a third under
    // another app's window, and Defi's own surface.
    let entries = [
      Self.entry(1, 7, Self.normal, Rect(x: 0, y: 0, width: 800, height: 1_000)),
      Self.entry(2, 7, Self.normal, Rect(x: 800, y: 0, width: 800, height: 1_000)),
      Self.entry(3, 8, Self.normal, Rect(x: 1_600, y: 0, width: 800, height: 1_000)),
      Self.entry(4, 9, Self.normal, Rect(x: 2_000, y: 100, width: 300, height: 300)),
      Self.entry(7, 9, Self.floating, Rect(x: 100, y: 100, width: 300, height: 300)),
      Self.entry(5, 99, Self.normal, Rect(x: 0, y: 0, width: 1_600, height: 1_000)),
      Self.entry(8, 9, Self.normal, Rect(x: 1_599, y: 0, width: 800, height: 1_000)),
    ]
    let elevated = windowDimElevations(
      dimmed: Set([1, 2, 3, 6].map(WindowID.init(rawValue:))),
      entries: entries, ownProcessID: 99, knownWindowIDs: [], hiddenWindowIDs: [WindowID(rawValue: 8)])
    #expect(elevated == [WindowID(rawValue: 1), WindowID(rawValue: 2)])
    // A pinned window keeps its raised dim over a column passing under it, not under a window over it.
    let pinned: Set = [WindowID(rawValue: 3), WindowID(rawValue: 4)]
    #expect(windowDimElevations(dimmed: pinned, pinned: pinned, entries: entries, ownProcessID: 99, knownWindowIDs: [],
      hiddenWindowIDs: [WindowID(rawValue: 8)])
      == [WindowID(rawValue: 3)])
  }

  @Test func departedWindowsShowAgainOnceThePlanDropsOrMovesThem() {
    let left = Rect(x: 0, y: 0, width: 800, height: 1_000)
    let other = Rect(x: 1_800, y: 0, width: 800, height: 1_000)
    let id = { WindowID(rawValue: $0) }
    let departed: [WindowID: Rect?] = [id(1): left, id(2): left, id(3): left, id(4): nil]
    let remaining = remainingBorderDepartures(departed, tracked: [
      FrameAssignment(windowID: id(1), frame: left),  // the plan of its old place, not yet updated
      FrameAssignment(windowID: id(2), frame: other),  // moved to the other display
      FrameAssignment(windowID: id(4), frame: other),  // left from no known place
    ])
    #expect(remaining == [id(1): left, id(4): nil])
  }

  @Test(arguments: [
    // (current, previous, selected, ms since the focus changed, lit)
    (1, 0, 2, 500, 1),  // the motion leaves the focused window
    (2, 1, 2, 50, 1),  // the focus moved just before: the old focus is still fading
    (2, 1, 2, 500, 0),  // long since: nothing else is lit
    (0, 0, 2, 50, 0),  // no focus shown
  ])
  func ribbonCardsStartLitOnlyForTheWindowTheDesktopShowsLit(
    current: Int, previous: Int, selected: Int, elapsedMS: Int, lit: Int
  ) {
    let id = { (raw: Int) in raw == 0 ? nil : WindowID(rawValue: UInt64(raw)) }
    #expect(ribbonLitWindowID(focus: (id(current), id(previous)), selected: id(selected),
      sinceFocusChange: Double(elapsedMS) / 1_000) == id(lit))
    #expect(ribbonCardDimStart(lit: true, onScreen: true, inactiveDim: 0.6) == 0)
    // Arriving from another workspace, the old focus wears its resting dim.
    #expect(ribbonCardDimStart(lit: true, onScreen: false, inactiveDim: 0.6) == 0.6)
    #expect(ribbonCardDimStart(lit: false, onScreen: true, inactiveDim: 0.6) == 0.6)
  }

}
