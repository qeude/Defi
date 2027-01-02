import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog
import Synchronization

/// Chromium's link URL bubble is one window, reported created again each time a hovered
/// link shows it: holding the screen for it froze the page at every link.
private let openedWindowNumbers = Mutex(OpenedWindowNumbers())

/// Nothing says that a window Defi never managed closed, so the ones longest unseen are forgotten.
struct OpenedWindowNumbers {
  static let limit = 1024
  private var windows: [CGWindowID: (processID: pid_t, shown: Bool, seen: UInt64)] = [:]
  private var clock: UInt64 = 0
  var count: Int { windows.count }

  mutating func note(_ number: CGWindowID, processID: pid_t, shown: Bool) -> Bool {
    let before = windows[number]
    clock += 1
    windows[number] = (processID, shown || before?.shown == true, clock)
    if windows.count > Self.limit {
      let oldest = windows.values.map(\.seen).sorted()[Self.limit / 2]
      windows = windows.filter { $0.value.seen > oldest }
    }
    return shown ? before?.shown == true : before != nil
  }

  mutating func forget(_ processID: pid_t) { windows = windows.filter { $0.value.processID != processID } }
}

/// `shown`: WindowServer shows it now. Accessibility can announce a window first: its first showing still opens it.
func windowOpenedBefore(_ number: CGWindowID?, processID: pid_t, shown: Bool = false) -> Bool {
  guard let number else { return false }
  return openedWindowNumbers.withLock { $0.note(number, processID: processID, shown: shown) }
}

/// Switching native tabs orders one window out and shows another in its place: the ring stays for that one.
func tabTakesPlace(
  of windowID: WindowID, processID: pid_t, frame: Rect, in windows: [RibbonProxyOnScreenWindow]
) -> Bool {
  windows.contains {
    $0.id != windowID && $0.processID == processID && $0.layer == 0 && frameDistance($0.frame, frame) <= 2
  }
}

@MainActor
extension MacOSPlatform {

