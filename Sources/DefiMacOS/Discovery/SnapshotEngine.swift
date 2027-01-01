import AppKit
import ApplicationServices
import DefiConfig
import DefiCore
import DefiModel

/// Unchecked sendable envelope for a value produced on the main thread and
/// consumed synchronously by the waiting engine queue.
/// AXUIElement handles are remote-object ports, safe to touch from any
/// thread (AXMessagingTimeoutAccess already hops threads with them). This
/// envelope carries such values across the engine/main boundary without
/// pretending they are value-semantically Sendable.
final class AssumedThreadSafe<T>: @unchecked Sendable {
  let value: T

  init(_ value: T) {
    self.value = value
  }
}

/// Snapshot passes run on a serial queue; shared snapshot state is lock-guarded
/// for concurrent main-thread readers.
@dynamicMemberLookup
final class SnapshotEngine: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = Storage()

  let frameCoordinator: AXFrameCoordinator
  let userInputTracker: UserInputTracker
  /// The overlay is drawing a motion; replaced in tests.
  var overlayMoving: @Sendable () -> Bool = { RibbonProxyStore.shared.isMoving }

  func withLockedStorage<T>(_ body: (inout Storage) -> T) -> T {
    lock.withLock { body(&storage) }
  }

  subscript<T>(dynamicMember keyPath: WritableKeyPath<Storage, T>) -> T {
    get { withLockedStorage { $0[keyPath: keyPath] } }
    set { withLockedStorage { $0[keyPath: keyPath] = newValue } }
  }

  /// Each NSRunningApplication read is a LaunchServices round trip that a background queue never
  /// caches, and snapshots read every candidate process on every pass. A process's facts stay
  /// until a lifecycle or focus event names it; a forced inventory (the watchdog) reads all afresh.
  func applicationFacts(_ processID: pid_t, _ application: NSRunningApplication?, refresh: Bool)
    -> RunningApplicationFacts? {
    let (cached, generation) = withLockedStorage { ($0.applicationFacts[processID], $0.applicationFactsGeneration) }
    if !refresh, let cached { return cached }
    let facts = readApplicationFacts(processID, application)
    // An event that named the process during the read makes this read stale: do not keep it.
    withLockedStorage {
      guard $0.applicationFactsGeneration == generation else { return }
      // Not every process that owns a window is announced when it quits.
      if $0.applicationFacts.count >= 256 { $0.applicationFacts = $0.applicationFacts.filter { processIsRunning($0.key) } }
      $0.applicationFacts[processID] = .some(facts)
    }
    return facts
  }

  var readApplicationFacts: (pid_t, NSRunningApplication?) -> RunningApplicationFacts? = { processID, application in
    (application ?? NSRunningApplication(processIdentifier: processID)).map {
      RunningApplicationFacts(terminated: $0.isTerminated, regular: $0.activationPolicy == .regular,
        hidden: $0.isHidden, bundleIdentifier: $0.bundleIdentifier, localizedName: $0.localizedName)
    }
  }

  weak var host: MacOSPlatform?

  private let snapshotQueue = DispatchQueue(
    label: "com.qeude.defi.snapshot",
    qos: .userInitiated
  )

  func beginSnapshot(
    config: Config,
    forceFullWindowRefresh: Bool,
    forceWindowListRefresh: Bool,
    forceApplicationInventoryRefresh: Bool,
    completion: @escaping @NavigationActor @Sendable (DesktopSnapshot) -> Void
  ) {
    guard let host else { preconditionFailure("host must be assigned") }
    // The platform outlives a pass under way: a test can let go of it before that.
    let platform = AssumedThreadSafe(host)
    snapshotQueue.async { [weak self] in
      guard let self else { return }
      defer { withExtendedLifetime(platform) {} }
      let result = self.snapshot(
        config: config,
        forceFullWindowRefresh: forceFullWindowRefresh,
        forceWindowListRefresh: forceWindowListRefresh,
        forceApplicationInventoryRefresh: forceApplicationInventoryRefresh
      )
      NavigationActor.enqueue { completion(result) }
    }
  }

  /// Runs main-actor work from the engine. Joins the main thread when called
  /// off it; executes inline when already there (synchronous test path).
  /// Reads of WindowServer's window list belong here too: see docs/internals/runtime-isolation.md.
  func onMain<T>(_ work: @MainActor (MacOSPlatform) -> T) -> T {
    precondition(
      host != nil,
      "SnapshotEngine.host must be assigned before snapshotting"
    )
    let box: AssumedThreadSafe<T> =
      Thread.isMainThread
      ? MainActor.assumeIsolated {
          return AssumedThreadSafe(work(host!))
        }
      : DispatchQueue.main.sync {
        MainActor.assumeIsolated {
          return AssumedThreadSafe(work(host!))
        }
      }
    return box.value
  }

  /// Subscribing to an app waits for it to answer, and one being launched can take half a second: that
  /// wait belongs here, or the main thread takes no key meanwhile and misses the app's first window.
  func prepareForWindowDiscovery(processID: pid_t, application: AXUIElement) {
    let answerTimeout = onMain { $0.eventMonitor?.windowDiscoveryAnswerTimeout(processID) }
    let askedAt = ProcessInfo.processInfo.systemUptime
    let answer = answerTimeout.map {
      AXMessagingTimeoutAccess.shared.withTimeout($0, elements: [application]) {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(application, kAXRoleAttribute as CFString, &role)
      }
    }
    let waited = ProcessInfo.processInfo.systemUptime - askedAt
    let application = AssumedThreadSafe(application)
    onMain {
      if let answer {
        $0.eventMonitor?.recordWindowDiscoveryAnswer(answer, waited: waited, processID: processID, application: application.value)
      }
      $0.eventMonitor?.prepareForWindowDiscovery(processID: processID, application: application.value)
    }
  }

  /// Like `onMain` without waiting; inline on the main thread (synchronous test path).
  func onMainAsync(_ work: @escaping @MainActor @Sendable (MacOSPlatform) -> Void) {
    guard let host else { preconditionFailure("SnapshotEngine.host must be assigned before snapshotting") }
    if Thread.isMainThread {
      MainActor.assumeIsolated { work(host) }
      return
    }
    let platform = AssumedThreadSafe(host)
    DispatchQueue.main.async { MainActor.assumeIsolated { work(platform.value) } }
  }

  func invalidateWindowSnapshot() {
    withLockedStorage {
      $0.windowSnapshotObservationGeneration &+= 1
      $0.preparedWindowReadRevisions.invalidate(processID: nil)
    }
  }

  func recordObservation(
    _ kind: PlatformEventKind,
    processID: pid_t?,
    windowID: WindowID? = nil,
    createdElement: AXUIElement? = nil,
    inputTimestamp: TimeInterval? = nil
  ) {
    withLockedStorage { storage in
      switch kind {
      case .application, .applicationVisibility, .applicationTerminated, .windowCreated, .focus:
        storage.applicationFactsGeneration &+= 1
        // Assistive apps also turn AXEnhancedUserInterface on as an app activates, long after its launch.
        // A pending restore means Defi turned it off itself for a frame write, so the cached value still holds.
        let restoring = frameCoordinator.hasDeferredEnhancedUIRestore
        if let processID {
          storage.applicationFacts[processID] = nil
          if !restoring(processID) { storage.enhancedUIByProcess[processID] = nil }
        } else {
          storage.applicationFacts.removeAll()
          storage.enhancedUIByProcess = storage.enhancedUIByProcess.filter { restoring($0.key) }
        }
      default: break
      }
      if let processID { storage.unresponsiveRetries[processID] = nil }
      if let processID, kind == .applicationTerminated {
        // Only what was read of a process can still name it.
        storage.terminatedProcessIDs = storage.terminatedProcessIDs.filter { storage.applications[$0] != nil }
        storage.terminatedProcessIDs.insert(processID)
      }
      if let processID, kind == .application { storage.terminatedProcessIDs.remove(processID) }
      if kind == .applicationTerminated || (kind == .windows && windowID != nil) {
        let invalidated = kind == .applicationTerminated
          ? Set(storage.processIDs.compactMap { $0.value == processID ? $0.key : nil })
          : Set(windowID.map { [$0] } ?? [])
        for windowID in invalidated {
          storage.borderBindingRevisions[windowID] = nil
          storage.frameCommitExpectations[windowID] = nil
        }
        frameCoordinator.forgetBorderGeometry(for: invalidated)
      }
      storage.windowSnapshotObservationGeneration &+= 1
      let invalidation = focusEventEchoesInternalFocus(
        kind, windowID: windowID, suppressions: storage.internalFocusSuppressions,
        hiddenWindowIDs: storage.lastHiddenWindowIDs, now: ProcessInfo.processInfo.systemUptime
      ) ? .none : windowSnapshotInvalidation(for: kind, processID: processID)
      switch invalidation {
      case .full: storage.preparedWindowReadRevisions.invalidate(processID: nil)
      case .process(let processID): storage.preparedWindowReadRevisions.invalidate(processID: processID)
      case .none:
        if let processID {
          storage.preparedWindowReadRevisions.invalidate(processID: processID)
        }
      }
      if kind == .windowCreated, let processID, let createdElement {
        storage.pendingObservations.createdElements[processID, default: []].append(createdElement)
      }
      switch invalidation {
      case .process(let processID):
        storage.pendingObservations.topologyPending = true
        storage.pendingObservations.topologyProcessIDs.insert(processID)
      case .full:
        storage.pendingObservations.topologyRequiresFullSnapshot = true
        if kind == .windowCreated || kind == .windows || kind == .mainWindow || kind == .application
          || kind == .applicationVisibility || kind == .applicationTerminated
        {
          storage.pendingObservations.topologyPending = true
        }
      case .none:
        break
      }
      if let inputTimestamp,
        let timestamp = updatedWindowTopologyInputTimestamp(
          for: kind,
          latestInputTimestamp: inputTimestamp,
          previousTimestamp: storage.pendingObservations.topologyInputTimestamp
        )
      {
        storage.pendingObservations.topologyInputTimestamp = max(
          storage.pendingObservations.topologyInputTimestamp ?? timestamp,
          timestamp
        )
      }
      if kind == .windows, let windowID {
        storage.pendingObservations.destroyedWindowIDs.insert(windowID)
      }
      if kind == .frame || kind == .mouse || kind == .mouseRelease {
        storage.pendingObservations.framePending = true
        if let processID {
          storage.pendingObservations.frameProcessIDs.insert(processID)
        } else {
          storage.pendingObservations.frameRequiresFullSnapshot = true
        }
        if let windowID {
          storage.pendingObservations.frameWindowIDs.insert(windowID)
        } else {
          storage.pendingObservations.frameIncludesUnscopedRefresh = true
        }
      }
    }
  }

  func invalidateAccessibilitySession() {
    withLockedStorage {
      $0.advanceBorderBindingRevisions(for: Set($0.elements.keys))
      frameCoordinator.forgetBorderGeometry(for: Set($0.elements.keys))
      $0.accessibilitySessionResetPending = true
      $0.preparedWindowReadRevisions.invalidate(processID: nil)
    }
  }

  func consumeObservations() -> SnapshotObservations {
    withLockedStorage {
      if $0.accessibilitySessionResetPending {
        // Reset on the snapshot queue, after any pass from the previous session.
        // Keep window identities and logical observations for reconciliation.
        $0.accessibilitySessionResetPending = false
        $0.pendingObservations.createdElements.removeAll(keepingCapacity: true)
        $0.applications.removeAll(keepingCapacity: true)
        $0.lastApplicationWindowElements.removeAll(keepingCapacity: true)
        $0.unmatchedWindowElementsByProcess.removeAll(keepingCapacity: true)
        $0.unmatchedWindowRetryAttemptsByProcess.removeAll(keepingCapacity: true)
        $0.windowListReadRetryAttemptsByProcess.removeAll(keepingCapacity: true)
        $0.unresponsiveRetries.removeAll(keepingCapacity: true)
        $0.fallbackFreshReadDeadlines.removeAll(keepingCapacity: true)
        $0.enhancedUIByProcess.removeAll(keepingCapacity: true)
        $0.multipleAttributeReadsSupportedByProcess.removeAll(keepingCapacity: true)
        $0.failedBatchedWindowAttributeReadsByElement.removeAll(keepingCapacity: true)
        $0.chunkedFullRefreshRemainingProcessIDs = nil
        $0.hasCompletedWindowSnapshot = false
      }
      let observations = $0.pendingObservations
      $0.pendingObservations = SnapshotObservations()
      return observations
    }
  }

  func recordFrameRefresh(
    windowIDs: Set<WindowID>,
    processIDs: Set<pid_t>,
    requiresFullSnapshot: Bool,
    invalidatesPreparedObservations: Bool = true
  ) {
    withLockedStorage {
      let knownProcessIDs = $0.processIDs
      if invalidatesPreparedObservations {
        $0.windowSnapshotObservationGeneration &+= 1
        let affectedProcesses = processIDs.union(windowIDs.compactMap { knownProcessIDs[$0] })
        if requiresFullSnapshot || affectedProcesses.isEmpty
          || !windowIDs.isSubset(of: Set(knownProcessIDs.keys))
        {
          $0.preparedWindowReadRevisions.invalidate(processID: nil)
        } else {
          for processID in affectedProcesses {
            $0.preparedWindowReadRevisions.invalidate(processID: processID)
          }
        }
      }
      $0.pendingObservations.framePending = true
      $0.pendingObservations.frameWindowIDs.formUnion(windowIDs)
      $0.pendingObservations.frameProcessIDs.formUnion(processIDs)
      let scopedProcessIDs = Set(windowIDs.compactMap { knownProcessIDs[$0] })
      $0.pendingObservations.frameIncludesUnscopedRefresh =
        $0.pendingObservations.frameIncludesUnscopedRefresh
          || windowIDs.isEmpty || !processIDs.isSubset(of: scopedProcessIDs)
      $0.pendingObservations.frameRequiresFullSnapshot =
        $0.pendingObservations.frameRequiresFullSnapshot || requiresFullSnapshot
    }
  }

  // MARK: registries

  func borderGeometryTargets(for windowIDs: Set<WindowID>) -> [BorderGeometryReadTarget] {
    withLockedStorage { storage in
      guard !storage.accessibilitySessionResetPending else { return [] }
      return windowIDs.sorted { $0.rawValue < $1.rawValue }.compactMap { windowID in
        guard let element = storage.elements[windowID],
          let processID = storage.processIDs[windowID],
          let application = storage.applications[processID],
          let revision = storage.borderBindingRevisions[windowID]
        else { return nil }
        return BorderGeometryReadTarget(windowID: windowID, processID: processID,
          application: application, element: element, bindingRevision: revision)
      }
    }
  }

  func borderBindingIsCurrent(_ target: BorderGeometryReadTarget) -> Bool {
    withLockedStorage { $0.borderBindingIsCurrent(target) }
  }

  func recordCachedBorderFrame(for windowID: WindowID) {
    withLockedStorage { storage in
      frameCoordinator.lock.withLock {
        guard storage.elements[windowID] != nil, !storage.accessibilitySessionResetPending,
          let frame = frameCoordinator.borderGeometries[windowID]?.frame
        else { return }
        storage.latestObservedFrames[windowID] = frame
      }
    }
  }

  func acceptBorderObservation(_ observation: BorderGeometryObservation) -> Bool {
    withLockedStorage { storage in
      frameCoordinator.lock.withLock {
        guard storage.borderBindingIsCurrent(observation.ticket.target),
          frameCoordinator.acceptBorderObservationLocked(observation)
        else { return false }
        storage.latestObservedFrames[observation.windowID] = observation.frame
        return true
      }
    }
  }

  func reconcileAcceptedObservations(_ observations: [BorderGeometryObservation])
    -> [BorderGeometryObservation] {
    withLockedStorage { storage in
      frameCoordinator.lock.withLock {
        observations.filter { observation in
          guard storage.borderBindingIsCurrent(observation.ticket.target),
            frameCoordinator.acceptBorderObservationLocked(observation, completingWrite: true)
          else { return false }
          storage.latestObservedFrames[observation.windowID] = observation.frame
          return true
        }
      }
    }
  }

  func consumeAcceptedFrames(_ observations: [BorderGeometryObservation]) -> [WindowID: Rect] {
    withLockedStorage { storage in
      frameCoordinator.lock.withLock {
        var frames: [WindowID: Rect] = [:]
        for observation in observations {
          guard storage.borderBindingIsCurrent(observation.ticket.target),
            frameCoordinator.observationIsCurrentLocked(observation)
          else { continue }
          storage.latestObservedFrames[observation.windowID] = observation.frame
          frames[observation.windowID] = observation.frame
        }
        return frames
      }
    }
  }

  var elements: [WindowID: AXUIElement] {
    get { withLockedStorage { $0.elements } }
    set {
      withLockedStorage { storage in
        let changed = Set(storage.elements.keys).union(newValue.keys).filter {
          !sameAXElement(storage.elements[$0], newValue[$0])
            || (newValue[$0] != nil && storage.borderBindingRevisions[$0] == nil)
        }
        storage.elements = newValue
        storage.advanceBorderBindingRevisions(for: Set(changed))
        frameCoordinator.forgetBorderGeometry(for: Set(changed))
      }
    }
  }

  var processIDs: [WindowID: pid_t] {
    get { withLockedStorage { $0.processIDs } }
    set {
      withLockedStorage { storage in
        let changed = Set(storage.processIDs.keys).union(newValue.keys).filter {
          storage.processIDs[$0] != newValue[$0]
        }
        storage.processIDs = newValue
        storage.advanceBorderBindingRevisions(for: Set(changed))
        frameCoordinator.forgetBorderGeometry(for: Set(changed))
      }
    }
  }

  var applications: [pid_t: AXUIElement] {
    get { withLockedStorage { $0.applications } }
    set {
      withLockedStorage { storage in
        let changedProcesses = Set(storage.applications.keys).union(newValue.keys).filter {
          !sameAXElement(storage.applications[$0], newValue[$0])
        }
        let changedWindows = Set(storage.processIDs.compactMap {
          changedProcesses.contains($0.value) ? $0.key : nil
        })
        storage.advanceBorderBindingRevisions(for: changedWindows)
        frameCoordinator.forgetBorderGeometry(for: changedWindows)
        storage.applications = newValue
        storage.unmatchedWindowElementsByProcess = storage.unmatchedWindowElementsByProcess.filter {
          newValue[$0.key] != nil
        }
        storage.unmatchedWindowRetryAttemptsByProcess = storage.unmatchedWindowRetryAttemptsByProcess.filter {
          newValue[$0.key] != nil && storage.unmatchedWindowElementsByProcess[$0.key]?.isEmpty == false
        }
        storage.windowListReadRetryAttemptsByProcess = storage.windowListReadRetryAttemptsByProcess.filter {
          newValue[$0.key] != nil
        }
        storage.processWindowRetryDeadlines = storage.processWindowRetryDeadlines.filter {
          newValue[$0.key] != nil
        }
        storage.unresponsiveRetries = storage.unresponsiveRetries.filter { newValue[$0.key] != nil }
        // An empty inventory cannot leave a full-refresh continuation pending.
        if newValue.isEmpty { storage.chunkedFullRefreshRemainingProcessIDs = nil }
      }
    }
  }

  /// Only a window with a title bar has a close button or native tabs.
  func hasTitleBar(_ windowID: WindowID) -> Bool {
    withLockedStorage {
      $0.windowManagementCapabilities[windowID]?.closeButton != nil
        || $0.closeButtonPresence[windowID] == true
        || $0.nativeTabHiddenMembersByWindowID[windowID]?.isEmpty == false
    }
  }

  private func readCloseButton(of windowID: WindowID, _ element: AXUIElement) -> WindowButtonRead {
    let read = self.discoveryMeasurementAccess?.closeButton?(element) ?? windowButtonState(element, kAXCloseButtonAttribute)
    if read != .unavailable { withLockedStorage { $0.closeButtonPresence[windowID] = read.value != nil } }
    return read
  }

  func forgetWindowClassificationTraces(keeping retained: (WindowID) -> Bool) {
    withLockedStorage { $0.windowClassificationTraces = $0.windowClassificationTraces.filter { retained($0.key) } }
  }

  // MARK: frame reconciliation inputs

  func recordObservedFrame(_ frame: Rect, for windowID: WindowID) {
    withLockedStorage { $0.latestObservedFrames[windowID] = frame }
  }

  func acceptObservedFrame(_ frame: Rect, for windowID: WindowID) {
    withLockedStorage {
      $0.targetFrames[windowID] = nil
      $0.pendingFrameCorrections[windowID] = nil
      $0.frameCommitExpectations[windowID] = nil
      $0.latestObservedFrames[windowID] = frame
    }
  }

  var nextFrameCommitVerificationAt: TimeInterval? {
    withLockedStorage { storage in
      storage.frameCommitExpectations.values.compactMap {
        if case .scheduled(let deadline) = $0.verification { return deadline }
        return nil
      }.min()
    }
  }

  @discardableResult
  func requestDueFrameCommitVerification(now: TimeInterval) -> Bool {
    withLockedStorage { storage in
      var requested = false
      for id in storage.frameCommitExpectations.keys {
        if case .scheduled(let deadline) = storage.frameCommitExpectations[id]?.verification,
          now >= deadline {
          storage.frameCommitExpectations[id]?.verification = .requested
          requested = true
        }
      }
      return requested
    }
  }

  func registerFrameCommit(_ expectation: FrameCommitExpectation, for windowID: WindowID) {
    withLockedStorage { $0.frameCommitExpectations[windowID] = expectation }
  }

  func captureFrameCommitReads() -> [WindowID: FrameCommitRead] {
    let inputTimestamp = userInputTracker.latestEventTimestamp
    return withLockedStorage { storage in
      guard !storage.accessibilitySessionResetPending else { return [:] }
      return Dictionary(uniqueKeysWithValues: storage.frameCommitExpectations.compactMap { id, expectation in
        guard let element = storage.elements[id], let pid = storage.processIDs[id],
          let application = storage.applications[pid], let revision = storage.borderBindingRevisions[id]
        else { return nil }
        return (id, FrameCommitRead(expectation: expectation,
          binding: BorderGeometryReadTarget(windowID: id, processID: pid, application: application,
            element: element, bindingRevision: revision),
          revisions: storage.preparedWindowReadRevisions, inputTimestamp: inputTimestamp))
      })
    }
  }

  func observeFrameCommit(_ read: FrameCommitRead, actual: Rect,
    sampledAt: TimeInterval, now: TimeInterval, externalGesture: Bool) -> FrameCommitObservation {
    withLockedStorage { storage in
      let id = read.binding.windowID
      guard var current = storage.frameCommitExpectations[id],
        storage.frameCommitReadIsCurrent(read, inputTimestamp: userInputTracker.latestEventTimestamp)
      else { return .stale }
      guard !frameCoordinator.pendingWindowIDs.contains(id) else { return .deferred }
      if sampledAt >= current.deadline {
        storage.frameCommitExpectations[id] = nil
        if approximatelyEqual(actual, current.target) {
          return .matched(firstLatencyMS: current.observedAt == nil ? max(now - current.issuedAt, 0) * 1_000 : nil)
        }
        storage.pendingFrameCorrections[id] = actual
        storage.pendingFrameDebtWindowIDs.insert(id)
        return .mismatch
      }
      if approximatelyEqual(actual, current.target) {
        let latency = current.observedAt == nil ? max(now - current.issuedAt, 0) * 1_000 : nil
        if current.observedAt == nil { current.observedAt = now }
        storage.frameCommitExpectations[id] = current
        return .matched(firstLatencyMS: latency)
      }
      if now >= current.deadline || frameIsOnExpectedCommitPath(actual: actual,
        currentTarget: current.target, expectation: current, now: now, leftMouseButtonDown: externalGesture) {
        return .deferred
      }
      storage.frameCommitExpectations[id] = nil
      return .mismatch
    }
  }

  func finishFrameCommitReads(_ reads: [WindowID: FrameCommitRead],
    attemptedWindowIDs: Set<WindowID>, sampledAt: TimeInterval? = nil, now: TimeInterval) {
    withLockedStorage { storage in
      for (id, read) in reads {
        guard var current = storage.frameCommitExpectations[id],
          current.commitID == read.expectation.commitID,
          current.issuedAt == read.expectation.issuedAt,
          current.target == read.expectation.target,
          current.verification == .requested
        else { continue }
        let attempted = attemptedWindowIDs.contains(id)
          && storage.frameCommitReadIsCurrent(read, inputTimestamp: userInputTracker.latestEventTimestamp)
          && !frameCoordinator.pendingWindowIDs.contains(id)
        // An early read never spends an attempt; the deadline read still catches late drift.
        if attempted, (sampledAt ?? now) < current.deadline {
          current.verification = .scheduled(current.deadline)
          storage.frameCommitExpectations[id] = current
          continue
        }
        if attempted { current.verificationAttempts += 1 }
        // A read that never lands (stale or skipped) spends no attempt, but must not keep
        // the desktop polled every 0.1 s forever: the watchdog takes over after a while.
        let unattemptedTooLong = !attempted && now - current.deadline >= 3
        let delays = CGWindowDiscoveryRetryTracker.retryDelays
        current.verification = !unattemptedTooLong && current.verificationAttempts < delays.count
          ? .scheduled(now + delays[current.verificationAttempts]) : .watchdog
        storage.frameCommitExpectations[id] = current
      }
    }
  }

  // MARK: pending observation events

  var windowSnapshotObservationGeneration: UInt64 {
    get { withLockedStorage { $0.windowSnapshotObservationGeneration } }
    set {
      withLockedStorage {
        $0.windowSnapshotObservationGeneration = newValue
        $0.preparedWindowReadRevisions.invalidate(processID: nil)
      }
    }
  }

  // MARK: window inventory

  var lastCGWindowInventory: [CGWindowRecord]? {
    withLockedStorage { $0.lastCGWindowInventory?.records }
  }

  var lastCGWindowInventorySnapshot: CGWindowInventory? {
    withLockedStorage { $0.lastCGWindowInventory }
  }

  func publishCGWindowInventory(_ inventory: CGWindowInventory?) {
    withLockedStorage { $0.lastCGWindowInventory = inventory }
  }

  func cgWindowDiscoveryStatus(now: TimeInterval) -> String {
    withLockedStorage { formattedCGWindowDiscoveryStatus($0.cgWindowDiscoveryDiagnostics, now: now) }
  }

  func dueCGWindowDiscoveryRetryProcessIDs(now: TimeInterval) -> Set<pid_t> {
    withLockedStorage { $0.cgWindowDiscoveryRetries.dueProcessIDs(now: now) }
  }

  var nextCGWindowDiscoveryRetryAt: TimeInterval? {
    withLockedStorage { $0.cgWindowDiscoveryRetries.nextRetryAt }
  }

  func borderStackingInventory(now: TimeInterval) -> [CGWindowRecord]? {
    withLockedStorage {
      $0.lastCGWindowInventory?.recordsForBorderStacking(
        generation: $0.windowSnapshotObservationGeneration, now: now
      )
    }
  }

  init(
    frameCoordinator: AXFrameCoordinator,
    userInputTracker: UserInputTracker
  ) {
    self.frameCoordinator = frameCoordinator
    self.userInputTracker = userInputTracker
    frameCoordinator.snapshotEngine = self
  }
}

