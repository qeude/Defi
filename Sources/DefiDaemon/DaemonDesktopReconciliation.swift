import AppKit
import DefiConfig
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import OSLog

func displaySizeDescription(_ monitors: [MonitorSnapshot]) -> String {
  monitors.map {
    "\($0.id.rawValue):\(Int($0.frame.width))x\(Int($0.frame.height))"
  }.joined(separator: ",")
}

let displayLogger = Logger(
  subsystem: "com.qeude.defi",
  category: "Display"
)

let widthMismatchStabilityDuration: TimeInterval = 0.5

func settledWidthMismatch(_ current: FrameMismatch, previous: FrameMismatch?) -> Bool {
  guard let previous, previous.windowID == current.windowID,
    previous.target == current.target,
    abs(current.actual.width - current.target.width) >= 2,
    abs(previous.actual.width - current.actual.width) <= 1
  else { return false }
  return [previous.actual, current.actual].allSatisfy { frame in
    abs(frame.x - current.target.x) <= 1
      && abs(frame.y - current.target.y) <= 1
  }
}

/// Two reported mismatches of one size for an unchanged target: the app clamps its
/// tiled size itself, possibly after the write readback (Simulator's Device Hub).
/// An acceptance only answers the request it was learned for; a changed target replaces it.
func tiledSizeAcceptanceCoversTarget(_ acceptance: TiledSizeAcceptance?, target: Rect) -> Bool {
  guard let acceptance else { return false }
  return abs(acceptance.requested.width - target.width) < 1
    && abs(acceptance.requested.height - target.height) < 1
}

private func roundsTo(_ target: Rect, _ requested: Rect) -> Bool {
  abs(target.x - requested.x) < 1 && abs(target.y - requested.y) < 1
    && abs(target.width - requested.width) < 1 && abs(target.height - requested.height) < 1
}

func settledTiledSizeClamp(_ current: FrameMismatch, previous: FrameMismatch?) -> Bool {
  guard let previous, previous.windowID == current.windowID,
    previous.target == current.target,
    abs(current.actual.width - current.target.width) >= 1
      || abs(current.actual.height - current.target.height) >= 1
  else { return false }
  return abs(previous.actual.width - current.actual.width) <= 1
    && abs(previous.actual.height - current.actual.height) <= 1
}

struct WidthMismatchObservationState {
  var mismatchesByWindowID: [WindowID: FrameMismatch] = [:]
  var observedSince: [WindowID: TimeInterval] = [:]

  mutating func forget(_ windowID: WindowID) {
    mismatchesByWindowID[windowID] = nil
    observedSince[windowID] = nil
  }
}

func updateWidthMismatchObservationState(
  previous: WidthMismatchObservationState,
  current: [FrameMismatch],
  freshObservationIDs: Set<WindowID>,
  removedWindowIDs: Set<WindowID> = [],
  now: TimeInterval
) -> WidthMismatchObservationState {
  var next = previous
  for windowID in freshObservationIDs.union(removedWindowIDs) {
    next.mismatchesByWindowID[windowID] = nil
    next.observedSince[windowID] = nil
  }

  for mismatch in current where freshObservationIDs.contains(mismatch.windowID) {
    let windowID = mismatch.windowID
    let previousMismatch = previous.mismatchesByWindowID[windowID]
    let isSameMismatch = settledWidthMismatch(
      mismatch,
      previous: previousMismatch
    )
    let continuesObservation =
      isSameMismatch && previous.observedSince[windowID] != nil
    next.mismatchesByWindowID[windowID] =
      continuesObservation ? previousMismatch : mismatch
    guard abs(mismatch.actual.width - mismatch.target.width) >= 2,
      abs(mismatch.actual.x - mismatch.target.x) <= 1,
      abs(mismatch.actual.y - mismatch.target.y) <= 1
    else { continue }
    next.observedSince[windowID] = continuesObservation
      ? previous.observedSince[windowID]
      : now
  }
  return next
}

func persistentWidthMismatch(
  _ current: FrameMismatch,
  previous: FrameMismatch?,
  observedSince: TimeInterval?,
  now: TimeInterval
) -> Bool {
  guard settledWidthMismatch(current, previous: previous),
    let observedSince
  else { return false }
  return now - observedSince >= widthMismatchStabilityDuration
}

@NavigationActor
extension Daemon {
  /// What the next daemon of this session starts from.
  var sessionTopology: WorkspaceTopology {
    var topology = state.topology
    topology.activeMonitorID = activeMonitorID
    return topology
  }

