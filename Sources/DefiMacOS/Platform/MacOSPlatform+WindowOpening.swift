import AppKit
import ApplicationServices
import DefiCore
import DefiModel
import Synchronization

@MainActor
extension MacOSPlatform {
  /// Holds the screen as soon as WindowServer shows a new window: Accessibility reports it up
  /// to 100 ms later, or never for the first window of an app just launched, and macOS's own
  /// placement showed meanwhile. `unannounced` gets the app when only this event tells of its window.
  func holdForShownWindow(_ number: CGWindowID, unannounced: @escaping @MainActor @Sendable (pid_t) -> Void) {
    guard RibbonProxyRenderer.shared.enabled, NSApplication.shared.window(withWindowNumber: Int(number)) == nil,
      let info = ribbonProxyWindowDescriptions([number]).first,
      let processID = info.cgWindowOwnerPID, processID != getpid(), let frame = info.cgWindowRect
    else { return }
    let shown = info.cgWindowIsOnscreen, traits = SkyLight.windowTraits(number)
    guard shown
      ? shownWindowOpensColumn(layer: info.cgWindowLayer, frame: frame, alpha: info.cgWindowAlpha, traits: traits)
      : ComingWindow(layer: info.cgWindowLayer, frame: frame, traits: traits) != .other,
      NSRunningApplication(processIdentifier: processID)?.activationPolicy == .regular,
      // This event still comes once the permission is revoked, when no layout can follow.
      AccessibilityPermission.isTrusted()
    else { return }
    let opening = ProcessInfo.processInfo.systemUptime
    // An input method's candidate list opens in the app typed into: only Accessibility tells it apart.
    if opening - userInputTracker.snapshot.latestTyping < 0.5, inputMethodEnabled() { return }
    guard shown else {
      // The event can come before the window is on screen. One that never shows is on a Space
      // that is not showing: nothing here moves for it.
      followNewWindow(of: processID, number: number, opening: opening) { [weak self] in
        self?.holdForShownWindow(number, unannounced: unannounced)
      }
      return
    }
    guard !windowOpenedBefore(number, processID: processID, shown: true) else { return }
    let provider = windowIDProvider, title = openingWindowTitle(number)
    NavigationActor.enqueue { [weak self] in
      guard let self, opening >= latestOpening, !lastSnapshotWindows.contains(where: { window in
        // Known already, or a new tab showing over its group's window: nothing opens.
        window.id.rawValue == UInt64(number) || window.processID == processID
          && frameDistance(latestObservedFrames[window.id] ?? window.frame, frame) <= 2
      }) else { return }
      latestOpening = opening
      openingGuess = nil
      wrongOpeningGuesses.remove(processID)
      // Without its number: shown a frame ago, it is not too late to hide.
      holdWindowProxiesForOpening(processID, windowNumber: nil, title: title)
      // The window opens a column: an app busy launching can take longer than a hold lasts to say so.
      RibbonProxyPresenter.extendHolds(to: 0.8)
      DispatchQueue.global(qos: .userInteractive).async { [weak self] in
        while ProcessInfo.processInfo.systemUptime - opening < 0.8 {
          if let answer = shownWindowFrame(number, processID: processID, provider: provider) {
            let title = self?.openingWindowTitle(number)
            return NavigationActor.enqueue { [weak self] in
              guard let self, latestOpening == opening else { return }
              releaseOpeningHoldUnlessOwnWindow(processID, title: title, at: answer)
            }
          }
          usleep(20_000)
        }
      }
    }
    if (applicationWindowCounts[processID] ?? 0) == 0 { unannounced(processID) }
  }

  /// An app has a window made 20 to 50 ms before it shows it. WindowServer reports it too late to
  /// hide the first frame, and answers nobody for 5 to 15 ms while it prepares one: the hold starts
  /// from what it says of the window meanwhile. `number` is nil until the app names its window.
  /// `launching`: nothing announces the first windows of an app whose Accessibility observer does not
  /// exist yet. WindowServer has them about 0.1 s before they show.
  @discardableResult
  func followNewWindow(of processID: pid_t, number: CGWindowID? = nil, opening: TimeInterval,
    launching: Bool = false,
    shown: @escaping @MainActor @Sendable () -> Void = {}) -> NewWindowFollow? {
    guard RibbonProxyRenderer.shared.enabled else { return nil }
    noteInputOtherThanTyping()
    let follow = NewWindowFollow()
    let siblings = processIDs.filter { $0.value == processID }.compactMap { CGWindowID(exactly: $0.key.rawValue) }
    let guesses = !siblings.contains { SkyLight.windowTraits($0).map { showsSheetOrZooms(tags: $0.tags) } ?? false }
    DispatchQueue.global(qos: .userInteractive).async { [weak self] in
      let shows = windowShowsAsColumn(number, opening: opening, launching: launching, hasEnded: { follow.hasEnded }, read: { followed in
        // WindowServer's list is read on the main thread only: see docs/internals/runtime-isolation.md.
        DispatchQueue.main.sync { newestWindows(of: processID, including: followed) }
      }, report: { window, coming, next in
        guard guesses || coming != .made else { return }
        let title = coming == .made ? self?.openingWindowTitle(window) : nil
        NavigationActor.enqueue { [weak self] in
          self?.guessOpening(from: coming, window, title: title, next: next, processID: processID, opening: opening, launching: launching)
        }
      })
      // Its own event reports it from here.
      if shows { DispatchQueue.main.async(execute: shown) }
      // Its event takes the hold over; one refused there must not leave it.
      if shows { usleep(100_000) }
      NavigationActor.enqueue { [weak self] in
        if self?.openingGuess?.opening == opening { self?.dropOpeningGuess(launching: launching) }
      }
    }
    return follow
  }
}

