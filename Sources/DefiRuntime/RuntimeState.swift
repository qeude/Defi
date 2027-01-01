import DefiConfig
import DefiCore
import DefiModel

public typealias WindowLocationMap = [WindowID: (monitorID: MonitorID, workspaceID: WorkspaceID)]

public struct DisconnectedMonitor: Equatable, Codable, Sendable {
  public var activeWorkspace: WorkspaceID

  public init(activeWorkspace: WorkspaceID) {
    self.activeWorkspace = activeWorkspace
  }
}

/// Where a window was when Defi first saw it, with the display area it was in.
public struct OriginalFrame: Equatable, Codable, Sendable {
  var frame: Rect
  var viewport: Rect

  /// The same place in `viewport`, entirely on it, in whole points: rebasing leaves rounding errors.
  public func frame(in viewport: Rect) -> Rect {
    var result = constrainedFloatingFrame(rebasedFloatingFrame(frame, from: self.viewport, to: viewport), to: viewport)
    result.x.round()
    result.y.round()
    return result
  }
}

public struct WorkspaceTopology: Equatable, Codable, Sendable {
  // Optional so snapshots written before stable display identities remain readable.
  public var monitorStableIDs: [MonitorID: String]?
  public var monitorNames: [MonitorID: String]?
  public var workspaceMonitorIDs: [WorkspaceID: [String]]?
  public var workspaceMonitorPositions: [WorkspaceID: Int]?
  public var monitors: [Monitor]
  public var windows: [WindowID: Window]
  public var nextOrdinaryWorkspaceNumber: UInt64
  public var disconnectedMonitors: [MonitorID: DisconnectedMonitor]
  public var nativeFullscreenWindowIDs: Set<WindowID>
  public var nativeFullscreenFloatingWindowIDs: Set<WindowID>
  public var nativeFullscreenTiledPlacements: [WindowID: SuspendedTiledPlacement]
  public var pendingNativeFullscreenWidthResetWindowIDs: Set<WindowID>
  public var suspendedTiledPlacements: [WindowID: SuspendedTiledPlacement]
  // A new key: stores written before floating position memory decode and start empty.
  public var lastFloatingFrames: [WindowID: Rect]?
  // A new key: windows of older stores return to the frame this daemon first sees.
  public var originalFrames: [WindowID: OriginalFrame]?
  // A new key: stores with the former single-entry history decode and start empty.
  public var recentWindowIDs: [WindowID]?
  public var latestWindowID: WindowID?
  /// Written only by a restart's handoff: parked floating windows keep their frames across it.
  public var floatingWindowFrames: [WindowID: Rect]?
  // A new key: stores written before the scratchpad decode and start without one.
  public var scratchpadWindowIDs: [WindowID]?
  // A new key: windows of older stores float on when they leave the scratchpad.
  public var scratchpadStripWindowIDs: Set<WindowID>?
  // A new key: stores written before hidden windows kept their place start with none.
  public var hiddenWindows: [HiddenWindow]?
  // New keys: stores written before display rules start with none.
  public var displayRuleMemories: [WindowID: DisplayRuleMemory]?
  public var pendingDisplayRuleWindowIDs: Set<WindowID>?
  /// Written only by a restart's handoff: the fullscreen placeholder that held the keyboard.
  public var keyedNativeFullscreenWindowID: WindowID?
  // A new key: stores written before the active display was kept start on the first one.
  public var activeMonitorID: MonitorID?

  enum CodingKeys: String, CodingKey {
    case monitorStableIDs
    case monitorNames
    case workspaceMonitorIDs
    case workspaceMonitorPositions
    case monitors
    case windows
    case nextOrdinaryWorkspaceNumber
    case disconnectedMonitors
    case nativeFullscreenWindowIDs
    case nativeFullscreenFloatingWindowIDs
    case nativeFullscreenTiledPlacements
    case pendingNativeFullscreenWidthResetWindowIDs
    case suspendedTiledPlacements
    case lastFloatingFrames
    case originalFrames
    case recentWindowIDs
    case latestWindowID
    case floatingWindowFrames
    case scratchpadWindowIDs
    case scratchpadStripWindowIDs
    case hiddenWindows
    case displayRuleMemories
    case pendingDisplayRuleWindowIDs
    case keyedNativeFullscreenWindowID
    case activeMonitorID
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    monitorStableIDs = try values.decodeIfPresent(
      [MonitorID: String].self, forKey: .monitorStableIDs)
    monitorNames = try values.decodeIfPresent([MonitorID: String].self, forKey: .monitorNames)
    workspaceMonitorIDs = try values.decodeIfPresent(
      [WorkspaceID: StringOrStringList].self, forKey: .workspaceMonitorIDs
    )?.mapValues(\.values)
    workspaceMonitorPositions = try values.decodeIfPresent(
      [WorkspaceID: Int].self, forKey: .workspaceMonitorPositions)
    monitors = try values.decode([Monitor].self, forKey: .monitors)
    windows = try values.decode([WindowID: Window].self, forKey: .windows)
    nextOrdinaryWorkspaceNumber = try values.decode(
      UInt64.self, forKey: .nextOrdinaryWorkspaceNumber)
    disconnectedMonitors = try values.decode(
      [MonitorID: DisconnectedMonitor].self, forKey: .disconnectedMonitors)
    nativeFullscreenWindowIDs = try values.decode(
      Set<WindowID>.self, forKey: .nativeFullscreenWindowIDs)
    nativeFullscreenFloatingWindowIDs = try values.decode(
      Set<WindowID>.self, forKey: .nativeFullscreenFloatingWindowIDs)
    nativeFullscreenTiledPlacements = try values.decode(
      [WindowID: SuspendedTiledPlacement].self, forKey: .nativeFullscreenTiledPlacements)
    pendingNativeFullscreenWidthResetWindowIDs = try values.decode(
      Set<WindowID>.self, forKey: .pendingNativeFullscreenWidthResetWindowIDs)
    suspendedTiledPlacements = try values.decode(
      [WindowID: SuspendedTiledPlacement].self, forKey: .suspendedTiledPlacements)
    lastFloatingFrames = try values.decodeIfPresent(
      [WindowID: Rect].self, forKey: .lastFloatingFrames)
    originalFrames = try values.decodeIfPresent(
      [WindowID: OriginalFrame].self, forKey: .originalFrames)
    recentWindowIDs = try values.decodeIfPresent(
      [WindowID].self, forKey: .recentWindowIDs)
    latestWindowID = try values.decodeIfPresent(WindowID.self, forKey: .latestWindowID)
    floatingWindowFrames = try values.decodeIfPresent(
      [WindowID: Rect].self, forKey: .floatingWindowFrames)
    scratchpadWindowIDs = try values.decodeIfPresent(
      [WindowID].self, forKey: .scratchpadWindowIDs)
    scratchpadStripWindowIDs = try values.decodeIfPresent(
      Set<WindowID>.self, forKey: .scratchpadStripWindowIDs)
    hiddenWindows = try values.decodeIfPresent(
      [HiddenWindow].self, forKey: .hiddenWindows)
    displayRuleMemories = try values.decodeIfPresent(
      [WindowID: DisplayRuleMemory].self, forKey: .displayRuleMemories)
    pendingDisplayRuleWindowIDs = try values.decodeIfPresent(
      Set<WindowID>.self, forKey: .pendingDisplayRuleWindowIDs)
    keyedNativeFullscreenWindowID = try values.decodeIfPresent(
      WindowID.self, forKey: .keyedNativeFullscreenWindowID)
    activeMonitorID = try values.decodeIfPresent(MonitorID.self, forKey: .activeMonitorID)
  }

