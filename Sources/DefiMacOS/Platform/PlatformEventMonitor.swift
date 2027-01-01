import AppKit
import ApplicationServices
import CoreGraphics
import DefiModel
import Synchronization

/// Window discovery reads Defi itself only while it is a regular app, with Settings open.
package let defiActivationPolicyDidChange = Notification.Name("DefiActivationPolicyDidChange")


/// The last left press came from a trackpad, not a mouse: drag haptics play only for it.
let leftDragFromTrackpad = Atomic<Bool>(false)
/// The pointer travelled since the last left press: only it can drag a window, so a
/// window Defi moves under a resting pointer (a click that reveals it) is no drag.
let leftPressPointerTravelled = Atomic<Bool>(false)
/// Farther than a click's jitter.
let leftPressDragThreshold = 6.0
/// The last left press grabbed a window edge, or the overlay carries the pressed window:
/// drag events then read native frames and synchronize at their own rate.
let leftPressMovesWindowFlag = Atomic<Bool>(false)
/// A drag that moves no window (a selection, a scroll bar) still notices one starting.
let idleDragUpdateInterval = 0.05

func delayedApplicationActivationIsCurrent(
  startedAt: TimeInterval,
  input: UserInputTracker.Snapshot
) -> Bool {
  (input.latestFocusIntent?.timestamp ?? 0) <= startedAt
    && input.latestCloseIntent <= startedAt
    && input.latestCapturedCommandTimestamp <= startedAt
}

/// Bounds each main-thread subscription so a stopped app cannot hold it for the system default.
/// Looser than reads: a timed-out subscription counts toward the attempts that mark an app unobservable.
let observerSubscriptionTimeoutSeconds: Float = 0.25
let launchAnswerTimeoutSeconds: Float = 0.5

@MainActor
final class PlatformEventMonitor {
  let handler: (PlatformEventKind, pid_t?) -> Void
  private let userInputTracker: UserInputTracker
  private let desktopSessionHandler: (DesktopSessionActivityChange) -> Void
  private let desktopSessionStateProvider: () -> DesktopSessionState
  private let windowEventHandler: (PlatformEventKind, pid_t?, AXUIElement) -> Void
  /// Left-button events, with the window the button went down on.
  private let liveFrameHandler:
    (_ pressedWindowID: WindowID?, _ type: NSEvent.EventType, _ pointer: CGPoint?) -> Void
  private var pressedWindowID: WindowID?
  private var leftPressLocation: CGPoint?
  /// The pressed window moves with the drag, as far as known.
  var leftPressMovesWindow: () -> Bool = { leftPressMovesWindowFlag.load(ordering: .relaxed) }
  private var lastIdleDragUpdate: TimeInterval = -.infinity
  private let borderStackingHandler: () -> Void
  /// Defi came to the front for one of its own cards, without a window to manage.
  private let ownActivationHandler: () -> Void
  /// A left press: with the window a plain click pressed, nil under a modifier.
  private let mouseGestureStartedHandler: (_ clickedWindowID: WindowID?) -> Void
  /// The second press of a plain double-click.
  private let doubleClickHandler: (WindowID, CGPoint) -> Void
  private let now: () -> TimeInterval
  private let addNotification: (AXObserver, AXUIElement, CFString, UnsafeMutableRawPointer?) -> AXError
  private let removeNotification: (AXObserver, AXUIElement, CFString) -> AXError
  private let messagingTimeoutAccess: AXMessagingTimeoutAccess
  private let awaitAnswer: (pid_t, @escaping @MainActor @Sendable () -> Void) -> Void
  private var workspaceTokens: [NSObjectProtocol] = []
  private var sessionTokens: [NSObjectProtocol] = []
  private var defaultCenterTokens: [NSObjectProtocol] = []
  private var mouseMonitor: Any?
  private var mouseGestureNormalizer = MouseGestureEventNormalizer()
  private var activationGeneration: UInt64 = 0
  private var observers: [pid_t: AXObserver] = [:]
  private var topologyObservedProcessIDs = Set<pid_t>()
  private var lastFullyCoveredRefresh: ObservationRefreshInputs?
  private var notificationFailures: [NotificationObservationKind: [AXUIElement: NotificationObservationFailure]] = [:]
  /// Processes whose last call timed out: nothing is asked of them before the retry.
  private var unansweredProcesses: [pid_t: (attempts: Int, retryAfter: TimeInterval, endedEarly: Bool)] = [:]
  /// Whether these are registered is unknown, as a timed-out call may still land: uncovered until asked again.
  private var uncertainFrameWindows: [pid_t: Set<AXUIElement>] = [:]
  private var observedWindows: [pid_t: [AXUIElement]] = [:]
  private var topologyRequiredWindows: [pid_t: [AXUIElement]] = [:]
  private var frameRequiredWindows: [pid_t: [AXUIElement]] = [:]
  private var topologyObservedWindows: [pid_t: [AXUIElement]] = [:]
  private var frameObservedWindows: [pid_t: [AXUIElement]] = [:]
  private var frameNotificationsEnabled = true
  private var suppressedFrameProcessIDs = Set<pid_t>()
  private var suppressedFrameRequiresFullSnapshot = false
  private var displayCallbackRegistered = false
  private var desktopSessionNormalizer = DesktopSessionEventNormalizer()
  private var desktopSessionActive = true

