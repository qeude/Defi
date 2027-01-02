import AppKit
import DefiConfig
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import OSLog

func layoutWindowIDsOutsideSubmissionScope(
  _ plan: MonitorLayoutPlan,
  monitorID: MonitorID,
  restrictedTo monitorIDs: Set<MonitorID>?
) -> Set<WindowID> {
  monitorIDs?.contains(monitorID) == false
    ? Set(plan.assignments.map(\.windowID))
    : []
}

@NavigationActor
extension Daemon {
  func applyCurrentLayout(
    monitorIDs: Set<MonitorID>? = nil,
    asynchronousPositions: Bool = false,
    updateVisibility: Bool? = nil,
    positionTimeoutSeconds: Float = 0.016,
    animated: Bool = false,
    skipping additionalSkippedWindowIDs: Set<WindowID> = [],
    positionsOnly: Bool = false,
    stagesVisibleBeforeParking: Bool = false,
    postCommitFocus: PostCommitFocus = PostCommitFocus(),
    forceFloatingFrameWrites: Bool = false,
    forcingFloatingFrameWritesFor forcedFloatingWindowIDs: Set<WindowID> = [],
    workspaceTransition: WorkspaceVerticalTransition? = nil,
    commandPerformance: CommandPerformanceContext? = nil,
    source: String = "layout"
  ) {
    guard !restorationInFlight, !shouldShutdown else { return }
    let layoutStartedAt = ProcessInfo.processInfo.systemUptime
    var assignments: [FrameAssignment] = []
    var ribbonFrames: [FrameAssignment] = []
    var borderAssignments: [FrameAssignment] = []
    var nativeFullscreenPlaceholderAssignments: [FrameAssignment] = []
    var nativeFullscreenRibbonFrames: [FrameAssignment] = []
    var hiddenWindowIDs = Set<WindowID>()
    var slideHiddenWindowIDs = Set<WindowID>()
    var outOfScopeWindowIDs = Set<WindowID>()
    var cachedMonitorIDs = Set<MonitorID>()
    let viewports = viewportsByMonitor
    noteParkedWindowsResizedByGeometry(viewports: viewports)
    let overviewParksWindows = overviewState.isOpen
      && overviewState.usesWorkspaceParking
    let liveMonitorIDs = Set(state.monitors.map(\.id))
    layoutPlansByMonitor = layoutPlansByMonitor.filter {
      liveMonitorIDs.contains($0.key)
    }

    for monitorIndex in state.monitors.indices {
      let monitor = state.monitors[monitorIndex]
      if let monitorIDs, !monitorIDs.contains(monitor.id),
        let cached = layoutPlansByMonitor[monitor.id]
      {
        assignments.append(contentsOf: cached.assignments)
        borderAssignments.append(contentsOf: cached.borderAssignments)
        nativeFullscreenPlaceholderAssignments.append(
          contentsOf: cached.nativeFullscreenPlaceholderAssignments
        )
        nativeFullscreenRibbonFrames.append(contentsOf: cached.nativeFullscreenRibbonFrames)
        hiddenWindowIDs.formUnion(cached.hiddenWindowIDs)
        outOfScopeWindowIDs.formUnion(cached.assignments.map(\.windowID))
        cachedMonitorIDs.insert(monitor.id)
        continue
      }
      guard
        let monitorSnapshot = latestMonitors.first(where: { $0.id == monitor.id })
      else {
        continue
      }
      guard let viewport = viewports[monitor.id] else { continue }
      let settings = state.layout(on: monitor.id)
      let otherDisplays = latestMonitors.filter { $0.id != monitor.id }.map(\.physicalFrame)
      // Parking moves a window without resizing it, so its spot follows its real size;
      // the layout size would leave a lasting size mismatch, learnt as width rounding.
      let parkAtLayoutSize = { [parkInCorners = config.layout.parkInCorners] (assignment: FrameAssignment) -> Rect in
        parkedFrame(assignment.frame, display: monitorSnapshot.physicalFrame,
          visibleFrame: monitorSnapshot.frame, otherDisplays: otherDisplays, inCorners: parkInCorners)
      }
      let park = { [windows = state.windows, resizedParkedWindowIDs] (assignment: FrameAssignment) -> Rect in
        var frame = assignment.frame
        if resizedParkedWindowIDs.contains(assignment.windowID) {
          // macOS keeps 24 points of a window on screen when it resizes at the left edge, none at the right one.
          frame.x = monitorSnapshot.physicalFrame.x + monitorSnapshot.physicalFrame.width
          return parkAtLayoutSize(FrameAssignment(windowID: assignment.windowID, frame: frame))
        }
        if let size = windows[assignment.windowID]?.frame {
          frame.width = size.width
          frame.height = size.height
        }
        return parkAtLayoutSize(FrameAssignment(windowID: assignment.windowID, frame: frame))
      }
      var monitorAssignments: [FrameAssignment] = []
      var monitorBorderAssignments: [FrameAssignment] = []
      var monitorNativeFullscreenPlaceholderAssignments: [FrameAssignment] = []
      var monitorNativeFullscreenRibbonFrames: [FrameAssignment] = []
      var monitorHiddenWindowIDs = Set<WindowID>()

      var pinnedOverStrip: (pinned: Set<WindowID>, beneath: Set<WindowID>) = ([], [])
      for workspaceIndex in state.monitors[monitorIndex].workspaces.indices {
        let workspace = state.monitors[monitorIndex].workspaces[workspaceIndex]
        let workspaceWindows = workspace.columns
          .flatMap(\.windows)
          .compactMap { state.windows[$0] }
        // A fullscreen window keeps its column, drawn by its placeholder; only its own frame is not written.
        let fullLayout = computeLayout(
          workspace: workspace,
          viewport: viewport,
          windows: workspaceWindows,
          settings: settings
        )
        let layout = fullLayout.filter { !state.nativeFullscreenWindowIDs.contains($0.windowID) }
        let sizedFrames = layout.map(preserveIntrinsicSize)
        if workspace.id == monitor.activeWorkspace && !overviewParksWindows {
          let inactiveTabs = inactiveTabWindowIDs(workspace.columns)

          ribbonFrames.append(contentsOf: sizedFrames.filter { !inactiveTabs.contains($0.windowID) })
          let pinned = pinnedWindowIDs(workspace.columns)
          let strip = continuousStripFramesForActiveWorkspace(
            sizedFrames,
            viewport: scrollingViewport(
              workspace.columns, viewport: viewport, windowsByID: state.windows,
              settings: settings),
            pinned: pinned,

            hidden: inactiveTabs,
            // A hidden tab waits at its column's size: shown, it only moves, with nothing to redraw.
            park: { inactiveTabs.contains($0.windowID) ? parkAtLayoutSize($0) : park($0) }
          )
          pinnedOverStrip = pinnedWindowsOverStrip(strip, pinned: pinned)
          monitorAssignments.append(contentsOf: strip.frames)
          monitorBorderAssignments.append(contentsOf: strip.frames)
          monitorHiddenWindowIDs.formUnion(inactiveTabs)
          if workspaceTransition?.monitorID != monitor.id {
            monitorHiddenWindowIDs.formUnion(strip.parkedWindowIDs)
          } else {
            slideHiddenWindowIDs.formUnion(strip.parkedWindowIDs)
          }

          if !state.nativeFullscreenWindowIDs.isEmpty {
            monitorNativeFullscreenRibbonFrames.append(contentsOf: fullLayout.filter {
              state.nativeFullscreenWindowIDs.contains($0.windowID)
            })
            let fullscreenStrip = continuousStripFramesForActiveWorkspace(
              fullLayout, viewport: viewport, park: park
            )
            monitorNativeFullscreenPlaceholderAssignments.append(
              contentsOf: fullscreenStrip.frames.filter {
                state.nativeFullscreenWindowIDs.contains($0.windowID)
                  && fullscreenStrip.visibilityByWindowID[$0.windowID] == .visible
              }
            )
          }

          for assignment in floatingAssignments(in: workspace) {
            monitorBorderAssignments.append(assignment)
            if forceFloatingFrameWrites
              || forcedFloatingWindowIDs.contains(assignment.windowID)
              || platform.isWindowHidden(assignment.windowID)
              || platform.hasPendingFrameTransition(assignment.windowID)
            {
              monitorAssignments.append(assignment)
            }
          }
        } else {
          monitorHiddenWindowIDs.formUnion(sizedFrames.map(\.windowID))
          let floatingFrames = floatingAssignments(in: workspace)
          let parked = (sizedFrames + floatingFrames).map {
            FrameAssignment(windowID: $0.windowID, frame: park($0))
          }
          monitorHiddenWindowIDs.formUnion(floatingFrames.map(\.windowID))
          monitorAssignments.append(contentsOf: parked)
          monitorBorderAssignments.append(contentsOf: parked)
        }
        let parkedScratchpad = floatingAssignments(for: workspace.scratchpadWindows ?? []).map {
          FrameAssignment(windowID: $0.windowID, frame: park($0))
        }
        monitorHiddenWindowIDs.formUnion(parkedScratchpad.map(\.windowID))
        monitorAssignments.append(contentsOf: parkedScratchpad)
        monitorBorderAssignments.append(contentsOf: parkedScratchpad)
      }
      let plan = MonitorLayoutPlan(
        assignments: monitorAssignments,
        borderAssignments: monitorBorderAssignments,
        nativeFullscreenPlaceholderAssignments:
          monitorNativeFullscreenPlaceholderAssignments,
        nativeFullscreenRibbonFrames: monitorNativeFullscreenRibbonFrames,
        hiddenWindowIDs: monitorHiddenWindowIDs,

        pinnedOverStrip: pinnedOverStrip
      )
      layoutPlansByMonitor[monitor.id] = plan
      assignments.append(contentsOf: plan.assignments)
      outOfScopeWindowIDs.formUnion(
        layoutWindowIDsOutsideSubmissionScope(
          plan,
          monitorID: monitor.id,
          restrictedTo: monitorIDs
        )
      )
      borderAssignments.append(contentsOf: plan.borderAssignments)
      nativeFullscreenPlaceholderAssignments.append(
        contentsOf: plan.nativeFullscreenPlaceholderAssignments
      )
      nativeFullscreenRibbonFrames.append(contentsOf: plan.nativeFullscreenRibbonFrames)
      hiddenWindowIDs.formUnion(plan.hiddenWindowIDs)
    }
    let followed = modDrag.flatMap { drag in
      drag.followedFrame.map { FrameAssignment(windowID: drag.windowID, frame: $0) }
    }
    if let followed {
      assignments = assignments.filter { $0.windowID != followed.windowID } + [followed]
      borderAssignments = borderAssignments.filter { $0.windowID != followed.windowID } + [followed]
      hiddenWindowIDs.remove(followed.windowID)
      slideHiddenWindowIDs.remove(followed.windowID)
      outOfScopeWindowIDs.remove(followed.windowID)
    }
    let skipped = additionalSkippedWindowIDs.union(outOfScopeWindowIDs)
      .union(state.nativeFullscreenWindowIDs)
      .union(activelyResizedWindowID.map { $0 == followed?.windowID ? [] : Set([$0]) } ?? [])
      // Its app is choosing a width: writing the column's back would undo the answer.
      .union(activeWidthRetry.map { Set([$0.retry.windowID]) } ?? [])
    // A tab switch, from a command or from Command-Tab: the new tab lands before the old one parks.
    // Only what this layout writes counts: a tab skipped here, as on another monitor, waits for its own.
    let tabs = Set(state.monitors.flatMap(\.workspaces).flatMap { $0.columns.filter(\.isTabbed).flatMap(\.windows) })
    let shownTabs = shownTabWindowIDs(state.monitors).subtracting(skipped)
    let switchesTab = !shownTabs.isSubset(of: laidOutShownTabs)
    laidOutShownTabs = laidOutShownTabs.intersection(tabs.intersection(skipped)).union(shownTabs)
    let platformAssignments =
      asynchronousPositions
      ? assignments.map(roundAnimatedPosition)
      : assignments
    let selectedWindowID = activeMonitorID.flatMap {
      state.selectedWindowID(on: $0)
    }
    // macOS raises only the window it focuses; the rest of a scratchpad brought forward would stay
    // behind the strip.
    let shownScratchpad = state.scratchpadWindowIDs.filter { windowID in
      state.monitors.contains { monitor in
        monitor.workspaces.contains { $0.id == monitor.activeWorkspace && $0.floatingWindows.contains(windowID) }
      }
    }
    let raise = scratchpadRaise(shown: shownScratchpad, selected: selectedWindowID,
      raised: shownScratchpadWindowIDs,
      selectedIsInFront: selectedWindowID.map(platform.isWindowNativelyFocused) ?? false, windows: state.windows)
    if !raise.order.isEmpty { platform.raiseWindows(raise.order) }
    shownScratchpadWindowIDs = raise.raised
    raisePinnedWindows(selected: selectedWindowID, focusFollows: postCommitFocus.windowID != nil)
    let tracesWindowCreation = platform.hasNewlyDiscoveredWindows
    let borderStartedAt = ProcessInfo.processInfo.systemUptime
    let layoutMS =
      (ProcessInfo.processInfo.systemUptime - layoutStartedAt) * 1_000
    platform.recordPerformanceTrace(
      "frame-submit source=\(source) cg=\(commandPerformance?.generation.description ?? "none") layoutMs=\(String(format: "%.2f", layoutMS))"
    )
    let borderSelectedWindowID = awaitsReturningWindow() ? nil : selectedWindowID
    platform.stageWindowBorderSelection(borderSelectedWindowID, enqueuePresentation: false)
    // Without animations (or with Reduce Motion), the overlay and its pictures are not needed.
    platform.windowProxiesEnabled = animationsEnabled
    platform.windowProxySpring = config.animation
    platform.windowRules = config.rules
    platform.windowRuleDisplays = latestMonitors.compactMap(\.name)
    platform.windowProxyHaptics = config.input.haptics
    platform.windowProxyDroppedWindowID =
      ["mouse-drop-animation", "command-layout-animation"].contains(source) ? proxyDroppedWindowID : nil
    platform.windowProxyZoomedWindowID = source == "command-layout-animation" ? proxyDroppedWindowID : nil
    proxyDroppedWindowID = nil
    platform.windowProxySentWindows = proxySentWindows
    proxySentWindows = [:]
    // Incoming windows enter opposite to where the outgoing workspace leaves.
    // Consumed either way so the history stays current; with animations off (Reduce
    // Motion or `enabled = false`) the switch is immediate.
    let workspaceShifts = consumeWorkspaceSwitchShifts(source: source)
    let shifts = animationsEnabled
    platform.layoutFloatingWindowIDs = Set(state.windows.filter(\.value.floating).keys)
    platform.scratchpadWindowIDs = Set(state.scratchpadWindowIDs)
    platform.windowProxyMonitors = state.monitors.compactMap { monitor in
      viewports[monitor.id].map { viewport in
        WindowProxyMonitor(viewport: viewport,
          windowIDs: Set(monitor.workspaces.flatMap {
            $0.columns.flatMap(\.windows) + $0.floatingWindows + ($0.scratchpadWindows ?? [])
          }),
          workspaceShift: shifts ? workspaceShifts[monitor.id] : nil,
          laidOut: !cachedMonitorIDs.contains(monitor.id))
      }
    }
    platform.nativeFullscreenRibbonPlaceholders = Dictionary(
      nativeFullscreenRibbonFrames.compactMap { assignment in
        guard let window = state.windows[assignment.windowID],
          let monitorID = state.monitorID(containing: assignment.windowID)
        else { return nil }
        return (window.id, NativeFullscreenPlaceholder(windowID: window.id, monitorID: monitorID,
          appID: window.appID, title: window.title, frame: assignment.frame))
      }
    ) { first, _ in first }
    platform.tabIndicators = state.monitors.reduce(into: [:]) { indicators, monitor in
      for workspace in monitor.workspaces where workspace.id == monitor.activeWorkspace {
        indicators.merge(tabIndicators(workspace.columns)) { first, _ in first }
      }
    }
    platform.tabProcessIDs = platform.tabIndicators.values.flatMap(\.tabs).reduce(into: [:]) { processIDs, id in
      processIDs[id] = state.windows[id]?.processID
    }
    platform.pinnedWindowIDs = Set(state.monitors.flatMap { monitor in
      monitor.workspaces.flatMap { pinnedWindowIDs($0.columns) }
    })
    platform.rightPinnedWindowIDs = Set(state.monitors.flatMap { monitor in
      monitor.workspaces.flatMap { workspace in
        workspace.columns.filter { $0.pin?.isLeft == false }.flatMap(\.windows)
      }
    })
    platform.displayPinnedWindowIDs = Set(state.monitors.flatMap { monitor in
      monitor.workspaces.flatMap { displayPinnedWindowIDs($0.columns) }
    })
    platform.pinnedColumnReaches = state.monitors.reduce(into: [:]) { reaches, monitor in
      guard let viewport = viewports[monitor.id],
        let workspace = monitor.workspaces.first(where: { $0.id == monitor.activeWorkspace }) else { return }
      let settings = state.layout(on: monitor.id)
      let pins = pinnedColumnIndices(workspace.columns)
      for (edge, reach) in DefiCore.pinnedColumnReaches(
        workspace, viewport: viewport, windowsByID: state.windows, settings: settings) {
        guard let column = pins[edge].map({ workspace.columns[$0] }) else { continue }
        for windowID in column.windows {
          reaches[windowID] = PinnedColumnReach(edge: edge,
            maximumWidth: min(reach.maximumWidth, state.displayPinRoom(column, viewport: viewport) ?? .infinity)
              - columnHorizontalGaps(column, settings: settings),
            before: reach.before, after: reach.after, yielding: reach.yielding)
        }
      }
    }
    modDraggableWindowIDs.withLock { $0 = movableWindowIDs }
    platform.apply(
      platformAssignments,
      ribbonFrames: ribbonFrames,
      hiddenWindowIDs: hiddenWindowIDs,
      hiddenUnlessSlid: slideHiddenWindowIDs,
      skipping: skipped,
      asynchronousPositionTimeoutSeconds: positionTimeoutSeconds,
      animated: animated,
      positionsOnly: positionsOnly,
      updateVisibility: updateVisibility ?? !asynchronousPositions,
      stagesVisibleBeforeParking: stagesVisibleBeforeParking || switchesTab,
      focusWindowIDAfterCommit: postCommitFocus.windowID,
      focusInputTimestampAfterCommit: postCommitFocus.inputTimestamp,
      cursorWarpWindowIDAfterCommit: postCommitFocus.cursorWarpWindowID,
      cursorWarpInputTimestampAfterCommit: postCommitFocus.cursorWarpInputTimestamp,
      focusCompletionAfterCommit: postCommitFocus.completion,
      cursorWarpIsCurrentAfterCommit: postCommitFocus.isCursorWarpCurrent,
      focusRequestIDAfterCommit: postCommitFocus.requestID,
      acceptedFrameHandler: { [weak self, resizedParkedWindowIDs] acceptedFrames, positionOnlyWindowIDs in
        guard let self else { return }
        self.resizedParkedWindowIDs.subtract(
          resizedParkedWindowIDs.intersection(acceptedFrames.keys).subtracting(positionOnlyWindowIDs))
        for (windowID, frame) in acceptedFrames {
          if !positionOnlyWindowIDs.contains(windowID),
            let requested = platformAssignments.first(where: { $0.windowID == windowID })?.frame
          {
            state.acceptTiledWindowFrame(frame, requested: requested, for: windowID, settled: false)
          } else {
            state.updateWindowFrame(frame, for: windowID)
          }
        }
      },
      commandPerformance: commandPerformance,
      source: source
    )
    if timerFrequencyHz == 0 { scheduleIdleTick() }
    let liveWindowID = activelyResizedWindowID
    let borderConfig = config.decorations.borders
    // Borders, dims and tab rails of a display showing a fullscreen Space wait on the desktop Space.
    let fullscreenWindowIDs = platform.activeNativeFullscreenWindowIDs.subtracting(platform.returnedNativeFullscreenWindowIDs)
    let fullscreenSuspendedWindowIDs = Set(borderAssignments.map(\.windowID)).subtracting(
      borderAssignmentsOutsideFullscreen(
        borderAssignments, fullscreenWindowIDs: fullscreenWindowIDs, monitorOf: state.monitorID(containing:)
      ).map(\.windowID))
    let floatingWindowIDs = platform.layoutFloatingWindowIDs
    let otherMonitorSelections = Set(state.monitors.compactMap {
      $0.id == self.activeMonitorID ? nil : self.state.selectedTiledWindowID(on: $0.id)
    })
    let pinnedWindowIDs = platform.pinnedWindowIDs
    platform.enqueuePresentation {
      $0.borderFloatingWindowIDs = floatingWindowIDs
      $0.borderPinnedWindowIDs = pinnedWindowIDs
      $0.borderOtherMonitorSelections = otherMonitorSelections
      // Not reordered meanwhile: an ordered panel would move onto the fullscreen Space.
      $0.presentSuspendBorderOrderingOnFullscreenDisplays(fullscreenSuspendedWindowIDs)
      $0.presentUpdateWindowBorders(
        frames: borderAssignments,
        selectedWindowID: borderSelectedWindowID,
        liveWindowID: liveWindowID,
        config: borderConfig
      )
    }
    let tabPlacements = overviewState.isOpen ? [] : tabIndicatorPlacements(
      borderAssignmentsOutsideFullscreen(assignments, fullscreenWindowIDs: fullscreenWindowIDs,
        monitorOf: state.monitorID(containing:)), hidden: hiddenWindowIDs.union(slideHiddenWindowIDs), selectedWindowID: selectedWindowID)
    let selectTab: @MainActor @Sendable (WindowID) -> Void = { [weak self] windowID in
      NavigationActor.enqueue { _ = self?.handle("focus-window-id \(windowID.rawValue)") }
    }
    platform.enqueuePresentation { $0.presentUpdateTabIndicators(tabPlacements, onSelect: selectTab) }
    platform.updateNativeFullscreenPlaceholders(
      nativeFullscreenPlaceholderAssignments.compactMap { assignment in
        guard let window = state.windows[assignment.windowID],
          let monitorID = state.monitorID(containing: assignment.windowID)
        else { return nil }
        return NativeFullscreenPlaceholder(
          windowID: window.id,
          monitorID: monitorID,
          appID: window.appID,
          title: window.title,
          frame: assignment.frame
        )
      },
      selectedWindowID: selectedWindowID,
      stackingWindowID: assignments.first {
        !hiddenWindowIDs.contains($0.windowID)
      }?.windowID ?? assignments.first?.windowID,
      suppressedMonitorIDs: Set(platform.activeNativeFullscreenWindowIDs.compactMap {
        state.monitorID(containing: $0)
      })
    )
    if tracesWindowCreation {
      let elapsedMS =
        (ProcessInfo.processInfo.systemUptime - borderStartedAt) * 1_000
      platform.recordPerformanceTrace(
        "initial-border-prepare ms=\(String(format: "%.2f", elapsedMS))"
      )
    }
  }
}

