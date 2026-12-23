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
  /// System Settings can take the whole timeout to answer, which the main thread must never wait for.
  private static let reads = DispatchQueue(label: "defi.displays-pane.reads", qos: .userInitiated)
  private let paneNames = displaysPaneNames()
  private let report: @MainActor (Bool) -> Void
  private var processID: pid_t?
  private var observer: AXObserver?
  /// The latest read wins: an older one, or its retries, must not report.
  private var generation = 0

  private struct Reading: @unchecked Sendable {
    let observer: AXObserver
    let titles: [String]
  }

  init(report: @escaping @MainActor (Bool) -> Void) { self.report = report }

  func applicationActivated(_ application: NSRunningApplication?) {
    generation += 1
    if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
    observer = nil
    processID = nil
    guard let application, application.bundleIdentifier == "com.apple.systempreferences" else {
      report(false)
      return
    }
    processID = application.processIdentifier
    refresh()
  }

  fileprivate func refresh() {
    generation += 1
    read(generation: generation, attempt: 1)
  }

  private func read(generation: Int, attempt: Int) {
    guard self.generation == generation, let processID else { return }
    nonisolated(unsafe) let known = observer, context = Unmanaged.passUnretained(self).toOpaque()
    Self.reads.async { [weak self] in
      let application = AXUIElementCreateApplication(processID)
      let reading = AXMessagingTimeoutAccess.shared.withTimeout(
        observerSubscriptionTimeoutSeconds, elements: [application]
      ) { () -> Reading? in
        guard let observer = known ?? makeObserver(of: application, processID: processID, context: context),
          let titles = windowTitles(of: application)
        else { return nil }
        return Reading(observer: observer, titles: titles)
      }
      DispatchQueue.main.async { self?.finish(reading, generation: generation, attempt: attempt) }
    }
  }

  private func finish(_ reading: Reading?, generation: Int, attempt: Int) {
    guard self.generation == generation else { return }
    if let reading {
      if observer == nil {
        observer = reading.observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(reading.observer), .commonModes)
      }
      report(displaysPaneIsShown(windowTitles: reading.titles, paneNames: paneNames))
    } else if attempt < Self.maxAttempts {
      // System Settings refuses Accessibility calls for a moment while it launches.
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in
        self?.read(generation: generation, attempt: attempt + 1)
      }
    } else {
      report(true) // An unknown pane may be Displays, which must show the desk.
    }
  }
}

/// Its run loop source is added once the first read succeeds; changes posted before that wait in it.
private func makeObserver(
  of application: AXUIElement, processID: pid_t, context: UnsafeMutableRawPointer
) -> AXObserver? {
  var created: AXObserver?
  guard AXObserverCreate(processID, { _, _, _, context in
    guard let context else { return }
    let pane = Unmanaged<DisplaysPaneObserver>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated { pane.refresh() }
  }, &created) == .success, let created else { return nil }
  // A window can open with its title already set, which posts no title change.
  for notification in [kAXTitleChangedNotification, kAXWindowCreatedNotification] {
    guard AXObserverAddNotification(created, application, notification as CFString, context) == .success
    else { return nil }
  }
  return created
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
