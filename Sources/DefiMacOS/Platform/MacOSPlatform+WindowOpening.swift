import AppKit
import ApplicationServices
import DefiCore
import DefiModel

@MainActor
extension MacOSPlatform {
  /// Holds the screen as soon as WindowServer shows a new window: Accessibility reports it up
  /// to 100 ms later, or never for the first window of an app just launched, and macOS's own
  /// placement showed meanwhile. Returns the app when only this event tells of its window.
  func holdForShownWindow(_ number: CGWindowID) -> pid_t? {
    guard RibbonProxyRenderer.shared.enabled, NSApplication.shared.window(withWindowNumber: Int(number)) == nil,
      let info = ribbonProxyWindowDescriptions([number]).first,
      // False on a Space that is not showing: nothing here moves for that window.
      info.cgWindowIsOnscreen,
      let processID = info.cgWindowOwnerPID, processID != getpid(), let frame = info.cgWindowRect,
      shownWindowOpensColumn(layer: info.cgWindowLayer, frame: frame, alpha: info.cgWindowAlpha,
        traits: SkyLight.windowTraits(number)),
      NSRunningApplication(processIdentifier: processID)?.activationPolicy == .regular,
      // This event still comes once the permission is revoked, when no layout can follow.
      AccessibilityPermission.isTrusted()
    else { return nil }
    let opening = ProcessInfo.processInfo.systemUptime
    // An input method's candidate list opens in the app typed into: only Accessibility tells it apart.
    if opening - userInputTracker.snapshot.latestTyping < 0.5, inputMethodEnabled() { return nil }
    guard !windowOpenedBefore(number, processID: processID, shown: true) else { return nil }
    let provider = windowIDProvider
    NavigationActor.enqueue { [weak self] in
      guard let self, opening >= latestOpening, !lastSnapshotWindows.contains(where: { window in
        // Known already, or a new tab showing over its group's window: nothing opens.
        window.id.rawValue == UInt64(number) || window.processID == processID
          && frameDistance(latestObservedFrames[window.id] ?? window.frame, frame) <= 2
      }) else { return }
      latestOpening = opening
      // Without its number: shown a frame ago, it is not too late to hide.
      holdWindowProxiesForOpening(processID, windowNumber: nil)
      // The window opens a column: an app busy launching can take longer than a hold lasts to say so.
      RibbonProxyPresenter.extendHolds(to: 0.8)
      DispatchQueue.global(qos: .userInteractive).async { [weak self] in
        while ProcessInfo.processInfo.systemUptime - opening < 0.8 {
          if let answer = shownWindowFrame(number, processID: processID, provider: provider) {
            return NavigationActor.enqueue { [weak self] in
              guard let self, latestOpening == opening else { return }
              releaseOpeningHoldUnlessOwnWindow(processID, at: answer)
            }
          }
          usleep(20_000)
        }
      }
    }
    return (applicationWindowCounts[processID] ?? 0) == 0 ? processID : nil
  }
}

/// Whether a window WindowServer just showed is one the ribbon opens a column for. `traits` is
/// nil without the private metadata: Accessibility then tells, as it does for the windows refused here.
func shownWindowOpensColumn(layer: Int?, frame: Rect, alpha: Double, traits: (tags: UInt64, parentID: UInt32)?) -> Bool {
  // A document window (bit 0) that macOS can tile (bits 56 and 57). Popovers, sheets and child
  // windows have a parent; panels, splash screens, dialogs and fixed-size windows lack the tags.
  let column: UInt64 = 3 << 56 | 1
  guard let traits else { return false }
  return layer == 0 && alpha > 0 && frame.width > 100 && frame.height > 100
    && traits.tags & column == column && traits.parentID == 0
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
