import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

@NavigationActor
extension MacOSPlatform {
  func consumeAcceptedFrames(_ observations: [BorderGeometryObservation],
    handler: (([WindowID: Rect]) -> Void)?) {
    let frames = snapshotEngine.consumeAcceptedFrames(observations)
    if !frames.isEmpty { handler?(frames) }
  }

  /// The next snapshot may not read a window a layout held back again: its correction must outlive it.
  public func keepFrameCorrections(of windowIDs: Set<WindowID>) {
    snapshotEngine.withLockedStorage { storage in
      storage.pendingFrameDebtWindowIDs.formUnion(windowIDs.filter { storage.pendingFrameCorrections[$0] != nil })
    }
  }

  public func completedSize(for windowID: WindowID) -> CGSize? {
    frameCoordinator.completedSize(for: windowID)
  }

  public func apply(
    _ assignments: [FrameAssignment],
    ribbonFrames: [FrameAssignment] = [],
    hiddenWindowIDs requestedHiddenWindowIDs: Set<WindowID> = [],
    hiddenUnlessSlid: Set<WindowID> = [],
    skipping requestedSkippedWindowIDs: Set<WindowID> = [],
    asynchronousPositionTimeoutSeconds: Float = 0.016,
    animated: Bool = false,
    positionsOnly: Bool = false,
    updateVisibility: Bool = true,
    stagesVisibleBeforeParking: Bool = false,
    focusWindowIDAfterCommit: WindowID? = nil,
    focusInputTimestampAfterCommit: TimeInterval? = nil,
    cursorWarpWindowIDAfterCommit: WindowID? = nil,
    cursorWarpInputTimestampAfterCommit: TimeInterval? = nil,
    focusCompletionAfterCommit:
      (@NavigationActor @Sendable (NativeFocusResult) -> Void)? = nil,
    cursorWarpIsCurrentAfterCommit:
      (@NavigationActor @Sendable () -> Bool)? = nil,
    focusRequestIDAfterCommit:
      (@NavigationActor @Sendable (NativeFocusRequestID?) -> Void)? = nil,
    /// Accepted frames, and the windows this apply wrote position-only (their size was not asked).
    acceptedFrameHandler:
      (@NavigationActor @Sendable ([WindowID: Rect], Set<WindowID>) -> Void)? = nil,
    commandPerformance: CommandPerformanceContext? = nil,
    source: String = "platform"
  ) {
    let skippedWindowIDs = requestedSkippedWindowIDs.union(nativeFullscreenWindowIDs)
    if let simulatedBackend {
      let hiddenWindowIDs = requestedHiddenWindowIDs.union(hiddenUnlessSlid)
      lastHiddenWindowIDs = hiddenWindowIDs
      let accepted = simulatedBackend.applyFrames(
        assignments, hiddenWindowIDs: hiddenWindowIDs, skippedWindowIDs: skippedWindowIDs,
        positionsOnly: positionsOnly, animated: animated, source: source
      )
      for assignment in assignments where !skippedWindowIDs.contains(assignment.windowID) {
        targetFrames[assignment.windowID] = assignment.frame
      }
      for (windowID, frame) in accepted { latestObservedFrames[windowID] = frame }
      if !accepted.isEmpty { acceptedFrameHandler?(accepted, positionsOnly ? Set(accepted.keys) : []) }
      if let focusWindowIDAfterCommit {
        let requestID = focus(
          focusWindowIDAfterCommit,
          unlessUserInputAfter: focusInputTimestampAfterCommit,
          cursorWarpUnlessPointerMovedAfter: cursorWarpInputTimestampAfterCommit,
          cursorWarpIsCurrent: cursorWarpIsCurrentAfterCommit,
          completion: focusCompletionAfterCommit
        )
        focusRequestIDAfterCommit?(requestID)
      }
      return
    }
    let previousRibbonFrames = previousLogicalRibbonFrames
    // An animated layout that cannot write a window yet (its native focus still pending,
    // a closed window's neighbour) leaves it in place; the next layout writing it, even
    // a plain sync, moves it on the overlay instead of at once.
    let animates = animated && windowProxySources.contains(source)
    if animates {
      deferredRibbonMoves = windowProxyDeferredMoves(ribbonFrames, previous: previousRibbonFrames,
        skipped: skippedWindowIDs)
    }
    let resumed = deferredRibbonMoves.subtracting(skippedWindowIDs)
      .intersection(ribbonFrames.map(\.windowID))
    var history = windowProxyRibbonHistory(ribbonFrames,
      previous: previousRibbonFrames, monitors: windowProxyMonitors)
    for id in deferredRibbonMoves.intersection(skippedWindowIDs) { history[id] = previousRibbonFrames[id] }
    // Behind a full-screen Space nothing is written: the ribbon stays where the user left it.
    let frozen = windowProxyMonitors.filter { !$0.windowIDs.isDisjoint(with: nativeFullscreenWindowIDs) }
      .reduce(nativeFullscreenWindowIDs) { $0.union($1.windowIDs) }.intersection(skippedWindowIDs)
    for id in frozen where previousRibbonFrames[id] != nil { history[id] = previousRibbonFrames[id] }
    previousLogicalRibbonFrames = history
    let previousPlaceholderFrames = previousNativeFullscreenRibbonFrames
    previousNativeFullscreenRibbonFrames = nativeFullscreenRibbonPlaceholders.mapValues(\.frame)
    deferredRibbonMoves.subtract(resumed)
    frameSubmissionGeneration &+= 1
    let submissionGeneration = frameSubmissionGeneration
    let horizontalRibbonNavigation = source == "command-animation" && positionsOnly && !ribbonFrames.isEmpty
    let displayFrames = lastMonitorFrames
    var horizontalOnlyWindowIDs = Set<WindowID>()
    let slidingMonitors = windowProxyMonitors.filter { $0.workspaceShift != nil }
    let requestsSlide = !slidingMonitors.isEmpty
    // A drawn slide moves only its own monitor's windows; a refused one moves nothing, so sizes land now.
    let slidingWindowIDs = slidingMonitors.reduce(into: Set<WindowID>()) { $0.formUnion($1.windowIDs) }
    var slid = false
    if windowProxiesEnabled {
      let resumes = !animates && !resumed.isEmpty
      slid = applyWindowProxies(assignments: assignments, ribbonFrames: ribbonFrames,
        previousRibbonFrames: previousRibbonFrames, previousPlaceholderFrames: previousPlaceholderFrames,
        skippedWindowIDs: skippedWindowIDs,
        hiddenWindowIDs: requestedHiddenWindowIDs, source: resumes ? "native-focus-animation" : source,
        animated: animated || resumes)
    }
    if requestsSlide { frameCoordinator.recordTrace("workspace-slide drawn=\(slid)") }
    // A refused slide switches at once: offscreen columns park as without one.
    let hiddenWindowIDs = requestsSlide && !slid
      ? requestedHiddenWindowIDs.union(hiddenUnlessSlid) : requestedHiddenWindowIDs
    // One switch, one slide: a later apply (a restore, a repair) must not reuse it.
    for index in windowProxyMonitors.indices { windowProxyMonitors[index].workspaceShift = nil }
    // Native windows jump once to their targets, under the overlay when it draws the motion.
    let applyStartedAt = ProcessInfo.processInfo.systemUptime
    let tracesInitialFrame = !newlyDiscoveredWindowIDs.isEmpty
    if tracesInitialFrame {
      let discoveredIDs = newlyDiscoveredWindowIDs.sorted {
        $0.rawValue < $1.rawValue
      }.map { String($0.rawValue) }.joined(separator: ",")
      frameCoordinator.recordTrace("initial-apply ids=[\(discoveredIDs)]")
    }
    // Read once: each accessor below takes a lock and copies its whole table.
    let writeHistory = frameCoordinator.writeHistory()
    let actualFrames = sizeInsistences.isEmpty ? [:] : latestObservedFrames
    var keptSizeWindowIDs = Set<WindowID>()
    let assignments = sizeInsistences.isEmpty ? assignments : assignments.map {
      let asked = CGSize(width: $0.frame.width, height: $0.frame.height)
      // Another size ends the question, even one the window already has.
      if let last = sizeInsistences[$0.windowID]?.asked, !sizesMatch(last, asked) {
        sizeInsistences[$0.windowID] = nil
      }
      guard !writeHistory.unansweredSizes.contains($0.windowID),
        let frame = frameKeepingRefusedSize($0.frame, insistence: sizeInsistences[$0.windowID],
          actual: actualFrames[$0.windowID], monitorFrames: displayFrames) else { return $0 }
      keptSizeWindowIDs.insert($0.windowID)
      return FrameAssignment(windowID: $0.windowID, frame: frame)
    }
    let previousTargetFrames = targetFrames
    let effectiveHiddenWindowIDs = hiddenWindowsPreservingSkippedWindows(
      previous: lastHiddenWindowIDs,
      desired: hiddenWindowIDs,
      skippedWindowIDs: skippedWindowIDs
    )
    heldBackWindowIDs = Set(assignments.lazy.filter { skippedWindowIDs.contains($0.windowID)
      && (previousTargetFrames[$0.windowID] != $0.frame
        || effectiveHiddenWindowIDs.contains($0.windowID) != hiddenWindowIDs.contains($0.windowID))
    }.map(\.windowID))
    let coordinatorWasBusy = frameCoordinator.isBusy
    let unwrittenWindowIDs = coordinatorWasBusy ? frameCoordinator.pendingWindowIDs : []
    var writeIntents: [WindowID: (position: Bool, size: Bool)] = [:]
    var positionOnlyWrites = Set<WindowID>()
    var referenceFrames: [WindowID: Rect] = [:]
    let now = snapshotEngine.discoveryNow
    let openingDeadlines = initialFrameSettlementDeadlines
    let (corrections, observedFrames, snapshotFrames, commitExpectations, enhancedUI) =
      snapshotEngine.withLockedStorage { storage in
        (storage.pendingFrameCorrections, storage.latestObservedFrames,
          Dictionary(storage.lastSnapshotWindows.lazy.map { ($0.id, $0.frame) }) { first, _ in first },
          storage.frameCommitExpectations, storage.enhancedUIByProcess)
      }
    for assignment in assignments where !skippedWindowIDs.contains(assignment.windowID) {
      let horizontalOnly = horizontalRibbonNavigation && framesShareDisplay(
        previousTargetFrames[assignment.windowID] ?? assignment.frame, assignment.frame, displays: displayFrames)
      if horizontalOnly { horizontalOnlyWindowIDs.insert(assignment.windowID) }
      let reference = frameApplicationReference(
        pendingCorrection: corrections[assignment.windowID],
        completedPosition: writeHistory.completedPositions[assignment.windowID],
        previousTarget: previousTargetFrames[assignment.windowID],
        // A slow app can apply a write after it timed out: its completed position is then stale.
        prefersCompletedPosition: horizontalOnly
          && writeHistory.latestWriteSucceeded[assignment.windowID] != false,
        // Only a kept target: a new target already differs from the previous one.
        previousTargetUnwritten: unwrittenWindowIDs.contains(assignment.windowID)
          && previousTargetFrames[assignment.windowID] == assignment.frame,
        unconfirmedPosition: writeHistory.unconfirmedPositions[assignment.windowID],
        nativeReference: observedFrames[assignment.windowID] ?? snapshotFrames[assignment.windowID]
      )
      guard var reference else { continue }
      if keptSizeWindowIDs.contains(assignment.windowID) {
        // Already there: asking for the kept size would start the refused one over.
        reference.width = assignment.frame.width
        reference.height = assignment.frame.height
      }
      let writesPositionOnly = positionsOnly
        && (!requestsSlide || slid && slidingWindowIDs.contains(assignment.windowID))
      if writesPositionOnly { positionOnlyWrites.insert(assignment.windowID) }
      let intent = frameWriteIntent(
        reference: reference,
        target: assignment.frame,
        positionsOnly: writesPositionOnly,
        horizontalOnly: horizontalOnly
      )
      if intent.position || intent.size {
        writeIntents[assignment.windowID] = (intent.position, intent.size)
        referenceFrames[assignment.windowID] = reference
      }
      if intent.size {
        let asked = CGSize(width: assignment.frame.width, height: assignment.frame.height)
        // An app that is still opening, or did not answer, has refused nothing yet.
        let seen = !writeHistory.unansweredSizes.contains(assignment.windowID)
          && openingDeadlines[assignment.windowID].map { $0 > now } != true
          ? corrections[assignment.windowID].map { CGSize(width: $0.width, height: $0.height) } : nil
        if sizeInsistences[assignment.windowID]?.askAgain(seen: seen) == nil {
          sizeInsistences[assignment.windowID] = SizeInsistence(asked: asked)
        }
      }
    }
    let positionOnlyWindowIDs = positionOnlyWrites
    if !writeIntents.isEmpty {
      invalidatePointerHitTestCache()
    }
    snapshotEngine.withLockedStorage {
      $0.targetFrames = frameTargetsPreservingSkippedWindows(
        previous: $0.targetFrames,
        assignments: assignments,
        skippedWindowIDs: skippedWindowIDs
      )
    }
    if !sizeInsistences.isEmpty {
      let targets = targetFrames
      sizeInsistences = sizeInsistences.filter { targets[$0.key] != nil }
    }
    if let commandPerformance {
      let performancePlan = commandPerformanceFramePlan(
        writeWindowIDs: Set(writeIntents.keys),
        hiddenWindowIDs: effectiveHiddenWindowIDs,
        availableWindowIDs: Set(elements.keys)
      )
      recordCommandPlan(
        commandPerformance,
        expectedWindowIDs: performancePlan.expectedWindowIDs,
        hasFrameWrites: performancePlan.hasMeasuredFrameWrites,
        at: ProcessInfo.processInfo.systemUptime
      )
    }
    var writePerformanceByWindowID: [WindowID: CommandPerformanceContext] = [:]
    var startFrames = referenceFrames
    if coordinatorWasBusy {
      // Fresh: the busy coordinator may have completed writes since the read above.
      let landed = frameCoordinator.writeHistory()
      for windowID in Array(startFrames.keys) {
        guard let reference = startFrames[windowID] else { continue }
        let position = landed.completedPositions[windowID]
        let size = landed.completedSizes[windowID]
        startFrames[windowID] = Rect(
          x: position.map { Double($0.x) } ?? reference.x,
          y: position.map { Double($0.y) } ?? reference.y,
          width: size.map { Double($0.width) } ?? reference.width,
          height: size.map { Double($0.height) } ?? reference.height)
      }
    }
    for assignment in assignments
    where newlyDiscoveredWindowIDs.contains(assignment.windowID)
      && previousTargetFrames[assignment.windowID] == nil
      && !hiddenWindowIDs.contains(assignment.windowID)
      && writeIntents[assignment.windowID] != nil
      && !requiresVerifiedOffscreenWrite(
        frame: assignment.frame,
        monitorFrames: lastMonitorFrames
      )
    {
      snapshotEngine.withLockedStorage {
        $0.initialFrameSettlementDeadlines[assignment.windowID] = now + initialSettlementHorizon
      }
    }
    let settlementDeadlines = initialFrameSettlementDeadlines
    for assignment in assignments
    where !hiddenWindowIDs.contains(assignment.windowID)
      && writeIntents[assignment.windowID] != nil
    {
      guard let start = startFrames[assignment.windowID] else { continue }
      let initialFrameSettlement =
        settlementDeadlines[assignment.windowID].map { $0 > now }
        ?? false
      let commitDeadline = now + frameCommitQuarantineDuration(
        initialFrameSettlement: initialFrameSettlement
      )
      let continuedCommand = commitExpectations[assignment.windowID]
        .flatMap { expectation in
          expectation.deadline > now
            && approximatelyEqual(expectation.target, assignment.frame)
            ? expectation.command
            : nil
        }
      if let writePerformance = commandPerformance ?? continuedCommand {
        writePerformanceByWindowID[assignment.windowID] = writePerformance
      }
      snapshotEngine.registerFrameCommit(FrameCommitExpectation(
        commitID: submissionGeneration,
        from: start,
        target: assignment.frame,
        issuedAt: now,
        deadline: commitDeadline,
        command: commandPerformance ?? continuedCommand,
        observedAt: nil,
        // Read back right after the write instead of waiting for the quarantine deadline.
        firstVerificationAt: now + 0.1
      ), for: assignment.windowID)
    }
    var asynchronousWrites: [WindowID: AsyncPositionWrite] = [:]
    var parkingTargets: [WindowID: AsyncPositionWrite] = [:]
    var initialSettlementTargets: [WindowID: AsyncPositionWrite] = [:]
    var clearedCorrections: [WindowID] = []
    let bindings = Dictionary(uniqueKeysWithValues: snapshotEngine.borderGeometryTargets(
      for: Set(assignments.map(\.windowID))).map { ($0.windowID, $0) })
    for assignment in assignments {
      guard !skippedWindowIDs.contains(assignment.windowID) else { continue }
      guard let binding = bindings[assignment.windowID] else { continue }
      let isParked = hiddenWindowIDs.contains(assignment.windowID)
      let intent = writeIntents[assignment.windowID]
      let logicalPosition = CGPoint(x: assignment.frame.x, y: assignment.frame.y)
      let size = CGSize(width: assignment.frame.width, height: assignment.frame.height)
      let processID = binding.processID
      let needsVerifiedOffscreenWrite = requiresVerifiedOffscreenWrite(
        frame: assignment.frame,
        monitorFrames: lastMonitorFrames
      )
      let start = startFrames[assignment.windowID] ?? assignment.frame
      let startPoint = CGPoint(x: start.x, y: start.y)
      let write = AsyncPositionWrite(
        element: binding.element,
        application: binding.application,
        processID: processID,
        fromPoint: startPoint,
        // Preserve the native vertical clamp through the final commit and parking repair.
        point: frameWritePosition(
          target: logicalPosition, from: startPoint,
          horizontalOnly: horizontalOnlyWindowIDs.contains(assignment.windowID)),
        fromSize: CGSize(width: start.width, height: start.height),
        size: size,
        positionChanged: intent?.position == true,
        sizeChanged: intent?.size == true,
        synchronousSizeWriteSucceeded: intent?.size != true,
        enhancedUIWasEnabled: enhancedUI[processID] == true,
        timeoutSeconds: asynchronousPositionTimeoutSeconds,
        isParked: isParked,
        requiresVerifiedOffscreenWrite: needsVerifiedOffscreenWrite,
        binding: binding
      )
      if isParked || needsVerifiedOffscreenWrite {
        // Not a settlement target too: parking keeps the window at its own size.
        parkingTargets[assignment.windowID] = write
      } else if settlementDeadlines[assignment.windowID].map({ $0 > now }) == true {
        initialSettlementTargets[assignment.windowID] = write
      }
      if intent?.position == true || asynchronousSizeWriteIsRequired(
        sizeChanged: write.sizeChanged,
        synchronousWriteSucceeded: write.synchronousSizeWriteSucceeded
      ) {
        asynchronousWrites[assignment.windowID] = write
      }
      clearedCorrections.append(assignment.windowID)
    }
    snapshotEngine.withLockedStorage { storage in
      for windowID in clearedCorrections { storage.pendingFrameCorrections[windowID] = nil }
    }
    frameCoordinator.updateParkingTargets(parkingTargets)
    enqueuePresentation { _ in
      if updateVisibility { ParkingCoverManager.shared.willHide(effectiveHiddenWindowIDs) } else { ParkingCoverManager.shared.update() }
    }
    frameCoordinator.updateInitialSettlementTargets(
      initialSettlementTargets,
      deadlines: settlementDeadlines,
      repairsSuspended: isLeftMouseButtonDown
    )
    let readsAcceptedFrames = writeIntents.values.contains { $0.size }
    var cursorWarpAfterWindowCommit: (@Sendable (WindowID, UInt64) -> Void)?
    if let warpID = cursorWarpWindowIDAfterCommit, let warpTimestamp = cursorWarpInputTimestampAfterCommit {
      cursorWarpAfterWindowCommit = { [weak self] committedWindowID, generation in
        guard committedWindowID == warpID else { return }
        NavigationActor.enqueue {
          guard let self, self.frameCoordinator.isCurrent(generation: generation),
            deferredFocusInputIsCurrent(
              requestedTimestamp: warpTimestamp,
              latestUserInputTimestamp: self.userInputTracker.latestEventTimestamp),
            cursorWarpIsCurrentAfterCommit?() ?? true
          else { return }
          self.warpCursor(to: warpID, unlessUserInputAfter: warpTimestamp, preferringTargetFrame: true)
        }
      }
    }
    // Focus follows its own window's write, not the whole frame; whichever path runs first claims it.
    let focusClaim = OSAllocatedUnfairLock(initialState: false)
    let claimFocus: @Sendable () -> Bool = { focusClaim.withLock { claimed in defer { claimed = true }; return !claimed } }
    let focusIsClaimed: @Sendable () -> Bool = { focusClaim.withLock { $0 } }
    let focusTargetNow: @NavigationActor @Sendable (MacOSPlatform, WindowID, TimeInterval?) -> Void = {
      platform, targetWindowID, warpTimestamp in
      let requestID = platform.focus(
        targetWindowID,
        unlessUserInputAfter: focusInputTimestampAfterCommit,
        cursorWarpUnlessPointerMovedAfter: warpTimestamp,
        cursorWarpPrefersTargetFrame: true,
        cursorWarpIsCurrent: cursorWarpIsCurrentAfterCommit,
        completion: focusCompletionAfterCommit
      )
      focusRequestIDAfterCommit?(requestID)
    }
    let focusInputCurrent: @NavigationActor @Sendable (MacOSPlatform, WindowID) -> Bool = { platform, targetWindowID in
      deferredFocusInputIsCurrent(
        requestedTimestamp: focusInputTimestampAfterCommit,
        latestUserInputTimestamp: platform.userInputTracker.latestEventTimestamp)
        && shouldApplyDeferredFocus(targetWindowID: targetWindowID, selectedWindowID: platform.desiredSelectedWindowID)
    }
    let focusAfterWindowCommit: (@Sendable (WindowID, UInt64) -> Void)? =
      focusWindowIDAfterCommit.flatMap { focusID in
        guard asynchronousWrites[focusID] != nil else { return nil }
        return { [weak self] committedWindowID, generation in
          guard committedWindowID == focusID else { return }
          NavigationActor.enqueue {
            guard let self, self.frameCoordinator.isCurrent(generation: generation),
              self.frameSubmissionGeneration == submissionGeneration,
              self.focusFrameIsReady(focusID),
              focusInputCurrent(self, focusID), claimFocus()
            else { return }
            focusTargetNow(self, focusID, cursorWarpInputTimestampAfterCommit)
          }
        }
      }
    let windowCommitted: (@Sendable (WindowID, UInt64) -> Void)?
    switch (cursorWarpAfterWindowCommit, focusAfterWindowCommit) {
    case let (warp?, focus?): windowCommitted = { warp($0, $1); focus($0, $1) }
    case let (warp, focus): windowCommitted = warp ?? focus
    }
    var frameCompletion: (@Sendable (FrameWriteCompletion) -> Void)?
    if readsAcceptedFrames || focusWindowIDAfterCommit != nil || cursorWarpWindowIDAfterCommit != nil {
      frameCompletion = { [weak self] result in
        NavigationActor.enqueue {
          guard let self else { focusCompletionAfterCommit?(.frameSuperseded); return }
          guard result.completedLatest, self.frameSubmissionGeneration == submissionGeneration else {
            // A focus its window's own write already sent reports through that request.
            guard !focusIsClaimed() else { return }
            if let focusWindowIDAfterCommit {
              self.snapshotEngine.withLockedStorage { _ = $0.pendingFrameDebtWindowIDs.insert(focusWindowIDAfterCommit) }
            }
            focusCompletionAfterCommit?(.frameSuperseded)
            return
          }
          self.consumeAcceptedFrames(result.acceptedObservations) { acceptedFrameHandler?($0, positionOnlyWindowIDs) }
          if let warpID = cursorWarpWindowIDAfterCommit,
            deferredFocusFrameCommitIsReady(
              targetWindowID: warpID, pendingFrameWindowIDs: self.pendingFrameWindowIDs,
              successfulWindowIDs: result.successfulWindowIDs,
              observedFrame: self.latestObservedFrames[warpID], targetFrame: self.targetFrames[warpID]),
            let timestamp = cursorWarpTimestampAfterFrameCompletion(
              requestedTimestamp: cursorWarpInputTimestampAfterCommit, targetWindowID: warpID, completion: result),
            deferredFocusInputIsCurrent(
              requestedTimestamp: timestamp, latestUserInputTimestamp: self.userInputTracker.latestEventTimestamp),
            cursorWarpIsCurrentAfterCommit?() ?? true
          {
            self.warpCursor(to: warpID, unlessUserInputAfter: timestamp, preferringTargetFrame: true)
          }
          if let focusID = focusWindowIDAfterCommit, claimFocus() {
            guard deferredFocusFrameCommitIsReady(
              targetWindowID: focusID, pendingFrameWindowIDs: self.focusFrameIsReady(focusID) ? [] : [focusID],
              successfulWindowIDs: result.successfulWindowIDs,
              observedFrame: self.latestObservedFrames[focusID], targetFrame: self.targetFrames[focusID]
            ) else {
              self.snapshotEngine.withLockedStorage { _ = $0.pendingFrameDebtWindowIDs.insert(focusID) }
              focusCompletionAfterCommit?(.frameSuperseded)
              return
            }
            guard focusInputCurrent(self, focusID) else { focusCompletionAfterCommit?(.cancelled); return }
            let warpTimestamp = cursorWarpTimestampAfterFrameCompletion(
              requestedTimestamp: cursorWarpInputTimestampAfterCommit, targetWindowID: focusID, completion: result)
            focusTargetNow(self, focusID, warpTimestamp)
          }
        }
      }
    }
    if coordinatorWasBusy {
      // Keep superseded writes as readiness debt until fresh observations
      // confirm their targets; the next layout may omit equal optimistic frames.
      snapshotEngine.withLockedStorage { $0.pendingFrameDebtWindowIDs.formUnion(unwrittenWindowIDs) }
    }
    var commandSuccessfulWrite: (@Sendable (WindowID, TimeInterval) -> Void)?
    if !writePerformanceByWindowID.isEmpty {
      commandSuccessfulWrite = { [weak self, writePerformanceByWindowID] windowID, timestamp in
        guard let writePerformance = writePerformanceByWindowID[windowID] else { return }
        NavigationActor.enqueue { self?.recordCommandWrite(writePerformance, at: timestamp) }
      }
    }
    frameCoordinator.submit(
      asynchronousWrites, source: source, monitorFrames: lastMonitorFrames,
      // A slide the overlay refused lands for real: arrivals go before departures, as without one.
      stagesVisibleBeforeParking: stagesVisibleBeforeParking || (requestsSlide && !slid),
      successfulWrite: commandSuccessfulWrite, cursorWarpAfterWindowCommit: windowCommitted,
      completion: frameCompletion
    )
    // A target this frame does not move is ready now; the other windows' writes need not hold it.
    if !asynchronousWrites.isEmpty, let focusID = focusWindowIDAfterCommit,
      asynchronousWrites[focusID] == nil,
      focusFrameIsReady(focusID),
      focusInputCurrent(self, focusID), claimFocus()
    {
      focusTargetNow(self, focusID, cursorWarpInputTimestampAfterCommit)
    }
    if tracesInitialFrame {
      frameCoordinator.recordTrace(
        "initial-apply-complete ms=\(String(format: "%.2f", (ProcessInfo.processInfo.systemUptime - applyStartedAt) * 1_000))"
      )
    }
    if asynchronousWrites.isEmpty, let focusID = focusWindowIDAfterCommit {
      let frameReady = focusFrameIsReady(focusID)
      if frameReady, focusInputCurrent(self, focusID) {
        focusTargetNow(self, focusID, cursorWarpInputTimestampAfterCommit)
      } else {
        focusCompletionAfterCommit?(frameReady ? .cancelled : .frameSuperseded)
      }
    }
    if asynchronousWrites.isEmpty,
      let warpID = cursorWarpWindowIDAfterCommit,
      let warpTimestamp = cursorWarpInputTimestampAfterCommit,
      deferredFocusFrameIsReady(targetWindowID: warpID, pendingFrameWindowIDs: pendingFrameWindowIDs),
      deferredFocusInputIsCurrent(
        requestedTimestamp: warpTimestamp, latestUserInputTimestamp: userInputTracker.latestEventTimestamp),
      cursorWarpIsCurrentAfterCommit?() ?? true
    {
      warpCursor(to: warpID, unlessUserInputAfter: warpTimestamp, preferringTargetFrame: true)
    }
    if updateVisibility { lastHiddenWindowIDs = effectiveHiddenWindowIDs }
    lastFrameApplyDurationMS = (ProcessInfo.processInfo.systemUptime - applyStartedAt) * 1_000
  }

}

