import AppKit
import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import OSLog
import QuartzCore
import DefiMacOS

private let overviewOpeningLogger = Logger(subsystem: "com.qeude.defi", category: "OverviewOpening")
@MainActor
public final class OverviewController: NSObject {

  public typealias WindowHandler = @MainActor @Sendable (WindowID, String, MonitorID, WorkspaceID) -> Void
  public typealias WorkspaceHandler = @MainActor @Sendable (MonitorID, WorkspaceID) -> Void
  public typealias DropHandler = @MainActor @Sendable (WindowID, String, MonitorID, WorkspaceID, OverviewDropTarget) -> Void
  public typealias MonitorHandler = @MainActor @Sendable (MonitorID) -> Void
  public typealias OpenStateHandler = @MainActor @Sendable (Bool) -> Void
  public typealias ScrollCommitHandler = @MainActor @Sendable ([MonitorID: [WorkspaceID: Double]]) -> Void

  private let focusWindowHandler: WindowHandler
  private let focusWorkspaceHandler: WorkspaceHandler
  private let dropHandler: DropHandler
  private let layoutCommandHandler: @MainActor @Sendable (Command, WindowID, String, MonitorID, WorkspaceID, UInt64) -> Void
  private let quitAppHandler: @MainActor @Sendable (WindowID, String, UInt64) -> Void
  private let activateMonitorHandler: MonitorHandler
  private let presentationChanged: @MainActor @Sendable () -> Void
  private var idlePreparationRetry: Task<Void, Never>?
  var screenCaptureAccess = ScreenCaptureAccess.shared
  private let idlePreparationRequested: @MainActor @Sendable () -> Void
  /// The opening hides the real windows: they can be parked unseen.
  private let windowsCovered: @MainActor () -> Void
  private let openStateHandler: OpenStateHandler
  private let scrollCommitHandler: ScrollCommitHandler
  private var panels: [MonitorID: OverviewPanel] = [:]
  private var snapshot: OverviewSnapshot? { didSet { maximumOffsets.removeAll(keepingCapacity: true) } }
  private var layout = LayoutSettings() { didSet { maximumOffsets.removeAll(keepingCapacity: true) } }
  private var monitorLayouts: [MonitorID: LayoutSettings] = [:] {
    didSet { maximumOffsets.removeAll(keepingCapacity: true) }
  }
  private func layout(on monitorID: MonitorID) -> LayoutSettings {
    monitorLayouts[monitorID] ?? layout
  }
  // Each strip's end, read for every workspace on every free-pan scroll event.
  private var maximumOffsets: [WorkspaceID: Double?] = [:]
  private var borderStyle = OverviewStyle.standard.borderStyle
  private var viewports: [MonitorID: OverviewViewport] = [:]
  private var projections: [MonitorID: OverviewProjection] = [:]
  private var previewMonitorIDs: [WindowID: MonitorID] = [:]
  private var selectionsByWorkspace: [WorkspaceID: OverviewSelection] = [:]
  private var selection: OverviewSelection?
  private(set) var filterQuery = ""
  private var filterMatches: [OverviewSelection] = []
  private var filterMonitorID: MonitorID?
  private var previousApplicationPID: pid_t?
  nonisolated(unsafe) private var appActiveObserver: NSObjectProtocol?
  private var appMetadata: [OverviewAppMetadataKey: OverviewAppSearchMetadata] = [:]
  private var hasDeferredSelection = false
  private var selectionCommitPending = false
  private var selectionAlignmentFinished = false
  private var selectionNativeReady = false
  private let notificationCenter: NotificationCenter
  private let waitsForNativeSelectionCommit: Bool
  private let scheduleAfter: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void
  private var drag: OverviewDrag?
  /// A dropped card waits where it was let go until the daemon answers the drop.
  private var releasedDrag: OverviewDrag?
  private var edgeScroll: OverviewEdgeScroll?
  public private(set) var sessionGeneration: UInt64 = 0
  private var windowPreviewsEnabled = false
  private var surfaceWindowIDs = Set<WindowID>()
  private var zoomedWindowIDs = Set<WindowID>()
  public private(set) var surfaceTransitionCount = 0
  public private(set) var surfaceFallbackCount = 0
  public private(set) var previewClosingCount = 0
  private var openingEvents: [String] = []
  public var openingTransitionHistory: String { openingEvents.isEmpty ? "none" : openingEvents.joined(separator: "|") }
  /// The shared window capture cache, as shown by status.
  public var captureCacheDescription: String {
    let store = WindowCaptureStore.shared
    return "pictures:\(store.count),reduced:\(store.reducedCount),compressed:\(store.compressedCount)"
      + ",fullMiB:\(String(format: "%.1f", Double(store.fullByteCount) / 1_048_576))"
      + ",backgroundMiB:\(String(format: "%.1f", Double(store.backgroundByteCount) / 1_048_576))"
  }
  var surfacePresentedFrameCount: Int { panels.values.reduce(0) { $0 + $1.surfacePresentedFrameCount } }
  private var idlePreparationEnabled = true
  private var isUnderMemoryPressure = false
  private var previewTask: Task<Void, Never>?
  // Shared pictures shown this session; the cache owns the memory.
  private var previews: [WindowID: WindowPicture] = [:]
  // Small blurred title-band copies, kept across sessions until their picture changes.
  // Keyed by a non-owning identity: a released picture must not stay resident here.
  private var blurredPreviews: [WindowID: (source: ObjectIdentifier, image: CGImage?)] = [:]
  private var blurTask: Task<Void, Never>?
  // Bounded per session: a failing wallpaper capture is retried on later updates.
  private var desktopRequests = 0
  private static let desktopRequestLimit = 5
  nonisolated(unsafe) private var capturesObserver: NSObjectProtocol?
  private var previewRevealStartedAt: [WindowID: TimeInterval] = [:]
  nonisolated(unsafe) private var previewCacheExpiry: DispatchWorkItem?
  private var memoryPressureSource: DispatchSourceMemoryPressure?
  private var attemptedPreviewWindowIDs = Set<WindowID>()
  private var hasRequestedPreviewPermission = false
  private var alignSelectionOnNextUpdate = false
  private var animation = OverviewStyle.standard.animation
  private var animationsEnabled: Bool { animation.enabled }
  private var configuredZoom = OverviewStyle.standard.zoom
  /// A pinch's zoom, for this Overview session only.
  private var pinchedZoom: Double?
  private var overviewZoom: Double { pinchedZoom ?? configuredZoom }
  /// Where the fingers want the zoom; frames ease toward it so a 60 Hz gesture draws every refresh.
  private var pinchTarget: (monitorID: MonitorID, zoom: Double, anchor: NSPoint)?
  private var motionGenerations: [MonitorID: UInt64] = [:]
  private var motionCounter: UInt64 = 0
  /// `[overview].search_bar`; set before opening or updating.
  public var showsSearchBar = OverviewConfig().searchBar {
    didSet { for panel in panels.values { panel.view.showsSearchBar = showsSearchBar } }
  }
  /// `[overview].free_scroll`; set before opening or updating.
  public var freeScroll = OverviewConfig().freeScroll
  /// `[input].overview_gesture_focuses_hovered`; set before opening or updating.
  public var swipeFocusesHoveredWindow = InputConfig().overviewGestureFocusesHovered
  // Hovering another display makes it active, so the active monitor no longer names the focused window.
  private var openingFocusWindowID: WindowID?
  private var windowCornerRadius = OverviewStyle.standard.cornerRadius
  private var viewportAnimations: [MonitorID: OverviewViewportAnimation] = [:]
  private var projectionAnimations: [MonitorID: OverviewProjectionAnimation] = [:]
  private var lastRenderedRefresh: [MonitorID: TimeInterval] = [:]
  private var renderedIntervals = 0
  private var renderedIntervalSeconds: TimeInterval = 0
  private var maximumRenderedGap: TimeInterval = 0
  private var lateRenderedRefreshes = 0
  private var renderedFrames = 0
  private var renderedSeconds: TimeInterval = 0
  public var renderPerformance: String {
    let hz = renderedIntervalSeconds > 0 ? Double(renderedIntervals) / renderedIntervalSeconds : 0
    let drawMS = renderedFrames > 0 ? renderedSeconds * 1_000 / Double(renderedFrames) : 0
    return String(format: "%.1fHz/frames:%d/late:%d/maxGapMs:%.2f/meanFrameMs:%.2f",
      hz, renderedFrames, lateRenderedRefreshes, maximumRenderedGap * 1_000, drawMS)
  }
  /// Set by a test before opening: panels stay off screen, the application inactive, and `renderFrame` draws at this time.
  var offscreenClock: (() -> TimeInterval)?
  var mouseLocation = { NSEvent.mouseLocation }
  private var now: TimeInterval { offscreenClock?() ?? CACurrentMediaTime() }
  nonisolated(unsafe) private var viewportDisplayLinks: [MonitorID: CADisplayLink] = [:]
  private var pendingViewportFrames = Set<MonitorID>()
  private var displayLinkMonitorIDs: [ObjectIdentifier: MonitorID] = [:]
  private var previewFadeSettles: [MonitorID: DispatchWorkItem] = [:]

  public var scrollOffsets: [MonitorID: [WorkspaceID: Double]] { viewports.mapValues(\.horizontalOffsets) }
  private var nativeExitCanZoom = true
  private struct OverviewSwipeState {
    let opening: Bool
    var progress = 0.0
    /// The zoom follows the fingers; otherwise the release only decides.
    var interactive = false
    /// The window a committed closing swipe chooses, as a click would.
    var choice: OverviewSelection?
  }
  private var swipe: OverviewSwipeState?
  private var skipsOpeningUntil: CFTimeInterval = 0
  private var zoomBackSpring = OverviewSpring.zoom
  /// False for a zoom the fingers already moved, which must not pause before it goes on.
  private var zoomBackFromRest = true
  public private(set) var isOpen = false
  public private(set) var usesWorkspaceParking = false
  public var panelCount: Int { isOpen ? panels.count : 0 }
  public var retainedPanelCount: Int { panels.count }
  public private(set) var previewPermissionState: OverviewPreviewPermissionState = .disabled
  public var previewFailureCount: Int { WindowCaptureCache.shared.failureCount }
  private var openedAt: TimeInterval = 0
  // Milliseconds from open to the first and latest captured preview of the current session.
  public private(set) var firstPreviewMs: Double?
  public private(set) var lastPreviewMs: Double?
  public private(set) var receivedPreviewCount = 0
  public var previewCacheCount: Int { previews.count }
  public var captureCacheBytes: Int { WindowCaptureStore.shared.byteCount }
  public var inFlightPreviewCount: Int { WindowCaptureCache.shared.isCapturing ? 1 : 0 }