extension MacOSPlatform {
  @NavigationActor
  private func guessOpening(from coming: ComingWindow, _ number: CGWindowID, title: String?, next: CGWindowID?, processID: pid_t,
    opening: TimeInterval, launching: Bool) {
    ribbonProxyLogger.notice("open-coming pid=\(processID) window=\(number) \(String(describing: coming), privacy: .public)")
    if coming == .other, openingGuess?.number == number {
      if let next { openingGuess?.number = next } else { dropOpeningGuess(launching: launching) }
    }
    guard coming == .made, opening >= latestOpening, !wrongOpeningGuesses.contains(processID),
      !RibbonProxyPresenter.isHoldingAny else { return }
    // Let go for a dialog, a hold on older pictures would blink out what was typed or scrolled since.
    let scrolled = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel)
    holdWindowProxiesForOpening(processID, windowNumber: nil, title: title,
      picturedSince: max(userInputTracker.snapshot.latestTyping, ProcessInfo.processInfo.systemUptime - scrolled))
    guard RibbonProxyPresenter.isHoldingAny else { return }
    latestOpening = opening
    openingGuess = (opening, number, processID)
    if launching { RibbonProxyPresenter.extendHolds(to: 0.8) }
  }

  /// The window the screen holds for has no column. An app that keeps making such windows, as
  /// Photoshop its task bar at every zoom, would freeze the screen each time: it gets no other
  /// guess until it opens a column.
  @NavigationActor
  private func dropOpeningGuess(launching: Bool) {
    guard let guess = openingGuess else { return }
    openingGuess = nil
    // The layout opened it already, and took the hold over.
    guard !lastSnapshotWindows.contains(where: { $0.id.rawValue == UInt64(guess.number) && !$0.floating }) else { return }
    // An app launches once: its helper windows say nothing of the ones it makes later.
    if !launching {
      wrongOpeningGuesses = wrongOpeningGuesses.filter(processIsRunning)
      wrongOpeningGuesses.insert(guess.processID)
    }
    RibbonProxyPresenter.releaseHolds()
  }
}

/// Ends early for a window that opened before: Chromium reports its link bubble created at each hover.
final class NewWindowFollow: Sendable {
  private let ended = Atomic(false)
  var hasEnded: Bool { ended.load(ordering: .relaxed) }
  func end() { ended.store(true, ordering: .relaxed) }
}

struct NewestWindow {
  let number: CGWindowID, coming: ComingWindow, hasNoSizeYet: Bool, showsAsColumn: Bool
}

/// Follows an app's new window until it shows as a column: false once ended or too late.
/// Reports each change of what is known of it meanwhile, with another window that can still become one:
/// AppKit makes a helper that never shows next to the first window of an app.
func windowShowsAsColumn(
  _ number: CGWindowID?, opening: TimeInterval, launching: Bool = false, hasEnded: () -> Bool, read: ([CGWindowID]) -> [NewestWindow],
  report: (CGWindowID, ComingWindow, CGWindowID?) -> Void,
  now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, pause: (TimeInterval) -> Void = { usleep(UInt32($0 * 1_000_000)) }
) -> Bool {
  var said: [CGWindowID: ComingWindow] = [:]
  // An announced window is there within 20 ms. A link bubble shown again never is.
  var deadline = opening + (launching ? 1 : number == nil ? 0.04 : 0.12)
  while !hasEnded(), now() < deadline {
    let windows = read([number].compactMap(\.self) + said.keys)
    // Closed before it showed, as when an app hands over to its running copy and quits.
    for gone in said.keys where said[gone] != .other && !windows.contains(where: { $0.number == gone }) {
      said[gone] = .other
      report(gone, .other, said.filter { $0.value != .other }.keys.min())
    }
    // One with a size was shown before, or is parked elsewhere.
    for window in windows where window.number == number || said[window.number] != nil || window.hasNoSizeYet {
      if window.showsAsColumn { return true }
      if said.isEmpty, !launching { deadline = opening + 0.12 }
      // Font Book shows its window 0.5 s after it makes it.
      if launching, said[window.number] == nil, window.coming != .other { deadline = min(now() + 0.8, opening + 2) }
      guard said.updateValue(window.coming, forKey: window.number) != window.coming else { continue }
      report(window.number, window.coming, said.filter { $0.value != .other }.keys.min())
    }
    // Each read takes the main thread: only the first sign of an announced window is urgent.
    pause(said.isEmpty && !launching ? 0.002 : 0.008)
  }
  return false
}

