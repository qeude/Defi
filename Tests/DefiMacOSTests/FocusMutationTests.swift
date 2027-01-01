import ApplicationServices
import DefiModel
import Foundation
import Synchronization
import Testing

@testable import DefiMacOS
@testable import DefiUI

@Suite(.serialized)
struct FocusMutationTests {
  @Test(arguments: [(false, false), (true, false), (true, true)])
  func activationCanRestoreThePreviousWindowOnAnotherDisplay(restoresPrevious: Bool, raiseFails: Bool) {
    let display = Rect(x: 1200, y: 0, width: 1200, height: 800)
    var target = request(-71)
    target.targetDisplay = display
    let selected = Mutex(false)
    let raises = Mutex(0)
    let writer = AXFocusWriter(operations: AXFocusOperations(
      targetIsFocused: { _, _ in selected.withLock { $0 } },
      setMain: { _ in selected.withLock { $0 = true }; return .success },
      raise: { element in
        raises.withLock { $0 += 1 }
        if raiseFails { return .cannotComplete }
        selected.withLock { $0 = CFEqual(element, target.element) }
        return .success
      },
      applicationIsActive: { _ in false },
      awaitFrontmostProcess: { _, frame, _ in
        #expect(frame == nil)
        if restoresPrevious { selected.withLock { $0 = false } }
      },
      prepareActivation: { { _ in .success } },
      withTimeout: { _, _, perform in perform() }
    ))
    writer.submit(target) { completion in
      #expect(completion.result == (raiseFails ? .failedAfterMutation : .completed))
    }
    writer.queue.sync {}
    #expect(selected.withLock { $0 } == !raiseFails)
    #expect(raises.withLock { $0 } == (raiseFails ? 2 : restoresPrevious ? 1 : 0))
  }

