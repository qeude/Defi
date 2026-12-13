import AppKit
import DefiModel
import QuartzCore
import Synchronization

public struct NativeFullscreenPlaceholder: Equatable, Sendable {
  public let windowID: WindowID
  public let monitorID: MonitorID
  public let appID: String
  public let title: String
  public let frame: Rect

  public init(
    windowID: WindowID,
    monitorID: MonitorID,
    appID: String,
    title: String,
    frame: Rect
  ) {
    self.windowID = windowID
    self.monitorID = monitorID
    self.appID = appID
    self.title = title
    self.frame = frame
  }
}

let nativeFullscreenPlaceholderHint = "Press Return to open"

@MainActor
final class NativeFullscreenPlaceholderManager {
  private var panels: [WindowID: NativeFullscreenPlaceholderPanel] = [:]
  var activationHandler: ((WindowID?) -> Void)?
  var selectionHandler: ((WindowID) -> Void)?

  private var anchors: [MonitorID: NSPanel] = [:]
  private var suppressedMonitorIDs: Set<MonitorID> = []
  private var fullscreenWindows: [WindowID: pid_t] = [:]
  private var selectedPlaceholderID: WindowID?
  private var pendingKey: (windowID: WindowID, requestedAt: TimeInterval)?
  private var keyObservers: [NSObjectProtocol] = []