func frameTransitionIsPending(target: Rect?, observed: Rect?) -> Bool {
  guard let target else { return false }
  guard let observed else { return true }
  return !approximatelyEqual(observed, target)
}

// Keyboard navigation, column width and order changes, vertical workspace
// switches and click-to-focus scrolling all draw through the proxy overlay.
extension MacOSPlatform {
  /// Every workspace switch slides vertically on the overlay, even when the daemon
  /// switched immediately; other sources move when they asked for motion.
  func windowProxyMotionDuration(source: String, animated: Bool,
    hasRibbon: Bool, workspaceShift: Double?) -> TimeInterval? {
    workspaceShift != nil || windowProxySources.contains(source) && animated && hasRibbon
      ? ribbonProxySpringDuration : nil
  }
}

let windowProxySources: Set<String> = [
  "window-lifecycle-animation", "mouse-drop-animation",
  "command-animation", "command-layout-animation", "workspace-transition", "native-focus-animation",
]

/// Tabs sent behind the shown one, from the ribbon: each stays under the shown tab while the motion
/// runs. Sent to its parking spot, it flew across the screen.
func windowProxyTuckedTabs(_ indicators: [WindowID: TabIndicator], ribbonTargets: [WindowID: Rect],
  previousRibbonFrames: [WindowID: Rect]) -> [WindowID: Rect] {
  Dictionary(indicators.values.flatMap { indicator -> [(WindowID, Rect)] in
    guard let shown = ribbonTargets[indicator.selectedWindowID] else { return [] }
    return indicator.tabs.compactMap { id in
      id != indicator.selectedWindowID && previousRibbonFrames[id] != nil ? (id, shown) : nil
    }
  }) { first, _ in first }
}

