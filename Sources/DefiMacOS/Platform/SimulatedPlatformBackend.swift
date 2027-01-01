import CoreGraphics
import DefiCore
import DefiModel
import Foundation

/// In-process OS boundary for headless daemon tests. When attached to `MacOSPlatform`,
/// frame writes, focus mutations, close-button presses, quit requests, drag previews, and scroll-pan detents
/// run against a simulated desktop instead of Accessibility, WindowServer, or AppKit panels.
@NavigationActor
package protocol SimulatedPlatformBackend: AnyObject {
  func applyFrames(
    _ assignments: [FrameAssignment],
    hiddenWindowIDs: Set<WindowID>,
    skippedWindowIDs: Set<WindowID>,
    positionsOnly: Bool,
    animated: Bool,
    source: String
  ) -> [WindowID: Rect]

  func focusWindow(
    _ windowID: WindowID,
    completion: (@NavigationActor @Sendable (NativeFocusResult) -> Void)?
  ) -> NativeFocusRequestID

  func cancelFocus(_ requestID: NativeFocusRequestID) -> Bool

  func warpCursor(toCenterOf frame: Rect)

  func pressCloseButton(_ windowID: WindowID) -> Bool

  func quitApplication(_ processID: pid_t) -> Bool

  func askWidth(
    _ width: Double, for windowID: WindowID,
    completion: @escaping @NavigationActor @Sendable (Rect?) -> Void)

  func windowServerFrame(_ windowID: WindowID) -> Rect?

  func isWindowOnScreen(_ windowID: WindowID) -> Bool

  func presentWindowProxyPreview(
    _ frames: [WindowID: Rect],
    heldWindowID: WindowID,
    rejectedFrame: Rect?,
    hint: Rect?
  )

  func endWindowProxyPreview()

  func beginScrollPanDetents(
    _ id: UInt64,
    landing: @escaping @Sendable (Double) -> Int?
  )

  func endScrollPan()

  func cancelScrollPan()
}