extension SnapshotEngine {
  func makeWindow(
    element: AXUIElement,
    processID: pid_t,
    appID: String,
    config: Config,
    publicCGWindows: () -> [CGWindowRecord]?,
    monitors: [MonitorSnapshot],
    preferredWindowID: WindowID?,
    excluding usedCGWindowIDs: Set<CGWindowID>,
    preparedAttributes: AXWindowAttributes? = nil
  ) -> WindowDiscoveryResult {
    let attributes =
      preparedAttributes
      ?? windowAttributes(element, processID: processID)
    // Managed before a restart, or before it was hidden or left behind another tab: no cached element.
    let returningWindowIDs = preferredWindowID == nil
      ? self.hiddenWindowIDs.union(self.nativeTabHiddenMembersByWindowID.values.joined())
        .union(self.resumedWindowProcessIDs.filter { $0.value == processID }.keys)
      : []
    var narrowReturningIDs: Set<WindowID>?
    let geometry = windowGeometryDiscovery(
      minimized: attributes.minimized,
      managed: { frame in
        guard preferredWindowID == nil else { return true }
        guard !returningWindowIDs.isEmpty else { return false }
        let candidates = (publicCGWindows() ?? []).filter {
          $0.processID == processID && frameDistance($0.frame, frame) <= 80
        }.map { WindowID(rawValue: UInt64($0.id)) }
        narrowReturningIDs = returningWindowIDs.intersection(candidates)
        return narrowReturningIDs?.isEmpty == false
      },
      frame: { attributes.frame }
    )
    let frame: Rect
    switch geometry {
    case .unavailable:
      return .unavailable
    case .ignored:
      return .ignored(
        reason: attributes.minimized == true ? "AX-minimized" : frameBelowMinimumAreaReason,
        title: attributes.title
      )
    case .usable(let usableFrame):
      frame = usableFrame
    }
    let title = attributes.title
    let role = attributes.role
    let subrole = attributes.subrole
    let decision = config.decision(
      appID: appID, title: title, role: role, subrole: subrole, displays: monitors.compactMap(\.name))
    guard let publicCGWindows = publicCGWindows() else {
      return .unavailable
    }
    let eligibleCGWindows = eligibleCGWindowRecords(
      role: role,
      for: subrole,
      allowsConfiguredNonzeroLayer: decision.floating || decision.forceTiling,
      in: publicCGWindows
    )
    let publicRecord = cgWindowRecordForDiscovery(
      axWindowID: nil,
      preferredWindowID: preferredWindowID,
      processID: processID,
      title: title,
      frame: frame,
      records: eligibleCGWindows,
      excluding: usedCGWindowIDs
    )
    var record = publicRecord
    let hasEligiblePublicCandidate = eligibleCGWindows.contains {
      $0.processID == processID && !usedCGWindowIDs.contains($0.id)
    }
    let supportsExactWindowID = role == kAXWindowRole || role == kAXSheetRole
    if supportsExactWindowID
      && ((publicRecord == nil && hasEligiblePublicCandidate)
        || cgWindowDiscoveryNeedsExactID(
          preferredWindowID: preferredWindowID,
          processID: processID,
          title: title,
          frame: frame,
          records: eligibleCGWindows,
          excluding: usedCGWindowIDs
        ))
    {
      let axWindowID = {
        let provider = host!.windowIDProvider
        guard provider.probeResult == nil else { return provider.probedWindowID(for: element) }
        let assumedElement = AssumedThreadSafe(element)
        return onMain { $0.windowIDProvider.windowID(for: assumedElement.value) }
      }()
      if axWindowID == nil {
        self.publicWindowIDFallbackCount += 1
      } else {
        self.privateWindowIDLookupCount += 1
      }
      if let axWindowID {
        // The exact window is not listed yet: discovery retries rather than taking
        // another window's identity.
        record =
          cgWindowRecordForDiscovery(
            axWindowID: axWindowID,
            preferredWindowID: nil,
            processID: processID,
            title: title,
            frame: frame,
            records: eligibleCGWindows,
            excluding: usedCGWindowIDs
          ) ?? (record?.id == axWindowID ? record : nil)
      }
    }
    guard let resolvedWindowID = record?.id else {
      return .unmatched(title: title)
    }
    let windowID = WindowID(rawValue: UInt64(resolvedWindowID))
    if let narrowReturningIDs, !narrowReturningIDs.contains(windowID) {
      return .ignored(reason: frameBelowMinimumAreaReason, title: title)
    }
    let previousWindow = self.lastSnapshotWindows.first {
      $0.id == windowID && $0.processID == processID
    }
    let sizeConstraints = windowSizeConstraintsForSnapshot(
      previousWindow: previousWindow, overviewActive: self.overviewPresentationActive
    ) {
      onMain { platform in
        let provider = platform.borderBoundsProvider
        if !provider.constraintProbeSettled, let ownedWindowID = platform.borderManager.ownedSurfaceWindowID {
          provider.probe(ownedWindowID: ownedWindowID)
        }
        return provider.sizeConstraints(for: windowID)
      }
    }
    let monitorID = monitor(containing: frame, monitors: monitors)?.id
    return .discovered(
      Window(
        id: windowID,
        appID: appID,
        title: title,
        frame: frame,
        role: role,
        subrole: subrole,
        processID: processID,
        isModal: attributes.modal == true,
        monitorID: monitorID,
        forceTiling: false,
        minimumTiledWidth: sizeConstraints?.minimumWidth,
        maximumTiledWidth: sizeConstraints?.maximumWidth,
        maximumTiledHeight: sizeConstraints?.maximumHeight,
        minimumTiledHeight: sizeConstraints?.minimumHeight
      ), resolvedWindowID, decision
    )
  }