  init(
    handler: @escaping (PlatformEventKind, pid_t?) -> Void,
    userInputTracker: UserInputTracker = UserInputTracker(),
    desktopSessionHandler: @escaping (DesktopSessionActivityChange) -> Void = { _ in },
    desktopSessionStateProvider: @escaping () -> DesktopSessionState =
      currentDesktopSessionState,
    windowEventHandler: ((PlatformEventKind, pid_t?, AXUIElement) -> Void)? = nil,
    liveFrameHandler: @escaping (WindowID?, NSEvent.EventType, CGPoint?) -> Void = { _, _, _ in },
    borderStackingHandler: @escaping () -> Void = {},
    ownActivationHandler: @escaping () -> Void = {},
    mouseGestureStartedHandler: @escaping (WindowID?) -> Void = { _ in },
    doubleClickHandler: @escaping (WindowID, CGPoint) -> Void = { _, _ in },
    now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    addNotification: @escaping (AXObserver, AXUIElement, CFString, UnsafeMutableRawPointer?) -> AXError = AXObserverAddNotification,
    removeNotification: @escaping (AXObserver, AXUIElement, CFString) -> AXError = AXObserverRemoveNotification,
    messagingTimeoutAccess: AXMessagingTimeoutAccess = .shared,
    awaitAnswer: @escaping (pid_t, @escaping @MainActor @Sendable () -> Void) -> Void = awaitApplicationAnswer
  ) {
    self.handler = handler
    self.userInputTracker = userInputTracker
    self.desktopSessionHandler = desktopSessionHandler
    self.desktopSessionStateProvider = desktopSessionStateProvider
    self.windowEventHandler =
      windowEventHandler ?? { kind, processID, _ in
        handler(kind, processID)
      }
    self.liveFrameHandler = liveFrameHandler
    self.borderStackingHandler = borderStackingHandler
    self.ownActivationHandler = ownActivationHandler
    self.mouseGestureStartedHandler = mouseGestureStartedHandler
    self.doubleClickHandler = doubleClickHandler
    self.now = now
    self.addNotification = addNotification
    self.removeNotification = removeNotification
    self.messagingTimeoutAccess = messagingTimeoutAccess
    self.awaitAnswer = awaitAnswer
  }