/// Windows whose ribbon place changed but that this layout skips: they have not moved yet.
func windowProxyDeferredMoves(_ ribbonFrames: [FrameAssignment], previous: [WindowID: Rect],
  skipped: Set<WindowID>) -> Set<WindowID> {
  Set(ribbonFrames.filter { assignment in
    skipped.contains(assignment.windowID)
      && previous[assignment.windowID].map { !approximatelyEqual($0, assignment.frame) } == true
  }.map(\.windowID))
}

func windowProxyVisibleOverlap(_ frame: Rect, _ area: Rect) -> Double {
  guard frame.y < area.y + area.height, area.y < frame.y + frame.height else { return 0 }
  return max(min(frame.x + frame.width, area.x + area.width) - max(frame.x, area.x), 0)
}

/// Whether a drag or swipe draws a window where it really is, rather than at its ribbon place.
func windowProxyStartsAtNative(_ native: Rect, logical: Rect?, viewport: Rect, swiping: Bool) -> Bool {
  guard windowProxyVisibleOverlap(native, viewport) > 1.01 else { return false }
  guard let logical else { return true }
  // A window still on its way to or from its parking corner is not on the ribbon yet.
  guard abs(logical.y - native.y) < 40 else { return false }
  // Nor is one its app has not moved since the last swipe: drawn there, it hides under the column now
  // in its place and leaves its own empty. A drag moves the native window itself.
  return !swiping || abs(logical.x - native.x) < 40
}

