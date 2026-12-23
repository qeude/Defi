import AppKit

@MainActor
private final class ExplicitAXRaiseWindow: NSWindow {
  override func accessibilityPerformRaise() -> Bool {
    orderFrontRegardless()
    return true
  }
}

@MainActor
private final class DesktopFocusFixtureDelegate: NSObject, NSApplicationDelegate {
  private var window: NSWindow?

  private func open(_ title: String) {
    window?.close()
    let window = ExplicitAXRaiseWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 440),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false
    )
    window.title = title
    window.isReleasedWhenClosed = false
    window.level = .normal
    window.hidesOnDeactivate = false
    window.animationBehavior = .none
    let textField = NSTextField(string: "Editable native focus fixture")
    textField.frame = NSRect(x: 24, y: 24, width: 560, height: 28)
    window.contentView?.addSubview(textField)
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(textField)
    self.window = window
    NSApplication.shared.activate()
  }

  private func handle(_ line: String) {
    if line.hasPrefix("window ") {
      open(String(line.dropFirst(7)))
    } else if line == "close" {
      window?.close()
      window = nil
    } else if line.hasPrefix("yield "), let pid = pid_t(line.dropFirst(6)) {
      // Cooperative activation: only the active app can let the test runner activate.
      NSRunningApplication(processIdentifier: pid).map { NSApplication.shared.yieldActivation(to: $0) }
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    DispatchQueue.global().async {
      while let line = readLine() {
        DispatchQueue.main.async { self.handle(line) }
      }
      DispatchQueue.main.async { NSApplication.shared.terminate(nil) }
    }
  }
}

@main
private struct DesktopFocusFixture {
  @MainActor static func main() {
    let application = NSApplication.shared
    let delegate = DesktopFocusFixtureDelegate()
    application.setActivationPolicy(.regular)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
  }
}