/// What WindowServer tells of a window it does not draw yet, by the tags read on macOS 27.3
/// from when an app makes it until it shows.
enum ComingWindow: Equatable {
  /// The app only starts to make it: nothing tells yet what it is.
  case made
  /// It looks like a column: its showing tells.
  case likely
  case other

  init(layer: Int?, frame: Rect, traits: (tags: UInt64, parentID: UInt32)?) {
    guard let traits, layer == 0, traits.parentID == 0 else { self = .other; return }
    if traits.tags == 1 << 32 { self = .made; return }
    // A new tab has its size, over its group's window, before it is ordered in (bit 13).
    let isTab = traits.tags & 1 << 13 == 0 && frame.width > 0 && frame.height > 0
    self = traits.tags & columnTags == columnTags && !isTab ? .likely : .other
  }
}

/// A window with a sheet, or about to go native fullscreen, loses both of these bits: what its
/// app makes then is no new column, and a still screen would cover macOS's animation.
func showsSheetOrZooms(tags: UInt64) -> Bool { tags & 1 << 57 != 0 && tags & 0x40_0400 == 0 }

/// Public, but unavailable in Swift: it returns window numbers in place of objects.
private let windowListCreate: (@convention(c) (UInt32, CGWindowID) -> Unmanaged<CFArray>?)? = SkyLight.symbol("CGWindowListCreate")

/// Window numbers only grow, and describing every window takes 10 ms.
@MainActor
private func newestWindows(of processID: pid_t, including followed: [CGWindowID]) -> [NewestWindow] {
  let all = windowListCreate?(CGWindowListOption.optionAll.rawValue, kCGNullWindowID)?.takeRetainedValue()
  let numbers = (0..<(all.map(CFArrayGetCount) ?? 0)).map { CGWindowID(UInt(bitPattern: CFArrayGetValueAtIndex(all, $0))) }
  let newest = ribbonProxyWindowDescriptions(Array(Set(numbers.sorted().suffix(12) + followed)))
  return newest.compactMap { info in
    guard info.cgWindowOwnerPID == processID, let window = info.cgWindowID, let frame = info.cgWindowRect else { return nil }
    let traits = SkyLight.windowTraits(window), onScreen = info.cgWindowIsOnscreen
    return NewestWindow(number: window,
      coming: onScreen ? .other : ComingWindow(layer: info.cgWindowLayer, frame: frame, traits: traits),
      hasNoSizeYet: !onScreen && (frame.width == 0 || frame.height == 0),
      showsAsColumn: onScreen
        && shownWindowOpensColumn(layer: info.cgWindowLayer, frame: frame, alpha: info.cgWindowAlpha, traits: traits))
  }
}

/// A document window (bit 0) that macOS can tile (bits 56 and 57). Popovers, sheets and child
/// windows have a parent; panels, splash screens, dialogs and fixed-size windows lack the tags.
private let columnTags: UInt64 = 3 << 56 | 1

/// Whether a window WindowServer just showed is one the ribbon opens a column for. `traits` is
/// nil without the private metadata: Accessibility then tells, as it does for the windows refused here.
func shownWindowOpensColumn(layer: Int?, frame: Rect, alpha: Double, traits: (tags: UInt64, parentID: UInt32)?) -> Bool {
  guard let traits else { return false }
  return layer == 0 && alpha > 0 && frame.width > 100 && frame.height > 100
    && traits.tags & columnTags == columnTags && traits.parentID == 0
}

/// What the app says of a window WindowServer shows, as `ownWindowFrame`; nil until it answers.
private func shownWindowFrame(_ number: CGWindowID, processID: pid_t, provider: AXWindowIDProvider) -> Rect?? {
  let application = AXUIElementCreateApplication(processID)
  let window = AXMessagingTimeoutAccess.shared.withTimeout(
    accessibilityReadTimeoutSeconds, elements: [application]
  ) { () -> AXUIElement? in
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success
    else { return nil }
    return (value as? [AXUIElement])?.first { provider.probedWindowID(for: $0) == number }
  }
  return window.flatMap(ownWindowFrame)
}