  public init(state: RuntimeState) {
    monitorStableIDs = state.monitorStableIDs
    monitorNames = state.monitorNames
    workspaceMonitorIDs = state.workspaceMonitorIDs
    workspaceMonitorPositions = state.workspaceMonitorPositions
    monitors = state.monitors
    windows = state.windows
    nextOrdinaryWorkspaceNumber = state.nextOrdinaryWorkspaceNumber
    disconnectedMonitors = state.disconnectedMonitors
    nativeFullscreenWindowIDs = state.nativeFullscreenWindowIDs
    nativeFullscreenFloatingWindowIDs = state.nativeFullscreenFloatingWindowIDs
    nativeFullscreenTiledPlacements = state.nativeFullscreenTiledPlacements
    pendingNativeFullscreenWidthResetWindowIDs =
      state.pendingNativeFullscreenWidthResetWindowIDs
    suspendedTiledPlacements = state.suspendedTiledPlacements
    lastFloatingFrames = state.lastFloatingFrames
    originalFrames = state.originalFrames
    recentWindowIDs = state.recentWindowIDs
    latestWindowID = state.latestWindowID
    scratchpadWindowIDs = state.scratchpadWindowIDs
    scratchpadStripWindowIDs = state.scratchpadStripWindowIDs
    hiddenWindows = state.hiddenWindows
    displayRuleMemories = state.displayRuleMemories
    pendingDisplayRuleWindowIDs = state.pendingDisplayRuleWindowIDs
  }
}

private struct StringOrStringList: Decodable {
  var values: [String]

  init(from decoder: Decoder) throws {
    if let single = try? decoder.singleValueContainer(),
      let value = try? single.decode(String.self)
    {
      values = [value]
    } else {
      values = try [String](from: decoder)
    }
  }
}

public struct RuntimeState: Equatable, Sendable {
  public var monitors: [Monitor]
  public var windows: [WindowID: Window]
  /// The global layout; `layout(on:)` applies a display's overrides.
  public var layout: LayoutSettings
  public var monitorLayouts: [String: MonitorLayoutConfig]
  private var layoutBorderWidth: Double
  /// Display names by monitor, as the last display snapshot reported them.
  public var monitorNames: [MonitorID: String]
  public var windowRules: [Rule]
  public var workspaceNames: [WorkspaceID]
  public var defaultWorkspace: WorkspaceID?
  public var workspaceMonitorPositions: [WorkspaceID: Int]
  public var workspaceMonitorIDs: [WorkspaceID: [String]]
  public var monitorStableIDs: [MonitorID: String]
  public var nextOrdinaryWorkspaceNumber: UInt64
  public var disconnectedMonitors: [MonitorID: DisconnectedMonitor]
  public var nativeFullscreenWindowIDs: Set<WindowID>
  public var nativeFullscreenFloatingWindowIDs: Set<WindowID>
  public var nativeFullscreenTiledPlacements: [WindowID: SuspendedTiledPlacement]
  public var pendingNativeFullscreenWidthResetWindowIDs: Set<WindowID>
  public var suspendedTiledPlacements: [WindowID: SuspendedTiledPlacement]
  /// Where each window last sat while floating, restored when it leaves the strip again.
  public var lastFloatingFrames: [WindowID: Rect] = [:]
  /// Where quitting returns each tiled window.
  public internal(set) var originalFrames: [WindowID: OriginalFrame] = [:]
  public var reservedEdgesByMonitor: [MonitorID: ReservedEdges]
  /// Managed windows by latest committed focus, the current one first.
  public var recentWindowIDs: [WindowID] = []
  /// Windows opened moments ago whose rules may still match a title the app sets late.
  public var lateTitleRuleCandidates: [WindowID: LateTitleRuleCandidate] = [:]
  /// When the windows opened moments ago were discovered: they count as opened together with the next one.
  public var recentOpenings: [WindowID: Double] = [:]
  /// The highest window ID discovered this login session. WindowServer numbers windows in
  /// increasing order, so a window returning from minimize, hide, or a restart is never above it.
  public var latestWindowID: WindowID?
  /// The scratchpad's windows, shown as floating windows or parked in `Workspace.scratchpadWindows`.
  public var scratchpadWindowIDs: [WindowID] = []
  /// Those that joined it from the strip, where they return when taken out.
  var scratchpadStripWindowIDs: Set<WindowID> = []
  /// Minimized windows and those of hidden apps, oldest first, with the place each returns to.
  public var hiddenWindows: [HiddenWindow] = []
  var displayRuleMemories: [WindowID: DisplayRuleMemory] = [:]
  /// Windows whose display rules changed and are not applied yet.
  var pendingDisplayRuleWindowIDs: Set<WindowID> = []

  public init(config: Config) {
    self.monitors = []
    self.windows = [:]
    self.layout = LayoutSettings(config: config)
    self.monitorLayouts = config.layout.monitors
    self.layoutBorderWidth = LayoutSettings.borderWidth(in: config)
    self.monitorNames = [:]
    self.windowRules = config.rules
    self.workspaceNames = config.workspaces.names.map(WorkspaceID.init(rawValue:))
    self.defaultWorkspace = config.workspaces.defaultName.map(WorkspaceID.init(rawValue:))
    self.workspaceMonitorPositions = Self.workspaceMap(config.workspaces.monitors)
    self.workspaceMonitorIDs = Self.workspaceMap(config.workspaces.monitorIDs)
    self.monitorStableIDs = [:]
    self.nextOrdinaryWorkspaceNumber = 1
    self.disconnectedMonitors = [:]
    self.nativeFullscreenWindowIDs = []
    self.nativeFullscreenFloatingWindowIDs = []
    self.nativeFullscreenTiledPlacements = [:]
    self.pendingNativeFullscreenWidthResetWindowIDs = []
    self.suspendedTiledPlacements = [:]
    self.reservedEdgesByMonitor = [:]
  }

  private static func workspaceMap<Value>(_ raw: [String: Value]) -> [WorkspaceID: Value] {
    Dictionary(uniqueKeysWithValues: raw.map { (WorkspaceID(rawValue: $0.key), $0.value) })
  }

  private func configuredAffinity(for workspaceID: WorkspaceID, primaryMonitorID: MonitorID) -> MonitorID? {
    // Listed workspaces stay pending so every topology change reevaluates their display priority.
    if workspaceMonitorIDs[workspaceID] != nil { return nil }
    return (workspaceMonitorPositions[workspaceID] ?? 1) == 1 ? primaryMonitorID : nil
  }

  public init(config: Config, topology: WorkspaceTopology?) {
    self.init(config: config)
    guard let topology else { return }
    monitorStableIDs = topology.monitorStableIDs ?? [:]
    monitorNames = topology.monitorNames ?? [:]
    monitors = topology.monitors
    windows = topology.windows
    nextOrdinaryWorkspaceNumber = topology.nextOrdinaryWorkspaceNumber
    disconnectedMonitors = topology.disconnectedMonitors
    nativeFullscreenWindowIDs = topology.nativeFullscreenWindowIDs
    nativeFullscreenFloatingWindowIDs = topology.nativeFullscreenFloatingWindowIDs
    nativeFullscreenTiledPlacements = topology.nativeFullscreenTiledPlacements
    pendingNativeFullscreenWidthResetWindowIDs =
      topology.pendingNativeFullscreenWidthResetWindowIDs
    suspendedTiledPlacements = topology.suspendedTiledPlacements
    lastFloatingFrames = topology.lastFloatingFrames ?? [:]
    originalFrames = topology.originalFrames ?? [:]
    recentWindowIDs = topology.recentWindowIDs ?? []
    latestWindowID = topology.latestWindowID
    scratchpadWindowIDs = topology.scratchpadWindowIDs ?? []
    scratchpadStripWindowIDs = topology.scratchpadStripWindowIDs ?? []
    hiddenWindows = topology.hiddenWindows ?? []
    displayRuleMemories = topology.displayRuleMemories ?? [:]
    pendingDisplayRuleWindowIDs = topology.pendingDisplayRuleWindowIDs ?? []
    clearChangedWorkspaceAffinities(
      previousIDs: topology.workspaceMonitorIDs ?? workspaceMonitorIDs,
      nextIDs: workspaceMonitorIDs,
      previousPositions: topology.workspaceMonitorPositions ?? workspaceMonitorPositions,
      nextPositions: workspaceMonitorPositions
    )
    reconcileConfiguredWorkspaces()
  }