  private func noteWindowThatLeft(_ windowID: WindowID, at time: TimeInterval, rechecks: Bool = true) {
    let drawn = borderManager.drawnFrame(of: windowID)
    guard drawn != nil || processIDs[windowID] != nil, SkyLight.isOrderedOut(windowID) else { return }
    if let processID = processIDs[windowID], let frame = drawn ?? latestObservedFrames[windowID] {
      func tabTakes(_ windows: [RibbonProxyOnScreenWindow]) -> Bool {
        tabTakesPlace(of: windowID, processID: processID, frame: frame, in: windows)
      }
      if tabTakes(ribbonProxyOnScreenWindows()) { return }
      // The event can come before the next tab shows: it has two frames to.
      if rechecks, tabTakes((cgWindowInfoList(options: .optionAll) ?? []).compactMap(ribbonProxyOnScreenWindow(from:))) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.032) { [weak self] in
          self?.noteWindowThatLeft(windowID, at: time, rechecks: false)
        }
        return
      }
    }
    RibbonProxyStore.shared.noteLeft(windowID, at: time, managed: Set(processIDs.keys))
    borderManager.windowLeftScreen(windowID)
  }

  /// `created` is a window its app just announced: the screen holds still until the ribbon opens it.
  private func holdForCreatedWindow(
    _ created: UncheckedSendable<AXUIElement>, number createdNumber: CGWindowID?, processID: pid_t,
    opening: TimeInterval, typesWithInputMethod: Bool, previousWindowCount: Int?
  ) {
    // Only the latest window's check may release the hold: an earlier one timing out
    // would cut short the hold a later window still waits on.
    let hold: @Sendable (CGWindowID?) -> Void = { [weak self] number in
      let title = self?.openingWindowTitle(number)
      NavigationActor.enqueue { [weak self] in
        // Held after a slow read, a window the layout already opened would only freeze the screen.
        guard let self, opening >= latestOpening,
          !lastSnapshotWindows.contains(where: { $0.id.rawValue == number.map(UInt64.init) })
        else { return }
        latestOpening = opening
        openingGuess = nil
        holdWindowProxiesForOpening(processID, windowNumber: number, title: title)
      }
    }
    let checksOwnWindow = (previousWindowCount ?? 0) > 0, started = ProcessInfo.processInfo.systemUptime
    // Without a number yet, nothing tells whether the window already shows: the hold waits for one.
    let holdsAtOnce = !typesWithInputMethod && !checksOwnWindow && createdNumber != nil
    if holdsAtOnce { hold(createdNumber) }
    DispatchQueue.global(qos: .userInteractive).async { [weak self] in
      if typesWithInputMethod, isTextInputAccessory(created.value) { return }
      var verdict = "new-window-timeout", number = createdNumber
      defer {
        // The summary costs an Accessibility and a WindowServer read: only an odd verdict needs it.
        let summary = verdict == "new-window" ? "" : createdWindowSummary(created.value, number: number)
        ribbonProxyLogger.notice("open-created pid=\(processID) windows=\(previousWindowCount ?? 0) verdict=\(verdict, privacy: .public) \(summary, privacy: .public)")
      }
      // Native fullscreen creates an AX window during the zoom. Holding the ribbon
      // before checking its type can flash the desktop back over the animation.
      let ownFrame = checksOwnWindow ? ownWindowFrame(created.value) : nil
      if case .some(.none) = ownFrame {
        verdict = "non-tiled"
        return
      }
      // An unidentified surface in an existing app may still be the fullscreen helper.
      guard !checksOwnWindow || ownFrame != nil || createdNumber != nil else {
        verdict = "unidentified"
        return
      }
      // A busy app answers too late to name its link bubble or tooltip: WindowServer's size
      // tells them apart, and a real window read before its final size holds once it grows.
      if checksOwnWindow, ownFrame == nil, let createdNumber,
        !outgrowsBubble(until: started + 0.8, bounds: {
          ribbonProxyWindowDescriptions([createdNumber]).first?.cgWindowBounds
        }) {
        verdict = "small"
        return
      }
      let shown = number == nil ? applicationShownWindowIDs(processID) : []
      if !holdsAtOnce {
        // The app answered, so its window is about to show or just did. A hold that crosses it
        // hides it again for a few frames: given two frames to show first, it stays in view.
        let shows = ProcessInfo.processInfo.systemUptime + 0.032
        while true {
          number = number ?? self?.windowIDProvider.probedWindowID(for: created.value)
          if number.map(windowShownOnRibbon) == true || ProcessInfo.processInfo.systemUptime >= shows { break }
          usleep(4_000)
        }
        // Never numbered: WindowServer's list tells whether it shows.
        if number != nil || applicationShownWindowIDs(processID).isSubset(of: shown) { hold(number) }
      }
      // Picture in picture floats above the overlay and never opens a column: holding
      // the screen for its layout froze every window behind it.
      if let number, windowFloatsAboveRibbon(number) {
        verdict = "floats"
        return NavigationActor.enqueue { [weak self] in
          if self?.latestOpening == opening { RibbonProxyPresenter.releaseHolds() }
        }
      }
      if let frame = ownFrame {
        verdict = "own-window"
        let title = self?.openingWindowTitle(number)
        NavigationActor.enqueue { [weak self] in
          guard let self, latestOpening == opening else { return }
          releaseOpeningHoldUnlessOwnWindow(processID, title: title, at: frame)
        }
        return
      }
      // A first window, or an app too slow to answer (Finder): WindowServer showing it
      // a new standard window confirms one, and the hold waits for its layout. The
      // screen stays held while this check runs, and moves again as soon as it fails.
      NavigationActor.enqueue { [weak self] in
        if self?.latestOpening == opening { RibbonProxyPresenter.extendHolds(to: 0.8) }
      }
      let deadline = ProcessInfo.processInfo.systemUptime + 0.8
      while ProcessInfo.processInfo.systemUptime < deadline {
        let appeared = number.map(windowShownOnRibbon)
          ?? !applicationShownWindowIDs(processID).isSubset(of: shown)
        if appeared {
          verdict = "new-window"
          return NavigationActor.enqueue { [weak self] in
            if self?.latestOpening == opening { RibbonProxyPresenter.extendHolds() }
          }
        }
        usleep(20_000)
      }
      NavigationActor.enqueue { [weak self] in
        if self?.latestOpening == opening { RibbonProxyPresenter.releaseHolds() }
      }
    }
  }

  nonisolated public func requestWindowTopologyRefresh(
    processID: pid_t,
    inputTimestamp: TimeInterval? = nil
  ) {
    snapshotEngine.recordObservation(
      .windows,
      processID: processID,
      inputTimestamp: inputTimestamp
    )
  }

  /// Some apps name a window after it opened, and no observed event reports a new title.
  nonisolated public func scheduleLateTitleReads(
    processIDs: Set<pid_t>, read: @escaping @NavigationActor @Sendable (pid_t) -> Void
  ) {
    enqueuePresentation { platform in
      for processID in processIDs {
        platform.delayedObservationCampaigns.merge(
          lane: .lateTitle(processID), delays: lateTitleReadDelays, platform: platform
        ) { [weak platform] _, _ in
          platform?.deliverObservation { read(processID) }
        }
      }
    }
  }

  public func presentInvalidateInputAfterEventTapReenabled(
    at timestamp: TimeInterval
  ) {
    invalidatePointerCacheFromPresentation()
    if eventMonitor?.resetMouseGestureState() == true {
      mouseFocusReleasePending = true
    }
  }

  public func presentStartObserving(
    _ handler: @escaping @NavigationActor @Sendable () -> Void,
    desktopSessionHandler: @escaping @NavigationActor @Sendable (Bool) -> Void = { _ in },
    displayConfigurationHandler: @escaping @NavigationActor @Sendable () -> Void = {},
    mouseGestureStartedHandler: @escaping @NavigationActor @Sendable (WindowID?) -> Void = { _ in },
    doubleClickHandler: @escaping @NavigationActor @Sendable (WindowID, CGPoint) -> Void = { _, _ in },
    mouseGestureHandler: @escaping @NavigationActor @Sendable () -> Void = {},
    mouseReleaseHandler: @escaping @NavigationActor @Sendable () -> Void = {},
    activatedWindowHandler: @escaping @NavigationActor @Sendable (WindowID, TimeInterval) -> Void = { _, _ in },
    dockActivationHandler: @escaping @NavigationActor @Sendable (pid_t, TimeInterval) -> Void = { _, _ in }
  ) {
    guard eventMonitor == nil else { return }
    if observationMeasurementAccess == nil {
    accessibilityDisplayObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.cachedReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Increase Contrast restyles borders and dims without waiting for a layout.
        if let self, let config = self.borderConfig {
          self.presentUpdateWindowBorders(frames: self.borderFrames,
            selectedWindowID: self.borderSelectedWindowID, liveWindowID: nil, config: config)
        }
        self?.publishPresentationStatus()
      }
    }
    }
    SkyLight.observeMinimizeAnimations { [weak self] in self?.borderManager.hideMinimizing() }
    SkyLight.observeVisibility { [weak self] number, shown in
      guard let self else { return }
      let windowID = WindowID(rawValue: UInt64(number))
      if !shown {
        ParkingCoverManager.shared.windowLeft()
        noteWindowThatLeft(windowID, at: ProcessInfo.processInfo.systemUptime)
        return
      }
      RibbonProxyStore.shared.noteReturned(windowID)
      if borderManager.windowReturned(windowID) {
        presentRefreshWindowBorders()
        presentScheduleWindowBorderStackingRefresh()
      }
    }
    let handleEvent: (PlatformEventKind, pid_t?, AXUIElement?) -> Void = {
      [weak self] kind, processID, element in
      let processID = positiveProcessID(processID)
      if kind == .applicationTerminated, let processID {
        openedWindowNumbers.withLock { $0.forget(processID) }
      }
      // A helper or an app Defi never read quits with no window to drop.
      if kind == .applicationTerminated, let processID, let self,
        self.applicationWindowCounts[processID] == nil, !self.processIDs.values.contains(processID) { return }
      defer { if self?.observationMeasurementAccess == nil { self?.publishPresentationStatus() } }
      let eventInput = self?.userInputTracker.snapshot
      let eventInputTimestamp = eventInput?.latestEventTimestamp
      let previousWindowCount = processID.flatMap {
        self?.applicationWindowCounts[$0]
      }
      if kind == .application, let processID, processID != getpid(), (previousWindowCount ?? 0) == 0,
        // Without the overlay nothing can be hidden, and following reads WindowServer on this thread.
        RibbonProxyStore.shared.isAuthorized, !RibbonProxyStore.shared.reduceMotion,
        // The launch is still reported once the permission is revoked, when no layout can follow.
        AccessibilityPermission.isTrusted() {
        self?.followNewWindow(of: processID, opening: ProcessInfo.processInfo.systemUptime, launching: true)
      }
      // An app hidden (Command-H) or shown again: its windows' borders and dims follow at once.
      if kind == .application || kind == .applicationVisibility {
        self?.enqueuePresentation { $0.presentRefreshWindowBorders() }
      }
      if kind == .space {
        NavigationActor.enqueue { [weak self] in self?.noteNativeFullscreenReturn() }
      }
      let windowID = element.flatMap { element in
        self?.elements.first(where: { CFEqual($0.value, element) })?.key
      }
      let refreshProcessID =
        kind == .mouse || kind == .mouseRelease
        ? self.flatMap {
          mouseGestureRefreshProcessID(
            latestFocusIntent: $0.userInputTracker.snapshot.latestFocusIntent,
            focusedWindowID: $0.lastNativeFocusedWindowID,
            processIDs: $0.processIDs
          )
        }
        : processID
      self?.snapshotEngine.recordObservation(
        kind,
        processID: refreshProcessID,
        windowID: windowID,
        createdElement: kind == .windowCreated ? element : nil,
        inputTimestamp: eventInputTimestamp
      )
      // A window opening: the screen holds still until the ribbon opens it in its slot,
      // instead of macOS drawing it over the others first. Accessory apps' popovers and
      // panels are not windows to open in the ribbon, nor are Defi's own surfaces beside
      // its Settings window (SwiftUI names that one only after it is created).
      // A link's URL bubble or a tooltip shows on hover or scroll: an app's next window
      // opens on a key or a click, and only that one holds the screen.
      // shortcut: an app slower than 1.5 s to open its window shows macOS's placement; widen per app if seen.
      let unrequested = (previousWindowCount ?? 0) > 0
        && eventInput.map { ProcessInfo.processInfo.systemUptime - $0.latestPress > 1.5 } == true
      let createsWindow = kind == .windowCreated && element != nil && processID.map { processID in
        NSRunningApplication(processIdentifier: processID)?.activationPolicy == .regular
          && (processID != ProcessInfo.processInfo.processIdentifier || element.map(isStandardWindow) == true)
      } == true
      // An input method's candidate list and mode marker open in the app typed into, and
      // holding the screen for them flickered at every conversion. While such typing goes
      // on, the hold waits for a read that tells them apart: a read that waits on the app,
      // so a new window can show before its hold.
      let typesWithInputMethod = createsWindow
        && eventInput.map { ProcessInfo.processInfo.systemUptime - $0.latestTyping < 0.5 } == true && inputMethodEnabled()
      // Before anything asks the app: it answers once its window is made, too late to hide the first
      // frame. WindowServer tells what a window is, so one nobody asked for is followed too.
      let follow = createsWindow && !typesWithInputMethod && processID != ProcessInfo.processInfo.processIdentifier
        ? processID.flatMap { self?.followNewWindow(of: $0, opening: ProcessInfo.processInfo.systemUptime) } : nil
      if createsWindow, let self, let processID, let element {
        let opening = ProcessInfo.processInfo.systemUptime
        let created = UncheckedSendable(value: element), provider = windowIDProvider
        provider.ensureProbe()
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
          // The app answers once its window is made: the main thread reads WindowServer meanwhile.
          let createdNumber = provider.probedWindowID(for: created.value)
          DispatchQueue.main.async { [weak self] in
            guard !windowOpenedBefore(createdNumber, processID: processID),
              !floatsAtCreation(createdNumber, processID: processID) else { follow?.end(); return }
            guard !unrequested else { return }
            self?.holdForCreatedWindow(created, number: createdNumber, processID: processID, opening: opening,
              typesWithInputMethod: typesWithInputMethod, previousWindowCount: previousWindowCount)
          }
        }
      }
      // An app brought forward (Command-Tab, the Dock): its focused window alone is read, so
      // the ribbon moves as at a keyboard command instead of after a read of all its windows.
      if kind == .focus, let processID, let self,
        let activation = userInputTracker.snapshot.applicationActivation, activation.processID == processID {
        // Command-Tab leaves minimized windows in the Dock; a click there brings one back.
        if !processIDs.values.contains(processID),
          dockPressPrecedes(activation, focusIntent: eventInput?.latestFocusIntent) {
          NavigationActor.enqueue { dockActivationHandler(processID, activation.timestamp) }
        }
        let elements = UncheckedSendable(value: self.elements), coordinator = frameCoordinator
        // WindowServer has already ordered the activated app's key window in front, and answers
        // without the app, which can spend its whole read timeout activating.
        // Its front window only: a new window Defi does not know yet must not hand over to an
        // older one, possibly on another workspace.
        // On the main thread: off it, SkyLight waits for the main thread's pending commit
        // while holding the lock that commit needs, stalling both for half a second.
        let front = ribbonProxyOnScreenWindows().first { $0.processID == processID && $0.layer == 0 }
          .flatMap { elements.value[$0.id] == nil ? nil : $0.id }
        DispatchQueue.global(qos: .userInteractive).async {
          func known(_ element: AXUIElement?) -> WindowID? {
            element.flatMap { element in elements.value.first(where: { CFEqual($0.value, element) })?.key }
          }
          // A slow app's focused window lags its activation; one window leaves no
          // ambiguity, as in the snapshot's own fallback, so the ribbon still animates.
          let started = ProcessInfo.processInfo.systemUptime
          let focused = front == nil ? applicationFocusedWindow(processID) : nil
          let focusedID = front ?? known(focused)
          let windowID = focusedID ?? known(applicationSingleWindow(processID))
          if focusedID == nil {
            coordinator.recordTrace("activation-read pid=\(processID) focused=\(focused == nil ? "none" : "unknown") window=\(windowID.map { String($0.rawValue) } ?? "none") ms=\(String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - started) * 1_000))")
          }
          guard let windowID else { return }
          NavigationActor.enqueue { activatedWindowHandler(windowID, activation.timestamp) }
        }
      }
      // Only a destroyed window element resolves here: its ring goes before macOS's
      // close animation, not after the next snapshot. A quit app's windows go at once.
      let closing = kind == .windows ? windowID.map { [$0] } ?? []
        : kind == .applicationTerminated ? (self?.processIDs.filter { $0.value == processID }.map(\.key) ?? []) : []
      if !closing.isEmpty {
        self?.enqueuePresentation { platform in closing.forEach(platform.borderManager.hideClosing) }
      }
      if kind == .windowCreated || kind == .windows, let processID {
        self?.frameCoordinator.recordTrace(
          "window-event kind=\(String(describing: kind)) pid=\(processID)"
        )
      }
      if kind == .frame {
        if let windowID {
          NavigationActor.enqueue { [weak self] in
            guard let self, activeNativeFullscreenWindowIDs.contains(windowID),
              !returnedNativeFullscreenWindowIDs.contains(windowID) else { return }
            noteNativeFullscreenReturn()
          }
        }
        if let windowID {
          if let self, borderManager.hasElevatedDim,
            let frame = borderBoundsProvider.frame(for: windowID) ?? latestObservedFrames[windowID] {
            borderManager.lowerDims(overlapping: frame, movedWindowID: windowID)
          }
          self?.enqueueBorderGeometry([windowID], requiresNativeRead: true)
          self?.frameCoordinator.requestInitialSettlementVerification(windowID: windowID)
        }
      }
      if kind == .mouse {
        self?.snapshotEngine.withLockedStorage {
          $0.mouseFocusReleaseEventGeneration = nil
          $0.mouseResizeGesturePending = true
        }
        if self?.isLeftMouseButtonDown == true {
          self?.frameCoordinator.suspendInitialSettlementRepairs()
        }
      }
      if kind == .mouseRelease {
        self?.snapshotEngine.withLockedStorage {
          $0.mouseFocusReleasePending = true
          $0.mouseFocusReleaseEventGeneration = $0.nativeFocusEventGeneration
        }
      }
      if kind == .focus {
        self?.snapshotEngine.withLockedStorage {
          $0.nativeFocusEventGeneration &+= 1
          $0.nativeFocusEventPending = true
          $0.nativeFocusEventTimestamp = ProcessInfo.processInfo.systemUptime
          if let processID {
            $0.nativeFocusEventProcessIDs.insert(processID)
          } else {
            $0.nativeFocusEventHasUnknownProcess = true
          }
        }
        self?.verifiedNativeFocusedWindowID = nil
        self?.lastNativeFocusedWindowID = nativeFocusedWindowIDAfterEvent(
          kind,
          cachedWindowID: self?.lastNativeFocusedWindowID
        )
        self?.userInputTracker.recordObservedFocus(
          windowID: nil,
          processID: processID
        )
        self?.borderStackingSettle.trigger()
        if let self {
          self.delayedObservationCampaigns.merge(
            lane: .focus,
            delays: nativeFocusRefreshDelays,
            platform: self
          ) { [weak self] _, generation in
            guard let self, self.nativeFocusEventPending else { return }
            let engine = self.snapshotEngine
            let focusGeneration = engine.nativeFocusEventGeneration
            let campaigns = self.delayedObservationCampaigns
            self.deliverObservation {
              guard engine.nativeFocusEventPending,
                engine.nativeFocusEventGeneration == focusGeneration,
                campaigns.isCurrent(.focus, generation: generation)
              else { return }
              handler()
            }
          }
        }
      }
      let lifecycleRefreshDelays = applicationLifecycleRefreshDelays(for: kind)
      if !lifecycleRefreshDelays.isEmpty, let self {
        let lane = ObservationRetryLane.lifecycle(processID)
        self.delayedObservationCampaigns.merge(
          lane: lane, delays: lifecycleRefreshDelays, platform: self
        ) { [weak self] _, generation in
          guard let self else { return }
          switch applicationLifecycleRetryInvalidation(
            for: kind, processID: processID,
            knownWindowCount: processID.flatMap { self.applicationWindowCounts[$0] }
          ) {
          case .none: return
          case .process(let processID):
            self.snapshotEngine.recordObservation(.windows, processID: processID)
          case .full:
            self.invalidateWindowSnapshot()
            self.snapshotEngine.recordObservation(.windows, processID: nil)
          }
          let campaigns = self.delayedObservationCampaigns
          self.deliverObservation {
            guard campaigns.isCurrent(lane, generation: generation) else { return }
            handler()
          }
        }
      }
      if let processID, let previousWindowCount, let self,
        !windowTopologyRefreshDelays(for: kind).isEmpty
      {
        let lane = ObservationRetryLane.creation(processID)
        self.delayedObservationCampaigns.merge(
          lane: lane, delays: windowTopologyRefreshDelays(for: kind), platform: self
        ) { [weak self] isEarliestStage, generation in
          guard let self,
            isEarliestStage || self.applicationWindowCounts[processID] == previousWindowCount
          else { return }
          self.requestWindowTopologyRefresh(processID: processID, inputTimestamp: eventInputTimestamp)
          let campaigns = self.delayedObservationCampaigns
          self.deliverObservation {
            guard campaigns.isCurrent(lane, generation: generation) else { return }
            handler()
          }
        }
      }
      if kind == .screens {
        NavigationActor.enqueue { displayConfigurationHandler() }
      }
      if platformEventCancelsMouseAnimation(kind) {
        NavigationActor.enqueue { mouseGestureHandler() }
      }
      if kind == .mouseRelease {
        NavigationActor.enqueue { mouseReleaseHandler() }
      }
      self?.deliverObservation { handler() }
    }
    if let observationMeasurementAccess {
      observationMeasurementAccess.receive = handleEvent
      return
    }
    SkyLight.observeShownWindows { [weak self] number in
      ParkingCoverManager.shared.update()
      self?.holdForShownWindow(number) { handleEvent(.windowCreated, $0, nil) }
    }
    let monitor = makeEventMonitor(
      handler: { kind, processID in handleEvent(kind, processID, nil) },
      desktopSessionHandler: { change in
        NavigationActor.enqueue { desktopSessionHandler(change == .becameActive) }
      },
      windowEventHandler: { kind, processID, element in
        handleEvent(kind, processID, element)
      },
      mouseGestureStartedHandler: { windowID in NavigationActor.enqueue { mouseGestureStartedHandler(windowID) } },
      doubleClickHandler: { windowID, pointer in NavigationActor.enqueue { doubleClickHandler(windowID, pointer) } }
    )
    monitor.start()
    eventMonitor = monitor
    let windowsByProcess = Dictionary(
      grouping:
        elements
        .compactMap { windowID, element in
          processIDs[windowID].map { ($0, element) }
        },
      by: \.0
    ).mapValues { $0.map(\.1) }
    monitor.refresh(applications: windowsByProcess)
  }

  func presentScheduleWindowBorderStackingRefresh(reusingSnapshot: Bool = false) {
    borderManager.noteStackingMayHaveChanged()
    if !reusingSnapshot { invalidateWindowSnapshot() }
    let request = borderStackingRefreshState.request(
      for: borderManager.activeWindowID
    )
    borderStackingRefreshTask?.cancel()
    // Only rings and dims use the stacking: without them, skip the window-list copy.
    guard let request, drawnBorderStyle.drawsAnything else { return }
    borderStackingRefreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      // At once after a quiet moment; events come in bursts, and each pass lists every window.
      let wait = borderStackingReadAt + 0.016 - ProcessInfo.processInfo.systemUptime
      if wait > 0 {
        do { try await Task.sleep(for: .seconds(wait)) } catch { return }
      }
      // The window-list read below waits on a WindowServer transaction; during an overlay
      // motion that wait stalls the compositor, and the hidden border can wait for landing.
      while frameCoordinator.isBusy(for: request.windowID) || RibbonProxyStore.shared.isMoving {
        // The landing itself wakes the refresh: a poll would hold the static overlay up to its period.
        if RibbonProxyStore.shared.isMoving {
          await RibbonProxyStore.shared.untilStill()
        } else {
          try? await Task.sleep(for: .milliseconds(4))
        }
        guard !Task.isCancelled else { return }
      }
      borderStackingReadAt = ProcessInfo.processInfo.systemUptime
      let monitorFrames = lastMonitorFrames
      let knownWindowIDs = Set(elements.keys)
      let targetProcessID = processIDs[request.windowID]
      let targetFrame: Rect? =
        {
          guard
            let point = frameCoordinator.completedPosition(for: request.windowID),
            let size = frameCoordinator.completedSize(for: request.windowID)
          else {
            return nil
          }
          return Rect(
            x: point.x,
            y: point.y,
            width: size.width,
            height: size.height
          )
        }()
        ?? borderFrames.first(where: { $0.windowID == request.windowID })?.frame
        ?? latestObservedFrames[request.windowID]
      if reusingSnapshot, !frameCoordinator.isBusy,
        let inventory = snapshotEngine.borderStackingInventory(now: ProcessInfo.processInfo.systemUptime),
        let entries = windowBorderStackEntries(
          inventory: inventory, targetWindowID: request.windowID,
          targetProcessID: targetProcessID, targetFrame: targetFrame
        )
      {
        let stacking = DefiMacOS.windowBorderStacking(
          targetWindowID: request.windowID,
          ownProcessID: ProcessInfo.processInfo.processIdentifier,
          floatingLevel: NSWindow.Level.floating.rawValue, entries: entries,
          monitorFrames: monitorFrames, knownWindowIDs: knownWindowIDs,
          hiddenWindowIDs: borderHiddenWindowIDs.union(lastHiddenWindowIDs)
        )
        refreshWindowBorderStacking(request, stacking: stacking)
        refreshWindowDimElevations(inventory.filter(\.isOnscreen).map {
          WindowStackEntry(
            windowID: WindowID(rawValue: UInt64($0.id)), processID: $0.processID, layer: $0.layer, frame: $0.frame)
        })
        return
      }
      // Off-main window-list reads contend with main-thread AppKit border geometry inside
      // SkyLight's CA transaction sync and stall the main thread and the ribbon ~0.5 s.
      // One full read serves both the ring's stacking and the dims' elevation.
      let onScreen = copyOnScreenWindowStackEntries()
      let stacking = copyWindowBorderStacking(
        targetWindowID: request.windowID,
        targetProcessID: targetProcessID,
        targetFrame: targetFrame,
        monitorFrames: monitorFrames,
        knownWindowIDs: knownWindowIDs,
        hiddenWindowIDs: borderHiddenWindowIDs.union(lastHiddenWindowIDs),
        onScreen: onScreen
      )
      refreshWindowBorderStacking(request, stacking: stacking)
      refreshWindowDimElevations(onScreen)
    }
  }

  private func refreshWindowDimElevations(_ entries: [WindowStackEntry]) {
    let candidates = borderManager.dimCandidateWindowIDs
    guard !candidates.isEmpty else { return borderManager.setDimElevations([]) }
    borderManager.setDimElevations(windowDimElevations(
      dimmed: candidates, pinned: borderPinnedWindowIDs, entries: entries, ownProcessID: ProcessInfo.processInfo.processIdentifier,
      knownWindowIDs: Set(elements.keys), hiddenWindowIDs: borderHiddenWindowIDs.union(lastHiddenWindowIDs)))
  }

  private func refreshWindowBorderStacking(
    _ request: WindowBorderStackingRefreshRequest,
    stacking: WindowBorderStacking
  ) {
    guard
      borderStackingRefreshState.shouldApply(
        request,
        activeWindowID: borderManager.activeWindowID
      )
    else {
      return
    }
    if !stacking.activeWindowIsFrontmost, let raise = expectedBorderRaise, raise.windowID == request.windowID,
      ProcessInfo.processInfo.systemUptime < raise.deadline
    {
      borderStackingSettle.trigger()
      return
    }
    expectedBorderRaise = nil
    windowBorderStacking = stacking
    borderManager.updateActiveStacking(
      for: request.windowID,
      stacking: stacking
    )
    presentRevealWindowBordersIfReady()
  }

  public func presentUpdateWindowBorders(
    frames: [FrameAssignment],
    selectedWindowID: WindowID?,
    liveWindowID: WindowID?,
    config: BordersConfig
  ) {
    borderFrames = frames.filter {
      !presentedNativeFullscreenWindowIDs.contains($0.windowID)
    }
    borderSelectedWindowID = selectedWindowID.flatMap {
      presentedNativeFullscreenWindowIDs.contains($0) ? nil : $0
    }
    // Without borders too: a motion leaves out a window that already left the screen, until it returns.
    let followed = RibbonProxyStore.shared.leftWindowIDs(after: 0).union(frames.map(\.windowID))
    SkyLight.requestEvents(for: Set(followed.compactMap { CGWindowID(exactly: $0.rawValue) }), subscriber: .motion)
    borderHiddenWindowIDs = lastHiddenWindowIDs
    borderConfig = config
    borderStyle = WindowBorderStyle(config: config,
      increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    let style = borderStyle, shownSelection = borderSelectedWindowID, otherSelections = borderOtherMonitorSelections
    NavigationActor.enqueue {
      RibbonProxyPresenter.borderStyle = style
      RibbonProxyPresenter.otherMonitorSelections = otherSelections
      RibbonProxyPresenter.setDimFocus(shownSelection)
    }
    watchBorderAccessibility()
    guard !bordersLackAccessibility else { return }
    presentStageWindowBorderSelection(selectedWindowID)
    presentRefreshWindowBorders()
    if let ownedWindowID = borderManager.ownedSurfaceWindowID {
      borderBoundsProvider.probe(ownedWindowID: ownedWindowID)
    }
    presentScheduleWindowBorderStackingRefresh(reusingSnapshot: true)
    presentRevealWindowBordersIfReady()
  }

  public func presentSuspendBorderOrderingOnFullscreenDisplays(_ windowIDs: Set<WindowID>) {
    borderManager.setFullscreenOrderingSuspended(windowIDs)
  }

  public func presentStageWindowBorderSelection(_ selectedWindowID: WindowID?) {
    let selectedWindowID = selectedWindowID.flatMap {
      presentedNativeFullscreenWindowIDs.contains($0) ? nil : $0
    }
    presentedSelectedWindowID = selectedWindowID
    // A refresh before the daemon's update, as on an app activation, plans this selection.
    borderSelectedWindowID = selectedWindowID
    NavigationActor.enqueue { RibbonProxyPresenter.setDimFocus(selectedWindowID) }
    frameCoordinator.updateLiveBorderWindowID(selectedWindowID)
    let selectedFrame = selectedWindowID.flatMap { windowID in
      resolvedBorderFrame(for: windowID)
    }
    let plannedFrame = selectedWindowID.flatMap { windowID in
      borderFrames.first(where: { $0.windowID == windowID })?.frame
    }
    let previousActiveWindowID = borderManager.activeWindowID
    let previousActiveIsHidden = previousActiveWindowID.map {
      lastHiddenWindowIDs.contains($0) || borderHiddenWindowIDs.contains($0)
    } ?? false
    // The old window still covers the new one until macOS raises it: a ring stacked by what is on
    // screen would blink off meanwhile.
    let raisesOverFloating = selectedFrame != nil && previousActiveWindowID != selectedWindowID
      && !previousActiveIsHidden
      && [previousActiveWindowID, selectedWindowID].allSatisfy { $0.map(borderFloatingWindowIDs.contains) == true }
      && previousActiveWindowID.map(borderManager.showsActiveRing) == true
    let keptVisible = borderManager.prepareForSelection(
      selectedWindowID,
      displayedFrame: selectedFrame,
      plannedFrame: plannedFrame,
      previousActiveIsHidden: previousActiveIsHidden,
      raisesOverFloating: raisesOverFloating,
      previousActiveStaysLit: selectionLeavesMonitor(
        from: borderFrames.first { $0.windowID == previousActiveWindowID }?.frame, to: plannedFrame,
        monitorFrames: lastMonitorFrames)
    )
    if previousActiveWindowID != selectedWindowID { expectedBorderRaise = nil }
    if raisesOverFloating, keptVisible, let selectedWindowID {
      windowBorderStacking = .frontmost(selectedWindowID)
      expectedBorderRaise = (selectedWindowID, ProcessInfo.processInfo.systemUptime + 0.15)
    } else if keptVisible, let selectedWindowID,
      windowBorderStacking.targetWindowID == previousActiveWindowID
    {
      windowBorderStacking = WindowBorderStacking(
        targetWindowID: selectedWindowID,
        activeWindowIsFrontmost: windowBorderStacking.activeWindowIsFrontmost,
        upperBoundWindowID: windowBorderStacking.upperBoundWindowID,
        upperBoundLevel: windowBorderStacking.upperBoundLevel
      )
    }
  }

  public func presentCommitWindowBorderSelection(_ selectedWindowID: WindowID?) {
    presentStageWindowBorderSelection(selectedWindowID)
    refreshWindowBorderGeometry(
      windowIDs: borderManager.liveGeometryWindowIDs
    )
    presentScheduleWindowBorderStackingRefresh()
  }

  func presentRevealWindowBordersIfReady() {
    guard
      windowBorderStackingIsReadyForReveal(
        windowBorderStacking,
        selectedWindowID: presentedSelectedWindowID,
        activeWindowID: borderManager.activeWindowID,
        nativeFocusedWindowID:
          verifiedNativeFocusedWindowID ?? lastNativeFocusedWindowID
      )
    else { return }
    borderManager.revealPendingBorders()
  }

  private func activeIsMinimizedOrHidden(_ windowID: WindowID) -> Bool {
    if lastHiddenWindowIDs.contains(windowID)
      || presentedNativeFullscreenWindowIDs.contains(windowID)
    {
      return true
    }
    guard let element = elements[windowID] else {
      return false
    }
    for minimized in minimizedWindowElementsByProcess.values {
      if minimized.contains(where: { CFEqual($0, element) }) {
        return true
      }
    }
    return false
  }

  /// While borders or dims draw, checks that Accessibility is still granted: revoked, focus
  /// changes stop arriving and the dims would stay on whatever windows they covered.
  func watchBorderAccessibility(hints center: NotificationCenter = DistributedNotificationCenter.default()) {
    guard borderStyle.drawsAnything else {
      borderTrustTimer?.invalidate()
      borderTrustTimer = nil
      if let borderTrustHint { center.removeObserver(borderTrustHint) }
      borderTrustHint = nil
      return
    }
    guard borderTrustTimer == nil else { return }
    let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.applyBorderAccessibility(trusted: AccessibilityPermission.isTrusted()) }
    }
    timer.tolerance = 1
    borderTrustTimer = timer
    RunLoop.main.add(timer, forMode: .common)
    // The notification is undocumented and can come before the grant changes: it only brings the check forward.
    borderTrustHint = center.addObserver(
      forName: AccessibilityPermissionMonitor.notification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.borderTrustTimer?.fireDate = Date(timeIntervalSinceNow: 1) }
    }
  }

  func applyBorderAccessibility(trusted: Bool) {
    guard trusted == bordersLackAccessibility else { return }
    bordersLackAccessibility = !trusted
    if trusted { presentRefreshWindowBorders() } else { presentHideWindowBorders() }
  }

  /// The configured style, ringing the focused window while it shows a refused resize.
  var drawnBorderStyle: WindowBorderStyle {
    guard refusalRingWindowID != nil, refusalRingWindowID == borderSelectedWindowID,
      let selected = borderSelectedWindowID
    else { return borderStyle }
    return borderStyle.ringingFocusedWindow(floating: borderFloatingWindowIDs.contains(selected))
  }

  /// `landed`: the overlay just read every shown window at its target, so the plan does not wait
  /// for the next desktop read to confirm the writes.
  public func presentRefreshWindowBorders(landed: Bool = false) {
    guard !bordersLackAccessibility else { return }
    // A selected window that is no longer on screen (minimized, hidden, or
    // parked) must never keep an overlay drawn over whatever is displayed.
    if let active = borderManager.activeWindowID,
      !borderFrames.contains(where: { $0.windowID == active })
        || activeIsMinimizedOrHidden(active)
    {
      borderManager.hide()
      return
    }
    let liveGeometryWindowIDs = borderManager.liveGeometryWindowIDs
    if isLeftMouseButtonDown {
      refreshWindowBorderGeometry(windowIDs: liveGeometryWindowIDs)
      return
    }
    if !landed, frameCoordinator.isBusy {
      let pendingWindowIDs = frameCoordinator.pendingWindowIDs
      let displayedFrames: [WindowID: Rect] = Dictionary(
        uniqueKeysWithValues: liveGeometryWindowIDs.compactMap { windowID in
          guard
            let assignment = borderFrames.first(where: {
              $0.windowID == windowID
            })
          else { return nil }
          if pendingWindowIDs.contains(windowID),
            borderManager.hasVisibleOverlay(for: windowID, at: assignment.frame)
          {
            return (windowID, assignment.frame)
          }
          return (
            windowID,
            displayedBorderFrame(for: assignment, nativeFrame: nil)
          )
        }
      )
      borderManager.updateGeometry(frames: displayedFrames, style: drawnBorderStyle)
      return
    }
    let borderGeometryIsSettling = !landed && borderRefreshBlockedBySettling(
      liveWindowIDs: liveGeometryWindowIDs,
      expectations: frameCommitExpectations,
      now: ProcessInfo.processInfo.systemUptime
    )
    if borderGeometryIsSettling {
      // Writes are still settling. Keep following displayed frames without
      // replanning: if an application stops confirming its frame commits,
      // overlays must converge on the real window instead of freezing at a
      // mid-transition geometry.
      refreshWindowBorderGeometry(windowIDs: liveGeometryWindowIDs)
      return
    }
    let hiddenProcessIDs = Set(Set(borderFrames.compactMap { processIDs[$0.windowID] }).filter {
      applicationIsHidden($0)
    })
    let plan = planWindowBorders(
      frames: hiddenProcessIDs.isEmpty
        ? borderFrames : borderFrames.filter { processIDs[$0.windowID].map { !hiddenProcessIDs.contains($0) } ?? true },
      selectedWindowID: borderSelectedWindowID,
      hiddenWindowIDs: borderHiddenWindowIDs,
      monitorFrames: lastMonitorFrames,
      floatingWindowIDs: borderFloatingWindowIDs,
      otherMonitorSelections: borderOtherMonitorSelections,
      style: drawnBorderStyle
    )
    let planWindowIDs = Set(plan.tracked.map(\.windowID))
    let retainedLiveWindowIDs =
      liveGeometryWindowIDs
      .subtracting(planWindowIDs)
    let retainedLiveFrames = borderFrames.filter {
      retainedLiveWindowIDs.contains($0.windowID)
    }
    let relevantFrames =
      plan.tracked.map {
        FrameAssignment(windowID: $0.windowID, frame: $0.frame)
      } + retainedLiveFrames
    let nativeFrames = windowBorderFrameSnapshot(
      windowIDs: Set(relevantFrames.map(\.windowID)),
      frameProvider: borderBoundsProvider.frame
    )
    let displayedFrames = Dictionary(
      uniqueKeysWithValues: relevantFrames.map { assignment in
        (
          assignment.windowID,
          displayedBorderFrame(
            for: assignment,
            nativeFrame: nativeFrames[assignment.windowID]
          )
        )
      }
    )
    borderManager.sync(
      plan,
      displayedFrames: displayedFrames,
      stacking: resolvedWindowBorderStacking(for: plan.active?.windowID)
    )
    let finalDisplayedFrames: [WindowID: Rect] = Dictionary(
      uniqueKeysWithValues: borderManager.liveGeometryWindowIDs.compactMap { windowID in
        guard
          let frame = displayedFrames[windowID]
            ?? nativeFrames[windowID]
            ?? relevantFrames.first(where: { $0.windowID == windowID })?.frame
        else {
          return nil
        }
        return (windowID, frame)
      }
    )
    borderManager.updateGeometry(
      frames: finalDisplayedFrames,
      style: drawnBorderStyle
    )
  }

  func makeEventMonitor(
    handler: @escaping (PlatformEventKind, pid_t?) -> Void,
    desktopSessionHandler: @escaping (DesktopSessionActivityChange) -> Void = { _ in },
    windowEventHandler: ((PlatformEventKind, pid_t?, AXUIElement) -> Void)? = nil,
    mouseGestureStartedHandler: @escaping (WindowID?) -> Void = { _ in },
    doubleClickHandler: @escaping (WindowID, CGPoint) -> Void = { _, _ in }
  ) -> PlatformEventMonitor {
    let monitor = PlatformEventMonitor(
      handler: handler, userInputTracker: userInputTracker,
      desktopSessionHandler: desktopSessionHandler, windowEventHandler: windowEventHandler,
      liveFrameHandler: { [weak self] pressedWindowID, type, eventPointer in
        guard let self else { return }
        if type != .leftMouseDown {
          self.enqueueBorderGeometry(self.borderManager.liveGeometryWindowIDs, requiresNativeRead: true)
        } else {
          self.leftPressChangedFrame.store(false, ordering: .relaxed)
        }
        // The event's own location: the queue may run after the pointer left the edge.
        if let pressedWindowID, type != .leftMouseUp,
          let pointer = eventPointer ?? mousePointerLocation()
        {
          NavigationActor.enqueue {
            self.stretchWindowProxyEarly(pressedWindowID, pressing: type == .leftMouseDown, pointer: pointer)
          }
        }
      },
      borderStackingHandler: { [weak self] in
        self?.presentScheduleWindowBorderStackingRefresh()
      },
      ownActivationHandler: { [weak self] in
        guard let self else { return }
        lastNativeFocusedWindowID = nil
        verifiedNativeFocusedWindowID = nil
        borderStackingSettle.trigger()
        publishPresentationStatus()
      },
      mouseGestureStartedHandler: mouseGestureStartedHandler,
      doubleClickHandler: doubleClickHandler)
    monitor.leftPressMovesWindow = { [weak self] in
      leftPressMovesWindowFlag.load(ordering: .relaxed) || self?.leftPressChangedFrame.load(ordering: .relaxed) == true
    }
    return monitor
  }

  private func resolvedWindowBorderStacking(
    for targetWindowID: WindowID?
  ) -> WindowBorderStacking {
    windowBorderStacking.targetWindowID == targetWindowID
      ? windowBorderStacking
      : .inactive(for: targetWindowID)
  }

  /// True when a ring moved.
  @discardableResult
  func refreshWindowBorderGeometry(
    windowIDs: Set<WindowID>, includingHidden: Bool = false
  ) -> Bool {
    guard !windowIDs.isEmpty else { return false }
    for windowID in windowIDs { snapshotEngine.recordCachedBorderFrame(for: windowID) }
    let frames = Dictionary(
      uniqueKeysWithValues: windowIDs.compactMap { windowID -> (WindowID, Rect)? in
        guard let resolved = resolvedBorderFrame(for: windowID) else { return nil }
        // A ring handed off onto an incoming tab stays at its column instead of jumping to the tab's stale parked spot.
        if let planned = borderFrames.first(where: { $0.windowID == windowID })?.frame,
          borderManager.hasVisibleOverlay(for: windowID, at: planned),
          !lastMonitorFrames.isEmpty,
          lastMonitorFrames.allSatisfy({
            min(resolved.x + resolved.width, $0.x + $0.width) - max(resolved.x, $0.x) <= parkedSliverWidth + 1
              || min(resolved.y + resolved.height, $0.y + $0.height) - max(resolved.y, $0.y) <= parkedSliverWidth + 1
          })
        {
          return (windowID, planned)
        }
        return (windowID, resolved)
      }
    )
    guard !frames.isEmpty else {
      return false
    }
    let geometryChanged = borderManager.updateGeometry(
      frames: frames,
      style: drawnBorderStyle,
      includingHidden: includingHidden
    )
    if geometryChanged {
      invalidatePointerCacheFromPresentation()
    }
    return geometryChanged
  }

  /// Keeps visible rings on the real frames for a moment: an app can still clamp,
  /// round, or move its window after the motion landed.
  func settleWindowBordersOnRealFrames() {
    borderSettleTask?.cancel()
    borderSettleTask = Task { @MainActor [weak self] in
      var unchangedChecks = 0
      for _ in 0..<45 {
        guard let self, !Task.isCancelled else { return }
        let live = borderManager.liveGeometryWindowIDs
        let changed = refreshWindowBorderGeometry(windowIDs: live)
        let committing = borderWritesAreUnseen(liveWindowIDs: live, expectations: frameCommitExpectations) {
          borderBoundsProvider.frame(for: $0)
        }
        unchangedChecks = changed || committing ? 0 : unchangedChecks + 1
        // Two quiet reads with every write seen on screen: the windows sit on their targets.
        if unchangedChecks >= 2 { return }
        await ribbonProxyOnMain(after: 33) {}
      }
    }
  }

  public func presentHideWindowBorders() {
    borderManager.hide()
    tabIndicatorManager.hide()
  }

  /// Shows these tab indicators beside their selected tabs, and a click on one focuses that tab.
  public func presentUpdateTabIndicators(
    _ placements: [TabIndicatorPlacement], onSelect: @escaping @MainActor (WindowID) -> Void
  ) {
    tabIndicatorManager.onSelect = onSelect
    tabIndicatorManager.update(placements)
    reportTabIndicatorColors()
  }

  public func presentSetWindowBordersSuppressed(_ suppressed: Bool) {
    tabIndicatorManager.isSuppressed = suppressed
    guard borderManager.isSuppressed != suppressed else { return }
    borderManager.setSuppressed(suppressed)
    if suppressed {
      borderStackingRefreshTask?.cancel()
      return
    }
    presentStageWindowBorderSelection(borderSelectedWindowID)
    presentRefreshWindowBorders()
    presentScheduleWindowBorderStackingRefresh()
    presentRevealWindowBordersIfReady()
  }

  public func presentUpdateNativeFullscreenPlaceholders(
    _ placeholders: [NativeFullscreenPlaceholder],
    selectedWindowID: WindowID?,
    stackingWindowID: WindowID?,
    suppressedMonitorIDs: Set<MonitorID>,
    fullscreenWindows: [WindowID: pid_t] = [:],
    videoWindowHosts: [WindowID: WindowID] = [:]
  ) {
    if nativeFullscreenPlaceholderManager.sync(
      placeholders,
      selectedWindowID: selectedWindowID,
      stackingWindowID: stackingWindowID,
      suppressedMonitorIDs: suppressedMonitorIDs,
      fullscreenWindows: fullscreenWindows,
      videoWindowHosts: videoWindowHosts,
      accentColor: borderStyle.activeColor
    ) {
      invalidatePointerCacheFromPresentation()
    }
  }

  public func presentHideNativeFullscreenPlaceholders() {
    nativeFullscreenPlaceholderManager.hide()
    invalidatePointerCacheFromPresentation()
  }



  func displayedBorderFrame(
    for assignment: FrameAssignment,
    nativeFrame: Rect?
  ) -> Rect {
    let written = frameCoordinator.borderWriteIsRecent(for: assignment.windowID)
      ? frameCoordinator.latestDisplayedBorderFrame(for: assignment.windowID) : nil
    return written ?? nativeFrame
      ?? frameCoordinator.latestDisplayedBorderFrame(for: assignment.windowID)
      ?? assignment.frame
  }

  private func resolvedBorderFrame(for windowID: WindowID) -> Rect? {
    // Between Defi's own writes, WindowServer bounds are the real frame now; the AX
    // read-back queues behind a slow app's writes and lagged up to a second.
    let realFrame = frameCoordinator.borderWriteIsRecent(for: windowID)
      ? nil : borderBoundsProvider.frame(for: windowID)
    return resolvedWindowBorderFrame(
      nativeFrame: nil,
      observedFrame: realFrame ?? frameCoordinator.latestDisplayedBorderFrame(for: windowID),
      plannedFrame: borderFrames.first(where: { $0.windowID == windowID })?.frame
    )
  }

  func makeWindowBorderStackingSettle() -> WindowBorderStackingSettle {
    let settle = WindowBorderStackingSettle { delay, work in
      let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: item)
      return { item.cancel() }
    }
    settle.onPass = { [weak self] in self?.presentScheduleWindowBorderStackingRefresh() }
    return settle
  }

  /// Compares each visible border with real WindowServer geometry.
  public func auditWindowBorderGeometry() -> String {
    let backend = "appkit"
    guard borderBoundsProvider.isAvailable else { return "backend=\(backend) bounds-unavailable" }
    let expected = borderManager.expectedEdgeFrames(windowFrame: borderBoundsProvider.frame(for:))
    let actual = expected.values.reduce(into: [UInt32: Rect]()) { result, edges in
      for number in edges.keys {
        result[number] = borderBoundsProvider.frame(for: WindowID(rawValue: UInt64(number)))
      }
    }
    return windowBorderAuditReport(expected: expected, actual: actual, backend: backend)
  }

  public func presentSetFrameNotificationsEnabled(_ enabled: Bool) {
    let suppressedRefresh = eventMonitor?.setFrameNotificationsEnabled(enabled)
    guard enabled else { return }
    // Notifications were ignored while animated writes ran. Force fresh reads of the
    // committed frames and of the apps whose notifications were dropped, never of every app.
    let committedWindowIDs = Set(frameCommitExpectations.keys)
    let committedProcessIDs = Set(committedWindowIDs.compactMap { processIDs[$0] })
    snapshotEngine.recordFrameRefresh(
      windowIDs: committedWindowIDs,
      processIDs: committedProcessIDs.union(suppressedRefresh?.processIDs ?? []),
      requiresFullSnapshot: suppressedRefresh?.requiresFullSnapshot ?? false
    )
  }

  nonisolated public var isLeftMouseButtonDown: Bool {
    leftMouseButtonIsDown()
  }

}

