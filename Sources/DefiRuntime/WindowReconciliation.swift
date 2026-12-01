import DefiConfig
import DefiCore
import DefiModel
import Foundation

public func discoverWindow(
  _ original: Window,
  decision: RuleDecision,
  ruleMonitorID: MonitorID? = nil,
  isNativelyFocused: Bool = false,
  isFrontmostAppSpawn: Bool = false,
  isNativeFullscreen: Bool = false,
  activeMonitorID: MonitorID? = nil,
  state: inout RuntimeState
) throws {
  guard !state.monitors.isEmpty else {
    throw ReducerError.noMonitor
  }
  if state.windows[original.id] != nil {
    state.windows[original.id] = original
    return
  }

  var window = original
  window.floating =
    ((original.floating && !isNativeFullscreen) || decision.floating)
    && !decision.forceTiling
  if decision.forceTiling {
    window.floatingOrigin = nil
  } else if decision.floating {
    window.floatingOrigin = .configured
  }
  window.forceTiling = decision.forceTiling
  window.intrinsicSize = decision.intrinsicSize
  let transientLocation = transientPlacementLocation(for: window, state: state)
  let followFocusIntent = decision.followFocus && isNativelyFocused
  let ruleLocation = decision.workspace.flatMap { state.workspaceLocation(for: $0) }
  let monitorID =
    transientLocation?.monitorID
    ?? ruleLocation.map { state.monitors[$0.monitorIndex].id }
    ?? ruleMonitorID.flatMap { id in state.monitors.contains { $0.id == id } ? id : nil }
    // A floating window opens on the display in use, not where its app last left it.
    ?? (window.floating ? activeMonitorID.flatMap { id in state.monitors.contains { $0.id == id } ? id : nil } : nil)
    ?? window.monitorID
    ?? state.monitors[0].id
  let monitorIndex = state.monitors.firstIndex(where: { $0.id == monitorID }) ?? 0
  let workspaceID =
    transientLocation?.workspaceID
    ?? decision.workspace
    ?? state.monitors[monitorIndex].activeWorkspace
  guard
    let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(
      where: { $0.id == workspaceID }
    )
  else {
    throw ReducerError.unknownWorkspace(workspaceID)
  }
  // Policy: a managed window spawned by the frontmost application follows
  // its assigned workspace and takes focus. The native focused-window event
  // can legitimately lag window creation, so it alone must not gate this.
  let followsFocus =
    decision.openFocused
    ?? (followFocusIntent || (isFrontmostAppSpawn && !window.floating))

  if window.floating && !window.forceTiling {
    state.monitors[monitorIndex].workspaces[workspaceIndex].floatingWindows.append(window.id)
    if followsFocus {
      state.monitors[monitorIndex].workspaces[workspaceIndex].focusedFloatingWindow =
        state.monitors[monitorIndex].workspaces[workspaceIndex].floatingWindows.count - 1
      state.monitors[monitorIndex].workspaces[workspaceIndex].focusedLayer = .floating
    }
  } else {
    let previousSelection = state.monitors[monitorIndex].workspaces[workspaceIndex].selectedWindowID
    insertNewWindow(
      window.id,
      width: .fraction(
        decision.initialColumnWidth ?? state.layout(on: state.monitors[monitorIndex].id).defaultColumnWidth),
      into: &state.monitors[monitorIndex].workspaces[workspaceIndex],
      settings: state.layout,
      focusInsertedWindow: followsFocus
    )
    // One pinned column per monitor: a rule pins only while the monitor has none.
    if let pin = decision.pin,
      state.monitors[monitorIndex].workspaces.allSatisfy({ pinnedColumnIndices($0.columns).isEmpty }),
      let columnIndex = state.monitors[monitorIndex].workspaces[workspaceIndex].columns.firstIndex(
        where: { $0.windows.contains(window.id) })
    {
      state.monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex].pin = pin
    }
    if followsFocus {
      state.monitors[monitorIndex].workspaces[workspaceIndex].focusedLayer = .tiled
      state.monitors[monitorIndex].workspaces[workspaceIndex].focusReturn =
        previousSelection.map { FocusReturn(opened: window.id, previous: $0) }
    }
  }
  if followsFocus {
    state.monitors[monitorIndex].activeWorkspace = workspaceID
  }
  state.windows[window.id] = window
  state.maintainWorkspaceLifecycle()
}

