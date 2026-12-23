import AppKit
import ApplicationServices
import CoreGraphics
import DefiModel

enum PlatformEventKind: Equatable {
  case application
  case applicationVisibility
  case applicationTerminated
  case focus
  case frame
  case windowCreated
  case windows
  case mainWindow
  case mouse
  case mouseRelease
  case screens
  case space
}

enum DesktopSessionEvent {
  case willSleep
  case didWake
  case screensDidSleep
  case screensDidWake
  case sessionDidResignActive
  case sessionDidBecomeActive
}

enum DesktopSessionActivityChange: Equatable {
  case becameInactive
  case becameActive
}

struct DesktopSessionState: Equatable {
  var systemAwake: Bool
  var screensAwake: Bool
  var sessionActive: Bool

  static let active = DesktopSessionState(
    systemAwake: true,
    screensAwake: true,
    sessionActive: true
  )

  var isActive: Bool {
    systemAwake && screensAwake && sessionActive
  }
}

struct DesktopSessionEventNormalizer {
  private var state: DesktopSessionState

  init(initialState: DesktopSessionState = .active) {
    state = initialState
  }

  mutating func consume(
    _ event: DesktopSessionEvent
  ) -> DesktopSessionActivityChange? {
    let wasActive = state.isActive
    switch event {
    case .willSleep:
      state.systemAwake = false
    case .didWake:
      state.systemAwake = true
    case .screensDidSleep:
      state.screensAwake = false
    case .screensDidWake:
      state.screensAwake = true
    case .sessionDidResignActive:
      state.sessionActive = false
    case .sessionDidBecomeActive:
      state.sessionActive = true
    }
    guard state.isActive != wasActive else { return nil }
    return state.isActive ? .becameActive : .becameInactive
  }
}

func currentDesktopSessionState() -> DesktopSessionState {
  let session = CGSessionCopyCurrentDictionary() as NSDictionary?
  let sessionActive =
    (session?[kCGSessionOnConsoleKey] as? Bool ?? true)
    && (session?[kCGSessionLoginDoneKey] as? Bool ?? true)

  var displayCount: UInt32 = 0
  var screensAwake = true
  if CGGetOnlineDisplayList(0, nil, &displayCount) == .success {
    var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
    if CGGetOnlineDisplayList(displayCount, &displayIDs, &displayCount)
      == .success
    {
      screensAwake =
        displayCount == 0
        || displayIDs.prefix(Int(displayCount)).contains {
          CGDisplayIsAsleep($0) == 0
        }
    }
  }

  return DesktopSessionState(
    systemAwake: true,
    screensAwake: screensAwake,
    sessionActive: sessionActive
  )
}

func platformEventCancelsMouseAnimation(_ kind: PlatformEventKind) -> Bool {
  kind == .mouse
}

func applicationLifecycleRefreshDelays(for kind: PlatformEventKind) -> [Int] {
  switch kind {
  case .application:
    return [50, 150, 350, 700, 1_200, 2_000, 3_500, 5_500, 8_000, 12_000]
  case .applicationTerminated:
    // A quit app shows no late window; each retry rereads that app alone.
    return [50, 150, 350, 700]
  case .applicationVisibility:
    // Hidden state is read live from NSRunningApplication; retries only reread that app's windows.
    return [50, 150, 350, 700]
  case .space:
    // Leaving a full-screen Space, apps put their window back a beat after the slide
    // and report nothing Defi observes.
    return [50, 150, 300, 500, 800]
  case .focus, .frame, .windowCreated, .windows, .mainWindow, .mouse, .mouseRelease, .screens:
    return []
  }
}

// A launch's first event refreshes the whole inventory; until the launched app
// shows a window, its retries only need that process, so the first window is
// not queued behind full snapshots. Once a window is known the launch needs no
// more retries (`.none`): window events take over.
func applicationLifecycleRetryInvalidation(
  for kind: PlatformEventKind,
  processID: pid_t?,
  knownWindowCount: Int?
) -> WindowSnapshotInvalidation {
  guard let processID else { return .full }
  switch kind {
  case .applicationVisibility, .applicationTerminated: return .process(processID)
  case .application: return (knownWindowCount ?? 0) == 0 ? .process(processID) : .none
  default: return .full
  }
}

func windowTopologyRefreshDelays(for kind: PlatformEventKind) -> [Int] {
  // Window creation can precede AXWindows/geometry readiness, including without
  // input history after a daemon restart. Discovery is independent of focus intent.
  kind == .windowCreated ? [50, 150, 350] : []
}

/// Within the grace a new window's title has to place it, leaving the last read time to finish.
let lateTitleReadDelays = [300, 600, 900]

func nativeFocusedWindowIDAfterEvent(
  _ kind: PlatformEventKind,
  cachedWindowID: WindowID?
) -> WindowID? {
  kind == .focus ? nil : cachedWindowID
}

func mouseGestureRefreshProcessID(
  latestFocusIntent: UserInputTracker.FocusIntent?,
  focusedWindowID: WindowID?,
  processIDs: [WindowID: pid_t]
) -> pid_t? {
  let mouseWindowID: WindowID?
  if let latestFocusIntent,
    case .mouse(let windowID) = latestFocusIntent.source
  {
    mouseWindowID = windowID
  } else {
    mouseWindowID = nil
  }

  for windowID in [mouseWindowID, focusedWindowID].compactMap({ $0 }) {
    if let processID = processIDs[windowID] {
      return processID
    }
  }
  return nil
}

