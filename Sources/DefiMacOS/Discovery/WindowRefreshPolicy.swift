import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

let reliableObservationWatchdogInterval: TimeInterval = 30

public func reliableObservationRefreshInterval(
  reliableObservation: Bool
) -> TimeInterval {
  reliableObservation ? reliableObservationWatchdogInterval : 0.3
}

public func boundedSnapshotRefreshDeadline(
  current: TimeInterval,
  now: TimeInterval,
  interval: TimeInterval,
  reset: Bool
) -> TimeInterval {
  let candidate = now + interval
  return reset ? candidate : min(current, candidate)
}

func windowListRefreshInterval(
  hasPendingShortRetry: Bool,
  reliableTopologyObservation: Bool,
  hasScopedTopologyFallback: Bool = false
) -> TimeInterval {
  if hasPendingShortRetry { return 0.1 }
  return reliableTopologyObservation || hasScopedTopologyFallback ? reliableObservationWatchdogInterval : 0.3
}

func fallbackWindowRefreshProcessIDs(
  uncovered: Set<pid_t>, incompatible: Set<pid_t>, eventProcessIDs: Set<pid_t>,
  force: Bool, now: TimeInterval, deadlines: inout [pid_t: TimeInterval]
) -> Set<pid_t> {
  deadlines = deadlines.filter { uncovered.contains($0.key) && $0.value > now + 0.000001 }
  var due = Set<pid_t>()
  for processID in uncovered {
    if force || eventProcessIDs.contains(processID) || deadlines[processID] == nil {
      deadlines[processID] = now + (incompatible.contains(processID) ? reliableObservationWatchdogInterval : 0.3)
      due.insert(processID)
    }
  }
  return due
}

/// When a watchdog may run. With reliable observation it only repairs a missed notification, so
/// it waits for a pause the next command is unlikely to end, though never for more than two minutes.
public func observationWatchdogReadyAt(
  deadline: TimeInterval,
  interval: TimeInterval,
  latestInputAt: TimeInterval
) -> TimeInterval {
  guard interval >= 1 else { return deadline }
  return min(max(deadline, latestInputAt + 5), deadline + 120)
}

/// Spaces out the watchdog refreshes of a Mac nobody uses. They repair missed notifications, so
/// after two that found nothing, the next one waits longer, until something happens again.
public struct ObservationWatchdogRest: Sendable {
  private var unchangedRefreshes = 0
  private var refreshedAt: TimeInterval = 0
  private var eventCount = 0

  public init() {}

  public mutating func recordRefresh(
    at now: TimeInterval, foundChange: Bool, eventCount: Int, latestInputAt: TimeInterval
  ) {
    let nothingHappened = !foundChange && eventCount == self.eventCount && latestInputAt <= refreshedAt
    unchangedRefreshes = nothingHappened ? unchangedRefreshes + 1 : 0
    refreshedAt = now
    self.eventCount = eventCount
  }

  public func holds(at now: TimeInterval, eventCount: Int, latestInputAt: TimeInterval) -> Bool {
    guard unchangedRefreshes >= 2, eventCount == self.eventCount, latestInputAt <= refreshedAt
    else { return false }
    return now < refreshedAt + min(reliableObservationWatchdogInterval * Double(1 << min(unchangedRefreshes - 1, 4)), 300)
  }
}

func unmatchedWindowRetryIsPending(
  attempts: Int,
  maximumAttempts: Int = 3
) -> Bool {
  attempts < maximumAttempts
}

func updatedWindowListReadRetryAttempts(
  previousAttempts: Int?,
  readSucceeded: Bool,
  maximumAttempts: Int = 3
) -> Int? {
  guard !readSucceeded else { return nil }
  guard let previousAttempts else { return 0 }
  guard previousAttempts < maximumAttempts else { return maximumAttempts }
  return previousAttempts + 1
}

func cgWindowInventoryRetryIsRequired(
  attempts: Int?,
  forceWindowListRefresh: Bool
) -> Bool {
  guard forceWindowListRefresh, let attempts else { return false }
  return unmatchedWindowRetryIsPending(attempts: attempts)
}

/// An unforced snapshot waits out the overlay motion, at most one second: its WindowServer
/// and Accessibility reads during the motion made the compositor miss frames.
/// `interruptsMotion`: the daemon let this sync through mid-motion (a pointer gesture, or a
/// click, the Dock or Command-Tab focusing another window).
func snapshotWaitsForOverlayMotion(
  forced: Bool, interruptsMotion: Bool, overlayMoving: Bool, waited: TimeInterval
) -> Bool {
  !forced && !interruptsMotion && overlayMoving && waited < 1
}

func cgWindowInventoryCanBeReused(
  snapshotUsesCachedWindows: Bool,
  snapshotRefreshesOnlyKnownFrames: Bool,
  continuingChunkedFullWithCurrentInventory: Bool = false,
  cachedInventoryAvailable: Bool
) -> Bool {
  cachedInventoryAvailable
    && (snapshotUsesCachedWindows
      || snapshotRefreshesOnlyKnownFrames
      || continuingChunkedFullWithCurrentInventory)
}

/// Window IDs an incremental read must describe besides the onscreen ones: managed,
/// native-fullscreen and ordered-out native-tab members still exist off screen.
func incrementalCGWindowKnownIDs(
  managedWindowIDs: Set<WindowID>, fullscreenWindowIDs: Set<WindowID>,
  hiddenNativeTabMemberIDs: Set<WindowID>
) -> Set<WindowID> {
  managedWindowIDs.union(fullscreenWindowIDs).union(hiddenNativeTabMemberIDs)
}