  @Test func completionTellsTheApplicationsTimeFromTheWait() {
    let clock = Mutex(10.0)
    let spend: @Sendable (Double) -> Void = { seconds in clock.withLock { $0 += seconds } }
    let writer = AXFocusWriter(operations: AXFocusOperations(
      targetIsFocused: { _, _ in spend(0.25); return clock.withLock { $0 } > 15 },
      setMain: { _ in spend(0.5); return .success },
      raise: { _ in spend(8); return .success },
      applicationIsActive: { _ in false },
      awaitFrontmostProcess: { _, _, _ in spend(2) },
      prepareActivation: { { _ in spend(1); return .success } },
      withTimeout: { _, _, perform in perform() },
      now: { clock.withLock { $0 } }
    ))
    let timing = Mutex<NativeFocusTiming?>(nil)
    writer.queue.suspend()
    writer.submit(request(-71, foreground: true)) { completion in timing.withLock { $0 = completion.timing } }
    spend(4)
    writer.queue.resume()
    writer.queue.sync {}
    #expect(timing.withLock { $0 } == NativeFocusTiming(
      submittedAt: 10, startedAt: 14, selectionMS: 1_000, activationMS: 1_000, frontmostWaitMS: 2_000,
      floatingRaiseMS: 8_000))
  }

  /// Raised after the target, a window of the same app takes the keyboard from it for a moment.
  @Test(arguments: [false, true], [false, true])
  func buriedWindowsComeForwardBeforeTheTargetTakesTheKeyboard(alreadyFocused: Bool, pinned: Bool) {
    let buried = AXUIElementCreateApplication(-74)
    var target = request(-71)
    if pinned { target.coveredPins = { [AXUIElementCreateApplication(-74)] } } else { target.buriedWindowElements = [buried] }
    let calls = Mutex<[String]>([])
    let writer = AXFocusWriter(operations: AXFocusOperations(
      targetIsFocused: { _, _ in alreadyFocused || calls.withLock { $0.contains("main") } },
      setMain: { _ in calls.withLock { $0.append("main") }; return .success },
      raise: { element in calls.withLock { $0.append(CFEqual(element, buried) ? "buried" : "target") }; return .success },
      applicationIsActive: { _ in alreadyFocused },
      awaitFrontmostProcess: { _, _, _ in },
      prepareActivation: { { _ in .success } },
      withTimeout: { _, _, perform in perform() }
    ))
    writer.submit(target) { _ in }
    writer.queue.sync {}
    #expect(calls.withLock { $0 } == (alreadyFocused && !pinned ? [] : ["buried", "main"]))
  }

  /// The pins are read on the focus queue, off the navigation actor.
  @Test @NavigationActor func aPinnedWindowOfTheSelectedAppComesForward() {
    let platform = MacOSPlatform(), pin = WindowID(rawValue: 1), selected = WindowID(rawValue: 2)
    for id in [pin, selected] {
      platform.elements[id] = AXUIElementCreateApplication(-71)
      platform.processIDs[id] = -71
    }
    platform.pinnedWindowIDsOverStrip = [pin]
    platform.stripWindowIDsUnderPins = [WindowID(rawValue: 3)]
    platform.raisePinnedWindows(selected: selected)
    platform.focusWriter.queue.sync {}
  }

  @Test func aPinnedWindowComesForwardOnlyFromBehindTheStrip() {
    let ids = (1...4).map { WindowID(rawValue: $0) }
    #expect(pinsCovered([ids[0], ids[3]], by: [ids[1]], frontToBack: ids) == [ids[3]])
    #expect(pinsCovered([ids[0]], by: [ids[1], ids[2]], frontToBack: ids) == [])
    #expect(pinsCovered([ids[3]], by: [], frontToBack: ids) == [])
  }

  /// A focus that changed nothing must not be undone; a raise that timed out may still happen.
  @Test(arguments: [(AXError.invalidUIElement, NativeFocusResult.failed), (.actionUnsupported, .failed),
    (.cannotComplete, .failedAfterMutation), (.success, .failedAfterMutation)])
  func onlyABuriedWindowThatMayHaveMovedCountsAsAChange(raise: AXError, expected: NativeFocusResult) {
    let buried = AXUIElementCreateApplication(-74)
    var target = request(-71)
    target.buriedWindowElements = [buried]
    let writer = AXFocusWriter(operations: AXFocusOperations(
      targetIsFocused: { _, _ in false },
      setMain: { _ in .invalidUIElement },
      raise: { CFEqual($0, buried) ? raise : .invalidUIElement },
      applicationIsActive: { _ in true },
      awaitFrontmostProcess: { _, _, _ in },
      prepareActivation: { { _ in .invalidUIElement } },
      withTimeout: { _, _, perform in perform() }
    ))
    let result = Mutex<NativeFocusResult?>(nil)
    writer.submit(target) { completion in result.withLock { $0 = completion.result } }
    writer.queue.sync {}
    #expect(result.withLock { $0 } == expected)
  }

  /// Activation may bring back the buried sibling raised just before.
  @Test func theTargetTakesTheKeyboardBackFromABuriedWindow() {
    let buried = AXUIElementCreateApplication(-74)
    var target = request(-71, selectsSpecificWindow: false)
    target.buriedWindowElements = [buried]
    let focused = Mutex(false)
    let writer = AXFocusWriter(operations: AXFocusOperations(
      targetIsFocused: { _, _ in focused.withLock { $0 } },
      setMain: { _ in focused.withLock { $0 = true }; return .success },
      raise: { element in focused.withLock { $0 = !CFEqual(element, buried) }; return .success },
      applicationIsActive: { _ in false },
      awaitFrontmostProcess: { _, _, _ in focused.withLock { $0 = false } },
      prepareActivation: { { _ in .success } },
      withTimeout: { _, _, perform in perform() }
    ))
    writer.submit(target) { completion in #expect(completion.result == .completed) }
    writer.queue.sync {}
    #expect(focused.withLock { $0 })
  }

  /// Stopped by typing, a repair under way would leave the windows it raised over the pinned ones.
  @Test(arguments: [("focus", 2), ("click", 2), ("typing", 4)])
  func aRepairStopsAtANewerFocusButNotAtTyping(event: String, expected: Int) {
    let tracker = UserInputTracker(), raised = Mutex(0)
    let writer = AXFocusWriter(operations: AXFocusOperations(
      targetIsFocused: { _, _ in true },
      raise: { _ in raised.withLock { $0 += 1 }; return .success },
      applicationIsActive: { _ in true },
      withTimeout: { _, _, perform in perform() }
    ))
    let repair = [AXUIElementCreateApplication(-74), AXUIElementCreateApplication(-75)]
    let guarded = FocusInputGuard(
      tracker: tracker, maximumTimestamp: tracker.snapshot.latestSwitchInput, cancelledBy: .switching)
    writer.raise(repair, while: guarded)
    writer.queue.sync {}
    #expect(raised.withLock { $0 } == 2)
    writer.queue.suspend()
    writer.raise(repair, while: guarded)
    switch event {
    case "focus": writer.submit(request(-71)) { _ in }
    case "click": tracker.record(timestamp: 10, focusIntent: .mouse(windowID: nil), press: true)
    default: tracker.record(timestamp: 10, typing: true, press: true)
    }
    writer.queue.resume()
    writer.queue.sync {}
    #expect(raised.withLock { $0 } == expected)
  }

  /// The last window of a group gives the keyboard back to the selection, unless a click just gave it to another.
  @Test(arguments: [(UserInputTracker.FocusIntentSource.keyboard, 2), (.mouse(windowID: WindowID(rawValue: 9)), 1)])
  func aGroupStopsHalfWayOnlyAtAClickedWindow(input: UserInputTracker.FocusIntentSource, expected: Int) {
    let tracker = UserInputTracker(), raised = Mutex(0)
    let writer = AXFocusWriter(operations: AXFocusOperations(
      raise: { _ in
        raised.withLock { $0 += 1 }
        tracker.record(timestamp: 10, focusIntent: input, press: true)
        return .success
      },
      withTimeout: { _, _, perform in perform() }
    ))
    writer.raise({ [[AXUIElementCreateApplication(-74), AXUIElementCreateApplication(-75)]] },
      while: FocusInputGuard(tracker: tracker, maximumTimestamp: 0, cancelledBy: .switching))
    writer.queue.sync {}
    #expect(raised.withLock { $0 } == expected)
  }

  @Test func onlyShownWindowsBehindAParkedOneComeForward() {
    let ids = (1...5).map { WindowID(rawValue: $0) }
    let buried = { windowIDsBuried(ids, shown: $0, target: ids[0]) }
    #expect(buried([ids[0], ids[1]]) == [])
    #expect(buried([ids[0], ids[2], ids[4]]) == [ids[4], ids[2]])
    #expect(windowIDsBuried(ids, shown: Set(ids), target: ids[3]) == [])
  }

  /// The app still raises the window once it answers, so asking twice only delays the next focus.
  @Test func aBusyFloatingAppIsAskedOnce() {
    let floating = AXUIElementCreateApplication(-73)
    let raises = Mutex(0)
    let writer = AXFocusWriter(operations: AXFocusOperations(
      targetIsFocused: { _, _ in true },
      setMain: { _ in .success },
      raise: { element in
        guard CFEqual(element, floating) else { return .success }
        raises.withLock { $0 += 1 }
        return .cannotComplete
      },
      applicationIsActive: { _ in false },
      awaitFrontmostProcess: { _, _, _ in },
      prepareActivation: { { _ in .success } },
      withTimeout: { _, _, perform in perform() }
    ))
    writer.submit(request(-71, foreground: true)) { #expect($0.result == .completed) }
    writer.queue.sync {}
    #expect(raises.withLock { $0 } == 1)
  }

  private func untimed(_ completion: NativeFocusCompletion) -> NativeFocusCompletion {
    NativeFocusCompletion(result: completion.result, recoveryRequest: completion.recoveryRequest)
  }

  private enum Gap: String, CaseIterable {
    case validation, mainAdmission, retryAdmission, foregroundAdmission
    case activationPreparation, inFlightMain
  }

  private struct State {
    var paused = false
    var obsolete = false
    var obsoleteCalls = 0
    var selected = 0
    var timeouts = 0
    var mainCalls = 0
    var completions: [Int: [NativeFocusCompletion]] = [:]
  }

  private struct Proof {
    let obsoleteCalls: Int
    let selected: Int
    let old: [NativeFocusCompletion]
    let target: [NativeFocusCompletion]
    let carriedRecovery: NativeFocusRecoveryRequest?
  }

  private func request(
    _ pid: pid_t, selectsSpecificWindow: Bool = true, foreground: Bool = false, input: UserInputTracker? = nil, cancelledBy: FocusCancellingInput = .any
  ) -> AsyncFocusRequest {
    let element = AXUIElementCreateApplication(pid)
    return AsyncFocusRequest(
      element: element, application: element, processID: pid,
      selectsSpecificWindow: selectsSpecificWindow, validatesSpecificWindowFocus: true,
      activatesApplication: true,
      foregroundWindowElements: foreground ? [AXUIElementCreateApplication(-73)] : [],
      inputGuard: input.map { FocusInputGuard(tracker: $0, maximumTimestamp: 1, cancelledBy: cancelledBy) },
      recoveryRequest: NativeFocusRecoveryRequest(
        timestamp: 1, excludingWindowID: WindowID(rawValue: 71), excludingProcessID: -71,
        fallback: NativeFocusRecoveryFallback(windowID: WindowID(rawValue: 70), processID: -70)
      )
    )
  }

  private func race(
    _ gap: Gap, newerInput: NewerInput? = nil, cancelledBy: FocusCancellingInput = .any, failTarget: Bool = false,
    explicitCancellation: Bool = false
  ) throws -> Proof {
    let state = Mutex(State())
    let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    let oldElement = AXUIElementCreateApplication(-71)
    let foreground = AXUIElementCreateApplication(-73)
    let tracker = UserInputTracker()
    let pause: () -> Void = {
      let shouldPause = state.withLock { value in
        guard !value.paused else { return false }
        value.paused = true
        return true
      }
      if shouldPause {
        entered.signal()
        _ = resume.wait(timeout: .now() + 5)
      }
    }
    let mutate: (AXUIElement, Bool) -> AXError = { element, succeeds in
      state.withLock { value in
        let old = CFEqual(element, oldElement) || CFEqual(element, foreground)
        if old && value.obsolete { value.obsoleteCalls += 1 }
        if succeeds && !CFEqual(element, foreground) { value.selected = old ? 71 : 72 }
      }
      return succeeds ? .success : .cannotComplete
    }
    let operations = AXFocusOperations(
      targetIsFocused: { element, _ in
        if gap == .validation && CFEqual(element, oldElement) { pause() }
        return state.withLock { $0.selected == (CFEqual(element, oldElement) ? 71 : 72) }
      },
      setMain: { element in
        let old = CFEqual(element, oldElement)
        let call = state.withLock { value in value.mainCalls += old ? 1 : 0; return value.mainCalls }
        if old && gap == .inFlightMain { pause() }
        let succeeds = old ? gap != .retryAdmission || call > 1 : !failTarget
        return mutate(element, succeeds)
      },
      raise: { element in
        if CFEqual(element, foreground) {
          return mutate(element, true)
        }
        return mutate(element, !CFEqual(element, oldElement) && !failTarget)
      },
      applicationIsActive: { _ in true },
      awaitFrontmostProcess: { _, _, _ in },
      prepareActivation: {
        if gap == .activationPreparation { pause() }
        return { element in mutate(element, CFEqual(element, oldElement) || !failTarget) }
      },
      activateApplication: { _ in false },
      withTimeout: { _, elements, perform in
        let isForeground = elements.count == 1 && CFEqual(elements[0], foreground)
        let isOld = CFEqual(elements[0], oldElement)
        let ordinal = state.withLock { value in
          if isOld || isForeground { value.timeouts += 1 }
          return value.timeouts
        }
        if (gap == .mainAdmission && isOld && ordinal == 1)
          || (gap == .retryAdmission && isOld && ordinal == 2)
          || (gap == .foregroundAdmission && isForeground && ordinal == 2)
        { pause() }
        perform()
      }
    )
    let writer = AXFocusWriter(operations: operations)
    let oldID = writer.submit(request(-71, foreground: true, input: newerInput == nil ? nil : tracker,
      cancelledBy: cancelledBy)) {
      completion in
      state.withLock { $0.completions[71, default: []].append(untimed(completion)) }
      done.signal()
    }
    let admission = entered.wait(timeout: .now() + 5)
    defer { resume.signal() }
    try #require(admission == .success)
    switch newerInput {
    case .typing: tracker.record(timestamp: 2, typing: true, press: true)
    case .commandBacktick: tracker.record(timestamp: 2, press: true)
    case .command: tracker.recordCapturedCommand(at: 2)
    case nil: break
    }
    if explicitCancellation {
      #expect(writer.cancel(oldID, recoveryFallback:
        NativeFocusRecoveryFallback(windowID: WindowID(rawValue: 69), processID: -69)))
    }
    state.withLock { $0.obsolete = true }
    if newerInput == nil && !explicitCancellation {
      writer.submit(request(-72)) { completion in
        state.withLock { $0.completions[72, default: []].append(untimed(completion)) }
        done.signal()
      }
    }
    resume.signal()
    try #require(done.wait(timeout: .now() + 5) == .success)
    if newerInput == nil && !explicitCancellation {
      try #require(done.wait(timeout: .now() + 5) == .success)
    }
    writer.queue.sync {}
    #expect(!writer.isBusy)
    return state.withLock {
      Proof(obsoleteCalls: $0.obsoleteCalls, selected: $0.selected,
        old: $0.completions[71] ?? [], target: $0.completions[72] ?? [],
        carriedRecovery: writer.carriedFocusRecovery)
    }
  }

  @Test func supersessionRejectsMutationsAfterBlockingAdmission() throws {
    for gap in Gap.allCases where gap != .inFlightMain {
      let proof = try race(gap)
      #expect(proof.obsoleteCalls == 0)
      #expect(proof.selected == 72)
      #expect(proof.old.count == 1)
      #expect(proof.old.first?.result ==
        ([.foregroundAdmission, .activationPreparation].contains(gap)
          ? .supersededAfterMutation : .superseded))
      #expect(proof.old.first?.recoveryRequest == nil)
      #expect(proof.target == [NativeFocusCompletion(result: .completed, recoveryRequest: nil)])
      #expect(proof.carriedRecovery == nil)
    }
  }

  @Test func newerInputRejectsMutationsAndDoesNotFabricateSuccess() throws {
    for gap in [Gap.validation, .mainAdmission, .retryAdmission, .activationPreparation] {
      let proof = try race(gap, newerInput: .command)
      #expect(proof.obsoleteCalls == 0)
      #expect(proof.old.count == 1)
      #expect(proof.old.first?.result ==
        (gap == .activationPreparation ? .cancelledAfterInputMutation : .cancelled))
      #expect(proof.selected == (gap == .activationPreparation ? 71 : 0))
      #expect(proof.target.isEmpty)
      if gap == .activationPreparation {
        #expect(proof.old.first?.recoveryRequest?.fallback?.windowID == WindowID(rawValue: 70))
      }
    }
  }

  enum NewerInput: CaseIterable { case typing, commandBacktick, command }

  @Test(arguments: [
    (.any, []), (.switching, [.typing]), (.requests, [.typing, .commandBacktick]),
  ] as [(FocusCancellingInput, [NewerInput])])
  func newerInputCancelsTheWrite(cancelledBy: FocusCancellingInput, survives: [NewerInput]) throws {
    for input in NewerInput.allCases {
      let proof = try race(.mainAdmission, newerInput: input, cancelledBy: cancelledBy)
      #expect(proof.old.map(\.result) == [survives.contains(input) ? .completed : .cancelled], "\(input)")
    }
  }

  @Test func inFlightMutationTransfersRecoveryExactlyOnce() throws {
    let proof = try race(.inFlightMain, failTarget: true)
    #expect(proof.selected == 71)
    #expect(proof.old == [NativeFocusCompletion(result: .supersededAfterMutation, recoveryRequest: nil)])
    #expect(proof.target.count == 1)
    #expect(proof.target.first?.result == .failed)
    #expect(proof.target.first?.recoveryRequest?.fallback?.windowID == WindowID(rawValue: 70))
    #expect(proof.target.first?.recoveryRequest?.excludingProcessID == -71)
    #expect(proof.carriedRecovery == nil)
  }

  @Test func explicitInFlightCancellationRetainsRecoveryFallback() throws {
    let proof = try race(.inFlightMain, explicitCancellation: true)
    #expect(proof.selected == 71)
    #expect(proof.old == [NativeFocusCompletion(result: .cancelledAfterInputMutation,
      recoveryRequest: NativeFocusRecoveryRequest(
        timestamp: 1, excludingWindowID: WindowID(rawValue: 71), excludingProcessID: -71,
        fallback: NativeFocusRecoveryFallback(windowID: WindowID(rawValue: 69), processID: -69),
        fallbackOnlyIfNoNewerInput: true
      ))])
    #expect(proof.target.isEmpty)
    #expect(proof.carriedRecovery == nil)
  }

  @Test func explicitCancellationAtAdmissionPreventsNativeFocus() throws {
    let proof = try race(.mainAdmission, explicitCancellation: true)
    #expect(proof.selected == 0)
    #expect(proof.obsoleteCalls == 0)
    #expect(proof.old == [NativeFocusCompletion(result: .cancelled, recoveryRequest: nil)])
    #expect(proof.carriedRecovery == nil)
  }
}