/// The logical ribbon frames the next layout moves from. A display this layout left
/// out keeps its own: its next layout must not read as every window entering.
func windowProxyRibbonHistory(_ ribbonFrames: [FrameAssignment], previous: [WindowID: Rect],
  monitors: [WindowProxyMonitor]) -> [WindowID: Rect] {
  var history = Dictionary(uniqueKeysWithValues: ribbonFrames.map { ($0.windowID, $0.frame) })
  for monitor in monitors where !monitor.laidOut {
    for id in monitor.windowIDs { history[id] = previous[id] }
  }
  return history
}

/// Whether an app rule floats a standard window about to open: it gets no column, so the screen must not wait for one.
func newWindowFloatsByRule(title: String, appID: String, rules: [Rule], displays: [String]) -> Bool {
  Config.decision(appID: appID, title: title, role: kAXWindowRole, subrole: kAXStandardWindowSubrole,
    rules: rules, displays: displays).window == .forceFloating
}

/// Whether a layout moves anything on one display. With several displays a command
/// usually moves one of them: the others present nothing, so their borders and windows
/// stay untouched.
func windowProxyDisplayMoves(_ monitor: WindowProxyMonitor, displayCount: Int,
  ribbonTargets: [WindowID: Rect], previousRibbonFrames: [WindowID: Rect],
  opened: Set<WindowID>, dropped: WindowID?, skipped: Set<WindowID> = [],
  movedFloats: Set<WindowID> = [], docked: Set<WindowID> = [], isLifecycle: Bool = false) -> Bool {
  let reflows = !monitor.windowIDs.isDisjoint(with: movedFloats.union(docked))
    || ribbonTargets.contains { id, to in previousRibbonFrames[id].map { !approximatelyEqual($0, to) } ?? true }
    || previousRibbonFrames.keys.contains {
      // A closed column has left the monitor: with one display, it can only be from there.
      (displayCount == 1 || monitor.windowIDs.contains($0)) && ribbonTargets[$0] == nil && !skipped.contains($0)
    }
  // A floating window opens where macOS placed it, over a still ribbon: an overlay
  // would only cover it with an empty card until its first capture.
  let openedHere = opened.intersection(monitor.windowIDs)
  if !reflows, !openedHere.isEmpty, monitor.workspaceShift == nil, dropped == nil { return false }
  // Nor does a closed one leave anything to draw: a still overlay would flash old pictures over its display.
  return displayCount == 1 && !isLifecycle || monitor.workspaceShift != nil
    || !monitor.windowIDs.isDisjoint(with: opened.union([dropped].compactMap { $0 })) || reflows
}

/// Floating windows a command resizes or moves in view: the overlay carries each from where it
/// is, as it does a column. One that leaves the ribbon or its parking spot has its own motion.
func windowProxyMovedFloats(_ targets: [WindowID: Rect], floating: Set<WindowID>, observed: [WindowID: Rect],
  previousRibbon: [WindowID: Rect], viewport: Rect) -> Set<WindowID> {
  Set(targets.filter { id, target in
    guard floating.contains(id), previousRibbon[id] == nil, let native = observed[id] else { return false }
    return !approximatelyEqual(native, target) && windowProxyVisibleOverlap(native, viewport) > 2
      && windowProxyVisibleOverlap(target, viewport) > 2
  }.keys)
}

