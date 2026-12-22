import DefiModel

/// The recent windows switcher: a selection over the windows listed when it opened.
/// It changes no focus until `close` hands the selection to `focus-window-id`.
public struct RecentWindowsSwitcher: Equatable, Sendable {
  public private(set) var windowIDs: [WindowID] = []
  public private(set) var selection = 0
  public private(set) var scope = RecentWindowsScope.all
  /// The monitor the switcher opened on, which the narrower scopes follow.
  public private(set) var monitorID: MonitorID?
  /// The only app listed, once a step asks for the current app.
  private var appID: String?

  public init() {}

  public var isOpen: Bool { !windowIDs.isEmpty }

  public var selectedWindowID: WindowID? {
    windowIDs.indices.contains(selection) ? windowIDs[selection] : nil
  }

  /// Opens on the windows in `scope`, or moves the selection while open, wrapping. Opening
  /// forward selects the latest window besides the current one, so a brief press goes back
  /// to it; opening backward selects the oldest. `sameApp` keeps the windows of the current
  /// app, or of the selected window's app while open.
  public mutating func step(
    forward: Bool, sameApp: Bool = false, scope: RecentWindowsScope = .all, on monitorID: MonitorID?,
    in state: RuntimeState
  ) {
    guard isOpen else {
      (self.scope, self.monitorID) = (scope, monitorID)
      // The selection leads the history while its focus is still being committed.
      let current = monitorID.flatMap(state.selectedWindowID(on:)) ?? state.recentWindowCandidates.first
      appID = sameApp ? current.flatMap { state.windows[$0]?.appID } : nil
      windowIDs = state.recentWindowCandidates(scope: scope, on: monitorID, appID: appID)
      guard !windowIDs.isEmpty else { return }
      selection = forward ? windowIDs.firstIndex { $0 != current } ?? 0 : windowIDs.count - 1
      return
    }
    if sameApp, appID == nil, let appID = selectedWindowID.flatMap({ state.windows[$0]?.appID }) {
      let listed = state.recentWindowCandidates(scope: self.scope, on: self.monitorID, appID: appID)
      // The selected window can leave the scope while the switcher is open.
      guard !listed.isEmpty else { return }
      self.appID = appID
      relist(listed)
    }
    selection = (selection + (forward ? 1 : windowIDs.count - 1)) % windowIDs.count
  }

  /// Changes what an open switcher lists; nil takes the next scope. A scope without windows is passed over.
  public mutating func setScope(_ scope: RecentWindowsScope?, in state: RuntimeState) {
    guard isOpen else { return }
    let scopes = RecentWindowsScope.allCases, current = scopes.firstIndex(of: self.scope)!
    let next = scope.map { [$0] } ?? Array(scopes[(current + 1)...] + scopes[..<current])
    for scope in next {
      let listed = state.recentWindowCandidates(scope: scope, on: monitorID, appID: appID)
      guard !listed.isEmpty else { continue }
      self.scope = scope
      return relist(listed)
    }
  }

  /// Like Niri, keeps the selected window, else the closest one before it.
  private mutating func relist(_ listed: [WindowID]) {
    let kept = windowIDs[...selection].last(where: listed.contains)
    selection = kept.flatMap(listed.firstIndex(of:)) ?? 0
    windowIDs = listed
  }

  /// Drops windows that left their workspace; a closed selection passes to the next window.
  public mutating func retainManagedWindows(in state: RuntimeState) {
    let locations = state.windowLocationMap()
    let before = windowIDs[..<min(selection, windowIDs.count)].filter { locations[$0] != nil }.count
    windowIDs.removeAll { locations[$0] == nil }
    selection = min(before, max(windowIDs.count - 1, 0))
  }

  public mutating func close() -> WindowID? {
    defer { self = RecentWindowsSwitcher() }
    return selectedWindowID
  }
}