/// Resolves a rule's display name, ignoring case; equal names resolve to the first in `NSScreen` order.
public func ruleMonitorID(_ name: String, displays: [(id: MonitorID, name: String?)]) -> MonitorID? {
  displays.first { $0.name?.caseInsensitiveCompare(name) == .orderedSame }?.id
}

public func transientPlacementLocation(
  for window: Window,
  state: RuntimeState,
  locations: WindowLocationMap? = nil
) -> (monitorID: MonitorID, workspaceID: WorkspaceID)? {
  func location(containing windowID: WindowID) -> (monitorID: MonitorID, workspaceID: WorkspaceID)? {
    locations?[windowID] ?? state.location(containing: windowID)
  }
  guard window.isModal || window.floatingOrigin == .automatic else { return nil }
  if let ownerID = window.transientOwnerID,
    let ownerLocation = location(containing: ownerID)
  {
    return ownerLocation
  }
  let sameApplicationSelections = state.monitors.compactMap { monitor -> WindowID? in
    guard let selected = state.selectedWindowID(on: monitor.id),
      let selectedWindow = state.windows[selected],
      selectedWindow.appID == window.appID,
      window.processID.map({ selectedWindow.processID == $0 }) ?? true
    else { return nil }
    return selected
  }
  guard sameApplicationSelections.count == 1 else { return nil }
  return location(containing: sameApplicationSelections[0])
}

@discardableResult
public func moveFloatingWindow(
  _ windowID: WindowID,
  to targetMonitorID: MonitorID,
  state: inout RuntimeState
) -> Bool {
  guard
    let sourceMonitorIndex = state.monitors.firstIndex(where: { monitor in
      monitor.workspaces.contains(where: { $0.floatingWindows.contains(windowID) })
    }),
    state.monitors[sourceMonitorIndex].id != targetMonitorID,
    let sourceWorkspaceIndex = state.monitors[sourceMonitorIndex].workspaces.firstIndex(
      where: { $0.floatingWindows.contains(windowID) }
    ),
    let targetMonitorIndex = state.monitors.firstIndex(where: {
      $0.id == targetMonitorID
    }),
    let targetWorkspaceIndex = state.monitors[targetMonitorIndex].workspaces.firstIndex(
      where: { $0.id == state.monitors[targetMonitorIndex].activeWorkspace }
    )
  else {
    return false
  }

  state.suspendedTiledPlacements[windowID] = nil
  removeWindow(
    windowID,
    from: &state.monitors[sourceMonitorIndex].workspaces[sourceWorkspaceIndex],
    settings: state.layout
  )
  state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex].floatingWindows.append(
    windowID
  )
  state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex].focusedFloatingWindow =
    state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex].floatingWindows.count - 1
  state.monitors[targetMonitorIndex].workspaces[targetWorkspaceIndex].focusedLayer = .floating
  state.windows[windowID]?.monitorID = targetMonitorID
  return true
}