  func windowDisposition(
    _ window: Window,
    element: AXUIElement,
    rule: RuleWindow?,
    previousDisposition: WindowDisposition?,
    reuseCachedCapabilities: Bool,
    preparedModalState: Bool? = nil
  ) -> WindowClassification {
    // Discovery already dropped windows whose layer is ineligible.
    var input = WindowClassificationInput(
      appID: window.appID, role: window.role, subrole: window.subrole, title: window.title,
      fixedHeight: windowHasNonTilingSizeConstraints(
        minimumWidth: window.minimumTiledWidth,
        maximumWidth: window.maximumTiledWidth,
        minimumHeight: window.minimumTiledHeight,
        maximumHeight: window.maximumTiledHeight
      ) ? true : nil)
    if rule != nil || window.role != kAXWindowRole || window.subrole != kAXStandardWindowSubrole {
      // Nothing here decides on it, but the corners of the outline need it.
      if rule != nil || window.subrole == kAXFloatingWindowSubrole,
        withLockedStorage({ $0.closeButtonPresence[window.id] == nil }) {
        _ = readCloseButton(of: window.id, element)
      }
      if rule == nil, window.subrole == kAXDialogSubrole {
        var modal: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXModalAttribute as CFString, &modal)
        let closeButton = readCloseButton(of: window.id, element)
        if closeButton == .unavailable {
          return WindowClassification(disposition: previousDisposition ?? .unavailable, reason: "AX-metadata-unavailable")
        }
        input.closeButton = closeButton.value
        input.modal = modal as? Bool ?? false
      } else if rule == nil, isAppDrawnPopup(subrole: window.subrole, isModal: false) {
        // Only popup subroles hinge on modality: a modal one is a real dialog.
        input.modal = preparedModalState ?? {
          var modal: CFTypeRef?
          AXUIElementCopyAttributeValue(element, kAXModalAttribute as CFString, &modal)
          return modal as? Bool ?? false
        }()
      }
      return tracedClassification(window.id, input, rule: rule)
    }
    if reuseCachedCapabilities,
      var capabilities = self.windowManagementCapabilities[window.id]
    {
      self.windowManagementMetadataReuseCount += 1
      let refreshedModalState: Bool?
      if let preparedModalState {
        refreshedModalState = preparedModalState
      } else {
        var modalValue: CFTypeRef?
        let modalError = AXUIElementCopyAttributeValue(
          element,
          kAXModalAttribute as CFString,
          &modalValue
        )
        refreshedModalState = resolvedWindowModalState(
          error: modalError,
          observedValue: modalValue as? Bool,
          cachedValue: capabilities.isModal
        )
      }
      if let refreshedModalState {
        capabilities.isModal = refreshedModalState
        self.windowManagementCapabilities[window.id] = capabilities
      }
      capabilities.apply(to: &input)
      return tracedClassification(window.id, input, rule: nil)
    }
    self.windowManagementMetadataReadCount += 1
    let closeButtonRead = windowButtonState(element, kAXCloseButtonAttribute)
    var sizeSettable = DarwinBoolean(false)
    let sizeSettableError = AXUIElementIsAttributeSettable(
      element,
      kAXSizeAttribute as CFString,
      &sizeSettable
    )
    var modalValue: CFTypeRef?
    let modalError = AXUIElementCopyAttributeValue(
      element,
      kAXModalAttribute as CFString,
      &modalValue
    )
    guard
      let isModal = resolvedWindowModalState(
        error: modalError,
        observedValue: modalValue as? Bool,
        cachedValue: self.windowManagementCapabilities[window.id]?.isModal
      )
    else {
      return WindowClassification(disposition: previousDisposition ?? .unavailable, reason: "AX-modal-unavailable")
    }
    if closeButtonRead == .unavailable || axMetadataErrorIsTransient(sizeSettableError) {
      return WindowClassification(disposition: previousDisposition ?? .unavailable, reason: "AX-metadata-unavailable")
    }
    let canResize = windowCanResize(
      sizeSettableError: sizeSettableError,
      isSettable: sizeSettable.boolValue
    )
    // Only a window whose cached AX capabilities could tile needs the extra reads.
    let growable = closeButtonRead.value != nil && canResize
    let fullScreenRead: WindowButtonRead = growable ? windowButtonState(element, kAXFullScreenButtonAttribute) : .absent
    if fullScreenRead == .unavailable {
      return WindowClassification(disposition: previousDisposition ?? .unavailable, reason: "AX-metadata-unavailable")
    }
    let zoomRead: WindowButtonRead =
      growable && fullScreenRead.value != true ? windowButtonState(element, kAXZoomButtonAttribute) : .absent
    if zoomRead == .unavailable {
      return WindowClassification(disposition: previousDisposition ?? .unavailable, reason: "AX-metadata-unavailable")
    }
    let capabilities = WindowManagementCapabilities(
      closeButton: closeButtonRead.value,
      canResize: canResize,
      zoomButton: zoomRead.value,
      fullScreenButton: fullScreenRead.value,
      isModal: isModal
    )
    self.windowManagementCapabilities[window.id] = capabilities
    capabilities.apply(to: &input)
    return tracedClassification(window.id, input, rule: nil)
  }

  /// Records a trace line only when a window's inputs or outcome change, so repeated refreshes stay quiet.
  private func tracedClassification(
    _ id: WindowID, _ input: WindowClassificationInput, rule: RuleWindow?
  ) -> WindowClassification {
    let outcome = classifyWindow(input, rule: rule)
    let line = windowClassificationTrace(id, input, rule: rule, outcome)
    if withLockedStorage({ $0.windowClassificationTraces.updateValue(line, forKey: id) }) != line {
      frameCoordinator.recordTrace(line)
    }
    return outcome
  }

  func focusedWindowID(
    in windows: [Window],
    frontmostProcessID: pid_t?,
    requiresConfirmedWindow: Bool = false
  ) -> WindowID? {
    if let focus = self.discoveryMeasurementAccess?.nativeFocus { return focus(windows) }
    // Stored once per read, on every exit: pointer focus never sees a half-done read.
    var focusedPopup = false
    defer { self.nativeFocusIsAppPopup = focusedPopup }
    let system = AXUIElementCreateSystemWide()
    let focusedApplication: CFTypeRef? = AXMessagingTimeoutAccess.shared
      .withTimeout(
        accessibilityReadTimeoutSeconds,
        elements: [system]
      ) {
        var value: CFTypeRef?
        guard
          AXUIElementCopyAttributeValue(
            system,
            kAXFocusedApplicationAttribute as CFString,
            &value
          ) == .success
        else {
          return nil
        }
        return value
      }
    var focusedProcessID: pid_t = 0
    let systemFocusedElement = focusedApplication.map { $0 as! AXUIElement }
    let readFocusedProcessID = systemFocusedElement.map { element in
      AXMessagingTimeoutAccess.shared.withTimeout(
        accessibilityReadTimeoutSeconds,
        elements: [element]
      ) {
        AXUIElementGetPid(element, &focusedProcessID) == .success
      }
    } ?? false
    let verifiedNativeFocusProcessID = frontmostProcessID.flatMap { processID in
      nativeFocusEventMatchesTarget(
        eventPending: self.nativeFocusEventPending,
        eventProcessIDs: self.nativeFocusEventProcessIDs,
        hasUnknownEventProcess: self.nativeFocusEventHasUnknownProcess,
        focusedProcessID: processID
      ) ? processID : nil
    }
    let resolvedProcessID = consistentFocusedProcessID(
      accessibilityProcessID: readFocusedProcessID ? focusedProcessID : nil,
      frontmostProcessID: frontmostProcessID,
      verifiedNativeFocusProcessID: verifiedNativeFocusProcessID
    )
    guard let resolvedProcessID else {
      return nil
    }
    if !readFocusedProcessID && self.nativeFocusEventPending
      && verifiedNativeFocusProcessID != resolvedProcessID
    { return nil }
    // A missing system-wide AX answer can still be confirmed by a fresh
    // focused-window read from the frontmost app; a conflicting answer cannot.
    if requiresConfirmedWindow && readFocusedProcessID && focusedProcessID != resolvedProcessID
      && verifiedNativeFocusProcessID != resolvedProcessID
    { return nil }
    let focusedApplicationElement: AXUIElement =
      readFocusedProcessID && focusedProcessID == resolvedProcessID
      ? systemFocusedElement! : AXUIElementCreateApplication(resolvedProcessID)
    if resolvedProcessID != focusedProcessID && !requiresConfirmedWindow {
      if let stable = stableWindowID(
        processID: resolvedProcessID,
        in: windows
      ) { return stable }
    }
    let backsOff = self.unresponsiveRetries[resolvedProcessID].map { $0.retryAt > discoveryNow } ?? false
    let focusedWindow: CFTypeRef? = backsOff ? nil : AXMessagingTimeoutAccess.shared.withTimeout(
      accessibilityReadTimeoutSeconds,
      elements: [focusedApplicationElement]
    ) {
      copyAttribute(focusedApplicationElement, name: kAXFocusedWindowAttribute, processID: resolvedProcessID)
    }
    guard let focusedWindow else {
      return requiresConfirmedWindow ? nil : stableWindowID(processID: resolvedProcessID, in: windows)
    }
    let focusedElement = focusedWindow as! AXUIElement
    if let exact = elements.first(where: { CFEqual($0.value, focusedElement) }) {
      return exact.key
    }
    focusedPopup = AXMessagingTimeoutAccess.shared.withTimeout(
      accessibilityReadTimeoutSeconds, elements: [focusedElement]
    ) {
      var values: CFArray?
      AXUIElementCopyMultipleAttributeValues(focusedElement,
        [kAXSubroleAttribute, kAXModalAttribute] as CFArray, [], &values)
      let read = values as? [Any] ?? []
      return isAppDrawnPopup(subrole: read.first as? String, isModal: read.dropFirst().first as? Bool ?? false)
    } ?? false
    guard
      let focusedFrame = AXMessagingTimeoutAccess.shared.withTimeout(
        accessibilityReadTimeoutSeconds,
        elements: [focusedElement],
        perform: { frame(of: focusedElement) }
      )
    else {
      return requiresConfirmedWindow ? nil : stableWindowID(processID: resolvedProcessID, in: windows)
    }
    return focusedWindowIDMatchingFrame(
      processID: resolvedProcessID,
      focusedFrame: focusedFrame,
      windows: windows
    )
  }

  /// Activation fallback for slow-AX processes. When AX focus confirmation
  /// lags a genuine app activation, performs one bounded fresh read of the
  /// frontmost process's AX window list and admits its window only when that
  /// read proves there is exactly one window and it is the single managed
  /// one. A sibling created but not yet discovered appears in the fresh
  /// list, forcing nil so multi-window cases keep requiring AX
  /// confirmation. Returns nil for unknown processes and on AX timeout.
  func singleFreshWindowID(
    frontmostProcessID: pid_t?,
    in windows: [Window]
  ) -> WindowID? {
    guard let frontmostProcessID,
      let appElement = applications[frontmostProcessID]
    else { return nil }
    let rawWindows: [AXUIElement]? = AXMessagingTimeoutAccess.shared.withTimeout(
      accessibilityReadTimeoutSeconds,
      elements: [appElement]
    ) {
      copyElements(appElement, attribute: kAXWindowsAttribute)
    }
    guard rawWindows?.count == 1,
      let rawWindow = rawWindows?.first,
      let match = singleManagedWindowID(processID: frontmostProcessID, in: windows),
      let element = elements[match],
      CFEqual(rawWindow, element)
    else { return nil }
    return match
  }

  func stableWindowID(
    processID: pid_t?,
    in windows: [Window]
  ) -> WindowID? {
    guard let processID else { return nil }
    let candidates = windows.filter { $0.processID == processID }
    let verifiedSingleWindowPendingFocus =
      nativeFocusEventMatchesTarget(
        eventPending: self.nativeFocusEventPending,
        eventProcessIDs: self.nativeFocusEventProcessIDs,
        hasUnknownEventProcess: self.nativeFocusEventHasUnknownProcess,
        focusedProcessID: processID
      ) && candidates.count == 1
    guard !self.nativeFocusEventPending || verifiedSingleWindowPendingFocus else { return nil }
    if let previous = self.lastFocusedWindowByProcess[processID],
      candidates.contains(where: { $0.id == previous })
    {
      return previous
    }
    return candidates.count == 1 ? candidates[0].id : nil
  }

  func frame(of element: AXUIElement) -> Rect? {
    guard let positionValue = copyAttribute(element, name: kAXPositionAttribute),
      let sizeValue = copyAttribute(element, name: kAXSizeAttribute)
    else { return nil }
    return frameFromAXValues(positionValue: positionValue, sizeValue: sizeValue)
  }

  /// Accessibility evidence that a window shows native tabs: an `AXTabGroup` with two or
  /// more tabs in its title bar.
  func nativeWindowHasTabs(in element: AXUIElement, windowFrame: Rect) -> Bool {
    copyElements(element, attribute: kAXChildrenAttribute)?.contains { child in
      value(child, attribute: kAXRoleAttribute, as: String.self) == kAXTabGroupRole
        && frame(of: child).map {
          nativeTabGroupFrameIsInWindowChrome($0, windowFrame: windowFrame)
        } == true
        && (copyElements(child, attribute: kAXTabsAttribute)?.count ?? 0) > 1
    } ?? false
  }

  func windowAttributes(
    _ element: AXUIElement,
    processID: pid_t
  ) -> AXWindowAttributes {
    windowAttributeDiscoveryRead(element, processID: processID, includingRelationships: false).attributes
  }

  func windowAttributeDiscoveryRead(
    _ element: AXUIElement, processID: pid_t, includingRelationships: Bool
  ) -> (attributes: AXWindowAttributes, parent: AXUIElement?, sheets: [AXUIElement]?) {
    let access = self.discoveryMeasurementAccess
    if let access, access.batchedAttributeReadError == nil {
      let attributes = readUnlessUnresponsive(processID) {
        let attributes = access.windowAttributes(element, processID)
        return (attributes.role == nil ? .cannotComplete : .success, attributes)
      }.value ?? AXWindowAttributes(minimized: nil, frame: nil, title: "", role: nil, subrole: nil)
      let relation = includingRelationships ? access.relationships(element) : (parent: nil, sheets: [])
      return (attributes, relation.parent, relation.sheets)
    }
    let elementIdentity = AXWindowElementIdentity(
      processID: processID,
      element: element
    )
    if self.multipleAttributeReadsSupportedByProcess[processID] != false {
      var copied: (error: AXError, attributes: AXWindowAttributes?, parent: AXUIElement?, sheets: [AXUIElement]?)
        = (.cannotComplete, nil, nil, nil)
      _ = readUnlessUnresponsive(processID) {
        copied = access?.batchedAttributeReadError.map { ($0(element), nil, nil, nil) }
          ?? copyBatchedWindowAttributes(element, includingTransientRelationships: includingRelationships)
        return (copied.error, copied.attributes)
      }
      // Neither a timeout nor a refusal says anything about support for batched reads.
      guard copied.error != .cannotComplete else {
        return (AXWindowAttributes(minimized: nil, frame: nil, title: "", role: nil, subrole: nil), nil, nil)
      }
      let fallBack = withLockedStorage { storage in
        if copied.attributes != nil {
          storage.multipleAttributeReadsSupportedByProcess[processID] = true
          storage.failedBatchedWindowAttributeReadsByElement[elementIdentity] = nil
          storage.batchedWindowAttributeReadCount += 1
          return false
        }
        let failures = storage.failedBatchedWindowAttributeReadsByElement[elementIdentity, default: 0] + 1
        storage.failedBatchedWindowAttributeReadsByElement[elementIdentity] = failures
        if copied.error == .notImplemented || copied.error == .attributeUnsupported
          || shouldDisableBatchedWindowAttributeReads(failureCount: failures)
        {
          storage.multipleAttributeReadsSupportedByProcess[processID] = false
          storage.failedBatchedWindowAttributeReadsByElement = storage.failedBatchedWindowAttributeReadsByElement.filter { $0.key.processID != processID }
          return true
        }
        return false
      }
      if let attributes = copied.attributes { return (attributes, copied.parent, copied.sheets) }
      guard fallBack else {
        return (AXWindowAttributes(minimized: nil, frame: nil, title: "", role: nil, subrole: nil), nil, nil)
      }
    }
    withLockedStorage { $0.fallbackWindowAttributeReadCount += 1 }
    // Read one by one through the same guard: a hung app costs one timeout here too.
    func read(_ name: String) -> CFTypeRef? { copyAttribute(element, name: name, processID: processID) }
    let attributes = fallbackWindowAttributes(
      minimized: { read(kAXMinimizedAttribute) as? Bool },
      frame: {
        guard let position = read(kAXPositionAttribute), let size = read(kAXSizeAttribute) else { return nil }
        return frameFromAXValues(positionValue: position, sizeValue: size)
      },
      title: { read(kAXTitleAttribute) as? String },
      role: { read(kAXRoleAttribute) as? String },
      subrole: { read(kAXSubroleAttribute) as? String },
      modal: { read(kAXModalAttribute) as? Bool }
    )
    return (attributes, nil, nil)
  }

  func copyAttribute(_ element: AXUIElement, name: String) -> CFTypeRef? {
    copyAXAttribute(element, name: name)
  }

  func copyAttribute(_ element: AXUIElement, name: String, processID: pid_t) -> CFTypeRef? {
    readUnlessUnresponsive(processID) {
      var value: CFTypeRef?
      let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
      return (error, error == .success ? value : nil)
    }.value
  }

  /// Every read of a hung app costs the whole timeout and holds up the other apps in the pass:
  /// after the first one, the rest of the pass answers for it.
  func readUnlessUnresponsive<Value>(
    _ processID: pid_t, _ read: () -> (error: AXError, value: Value?)
  ) -> (error: AXError, value: Value?) {
    guard !self.unresponsiveProcessIDs.contains(processID) else { return (.cannotComplete, nil) }
    let askedAt = discoveryNow
    let result = read()
    let now = discoveryNow
    // A launching or quitting app refuses at once, which costs nothing: only a wait means a hang.
    if result.error == .cannotComplete, now - askedAt >= TimeInterval(accessibilityReadTimeoutSeconds) / 2 {
      withLockedStorage { state in
        guard state.unresponsiveProcessIDs.insert(processID).inserted else { return }
        let passes = (state.unresponsiveRetries[processID]?.passes ?? 0) + 1
        state.unresponsiveRetries[processID] = (passes, now + min(0.1 * pow(2, Double(passes - 1)), 0.5))
      }
    }
    return result
  }

  func value<Value>(
    _ element: AXUIElement,
    attribute: String,
    as type: Value.Type
  ) -> Value? {
    copyAttribute(element, name: attribute) as? Value
  }

  func copyElements(_ element: AXUIElement, attribute: String) -> [AXUIElement]? {
    copyAttribute(element, name: attribute) as? [AXUIElement]
  }
}

