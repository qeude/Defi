import AppKit
import DefiConfig
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import OSLog
import Synchronization
import DefiUI

let performanceLogger = Logger(
  subsystem: "com.qeude.defi",
  category: "Performance"
)

struct DaemonOptions {
  let configURL: URL?
  let socketURL: URL

  init(arguments: [String]) throws {
    var configURL: URL?
    var socketURL = SocketPath.defaultURL
    var index = 0
    while index < arguments.count {
      switch arguments[index] {
      case "--config":
        index += 1
        guard arguments.indices.contains(index) else {
          throw DaemonError.usage
        }
        configURL = URL(filePath: arguments[index])
      case "--socket":
        index += 1
        guard arguments.indices.contains(index) else {
          throw DaemonError.usage
        }
        socketURL = URL(filePath: arguments[index])
      case "--help", "-h":
        print("usage: defi-daemon [--config <path>] [--socket <path>]")
        exit(0)
      default:
        throw DaemonError.usage
      }
      index += 1
    }
    self.configURL = configURL
    self.socketURL = socketURL
  }
}

private enum DaemonError: Error, CustomStringConvertible {
  case usage

  var description: String {
    "usage: defi-daemon [--config <path>] [--socket <path>]"
  }
}

struct MonitorLayoutPlan {
  let assignments: [FrameAssignment]
  let borderAssignments: [FrameAssignment]
  let nativeFullscreenPlaceholderAssignments: [FrameAssignment]
  /// Every placeholder of the active workspace at its ribbon place, on screen or not.
  let nativeFullscreenRibbonFrames: [FrameAssignment]
  let hiddenWindowIDs: Set<WindowID>
}

struct WorkspaceTransitionIntent: Equatable {
  let monitorID: MonitorID
  let outgoingWorkspaceID: WorkspaceID
  let incomingWorkspaceID: WorkspaceID
  let direction: Int
}

struct WorkspaceVerticalTransition: Equatable {
  let monitorID: MonitorID
  let outgoingWorkspaceID: WorkspaceID
  let direction: Int
}

