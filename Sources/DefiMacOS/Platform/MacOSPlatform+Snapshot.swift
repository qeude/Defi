import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

private let frameCommitLogger = Logger(
  subsystem: "com.qeude.defi",
  category: "FrameCommit"
)

extension SnapshotEngine {
  func nativeFocusFlags(
    targetMatched: Bool, isActivation: Bool, activation: UserInputTracker.ApplicationActivation?,
    focusedWindowID: WindowID?, processIDs: [WindowID: pid_t], userInput: UserInputTracker.Snapshot
  ) -> (changed: Bool, activation: Bool) {
    let changed = targetMatched || isActivation
    guard changed, let focusedWindowID else { return (changed, isActivation) }
    func consumes(_ suppression: InternalFocusSuppression) -> Bool {
      internalFocusSuppressionConsumesEvent(
        suppression, suppressedWindowID: focusedWindowID,
        latestFocusIntent: userInput.latestFocusIntent, applicationActivation: isActivation)
    }
    let suppressions = self.internalFocusSuppressions
    // Activation can report the app's previous window before our target takes focus.
    let siblingEcho = isActivation && suppressions.contains { id, suppression in
      id != focusedWindowID && processIDs[id] == activation?.processID && consumes(suppression)
    }
    if siblingEcho || suppressions[focusedWindowID].map(consumes) == true {
      if let activation {
        frameCoordinator.recordTrace("native-activation-retired reason=internal-focus-echo target=\(focusedWindowID.rawValue)")
        userInputTracker.consumeApplicationActivation(processID: activation.processID, at: activation.timestamp)
      }
      return (false, false)
    }
    if suppressions[focusedWindowID] != nil {
      withLockedStorage { _ = $0.internalFocusSuppressions.removeValue(forKey: focusedWindowID) }
    }
    return (true, isActivation)
  }

  public func accessibilityTrusted(prompt: Bool) -> Bool {
    AccessibilityPermission.isTrusted(prompt: prompt)
  }

  public func snapshot(config: Config) -> DesktopSnapshot {
    snapshot(
      config: config,
      forceFullWindowRefresh: true,
      forceWindowListRefresh: true,
      forceApplicationInventoryRefresh: true
    )
  }

