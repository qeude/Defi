import AppKit
import ApplicationServices
import DefiModel

struct AXFocusOperations: @unchecked Sendable {
  var targetIsFocused: (AXUIElement, AXUIElement) -> Bool = { element, application in
    AXMessagingTimeoutAccess.shared.withTimeout(frameRefreshInterval, elements: [application, element]) {
      // Main-window state alone does not establish the keyboard recipient.
      targetWindowFocusIsConfirmed(readFocused(element)) {
        var focusedWindow: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
          application, kAXFocusedWindowAttribute as CFString, &focusedWindow
        ) == .success, let focusedWindow,
          CFGetTypeID(focusedWindow) == AXUIElementGetTypeID()
        else { return false }
        return CFEqual(focusedWindow, element)
      }
    }
  }
  var setMain: (AXUIElement) -> AXError = { element in
    performAccessibilityWrite(on: element) {
      AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
  }
  var raise: (AXUIElement) -> AXError = { element in
    performAccessibilityWrite(on: element) { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
  }
  var applicationIsActive: (pid_t) -> Bool = {
    NSRunningApplication(processIdentifier: $0)?.isActive == true
  }
  /// Activation returns before the app orders its windows forward, and a window raised before
  /// that lands under them; waits, at most a quarter second, until the app's window is in front.
  /// A display limits the check to that display. Defi panels never count.
  var awaitFrontmostProcess: (pid_t, Rect?, () -> Bool) -> Void = { processID, display, isCurrent in
    let deadline = ProcessInfo.processInfo.systemUptime + 0.25
    let ownProcessID = getpid()
    while isCurrent(), ProcessInfo.processInfo.systemUptime < deadline,
      frontmostWindowProcessID(
        copyCGWindows(options: [.optionOnScreenOnly, .excludeDesktopElements]),
        on: display, excluding: ownProcessID
      ) != processID
    {
      usleep(8_000)
    }
  }
  var prepareActivation: () -> (AXUIElement) -> AXError = {
    let system = AXUIElementCreateSystemWide()
    return {
      AXUIElementSetAttributeValue(system, kAXFocusedApplicationAttribute as CFString, $0)
    }
  }
  var activateApplication: (pid_t) -> Bool = { processID in
    NSRunningApplication(processIdentifier: processID)?.activate() == true
      // Cooperative activation refuses activate() while Defi is a regular inactive app, as with Settings open.
      || frontmostAttributeWrite(processID)
  }
  var withTimeout: (Float, [AXUIElement], () -> Void) -> Void = { timeout, elements, perform in
    AXMessagingTimeoutAccess.shared.withTimeout(timeout, elements: elements, perform: perform)
  }
  var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

  /// A finite timeout: the default six seconds would hold every later focus request behind a hung app.
  private static func frontmostAttributeWrite(_ processID: pid_t) -> Bool {
    let application = AXUIElementCreateApplication(processID)
    return AXMessagingTimeoutAccess.shared.withTimeout(accessibilityReadTimeoutSeconds, elements: [application]) {
      AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
    }
  }

  private static func readFocused(_ element: AXUIElement) -> Bool? {
    var rawValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(
      element, kAXFocusedAttribute as CFString, &rawValue
    ) == .success, let rawValue, CFGetTypeID(rawValue) == CFBooleanGetTypeID()
    else { return nil }
    return CFBooleanGetValue(unsafeDowncast(rawValue, to: CFBoolean.self))
  }
}

/// The process owning the frontmost ordinary window on a display, skipping one process's windows.
func frontmostWindowProcessID(_ windows: [CGWindowRecord], on display: Rect?, excluding excludedProcessID: pid_t) -> pid_t? {
  windows.first { window in
    window.layer == 0 && window.processID != excludedProcessID
      && display.map { targetIntersects(window.frame, monitor: $0) } != false
  }?.processID
}