@NavigationActor
final class Daemon {
  let instanceLock: DaemonInstanceLock
  let configURL: URL
  var config: Config
  let platform = MacOSPlatform()
  nonisolated let displayPointerRouter = DisplayPointerRouter()
  @MainActor lazy var displayArrangement = DisplayArrangementController(
    pointerRouter: displayPointerRouter, sessionID: topologySessionID
  )
  var displayDeskFrames: [MonitorID: Rect] = [:]
  var displayArrangementStatus = "native"
  var displayReconciliationPending = true
  var displayReconciliationInFlight = false
  var displayReconciliationGeneration: UInt64 = 0
  @MainActor lazy var accessibilityPermissionMonitor = AccessibilityPermissionMonitor()
  var windowManagementStarted = false
  let server: UnixSocketServer
  let topologyStore: WorkspaceTopologyStore
  nonisolated let topologySessionID: String
  let diagnostics = DiagnosticRecorder()
  let readResponseCache = DaemonReadResponseCache()
  let eventStreamHub = EventStreamHub()
  /// shortcut: never pruned, so a reused process ID keeps a stale name until restart.
  var applicationNames: [Int32: String] = [:]
  var focus = FocusState()
  var state: RuntimeState
  let overviewToggleState = OverviewToggleState()
  let topologySaveQueue = DispatchQueue(
    label: "com.qeude.defi.topology",
    qos: .utility
  )
  var topologySaveWorkItem: DispatchWorkItem?
  var lastPersistedTopology: WorkspaceTopology?
  var pointerHitTestTask: Task<Void, Never>?
  var pendingPointerRest: PendingPointerRest?
  var pointerResumeTask: Task<Void, Never>?
  @MainActor var overviewInputMode: @Sendable (Bool) -> Void = { _ in }
  var hotKeys: HotKeyManager?
  var overviewState = OverviewPresentationState()
  @MainActor var overviewController: OverviewController?
  var cheatsheetState = CheatsheetState()
  @MainActor var cheatsheetController: CheatsheetController?
  var cheatsheetHoldTask: Task<Void, Never>?
  var recentWindows = RecentWindowsSwitcher()
  var recentWindowsMonitorID: MonitorID?
  var recentWindowsVisible = false
  var recentWindowsShowTask: Task<Void, Never>?
  @MainActor var recentWindowsController: RecentWindowsController?
  @MainActor var workspaceNameController: WorkspaceNameController?
  var lastActiveWorkspaces: [MonitorID: WorkspaceID] = [:]
  nonisolated let hotKeyGeneration = Mutex<UInt64>(0)
  var overviewEditedMonitorIDs: Set<MonitorID> = []
  var overviewFloatingFrameWriteIDs: Set<WindowID> = []
  var overviewExitPreparationActive = false
  var overviewOpenedAt: TimeInterval?
  nonisolated let menuBar: MenuBarState
  let desktopSnapshotOverviewUpdater: @NavigationActor @Sendable (Daemon) -> Void
  let workspaceStatePublisher: @Sendable (Data) -> Void
  var lastPublishedWorkspaceState: WorkspaceStateSnapshot?
  var lastWorkspacePublishState: RuntimeState?
  var lastWorkspacePublishDisplayOrder: [MonitorID] = []
  var lastWorkspacePublishFocusedMonitorID: MonitorID?
  var lastWorkspacePublishIcons: [String: String] = [:]
  var timer: DispatchSourceTimer?
  var timerFrequencyHz = 2.0
  var tickScheduled = false
  var ipcSource: DispatchSourceRead?
  var nextPeriodicWindowRefreshAt: TimeInterval = 0
  var nextWindowListRefreshAt: TimeInterval = 0
  var nextApplicationInventoryRefreshAt: TimeInterval = 0
  var activeMonitorID: MonitorID?
  var latestMonitors: [MonitorSnapshot] = []
  var layoutPlansByMonitor: [MonitorID: MonitorLayoutPlan] = [:]
  var shouldShutdown = false
  /// A restart: the next daemon takes the windows where they are, so they are not restored.
  var handsOffWindows = false
  var restorationInFlight = false
  var shutdownTask: Task<Void, Never>?
  var signalSources: [DispatchSourceSignal] = []
  @MainActor var configWatcher: ConfigFileWatcher?
  var configReloadTask: Task<Void, Never>?
  var configGeneration: UInt64 = 0
  var pendingHotKeyCommands: [HotKeyInvocation] = []
  var commandFrameReadTask: Task<Void, Never>?
  var commandsAfterFrameRead: [@NavigationActor @Sendable () -> Void] = []
  var deferredFrameReplies: [DeferredCommandReply] = []
  var processingHotKeyCommands = false
  var processedHotKeyCount = 0
  var needsDesktopSync = true
  var desktopSessionActive = true
  var desktopSessionGeneration: UInt64 = 0
  var desktopSnapshotInFlight = false
  var supersededDesktopSnapshotRequest: DesktopSnapshotRequest?
  var observedPlatformEventCount = 0
  var targetMismatches: [FrameMismatch] = []
  var targetMismatchObservationState = WidthMismatchObservationState()
  var lastTiledSizeMismatches: [WindowID: FrameMismatch] = [:]
  var activelyResizedWindowID: WindowID?
  /// Active workspace per monitor at the last layout, to give every switch its direction.
  var proxyActiveWorkspaces: [MonitorID: WorkspaceID] = [:]
  var proxyWorkspaceOrders: [MonitorID: [WorkspaceID]] = [:]
  /// The window released by a proxied drop, until its drop layout is applied.
  var proxyDroppedWindowID: WindowID?
  /// The gesture ended in a drop on the overlay: what the native window does after it,
  /// such as macOS filling the screen on a release in the menu bar, is no resize to learn.
  var mouseGestureDroppedOnOverlay = false
  /// The held window moved or resized, so a button-up ends the gesture even before
  /// its release event lands.
  var mouseGestureChangedWindowFrame = false
  /// The drop the overlay is previewing during a drag; applied for real on release.
  var proxyPreviewTarget: MouseDropTarget?
  /// Scrolls the strip under a dragged window held at a side edge, on the overlay only.
  var dragEdgeScroll: DragEdgeScroll?
  /// The edge scroll offset the overlay last drew, while it draws one.
  var presentedEdgeScrollOffset: Double?
  var mouseGestureInitialFrame: Rect?
  var mouseGestureScrollAnchor: WorkspaceScrollAnchor?
  var mouseGestureGeneration: UInt64 = 0
  var mouseGestureSettlement: MouseGestureSettlement?
  var mouseGesturePreempted = false
  var floatingWindowFrames: [WindowID: Rect] = [:]
  var handedOffKeyedNativeFullscreenWindowID: WindowID?
  // A fullscreen Space keeps hidden windows; these closed while no daemon ran.
  var windowsClosedWhileStopped: Set<WindowID> = []
  /// Floating windows Defi moved to another display as they opened, until the move lands.
  var displayMovedFloatingWindowIDs: Set<WindowID> = []
  /// The shown scratchpad while it has the focus, so it is raised once each time it comes forward.
  var shownScratchpadWindowIDs: Set<WindowID> = []
  var scrollPan: ScrollPan?
  var lastCommandDurationMS = 0.0
  var latestCommandInputTimestamp: TimeInterval = 0
  var commandGeneration: UInt64 = 0
  var deferredMouseFocusIntent: DeferredMouseFocusIntent?
  var consumedMouseFocusIntentTimestamp: TimeInterval = 0
  var suppressNativeFocusUntil: TimeInterval = 0
  /// Windows a rule opened without focus, by discovery uptime, until their app's first focus.
  var unfocusedOpenings: [WindowID: TimeInterval] = [:]
  /// Windows found by the first sync already existed; rules' `open_focused` applies only after it.
  var hasSynchronizedDesktop = false
  /// Until then, while macOS slides the desktop away from a window entering full screen, its windows stay put.
  var nativeFullscreenEntrySlideDeadline: TimeInterval = 0
  var ignoredRedundantNativeFocusCount = 0
  var pendingWindowRemovalFocusGuard: WindowRemovalFocusGuard?
  var preservedWindowRemovalFocusCount = 0
  var pendingAnimatedFocus: PendingAnimatedFocus? { focus.pendingAnimatedFocus }
  var submittedCommandFocus: PendingAnimatedFocus? { focus.submittedCommandFocus }
  var pendingWorkspaceFocus: PendingWorkspaceFocus? { focus.pendingWorkspaceFocus }
  var submittedWorkspaceFocusGeneration: UInt64? { focus.submittedWorkspaceFocusGeneration }
  var submittedWorkspaceFocusRequestID: NativeFocusRequestID?
  var submittedWorkspaceFocusRequestTimestamp: TimeInterval?
  var submittedWorkspaceFocusRecoveryGeneration: UInt64?
  var nextWorkspaceFocusRecoveryGeneration: UInt64 = 0
  var displacedPointerFocusRecovery: DisplacedPointerFocusRecovery? {
    focus.displacedPointerFocusRecovery
  }
  var lastPointerWindowID: WindowID? { focus.lastPointerWindowID }
  var pendingPointerFocus: PendingPointerFocus? { focus.pendingPointerFocus }
  var submittedPointerFocusRequestID: NativeFocusRequestID?
  var submittedPointerFocusTimestamp: TimeInterval?
  var submittedPointerFocusRecoveryRequestID: NativeFocusRequestID?
  var submittedPointerFocusRecoveryTimestamp: TimeInterval?
  var submittedPointerFocusRecoveryGeneration: UInt64?
  var nextPointerFocusRecoveryGeneration: UInt64 = 0
  var submittedCommandFocusRequestID: NativeFocusRequestID?
  var submittedCommandFocusRequestTimestamp: TimeInterval?
  var submittedCommandFocusRecoveryGeneration: UInt64?
  var nextCommandFocusRecoveryGeneration: UInt64 = 0
  var lastRawPointerWindowID: WindowID?
  var pointerFocusObservedCount = 0
  var pointerFocusAppliedCount = 0
  var pointerFocusIgnoredCount = 0
  var frameNotificationsSuspended = false
  var displayConfigurationEventCount = 0
  var pendingDisplaySyncDeadlines: [TimeInterval] = []
  var followUpTickSignature: String?
  var followUpBackoffSteps = 0
  var followUpUnchangedSince: TimeInterval = 0

