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

  /// The pinned windows a strip window reaches under, and those windows.
  let pinnedOverStrip: (pinned: Set<WindowID>, beneath: Set<WindowID>)
}

struct AwaitedReturn {
  let processID: pid_t
  let activatedAt: TimeInterval
  let deadline: TimeInterval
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

struct ParkedGeometry: Equatable {
  let viewport: Rect
  let settings: LayoutSettings
}

@NavigationActor
final class Daemon {
  let instanceLock: DaemonInstanceLock
  let configURL: URL
  var config: Config
  let platform: MacOSPlatform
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
  var suppressInitialPermissionPrompts = false
  /// Defers tiling open desktop windows until first-launch onboarding finishes.
  var deferringWindowManagementForOnboarding = false
  var accessibilityGrantedWhileOnboarding = false
  var onboardingVisible = false
  let server: UnixSocketServer
  let topologyStore: WorkspaceTopologyStore
  nonisolated let topologySessionID: String
  let diagnostics: DiagnosticRecorder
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
  var startHotKeys: @NavigationActor (HotKeyManager) throws -> Void = { try $0.start() }
  var hotKeyRetrySleep: @NavigationActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  var hotKeyRetryTask: Task<Void, Never>?
  var overviewState = OverviewPresentationState()
  @MainActor var lastPublishedOverviewState: OverviewPresentationState?
  @MainActor var overviewController: OverviewController?
  var cheatsheetState = CheatsheetState()
  @MainActor var cheatsheetController: CheatsheetController?
  var cheatsheetHoldTask: Task<Void, Never>?
  var recentWindows = RecentWindowsSwitcher()
  var recentWindowsVisible = false
  var recentWindowsShowTask: Task<Void, Never>?
  @MainActor var recentWindowsController: RecentWindowsController?
  @MainActor var workspaceNameController: WorkspaceNameController?
  @MainActor var fullscreenSwipeHUDController: FullscreenSwipeHUDController?
  var lastActiveWorkspaces: [MonitorID: WorkspaceID] = [:]
  nonisolated let hotKeyGeneration = Mutex<UInt64>(0)
  var overviewEditedMonitorIDs: Set<MonitorID> = []
  /// Windows whose slot was resized out of sight: they take its size where they are parked, since the
  /// switch that shows them only moves them.
  var resizedParkedWindowIDs: Set<WindowID> = []
  /// What the parked windows were last sized for.
  var parkedGeometry: [MonitorID: ParkedGeometry] = [:]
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
  var lastWorkspacePublishOverviewOpen: Bool?
  let workspaceStateEncoder = JSONEncoder()
  var lastMenuBarUpdate: (monitors: [MenuMonitor], config: MenuBarConfig)?
  var timer: DispatchSourceTimer?
  var timerFrequencyHz = 2.0
  /// When the tick a waiting desktop sync counts on is due; that tick clears it.
  var followUpWakeAt: TimeInterval?
  var tickScheduled = false
  var ipcSource: DispatchSourceRead?
  var nextPeriodicWindowRefreshAt: TimeInterval = 0
  var nextWindowListRefreshAt: TimeInterval = 0
  var nextApplicationInventoryRefreshAt: TimeInterval = 0
  var watchdogRest = ObservationWatchdogRest()
  var activeMonitorID: MonitorID?
  /// The active display left: the keyboard may still be in a window parked with its workspace.
  var checksKeyboardAfterDisplayLoss = false
  var latestMonitors: [MonitorSnapshot] = []
  var layoutPlansByMonitor: [MonitorID: MonitorLayoutPlan] = [:]
  /// The tab each tabbed column showed at the last layout: a change is a tab switch, whatever caused it.
  var laidOutShownTabs: Set<WindowID> = []
  var shouldShutdown = false
  /// A restart: the next daemon takes the windows where they are, so they are not restored.
  var handsOffWindows = false
  var restorationInFlight = false
  var shutdownTask: Task<Void, Never>?
  var signalSources: [DispatchSourceSignal] = []
  var configWatcher: ConfigFileWatcher?
  var configReloadTask: Task<Void, Never>?
  var configGeneration: UInt64 = 0
  /// Why the last reload failed, while Defi keeps the previous configuration.
  var configError: String?
  /// Keys of the config file that Defi does not read, as dotted paths.
  var configUnknownKeys: [String] = []
  /// Whether the last `idle` event said Defi was idle, so each change is sent once.
  var publishedIdle: Bool?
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
  var scheduledWidthRetry: WidthRetry?
  var activeWidthRetry: ActiveWidthRetry?
  var widthRetryTask: Task<Void, Never>?
  var widthRetryCount: UInt64 = 0
  /// Windows to ask again now that they have opened, with the width each refused meanwhile.
  var openingWidthQuestions: [WindowID: Double] = [:]
  var openingWidthTask: Task<Void, Never>?
  /// Refused windows still opening, each to be asked again at the end of that period.
  var openingWidthWaits = 0
  var lastWidthCommand: (command: Command, at: TimeInterval)?
  /// Active workspace per monitor at the last layout, to give every switch its direction.
  var proxyActiveWorkspaces: [MonitorID: WorkspaceID] = [:]
  var proxyWorkspaceOrders: [MonitorID: [WorkspaceID]] = [:]
  /// The window released by a proxied drop, or zoomed by macOS, until its layout is applied:
  /// the overlay moves it from its native frame, not from its ribbon place.
  var proxyDroppedWindowID: WindowID?
  /// Windows a command sent to another workspace of their display, until its layout is applied.
  var proxySentWindows: [WindowID: Double] = [:]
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
  var carriedDragReadAt: TimeInterval = 0
  /// The edge scroll offset the overlay last drew, while it draws one.
  var presentedEdgeScrollOffset: Double?
  var mouseGestureInitialFrame: Rect?
  /// The press taken from an app because the modifier was held; the window moves once `moving`.
  var modDrag: ModDrag?
  var mouseGestureScrollAnchor: WorkspaceScrollAnchor?
  var mouseGestureGeneration: UInt64 = 0
  var mouseGestureSettlement: MouseGestureSettlement?
  var mouseGesturePreempted = false
  var titleBarZoom: TitleBarZoom?
  var floatingWindowFrames: [WindowID: Rect] = [:]
  var handedOffKeyedNativeFullscreenWindowID: WindowID?
  // A fullscreen Space keeps hidden windows; these closed while no daemon ran.
  var windowsClosedWhileStopped: Set<WindowID> = []
  /// Floating windows Defi moved to another display as they opened, until the move lands.
  var displayMovedFloatingWindowIDs: Set<WindowID> = []
  /// The shown scratchpad while it has the focus, so it is raised once each time it comes forward.
  var shownScratchpadWindowIDs: Set<WindowID> = []
  /// The strip windows under a pinned one when the pinned ones were last raised, and the selection then.
  /// The focus of a resized window that a newer layout replaced before it was written.
  var supersededResizeFocus: (windowID: WindowID, inputTimestamp: TimeInterval)?
  var raisedPins: (beneath: Set<WindowID>, selected: WindowID?) = ([], nil)
  var scrollPan: ScrollPan?
  var lastCommandDurationMS = 0.0
  var latestCommandInputTimestamp: TimeInterval = 0
  var commandGeneration: UInt64 = 0
  var deferredMouseFocusIntent: DeferredMouseFocusIntent?
  var consumedMouseFocusIntentTimestamp: TimeInterval = 0
  var suppressNativeFocusUntil: TimeInterval = 0
  /// Windows a rule opened without focus, by discovery uptime, until their app's first focus.
  var unfocusedOpenings: [WindowID: TimeInterval] = [:]
  /// The opened window Defi last gave the keyboard: until its app comes to the front, that app's next windows
  /// follow it, and take the keyboard from a request still on its way to this one.
  var openingFocus: (windowID: WindowID, processID: pid_t?, at: TimeInterval, inputTimestamp: TimeInterval)?
  /// The app a Dock click brought back, until macOS shows its window.
  var awaitedReturn: AwaitedReturn?
  /// Windows found by the first sync already existed; rules' `open_focused` applies only after it.
  var hasSynchronizedDesktop = false
  /// Until then, while macOS slides the desktop away from a window entering full screen, its windows stay put.
  var nativeFullscreenEntrySlideDeadline: TimeInterval = 0
  var ignoredRedundantNativeFocusCount = 0
  var pendingWindowRemovalFocusGuard: WindowRemovalFocusGuard?
  var preservedWindowRemovalFocusCount = 0
  var lastPointerWindowID: WindowID? { focus.lastPointerWindowID }
  var submittedCommandFocusSlot = SubmittedFocusSlot()
  var latestCommandFocus = CommandFocus(at: 0, processID: nil)
  var submittedWorkspaceFocusSlot = SubmittedFocusSlot()
  var submittedPointerFocusRecoverySlot = SubmittedFocusSlot()
  var submittedPointerFocusRequestID: NativeFocusRequestID?
  var submittedPointerFocusTimestamp: TimeInterval?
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
    platform: MacOSPlatform = MacOSPlatform(),
    instanceLockURL: URL = DaemonLockPath.defaultURL,
    topologyStore: WorkspaceTopologyStore = WorkspaceTopologyStore(),
    diagnosticsDirectoryURL: URL = DiagnosticRecorder.defaultDirectoryURL,
    workspaceStatePublisher: @escaping @Sendable (Data) -> Void = postWorkspaceStateNotification,
    desktopSnapshotOverviewUpdater: @escaping @NavigationActor @Sendable (Daemon) -> Void = {
      $0.updateOverviewIfOpen()
    }
  ) throws {
    self.menuBar = menuBar
    self.platform = platform
    self.workspaceStatePublisher = workspaceStatePublisher
    self.desktopSnapshotOverviewUpdater = desktopSnapshotOverviewUpdater
    instanceLock = try DaemonInstanceLock(url: instanceLockURL)
    configURL = options.configURL ?? Config.defaultURL
    let migrationNotice = Self.migrateConfiguration(at: configURL)
    config = try Config.load(from: configURL)
    server = try UnixSocketServer(url: options.socketURL)
    self.topologyStore = topologyStore
    diagnostics = DiagnosticRecorder(directoryURL: diagnosticsDirectoryURL)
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
    activeMonitorID = restoredTopology?.activeMonitorID
    floatingWindowFrames = restoredTopology?.floatingWindowFrames ?? [:]
    handedOffKeyedNativeFullscreenWindowID = restoredTopology?.keyedNativeFullscreenWindowID
    windowsClosedWhileStopped = platform.closedWindowIDs(among: Set(state.windows.keys))
    platform.restoreNativeFullscreenWindows(Dictionary(uniqueKeysWithValues:
      state.nativeFullscreenWindowIDs.subtracting(windowsClosedWhileStopped).compactMap { id in state.windows[id]?.processID.map { (id, $0) } }))
    platform.restoreHiddenWindows(Set(state.hiddenWindows.map(\.window.id)))
    platform.resumeWindows(state.windows.filter { !windowsClosedWhileStopped.contains($0.key) }.compactMapValues(\.processID))
    if let migrationNotice { log(migrationNotice) }
    if let topologyLoadError {
      log("workspace topology restore failed; starting without it: \(topologyLoadError)")
    }
    noteUnknownConfigKeys(Config.unknownKeys(at: configURL))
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
    platform.setParkedSizeHandler { [weak self] windowID, size in
      self?.acceptParkedSize(size, for: windowID)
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

  func start(deferWindowManagement: Bool = false) {
    suppressInitialPermissionPrompts = deferWindowManagement
    deferringWindowManagementForOnboarding = deferWindowManagement
    installSignalHandlers()
    updateMenuBarAvailability()
    startConfigWatcher()
    installIPCSource()
    DispatchQueue.main.async { [self] in
      accessibilityPermissionMonitor.start(prompt: !deferWindowManagement) { [weak self] in
        NavigationActor.enqueue { self?.handleAccessibilityGranted() }
      }
    }
    if !AccessibilityPermission.isTrusted() {
      log("\(AccessibilityPermission.displayName) permission pending. Grant Defi access in System Settings.")
    }
    log("running; socket=\(server.url.path)")
  }

  private func handleAccessibilityGranted() {
    if deferringWindowManagementForOnboarding {
      accessibilityGrantedWhileOnboarding = true
      DispatchQueue.main.async { [menuBar] in menuBar.refreshAccessibilityPermission() }
      return
    }
    startWindowManagement()
  }

  /// Called when first-launch onboarding closes so open windows glide into columns on screen.
  func finishOnboarding() {
    guard deferringWindowManagementForOnboarding else { return }
    deferringWindowManagementForOnboarding = false
    if accessibilityGrantedWhileOnboarding || AccessibilityPermission.isTrusted() {
      startWindowManagement()
    }
    suppressInitialPermissionPrompts = false
  }

  /// Suspends global shortcut registration while Onboarding is open (including when reopened
  /// from Settings) while keeping InputMonitor and multi-monitor pointer routing active.
  func setOnboardingVisible(_ visible: Bool) {
    onboardingVisible = visible
    guard windowManagementStarted, !shouldShutdown else { return }
    if visible {
      handleCheatsheetInput(.dismiss)
    }
    hotKeys?.setShortcutsSuspended(visible)
  }

  private func startWindowManagement() {
    guard !windowManagementStarted, !shouldShutdown else { return }
    windowManagementStarted = true
    // `status` answers with the last state read, still "denied" right after a grant.
    _ = platform.accessibilityStateForStatus
    DispatchQueue.main.async { [menuBar] in menuBar.refreshAccessibilityPermission() }
    // After the Accessibility grant, so the two system prompts never stack.
    // Onboarding explains and offers Screen Recording directly, so avoid an unsolicited prompt during it.
    if !suppressInitialPermissionPrompts {
      Task.detached(priority: .utility) { requestDefiScreenRecordingIfNeeded() }
    }
    let hideParkedEdges = config.layout.hideParkedEdges
    platform.enqueuePresentation { $0.presentParkingEdges(hideParkedEdges) }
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
        doubleClickHandler: { [weak self] windowID, pointer in
          guard self?.desktopSessionActive == true else { return }
          self?.beginTitleBarZoom(windowID, at: pointer)
        },
        mouseGestureHandler: { [weak self] in
          guard self?.desktopSessionActive == true else { return }
          self?.needsDesktopSync = true
        },
        mouseReleaseHandler: { [weak self] in
          guard self?.desktopSessionActive == true else { return }
          self?.dropPreviewedWindowOnRelease()
          self?.releaseTitleBarZoomHold()
        },
        activatedWindowHandler: { [weak self] windowID, activatedAt in
          guard self?.desktopSessionActive == true else { return }
          self?.focusActivatedWindow(windowID, activatedAt: activatedAt)
        },
        dockActivationHandler: { [weak self] processID, activatedAt in
          guard self?.desktopSessionActive == true else { return }
          self?.showReturningWorkspace(of: processID, activatedAt: activatedAt)
        }
      )
    }

    DispatchQueue.main.async { [self] in
      displayArrangement.suspendWhileDisplaysPaneIsActive { [weak self] in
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
    hotKeys?.forgetHeldModifiers()
    if !active { handleCheatsheetInput(.dismiss); closeRecentWindows(); cancelScrollPan() }
    desktopSessionGeneration &+= 1
    guard active else {
      hotKeyRetryTask?.cancel()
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
    cancelWidthRetry()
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
    if hotKeys == nil { installHotKeys() }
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

  private var hasPendingWork: Bool {
    mouseGestureSettlement != nil
      || !pendingDisplaySyncDeadlines.isEmpty
      || focus.pendingAnimatedFocus != nil
      || focus.pendingWorkspaceFocus != nil
      || pointerFocusPending
      || platform.hasPendingFocusWrite
      || platform.hasPendingFrameWrites
      || platform.hasDueTransientOwnerResolution
  }

  /// Something only a coming tick can finish.
  var hasPendingFollowUp: Bool { hasPendingWork || needsDesktopSync || platform.hasPendingFrameDebt }

  func tick() {
    guard windowManagementStarted, desktopSessionActive, !shouldShutdown, !restorationInFlight else { return }
    followUpWakeAt = nil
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
    restWatchdogs(now: now)
    if platform.requestDueFrameCommitVerification(now: now) {
      needsDesktopSync = true
    }
    if let mouseGestureSettlement,
      now >= mouseGestureSettlement.nextCheckAt
    {
      platform.requestFrameRefresh(for: mouseGestureSettlement.windowID)
      needsDesktopSync = true
    }
    let liveBorderGesture = platform.isLeftMouseButtonDown || modDrag != nil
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
    let pendingCommandFocusInputTimestamp = [
      focus.pendingAnimatedFocus?.focusInputTimestamp,
      focus.submittedCommandFocus?.focusInputTimestamp,
      focus.pendingWorkspaceFocus?.focusInputTimestamp,
      submittedCommandFocusSlot.timestamp,
      submittedWorkspaceFocusSlot.timestamp,
    ].compactMap { $0 }.max()
    let focusInput = platform.userInputTracker.snapshot
    let pendingActivation = platform.userInputTracker.pendingApplicationActivation(
      frontmostProcessID: platform.frontmostProcessID
    )
    let latestFocusIntentTimestamp = max(focusInput.latestFocusIntent?.timestamp ?? 0, pendingActivation?.timestamp ?? 0)
    let nativeFocusHasNewerHumanIntent =
      pendingCommandFocusInputTimestamp.map {
        latestFocusIntentTimestamp > $0
      } ?? true
    let focusEchoWait = !nativeFocusSyncPending ? nil : focusEchoWait(
      sinceCommandFocus: now - latestCommandFocus.at,
      newerHumanIntent: hasNewerFocusIntent(than: latestCommandFocus, input: focusInput, activation: pendingActivation))
    // A selection or a scroll bar held down moves no window: it keeps the follow-up rate.
    let windowGestureLive = liveBorderGesture
      && (dragEdgeScroll != nil || mouseGestureChangedWindowFrame || modDrag?.moving == true
        || platform.leftPressMovesWindow)
    if windowGestureLive {
      setTimerFrequency(min(activeDisplayRefreshRate, 120))
      advanceModDrag()
      advanceDragEdgeScroll()
    } else {
      // Defi's own moves under the overlay would bounce back as notifications mid-motion.
      if frameNotificationsSuspended && !platform.windowProxiesMoving {
        platform.enqueuePresentation { $0.presentSetFrameNotificationsEnabled(true) }
        frameNotificationsSuspended = false
        needsDesktopSync = true
      }
      let otherFollowUp = hasPendingWork
      let syncPending = needsDesktopSync || platform.hasPendingFrameDebt
      if let focusEchoWait, syncPending, !otherFollowUp, !liveBorderGesture, !platform.hasPendingFrameDebt,
        !platform.hasPendingWindowTopologyEvent
      {
        followUpTickSignature = nil
        followUpBackoffSteps = 0
        followUpWakeAt = now + focusEchoWait
        scheduleTimer(after: focusEchoWait)
      } else if syncPending, !otherFollowUp, !liveBorderGesture, !nativeFocusSyncPending,
        !platform.hasPendingWindowTopologyEvent,
        let wait = desktopSyncWait(
          moving: platform.windowProxiesMoving, frameDebtPending: platform.hasPendingFrameDebt,
          sinceLatestCommand: now - latestCommandInputTimestamp)
      {
        // The end of the motion says so itself: a timer would only find the sync still barred.
        followUpTickSignature = nil
        followUpBackoffSteps = 0
        followUpWakeAt = now + wait
        scheduleTimer(after: wait)
      } else if otherFollowUp || syncPending {
        // A single stuck slow-app write must not pin the timer at 60 Hz:
        // decay while the pending set is unchanged, reset on any movement.
        let focusPending = focus.pendingAnimatedFocus != nil || focus.pendingWorkspaceFocus != nil
          || pointerFocusPending || platform.hasPendingFocusWrite
        let signature =
          "\(needsDesktopSync)|\(mouseGestureSettlement != nil)|\(pendingDisplaySyncDeadlines.count)|\(focus.pendingAnimatedFocus != nil)|\(focus.pendingWorkspaceFocus != nil)|\(pointerFocusPending)|\(platform.hasPendingFocusWrite)|\(platform.hasPendingFrameWrites)|\(platform.hasPendingFrameDebt)|\(platform.hasDueTransientOwnerResolution)|\(observedPlatformEventCount)|\(platform.successfulPositionWriteCount)"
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
    // The overlay carries the window and previews its drop from the pointer alone, so a desktop
    // read per moved frame only costs frames; four a second still see a window closing meanwhile.
    // The same goes for a window Defi itself moves under the pointer.
    let followsModDrag = modDrag?.followedFrame != nil
    if liveBorderGesture,
      followsModDrag || modDrag == nil && dragEdgeScroll != nil && platform.windowProxyCarrying,
      !platform.hasPendingWindowTopologyEvent
    {
      guard now - carriedDragReadAt >= 0.25 else {
        if followsModDrag { platform.enqueuePresentation { $0.presentRefreshWindowBorders() } }
        return
      }
      carriedDragReadAt = now
    }
    let latestInputAt = platform.userInputTracker.latestEventTimestamp
    let desktopRefreshInterval = reliableObservationRefreshInterval(
      reliableObservation: platform.hasReliableDesktopObservation
    )
    let windowListRefreshInterval = platform.recommendedGlobalWindowListRefreshInterval
    let applicationInventoryInterval =
      platform.recommendedApplicationInventoryRefreshInterval
    let periodicWindowRefreshDue = now >= observationWatchdogReadyAt(
      deadline: nextPeriodicWindowRefreshAt, interval: desktopRefreshInterval, latestInputAt: latestInputAt
    )
    let windowListRequest = windowDiscoveryRefreshRequest(
      now: now, globalDeadline: nextWindowListRefreshAt, interval: windowListRefreshInterval,
      retryDeadline: platform.nextWindowDiscoveryRetryAt,
      latestInputAt: latestInputAt,
      // The read under way serves them, or leaves them due for the next tick.
      dueProcessIDs: desktopSnapshotInFlight ? [] : platform.dueWindowDiscoveryRetryProcessIDs(now: now)
    )
    let windowListRefreshDue = windowListRequest.due
    let targetedWindowRetryRefresh = windowListRequest.targeted
    let globalWindowListRefreshDue = windowListRequest.global
    let applicationInventoryRefreshDue = now >= observationWatchdogReadyAt(
      deadline: nextApplicationInventoryRefreshAt, interval: applicationInventoryInterval,
      latestInputAt: latestInputAt
    )
    let commandQuietPeriodElapsed =
      now - latestCommandInputTimestamp >= desktopSyncCommandQuietPeriod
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
      nativeFocusSyncPending: nativeFocusSyncPending && focusEchoWait == nil,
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
      // The snapshot's completion decides what follows it.
      if desktopSnapshotInFlight, !liveBorderGesture, !hasPendingFollowUp { scheduleIdleTick() }
    }
    if liveBorderGesture {
      platform.enqueuePresentation { $0.presentRefreshWindowBorders() }
    }
    publishIdleTransition()
  }
}
