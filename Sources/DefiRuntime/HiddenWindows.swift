import DefiCore
import DefiModel

/// A minimized window, or one of a hidden app, and the place it returns to. It holds no column
/// while hidden, so nothing lays it out or focuses it.
public struct HiddenWindow: Equatable, Codable, Sendable {
  /// As last managed. The daemon keeps a floating window's frame here.
  public var window: Window
  var monitorID: MonitorID
  public var viewport: Rect?
  var workspaceID: WorkspaceID
  /// The monitor's workspaces, with those that went away while they held only hidden windows.
  var workspaceOrder: [WorkspaceID]
  /// The window's column as if no window of it were hidden; nil for a floating window.
  var column: Column?
  /// The strip's columns, hidden windows included: a place holds while neighbours come and go.
  var columnOrder: [[WindowID]]
  var inScratchpad: Bool
  var parkedInScratchpad: Bool
  /// The workspace's selection and scroll, given back when it returns from empty. Nil in older stores.
  var selectedWindowID: WindowID?
  var scrollOffset: Double?
  var scrollFocus: ScrollFocus?

  mutating func replaceWindowID(_ previousID: WindowID, with replacementID: WindowID) {
    func mapIDs(_ ids: [WindowID]) -> [WindowID] { ids.map { $0 == previousID ? replacementID : $0 } }
    columnOrder = columnOrder.map(mapIDs)
    if selectedWindowID == previousID { selectedWindowID = replacementID }
    if scrollFocus?.windowID == previousID { scrollFocus?.windowID = replacementID }
    if let windows = column?.windows { column?.windows = mapIDs(windows) }
    if let height = column?.windowHeights?.removeValue(forKey: previousID) {
      column?.windowHeights?[replacementID] = height
    }
  }
}

extension RuntimeState {
  /// Whether a discovered window is a hidden one coming back. WindowServer can give a closed
  /// window's ID to another app.
  public func isReturningHiddenWindow(_ window: Window) -> Bool {
    hiddenWindows.contains { $0.window.id == window.id && $0.window.processID == window.processID }
  }

  /// Shows the workspace an app's hidden windows return to, before macOS shows them, and gives
  /// its monitor. Nil when the workspace is a guess: the app still has a window, or its hidden
  /// ones return to several workspaces.
  public mutating func showReturningWorkspace(of processID: Int32) -> MonitorID? {
    let returning = hiddenWindows.filter { $0.window.processID == processID }
    guard let hidden = returning.last, !windows.values.contains(where: { $0.processID == processID }),
      returning.allSatisfy({
        $0.workspaceID == hidden.workspaceID && !$0.inScratchpad && $0.column?.pin?.staysOnWorkspace != false
      })
    else { return nil }
    let (monitorIndex, workspaceIndex) = destination(for: hidden)
    let workspaceID = monitors[monitorIndex].workspaces[workspaceIndex].id
    monitors[monitorIndex].activeWorkspace = workspaceID
    let monitorID = monitors[monitorIndex].id
    maintainWorkspaceLifecycle()
    return monitorID
  }

  /// Records where a window stands, before it leaves its workspace.
  mutating func rememberHiddenWindow(_ windowID: WindowID, viewports: [MonitorID: Rect]) {
    guard let window = windows[windowID],
      let location = location(containing: windowID),
      let monitor = monitors.first(where: { $0.id == location.monitorID }),
      var workspace = monitor.workspaces.first(where: { $0.id == location.workspaceID })
    else { return }
    var workspaceOrder = monitor.workspaces.map(\.id)
    // Undone newest first, earlier hides rebuild the exact order they were hidden from.
    for hidden in hiddenWindows.reversed() {
      if hidden.workspaceID == workspace.id { hidden.insertColumn(hidden.column, into: &workspace, fullscreenWindowIDs: nativeFullscreenWindowIDs) }
      if hidden.monitorID == monitor.id, !workspaceOrder.contains(hidden.workspaceID) {
        workspaceOrder.insert(
          hidden.workspaceID,
          at: insertionIndex(of: hidden.workspaceID, in: workspaceOrder.map { [$0] },
            order: hidden.workspaceOrder.map { [$0] }))
      }
    }
    var column = workspace.columns.first { $0.windows.contains(windowID) }
    // A fullscreen sibling left this column; its saved placement still holds the whole stack.
    let tiled = Set(workspace.columns.flatMap(\.windows)).subtracting(nativeFullscreenWindowIDs)
    if let stack = nativeFullscreenWindowIDs.compactMap({ nativeFullscreenTiledPlacements[$0]?.column.windows })
      .first(where: { $0.contains(windowID) && tiled.intersection($0) == Set(column?.windows ?? []) })
    {
      column?.windows = stack
    }
    hiddenWindows.append(HiddenWindow(
      window: window, monitorID: monitor.id, viewport: viewports[monitor.id],
      workspaceID: workspace.id, workspaceOrder: workspaceOrder,
      column: column,
      columnOrder: workspace.columns.map(\.windows),
      inScratchpad: scratchpadWindowIDs.contains(windowID),
      parkedInScratchpad: workspace.scratchpadWindows?.contains(windowID) == true,
      selectedWindowID: workspace.selectedWindowID,
      scrollOffset: workspace.targetScrollOffset,
      scrollFocus: workspace.scrollFocus))
  }