/// The application's focused window, read with a short timeout: a busy app keeps the
/// usual path, which reads its windows anyway.
func applicationFocusedWindow(_ processID: pid_t) -> AXUIElement? {
  let application = AXUIElementCreateApplication(processID)
  AXUIElementSetMessagingTimeout(application, 0.1)
  var value: CFTypeRef?
  guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value) == .success,
    let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
  return (value as! AXUIElement)
}

/// A window already above the standard level when created never opens a column, so it never
/// holds the screen: Photoshop recreates its contextual task bar at every zoom or brush
/// change, and even a hold released at once froze the screen at every key. A level not set
/// yet reads as standard and holds as before.
private func floatsAtCreation(_ number: CGWindowID?, processID: pid_t) -> Bool {
  guard let number, windowFloatsAboveRibbon(number) else { return false }
  ribbonProxyLogger.notice("open-hold-skipped pid=\(processID) window=\(number) floats")
  return true
}

func windowFloatsAboveRibbon(_ number: CGWindowID) -> Bool {
  (ribbonProxyWindowDescriptions([number]).first?.cgWindowLayer).map { $0 > 0 } ?? false
}

/// Unknown or empty bounds prove nothing: a new window can be read before it has a size.
func isTooSmallForRibbon(_ bounds: CGRect?) -> Bool {
  guard let bounds, !bounds.isEmpty else { return false }
  return bounds.width <= 100 || bounds.height <= 100
}

