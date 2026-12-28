import AppKit
import DefiCore
import DefiModel
import QuartzCore

/// A tab rail to show beside the shown tab of a tabbed column, at `frame`.
public struct TabIndicatorPlacement: Equatable, Sendable {
  public let frame: Rect
  public let indicator: TabIndicator
  /// The column holds the focused window: its shown tab is drawn at full strength.
  public let focused: Bool
  /// What the hover label says for each tab, in tab order.
  public let labels: [TabIndicatorLabel]

  public init(frame: Rect, indicator: TabIndicator, focused: Bool, labels: [TabIndicatorLabel] = []) {
    self.frame = frame
    self.indicator = indicator
    self.focused = focused
    self.labels = labels
  }
}

public struct TabIndicatorLabel: Equatable, Sendable {
  public let title: String
  public let processID: Int32?

  public init(title: String, processID: Int32?) {
    self.title = title
    self.processID = processID
  }
}

/// Ownership of the floating tab label between pointer hover and keyboard tab switches.
struct TabLabelState: Equatable {
  enum Source: Equatable {
    case hover
    case tabSwitch(WindowID)
  }

  enum Action: Equatable {
    case none
    case showSwitch(WindowID, generation: UInt64)
    case updateSwitch(WindowID)
    case hide(animated: Bool)
  }

  private(set) var source: Source?
  private(set) var generation: UInt64 = 0

  mutating func hoverChanged(isHovering: Bool) -> Bool {
    if isHovering {
      source = .hover
      generation &+= 1
      return true
    }
    guard source == .hover else { return false }
    source = nil
    return true
  }

  mutating func placementsUpdated(
    visibleFocusedWindowIDs: Set<WindowID>,
    switchedFocusedWindowID: WindowID?,
    isHovered: Bool
  ) -> Action {
    if isHovered {
      source = .hover
      return .none
    }
    if let switched = switchedFocusedWindowID {
      source = .tabSwitch(switched)
      generation &+= 1
      return .showSwitch(switched, generation: generation)
    }
    switch source {
    case .tabSwitch(let activeID):
      if visibleFocusedWindowIDs.contains(activeID) {
        return .updateSwitch(activeID)
      }
      source = nil
      return .hide(animated: false)
    case .hover:
      source = nil
      return .hide(animated: false)
    case nil:
      return .none
    }
  }

  mutating func dismissTimerFired(generation: UInt64) -> Action {
    guard case .tabSwitch = source, self.generation == generation else { return .none }
    source = nil
    return .hide(animated: true)
  }

  mutating func clearSwitch() {
    guard case .tabSwitch = source else { return }
    source = nil
  }
}

@MainActor private var lastReportedTabIndicatorColors: TabIndicatorColors?

/// Gives the ribbon overlay, which draws the same rails in motion, the colours of the current appearance.
@MainActor
func reportTabIndicatorColors() {
  // NSApp is nil in tests.
  guard let appearance = NSApp?.effectiveAppearance else { return }
  let colors = TabIndicatorColors(appearance: appearance)
  guard colors != lastReportedTabIndicatorColors else { return }
  lastReportedTabIndicatorColors = colors
  NavigationActor.enqueue { RibbonProxyPresenter.tabIndicatorColors = colors }
}

/// The tab rails of the columns at rest. While an overlay motion draws a column, the
/// overlay draws its rail too and the panel here stays hidden, as a border does.
@MainActor
final class TabIndicatorManager {
  /// A click on a tab: the daemon focuses that window.
  var onSelect: ((WindowID) -> Void)?
  private var panels: [TabIndicatorPanel] = []
  private var placements: [TabIndicatorPlacement] = []
  private var hiddenByDisplay: [UInt32: Set<WindowID>] = [:]
  private lazy var label = TabLabelPanel()
  private lazy var morphPanel = TabRailMorphPanel()
  private weak var morphedPanel: TabIndicatorPanel?
  private var labelState = TabLabelState()
  private var switchDismissTask: Task<Void, Never>?
  private static let switchLabelDuration = Duration.milliseconds(800)
  /// While borders are suppressed, as in the Overview, no rail shows either.
  var isSuppressed = false {
    didSet { if isSuppressed != oldValue { render() } }
  }