  /// Puts back the hidden windows discovery lists again, without moving the view or the focus.
  mutating func restoreHiddenWindows(from discovered: [Window], viewports: [MonitorID: Rect]) {
    guard !hiddenWindows.isEmpty else { return }
    let returningIDs = Set(discovered.filter(isReturningHiddenWindow).map(\.id))
    let returning = hiddenWindows.filter { returningIDs.contains($0.window.id) && windows[$0.window.id] == nil }
    let occupiedWorkspaceIDs = Set(monitors.flatMap(\.workspaces).filter {
      !$0.columns.isEmpty || !$0.floatingWindows.isEmpty
    }.map(\.id))
    for hidden in returning.reversed() { restore(hidden, viewports: viewports) }
    restoreSelections(of: returning.filter { !occupiedWorkspaceIDs.contains($0.workspaceID) }, viewports: viewports)
    let discoveredIDs = Set(discovered.map(\.id))
    hiddenWindows.removeAll { discoveredIDs.contains($0.window.id) }
  }

  /// Gives workspaces that were empty the selections and scroll they had. The first window to leave saw them whole.
  private mutating func restoreSelections(of returned: [HiddenWindow], viewports: [MonitorID: Rect]) {
    for hidden in returned.reversed() {
      guard let location = workspaceLocation(for: hidden.workspaceID) else { continue }
      let settings = layout(on: monitors[location.monitorIndex].id)
      var workspace = monitors[location.monitorIndex].workspaces[location.workspaceIndex]
      if let column = hidden.column, column.windows.indices.contains(column.focusedWindow),
        let index = workspace.columns.firstIndex(where: { $0.windows.contains(hidden.window.id) }),
        let selected = workspace.columns[index].windows.firstIndex(of: column.windows[column.focusedWindow])
      {
        workspace.columns[index].focusedWindow = selected
      }
      restoreSelection(hidden.selectedWindowID, in: &workspace)
      if let offset = hidden.scrollOffset {
        workspace.scrollOffset = offset
        workspace.targetScrollOffset = offset
        workspace.scrollFocus = hidden.scrollFocus
        repairWorkspaceScroll(&workspace, settings: settings)
      }
      monitors[location.monitorIndex].workspaces[location.workspaceIndex] = workspace
    }
  }

  private mutating func restore(_ hidden: HiddenWindow, viewports: [MonitorID: Rect]) {
    guard !monitors.isEmpty else { return }
    let windowID = hidden.window.id
    let (monitorIndex, workspaceIndex) = destination(for: hidden)
    let monitorID = monitors[monitorIndex].id
    windows[windowID] = hidden.window
    if var column = hidden.column {
      displayWidthScale(
        from: hidden.monitorID, to: monitorID,
        sourceViewport: hidden.viewport, targetViewport: viewports[monitorID]
      ).apply(to: &column)
      // One pinned column per edge: one pinned meanwhile keeps it.
      if let pin = column.pin,
        (pin.staysOnWorkspace ? [monitors[monitorIndex].workspaces[workspaceIndex]] : monitors[monitorIndex].workspaces)
          .contains(where: { pinnedColumnIndices($0.columns)[pin] != nil })
      {
        column.pin = nil
      }
      hidden.insertColumn(
        column, into: &monitors[monitorIndex].workspaces[workspaceIndex],
        fullscreenWindowIDs: nativeFullscreenWindowIDs, settings: layout(on: monitorID),
        viewport: viewports[monitorID] ?? Rect(x: 0, y: 0, width: 1_000, height: 1), windowsByID: windows)
    } else if hidden.inScratchpad {
      let peers = scratchpadWindowIDs
      let workspace = monitors[monitorIndex].workspaces[workspaceIndex]
      // The scratchpad shows and parks as one.
      let parks = peers.isEmpty
        ? hidden.parkedInScratchpad : !peers.contains(where: workspace.floatingWindows.contains)
      scratchpadWindowIDs.append(windowID)
      if parks {
        monitors[monitorIndex].workspaces[workspaceIndex].scratchpadWindows =
          (workspace.scratchpadWindows ?? []) + [windowID]
      } else {
        monitors[monitorIndex].workspaces[workspaceIndex].floatingWindows.append(windowID)
      }
    } else {
      monitors[monitorIndex].workspaces[workspaceIndex].floatingWindows.append(windowID)
    }
  }