  func start() {
    // The app already active may be the first to quit.
    userInputTracker.activeProcessID = positiveProcessID(NSWorkspace.shared.frontmostApplication?.processIdentifier)
    let center = NSWorkspace.shared.notificationCenter
    let defaultCenter = NotificationCenter.default
    func observe(
      _ target: NotificationCenter, _ name: Notification.Name,
      _ body: @escaping @MainActor (PlatformEventMonitor, NSRunningApplication?) -> Void
    ) -> NSObjectProtocol {
      target.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
        let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        MainActor.assumeIsolated {
          guard let self else { return }
          body(self, application)
        }
      }
    }
    workspaceTokens.append(observe(center, NSWorkspace.didActivateApplicationNotification) { monitor, application in
      monitor.activationGeneration &+= 1
      let generation = monitor.activationGeneration
      // The notification PID is authoritative. For an invalid PID, match
      // the notification's bundle against CG or AX; AppKit's frontmost app
      // may still describe the previous activation.
      let notificationBundleID = application?.bundleIdentifier
      let notificationProcessID = positiveProcessID(application?.processIdentifier)
      monitor.userInputTracker.activeProcessID = notificationProcessID
      if let notificationProcessID { ParkingCoverManager.shared.activated(notificationProcessID) }
      // A fullscreen slot's card holding the keyboard: no managed window can confirm that focus, and
      // waiting for one read the desktop nine times over the next second.
      if notificationProcessID == getpid(), NSApplication.shared.activationPolicy() != .regular {
        monitor.ownActivationHandler()
        return
      }
      if let processID = notificationProcessID {
        monitor.userInputTracker.recordApplicationActivation(processID: processID)
        monitor.handler(.focus, processID)
        return
      }
      guard let notificationBundleID else { monitor.handler(.focus, nil); return }
      let timestamp = ProcessInfo.processInfo.systemUptime
      Task.detached(priority: .userInitiated) { [weak monitor] in
        let processID = currentFrontmostProcessID(matchingBundleID: notificationBundleID)
        await MainActor.run {
          guard let monitor, monitor.desktopSessionActive, monitor.activationGeneration == generation,
            delayedApplicationActivationIsCurrent(startedAt: timestamp, input: monitor.userInputTracker.snapshot)
          else { return }
          monitor.userInputTracker.activeProcessID = processID
          if let processID {
            let resolvedAt = ProcessInfo.processInfo.systemUptime
            monitor.userInputTracker.recordApplicationActivation(processID: processID, at: resolvedAt)
            guard monitor.userInputTracker.snapshot.applicationActivation
              == .init(processID: processID, timestamp: resolvedAt)
            else { return }
          }
          monitor.handler(.focus, processID)
        }
      }
    })
    for (name, event) in [
      (NSWorkspace.willSleepNotification, DesktopSessionEvent.willSleep),
      (NSWorkspace.didWakeNotification, .didWake),
      (NSWorkspace.screensDidSleepNotification, .screensDidSleep),
      (NSWorkspace.screensDidWakeNotification, .screensDidWake),
      (NSWorkspace.sessionDidResignActiveNotification, .sessionDidResignActive),
      (NSWorkspace.sessionDidBecomeActiveNotification, .sessionDidBecomeActive),
    ] {
      sessionTokens.append(observe(center, name) { monitor, _ in
        guard let change = monitor.desktopSessionNormalizer.consume(event) else { return }
        monitor.desktopSessionActive = change == .becameActive
        if monitor.desktopSessionActive { ParkingCoverManager.shared.watchWallpaper() }
        if !monitor.desktopSessionActive {
          monitor.activationGeneration &+= 1
          monitor.userInputTracker.activeProcessID = nil
          monitor.resetAccessibilityObservers()
        }
        monitor.desktopSessionHandler(change)
      })
    }
    let initialDesktopSessionState = desktopSessionStateProvider()
    desktopSessionNormalizer = DesktopSessionEventNormalizer(initialState: initialDesktopSessionState)
    desktopSessionActive = initialDesktopSessionState.isActive
    if !desktopSessionActive {
      resetAccessibilityObservers()
      desktopSessionHandler(.becameInactive)
    }
    workspaceTokens.append(observe(center, NSWorkspace.activeSpaceDidChangeNotification) { monitor, _ in
      ParkingCoverManager.shared.spaceChanged()
      monitor.handler(.space, nil)
    })
    // NSWorkspace does not report Defi's own activation, as when its Settings window opens.
    defaultCenterTokens.append(observe(defaultCenter, NSApplication.didBecomeActiveNotification) { monitor, _ in
      guard NSApplication.shared.activationPolicy() == .regular else { return }
      monitor.activationGeneration &+= 1
      let processID = ProcessInfo.processInfo.processIdentifier
      monitor.userInputTracker.activeProcessID = processID
      monitor.userInputTracker.recordApplicationActivation(processID: processID)
      monitor.handler(.focus, processID)
    })
    // Defi turns regular while its Settings window is open; read it at once, and drop it once closed.
    defaultCenterTokens.append(observe(defaultCenter, defiActivationPolicyDidChange) { monitor, _ in
      monitor.handler(.application, ProcessInfo.processInfo.processIdentifier)
    })
    for name in [
      NSWorkspace.didLaunchApplicationNotification,
      NSWorkspace.didHideApplicationNotification,
      NSWorkspace.didUnhideApplicationNotification,
    ] {
      workspaceTokens.append(observe(center, name) { monitor, application in
        let kind: PlatformEventKind = name == NSWorkspace.didLaunchApplicationNotification
          ? .application : .applicationVisibility
        // Helpers and XPC services launch by the dozen and never show a managed window;
        // one turning regular later is read when it activates.
        if kind == .application, application?.activationPolicy != .regular { return }
        monitor.handler(kind, application?.processIdentifier)
      })
    }
    workspaceTokens.append(observe(center, NSWorkspace.didTerminateApplicationNotification) { monitor, application in
      let processID = application?.processIdentifier
      monitor.userInputTracker.forgetActiveProcess(processID)
      monitor.handler(.applicationTerminated, processID)
    })
    defaultCenterTokens.append(observe(defaultCenter, NSApplication.didChangeScreenParametersNotification) { monitor, _ in
      ParkingEdgeLineManager.shared.refresh()
      ParkingCoverManager.shared.refreshWallpaper()
      monitor.handler(.screens, nil)
    })
    displayCallbackRegistered = CGDisplayRegisterReconfigurationCallback(
      displayReconfigurationCallback, Unmanaged.passUnretained(self).toOpaque()
    ) == .success

    mouseMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                 .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
    ) { [weak self] event in
      MainActor.assumeIsolated { self?.handleMouseEvent(event) }
    }
  }

  func handleMouseEvent(_ event: NSEvent) {
    guard desktopSessionActive else { return }
    if eventStartsMouseFocusInteraction(event.type) {
      // Only a left click interrupts the motion: lifting the overlay reveals late windows.
      if event.type == .leftMouseDown { NavigationActor.enqueue { RibbonProxyPresenter.cancelAllFading() } }
      let rawWindowID =
        event.cgEvent?.getIntegerValueField(
          .mouseEventWindowUnderMousePointerThatCanHandleThisEvent
        ) ?? Int64(event.windowNumber)
      if event.type == .leftMouseDown {
        leftDragFromTrackpad.store(event.subtype == .touch, ordering: .relaxed)
        leftPressLocation = event.cgEvent?.location
        if let leftPressLocation { ParkingCoverManager.shared.pressed(at: leftPressLocation) }
        leftPressPointerTravelled.store(false, ordering: .relaxed)
        leftPressMovesWindowFlag.store(false, ordering: .relaxed)
        lastIdleDragUpdate = -.infinity
        pressedWindowID = mouseFocusIntentWindowID(rawWindowID: rawWindowID)
        liveFrameHandler(pressedWindowID, event.type, event.cgEvent?.location)
      }
      userInputTracker.record(
        timestamp: event.timestamp,
        focusIntent: event.type == .leftMouseDown
          ? .mouse(
            windowID: mouseFocusIntentWindowID(rawWindowID: rawWindowID)
          )
          : nil
      )
    }
    if event.type == .leftMouseDragged, let start = leftPressLocation, let location = event.cgEvent?.location,
      hypot(location.x - start.x, location.y - start.y) > leftPressDragThreshold
    {
      leftPressPointerTravelled.store(true, ordering: .relaxed)
    }
    let skipsIdleDrag = event.type == .leftMouseDragged && !leftPressMovesWindow()
      && now() - lastIdleDragUpdate < idleDragUpdateInterval
    if event.type == .leftMouseUp || event.type == .leftMouseDragged && !skipsIdleDrag {
      if event.type == .leftMouseDragged { lastIdleDragUpdate = now() }
      liveFrameHandler(pressedWindowID, event.type, event.cgEvent?.location)
    }
    if event.type == .leftMouseUp {
      NavigationActor.enqueue { RibbonProxyPresenter.endDrag() }
      // An icon may have been dropped on the desktop.
      if pressedWindowID == nil, leftPressPointerTravelled.load(ordering: .relaxed) {
        ParkingCoverManager.shared.watchWallpaper()
      }
    }
    let actions = mouseGestureNormalizer.actions(
      for: event.type,
      buttonNumber: event.buttonNumber
    )
    if actions.refreshBorderStacking {
      borderStackingHandler()
    }
    if actions.startsGesture {
      // A modified click (Command keeps the app in the background) is not a focus.
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      mouseGestureStartedHandler(modifiers.isEmpty ? pressedWindowID : nil)
      if event.type == .leftMouseDown, event.clickCount == 2, modifiers.isEmpty,
        let pressedWindowID, let location = leftPressLocation
      {
        doubleClickHandler(pressedWindowID, location)
      }
    }
    if actions.needsGestureSynchronization, !skipsIdleDrag {
      handler(.mouse, nil)
    }
    if actions.endsFocusInteraction {
      handler(.mouseRelease, nil)
    }
  }

  func resetMouseGestureState() -> Bool {
    mouseGestureNormalizer.reset()
  }

  func refresh(
    applications: [pid_t: [AXUIElement]],
    requiredTopologyWindows: [pid_t: [AXUIElement]]? = nil,
    requiredFrameWindows: [pid_t: [AXUIElement]]? = nil,
    transientGeometryWindows: [pid_t: [AXUIElement]] = [:]
  ) {
    guard desktopSessionActive else { return }
    let inputs = ObservationRefreshInputs(applications: applications, topology: requiredTopologyWindows,
      frames: requiredFrameWindows, transient: transientGeometryWindows, frameNotifications: frameNotificationsEnabled)
    // A cached or frame-only snapshot hands back the same windows: all observed, nothing to do.
    if inputs == lastFullyCoveredRefresh { return }
    var fullyCovered = true
    defer { lastFullyCoveredRefresh = fullyCovered ? inputs : nil }
    let activeProcessIDs = Set(applications.keys)
    let liveElements = Set(applications.values.flatMap { $0 })
    for kind in NotificationObservationKind.allCases {
      notificationFailures[kind] = notificationFailures[kind]?.filter {
        activeProcessIDs.contains($0.value.processID)
          && (kind == .applicationTopology || liveElements.contains($0.key))
      }
    }
    unansweredProcesses = unansweredProcesses.filter { activeProcessIDs.contains($0.key) }
    for processID in observers.keys where !activeProcessIDs.contains(processID) {
      if let observer = observers.removeValue(forKey: processID) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
      }
      topologyObservedProcessIDs.remove(processID)
      observedWindows[processID] = nil
      topologyRequiredWindows[processID] = nil
      frameRequiredWindows[processID] = nil
      topologyObservedWindows[processID] = nil
      frameObservedWindows[processID] = nil
      uncertainFrameWindows[processID] = nil
    }

    for (processID, windows) in applications {
      guard let observer = observer(for: processID) else { fullyCovered = false; continue }
      prepareForWindowDiscovery(
        processID: processID,
        application: AXUIElementCreateApplication(processID),
        observer: observer
      )

      var known = observedWindows[processID] ?? []
      var topologyObserved = topologyObservedWindows[processID] ?? []
      var frameObserved = frameObservedWindows[processID] ?? []
      let requiredTopology = topologyWindowsRequiringCoverage(
        requested: requiredTopologyWindows?[processID] ?? windows,
        previouslyRequired: topologyRequiredWindows[processID] ?? [],
        observed: topologyObserved,
        applicationWindows: windows
      )
      let requiredFrames = frameWindowsRequiringCoverage(
        requested: requiredFrameWindows?[processID] ?? windows,
        transientGeometry: transientGeometryWindows[processID] ?? [],
        applicationWindows: windows
      )
      // Hashed by CFHash and compared with CFEqual: one lookup per window, not a scan.
      let windowSet = Set(windows)
      let requiredFrameSet = Set(requiredFrames)
      var knownSet = Set(known)
      var topologyObservedSet = Set(topologyObserved)
      var frameObservedSet = Set(frameObserved)
      for window in requiredTopology
      where !notificationObservationIsDeferred(
        .windowTopology,
        processID: processID,
        element: window
      ) {
        if !topologyObservedSet.contains(window),
          subscribe(
            observer,
            processID: processID,
            kind: .windowTopology,
            element: window,
            notifications: [
              kAXUIElementDestroyedNotification,
              kAXWindowMiniaturizedNotification,
              kAXWindowDeminiaturizedNotification,
            ]
          )
        {
          topologyObserved.append(window)
          topologyObservedSet.insert(window)
        }
      }
      for window in windows {
        if !notificationObservationIsDeferred(
          .frame,
          processID: processID,
          element: window
        ),
          frameNotificationsEnabled,
          requiredFrameSet.contains(window),
          !frameObservedSet.contains(window),
          subscribe(
            observer,
            processID: processID,
            kind: .frame,
            element: window,
            notifications: [kAXMovedNotification, kAXResizedNotification]
          )
        {
          frameObserved.append(window)
          frameObservedSet.insert(window)
        }
        if knownSet.insert(window).inserted {
          known.append(window)
        }
      }
      for window in frameObservedSet.union(uncertainFrameWindows[processID] ?? []).subtracting(requiredFrameSet) {
        var removed = !processAwaitsRetry(processID)
        if removed {
          messagingTimeoutAccess.withTimeout(observerSubscriptionTimeoutSeconds, elements: [window]) {
            for notification in [kAXMovedNotification, kAXResizedNotification] where !processAwaitsRetry(processID) {
              let result = ask(processID) { removeNotification(observer, window, notification as CFString) }
              removed = removed && result != .cannotComplete
            }
          }
        }
        markFrameObservation(of: window, processID: processID, uncertain: !removed && windowSet.contains(window))
      }
      observedWindows[processID] = known.filter { windowSet.contains($0) }
      let covered = topologyObservedProcessIDs.contains(processID)
        && uncertainFrameWindows[processID] == nil
        && requiredTopology.allSatisfy(topologyObservedSet.contains)
        && (!frameNotificationsEnabled || requiredFrames.allSatisfy(frameObservedSet.contains))
      // The app answered and nothing is left to ask: a later hang starts from the first retry.
      if covered, unansweredProcesses[processID]?.endedEarly == true { unansweredProcesses[processID] = nil }
      fullyCovered = fullyCovered && covered
      topologyRequiredWindows[processID] = requiredTopology
      frameRequiredWindows[processID] = requiredFrames
      topologyObservedWindows[processID] = topologyObserved.filter { windowSet.contains($0) }
      frameObservedWindows[processID] = frameObserved.filter { requiredFrameSet.contains($0) }
    }
  }

  /// How long to wait for the app to answer before subscribing to it; nil when it is not to be asked now.
  func windowDiscoveryAnswerTimeout(_ processID: pid_t) -> Float? {
    guard !topologyObservedProcessIDs.contains(processID),
      !notificationObservationIsDeferred(.applicationTopology, processID: processID)
    else { return nil }
    // One that did not answer hangs rather than launches: the other apps wait less for it.
    return unansweredProcesses[processID] == nil ? launchAnswerTimeoutSeconds : observerSubscriptionTimeoutSeconds
  }

  /// An app that let the wait run out counts as asked: subscribing would block the main thread as long again.
  func recordWindowDiscoveryAnswer(_ result: AXError, waited: TimeInterval, processID: pid_t, application: AXUIElement) {
    guard isHang(result, waited: waited) else { return }
    recordHang(of: processID)
    recordFailure(result, processID: processID, kind: .applicationTopology, element: application)
  }

  func prepareForWindowDiscovery(
    processID: pid_t,
    application: AXUIElement
  ) {
    guard
      !notificationObservationIsDeferred(
        .applicationTopology,
        processID: processID
      )
    else { return }
    guard let observer = observer(for: processID) else { return }
    prepareForWindowDiscovery(
      processID: processID,
      application: application,
      observer: observer
    )
  }

  private func allCovered(_ windows: [AXUIElement], by observed: [AXUIElement]) -> Bool {
    windows.allSatisfy { window in observed.contains { CFEqual($0, window) } }
  }

  func hasReliableWindowTopologyCoverage(for processIDs: Set<pid_t>) -> Bool {
    let requiredProcessIDs = processIDs.subtracting(incompatibleNotificationProcessIDs(for: .applicationTopology))
    guard requiredProcessIDs.isSubset(of: topologyObservedProcessIDs) else { return false }
    let incompatibleWindowProcessIDs = incompatibleNotificationProcessIDs(for: .windowTopology)
    return topologyRequiredWindows.allSatisfy { processID, windows in
      guard requiredProcessIDs.contains(processID), !incompatibleWindowProcessIDs.contains(processID) else { return true }
      return allCovered(windows, by: topologyObservedWindows[processID] ?? [])
    }
  }

  func processIDsWithoutReliableTopologyCoverage(activeProcessIDs: Set<pid_t>) -> Set<pid_t> {
    var uncovered = activeProcessIDs.subtracting(topologyObservedProcessIDs)
    for (processID, windows) in topologyRequiredWindows
    where !allCovered(windows, by: topologyObservedWindows[processID] ?? []) {
      uncovered.insert(processID)
    }
    return uncovered
  }

  var incompatibleNotificationProcessIDs: Set<pid_t> {
    NotificationObservationKind.allCases.reduce(into: Set<pid_t>()) {
      $0.formUnion(incompatibleNotificationProcessIDs(for: $1))
    }
  }

  var notificationObservationFailureCountsValue: NotificationObservationFailureCounts {
    notificationFailures.mapValues { failures in
      failures.values.reduce(into: [pid_t: Int]()) { $0[$1.processID, default: 0] += $1.attempts }
    }.filter { !$0.value.isEmpty }
  }

  func notificationObservationErrors(kind: NotificationObservationKind, processID: pid_t) -> [Int32] {
    Set((notificationFailures[kind] ?? [:]).values.compactMap {
      $0.processID == processID ? $0.error.rawValue : nil
    }).sorted()
  }

  private func notificationObservationIsDeferred(
    _ kind: NotificationObservationKind, processID: pid_t, element: AXUIElement? = nil
  ) -> Bool {
    if processAwaitsRetry(processID) { return true }
    let element = element ?? AXUIElementCreateApplication(processID)
    return notificationFailures[kind]?[element].map { now() < $0.retryAfter } ?? false
  }

  private func processAwaitsRetry(_ processID: pid_t) -> Bool {
    unansweredProcesses[processID].map { now() < $0.retryAfter } ?? false
  }

  /// A launching or quitting app refuses with the same error at once; only a wait of the timeout is a hang.
  private func isHang(_ result: AXError, waited: TimeInterval) -> Bool {
    result == .cannotComplete && waited >= TimeInterval(observerSubscriptionTimeoutSeconds) / 2
  }

  private func ask(_ processID: pid_t, _ call: () -> AXError) -> AXError {
    let askedAt = now()
    let result = call()
    if isHang(result, waited: now() - askedAt) { recordHang(of: processID) }
    return result
  }

  private func recordHang(of processID: pid_t) {
    let delays = notificationObservationRetryDelays(for: .applicationTopology) + [reliableObservationWatchdogInterval]
    let previous = unansweredProcesses[processID]
    let attempts = min((previous?.attempts ?? 0) + 1, delays.count)
    unansweredProcesses[processID] = (attempts, now() + delays[attempts - 1], false)
    // An app may answer that request and still time out here: never two early retries in a row.
    if attempts == delays.count, previous?.endedEarly != true {
      awaitAnswer(processID) { [weak self] in self?.applicationAnswered(processID) }
    }
  }

  private func markFrameObservation(of window: AXUIElement, processID: pid_t, uncertain: Bool) {
    var windows = uncertainFrameWindows[processID] ?? []
    if uncertain { windows.insert(window) } else { windows.remove(window) }
    uncertainFrameWindows[processID] = windows.isEmpty ? nil : windows
  }

  private func applicationAnswered(_ processID: pid_t) {
    guard let wait = unansweredProcesses[processID], processAwaitsRetry(processID) else { return }
    unansweredProcesses[processID] = (wait.attempts, now(), true)
    retryTimedOutObservations(of: processID)
    handler(.windows, processID)
  }

  private func incompatibleNotificationProcessIDs(for kind: NotificationObservationKind) -> Set<pid_t> {
    Set((notificationFailures[kind] ?? [:]).values.compactMap {
      $0.attempts >= notificationObservationMaxAttempts(for: kind) ? $0.processID : nil
    })
  }

  func hasReliableFrameCoverage() -> Bool {
    guard frameNotificationsEnabled else { return false }
    return frameRequiredWindows.allSatisfy { allCovered($0.value, by: frameObservedWindows[$0.key] ?? []) }
  }

  var processIDsWithoutReliableFrameCoverage: Set<pid_t> {
    Set(frameRequiredWindows.compactMap { processID, windows in
      allCovered(windows, by: frameObservedWindows[processID] ?? []) ? nil : processID
    })
  }

  var observationCoverage: (
    applicationObservers: Int, applications: Int,
    topologyWindows: Int, requiredTopologyWindows: Int,
    frameWindows: Int, requiredFrameWindows: Int
  ) {
    (
      topologyObservedProcessIDs.count, observers.count,
      observedWindowCount(topologyRequiredWindows, coveredBy: topologyObservedWindows),
      topologyRequiredWindows.values.reduce(0) { $0 + $1.count },
      observedWindowCount(frameRequiredWindows, coveredBy: frameObservedWindows),
      frameRequiredWindows.values.reduce(0) { $0 + $1.count }
    )
  }

  var hasReliableApplicationLifecycleObservation: Bool {
    workspaceTokens.count == 6
  }

  func setFrameNotificationsEnabled(_ enabled: Bool) -> (
    processIDs: Set<pid_t>, requiresFullSnapshot: Bool
  ) {
    guard frameNotificationsEnabled != enabled else { return ([], false) }
    frameNotificationsEnabled = enabled
    guard enabled else {
      suppressedFrameProcessIDs.removeAll(keepingCapacity: true)
      suppressedFrameRequiresFullSnapshot = false
      return ([], false)
    }
    let refresh = (
      processIDs: suppressedFrameProcessIDs,
      requiresFullSnapshot: suppressedFrameRequiresFullSnapshot
    )
    suppressedFrameProcessIDs.removeAll(keepingCapacity: true)
    suppressedFrameRequiresFullSnapshot = false
    return refresh
  }

  func recordSuppressedFrameNotification(processID: pid_t?) {
    guard frameNotificationsEnabled == false else { return }
    if let processID {
      suppressedFrameProcessIDs.insert(processID)
    } else {
      suppressedFrameRequiresFullSnapshot = true
    }
  }

  func resetAccessibilityObservers() {
    lastFullyCoveredRefresh = nil
    notificationFailures.removeAll(keepingCapacity: true)
    unansweredProcesses.removeAll(keepingCapacity: true)
    uncertainFrameWindows.removeAll(keepingCapacity: true)
    for observer in observers.values {
      CFRunLoopRemoveSource(
        CFRunLoopGetMain(),
        AXObserverGetRunLoopSource(observer),
        .commonModes
      )
    }
    observers.removeAll(keepingCapacity: true)
    topologyObservedProcessIDs.removeAll(keepingCapacity: true)
    observedWindows.removeAll(keepingCapacity: true)
    topologyRequiredWindows.removeAll(keepingCapacity: true)
    frameRequiredWindows.removeAll(keepingCapacity: true)
    topologyObservedWindows.removeAll(keepingCapacity: true)
    frameObservedWindows.removeAll(keepingCapacity: true)
    frameNotificationsEnabled = true
    suppressedFrameProcessIDs.removeAll(keepingCapacity: true)
    suppressedFrameRequiresFullSnapshot = false
  }

  private func observer(for processID: pid_t) -> AXObserver? {
    if let observer = observers[processID] {
      return observer
    }

    var observer: AXObserver?
    let result = AXObserverCreate(
      processID,
      { _, element, notification, context in
        guard let context else { return }
        let monitor = Unmanaged<PlatformEventMonitor>
          .fromOpaque(context)
          .takeUnretainedValue()
        MainActor.assumeIsolated {
          var processID: pid_t = 0
          let normalizedProcessID =
            AXUIElementGetPid(element, &processID) == .success
            ? processID
            : nil
          switch notification as String {
          case kAXFocusedWindowChangedNotification:
            monitor.windowEventHandler(.focus, normalizedProcessID, element)
          case kAXMainWindowChangedNotification:
            monitor.windowEventHandler(.mainWindow, normalizedProcessID, element)
          case kAXMovedNotification, kAXResizedNotification:
            guard monitor.frameNotificationsEnabled else {
              monitor.recordSuppressedFrameNotification(
                processID: normalizedProcessID
              )
              return
            }
            monitor.windowEventHandler(.frame, normalizedProcessID, element)
          case kAXUIElementDestroyedNotification:
            monitor.windowEventHandler(.windows, normalizedProcessID, element)
          case kAXWindowCreatedNotification:
            monitor.windowEventHandler(.windowCreated, normalizedProcessID, element)
          default:
            monitor.handler(.windows, normalizedProcessID)
          }
        }
      },
      &observer
    )
    guard result == .success, let observer else { return nil }
    CFRunLoopAddSource(
      CFRunLoopGetMain(),
      AXObserverGetRunLoopSource(observer),
      .commonModes
    )
    observers[processID] = observer
    return observer
  }

  private func prepareForWindowDiscovery(
    processID: pid_t,
    application: AXUIElement,
    observer: AXObserver
  ) {
    guard !topologyObservedProcessIDs.contains(processID),
      !notificationObservationIsDeferred(.applicationTopology, processID: processID)
    else { return }
    if subscribe(
      observer,
      processID: processID,
      kind: .applicationTopology,
      element: application,
      notifications: [
        kAXFocusedWindowChangedNotification,
        // A native tab switch or close changes only the main window.
        kAXMainWindowChangedNotification,
        kAXWindowCreatedNotification,
      ]
    ) {
      topologyObservedProcessIDs.insert(processID)
    }
  }

  @discardableResult
  private func subscribe(
    _ observer: AXObserver,
    processID: pid_t,
    kind: NotificationObservationKind,
    element: AXUIElement,
    notifications: [String]
  ) -> Bool {
    let context = Unmanaged.passUnretained(self).toOpaque()
    let result = messagingTimeoutAccess.withTimeout(observerSubscriptionTimeoutSeconds, elements: [element]) {
      registerNotificationBatch(
        notifications: notifications,
        add: { notification in
          ask(processID) { addNotification(observer, element, notification as CFString, context) }
        },
        remove: { notification in
          // Left registered after a timeout: the retry settles it.
          guard !processAwaitsRetry(processID) else { return }
          _ = ask(processID) { removeNotification(observer, element, notification as CFString) }
        }
      )
    }
    if kind == .frame {
      markFrameObservation(of: element, processID: processID, uncertain: result == .cannotComplete)
    }
    if result == .success {
      notificationFailures[kind]?[element] = nil
      if unansweredProcesses.removeValue(forKey: processID) != nil { retryTimedOutObservations(of: processID) }
    } else {
      recordFailure(result, processID: processID, kind: kind, element: element)
    }
    return result == .success
  }

  private func recordFailure(
    _ result: AXError, processID: pid_t, kind: NotificationObservationKind, element: AXUIElement
  ) {
    let maxAttempts = notificationObservationMaxAttempts(for: kind)
    let permanentlyUnsupported = result == .notificationUnsupported || result == .notImplemented
    let attempts = permanentlyUnsupported ? maxAttempts : min(
      (notificationFailures[kind]?[element]?.attempts ?? 0) + 1,
      maxAttempts
    )
    notificationFailures[kind, default: [:]][element] = NotificationObservationFailure(
      processID: processID, attempts: attempts, error: result,
      retryAfter: attempts < maxAttempts
        ? now() + notificationObservationRetryDelays(for: kind)[attempts - 1]
        : (permanentlyUnsupported ? .infinity : now() + reliableObservationWatchdogInterval)
    )
  }

  /// Elements that used up their attempts during the hang need not wait for the watchdog.
  private func retryTimedOutObservations(of processID: pid_t) {
    for kind in NotificationObservationKind.allCases {
      notificationFailures[kind] = notificationFailures[kind]?.mapValues {
        guard $0.processID == processID, $0.error == .cannotComplete else { return $0 }
        return NotificationObservationFailure(
          processID: processID, attempts: $0.attempts, error: $0.error, retryAfter: now())
      }
    }
  }

  func stop() {
    activationGeneration &+= 1
    userInputTracker.activeProcessID = nil
    if displayCallbackRegistered {
      CGDisplayRemoveReconfigurationCallback(displayReconfigurationCallback, Unmanaged.passUnretained(self).toOpaque())
      displayCallbackRegistered = false
    }
    let center = NSWorkspace.shared.notificationCenter
    for token in workspaceTokens + sessionTokens { center.removeObserver(token) }
    workspaceTokens.removeAll()
    sessionTokens.removeAll()
    for token in defaultCenterTokens { NotificationCenter.default.removeObserver(token) }
    defaultCenterTokens.removeAll()
    if let mouseMonitor {
      NSEvent.removeMonitor(mouseMonitor)
      self.mouseMonitor = nil
    }
    resetAccessibilityObservers()
  }
}

/// The windows one observer refresh was asked to cover.
struct ObservationRefreshInputs: Equatable {
  let applications: [pid_t: [AXUIElement]]
  let topology: [pid_t: [AXUIElement]]?
  let frames: [pid_t: [AXUIElement]]?
  let transient: [pid_t: [AXUIElement]]
  let frameNotifications: Bool
}