extension SnapshotEngine {
  @discardableResult
  func synchronizeProcessWindowRetryDeadlines(now: TimeInterval) -> [pid_t: TimeInterval] {
    withLockedStorage { state in
      let unmatched = state.unmatchedWindowElementsByProcess.compactMap { pid, elements in
        !elements.isEmpty && unmatchedWindowRetryIsPending(attempts: state.unmatchedWindowRetryAttemptsByProcess[pid] ?? 0)
          ? pid : nil
      }
      let failedLists = state.windowListReadRetryAttemptsByProcess.compactMap { pid, attempts in
        unmatchedWindowRetryIsPending(attempts: attempts) ? pid : nil
      }
      let retained = retainedWindowRefreshProcessIDs(
        retainedWindowIDs: state.retainedWindowIDs, processIDs: state.processIDs
      ).intersection(state.applications.keys)
      let settlingTabs = state.nativeTabSettleDeadlines.compactMap { $0.value > now ? $0.key : nil }
      let pending = Set(unmatched).union(failedLists).union(retained).union(settlingTabs)
      var deadlines = state.processWindowRetryDeadlines.filter { pending.contains($0.key) }
      for pid in pending where deadlines[pid] == nil { deadlines[pid] = now + 0.1 }
      for (windowID, deadline) in state.retainedWindowDeadlines {
        guard let pid = state.processIDs[windowID], pending.contains(pid) else { continue }
        deadlines[pid] = min(deadlines[pid] ?? deadline, deadline)
      }
      state.processWindowRetryDeadlines = deadlines
      return deadlines
    }
  }