extension Daemon {
  /// Vertical travel when a monitor's active workspace changed since the last layout,
  /// whichever path switched it (command, Dock, Command-Tab, focus): the overlay then
  /// always moves workspaces vertically, in their stacking order.
  func consumeWorkspaceSwitchShifts(source: String) -> [MonitorID: Double] {
    var shifts: [MonitorID: Double] = [:]
    let connected = Set(state.monitors.map(\.id))
    proxyActiveWorkspaces = proxyActiveWorkspaces.filter { connected.contains($0.key) }
    proxyWorkspaceOrders = proxyWorkspaceOrders.filter { connected.contains($0.key) }
    for monitor in state.monitors {
      let previous = proxyActiveWorkspaces[monitor.id]
      proxyActiveWorkspaces[monitor.id] = monitor.activeWorkspace
      // The stack as it was: the workspace left may since have been removed.
      let order = proxyWorkspaceOrders.updateValue(monitor.workspaces.map(\.id), forKey: monitor.id)
        ?? monitor.workspaces.map(\.id)
      guard !source.hasPrefix("overview"), let previous,
        let height = latestMonitors.first(where: { $0.id == monitor.id })?.physicalFrame.height
      else { continue }
      shifts[monitor.id] = workspaceSwitchShift(from: previous, to: monitor.activeWorkspace,
        order: order, height: height)
    }
    return shifts
  }
}