  /// The layout for a monitor, with its display's overrides applied over the global
  /// layout. A display without an override, or a monitor whose name is unknown, uses
  /// the global layout.
  public func layout(on monitorID: MonitorID?) -> LayoutSettings {
    guard let name = monitorID.flatMap({ monitorNames[$0] }),
      let override = monitorLayouts.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
    else { return layout }
    var result = layout
    if let width = override.defaultColumnWidth { result.defaultColumnWidth = width }
    if let presets = override.presetColumnWidths { result.presetColumnWidths = presets }
    if let gap = override.outerTopGap { result.outerTopGap = gap + layoutBorderWidth }
    if let gap = override.outerRightGap { result.outerRightGap = gap + layoutBorderWidth }
    if let gap = override.outerBottomGap { result.outerBottomGap = gap + layoutBorderWidth }
    if let gap = override.outerLeftGap { result.outerLeftGap = gap + layoutBorderWidth }
    return result
  }

  public var topology: WorkspaceTopology {
    WorkspaceTopology(state: self)
  }

  @discardableResult
  public mutating func applyConfiguration(_ config: Config) -> Bool {
    let previous = self
    let nextWorkspaceNames = config.workspaces.names.map(WorkspaceID.init(rawValue:))
    let nextWorkspaceMonitorPositions = Self.workspaceMap(config.workspaces.monitors)
    let nextWorkspaceMonitorIDs = Self.workspaceMap(config.workspaces.monitorIDs)
    let workspacesChanged = workspaceNames != nextWorkspaceNames
      || workspaceMonitorPositions != nextWorkspaceMonitorPositions
      || workspaceMonitorIDs != nextWorkspaceMonitorIDs

    clearChangedWorkspaceAffinities(
      previousIDs: workspaceMonitorIDs, nextIDs: nextWorkspaceMonitorIDs,
      previousPositions: workspaceMonitorPositions, nextPositions: nextWorkspaceMonitorPositions
    )
    layout = LayoutSettings(config: config)
    monitorLayouts = config.layout.monitors
    layoutBorderWidth = LayoutSettings.borderWidth(in: config)
    windowRules = config.rules
    workspaceNames = nextWorkspaceNames
    defaultWorkspace = config.workspaces.defaultName.map(WorkspaceID.init(rawValue:))
    workspaceMonitorPositions = nextWorkspaceMonitorPositions
    workspaceMonitorIDs = nextWorkspaceMonitorIDs
    if workspacesChanged { reconcileConfiguredWorkspaces() }
    let reflows =
      previous.layout.requiresImmediateReflow(comparedTo: layout)
      || monitors.contains { monitor in
        previous.layout(on: monitor.id).requiresImmediateReflow(comparedTo: layout(on: monitor.id))
      }
    return workspacesChanged || reflows
  }

  private mutating func clearChangedWorkspaceAffinities(
    previousIDs: [WorkspaceID: [String]], nextIDs: [WorkspaceID: [String]],
    previousPositions: [WorkspaceID: Int], nextPositions: [WorkspaceID: Int]
  ) {
    for monitorIndex in monitors.indices {
      for workspaceIndex in monitors[monitorIndex].workspaces.indices {
        let id = monitors[monitorIndex].workspaces[workspaceIndex].id
        if previousIDs[id] != nextIDs[id]
          || previousPositions[id] != nextPositions[id]
        {
          monitors[monitorIndex].workspaces[workspaceIndex].affinity = nil
        }
      }
    }
  }

  public mutating func attachMonitor(_ monitorID: MonitorID) {
    attachMonitor(monitorID, previousViewports: [:], nextViewports: [:])
  }

  private mutating func attachMonitor(
    _ monitorID: MonitorID,
    previousViewports: [MonitorID: Rect],
    nextViewports: [MonitorID: Rect]
  ) {
    guard !monitors.contains(where: { $0.id == monitorID }) else { return }
    var workspaces: [Workspace] = []
    if monitors.isEmpty {
      workspaces = workspaceNames.enumerated().map { index, id in
        Workspace(id: id, kind: .named, affinity: configuredAffinity(for: id, primaryMonitorID: monitorID),
          affinityPosition: index)
      }
    }
    let trailing = makeOrdinaryWorkspace(kind: .trailing, affinity: monitorID, affinityPosition: workspaces.count)
    workspaces.append(trailing)
    monitors.append(Monitor(
      id: monitorID, workspaces: workspaces,
      activeWorkspace: defaultWorkspace.flatMap { defaultID in
        workspaces.contains(where: { $0.id == defaultID }) ? defaultID : nil
      } ?? trailing.id
    ))
    let returningIDs = adoptReturningAffinities(for: monitorID)
    restoreAffinedWorkspaces(to: monitorID, previousViewports: previousViewports, nextViewports: nextViewports)
    redistributeConfiguredNamedWorkspaces(
      previousViewports: previousViewports, nextViewports: nextViewports)
    restoreActiveWorkspace(on: monitorID, returningIDs: returningIDs)
    maintainWorkspaceLifecycle()
  }

  /// Gives the workspaces of a display that returned under a new identifier that identifier,
  /// and returns its old ones.
  private mutating func adoptReturningAffinities(for monitorID: MonitorID) -> [MonitorID] {
    let returningIDs = monitorStableIDs[monitorID].map { returningStableID in
      monitorStableIDs.compactMap { $0.value == returningStableID && $0.key != monitorID ? $0.key : nil }
    } ?? []
    for sourceID in returningIDs {
      for monitorIndex in monitors.indices {
        for workspaceIndex in monitors[monitorIndex].workspaces.indices
        where monitors[monitorIndex].workspaces[workspaceIndex].affinity == sourceID {
          monitors[monitorIndex].workspaces[workspaceIndex].affinity = monitorID
        }
      }
    }
    return returningIDs
  }

  /// Shows the workspace a returning display showed when it left.
  private mutating func restoreActiveWorkspace(on monitorID: MonitorID, returningIDs: [MonitorID]) {
    let disconnected = disconnectedMonitors.removeValue(forKey: monitorID)
      ?? returningIDs.first(where: { disconnectedMonitors[$0] != nil }).flatMap { disconnectedMonitors.removeValue(forKey: $0) }
    if let disconnected,
      let index = monitors.firstIndex(where: { $0.id == monitorID }),
      monitors[index].workspaces.contains(where: { $0.id == disconnected.activeWorkspace })
    {
      // A new Monitor, not a write, so the restore records no visit.
      monitors[index] = Monitor(
        id: monitorID, workspaces: monitors[index].workspaces, activeWorkspace: disconnected.activeWorkspace
      )
    }
  }