  func recordProcessWindowRetryRead(processID: pid_t, now: TimeInterval, retained: Set<WindowID>) {
    withLockedStorage { state in
      let pending = state.unmatchedWindowElementsByProcess[processID]?.isEmpty == false
        && unmatchedWindowRetryIsPending(attempts: state.unmatchedWindowRetryAttemptsByProcess[processID] ?? 0)
        || state.windowListReadRetryAttemptsByProcess[processID].map { unmatchedWindowRetryIsPending(attempts: $0) } == true
        || !retained.isEmpty
      if !state.unresponsiveProcessIDs.contains(processID) {
        state.unresponsiveRetries[processID] = nil
      } else if pending, let retry = state.unresponsiveRetries[processID] {
        state.processWindowRetryDeadlines[processID] = retry.retryAt
        return
      }
      let previous = state.processWindowRetryDeadlines[processID]
      state.processWindowRetryDeadlines[processID] = pending
        ? (previous.map { $0 > now + 0.000001 ? min($0, now + 0.1) : now + 0.1 } ?? now + 0.1)
        : nil
    }
  }

  func recordWindowListRetryResult(processID: pid_t, succeeded: Bool, now: TimeInterval) {
    withLockedStorage { state in
      let previous = state.windowListReadRetryAttemptsByProcess[processID]
      if !succeeded, previous != nil,
        let deadline = state.processWindowRetryDeadlines[processID], deadline > now + 0.000001
      { return }
      state.windowListReadRetryAttemptsByProcess[processID] = updatedWindowListReadRetryAttempts(
        previousAttempts: previous, readSucceeded: succeeded
      )
    }
  }