enum WindowSnapshotInvalidation: Equatable {
  case none
  case process(pid_t)
  case full
}

func mouseFocusIntent(
  eventType: CGEventType,
  rawWindowID: Int64
) -> UserInputTracker.FocusIntentSource? {
  guard eventType == .leftMouseDown else { return nil }
  return .mouse(windowID: mouseFocusIntentWindowID(rawWindowID: rawWindowID))
}

func updatedWindowTopologyInputTimestamp(
  for kind: PlatformEventKind,
  latestInputTimestamp: TimeInterval,
  previousTimestamp: TimeInterval?
) -> TimeInterval? {
  switch kind {
  case .windowCreated, .windows, .mainWindow, .applicationTerminated:
    return latestInputTimestamp
  case .application, .applicationVisibility, .focus, .frame, .mouse, .mouseRelease, .screens, .space:
    return previousTimestamp
  }
}

func userInputOccurredAfterWindowTopology(
  topologyInputTimestamp: TimeInterval?,
  latestInputTimestamp: TimeInterval,
  latestFocusIntent: UserInputTracker.FocusIntent? = nil,
  latestCloseIntentTimestamp: TimeInterval = 0,
  removedWindowIDs: Set<WindowID> = []
) -> Bool {
  guard let topologyInputTimestamp else { return false }
  guard let latestFocusIntent,
    latestFocusIntent.timestamp >= topologyInputTimestamp
  else {
    return latestInputTimestamp > topologyInputTimestamp
      && latestInputTimestamp > latestCloseIntentTimestamp
  }
  switch latestFocusIntent.source {
  case .keyboard:
    return true
  case .mouse(let windowID):
    guard let windowID else { return true }
    guard removedWindowIDs.contains(windowID) else { return true }
    return latestInputTimestamp > latestFocusIntent.timestamp
      && latestInputTimestamp > latestCloseIntentTimestamp
  }
}

func guardedFocusIsCurrent(
  latestInputTimestamp: TimeInterval,
  maximumInputTimestamp: TimeInterval
) -> Bool {
  latestInputTimestamp <= maximumInputTimestamp
}

func positiveProcessID(_ processID: pid_t?) -> pid_t? {
  processID.flatMap { $0 > 0 ? $0 : nil }
}

func nativeFocusEventMatchesTarget(
  eventPending: Bool,
  eventProcessIDs: Set<pid_t>,
  hasUnknownEventProcess: Bool,
  focusedProcessID: pid_t?
) -> Bool {
  guard eventPending else { return false }
  guard let focusedProcessID = positiveProcessID(focusedProcessID) else { return false }
  if hasUnknownEventProcess { return true }
  return eventProcessIDs.contains(focusedProcessID)
}

// A snapshot drops a focus event older than 2 s, so later stages would find nothing pending.
let nativeFocusRefreshDelays = [50, 150, 350, 700, 1_200, 2_000, 3_500]

/// An unmatched focus event stops gating layout once it cannot be satisfied:
/// a background app's own focus change never becomes the frontmost focus, and
/// any other event is bounded like a pending application activation.

func nativeFocusEventShouldRemainPending(
  eventPending: Bool,
  targetMatched: Bool,
  eventAge: TimeInterval,
  sourceIsFrontmost: Bool
) -> Bool {
  // The grace covers the frontmost-application update lagging the AX focus event.
  eventPending && !targetMatched && eventAge < (sourceIsFrontmost ? 2 : 0.25)
}

func windowSnapshotInvalidation(
  for kind: PlatformEventKind,
  processID: pid_t?
) -> WindowSnapshotInvalidation {
  switch kind {
  case .windowCreated, .windows, .mainWindow:
    return processID.map(WindowSnapshotInvalidation.process) ?? .full
  case .application, .applicationVisibility:
    // Launch, hide and unhide name their app; reading it alone skips a full
    // snapshot that would block on a not-yet-responsive Accessibility server.
    return processID.map(WindowSnapshotInvalidation.process) ?? .full
  case .applicationTerminated:
    // Its windows are dropped by process; the other apps have nothing new to read.
    return processID.map(WindowSnapshotInvalidation.process) ?? .full
  case .screens, .space:
    return .full
  case .focus:
    // Closing a window can emit only a focus change. Refresh that application's
    // inventory so its closed column does not survive until the watchdog.
    return processID.map(WindowSnapshotInvalidation.process) ?? .full
  case .frame, .mouse, .mouseRelease:
    return .none
  }
}

/// Defi's own focus write makes the app report the window Defi asked for. Its window
/// list did not change, so the echo needs no read of all the app's windows. A tab
/// switch or a close names another window and still does.
func focusEventEchoesInternalFocus(
  _ kind: PlatformEventKind, windowID: WindowID?,
  suppressions: [WindowID: InternalFocusSuppression], hiddenWindowIDs: Set<WindowID>, now: TimeInterval
) -> Bool {
  guard kind == .focus || kind == .mainWindow, let windowID, !hiddenWindowIDs.contains(windowID),
    let suppression = suppressions[windowID]
  else { return false }
  return suppression.deadline >= now
}