  func update(_ placements: [TabIndicatorPlacement]) {
    guard placements != self.placements else { return }
    self.placements = placements
    render()
  }

  func setPresentationHidden(_ windowIDs: Set<WindowID>, for display: UInt32) {
    guard hiddenByDisplay[display] ?? [] != windowIDs else { return }
    hiddenByDisplay[display] = windowIDs.isEmpty ? nil : windowIDs
    render()
  }

  func hide() {
    placements = []
    render()
  }

  private func render() {
    let hidden = hiddenByDisplay.values.reduce(into: Set<WindowID>()) { $0.formUnion($1) }
    var free = panels
    var used: [TabIndicatorPanel] = []
    var switchedPanel: TabIndicatorPanel?
    var visibleFocused: Set<WindowID> = []
    for placement in isSuppressed ? [] : placements where !hidden.contains(placement.indicator.selectedWindowID) {
      // The panel that showed this column keeps it, so a tab switch moves its pill.
      let reused = free.firstIndex { !Set($0.tabs).isDisjoint(with: placement.indicator.tabs) }
        ?? free.firstIndex { $0.tabs.isEmpty }
      let panel = reused.map { free.remove(at: $0) } ?? TabIndicatorPanel(
        onSelect: { [weak self] in self?.onSelect?($0) },
        onHover: { [weak self] in self?.hover($0) })
      if panel.show(placement) { switchedPanel = panel }
      if placement.focused { visibleFocused.insert(placement.indicator.selectedWindowID) }
      used.append(panel)
    }
    for panel in free { panel.hide() }
    let isHovered = used.contains(where: \.isHovered)
    let switchedID = switchedPanel?.selectedWindowID
    switch labelState.placementsUpdated(
      visibleFocusedWindowIDs: visibleFocused,
      switchedFocusedWindowID: switchedID,
      isHovered: isHovered)
    {
    case .none:
      break
    case .showSwitch(_, let generation):
      switchDismissTask?.cancel()
      switchDismissTask = nil
      if let switchedPanel, let placement = switchedPanel.currentPlacement,
        morphPanel.show(placement: placement, railScreenFrame: switchedPanel.railScreenFrame)
      {
        label.hide()
        setMorphedPanel(switchedPanel)
        switchDismissTask = Task { @MainActor [weak self] in
          try? await Task.sleep(for: Self.switchLabelDuration)
          guard !Task.isCancelled, let self else { return }
          if case .hide = self.labelState.dismissTimerFired(generation: generation) {
            self.morphPanel.collapse { [weak self] in
              self?.restoreMorphedRail()
            }
          }
        }
      } else {
        dismissMorphImmediately()
      }
    case .updateSwitch(let windowID):
      if let panel = used.first(where: { $0.selectedWindowID == windowID }),
        let placement = panel.currentPlacement,
        morphPanel.show(placement: placement, railScreenFrame: panel.railScreenFrame)
      {
        setMorphedPanel(panel)
      } else {
        dismissMorphImmediately()
      }
    case .hide(let animated):
      switchDismissTask?.cancel()
      switchDismissTask = nil
      if animated {
        morphPanel.collapse { [weak self] in self?.restoreMorphedRail() }
      } else {
        morphPanel.fadeOut()
        restoreMorphedRail()
      }
      label.hide()
    }
    // A handful of tabbed columns show at once; spares beyond that are released.
    panels = used + free.prefix(2)
    for panel in free.dropFirst(2) { panel.close() }
  }

  private func setMorphedPanel(_ panel: TabIndicatorPanel) {
    if morphedPanel !== panel {
      morphedPanel?.setRailHidden(false)
      morphedPanel = panel
    }
    panel.setRailHidden(true)
  }

  private func restoreMorphedRail() {
    morphedPanel?.setRailHidden(false)
    morphedPanel = nil
  }

