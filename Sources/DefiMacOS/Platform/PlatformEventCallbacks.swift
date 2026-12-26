import AppKit
import ApplicationServices
import CoreGraphics
import DefiModel

func registerNotificationBatch(
  notifications: [String],
  add: (String) -> AXError,
  remove: (String) -> Void
) -> AXError {
  var registered: [String] = []
  for notification in notifications {
    let result = add(notification)
    guard result == .success || result == .notificationAlreadyRegistered else {
      for registeredNotification in registered {
        remove(registeredNotification)
      }
      return result
    }
    registered.append(notification)
  }
  return .success
}

func notificationObservationRetryDelays(for kind: NotificationObservationKind) -> [TimeInterval] {
  // A launching app refuses its observer for seconds (cannotComplete), so its retries span a launch.
  kind == .applicationTopology ? [0.25, 0.5, 1, 2, 4] : [0, 0]
}

func notificationObservationMaxAttempts(for kind: NotificationObservationKind) -> Int {
  notificationObservationRetryDelays(for: kind).count + 1
}

enum NotificationObservationKind: String, CaseIterable {
  case applicationTopology = "app"
  case windowTopology = "window"
  case frame
}

typealias NotificationObservationFailureCounts = [
  NotificationObservationKind: [pid_t: Int]
]

struct NotificationObservationFailure {
  let processID: pid_t
  let attempts: Int
  let error: AXError
  let retryAfter: TimeInterval
}

func observedWindowCount(
  _ required: [pid_t: [AXUIElement]],
  coveredBy observed: [pid_t: [AXUIElement]]
) -> Int {
  required.reduce(into: 0) { count, entry in
    let observedWindows = observed[entry.key] ?? []
    count += entry.value.filter { requiredWindow in
      observedWindows.contains(where: { CFEqual($0, requiredWindow) })
    }.count
  }
}

/// Leaves one request with an app that stopped answering, off the main thread: it returns when the app runs again.
func awaitApplicationAnswer(processID: pid_t, answered: @escaping @MainActor @Sendable () -> Void) {
  DispatchQueue.global(qos: .utility).async {
    let application = AXUIElementCreateApplication(processID)
    AXUIElementSetMessagingTimeout(application, Float(reliableObservationWatchdogInterval))
    var role: CFTypeRef?
    guard AXUIElementCopyAttributeValue(application, kAXRoleAttribute as CFString, &role) != .cannotComplete
    else { return }
    DispatchQueue.main.async { answered() }
  }
}

func displayReconfigurationCallback(
  _: CGDirectDisplayID,
  _ flags: CGDisplayChangeSummaryFlags,
  _ context: UnsafeMutableRawPointer?
) {
  // The begin callback precedes every change; the matching end callback carries it.
  guard let context, !flags.contains(.beginConfigurationFlag),
    !flags.isDisjoint(with: displayReconfigurationChanges)
  else { return }
  let monitor = Unmanaged<PlatformEventMonitor>
    .fromOpaque(context)
    .takeUnretainedValue()
  Task { @MainActor [weak monitor] in
    monitor?.handler(.screens, nil)
  }
}

private let displayReconfigurationChanges: CGDisplayChangeSummaryFlags = [
  .addFlag, .removeFlag, .movedFlag, .setModeFlag, .setMainFlag, .desktopShapeChangedFlag,
  .enabledFlag, .disabledFlag, .mirrorFlag, .unMirrorFlag,
]