func incrementalCGWindowInventoryUsesOnScreenOnly(
  hasCompletedSnapshot: Bool,
  chunkedFullRefreshActive: Bool = false,
  forceFullWindowRefresh: Bool,
  forceWindowListRefresh: Bool,
  forceApplicationInventoryRefresh: Bool,
  eventRequiresFullSnapshot: Bool,
  hasCreatedElements: Bool,
  hasFallbackOrRetryProcesses: Bool
) -> Bool {
  hasCompletedSnapshot
    && !chunkedFullRefreshActive
    && !forceFullWindowRefresh
    && !forceWindowListRefresh
    && !forceApplicationInventoryRefresh
    && !eventRequiresFullSnapshot
    && !hasCreatedElements
    && !hasFallbackOrRetryProcesses
}

func applicationWindowsAfterPreparingTopologyObservation(
  prepareObservation: () -> Void,
  copyWindows: () -> [AXUIElement]?
) -> [AXUIElement]? {
  prepareObservation()
  return copyWindows()
}

func cacheWindowElementForShortRetry(
  _ element: AXUIElement,
  processID: pid_t,
  elementsByProcess: inout [pid_t: [AXUIElement]],
  attemptsByProcess: inout [pid_t: Int]
) {
  if elementsByProcess[processID]?.contains(where: {
    CFEqual($0, element)
  }) != true {
    elementsByProcess[processID, default: []].append(element)
  }
  if attemptsByProcess[processID] == nil {
    attemptsByProcess[processID] = 0
  }
}

/// Per-pass budget for fresh AX window-list reads, in milliseconds. Passes
/// stay short enough that pending commands interleave between them on the
/// main run loop instead of queueing behind one monolithic snapshot.
public let snapshotFreshReadBudgetMS = 12.0

/// Splits the processes needing fresh reads into those served this pass and
/// those deferred to a later pass, cheapest-first by predicted latency.
///
/// - Processes with pending topology/frame events always go now: freshness
///   wins over budget.
/// - At least one candidate is always served so deferred work makes progress
///   even when a single expensive process exceeds the whole budget, unless
///   animation temporarily defers background reads.
/// - If deferred processes age past `maximumDeferredAgeSeconds`, everything
///   is served at once and the deferral timestamp clears.
func budgetedFreshReadPartition(
  requestedProcessIDs: Set<pid_t>,
  deferredProcessIDs: Set<pid_t>,
  eventPendingProcessIDs: Set<pid_t>,
  predictedLatencyMS: (pid_t) -> Double,
  budgetMS: Double,
  defersBackgroundReads: Bool = false,
  maximumDeferredAgeSeconds: TimeInterval,
  deferredSince: TimeInterval?,
  now: TimeInterval
) -> (
  allowedNow: Set<pid_t>,
  stillDeferred: Set<pid_t>,
  deferredSince: TimeInterval?
) {
  // A new event may arrive after this process's full-refresh chunk was consumed.
  let pending = requestedProcessIDs.union(deferredProcessIDs).union(eventPendingProcessIDs)
  guard !pending.isEmpty else { return ([], [], nil) }
  if let deferredSince,
    now - deferredSince >= maximumDeferredAgeSeconds
  {
    return (pending, [], nil)
  }
  var allowed = pending.intersection(eventPendingProcessIDs)
  if defersBackgroundReads {
    let remaining = pending.subtracting(allowed)
    return (allowed, remaining, remaining.isEmpty ? nil : (deferredSince ?? now))
  }
  var used = 0.0
  var stillDeferred = Set<pid_t>()
  let candidates = pending.subtracting(eventPendingProcessIDs).sorted {
    (predictedLatencyMS($0), $0)
      < (predictedLatencyMS($1), $1)
  }
  for processID in candidates {
    let cost = predictedLatencyMS(processID)
    if used == 0 || used + cost <= budgetMS {
      allowed.insert(processID)
      used += cost
    } else {
      stillDeferred.insert(processID)
    }
  }
  let nextDeferredSince =
    stillDeferred.isEmpty ? nil : (deferredSince ?? now)
  return (allowed, stillDeferred, nextDeferredSince)
}

extension SnapshotEngine {
  func consumeUnmatchedWindowRetries(processIDs refreshingProcessIDs: Set<pid_t>?) {
    // A deferred app keeps its cache and retry count until its own chunk runs.
    // Clearing it early makes snapshot cleanup discard the count and retry forever.
    for processID in self.unmatchedWindowElementsByProcess.keys
    where refreshingProcessIDs?.contains(processID) ?? true {
      self.unmatchedWindowRetryAttemptsByProcess[processID, default: 0] += 1
      self.unmatchedWindowElementsByProcess[processID] = nil
    }
  }
}

public func windowDiscoveryRefreshRequest(
  now: TimeInterval, globalDeadline: TimeInterval, interval: TimeInterval,
  retryDeadline: TimeInterval?, latestInputAt: TimeInterval,
  dueProcessIDs: Set<pid_t>
) -> (due: Bool, global: Bool, targeted: Bool) {
  let global = now >= observationWatchdogReadyAt(
    deadline: globalDeadline, interval: interval, latestInputAt: latestInputAt
  )
  let targeted = retryDeadline.map { now + 0.000001 >= $0 } == true && !dueProcessIDs.isEmpty
  return (global || targeted, global, targeted)
}
public func windowDiscoveryGlobalDeadline(
  current: TimeInterval, now: TimeInterval, interval: TimeInterval,
  globalRefresh: Bool, targetedRefresh: Bool
) -> TimeInterval {
  boundedSnapshotRefreshDeadline(current: current, now: now, interval: interval,
    reset: globalRefresh)
}