extension Daemon {
  /// Keeps the pinned columns above the strip columns passing under them, as macOS leaves the last
  /// window raised on top. A focus change raises them itself, once the app it activates is forward.
  private func raisePinnedWindows(selected: WindowID?, focusFollows: Bool) {
    let overStrip = state.monitors.compactMap { layoutPlansByMonitor[$0.id]?.pinnedOverStrip }
    let pinned = overStrip.reduce(into: Set<WindowID>()) { $0.formUnion($1.pinned) }
    let beneath = overStrip.reduce(into: Set<WindowID>()) { $0.formUnion($1.beneath) }
    platform.pinnedWindowIDsOverStrip = pinned
    platform.stripWindowIDsUnderPins = beneath
    let raises = !focusFollows && pinnedWindowsNeedRaise(beneath: beneath, selected: selected, raised: raisedPins)
    raisedPins = (beneath, selected)
    if raises { platform.raisePinnedWindows(selected: selected) }
  }
}

/// Whether a strip window may have come above a pinned one since they were last raised.
func pinnedWindowsNeedRaise(
  beneath: Set<WindowID>, selected: WindowID?, raised: (beneath: Set<WindowID>, selected: WindowID?)
) -> Bool {
  !beneath.isEmpty && (selected != raised.selected || !beneath.isSubset(of: raised.beneath))
}

