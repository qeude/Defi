import DefiConfig
import DefiCore
import DefiModel
import Foundation

/// What the rules of a connected display did to a window, so its disconnection undoes that
/// alone, and what the user changed by hand there, which wins for the login session.
public struct DisplayRuleMemory: Codable, Equatable, Sendable {
  struct Placement: Codable, Equatable, Sendable {
    var workspaceID: WorkspaceID
    var pin: ColumnPin? { workspacePin ?? displayPin }
    private var displayPin: ColumnPin?
    private var workspacePin: ColumnPin?
    /// Nil for a floating window.
    var width: ColumnWidth?

    init(workspaceID: WorkspaceID, pin: ColumnPin?, width: ColumnWidth?) {
      self.workspaceID = workspaceID
      self.width = width
      (displayPin, workspacePin) = ColumnPin.saved(pin)
    }

    private enum CodingKeys: String, CodingKey {
      case workspaceID, workspacePin, width
      case displayPin = "pin"
    }
  }

  struct ManualChanges: Codable, Equatable, Sendable {
    /// Moved off the place the rules chose: they leave the window alone there.
    var moved = false
    var changedPin = false
    var pin: ColumnPin? {
      get { workspacePin ?? displayPin }
      set { (displayPin, workspacePin) = ColumnPin.saved(newValue) }
    }
    private var displayPin: ColumnPin?
    private var workspacePin: ColumnPin?
    var width: ColumnWidth?
    /// Where the window last stood on the display.
    var workspaceID: WorkspaceID?

    private enum CodingKeys: String, CodingKey {
      case moved, changedPin, workspacePin, width, workspaceID
      case displayPin = "pin"
    }
  }

  /// The display whose rules are in effect; nil once it is gone.
  var display: String?
  /// The window as those rules left it.
  var ruled: Placement?
  /// The workspace those rules name, when they do not send the window to the display itself.
  var ruledWorkspaceID: WorkspaceID?
  /// The window as it was before any display's rules; nil when it opened under them.
  var before: Placement?
  /// By lowercased display name.
  var manual: [String: ManualChanges] = [:]
}

extension RuntimeState {
  /// Connected display names, in `NSScreen` order.
  public var displayNames: [String] { monitors.compactMap { monitorNames[$0.id] } }

  private func decision(for window: Window, displays: [String]) -> RuleDecision {
    Config.decision(
      appID: window.appID, title: window.title, role: window.role, subrole: window.subrole,
      rules: windowRules, displays: displays)
  }

  private func monitorIndex(named name: String) -> Int? {
    monitors.firstIndex { monitorNames[$0.id]?.caseInsensitiveCompare(name) == .orderedSame }
  }

  /// Remembers a window that opened under a display's rules.
  mutating func recordDisplayRules(of windowID: WindowID, decision: RuleDecision) {
    guard decision.display != nil || displayRuleMemories[windowID] != nil else { return }
    displayRuleMemories[windowID] = decision.display.map {
      DisplayRuleMemory(
        display: $0, ruled: displayRulePlacement(of: windowID)?.placement, ruledWorkspaceID: decision.workspace)
    }
  }

  /// Notes the windows whose display rules change with the connected displays, before those
  /// displays' workspaces migrate: what the user changed by hand shows only against that layout.
  mutating func noteDisplayRuleChanges(connecting next: [String]) {
    let previous = displayNames
    guard previous != next, displayRuleMemories.isEmpty == false || windowRules.contains(where: { $0.monitor != nil })
    else { return }
    for window in Array(windows.values) + hiddenWindows.map(\.window)
    where window.transientOwnerID == nil && !window.isModal && !scratchpadWindowIDs.contains(window.id) {
      let target = decision(for: window, displays: next).display
      var memory = displayRuleMemories[window.id] ?? DisplayRuleMemory()
      guard target != decision(for: window, displays: previous).display
        || (memory.display != nil && memory.display != target)
      else { continue }
      pendingDisplayRuleWindowIDs.insert(window.id)
      guard let current = displayRulePlacement(of: window.id) else { continue }
      if let display = memory.display {
        // A pinned column follows the active workspace of its display on its own.
        let moved = memory.ruledWorkspaceID.map { ruled in
          current.placement.pin?.staysOnWorkspace != false
            ? ruled != current.placement.workspaceID
            : workspaceLocation(for: ruled).map { monitors[$0.monitorIndex].id } != current.monitorID
        } ?? (monitorNames[current.monitorID]?.caseInsensitiveCompare(display) != .orderedSame)
        memory.noteManualChanges(current.placement, moved: moved, leaving: display)
      } else {
        memory.before = current.placement
      }
      displayRuleMemories[window.id] = memory
    }
  }