@discardableResult
public func reconcileWindows(
  _ discovered: [Window],
  config: Config,
  windowIDReplacements: [WindowID: WindowID] = [:],
  externallyChangedWindowIDs: Set<WindowID> = [],
  nativeFullscreenWindowIDs: Set<WindowID> = [],
  explicitlyRemovedWindowIDs: Set<WindowID> = [],
  pendingWindowIDs: Set<WindowID> = [],
  viewports: [MonitorID: Rect] = [:],
  nativeFocusedWindowID: WindowID? = nil,
  frontmostProcessID: pid_t? = nil,
  displays: [(id: MonitorID, name: String?)] = [],
  appliesOpenFocus: Bool = true,
  activeMonitorID: MonitorID? = nil,
  now: TimeInterval = 0,
  state: inout RuntimeState
) -> Set<WindowID> {
  var relocatedTransientIDs = Set<WindowID>()
  var openedWindowIDs: [WindowID] = []
  let latestWindowID = state.latestWindowID?.rawValue ?? 0
  let discoveredIDs = Set(discovered.map(\.id))
  let fullscreenWindowIDs = nativeFullscreenWindowIDs.subtracting(
    explicitlyRemovedWindowIDs
  )
  applyWindowIDReplacements(
    windowIDReplacements,
    discoveredWindows: Dictionary(
      discovered.map { ($0.id, $0) },
      uniquingKeysWith: { _, latest in latest }
    ),
    state: &state
  )
  // WindowServer still shows these and discovery is retrying their app: they are not closed.
  let unreadWindowIDs = pendingWindowIDs.subtracting(explicitlyRemovedWindowIDs)
  let fullscreenSpaceHidesOtherWindows =
    !fullscreenWindowIDs.isEmpty || !state.nativeFullscreenWindowIDs.isEmpty
  for existingID in Array(state.windows.keys)
  where !discoveredIDs.contains(existingID)
    && !unreadWindowIDs.contains(existingID)
    && (!fullscreenSpaceHidesOtherWindows || explicitlyRemovedWindowIDs.contains(existingID))
  {
    if explicitlyRemovedWindowIDs.contains(existingID) {
      adjustNativeFullscreenPlacements(afterRemoving: existingID, state: &state)
    }
    removeClosedWindow(existingID, viewports: viewports, state: &state)
    state.windows[existingID] = nil
    state.nativeFullscreenFloatingWindowIDs.remove(existingID)
    state.nativeFullscreenTiledPlacements[existingID] = nil
    state.pendingNativeFullscreenWidthResetWindowIDs.remove(existingID)
    state.suspendedTiledPlacements[existingID] = nil
  }
  // Native fullscreen saves a placement that a late rule would not update, so it ends the candidate.
  state.lateTitleRuleCandidates = state.lateTitleRuleCandidates.filter {
    state.windows[$0.key] != nil && now <= $0.value.expiresAt && !fullscreenWindowIDs.contains($0.key)
  }

  for window in discovered {
    if state.windows[window.id] == nil {
      var decision = config.decision(for: window)
      // Windows already open when Defi starts carry their final titles.
      if appliesOpenFocus {
        openedWindowIDs.append(window.id)
      } else {
        decision.openFocused = nil
      }
      let isFrontmostAppSpawn = window.processID != nil && window.processID == frontmostProcessID
      // Only a window the app in use opens now; background restores and pop-ups stay put.
      let opensNow = appliesOpenFocus && isFrontmostAppSpawn && window.id.rawValue > latestWindowID
      try? discoverWindow(
        window,
        decision: decision,
        ruleMonitorID: decision.monitor.flatMap { ruleMonitorID($0, displays: displays) },
        isNativelyFocused: window.id == nativeFocusedWindowID,
        isFrontmostAppSpawn: isFrontmostAppSpawn,
        isNativeFullscreen: fullscreenWindowIDs.contains(window.id),
        activeMonitorID: opensNow
          ? activeMonitorID.flatMap { applicationReaches($0, opening: window, among: discovered, state: state) ? $0 : nil }
          : nil,
        state: &state
      )
    } else {
      var updated = window
      if let existing = state.windows[window.id] {
        if existing.floatingOrigin == .automatic,
          !fullscreenWindowIDs.contains(window.id)
        {
          reclassifyAutomaticWindow(
            window.id,
            observedFloating: updated.floating,
            state: &state
          )
        } else if existing.floatingOrigin == nil,
          !existing.forceTiling,
          updated.floatingOrigin == .automatic,
          updated.floating,
          !fullscreenWindowIDs.contains(window.id)
        {
          reclassifyTiledWindowAsAutomaticFloater(
            window.id,
            state: &state
          )
        } else {
          updated.floating = existing.floating
          updated.floatingOrigin = existing.floatingOrigin
        }
        updated.forceTiling = existing.forceTiling
        updated.intrinsicSize = existing.intrinsicSize
        if fullscreenWindowIDs.contains(window.id) {
          updated.minimumTiledWidth = nil
          updated.maximumTiledWidth = nil
          updated.minimumTiledHeight = nil
          updated.maximumTiledHeight = nil
        } else if window.minimumTiledWidth != nil
          || window.maximumTiledWidth != nil
        {
          // A width the app refused below its declared minimum stays learned (Finder declares 316, enforces 487).
          updated.minimumTiledWidth = [window.minimumTiledWidth, existing.minimumTiledWidth].compactMap { $0 }.max()
          updated.maximumTiledWidth = window.maximumTiledWidth
        } else {
          // Keep learned width bounds, but retain the current snapshot's height capability.
          updated.minimumTiledWidth = existing.minimumTiledWidth
          updated.maximumTiledWidth = existing.maximumTiledWidth
        }
        if !fullscreenWindowIDs.contains(window.id) {
          // A height the app refused stays learned, as widths do.
          updated.minimumTiledHeight = [window.minimumTiledHeight, existing.minimumTiledHeight]
            .compactMap { $0 }.max()
        }
        if let acceptance = existing.tiledSizeAcceptance,
          updated.maximumTiledHeight != nil || isTiledSizeSnap(acceptance),
          !fullscreenWindowIDs.contains(window.id),
          ((abs(window.frame.width - acceptance.accepted.width) < 1
            && abs(window.frame.height - acceptance.accepted.height) < 1)
            || !externallyChangedWindowIDs.contains(window.id))
        {
          updated.tiledSizeAcceptance = acceptance
        } else {
          updated.tiledSizeAcceptance = nil
        }
        if existing.intrinsicSize,
          !externallyChangedWindowIDs.contains(window.id)
        {
          updated.frame.width = existing.frame.width
          updated.frame.height = existing.frame.height
        }
      }
      state.windows[window.id] = updated
      if applyLateTitleRules(
        observed: window, config: config, displays: displays, state: &state
      ) {
        relocatedTransientIDs.insert(window.id)
      }
    }
  }
  // ponytail: bounded convergence scan; owner-ordering can replace it if deep chains become common.
  for _ in discovered.indices {
    var relocatedInPass = false
    var locations = state.windowLocationMap()
    for window in discovered where relocateTransientIfNeeded(
      window.id,
      viewports: viewports,
      locations: &locations,
      state: &state
    ) {
      relocatedTransientIDs.insert(window.id)
      relocatedInPass = true
    }
    if relocatedInPass == false { break }
  }
  reconcileNativeFullscreenWindows(fullscreenWindowIDs, state: &state)
  state.pendingNativeFullscreenWidthResetWindowIDs.subtract(explicitlyRemovedWindowIDs)
  state.maintainWorkspaceLifecycle()
  for windowID in openedWindowIDs {
    guard let window = state.windows[windowID],
      let placement = lateTitleRulePlacement(of: windowID, state: state)
    else { continue }
    state.lateTitleRuleCandidates[windowID] = LateTitleRuleCandidate(
      title: window.title,
      decision: config.decision(for: window),
      placement: placement,
      expiresAt: now + lateTitleRuleGrace
    )
  }
  if let newest = discoveredIDs.max(by: { $0.rawValue < $1.rawValue }), newest.rawValue > latestWindowID {
    state.latestWindowID = newest
  }
  return relocatedTransientIDs
}