@Test func activationWaitsOnlyForTheTargetDisplaysFrontWindow() {
  let left = Rect(x: 0, y: 0, width: 1_000, height: 800)
  let right = Rect(x: 1_000, y: 0, width: 1_000, height: 800)
  let windows = [
    CGWindowRecord(id: 1, processID: 9, layer: 0, title: "Defi panel", frame: left),
    CGWindowRecord(id: 2, processID: 20, layer: 0, title: "Other display", frame: right),
    CGWindowRecord(id: 3, processID: 30, layer: 3, title: "Floating panel", frame: left),
    CGWindowRecord(id: 4, processID: 40, layer: 0, title: "Target", frame: left),
  ]
  #expect(frontmostWindowProcessID(windows, on: left, excluding: 9) == 40)
  #expect(frontmostWindowProcessID(windows, on: right, excluding: 9) == 20)
  #expect(frontmostWindowProcessID(windows, on: nil, excluding: 9) == 20)
}

@Test func aFocusedTileIsNotCoveredByItsAppsScratchpad() {
  let tile = WindowID(rawValue: 1), sameApp = WindowID(rawValue: 2), otherApp = WindowID(rawValue: 3)
  let palette = WindowID(rawValue: 4)
  let raised = floatingWindowIDsRaised(over: tile, floating: [sameApp, otherApp, palette],
    scratchpad: [sameApp, otherApp], processIDs: [tile: 7, sameApp: 7, otherApp: 8, palette: 7])
  #expect(raised == [otherApp, palette])
}