  public mutating func retainMonitors(
    _ monitorIDs: [MonitorID],
    previousViewports: [MonitorID: Rect] = [:],
    nextViewports: [MonitorID: Rect] = [:],
    stableIDs: [MonitorID: String] = [:],
    names: [MonitorID: String] = [:],
    keyboardWindowID: WindowID? = nil
  ) {
    guard !monitorIDs.isEmpty else { return }
    noteDisplayRuleChanges(connecting: monitorIDs.compactMap { names[$0] ?? monitorNames[$0] })
    monitorStableIDs.merge(stableIDs) { _, next in next }
    monitorNames.merge(names) { _, next in next }
    let initialPrimaryTransfer = monitors.count == 1 && monitorIDs.count > 1
      && monitorIDs.contains(monitors[0].id)
      && monitorIDs.first != monitors[0].id
      && disconnectedMonitors[monitorIDs[0]] == nil
      && !monitors[0].workspaces.contains(where: { $0.affinity == monitorIDs[0] })
    let previousActiveWorkspace = initialPrimaryTransfer ? monitors[0].activeWorkspace : nil
    if initialPrimaryTransfer {
      for index in monitors[0].workspaces.indices {
        let workspace = monitors[0].workspaces[index]
        guard workspace.kind != .trailing,
          workspace.affinity == monitors[0].id,
          workspaceMonitorPositions[workspace.id] == nil
            && workspaceMonitorIDs[workspace.id] == nil
        else { continue }
        monitors[0].workspaces[index].affinity = monitorIDs[0]
      }
    }
    for monitorIndex in monitors.indices
    where monitorIDs.contains(monitors[monitorIndex].id) {
      let monitorID = monitors[monitorIndex].id
      guard let previousWidth = previousViewports[monitorID]?.width,
        let nextWidth = nextViewports[monitorID]?.width
      else {
        continue
      }
      scalePixelWidths(
        in: &monitors[monitorIndex],
        by: nextWidth / max(previousWidth, 1)
      )
      scaleSuspendedPlacements(
        on: monitorID,
        by: nextWidth / max(previousWidth, 1)
      )
    }
    let removed = monitors.filter { !monitorIDs.contains($0.id) }
    monitors.removeAll { !monitorIDs.contains($0.id) }
    let replacesEveryMonitor = monitors.isEmpty && !removed.isEmpty
    for monitor in removed {
      disconnectedMonitors[monitor.id] = DisconnectedMonitor(
        activeWorkspace: monitor.activeWorkspace
      )
    }
    if monitors.isEmpty, let firstMonitorID = monitorIDs.first {
      if removed.isEmpty {
        attachMonitor(
          firstMonitorID,
          previousViewports: previousViewports,
          nextViewports: nextViewports
        )
      } else {
        let trailing = makeOrdinaryWorkspace(
          kind: .trailing,
          affinity: firstMonitorID,
          affinityPosition: 0
        )
        monitors.append(
          Monitor(
            id: firstMonitorID,
            workspaces: [trailing],
            activeWorkspace: trailing.id
          )
        )
      }
    }
    guard let fallbackIndex = monitors.indices.first else { return }
    for monitor in removed {
      let widthScale = displayWidthScale(
        from: monitor.id, to: monitors[fallbackIndex].id,
        sourceViewport: previousViewports[monitor.id], targetViewport: nextViewports[monitors[fallbackIndex].id])
      for var workspace in monitor.workspaces {
        if workspace.kind == .trailing && workspace.isEmpty && workspace.scratchpadWindows == nil {
          continue
        }
        if workspace.affinity == nil && workspaceMonitorIDs[workspace.id] == nil {
          workspace.affinity = monitor.id
        }
        widthScale.apply(to: &workspace)
        migrateSuspendedPlacements(
          from: monitor.id,
          to: monitors[fallbackIndex].id,
          workspaceID: workspace.id,
          columnOffset: 0,
          widthScale: widthScale
        )
        insertBeforeTrailing(workspace, in: fallbackIndex)
        for windowID in workspace.columns.flatMap(\.windows) + workspace.floatingWindows {
          windows[windowID]?.monitorID = monitors[fallbackIndex].id
        }
      }
    }
    if replacesEveryMonitor {
      // The fallback already holds every workspace, so it is not attached like the others.
      let fallbackID = monitors[fallbackIndex].id
      restoreActiveWorkspace(on: fallbackID, returningIDs: adoptReturningAffinities(for: fallbackID))
    }
    monitors.sort {
      (monitorIDs.firstIndex(of: $0.id) ?? .max)
        < (monitorIDs.firstIndex(of: $1.id) ?? .max)
    }
    for monitorID in monitorIDs where !monitors.contains(where: { $0.id == monitorID }) {
      attachMonitor(
        monitorID,
        previousViewports: previousViewports.merging(nextViewports) { _, next in next },
        nextViewports: nextViewports
      )
    }
    monitors.sort {
      (monitorIDs.firstIndex(of: $0.id) ?? .max)
        < (monitorIDs.firstIndex(of: $1.id) ?? .max)
    }
    redistributeConfiguredNamedWorkspaces(
      previousViewports: previousViewports, nextViewports: nextViewports)
    if let previousActiveWorkspace,
      monitors[0].workspaces.contains(where: { $0.id == previousActiveWorkspace })
    {
      monitors[0].activeWorkspace = previousActiveWorkspace
    }
    applyPendingDisplayRules(keyboardWindowID: keyboardWindowID)
    maintainWorkspaceLifecycle()
    forgetReplacedDisplayIDs()
  }

  /// macOS can give a display a new identifier each time it connects.
  private mutating func forgetReplacedDisplayIDs() {
    let connected = Set(monitors.map(\.id))
    for monitorID in connected {
      guard let stableID = monitorStableIDs[monitorID],
        monitors.count(where: { monitorStableIDs[$0.id] == stableID }) == 1 else { continue }
      for oldID in monitorStableIDs.filter({ $0.value == stableID && !connected.contains($0.key) }).keys {
        for index in hiddenWindows.indices where hiddenWindows[index].monitorID == oldID {
          hiddenWindows[index].monitorID = monitorID
        }
        monitorStableIDs[oldID] = nil
        monitorNames[oldID] = nil
        disconnectedMonitors[oldID] = nil
        if let edges = reservedEdgesByMonitor.removeValue(forKey: oldID) {
          reservedEdgesByMonitor[monitorID] = reservedEdgesByMonitor[monitorID] ?? edges
        }
      }
    }
  }