/// A new window grows in its slot, as in Niri. Only one that macOS already showed elsewhere
/// (its app opened it before any hold) travels from there: vanishing first would blink.
func windowProxyOpening(_ slot: Rect, placed: Rect?, covered: Bool) -> (from: Rect, appears: Bool) {
  guard let placed, !covered else { return (slot, true) }
  return (placed, false)
}

/// How far a column leans while it presses into place: towards its edge when pinned, back from it
/// when unpinned. One that travels there only presses.
func windowProxyDockingLean(pinned: Bool, right: Bool = false, from: Rect, to: Rect, viewport: Rect) -> Double {
  guard abs(to.x - from.x) < 1 else { return 0 }
  let left = pinned ? !right : to.x + to.width / 2 < viewport.x + viewport.width / 2
  let towardsEdge = left ? -10.0 : 10
  return pinned ? towardsEdge : -towardsEdge
}

/// A scratchpad drops in from above the screen to where it shows, and parks back up there.
func windowProxyScratchpadSlide(shows: Bool, shown: Rect, viewport: Rect) -> (from: Rect, to: Rect) {
  // Clear of the menu bar, which sits above the overlay.
  let above = Rect(x: shown.x, y: viewport.y - shown.height - 50, width: shown.width, height: shown.height)
  return shows ? (above, shown) : (shown, above)
}

/// Plans each proxy from what is on screen to its target. Windows without a
/// known start (entering from parking) travel with the shared motion.
func windowProxyMotion(ribbonTargets: [WindowID: Rect], otherTargets: [WindowID: Rect],
  previousLogical: [WindowID: Rect], observed: [WindowID: Rect], verticalShift: Double? = nil,
  settled: [WindowID: RibbonProxySettle] = [:], dropped: WindowID? = nil, zoomed: WindowID? = nil,
  opened: Set<WindowID> = [], movedFloats: Set<WindowID> = [], sent: [WindowID: Double] = [:],
  viewport: Rect? = nil) -> [(id: WindowID, from: Rect, to: Rect)] {
  let targets = otherTargets.merging(ribbonTargets) { _, ribbon in ribbon }
  let shared = verticalShift.map { CGPoint(x: 0, y: $0) } ?? targets.filter { id, _ in
    sent[id] == nil && previousLogical[id] != nil
  }.min { $0.key.rawValue < $1.key.rawValue }.flatMap { id, to in
    previousLogical[id].map { CGPoint(x: to.x - $0.x, y: to.y - $0.y) }
  } ?? .zero
  // The pointer, not the app, placed the dropped window: it settles where its
  // neighbours on this display do (a notched display clamps them all alike).
  let siblingClamps = dropped == nil ? [] : ribbonTargets.compactMap { id, to -> Double? in
    guard id != dropped, let native = observed[id], let previous = previousLogical[id],
      abs(native.height - to.height) < 40, abs(native.y - previous.y) < 40 else { return nil }
    return (native.y - previous.y).rounded()
  }
  let siblingClamp = Dictionary(grouping: siblingClamps) { $0 }
    .max { ($0.value.count, -abs($0.key), $0.key) < ($1.value.count, -abs($1.key), $1.key) }?.key ?? 0
  // A window entering the ribbon rides the scroll of the column on its left, as in Niri:
  // columns on its right also moved aside to make room for it.
  func ribbonShift(_ target: Rect) -> CGPoint {
    guard verticalShift == nil else { return shared }
    let left = ribbonTargets.filter { id, to in previousLogical[id] != nil && to.x + to.width <= target.x + 1 }
      .max { ($0.value.x, $0.key.rawValue) < ($1.value.x, $1.key.rawValue) }
    return left.flatMap { id, to in previousLogical[id].map { CGPoint(x: to.x - $0.x, y: to.y - $0.y) } }
      ?? shared
  }
  return targets.compactMap { id, target in
    guard let native = observed[id] else { return nil }
    if movedFloats.contains(id) {
      return (id, native, settled[id].flatMap { $0.matches(target) ? $0.apply(to: target) : nil } ?? target)
    }
    // In a vertical switch, leaving windows slide off with the shift on the overlay,
    // wherever their native windows park: from their ribbon place, or else from where
    // they are (no ribbon history must not send them sideways to their parking).
    // A floating window is off the ribbon too, but its target in view says it arrives: sent
    // off with the others, the landing then waited for a window that never left.
    let arrives = verticalShift != nil && ribbonTargets[id] == nil
      && viewport.map { windowProxyVisibleOverlap(target, $0) > 2 } ?? false
    let leavingShift = ribbonTargets[id] == nil && !arrives ? verticalShift ?? sent[id] : nil
    let leavingFrom = leavingShift.map { _ in previousLogical[id] ?? native }
    let logicalTo = leavingFrom.map { Rect(x: $0.x, y: $0.y + (leavingShift ?? 0), width: $0.width, height: $0.height) }
      ?? target
    // Native clamping (a few points) owns the vertical extent; a real height change,
    // like stacking into a column, takes the layout's.
    // A window just opened is as tall as macOS spawned it (Ghostty: 12 pt under the window
    // it opened over), which says nothing of the app's clamp.
    // Nor does the height macOS zoomed a window to: it must not be carried to the landing.
    let clamped = !opened.contains(id) && id != zoomed && abs(native.height - logicalTo.height) < 40
    // Only a small offset is an app's own clamp; a large one is where the pointer
    // dropped the window.
    let offset = id == dropped ? siblingClamp : previousLogical[id].map { native.y - $0.y } ?? 0
    let clamp = clamped && abs(offset) < 40 ? offset : 0
    // Off the ribbon without history (another workspace's window re-parked): it stays
    // put. Shifted with the ribbon, it crossed the screen into its parking corner.
    let shift = ribbonTargets[id] == nil && !arrives ? .zero : ribbonShift(logicalTo)
    let start = leavingFrom ?? (arrives ? nil : previousLogical[id])
      ?? Rect(x: logicalTo.x - shift.x, y: logicalTo.y - shift.y, width: logicalTo.width, height: logicalTo.height)
    // Start from the window's actual clamped y/height even when the target height changes
    // (stacking, unstacking, or height resize), so frame 1 does not jump vertically.
    let startClamped = !opened.contains(id) && id != dropped && previousLogical[id] != nil
      && abs(native.height - start.height) < 40 && abs(native.y - start.y) < 40
    let from = startClamped
      ? Rect(x: start.x, y: native.y, width: start.width, height: native.height)
      : Rect(x: start.x, y: start.y + clamp, width: start.width, height: clamped ? native.height : start.height)
    // Where this app really put the window last time it had this size (its own cell
    // grid or clamp): the picture lands exactly on the window, not a few points off.
    if let settle = settled[id], settle.matches(logicalTo) {
      let settledFrom = settle.matches(start) ? settle.apply(to: start) : from
      return (id, settledFrom, settle.apply(to: logicalTo))
    }
    return (id, from,
      Rect(x: logicalTo.x, y: logicalTo.y + clamp, width: logicalTo.width,
        height: clamped ? native.height : logicalTo.height))
  }
}

