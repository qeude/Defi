import Foundation
import Testing

@testable import DefiMacOS
@testable import DefiUI

private enum Bound { @TaskLocal static var value = false }

/// macOS 15's Swift runtime aborts when an `isolated deinit` runs outside a task with a
/// task-local bound. Dispatching onto the main queue runs outside any Swift task.
struct DeinitWithTaskLocalTests {
  @Test func mainActorObjectsReleaseWithTaskLocalBound() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async {
        #expect(withUnsafeCurrentTask { $0 } == nil)
        MainActor.assumeIsolated {
          Bound.$value.withValue(true) {
            AccessibilityPermissionMonitor(center: NotificationCenter()) { _ in false }.start {}
            _ = KeyboardLayoutObserver {}
            _ = OverviewController(focusWindow: { _, _, _, _ in }, focusWorkspace: { _, _ in },
              drop: { _, _, _, _, _ in }, activateMonitor: { _ in }, openStateChanged: { _ in },
              notificationCenter: NotificationCenter(), commitScrollOffsets: { _ in })
          }
        }
        continuation.resume()
      }
    }
  }
}