  private func dismissMorphImmediately() {
    labelState.clearSwitch()
    morphPanel.hideImmediately()
    restoreMorphedRail()
  }

  private func hover(_ hover: TabRailHover?) {
    if let hover {
      switchDismissTask?.cancel()
      switchDismissTask = nil
      dismissMorphImmediately()
      _ = labelState.hoverChanged(isHovering: true)
      label.show(hover)
    } else if labelState.hoverChanged(isHovering: false) {
      label.hide()
    }
  }
}

/// The tab under the pointer: its label, its icon's frame on screen, and the rail panel.
struct TabRailHover {
  let label: TabIndicatorLabel
  let icon: CGRect
  let rail: NSWindow
}

/// Room around the rail that still takes the pointer.
private let tabRailHitPadding = 4.0

@MainActor
private final class TabIndicatorPanel {
  private let panel: NSPanel
  private let view: TabIndicatorView
  private var placement: TabIndicatorPlacement?
  var tabs: [WindowID] { placement?.indicator.tabs ?? [] }
  var currentPlacement: TabIndicatorPlacement? { placement }
  var selectedWindowID: WindowID? { placement?.indicator.selectedWindowID }
  var railScreenFrame: CGRect { panel.frame.insetBy(dx: tabRailHitPadding, dy: tabRailHitPadding) }
  var isHovered: Bool { placement != nil && view.hovered != nil }

  func setRailHidden(_ hidden: Bool) {
    view.setRailHidden(hidden)
  }

  init(onSelect: @escaping (WindowID) -> Void, onHover: @escaping (TabRailHover?) -> Void) {
    // Recordings and screen sharing show it, as they show the overlay that draws it in motion.
    panel = makeOverlayPanel(ignoresMouseEvents: false)
    panel.becomesKeyOnlyIfNeeded = true
    view = TabIndicatorView(onSelect: onSelect, onHover: onHover)
    panel.contentView = view
  }

  @discardableResult
  func show(_ placement: TabIndicatorPlacement) -> Bool {
    let previous = self.placement
    // Renders repeat while an overlay motion hides and shows rails; the same rail keeps its
    // running transition instead of jumping to its end.
    guard placement != previous || !panel.isVisible else { return false }
    self.placement = placement
    let frame = placement.frame
    // The rail's frame in a space whose origin is the window's bottom-left corner.
    let rail = tabRailFrame(count: placement.indicator.tabs.count, windowHeight: frame.height)
    let mainTop = NSScreen.screens.first?.frame.maxY ?? 0
    let bottom = mainTop - frame.y - frame.height
    let target = CGRect(x: frame.x + rail.minX - tabRailHitPadding, y: bottom + rail.minY - tabRailHitPadding,
      width: rail.width + 2 * tabRailHitPadding, height: rail.height + 2 * tabRailHitPadding)
    if panel.frame != target { panel.setFrame(target, display: false) }
    let switched = previous.map {
      $0.indicator.tabs == placement.indicator.tabs && $0.indicator.selected != placement.indicator.selected
    } ?? false
    view.update(placement, animated: switched)
    if previous?.indicator.tabs != placement.indicator.tabs || !panel.isVisible {
      panel.order(.above, relativeTo: Int(placement.indicator.selectedWindowID.rawValue))
    }
    return switched && placement.focused
  }

  func hide() {
    guard placement != nil else { return }
    placement = nil
    view.setRailHidden(false)
    view.clearHover()
    view.stopTransition()
    panel.orderOut(nil)
  }

  func close() {
    placement = nil
    view.stopTransition()
    panel.close()
  }
}

@MainActor
private final class TabIndicatorView: NSView {
  private let rail = CALayer()
  private let onSelect: (WindowID) -> Void
  private let onHover: (TabRailHover?) -> Void
  private var placement: TabIndicatorPlacement?
  private(set) var hovered: Int?
  private var transition: TabRailTransition?