@NavigationActor
extension MacOSPlatform {
  // Runs entirely on the navigation actor: command intake never waits for the main thread.
  func applyWindowProxies(assignments: [FrameAssignment], ribbonFrames: [FrameAssignment],
    previousRibbonFrames: [WindowID: Rect], previousPlaceholderFrames: [WindowID: Rect],
    skippedWindowIDs: Set<WindowID>,
    hiddenWindowIDs: Set<WindowID>, source: String, animated: Bool) -> Bool {
    var slid = true
    let allWindows = Dictionary(lastSnapshotWindows.map { ($0.id, $0) }) { first, _ in first }
    // true: shows; false: parks. Only a command does: the Overview and restores park it too.
    let toggledScratchpad = source != "command-layout-animation" ? [:]
      : Dictionary(uniqueKeysWithValues: scratchpadWindowIDs.compactMap { id in
        hiddenWindowIDs.contains(id) == lastHiddenWindowIDs.contains(id) ? nil : (id, !hiddenWindowIDs.contains(id))
      })
    let docked = source != "command-layout-animation" ? []
      : pinnedWindowIDs.symmetricDifference(previousPinnedWindowIDs)
        .union(displayPinnedWindowIDs.symmetricDifference(previousDisplayPinnedWindowIDs))
        .subtracting(hiddenWindowIDs)
    // Each display moves on its own overlay, exactly as a single display does.
    for monitor in windowProxyMonitors {
      guard let display = RibbonProxyStore.shared.screen(containing: monitor.viewport)?.displayID else {
        DispatchQueue.main.async { RibbonProxyRenderer.shared.refreshEnvironment() }
        if monitor.workspaceShift != nil { slid = false }
        continue
      }
      let owned = monitor.windowIDs
      let presenter = RibbonProxyPresenter.on(display)
      let releasedTarget = assignments.first { $0.windowID == windowProxyDroppedWindowID }?.frame
      let released = windowProxyDroppedWindowID.flatMap {
        !owned.contains($0) && presenter.release($0, to: releasedTarget) ? $0 : nil
      }
      // Its windows are absent from this layout's ribbon, not leaving it.
      guard monitor.laidOut else {
        // The new window opened on another display.
        if !newlyDiscoveredWindowIDs.isEmpty { presenter.releaseHold() }
        if let released { presenter.landDrop(after: released, reaches: releasedTarget) }
        if monitor.workspaceShift != nil { slid = false }
        continue
      }
      let ribbon = ribbonFrames.filter { owned.contains($0.windowID) }
      let toggled = toggledScratchpad.filter { owned.contains($0.key) }
      let written = assignments.filter { owned.contains($0.windowID) }
      let movedFloats = source != "command-layout-animation" ? [] : windowProxyMovedFloats(
        Dictionary(written.filter { !skippedWindowIDs.contains($0.windowID) && !hiddenWindowIDs.contains($0.windowID) }
          .map { ($0.windowID, $0.frame) }) { first, _ in first },
        floating: layoutFloatingWindowIDs, observed: allWindows.mapValues(\.frame).merging(latestObservedFrames) { $1 },
        previousRibbon: previousRibbonFrames, viewport: monitor.viewport)
      let shown = applyWindowProxies(on: monitor, presenter: presenter,
        assignments: written, ribbonFrames: ribbon,
        previousRibbonFrames: previousRibbonFrames, previousPlaceholderFrames: previousPlaceholderFrames,
        skippedWindowIDs: skippedWindowIDs, hiddenWindowIDs: hiddenWindowIDs, allWindows: allWindows,
        toggledScratchpad: toggled, movedFloats: movedFloats, docked: docked, isLifecycle: source == "window-lifecycle-animation",
        isLayoutTransform: source == "command-layout-animation" || source == "mouse-drop-animation",
        motion: windowProxyMotionDuration(source: source, animated: animated,
          hasRibbon: !ribbon.isEmpty || !movedFloats.isEmpty || !toggled.isEmpty || presenter.releasesPan
            || !owned.isDisjoint(with: windowProxySentWindows.keys)
            || windowProxyDroppedWindowID.map(owned.contains) == true,
          workspaceShift: monitor.workspaceShift))
      if let released, !shown { presenter.landDrop(after: released, reaches: releasedTarget) }
      if monitor.workspaceShift != nil, !shown { slid = false }
    }
    return slid
  }