  public mutating func maintainWorkspaceLifecycle() {
    // A window tiled again, by `toggle-floating` or a rule, leaves the scratchpad.
    scratchpadWindowIDs.removeAll { windows[$0]?.floating != true }
    scratchpadStripWindowIDs.formIntersection(scratchpadWindowIDs + hiddenWindows.map(\.window.id))
    for monitorIndex in monitors.indices {
      carryPinnedColumns(on: monitorIndex)
      carryScratchpadWindows(on: monitorIndex)
      for workspaceIndex in monitors[monitorIndex].workspaces.indices {
        normalizeColumnPins(&monitors[monitorIndex].workspaces[workspaceIndex])
        let workspace = monitors[monitorIndex].workspaces[workspaceIndex]
        if let focusReturn = workspace.focusReturn, focusReturn.opened != workspace.selectedWindowID {
          monitors[monitorIndex].workspaces[workspaceIndex].focusReturn = nil
        }
      }
      for workspaceIndex in monitors[monitorIndex].workspaces.indices
      where monitors[monitorIndex].workspaces[workspaceIndex].kind == .trailing
        && !holdsOnlyCarriedWindows(monitors[monitorIndex].workspaces[workspaceIndex])
      {
        monitors[monitorIndex].workspaces[workspaceIndex].kind = .ordinary
      }
      let activeWorkspace = monitors[monitorIndex].activeWorkspace
      monitors[monitorIndex].workspaces.removeAll {
        $0.kind == .ordinary && $0.isEmpty && $0.id != activeWorkspace
      }
      let trailingIndices = monitors[monitorIndex].workspaces.indices.filter {
        monitors[monitorIndex].workspaces[$0].kind == .trailing
      }
      if trailingIndices.isEmpty {
        monitors[monitorIndex].workspaces.append(
          makeOrdinaryWorkspace(
            kind: .trailing,
            affinity: monitors[monitorIndex].id,
            affinityPosition: monitors[monitorIndex].workspaces.count
          )
        )
      } else {
        let kept = trailingIndices.last!
        let trailing = monitors[monitorIndex].workspaces[kept]
        monitors[monitorIndex].workspaces.remove(at: kept)
        monitors[monitorIndex].workspaces.removeAll { $0.kind == .trailing }
        monitors[monitorIndex].workspaces.append(trailing)
      }
      if !monitors[monitorIndex].workspaces.contains(where: {
        $0.id == monitors[monitorIndex].activeWorkspace
      }) {
        monitors[monitorIndex].activeWorkspace = monitors[monitorIndex].workspaces.last!.id
      }
      updateAffinityPositions(on: monitorIndex)
    }
  }

  /// A display's pinned columns ride its active workspace; a workspace's own stay in it. Any other
  /// workspace's pin, such as one migrated after display loss, joins the strip when the
  /// active workspace already has one at that edge.
  private mutating func carryPinnedColumns(on monitorIndex: Int) {
    guard let activeIndex = monitors[monitorIndex].workspaces.firstIndex(where: {
      $0.id == monitors[monitorIndex].activeWorkspace
    }) else { return }
    let settings = layout(on: monitors[monitorIndex].id)
    for workspaceIndex in monitors[monitorIndex].workspaces.indices where workspaceIndex != activeIndex {
      for edge in ColumnPin.display {
        if let kept = pinnedColumnIndices(monitors[monitorIndex].workspaces[workspaceIndex].columns)[edge],
          pinnedColumnIndices(monitors[monitorIndex].workspaces[activeIndex].columns)[edge] != nil
        {
          monitors[monitorIndex].workspaces[workspaceIndex].columns[kept].pin = nil
        } else if let column = removePinnedColumn(edge, from: &monitors[monitorIndex].workspaces[workspaceIndex]) {
          insertPinnedColumn(
            column, into: &monitors[monitorIndex].workspaces[activeIndex], settings: settings)
        }
      }
    }
  }

  /// A shown scratchpad belongs to no workspace either, so it rides the active one. Parked
  /// windows are parked wherever they live: they leave only a workspace about to go.
  private mutating func carryScratchpadWindows(on monitorIndex: Int) {
    guard !scratchpadWindowIDs.isEmpty,
      let activeIndex = monitors[monitorIndex].workspaces.firstIndex(where: {
        $0.id == monitors[monitorIndex].activeWorkspace
      })
    else { return }
    let lastTrailingIndex = monitors[monitorIndex].workspaces.lastIndex { $0.kind == .trailing }
    let settings = layout(on: monitors[monitorIndex].id)
    for workspaceIndex in monitors[monitorIndex].workspaces.indices where workspaceIndex != activeIndex {
      let workspace = monitors[monitorIndex].workspaces[workspaceIndex]
      let shown = workspace.floatingWindows.filter(scratchpadWindowIDs.contains)
      let leaving =
        (workspace.kind == .ordinary && workspace.columns.isEmpty && workspace.floatingWindows == shown)
        || (workspace.kind == .trailing && workspaceIndex != lastTrailingIndex)
      let hidden = leaving ? workspace.scratchpadWindows ?? [] : []
      for windowID in shown + hidden {
        removeWindow(windowID, from: &monitors[monitorIndex].workspaces[workspaceIndex], settings: settings)
      }
      monitors[monitorIndex].workspaces[activeIndex].floatingWindows += shown
      if !hidden.isEmpty {
        monitors[monitorIndex].workspaces[activeIndex].scratchpadWindows =
          (monitors[monitorIndex].workspaces[activeIndex].scratchpadWindows ?? []) + hidden
      }
    }
  }

  /// True when the workspace holds nothing but what rides the active workspace: its monitor's
  /// pinned columns and scratchpad windows. The lifecycle counts such a workspace as empty.
  public func holdsOnlyCarriedWindows(_ workspace: Workspace) -> Bool {
    workspace.columns.allSatisfy { $0.pin?.staysOnWorkspace == false }
      && workspace.floatingWindows.allSatisfy(scratchpadWindowIDs.contains)
  }

  public func workspaceLocation(
    for workspaceID: WorkspaceID
  ) -> (monitorIndex: Int, workspaceIndex: Int)? {
    for monitorIndex in monitors.indices {
      if let workspaceIndex = monitors[monitorIndex].workspaces.firstIndex(where: {
        $0.id == workspaceID
      }) {
        return (monitorIndex, workspaceIndex)
      }
    }
    return nil
  }

  public func resolveWorkspaceTarget(
    _ target: WorkspaceTarget,
    on monitorIndex: Int
  ) -> (monitorIndex: Int, workspaceIndex: Int)? {
    switch target {
    case .named(let name):
      return workspaceLocation(for: WorkspaceID(rawValue: name))
    case .position(let position):
      guard position > 0,
        monitors.indices.contains(monitorIndex),
        !monitors[monitorIndex].workspaces.isEmpty
      else { return nil }
      return (monitorIndex, min(position - 1, monitors[monitorIndex].workspaces.count - 1))
    case .relative(let direction):
      guard monitors.indices.contains(monitorIndex),
        let active = monitors[monitorIndex].workspaces.firstIndex(where: {
          $0.id == monitors[monitorIndex].activeWorkspace
        })
      else { return nil }
      let targetIndex: Int
      switch direction {
      case .up:
        targetIndex = max(active - 1, 0)
      case .down:
        targetIndex = min(active + 1, monitors[monitorIndex].workspaces.count - 1)
      default:
        return nil
      }
      return (monitorIndex, targetIndex)
    case .lastActive:
      guard monitors.indices.contains(monitorIndex),
        let active = monitors[monitorIndex].workspaces.firstIndex(where: {
          $0.id == monitors[monitorIndex].activeWorkspace
        })
      else { return nil }
      // A previous workspace that is gone, moved away, or already active means stay.
      let previous = monitors[monitorIndex].previousWorkspace.flatMap { id in
        monitors[monitorIndex].workspaces.firstIndex(where: { $0.id == id })
      }
      return (monitorIndex, previous ?? active)
    }
  }

  public mutating func refreshAffinityPositions(on monitorIndex: Int) {
    guard monitors.indices.contains(monitorIndex) else { return }
    updateAffinityPositions(on: monitorIndex)
  }

  private mutating func makeOrdinaryWorkspace(
    kind: WorkspaceKind,
    affinity: MonitorID,
    affinityPosition: Int
  ) -> Workspace {
    let id = WorkspaceID(
      rawValue: "\(WorkspaceID.dynamicPrefix)\(nextOrdinaryWorkspaceNumber)"
    )
    nextOrdinaryWorkspaceNumber &+= 1
    return Workspace(
      id: id,
      kind: kind,
      affinity: affinity,
      affinityPosition: affinityPosition
    )
  }