  /// The selected placeholder takes the keyboard, so Return reaches it instead of the window left behind.
  /// `leavingFullscreenSpace` is an explicit request to go back from the window's own Space.
  func focus(_ windowID: WindowID, leavingFullscreenSpace: Bool = false) {
    // Without a handler Return opens nothing.
    guard activationHandler != nil else { return }
    // On its own Space, a refocus must not pull the user out, nor let an older request do it.
    guard leavingFullscreenSpace || monitorsShowingFullscreenSpace([windowID: 0], matchingProcess: false).isEmpty else {
      pendingKey = nil
      return
    }
    pendingKey = (windowID, ProcessInfo.processInfo.systemUptime)
    if keyObservers.isEmpty {
      // AX activation lands asynchronously, and a Space switch reactivates the desktop's last
      // app, so the panel takes the keyboard again once either settles.
      keyObservers = [
        NotificationCenter.default.addObserver(
          forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.keyPendingPanel() } },
        NSWorkspace.shared.notificationCenter.addObserver(
          forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.keyPendingPanel() } },
      ]
    }
    keyPendingPanel()
  }

  private func keyPendingPanel(showing knownShowing: Set<MonitorID>? = nil) {
    guard let pending = pendingKey,
      ProcessInfo.processInfo.systemUptime - pending.requestedAt < 2
    else {
      pendingKey = nil
      return
    }
    if !NSApplication.shared.isActive {
      // Cooperative activate() reports success even when refused; AX frontmost takes effect.
      AXUIElementSetAttributeValue(
        AXUIElementCreateApplication(getpid()), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    // Only a fullscreen window really on screen sends Defi back through the anchor; a mismatch
    // alone is a switch in progress, or an anchor left on a fullscreen Space.
    let showing = knownShowing ?? monitorsShowingFullscreenSpace(fullscreenWindows)
    let away = monitorsAwayFromDesktop(Set(anchors.keys).union(panels.values.map(\.monitorID)), showing: showing)
    let panel = panels[pending.windowID]
    if let panel, !away.contains(panel.monitorID) {
      // Back from a fullscreen Space, the desktop is active from the start of the slide:
      // a target off screen until now shows during it instead of after.
      panel.orderIn()
      panel.makeKey()
      if NSApplication.shared.isActive, panel.isKey { pendingKey = nil }
    } else if let monitorID = panel?.monitorID ?? showing.first, showing.contains(monitorID),
      let anchor = anchors[monitorID]
    {
      // The strip is hidden behind a fullscreen Space; fronting the desktop anchor switches back.
      // Only once Defi is active: otherwise the switch reactivates the desktop's last app.
      // And once the target has its panel in the strip, so the desktop slides in laid out.
      if NSApplication.shared.isActive, let panel = panels[pending.windowID] {
        panel.orderIn(onSpaceOf: anchor)
        anchor.makeKeyAndOrderFront(nil)
      }
    }
    // Activation and Space switches land in no fixed order: try again until the panel holds the keyboard.
    guard pendingKey != nil, !retryScheduled else { return }
    retryScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
      MainActor.assumeIsolated {
        self?.retryScheduled = false
        self?.keyPendingPanel()
      }
    }
  }
  private var retryScheduled = false

  /// Monitors that may be showing a fullscreen Space now. Mid-switch, the desktop anchor still
  /// reads as on the active Space while the fullscreen window is already on screen, and the
  /// reverse on the way back: either one means a panel ordered now could land there.
  private func monitorsAwayFromDesktop(_ monitorIDs: Set<MonitorID>, showing: Set<MonitorID>) -> Set<MonitorID> {
    let now = ProcessInfo.processInfo.systemUptime
    for (monitorID, anchor) in anchors {
      guard !showing.contains(monitorID), !anchor.isOnActiveSpace else {
        anchorMismatchSince[monitorID] = nil
        continue
      }
      // No fullscreen window shows, yet the anchor is off the active Space for longer than any
      // switch takes: it was ordered in on a fullscreen Space. Order it in again on the desktop.
      let since = anchorMismatchSince[monitorID] ?? now
      anchorMismatchSince[monitorID] = since
      if now - since > 1 {
        anchor.orderOut(nil)
        anchor.orderBack(nil)
        anchorMismatchSince[monitorID] = nil
      }
    }
    return monitorIDs.filter { anchors[$0].map { !$0.isOnActiveSpace } == true || showing.contains($0) }
  }
  private var anchorMismatchSince: [MonitorID: TimeInterval] = [:]

  /// A panel ordered in mid-switch lands on the fullscreen Space: over the app there and missing
  /// from the desktop. Once that outlasts any switch, order it out; the desktop orders it in again.
  private func repairPanelsOnWrongSpace(away: Set<MonitorID>) {
    let now = ProcessInfo.processInfo.systemUptime
    for (windowID, panel) in panels {
      guard panel.isVisible, panel.isOnActiveSpace == away.contains(panel.monitorID) else {
        panelMismatchSince[windowID] = nil
        continue
      }
      let since = panelMismatchSince[windowID] ?? now
      panelMismatchSince[windowID] = since
      guard now - since > 1 else { continue }
      panel.orderOut()
      panelMismatchSince[windowID] = nil
      if !away.contains(panel.monitorID) { panel.orderIn() }
    }
    // Nothing may sync again soon: check once more after the grace.
    guard !panelMismatchSince.isEmpty, !panelRepairScheduled else { return }
    panelRepairScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.panelRepairScheduled = false
        let monitorIDs = Set(self.panels.values.map(\.monitorID))
        self.repairPanelsOnWrongSpace(away: self.monitorsAwayFromDesktop(monitorIDs,
          showing: monitorsShowingFullscreenSpace(self.fullscreenWindows))
          .union(self.suppressedMonitorIDs.filter { self.anchors[$0] == nil }))
      }
    }
  }
  private var panelMismatchSince: [WindowID: TimeInterval] = [:]
  private var panelRepairScheduled = false

  private func ensureAnchor(on monitorID: MonitorID) {
    guard anchors[monitorID] == nil, let screen = NSScreen.screens.first(where: {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint64Value
        == monitorID.rawValue
    }) else { return }
    let anchor = KeyPanel(
      contentRect: CGRect(x: screen.frame.minX, y: screen.frame.minY, width: 1, height: 1),
      // Activating, so the Space switch it causes keeps Defi active instead of the desktop's last app.
      styleMask: [.borderless], backing: .buffered, defer: false
    )
    anchor.isOpaque = false
    anchor.backgroundColor = .clear
    anchor.ignoresMouseEvents = true
    anchor.hasShadow = false
    anchor.collectionBehavior = [.ignoresCycle]
    anchor.hidesOnDeactivate = false
    anchor.isReleasedWhenClosed = false
    anchor.isExcludedFromWindowsMenu = true
    anchor.animationBehavior = .none
    // macOS may hand the keyboard back to the anchor after a switch: Return there still opens
    // the selected placeholder, and other keys are dropped as on the placeholder itself.
    anchor.onActivate = { [weak self] in
      guard let self, self.selectedPlaceholderID != nil else { return }
      self.activationHandler?(nil)
    }
    // Ordered in once from the desktop and never out, it stays on that Space.
    anchor.orderBack(nil)
    anchors[monitorID] = anchor
  }

  var visibleWindowIDs: Set<WindowID> {
    Set(panels.compactMap { $0.value.isVisible ? $0.key : nil })
  }

  var transparentSurfaceWindowIDs: Set<CGWindowID> {
    Set(panels.values.compactMap { $0.isVisible ? $0.windowID : nil })
      .union(anchors.values.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
  }

  var ownedSurfaceWindowID: WindowID? {
    transparentSurfaceWindowIDs.first.map {
      WindowID(rawValue: UInt64($0))
    }
  }

  @discardableResult
  func sync(
    _ placeholders: [NativeFullscreenPlaceholder],
    selectedWindowID: WindowID?,
    stackingWindowID: WindowID?,
    suppressedMonitorIDs: Set<MonitorID> = [],
    fullscreenWindows: [WindowID: pid_t] = [:],
    accentColor: UInt32
  ) -> Bool {
    self.fullscreenWindows = fullscreenWindows
    // The daemon learns of a Space switch a beat late, and a panel or anchor ordered in
    // meanwhile lands on the fullscreen Space: where an anchor exists it answers instead.
    let monitorIDs = Set(placeholders.map(\.monitorID))
    let screenIDs = Set(NSScreen.screens.compactMap {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { MonitorID(rawValue: $0.uint64Value) }
    })
    // One WindowServer list per sync: the keyboard hand-off below reads the same one.
    let showing = monitorsShowingFullscreenSpace(fullscreenWindows)
    let away = monitorsAwayFromDesktop(monitorIDs.union(screenIDs), showing: showing)
    let anchorless = suppressedMonitorIDs.filter { anchors[$0] == nil }
    // Every display showing its desktop gets an anchor, so a first fullscreen Space has a way back.
    for monitorID in screenIDs.subtracting(away).subtracting(anchorless) { ensureAnchor(on: monitorID) }
    let suppressedMonitorIDs = away.intersection(monitorIDs).union(anchorless)
    let desiredWindowIDs = Set(placeholders.map(\.windowID))
    let removedWindowIDs = panels.keys.filter {
      !desiredWindowIDs.contains($0)
    }
    for windowID in removedWindowIDs {
      panels.removeValue(forKey: windowID)?.close()
      livePreviewInFlight.remove(windowID)
      livePreviewLastAttempt[windowID] = nil
    }
    if !removedWindowIDs.isEmpty {
      nativeFullscreenLivePreviews.withLock { previews in
        for windowID in removedWindowIDs { previews[windowID] = nil }
      }
    }

    var surfacesChanged = !removedWindowIDs.isEmpty
    let onscreenHostWindowIDs: Set<WindowID> = placeholders.isEmpty
      ? []
      : Set((cgWindowInfoList() ?? []).compactMap { info in
          guard info.cgWindowLayer == 0, let id = info.cgWindowID else { return nil }
          return WindowID(rawValue: UInt64(id))
        })
    for placeholder in placeholders {
      let panel: NativeFullscreenPlaceholderPanel
      if let existing = panels[placeholder.windowID] {
        panel = existing
      } else {
        panel = NativeFullscreenPlaceholderPanel(
          placeholder: placeholder,
          onSelect: { [weak self] in self?.selectionHandler?(placeholder.windowID) },
          onActivate: { [weak self] in self?.activationHandler?($0) }
        )
        surfacesChanged = true
      }
      panels[placeholder.windowID] = panel
      let preview = nativeFullscreenPlaceholderPreview(for: placeholder.windowID)
      surfacesChanged = panel.sync(
        placeholder,
        selected: placeholder.windowID == selectedWindowID,
        stackingWindowID: stackingWindowID,
        coverHostWindow: onscreenHostWindowIDs.contains(placeholder.windowID),
        suppressed: suppressedMonitorIDs.contains(placeholder.monitorID),
        accentColor: accentColor,
        preview: preview?.image,
        previewStamp: preview?.stamp ?? 0
      ) || surfacesChanged
      if !suppressedMonitorIDs.contains(placeholder.monitorID) {
        refreshLivePreviewIfNeeded(
          for: placeholder.windowID,
          processID: fullscreenWindows[placeholder.windowID]
        )
      }
    }
    self.suppressedMonitorIDs = suppressedMonitorIDs
    repairPanelsOnWrongSpace(away: suppressedMonitorIDs)
    selectedPlaceholderID = selectedWindowID.flatMap { panels[$0] == nil ? nil : $0 }
    WindowCaptureCache.shared.setFullscreenDisplays(
      Set(suppressedMonitorIDs.compactMap { CGDirectDisplayID(exactly: $0.rawValue) }))
    if pendingKey != nil, pendingKey?.windowID != selectedWindowID { pendingKey = nil }
    if pendingKey != nil { keyPendingPanel(showing: showing) }
    return surfacesChanged
  }

  private var livePreviewInFlight: Set<WindowID> = []
  private var livePreviewLastAttempt: [WindowID: TimeInterval] = [:]

  /// Captures the live fullscreen window (or its WebKit/Chromium fullscreen surface) off the main
  /// thread when Screen Recording is granted, so the placeholder reflects the live video/app
  /// instead of a stale pre-fullscreen frame.
  private func refreshLivePreviewIfNeeded(for windowID: WindowID, processID: pid_t?) {
    guard RibbonProxyStore.shared.isAuthorized,
      let capture = ribbonProxySpawnedWindowCapture,
      !livePreviewInFlight.contains(windowID)
    else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if let last = livePreviewLastAttempt[windowID], now - last < 3.0 { return }
    livePreviewInFlight.insert(windowID)
    livePreviewLastAttempt[windowID] = now
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let captureID = fullscreenSurfaceWindowID(for: windowID, processID: processID)
        ?? CGWindowID(exactly: windowID.rawValue)
      let image = captureID.flatMap { capture([$0])?.first }
      let stamp = ProcessInfo.processInfo.systemUptime
      if let image {
        nativeFullscreenLivePreviews.withLock { $0[windowID] = (image, stamp) }
      }
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.livePreviewInFlight.remove(windowID)
          guard let image, let panel = self.panels[windowID] else { return }
          panel.updatePreview(image, stamp: stamp)
        }
      }
    }
  }

  func hide() {
    for panel in panels.values {
      panel.close()
    }
    panels.removeAll(keepingCapacity: true)
    livePreviewInFlight.removeAll()
    livePreviewLastAttempt.removeAll()
    nativeFullscreenLivePreviews.withLock { $0.removeAll() }
    anchors.values.forEach { $0.close() }
    anchors.removeAll()
  }
}

