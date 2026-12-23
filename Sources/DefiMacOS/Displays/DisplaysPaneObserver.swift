import AppKit
import ApplicationServices

/// The Displays pane's name in every language: System Settings can run in its own language.
/// Empty when macOS no longer keeps the names there.
func displaysPaneNames(
  at url: URL = URL(fileURLWithPath:
    "/System/Library/ExtensionKit/Extensions/DisplaysExt.appex/Contents/Resources/InfoPlist.loctable")
) -> Set<String> {
  guard let data = try? Data(contentsOf: url),
    let table = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
  else { return [] }
  return Set(table.values.compactMap { ($0 as? [String: Any])?["CFBundleDisplayName"] as? String })
}

/// System Settings titles its window after the pane it shows. Without names to compare, any pane may be Displays.
func displaysPaneIsShown(windowTitles: [String], paneNames: Set<String>) -> Bool {
  paneNames.isEmpty || !paneNames.isDisjoint(with: windowTitles)
}

/// Reports whether System Settings is the active app and shows its Displays pane.
@MainActor
final class DisplaysPaneObserver {
  private static let retryDelay = 0.25
  private static let maxAttempts = 20
  private let paneNames = displaysPaneNames()
  private let report: @MainActor (Bool) -> Void
  private var application: AXUIElement?
  private var observer: AXObserver?
  /// Drops the retries of an earlier activation.
  private var generation = 0

  init(report: @escaping @MainActor (Bool) -> Void) { self.report = report }

  func applicationActivated(_ application: NSRunningApplication?) {
    generation += 1
    if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
    observer = nil
    self.application = nil
    guard let application, application.bundleIdentifier == "com.apple.systempreferences" else {
      report(false)
      return
    }
    self.application = AXUIElementCreateApplication(application.processIdentifier)
    refresh()
  }

  /// System Settings refuses Accessibility calls for a moment while it launches.
  private func refresh(attempt: Int = 1) {
    guard let application else { return }
    let titles = AXMessagingTimeoutAccess.shared.withTimeout(
      observerSubscriptionTimeoutSeconds, elements: [application]
    ) { observe(application) ? windowTitles(of: application) : nil }
    if let titles {
      report(displaysPaneIsShown(windowTitles: titles, paneNames: paneNames))
    } else if attempt < Self.maxAttempts {
      let generation = generation
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in
        guard let self, self.generation == generation else { return }
        refresh(attempt: attempt + 1)
      }
    } else {
      report(true) // An unknown pane may be Displays, which must show the desk.
    }
  }

  private func observe(_ application: AXUIElement) -> Bool {
    guard observer == nil else { return true }
    var processID: pid_t = 0
    var created: AXObserver?
    guard AXUIElementGetPid(application, &processID) == .success,
      AXObserverCreate(processID, { _, _, _, context in
        guard let context else { return }
        let pane = Unmanaged<DisplaysPaneObserver>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { pane.refresh() }
      }, &created) == .success, let created
    else { return false }
    // A window can open with its title already set, which posts no title change.
    for notification in [kAXTitleChangedNotification, kAXWindowCreatedNotification] {
      guard AXObserverAddNotification(
        created, application, notification as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success
      else { return false }
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
    observer = created
    return true
  }

  private func windowTitles(of application: AXUIElement) -> [String]? {
    guard let windows = copyAXAttribute(application, name: kAXWindowsAttribute) as? [AXUIElement] else { return nil }
    let titles = windows.compactMap { window in
      AXMessagingTimeoutAccess.shared.withTimeout(observerSubscriptionTimeoutSeconds, elements: [window]) {
        copyAXAttribute(window, name: kAXTitleAttribute) as? String
      }
    }
    return titles.count == windows.count ? titles : nil
  }
}