  init(
    options: DaemonOptions,
    menuBar: MenuBarState,
    instanceLockURL: URL = DaemonLockPath.defaultURL,
    topologyStore: WorkspaceTopologyStore = WorkspaceTopologyStore(),
    workspaceStatePublisher: @escaping @Sendable (Data) -> Void = postWorkspaceStateNotification,
    desktopSnapshotOverviewUpdater: @escaping @NavigationActor @Sendable (Daemon) -> Void = {
      $0.updateOverviewIfOpen()
    }
  ) throws {
    self.menuBar = menuBar
    self.workspaceStatePublisher = workspaceStatePublisher
    self.desktopSnapshotOverviewUpdater = desktopSnapshotOverviewUpdater
    instanceLock = try DaemonInstanceLock(url: instanceLockURL)
    configURL = options.configURL ?? Config.defaultURL
    config = try Config.load(from: configURL)
    server = try UnixSocketServer(url: options.socketURL)
    self.topologyStore = topologyStore
    // An unavailable session identity must never match a previous process's state.
    topologySessionID = WorkspaceTopologyStore.currentSessionID()
      ?? "unavailable:\(UUID().uuidString)"
    let restoredTopology: WorkspaceTopology?
    var topologyLoadError: (any Error)?
    do {
      restoredTopology = try topologyStore.load(sessionID: topologySessionID)
    } catch {
      restoredTopology = nil
      topologyLoadError = error
    }
    state = RuntimeState(config: config, topology: restoredTopology)
    lastPersistedTopology = restoredTopology
    floatingWindowFrames = restoredTopology?.floatingWindowFrames ?? [:]
    handedOffKeyedNativeFullscreenWindowID = restoredTopology?.keyedNativeFullscreenWindowID
    windowsClosedWhileStopped = platform.closedWindowIDs(among: Set(state.windows.keys))
    platform.restoreNativeFullscreenWindows(Dictionary(uniqueKeysWithValues:
      state.nativeFullscreenWindowIDs.subtracting(windowsClosedWhileStopped).compactMap { id in state.windows[id]?.processID.map { (id, $0) } }))
    if let topologyLoadError {
      log("workspace topology restore failed; starting without it: \(topologyLoadError)")
    }
    platform.setCommandDiagnosticHandler { [weak self, weak diagnostics] sample in
      diagnostics?.record(sample)
      if let reason = AutoMarkPolicy.reason(for: sample) {
        self?.autoMark(reason: reason)
      }
    }
    platform.setWindowProxyMotionStoppedHandler { [weak self] in
      self?.scheduleTick()
    }
    platform.setFrameWriteSettledHandler { [weak self] in
      self?.scheduleTick()
    }
    platform.setDiagnosticAnomalyHandler { [weak diagnostics] uptime, event in
      diagnostics?.recordAnomaly(uptime: uptime, event: event)
    }
    platform.setNativeFullscreenActivationHandler { [weak self] windowID in
      let inputTimestamp = ProcessInfo.processInfo.systemUptime
      NavigationActor.enqueue {
        guard let self, self.desktopSessionActive else { return }
        _ = self.handle("activate-window", inputTimestamp: inputTimestamp, placeholderWindowID: windowID)
      }
    }
    platform.setNativeFullscreenSelectionHandler { [weak self] windowID in
      NavigationActor.enqueue {
        guard let self, self.desktopSessionActive, !self.overviewState.isOpen,
          self.state.nativeFullscreenWindowIDs.contains(windowID) else { return }
        self.focusClickedWindow(windowID)
        // As after a keyboard selection, the placeholder takes the keyboard so Return opens it.
        if let monitorID = self.state.monitorID(containing: windowID),
          self.state.selectedWindowID(on: monitorID) == windowID
        {
          _ = self.platform.focus(windowID)
        }
        // No native focus event follows to redraw the placeholder as selected.
        self.scheduleTick()
      }
    }
  }

