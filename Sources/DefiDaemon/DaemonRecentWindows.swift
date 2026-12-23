import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import DefiUI

@NavigationActor
extension Daemon {
  func handleRecentWindows(
    _ action: RecentWindowsAction, inputTimestamp: TimeInterval? = nil, receivedAt: TimeInterval? = nil
  ) -> CommandResponse {
    switch action {
    case .next, .previous, .nextInApp, .previousInApp:
      guard !overviewState.isOpen else {
        return .failure("recent windows are unavailable while the Overview is open")
      }
      let opening = !recentWindows.isOpen
      recentWindows.step(
        forward: action == .next || action == .nextInApp,
        sameApp: action == .nextInApp || action == .previousInApp,
        on: activeMonitorID ?? state.monitors.first?.id, in: state)
      guard recentWindows.isOpen else { return .failure("no managed window to switch to") }
      guard opening else {
        presentRecentWindows()
        return .success()
      }
      hotKeys?.setRecentWindowsOpen(true)
      // Like Niri's open delay: a brief press switches without drawing anything.
      recentWindowsShowTask = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, let self, self.recentWindows.isOpen else { return }
        self.recentWindowsShowTask = nil
        self.recentWindowsVisible = true
        self.presentRecentWindows()
      }
      return .success()
    case .scopeAll, .scopeMonitor, .scopeWorkspace, .scopeNext:
      let scope: RecentWindowsScope? = switch action {
      case .scopeAll: .all
      case .scopeMonitor: .monitor
      case .scopeWorkspace: .workspace
      default: nil
      }
      recentWindows.setScope(scope, in: state)
      presentRecentWindows()
      return .success()
    case .confirm:
      guard let windowID = closeRecentWindows() else { return .success() }
      return handle("focus-window-id \(windowID.rawValue)", inputTimestamp: inputTimestamp, receivedAt: receivedAt)
    case .cancel:
      closeRecentWindows()
      return .success()
    }
  }

  /// Closes the switcher without focusing anything and returns its selection.
  @discardableResult
  func closeRecentWindows() -> WindowID? {
    guard recentWindows.isOpen else { return nil }
    recentWindowsShowTask?.cancel()
    recentWindowsShowTask = nil
    hotKeys?.setRecentWindowsOpen(false)
    if recentWindowsVisible {
      recentWindowsVisible = false
      DispatchQueue.main.async { [self] in recentWindowsController?.close() }
    }
    return recentWindows.close()
  }

  /// Windows that close while the switcher is open leave it; the Overview closes it.
  func refreshRecentWindowsIfOpen() {
    guard recentWindows.isOpen else { return }
    var retained = recentWindows
    retained.retainManagedWindows(in: state)
    // Close before pruning: an emptied switcher would read as already closed.
    guard retained.isOpen, !overviewState.isOpen else {
      closeRecentWindows()
      return
    }
    recentWindows = retained
    presentRecentWindows()
  }

  private func presentRecentWindows() {
    guard recentWindowsVisible else { return }
    let entries = recentWindows.windowIDs.map {
      RecentWindowsEntry(id: $0, title: state.windows[$0]?.title ?? "", processID: state.windows[$0]?.processID)
    }
    let (selection, monitorID, previews) =
      (recentWindows.selection, recentWindows.monitorID, config.overview.windowPreviews)
    DispatchQueue.main.async { [self] in
      let controller = recentWindowsController ?? RecentWindowsController()
      recentWindowsController = controller
      controller.show(entries, selection: selection, on: monitorID, previews: previews)
    }
  }
}