/// Vertical travel of a switch within one monitor's workspace stack, as it was before
/// the switch; nil when the active workspace did not change.
func workspaceSwitchShift(from previous: WorkspaceID, to active: WorkspaceID,
  order: [WorkspaceID], height: Double) -> Double? {
  guard previous != active else { return nil }
  let from = order.firstIndex(of: previous) ?? order.count
  // A workspace created since joins the end of the stack.
  let to = order.firstIndex(of: active) ?? order.count
  // Niri's stack: moving down slides the content up.
  return (to > from ? -1 : 1) * height
}

/// Vertical travel of windows a command sent from a shown workspace to another one of the same
/// display: down to a workspace below, up to one above.
func sentWindowTravel(
  from previous: WindowLocationMap, monitors: [Monitor], heights: [MonitorID: Double]
) -> [WindowID: Double] {
  var travel: [WindowID: Double] = [:]
  for monitor in monitors {
    guard let height = heights[monitor.id],
      let active = monitor.workspaces.firstIndex(where: { $0.id == monitor.activeWorkspace }) else { continue }
    for (index, workspace) in monitor.workspaces.enumerated() where index != active {
      for id in workspace.columns.flatMap(\.windows) + workspace.floatingWindows
      where previous[id].map({ $0.monitorID == monitor.id && $0.workspaceID == monitor.activeWorkspace }) == true {
        travel[id] = index > active ? height : -height
      }
    }
  }
  return travel
}