  public init(
    focusWindow: @escaping WindowHandler,
    focusWorkspace: @escaping WorkspaceHandler,
    drop: @escaping DropHandler,
    activateMonitor: @escaping MonitorHandler,
    openStateChanged: @escaping OpenStateHandler,
    presentationChanged: @escaping @MainActor @Sendable () -> Void = {},
    idlePreparationRequested: @escaping @MainActor @Sendable () -> Void = {},
    windowsCovered: @escaping @MainActor () -> Void = {},
    waitsForNativeSelectionCommit: Bool = false,
    scheduleAfter: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
    },
    notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
    layoutCommand: @escaping @MainActor @Sendable (Command, WindowID, String, MonitorID, WorkspaceID, UInt64) -> Void = { _, _, _, _, _, _ in },
    quitApp: @escaping @MainActor @Sendable (WindowID, String, UInt64) -> Void = { _, _, _ in },
    commitScrollOffsets: @escaping ScrollCommitHandler
  ) {
    focusWindowHandler = focusWindow
    focusWorkspaceHandler = focusWorkspace
    dropHandler = drop
    layoutCommandHandler = layoutCommand
    quitAppHandler = quitApp
    activateMonitorHandler = activateMonitor
    openStateHandler = openStateChanged
    self.presentationChanged = presentationChanged
    self.idlePreparationRequested = idlePreparationRequested
    self.windowsCovered = windowsCovered
    self.waitsForNativeSelectionCommit = waitsForNativeSelectionCommit
    self.scheduleAfter = scheduleAfter
    self.notificationCenter = notificationCenter
    scrollCommitHandler = commitScrollOffsets
    super.init()
    let pressure = DispatchSource.makeMemoryPressureSource(
      eventMask: [.normal, .warning, .critical], queue: .main
    )
    pressure.setEventHandler { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let events = self.memoryPressureSource?.data else { return }
        self.handleMemoryPressure(events)
      }
    }
    pressure.resume()
    memoryPressureSource = pressure
    for name in [
      NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.willSleepNotification,
    ] {
      notificationCenter.addObserver(self, selector: #selector(closeForSystemTransition(_:)), name: name, object: nil)
    }
    capturesObserver = NotificationCenter.default.addObserver(
      forName: .windowCapturesArrived, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.capturesArrived() }
    }
    appActiveObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.focusFilterPanel() }
    }
  }

  func handleMemoryPressure(_ events: DispatchSource.MemoryPressureEvent) {
    if events.contains(.critical) || events.contains(.warning) {
      isUnderMemoryPressure = true
      WindowCaptureStore.shared.applyMemoryPressure(events)
      if events.contains(.critical) { blurredPreviews.removeAll() }
      // An open Overview must not keep pictures the cache just released.
      if isOpen, let snapshot {
        previews = sharedPreviews(for: snapshot)
        updatePanels(scheduleCaptures: false)
      }
      idlePreparationEnabled = !events.contains(.critical)
      if !isOpen {
        releaseIdleOverviewResources()
        closePanelsImmediately()
      }
      overviewOpeningLogger.notice("memory-pressure critical=\(events.contains(.critical), privacy: .public) retainedBytes=\(WindowCaptureStore.shared.byteCount, privacy: .public)")
      presentationChanged()
    } else if events.contains(.normal), isUnderMemoryPressure {
      isUnderMemoryPressure = false
      WindowCaptureStore.shared.applyMemoryPressure(events)
      idlePreparationEnabled = true
      overviewOpeningLogger.notice("memory-pressure recovered; requesting idle preparation")
      idlePreparationRequested()
    }
  }

  // Not `isolated`: macOS 15's runtime aborts when an isolated deinit runs with a task-local bound.
  deinit {
    blurTask?.cancel()
    previewCacheExpiry?.cancel()
    memoryPressureSource?.cancel()
    for link in viewportDisplayLinks.values { link.invalidate() }
    notificationCenter.removeObserver(self)
    if let capturesObserver { NotificationCenter.default.removeObserver(capturesObserver) }
    if let appActiveObserver { NotificationCenter.default.removeObserver(appActiveObserver) }
  }

  public func toggle(
    snapshot: OverviewSnapshot,
    layout: LayoutSettings,
    monitorLayouts: [MonitorID: LayoutSettings]? = nil,
    borders: BordersConfig = OverviewStyle.standard.borders,
    animation: AnimationConfig = OverviewStyle.standard.animation,
    zoom: Double = OverviewStyle.standard.zoom,
    windowCornerRadius: Double = OverviewStyle.standard.cornerRadius,
    windowPreviewsEnabled: Bool = OverviewStyle.standard.previewsEnabled
  ) {
    if isOpen {
      close()
    } else {
      // Ask before presenting: the overview panel would cover the system prompt.
      // A refusal is remembered for the session; the overview then opens with cards.
      if windowPreviewsEnabled, overviewShouldRequestCapturePermission(
        screenCaptureAccessGranted: screenCaptureAccess.isGranted(),
        hasRequestedPermission: hasRequestedPreviewPermission
      ) {
        hasRequestedPreviewPermission = true
        CGRequestScreenCaptureAccess()
        return
      }
      open(snapshot: snapshot, layout: layout, monitorLayouts: monitorLayouts, borders: borders,
        animation: animation, zoom: zoom,
        windowCornerRadius: windowCornerRadius, windowPreviewsEnabled: windowPreviewsEnabled)
    }
  }

  public func prepare(
    windowPreviewsEnabled: Bool,
    snapshot: OverviewSnapshot? = nil,
    layout: LayoutSettings = LayoutSettings(),
    zoom: Double = OverviewStyle.standard.zoom,
    animation: AnimationConfig = OverviewStyle.standard.animation
  ) {
    defer { presentationChanged() }
    // A closing zoom still owns its texture; idle refresh must wait for its handoff.
    guard !isOpen, idlePreparationEnabled else { return }
    if panels.values.contains(where: \.hasSurfaceScene) {
      if idlePreparationRetry == nil {
        idlePreparationRetry = Task { [weak self] in
          do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
          guard let self else { return }
          idlePreparationRetry = nil
          if !isOpen { idlePreparationRequested() }
        }
      }
      return
    }
    idlePreparationRetry?.cancel(); idlePreparationRetry = nil
    usesWorkspaceParking = overviewUsesWorkspaceParking(
      windowPreviewsEnabled: windowPreviewsEnabled, animationsEnabled: animation.enabled,
      screenCaptureAccessGranted: screenCaptureAccess.isGranted()
    )
    self.windowPreviewsEnabled = windowPreviewsEnabled
    let monitorIDs = Set(NSScreen.screens.compactMap { screen in
      (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
        .map { MonitorID(rawValue: $0.uint64Value) }
    })
    preparePanels(monitorIDs: monitorIDs)
    if let snapshot { for panel in panels.values { panel.view.prepareIcons(for: snapshot.windows.values) } }
    // Missing pictures only: the opening shows every window without a capture of its own.
    if !usesWorkspaceParking, !isUnderMemoryPressure, let snapshot {
      WindowCaptureCache.shared.refreshForOverview(
        windowPreviewsEnabled ? overviewCaptureRequests(snapshot: snapshot, shown: nil) : [],
        displays: monitorIDs.compactMap { CGDirectDisplayID(exactly: $0.rawValue) }, landing: false)
      showSharedDesktops(fadeDuration: 0)
    }
  }

  private func preparePanels(monitorIDs: Set<MonitorID>) {
    let canReusePanels = Set(panels.keys) == monitorIDs
      && panels.allSatisfy { monitorID, panel in
        screenForMonitor(monitorID)?.frame == panel.window.frame
          && panel.usesCapturedDesktop == !usesWorkspaceParking
      }
    guard !canReusePanels else { return }
    closePanelsImmediately()
    for monitorID in monitorIDs {
      guard let screen = screenForMonitor(monitorID) else { continue }
      let panel = OverviewPanel(
        monitorID: monitorID, screen: screen,
        usesCapturedDesktop: !usesWorkspaceParking, offscreen: offscreenClock != nil, delegate: self
      )
      panel.view.animatesSelection = animationsEnabled
      panel.view.showsSearchBar = showsSearchBar
      panel.openingTransitionChanged = { [weak self] event in
        self?.recordOpeningTransition(event, monitorID: monitorID)
      }
      panel.openingFinished = { [weak self] in
        guard let self, isOpen else { return }
        updatePanels(scheduleCaptures: false, only: monitorID)
      }
      panel.view.filterField.onAction = { [weak self] action in
        self?.handleKey(action)
      }
      panel.onKeyStateChanged = { [weak self] _ in
        self?.syncFilterInputFocusState()
      }
      panels[monitorID] = panel
    }
  }

  public func open(
    snapshot: OverviewSnapshot,
    layout: LayoutSettings,
    monitorLayouts: [MonitorID: LayoutSettings]? = nil,
    borders: BordersConfig = OverviewStyle.standard.borders,
    animation: AnimationConfig = OverviewStyle.standard.animation,
    zoom: Double = OverviewStyle.standard.zoom,
    windowCornerRadius: Double = OverviewStyle.standard.cornerRadius,
    windowPreviewsEnabled: Bool = OverviewStyle.standard.previewsEnabled
  ) {
    // The swipe that asked for it went back before it could open.
    guard CACurrentMediaTime() >= skipsOpeningUntil else {
      skipsOpeningUntil = 0
      return
    }
    idlePreparationRetry?.cancel(); idlePreparationRetry = nil
    sessionGeneration &+= 1
    filterQuery = ""
    filterMatches = []
    filterMonitorID = nil
    appMetadata = [:]
    for panel in panels.values { panel.view.clearFilter() }
    self.snapshot = snapshot
    self.layout = layout
    self.monitorLayouts = monitorLayouts ?? [:]
    borderStyle = WindowBorderStyle(config: borders,
      increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    previewCacheExpiry?.cancel()
    previewCacheExpiry = nil
    self.animation = animation
    configuredZoom = zoom
    pinchedZoom = nil
    pinchTarget = nil
    self.windowCornerRadius = windowCornerRadius
    self.windowPreviewsEnabled = windowPreviewsEnabled
    usesWorkspaceParking = overviewUsesWorkspaceParking(
      windowPreviewsEnabled: windowPreviewsEnabled, animationsEnabled: animation.enabled,
      screenCaptureAccessGranted: screenCaptureAccess.isGranted()
    )
    preparePanels(monitorIDs: Set(snapshot.monitors.map(\.id)))
    for panel in panels.values { panel.window.title = "Defi Overview" }
    previewTask?.cancel()
    previewTask = nil
    surfaceWindowIDs.removeAll()
    zoomedWindowIDs.removeAll()
    // Whatever the shared cache holds shows at once; fresher pictures cross-fade in.
    previews = sharedPreviews(for: snapshot)
    blurredPreviews = blurredPreviews.filter { snapshot.windows[$0.key] != nil }
    resetPreviewFadeAnimation()
    attemptedPreviewWindowIDs.removeAll(keepingCapacity: true)
    desktopRequests = 0
    previewPermissionState = windowPreviewsEnabled ? .notDetermined : .disabled
    selection = initialSelection(in: snapshot)
    openingFocusWindowID = selection?.windowID
    selectionsByWorkspace.removeAll(keepingCapacity: true)
    if let selection { selectionsByWorkspace[selection.location.workspaceID] = selection }
    hasDeferredSelection = false
    selectionCommitPending = false
    nativeExitCanZoom = true
    lastRenderedRefresh.removeAll(keepingCapacity: true)
    renderedIntervals = 0
    renderedIntervalSeconds = 0
    maximumRenderedGap = 0
    lateRenderedRefreshes = 0
    renderedFrames = 0
    renderedSeconds = 0
    viewports = Dictionary(uniqueKeysWithValues: snapshot.monitors.map { monitor in
      (monitor.id, OverviewViewport(horizontalOffsets: Dictionary(
        uniqueKeysWithValues: monitor.workspaces.map { ($0.id, $0.scrollOffset) }
      )))
    })
    isOpen = true
    openedAt = CACurrentMediaTime()
    firstPreviewMs = nil
    lastPreviewMs = nil
    receivedPreviewCount = 0
    showSharedDesktops(fadeDuration: 0)
    updatePanels(scheduleCaptures: false)
    deriveBlurs()
    openStateHandler(true)
    // Reduce Motion dissolves instead of zooming.
    let fadeDuration = !animationsEnabled ? 0
      : AccessibilityDisplayOptions.shared.reduceMotion
      ? OverviewPanel.wallpaperFadeDuration : overviewOpenFadeDuration
    var zooming: [MonitorID: OverviewPanel] = [:]
    let pictures = zoomPictures(for: snapshot)
    for (monitorID, panel) in panels {
      if animationsEnabled, !AccessibilityDisplayOptions.shared.reduceMotion,
        let projection = projections[monitorID],
        let monitor = snapshot.monitors.first(where: { $0.id == monitorID }),
        let screen = screenForMonitor(monitorID),
        let scene = OverviewSurfaceScene(projection: projection,
          workspaceID: monitor.activeWorkspace, screen: screen, pictures: pictures,
          windows: snapshot.windows, cornerRadius: windowCornerRadius,
          dim: borderStyle.inactiveDim, focusedWindowID: selection?.windowID,
          floatingWindowIDs: Set(snapshot.windows.values.filter(\.floating).map(\.id)), borderStyle: borderStyle,
          showsPictures: showsPictures)
      {
        let ids = Set(scene.nativeFrames.keys)
        // Zoomed with their own fresh picture: no recapture swaps it mid-zoom.
        let capturedIDs = scene.surfaceWindowIDs
        surfaceWindowIDs.formUnion(capturedIDs)
        attemptedPreviewWindowIDs.formUnion(capturedIDs)
        zoomedWindowIDs.formUnion(ids)
        if panel.presentSurfaceScene(scene, windowIDs: ids), swipe?.opening != true {
          panel.finishSurfaceOpening()
          CATransaction.flush()
          recordOpeningTransition("zoom(resumed)", monitorID: monitorID)
        } else {
          zooming[monitorID] = panel
        }
        surfaceTransitionCount += 1
      } else {
        surfaceFallbackCount += 1
        recordOpeningTransition("fallback(animation:\(animationsEnabled),parking:\(usesWorkspaceParking),reduceMotion:\(AccessibilityDisplayOptions.shared.reduceMotion),previews:\(previews.count))", monitorID: monitorID)
        panel.show(fadeDuration: fadeDuration)
      }
    }
    let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
    previousApplicationPID = frontmostPID.flatMap { $0 > 0 && $0 != getpid() ? $0 : nil }
    focusFilterPanel(activateApplication: true)
    // Cold pictures and panels upload before the zoom's clock starts, so it never plays unseen.
    let commitStart = CACurrentMediaTime()
    CATransaction.flush()
    let commitMs = Int((CACurrentMediaTime() - commitStart) * 1_000)
    if let swipe, swipe.opening, !zooming.isEmpty { self.swipe?.interactive = true }
    // The real windows leave only once the zoom covers them on every display.
    var uncovered = swipe?.opening == true ? [] : Set(zooming.keys)
    if uncovered.isEmpty { windowsCovered() }
    for (monitorID, panel) in zooming {
      recordOpeningTransition("zoom(commitMs:\(commitMs))", monitorID: monitorID)
      if let swipe, swipe.opening {
        panel.setSurfaceProgress(swipe.progress)
      } else {
        panel.openingPresented = { [weak self] in
          if uncovered.remove(monitorID) != nil, uncovered.isEmpty { self?.windowsCovered() }
        }
        panel.startSurfaceSceneWhenPresented()
      }
    }
    schedulePreviewsIfNeeded()
  }

  private func recordOpeningTransition(_ event: String, monitorID: MonitorID) {
    let elapsed = max(Int((CACurrentMediaTime() - openedAt) * 1_000), 0)
    let entry = "session:\(sessionGeneration),monitor:\(monitorID.rawValue),ms:\(elapsed),\(event)"
    openingEvents.append(entry)
    if openingEvents.count > 8 { openingEvents.removeFirst(openingEvents.count - 8) }
    overviewOpeningLogger.notice("\(entry, privacy: .public)")
    presentationChanged()
  }

  public func update(
    snapshot: OverviewSnapshot,
    layout: LayoutSettings,
    monitorLayouts: [MonitorID: LayoutSettings]? = nil,
    borders: BordersConfig = OverviewStyle.standard.borders,
    animation: AnimationConfig = OverviewStyle.standard.animation,
    zoom: Double = OverviewStyle.standard.zoom,
    windowCornerRadius: Double = OverviewStyle.standard.cornerRadius,
    windowPreviewsEnabled: Bool? = nil,
    droppedWindowID: WindowID? = nil
  ) {
    guard isOpen else { return }
    let previousSnapshot = self.snapshot
    let previousProjections = projections
    if let windowPreviewsEnabled,
      self.windowPreviewsEnabled != windowPreviewsEnabled
    {
      self.windowPreviewsEnabled = windowPreviewsEnabled
      previewTask?.cancel()
      previewTask = nil
      previews = sharedPreviews(for: snapshot)
      resetPreviewFadeAnimation()
      attemptedPreviewWindowIDs.removeAll(keepingCapacity: true)
      previewPermissionState = windowPreviewsEnabled ? .notDetermined : .disabled
    }
    self.snapshot = snapshot
    // A closed card hands its selection to a neighbor only once macOS destroyed its window.
    if case .window(let windowID, let monitorID, let workspaceID)? = selection, snapshot.windows[windowID] == nil,
      let before = previousSnapshot?.workspace(workspaceID, on: monitorID),
      let after = snapshot.workspace(workspaceID, on: monitorID),
      let neighbor = overviewNeighbor(ofClosed: windowID, in: before, remaining: after)
    {
      selection = .window(windowID: neighbor, monitorID: monitorID, workspaceID: workspaceID)
      hasDeferredSelection = true
      alignSelectionOnNextUpdate = true
    }
    refreshFilterMatches()
    selectionsByWorkspace = selectionsByWorkspace.filter { $0.value.isValid(in: snapshot) }
    previews = previews.filter { id, picture in
      snapshot.windows[id].map { $0.processID == picture.processID && $0.appID == picture.appID } == true
    }
    self.layout = layout
    self.monitorLayouts = monitorLayouts ?? [:]
    borderStyle = WindowBorderStyle(config: borders,
      increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    self.animation = animation
    configuredZoom = zoom
    self.windowCornerRadius = windowCornerRadius
    var movedSelectionPositions: (
      previous: OverviewTiledPosition,
      next: OverviewTiledPosition
    )?
    if drag == nil, !hasDeferredSelection || selection?.isValid(in: snapshot) != true {
      hasDeferredSelection = false
      let focusedSelection = initialSelection(in: snapshot)
      if focusedSelection != selection {
        selection = focusedSelection
        if let focusedSelection { selectionsByWorkspace[focusedSelection.location.workspaceID] = focusedSelection }
        alignSelectionOnNextUpdate = true
      } else if let windowID = selection?.windowID,
        let previousPosition = previousSnapshot?.tiledPosition(of: windowID),
        let nextPosition = snapshot.tiledPosition(of: windowID),
        previousPosition != nextPosition
      {
        alignSelectionOnNextUpdate = true
        movedSelectionPositions = (previousPosition, nextPosition)
      }
    } else if let drag,
      snapshot.windows[drag.windowID]?.appID != drag.appID
        || snapshot.location(of: drag.windowID)
          != OverviewLocation(
            monitorID: drag.sourceMonitorID,
            workspaceID: drag.sourceWorkspaceID
          )
    {
      self.drag = nil
      edgeScroll = nil
    }
    var viewportTargets: [MonitorID: OverviewViewport] = [:]
    if drag == nil, let windowID = selection?.windowID,
      let previousPosition = previousSnapshot?.tiledPosition(of: windowID),
      let nextPosition = snapshot.tiledPosition(of: windowID), previousPosition != nextPosition {
      movedSelectionPositions = (previousPosition, nextPosition)
      alignSelectionOnNextUpdate = true
    }
    for monitor in snapshot.monitors {
      let previousMonitor = previousSnapshot?.monitors.first { $0.id == monitor.id }
      if viewports[monitor.id] == nil {
        viewports[monitor.id] = OverviewViewport()
      }
      for workspace in monitor.workspaces
      where viewports[monitor.id]?.horizontalOffsets[workspace.id] == nil {
        viewports[monitor.id]?.horizontalOffsets[workspace.id] = workspace.scrollOffset
      }
      if let previousWorkspaceID = previousMonitor?.activeWorkspace,
        previousWorkspaceID != monitor.activeWorkspace,
        let previousIndex = monitor.workspaces.firstIndex(where: { $0.id == previousWorkspaceID }),
        let activeIndex = monitor.workspaces.firstIndex(where: { $0.id == monitor.activeWorkspace }),
        var viewport = viewports[monitor.id]
      {
        let rebase = Double(previousIndex - activeIndex)
        viewport.workspaceOffset += rebase
        viewports[monitor.id] = viewport
        if var animation = viewportAnimations[monitor.id],
          abs(animation.to.workspaceOffset + rebase) < 0.000_001 {
          // Matching activation changes the origin, not the visual timeline.
          animation.from.workspaceOffset += rebase
          animation.to.workspaceOffset += rebase
          viewportAnimations[monitor.id] = animation
          viewportTargets[monitor.id] = animation.to
        } else {
          cancelAnimations(on: monitor.id)
          viewport.workspaceOffset = 0
          viewportTargets[monitor.id] = viewport
        }
      }
      guard let previousMonitor else { continue }
      for workspace in monitor.workspaces {
        guard let previousWorkspace = previousMonitor.workspaces.first(where: { $0.id == workspace.id }),
          previousWorkspace.targetScrollOffset != workspace.targetScrollOffset
        else { continue }
        var target = viewportTargets[monitor.id] ?? viewports[monitor.id] ?? OverviewViewport()
        target.horizontalOffsets[workspace.id] = workspace.targetScrollOffset
        viewportTargets[monitor.id] = target
      }
    }
    if alignSelectionOnNextUpdate,
      let location = selection?.location,
      let monitor = snapshot.monitors.first(where: { $0.id == location.monitorID }),
      let workspace = monitor.workspaces.first(where: { $0.id == location.workspaceID })
    {
      let movedSelection = movedSelectionPositions?.next.monitorID == location.monitorID
      let sourceWorkspaceID = movedSelectionPositions?.previous.monitorID == location.monitorID
        ? movedSelectionPositions?.previous.workspaceID : nil
      let transition = overviewViewportTransitionAfterSelectionAlignment(
        current: viewports[location.monitorID] ?? OverviewViewport(),
        pendingTarget: viewportTargets[location.monitorID],
        animationTarget: viewportAnimations[location.monitorID]?.to,
        workspaceID: location.workspaceID,
        scrollOffset: workspace.targetScrollOffset,
        sourceWorkspaceID: sourceWorkspaceID,
        sourceMaximumHorizontalOffset: sourceWorkspaceID.flatMap { maximumHorizontalOffset(for: $0, on: monitor) },
        movedSelection: movedSelection
      )
      if movedSelection { cancelAnimations(on: location.monitorID) }
      viewports[location.monitorID] = transition.current
      viewportTargets[location.monitorID] = transition.target
      alignSelectionOnNextUpdate = false
    }
    let monitorIDs = Set(snapshot.monitors.map(\.id))
    guard Set(panels.keys) == monitorIDs,
      snapshot.monitors.allSatisfy({ screenForMonitor($0.id) != nil })
    else { close(); return }
    if let selection, !selection.isValid(in: snapshot) {
      self.selection = initialSelection(in: snapshot)
      drag = nil
    }
    // The daemon answered the drop: the card flies from where it was let go, landed or refused.
    let landed = releasedDrag?.windowID == droppedWindowID ? releasedDrag : nil
    if landed != nil { releasedDrag = nil }
    for (monitorID, viewport) in viewportTargets { animateViewport(on: monitorID, to: viewport) }
    for (monitorID, panel) in panels {
      guard var source = previousProjections[monitorID] else { continue }
      let next = projection(for: panel, snapshot: snapshot)
      var landing = false
      if let landed, landed.targetMonitorID == monitorID,
        let card = next.workspaces.lazy.flatMap(\.windows).first(where: { $0.windowID == landed.windowID })
      {
        let point = panel.localPoint(fromScreen: landed.screenPoint)
        source = source.placing(card, at: Rect(
          x: point.x - landed.cardSize.width / 2, y: point.y - landed.cardSize.height / 2,
          width: landed.cardSize.width, height: landed.cardSize.height))
        landing = true
      }
      let resizesOrReorders = landing || overviewProjectionResizesExistingCards(from: source, to: next)
        || overviewProjectionReordersExistingCards(from: source, to: next)
      if resizesOrReorders {
        // Size and position changes use one projection timeline.
        if let viewportAnimation = viewportAnimations.removeValue(forKey: monitorID) {
          viewports[monitorID] = viewportAnimation.to
        }
      }
      if resizesOrReorders || movedSelectionPositions?.next.monitorID == monitorID {
        animateProjection(on: monitorID, from: source)
      }
    }
    updatePanels()
  }

  public func close() {
    close(commitScrollOffsets: true)
  }

  /// Called after the final native layout has settled underneath the overview.
  public func selectionCommitCompleted(sessionGeneration generation: UInt64? = nil, nativeFramesReady: Bool = true) {
    guard generation == nil || generation == sessionGeneration,
      isOpen, selectionCommitPending else { return }
    selectionNativeReady = true
    nativeExitCanZoom = nativeExitCanZoom && nativeFramesReady
    // The daemon sends its snapshot first: cards it left in place have nothing to wait for.
    if nativeExitCanZoom, projectionAnimations.isEmpty, !selectionNeedsAlignment {
      selectionAlignmentFinished = true
    }
    finishSelectionCloseIfReady()
  }

  private func finishSelectionCloseIfReady() {
    guard selectionCommitPending, selectionNativeReady, selectionAlignmentFinished else { return }
    close(commitScrollOffsets: false)
  }

  private var zoomsBack: Bool {
    nativeExitCanZoom && animationsEnabled && !AccessibilityDisplayOptions.shared.reduceMotion
  }

  /// The windows can zoom back to the desktop they left: nothing scrolled or chose another place.
  private var canZoomBack: Bool {
    zoomsBack && pinchedZoom == nil
      && snapshot?.monitors.allSatisfy({ monitor in
        let viewport = viewports[monitor.id] ?? OverviewViewport()
        return viewport.workspaceOffset == 0 && viewport.pan == 0 && monitor.workspaces.allSatisfy {
          viewport.horizontalOffsets[$0.id, default: $0.scrollOffset] == $0.scrollOffset
        }
      }) == true
  }

  /// A trackpad swipe drives the opening or closing zoom while its fingers rest.
  public func handleSwipe(_ event: OverviewSwipeEvent) {
    switch event {
    case .scrolled(let dx, let dy):
      let mouse = mouseLocation()
      guard let panel = panels.values.first(where: { NSMouseInRect(mouse, $0.window.frame, false) }) else { return }
      let view = panel.view
      overviewView(view,
        scrolled: overviewScrollDelta(travelX: dx, travelY: dy, viewSize: view.projectionBounds.size,
          monitorSize: monitorSize(panel.monitorID), zoom: overviewZoom),
        hasPreciseScrollingDeltas: true,
        scrollsStrip: true,
        at: view.convert(panel.window.convertPoint(fromScreen: mouse), from: nil))
    case .magnified(let magnification):
      let mouse = mouseLocation()
      guard let panel = panels.values.first(where: { NSMouseInRect(mouse, $0.window.frame, false) }) else { return }
      pinch(panel.view, by: magnification, at: panel.view.convert(panel.window.convertPoint(fromScreen: mouse), from: nil))
    case .began(let opening):
      for monitorID in panels.keys { recordOpeningTransition("swipe(\(opening ? "open" : "close"))", monitorID: monitorID) }
      swipe = OverviewSwipeState(opening: opening)
      guard !opening, isOpen, !selectionCommitPending else { return }
      // On the focused window the swipe closes as usual; another selection waits for the fingers to lift.
      if swipeFocusesHoveredWindow, let selection, selection.windowID != openingFocusWindowID {
        swipe?.choice = selection
        return
      }
      guard zoomsBack, let snapshot else { return }
      let canZoomBack = self.canZoomBack
      let offsets = landingOffsets, pictures = zoomPictures(for: snapshot)
      let focus = overviewLandingFocus(chosen: nil, in: snapshot)
      let follows = panels.values.map { panel in
        (canZoomBack && panel.beginSurfaceClosing())
          || closingScene(for: panel, committing: offsets[panel.monitorID], pictures: pictures, focus: focus)
            .map(panel.beginPreviewClosing) == true
      }.allSatisfy { $0 }
      swipe?.interactive = follows
      if !follows { for panel in panels.values { panel.dropPreviewScene() } }
    case .changed(let progress):
      guard swipe != nil else { return }
      swipe?.progress = progress
      guard let swipe, swipe.interactive else { return }
      for panel in panels.values { panel.setSurfaceProgress(swipe.opening ? progress : 1 - progress) }
    case .ended(let commit, let velocity):
      guard let swipe else { return }
      self.swipe = nil
      for monitorID in panels.keys {
        recordOpeningTransition("swipe-end(progress:\(Int(swipe.progress * 100)),commit:\(commit),follows:\(swipe.interactive))", monitorID: monitorID)
      }
      // Layouts that arrived while the fingers held the zoom apply once it lets go.
      for panel in panels.values { panel.surfaceHeld = false }
      // The rest of the zoom springs on from the fingers' speed.
      let spring = OverviewSpring(velocity: !swipe.interactive ? 0 : commit ? velocity : -velocity,
        remaining: commit ? 1 - swipe.progress : swipe.progress, stiffness: OverviewSpring.releaseStiffness)
      let generation = sessionGeneration
      DispatchQueue.main.asyncAfter(deadline: .now() + spring.duration) { [weak self] in
        guard let self, isOpen, sessionGeneration == generation else { return }
        updatePanels(scheduleCaptures: false)
      }
      switch (swipe.opening, commit) {
      case (true, true):
        for panel in panels.values where swipe.interactive { panel.finishSurfaceOpening(spring: spring) }
      case (true, false):
        guard isOpen else {
          // The opening it asked for is still on its way.
          skipsOpeningUntil = CACurrentMediaTime() + 0.5
          return
        }
        close(spring: swipe.interactive ? spring : .zoom)
      case (false, true):
        if let choice = swipe.choice, let windowID = choice.windowID, snapshot?.windows[windowID] != nil {
          choose(choice, on: choice.location.monitorID)
        } else {
          close(spring: swipe.interactive ? spring : .zoom)
        }
      case (false, false):
        for panel in panels.values where swipe.interactive && isOpen { panel.restoreSurfaceScene(spring: spring) }
      }
    }
  }

  /// Where each strip rests after a close: the daemon keeps the focused column in view, and
  /// committing any other offset moved the windows once more after the zoom.
  private func restingOffsets(_ viewports: [MonitorID: OverviewViewport]) -> [MonitorID: [WorkspaceID: Double]] {
    var offsets = viewports.mapValues(\.horizontalOffsets)
    guard let snapshot else { return offsets }
    let windows = Array(snapshot.windows.values)
    for monitor in snapshot.monitors {
      guard let viewport = snapshot.monitorFrames[monitor.id] else { continue }
      for var workspace in monitor.workspaces {
        guard let offset = offsets[monitor.id]?[workspace.id] else { continue }
        (workspace.scrollOffset, workspace.targetScrollOffset) = (offset, offset)
        offsets[monitor.id]?[workspace.id] = focusedColumnScrollTarget(
          workspace: workspace, viewport: viewport, windows: windows, settings: layout(on: monitor.id)).offset
      }
    }
    return offsets
  }

  /// A scroll still under way lands where it was going, not between two columns.
  private var landingOffsets: [MonitorID: [WorkspaceID: Double]] {
    restingOffsets(viewports.merging(viewportAnimations.mapValues(\.to)) { _, landing in landing })
  }

  /// The zoom from the cards as they are now to the desktop, for an Overview that no longer shows
  /// its opening's. `committing`: the offsets the close scrolls the strips to.
  private func closingScene(for panel: OverviewPanel, committing offsets: [WorkspaceID: Double]?,
    pictures: [WindowID: WindowPicture], focus: WindowID?) -> OverviewPreviewClosingScene? {
    guard let snapshot, let monitor = snapshot.monitors.first(where: { $0.id == panel.monitorID }),
      var workspace = monitor.workspaces.first(where: { $0.id == monitor.activeWorkspace }),
      let viewport = snapshot.monitorFrames[monitor.id], let screen = screenForMonitor(monitor.id)
    else { return nil }
    let hiddenTabs = inactiveTabWindowIDs(workspace.columns)
    // A scroll committed by the close moves the windows only after it, and the zoom lands where they will be.
    let landingOffset = offsets?[workspace.id] ?? workspace.scrollOffset
    let movingWindowIDs = landingOffset == workspace.scrollOffset ? [] : Set(workspace.columns.flatMap(\.windows))
    workspace.scrollOffset = landingOffset
    let targets = computeLayout(workspace: workspace, viewport: viewport,
      windows: Array(snapshot.windows.values), settings: layout(on: monitor.id))
      .filter { !hiddenTabs.contains($0.windowID) }
      + workspace.floatingWindows.compactMap { id in
        (snapshot.floatingFrames[id] ?? snapshot.windows[id]?.frame).map { FrameAssignment(windowID: id, frame: $0) }
      }
    return OverviewPreviewClosingScene(
      // Cards a pan slid out of their strip still zoom back, from wherever they are.
      projection: projection(for: panel, snapshot: snapshot, landing: true),
      workspaceID: workspace.id, screen: screen, previews: pictures,
      wallpaper: panel.view.desktopImage, cornerRadius: windowCornerRadius, targets: targets,
      movingWindowIDs: movingWindowIDs, returnsParkedWindows: usesWorkspaceParking, windows: snapshot.windows,
      dim: borderStyle.inactiveDim, focusedWindowID: focus,
      floatingWindowIDs: Set(snapshot.windows.values.filter(\.floating).map(\.id)), borderStyle: borderStyle,
      showsPictures: showsPictures)
  }

  private func close(spring: OverviewSpring) {
    zoomBackSpring = spring
    zoomBackFromRest = false
    defer { zoomBackSpring = .zoom; zoomBackFromRest = true }
    close()
  }

  private func close(commitScrollOffsets: Bool) {
    guard isOpen else { return }
    // A swipe still on the trackpad no longer drives this Overview's zoom.
    let fromRest = zoomBackFromRest && swipe?.interactive != true
    swipe = nil
    let landingOffsets = self.landingOffsets
    let scrollingMonitorIDs = Set(viewportAnimations.keys)
    let closingPictures = snapshot.map(zoomPictures) ?? [:]
    isOpen = false
    // Before the app it gives the keyboard back to sets its own cursor.
    for panel in panels.values { panel.view.pointer = nil }
    let restorePID = selectionCommitPending ? nil : previousApplicationPID
    previousApplicationPID = nil
    resignAllFilterInputs(restoreApplicationPID: restorePID)
    hasDeferredSelection = false
    selectionCommitPending = false
    previewCacheExpiry?.cancel()
    let expiry = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.isOpen else { return }
        self.releaseIdleOverviewResources()
        self.previewCacheExpiry = nil
      }
    }
    previewCacheExpiry = expiry
    // Retain textures only through the closing handoff, zoom and fade, not for a minute afterward.
    DispatchQueue.main.asyncAfter(deadline: .now() + zoomBackSpring.duration + OverviewPanel.wallpaperFadeDuration + 0.1, execute: expiry)
    sessionGeneration &+= 1
    edgeScroll = nil
    drag = nil
    releasedDrag = nil
    alignSelectionOnNextUpdate = false
    previewTask?.cancel()
    previewTask = nil
    previews.removeAll(keepingCapacity: true)
    resetPreviewFadeAnimation()
    attemptedPreviewWindowIDs.removeAll(keepingCapacity: true)
    stopOverviewAnimations()
    if commitScrollOffsets {
      scrollCommitHandler(landingOffsets)
    }
    openStateHandler(false)
    let closingPanels = Array(panels.values)
    // Selection already commits focus/layout through the daemon. Whether this
    // close commits viewport offsets must not disable a safe visual handoff.
    // A committed scroll moves the windows even before its first frame shows.
    let canZoomBack = self.canZoomBack && scrollingMonitorIDs.isEmpty
    let landingFocus = overviewLandingFocus(chosen: commitScrollOffsets ? nil : selection, in: snapshot)
    for panel in closingPanels {
      let hadSurfaceScene = panel.hasSurfaceScene
      if canZoomBack && panel.hideSurfaceSceneIfUnchanged(
        focusedWindowID: landingFocus, fromRest: fromRest, spring: zoomBackSpring) {
        recordOpeningTransition("close(surface)", monitorID: panel.monitorID)
        continue
      }
      // Why the windows could not zoom back on their own pictures.
      var surfaceRefusal = zoomsBack ? "changed" : "off"
      if canZoomBack { surfaceRefusal = hadSurfaceScene ? "moved" : "none" }
      if zoomsBack, let scene = closingScene(for: panel, committing: commitScrollOffsets ? landingOffsets[panel.monitorID] : nil,
        pictures: closingPictures, focus: landingFocus)
      {
        panel.hidePreviewScene(scene, fromRest: fromRest && !scrollingMonitorIDs.contains(panel.monitorID),
          spring: zoomBackSpring)
        previewClosingCount += 1
        recordOpeningTransition("close(preview,surface:\(surfaceRefusal))", monitorID: panel.monitorID)
      } else {
        let monitor = snapshot?.monitors.first(where: { $0.id == panel.monitorID })
        let floating = monitor?.workspaces.first(where: { $0.id == monitor?.activeWorkspace })?.floatingWindows.isEmpty == false
        // Reduce Motion, or windows that are not where the zoom would land.
        if animationsEnabled { panel.fadeOut() } else { panel.hide() }
        recordOpeningTransition("close(\(animationsEnabled ? "dissolve" : "cut"),surface:\(surfaceRefusal),exit:\(nativeExitCanZoom),animation:\(animationsEnabled),floating:\(floating),reduceMotion:\(AccessibilityDisplayOptions.shared.reduceMotion))", monitorID: panel.monitorID)
      }
    }
  }

  public func handleKey(_ action: OverviewKeyAction) {
    guard isOpen else { return }
    guard !selectionCommitPending || action == .cancel || action == .escape else { return }
    switch action {
    case .cancel:
      close()
    case .escape:
      if filterQuery.isEmpty || selectionCommitPending { close() } else { setFilter("") }
    case .filter(let key):
      applyFilterKey(key)
    case .select:
      chooseSelection()
    case .left, .right, .up, .down, .firstColumn, .lastColumn, .workspaceUp, .workspaceDown, .workspace,
      .monitor:
      navigate(action)
    case .moveUp, .moveDown:
      moveSelectionVertically(action)
    case .moveToMonitor(let direction):
      moveSelectionToMonitor(direction)
    case .layout(let command):
      _ = applyLayoutCommand(command)
    case .quitApp:
      // Any card whose window can close can quit its app.
      guard let target = layoutCommandTarget(.closeWindow(nil)) else { return }
      quitAppHandler(target.windowID, target.appID, sessionGeneration)
    }
  }

  /// The window a layout command edits and where it lives, or nil when the selection cannot
  /// take it. Marks the selection deferred, so the caller applies the edit.
  public func layoutCommandTarget(_ command: Command)
    -> (windowID: WindowID, appID: String, monitorID: MonitorID, workspaceID: WorkspaceID)?
  {
    guard isOpen, !selectionCommitPending, let snapshot, let selection,
      let windowID = selection.windowID, let window = snapshot.windows[windowID],
      command == .closeWindow(nil) || (!snapshot.nativeFullscreenWindowIDs.contains(windowID)
        && window.transientOwnerID == nil && (!window.floating || command == .toggleFloating
          || command.editsFloatingFrame))
    else { return nil }
    hasDeferredSelection = true
    return (windowID, window.appID, selection.location.monitorID, selection.location.workspaceID)
  }

  @discardableResult
  public func applyLayoutCommand(_ command: Command) -> Bool {
    guard let target = layoutCommandTarget(command) else { return false }
    layoutCommandHandler(command, target.windowID, target.appID, target.monitorID,
      target.workspaceID, sessionGeneration)
    return true
  }

  @objc private func closeForSystemTransition(_ notification: Notification) {
    close()
  }

  private func chooseSelection() {
    guard !selectionCommitPending, let snapshot, let selection else { return }
    resignAllFilterInputs()
    selectionCommitPending = true
    hasDeferredSelection = false
    selectionAlignmentFinished = false
    selectionNativeReady = !waitsForNativeSelectionCommit
    alignSelectionOnNextUpdate = true
    guard focusSelection(selection, in: snapshot) else {
      selectionCommitPending = false
      close(commitScrollOffsets: true)
      return
    }
    previousApplicationPID = nil
    // macOS slides to the chosen window's Space on its own; the Overview must not ride the
    // slide. It fades out and stays open until the daemon commits the focus.
    if selectionIsOnAnotherSpace(selection, in: snapshot) {
      nativeExitCanZoom = false
      for panel in panels.values { panel.fadeOut() }
    }
    closeAfterSelectionAlignment()
  }

  private func selectionIsOnAnotherSpace(_ selection: OverviewSelection, in snapshot: OverviewSnapshot) -> Bool {
    // Defi lays out one desktop Space; only native full-screen windows live on others.
    guard !snapshot.nativeFullscreenWindowIDs.isEmpty else { return false }
    let windowIDs: [WindowID]
    switch selection {
    case .window(let windowID, _, _):
      windowIDs = [windowID]
    case .workspace(let monitorID, let workspaceID):
      let workspace = snapshot.monitors.first { $0.id == monitorID }?
        .workspaces.first { $0.id == workspaceID }
      windowIDs = (workspace?.columns.flatMap(\.windows) ?? []) + (workspace?.floatingWindows ?? [])
    }
    let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [NSDictionary] ?? []
    // Windows on another Space are missing from the on-screen list.
    let onScreen = Set(infos.compactMap {
      ($0[kCGWindowNumber as String] as? NSNumber).map { WindowID(rawValue: $0.uint64Value) }
    })
    return !windowIDs.isEmpty && windowIDs.allSatisfy { !onScreen.contains($0) }
  }

  private func focusSelection(_ selection: OverviewSelection, in snapshot: OverviewSnapshot) -> Bool {
    switch selection {
    case .window(let windowID, let monitorID, let workspaceID):
      guard let window = snapshot.windows[windowID] else { return false }
      focusWindowHandler(windowID, window.appID, monitorID, workspaceID)
    case .workspace(let monitorID, let workspaceID):
      focusWorkspaceHandler(monitorID, workspaceID)
    }
    return true
  }

  private func closeAfterSelectionAlignment() {
    // A card already in place has nothing to align: closing waits for its native focus only.
    guard animationsEnabled, !AccessibilityDisplayOptions.shared.reduceMotion, selectionNeedsAlignment else {
      selectionAlignmentFinished = true
      finishSelectionCloseIfReady()
      return
    }
    let generation = sessionGeneration
    scheduleAfter(overviewViewportStop(animation)) { [weak self] in
      guard let self, isOpen, sessionGeneration == generation else { return }
      selectionAlignmentFinished = true
      finishSelectionCloseIfReady()
    }
  }

  private var selectionNeedsAlignment: Bool {
    guard viewportAnimations.isEmpty, let location = selection?.location,
      let monitor = snapshot?.monitors.first(where: { $0.id == location.monitorID }),
      monitor.activeWorkspace == location.workspaceID,
      let workspace = monitor.workspaces.first(where: { $0.id == location.workspaceID }),
      let viewport = viewports[location.monitorID]
    else { return true }
    return viewport.workspaceOffset != 0 || viewport.pan != 0
      || viewport.horizontalOffsets[workspace.id, default: workspace.scrollOffset] != workspace.targetScrollOffset
  }

  private func applyFilterKey(_ key: OverviewFilterKey) {
    var query = filterQuery
    switch key {
    case .text(let text):
      // A leading space separates nothing.
      guard !query.isEmpty || !text.allSatisfy(\.isWhitespace) else { return }
      query += text
    case .set(let text):
      query = text.allSatisfy(\.isWhitespace) ? "" : text
    case .deleteBackward:
      guard !query.isEmpty else { return }
      query.removeLast()
    case .deleteWord:
      guard !query.isEmpty else { return }
      while query.last?.isWhitespace == true { query.removeLast() }
      while let last = query.last, !last.isWhitespace { query.removeLast() }
    case .next, .previous:
      cycleFilterMatch(forward: key == .next)
      return
    }
    setFilter(query)
  }

  private func setFilter(_ query: String) {
    guard let snapshot, query != filterQuery else { return }
    if filterQuery.isEmpty {
      filterMonitorID = selection?.location.monitorID ?? snapshot.activeMonitorID ?? snapshot.monitors.first?.id
    }
    filterQuery = query
    refreshFilterMatches()
    if !query.isEmpty, let first = filterMatches.first,
      !filterMatches.contains(where: { $0.windowID == selection?.windowID }) {
      moveSelection(to: first, in: snapshot)
    } else {
      updatePanels()
    }
    if let monitorID = filterMonitorID, let view = panels[monitorID]?.view {
      let announcement = switch (query.isEmpty, filterMatches.count) {
      case (true, _): String(localized: "Filter cleared")
      case (false, 0): String(localized: "No matches")
      case (false, 1): String(localized: "1 match")
      case (false, let count): String(localized: "\(count) matches")
      }
      NSAccessibility.post(element: view, notification: .announcementRequested, userInfo: [
        .announcement: announcement,
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
    }
  }

  private func cycleFilterMatch(forward: Bool) {
    guard let snapshot, !filterMatches.isEmpty else { return }
    let current = filterMatches.firstIndex { $0.windowID == selection?.windowID }
    let index = current.map { ($0 + (forward ? 1 : -1) + filterMatches.count) % filterMatches.count }
      ?? (forward ? 0 : filterMatches.count - 1)
    guard filterMatches[index] != selection else { return }
    moveSelection(to: filterMatches[index], in: snapshot)
  }

  private func refreshFilterMatches() {
    guard let snapshot, !filterQuery.isEmpty else {
      filterMatches = []
      return
    }
    var scored: [(selection: OverviewSelection, score: Int, order: Int)] = []
    for (order, candidate) in filterCandidates(in: snapshot).enumerated() {
      guard let window = candidate.selection.windowID.flatMap({ snapshot.windows[$0] }) else { continue }
      let metadata = appSearchMetadata(of: window)
      let document = OverviewFilterDocument(
        title: window.title,
        appNames: metadata.names,
        appID: window.appID,
        keywords: metadata.keywords,
        workspaceName: candidate.workspaceName
      )
      if let score = overviewFilterScore(query: filterQuery, document: document) {
        scored.append((candidate.selection, score, order))
      }
    }
    scored.sort { lhs, rhs in
      lhs.score != rhs.score ? lhs.score > rhs.score : lhs.order < rhs.order
    }
    filterMatches = scored.map(\.selection)
  }

  /// Every card in reading order: the active monitor first, then workspaces top to bottom,
  /// columns left to right, and floating windows last.
  private func filterCandidates(in snapshot: OverviewSnapshot) -> [(selection: OverviewSelection, workspaceName: String?)] {
    let monitors = snapshot.monitors.filter { $0.id == snapshot.activeMonitorID }
      + snapshot.monitors.filter { $0.id != snapshot.activeMonitorID }
    return monitors.flatMap { monitor in
      monitor.workspaces.flatMap { workspace in
        (workspace.columns.flatMap(\.windows) + workspace.floatingWindows).map {
          (
            OverviewSelection.window(windowID: $0, monitorID: monitor.id, workspaceID: workspace.id),
            workspace.name
          )
        }
      }
    }
  }

  private func appSearchMetadata(of window: Window) -> OverviewAppSearchMetadata {
    let key = OverviewAppMetadataKey(processID: window.processID, appID: window.appID)
    if let cached = appMetadata[key] { return cached }
    let resolved = OverviewAppSearchMetadata.resolve(processID: window.processID, appID: window.appID)
    appMetadata[key] = resolved
    return resolved
  }

  private func filterPresentation(snapshot: OverviewSnapshot) -> OverviewFilterPresentation {
    guard !filterQuery.isEmpty else { return OverviewFilterPresentation() }
    let matched = Set(filterMatches.compactMap(\.windowID))
    return OverviewFilterPresentation(
      query: filterQuery,
      matchCount: filterMatches.count,
      dimmedWindowIDs: Set(snapshot.windows.keys).subtracting(matched)
    )
  }

  private func navigate(_ action: OverviewKeyAction) {
    guard !selectionCommitPending, let snapshot,
      let target = navigationTarget(
        from: selection ?? initialSelection(in: snapshot),
        action: action,
        snapshot: snapshot
      ), target != selection
    else { return }
    moveSelection(to: target, in: snapshot)
  }

  private func moveSelection(to target: OverviewSelection, in snapshot: OverviewSnapshot) {
    if selection?.location.monitorID != target.location.monitorID {
      activateMonitorHandler(target.location.monitorID)
    }
    selection = target
    selectionsByWorkspace[target.location.workspaceID] = target
    hasDeferredSelection = true
    guard let monitor = snapshot.monitors.first(where: { $0.id == target.location.monitorID }),
      let activeIndex = monitor.workspaces.firstIndex(where: { $0.id == monitor.activeWorkspace }),
      let targetIndex = monitor.workspaces.firstIndex(where: { $0.id == target.location.workspaceID })
    else { return }
    var viewport = viewportAnimations[monitor.id]?.to ?? viewports[monitor.id] ?? OverviewViewport()
    viewport.workspaceOffset = Double(targetIndex - activeIndex)
    viewport.pan = 0
    if let windowID = target.windowID, let frame = snapshot.monitorFrames[monitor.id] {
      var workspace = monitor.workspaces[targetIndex]
      if let column = workspace.columns.firstIndex(where: { $0.windows.contains(windowID) }) {
        workspace.focusedColumn = column
        viewport.horizontalOffsets[workspace.id] = focusedColumnLeftScrollOffset(
          workspace: workspace, viewport: frame, windows: Array(snapshot.windows.values),
          settings: layout(on: monitor.id))
      }
    }
    animateViewport(on: monitor.id, to: viewport)
    updatePanels()
  }

  private func moveSelectionVertically(_ action: OverviewKeyAction) {
    guard let snapshot, case let (window, monitor, workspace)? = movableSelection(in: snapshot),
      let workspaceIndex = monitor.workspaces.firstIndex(where: { $0.id == workspace.id })
    else { return }
    let windowID = window.id
    let delta = action == .moveUp ? -1 : 1
    let columnIndex = workspace.columns.firstIndex(where: { $0.windows.contains(windowID) })
    if let columnIndex,
      let windowIndex = workspace.columns[columnIndex].windows.firstIndex(of: windowID),
      workspace.columns[columnIndex].windows.indices.contains(windowIndex + delta)
    {
      commitOverviewDrop(windowID: windowID, appID: window.appID, sourceMonitorID: monitor.id,
        sourceWorkspaceID: workspace.id,
        target: .stack(monitorID: monitor.id, workspaceID: workspace.id,
          columnIndex: columnIndex, windowIndex: delta < 0 ? windowIndex - 1 : windowIndex + 2))
      return
    }
    guard monitor.workspaces.indices.contains(workspaceIndex + delta) else { return }
    let targetWorkspace = monitor.workspaces[workspaceIndex + delta]
    transferSelection(window, from: (monitor.id, workspace), to: monitor.id,
      workspace: targetWorkspace, columnIndex: min(columnIndex ?? 0, targetWorkspace.columns.count),
      snapshot: snapshot)
  }

  private func moveSelectionToMonitor(_ direction: Direction) {
    guard let snapshot, case let (window, monitor, workspace)? = movableSelection(in: snapshot),
      let targetMonitorID = spatialMonitor(from: monitor.id, toward: direction, frames: snapshot.routingFrames),
      let targetMonitor = snapshot.monitors.first(where: { $0.id == targetMonitorID }),
      let targetWorkspace = displayedWorkspace(on: targetMonitor)
    else { return }
    transferSelection(window, from: (monitor.id, workspace), to: targetMonitorID,
      workspace: targetWorkspace,
      columnIndex: targetWorkspace.columns.isEmpty ? 0 : targetWorkspace.focusedColumn + 1,
      snapshot: snapshot)
  }

  private func movableSelection(in snapshot: OverviewSnapshot) -> (Window, Monitor, Workspace)? {
    guard !selectionCommitPending,
      case .window(let windowID, let monitorID, let workspaceID) = selection,
      let window = snapshot.windows[windowID],
      window.transientOwnerID == nil,
      !snapshot.nativeFullscreenWindowIDs.contains(windowID),
      let monitor = snapshot.monitors.first(where: { $0.id == monitorID }),
      let workspace = monitor.workspaces.first(where: { $0.id == workspaceID })
    else { return nil }
    return (window, monitor, workspace)
  }

  /// Tiled windows open a new column; floating ones keep their place relative to the monitor.
  private func transferSelection(
    _ window: Window,
    from source: (monitorID: MonitorID, workspace: Workspace),
    to monitorID: MonitorID,
    workspace targetWorkspace: Workspace,
    columnIndex: Int,
    snapshot: OverviewSnapshot
  ) {
    let target: OverviewDropTarget
    let windowID = window.id
    if source.workspace.columns.contains(where: { $0.windows.contains(windowID) }) {
      target = .newColumn(monitorID: monitorID, workspaceID: targetWorkspace.id, columnIndex: columnIndex)
    } else {
      guard source.workspace.floatingWindows.contains(windowID),
        let monitorFrame = snapshot.monitorFrames[source.monitorID],
        let frame = snapshot.floatingFrames[windowID],
        monitorFrame.width > 0,
        monitorFrame.height > 0
      else { return }
      target = .floating(
        monitorID: monitorID,
        workspaceID: targetWorkspace.id,
        relativeFrame: Rect(
          x: (frame.x - monitorFrame.x) / monitorFrame.width,
          y: (frame.y - monitorFrame.y) / monitorFrame.height,
          width: frame.width / monitorFrame.width,
          height: frame.height / monitorFrame.height
        )
      )
    }
    commitOverviewDrop(windowID: windowID, appID: window.appID,
      sourceMonitorID: source.monitorID, sourceWorkspaceID: source.workspace.id, target: target)
  }

  private func activeWorkspaceIndex(on monitor: Monitor) -> Int {
    monitor.workspaces.firstIndex(where: { $0.id == monitor.activeWorkspace }) ?? 0
  }

  /// The workspace the overview currently centers on that monitor.
  private func displayedWorkspace(on monitor: Monitor) -> Workspace? {
    guard let activeIndex = monitor.workspaces.firstIndex(where: { $0.id == monitor.activeWorkspace })
    else { return monitor.workspaces.first }
    let offset = (viewportAnimations[monitor.id]?.to ?? viewports[monitor.id])?.workspaceOffset ?? 0
    let index = min(max(activeIndex + Int(offset.rounded()), 0), monitor.workspaces.count - 1)
    return monitor.workspaces[index]
  }

  private func rememberedOrFirstSelection(
    in workspace: Workspace, on monitorID: MonitorID, snapshot: OverviewSnapshot,
    requireWindow: Bool = false
  ) -> OverviewSelection {
    if let remembered = selectionsByWorkspace[workspace.id],
      remembered.isValid(in: snapshot),
      requireWindow ? remembered.windowID != nil : remembered.location.monitorID == monitorID
    {
      return remembered
    }
    return firstSelection(in: workspace, monitorID: monitorID)
      ?? .workspace(monitorID: monitorID, workspaceID: workspace.id)
  }

  private func navigationTarget(
    from selection: OverviewSelection?, action: OverviewKeyAction, snapshot: OverviewSnapshot
  ) -> OverviewSelection? {
    guard let selection else { return initialSelection(in: snapshot) }
    let location = selection.location
    guard let monitor = snapshot.monitors.first(where: { $0.id == location.monitorID }),
      let workspaceIndex = monitor.workspaces.firstIndex(where: { $0.id == location.workspaceID })
    else { return initialSelection(in: snapshot) }
    let workspace = monitor.workspaces[workspaceIndex]

    switch action {
    case .workspace(let target):
      let destination: (Monitor, Workspace)? = switch target {
      case .named(let name):
        snapshot.monitors.compactMap { candidate in
          candidate.workspaces.first(where: { $0.id.rawValue == name }).map { (candidate, $0) }
        }.first
      case .position(let position):
        position > 0 && !monitor.workspaces.isEmpty
          ? (monitor, monitor.workspaces[min(position - 1, monitor.workspaces.count - 1)]) : nil
      case .relative: nil
      case .lastActive:
        monitor.previousWorkspace.flatMap { id in monitor.workspaces.first(where: { $0.id == id }) }
          .map { (monitor, $0) }
      }
      guard let (destinationMonitor, destinationWorkspace) = destination else { return selection }
      return rememberedOrFirstSelection(in: destinationWorkspace, on: destinationMonitor.id,
        snapshot: snapshot, requireWindow: true)
    case .monitor(let direction):
      guard let targetID = spatialMonitor(from: monitor.id, toward: direction, frames: snapshot.routingFrames),
        let target = snapshot.monitors.first(where: { $0.id == targetID }),
        let targetWorkspace = displayedWorkspace(on: target)
      else { return selection }
      return rememberedOrFirstSelection(in: targetWorkspace, on: targetID, snapshot: snapshot)
    case .left, .right:
      let delta = action == .left ? -1 : 1
      if case .window(let windowID, _, _) = selection,
        let columnIndex = workspace.columns.firstIndex(where: { $0.windows.contains(windowID) })
      {
        let targetColumnIndex = columnIndex + delta
        guard workspace.columns.indices.contains(targetColumnIndex) else { return selection }
        let targetColumn = workspace.columns[targetColumnIndex]
        guard !targetColumn.windows.isEmpty else { return selection }
        let sourceWindowIndex = workspace.columns[columnIndex].windows.firstIndex(of: windowID) ?? 0
        let targetWindowID = targetColumn.windows[
          min(targetColumn.isTabbed ? targetColumn.focusedWindow : sourceWindowIndex, targetColumn.windows.count - 1)
        ]
        return .window(windowID: targetWindowID, monitorID: monitor.id, workspaceID: workspace.id)
      }
      return firstSelection(in: workspace, monitorID: monitor.id) ?? selection
    case .firstColumn, .lastColumn:
      guard let column = action == .firstColumn ? workspace.columns.first : workspace.columns.last,
        column.windows.indices.contains(column.focusedWindow) else { return selection }
      return .window(windowID: column.windows[column.focusedWindow],
        monitorID: monitor.id, workspaceID: workspace.id)
    case .up, .down, .workspaceUp, .workspaceDown:
      let delta = action == .up || action == .workspaceUp ? -1 : 1
      if action == .up || action == .down, case .window(let windowID, _, _) = selection,
        let columnIndex = workspace.columns.firstIndex(where: { $0.windows.contains(windowID) }),
        let windowIndex = workspace.columns[columnIndex].windows.firstIndex(of: windowID),
        workspace.columns[columnIndex].windows.indices.contains(windowIndex + delta)
      {
        return .window(windowID: workspace.columns[columnIndex].windows[windowIndex + delta],
          monitorID: monitor.id, workspaceID: workspace.id)
      }
      let adjacentIndex = workspaceIndex + delta
      guard monitor.workspaces.indices.contains(adjacentIndex) else { return selection }
      return rememberedOrFirstSelection(in: monitor.workspaces[adjacentIndex], on: monitor.id, snapshot: snapshot)
    case .moveUp, .moveDown, .moveToMonitor, .select, .cancel, .escape, .layout, .quitApp, .filter:
      return selection
    }
  }

  private func firstSelection(in workspace: Workspace, monitorID: MonitorID) -> OverviewSelection? {
    let windowID: WindowID? =
      if workspace.focusedLayer == .floating,
        workspace.floatingWindows.indices.contains(workspace.focusedFloatingWindow) {
        workspace.floatingWindows[workspace.focusedFloatingWindow]
      } else if workspace.columns.indices.contains(workspace.focusedColumn),
        workspace.columns[workspace.focusedColumn].windows.indices.contains(workspace.columns[workspace.focusedColumn].focusedWindow) {
        workspace.columns[workspace.focusedColumn].windows[workspace.columns[workspace.focusedColumn].focusedWindow]
      } else {
        workspace.columns.first?.windows.first ?? workspace.floatingWindows.first
      }
    return windowID.map { .window(windowID: $0, monitorID: monitorID, workspaceID: workspace.id) }
  }

  private func initialSelection(in snapshot: OverviewSnapshot) -> OverviewSelection? {
    guard let monitor = snapshot.activeMonitorID.flatMap({ activeID in
      snapshot.monitors.first(where: { $0.id == activeID })
    }) ?? snapshot.monitors.first,
      let workspace = monitor.workspaces.first(where: {
        $0.id == monitor.activeWorkspace
      })
    else { return nil }
    return firstSelection(in: workspace, monitorID: monitor.id)
      ?? .workspace(monitorID: monitor.id, workspaceID: workspace.id)
  }

  private func updatePanels(
    scheduleCaptures: Bool = true, only requestedMonitorID: MonitorID? = nil,
    at time: TimeInterval? = nil
  ) {
    guard let snapshot else { return }
    let now = time ?? self.now
    var projections = self.projections.filter { panels[$0.key] != nil }
    let reduceMotion = AccessibilityDisplayOptions.shared.reduceMotion
    let previewOpacities = Dictionary(uniqueKeysWithValues: previews.keys.map {
      ($0, overviewPreviewOpacity(startedAt: previewRevealStartedAt[$0], now: now, reduceMotion: reduceMotion))
    })
    for (monitorID, panel) in panels where requestedMonitorID == nil || requestedMonitorID == monitorID {
      let target = projection(for: panel, snapshot: snapshot)
      let invalidated = panel.invalidateSurfaceScene(ifProjectionChanged: target)
      surfaceWindowIDs.subtract(invalidated)
      attemptedPreviewWindowIDs.subtract(invalidated)
      let projection = displayedProjection(target: target, on: monitorID, now: now, reduceMotion: reduceMotion)
      projections[monitorID] = projection
      panel.moveScene(to: projection)
      // The cards can move under a still pointer: an edge scroll, the wheel, a window that closes.
      if let drag, drag.targetMonitorID == monitorID {
        let point = panel.localPoint(fromScreen: drag.screenPoint)
        self.drag?.target = overviewDropTarget(at: OverviewPoint(x: point.x, y: point.y),
          sourceWindowID: drag.windowID, projection: projection, snapshot: snapshot)
      }
      panel.view.surfaceWindowIDs = surfaceWindowIDs
      panel.view.filter = filterPresentation(snapshot: snapshot)
      panel.setFilterDimmed(panel.view.filter.dimmedWindowIDs, animated: panel.view.animatesSelection && !reduceMotion)
      panel.view.update(
        snapshot: snapshot, projection: projection, selection: selection,
        drag: (drag ?? releasedDrag)?.presentation(on: monitorID, panel: panel), borderStyle: borderStyle,
        windowCornerRadius: windowCornerRadius, previews: previews,
        blurredPreviews: blurredPreviews.compactMapValues(\.image), previewOpacities: previewOpacities
      )
    }
    self.projections = projections
    previewMonitorIDs.removeAll(keepingCapacity: true)
    for (monitorID, projection) in projections {
      for card in projection.workspaces.flatMap(\.windows) { previewMonitorIDs[card.windowID] = monitorID }
    }
    if scheduleCaptures { schedulePreviewsIfNeeded() }
  }

  /// `landing`: every card, off screen too, and the tabs the desktop shows rather than the selection's.
  private func projection(
    for panel: OverviewPanel, snapshot: OverviewSnapshot, landing: Bool = false
  ) -> OverviewProjection {
    let bounds = panel.view.projectionBounds
    return projectOverview(
      snapshot: snapshot, monitorID: panel.monitorID,
      bounds: Rect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height),
      viewport: viewports[panel.monitorID] ?? OverviewViewport(), layout: layout,
      monitorLayouts: monitorLayouts, zoom: overviewZoom,
      includeOffscreenContent: landing, shownTab: landing ? nil : selection?.windowID,
      draggedWindow: (drag ?? releasedDrag)?.windowID
    )
  }

  private func displayedProjection(
    target: OverviewProjection, on monitorID: MonitorID, now: TimeInterval, reduceMotion: Bool
  ) -> OverviewProjection {
    guard animationsEnabled, !reduceMotion, let animation = projectionAnimations[monitorID],
      now - animation.startedAt < animation.duration
    else {
      projectionAnimations[monitorID] = nil
      return target
    }
    return interpolateOverviewProjection(
      from: animation.from, to: animation.to,
      progress: animatedScalar(from: 0, to: 1, elapsed: now - animation.startedAt, duration: animation.duration),
      foregroundWindowID: selection?.windowID
    )
  }

  private func schedulePreviewsIfNeeded() {
    guard windowPreviewsEnabled || !usesWorkspaceParking, isOpen, previewTask == nil,
      previewPermissionState != .denied, let snapshot
    else { return }
    let requests = !windowPreviewsEnabled ? [] : overviewCaptureRequests(snapshot: snapshot, shown: projections).filter {
      !attemptedPreviewWindowIDs.contains($0.id)
    }
    let displays = desktopRequests >= Self.desktopRequestLimit || usesWorkspaceParking ? [] : panels.keys
      .compactMap { CGDirectDisplayID(exactly: $0.rawValue) }
      .filter { WindowCaptureStore.shared.background($0) == nil }
    guard !requests.isEmpty || !displays.isEmpty else { return }
    defer { presentationChanged() }
    attemptedPreviewWindowIDs.formUnion(requests.map(\.id))
    if !displays.isEmpty { desktopRequests += 1 }
    let generation = sessionGeneration
    previewTask = Task { @MainActor [weak self] in
      await Task.yield()
      await self?.requestCaptures(requests, displays: displays, generation: generation)
    }
  }

  // Permission is asked here, once per session; the shared cache does the capturing.
  private func requestCaptures(_ requests: [RibbonProxyRefresh], displays: [CGDirectDisplayID],
    generation: UInt64) async {
    defer {
      if generation == sessionGeneration { previewTask = nil }
      presentationChanged()
    }
    guard isOpen, generation == sessionGeneration, !Task.isCancelled else { return }
    if !screenCaptureAccess.isGranted() {
      guard windowPreviewsEnabled, overviewShouldRequestCapturePermission(
        screenCaptureAccessGranted: false,
        hasRequestedPermission: hasRequestedPreviewPermission
      ) else {
        previewPermissionState = .denied
        return
      }
      hasRequestedPreviewPermission = true
      let granted = await Task.detached(priority: .userInitiated) {
        CGRequestScreenCaptureAccess()
      }.value
      guard windowPreviewsEnabled, isOpen, generation == sessionGeneration, !Task.isCancelled
      else { return }
      guard granted else {
        previewPermissionState = .denied
        return
      }
    }
    // A ScreenCaptureKit refusal suspends capture until restart; cards stand in.
    guard await !overviewCaptureLimiter.authorizationDeclined else {
      previewPermissionState = .denied
      return
    }
    if windowPreviewsEnabled { previewPermissionState = .granted }
    WindowCaptureCache.shared.refreshForOverview(requests, displays: displays, landing: true)
    // Every card counts as shown; the zoomed windows stay sharp first, for the next zoom.
    WindowCaptureStore.shared.markShown(Array(zoomedWindowIDs), at: CACurrentMediaTime() + 0.001)
  }

  /// Cards in `shown` projections are refreshed like windows in view; without
  /// projections every window is warmed, unshown, for the next opening.
  private func overviewCaptureRequests(snapshot: OverviewSnapshot,
    shown projections: [MonitorID: OverviewProjection]?) -> [RibbonProxyRefresh] {
    let shown = projections.map { projections in
      Set(projections.flatMap { monitorID, projection -> [WindowID] in
        guard let bounds = panels[monitorID]?.view.bounds else { return [] }
        return projection.windowIDsToCapture(
          in: Rect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height),
          hasPicture: { WindowCaptureStore.shared.picture($0) != nil })
      })
    }
    return snapshot.windows.values.compactMap { window in
      guard let processID = window.processID, shown?.contains(window.id) ?? true else { return nil }
      return RibbonProxyRefresh(id: window.id, appID: window.appID, processID: processID,
        frame: window.frame, distance: shown == nil ? 1 : 0)
    }
  }

  /// The shared pictures of this snapshot's windows, owner-checked.
  private func sharedPreviews(for snapshot: OverviewSnapshot) -> [WindowID: WindowPicture] {
    // Permission, not the parking mode chosen at opening: previews enabled mid-session show.
    guard windowPreviewsEnabled, screenCaptureAccess.isGranted() else { return [:] }
    return sharedPictures(for: snapshot)
  }

  /// The open Overview's cards show pictures, not the plain icon and title.
  private var showsPictures: Bool { windowPreviewsEnabled && !usesWorkspaceParking }

  /// What the zooms show of the windows: with previews off, the pictures the animations keep.
  private func zoomPictures(for snapshot: OverviewSnapshot) -> [WindowID: WindowPicture] {
    if windowPreviewsEnabled { return previews }
    return usesWorkspaceParking ? [:] : sharedPictures(for: snapshot)
  }

  private func sharedPictures(for snapshot: OverviewSnapshot) -> [WindowID: WindowPicture] {
    let store = WindowCaptureStore.shared
    return Dictionary(uniqueKeysWithValues: snapshot.windows.compactMap { id, window in
      store.picture(id).flatMap {
        $0.processID == window.processID && $0.appID == window.appID ? (id, $0) : nil
      }
    })
  }

  private func capturesArrived() {
    guard isOpen, let snapshot else { return }
    guard windowPreviewsEnabled else {
      return showSharedDesktops(fadeDuration: animationsEnabled ? overviewDesktopFadeDuration : 0)
    }
    defer { presentationChanged() }
    let latest = sharedPreviews(for: snapshot)
    let removed = previews.keys.filter { latest[$0] == nil }
    for id in removed { previews[id] = nil }
    let now = CACurrentMediaTime()
    let reduceMotion = !animationsEnabled || AccessibilityDisplayOptions.shared.reduceMotion
    for (id, picture) in latest where previews[id] != picture {
      let elapsedMs = (now - openedAt) * 1_000
      firstPreviewMs = firstPreviewMs ?? elapsedMs
      lastPreviewMs = elapsedMs
      receivedPreviewCount += 1
      previews[id] = picture
      // Offscreen captures are ready before navigation, without running an idle fade link.
      guard let monitorID = previewMonitorIDs[id] else { continue }
      // A replaced preview cross-fades from the previous picture instead of swapping.
      if previewRevealStartedAt[id] == nil { previewRevealStartedAt[id] = now }
      // Always start the link: a window moved to another monitor mid-fade needs that monitor's link.
      startPreviewFadeAnimation(on: monitorID)
      panels[monitorID]?.view.updatePreview(picture, blurred: blurredPreviews[id]?.image, for: id,
        opacity: overviewPreviewOpacity(startedAt: previewRevealStartedAt[id], now: now,
          reduceMotion: reduceMotion))
    }
    showSharedDesktops(fadeDuration: reduceMotion ? 0 : overviewDesktopFadeDuration)
    deriveBlurs()
    if !removed.isEmpty { updatePanels(scheduleCaptures: false) }
  }

  private func showSharedDesktops(fadeDuration: TimeInterval) {
    guard !usesWorkspaceParking else { return }
    for (monitorID, panel) in panels {
      guard let displayID = CGDirectDisplayID(exactly: monitorID.rawValue),
        let background = WindowCaptureStore.shared.background(displayID),
        background !== panel.capturedDesktop else { continue }
      panel.capturedDesktop = background
      // The full-resolution wallpaper the ribbon uses; the layer scales it.
      panel.setDesktopImage(NSImage(cgImage: background, size: panel.window.frame.size),
        fadeDuration: panel.view.hasDesktopImage ? fadeDuration : 0)
    }
  }

  /// One small blurred band per shown picture, visible cards first, off the main thread. It
  /// waits for the zoom and any strip motion to settle, and shows finished bands in batches.
  private func deriveBlurs() {
    guard blurTask == nil else { return }
    blurTask = Task { @MainActor [weak self] in
      var shown = 0
      while true {
        await RibbonProxyStore.shared.untilStill()
        guard let self, !Task.isCancelled, let (id, picture, image, rows) = self.nextBlur() else { break }
        let blurred = await Task.detached(priority: .userInitiated) {
          overviewBlurredPreview(image, rows: rows)
        }.value
        guard !Task.isCancelled else { break }
        self.blurredPreviews[id] = (ObjectIdentifier(picture.contents), blurred)
        if self.previews[id] == picture { shown += 1 }
        if shown >= 8 || (shown > 0 && self.nextBlur() == nil) {
          shown = 0
          MotionSignpost.cause("blurs") { self.updatePanels(scheduleCaptures: false) }
        }
      }
      self?.blurTask = nil
    }
  }

  private func nextBlur() -> (WindowID, WindowPicture, CGImage, ClosedRange<CGFloat>)? {
    let pending = previews.filter { id, picture in
      picture.image != nil && blurredPreviews[id]?.source != ObjectIdentifier(picture.contents)
    }
    guard let (id, picture) = pending.first(where: { previewMonitorIDs[$0.key] != nil }) ?? pending.first,
      let image = picture.image else { return nil }
    let card = previewMonitorIDs[id].flatMap { projections[$0] }?.workspaces.lazy
      .flatMap(\.windows).first { $0.windowID == id }
    let rows = card.map {
      overviewBlurRows(pictureSize: picture.size, cardSize: CGSize(width: $0.frame.width, height: $0.frame.height))
    } ?? 0...0.25
    return (id, picture, image, rows)
  }

  private func startPreviewFadeAnimation(on monitorID: MonitorID) {
    guard animationsEnabled,
      !AccessibilityDisplayOptions.shared.reduceMotion
    else {
      resetPreviewFadeAnimation()
      return
    }
    // Core Animation runs the fade (see OverviewView.renderCard); one timer settles it, so the
    // main thread does not redraw every card per frame while previews keep arriving.
    MotionSignpost.span("overview-fade", overviewPreviewFadeDuration)
    schedulePreviewFadeSettle(on: monitorID, after: overviewPreviewFadeDuration)
  }

  private func schedulePreviewFadeSettle(on monitorID: MonitorID, after delay: TimeInterval) {
    previewFadeSettles[monitorID]?.cancel()
    let settle = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.previewFadeSettles[monitorID] = nil
        if self.updatePreviewFade(on: monitorID) { self.schedulePreviewFadeSettle(on: monitorID, after: 0.05) }
      }
    }
    previewFadeSettles[monitorID] = settle
    DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.01, execute: settle)
  }

  private func resetPreviewFadeAnimation() {
    previewRevealStartedAt.removeAll(keepingCapacity: true)
  }

  @discardableResult
  private func updatePreviewFade(on monitorID: MonitorID) -> Bool {
    guard !previewRevealStartedAt.isEmpty, let projection = projections[monitorID] else { return false }
    let now = CACurrentMediaTime()
    let reduceMotion = !animationsEnabled
      || AccessibilityDisplayOptions.shared.reduceMotion
    var opacities: [WindowID: Double] = [:]
    var pending = false
    for card in projection.workspaces.flatMap(\.windows) {
      let opacity = overviewPreviewOpacity(
        startedAt: previewRevealStartedAt[card.windowID],
        now: now, reduceMotion: reduceMotion
      )
      opacities[card.windowID] = opacity
      if opacity < 1 {
        pending = true
      } else {
        previewRevealStartedAt[card.windowID] = nil
      }
    }
    panels[monitorID]?.view.updatePreviewOpacities(opacities)
    return pending
  }

  func releaseIdleOverviewResources() {
    guard !isOpen else { return }
    defer { presentationChanged() }
    // Expiry may beat a delayed closing-animation continuation. Hiding first
    // prevents cancellation from leaving an input-blocking panel on screen.
    for panel in panels.values { panel.hide() }
    snapshot = nil
    projections.removeAll()
  }

  private func animateViewport(on monitorID: MonitorID, to target: OverviewViewport) {
    let current = viewports[monitorID] ?? target
    guard viewportAnimations[monitorID]?.to != target else { return }
    if current == target {
      if viewportAnimations[monitorID] != nil {
        cancelAnimations(on: monitorID)
        updatePanels()
      }
      return
    }
    guard animationsEnabled, !AccessibilityDisplayOptions.shared.reduceMotion,
      let link = displayLink(on: monitorID)
    else {
      cancelAnimations(on: monitorID)
      viewports[monitorID] = target
      updatePanels()
      return
    }
    // Where the motion under way is at this instant, not in the frame last drawn, which is for a later one.
    let start = now, running = viewportAnimations[monitorID]
    viewportAnimations[monitorID] = OverviewViewportAnimation(
      from: running?.viewport(at: start) ?? current, to: target,
      velocity: running?.velocity(at: start) ?? OverviewViewport(), startedAt: start, spring: animation)
    projectionAnimations[monitorID] = nil
    link.isPaused = false
    beginMotion(on: monitorID)
  }

  private func animateProjection(on monitorID: MonitorID, from source: OverviewProjection?) {
    guard let source, let snapshot, let panel = panels[monitorID] else { return }
    let target = projection(for: panel, snapshot: snapshot)
    guard projectionAnimations[monitorID]?.to != target else { return }
    guard source != target, animationsEnabled, !AccessibilityDisplayOptions.shared.reduceMotion,
      let link = displayLink(on: monitorID)
    else {
      projectionAnimations[monitorID] = nil
      return
    }
    projectionAnimations[monitorID] = OverviewProjectionAnimation(
      from: source, to: target, startedAt: now, duration: overviewTransitionDuration
    )
    link.isPaused = false
    beginMotion(on: monitorID)
  }

  private func displayLink(on monitorID: MonitorID) -> CADisplayLink? {
    if let existing = viewportDisplayLinks[monitorID] { return existing }
    guard let screen = screenForMonitor(monitorID) else { return nil }
    let link = screen.displayLink(target: self, selector: #selector(viewportDisplayLinkDidFire(_:)))
    let refreshRate = Float(max(screen.maximumFramesPerSecond, 1))
    link.preferredFrameRateRange = CAFrameRateRange(
      minimum: refreshRate, maximum: refreshRate, preferred: refreshRate)
    if offscreenClock == nil { link.add(to: .main, forMode: .common) }
    viewportDisplayLinks[monitorID] = link
    displayLinkMonitorIDs[ObjectIdentifier(link)] = monitorID
    return link
  }

  private func requestViewportFrame(on monitorID: MonitorID) {
    guard let link = displayLink(on: monitorID) else {
      updatePanels(only: monitorID)
      return
    }
    // Keep every precise delta, but render only the latest accumulated viewport
    // once per refresh. The pending flag also submits the final momentum event.
    pendingViewportFrames.insert(monitorID)
    link.isPaused = false
    beginMotion(on: monitorID)
  }

  @objc private func viewportDisplayLinkDidFire(_ link: CADisplayLink) {
    guard let monitorID = displayLinkMonitorIDs[ObjectIdentifier(link)] else {
      link.isPaused = true
      return
    }
    // Poses for the refresh this frame lands on, not the moment the callback runs.
    renderFrame(on: monitorID, at: link.targetTimestamp, interval: link.targetTimestamp - link.timestamp)
  }

  func renderFrame(on monitorID: MonitorID, at frameTime: TimeInterval, interval: TimeInterval) {
    guard let link = viewportDisplayLinks[monitorID], !link.isPaused else { return }
    let started = CACurrentMediaTime()
    let view = panels[monitorID]?.view
    let rendersBefore = view?.renderCount ?? 0
    let edgeScrolled = advanceEdgeScroll(on: monitorID, now: frameTime)
    let pinched = advancePinch(on: monitorID, interval: interval)
    let geometryChanged = pendingViewportFrames.remove(monitorID) != nil
      || edgeScrolled
      || pinched
      || viewportAnimations[monitorID] != nil
      || projectionAnimations[monitorID] != nil
    let reduceMotion = AccessibilityDisplayOptions.shared.reduceMotion
    if let animation = viewportAnimations[monitorID] {
      let settled = !animationsEnabled || reduceMotion || animation.isSettled(at: frameTime)
      viewports[monitorID] = settled ? animation.to : animation.viewport(at: frameTime)
      if settled { viewportAnimations[monitorID] = nil }
    }
    // One commit: the pictures of a dissolving zoom reached the screen a refresh before their cards.
    CATransaction.begin()
    if geometryChanged { updatePanels(scheduleCaptures: false, only: monitorID, at: frameTime) }
    updatePreviewFade(on: monitorID)
    view?.displayIfNeeded()
    CATransaction.commit()
    if (view?.renderCount ?? 0) > rendersBefore {
      renderedFrames += 1
      renderedSeconds += CACurrentMediaTime() - started
      if let previous = lastRenderedRefresh[monitorID] {
        let gap = started - previous
        renderedIntervals += 1
        renderedIntervalSeconds += gap
        maximumRenderedGap = max(maximumRenderedGap, gap)
        if gap > link.duration * 1.5 { lateRenderedRefreshes += 1 }
      }
      lastRenderedRefresh[monitorID] = started
    }
    if viewportAnimations[monitorID] == nil, projectionAnimations[monitorID] == nil,
      !edgeScrolled, pinchTarget?.monitorID != monitorID
    {
      link.isPaused = true
      lastRenderedRefresh[monitorID] = nil
      MotionSignpost.end("overview")
      endMotion(on: monitorID)
      // Cards the motion brought into view: captures wait for the end, not per frame.
      schedulePreviewsIfNeeded()
      presentationChanged()
    }
  }

  private func cancelAnimations(on monitorID: MonitorID) {
    endMotion(on: monitorID)
    viewportAnimations[monitorID] = nil
    projectionAnimations[monitorID] = nil
    updatePreviewFade(on: monitorID)
    viewportDisplayLinks[monitorID]?.isPaused = true
    lastRenderedRefresh[monitorID] = nil
  }

  /// Captures load the WindowServer that composites the motion: they wait until it rests a moment,
  /// so the idle refreshes between two trackpad events let none slip in.
  private func beginMotion(on monitorID: MonitorID) {
    MotionSignpost.begin("overview")
    motionCounter &+= 1
    motionGenerations[monitorID] = motionCounter
    RibbonProxyStore.shared.setOverviewMoving(true, monitorID)
  }

  private func endMotion(on monitorID: MonitorID) {
    guard let generation = motionGenerations[monitorID] else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
      guard let self, motionGenerations[monitorID] == generation else { return }
      motionGenerations[monitorID] = nil
      RibbonProxyStore.shared.setOverviewMoving(false, monitorID)
    }
  }

  private func stopOverviewAnimations() {
    for monitorID in motionGenerations.keys { RibbonProxyStore.shared.setOverviewMoving(false, monitorID) }
    motionGenerations.removeAll()
    lastRenderedRefresh.removeAll(keepingCapacity: true)
    pendingViewportFrames.removeAll(keepingCapacity: true)
    viewportAnimations.removeAll(keepingCapacity: true)
    projectionAnimations.removeAll(keepingCapacity: true)
    for link in viewportDisplayLinks.values { link.invalidate() }
    viewportDisplayLinks.removeAll(keepingCapacity: true)
    displayLinkMonitorIDs.removeAll(keepingCapacity: true)
  }

  private func focusFilterPanel(activateApplication: Bool = false) {
    guard isOpen, !selectionCommitPending else { return }
    let candidates = [
      filterMonitorID,
      selection?.location.monitorID,
      snapshot?.activeMonitorID,
      snapshot?.monitors.first?.id,
    ].compactMap { $0 }
    guard let targetMonitorID = candidates.first(where: { panels[$0] != nil }),
      let panel = panels[targetMonitorID]
    else {
      syncFilterInputFocusState()
      return
    }
    if activateApplication, offscreenClock == nil, !NSApplication.shared.isActive, !nativeFullscreenSpaceShown.withLock({ $0 }) {
      // macOS routes HID keys and NSTextInputContext (IME) only to the active app's key window.
      // Over a fullscreen Space, activating would switch to the desktop: the event tap types instead.
      NSApplication.shared.activate()
      AXUIElementSetAttributeValue(
        AXUIElementCreateApplication(getpid()), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    for (monitorID, other) in panels where monitorID != targetMonitorID {
      other.resignFilterInput()
    }
    panel.focusFilterInput()
    syncFilterInputFocusState()
  }

  private func resignAllFilterInputs(restoreApplicationPID: pid_t? = nil) {
    for panel in panels.values { panel.resignFilterInput() }
    overviewTextInputFocused.withLock { $0 = false }
    if let restoreApplicationPID, NSApplication.shared.isActive {
      let activated = NSRunningApplication(processIdentifier: restoreApplicationPID)?.activate() ?? false
      if !activated {
        AXUIElementSetAttributeValue(
          AXUIElementCreateApplication(restoreApplicationPID), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
      }
    }
  }

  private func syncFilterInputFocusState() {
    let focused = isOpen && NSApplication.shared.isActive && panels.values.contains { $0.isFilterInputFocused }
    overviewTextInputFocused.withLock { if $0 != focused { $0 = focused } }
  }

  private func closePanelsImmediately() {
    // Panel recreation must preserve the warmed window surfaces for the opening handoff.
    // Capture lifetime is controlled by prepare() and memory pressure independently.
    stopOverviewAnimations()
    resignAllFilterInputs()
    for panel in panels.values { panel.close() }
    panels.removeAll(keepingCapacity: true)
    isOpen = false
  }

  private func panelAndPoint(at screenPoint: NSPoint) -> (OverviewPanel, OverviewPoint)? {
    for panel in panels.values where panel.window.frame.contains(screenPoint) {
      let point = panel.localPoint(fromScreen: screenPoint)
      return (panel, OverviewPoint(x: point.x, y: point.y))
    }
    return nil
  }

  private func maximumHorizontalOffset(
    for workspaceID: WorkspaceID,
    on monitor: Monitor
  ) -> Double? {
    if let cached = maximumOffsets[workspaceID] { return cached }
    let offset = computedMaximumHorizontalOffset(for: workspaceID, on: monitor)
    maximumOffsets[workspaceID] = offset
    return offset
  }

  private func computedMaximumHorizontalOffset(
    for workspaceID: WorkspaceID,
    on monitor: Monitor
  ) -> Double? {
    guard let snapshot,
      let monitorFrame = snapshot.monitorFrames[monitor.id],
      var workspace = monitor.workspaces.first(where: { $0.id == workspaceID })
    else { return nil }
    // The strip's end: a column pinned to the right is not in the strip.
    workspace.focusedColumn = workspace.columns.indices.last { workspace.columns[$0].pin == nil } ?? 0
    return focusedColumnLeftScrollOffset(
      workspace: workspace,
      viewport: Rect(x: 0, y: 0, width: monitorFrame.width, height: monitorFrame.height),
      windows: Array(snapshot.windows.values),
      settings: layout(on: monitor.id)
    )
  }
}

@MainActor
extension OverviewController: OverviewViewDelegate {
  func overviewView(_ view: OverviewView, clickedAt point: NSPoint) {
    guard isOpen, !selectionCommitPending, let projection = projections[view.monitorID],
      let hit = projection.hitTest(OverviewPoint(x: point.x, y: point.y)), let snapshot
    else { return }
    switch hit {
    case .window(let windowID, let monitorID, let workspaceID):
      guard snapshot.windows[windowID] != nil else { return }
      // A tab icon on the card chooses that tab.
      let tab = view.tabWindowID(at: point, onCardOf: windowID).flatMap { snapshot.windows[$0] == nil ? nil : $0 }
      choose(.window(windowID: tab ?? windowID, monitorID: monitorID, workspaceID: workspaceID), on: view.monitorID)
    case .workspace(let monitorID, let workspaceID):
      choose(.workspace(monitorID: monitorID, workspaceID: workspaceID), on: view.monitorID)
    }
  }

  func overviewView(_ view: OverviewView, pressed windowID: WindowID) {
    guard isOpen, !selectionCommitPending, let location = snapshot?.location(of: windowID) else { return }
    choose(.window(windowID: windowID, monitorID: location.monitorID, workspaceID: location.workspaceID), on: view.monitorID)
  }

  private func choose(_ choice: OverviewSelection, on monitorID: MonitorID) {
    activateMonitorHandler(monitorID)
    selection = choice
    selectionsByWorkspace[choice.location.workspaceID] = choice
    chooseSelection()
  }

  func overviewView(_ view: OverviewView, movedPointerTo point: NSPoint) {
    if isOpen { view.pointer = point }
    guard case .window(let windowID, let monitorID, let workspaceID)? =
      projections[view.monitorID]?.hitTest(OverviewPoint(x: point.x, y: point.y)),
      snapshot?.windows[windowID] != nil
    else { return }
    hover(.window(windowID: windowID, monitorID: monitorID, workspaceID: workspaceID))
  }

  /// The pointer moved onto a card the closing swipe would focus: like a key press, it moves the selection, without scrolling.
  func hover(_ choice: OverviewSelection) {
    guard swipeFocusesHoveredWindow, isOpen, !selectionCommitPending, drag == nil, swipe == nil, choice != selection else { return }
    if selection?.location.monitorID != choice.location.monitorID {
      activateMonitorHandler(choice.location.monitorID)
    }
    selection = choice
    selectionsByWorkspace[choice.location.workspaceID] = choice
    hasDeferredSelection = true
    updatePanels()
  }

  func overviewView(_ view: OverviewView, beganDragging windowID: WindowID, at screenPoint: NSPoint) {
    guard isOpen, !selectionCommitPending, let snapshot,
      let window = snapshot.windows[windowID], let location = snapshot.location(of: windowID),
      let sourceCard = projections[view.monitorID]?.workspaces.flatMap(\.windows)
        .first(where: { $0.windowID == windowID && $0.canDrag })
    else { return }
    cancelAnimations(on: view.monitorID)
    for panel in panels.values {
      let released = panel.releaseSurfaceScene()
      surfaceWindowIDs.subtract(released)
      attemptedPreviewWindowIDs.subtract(released)
    }
    drag = OverviewDrag(
      windowID: windowID, appID: window.appID, sourceMonitorID: location.monitorID,
      sourceWorkspaceID: location.workspaceID, screenPoint: screenPoint,
      cardSize: NSSize(width: sourceCard.frame.width, height: sourceCard.frame.height),
      target: nil, targetMonitorID: nil
    )
    updateDrag(at: screenPoint)
  }

  func overviewView(_ view: OverviewView, draggedTo screenPoint: NSPoint) {
    guard isOpen, !selectionCommitPending else { return }
    updateDrag(at: screenPoint)
  }

  func overviewView(_ view: OverviewView, endedDraggingAt screenPoint: NSPoint) {
    guard isOpen, !selectionCommitPending, var drag else { return }
    edgeScroll = nil
    self.drag = nil
    let target = drag.target
    drag.target = nil
    releasedDrag = target == nil ? nil : drag
    updatePanels()
    guard let target else { return }
    commitOverviewDrop(windowID: drag.windowID, appID: drag.appID,
      sourceMonitorID: drag.sourceMonitorID, sourceWorkspaceID: drag.sourceWorkspaceID, target: target)
  }

  func overviewView(
    _ view: OverviewView, scrolled delta: NSPoint,
    hasPreciseScrollingDeltas: Bool, scrollsStrip: Bool, at point: NSPoint
  ) {
    // Fingers landing send a still event: it must not freeze a motion before anything moves.
    guard isOpen, !selectionCommitPending, delta != .zero, let snapshot,
      let monitor = snapshot.monitors.first(where: { $0.id == view.monitorID })
    else { return }
    let pansFreely = freeScroll && !scrollsStrip
    activateMonitorHandler(view.monitorID)
    let workspaceID = overviewScrollAxis(for: delta) == .horizontal && !pansFreely
      ? projections[view.monitorID]?.hitTest(OverviewPoint(x: point.x, y: point.y))?.workspaceID : nil
    let activeIndex = activeWorkspaceIndex(on: monitor)
    let viewport: OverviewViewport
    if hasPreciseScrollingDeltas {
      // The fingers take over a running animation; the link keeps its cadence for them.
      viewportAnimations[view.monitorID] = nil
      projectionAnimations[view.monitorID] = nil
      viewport = viewports[view.monitorID] ?? OverviewViewport()
    } else {
      viewport = viewportAnimations[view.monitorID]?.to ?? viewports[view.monitorID] ?? OverviewViewport()
    }
    let target = overviewViewportAfterScroll(
      viewport, delta: delta, hasPreciseScrollingDeltas: hasPreciseScrollingDeltas,
      viewSize: view.projectionBounds.size, monitorSize: monitorSize(view.monitorID), zoom: overviewZoom,
      activeWorkspaceIndex: activeIndex, workspaceCount: monitor.workspaces.count,
      horizontalWorkspaceID: workspaceID,
      maximumHorizontalOffset: workspaceID.flatMap { maximumHorizontalOffset(for: $0, on: monitor) },
      panStrips: pansFreely ? panStrips(on: monitor, viewport: viewport) : nil
    )
    if hasPreciseScrollingDeltas {
      guard target != viewport else { return }
      viewports[view.monitorID] = target
      requestViewportFrame(on: view.monitorID)
    } else {
      animateViewport(on: view.monitorID, to: target)
    }
  }

  func overviewViewEndedScroll(_ view: OverviewView) -> Bool {
    guard freeScroll, isOpen, !selectionCommitPending, let snapshot,
      let monitor = snapshot.monitors.first(where: { $0.id == view.monitorID }),
      var viewport = viewports[view.monitorID]
    else { return false }
    let screen = view.projectionBounds
    let showsWindow = projections[view.monitorID]?.workspaces.contains { workspace in
      workspace.windows.contains {
        screen.intersects(CGRect(x: $0.frame.x, y: $0.frame.y, width: $0.frame.width, height: $0.frame.height))
      }
    } ?? false
    guard !showsWindow else { return false }
    let range = overviewPanRange(strips: panStrips(on: monitor, viewport: viewport),
      workspaceOffset: viewport.workspaceOffset, activeWorkspaceIndex: activeWorkspaceIndex(on: monitor),
      viewSize: view.projectionBounds.size, monitorSize: monitorSize(view.monitorID), zoom: overviewZoom)
    let pan = min(max(viewport.pan, range.lowerBound), range.upperBound)
    guard pan != viewport.pan else { return false }
    viewport.pan = pan
    animateViewport(on: view.monitorID, to: viewport)
    return true
  }

  private func monitorSize(_ monitorID: MonitorID) -> NSSize {
    snapshot?.monitorFrames[monitorID].map { NSSize(width: $0.width, height: $0.height) } ?? .zero
  }

  private func panStrips(on monitor: Monitor, viewport: OverviewViewport) -> [(offset: Double, maximum: Double)] {
    monitor.workspaces.map { workspace in
      let offset = viewport.horizontalOffsets[workspace.id] ?? workspace.scrollOffset
      return (offset, maximumHorizontalOffset(for: workspace.id, on: monitor) ?? offset)
    }
  }

  private func pinch(_ view: OverviewView, by magnification: Double, at point: NSPoint) {
    guard isOpen, !selectionCommitPending, drag == nil else { return }
    let from = pinchTarget?.zoom ?? overviewZoom
    let target = min(max(from * (1 + magnification), overviewPinchZoomRange.lowerBound),
      overviewPinchZoomRange.upperBound)
    guard target != overviewZoom || pinchTarget != nil else { return }
    activateMonitorHandler(view.monitorID)
    if pinchTarget == nil { for monitorID in panels.keys { cancelAnimations(on: monitorID) } }
    pinchTarget = (view.monitorID, target, point)
    requestViewportFrame(on: view.monitorID)
  }

  /// Eases the zoom toward the fingers' target once per refresh.
  private func advancePinch(on monitorID: MonitorID, interval: CFTimeInterval) -> Bool {
    guard let target = pinchTarget, target.monitorID == monitorID else { return false }
    guard isOpen, !selectionCommitPending, let snapshot, let view = panels[monitorID]?.view,
      let monitor = snapshot.monitors.first(where: { $0.id == monitorID }),
      snapshot.monitorFrames[monitorID] != nil
    else {
      pinchTarget = nil
      return false
    }
    let oldZoom = overviewZoom
    let ratio = target.zoom / oldZoom
    let newZoom = abs(ratio - 1) < 0.002
      ? target.zoom : oldZoom * pow(ratio, 1 - exp(-max(interval, 0.004) / 0.03))
    if newZoom == target.zoom { pinchTarget = nil }
    let activeIndex = monitor.workspaces.firstIndex { $0.id == monitor.activeWorkspace } ?? 0
    // One zoom for every display; only the one under the fingers keeps the pointer's spot.
    var viewport = overviewViewportAfterZoom(viewports[monitorID] ?? OverviewViewport(),
      from: oldZoom, to: newZoom, anchor: target.anchor, bounds: view.projectionBounds,
      monitorSize: monitorSize(monitorID),
      activeWorkspaceIndex: activeIndex,
      workspaceCount: monitor.workspaces.count)
    // Keep a window on screen, as the wheel does: nothing else springs back after a pinch.
    let range = overviewPanRange(strips: panStrips(on: monitor, viewport: viewport),
      workspaceOffset: viewport.workspaceOffset, activeWorkspaceIndex: activeIndex,
      viewSize: view.projectionBounds.size, monitorSize: monitorSize(monitorID), zoom: newZoom)
    viewport.pan = min(max(viewport.pan, range.lowerBound), range.upperBound)
    viewports[monitorID] = viewport
    pinchedZoom = newZoom
    for other in panels.keys where other != monitorID { requestViewportFrame(on: other) }
    return true
  }

  func overviewView(_ view: OverviewView, rightDraggedBy deltaX: Double, at point: NSPoint) {
    guard isOpen, !selectionCommitPending, let snapshot,
      let monitor = snapshot.monitors.first(where: { $0.id == view.monitorID }),
      let viewport = viewports[view.monitorID],
      let workspaceID = projections[view.monitorID]?.hitTest(OverviewPoint(x: point.x, y: point.y))?.workspaceID,
      let maximumOffset = maximumHorizontalOffset(for: workspaceID, on: monitor)
    else { return }
    activateMonitorHandler(view.monitorID)
    cancelAnimations(on: view.monitorID)
    viewports[view.monitorID] = overviewViewportAfterScroll(
      viewport, delta: NSPoint(x: deltaX, y: 0), hasPreciseScrollingDeltas: true,
      viewSize: view.projectionBounds.size, monitorSize: monitorSize(view.monitorID), zoom: overviewZoom,
      activeWorkspaceIndex: activeWorkspaceIndex(on: monitor), workspaceCount: monitor.workspaces.count,
      horizontalWorkspaceID: workspaceID, maximumHorizontalOffset: maximumOffset
    )
    requestViewportFrame(on: view.monitorID)
  }

  func overviewView(_ view: OverviewView, pageWorkspace workspaceID: WorkspaceID, direction: Int) {
    guard isOpen, !selectionCommitPending, let snapshot,
      let monitor = snapshot.monitors.first(where: { $0.id == view.monitorID }),
      let maximumOffset = maximumHorizontalOffset(for: workspaceID, on: monitor)
    else { return }
    var viewport = viewportAnimations[view.monitorID]?.to ?? viewports[view.monitorID] ?? OverviewViewport()
    activateMonitorHandler(view.monitorID)
    // Past a free scroll, the arrow first brings the view back to the windows.
    if viewport.pan != 0 {
      viewport.pan = 0
      animateViewport(on: view.monitorID, to: viewport)
      return
    }
    let currentOffset = viewport.horizontalOffsets[workspaceID] ?? 0
    viewport.horizontalOffsets[workspaceID] = overviewHorizontalOffset(
      currentOffset + Double(direction), from: currentOffset, maximum: maximumOffset
    )
    animateViewport(on: view.monitorID, to: viewport)
  }

  private func updateDrag(at screenPoint: NSPoint) {
    guard var drag, let snapshot else { return }
    drag.screenPoint = screenPoint
    if let (panel, point) = panelAndPoint(at: screenPoint), let projection = projections[panel.monitorID] {
      drag.target = overviewDropTarget(at: point, sourceWindowID: drag.windowID, projection: projection, snapshot: snapshot)
      drag.targetMonitorID = panel.monitorID
      activateEdgeScroll(for: panel, at: point)
    } else {
      drag.target = nil
      drag.targetMonitorID = nil
      edgeScroll = nil
    }
    self.drag = drag
    updatePanels()
  }

  private func commitOverviewDrop(
    windowID: WindowID, appID: String, sourceMonitorID: MonitorID,
    sourceWorkspaceID: WorkspaceID, target: OverviewDropTarget
  ) {
    guard isOpen, !selectionCommitPending else { return }
    let location = target.location
    // A new workspace's selection comes from the focused window on the next update.
    selection = location.workspaceID.map { .window(windowID: windowID, monitorID: location.monitorID, workspaceID: $0) }
    alignSelectionOnNextUpdate = true
    activateMonitorHandler(location.monitorID)
    dropHandler(windowID, appID, sourceMonitorID, sourceWorkspaceID, target)
  }

  private func activateEdgeScroll(for panel: OverviewPanel, at point: OverviewPoint) {
    // The band above the cards scrolls up too.
    let vertical: Double =
      if point.y < max(overviewEdgeScrollMargin, panel.view.projectionBounds.minY) { -1 }
      else if point.y > panel.view.bounds.height - overviewEdgeScrollMargin { 1 }
      else { 0 }
    let horizontal = overviewSideScrollSpeed(x: point.x, width: panel.view.bounds.width)
    guard vertical != 0 || horizontal != 0 else { edgeScroll = nil; return }
    let previous = edgeScroll.flatMap { $0.monitorID == panel.monitorID ? $0 : nil }
    var scroll = previous ?? OverviewEdgeScroll(monitorID: panel.monitorID, lastTime: now)
    if horizontal.sign != scroll.horizontal.sign || scroll.horizontal == 0 { scroll.sideSince = now }
    scroll.vertical = vertical
    scroll.horizontal = horizontal
    edgeScroll = scroll
    if previous == nil { requestViewportFrame(on: panel.monitorID) }
  }

  private func advanceEdgeScroll(on monitorID: MonitorID, now: TimeInterval) -> Bool {
    guard let scroll = edgeScroll, scroll.monitorID == monitorID else { return false }
    edgeScroll?.lastTime = now
    guard var viewport = viewports[monitorID], let view = panels[monitorID]?.view,
      let monitor = snapshot?.monitors.first(where: { $0.id == monitorID })
    else { return false }
    viewportAnimations[monitorID] = nil
    projectionAnimations[monitorID] = nil
    let activeIndex = activeWorkspaceIndex(on: monitor)
    // The cap keeps a late refresh from jumping.
    let elapsed = min(max(now - scroll.lastTime, 0), 0.05)
    viewport.workspaceOffset = min(
      max(viewport.workspaceOffset + scroll.vertical * overviewEdgeScrollSpeed * elapsed, Double(-activeIndex)),
      Double(monitor.workspaces.count - activeIndex - 1)
    )
    // The pointer rests a moment first: a card on its way to another display crosses this edge.
    if scroll.horizontal != 0, now - scroll.sideSince >= DragEdgeScroll.dwell, let drag {
      let size = view.projectionBounds.size
      let travel = scroll.horizontal * elapsed * size.width
        / max(overviewProjectedWidth(viewSize: size, monitorSize: monitorSize(monitorID), zoom: overviewZoom), 1)
      let pointer = view.convert(view.window?.convertPoint(fromScreen: drag.screenPoint) ?? .zero, from: nil)
      if freeScroll {
        let range = overviewPanRange(strips: panStrips(on: monitor, viewport: viewport),
          workspaceOffset: viewport.workspaceOffset, activeWorkspaceIndex: activeIndex,
          viewSize: size, monitorSize: monitorSize(monitorID), zoom: overviewZoom)
        viewport.pan = min(max(viewport.pan + travel, min(range.lowerBound, viewport.pan)),
          max(range.upperBound, viewport.pan))
      } else if let strip = projections[monitorID]?.workspaces.last(where: {
        pointer.y >= $0.frame.y && pointer.y <= $0.frame.y + $0.frame.height
      }), let maximum = maximumHorizontalOffset(for: strip.workspaceID, on: monitor) {
        let start = viewport.horizontalOffsets[strip.workspaceID, default: 0]
        viewport.horizontalOffsets[strip.workspaceID] = overviewHorizontalOffset(
          start + travel, from: start, maximum: maximum)
      }
    }
    viewports[monitorID] = viewport
    return true
  }
}

/// A dragged card held near an edge of the screen.
private struct OverviewEdgeScroll {
  let monitorID: MonitorID
  /// Up or down, and sideways in screen widths per second.
  var vertical = 0.0
  var horizontal = 0.0
  var sideSince = 0.0
  var lastTime: TimeInterval
}