  /// Inserts an ordinary workspace at `index`. At or past the trailing workspace, reuses it
  /// instead, so the monitor never holds two empty workspaces.
  public mutating func insertOrdinaryWorkspace(at index: Int, on monitorIndex: Int) -> WorkspaceID {
    let workspaces = monitors[monitorIndex].workspaces
    if let trailing = workspaces.firstIndex(where: { $0.kind == .trailing }), index >= trailing {
      return workspaces[trailing].id
    }
    let workspace = makeOrdinaryWorkspace(
      kind: .ordinary, affinity: monitors[monitorIndex].id, affinityPosition: index)
    monitors[monitorIndex].workspaces.insert(workspace, at: min(max(index, 0), workspaces.count))
    return workspace.id
  }

  private mutating func insertBeforeTrailing(_ workspace: Workspace, in monitorIndex: Int) {
    let index =
      monitors[monitorIndex].workspaces.firstIndex(where: {
        $0.kind == .trailing
      }) ?? monitors[monitorIndex].workspaces.count
    monitors[monitorIndex].workspaces.insert(workspace, at: index)
  }

  private mutating func restoreAffinedWorkspaces(
    to monitorID: MonitorID,
    previousViewports: [MonitorID: Rect],
    nextViewports: [MonitorID: Rect]
  ) {
    guard let targetIndex = monitors.firstIndex(where: { $0.id == monitorID }) else { return }
    var returning: [(Workspace, MonitorID)] = []
    for sourceIndex in monitors.indices.reversed() where sourceIndex != targetIndex {
      for workspaceIndex in monitors[sourceIndex].workspaces.indices.reversed() {
        let workspace = monitors[sourceIndex].workspaces[workspaceIndex]
        guard workspace.affinity == monitorID,
          workspace.kind != .trailing
        else { continue }
        returning.append((workspace, monitors[sourceIndex].id))
        monitors[sourceIndex].workspaces.remove(at: workspaceIndex)
      }
    }
    for (var workspace, sourceID) in returning.sorted(by: {
      $0.0.affinityPosition < $1.0.affinityPosition
    }) {
      let widthScale = displayWidthScale(
        from: sourceID, to: monitorID,
        sourceViewport: previousViewports[sourceID], targetViewport: nextViewports[monitorID])
      widthScale.apply(to: &workspace)
      insertBeforeTrailing(workspace, in: targetIndex)
      for windowID in workspace.columns.flatMap(\.windows) + workspace.floatingWindows {
        windows[windowID]?.monitorID = monitorID
      }
      migrateSuspendedPlacements(
        from: sourceID,
        to: monitorID,
        workspaceID: workspace.id,
        columnOffset: 0,
        widthScale: widthScale
      )
    }
  }

  private mutating func redistributeConfiguredNamedWorkspaces(
    previousViewports: [MonitorID: Rect] = [:],
    nextViewports: [MonitorID: Rect] = [:]
  ) {
    for workspaceID in workspaceNames {
      guard let location = workspaceLocation(for: workspaceID) else { continue }
      let workspace = monitors[location.monitorIndex].workspaces[location.workspaceIndex]
      let affinity = workspace.affinity
      let targetIndex: Int
      if let affinity {
        guard let connected = monitors.firstIndex(where: { $0.id == affinity }) else {
          continue
        }
        targetIndex = connected
      } else if workspaceMonitorIDs[workspaceID] != nil {
        guard let connected = firstConnectedMonitor(for: workspaceID) else { continue }
        targetIndex = connected
      } else {
        let targetPosition = workspaceMonitorPositions[workspaceID] ?? 1
        guard monitors.indices.contains(targetPosition - 1) else { continue }
        targetIndex = targetPosition - 1
      }
      if location.monitorIndex != targetIndex {
        let wasActive = monitors[location.monitorIndex].activeWorkspace == workspaceID
        let sourceMonitorID = monitors[location.monitorIndex].id
        let targetMonitorID = monitors[targetIndex].id
        let widthScale = displayWidthScale(
          from: sourceMonitorID, to: targetMonitorID,
          sourceViewport: nextViewports[sourceMonitorID] ?? previousViewports[sourceMonitorID],
          targetViewport: nextViewports[targetMonitorID] ?? previousViewports[targetMonitorID])
        var workspace = monitors[location.monitorIndex].workspaces.remove(
          at: location.workspaceIndex
        )
        widthScale.apply(to: &workspace)
        insertBeforeTrailing(workspace, in: targetIndex)
        for windowID in workspace.columns.flatMap(\.windows) + workspace.floatingWindows {
          windows[windowID]?.monitorID = targetMonitorID
        }
        migrateSuspendedPlacements(
          from: sourceMonitorID, to: targetMonitorID, workspaceID: workspaceID,
          columnOffset: 0, widthScale: widthScale)
        if wasActive { monitors[targetIndex].activeWorkspace = workspaceID }
      }
      if let final = workspaceLocation(for: workspaceID),
        workspace.affinity != nil || workspaceMonitorIDs[workspaceID] == nil
      {
        monitors[final.monitorIndex].workspaces[final.workspaceIndex].affinity =
          monitors[targetIndex].id
      }
    }
  }

  private func firstConnectedMonitor(for workspaceID: WorkspaceID) -> Int? {
    guard let identifiers = workspaceMonitorIDs[workspaceID] else { return nil }
    for identifier in identifiers {
      if let index = monitors.firstIndex(where: { monitorStableIDs[$0.id] == identifier }) {
        return index
      }
    }
    return nil
  }

  private mutating func reconcileConfiguredWorkspaces() {
    let configured = Set(workspaceNames)
    for monitorIndex in monitors.indices {
      for workspaceIndex in monitors[monitorIndex].workspaces.indices.reversed() {
        let workspace = monitors[monitorIndex].workspaces[workspaceIndex]
        guard workspace.kind == .named, !configured.contains(workspace.id) else { continue }
        if workspace.isEmpty && workspace.id != monitors[monitorIndex].activeWorkspace {
          monitors[monitorIndex].workspaces.remove(at: workspaceIndex)
        } else {
          monitors[monitorIndex].workspaces[workspaceIndex].kind = .ordinary
          monitors[monitorIndex].workspaces[workspaceIndex].name = nil
        }
      }
    }
    if let primaryIndex = monitors.indices.first {
      for workspaceID in workspaceNames {
        if let location = workspaceLocation(for: workspaceID) {
          monitors[location.monitorIndex].workspaces[location.workspaceIndex].kind = .named
          monitors[location.monitorIndex].workspaces[location.workspaceIndex].name =
            workspaceID.rawValue
          continue
        }
        let workspace = Workspace(
          id: workspaceID, kind: .named,
          affinity: configuredAffinity(for: workspaceID, primaryMonitorID: monitors[primaryIndex].id),
          affinityPosition: monitors[primaryIndex].workspaces.count
        )
        insertBeforeTrailing(workspace, in: primaryIndex)
      }
    }
    redistributeConfiguredNamedWorkspaces()
    maintainWorkspaceLifecycle()
  }

  private mutating func updateAffinityPositions(on monitorIndex: Int) {
    let monitorID = monitors[monitorIndex].id
    for workspaceIndex in monitors[monitorIndex].workspaces.indices
    where monitors[monitorIndex].workspaces[workspaceIndex].affinity == monitorID {
      monitors[monitorIndex].workspaces[workspaceIndex].affinityPosition = workspaceIndex
    }
  }

