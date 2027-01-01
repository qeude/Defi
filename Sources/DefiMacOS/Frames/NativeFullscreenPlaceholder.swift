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

let nativeFullscreenPlaceholderHint = String(localized: "Press Return to open")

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
  private let readWindows: () -> [NSDictionary]
  private var windowsRead: (at: TimeInterval, infos: [NSDictionary])?

  init(readWindows: @escaping () -> [NSDictionary] = { cgWindowInfoList() ?? [] }) {
    self.readWindows = readWindows
  }

  /// The windows on screen, read once for a command's layout, its focus and Defi's activation: each read
  /// waits for WindowServer, busy with the motion that command started.
  func onScreenWindows() -> [NSDictionary] {
    let now = ProcessInfo.processInfo.systemUptime
    if let windowsRead, now - windowsRead.at < 0.1 { return windowsRead.infos }
    let infos = readWindows()
    windowsRead = (ProcessInfo.processInfo.systemUptime, infos)
    return infos
  }

  /// The selected placeholder takes the keyboard, so Return reaches it instead of the window left behind.
  /// `leavingFullscreenSpace` is an explicit request to go back from the window's own Space.
  func focus(_ windowID: WindowID, leavingFullscreenSpace: Bool = false) {
    // Without a handler Return opens nothing.
    guard activationHandler != nil else { return }
    // On its own Space, a refocus must not pull the user out, nor let an older request do it.
    guard leavingFullscreenSpace || monitorsShowingFullscreenSpace([windowID: 0], matchingProcess: false,
      cgWindowInfos: onScreenWindows()).isEmpty else {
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
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.windowsRead = nil
            self?.keyPendingPanel()
          }
        },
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
    let showing = knownShowing ?? monitorsShowingFullscreenSpace(fullscreenWindows, cgWindowInfos: onScreenWindows())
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

  /// Leaves the fullscreen Space on this display for its desktop when nothing there takes focus,
  /// such as an empty workspace. Defi activates first, or the switch reactivates the desktop's last app.
  func leaveFullscreenSpace(on monitorID: MonitorID) {
    let request = cancelLeavingFullscreenSpace(on: monitorID)
    leaveFullscreenSpace(on: monitorID, request: request, requestedAt: ProcessInfo.processInfo.systemUptime)
  }

  /// A newer workspace switch on the display overrides a leave still waiting for Defi to activate.
  @discardableResult
  func cancelLeavingFullscreenSpace(on monitorID: MonitorID) -> Int {
    leaveRequests[monitorID, default: 0] &+= 1
    return leaveRequests[monitorID]!
  }
  private var leaveRequests: [MonitorID: Int] = [:]

  private func leaveFullscreenSpace(on monitorID: MonitorID, request: Int, requestedAt: TimeInterval) {
    guard request == leaveRequests[monitorID], let anchor = anchors[monitorID],
      ProcessInfo.processInfo.systemUptime - requestedAt < 2,
      !monitorsShowingFullscreenSpace(fullscreenWindows).isDisjoint(with: [monitorID])
    else { return }
    guard NSApplication.shared.isActive else {
      AXUIElementSetAttributeValue(
        AXUIElementCreateApplication(getpid()), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
        MainActor.assumeIsolated { self?.leaveFullscreenSpace(on: monitorID, request: request, requestedAt: requestedAt) }
      }
      return
    }
    anchor.makeKeyAndOrderFront(nil)
  }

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
    videoWindowHosts: [WindowID: WindowID] = [:],
    accentColor: UInt32
  ) -> Bool {
    self.fullscreenWindows = fullscreenWindows
    // The daemon learns of a Space switch a beat late, and a panel or anchor ordered in
    // meanwhile lands on the fullscreen Space: where an anchor exists it answers instead.
    let monitorIDs = Set(placeholders.map(\.monitorID))
    let screenIDs = Set(NSScreen.screens.compactMap {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { MonitorID(rawValue: $0.uint64Value) }
    })
    let onScreen = placeholders.isEmpty && fullscreenWindows.isEmpty ? [] : onScreenWindows()
    let showing = monitorsShowingFullscreenSpace(fullscreenWindows, cgWindowInfos: onScreen)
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
      panelMismatchSince[windowID] = nil
    }
    NativeFullscreenPlaceholderCards.shared.keep(only: desiredWindowIDs.union(fullscreenWindows.keys))
    for monitorID in anchors.keys where !screenIDs.contains(monitorID) {
      anchors.removeValue(forKey: monitorID)?.close()
      anchorMismatchSince[monitorID] = nil
      leaveRequests[monitorID] = nil
    }

    var surfacesChanged = !removedWindowIDs.isEmpty
    let onscreenHostWindowIDs = Set(onScreen.compactMap { info -> WindowID? in
      guard info.cgWindowLayer == 0, let id = info.cgWindowID else { return nil }
      return WindowID(rawValue: UInt64(id))
    })
    let returnedWindowIDs = placeholders.isEmpty ? [] : returnedFullscreenWindowIDs(
      among: Dictionary(placeholders.map { ($0.windowID, $0.monitorID) }, uniquingKeysWith: { $1 }),
      videoWindowHosts: videoWindowHosts, cgWindowInfos: onScreen)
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
      surfacesChanged = panel.sync(
        placeholder,
        selected: placeholder.windowID == selectedWindowID,
        stackingWindowID: stackingWindowID,
        coverHostWindow: onscreenHostWindowIDs.contains(placeholder.windowID),
        suppressed: suppressedMonitorIDs.contains(placeholder.monitorID)
          || returnedWindowIDs.contains(placeholder.windowID),
        accentColor: accentColor
      ) || surfacesChanged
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

  func hide() {
    for panel in panels.values {
      panel.close()
    }
    panels.removeAll(keepingCapacity: true)
    panelMismatchSince = [:]
    anchorMismatchSince = [:]
    anchors.values.forEach { $0.close() }
    anchors.removeAll()
    NativeFullscreenPlaceholderCards.shared.keep(only: [])
  }
}

