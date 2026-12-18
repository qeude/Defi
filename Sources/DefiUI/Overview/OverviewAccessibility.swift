import AppKit

/// The display options the Overview reads on every frame, kept until macOS reports a change.
@MainActor
final class AccessibilityDisplayOptions {
  static let shared = AccessibilityDisplayOptions()
  private(set) var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  private(set) var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

  private init() {
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        let options = AccessibilityDisplayOptions.shared
        options.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        options.reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      }
    }
  }
}