/// Whether a window can open on the active monitor without leaving its application's other
/// windows, such as a document an app restores with its palettes, on another display.
private func applicationReaches(
  _ monitorID: MonitorID, opening window: Window, among discovered: [Window], state: RuntimeState
) -> Bool {
  let siblingMonitorIDs = discovered.lazy
    .filter { sibling in
      sibling.id != window.id
        && (window.processID.flatMap { pid in sibling.processID.map { $0 == pid } }
          ?? (sibling.appID == window.appID))
    }
    .compactMap { state.monitorID(containing: $0.id) ?? $0.monitorID }
  // A palette can show before its document, which would then pull it back to the other display.
  return siblingMonitorIDs.isEmpty
    ? window.subrole != "AXFloatingWindow" : siblingMonitorIDs.contains(monitorID)
}

/// How long after opening a window's first new title may still apply its rules,
/// so a title that changes during use, such as a browser tab's, never moves it.
public let lateTitleRuleGrace: TimeInterval = 1

public struct LateTitleRuleCandidate: Equatable, Sendable {
  var title: String
  var decision: RuleDecision
  var placement: LateTitleRulePlacement
  var expiresAt: TimeInterval
}

struct LateTitleRulePlacement: Equatable, Sendable {
  var workspaceID: WorkspaceID
  var floating: Bool
  var columnIndex: Int?
  var column: Column?
  /// A floating window's frame, so a move or resize by the user counts as a change.
  var floatingFrame: Rect?
}