/// False when the window stays the size of a link bubble or a tooltip until `deadline`.
func outgrowsBubble(
  until deadline: TimeInterval, bounds: () -> CGRect?,
  now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
  pause: () -> Void = { usleep(20_000) }
) -> Bool {
  while isTooSmallForRibbon(bounds()) {
    guard now() < deadline else { return false }
    pause()
  }
  return true
}

private func windowShownOnRibbon(_ number: CGWindowID) -> Bool {
  guard let info = ribbonProxyWindowDescriptions([number]).first,
    info.cgWindowIsOnscreen, info.cgWindowLayer == 0,
    let rect = info.cgWindowBounds, !rect.isEmpty
  else { return false }
  return !isTooSmallForRibbon(rect)
}

/// The standard-level windows WindowServer shows for an app, from its public list.
func applicationShownWindowIDs(_ processID: pid_t) -> Set<WindowID> {
  Set(ribbonProxyOnScreenWindows().filter { window in
    window.processID == processID && window.layer == 0 && window.frame.width > 100 && window.frame.height > 100
  }.map(\.id))
}

/// The application's only window, read with the same short timeout; nil for several.
func applicationSingleWindow(_ processID: pid_t) -> AXUIElement? {
  let application = AXUIElementCreateApplication(processID)
  AXUIElementSetMessagingTimeout(application, 0.1)
  var value: CFTypeRef?
  guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
    let windows = value as? [AXUIElement], windows.count == 1 else { return nil }
  return windows[0]
}