/// Finds a separate fullscreen surface window (such as WebKit's `WKFullScreenWindow` for YouTube)
/// owned by `processID` in a fullscreen Space, falling back to `windowID` itself.
private func fullscreenSurfaceWindowID(for windowID: WindowID, processID: pid_t?) -> CGWindowID? {
  guard let processID,
    let infos = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [NSDictionary]
  else { return nil }
  let originalID = CGWindowID(exactly: windowID.rawValue)
  var candidates: [WindowID] = []
  for info in infos {
    guard info.cgWindowLayer == 0,
      info.cgWindowOwnerPID == processID,
      let number = info.cgWindowID,
      number != originalID,
      let frame = info.cgWindowBounds,
      frame.width >= 320, frame.height >= 200
    else { continue }
    candidates.append(WindowID(rawValue: UInt64(number)))
  }
  guard !candidates.isEmpty,
    let inFullscreen = SkyLightSpaceObserver.live.fullscreenWindowIDs(among: Set(candidates)),
    let match = candidates.first(where: { inFullscreen.contains($0) })
  else { return nil }
  return CGWindowID(exactly: match.rawValue)
}

/// Monitors whose active Space is one of these fullscreen windows' Spaces. Some apps show their
/// fullscreen content in another window: with `matchingProcess`, one of theirs covering a display counts.
/// `nil` readers use the live WindowServer lists; tests inject them.
func monitorsShowingFullscreenSpace(
  _ windows: [WindowID: pid_t],
  matchingProcess: Bool = true,
  cgWindowInfos: [NSDictionary]? = nil,
  spaceObserver: SkyLightSpaceObserver? = nil,
  displayIDs: Set<MonitorID>? = nil
) -> Set<MonitorID> {
  // The Space type names a fullscreen display on frame 0, even before a snapshot lists its window.
  let spaceFullscreenDisplays = matchingProcess
    ? ((spaceObserver ?? .live).fullscreenDisplayIDs(among: displayIDs ?? activeDisplayIDs()) ?? [])
    : []
  guard !windows.isEmpty else { return spaceFullscreenDisplays }
  let surfaces = monitorsShowingFullscreenSurfaces(
    windows, matchingProcess: matchingProcess, cgWindowInfos: cgWindowInfos ?? cgWindowInfoList() ?? [])
  return surfaces.union(spaceFullscreenDisplays)
}

