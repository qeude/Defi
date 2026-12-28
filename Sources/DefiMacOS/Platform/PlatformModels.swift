import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

public struct MonitorSnapshot: Equatable, Sendable {
  public let id: MonitorID
  public let stableID: String?
  public let frame: Rect
  public let physicalFrame: Rect
  /// Height of the notch: a fullscreen video starts below it.
  public let notchHeight: Double
  public let refreshRateHz: Double
  /// The display's localized name, as System Settings shows it.
  public let name: String?

  public init(
    id: MonitorID,
    frame: Rect,
    stableID: String? = nil,
    physicalFrame: Rect? = nil,
    notchHeight: Double = 0,
    refreshRateHz: Double = 60,
    name: String? = nil
  ) {
    self.id = id
    self.name = name
    self.stableID = stableID
    self.frame = frame
    self.physicalFrame = physicalFrame ?? frame
    self.notchHeight = notchHeight
    self.refreshRateHz = refreshRateHz
  }

  /// Whether a window has the frame of a fullscreen video. A tiled window can fill the area below the notch
  /// too, so callers need another sign, such as a fullscreen Space.
  public func hasFullscreenVideoFrame(_ frame: Rect) -> Bool {
    let belowNotch = Rect(x: physicalFrame.x, y: physicalFrame.y + notchHeight,
      width: physicalFrame.width, height: physicalFrame.height - notchHeight)
    return fullscreenFrameMatches(frame, physicalFrame) || fullscreenFrameMatches(frame, belowNotch)
  }
}

public func monitorGeometryChanged(
  from previous: [MonitorSnapshot],
  to next: [MonitorSnapshot],
  tolerance: Double = 0.5
) -> Bool {
  guard previous.count == next.count else { return true }
  let previousByID = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
  for monitor in next {
    guard let old = previousByID[monitor.id] else { return true }
    for (lhs, rhs) in [
      (old.frame.x, monitor.frame.x),
      (old.frame.y, monitor.frame.y),
      (old.frame.width, monitor.frame.width),
      (old.frame.height, monitor.frame.height),
      (old.physicalFrame.x, monitor.physicalFrame.x),
      (old.physicalFrame.y, monitor.physicalFrame.y),
      (old.physicalFrame.width, monitor.physicalFrame.width),
      (old.physicalFrame.height, monitor.physicalFrame.height),
    ] where abs(lhs - rhs) > tolerance {
      return true
    }
  }
  return false
}

public struct DesktopSnapshot: Sendable {
  public let monitors: [MonitorSnapshot]
  public let windows: [Window]
  public let nativeFullscreenWindowIDs: Set<WindowID>
  public let activeNativeFullscreenWindowIDs: Set<WindowID>
  public let focusedWindowID: WindowID?
  public let nativeFocusChanged: Bool
  public let nativeFocusIsApplicationActivation: Bool
  public let applicationActivationTimestamp: TimeInterval?
  public let removedWindowIDs: Set<WindowID>
  public let explicitlyDestroyedWindowIDs: Set<WindowID>
  public let windowIDReplacements: [WindowID: WindowID]
  public let latestUserInputTimestamp: TimeInterval
  public let latestSwitchInputTimestamp: TimeInterval
  public let userInputAfterWindowTopology: Bool
  public let externallyChangedFrames: [WindowID: Rect]
  public let leftMouseButtonDown: Bool
  public let mouseResizeGestureObserved: Bool
  public let mouseFocusReleaseObserved: Bool
  public let nativeFocusObservedAfterMouseRelease: Bool
  public let mouseFocusIntentWindowID: WindowID?
  public let mouseFocusIntentTimestamp: TimeInterval?
  /// The latest press landed on a window of another app than the focused window's.
  public let mousePressedOtherApplication: Bool
  public let mousePressedDock: Bool
  public let keyboardFocusIntentTimestamp: TimeInterval?
  public let freshFrameObservationIDs: Set<WindowID>
  /// Windows not read for this snapshot, listed with the frame an earlier one saw.
  public let cachedWindowIDs: Set<WindowID>
  public let targetMismatches: [FrameMismatch]
  /// Windows WindowServer shows whose app discovery is still retrying.
  public let pendingWindowIDs: Set<WindowID>
  /// Known windows the user minimized or whose app is hidden: absent from `windows`, but not closed.
  public let hiddenWindowIDs: Set<WindowID>
  public let frontmostProcessID: pid_t?