  /// Applies the rules noted above. A hidden or native fullscreen window waits until it is back.
  mutating func applyPendingDisplayRules(keyboardWindowID: WindowID? = nil) {
    guard !pendingDisplayRuleWindowIDs.isEmpty else { return }
    for windowID in pendingDisplayRuleWindowIDs.sorted(by: { $0.rawValue < $1.rawValue }) {
      guard let window = windows[windowID] else {
        if !hiddenWindows.contains(where: { $0.window.id == windowID }) { pendingDisplayRuleWindowIDs.remove(windowID) }
        continue
      }
      guard !nativeFullscreenWindowIDs.contains(windowID) else { continue }
      pendingDisplayRuleWindowIDs.remove(windowID)
      let decision = decision(for: window, displays: displayNames)
      var memory = displayRuleMemories[windowID] ?? DisplayRuleMemory()
      guard memory.display != decision.display else { continue }
      // A window that was in native fullscreen shows its own place only now.
      if memory.display == nil, memory.before == nil {
        memory.before = displayRulePlacement(of: windowID)?.placement
      }
      let general = self.decision(for: window, displays: [])
      // Another display's rules start from where the window stood without any.
      leaveDisplayRules(
        windowID, memory: memory, decision: general,
        keyboardWindowID: decision.display == nil ? keyboardWindowID : nil)
      if decision.display == nil {
        memory.before = nil
      } else {
        enterDisplayRules(
          windowID, memory: memory, decision: decision, general: general, keyboardWindowID: keyboardWindowID)
      }
      memory.display = decision.display
      memory.ruledWorkspaceID = decision.workspace
      memory.ruled = displayRulePlacement(of: windowID)?.placement
      displayRuleMemories[windowID] = memory
    }
    maintainWorkspaceLifecycle()
  }

  private mutating func enterDisplayRules(
    _ windowID: WindowID, memory: DisplayRuleMemory, decision: RuleDecision, general: RuleDecision,
    keyboardWindowID: WindowID?
  ) {
    guard let display = decision.display, let current = displayRulePlacement(of: windowID)?.placement else { return }
    let manual = memory.manual[display.lowercased()]
    guard manual?.moved != true else { return }
    let width = manual?.width
      ?? (decision.initialColumnWidth == general.initialColumnWidth
        ? nil : decision.initialColumnWidth.map(ColumnWidth.fraction))
    var target = decision.workspace
    if target == nil, let index = monitorIndex(named: display) {
      let workspaces = monitors[index].workspaces.map(\.id)
      target = [current.workspaceID, manual?.workspaceID].compactMap { $0 }.first(where: workspaces.contains)
        ?? monitors[index].activeWorkspace
    }
    place(
      windowID, in: target ?? current.workspaceID,
      pin: manual?.changedPin == true ? manual?.pin : decision.pin ?? current.pin,
      width: width, takesFocus: windowID == keyboardWindowID)
  }

  /// Puts the window back as if the display had never been connected, except for what the user changed.
  private mutating func leaveDisplayRules(
    _ windowID: WindowID, memory: DisplayRuleMemory, decision: RuleDecision, keyboardWindowID: WindowID?
  ) {
    guard let display = memory.display, let current = displayRulePlacement(of: windowID) else { return }
    let manual = memory.manual[display.lowercased()]
    guard manual?.moved != true else { return }
    let target = [memory.before?.workspaceID, decision.workspace].compactMap { $0 }
      .first { workspaceLocation(for: $0) != nil } ?? current.placement.workspaceID
    let ruled = memory.ruled
    let keepsPin = manual?.changedPin == true && manual?.pin != ruled?.pin
    let keepsWidth = manual?.width != nil && manual?.width != ruled?.width
    let settings = layout(on: workspaceLocation(for: target).map { monitors[$0.monitorIndex].id })
    place(
      windowID, in: target,
      pin: keepsPin ? manual?.pin : memory.before.map(\.pin) ?? decision.pin,
      width: keepsWidth
        ? nil
        : memory.before?.width ?? .fraction(decision.initialColumnWidth ?? settings.defaultColumnWidth),
      takesFocus: windowID == keyboardWindowID)
  }