private func monitorsShowingFullscreenSurfaces(
  _ windows: [WindowID: pid_t],
  matchingProcess: Bool,
  cgWindowInfos: [NSDictionary]
) -> Set<MonitorID> {
  let ids = Set(windows.keys.compactMap { CGWindowID(exactly: $0.rawValue) })
  let processIDs = matchingProcess ? Set(windows.values) : []
  return Set(cgWindowInfos.compactMap { info -> MonitorID? in
    guard let number = info.cgWindowID, let frame = info.cgWindowBounds else { return nil }
    var display: CGDirectDisplayID = 0, count: UInt32 = 0
    guard CGGetDisplaysWithPoint(CGPoint(x: frame.midX, y: frame.midY), 1, &display, &count) == .success,
      count == 1 else { return nil }
    let surface = info.cgWindowLayer == 0
      && info.cgWindowOwnerPID.map(processIDs.contains) == true
      && frame.integral == CGDisplayBounds(display).integral
    return ids.contains(number) || surface ? MonitorID(rawValue: UInt64(display)) : nil
  })
}

@MainActor
private final class NativeFullscreenPlaceholderPanel {
  private let panel: KeyPanel
  private let placeholderView: NativeFullscreenPlaceholderView
  private var placeholder: NativeFullscreenPlaceholder
  private var stackingWindowID: WindowID?
  private var orderedIn = false

  var isVisible: Bool { orderedIn }

  var windowID: CGWindowID? {
    panel.windowNumber > 0 ? CGWindowID(panel.windowNumber) : nil
  }

