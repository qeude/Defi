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
    }

    var surfacesChanged = !removedWindowIDs.isEmpty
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
        suppressed: suppressedMonitorIDs.contains(placeholder.monitorID),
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
    anchors.values.forEach { $0.close() }
    anchors.removeAll()
  }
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
  // Sync calls this with no fullscreen windows far more often than not: skip both lists then.
  guard !windows.isEmpty else { return [] }
  let surfaces = monitorsShowingFullscreenSurfaces(
    windows, matchingProcess: matchingProcess, cgWindowInfos: cgWindowInfos ?? cgWindowInfoList() ?? [])
  // The Space type names a fullscreen display outright; the surface list only shows what WindowServer lists.
  let spaceFullscreenDisplays = (spaceObserver ?? .live).fullscreenDisplayIDs(
    among: displayIDs ?? activeDisplayIDs()) ?? []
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
    // While a fullscreen Space shows, nothing is ordered in: it would land there. Panels
    // already in stay on the desktop, out of sight, ready for the way back; ordering them out
    // mid-switch showed the wallpaper in their slots.
    if suppressed { return false }
    if !orderedIn || self.stackingWindowID != stackingWindowID {
      if let stackingWindowID {
        panel.order(.below, relativeTo: Int(stackingWindowID.rawValue))
      } else {
        panel.orderBack(nil)
      }
      self.stackingWindowID = stackingWindowID
      orderedIn = true
    }
    return isVisible != wasVisible
  }

  var isKey: Bool { panel.isKeyWindow }
  var monitorID: MonitorID { placeholder.monitorID }

  private var desiredStackingWindowID: WindowID?

  func orderIn() {
    guard !orderedIn else { return }
    if let desiredStackingWindowID {
      panel.order(.below, relativeTo: Int(desiredStackingWindowID.rawValue))
    } else {
      panel.orderBack(nil)
    }
    stackingWindowID = desiredStackingWindowID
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
      scale: window?.backingScaleFactor ?? 2, selected: selected, accentColor: accentColor)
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

/// The placeholder card: drawn by Defi, so the overlay never needs to capture it.
func nativeFullscreenPlaceholderImage(appID: String, title: String, size: CGSize, scale: CGFloat,
  selected: Bool, accentColor: UInt32) -> CGImage? {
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
  let borderWidth: CGFloat = selected ? 2 : 1
  NSColor(srgbRed: 15 / 255, green: 15 / 255, blue: 20 / 255, alpha: 1).setFill()
  NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
  let border = NSBezierPath(roundedRect: bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2),
    xRadius: 10 - borderWidth / 2, yRadius: 10 - borderWidth / 2)
  border.lineWidth = borderWidth
  (selected ? srgbNSColor(argb: accentColor, alpha: 1) : NSColor.white.withAlphaComponent(0.14)).setStroke()
  border.stroke()

  let identity = placeholderAppIdentity(appID)
  let icon = identity.icon
    ?? NSImage(named: NSImage.applicationIconName)
  let paragraph = NSMutableParagraphStyle()
  paragraph.alignment = .center
  paragraph.lineBreakMode = .byTruncatingTail
  let name = NSAttributedString(string: title.isEmpty ? identity.name : title,
    attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor.white,
      .paragraphStyle: paragraph])
  let status = NSAttributedString(string: "macOS Full Screen",
    attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white.withAlphaComponent(0.68),
      .paragraphStyle: paragraph])
  let hint = NSAttributedString(string: selected ? nativeFullscreenPlaceholderHint : "",
    attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white,
      .paragraphStyle: paragraph])
  let textWidth = max(size.width - 48, 0)
  let nameHeight = ceil(name.size().height), statusHeight = ceil(status.size().height)
  let hintHeight = selected ? ceil(hint.size().height) : 0
  let spacing: CGFloat = 8, iconSide: CGFloat = 80
  var y = ((size.height + iconSide + spacing + nameHeight + spacing + statusHeight
    + (selected ? spacing + hintHeight : 0)) / 2).rounded()
  y -= iconSide
  icon?.draw(in: CGRect(x: ((size.width - iconSide) / 2).rounded(), y: y, width: iconSide, height: iconSide))
  y -= spacing + nameHeight
  name.draw(with: CGRect(x: 24, y: y, width: textWidth, height: nameHeight),
    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
  y -= spacing + statusHeight
  status.draw(with: CGRect(x: 24, y: y, width: textWidth, height: statusHeight),
    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
  if selected {
    y -= spacing + hintHeight
    hint.draw(with: CGRect(x: 24, y: y, width: textWidth, height: hintHeight),
      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
  }
  return context.makeImage()
}