  private mutating func destination(for hidden: HiddenWindow) -> (monitorIndex: Int, workspaceIndex: Int) {
    let stableID = monitorStableIDs[hidden.monitorID]
    let monitorIndex = monitors.firstIndex { $0.id == hidden.monitorID }
      ?? monitors.firstIndex { stableID != nil && monitorStableIDs[$0.id] == stableID }
      ?? workspaceLocation(for: hidden.workspaceID)?.monitorIndex ?? 0
    let monitor = monitors[monitorIndex]
    if hidden.inScratchpad,
      let peer = scratchpadWindowIDs.compactMap({ location(containing: $0) }).first,
      let location = workspaceLocation(for: peer.workspaceID)
    {
      return location
    }
    // The scratchpad and the display's pinned columns belong to no workspace.
    var ridesActiveWorkspace = hidden.inScratchpad
    if let column = hidden.column, let pin = column.pin, !pin.staysOnWorkspace {
      let pinned = monitor.workspaces.flatMap(\.columns).first { $0.pin == pin }
      ridesActiveWorkspace = pinned.map { $0.windows.contains(where: column.windows.contains) } ?? true
    }
    if ridesActiveWorkspace,
      let active = monitor.workspaces.firstIndex(where: { $0.id == monitor.activeWorkspace })
    {
      return (monitorIndex, active)
    }
    if let location = workspaceLocation(for: hidden.workspaceID) { return location }
    let trailing = monitor.workspaces.firstIndex { $0.kind == .trailing } ?? monitor.workspaces.count
    let index = min(trailing, insertionIndex(
      of: hidden.workspaceID, in: monitor.workspaces.map { [$0.id] }, order: hidden.workspaceOrder.map { [$0] }))
    monitors[monitorIndex].workspaces.insert(
      // Its own display takes it back when it reconnects.
      Workspace(id: hidden.workspaceID, kind: .ordinary, affinity: hidden.monitorID, affinityPosition: index),
      at: index)
    return (monitorIndex, index)
  }
}

extension HiddenWindow {
  /// Adds the window to the column holding its stack siblings, or gives it back its own column.
  /// A fullscreen sibling stands in its own column, and rejoins the stack when it leaves fullscreen.
  /// `settings` keeps the view still when that column opens left of the selection.
  fileprivate func insertColumn(
    _ column: Column?, into workspace: inout Workspace, fullscreenWindowIDs: Set<WindowID>, settings: LayoutSettings? = nil,
    viewport: Rect = Rect(x: 0, y: 0, width: 1_000, height: 1), windowsByID: [WindowID: Window] = [:]
  ) {
    guard let column else { return }
    let windowID = window.id
    let siblings = Set(column.windows).subtracting(fullscreenWindowIDs)
    if let index = workspace.columns.firstIndex(where: { $0.windows.contains(where: siblings.contains) }) {
      let place = insertionIndex(
        of: windowID, in: workspace.columns[index].windows.map { [$0] }, order: column.windows.map { [$0] })
      workspace.columns[index].windows.insert(windowID, at: place)
      if place <= workspace.columns[index].focusedWindow { workspace.columns[index].focusedWindow += 1 }
      if let height = column.windowHeights?[windowID] {
        workspace.columns[index].windowHeights?[windowID] = height
      }
      return
    }
    var single = column
    single.windows = [windowID]
    single.focusedWindow = 0
    single.windowHeights = column.windowHeights?.filter { $0.key == windowID }
    let index = insertionIndex(of: windowID, in: workspace.columns.map(\.windows), order: columnOrder)
    let opensBeforeSelection = !workspace.columns.isEmpty && index <= workspace.focusedColumn
    workspace.columns.insert(single, at: index)
    if opensBeforeSelection { workspace.focusedColumn += 1 }
    guard let settings else { return }
    if opensBeforeSelection {
      let shift = columnViewportWidth(
        at: index, in: workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings)
      workspace.scrollOffset += shift
      workspace.targetScrollOffset += shift
      workspace.scrollFocus?.heldOffset? += shift
    }
    repairWorkspaceScroll(&workspace, settings: settings)
  }
}

/// Where `element` goes among `groups`, given the order it was last seen in: after its nearest
/// left neighbour still there, else before its nearest right one.
func insertionIndex<Element: Equatable>(
  of element: Element, in groups: [[Element]], order: [[Element]]
) -> Int {
  let place = order.firstIndex { $0.contains(element) } ?? order.count
  func index(of neighbours: [Element]) -> Int? {
    groups.firstIndex { $0.contains(where: neighbours.contains) }
  }
  if let left = order[..<place].reversed().lazy.compactMap(index).first { return left + 1 }
  return order.dropFirst(place + 1).lazy.compactMap(index).first ?? min(place, groups.count)
}