  init(
    placeholder: NativeFullscreenPlaceholder,
    onSelect: @escaping () -> Void,
    onActivate: @escaping (WindowID?) -> Void
  ) {
    self.placeholder = placeholder
    placeholderView = NativeFullscreenPlaceholderView(
      appID: placeholder.appID,
      title: placeholder.title
    )
    // A click selects the slot like a click on a window; a double-click opens it as Return does.
    placeholderView.onClick = { clickCount in
      switch clickCount {
      case 1: onSelect()
      case 2: onActivate(placeholder.windowID)
      default: break
      }
    }
    panel = KeyPanel(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.onActivate = { onActivate(nil) }
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.sharingType = .readOnly
    panel.level = .normal
    // Not on all Spaces: that includes fullscreen ones. Sync orders it in only from the desktop.
    panel.collectionBehavior = [.ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isExcludedFromWindowsMenu = true
    panel.animationBehavior = .none
    panel.contentView = placeholderView
  }

  func sync(
    _ placeholder: NativeFullscreenPlaceholder,
    selected: Bool,
    stackingWindowID: WindowID?,
    coverHostWindow: Bool = false,
    suppressed: Bool,
    accentColor: UInt32,
    preview: CGImage?,
    previewStamp: TimeInterval
  ) -> Bool {
    let wasVisible = isVisible
    let target = appKitRect(for: placeholder.frame)
    if panel.frame != target { panel.setFrame(target, display: false) }
    if self.placeholder.appID != placeholder.appID
      || self.placeholder.title != placeholder.title
    {
      placeholderView.update(appID: placeholder.appID, title: placeholder.title)
    }
    placeholderView.updateAppearance(selected: selected, accentColor: accentColor)
    placeholderView.updatePreview(preview, stamp: previewStamp)
    self.placeholder = placeholder
    desiredStackingWindowID = stackingWindowID
    desiredCoverHostWindow = coverHostWindow
    // While a fullscreen Space shows, nothing is ordered in: it would land there. Panels
    // already in stay on the desktop, out of sight, ready for the way back; ordering them out
    // mid-switch showed the wallpaper in their slots.
    if suppressed { return false }
    if !orderedIn || self.stackingWindowID != stackingWindowID || self.coveringHostWindow != coverHostWindow {
      if coverHostWindow {
        // WebKit HTML5 fullscreen keeps its host browser window ("Click to Exit Full Screen")
        // visible on the desktop Space: cover it with the glass placeholder card.
        panel.order(.above, relativeTo: Int(placeholder.windowID.rawValue))
      } else if let stackingWindowID {
        panel.order(.below, relativeTo: Int(stackingWindowID.rawValue))
      } else {
        panel.orderBack(nil)
      }
      self.stackingWindowID = stackingWindowID
      self.coveringHostWindow = coverHostWindow
      orderedIn = true
    }
    return isVisible != wasVisible
  }

  var isKey: Bool { panel.isKeyWindow }
  var monitorID: MonitorID { placeholder.monitorID }

  private var desiredStackingWindowID: WindowID?
  private var desiredCoverHostWindow = false
  private var coveringHostWindow = false

  func updatePreview(_ preview: CGImage?, stamp: TimeInterval) {
    placeholderView.updatePreview(preview, stamp: stamp)
  }

  func orderIn() {
    guard !orderedIn else { return }
    if desiredCoverHostWindow {
      panel.order(.above, relativeTo: Int(placeholder.windowID.rawValue))
    } else if let desiredStackingWindowID {
      panel.order(.below, relativeTo: Int(desiredStackingWindowID.rawValue))
    } else {
      panel.orderBack(nil)
    }
    stackingWindowID = desiredStackingWindowID
    coveringHostWindow = desiredCoverHostWindow
    orderedIn = true
  }

  /// Ordered in from a fullscreen Space, a panel would land there; as a child it joins the desktop
  /// anchor's Space instead, so the strip slides in laid out. The next sync stacks it.
  func orderIn(onSpaceOf anchor: NSWindow) {
    guard !orderedIn else { return }
    anchor.addChildWindow(panel, ordered: .above)
    anchor.removeChildWindow(panel)
    stackingWindowID = nil
    orderedIn = true
  }

  var isOnActiveSpace: Bool { panel.isOnActiveSpace }

  func orderOut() {
    panel.orderOut(nil)
    orderedIn = false
  }

  func makeKey() {
    guard orderedIn else { return }
    panel.makeKey()
  }

  func close() {
    panel.orderOut(nil)
    panel.close()
  }

  private func appKitRect(for frame: Rect) -> CGRect {
    let mainTop = NSScreen.screens.first?.frame.maxY ?? 0
    return CGRect(
      x: frame.x,
      y: mainTop - frame.y - frame.height,
      width: frame.width,
      height: frame.height
    )
  }
}

/// Takes keys without activating Defi: Return opens the fullscreen window, every other key is dropped.
private final class KeyPanel: NSPanel {
  var onActivate: (() -> Void)?

  override var canBecomeKey: Bool { true }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 36 || event.keyCode == 76 { onActivate?() }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool { true }
}

@MainActor
private final class NativeFullscreenPlaceholderView: NSView {
  private var appID: String
  private var title: String
  private var selected = false
  private var accentColor: UInt32 = 0
  private var preview: CGImage?
  private var previewStamp: TimeInterval = 0
  var onClick: ((Int) -> Void)?

  init(appID: String, title: String) {
    self.appID = appID
    self.title = title
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    update(appID: appID, title: title)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  override var wantsUpdateLayer: Bool { true }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    // A modified click is not a selection, as on managed windows.
    guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return }
    onClick?(event.clickCount)
  }

  // The same picture the overlay carries during motions, so the handoff is invisible.
  override func updateLayer() {
    layer?.contents = nativeFullscreenPlaceholderImage(appID: appID, title: title, size: bounds.size,
      scale: window?.backingScaleFactor ?? 2, selected: selected, accentColor: accentColor, preview: preview)
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsDisplay = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsDisplay = true
  }

  func update(appID: String, title: String) {
    self.appID = appID
    self.title = title
    needsDisplay = true
    let appName = nativeFullscreenPlaceholderAppName(appID)
    toolTip = title.isEmpty ? appName : title
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(
      title.isEmpty
        ? "\(appName), macOS Full Screen"
        : "\(appName), \(title), macOS Full Screen"
    )
  }

  func updateAppearance(selected: Bool, accentColor: UInt32) {
    guard self.selected != selected || self.accentColor != accentColor else { return }
    setAccessibilityHelp(selected ? nativeFullscreenPlaceholderHint : nil)
    self.selected = selected
    self.accentColor = accentColor
    needsDisplay = true
  }

  /// Captures refresh on their own cadence: only a newer picture, never a bare sync, redraws.
  func updatePreview(_ preview: CGImage?, stamp: TimeInterval) {
    guard previewStamp != stamp else { return }
    self.preview = preview
    previewStamp = stamp
    needsDisplay = true
  }
}

private struct PlaceholderAppIdentity: @unchecked Sendable {
  let name: String
  let icon: NSImage?
}

private let placeholderAppIdentities = Mutex<[String: PlaceholderAppIdentity]>([:])

// LaunchServices lookups cost milliseconds; a placeholder redraws on every selection change.
private func placeholderAppIdentity(_ appID: String) -> PlaceholderAppIdentity {
  if let cached = placeholderAppIdentities.withLock({ $0[appID] }) { return cached }
  let application = NSRunningApplication.runningApplications(withBundleIdentifier: appID).first
  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID)
  let identity = PlaceholderAppIdentity(
    name: application?.localizedName ?? url?.deletingPathExtension().lastPathComponent ?? appID,
    icon: application?.icon ?? url.map { NSWorkspace.shared.icon(forFile: $0.path) })
  placeholderAppIdentities.withLock { $0[appID] = identity }
  return identity
}