/// What an app created, for the overlay log: no title, only what tells such windows apart.
func createdWindowSummary(_ element: AXUIElement, number: CGWindowID?) -> String {
  let ax = AXMessagingTimeoutAccess.shared.withTimeout(accessibilityReadTimeoutSeconds, elements: [element]) {
    var values: CFArray?
    AXUIElementCopyMultipleAttributeValues(element,
      [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray, [], &values)
    let read = values as? [AnyObject] ?? []
    guard read.count == 4 else { return "role=unread" }
    let frame = frameFromAXValues(positionValue: read[2], sizeValue: read[3])
      .map { "\(Int($0.x)),\(Int($0.y)),\(Int($0.width))x\(Int($0.height))" } ?? "none"
    return "role=\(read[0] as? String ?? "none") subrole=\(read[1] as? String ?? "none") frame=\(frame)"
  }
  guard let number, let server = ribbonProxyWindowDescriptions([number]).first else {
    return "\(ax) window=\(number.map(String.init) ?? "none")"
  }
  return "\(ax) window=\(number) layer=\(server[kCGWindowLayer as String] as? Int ?? -1) "
    + "alpha=\(server[kCGWindowAlpha as String] as? Double ?? -1) "
    + "onscreen=\(server[kCGWindowIsOnscreen as String] as? Bool ?? false)"
}

private func isStandardWindow(_ element: AXUIElement) -> Bool {
  copyAXAttribute(element, name: kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
}

extension MacOSPlatform {
  @MainActor func applicationIsHidden(_ processID: pid_t) -> Bool {
    snapshotEngine.applicationFacts(processID, nil, refresh: false)?.hidden == true
  }
}

private func dockPressPrecedes(
  _ activation: UserInputTracker.ApplicationActivation, focusIntent: UserInputTracker.FocusIntent?
) -> Bool {
  guard let focusIntent, case .mouse(let pressed?) = focusIntent.source,
    (0..<1).contains(activation.timestamp - focusIntent.timestamp),
    let number = CGWindowID(exactly: pressed.rawValue)
  else { return false }
  return mousePressLandedInDock(pressedWindowID: pressed, windows: copyCGWindowsByID([number]) ?? [])
}
