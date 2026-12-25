import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

private let maximumTransientOwnerResolutionAttempts = 8

func transientOwnerResolutionRetryDelay(afterAttempt attempt: Int) -> TimeInterval {
  guard attempt >= 2 else { return 0 }
  return min(pow(2, Double(attempt - 2)), 5)
}

func transientOwnerResolutionRetryDeadline(
  afterAttempt attempt: Int,
  now: TimeInterval
) -> TimeInterval? {
  guard attempt < maximumTransientOwnerResolutionAttempts else { return nil }
  return now + transientOwnerResolutionRetryDelay(afterAttempt: attempt)
}

func transientOwnerResolutionShouldClearCachedOwner(afterAttempt attempt: Int) -> Bool {
  attempt >= maximumTransientOwnerResolutionAttempts
}

func transientOwnerResolutionIsDue(
  ownerKnown: Bool,
  attempts: Int,
  retryAfter: TimeInterval?,
  now: TimeInterval
) -> Bool {
  guard
    retryAfter != nil
      || (ownerKnown == false
        && attempts < maximumTransientOwnerResolutionAttempts)
  else { return false }
  return (retryAfter ?? 0) <= now
}

func transientOwnerWindowIDsToRevalidate(
  candidateIDs: Set<WindowID>,
  processIDs: [WindowID: pid_t],
  topologyProcessIDs: Set<pid_t>
) -> Set<WindowID> {
  candidateIDs.filter {
    processIDs[$0].map(topologyProcessIDs.contains) == true
  }
}

func transientOwnerResolutionCandidateIDs(
  windows: [Window],
  relationshipChildIDs: Set<WindowID>
) -> Set<WindowID> {
  Set(windows.compactMap { window in
    window.isModal
      || window.floatingOrigin == .automatic
      || window.forceTiling
      || relationshipChildIDs.contains(window.id)
      ? window.id
      : nil
  })
}

struct SnapshotWindowDiscoveryResult {
  let nextElements: [WindowID: AXUIElement]
  let nextProcessIDs: [WindowID: pid_t]
  let nextApplications: [pid_t: AXUIElement]
  let nextApplicationIDs: [pid_t: String]
  let applicationWindows: [pid_t: [AXUIElement]]
  let minimizedWindows: [pid_t: [AXUIElement]]
  let transientGeometryWindows: [pid_t: [AXUIElement]]
  let windows: [Window]
  let nextRetainedWindowIDs: Set<WindowID>
  let cachedSnapshotWindowIDs: Set<WindowID>
  let previouslyManagedApplicationWindows: [pid_t: [AXUIElement]]
  let windowIDReplacements: [WindowID: WindowID]
  let ignoredWindowCandidates: [pid_t: [IgnoredWindowCandidate]]
  let ignoredWindowReasonsByID: [WindowID: String]
  let ignoredProcessReasonsByProcess: [pid_t: String]
  let minimizedWindowIDs: Set<WindowID>
  let unresolvedOutcomesByProcess: [pid_t: Set<String>]
  let refreshedProcessIDs: Set<pid_t>
  let attemptedFrameWindowIDs: Set<WindowID>

  func unresolvedOutcome(for processID: pid_t) -> String {
    let observations = unresolvedOutcomesByProcess[processID, default: []].sorted()
    guard !observations.isEmpty else { return "AX-no-window-match" }
    return "AX-no-window-match;process-observations=" + observations.joined(separator: "|")
  }
}