private func nativeFullscreenPlaceholderAppName(_ appID: String) -> String {
  placeholderAppIdentity(appID).name
}

private let nativeFullscreenLivePreviews = Mutex<[WindowID: (image: CGImage, stamp: TimeInterval)]>([:])

/// The latest captured picture of a fullscreen window, for its placeholder and its ribbon
/// proxy: both add it under the same stamp, so they draw the exact same frame.
func nativeFullscreenPlaceholderPreview(for windowID: WindowID) -> (image: CGImage, stamp: TimeInterval)? {
  guard RibbonProxyStore.shared.isAuthorized else { return nil }
  let live = nativeFullscreenLivePreviews.withLock { $0[windowID] }
  let stored = WindowCaptureStore.shared.picture(windowID).flatMap { picture in
    picture.image.map { ($0, picture.capturedAt) }
  }
  switch (live, stored) {
  case let (l?, s?): return l.stamp >= s.1 ? l : s
  case let (l?, nil): return l
  case let (nil, s?): return s
  case (nil, nil): return nil
  }
}

private let nativeFullscreenPlaceholderBlurContext = CIContext(options: [.cacheIntermediates: false])

/// The placeholder card: drawn by Defi, so the overlay never needs to capture it.
func nativeFullscreenPlaceholderImage(appID: String, title: String, size: CGSize, scale: CGFloat,
  selected: Bool, accentColor: UInt32, preview: CGImage? = nil) -> CGImage? {
  let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
  guard width > 0, height > 0,
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
  else { return nil }
  context.scaleBy(x: scale, y: scale)
  let previous = NSGraphicsContext.current
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  defer { NSGraphicsContext.current = previous }

  let bounds = CGRect(origin: .zero, size: size)
  let cornerRadius: CGFloat = 12
  context.saveGState()
  context.addPath(CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius,
    transform: nil))
  context.clip()
  if let preview, let backdrop = nativeFullscreenPlaceholderBackdrop(preview, size: size) {
    context.interpolationQuality = .medium
    context.draw(backdrop, in: bounds)
    drawPlaceholderPreviewScrim(context, in: bounds)
  } else {
    drawPlaceholderSurface(context, in: bounds)
  }
  drawPlaceholderBadge(context, appID: appID, title: title, in: bounds, selected: selected)
  context.restoreGState()

  let borderWidth: CGFloat = selected ? 2 : 1
  context.addPath(CGPath(
    roundedRect: bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2),
    cornerWidth: cornerRadius - borderWidth / 2, cornerHeight: cornerRadius - borderWidth / 2,
    transform: nil))
  context.setLineWidth(borderWidth)
  context.setStrokeColor(
    (selected ? srgbNSColor(argb: accentColor, alpha: 1) : NSColor.white.withAlphaComponent(0.14)).cgColor)
  context.strokePath()
  return context.makeImage()
}