  func start() {
    installSignalHandlers()
    updateMenuBarAvailability()
    startConfigWatcher()
    installIPCSource()
    DispatchQueue.main.async { [self] in
      accessibilityPermissionMonitor.start { [weak self] in
        NavigationActor.enqueue { self?.startWindowManagement() }
      }
    }
    if !windowManagementStarted {
      log("Accessibility permission pending. Grant Defi access in System Settings.")
    }
    log("running; socket=\(server.url.path)")
  }

  private func startWindowManagement() {
    guard !windowManagementStarted, !shouldShutdown else { return }
    windowManagementStarted = true
    DispatchQueue.main.async { [menuBar] in menuBar.refreshAccessibilityPermission() }
    // After the Accessibility grant, so the two system prompts never stack.
    Task.detached(priority: .utility) { requestDefiScreenRecordingIfNeeded() }
    platform.enqueuePresentation { [weak self] platform in
      platform.presentStartObserving(
        { [weak self] in
          guard let self, desktopSessionActive else { return }
          observedPlatformEventCount += 1
          needsDesktopSync = true
          scheduleTick()
        },
        desktopSessionHandler: { [weak self] active in
          self?.handleDesktopSessionActivity(active)
        },
        displayConfigurationHandler: { [weak self] in
          guard self?.desktopSessionActive == true else { return }
          self?.scheduleDisplayReconciliation()
        },
        mouseGestureStartedHandler: { [weak self] clickedWindowID in
          guard self?.desktopSessionActive == true else { return }
          self?.beginMouseGesture()
          if let clickedWindowID { self?.focusClickedWindow(clickedWindowID) }
        },
        mouseGestureHandler: { [weak self] in
          guard self?.desktopSessionActive == true else { return }
          self?.needsDesktopSync = true
        },
        mouseReleaseHandler: { [weak self] in
          guard self?.desktopSessionActive == true else { return }
          self?.dropPreviewedWindowOnRelease()
        },
        activatedWindowHandler: { [weak self] windowID, activatedAt in
          guard self?.desktopSessionActive == true else { return }
          self?.focusActivatedWindow(windowID, activatedAt: activatedAt)
        }
      )
    }

    DispatchQueue.main.async { [self] in
      displayArrangement.suspendWhileSystemSettingsIsActive { [weak self] in
        NavigationActor.enqueue {
          guard self?.desktopSessionActive == true else { return }
          self?.scheduleDisplayReconciliation()
        }
      }
    }

    installHotKeys()

    synchronizeDesktop(
      forceFullWindowRefresh: true,
      forceWindowListRefresh: true,
      forceApplicationInventoryRefresh: true
    )
    replaceTimer(frequencyHz: 2)
    log("Accessibility permission granted; window management started")
  }