  private mutating func mapSuspendedPlacements(_ transform: (SuspendedTiledPlacement) -> SuspendedTiledPlacement) {
    for windowID in suspendedTiledPlacements.keys {
      suspendedTiledPlacements[windowID] = suspendedTiledPlacements[windowID].map(transform)
    }
    for windowID in nativeFullscreenTiledPlacements.keys {
      nativeFullscreenTiledPlacements[windowID] = nativeFullscreenTiledPlacements[windowID].map(transform)
    }
  }

  private mutating func scaleSuspendedPlacements(on monitorID: MonitorID, by scale: Double) {
    mapSuspendedPlacements { $0.monitorID == monitorID ? $0.scaled(by: scale) : $0 }
  }

  private mutating func migrateSuspendedPlacements(
    from sourceMonitorID: MonitorID, to targetMonitorID: MonitorID,
    workspaceID: WorkspaceID, columnOffset: Int, widthScale: DisplayWidthScale
  ) {
    mapSuspendedPlacements { placement in
      guard placement.monitorID == sourceMonitorID, placement.workspaceID == workspaceID else { return placement }
      var column = placement.column
      widthScale.apply(to: &column)
      return placement.relocated(
        monitorID: targetMonitorID, columnIndex: columnOffset + placement.columnIndex, column: column)
    }
  }

  public func monitorID(containing windowID: WindowID) -> MonitorID? {
    location(containing: windowID)?.monitorID
  }

  /// Records a window that holds both native focus and the selection. Closed windows
  /// leave the history then, so it never steps back to a window that is gone.
  public mutating func recordCommittedFocus(_ windowID: WindowID) {
    guard recentWindowIDs.first != windowID else { return }
    recentWindowIDs.removeAll { $0 == windowID || windows[$0] == nil }
    recentWindowIDs.insert(windowID, at: 0)
  }

  /// The window `focus-window-previous` focuses: the latest one before the current
  /// that is still managed in a workspace.
  public var previousFocusedWindowTarget: WindowID? {
    recentWindowIDs.dropFirst().first { location(containing: $0) != nil }
  }

  /// The windows the recent windows switcher lists: by latest committed focus, then
  /// the others in monitor, workspace, and column order.
  public var recentWindowCandidates: [WindowID] {
    let locations = windowLocationMap()
    var listed = Set<WindowID>()
    var result = recentWindowIDs.filter { locations[$0] != nil && listed.insert($0).inserted }
    for monitor in monitors {
      for workspace in monitor.workspaces {
        for windowID in workspace.columns.flatMap(\.windows) + workspace.floatingWindows
        where listed.insert(windowID).inserted {
          result.append(windowID)
        }
      }
    }
    return result
  }

  /// `recentWindowCandidates` within a scope of one monitor, and of one app. A hidden
  /// scratchpad window is on no workspace, so only `all` lists it.
  public func recentWindowCandidates(
    scope: RecentWindowsScope, on monitorID: MonitorID?, appID: String?
  ) -> [WindowID] {
    var result = recentWindowCandidates
    if scope != .all {
      let monitor = monitors.first { $0.id == monitorID }
      let workspaces = monitor?.workspaces.filter { scope == .monitor || $0.id == monitor?.activeWorkspace } ?? []
      let inScope = Set(workspaces.flatMap { $0.columns.flatMap(\.windows) + $0.floatingWindows })
      result.removeAll { !inScope.contains($0) }
    }
    if let appID { result.removeAll { windows[$0]?.appID != appID } }
    return result
  }

  public mutating func updateWindowFrame(_ frame: Rect, for windowID: WindowID) {
    guard let window = windows[windowID], window.frame != frame else { return }
    windows[windowID]?.frame = frame
  }

  /// A width command still waiting for its answer then resizes around the new place.
  public mutating func placeFloatingWindow(_ windowID: WindowID, at frame: Rect) {
    updateWindowFrame(frame, for: windowID)
    windows[windowID]?.floatingWidthRequest?.centerX = frame.x + frame.width / 2
  }

  /// Records the width a floating window took after a width command asked for one.
  public mutating func settleFloatingWidth(of windowID: WindowID, at width: Double, userResized: Bool) {
    guard let request = windows[windowID]?.floatingWidthRequest, request.accepted == nil else { return }
    if userResized || abs(width - request.requested) < 1 {
      windows[windowID]?.floatingWidthRequest = nil
    } else {
      windows[windowID]?.floatingWidthRequest?.accepted = width
    }
  }

  /// Records the size an app settled at for a request. A height-bounded window keeps
  /// any clamp; any other tiled window keeps a snap of a few points, which a neighbour
  /// absorbs. A read right after a write can still show the old size, so a snap is
  /// only learnt once settled.
  public mutating func acceptTiledWindowFrame(
    _ frame: Rect, requested: Rect, for windowID: WindowID, settled: Bool
  ) {
    guard let window = windows[windowID] else { return }
    let acceptance = TiledSizeAcceptance(requested: requested, accepted: frame)
    if !window.floating, !window.intrinsicSize,
      !nativeFullscreenWindowIDs.contains(windowID),
      frame.width.isFinite, frame.height.isFinite,
      frame.width > 0, frame.height > 0,
      abs(frame.width - requested.width) >= 1
        || abs(frame.height - requested.height) >= 1,
      window.maximumTiledHeight != nil || (settled && isTiledSizeSnap(acceptance))
    {
      windows[windowID]?.tiledSizeAcceptance = acceptance
    }
    // Settled taller than asked beyond a snap: the app enforces a minimum height its
    // metadata does not declare (Finder declares none, keeps 252 pt), so the stack plans for it.
    if settled, !window.floating, !window.intrinsicSize,
      !nativeFullscreenWindowIDs.contains(windowID), frame.height.isFinite,
      frame.height - requested.height > tiledWidthRoundingLimit,
      frame.height > (window.minimumTiledHeight ?? 0)
    {
      windows[windowID]?.minimumTiledHeight = frame.height
    }
    updateWindowFrame(frame, for: windowID)
  }

  public func location(
    containing windowID: WindowID
  ) -> (monitorID: MonitorID, workspaceID: WorkspaceID)? {
    for monitor in monitors {
      for workspace in monitor.workspaces
      where workspace.columns.contains(where: { $0.windows.contains(windowID) })
        || workspace.floatingWindows.contains(windowID)
        || workspace.scratchpadWindows?.contains(windowID) == true
      {
        return (monitor.id, workspace.id)
      }
    }
    return nil
  }

  public func windowLocationMap() -> WindowLocationMap {
    var locations = WindowLocationMap()
    locations.reserveCapacity(windows.count)
    for monitor in monitors {
      for workspace in monitor.workspaces {
        for column in workspace.columns {
          for windowID in column.windows where locations[windowID] == nil {
            locations[windowID] = (monitor.id, workspace.id)
          }
        }
        for windowID in workspace.floatingWindows + (workspace.scratchpadWindows ?? [])
        where locations[windowID] == nil {
          locations[windowID] = (monitor.id, workspace.id)
        }
      }
    }
    return locations
  }

  func activeWorkspace(on monitorID: MonitorID) -> Workspace? {
    monitors.first(where: { $0.id == monitorID }).flatMap { monitor in
      monitor.workspaces.first(where: { $0.id == monitor.activeWorkspace })
    }
  }

  public func selectedWindowID(on monitorID: MonitorID) -> WindowID? {
    guard let workspace = activeWorkspace(on: monitorID) else { return nil }
    let selectedFloatingWindowID = workspace.focusedFloatingWindowID
    if workspace.focusedLayer == .floating { return selectedFloatingWindowID }
    guard workspace.columns.indices.contains(workspace.focusedColumn) else { return selectedFloatingWindowID }
    return workspace.focusedTiledWindowID
  }