/// Leaves out windows on a display that shows a native fullscreen Space.
func borderAssignmentsOutsideFullscreen(
  _ assignments: [FrameAssignment], fullscreenWindowIDs: Set<WindowID>, monitorOf: (WindowID) -> MonitorID?
) -> [FrameAssignment] {
  let fullscreenMonitorIDs = Set(fullscreenWindowIDs.compactMap(monitorOf))
  guard !fullscreenMonitorIDs.isEmpty else { return assignments }
  return assignments.filter { monitorOf($0.windowID).map { !fullscreenMonitorIDs.contains($0) } ?? true }
}

/// Raises a shown scratchpad once as it comes forward with the focus, the focused window last.
/// Raised again while another window has the focus, its windows swapped places at every layout.
/// A click already brought the focused window forward: a window of its app raised then would flash
/// over it, so one that overlaps it stays where it is. Other apps' windows land behind it.
func scratchpadRaise(
  shown: [WindowID], selected: WindowID?, raised: Set<WindowID>, selectedIsInFront: Bool,
  windows: [WindowID: Window]
) -> (order: [WindowID], raised: Set<WindowID>) {
  guard let selected, shown.contains(selected) else { return ([], []) }
  let focused = Set(shown)
  guard !focused.isSubset(of: raised) else { return ([], focused) }
  let others = shown.filter { $0 != selected }
  guard selectedIsInFront, let front = windows[selected] else { return (others + [selected], focused) }
  return (others.filter { id in
    windows[id].map { $0.processID != front.processID || !targetIntersects($0.frame, monitor: front.frame) } ?? false
  }, focused)
}