  public init(
    monitors: [MonitorSnapshot],
    windows: [Window],
    nativeFullscreenWindowIDs: Set<WindowID> = [],
    activeNativeFullscreenWindowIDs: Set<WindowID> = [],
    focusedWindowID: WindowID?,
    nativeFocusChanged: Bool = false,
    nativeFocusIsApplicationActivation: Bool = false,
    applicationActivationTimestamp: TimeInterval? = nil,
    removedWindowIDs: Set<WindowID> = [],
    explicitlyDestroyedWindowIDs: Set<WindowID> = [],
    windowIDReplacements: [WindowID: WindowID] = [:],
    latestUserInputTimestamp: TimeInterval = 0,
    latestSwitchInputTimestamp: TimeInterval = 0,
    userInputAfterWindowTopology: Bool = false,
    externallyChangedFrames: [WindowID: Rect] = [:],
    leftMouseButtonDown: Bool = false,
    mouseResizeGestureObserved: Bool = false,
    mouseFocusReleaseObserved: Bool = false,
    nativeFocusObservedAfterMouseRelease: Bool = false,
    mouseFocusIntentWindowID: WindowID? = nil,
    mouseFocusIntentTimestamp: TimeInterval? = nil,
    mousePressedOtherApplication: Bool = false,
    mousePressedDock: Bool = false,
    keyboardFocusIntentTimestamp: TimeInterval? = nil,
    freshFrameObservationIDs: Set<WindowID>? = nil,
    cachedWindowIDs: Set<WindowID> = [],
    targetMismatches: [FrameMismatch] = [],
    pendingWindowIDs: Set<WindowID> = [],
    hiddenWindowIDs: Set<WindowID> = [],
    frontmostProcessID: pid_t? = nil
  ) {
    self.monitors = monitors
    self.windows = windows
    self.nativeFullscreenWindowIDs = nativeFullscreenWindowIDs
    self.activeNativeFullscreenWindowIDs = activeNativeFullscreenWindowIDs
    self.focusedWindowID = focusedWindowID
    self.nativeFocusChanged = nativeFocusChanged
    self.nativeFocusIsApplicationActivation = nativeFocusIsApplicationActivation
    self.applicationActivationTimestamp = applicationActivationTimestamp
    self.removedWindowIDs = removedWindowIDs
    self.explicitlyDestroyedWindowIDs = explicitlyDestroyedWindowIDs
    self.windowIDReplacements = windowIDReplacements
    self.latestUserInputTimestamp = latestUserInputTimestamp
    self.latestSwitchInputTimestamp = latestSwitchInputTimestamp
    self.userInputAfterWindowTopology = userInputAfterWindowTopology
    self.externallyChangedFrames = externallyChangedFrames
    self.leftMouseButtonDown = leftMouseButtonDown
    self.mouseResizeGestureObserved = mouseResizeGestureObserved
    self.mouseFocusReleaseObserved = mouseFocusReleaseObserved
    self.nativeFocusObservedAfterMouseRelease =
      nativeFocusObservedAfterMouseRelease
    self.mouseFocusIntentWindowID = mouseFocusIntentWindowID
    self.mouseFocusIntentTimestamp = mouseFocusIntentTimestamp
    self.mousePressedOtherApplication = mousePressedOtherApplication
    self.mousePressedDock = mousePressedDock
    self.keyboardFocusIntentTimestamp = keyboardFocusIntentTimestamp
    self.freshFrameObservationIDs =
      freshFrameObservationIDs ?? Set(windows.map(\.id))
    self.cachedWindowIDs = cachedWindowIDs
    self.targetMismatches = targetMismatches
    self.pendingWindowIDs = pendingWindowIDs
    self.hiddenWindowIDs = hiddenWindowIDs
    self.frontmostProcessID = frontmostProcessID
  }
}

public struct FrameMismatch: Equatable, Sendable {
  public let windowID: WindowID
  public let actual: Rect
  public let target: Rect

  public init(windowID: WindowID, actual: Rect, target: Rect) {
    self.windowID = windowID
    self.actual = actual
    self.target = target
  }
}