  func handleDesktopSessionActivity(_ active: Bool) {
    guard desktopSessionActive != active else { return }
    if active { invalidateDisplayArrangement() }
    displayPointerRouter.setActive(active)
    desktopSessionActive = active
    if !active { handleCheatsheetInput(.dismiss); closeRecentWindows(); cancelScrollPan() }
    desktopSessionGeneration &+= 1
    guard active else {
      cancelPendingCommandFrameRead()
      pointerHitTestTask?.cancel()
      pointerHitTestTask = nil
      pointerResumeTask?.cancel()
      pointerResumeTask = nil
      commandGeneration &+= 1
      mouseGestureGeneration &+= 1
      pendingHotKeyCommands.removeAll(keepingCapacity: true)
      focus.interrupt()
      invalidateSubmittedCommandFocus()
      invalidateSubmittedWorkspaceFocus()
      cancelSubmittedPointerFocus()
      rearmPointerFocusTransition()
      finishMouseGestureTracking()
      frameNotificationsSuspended = false
    pendingDisplaySyncDeadlines.removeAll(keepingCapacity: true)
    supersededDesktopSnapshotRequest = nil
    targetMismatchObservationState = WidthMismatchObservationState()
    lastTiledSizeMismatches.removeAll()
    needsDesktopSync = false
      followUpTickSignature = nil
      followUpBackoffSteps = 0
      platform.invalidateStateForDesktopSessionChange()
      replaceTimer(frequencyHz: 2)
      log("desktop session inactive")
      return
    }

    // Wake may arrive before AX services are ready. Do not reuse references
    // obtained while the desktop was unavailable.
    platform.invalidateStateForDesktopSessionChange()
    replaceTimer(frequencyHz: 2)
    needsDesktopSync = true
    synchronizeDesktop(
      forceFullWindowRefresh: true,
      forceWindowListRefresh: true,
      forceApplicationInventoryRefresh: true
    )
    scheduleTick()
    log("desktop session active; refreshing desktop")
  }