private func lateTitleRulePlacement(
  of windowID: WindowID, state: RuntimeState
) -> LateTitleRulePlacement? {
  guard let location = state.location(containing: windowID),
    let workspace = state.monitors.first(where: { $0.id == location.monitorID })?
      .workspaces.first(where: { $0.id == location.workspaceID })
  else { return nil }
  let columnIndex = workspace.columns.firstIndex { $0.windows.contains(windowID) }
  return LateTitleRulePlacement(
    workspaceID: location.workspaceID,
    floating: workspace.floatingWindows.contains(windowID),
    columnIndex: columnIndex,
    column: columnIndex.map { workspace.columns[$0] },
    floatingFrame: workspace.floatingWindows.contains(windowID) ? state.windows[windowID]?.frame : nil
  )
}

/// Places a window again as if it had opened with its first new title, once, unless
/// the user moved, resized, or toggled it since it opened.
private func applyLateTitleRules(
  observed window: Window,
  config: Config,
  displays: [(id: MonitorID, name: String?)],
  state: inout RuntimeState
) -> Bool {
  guard let candidate = state.lateTitleRuleCandidates[window.id],
    !window.title.isEmpty, window.title != candidate.title
  else { return false }
  state.lateTitleRuleCandidates[window.id] = nil
  var decision = config.decision(for: window)
  func placementRules(_ decision: RuleDecision) -> RuleDecision {
    var rules = decision
    rules.openFocused = nil
    rules.followFocus = false
    rules.includeInitialWidthInCycle = false
    return rules
  }
  guard placementRules(decision) != placementRules(candidate.decision),
    lateTitleRulePlacement(of: window.id, state: state) == candidate.placement,
    let monitorID = state.monitorID(containing: window.id)
  else { return false }
  // Focus was settled at opening: a focused window follows, any other moves quietly.
  decision.openFocused = state.selectedWindowID(on: monitorID) == window.id
  if decision.workspace == nil, decision.monitor == nil {
    decision.workspace = candidate.placement.workspaceID
  }
  removeWindowFromEveryWorkspace(window.id, state: &state)
  state.windows[window.id] = nil
  try? discoverWindow(
    window,
    decision: decision,
    ruleMonitorID: decision.monitor.flatMap { ruleMonitorID($0, displays: displays) },
    state: &state
  )
  // A rule that keeps the window on its workspace leaves its column where it was.
  if let oldIndex = candidate.placement.columnIndex,
    let location = state.location(containing: window.id),
    location.workspaceID == candidate.placement.workspaceID,
    let monitorIndex = state.monitors.firstIndex(where: { $0.id == location.monitorID }),
    let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(
      where: { $0.id == location.workspaceID }
    )
  {
    var workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
    if let newIndex = workspace.columns.firstIndex(where: { $0.windows.contains(window.id) }),
      newIndex != oldIndex, oldIndex < workspace.columns.count, workspace.columns[newIndex].pin == nil
    {
      let focusedWindow = workspace.columns[workspace.focusedColumn].windows
      workspace.columns.insert(workspace.columns.remove(at: newIndex), at: oldIndex)
      workspace.focusedColumn = workspace.columns.firstIndex { $0.windows == focusedWindow } ?? oldIndex
      repairWorkspaceScroll(&workspace, settings: state.layout)
      state.monitors[monitorIndex].workspaces[workspaceIndex] = workspace
    }
  }
  return true
}