  init(onSelect: @escaping (WindowID) -> Void, onHover: @escaping (TabRailHover?) -> Void) {
    self.onSelect = onSelect
    self.onHover = onHover
    super.init(frame: .zero)
    // Layer-hosting: a layer-backed view has no layer yet here, and the rail was never added.
    layer = CALayer()
    wantsLayer = true
    layer?.addSublayer(rail)
    addTrackingArea(NSTrackingArea(rect: .zero,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func update(_ placement: TabIndicatorPlacement, animated: Bool) {
    let previous = self.placement
    if placement.indicator.tabs != previous?.indicator.tabs { hovered = nil }
    self.placement = placement
    let animate = animated && !overlaySkipsFades()
    if animate, let previous, previous.indicator.tabs == placement.indicator.tabs,
      previous.labels == placement.labels
    {
      let colors = TabIndicatorColors(appearance: effectiveAppearance)
      let style = tabRailStyle(placement.indicator, focused: placement.focused, colors: colors, hovered: hovered)
      if let transition, transition.canRetarget(to: style) {
        transition.retarget(to: style)
      } else if let from = tabRailCurrentStyle(rail), from.opacities.count == style.opacities.count {
        transition?.stop()
        transition = TabRailTransition(rail: rail, from: from, to: style, view: self) { [weak self] in
          self?.transition = nil
        }
      } else {
        redraw()
      }
    } else {
      redraw(animated: animate)
    }
    if hovered != nil { reportHover() }
  }

  func setRailHidden(_ hidden: Bool) {
    withoutCAAnimation { rail.isHidden = hidden }
  }

  /// An ordered-out panel gets no more refreshes: its spring would never reach the end.
  func stopTransition() {
    transition?.stop()
    transition = nil
  }

  private func redraw(animated: Bool = false) {
    guard let placement else { return }
    let colors = TabIndicatorColors(appearance: effectiveAppearance)
    let style = tabRailStyle(placement.indicator, focused: placement.focused, colors: colors, hovered: hovered)
    let from = tabRailCurrentStyle(rail)
    stopTransition()
    withoutCAAnimation {
    rail.frame = CGRect(x: tabRailHitPadding, y: tabRailHitPadding, width: tabIndicatorWidth,
      height: tabRailHeight(count: placement.indicator.tabs.count))
    }
    let icons = placement.indicator.tabs.indices.map { index in
      placement.labels.indices.contains(index) ? placement.labels[index].processID.flatMap(applicationIcon) : nil
    }
    layoutTabRail(rail, style: style, icons: icons, colors: colors)
    guard animated, let from, from.opacities.count == style.opacities.count else { return }
    applyTabRailStyle(rail, from)
    transition = TabRailTransition(rail: rail, from: from, to: style, view: self) { [weak self] in
      self?.transition = nil
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    redraw()
    reportTabIndicatorColors()
  }

  /// The tab whose icon is nearest the pointer, along the rail.
  private func tab(at point: NSPoint) -> Int? {
    guard let placement else { return nil }
    let y = point.y - rail.frame.minY
    return tabRailIconFrames(count: placement.indicator.tabs.count).enumerated()
      .min { abs($0.element.midY - y) < abs($1.element.midY - y) }?.offset
  }

  override func mouseMoved(with event: NSEvent) {
    let index = tab(at: convert(event.locationInWindow, from: nil))
    guard index != hovered else { return }
    hovered = index
    redraw()
    reportHover()
  }

  override func mouseExited(with event: NSEvent) {
    guard hovered != nil else { return }
    clearHover()
    redraw()
  }

  func clearHover() {
    guard hovered != nil else { return }
    hovered = nil
    onHover(nil)
  }

  func labelAnchor(at index: Int) -> TabRailHover? {
    guard let placement, let window,
      placement.labels.indices.contains(index),
      placement.indicator.tabs.indices.contains(index)
    else { return nil }
    let icon = tabRailIconFrames(count: placement.indicator.tabs.count)[index]
    let local = rail.convert(icon, to: layer)
    return TabRailHover(
      label: placement.labels[index],
      icon: window.convertToScreen(convert(local, to: nil)),
      rail: window)
  }

  private func reportHover() {
    guard let hovered, let anchor = labelAnchor(at: hovered) else { return onHover(nil) }
    onHover(anchor)
  }

  override func mouseDown(with event: NSEvent) {
    guard let placement, let index = tab(at: convert(event.locationInWindow, from: nil)),
      !placement.focused || index != placement.indicator.selected
    else { return }
    onSelect(placement.indicator.tabs[index])
  }
}

/// Slides the disc from the old tab to the new one on a critically damped spring, preserving
/// velocity across rapid retargets at the display's full refresh rate (up to 120 Hz).
@MainActor
private final class TabRailTransition: NSObject {
  private let rail: CALayer
  private let onFinish: () -> Void
  private var current: TabRailStyle
  private var target: TabRailStyle
  private var colorStart: CGColor
  private var colorProgress = 0.0
  private var selectionVelocity = CGRect.zero
  private var opacityVelocities: [Double]
  private var lastTimestamp: CFTimeInterval?
  private var link: CADisplayLink?
  // Response 0.18 s: crisp and responsive for rapid tab switching, without overshoot.
  private static let omega = 2 * Double.pi / 0.18

  init(rail: CALayer, from: TabRailStyle, to: TabRailStyle, view: NSView, onFinish: @escaping () -> Void) {
    self.rail = rail
    self.onFinish = onFinish
    self.current = from
    self.target = to
    self.colorStart = from.selectionColor
    self.opacityVelocities = Array(repeating: 0, count: to.opacities.count)
    super.init()
    let link = view.displayLink(target: self, selector: #selector(step))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func canRetarget(to style: TabRailStyle) -> Bool {
    style.opacities.count == current.opacities.count && link != nil
  }

  func retarget(to style: TabRailStyle) {
    colorStart = current.selectionColor
    colorProgress = 0
    target = style
  }

  @objc private func step(_ link: CADisplayLink) {
    let now = link.targetTimestamp > 0 ? link.targetTimestamp : CACurrentMediaTime()
    let dt = lastTimestamp.map { min(max(now - $0, 1.0 / 240.0), 1.0 / 30.0) } ?? (1.0 / 120.0)
    lastTimestamp = now

    let (nx, vx) = stepSpring(current.selection.origin.x, selectionVelocity.origin.x, target.selection.origin.x, dt)
    let (ny, vy) = stepSpring(current.selection.origin.y, selectionVelocity.origin.y, target.selection.origin.y, dt)
    let (nw, vw) = stepSpring(current.selection.size.width, selectionVelocity.size.width, target.selection.size.width, dt)
    let (nh, vh) = stepSpring(current.selection.size.height, selectionVelocity.size.height, target.selection.size.height, dt)
    selectionVelocity = CGRect(x: vx, y: vy, width: vw, height: vh)
    let nextSelection = CGRect(x: nx, y: ny, width: nw, height: nh)

    var nextOpacities = current.opacities
    var opacitiesSettled = true
    for i in nextOpacities.indices {
      let (op, vo) = stepSpring(Double(current.opacities[i]), opacityVelocities[i], Double(target.opacities[i]), dt)
      nextOpacities[i] = Float(min(max(op, 0), 1))
      opacityVelocities[i] = vo
      if abs(op - Double(target.opacities[i])) > 0.004 || abs(vo) > 0.02 { opacitiesSettled = false }
    }

    colorProgress = min(colorProgress + dt / 0.14, 1)
    let nextColor = lerp(colorStart, target.selectionColor, colorProgress)

    let selectionSettled =
      abs(nx - target.selection.origin.x) < 0.05 && abs(ny - target.selection.origin.y) < 0.05
      && abs(nw - target.selection.size.width) < 0.05 && abs(nh - target.selection.size.height) < 0.05
      && abs(vx) < 0.5 && abs(vy) < 0.5
    let done = selectionSettled && opacitiesSettled && colorProgress >= 1
    current = done ? target : TabRailStyle(
      selection: nextSelection, selectionColor: nextColor, opacities: nextOpacities)

    withoutCAAnimation {
    applyTabRailStyle(rail, current)
    }
    if done {
      stop()
      onFinish()
    }
  }

  /// Exact analytical step of a critically damped spring (`zeta = 1`) preserving velocity.
  private func stepSpring(_ x: Double, _ v: Double, _ target: Double, _ dt: Double) -> (Double, Double) {
    let w = Self.omega
    let dx = x - target
    let decay = exp(-w * dt)
    let c = v + w * dx
    return (target + (dx + c * dt) * decay, (v - c * w * dt) * decay)
  }

  func stop() {
    link?.invalidate()
    link = nil
  }
}

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

private func lerp(_ a: CGColor, _ b: CGColor, _ t: Double) -> CGColor {
  guard a != b else { return b }
  let space = sRGB
  guard let a = a.converted(to: space, intent: .defaultIntent, options: nil)?.components,
    let b = b.converted(to: space, intent: .defaultIntent, options: nil)?.components,
    a.count == 4, b.count == 4
  else { return b }
  return CGColor(colorSpace: space, components: zip(a, b).map { $0 + ($1 - $0) * t })!
}

/// The name of the tab under the pointer, beside its icon, as the Dock names an app.
@MainActor
private final class TabLabelPanel {
  private let panel: NSPanel
  private let icon = NSImageView()
  private let title = NSTextField(labelWithString: "")
  private let content = NSView()
  private var surface = NSView()
  private static let height = 28.0

  init() {
    // A tooltip: at .normal the hovered app raising its window covered it.
    panel = makeOverlayPanel(level: .popUpMenu)
    title.font = .systemFont(ofSize: 13, weight: .medium)
    title.textColor = .labelColor
    title.lineBreakMode = .byTruncatingTail
    icon.imageScaling = .scaleProportionallyUpOrDown
    content.addSubview(icon)
    content.addSubview(title)
    let root = NSView()
    if #available(macOS 26, *) {
      let glass = NSGlassEffectView()
      glass.cornerRadius = Self.height / 2
      glass.contentView = content
      surface = glass
    } else {
      let material = NSVisualEffectView()
      material.material = .toolTip
      material.state = .active
      material.wantsLayer = true
      material.layer?.cornerRadius = Self.height / 2
      material.layer?.cornerCurve = .continuous
      material.layer?.masksToBounds = true
      material.addSubview(content)
      surface = material
    }
    root.addSubview(surface)
    panel.contentView = root
  }

  func show(_ hover: TabRailHover) {
    let app = hover.label.processID.flatMap { NSRunningApplication(processIdentifier: $0) }
    let name = hover.label.title.isEmpty ? app?.localizedName ?? "" : hover.label.title
    guard !name.isEmpty else { return hide() }
    title.stringValue = name
    icon.image = app?.icon
    icon.isHidden = app?.icon == nil
    let iconWidth = icon.isHidden ? 0.0 : 16 + 6
    // fittingSize counts the field's own insets; the intrinsic width truncated short titles.
    let textWidth = min(ceil(title.fittingSize.width) + 2, 320)
    let width = 12 + iconWidth + textWidth + 12
    icon.frame = CGRect(x: 12, y: (Self.height - 16) / 2, width: 16, height: 16)
    title.frame = CGRect(x: 12 + iconWidth, y: (Self.height - title.intrinsicContentSize.height) / 2,
      width: textWidth, height: title.intrinsicContentSize.height)
    let rail = hover.rail.frame
    let frame = CGRect(x: rail.maxX + 4, y: (hover.icon.midY - Self.height / 2).rounded(),
      width: width, height: Self.height)
    panel.setFrame(frame, display: true)
    surface.frame = CGRect(origin: .zero, size: frame.size)
    content.frame = surface.bounds
    if !panel.isVisible { panel.orderFrontRegardless() }
  }

  func hide() {
    panel.orderOut(nil)
  }
}