  func tick() {
    guard windowManagementStarted, desktopSessionActive, !shouldShutdown, !restorationInFlight else { return }
    processPendingHotKeys()
    finishPendingAnimatedFocusIfReady()
    finishPendingWorkspaceFocusIfReady()
    finishPendingPointerFocusIfReady()
    if let deadline = pendingDisplaySyncDeadlines.first,
      ProcessInfo.processInfo.systemUptime >= deadline
    {
      pendingDisplaySyncDeadlines.removeFirst()
      needsDesktopSync = true
    }
    let now = ProcessInfo.processInfo.systemUptime
    if platform.requestDueFrameCommitVerification(now: now) {
      needsDesktopSync = true
    }
    if let mouseGestureSettlement,
      now >= mouseGestureSettlement.nextCheckAt
    {
      platform.requestFrameRefresh(for: mouseGestureSettlement.windowID)
      needsDesktopSync = true
    }
    let liveBorderGesture = platform.isLeftMouseButtonDown
    // The overlay stretches the ribbon until release, which learns the width. A snapshot
    // meanwhile waited on the WindowServer, busy with the live resize, while holding the
    // connection the overlay commits through: the stretch froze for half a second.
    if liveBorderGesture, platform.windowProxyStretching, mouseGestureInitialFrame != nil {
      setTimerFrequency(min(activeDisplayRefreshRate, 120))
      return
    }
    let mouseGestureSyncPending =
      needsDesktopSync
      && (liveBorderGesture || activelyResizedWindowID != nil)
    let nativeFocusSyncPending = platform.hasPendingNativeFocusEvent
    let liveInput = platform.userInputTracker.snapshot
    let pendingCommandFocusTimestamp = [
      pendingAnimatedFocus?.focusInputTimestamp,
      submittedCommandFocus?.focusInputTimestamp,
      pendingWorkspaceFocus?.focusInputTimestamp,
      submittedCommandFocusRequestTimestamp,
      submittedWorkspaceFocusRequestTimestamp,
    ].compactMap { $0 }.max()
    let latestFocusIntentTimestamp = max(
      liveInput.latestFocusIntent?.timestamp ?? 0,
      platform.userInputTracker.pendingApplicationActivation(
        frontmostProcessID: platform.frontmostProcessID
      )?.timestamp ?? 0
    )
    let nativeFocusHasNewerHumanIntent = nativeFocusInterruptsMotion(
      pendingCommandFocusTimestamp: pendingCommandFocusTimestamp,
      latestCommandInputTimestamp: latestCommandInputTimestamp,
      latestCapturedCommandTimestamp: liveInput.latestCapturedCommandTimestamp,
      latestFocusIntentTimestamp: latestFocusIntentTimestamp
    )
    if liveBorderGesture {
      setTimerFrequency(min(activeDisplayRefreshRate, 120))
      advanceDragEdgeScroll()
    }
    if !liveBorderGesture {
      // Defi's own moves under the overlay would bounce back as notifications mid-motion.
      if frameNotificationsSuspended && !platform.windowProxiesMoving {
        platform.enqueuePresentation { $0.presentSetFrameNotificationsEnabled(true) }
        frameNotificationsSuspended = false
        needsDesktopSync = true
      }
      let followUpPending =
        needsDesktopSync
        || mouseGestureSettlement != nil
        || !pendingDisplaySyncDeadlines.isEmpty
        || pendingAnimatedFocus != nil
        || pendingWorkspaceFocus != nil
        || pendingPointerFocus != nil
        || platform.hasPendingFocusWrite
        || platform.hasPendingFrameWrites
        || platform.hasPendingFrameDebt
        || platform.hasPendingTransientOwnerResolution
      // A single stuck slow-app write must not pin the timer at 60 Hz:
      // decay while the pending set is unchanged, reset on any movement.
      if followUpPending {
        let focusPending = pendingAnimatedFocus != nil || pendingWorkspaceFocus != nil
          || pendingPointerFocus != nil || platform.hasPendingFocusWrite
        let signature =
          "\(needsDesktopSync)|\(mouseGestureSettlement != nil)|\(pendingDisplaySyncDeadlines.count)|\(pendingAnimatedFocus != nil)|\(pendingWorkspaceFocus != nil)|\(pendingPointerFocus != nil)|\(platform.hasPendingFocusWrite)|\(platform.hasPendingFrameWrites)|\(platform.hasPendingFrameDebt)|\(platform.hasPendingTransientOwnerResolution)|\(observedPlatformEventCount)|\(platform.successfulPositionWriteCount)"
        if signature == followUpTickSignature {
          followUpBackoffSteps = min(followUpBackoffSteps + 1, 2)
        } else {
          followUpTickSignature = signature
          followUpBackoffSteps = 0
          followUpUnchangedSince = now
        }
        setTimerFrequency(followUpTimerFrequency(
          backoffSteps: followUpBackoffSteps,
          unchangedDuration: now - followUpUnchangedSince,
          focusPending: focusPending
        ))
      } else {
        followUpTickSignature = nil
        followUpBackoffSteps = 0
        scheduleIdleTick()
      }
    }
    let userInputIdleDuration =
      now - platform.userInputTracker.latestEventTimestamp
    let desktopRefreshInterval = reliableObservationRefreshInterval(
      reliableObservation: platform.hasReliableDesktopObservation
    )
    let windowListRefreshInterval = platform.recommendedGlobalWindowListRefreshInterval
    let applicationInventoryInterval =
      platform.recommendedApplicationInventoryRefreshInterval
    let periodicWindowRefreshDue = observationWatchdogRefreshIsReady(
      due: now >= nextPeriodicWindowRefreshAt,
      interval: desktopRefreshInterval,
      userInputIdleDuration: userInputIdleDuration
    )
    let windowListRequest = windowDiscoveryRefreshRequest(
      now: now, globalDeadline: nextWindowListRefreshAt, interval: windowListRefreshInterval,
      retryDeadline: platform.nextWindowDiscoveryRetryAt,
      userInputIdleDuration: userInputIdleDuration,
      dueProcessIDs: platform.dueWindowDiscoveryRetryProcessIDs(now: now)
    )
    let windowListRefreshDue = windowListRequest.due
    let targetedWindowRetryRefresh = windowListRequest.targeted
    let globalWindowListRefreshDue = windowListRequest.global
    let applicationInventoryRefreshDue = observationWatchdogRefreshIsReady(
      due: now >= nextApplicationInventoryRefreshAt,
      interval: applicationInventoryInterval,
      userInputIdleDuration: userInputIdleDuration
    )
    let commandQuietPeriodElapsed =
      now - latestCommandInputTimestamp >= 0.3
    // AX reads and WindowServer queries mid-motion cost the overlay frames: they wait
    // until it stops, except while the pointer drives a gesture or the user focused
    // another window (a click, the Dock, Command-Tab).
    platform.snapshotsInterruptMotion = mouseGestureSyncPending || liveBorderGesture
      || (nativeFocusSyncPending && nativeFocusHasNewerHumanIntent)
    if !platform.windowProxiesMoving || platform.snapshotsInterruptMotion,
      desktopSynchronizationIsReady(
      mouseGestureSyncPending: mouseGestureSyncPending,
      needsDesktopSync: needsDesktopSync,
      periodicSyncDue:
        periodicWindowRefreshDue
        || windowListRefreshDue
        || applicationInventoryRefreshDue,
      commandQuietPeriodElapsed: commandQuietPeriodElapsed,
      nativeFocusSyncPending: nativeFocusSyncPending,
      frameDebtPending: platform.hasPendingFrameDebt,
      lifecycleEventPending: platform.hasPendingWindowTopologyEvent
    ) {
      let forcesWindowInventory =
        !nativeFocusSyncPending
        && (globalWindowListRefreshDue || applicationInventoryRefreshDue)
      let forceWindowListRefresh =
        !nativeFocusSyncPending
        && globalWindowListRefreshDue
      let forceApplicationInventoryRefresh =
        !nativeFocusSyncPending
        && applicationInventoryRefreshDue
      let forcesFullWindowRefresh =
        !nativeFocusSyncPending
        && (forcesWindowInventory
          || (periodicWindowRefreshDue
            && !platform.hasReliableWindowTopologyObservation
            && platform.processIDsWithoutReliableTopologyCoverage().isEmpty))
      needsDesktopSync = false
      synchronizeDesktop(
        forceFullWindowRefresh: forcesFullWindowRefresh,
        forceWindowListRefresh: forceWindowListRefresh,
        forceApplicationInventoryRefresh: forceApplicationInventoryRefresh,
        targetedWindowRetryRefresh: targetedWindowRetryRefresh,
        consumePeriodicWindowRefresh: periodicWindowRefreshDue
      )
    }
    if liveBorderGesture {
      platform.enqueuePresentation { $0.presentRefreshWindowBorders() }
    }
  }
}

/// A native focus notification interrupts a running ribbon motion only when human focus
/// intent (a click, Command-Tab, the Dock) is newer than the latest Defi command, so the
/// echo of Defi's own focus write waits for the motion to land.
func nativeFocusInterruptsMotion(
  pendingCommandFocusTimestamp: TimeInterval?,
  latestCommandInputTimestamp: TimeInterval,
  latestCapturedCommandTimestamp: TimeInterval,
  latestFocusIntentTimestamp: TimeInterval
) -> Bool {
  let commandTimestamp = [
    pendingCommandFocusTimestamp,
    latestCommandInputTimestamp > 0 ? latestCommandInputTimestamp : nil,
    latestCapturedCommandTimestamp > 0 ? latestCapturedCommandTimestamp : nil,
  ].compactMap { $0 }.max()
  return commandTimestamp.map { latestFocusIntentTimestamp > $0 } ?? true
}