extension SnapshotEngine {
  func discoverSnapshotWindows(
    monitors: [MonitorSnapshot],
    config: Config,
    incrementalProcessIDs: Set<pid_t>?,
    forceWindowListRefresh: Bool,
    forceWindowListRefreshProcessIDs: Set<pid_t> = [],
    forceApplicationInventoryRefresh: Bool,
    capturedTopologyRequiresFullSnapshot: Bool,
    topologyProcessIDs: Set<pid_t>,
    createdElements: [pid_t: [AXUIElement]],
    preparedWindowAttributes: [WindowID: AXWindowAttributes],
    preparedTransientOwnerWindowIDs: [WindowID: WindowID],
    preparedApplicationWindows: [pid_t: PreparedAXApplicationWindows],
    explicitlyDestroyedWindowIDs: Set<WindowID>,
    frameRefreshWindowIDs: Set<WindowID>? = nil,
    shouldReadProcess: (pid_t) -> Bool = { _ in true },
    publicCGWindows: () -> [CGWindowRecord]?
  ) -> SnapshotWindowDiscoveryResult {
      let previousElements = elements
      let previousProcessIDs = processIDs
      let previousApplications = applications
      let previousApplicationIDs = self.applicationIDsByProcess
      var previouslyManagedApplicationWindows: [pid_t: [AXUIElement]] = [:]
      var previousWindowIDsByProcessAndElementHash: [pid_t: [UInt: [WindowID]]] = [:]
      for (windowID, element) in previousElements {
        guard let processID = previousProcessIDs[windowID] else { continue }
        previouslyManagedApplicationWindows[processID, default: []].append(element)
        previousWindowIDsByProcessAndElementHash[processID, default: [:]][
          CFHash(element), default: []
        ].append(windowID)
      }
      // Back on screen as fullscreen ends, before their app lists them again: one too busy to answer
      // still has the empty list read during fullscreen, which does not mean they closed.
      let returningWindows = self.fullscreenHiddenWindows.filter { window in
        publicCGWindows()?.contains { UInt64($0.id) == window.id.rawValue && $0.isOnscreen } == true
      }
      let previousWindows = self.lastSnapshotWindows + returningWindows
      let previousWindowsByProcess = Dictionary(
        grouping: previousWindows,
        by: \.processID
      )
      let previousWindowsByID = Dictionary(
        previousWindows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
      )
      var nextElements: [WindowID: AXUIElement] = [:]
      var nextProcessIDs: [WindowID: pid_t] = [:]
      var nextApplications: [pid_t: AXUIElement] = [:]
      var nextApplicationIDs: [pid_t: String] = [:]
      var applicationWindows: [pid_t: [AXUIElement]] = [:]
      var minimizedWindows = self.minimizedWindowElementsByProcess
      var transientGeometryWindows = self.transientGeometryWindowElementsByProcess
      var windows: [Window] = []
      var ignoredWindowCandidates: [pid_t: [IgnoredWindowCandidate]] = [:]
      var ignoredWindowReasonsByID: [WindowID: String] = [:]
      var ignoredProcessReasonsByProcess: [pid_t: String] = [:]
      var unresolvedOutcomesByProcess: [pid_t: Set<String>] = [:]
      var refreshedProcessIDs = Set<pid_t>()
      var attemptedFrameWindowIDs = Set<WindowID>()
      var nextNativeTabHiddenMembers: [WindowID: Set<WindowID>] = [:]
      var tabbedWindowIDs = Set<WindowID>()
      var nextRetainedWindowIDs = Set<WindowID>()
      // An app can drop a minimized window from its Accessibility list.
      var unlistedMinimizedWindowIDs = Set<WindowID>()
      var windowIDReplacements: [WindowID: WindowID] = [:]
      var cachedSnapshotWindowIDs = Set<WindowID>()
  
      var deferredReadProcessIDs = Set<pid_t>()
      // Reported quit: dropped as an inventory reread would, without rereading every app.
      let terminatedProcessIDs = withLockedStorage { $0.terminatedProcessIDs }
      let ownProcessID = ProcessInfo.processInfo.processIdentifier
      // Defi is regular only while its Settings window is open; that window is tiled.
      let readsOwnProcess = NSRunningApplication.current.activationPolicy == .regular
      func reuseCachedProcess(_ processID: pid_t) -> Bool {
        // Once Settings closes, Defi drops out of the cache so its next opening reads afresh.
        guard processID != ownProcessID || readsOwnProcess,
          !terminatedProcessIDs.contains(processID),
          let cachedApplication = previousApplications[processID] else { return false }
        let cachedWindows = previousWindowsByProcess[processID] ?? []
        let cachedElements = cachedWindows.compactMap { window in
          previousElements[window.id].map { (window.id, $0) }
        }
        let cachedApplicationWindows = self.lastApplicationWindowElements[processID]
        guard cachedElements.count == cachedWindows.count,
          cachedApplicationWindows != nil || cachedWindows.isEmpty,
          explicitlyDestroyedWindowIDs.isDisjoint(with: cachedWindows.map(\.id))
        else { return false }
        nextApplications[processID] = cachedApplication
        if let appID = previousApplicationIDs[processID] {
          nextApplicationIDs[processID] = appID
        }
        applicationWindows[processID] = cachedApplicationWindows
        windows.append(contentsOf: cachedWindows)
        nextRetainedWindowIDs.formUnion(retainedWindowIDsForCachedWindows(
          cachedWindows, previousRetainedWindowIDs: self.retainedWindowIDs.union(returningWindows.map(\.id))
        ))
        cachedSnapshotWindowIDs.formUnion(cachedWindows.lazy.map(\.id))
        for (windowID, element) in cachedElements {
          nextElements[windowID] = element
          nextProcessIDs[windowID] = processID
          nextNativeTabHiddenMembers[windowID] = self.nativeTabHiddenMembersByWindowID[windowID]
        }
        return true
      }
      let refreshesApplicationInventory = applicationInventoryRefreshIsRequired(
        hasCompletedSnapshot: self.hasCompletedWindowSnapshot,
        topologyRequiresFullSnapshot: capturedTopologyRequiresFullSnapshot,
        forced: forceApplicationInventoryRefresh
          || (readsOwnProcess && previousApplications[ownProcessID] == nil)
      )
      var processIDsToRefresh = incrementalProcessIDs
      // An inventory refresh reads every running app below. Serving one from
      // cache first would append its windows a second time.
      if var requestedProcessIDs = processIDsToRefresh, !refreshesApplicationInventory {
        for processID in previousApplications.keys where !requestedProcessIDs.contains(processID) {
          if !reuseCachedProcess(processID) {
            requestedProcessIDs.insert(processID)
          }
        }
        processIDsToRefresh = requestedProcessIDs
      }

      let observedCGWindows = publicCGWindows() ?? []
      let inventoryStartedAt = ProcessInfo.processInfo.systemUptime
      let workspaceApplications: [(processID: pid_t, application: NSRunningApplication?)] =
        !refreshesApplicationInventory ? []
        : self.discoveryMeasurementAccess?.runningProcessIDs?().map { ($0, nil) }
          ?? NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }
      var fallbackApplicationIDs: [pid_t: String] = [:]
      if refreshesApplicationInventory {
        self.applicationInventorySnapshotCount += 1
      }
      let baseApplications: [(processID: pid_t, application: NSRunningApplication?)]
      if refreshesApplicationInventory {
        baseApplications = workspaceApplications
      } else if let processIDsToRefresh {
        baseApplications = processIDsToRefresh.sorted().map {
          ($0, previousApplications[$0] == nil
            ? NSRunningApplication(processIdentifier: $0)
            : nil)
        }
      } else {
        baseApplications = previousApplications.keys.sorted().map { ($0, nil) }
      }
      let knownProcessIDs = refreshesApplicationInventory
        ? Set(workspaceApplications.map(\.processID))
        : Set(previousApplications.keys)
      let missingProcessIDs = missingApplicationProcessIDs(
        cgWindows: observedCGWindows,
        knownProcessIDs: knownProcessIDs,
        previouslyManagedProcessIDs: Set(previouslyManagedApplicationWindows.keys)
      )
      for processID in missingProcessIDs
      where refreshesApplicationInventory || (processIDsToRefresh?.contains(processID) ?? true) {
        let facts = applicationFacts(processID, workspaceApplications.first(where: {
          $0.processID == processID
        })?.application, refresh: forceApplicationInventoryRefresh)
        let bundleID = facts == nil ? appBundleIdentifier(processID: processID) : nil
        guard missingApplicationFallbackIsEligible(
          isTerminated: facts?.terminated ?? false,
          isRegularApplication: facts?.regular,
          hasValidatedBundle: bundleID != nil
        ) else {
          ignoredProcessReasonsByProcess[processID] = facts == nil
            ? "application-identity-unverified"
            : facts?.terminated == true
              ? "terminated-application" : "non-regular-application"
          continue
        }
        let ownerName = observedCGWindows.first(where: {
          $0.processID == processID && $0.layer == 0
        })?.ownerName
        fallbackApplicationIDs[processID] = fallbackApplicationIdentity(
          bundleIdentifier: bundleID ?? facts?.bundleIdentifier,
          ownerName: facts?.localizedName ?? ownerName,
          processID: processID
        )
      }
      if refreshesApplicationInventory {
        recordDurationSample(
          (ProcessInfo.processInfo.systemUptime - inventoryStartedAt) * 1_000,
          in: &self.applicationInventoryDurationSamplesMS
        )
      }
      let baseProcessIDs = Set(baseApplications.map(\.processID))
      let runningApplications = baseApplications + fallbackApplicationIDs.keys
        .filter { !baseProcessIDs.contains($0) }.sorted().map { ($0, nil) }
      let readProcessIDs = Set(runningApplications.filter { candidate in
        guard candidate.processID > 0, candidate.processID != ownProcessID || readsOwnProcess else { return false }
        let facts = applicationFacts(candidate.processID, candidate.application, refresh: forceApplicationInventoryRefresh)
        if candidate.application != nil {
          return facts.map { !$0.terminated && $0.regular && !$0.hidden } ?? false
        }
        if facts?.hidden == true { return false }
        return previousApplicationIDs[candidate.processID] != nil || fallbackApplicationIDs[candidate.processID] != nil
      }.map(\.processID)).intersection(previousApplications.keys)
      let listReadProcessIDs = readProcessIDs.filter { processID in
        discoveryWindowListReadIsRequired(
          hasCachedWindows: self.lastApplicationWindowElements[processID] != nil,
          refreshesAllWindowLists: refreshesApplicationInventory || capturedTopologyRequiresFullSnapshot
            || forceWindowListRefresh || forceWindowListRefreshProcessIDs.contains(processID),
          topologyProcessWasInvalidated: topologyProcessIDs.contains(processID)
            || self.retainedWindowIDs.contains { previousProcessIDs[$0] == processID },
          hasCreatedElements: createdElements[processID]?.isEmpty == false,
          forceWindowListRefresh: forceWindowListRefresh,
          forceProcessWindowListRefresh: forceWindowListRefreshProcessIDs.contains(processID),
          refreshesApplicationInventory: refreshesApplicationInventory
        )
      }
      let windowListRefreshProcessIDs = readProcessIDs.filter { processID in
        applicationWindowListRefreshIsRequired(hasCachedWindows: self.lastApplicationWindowElements[processID] != nil,
          refreshesAllWindowLists: refreshesApplicationInventory || capturedTopologyRequiresFullSnapshot
            || forceWindowListRefresh || forceWindowListRefreshProcessIDs.contains(processID),
          topologyProcessWasInvalidated: topologyProcessIDs.contains(processID)
            || self.retainedWindowIDs.contains { previousProcessIDs[$0] == processID })
      }
      let preparedIncremental = readProcessIDs.count > 1
        && preparedWindowAttributes.isEmpty && preparedApplicationWindows.isEmpty
        ? prepareIncrementalDiscoveryReads(processIDs: readProcessIDs, listProcessIDs: listReadProcessIDs,
            windowListRefreshProcessIDs: windowListRefreshProcessIDs,
            existingWindowIDsByProcessAndElementHash: previousWindowIDsByProcessAndElementHash,
            frameRefreshWindowIDs: frameRefreshWindowIDs, explicitlyDestroyedWindowIDs: explicitlyDestroyedWindowIDs,
            shouldReadProcess: shouldReadProcess)
        : nil
      let preparedWindowAttributes = preparedWindowAttributes.merging(preparedIncremental?.attributes ?? [:]) { supplied, _ in supplied }
      let preparedApplicationWindows = preparedApplicationWindows.merging(preparedIncremental?.applications ?? [:]) { supplied, _ in supplied }
      for runningApplication in runningApplications {
        let processID = runningApplication.processID
        guard processID > 0, processID != ownProcessID || readsOwnProcess else { continue }
        if runningApplication.application == nil, terminatedProcessIDs.contains(processID) { continue }
        if preparedIncremental?.deferredProcessIDs.contains(processID) == true || !shouldReadProcess(processID),
          reuseCachedProcess(processID)
        {
          deferredReadProcessIDs.insert(processID)
          continue
        }
        minimizedWindows[processID] = []
        transientGeometryWindows[processID] = []
        let appID: String
        // The filter above just read them; an event since then has dropped them.
        let facts = applicationFacts(processID, runningApplication.application, refresh: false)
        if runningApplication.application != nil {
          guard let facts, !facts.terminated, facts.regular else {
            ignoredProcessReasonsByProcess[processID] = "non-regular-application"
            continue
          }
          appID =
            facts.bundleIdentifier
            ?? facts.localizedName
            ?? "pid-\(processID)"
        } else if let fallbackAppID = fallbackApplicationIDs[processID] {
          appID = fallbackAppID
        } else if let cachedAppID = previousApplicationIDs[processID] {
          appID = cachedAppID
        } else {
          continue
        }
        let appElement = previousApplications[processID]
          ?? AXUIElementCreateApplication(processID)
        nextApplications[processID] = appElement
        nextApplicationIDs[processID] = appID
        if facts?.hidden == true {
          ignoredProcessReasonsByProcess[processID] = applicationHiddenReason
          refreshedProcessIDs.insert(processID)
          applicationWindows[processID] = []
          self.unmatchedWindowElementsByProcess[processID] = nil
          self.unmatchedWindowRetryAttemptsByProcess[processID] = nil
          self.windowListReadRetryAttemptsByProcess[processID] = nil
          self.processWindowRetryDeadlines[processID] = nil
          for windowID in (previousWindowsByProcess[processID] ?? []).map(\.id) {
            self.retainedWindowDeadlines[windowID] = nil
          }
          continue
        }
        if self.enhancedUIByProcess[processID] == nil {
          let observedEnhancedUI = AXMessagingTimeoutAccess.shared
            .withTimeout(
              accessibilityReadTimeoutSeconds,
              elements: [appElement]
            ) {
              copyAttribute(appElement, name: "AXEnhancedUserInterface", processID: processID).value as? Bool
            }
          self.enhancedUIByProcess[processID] = observedEnhancedUI
        }
        let retryNow = discoveryNow
        if self.unmatchedWindowElementsByProcess[processID]?.isEmpty == false {
          if unmatchedWindowRetryIsPending(attempts: self.unmatchedWindowRetryAttemptsByProcess[processID] ?? 0),
            self.processWindowRetryDeadlines[processID].map({ $0 <= retryNow + 0.000001 }) == true
          {
            consumeUnmatchedWindowRetries(processIDs: [processID])
          } else if forceWindowListRefresh && !unmatchedWindowRetryIsPending(
            attempts: self.unmatchedWindowRetryAttemptsByProcess[processID] ?? 0
          ) {
            self.unmatchedWindowElementsByProcess[processID] = nil
          }
        }
        let cachedApplicationWindows = self.lastApplicationWindowElements[processID]
        let readsWindowList = discoveryWindowListReadIsRequired(
          hasCachedWindows: cachedApplicationWindows != nil,
          refreshesAllWindowLists: refreshesApplicationInventory || capturedTopologyRequiresFullSnapshot
            || forceWindowListRefresh || forceWindowListRefreshProcessIDs.contains(processID),
          topologyProcessWasInvalidated: topologyProcessIDs.contains(processID)
            || self.retainedWindowIDs.contains { previousProcessIDs[$0] == processID },
          hasCreatedElements: createdElements[processID]?.isEmpty == false,
          forceWindowListRefresh: forceWindowListRefresh,
          forceProcessWindowListRefresh: forceWindowListRefreshProcessIDs.contains(processID),
          refreshesApplicationInventory: refreshesApplicationInventory
        )
        let refreshesWindowList = applicationWindowListRefreshIsRequired(
          hasCachedWindows: cachedApplicationWindows != nil,
          refreshesAllWindowLists: refreshesApplicationInventory || capturedTopologyRequiresFullSnapshot
            || forceWindowListRefresh || forceWindowListRefreshProcessIDs.contains(processID),
          topologyProcessWasInvalidated: topologyProcessIDs.contains(processID)
            || self.retainedWindowIDs.contains { previousProcessIDs[$0] == processID }
        )
        let preparedReadIsCurrent = preparedIncremental?.isCurrent(self, processID: processID) ?? true
        var appWindows: [AXUIElement]?
        let created = createdElements[processID] ?? []
        if readsWindowList {
          refreshedProcessIDs.insert(processID)
          self.applicationWindowListReadCount += 1
          let windowListStartedAt = ProcessInfo.processInfo.systemUptime
          let preparedWindows = preparedReadIsCurrent ? preparedApplicationWindows[processID] : nil
          let copiedWindows: [AXUIElement]? = preparedWindows != nil ? preparedWindows!.elements
            : self.unresponsiveProcessIDs.contains(processID) ? nil
            : AXMessagingTimeoutAccess.shared.withTimeout(
              accessibilityReadTimeoutSeconds,
              elements: [appElement]
            ) {
              applicationWindowsAfterPreparingTopologyObservation(
                prepareObservation: {
                  let preparedAppElement = AssumedThreadSafe(appElement)
onMain { $0.eventMonitor?.prepareForWindowDiscovery(
                    processID: processID,
                    application: preparedAppElement.value
                  ) }
                },
                copyWindows: {
                  readDiscoveryApplicationWindows(appElement, processID: processID)
                }
              )
            }
          recordDurationSample(
            preparedWindows?.durationMS
              ?? (ProcessInfo.processInfo.systemUptime - windowListStartedAt) * 1_000,
            in: &self.applicationWindowListDurationSamplesMS
          )
          recordWindowListRetryResult(processID: processID, succeeded: copiedWindows != nil, now: discoveryNow)
          if copiedWindows == nil {
            // A session transition can invalidate an existing AX connection.
            // Renew it for the already scheduled retry, without an extra read.
            nextApplications[processID] = AXUIElementCreateApplication(processID)
          }
          appWindows = copiedWindows ?? cachedApplicationWindows
        } else {
          appWindows = cachedApplicationWindows
        }
        if !created.isEmpty {
          appWindows = windowCandidatesIncludingCreatedElements(appWindows ?? [], created: created)
        }
        if processID == ownProcessID {
          // Defi's overlays and panels stay unmanaged.
          appWindows = appWindows.map { windows in
            AXMessagingTimeoutAccess.shared.withTimeout(accessibilityReadTimeoutSeconds, elements: windows) {
              windows.filter(isDefiSettingsWindow)
            }
          }
        }
        if appWindows == nil {
          unresolvedOutcomesByProcess[processID] = ["AX-window-list-unavailable"]
        } else if appWindows?.isEmpty == true {
          unresolvedOutcomesByProcess[processID] = ["AX-window-list-empty"]
        }
        if let appWindows {
          applicationWindows[processID] = appWindows
        }
        var usedCGWindowIDs = Set<CGWindowID>()
        var unresolvedWindowIDs = Set<WindowID>()
        var ignoredPreviousWindowIDs = Set(
          explicitlyDestroyedWindowIDs.filter {
            previousProcessIDs[$0] == processID
          }
        )
  
        let orderedWindowCandidates = (appWindows ?? []).enumerated().map {
          index, element in
          let previousWindowID = previousWindowIDsByProcessAndElementHash[processID]?[
            CFHash(element)
          ]?.first { CFEqual(previousElements[$0], element) }
          return (
            index: index,
            element: element,
            previousWindowID: previousWindowID
          )
        }.sorted { lhs, rhs in
          windowDiscoveryCandidateComesFirst(
            lhsPreviousWindowID: lhs.previousWindowID,
            lhsIndex: lhs.index,
            rhsPreviousWindowID: rhs.previousWindowID,
            rhsIndex: rhs.index
          )
        }
        for candidate in orderedWindowCandidates {
          let element = candidate.element
          let previousWindowID = candidate.previousWindowID
          if previousWindowID.map(explicitlyDestroyedWindowIDs.contains) == true {
            continue
          }
          // A targeted frame observation cannot make a sibling's cached
          // geometry fresh. Topology and watchdog passes still read the process.
          if !discoveryWindowAttributeReadIsRequired(refreshesWindowList: refreshesWindowList,
            frameRefreshWindowIDs: frameRefreshWindowIDs, previousWindowID: previousWindowID,
            hasCachedWindow: previousWindowID.map { previousWindowsByID[$0] != nil } ?? false),
            let previousWindowID, let cached = previousWindowsByID[previousWindowID],
            let nativeID = CGWindowID(exactly: previousWindowID.rawValue), usedCGWindowIDs.insert(nativeID).inserted
          {
            windows.append(cached)
            nextElements[previousWindowID] = element
            nextProcessIDs[previousWindowID] = processID
            nextNativeTabHiddenMembers[previousWindowID] = self.nativeTabHiddenMembersByWindowID[previousWindowID]
            cachedSnapshotWindowIDs.insert(previousWindowID)
            continue
          }
          if previousWindowID == nil,
            self.unmatchedWindowElementsByProcess[processID]?.contains(where: { CFEqual($0, element) }) == true
          {
            continue
          }
          if let previousWindowID { attemptedFrameWindowIDs.insert(previousWindowID) }
          let discovery = AXMessagingTimeoutAccess.shared.withTimeout(
            accessibilityReadTimeoutSeconds,
            elements: [element]
          ) {
            makeWindow(
              element: element,
              processID: processID,
              appID: appID,
              config: config,
              publicCGWindows: publicCGWindows,
              monitors: monitors,
              preferredWindowID: previousWindowID,
              excluding: usedCGWindowIDs,
              preparedAttributes: (preparedIncremental?.isCurrent(self, processID: processID) ?? true) ? previousWindowID.flatMap {
                preparedWindowAttributes[$0]
              } : nil
            )
          }
          let candidate: Window
          let cgWindowID: CGWindowID
          let decision: RuleDecision
          switch discovery {
          case .unavailable:
            unresolvedOutcomesByProcess[processID, default: []].insert("AX-window-attributes-unavailable")
            if let previousWindowID {
              unresolvedWindowIDs.insert(previousWindowID)
            } else {
              cacheWindowElementForShortRetry(
                element,
                processID: processID,
                elementsByProcess: &self.unmatchedWindowElementsByProcess,
                attemptsByProcess: &self.unmatchedWindowRetryAttemptsByProcess
              )
            }
            continue
          case .ignored(let reason, let title):
            ignoredWindowCandidates[processID, default: []].append(
              IgnoredWindowCandidate(title: title, reason: reason)
            )
            if reason == "AX-minimized" {
              minimizedWindows[processID, default: []].append(element)
            } else {
              transientGeometryWindows[processID, default: []].append(element)
            }
            if let previousWindowID {
              ignoredPreviousWindowIDs.insert(previousWindowID)
              ignoredWindowReasonsByID[previousWindowID] = reason
            }
            continue
          case .transientGeometry:
            unresolvedOutcomesByProcess[processID, default: []].insert("AX-frame-unavailable")
            transientGeometryWindows[processID, default: []].append(element)
            continue
          case .unmatched:
            unresolvedOutcomesByProcess[processID, default: []].insert("AX-candidate-unmatched")
            if let previousWindowID {
              unresolvedWindowIDs.insert(previousWindowID)
            } else {
              cacheWindowElementForShortRetry(
                element,
                processID: processID,
                elementsByProcess: &self.unmatchedWindowElementsByProcess,
                attemptsByProcess: &self.unmatchedWindowRetryAttemptsByProcess
              )
            }
            continue
          case .discovered(let discovered, let discoveredCGWindowID, let ruleDecision):
            candidate = discovered
            cgWindowID = discoveredCGWindowID
            decision = ruleDecision
          }
          let previousDisposition = previousWindowID.map {
            self.floatingWindowIDs.contains($0) ? WindowDisposition.floating : .tiled
          }
          let classification = AXMessagingTimeoutAccess.shared.withTimeout(
            accessibilityReadTimeoutSeconds,
            elements: [element]
          ) {
            windowDisposition(
              candidate,
              element: element,
              rule: decision.window,
              previousDisposition: previousDisposition,
              // A known window keeps its close button and resizability; modal state is re-read.
              reuseCachedCapabilities: !refreshesWindowList || previousWindowID != nil,
              preparedModalState: (preparedIncremental?.isCurrent(self, processID: processID) ?? true) ? previousWindowID.flatMap {
                preparedWindowAttributes[$0]?.modal
              } : nil
            )
          }
          let disposition = classification.disposition
          switch disposition {
          case .unavailable:
            unresolvedOutcomesByProcess[processID, default: []].insert("AX-management-metadata-unavailable")
            if let previousWindowID {
              unresolvedWindowIDs.insert(previousWindowID)
            } else {
              cacheWindowElementForShortRetry(
                element,
                processID: processID,
                elementsByProcess: &self.unmatchedWindowElementsByProcess,
                attemptsByProcess: &self.unmatchedWindowRetryAttemptsByProcess
              )
            }
            continue
          case .ignored:
            ignoredWindowReasonsByID[candidate.id] = classification.reason
            if let previousWindowID {
              ignoredPreviousWindowIDs.insert(previousWindowID)
            }
            continue
          case .tiled, .floating:
            break
          }
          guard usedCGWindowIDs.insert(cgWindowID).inserted else {
            continue
          }
          var tracked = candidate
          tracked.floating = disposition == .floating
          tracked.forceTiling = decision.forceTiling
          tracked.floatingOrigin = floatingOrigin(
            for: disposition,
            configuredFloating: decision.floating
          )
          if previousWindowID == nil {
            let hasTabs = AXMessagingTimeoutAccess.shared.withTimeout(
              accessibilityReadTimeoutSeconds,
              elements: [element]
            ) {
              self.nativeWindowHasTabs(in: element, processID: processID, windowFrame: tracked.frame)
            }
            if hasTabs == true { tabbedWindowIDs.insert(tracked.id) }
          }
          windows.append(tracked)
          nextElements[tracked.id] = element
          nextProcessIDs[tracked.id] = processID
          nextNativeTabHiddenMembers[tracked.id] = self.nativeTabHiddenMembersByWindowID[tracked.id]
        }

        let previousWindows = previousWindowsByProcess[processID] ?? []
        let discoveredWindowIDs = Set(nextElements.keys)
        let needsCachedWindowValidation = previousWindows.contains {
          !discoveredWindowIDs.contains($0.id)
            && !ignoredPreviousWindowIDs.contains($0.id)
        }
        let cachedWindowState: ((WindowID) -> (error: AXError, minimized: Bool?))?
        if appWindows == nil {
          cachedWindowState = nil
        } else {
          cachedWindowState = { windowID in
            guard let element = previousElements[windowID] else { return (.invalidUIElement, nil) }
            let state = self.readUnlessUnresponsive(processID) {
              if let read = self.discoveryMeasurementAccess?.cachedWindowState {
                let state = read(element)
                return (state.error, state.minimized)
              }
              return AXMessagingTimeoutAccess.shared.withTimeout(
                accessibilityReadTimeoutSeconds,
                elements: [element]
              ) {
                var minimized: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(
                  element, kAXMinimizedAttribute as CFString, &minimized
                )
                return (error, minimized as? Bool)
              }
            }
            return (state.error, state.value)
          }
        }
        let retentionCGWindows = needsCachedWindowValidation ? publicCGWindows() : []
        let retainableWindowIDs = cachedWindowIDsToRetain(
          processID: processID,
          previousWindows: previousWindows,
          discoveredWindowIDs: discoveredWindowIDs,
          ignoredWindowIDs: ignoredPreviousWindowIDs,
          unresolvedWindowIDs: unresolvedWindowIDs,
          cgWindows: retentionCGWindows,
          previousElements: previousElements,
          discoveredElements: nextElements,
          cachedWindowState: cachedWindowState.map { read in
            { windowID in
              let state = read(windowID)
              if state.minimized == true { unlistedMinimizedWindowIDs.insert(windowID) }
              return state
            }
          }
        )
        let confirmedWindowIDs = retentionConfirmedWindowIDs(
          processID: processID,
          records: retentionCGWindows ?? [],
          listedInInventory: appWindows.map { appWindows in
            { windowID in
              previousElements[windowID].map { previous in
                appWindows.contains(where: { CFEqual($0, previous) })
              } ?? false
            }
          },
          processShowsNativeFullscreen: self.nativeFullscreenProcessIDsByWindowID.values.contains(processID)
        )
        let retention = retainedWindowIDsWithinGracePeriod(
          retainableWindowIDs,
          // WindowServer can retain closed, ordered-out surfaces. A successful AX
          // inventory omitting a hidden window must eventually retire its column.
          // Keep visible windows and failed AX inventories recoverable after wake.
          previousDeadlines: self.retainedWindowDeadlines.filter {
            !confirmedWindowIDs.contains($0.key)
          },
          now: discoveryNow,
          // Counted from the next read, however far the app has backed off.
          gracePeriod: 0.75 + unresponsiveRetryDelay(processID)
        )
        let processRetainedWindowIDs = retention.windowIDs
        for windowID in previousWindows.map(\.id) {
          self.retainedWindowDeadlines[windowID] = retention.deadlines[windowID]
        }
        nextRetainedWindowIDs.formUnion(processRetainedWindowIDs)
        recordProcessWindowRetryRead(processID: processID, now: discoveryNow, retained: processRetainedWindowIDs)
        if !processRetainedWindowIDs.isEmpty {
          let retainedIDs = processRetainedWindowIDs.sorted {
            $0.rawValue < $1.rawValue
          }.map { String($0.rawValue) }.joined(separator: ",")
          frameCoordinator.recordTrace(
            "window-cache-retained pid=\(processID) windows=[\(retainedIDs)]"
          )
        }
        for previousWindow in previousWindows
        where processRetainedWindowIDs.contains(previousWindow.id) {
          guard let previousElement = previousElements[previousWindow.id] else {
            continue
          }
          windows.append(
            retainedWindowWithLiveFrame(
              previousWindow,
              processID: processID,
              cgWindows: retentionCGWindows,
              monitors: monitors
            )
          )
          nextElements[previousWindow.id] = previousElement
          nextProcessIDs[previousWindow.id] = processID
          nextNativeTabHiddenMembers[previousWindow.id] =
            self.nativeTabHiddenMembersByWindowID[previousWindow.id]
          if applicationWindows[processID]?.contains(where: {
            CFEqual($0, previousElement)
          }) != true {
            applicationWindows[processID, default: []].append(previousElement)
          }
        }

        // Without WindowServer records nothing departs; known groups carry over unchanged.
        guard let records = publicCGWindows() else { continue }
        let surfaces = Dictionary(
          records.filter { $0.processID == processID }.map {
            (WindowID(rawValue: UInt64($0.id)), NativeTabSurface(frame: $0.frame, isOnscreen: $0.isOnscreen))
          },
          uniquingKeysWith: { first, _ in first }
        )
        let processWindows = windows.filter { $0.processID == processID }
        let listedFrames = Dictionary(
          processWindows.filter { !processRetainedWindowIDs.contains($0.id) }.map { ($0.id, $0.frame) },
          uniquingKeysWith: { first, _ in first }
        )
        let previousTabGroups = self.nativeTabHiddenMembersByWindowID.filter { previousProcessIDs[$0.key] == processID }
        let tabTransition = nativeTabTransition(
          previousFrames: Dictionary(
            // A destroyed visible tab still hands its slot to the revealed one; a minimized window does not.
            previousWindows.filter { ignoredWindowReasonsByID[$0.id] == nil }.map { ($0.id, $0.frame) },
            uniquingKeysWith: { first, _ in first }
          ),
          listedFrames: listedFrames,
          tabbedIDs: tabbedWindowIDs,
          hiddenMembersByVisibleID: previousTabGroups,
          surfaces: surfaces,
          retainedIDs: processRetainedWindowIDs
        )
        let hiddenTabWindowIDs = tabTransition.hiddenWindowIDs
          .union(tabTransition.replacements.keys)
        windows.removeAll { hiddenTabWindowIDs.contains($0.id) }
        for windowID in hiddenTabWindowIDs {
          nextElements[windowID] = nil
          nextProcessIDs[windowID] = nil
        }
        for window in processWindows {
          nextNativeTabHiddenMembers[window.id] = tabTransition.hiddenMembersByVisibleID[window.id]
        }
        windowIDReplacements.merge(tabTransition.replacements) { _, latest in latest }
        // Accessibility and WindowServer report a tab change at different times, and both
        // can still show the old tab when its event arrives: reread briefly.
        self.nativeTabSettleDeadlines[processID] = nativeTabSettleDeadline(
          previous: self.nativeTabSettleDeadlines[processID],
          hasGroups: !tabTransition.hiddenMembersByVisibleID.isEmpty,
          observedEvent: topologyProcessIDs.contains(processID),
          settling: nativeTabGroupsAreSettling(
            tabTransition.hiddenMembersByVisibleID,
            listedFrames: listedFrames,
            surfaces: surfaces
          ),
          now: discoveryNow
        )
        if let deadline = self.nativeTabSettleDeadlines[processID], deadline > discoveryNow {
          recordProcessWindowRetryRead(
            processID: processID, now: discoveryNow, retained: tabTransition.hiddenWindowIDs
          )
          // A closed visible tab keeps its slot until Accessibility lists the revealed one.
          for previousWindow in previousWindows
          where nextElements[previousWindow.id] == nil
            && tabTransition.hiddenMembersByVisibleID[previousWindow.id] != nil
          {
            guard let previousElement = previousElements[previousWindow.id] else { continue }
            windows.append(previousWindow)
            nextElements[previousWindow.id] = previousElement
            nextProcessIDs[previousWindow.id] = processID
            nextNativeTabHiddenMembers[previousWindow.id] =
              tabTransition.hiddenMembersByVisibleID[previousWindow.id]
          }
        }
        if !tabTransition.replacements.isEmpty || tabTransition.hiddenMembersByVisibleID != previousTabGroups {
          let groups = tabTransition.hiddenMembersByVisibleID.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.key.rawValue):\($0.value.map(\.rawValue).sorted())" }.joined(separator: ",")
          let replaced = tabTransition.replacements.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.key.rawValue)->\($0.value.rawValue)" }.joined(separator: ",")
          frameCoordinator.recordTrace("native-tabs pid=\(processID) replaced=[\(replaced)] hidden=[\(groups)]")
        }
      }
    resolveTransientOwners(
      windows: &windows,
      elements: nextElements,
      processIDs: nextProcessIDs,
      preparedOwnerWindowIDs: preparedTransientOwnerWindowIDs,
      deferredProcessIDs: deferredReadProcessIDs,
      topologyProcessIDs:
        capturedTopologyRequiresFullSnapshot
        ? Set(nextProcessIDs.values)
        : topologyProcessIDs
    )
    self.nativeTabHiddenMembersByWindowID = nextNativeTabHiddenMembers.filter {
      nextElements[$0.key] != nil
    }
    self.nativeTabSettleDeadlines = self.nativeTabSettleDeadlines.filter { nextApplications[$0.key] != nil }
    let titleMatchedIgnoredReasons = uniquelyMatchedCGWindowReasons(
      records: publicCGWindows() ?? [], candidatesByProcess: ignoredWindowCandidates
    )
    var allIgnoredReasons = titleMatchedIgnoredReasons
    allIgnoredReasons.merge(ignoredWindowReasonsByID) { _, exact in exact }
    return SnapshotWindowDiscoveryResult(
      nextElements: nextElements,
      nextProcessIDs: nextProcessIDs,
      nextApplications: nextApplications,
      nextApplicationIDs: nextApplicationIDs,
      applicationWindows: applicationWindows,
      minimizedWindows: minimizedWindows,
      transientGeometryWindows: transientGeometryWindows,
      windows: windows,
      nextRetainedWindowIDs: nextRetainedWindowIDs,
      cachedSnapshotWindowIDs: cachedSnapshotWindowIDs,
      previouslyManagedApplicationWindows:
        previouslyManagedApplicationWindows,
      windowIDReplacements: windowIDReplacements,
      ignoredWindowCandidates: ignoredWindowCandidates,
      ignoredWindowReasonsByID: allIgnoredReasons,
      ignoredProcessReasonsByProcess: ignoredProcessReasonsByProcess,
      minimizedWindowIDs: Set(allIgnoredReasons.compactMap {
        $0.value == "AX-minimized" ? $0.key : nil
      }).union(unlistedMinimizedWindowIDs),
      unresolvedOutcomesByProcess: unresolvedOutcomesByProcess,
      refreshedProcessIDs: refreshedProcessIDs,
      attemptedFrameWindowIDs: attemptedFrameWindowIDs
    )
  }

  private func resolveTransientOwners(
    windows: inout [Window],
    elements: [WindowID: AXUIElement],
    processIDs: [WindowID: pid_t],
    preparedOwnerWindowIDs: [WindowID: WindowID],
    deferredProcessIDs: Set<pid_t>,
    topologyProcessIDs: Set<pid_t>
  ) {
    let liveWindowIDs = Set(elements.keys)
    self.transientOwnerWindowIDs = self.transientOwnerWindowIDs.filter {
      liveWindowIDs.contains($0.key) && liveWindowIDs.contains($0.value)
    }
    self.transientOwnerResolutionAttempts = self.transientOwnerResolutionAttempts.filter {
      liveWindowIDs.contains($0.key)
    }
    self.transientOwnerResolutionRetryAfter = self.transientOwnerResolutionRetryAfter.filter {
      liveWindowIDs.contains($0.key)
    }
    let candidateIDs = transientOwnerResolutionCandidateIDs(
      windows: windows,
      relationshipChildIDs: Set(preparedOwnerWindowIDs.keys)
        .union(self.transientOwnerWindowIDs.keys)
    )
    let livePreparedOwnerWindowIDs = preparedOwnerWindowIDs.filter {
      candidateIDs.contains($0.key) && liveWindowIDs.contains($0.value)
    }
    self.transientOwnerWindowIDs.merge(livePreparedOwnerWindowIDs) { _, prepared in prepared }
    self.transientOwnerResolutionAttempts = self.transientOwnerResolutionAttempts.filter {
      candidateIDs.contains($0.key)
    }
    self.transientOwnerResolutionRetryAfter = self.transientOwnerResolutionRetryAfter.filter {
      candidateIDs.contains($0.key)
    }
    let revalidatedCandidateIDs = transientOwnerWindowIDsToRevalidate(
      candidateIDs: candidateIDs,
      processIDs: processIDs,
      topologyProcessIDs: topologyProcessIDs
    )
    let now = ProcessInfo.processInfo.systemUptime
    let ownerLookupCandidateIDs = revalidatedCandidateIDs.union(
      candidateIDs.filter {
        transientOwnerResolutionIsDue(
          ownerKnown: self.transientOwnerWindowIDs[$0] != nil,
          attempts: self.transientOwnerResolutionAttempts[$0, default: 0],
          retryAfter: self.transientOwnerResolutionRetryAfter[$0],
          now: now
        )
      }
    )
    .filter { processIDs[$0].map { !deferredProcessIDs.contains($0) } ?? true }
    var resolvedCandidateIDs = ownerLookupCandidateIDs.intersection(
      livePreparedOwnerWindowIDs.keys
    )
    let preparedParents = prepareIncrementalOwnerReads(
      windowIDs: ownerLookupCandidateIDs.subtracting(resolvedCandidateIDs), elements: elements, processIDs: processIDs
    )
    for childID in ownerLookupCandidateIDs where !resolvedCandidateIDs.contains(childID) {
      guard let child = elements[childID] else { continue }
      let parent: AXUIElement?
      if let prepared = preparedParents[childID] { parent = prepared }
      else {
        parent = AXMessagingTimeoutAccess.shared.withTimeout(accessibilityReadTimeoutSeconds, elements: [child]) {
          processIDs[childID].flatMap { self.readDiscoveryParent(child, processID: $0) }
        }
      }
      if let parent,
        let ownerID = elements.first(where: {
          $0.key != childID && CFEqual($0.value, parent)
        })?.key
      {
        self.transientOwnerWindowIDs[childID] = ownerID
        resolvedCandidateIDs.insert(childID)
      }
    }
    for childID in ownerLookupCandidateIDs {
      guard resolvedCandidateIDs.contains(childID) == false else {
        self.transientOwnerResolutionAttempts[childID] = nil
        self.transientOwnerResolutionRetryAfter[childID] = nil
        continue
      }
      let attempt = self.transientOwnerResolutionAttempts[childID, default: 0] + 1
      self.transientOwnerResolutionAttempts[childID] = attempt
      if transientOwnerResolutionShouldClearCachedOwner(afterAttempt: attempt) {
        self.transientOwnerWindowIDs[childID] = nil
      }
      self.transientOwnerResolutionRetryAfter[childID] =
        transientOwnerResolutionRetryDeadline(afterAttempt: attempt, now: now)
    }
    for index in windows.indices {
      windows[index].transientOwnerID = self.transientOwnerWindowIDs[windows[index].id]
    }
  }
}

/// Whether the window is Defi's `Settings` scene window, by the identifier SwiftUI gives it: the
/// only Defi window the ribbon manages.
func isDefiSettingsWindow(_ element: AXUIElement) -> Bool {
  var identifier: CFTypeRef?
  return AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &identifier) == .success
    && identifier as? String == "com_apple_SwiftUI_Settings_window"
}