private func adjustNativeFullscreenPlacements(
  afterRemoving windowID: WindowID,
  state: inout RuntimeState
) {
  guard let location = state.location(containing: windowID),
    let monitorIndex = state.monitors.firstIndex(where: { $0.id == location.monitorID }),
    let workspaceIndex = state.monitors[monitorIndex].workspaces.firstIndex(
      where: { $0.id == location.workspaceID }
    ),
    let columnIndex = state.monitors[monitorIndex].workspaces[workspaceIndex].columns.firstIndex(
      where: { $0.windows.contains(windowID) }
    ),
    state.monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex].windows.count == 1
  else { return }

  let placements = state.nativeFullscreenTiledPlacements.filter {
    $0.value.monitorID == location.monitorID && $0.value.workspaceID == location.workspaceID
  }
  // A suspended sibling keeps this logical column alive after its last visible window closes.
  guard !placements.contains(where: {
    $0.key != windowID && $0.value.column.windows.contains(windowID)
  }) else { return }
  // Columns still reflect the previous fullscreen set; this pass's transitions run after removal.
  let visibleWindowIDs = Set(
    state.monitors[monitorIndex].workspaces[workspaceIndex].columns.flatMap(\.windows)
  ).subtracting(state.nativeFullscreenWindowIDs)
  let originalColumnIndex: Int
  if let placement = placements[windowID] {
    guard !placement.column.windows.contains(where: visibleWindowIDs.contains) else { return }
    originalColumnIndex = placement.columnIndex
  } else {
    // Fullscreen placeholders for floating windows do not occupy a logical tiled column.
    guard !state.nativeFullscreenWindowIDs.contains(windowID) else { return }
    let suspendedColumnIndices = Set(placements.values.filter {
      !$0.column.windows.contains(where: visibleWindowIDs.contains)
    }.map(\.columnIndex))
    originalColumnIndex = suspendedColumnIndices.sorted().reduce(columnIndex) {
      index, suspended in suspended <= index ? index + 1 : index
    }
  }

  for (fullscreenID, placement) in placements where placement.columnIndex > originalColumnIndex {
    state.nativeFullscreenTiledPlacements[fullscreenID] = placement.relocated(
      columnIndex: placement.columnIndex - 1)
  }
}

private func applyWindowIDReplacements(
  _ replacements: [WindowID: WindowID],
  discoveredWindows: [WindowID: Window],
  state: inout RuntimeState
) {
  for (previousID, replacementID) in replacements.sorted(by: {
    $0.key.rawValue < $1.key.rawValue
  }) {
    guard previousID != replacementID,
      state.windows[replacementID] == nil,
      var replacement = discoveredWindows[replacementID],
      let previous = state.windows.removeValue(forKey: previousID)
    else { continue }

    replacement.floating = previous.floating
    replacement.floatingOrigin = previous.floatingOrigin
    replacement.forceTiling = previous.forceTiling
    replacement.intrinsicSize = previous.intrinsicSize
    replacement.minimumTiledWidth = previous.minimumTiledWidth
    replacement.maximumTiledWidth = previous.maximumTiledWidth
    if previous.intrinsicSize {
      replacement.frame.width = previous.frame.width
      replacement.frame.height = previous.frame.height
    }
    state.windows[replacementID] = replacement

    for monitorIndex in state.monitors.indices {
      for workspaceIndex in state.monitors[monitorIndex].workspaces.indices {
        for columnIndex in state.monitors[monitorIndex].workspaces[workspaceIndex]
          .columns.indices
        {
          state.monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex]
            .windows = state.monitors[monitorIndex].workspaces[workspaceIndex]
            .columns[columnIndex].windows.map {
              $0 == previousID ? replacementID : $0
            }
          if let height = state.monitors[monitorIndex].workspaces[workspaceIndex]
            .columns[columnIndex].windowHeights?.removeValue(forKey: previousID)
          {
            state.monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex]
              .windowHeights?[replacementID] = height
          }
        }
        state.monitors[monitorIndex].workspaces[workspaceIndex].floatingWindows =
          state.monitors[monitorIndex].workspaces[workspaceIndex].floatingWindows.map {
            $0 == previousID ? replacementID : $0
          }
        state.monitors[monitorIndex].workspaces[workspaceIndex].scratchpadWindows =
          state.monitors[monitorIndex].workspaces[workspaceIndex].scratchpadWindows?.map {
            $0 == previousID ? replacementID : $0
          }
      }
    }
    state.scratchpadWindowIDs = state.scratchpadWindowIDs.map {
      $0 == previousID ? replacementID : $0
    }
    for windowID in state.windows.keys
    where state.windows[windowID]?.transientOwnerID == previousID {
      state.windows[windowID]?.transientOwnerID = replacementID
    }
    replace(previousID, with: replacementID, in: &state.nativeFullscreenWindowIDs)
    replace(
      previousID,
      with: replacementID,
      in: &state.nativeFullscreenFloatingWindowIDs
    )
    replace(
      previousID,
      with: replacementID,
      in: &state.pendingNativeFullscreenWidthResetWindowIDs
    )
    replace(
      previousID,
      with: replacementID,
      in: &state.nativeFullscreenTiledPlacements
    )
    replace(
      previousID,
      with: replacementID,
      in: &state.suspendedTiledPlacements
    )
  }
}