  func persistTopology() {
    let topology = sessionTopology
    guard topology != lastPersistedTopology else { return }
    lastPersistedTopology = topology
    topologySaveWorkItem?.cancel()
    let sessionID = topologySessionID
    let operation: @Sendable () -> Void = { [weak self] in
      self?.writeTopologyStore(topology, sessionID: sessionID)
    }
    let item = DispatchWorkItem(block: operation)
    topologySaveWorkItem = item
    topologySaveQueue.asyncAfter(
      deadline: .now() + Self.topologySaveDebounce,
      execute: item
    )
  }

  nonisolated private func writeTopologyStore(
    _ topology: WorkspaceTopology,
    sessionID: String
  ) {
    do {
      try topologyStore.save(topology, sessionID: sessionID)
    } catch {
      NavigationActor.enqueue { [weak self] in
        NavigationActor.assumeIsolated {
          self?.lastPersistedTopology = nil
          self?.log("workspace topology persistence failed: \(error)")
        }
      }
    }
  }

  // Navigation changes the topology at every step; shutdown flushes the last change.
  static let topologySaveDebounce: TimeInterval = 2

  func flushPendingTopologyWrite() {
    guard topologySaveWorkItem != nil else { return }
    topologySaveWorkItem?.cancel()
    topologySaveWorkItem = nil
    do {
      try topologySaveQueue.sync {
        try topologyStore.save(sessionTopology, sessionID: topologySessionID)
      }
    } catch {
      log("workspace topology persistence failed: \(error)")
    }
  }

  func consumeDeferredMouseFocusIntent() {
    if let timestamp = deferredMouseFocusIntent?.timestamp {
      consumedMouseFocusIntentTimestamp = max(
        consumedMouseFocusIntentTimestamp,
        timestamp
      )
    }
    deferredMouseFocusIntent = nil
  }

  func invalidateDisplayArrangement() {
    displayPointerRouter.invalidate()
    displayReconciliationPending = true
    displayReconciliationGeneration &+= 1
    DispatchQueue.main.async { [self] in displayArrangement.invalidate() }
  }

  func reconcileDisplays() {
    guard !displayReconciliationInFlight else { return }
    displayReconciliationInFlight = true
    let generation = displayReconciliationGeneration
    let session = desktopSessionGeneration
    DispatchQueue.main.async { [self] in
      let changed = displayArrangement.reconcile()
      let deskFrames = displayArrangement.deskFrames
      let status = displayArrangement.status
      let pending = displayArrangement.needsReconciliation
      NavigationActor.enqueue { [self] in
        displayReconciliationInFlight = false
        guard desktopSessionActive, desktopSessionGeneration == session else { return }
        displayDeskFrames = deskFrames
        displayArrangementStatus = status
        if displayReconciliationGeneration == generation {
          displayReconciliationPending = pending
        }
        if changed {
          // Only a real change resets what depends on the displays: macOS also posts screen
          // changes when nothing changed, and a reset cut motions and closed open panels.
          platform.invalidateFrameStateForDisplayChange()
          closeOverview()
          handleCheatsheetInput(.dismiss)
          closeRecentWindows()
          scheduleDisplayReconciliation()
        } else {
          needsDesktopSync = true
          scheduleTick()
        }
      }
    }
  }

  func scheduleDisplayReconciliation() {
    invalidateDisplayArrangement()
    displayConfigurationEventCount += 1
    let now = ProcessInfo.processInfo.systemUptime
    pendingDisplaySyncDeadlines = [0.05, 0.2, 0.5, 1.0, 2.0].map {
      now + $0
    }
    needsDesktopSync = true
    setTimerFrequency(60)
    scheduleTick()
  }

  var viewportsByMonitor: [MonitorID: Rect] {
    Dictionary(
      uniqueKeysWithValues: latestMonitors.map { monitor in
        (
          monitor.id,
          viewportByApplyingReservedEdges(
            monitor.frame,
            edges: effectiveReservedEdges(for: monitor.id)
          )
        )
      }
    )
  }

  func acceptSettledTiledSizeClamps(_ mismatches: [FrameMismatch]) {
    // Commit reads in between see the clamp as deferred, so compare against the last
    // reported mismatch rather than the previous snapshot's.
    for mismatch in mismatches {
      let previous = lastTiledSizeMismatches.updateValue(mismatch, forKey: mismatch.windowID)
      if let requested = floatingWindowFrames[mismatch.windowID] {
        // A report about an older target must not undo a newer move, such as one waiting for the Overview to close.
        // Nor does an app that has not answered yet refuse the move: it is asked again, or gets there late.
        if mismatch == previous, roundsTo(mismatch.target, requested),
          !platform.latestFrameWriteFailed(for: mismatch.windowID)
        {
          acceptSettledFloatingFrame(mismatch.actual, for: mismatch.windowID)
        }
        continue
      }
      guard !tiledSizeAcceptanceCoversTarget(
        state.windows[mismatch.windowID]?.tiledSizeAcceptance, target: mismatch.target),
        settledTiledSizeClamp(mismatch, previous: previous)
      else { continue }
      state.acceptTiledWindowFrame(
        mismatch.actual, requested: mismatch.target, for: mismatch.windowID, settled: true)
    }
    lastTiledSizeMismatches = lastTiledSizeMismatches.filter { state.windows[$0.key] != nil }
  }