/// A window capture, aspect-filled, downscaled and blurred: a quarter-megapixel blur stays
/// cheap next to the card it fills.
private func nativeFullscreenPlaceholderBackdrop(_ image: CGImage, size: CGSize) -> CGImage? {
  let aspect = size.width / max(size.height, 1)
  var crop = CGRect(x: 0, y: 0, width: image.width, height: image.height)
  if CGFloat(image.width) / CGFloat(image.height) > aspect {
    crop.size.width = CGFloat(image.height) * aspect
    crop.origin.x = (CGFloat(image.width) - crop.width) / 2
  } else {
    crop.size.height = CGFloat(image.width) / aspect
    crop.origin.y = (CGFloat(image.height) - crop.height) / 2
  }
  guard let fill = image.cropping(to: crop.integral.intersection(
    CGRect(x: 0, y: 0, width: image.width, height: image.height))) else { return nil }
  let shrink = min(1, 320 / Double(max(fill.width, fill.height)))
  let width = max(Int((Double(fill.width) * shrink).rounded()), 1)
  let height = max(Int((Double(fill.height) * shrink).rounded()), 1)
  guard let small = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
  else { return nil }
  small.interpolationQuality = .medium
  small.draw(fill, in: CGRect(x: 0, y: 0, width: width, height: height))
  guard let downscaled = small.makeImage() else { return nil }
  let source = CIImage(cgImage: downscaled)
  let blurred = source.clampedToExtent()
    .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: Double(width) / 26])
    .cropped(to: source.extent)
  return nativeFullscreenPlaceholderBlurContext.createCGImage(blurred, from: source.extent)
}

private func drawVerticalGradient(_ context: CGContext, in rect: CGRect, colors: [CGColor]) {
  guard let space = CGColorSpace(name: CGColorSpace.sRGB),
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)
  else { return }
  context.saveGState()
  context.clip(to: rect)
  context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.maxY),
    end: CGPoint(x: rect.midX, y: rect.minY), options: [])
  context.restoreGState()
}

private func drawRadialGlow(_ context: CGContext, in rect: CGRect, color: CGColor, radius: CGFloat) {
  guard let space = CGColorSpace(name: CGColorSpace.sRGB),
    let clear = color.copy(alpha: 0),
    let gradient = CGGradient(colorsSpace: space, colors: [color, clear] as CFArray, locations: [0, 1])
  else { return }
  let center = CGPoint(x: rect.midX, y: rect.midY)
  context.saveGState()
  context.clip(to: rect)
  context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
    endRadius: radius, options: [])
  context.restoreGState()
}

/// Without Screen Recording: a lit dark surface rather than a flat slab, so the card reads
/// as glass in front of the desktop even with nothing to show behind it.
private func drawPlaceholderSurface(_ context: CGContext, in bounds: CGRect) {
  context.setFillColor(CGColor(srgbRed: 16 / 255, green: 17 / 255, blue: 23 / 255, alpha: 1))
  context.fill(bounds)
  drawVerticalGradient(context, in: bounds, colors: [
    CGColor(srgbRed: 25 / 255, green: 27 / 255, blue: 34 / 255, alpha: 1),
    CGColor(srgbRed: 16 / 255, green: 17 / 255, blue: 23 / 255, alpha: 1),
  ])
  drawRadialGlow(context, in: bounds, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.06),
    radius: max(bounds.width, bounds.height) * 0.42)
}

private func drawPlaceholderPreviewScrim(_ context: CGContext, in bounds: CGRect) {
  drawVerticalGradient(context, in: bounds, colors: [
    CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.62),
    CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55),
    CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.48),
  ])
  drawRadialGlow(context, in: bounds, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.13),
    radius: max(bounds.width, bounds.height) * 0.4)
}