private func replace(
  _ previousID: WindowID,
  with replacementID: WindowID,
  in windowIDs: inout Set<WindowID>
) {
  guard windowIDs.remove(previousID) != nil else { return }
  windowIDs.insert(replacementID)
}

private func replace(
  _ previousID: WindowID,
  with replacementID: WindowID,
  in placements: inout [WindowID: SuspendedTiledPlacement]
) {
  var replaced: [WindowID: SuspendedTiledPlacement] = [:]
  replaced.reserveCapacity(placements.count)
  for (windowID, placement) in placements {
    var column = placement.column
    column.windows = column.windows.map {
      $0 == previousID ? replacementID : $0
    }
    replaced[windowID == previousID ? replacementID : windowID] = placement.relocated(column: column)
  }
  placements = replaced
}

/// Closing a window that is still the selection it opened with selects the window it was
/// opened from instead of a neighbor.
private func removeClosedWindow(
  _ windowID: WindowID,
  viewports: [MonitorID: Rect],
  state: inout RuntimeState
) {
  var returning: (monitorIndex: Int, workspaceIndex: Int, previous: WindowID)?
  for (monitorIndex, monitor) in state.monitors.enumerated() {
    for (workspaceIndex, workspace) in monitor.workspaces.enumerated()
    where workspace.focusReturn?.opened == windowID && workspace.selectedWindowID == windowID {
      returning = workspace.focusReturn.map { (monitorIndex, workspaceIndex, $0.previous) }
    }
  }
  removeWindowFromEveryWorkspace(windowID, viewports: viewports, state: &state)
  guard let (monitorIndex, workspaceIndex, previous) = returning else { return }
  var workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
  workspace.focusReturn = nil
  restoreSelection(previous, in: &workspace)
  repairWorkspaceScroll(&workspace, settings: state.layout(on: state.monitors[monitorIndex].id))
  state.monitors[monitorIndex].workspaces[workspaceIndex] = workspace
}

func restoreSelection(
  _ windowID: WindowID?,
  in workspace: inout Workspace
) {
  guard let windowID else { return }
  if let floatingIndex = workspace.floatingWindows.firstIndex(of: windowID) {
    workspace.focusedFloatingWindow = floatingIndex
    workspace.focusedLayer = .floating
    return
  }
  guard
    let columnIndex = workspace.columns.firstIndex(where: {
      $0.windows.contains(windowID)
    }),
    let windowIndex = workspace.columns[columnIndex].windows.firstIndex(of: windowID)
  else { return }
  workspace.focusedColumn = columnIndex
  workspace.columns[columnIndex].focusedWindow = windowIndex
  workspace.focusedLayer = .tiled
}