  public func snapshot(
    config: Config,
    forceFullWindowRefresh: Bool,
    forceWindowListRefresh: Bool = false,
    forceApplicationInventoryRefresh: Bool = false
  ) -> DesktopSnapshot {
    defer { DispatchQueue.main.async { [weak host] in host?.publishPresentationStatus() } }
    let signpost = MotionSignpost.beginCause("snapshot")
    defer { MotionSignpost.endCause("snapshot", signpost) }
    let snapshotStartedAt = discoveryNow
    self.unresponsiveProcessIDs = []
    let focusEventGeneration = self.nativeFocusEventGeneration
    requestDueFrameCommitVerification(now: snapshotStartedAt)
    let frameCommitReads = captureFrameCommitReads()
    let verificationWindowIDs = Set(frameCommitReads.compactMap { id, read in
      read.expectation.verification == .requested ? id : nil
    })
    let verificationProcessIDs = Set(verificationWindowIDs.compactMap { frameCommitReads[$0]?.binding.processID })
    let dueCGWindowRetryProcessIDs = self.cgWindowDiscoveryRetries.dueProcessIDs(
      now: snapshotStartedAt
    )
    let returningProcessIDs = self.desktopWindowsReturn?.processIDs ?? []
    let dueWindowRetryProcessIDs = dueCGWindowRetryProcessIDs.union(dueProcessWindowRetryIDs(now: snapshotStartedAt))
      .union(returningProcessIDs)
    let observations = consumeObservations()
    let hadDeferredFreshReads = !self.deferredFreshReadProcessIDs.isEmpty
    let explicitlyDestroyedWindowIDs = observations.destroyedWindowIDs
    let tracesWindowTopology = observations.topologyPending
    let capturedTopologyRequiresFullSnapshot =
      observations.topologyRequiresFullSnapshot
    let topologyProcessIDs = observations.topologyProcessIDs
    let frameRequiresFullSnapshot = observations.frameRequiresFullSnapshot
    let frameProcessIDs = observations.frameProcessIDs
    let frameWindowIDs = observations.frameWindowIDs
    let requestedFrameWindowIDs = frameWindowIDs.union(verificationWindowIDs)
    let requestedFrameProcessIDs = frameProcessIDs.union(verificationProcessIDs)
    let retainedProcessIDs = retainedWindowRefreshProcessIDs(
      retainedWindowIDs: self.retainedWindowIDs,
      processIDs: processIDs
    ).intersection(dueWindowRetryProcessIDs)
    let topologyInputTimestamp = observations.topologyInputTimestamp
    let eventRequiresFullSnapshot =
      capturedTopologyRequiresFullSnapshot || frameRequiresFullSnapshot
    let platformInputs = onMain { platform in
      (
        frameCoverage: platform.eventMonitor?.processIDsWithoutReliableFrameCoverage ?? [],
        topologyCoverage: platform.eventMonitor?.processIDsWithoutReliableTopologyCoverage(activeProcessIDs: Set(platform.applications.keys)) ?? [],
        incompatible: platform.eventMonitor?.incompatibleNotificationProcessIDs ?? [],
        monitors: platform.discoverMonitors()
      )
    }
    let uncoveredProcessIDs = platformInputs.frameCoverage.union(platformInputs.topologyCoverage)
    let fallbackFreshReadProcessIDs = fallbackWindowRefreshProcessIDs(
      uncovered: uncoveredProcessIDs, incompatible: platformInputs.incompatible,
      eventProcessIDs: topologyProcessIDs.union(frameProcessIDs),
      force: forceFullWindowRefresh, now: ProcessInfo.processInfo.systemUptime,
      deadlines: &self.fallbackFreshReadDeadlines
    )
    if eventRequiresFullSnapshot {
      self.unmatchedWindowElementsByProcess.removeAll(keepingCapacity: true)
      self.unmatchedWindowRetryAttemptsByProcess.removeAll(keepingCapacity: true)
    } else {
      for processID in topologyProcessIDs.union(frameProcessIDs) {
        self.unmatchedWindowElementsByProcess[processID] = nil
        self.unmatchedWindowRetryAttemptsByProcess[processID] = nil
      }
    }
    var incrementalProcessIDs =
      forceFullWindowRefresh
      ? nil
      : incrementalWindowRefreshProcessIDs(
        hasCompletedSnapshot: self.hasCompletedWindowSnapshot,
        eventPending: tracesWindowTopology,
        requiresFullSnapshot: capturedTopologyRequiresFullSnapshot,
        processIDs: observations.topologyProcessIDs,
        coalescedProcessIDs:
          requestedFrameProcessIDs
          .union(fallbackFreshReadProcessIDs)
          .union(self.deferredFreshReadProcessIDs)
          .union(retainedProcessIDs),
        coalescedEventRequiresFullSnapshot: frameRequiresFullSnapshot,
        allowsCoalescedProcessRefresh:
          observations.framePending || !verificationWindowIDs.isEmpty || self.mouseResizeGesturePending
          || !fallbackFreshReadProcessIDs.isEmpty
          || !self.deferredFreshReadProcessIDs.isEmpty
          || !retainedProcessIDs.isEmpty,
        allowsCachedRefresh: true
      )
    if var requestedProcessIDs = incrementalProcessIDs {
      requestedProcessIDs.formUnion(dueWindowRetryProcessIDs)
      incrementalProcessIDs = requestedProcessIDs
    }
    var effectiveIncrementalProcessIDs = incrementalProcessIDs
    let deferredAgeAtPartition = self.deferredFreshReadsStartedAt
    // Reads mid-motion cost the overlay frames: background processes wait a little.
    let defersBackgroundReads = overlayMoving()
      && !eventRequiresFullSnapshot && !forceApplicationInventoryRefresh
    let eventProcessIDs = topologyProcessIDs.union(frameProcessIDs).union(fallbackFreshReadProcessIDs)
    let retainedIDs = self.retainedWindowIDs
    let retentionDeadlines = self.retainedWindowDeadlines
    let retainedWindowProcesses = processIDs
    func urgentRetentionProcessIDs(at now: TimeInterval) -> Set<pid_t> {
      retainedWindowRefreshProcessIDs(
        retainedWindowIDs: retainedIDs, processIDs: retainedWindowProcesses,
        deadlines: retentionDeadlines,
        deferringUntil: overlayMoving() ? now + 0.5 : nil
      )
    }
    // A hung app waits for its own retry or event, not for every other app's pass.
    let backingOffProcessIDs = self.unresponsiveRetries.filter { $0.value.retryAt > snapshotStartedAt }.keys
    let urgentProcessIDs = eventProcessIDs.union(
      urgentRetentionProcessIDs(at: ProcessInfo.processInfo.systemUptime).union(returningProcessIDs)
        .subtracting(backingOffProcessIDs)
    )
    let chunkedFullActive =
      !applications.isEmpty
      && (forceFullWindowRefresh
        || self.chunkedFullRefreshRemainingProcessIDs?.isEmpty == false)
    if chunkedFullActive {
      // Full refreshes are the most expensive passes (every app re-read), so
      // they are spread over consecutive budgeted passes: served apps get
      // fresh window lists, deferred apps ride their cached windows until
      // their pass comes. Cacheless apps are always served immediately so a
      // fresh launch can never pop in late.
      let liveProcessIDs = Set(applications.keys)
      // An inventory reads every app in this pass: one left for a later chunk would be read twice.
      let refreshesInventory = forceApplicationInventoryRefresh || capturedTopologyRequiresFullSnapshot
      if refreshesInventory || self.chunkedFullRefreshRemainingProcessIDs == nil {
        self.chunkedFullRefreshRemainingProcessIDs = liveProcessIDs
      }
      self.chunkedFullRefreshRemainingProcessIDs?.formIntersection(liveProcessIDs)
      let remaining = (self.chunkedFullRefreshRemainingProcessIDs ?? [])
        .union(dueWindowRetryProcessIDs)
      let cachelessProcessIDs = remaining.subtracting(
        Set(self.lastApplicationWindowElements.keys)
      )
      let partition = budgetedFreshReadPartition(
        requestedProcessIDs: remaining,
        deferredProcessIDs: [],
        eventPendingProcessIDs: refreshesInventory ? remaining : urgentProcessIDs.union(cachelessProcessIDs),
        predictedLatencyMS: { processID in
          frameCoordinator.predictedProcessLatency(processID: processID)
        },
        budgetMS: snapshotFreshReadBudgetMS,
        defersBackgroundReads: defersBackgroundReads,
        maximumDeferredAgeSeconds: 0.5,
        deferredSince: self.deferredFreshReadsStartedAt,
        now: ProcessInfo.processInfo.systemUptime
      )
      effectiveIncrementalProcessIDs = partition.allowedNow
      self.chunkedFullRefreshRemainingProcessIDs =
        partition.stillDeferred.isEmpty ? nil : partition.stillDeferred
      self.deferredFreshReadsStartedAt = partition.deferredSince
      frameCoordinator.recordTrace(
        "fresh-read-budget kind=full allowed=\(partition.allowedNow.count) deferred=\(partition.stillDeferred.count)"
      )
    } else if let requested = incrementalProcessIDs {
      self.deferredFreshReadProcessIDs.formIntersection(
        Set(applications.keys)
      )
      let partition = budgetedFreshReadPartition(
        requestedProcessIDs: requested,
        deferredProcessIDs: self.deferredFreshReadProcessIDs,
        eventPendingProcessIDs: urgentProcessIDs.union(
          requested.subtracting(Set(self.lastApplicationWindowElements.keys))
        ),
        predictedLatencyMS: { processID in
          frameCoordinator.predictedProcessLatency(processID: processID)
        },
        budgetMS: snapshotFreshReadBudgetMS,
        defersBackgroundReads: defersBackgroundReads,
        maximumDeferredAgeSeconds: 0.5,
        deferredSince: self.deferredFreshReadsStartedAt,
        now: ProcessInfo.processInfo.systemUptime
      )
      self.deferredFreshReadProcessIDs = partition.stillDeferred
      self.deferredFreshReadsStartedAt = partition.deferredSince
      effectiveIncrementalProcessIDs = partition.allowedNow
      if !partition.stillDeferred.isEmpty {
        frameCoordinator.recordTrace(
          "fresh-read-budget allowed=\(partition.allowedNow.count) deferred=\(partition.stillDeferred.count)"
        )
      }
    } else {
      self.deferredFreshReadProcessIDs.removeAll(keepingCapacity: true)
      self.deferredFreshReadsStartedAt = nil
    }
    let forceWindowListRefreshEffective =
      forceWindowListRefresh || chunkedFullActive
    let snapshotMode: String
    if effectiveIncrementalProcessIDs == nil {
      snapshotMode = "full"
      self.fullWindowSnapshotCount += 1
    } else if effectiveIncrementalProcessIDs?.isEmpty == true {
      snapshotMode = "cached"
      self.cachedWindowSnapshotCount += 1
    } else {
      snapshotMode = "incremental"
      self.incrementalWindowSnapshotCount += 1
    }
    let monitors = platformInputs.monitors
    self.lastMonitorFrames = monitors.map(\.frame)
    var hasResolvedCGWindows = false
    var cachedCGWindows: [CGWindowRecord]?
    let refreshesOnlyKnownFrames =
      !requestedFrameWindowIDs.isEmpty
      && requestedFrameWindowIDs.isSubset(of: Set(elements.keys))
      && effectiveIncrementalProcessIDs?.isSubset(of: requestedFrameProcessIDs) == true
      && !forceWindowListRefreshEffective
      && !forceApplicationInventoryRefresh
      && !tracesWindowTopology
      && !eventRequiresFullSnapshot
      && !observations.frameIncludesUnscopedRefresh
      && fallbackFreshReadProcessIDs.isEmpty
      && !hadDeferredFreshReads
      && retainedProcessIDs.isEmpty
      && dueWindowRetryProcessIDs.isEmpty
    let cgRetryRequired = cgWindowInventoryRetryIsRequired(
      attempts: self.cgWindowInventoryRetryAttempts,
      forceWindowListRefresh: forceWindowListRefresh
    )
    let usesOnScreenOnlyCGWindows = incrementalCGWindowInventoryUsesOnScreenOnly(
      hasCompletedSnapshot: self.hasCompletedWindowSnapshot,
      chunkedFullRefreshActive: chunkedFullActive,
      forceFullWindowRefresh: forceFullWindowRefresh,
      forceWindowListRefresh: forceWindowListRefresh,
      forceApplicationInventoryRefresh: forceApplicationInventoryRefresh,
      eventRequiresFullSnapshot: eventRequiresFullSnapshot,
      hasCreatedElements: !observations.createdElements.isEmpty,
      hasFallbackOrRetryProcesses:
        !fallbackFreshReadProcessIDs.isEmpty || !dueWindowRetryProcessIDs.isEmpty
    )
    func publicCGWindows() -> [CGWindowRecord]? {
      if hasResolvedCGWindows { return cachedCGWindows }
      let copyStartedAt = ProcessInfo.processInfo.systemUptime
      let inventoryGeneration = windowSnapshotObservationGeneration
      let reusableInventory = lastCGWindowInventorySnapshot
      let continuingChunkedFull =
        chunkedFullActive
        && !forceFullWindowRefresh
        && !forceWindowListRefresh
        && !forceApplicationInventoryRefresh
        && !tracesWindowTopology
        && !eventRequiresFullSnapshot
        && (reusableInventory.map {
          $0.generation == inventoryGeneration
            && copyStartedAt >= $0.capturedAt
            && copyStartedAt - $0.capturedAt <= 1.0
        } == true)
      if cgWindowInventoryCanBeReused(
        snapshotUsesCachedWindows: effectiveIncrementalProcessIDs?.isEmpty == true,
        snapshotRefreshesOnlyKnownFrames: refreshesOnlyKnownFrames,
        continuingChunkedFullWithCurrentInventory: continuingChunkedFull,
        cachedInventoryAvailable: reusableInventory != nil
      ) {
        hasResolvedCGWindows = true
        cachedCGWindows = reusableInventory?.records
        return cachedCGWindows
      }
      let copied: [CGWindowRecord]?
      if let mock = self.discoveryMeasurementAccess?.snapshotCGWindows {
        copied = mock()
      } else if usesOnScreenOnlyCGWindows {
        let known = incrementalCGWindowKnownIDs(
          managedWindowIDs: Set(elements.keys).union(self.hiddenWindowIDs),
          fullscreenWindowIDs: Set(self.nativeFullscreenProcessIDsByWindowID.keys)
            .union(self.companionFullscreenHostByCompanionID.keys),
          hiddenNativeTabMemberIDs: Set(self.nativeTabHiddenMembersByWindowID.values.joined())
        )
        let fullscreen = Set(self.nativeFullscreenProcessIDsByWindowID.keys)
        copied = onMain { _ in copyOnScreenAndKnownCGWindows(knownWindowIDs: known, trackedFullscreenWindowIDs: fullscreen) }
      } else {
        copied = onMain { _ in copyCGWindowsIfAvailable() }
      }
      let copyDurationMS =
        (ProcessInfo.processInfo.systemUptime - copyStartedAt) * 1_000
      self.snapshotCGWindowCopyCount += 1
      self.lastSnapshotCGWindowCopyDurationMS = copyDurationMS
      self.maximumSnapshotCGWindowCopyDurationMS = max(
        self.maximumSnapshotCGWindowCopyDurationMS,
        copyDurationMS
      )
      hasResolvedCGWindows = true
      cachedCGWindows = copied
      publishCGWindowInventory(copied.map {
        CGWindowInventory(records: $0, generation: inventoryGeneration, capturedAt: copyStartedAt)
      })
      self.cgWindowInventoryRetryAttempts =
        updatedWindowListReadRetryAttempts(
          previousAttempts: self.cgWindowInventoryRetryAttempts,
          readSucceeded: copied != nil
        )
      return copied
    }
    if cgRetryRequired {
      _ = publicCGWindows()
    }
    // Recheck at each process boundary: motion can start after partitioning.
    let alwaysReadsProcesses = eventProcessIDs.union(
      Set(applications.keys).subtracting(Set(self.lastApplicationWindowElements.keys))
    )
    func shouldReadProcess(_ processID: pid_t) -> Bool {
      let now = ProcessInfo.processInfo.systemUptime
      guard !eventRequiresFullSnapshot, !forceApplicationInventoryRefresh,
        !alwaysReadsProcesses.contains(processID), overlayMoving(),
        !urgentRetentionProcessIDs(at: now).contains(processID),
        (deferredAgeAtPartition ?? self.deferredFreshReadsStartedAt)
          .map({ now - $0 < 0.5 }) ?? true
      else { return true }
      if chunkedFullActive {
        self.chunkedFullRefreshRemainingProcessIDs =
          (self.chunkedFullRefreshRemainingProcessIDs ?? []).union([processID])
      } else {
        self.deferredFreshReadProcessIDs.insert(processID)
      }
      if self.deferredFreshReadsStartedAt == nil { self.deferredFreshReadsStartedAt = now }
      return false
    }
    // Prepare only this chunk, on the snapshot queue. Deferred applications
    // must not be read here and then read again when their chunk runs.
    let prepared = chunkedFullActive
      ? prepareWindowAttributes(
        processIDs: effectiveIncrementalProcessIDs ?? Set(applications.keys),
        shouldReadProcess: shouldReadProcess
      )
      : (attributes: [:], owners: [:], applications: [:])
    let previousElements = elements
    let previousProcessIDs = processIDs
    let discovery = discoverSnapshotWindows(
      monitors: monitors,
      config: config,
      incrementalProcessIDs: effectiveIncrementalProcessIDs,
      forceWindowListRefresh: forceWindowListRefreshEffective,
      forceWindowListRefreshProcessIDs: dueWindowRetryProcessIDs.union(
        fallbackFreshReadProcessIDs.intersection(platformInputs.topologyCoverage)
      ),
      forceApplicationInventoryRefresh: forceApplicationInventoryRefresh,
      capturedTopologyRequiresFullSnapshot: capturedTopologyRequiresFullSnapshot,
      topologyProcessIDs: topologyProcessIDs,
      createdElements: observations.createdElements,
      preparedWindowAttributes: prepared.attributes,
      preparedTransientOwnerWindowIDs: prepared.owners,
      preparedApplicationWindows: prepared.applications,
      explicitlyDestroyedWindowIDs: explicitlyDestroyedWindowIDs,
      frameRefreshWindowIDs: refreshesOnlyKnownFrames ? requestedFrameWindowIDs : nil,
      shouldReadProcess: shouldReadProcess,
      publicCGWindows: publicCGWindows
    )
    var nextElements = discovery.nextElements
    var nextProcessIDs = discovery.nextProcessIDs
    let nextApplications = discovery.nextApplications
    let nextApplicationIDs = discovery.nextApplicationIDs
    let applicationWindows = discovery.applicationWindows
    let minimizedWindows = discovery.minimizedWindows
    let transientGeometryWindows = discovery.transientGeometryWindows
    let currentCGWindows = publicCGWindows()
    let fullscreenCGWindows = currentCGWindows ?? []
    let cgRecordIDs = Set(fullscreenCGWindows.map { WindowID(rawValue: UInt64($0.id)) })
    let onscreenCGWindowIDs = Set(
      fullscreenCGWindows.filter(\.isOnscreen).map { WindowID(rawValue: UInt64($0.id)) }
    )
    let spaceQueryWindowIDs = Set(
      discovery.windows.compactMap { window -> WindowID? in
        let plausibleFullscreen = !onscreenCGWindowIDs.contains(window.id)
          || monitors.contains { $0.hasFullscreenVideoFrame(window.frame) }
        return plausibleFullscreen ? window.id : nil
      }
    ).union(Set(self.nativeFullscreenProcessIDsByWindowID.keys).intersection(cgRecordIDs))
    let spaceFullscreenCandidates = SkyLightSpaceObserver.live.fullscreenWindowIDs(
      among: spaceQueryWindowIDs
    ) ?? []
    let companionFullscreenIDs = elementFullscreenCompanionWindowIDs(
      windows: discovery.windows,
      previousWindowIDs: Set(previousElements.keys),
      lastFocusedWindowByProcess: self.lastFocusedWindowByProcess,
      monitors: monitors,
      fullscreenSpaceWindowIDs: spaceFullscreenCandidates
    )
    // All at once, whichever apps were read: a window left behind would take the keyboard, and macOS
    // would go back to its desktop.
    let knownWindowIDs = Set(previousElements.keys).union(discovery.windows.map(\.id))
    let spaces = self.discoveryMeasurementAccess == nil ? .live : self.discoveryMeasurementAccess?.spaces
    self.otherDesktopWindowIDs.formIntersection(self.hiddenWindowIDs)
    let otherDesktopWindowIDs = currentCGWindows == nil || knownWindowIDs.isSubset(of: onscreenCGWindowIDs)
      && knownWindowIDs.isDisjoint(with: self.otherDesktopWindowIDs)
      ? [] : spaces?.windowIDsOnOtherDesktops(among: knownWindowIDs) ?? []
    // Apps are read over several passes: windows placed as each is read would move the strip back and forth.
    let desktopReturn = desktopWindowsReturn(
      previous: self.desktopWindowsReturn,
      expected: self.otherDesktopWindowIDs.subtracting(otherDesktopWindowIDs)
        .subtracting(discovery.minimizedWindowIDs).subtracting(explicitlyDestroyedWindowIDs),
      listed: discovery.windows, cgWindows: fullscreenCGWindows, now: snapshotStartedAt
    )
    self.desktopWindowsReturn = desktopReturn.pending
    self.otherDesktopWindowIDs.formUnion(otherDesktopWindowIDs.intersection(
      self.hiddenWindowIDs.union(previousElements.keys)))
    self.otherDesktopWindowIDs.subtract(desktopReturn.returnedWindowIDs)
    let unmanagedWindowIDs = companionFullscreenIDs.union(otherDesktopWindowIDs).union(desktopReturn.withheldWindowIDs)
    let windows = unmanagedWindowIDs.isEmpty
      ? discovery.windows
      : discovery.windows.filter { !unmanagedWindowIDs.contains($0.id) }
    let discoveredWindowIDs = Set(windows.map(\.id))
    let windowServerClosedWindowIDs = missingWindowIDs(
      Set(previousElements.keys)
        .union(self.hiddenWindowIDs)
        .union(self.nativeFullscreenProcessIDsByWindowID.keys)
        .subtracting(discoveredWindowIDs)
        .subtracting(discovery.windowIDReplacements.keys),
      cgWindows: currentCGWindows
    )
    let confirmedRemovedWindowIDs = explicitlyDestroyedWindowIDs.union(windowServerClosedWindowIDs)
    for id in unmanagedWindowIDs {
      nextElements[id] = nil
      nextProcessIDs[id] = nil
    }
    let detectedCompanionWindowIDs = elementFullscreenCompanions(
      cgWindows: fullscreenCGWindows,
      monitors: monitors,
      spaceObserver: .live
    ).windowIDs
    self.fullscreenCompanionIDs = self.fullscreenCompanionIDs.union(detectedCompanionWindowIDs)
      .union(companionFullscreenIDs).intersection(cgRecordIDs)
    let returnedCompanionIDs = returnedCompanionWindowIDs(
      among: self.fullscreenCompanionIDs, cgWindows: fullscreenCGWindows, monitors: monitors)
    let fullscreenSurfaces = fullscreenCGWindows.filter { !returnedCompanionIDs.contains(WindowID(rawValue: UInt64($0.id))) }
    let companionFullscreenProcessIDs = Set(fullscreenSurfaces.filter {
      detectedCompanionWindowIDs.contains(WindowID(rawValue: UInt64($0.id)))
    }.map(\.processID))
    let activeCompanionIDs = detectedCompanionWindowIDs
      .union(companionFullscreenIDs.intersection(cgRecordIDs))
      .subtracting(returnedCompanionIDs)
    self.companionFullscreenHostByCompanionID = resolvedCompanionFullscreenHosts(
      activeCompanionIDs: activeCompanionIDs,
      previous: self.companionFullscreenHostByCompanionID,
      cgWindows: fullscreenCGWindows,
      windows: windows,
      lastFocusedWindowByProcess: self.lastFocusedWindowByProcess
    )
    let companionHostWindowIDs = Set(self.companionFullscreenHostByCompanionID.values)
    let detectedNativeFullscreenProcessIDs = nativeFullscreenProcessIDs(
      cgWindows: fullscreenSurfaces,
      monitors: monitors
    ).union(companionFullscreenProcessIDs)
    var detectedNativeFullscreenWindowIDs = nativeFullscreenWindowIDs(
      windows: windows,
      cgWindows: fullscreenSurfaces,
      monitors: monitors,
      lastFocusedWindowByProcess: self.lastFocusedWindowByProcess
    )
    detectedNativeFullscreenWindowIDs.formUnion(companionHostWindowIDs)
    // Space metadata answers for known windows even while WindowServer lists no fullscreen surface.
    detectedNativeFullscreenWindowIDs.formUnion(
      spaceFullscreenCandidates.intersection(
        discoveredWindowIDs.union(self.nativeFullscreenProcessIDsByWindowID.keys)
      )
    )
    // Mission Control scales every window in place: until it closes, frames say nothing about fullscreen.
    let missionControlShown = missionControlIsShown(cgWindows: fullscreenCGWindows, monitors: monitors)
    if !missionControlShown {
      self.nativeFullscreenProcessIDsByWindowID =
        retainedNativeFullscreenProcessIDsByWindowID(
          detectedWindowIDs: detectedNativeFullscreenWindowIDs,
          previous: self.nativeFullscreenProcessIDsByWindowID,
          observedProcessIDs: processIDs.merging(nextProcessIDs) { _, next in next },
          fullscreenProcessIDs: detectedNativeFullscreenProcessIDs,
          fullscreenSurfaceProcessIDs: nativeFullscreenSurfaceProcessIDs(
            cgWindows: fullscreenSurfaces, monitors: monitors),
          confirmedFullscreenWindowIDs: spaceFullscreenCandidates,
          explicitlyRemovedWindowIDs: confirmedRemovedWindowIDs
        )
    }
    detectedNativeFullscreenWindowIDs.formUnion(
      self.nativeFullscreenProcessIDsByWindowID.keys
    )
    // While WebKit keeps a fullscreen companion window in a fullscreen Space, the host browser
    // window still on the desktop Space ("Click to Exit Full Screen") is not restored yet.
    let stabilizedNativeFullscreen = stabilizedNativeFullscreenWindowIDs(
      detectedWindowIDs: detectedNativeFullscreenWindowIDs,
      previousExitDeadlines: self.nativeFullscreenExitDeadlines,
      explicitlyRemovedWindowIDs: confirmedRemovedWindowIDs,
      restoredWindowIDs: missionControlShown
        ? []
        : restoredNativeFullscreenWindowIDs(cgWindows: fullscreenSurfaces, monitors: monitors)
          .subtracting(companionHostWindowIDs),
      now: snapshotStartedAt
    )
    self.desktopReturnDeadline = desktopReturnDeadline(
      previous: self.desktopReturnDeadline,
      previousFullscreenWindowIDs: Set(self.nativeFullscreenExitDeadlines.keys),
      closedWindowIDs: confirmedRemovedWindowIDs,
      now: snapshotStartedAt
    )
    self.nativeFullscreenExitDeadlines = stabilizedNativeFullscreen.exitDeadlines
    let nativeFullscreenWindowIDs = stabilizedNativeFullscreen.windowIDs
    // WindowServer keeps the surface of some closed windows, so only a minimized window, a
    // hidden app, or a window on another desktop counts, not mere absence.
    let leftScreenWindowIDs = Set(previousElements.keys.filter { id in
      discovery.minimizedWindowIDs.contains(id) || otherDesktopWindowIDs.contains(id)
        || previousProcessIDs[id].flatMap { discovery.ignoredProcessReasonsByProcess[$0] } == applicationHiddenReason
    }).subtracting(nativeFullscreenWindowIDs)
    let maskedWindowIDs = fullscreenMaskedWindowIDs(
      previousWindowIDs: Set(previousElements.keys).subtracting(leftScreenWindowIDs),
      nativeFullscreenWindowIDs: nativeFullscreenWindowIDs,
      explicitlyRemovedWindowIDs: confirmedRemovedWindowIDs,
      desktopIsReturning: snapshotStartedAt < self.desktopReturnDeadline
    )
    self.fullscreenHiddenWindows = (self.lastSnapshotWindows + self.fullscreenHiddenWindows).filter {
      maskedWindowIDs.contains($0.id) && !discoveredWindowIDs.contains($0.id)
    }
    nextElements.merge(previousElements.filter { maskedWindowIDs.contains($0.key) }) {
      current, _ in current
    }
    nextProcessIDs.merge(processIDs.filter { maskedWindowIDs.contains($0.key) }) {
      current, _ in current
    }
    let activeNativeFullscreenWindowIDs = missionControlShown
      ? self.lastActiveNativeFullscreenWindowIDs.intersection(nativeFullscreenWindowIDs)
      : activeNativeFullscreenWindowIDs(
        processIDsByWindowID: self.nativeFullscreenProcessIDsByWindowID,
        companionHosts: self.companionFullscreenHostByCompanionID,
        cgWindows: fullscreenSurfaces,
        monitors: monitors
      ).intersection(nativeFullscreenWindowIDs)
        // In the exit grace the real window is back on the desktop: its placeholder
        // would show around the window's rounded corners.
        .union(nativeFullscreenWindowIDs.subtracting(detectedNativeFullscreenWindowIDs))
    self.lastActiveNativeFullscreenWindowIDs = activeNativeFullscreenWindowIDs
    var retries = self.cgWindowDiscoveryRetries
    var diagnostics = self.cgWindowDiscoveryDiagnostics
    var unresolvedOutcomes: [CGWindowDiscoveryIdentity: String] = [:]
    if let currentCGWindows {
      let diagnosticRecords = relevantCGWindowDiscoveryRecords(
        currentCGWindows,
        ownProcessID: ProcessInfo.processInfo.processIdentifier,
        previouslyManagedProcessIDs: Set(processIDs.values)
          .union(nextProcessIDs.values)
      )
      let transientWindowIDs = Set(windows.compactMap {
        $0.transientOwnerID == nil ? nil : $0.id
      })
      let observedIdentities = Set(diagnosticRecords.map(CGWindowDiscoveryIdentity.init(record:)))
      let cachedExclusions = retainedCGWindowDiscoveryExclusions(
        self.cgWindowDiscoveryDiagnostics,
        observed: observedIdentities,
        refreshedProcessIDs: discovery.refreshedProcessIDs,
        destroyedWindowIDs: confirmedRemovedWindowIDs
      )
      let diagnosticAppIdentityByProcess = Dictionary(uniqueKeysWithValues: Set(
        diagnosticRecords.map { $0.processID }
      ).map { processID in
        let record = diagnosticRecords.first { $0.processID == processID }
        return (
          processID,
          nextApplicationIDs[processID]
            ?? self.applicationIDsByProcess[processID]
            ?? fallbackApplicationIdentity(
              bundleIdentifier: nil,
              ownerName: record?.ownerName,
              processID: processID
            )
        )
      })
      var classifications: [CGWindowDiscoveryIdentity: (CGWindowDiscoveryClassification, String?)] = [:]
      var ignoredWindowReasonsByID = cachedExclusions.reasonsByWindowID
      ignoredWindowReasonsByID.merge(discovery.ignoredWindowReasonsByID) { _, fresh in fresh }
      let minimizedWindowIDs = cachedExclusions.minimizedWindowIDs
        .union(discovery.minimizedWindowIDs)
      for record in diagnosticRecords {
        let identity = CGWindowDiscoveryIdentity(record: record)
        let appIdentity = diagnosticAppIdentityByProcess[record.processID]
          ?? "pid-\(record.processID)"
        let classification = cgWindowDiscoveryClassification(
          record: record,
          windows: windows,
          processIDsByWindowID: nextProcessIDs,
          appIdentity: appIdentity,
          ignoredProcessReason: discovery.ignoredProcessReasonsByProcess[
            record.processID
          ],
          nativeFullscreenWindowIDs: nativeFullscreenWindowIDs,
          nativeFullscreenProcessIDs: detectedNativeFullscreenProcessIDs,
          monitors: monitors,
          transientWindowIDs: transientWindowIDs,
          minimizedWindowIDs: minimizedWindowIDs,
          ignoredReasonsByWindowID: ignoredWindowReasonsByID
        )
        classifications[identity] = classification
        if classification.classification == .unresolved {
          unresolvedOutcomes[identity] = discovery.unresolvedOutcome(for: record.processID)
        }
      }
      retries.observe(
        observed: observedIdentities,
        unresolved: unresolvedOutcomes,
        now: snapshotStartedAt
      )
      diagnostics = diagnosticRecords.map { record in
        let identity = CGWindowDiscoveryIdentity(record: record)
        let appIdentity = diagnosticAppIdentityByProcess[record.processID]
          ?? "pid-\(record.processID)"
        let (found, reason) = classifications[identity] ?? (.unresolved, nil)
        return CGWindowDiscoveryDiagnostic(
          identity: identity,
          appIdentity: appIdentity,
          classification: found,
          reason: reason,
          retry: retries.entries[identity]
        )
      }
    }
    retries.completeRetries(
      processIDs: currentCGWindows == nil
        ? dueCGWindowRetryProcessIDs
        : dueCGWindowRetryProcessIDs.intersection(discovery.refreshedProcessIDs),
      now: ProcessInfo.processInfo.systemUptime,
      unresolved: currentCGWindows == nil ? nil : unresolvedOutcomes
    )
    self.cgWindowDiscoveryRetries = retries
    for index in diagnostics.indices {
      diagnostics[index].retry = retries.entries[diagnostics[index].identity]
    }
    let previousSignatures = self.cgWindowDiscoveryTraceSignatures
    let nextSignatures: [CGWindowDiscoveryIdentity: String] = Dictionary(
      uniqueKeysWithValues: diagnostics.map {
      ($0.identity, $0.traceSignature)
      }
    )
    for diagnostic in diagnostics
    where previousSignatures[diagnostic.identity] != diagnostic.traceSignature {
      frameCoordinator.recordTrace(
        "window-discovery \(diagnostic.detail(now: ProcessInfo.processInfo.systemUptime))"
      )
    }
    for identity in previousSignatures.keys where nextSignatures[identity] == nil {
      frameCoordinator.recordTrace(
        "window-discovery id=\(identity.windowID.rawValue) pid=\(identity.processID) class=gone"
      )
    }
    self.cgWindowDiscoveryDiagnostics = diagnostics
    self.cgWindowDiscoveryTraceSignatures = nextSignatures
    let nextRetainedWindowIDs = discovery.nextRetainedWindowIDs.subtracting(otherDesktopWindowIDs)
    let cachedSnapshotWindowIDs = discovery.cachedSnapshotWindowIDs
    let previouslyManagedApplicationWindows =
      discovery.previouslyManagedApplicationWindows
    let nextWindowIDs = Set(nextElements.keys)
    let freshObservationIDs = freshWindowObservationIDs(
      windows: windows,
      retainedWindowIDs: nextRetainedWindowIDs,
      cachedWindowIDs: cachedSnapshotWindowIDs
    )
    let windowIDReplacements = discovery.windowIDReplacements
    let removedWindowIDs = Set(previousElements.keys)
      .subtracting(nextWindowIDs)
      .subtracting(windowIDReplacements.keys)
    self.hiddenWindowIDs.formUnion(removedWindowIDs.intersection(leftScreenWindowIDs))
    let settledWindowIDs = nextWindowIDs.union(confirmedRemovedWindowIDs)
    self.hiddenWindowIDs.subtract(settledWindowIDs)
    if !self.resumedWindowProcessIDs.isEmpty {
      self.resumedWindowProcessIDs = self.resumedWindowProcessIDs.filter { !settledWindowIDs.contains($0.key) }
    }
    if windowIDReplacements.isEmpty == false {
      let replacements = windowIDReplacements.sorted {
        $0.key.rawValue < $1.key.rawValue
      }.map {
        "\($0.key.rawValue)->\($0.value.rawValue)"
      }.joined(separator: ",")
      frameCoordinator.recordTrace("window-identity-replaced [\(replacements)]")
    }
    self.newlyDiscoveredWindowIDs =
      self.hasCompletedWindowSnapshot
      ? nextWindowIDs.subtracting(previousElements.keys)
        .subtracting(windowIDReplacements.values)
      : []
    if tracesWindowTopology
      || !self.newlyDiscoveredWindowIDs.isEmpty
      || !removedWindowIDs.isEmpty
    {
      onMain { $0.invalidatePointerCacheFromPresentation() }
    }
    if tracesWindowTopology || !self.newlyDiscoveredWindowIDs.isEmpty {
      let discoveredIDs = self.newlyDiscoveredWindowIDs.sorted {
        $0.rawValue < $1.rawValue
      }.map { String($0.rawValue) }.joined(separator: ",")
      let elapsedMS =
        (ProcessInfo.processInfo.systemUptime - snapshotStartedAt) * 1_000
      frameCoordinator.recordTrace(
        "window-snapshot mode=\(snapshotMode) ms=\(String(format: "%.2f", elapsedMS)) discovered=\(self.newlyDiscoveredWindowIDs.count)[\(discoveredIDs)] total=\(windows.count)"
      )
    }
    self.hasCompletedWindowSnapshot = true
    elements = nextElements
    processIDs = nextProcessIDs
    self.floatingWindowIDs = Set(windows.lazy.filter(\.floating).map(\.id))
    self.windowManagementCapabilities = self.windowManagementCapabilities.filter {
      nextElements[$0.key] != nil
    }
    withLockedStorage { $0.closeButtonPresence = $0.closeButtonPresence.filter { nextElements[$0.key] != nil } }
    if let currentCGWindows {
      let presentWindowIDs = Set(currentCGWindows.map { WindowID(rawValue: UInt64($0.id)) })
      forgetWindowClassificationTraces { nextElements[$0] != nil || presentWindowIDs.contains($0) }
    }
    applications = nextApplications
    self.applicationIDsByProcess = nextApplicationIDs
    self.applicationWindowCounts = applicationWindows.mapValues(\.count)
    self.lastSnapshotWindows = windows
    self.lastSnapshotWindowIDs = Set(windows.lazy.map(\.id))
    self.lastSnapshotProcessIDs = Set(windows.lazy.compactMap(\.processID))
    self.lastApplicationWindowElements = applicationWindows
    self.minimizedWindowElementsByProcess =
      minimizedWindows.filter { nextApplications[$0.key] != nil }
    self.transientGeometryWindowElementsByProcess =
      transientGeometryWindows.filter { nextApplications[$0.key] != nil }
    self.retainedWindowIDs = nextRetainedWindowIDs
    let deferredFrameEventWindowIDs = retainedFrameEventWindowIDs(
      observedFrameEventWindowIDs: frameWindowIDs,
      retainedWindowIDs: nextRetainedWindowIDs
    )
    if !deferredFrameEventWindowIDs.isEmpty {
      recordFrameRefresh(
        windowIDs: deferredFrameEventWindowIDs,
        processIDs: Set(deferredFrameEventWindowIDs.compactMap { nextProcessIDs[$0] }),
        requiresFullSnapshot: false,
        invalidatesPreparedObservations: false
      )
    }
    self.retainedWindowDeadlines = self.retainedWindowDeadlines.filter {
      nextRetainedWindowIDs.contains($0.key)
    }
    self.enhancedUIByProcess = self.enhancedUIByProcess.filter { nextApplications[$0.key] != nil }
    self.multipleAttributeReadsSupportedByProcess =
      self.multipleAttributeReadsSupportedByProcess.filter {
        nextApplications[$0.key] != nil
      }
    let liveWindowElements = Set(
      applicationWindows.flatMap { processID, elements in
        elements.map { AXWindowElementIdentity(processID: processID, element: $0) }
      })
    self.failedBatchedWindowAttributeReadsByElement =
      self.failedBatchedWindowAttributeReadsByElement.filter {
        liveWindowElements.contains($0.key)
      }
    synchronizeProcessWindowRetryDeadlines(now: discoveryNow)
    let observedApplicationWindows = Dictionary(
      uniqueKeysWithValues: nextApplications.keys.map {
        ($0, applicationWindows[$0] ?? [])
      }
    )
    var requiredFrameWindows = Dictionary(
      uniqueKeysWithValues: nextApplications.keys.map { ($0, [AXUIElement]()) }
    )
    for (windowID, element) in nextElements {
      if let processID = nextProcessIDs[windowID] {
        requiredFrameWindows[processID, default: []].append(element)
      }
    }
    let topologyWindowsRequiredForObservation = requiredTopologyWindows(
      applicationWindows: observedApplicationWindows,
      managedWindows: requiredFrameWindows,
      previouslyManagedWindows: previouslyManagedApplicationWindows,
      minimizedWindows: minimizedWindows
    )
    let observationInputs = AssumedThreadSafe(
      (
        apps: observedApplicationWindows,
        topo: topologyWindowsRequiredForObservation,
        frames: requiredFrameWindows,
        transient: transientGeometryWindows
      ))
    // Nothing waits on the subscriptions; the next pass's coverage read queues behind them.
    onMainAsync {
      $0.eventMonitor?.refresh(
        applications: observationInputs.value.apps,
        requiredTopologyWindows: observationInputs.value.topo,
        requiredFrameWindows: observationInputs.value.frames,
        transientGeometryWindows: observationInputs.value.transient
      )
    }
    frameCoordinator.pruneRecentInternalFrameWrites(
      liveWindowIDs: Set(nextElements.keys),
      now: ProcessInfo.processInfo.systemUptime
    )
    frameCoordinator.pruneProcessLatencyState(
      liveProcessIDs: Set(nextApplications.keys)
    )
    withLockedStorage {
      $0.targetFrames = $0.targetFrames.filter { nextElements[$0.key] != nil }
      $0.pendingFrameCorrections = $0.pendingFrameCorrections.filter { nextElements[$0.key] != nil }
      $0.latestObservedFrames = $0.latestObservedFrames.filter {
        freshObservationIDs.contains($0.key)
          || cachedSnapshotWindowIDs.contains($0.key)
      }
    }
    frameCoordinator.retainBorderGeometry(for: nextWindowIDs)
    let now = discoveryNow
    withLockedStorage {
      $0.initialFrameSettlementDeadlines = $0.initialFrameSettlementDeadlines.filter {
        $0.value > now
      }
      $0.lastHiddenWindowIDs = $0.lastHiddenWindowIDs.filter { nextElements[$0] != nil }
    }
    let leftMouseButtonDown = self.discoveryMeasurementAccess?.leftMouseButtonDown?() ?? leftMouseButtonIsDown()
    let mouseResizeGestureObserved = self.mouseResizeGesturePending
    let mouseFocusReleaseObserved = self.mouseFocusReleasePending
    let userInput = userInputTracker.snapshot
    let nativeFocusObservedAfterMouseRelease =
      self.mouseFocusReleasePending
      && self.nativeFocusEventGeneration
        > (self.mouseFocusReleaseEventGeneration ?? self.nativeFocusEventGeneration)
    let mouseGestureWindowID =
      mouseResizeGestureObserved
      ? mouseGestureRefreshProcessID(
        latestFocusIntent: userInput.latestFocusIntent,
        focusedWindowID: self.lastNativeFocusedWindowID,
        processIDs: processIDs
      ).flatMap { processID in
        if let focusIntent = userInput.latestFocusIntent,
          case .mouse(let windowID) = focusIntent.source,
          let windowID,
          processIDs[windowID] == processID
        {
          return windowID
        }
        return self.lastNativeFocusedWindowID.flatMap {
          processIDs[$0] == processID ? $0 : nil
        }
      }
      : nil
    let externalResizeGestureActive =
      leftMouseButtonDown || mouseResizeGestureObserved
    var externallyChangedFrames: [WindowID: Rect] = [:]
    var targetMismatches: [FrameMismatch] = []
    var deferredMismatchCount = 0
    // A commit read that cannot conclude neither confirms nor clears an observed mismatch.
    var inconclusiveObservationIDs = Set<WindowID>()
    var settledCommitLatenciesMS: [Double] = []
    var commandObservations: [(CommandPerformanceContext, WindowID, Rect, Rect, Rect)] = []
    let hiddenWindowIDs = self.lastHiddenWindowIDs
    for window in windows
    where freshObservationIDs.contains(window.id)
      && !nativeFullscreenWindowIDs.contains(window.id)
    {
      recordObservedFrame(window.frame, for: window.id)
      frameCoordinator.recordObservedBorderFrame(
        window.frame, windowID: window.id, sampledAt: snapshotStartedAt
      )
      if let read = frameCommitReads[window.id] {
        let expectation = read.expectation
        switch observeFrameCommit(read, actual: window.frame, sampledAt: snapshotStartedAt,
          now: now, externalGesture: externalResizeGestureActive) {
        case .stale:
          inconclusiveObservationIDs.insert(window.id)
          continue
        case .deferred:
          inconclusiveObservationIDs.insert(window.id)
          deferredMismatchCount += 1
          self.deferredFrameCommitMismatchCount += 1
          continue
        case .matched(let latencyMS):
          if let latencyMS {
            settledCommitLatenciesMS.append(latencyMS)
            self.observedFrameCommitCount += 1
            self.maximumObservedFrameCommitLatencyMS = max(self.maximumObservedFrameCommitLatencyMS, latencyMS)
          }
        case .mismatch:
          break
        }
        if let command = expectation.command {
          commandObservations.append((command, window.id, expectation.from, window.frame, expectation.target))
        }
      } else if self.frameCommitExpectations[window.id] != nil {
        continue
      }
      guard let target = self.targetFrames[window.id],
        !approximatelyEqual(window.frame, target),
        !(hiddenWindowIDs.contains(window.id) && parkedFrameHolds(window.frame, target: target))
      else {
        continue
      }
      guard targetIntersectsAnyMonitor(target, monitors: monitors) else {
        continue
      }
      targetMismatches.append(
        FrameMismatch(windowID: window.id, actual: window.frame, target: target)
      )
      if windowHasExternalFrameChange(
        window.id,
        pendingFrameWindowIDs: frameWindowIDs,
        matchesRecentInternalWrite: frameWindowIDs.contains(window.id)
          && frameCoordinator.frameMatchesRecentInternalWrite(
            windowID: window.id,
            actual: window.frame,
            now: now
          )
      )
        || windowIsMouseResizeGestureCandidate(
          window.id,
          mouseGestureWindowID: mouseGestureWindowID,
          mouseResizeGestureObserved: mouseResizeGestureObserved
        )
      {
        externallyChangedFrames[window.id] = window.frame
      }
    }
    // A retained window (unlisted or unreadable in AX) keeps a stale frame: WindowServer still knows where it sits.
    lazy var windowServerRecords = self.discoveryMeasurementAccess?.snapshotCGWindows.map { $0() }
      ?? onMain { _ in copyCGWindowsIfAvailable() }
    for (id, read) in frameCommitReads
    where read.expectation.verification == .requested && snapshotStartedAt >= read.expectation.deadline
      && nextRetainedWindowIDs.contains(id) && nextElements[id] != nil && !nativeFullscreenWindowIDs.contains(id)
    {
      guard let actual = frameCoordinator.borderNativeFrameReader(id)
        ?? windowServerRecords?.first(where: { UInt64($0.id) == id.rawValue && $0.isOnscreen })?.frame
      else { continue }
      let observation = observeFrameCommit(read, actual: actual, sampledAt: snapshotStartedAt,
        now: now, externalGesture: externalResizeGestureActive)
      frameCoordinator.recordTrace("frame-commit-windowserver id=\(id.rawValue) \(observation)")
    }
    finishFrameCommitReads(frameCommitReads,
      attemptedWindowIDs: discovery.attemptedFrameWindowIDs, sampledAt: snapshotStartedAt, now: now)
    if !commandObservations.isEmpty {
      let observations = commandObservations
      NavigationActor.enqueue { [weak host] in
        guard let platform = host else { return }
        for (command, windowID, from, actual, target) in observations {
          platform.recordCommandObservation(
            command, windowID: windowID, from: from,
            actual: actual, target: target, at: now
          )
        }
      }
    }
    let liveWindowIDs = Set(nextElements.keys)
    let observedMismatches = Dictionary(
      uniqueKeysWithValues: targetMismatches.map { ($0.windowID, $0.actual) }
    )
    withLockedStorage {
      $0.pendingFrameDebtWindowIDs = prunedFrameDebtWindowIDs(
        debtWindowIDs: $0.pendingFrameDebtWindowIDs,
        liveWindowIDs: liveWindowIDs,
        targetFrames: $0.targetFrames,
        observedFrames: $0.latestObservedFrames
      )
      // Clear only what this pass observed, so a gesture recorded since stays pending.
      if mouseResizeGestureObserved { $0.mouseResizeGesturePending = false }
      if mouseFocusReleaseObserved {
        $0.mouseFocusReleasePending = false
        $0.mouseFocusReleaseEventGeneration = nil
      }
      $0.pendingFrameCorrections = frameCorrectionsPreservingDebt(
        existing: $0.pendingFrameCorrections,
        observed: observedMismatches,
        debtWindowIDs: $0.pendingFrameDebtWindowIDs
      )
    }
    let maximumSettledLatencyMS = settledCommitLatenciesMS.max() ?? 0
    frameCoordinator.recordCommitObservation(
      deferred: deferredMismatchCount,
      settled: settledCommitLatenciesMS.count,
      maximumLatencyMS: maximumSettledLatencyMS
    )
    if deferredMismatchCount > 0 || !settledCommitLatenciesMS.isEmpty {
      frameCommitLogger.debug(
        "frame commit observed settled=\(settledCommitLatenciesMS.count) deferred=\(deferredMismatchCount) max_latency_ms=\(maximumSettledLatencyMS, format: .fixed(precision: 2))"
      )
    }
    let frontmostApplication: (pid_t?, String?) = userInputTracker.activeProcessID.map { ($0, nil) }
      ?? onMain { _ in
        let application = NSWorkspace.shared.frontmostApplication
        return (application?.processIdentifier, application?.bundleIdentifier)
      }
    let frontmostProcessID = currentFrontmostProcessID(
      appKitProcessID: frontmostApplication.0,
      appKitBundleID: frontmostApplication.1,
      cgWindows: borderStackingInventory(now: ProcessInfo.processInfo.systemUptime)
    )
    self.lastResolvedFrontmostProcessID = frontmostProcessID
    let activation = userInputTracker.pendingApplicationActivation(
      frontmostProcessID: frontmostProcessID
    )
    var focusedWindowID = focusedWindowID(
      in: windows,
      frontmostProcessID: frontmostProcessID,
      requiresConfirmedWindow: activation != nil
    )
    if focusedWindowID == nil, let activation {
      // AX confirmation lags genuine activation on slow apps. A fresh read
      // proving the frontmost process owns exactly one window leaves no
      // ambiguity to resolve, so admit it without waiting for AX.
      // Anything else keeps requiring AX confirmation.
      if let fallback = singleFreshWindowID(
        frontmostProcessID: frontmostProcessID,
        in: windows
      ) {
        focusedWindowID = fallback
        frameCoordinator.recordTrace(
          "native-activation-single-window pid=\(activation.processID) target=\(fallback.rawValue)"
        )
      } else if self.lastUnconfirmedActivationTimestamp != activation.timestamp {
        self.lastUnconfirmedActivationTimestamp = activation.timestamp
        frameCoordinator.recordTrace(
          "native-activation-unconfirmed pid=\(activation.processID)"
        )
      }
    }
    self.lastNativeFocusedWindowID = focusedWindowID
    self.verifiedNativeFocusedWindowID = focusedWindowID
    if let focusedWindowID,
      let processID = nextProcessIDs[focusedWindowID],
      !detectedNativeFullscreenProcessIDs.contains(processID)
    {
      withLockedStorage { $0.lastFocusedWindowByProcess[processID] = focusedWindowID }
    }
    withLockedStorage {
      $0.lastFocusedWindowByProcess = $0.lastFocusedWindowByProcess.filter {
        nextProcessIDs[$0.value] == $0.key
      }
      $0.internalFocusSuppressions = $0.internalFocusSuppressions.filter {
        $0.value.deadline >= now
      }
    }
    let focusedProcessID = focusedWindowID.flatMap { nextProcessIDs[$0] }
    let currentActivation = userInputTracker.pendingApplicationActivation(
      frontmostProcessID: frontmostProcessID
    )
    let isActivation = activation != nil
      && activation == currentActivation
      && focusedProcessID == activation?.processID
    let nativeFocusTargetMatched = nativeFocusEventMatchesTarget(
      eventPending: self.nativeFocusEventPending,
      eventProcessIDs: self.nativeFocusEventProcessIDs,
      hasUnknownEventProcess: self.nativeFocusEventHasUnknownProcess,
      focusedProcessID: focusedProcessID
    )
    let (nativeFocusChanged, nativeFocusIsApplicationActivation) = nativeFocusFlags(
      targetMatched: nativeFocusTargetMatched, isActivation: isActivation,
      activation: activation, focusedWindowID: focusedWindowID, processIDs: nextProcessIDs, userInput: userInput
    )
    if !nativeFocusEventShouldRemainPending(
      eventPending: self.nativeFocusEventPending,
      targetMatched: nativeFocusTargetMatched,
      eventAge: ProcessInfo.processInfo.systemUptime - self.nativeFocusEventTimestamp,
      sourceIsFrontmost: self.nativeFocusEventHasUnknownProcess
        || frontmostProcessID.map(self.nativeFocusEventProcessIDs.contains) == true
    ) {
      withLockedStorage {
        guard $0.nativeFocusEventGeneration == focusEventGeneration else { return }
        $0.nativeFocusEventPending = false
        $0.nativeFocusEventProcessIDs.removeAll(keepingCapacity: true)
        $0.nativeFocusEventHasUnknownProcess = false
      }
    }
    if nativeFocusChanged {
      userInputTracker.recordObservedFocus(
        windowID: focusedWindowID,
        processID: focusedProcessID ?? frontmostProcessID
      )
    }
    if tracesWindowTopology || !self.newlyDiscoveredWindowIDs.isEmpty {
      let elapsedMS =
        (ProcessInfo.processInfo.systemUptime - snapshotStartedAt) * 1_000
      frameCoordinator.recordTrace(
        "window-snapshot-complete ms=\(String(format: "%.2f", elapsedMS))"
      )
    }
    let snapshotDurationMS =
      (ProcessInfo.processInfo.systemUptime - snapshotStartedAt) * 1_000
    self.lastWindowSnapshotDurationMS = snapshotDurationMS
    self.maximumWindowSnapshotDurationMS = max(
      self.maximumWindowSnapshotDurationMS,
      snapshotDurationMS
    )
    recordDurationSample(
      snapshotDurationMS,
      in: &self.windowSnapshotDurationSamplesMS
    )
    let mouseFocusIntentWindowID: WindowID?
    let mouseFocusIntentTimestamp: TimeInterval?
    let keyboardFocusIntentTimestamp: TimeInterval?
    if let focusIntent = userInput.latestFocusIntent,
      case .mouse(let windowID) = focusIntent.source
    {
      mouseFocusIntentWindowID = windowID
      mouseFocusIntentTimestamp = focusIntent.timestamp
      keyboardFocusIntentTimestamp = nil
    } else if let focusIntent = userInput.latestFocusIntent,
      case .keyboard = focusIntent.source
    {
      mouseFocusIntentWindowID = nil
      mouseFocusIntentTimestamp = nil
      keyboardFocusIntentTimestamp = focusIntent.timestamp
    } else {
      mouseFocusIntentWindowID = nil
      mouseFocusIntentTimestamp = nil
      keyboardFocusIntentTimestamp = nil
    }
    let mousePressedOtherApplication = mousePressLandedInOtherApplication(
      pressedWindowID: mouseFocusIntentWindowID,
      pressedWindowIsManaged: mouseFocusIntentWindowID.map { elements[$0] != nil } ?? false,
      focusedProcessID: focusedWindowID.flatMap { processIDs[$0] },
      windows: currentCGWindows ?? lastCGWindowInventory ?? []
    )
    return DesktopSnapshot(
      monitors: monitors,
      windows: windows,
      nativeFullscreenWindowIDs: nativeFullscreenWindowIDs,
      activeNativeFullscreenWindowIDs: activeNativeFullscreenWindowIDs,
      focusedWindowID: focusedWindowID,
      nativeFocusChanged: nativeFocusChanged,
      nativeFocusIsApplicationActivation: nativeFocusIsApplicationActivation,
      applicationActivationTimestamp: nativeFocusIsApplicationActivation ? activation?.timestamp : nil,
      removedWindowIDs: removedWindowIDs,
      explicitlyDestroyedWindowIDs: confirmedRemovedWindowIDs,
      windowIDReplacements: windowIDReplacements,
      latestUserInputTimestamp: userInput.latestEventTimestamp,
      latestSwitchInputTimestamp: userInput.latestSwitchInput,
      userInputAfterWindowTopology: userInputOccurredAfterWindowTopology(
        topologyInputTimestamp: topologyInputTimestamp,
        latestInputTimestamp: userInput.latestSwitchInput,
        latestFocusIntent: userInput.latestFocusIntent,
        latestCloseIntentTimestamp: userInput.latestCloseIntent,
        removedWindowIDs: removedWindowIDs
      ),
      externallyChangedFrames: externallyChangedFrames,
      leftMouseButtonDown: leftMouseButtonDown,
      mouseResizeGestureObserved: mouseResizeGestureObserved,
      mouseFocusReleaseObserved: mouseFocusReleaseObserved,
      nativeFocusObservedAfterMouseRelease:
        nativeFocusObservedAfterMouseRelease,
      mouseFocusIntentWindowID: mouseFocusIntentWindowID,
      mouseFocusIntentTimestamp: mouseFocusIntentTimestamp,
      mousePressedOtherApplication: mousePressedOtherApplication,
      mousePressedDock: mousePressLandedInDock(
        pressedWindowID: mouseFocusIntentWindowID, windows: currentCGWindows ?? lastCGWindowInventory ?? []),
      keyboardFocusIntentTimestamp: keyboardFocusIntentTimestamp,
      freshFrameObservationIDs: freshObservationIDs.subtracting(inconclusiveObservationIDs),
      cachedWindowIDs: cachedSnapshotWindowIDs,
      targetMismatches: targetMismatches,
      pendingWindowIDs: self.cgWindowDiscoveryRetries.pendingWindowIDs
        .union(maskedWindowIDs.subtracting(discoveredWindowIDs))
        .subtracting(self.hiddenWindowIDs),
      hiddenWindowIDs: self.hiddenWindowIDs,
      frontmostProcessID: frontmostProcessID
    )
  }

}

/// A press on another app's window (the Dock, the menu bar) moves no managed window, so
/// the focused window must not stand in as the gesture's window: its scroll anchor and
/// its frame moved by the activation would undo the switch (issue #210).
func mousePressLandedInOtherApplication(
  pressedWindowID: WindowID?,
  pressedWindowIsManaged: Bool,
  focusedProcessID: pid_t?,
  windows: [CGWindowRecord]
) -> Bool {
  guard let pressedWindowID, !pressedWindowIsManaged, let focusedProcessID,
    let owner = windows.first(where: { UInt64($0.id) == pressedWindowID.rawValue })?.processID
  else { return false }
  return owner != focusedProcessID
}

/// A menu the Dock opens, as for Quit, sits at the menu level instead.
func mousePressLandedInDock(pressedWindowID: WindowID?, windows: [CGWindowRecord]) -> Bool {
  guard let pressedWindowID else { return false }
  return windows.contains { UInt64($0.id) == pressedWindowID.rawValue && $0.layer == CGWindowLevelForKey(.dockWindow) }
}