extension Daemon {
  /// An indicator beside each tabbed column whose selected tab shows on an active workspace.
  func tabIndicatorPlacements(
    _ assignments: [FrameAssignment], hidden: Set<WindowID>, selectedWindowID: WindowID?
  ) -> [TabIndicatorPlacement] {
    let frames = Dictionary(assignments.map { ($0.windowID, $0.frame) }) { first, _ in first }
    return state.monitors.flatMap { monitor in
      monitor.workspaces.filter { $0.id == monitor.activeWorkspace }.flatMap { workspace in
        tabIndicators(workspace.columns).values.compactMap { indicator in
          let windowID = indicator.selectedWindowID
          guard !hidden.contains(windowID), !state.nativeFullscreenWindowIDs.contains(windowID),
            let frame = frames[windowID]
          else { return nil }
          let labels = indicator.tabs.map { id in
            TabIndicatorLabel(title: state.windows[id]?.title ?? "", processID: state.windows[id]?.processID)
          }
          return TabIndicatorPlacement(
            frame: frame, indicator: indicator, focused: windowID == selectedWindowID, labels: labels)
        }
      }
    }.sorted { $0.frame.x < $1.frame.x }
  }
}

/// The tab each tabbed column of these monitors shows, on every workspace.
func shownTabWindowIDs(_ monitors: [Monitor]) -> Set<WindowID> {
  Set(monitors.flatMap(\.workspaces).flatMap { tabIndicators($0.columns).keys })
}