  private func applyWindowProxies(on monitor: WindowProxyMonitor, presenter: RibbonProxyPresenter,
    assignments: [FrameAssignment], ribbonFrames: [FrameAssignment],
    previousRibbonFrames: [WindowID: Rect], previousPlaceholderFrames: [WindowID: Rect],
    skippedWindowIDs: Set<WindowID>, hiddenWindowIDs: Set<WindowID>, allWindows: [WindowID: Window],
    toggledScratchpad: [WindowID: Bool], movedFloats: Set<WindowID>, docked: Set<WindowID>, isLifecycle: Bool, isLayoutTransform: Bool = false,
    motion duration: TimeInterval?) -> Bool {
    let viewport = monitor.viewport, workspaceShift = monitor.workspaceShift
    // A fullscreen Space hides this desktop: the layout lands at once, ready when it slides back.
    guard monitor.windowIDs.isDisjoint(with: activeNativeFullscreenWindowIDs) else {
      presenter.supersedeIfTargetsChanged(assignments, generation: frameSubmissionGeneration)
      return false
    }
    let windows = allWindows.filter { monitor.windowIDs.contains($0.key) }
    var observed = latestObservedFrames
    for (id, window) in windows where observed[id] == nil { observed[id] = window.frame }
    let native = assignments.filter { !skippedWindowIDs.contains($0.windowID) }
    // Back from full screen: capture each returning window's fresh post-exit pixels at its
    // live AppKit frame before writing AX, so it morphs smoothly into its tiled slot instead
    // of snapping. Without a fresh capture, fall back to no overlay rather than stale pixels.
    let returningIDs = isLifecycle
      ? Set(native.filter { previousPlaceholderFrames[$0.windowID] != nil }.map(\.windowID))
      : []
    let ribbonTargets = Dictionary(ribbonFrames.filter { !skippedWindowIDs.contains($0.windowID) }
      .map { ($0.windowID, $0.frame) }) { first, _ in first }
    let returningToCapture = returningIDs.compactMap { id -> RibbonProxyRefresh? in
      guard let frame = observed[id], let window = windows[id], let processID = window.processID,
        windowProxyVisibleOverlap(frame, viewport) > 1.01
      else { return nil }
      return RibbonProxyRefresh(id: id, appID: window.appID, processID: processID, frame: frame, distance: 0)
    }
    let capturedReturning = returningToCapture.isEmpty
      ? Set<WindowID>()
      : captureSpawnedWindows(returningToCapture)
    let returningReady = !returningToCapture.isEmpty && capturedReturning.count == returningToCapture.count
    let returningMoves = returningReady && returningToCapture.contains { item in
      ribbonTargets[item.id].map { frameDistance(item.frame, $0) > 1.0 } ?? false
    }
    let returningBlocked = !returningIDs.isEmpty && !returningReady
    // Windows discovered by this snapshot grow in at their place instead of sliding.
    let opened = newlyDiscoveredWindowIDs
    // A released scroll gesture settles from the drawn ribbon, even back to where it was.
    let moves = !returningBlocked && (returningMoves || presenter.releasesPan || !toggledScratchpad.isEmpty
      || windowProxyDisplayMoves(monitor, displayCount: windowProxyMonitors.count,
      ribbonTargets: ribbonTargets, previousRibbonFrames: previousRibbonFrames, opened: opened,
      dropped: windowProxyDroppedWindowID, skipped: skippedWindowIDs, movedFloats: movedFloats, docked: docked,
      // A motion already drawn goes on without the closed window's picture.
      isLifecycle: isLifecycle && !presenter.coversScreen))
    // A plain layout landing mid-motion (scroll to keep focus visible, a drop settling)
    // continues the running motion toward its targets instead of cutting it.
    let duration = moves ? duration ?? (!ribbonFrames.isEmpty
      && presenter.isRetargeted(by: assignments, generation: frameSubmissionGeneration)
      ? ribbonProxySpringDuration : nil) : nil
    guard let duration else {
      presenter.supersedeIfTargetsChanged(assignments, generation: frameSubmissionGeneration)
      // No overlay for this opening: a hold for it would only freeze the screen over the window.
      if !moves, !opened.isEmpty { presenter.releaseHold() }
      let area = RibbonProxyStore.shared.screen(containing: viewport)?.visibleFrame
      // Every managed window on the display: the active ribbon by distance, then
      // other workspaces so a vertical switch finds their pictures warm.
      let noted = native.compactMap { assignment -> RibbonProxyRefresh? in
        guard let window = windows[assignment.windowID], let processID = window.processID
        else { return nil }
        let distance = ribbonTargets[assignment.windowID].map { logical in
          area.map { ribbonProxyDistance(logical, $0) } ?? 0
        } ?? 100_000
        return RibbonProxyRefresh(id: assignment.windowID, appID: window.appID,
          processID: processID, frame: observed[assignment.windowID] ?? window.frame,
          distance: distance)
      }
      DispatchQueue.main.async { [display = presenter.display] in
        WindowCaptureCache.shared.noteWindows(noted, on: display, afterLanding: false)
      }
      return false
    }
    let tucked = windowProxyTuckedTabs(tabIndicators, ribbonTargets: ribbonTargets,
      previousRibbonFrames: previousRibbonFrames)
    // Leaving windows (a vertical switch) only have native targets.
    let otherTargets = Dictionary(native.filter { ribbonTargets[$0.windowID] == nil }
      .map { ($0.windowID, $0.frame) }) { first, _ in first }.merging(tucked) { _, tab in tab }
    let planned = windowProxyMotion(ribbonTargets: ribbonTargets, otherTargets: otherTargets,
      previousLogical: previousRibbonFrames, observed: observed,
      verticalShift: workspaceShift, settled: RibbonProxyStore.shared.settled,
      dropped: windowProxyDroppedWindowID, zoomed: windowProxyZoomedWindowID,
      opened: opened, movedFloats: movedFloats, sent: windowProxySentWindows, viewport: viewport)
    if let shift = workspaceShift {
      ribbonProxyLogger.notice("workspace-switch shift=\(Int(shift))")
    }
    // The released window starts exactly where the pointer left it.
    let dropped = windowProxyDroppedWindowID.flatMap { id in
      ribbonProxyNativeFrames([id])[id].map { (id, $0) }
    }
    // A window just opened is on screen where macOS placed it: captured there before any
    // native write, it grows in its slot as itself instead of as an icon card.
    let spawned = planned.compactMap { plan -> RibbonProxyRefresh? in
      guard opened.contains(plan.id), let frame = observed[plan.id], let window = windows[plan.id],
        let processID = window.processID, windowProxyVisibleOverlap(frame, viewport) > 1.01 else { return nil }
      return RibbonProxyRefresh(id: plan.id, appID: window.appID, processID: processID, frame: frame, distance: 0)
    }
    let covered = presenter.coversScreen
    // Behind the overlay, one that changes size shows only once redrawn: its first look is never needed.
    let slots = Dictionary(planned.map { ($0.id, $0.to) }) { first, _ in first }
    captureSpawnedWindows(spawned.filter { window in
      !covered || slots[window.id].map { ribbonProxyPictureMatches(captured: window.frame.cgSize, native: $0) } == true
    })
    // Where macOS placed these when they opened or left fullscreen.
    let returningFrames = Dictionary(returningToCapture.map { ($0.id, $0.frame) }) { first, _ in first }
    let spawnedFrames = Dictionary(spawned.map { ($0.id, $0.frame) }) { first, _ in first }
      .merging(returningFrames) { spawned, _ in spawned }
    var proxies = planned.compactMap { plan -> RibbonProxyWindow? in
      guard let window = windows[plan.id], let processID = window.processID else { return nil }
      if let shows = toggledScratchpad[plan.id] {
        let (from, to) = windowProxyScratchpadSlide(shows: shows, shown: shows ? plan.to : observed[plan.id] ?? plan.from,
          viewport: viewport)
        return RibbonProxyWindow(id: plan.id, appID: window.appID, processID: processID,
          from: from, to: to, floats: true)
      }
      let start = opened.contains(plan.id)
        ? windowProxyOpening(plan.from, placed: spawnedFrames[plan.id], covered: covered)
        : (from: plan.id == dropped?.0 ? dropped?.1 ?? plan.from : spawnedFrames[plan.id] ?? plan.from, appears: false)
      let pinned = pinnedWindowIDs.contains(plan.id), right = rightPinnedWindowIDs.contains(plan.id)
      return RibbonProxyWindow(id: plan.id, appID: window.appID, processID: processID,
        from: start.from, to: plan.to, appears: start.appears,
        placed: start.appears ? spawnedFrames[plan.id]?.cgSize : nil,
        pinned: pinned, pinnedRight: right,
        dockingLean: docked.contains(plan.id)
          ? windowProxyDockingLean(pinned: pinned, right: right, from: start.from, to: plan.to, viewport: viewport) : nil,
        tucked: tucked[plan.id] != nil)
    }
    proxies += nativeFullscreenProxies(monitor, from: previousPlaceholderFrames)
    // Visible managed windows without a planned motion (skipped writes, floating
    // windows) are drawn still at their real place instead of blocking the overlay.
    let moving = Set(proxies.map(\.id))
    for (id, window) in windows where !moving.contains(id) && !nativeFullscreenWindowIDs.contains(id) {
      guard let processID = window.processID, let frame = observed[id],
        windowProxyVisibleOverlap(frame, viewport) > 1.01 else { continue }
      proxies.append(RibbonProxyWindow(id: id, appID: window.appID, processID: processID,
        from: frame, to: frame, pinned: pinnedWindowIDs.contains(id), pinnedRight: rightPinnedWindowIDs.contains(id)))
    }
    let plannedTargets = Dictionary(planned.map { ($0.id, $0.to) }) { first, _ in first }
    let targets = Dictionary(native.compactMap { assignment -> (WindowID, Rect)? in
      guard !hiddenWindowIDs.contains(assignment.windowID),
        let planned = plannedTargets[assignment.windowID] else { return nil }
      // The native target with the planned app placement (learned or clamped).
      let logical = ribbonTargets[assignment.windowID]
      return (assignment.windowID, Rect(x: assignment.frame.x + planned.x - (logical?.x ?? planned.x),
        y: planned.y + assignment.frame.y - (logical?.y ?? assignment.frame.y),
        width: assignment.frame.width + planned.width - (logical?.width ?? planned.width),
        height: planned.height))
    }) { first, _ in first }
    let requested = Dictionary(native.filter { targets[$0.windowID] != nil }
      .map { ($0.windowID, $0.frame) }) { first, _ in first }
    if RibbonProxyPresenter.setBordersHidden == nil {
      RibbonProxyPresenter.setBordersHidden = { [weak self] display, windowIDs, departed, landed in
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            guard let self else { return }
            // Rings shown again sit on the real frames from their first frame: a ring kept
            // from before the motion (a new window's spawn place) flashed there once.
            if windowIDs.isEmpty {
              self.refreshWindowBorderGeometry(windowIDs: self.borderManager.liveGeometryWindowIDs, includingHidden: true)
              // A window the motion brought in has no ring or dim yet, and the overlay waits for them.
              self.presentRefreshWindowBorders(landed: true)
            }
            self.borderManager.setPresentationHidden(windowIDs, for: display, departed: departed, landed: landed)
            self.tabIndicatorManager.setPresentationHidden(windowIDs, for: display)
            // A display landing settles every border on real frames, others still moving included.
            if windowIDs.isEmpty { self.settleWindowBordersOnRealFrames() } else { self.borderSettleTask?.cancel() }
          }
        }
      }
      RibbonProxyPresenter.nativeBordersShown = { [weak self] ringWindowID, windowIDs, pause in
        await ribbonProxyOnMain(after: pause) {
          guard let self else { return true }
          // Windows that get no dim: native fullscreen, hidden, closing, or of a hidden app.
          let dimming = windowIDs.subtracting(self.presentedNativeFullscreenWindowIDs)
            .subtracting(self.borderHiddenWindowIDs).filter { windowID in
              !self.borderManager.isClosing(windowID)
                && self.processIDs[windowID].map { !self.applicationIsHidden($0) } ?? true
            }
          return self.borderManager.showsNativeBorders(ring: ringWindowID, dimming: dimming)
        }
      }
    }
    return presenter.begin(windows: proxies, viewport: viewport,
      generation: frameSubmissionGeneration, nativeTargets: targets, requestedTargets: requested,
      duration: duration,
      selectedWindowID: desiredSelectedWindowID, managedWindowIDs: Set(allWindows.keys),
      hiddenWindowIDs: snapshotEngine.hiddenWindowIDs,
      borderWindowIDs: monitor.windowIDs, isLayoutTransform: isLayoutTransform)
  }

  /// The display a new window lands on: the selected window's, as Defi places it there.
  /// Refused when a picture was taken before `picturedSince`.
  /// `windowNumber` is nil when the window may already show; `title` comes from `openingWindowTitle`.
  func holdWindowProxiesForOpening(_ processID: pid_t, windowNumber: CGWindowID?, title: String?, picturedSince: TimeInterval = 0) {
    guard !opensFloatingByRule(title, processID: processID) else {
      return ribbonProxyLogger.notice("open-hold-skipped pid=\(processID) rule floats")
    }
    // shortcut: an app rule sending the window to another display holds
    // the screen still until the layout; read the app rules here if that shows up.
    guard let monitor = windowProxyMonitors.first(where: { monitor in
      desiredSelectedWindowID.map(monitor.windowIDs.contains) ?? false
    }) ?? windowProxyMonitors.first else { return }
    holdWindowProxies(on: monitor, for: processID, opening: windowNumber, picturedSince: picturedSince)
  }

  /// Read before the navigation actor takes over: WindowServer's list belongs on the main thread.
  nonisolated func openingWindowTitle(_ number: CGWindowID?) -> String? {
    guard let number, rulesFloatWindows.load(ordering: .relaxed) else { return nil }
    return onMainThread { ribbonProxyWindowDescriptions([number]).first?.cgWindowValue(kCGWindowName) as? String }
  }

  /// A window without a title yet matches only the rules that ask for none.
  private func opensFloatingByRule(_ title: String?, processID: pid_t) -> Bool {
    guard rulesFloatWindows.load(ordering: .relaxed) else { return false }
    return newWindowFloatsByRule(title: title ?? "",
      appID: applicationIDsByProcess[processID] ?? NSRunningApplication(processIdentifier: processID)?.bundleIdentifier ?? "",
      rules: windowRules, displays: windowRuleDisplays)
  }

  private func holdWindowProxies(on monitor: WindowProxyMonitor, for processID: pid_t, opening: CGWindowID? = nil,
    picturedSince: TimeInterval = 0) {
    let all = Dictionary(lastSnapshotWindows.map { ($0.id, $0) }) { first, _ in first }
    guard let display = RibbonProxyStore.shared.screen(containing: monitor.viewport)?.displayID else { return }
    let shown = all.compactMap { id, window -> RibbonProxyWindow? in
      let frame = latestObservedFrames[id] ?? window.frame
      guard monitor.windowIDs.contains(id), let owner = window.processID,
        windowProxyVisibleOverlap(frame, monitor.viewport) > 1.01 else { return nil }
      return RibbonProxyWindow(id: id, appID: window.appID, processID: owner, from: frame, to: frame)
    }
    RibbonProxyPresenter.on(display).hold(windows: shown, viewport: monitor.viewport,
      generation: frameSubmissionGeneration, processID: processID, opening: opening, picturedSince: picturedSince,
      selectedWindowID: desiredSelectedWindowID, managedWindowIDs: Set(all.keys),
      borderWindowIDs: monitor.windowIDs)
  }

  /// Once every full-screen window has left full screen, the borders on its display
  /// order again: the desktop slides back before the Space change
  /// lands, while the window's own frame events already come in.
  /// Frame application then captures a fresh post-exit picture at the live return frame
  /// so the overlay morphs the window into its slot.
  func noteNativeFullscreenReturn() {
    guard !activeNativeFullscreenWindowIDs.isEmpty else { return }
    // One probe at a time; a request during it probes again with the newer state.
    guard !nativeFullscreenReturnProbe.inFlight else {
      nativeFullscreenReturnProbe.again = true
      return
    }
    nativeFullscreenReturnProbe = (true, false)
    let probed = activeNativeFullscreenWindowIDs
    let probedElements = AssumedThreadSafe(probed.map { elements[$0] })
    // A busy full-screen app must not hold command intake: the reads run off the navigation actor.
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let fullscreen = probedElements.value.map { element -> Bool? in
        guard let element else { return false }
        var value: CFTypeRef?
        let read = AXMessagingTimeoutAccess.shared.withTimeout(accessibilityReadTimeoutSeconds, elements: [element]) {
          AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value)
        }
        guard read == .success else { return nil }
        return value as? Bool == true
      }
      NavigationActor.enqueue { [weak self] in
        guard let self else { return }
        let again = nativeFullscreenReturnProbe.again
        nativeFullscreenReturnProbe = (false, false)
        defer { if again { noteNativeFullscreenReturn() } }
        guard probed == activeNativeFullscreenWindowIDs,
          // An unanswered read proves nothing: the snapshots report a return all the same.
          !fullscreen.contains(nil)
        else { return }
        guard !fullscreen.contains(true) else {
          // Back in full screen before a snapshot saw it leave: its display hides borders again.
          returnedNativeFullscreenWindowIDs = []
          return
        }
        guard returnedNativeFullscreenWindowIDs != activeNativeFullscreenWindowIDs else { return }
        returnedNativeFullscreenWindowIDs = activeNativeFullscreenWindowIDs
        enqueuePresentation { $0.presentSuspendBorderOrderingOnFullscreenDisplays([]) }
      }
    }
  }

  /// `frame` is nil for a dialog, a panel or a tab. A new native tab can also show
  /// first without its tab bar, over its group's window: it takes that slot, nothing moves.
  func releaseOpeningHoldUnlessOwnWindow(_ processID: pid_t, title: String?, at frame: Rect?) {
    let opensColumn = !opensFloatingByRule(title, processID: processID) && frame.map { frame in
      !lastSnapshotWindows.contains { window in
        window.processID == processID
          && frameDistance(latestObservedFrames[window.id] ?? window.frame, frame) <= 2
      }
    } ?? false
    ribbonProxyLogger.notice("open-hold-own-window pid=\(processID) opensColumn=\(opensColumn)")
    if opensColumn { RibbonProxyPresenter.extendHolds() } else { RibbonProxyPresenter.releaseHolds() }
  }

  /// Asks one window for a narrower width, outside any layout, and reports the frame it
  /// settles at. Nil when the app could not be asked.
  public func askWidth(
    _ width: Double, refusedWidth: Double, for windowID: WindowID, holdsDisplay: Bool,
    completion: @escaping @NavigationActor @Sendable (Rect?) -> Void
  ) {
    if let simulatedBackend {
      return simulatedBackend.askWidth(width, for: windowID, completion: completion)
    }
    guard let binding = snapshotEngine.borderGeometryTargets(for: [windowID]).first else { return completion(nil) }
    let asked = ProcessInfo.processInfo.systemUptime
    if holdsDisplay {
      widthAskedAt = asked
      holdWindowProxies(asking: windowID)
    }
    frameCoordinator.askWidth(
      width, refusedWidth: refusedWidth, binding: binding,
      enhancedUIWasEnabled: snapshotEngine.enhancedUIByProcess[binding.processID] == true
    ) { [weak self] frame in
      NavigationActor.enqueue {
        // A later question, or a window opening since, holds the screen for itself.
        let releaseHold = {
          if let self, self.widthAskedAt == asked, self.latestOpening < asked { RibbonProxyPresenter.releaseHolds() }
        }
        guard let frame, frame.width < refusedWidth - 0.5 else {
          // First, so the refusal flashes on a ring already back.
          releaseHold()
          return completion(frame)
        }
        if let self {
          // The next layout writes from where the window is, not from its last target.
          self.snapshotEngine.withLockedStorage {
            $0.latestObservedFrames[windowID] = frame
            $0.pendingFrameCorrections[windowID] = frame
          }
        }
        completion(frame)
        // A layout that started a motion took the hold over: this then does nothing.
        releaseHold()
      }
    }
  }

  /// Draws the display of `windowID` still, for at most half a second.
  public func holdDisplay(around windowID: WindowID) { holdWindowProxies(asking: windowID) }

  /// The next layout writes the position and size of `windowID` in full: macOS is moving it, so an
  /// edge that seems in place leaves it a moment later.
  public func distrustObservedFrame(of windowID: WindowID) {
    pendingFrameCorrections[windowID] = Rect(x: -100_000, y: -100_000, width: 0, height: 0)
  }

  /// Does nothing once a layout took the hold over.
  public func releaseDisplayHold() { RibbonProxyPresenter.releaseHolds() }

  /// Draws the display still while an app answers: a width it takes shows only once its
  /// neighbours move with it. An answer after the hold ends shows at once.
  private func holdWindowProxies(asking windowID: WindowID) {
    guard windowProxiesEnabled, let window = lastSnapshotWindows.first(where: { $0.id == windowID }),
      let processID = window.processID,
      let monitor = windowProxyMonitors.first(where: { $0.windowIDs.contains(windowID) })
    else { return }
    // Captured before the write: a later picture could already show the new width.
    let frame = latestObservedFrames[windowID] ?? window.frame
    guard captureSpawnedWindows([RibbonProxyRefresh(id: windowID, appID: window.appID, processID: processID,
      frame: frame, distance: 0)]).contains(windowID) else { return }
    holdWindowProxies(on: monitor, for: processID)
  }

  /// The window already took its new width. Under a hold the next motion resizes it from the
  /// old one, still drawn; otherwise it starts from the new width, with fresh pixels.
  public func startNextMotion(of windowID: WindowID, at frame: Rect) {
    if let monitor = windowProxyMonitors.first(where: { $0.windowIDs.contains(windowID) }),
      let display = RibbonProxyStore.shared.screen(containing: monitor.viewport)?.displayID {
      let presenter = RibbonProxyPresenter.on(display)
      if presenter.isHolding { return }
      // A hold still lifting would start the motion from the old width.
      presenter.cancel("late-answer")
    }
    previousLogicalRibbonFrames[windowID]?.width = frame.width
    guard windowProxiesEnabled, let window = lastSnapshotWindows.first(where: { $0.id == windowID }),
      let processID = window.processID
    else { return }
    captureSpawnedWindows([RibbonProxyRefresh(id: windowID, appID: window.appID, processID: processID,
      frame: frame, distance: 0)])
  }

  @discardableResult
  private func captureSpawnedWindows(_ windows: [RibbonProxyRefresh]) -> Set<WindowID> {
    guard !windows.isEmpty, RibbonProxyStore.shared.isAuthorized,
      spawnedWindowCaptureService.canCapture
    else { return [] }
    let started = CACurrentMediaTime()
    var captured: Set<WindowID> = []
    // A window missed here grows in and dissolves its own capture on arrival.
    // A window back from minimize or hide has an older picture, often with its toolbar inactive.
    for window in windows {
      guard CACurrentMediaTime() - started < 0.04 else { break }
      guard let number = CGWindowID(exactly: window.id.rawValue),
        let scale = RibbonProxyStore.shared.screen(containing: window.frame)?.scale else { continue }
      let result = spawnedWindowCaptureService.capture(number: number, id: window.id,
        processID: window.processID, fallbackFrame: window.frame)
      switch result {
      case .image(let shot):
        let capturedScale = RibbonProxyStore.shared.screen(containing: shot.frame)?.scale ?? scale
        WindowCaptureStore.shared.setPicture(
          windowPicture(shot, scale: capturedScale), for: window)
        captured.insert(window.id)
      case .preserved:
        if WindowCaptureStore.shared.picture(window.id) != nil { captured.insert(window.id) }
      case .failed:
        continue
      }
    }
    ribbonProxyLogger.notice("capture-spawned ids=\(windows.map(\.id.rawValue), privacy: .public) captured=\(captured.count) ms=\(Int((CACurrentMediaTime() - started) * 1_000))")
    return captured
  }
}