  func scheduleLateTitleReads(for openedWindowIDs: Set<WindowID>) {
    guard !openedWindowIDs.isEmpty, config.rules.contains(where: { $0.title != nil || $0.titleRegex != nil })
    else { return }
    let processIDs = Set(openedWindowIDs.compactMap { state.windows[$0]?.processID })
    platform.scheduleLateTitleReads(processIDs: processIDs) { [weak self] processID in
      guard let self, state.lateTitleRuleCandidates.keys.contains(where: { state.windows[$0]?.processID == processID })
      else { return }
      platform.requestWindowTopologyRefresh(processID: processID)
      needsDesktopSync = true
      scheduleTick()
    }
  }

  /// The next parking spot follows the size the app really has.
  func acceptParkedSize(_ size: CGSize, for windowID: WindowID) {
    guard platform.isWindowHidden(windowID), var frame = state.windows[windowID]?.frame else { return }
    frame.width = size.width
    frame.height = size.height
    state.updateWindowFrame(frame, for: windowID)
  }

  /// The next move or center starts from where macOS left a floating window, not from the frame asked for.
  private func acceptSettledFloatingFrame(_ frame: Rect, for windowID: WindowID) {
    guard !platform.isWindowHidden(windowID) else { return }
    // A refused width settles in `learnPersistentWidthConstraints`, which centers the window again.
    if let request = state.windows[windowID]?.floatingWidthRequest, request.accepted == nil { return }
    floatingWindowFrames[windowID] = frame
    state.updateWindowFrame(frame, for: windowID)
    platform.acceptObservedFrame(frame, for: windowID)
  }

  func learnPersistentWidthConstraints(
    _ mismatches: [FrameMismatch],
    previous: [FrameMismatch],
    observedSince: [WindowID: TimeInterval],
    now: TimeInterval
  ) {
    let previousByWindowID = Dictionary(
      uniqueKeysWithValues: previous.map { ($0.windowID, $0) }
    )
    for mismatch in mismatches {
      guard persistentWidthMismatch(
          mismatch,
          previous: previousByWindowID[mismatch.windowID],
          observedSince: observedSince[mismatch.windowID],
          now: now
        )
      else { continue }
      // An app that refuses a width outright reports no change: only the lasting mismatch shows it.
      if let request = state.windows[mismatch.windowID]?.floatingWidthRequest, request.accepted == nil,
        var frame = floatingWindowFrames[mismatch.windowID], frame.width == mismatch.target.width
      {
        frame.width = mismatch.actual.width
        floatingWindowFrames[mismatch.windowID] = settledFloatingFrame(
          mismatch.windowID, at: frame, userResized: false)
        continue
      }
      // A few points off is the app snapping (absorbed by a neighbour), not a bound.
      guard abs(mismatch.actual.width - mismatch.target.width) > tiledWidthRoundingLimit,
        state.windows[mismatch.windowID]?.intrinsicSize != true,
        // A window wider than its target despite a declared minimum enforces a larger one.
        state.windows[mismatch.windowID]?.minimumTiledWidth == nil
          || mismatch.actual.width > mismatch.target.width,
        state.windows[mismatch.windowID]?.maximumTiledWidth == nil,
        !state.pendingNativeFullscreenWidthResetWindowIDs.contains(mismatch.windowID)
      else {
        continue
      }
      // While a window opens, only a minimum its app answered with counts: a loading app leaves
      // any width, and nothing asks again for a maximum.
      let opening = platform.initialFrameSettlementRemaining(for: mismatch.windowID, now: now)
      guard opening == nil || mismatch.actual.width > mismatch.target.width && platform.appRefusedWidth(of: mismatch)
      else { continue }
      let learned = learnTiledWindowWidthConstraint(
        mismatch.windowID,
        actualFrame: mismatch.actual,
        state: &state,
        viewports: viewportsByMonitor
      )
      if learned, let opening { scheduleOpeningWidthRetry(for: mismatch.windowID, after: opening) }
    }
  }
}