  func dueProcessWindowRetryIDs(now: TimeInterval) -> Set<pid_t> {
    let owners = self.processIDs, ownerRetries = self.transientOwnerResolutionRetryAfter
    let deadlines = Array(synchronizeProcessWindowRetryDeadlines(now: now))
      + ownerRetries.compactMap { id, deadline in owners[id].map { ($0, deadline) } }
    let returning = self.desktopWindowsReturn.map { $0.retryAt <= now } == true ? returningProcessIDs(now: now) : []
    return Set(deadlines.compactMap { processID, deadline in deadline <= now + 0.000001 ? processID : nil }).union(returning)
  }

  /// Apps whose windows come back with their desktop. A hung one waits for its own retry.
  func returningProcessIDs(now: TimeInterval) -> Set<pid_t> {
    let retries = self.unresponsiveRetries
    return (self.desktopWindowsReturn?.processIDs ?? []).filter { retries[$0].map { $0.retryAt <= now } ?? true }
  }

  func nextProcessWindowRetryAt(now: TimeInterval) -> TimeInterval? {
    let ownerRetries = self.transientOwnerResolutionRetryAfter
    return (Array(synchronizeProcessWindowRetryDeadlines(now: now).values) + ownerRetries.values
      + [self.desktopWindowsReturn?.retryAt].compactMap { $0 }).min()
  }
}