/// A frosted pill over the backdrop: icon, title, status and, when selected, a keycap.
private func drawPlaceholderBadge(_ context: CGContext, appID: String, title: String, in bounds: CGRect,
  selected: Bool) {
  let identity = placeholderAppIdentity(appID)
  let icon = identity.icon ?? NSImage(named: NSImage.applicationIconName)
  let paragraph = NSMutableParagraphStyle()
  paragraph.alignment = .center
  paragraph.lineBreakMode = .byTruncatingTail
  let titleText = NSAttributedString(string: title.isEmpty ? identity.name : title, attributes: [
    .font: NSFont.systemFont(ofSize: 16, weight: .semibold), .foregroundColor: NSColor.white,
    .paragraphStyle: paragraph,
  ])
  let statusColor = NSColor.white.withAlphaComponent(0.72)
  let statusText = NSAttributedString(string: "Full Screen", attributes: [
    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: statusColor, .paragraphStyle: paragraph,
  ])
  let keyText = NSAttributedString(string: "↩  Open", attributes: [
    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
    .foregroundColor: NSColor.white.withAlphaComponent(0.92), .paragraphStyle: paragraph,
  ])
  let symbol = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)?
    .withSymbolConfiguration(
      NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        .applying(NSImage.SymbolConfiguration(paletteColors: [statusColor])))

  let iconSide: CGFloat = 56
  let horizontalPadding: CGFloat = 26, verticalPadding: CGFloat = 20
  let keycapHeight: CGFloat = 24
  let maximumPillWidth = max(min(bounds.width - 28, 420), 1)
  let maximumPillHeight = max(bounds.height - 28, 1)
  let maximumTextWidth = max(maximumPillWidth - 2 * horizontalPadding, 24)
  let titleSize = titleText.size(), statusSize = statusText.size()
  let symbolSize = symbol?.size ?? .zero
  let statusWidth = statusSize.width + (symbol == nil ? 0 : symbolSize.width + 6)
  let keyWidth = selected ? keyText.size().width + 22 : 0
  let contentWidth = min(max(iconSide, min(titleSize.width, maximumTextWidth), statusWidth, keyWidth),
    maximumTextWidth)
  let pillWidth = min(contentWidth + 2 * horizontalPadding, maximumPillWidth)
  let titleHeight = ceil(titleSize.height)
  let statusHeight = ceil(max(statusSize.height, symbolSize.height))
  let pillHeight = min(verticalPadding * 2 + iconSide + 12 + titleHeight + 6 + statusHeight
    + (selected ? 12 + keycapHeight : 0), maximumPillHeight)
  let pillRect = CGRect(x: ((bounds.width - pillWidth) / 2).rounded(),
    y: ((bounds.height - pillHeight) / 2).rounded(), width: pillWidth, height: pillHeight)
  let pillRadius = min(20, pillHeight / 2)
  let pill = CGPath(roundedRect: pillRect, cornerWidth: pillRadius, cornerHeight: pillRadius, transform: nil)

  context.saveGState()
  context.setShadow(offset: CGSize(width: 0, height: -6), blur: 22,
    color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.32))
  context.addPath(pill)
  context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.18))
  context.fillPath()
  context.restoreGState()

  // The smoky base keeps white text crisp over a bright picture behind the glass.
  context.addPath(pill)
  context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.09))
  context.fillPath()

  context.saveGState()
  context.addPath(pill)
  context.clip()
  drawVerticalGradient(context, in: pillRect, colors: [
    CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.05),
    CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
  ])
  context.restoreGState()

  // Top-lit inner stroke: bright along the upper edge, fading toward the bottom.
  context.saveGState()
  context.addPath(pill)
  context.setLineWidth(1)
  context.replacePathWithStrokedPath()
  context.clip()
  drawVerticalGradient(context, in: pillRect, colors: [
    CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.24),
    CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08),
  ])
  context.restoreGState()

  context.saveGState()
  context.addPath(pill)
  context.clip()
  let textWidth = max(pillWidth - 2 * horizontalPadding, 1)
  var top = pillRect.maxY - verticalPadding
  let iconRect = CGRect(x: (pillRect.midX - iconSide / 2).rounded(), y: top - iconSide,
    width: iconSide, height: iconSide)
  if let icon {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -3), blur: 10,
      color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.36))
    icon.draw(in: iconRect)
    context.restoreGState()
  }
  top -= iconSide + 12
  titleText.draw(with: CGRect(x: pillRect.minX + horizontalPadding, y: top - titleHeight,
    width: textWidth, height: titleHeight), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
  top -= titleHeight + 6
  var x = (pillRect.midX - statusWidth / 2).rounded()
  let statusY = top - statusHeight
  if let symbol {
    symbol.draw(in: CGRect(x: x, y: statusY + (statusHeight - symbolSize.height) / 2,
      width: symbolSize.width, height: symbolSize.height))
    x += symbolSize.width + 6
  }
  statusText.draw(with: CGRect(x: x, y: statusY, width: statusSize.width + 1, height: statusHeight),
    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
  top -= statusHeight
  if selected {
    top -= 12
    let keycapWidth = min(keyWidth, textWidth)
    let keycapRect = CGRect(x: (pillRect.midX - keycapWidth / 2).rounded(), y: top - keycapHeight,
      width: keycapWidth, height: keycapHeight)
    context.addPath(CGPath(roundedRect: keycapRect, cornerWidth: 7, cornerHeight: 7, transform: nil))
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12))
    context.fillPath()
    context.addPath(CGPath(roundedRect: keycapRect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6.5,
      cornerHeight: 6.5, transform: nil))
    context.setLineWidth(1)
    context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22))
    context.strokePath()
    keyText.draw(with: CGRect(x: keycapRect.minX, y: keycapRect.minY + (keycapHeight - ceil(keyText.size().height)) / 2,
      width: keycapRect.width, height: ceil(keyText.size().height)), options: [.usesLineFragmentOrigin])
  }
  context.restoreGState()
}