  /// Where a window stands, or returns to once shown again.
  private func displayRulePlacement(
    of windowID: WindowID
  ) -> (monitorID: MonitorID, placement: DisplayRuleMemory.Placement)? {
    if let hidden = hiddenWindows.first(where: { $0.window.id == windowID }) {
      return (hidden.monitorID, .init(
        workspaceID: hidden.workspaceID, pin: hidden.column?.pin, width: hidden.column?.width))
    }
    guard !nativeFullscreenWindowIDs.contains(windowID), let location = location(containing: windowID),
      let index = workspaceLocation(for: location.workspaceID)
    else { return nil }
    let column = monitors[index.monitorIndex].workspaces[index.workspaceIndex].columns
      .first { $0.windows.contains(windowID) }
    return (location.monitorID, .init(workspaceID: location.workspaceID, pin: column?.pin, width: column?.width))
  }

  /// Moves a window to a workspace when it is not there yet. A nil width keeps its own; a pin
  /// applies only while its edge is free. Only the window holding the keyboard takes the view along.
  private mutating func place(
    _ windowID: WindowID, in workspaceID: WorkspaceID, pin: ColumnPin?, width: ColumnWidth?, takesFocus: Bool
  ) {
    guard let source = location(containing: windowID),
      let (monitorIndex, workspaceIndex) = workspaceLocation(for: workspaceID),
      let current = displayRulePlacement(of: windowID)?.placement
    else { return }
    let monitorID = monitors[monitorIndex].id
    let settings = layout(on: monitorID)
    if source.workspaceID != workspaceID {
      suspendedTiledPlacements[windowID] = nil
      removeWindowFromEveryWorkspace(windowID, state: &self)
      if let currentWidth = current.width {
        // Widths follow each display's default, as when a command moves the column.
        var column = Column(window: windowID, width: currentWidth)
        displayWidthScale(from: source.monitorID, to: monitorID, sourceViewport: nil, targetViewport: nil)
          .apply(to: &column)
        insertNewWindow(
          windowID, width: width ?? column.width,
          into: &monitors[monitorIndex].workspaces[workspaceIndex], settings: settings,
          focusInsertedWindow: takesFocus)
      } else {
        monitors[monitorIndex].workspaces[workspaceIndex].floatingWindows.append(windowID)
      }
      windows[windowID]?.monitorID = monitorID
    }
    if takesFocus {
      restoreSelection(windowID, in: &monitors[monitorIndex].workspaces[workspaceIndex])
      monitors[monitorIndex].activeWorkspace = workspaceID
    }
    guard let columnIndex = monitors[monitorIndex].workspaces[workspaceIndex].columns.firstIndex(where: {
      $0.windows.contains(windowID)
    }) else { return }
    if let width, width != monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex].width {
      monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex].width = width
      monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex].preMaximizedWidth = nil
    }
    let edgeIsFree = pin.map { edge in
      let workspaces = monitors[monitorIndex].workspaces
      return !(edge.staysOnWorkspace ? workspaces[workspaceIndex].columns : workspaces.flatMap(\.columns)).contains {
        $0.pin == edge && !$0.windows.contains(windowID)
      }
    } ?? true
    if edgeIsFree { monitors[monitorIndex].workspaces[workspaceIndex].columns[columnIndex].pin = pin }
    normalizeColumnPins(&monitors[monitorIndex].workspaces[workspaceIndex])
    repairWorkspaceScroll(&monitors[monitorIndex].workspaces[workspaceIndex], settings: settings)
  }
}

extension DisplayRuleMemory {
  fileprivate mutating func noteManualChanges(
    _ current: Placement, moved: Bool, leaving display: String
  ) {
    var changes = manual[display.lowercased()] ?? ManualChanges()
    changes.moved = moved
    if current.pin != ruled?.pin {
      changes.changedPin = true
      changes.pin = current.pin
    }
    if current.width != ruled?.width { changes.width = current.width }
    changes.workspaceID = current.workspaceID
    manual[display.lowercased()] = changes
  }
}