  public func selectedTiledWindowID(on monitorID: MonitorID) -> WindowID? {
    activeWorkspace(on: monitorID)?.focusedTiledWindowID
  }

  public func selectedFloatingWindowID(on monitorID: MonitorID) -> WindowID? {
    activeWorkspace(on: monitorID)?.focusedFloatingWindowID
  }

  public func reboundFocusMonitorID(
    for windowID: WindowID,
    requestedWorkspaceID: WorkspaceID? = nil
  ) -> MonitorID? {
    guard let location = location(containing: windowID),
      requestedWorkspaceID.map({ $0 == location.workspaceID }) ?? true,
      monitors.contains(where: {
        $0.id == location.monitorID
          && $0.activeWorkspace == location.workspaceID
      }),
      selectedWindowID(on: location.monitorID) == windowID
    else {
      return nil
    }
    return location.monitorID
  }
}

public struct SuspendedTiledPlacement: Equatable, Codable, Sendable {
  public let monitorID: MonitorID
  public let workspaceID: WorkspaceID
  public let columnIndex: Int
  public let windowIndex: Int
  public let column: Column
  /// The strip's scroll before a native full-screen entry, so the exit lands on the same desk.
  public var scrollOffset: Double? = nil
  /// The strip's columns, lifted windows included: a place holds while neighbours come and go.
  public var columnOrder: [[WindowID]]? = nil

  /// Moves this placement without losing the state that belongs to it, such as the
  /// scroll offset a native fullscreen exit returns to.
  public func relocated(
    monitorID: MonitorID? = nil,
    workspaceID: WorkspaceID? = nil,
    columnIndex: Int? = nil,
    windowIndex: Int? = nil,
    column: Column? = nil
  ) -> Self {
    Self(
      monitorID: monitorID ?? self.monitorID,
      workspaceID: workspaceID ?? self.workspaceID,
      columnIndex: columnIndex ?? self.columnIndex,
      windowIndex: windowIndex ?? self.windowIndex,
      column: column ?? self.column,
      scrollOffset: scrollOffset,
      columnOrder: columnOrder
    )
  }

  fileprivate func scaled(by scale: Double) -> Self {
    var column = column
    scalePixelWidths(in: &column, by: scale)
    return relocated(column: column)
  }
}

public func commandShouldFocusWindow(
  _ command: Command,
  previousSelectedWindowID: WindowID?,
  selectedWindowID: WindowID,
  selectedFloatingWindowID: WindowID?,
  movesAcrossMonitors: Bool = false
) -> Bool {
  movesAcrossMonitors
    || selectedWindowID != previousSelectedWindowID
    || (command.explicitlyFocusesFloating
      && selectedWindowID == selectedFloatingWindowID)
}

private func scalePixelWidths(in monitor: inout Monitor, by scale: Double) {
  guard scale.isFinite, scale > 0, abs(scale - 1) >= 0.001 else { return }
  for workspaceIndex in monitor.workspaces.indices {
    scalePixelWidths(in: &monitor.workspaces[workspaceIndex], by: scale)
  }
}

private func scalePixelWidths(in workspace: inout Workspace, by scale: Double) {
  guard scale.isFinite, scale > 0, abs(scale - 1) >= 0.001 else { return }
  for columnIndex in workspace.columns.indices {
    scalePixelWidths(in: &workspace.columns[columnIndex], by: scale)
  }
}

func scalePixelWidths(in column: inout Column, by scale: Double) {
  guard scale.isFinite, scale > 0, abs(scale - 1) >= 0.001 else { return }
  scalePixelWidth(&column.width, by: scale)
  if var previous = column.preMaximizedWidth {
    scalePixelWidth(&previous, by: scale)
    column.preMaximizedWidth = previous
  }
}

private func scalePixelWidth(_ width: inout ColumnWidth, by scale: Double) {
  guard case .pixels(let pixels) = width else { return }
  width = .pixels(max(pixels * scale, minimumPixelColumnWidth))
}

/// How the columns of a display change as they move to another one: pixel widths follow
/// the viewport, and every width keeps its size relative to each display's default width,
/// so a column at one display's default arrives at the other's.
struct DisplayWidthScale {
  var viewport: Double?
  var defaultWidth: Double

  func apply(to column: inout Column) {
    if var previous = column.preMaximizedWidth {
      scale(&previous)
      column.preMaximizedWidth = previous
      // A maximized column stays maximized and scales the width it returns to.
      if case .fraction = column.width { return }
    }
    scale(&column.width)
  }

  func apply(to workspace: inout Workspace) {
    for columnIndex in workspace.columns.indices {
      apply(to: &workspace.columns[columnIndex])
    }
  }

  private func scale(_ width: inout ColumnWidth) {
    let ratio = defaultWidth.isFinite && defaultWidth > 0 ? defaultWidth : 1
    switch width {
    case .fraction(let fraction):
      guard abs(ratio - 1) >= 0.001 else { return }
      // Rounded so a round trip lands back on the presets `cycle-width` matches exactly.
      width = .fraction(min((fraction * ratio * 1e6).rounded() / 1e6, 1))
    case .pixels(let pixels):
      // Both factors before the floor, so a narrow column comes back at its own width.
      let factor = ratio * (viewport.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1)
      guard abs(factor - 1) >= 0.001 else { return }
      width = .pixels(max(pixels * factor, minimumPixelColumnWidth))
    }
  }
}

extension RuntimeState {
  func displayWidthScale(
    from source: MonitorID, to target: MonitorID, sourceViewport: Rect?, targetViewport: Rect?
  ) -> DisplayWidthScale {
    DisplayWidthScale(
      viewport: sourceViewport.flatMap { source in targetViewport.map { $0.width / max(source.width, 1) } },
      defaultWidth: layout(on: target).defaultColumnWidth / layout(on: source).defaultColumnWidth)
  }
}

extension LayoutSettings {
  fileprivate static func borderWidth(in config: Config) -> Double {
    // An outside border belongs to its window, so gaps separate the outer border edges.
    config.decorations.borders.enabled
      && config.decorations.borders.placement == "outside"
      ? config.decorations.borders.width
      : 0
  }

  public init(config: Config) {
    let border = Self.borderWidth(in: config)
    let gaps = config.layout.gaps
    self.init(
      defaultColumnWidth: config.layout.defaultColumnWidth,
      presetColumnWidths: config.layout.presetColumnWidths,
      presetWindowHeights: config.layout.presetWindowHeights,
      centerFocusedColumn: config.layout.centerFocusedColumn,
      alwaysCenterSingleColumn: config.layout.alwaysCenterSingleColumn,
      innerHorizontalGap: gaps / 2 + border,
      innerVerticalGap: gaps / 2 + border,
      outerTopGap: (config.layout.outerTopGap ?? gaps) + border,
      outerRightGap: (config.layout.outerRightGap ?? gaps) + border,
      outerBottomGap: (config.layout.outerBottomGap ?? gaps) + border,
      outerLeftGap: (config.layout.outerLeftGap ?? gaps) + border,
      defaultColumnDisplay: config.layout.defaultColumnDisplay
    )
  }

  fileprivate func requiresImmediateReflow(comparedTo other: LayoutSettings) -> Bool {
    centerFocusedColumn != other.centerFocusedColumn
      || alwaysCenterSingleColumn != other.alwaysCenterSingleColumn
      || innerHorizontalGap != other.innerHorizontalGap
      || innerVerticalGap != other.innerVerticalGap
      || outerTopGap != other.outerTopGap
      || outerRightGap != other.outerRightGap
      || outerBottomGap != other.outerBottomGap
      || outerLeftGap != other.outerLeftGap
  }
}