/// Fullscreen windows already back on the desktop, before a snapshot tells: their card would show over them.
/// A browser playing a video in a window of its own stays on the desktop meanwhile, under its card.
func returnedFullscreenWindowIDs(
  among monitorIDs: [WindowID: MonitorID],
  videoWindowHosts: [WindowID: WindowID],
  cgWindowInfos: [NSDictionary],
  displayFrame: (MonitorID) -> CGRect = { CGDisplayBounds(CGDirectDisplayID($0.rawValue)) },
  spaceObserver: SkyLightSpaceObserver = .live
) -> Set<WindowID> {
  let onDesktop = Set(cgWindowInfos.compactMap { info -> WindowID? in
    guard info.cgWindowLayer == 0, let number = info.cgWindowID, let frame = info.cgWindowBounds,
      let monitorID = monitorIDs[WindowID(rawValue: UInt64(number))]
    else { return nil }
    let display = displayFrame(monitorID)
    // Covering its display, or sliding out with its Space, the window is still fullscreen.
    let fullscreen = abs(frame.width - display.width) <= 2 && frame.height >= display.height * 0.8
      && (abs(frame.minX - display.minX) > 2 || abs(frame.height - display.height) <= 2)
    return fullscreen ? nil : WindowID(rawValue: UInt64(number))
  })
  guard !onDesktop.isEmpty else { return [] }
  let videoWindowIDs = Set(videoWindowHosts.filter { onDesktop.contains($0.value) }.keys)
  guard let playing = spaceObserver.fullscreenWindowIDs(among: videoWindowIDs) else {
    return onDesktop.subtracting(videoWindowHosts.values)
  }
  return onDesktop.subtracting(playing.compactMap { videoWindowHosts[$0] })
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
    let displayBounds = CGDisplayBounds(display)
    let matchesDisplaySize = info.cgWindowLayer == 0
      && abs(frame.width - displayBounds.width) <= 2
      && abs(frame.height - displayBounds.height) <= 2
    let coversDisplay = info.cgWindowLayer == 0
      && frame.integral == displayBounds.integral
    let surface = coversDisplay && info.cgWindowOwnerPID.map(processIDs.contains) == true
    return (ids.contains(number) && matchesDisplaySize) || surface ? MonitorID(rawValue: UInt64(display)) : nil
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
      windowID: placeholder.windowID,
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
    accentColor: UInt32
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
  private let windowID: WindowID
  private var appID: String
  private var title: String
  private var selected = false
  private var accentColor: UInt32 = 0
  var onClick: ((Int) -> Void)?

  init(windowID: WindowID, appID: String, title: String) {
    self.windowID = windowID
    self.appID = appID
    self.title = title
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    layer?.addSublayer(badge)
    update(appID: appID, title: title)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  private let badge = CALayer()

  override var wantsUpdateLayer: Bool { true }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    // A modified click is not a selection, as on managed windows.
    guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return }
    onClick?(event.clickCount)
  }

  // The same card the overlay carries during motions, so the handoff is invisible.
  override func updateLayer() {
    guard let layer, let card = NativeFullscreenPlaceholderCards.shared.card(appID: appID, title: title,
      size: bounds.size, scale: window?.backingScaleFactor ?? 2, accentColor: accentColor, for: windowID,
      selected: selected) else { return }
    withoutCAAnimation {
      card.dress(layer, badge: badge)
      badge.frame = nativeFullscreenBadgeFrame(badge.bounds.size, in: bounds.size)
    }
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
        ? String(localized: "\(appName), macOS Full Screen")
        : String(localized: "\(appName), \(title), macOS Full Screen")
    )
  }

  func updateAppearance(selected: Bool, accentColor: UInt32) {
    guard self.selected != selected || self.accentColor != accentColor else { return }
    setAccessibilityHelp(selected ? nativeFullscreenPlaceholderHint : nil)
    self.selected = selected
    self.accentColor = accentColor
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

/// A slot's card, drawn by Defi so the overlay never captures it. Only its badge is a bitmap at full resolution:
/// one of the whole slot took 73 ms and 52 MiB on a 5K display, for each look and each size.
struct NativeFullscreenPlaceholderCard: @unchecked Sendable {
  /// The lit background, small enough to redraw for any size: the compositor stretches it.
  let surface: CGImage
  let badge: CGImage
  let scale: CGFloat
  let selected: Bool
  let accentColor: UInt32

  func dress(_ card: CALayer, badge layer: CALayer) {
    if card.contents as AnyObject? !== surface { card.contents = surface }
    card.contentsGravity = .resize
    card.cornerRadius = 12
    card.masksToBounds = true
    card.borderWidth = selected ? 2 : 1
    card.borderColor = selected ? srgbCGColor(argb: accentColor, alpha: 1) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
    if layer.contents as AnyObject? !== badge { layer.contents = badge }
    layer.contentsScale = scale
    layer.bounds.size = CGSize(width: CGFloat(badge.width) / scale, height: CGFloat(badge.height) / scale)
  }
}

/// The badge's room for its icon's shadow, on every side.
private let placeholderBadgePadding: CGFloat = 20

/// Centered on whole points, so its text stays sharp.
func nativeFullscreenBadgeFrame(_ badge: CGSize, in size: CGSize) -> CGRect {
  CGRect(x: ((size.width - badge.width) / 2).rounded(), y: ((size.height - badge.height) / 2).rounded(),
    width: badge.width, height: badge.height)
}

/// The cards, shared by the strip's panels and the overlay that carries them in motions. A window keeps both looks
/// of its badge, selected and not, as long as it is in native fullscreen: neither a selection nor a switch to
/// another workspace and back draws anything.
final class NativeFullscreenPlaceholderCards: Sendable {
  private struct Badge: Equatable {
    let appID: String, title: String, width: CGFloat, scale: CGFloat
  }
  private struct Entry: @unchecked Sendable {
    var badge: Badge?
    var looks: [Bool: CGImage] = [:]
    var surface: (size: CGSize, image: CGImage)?
  }

  static let shared = NativeFullscreenPlaceholderCards()
  private let entries = Mutex<[WindowID: Entry]>([:])

  func card(appID: String, title: String, size: CGSize, scale: CGFloat, accentColor: UInt32, for windowID: WindowID,
    selected: Bool) -> NativeFullscreenPlaceholderCard? {
    // AppKit rounds a panel's size up to whole points: rounded alike, a slot's layout size gives the same card.
    let size = CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    guard size.width > 0, size.height > 0 else { return nil }
    let wanted = Badge(appID: appID, title: title, width: max(min(size.width - 48, 420), 1), scale: scale)
    return entries.withLock { entries in
      var entry = entries[windowID] ?? Entry()
      if entry.badge != wanted { (entry.badge, entry.looks) = (wanted, [:]) }
      if entry.surface?.size != size { entry.surface = nativeFullscreenPlaceholderSurface(size).map { (size, $0) } }
      if entry.looks[selected] == nil {
        entry.looks[selected] = nativeFullscreenPlaceholderBadge(appID: appID, title: title, width: wanted.width,
          scale: scale, selected: selected)
      }
      entries[windowID] = entry
      guard let surface = entry.surface?.image, let badge = entry.looks[selected] else { return nil }
      return NativeFullscreenPlaceholderCard(surface: surface, badge: badge, scale: scale, selected: selected,
        accentColor: accentColor)
    }
  }

  func keep(only windowIDs: Set<WindowID>) {
    entries.withLock { $0 = $0.filter { windowIDs.contains($0.key) } }
  }
}

private func placeholderContext(_ size: CGSize, scale: CGFloat) -> CGContext? {
  let context = CGContext(data: nil, width: Int((size.width * scale).rounded(.up)),
    height: Int((size.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
  context?.scaleBy(x: scale, y: scale)
  return context
}

/// Gradients only, so an eighth of the size loses nothing.
private func nativeFullscreenPlaceholderSurface(_ size: CGSize) -> CGImage? {
  guard let context = placeholderContext(size, scale: 1.0 / 8) else { return nil }
  drawPlaceholderSurface(context, in: CGRect(x: 0, y: 0, width: size.width + 8, height: size.height + 8))
  return context.makeImage()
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

/// Icon, title, status and, when selected, a Return keycap, with room around them for the icon's shadow.
func nativeFullscreenPlaceholderBadge(appID: String, title: String, width textWidth: CGFloat, scale: CGFloat,
  selected: Bool) -> CGImage? {
  let identity = placeholderAppIdentity(appID)
  let icon = identity.icon ?? NSImage(named: NSImage.applicationIconName)
  let paragraph = NSMutableParagraphStyle()
  paragraph.alignment = .center
  paragraph.lineBreakMode = .byTruncatingTail
  let titleText = NSAttributedString(string: title.isEmpty ? identity.name : title, attributes: [
    .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor.white,
    .paragraphStyle: paragraph,
  ])
  let statusColor = NSColor.white.withAlphaComponent(0.68)
  let statusText = NSAttributedString(string: String(localized: "Full Screen"), attributes: [
    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: statusColor, .paragraphStyle: paragraph,
  ])
  let keyText = NSAttributedString(string: String(localized: "↩  Open"), attributes: [
    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
    .foregroundColor: NSColor.white.withAlphaComponent(0.92), .paragraphStyle: paragraph,
  ])
  let symbol = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)?
    .withSymbolConfiguration(
      NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        .applying(NSImage.SymbolConfiguration(paletteColors: [statusColor])))

  let iconSide: CGFloat = 72
  let keycapHeight: CGFloat = 24
  let titleSize = titleText.size(), statusSize = statusText.size()
  let symbolSize = symbol?.size ?? .zero
  let statusWidth = statusSize.width + (symbol == nil ? 0 : symbolSize.width + 6)
  let keyWidth = selected ? keyText.size().width + 22 : 0
  let titleHeight = ceil(titleSize.height)
  let statusHeight = ceil(max(statusSize.height, symbolSize.height))
  // With the keycap's room even without one: the content stays in place when the slot gains or loses the focus.
  let totalHeight = iconSide + 12 + titleHeight + 6 + statusHeight + 14 + keycapHeight
  let pillRect = CGRect(x: placeholderBadgePadding, y: placeholderBadgePadding, width: textWidth, height: totalHeight)
  guard let context = placeholderContext(pillRect.insetBy(dx: -placeholderBadgePadding, dy: -placeholderBadgePadding).size,
    scale: scale) else { return nil }
  let previous = NSGraphicsContext.current
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  defer { NSGraphicsContext.current = previous }
  var top = pillRect.maxY
  let iconRect = CGRect(x: (pillRect.midX - iconSide / 2).rounded(), y: top - iconSide,
    width: iconSide, height: iconSide)
  if let icon {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -4), blur: 12,
      color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.4))
    icon.draw(in: iconRect)
    context.restoreGState()
  }
  top -= iconSide + 12
  titleText.draw(with: CGRect(x: pillRect.minX, y: top - titleHeight,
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
    top -= 14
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
  return context.makeImage()
}
