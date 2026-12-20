import AppKit
import QuartzCore
import SwiftUI
import DefiMacOS

/// Draws every workspace in the menu bar; a click on a mark switches to it, any other click opens the menu.
@MainActor
public final class MenuBarController: NSObject {
  private let state: MenuBarState
  private let commandHandler: (String) -> Void
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let columnsItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private var columnsLayout: MenuBarColumnsLayout?
  private var shownColumns: MenuBarColumnsLayout?
  private var columnsAnimation: (from: MenuBarColumnsLayout, start: CFTimeInterval)?
  private lazy var menu = NSHostingMenu(rootView: MenuBarContent(state: state, commandHandler: commandHandler))
  private var target: MenuBarLayout?
  private var shown: MenuBarLayout?
  private var animation: (from: MenuBarLayout, start: CFTimeInterval)?
  /// One link drives both morphs and stops once neither runs.
  private var displayLink: CADisplayLink?
  /// Defers menu-bar morphs while a full-screen ribbon or Overview motion is running,
  /// so status-item redraws never compete with WindowServer's 120 Hz compositing.
  private var motionWait: Task<Void, Never>?

  public init(state: MenuBarState, commandHandler: @escaping (String) -> Void) {
    self.state = state
    self.commandHandler = commandHandler
    super.init()
    item.autosaveName = "Defi Workspaces"
    if let button = item.button {
      button.imagePosition = .imageOnly
      button.target = self
      button.action = #selector(clicked)
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    columnsItem.autosaveName = "Defi Columns"
    columnsItem.isVisible = false
    if let button = columnsItem.button {
      button.imagePosition = .imageOnly
      button.target = self
      button.action = #selector(columnsClicked)
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      button.setAccessibilityLabel(String(localized: "Defi columns"))
    }
    state.onChange = { [weak self] in self?.render() }
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(accessibilityDisplayOptionsChanged),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    render()
  }

  private func render() {
    item.isVisible = state.isInserted
    renderColumns()
    let label = String(localized: "Defi workspace \(state.activeLabel)")
    item.button?.setAccessibilityLabel(label)
    item.button?.toolTip = label
    let next = menuBarLayout(state.displayedMonitors, config: state.config,
      increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    guard next != target else { return }
    target = next
    animation = nil
    guard let shown, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      shown.marks.contains(where: { mark in next.marks.contains { $0.workspaceID == mark.workspaceID } })
    else { return show(next) }
    if RibbonProxyStore.shared.isMoving {
      deferUntilMotionStops()
      return
    }
    guard startDisplayLink() else { return show(next) }
    animation = (shown, CACurrentMediaTime())
  }

  private func step(at time: CFTimeInterval) {
    guard let animation, let target else { return }
    let t = min((time - animation.start) / 0.2, 1)
    if t >= 1 {
      self.animation = nil
      return show(target)
    }
    show(interpolate(animation.from, target, 1 - pow(1 - t, 3)))
  }

  private func show(_ layout: MenuBarLayout) {
    shown = layout
    MotionSignpost.cause("menubar") { item.button?.image = menuBarImage(layout) }
  }

  private func renderColumns() {
    columnsItem.isVisible = state.isInserted && state.config.columns
    guard columnsItem.isVisible else { return }
    let next = menuBarColumnsLayout(state.focusedMonitor, maxWidth: state.config.columnsWidth,
      increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    guard next != columnsLayout else { return }
    columnsLayout = next
    columnsAnimation = nil
    guard let shownColumns, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      shownColumns.bars.contains(where: { bar in next.bars.contains { $0.windowID == bar.windowID } })
    else { return showColumns(next) }
    if RibbonProxyStore.shared.isMoving {
      deferUntilMotionStops()
      return
    }
    guard startDisplayLink() else { return showColumns(next) }
    columnsAnimation = (shownColumns, CACurrentMediaTime())
  }

  private func stepColumns(at time: CFTimeInterval) {
    guard let columnsAnimation, let columnsLayout else { return }
    let t = min((time - columnsAnimation.start) / 0.2, 1)
    if t >= 1 {
      self.columnsAnimation = nil
      return showColumns(columnsLayout)
    }
    showColumns(interpolate(columnsAnimation.from, columnsLayout, 1 - pow(1 - t, 3)))
  }

  private func showColumns(_ layout: MenuBarColumnsLayout) {
    shownColumns = layout
    MotionSignpost.cause("menubar") { columnsItem.button?.image = menuBarColumnsImage(layout) }
  }

  private func deferUntilMotionStops() {
    displayLink?.invalidate()
    displayLink = nil
    guard motionWait == nil else { return }
    motionWait = Task { [weak self] in
      await RibbonProxyStore.shared.untilStill()
      // The spring stops before the landing's 60 ms cross-fade and the workspace border reveal:
      // a morph started then shared their frames.
      try? await Task.sleep(for: .milliseconds(140))
      guard let self, !Task.isCancelled else { return }
      self.motionWait = nil
      self.resumeDeferredMorphs()
    }
  }

  private func resumeDeferredMorphs() {
    let now = CACurrentMediaTime()
    let needsWorkspace = target != nil && shown != nil && target != shown
    let needsColumns = columnsItem.isVisible && columnsLayout != nil && shownColumns != nil
      && columnsLayout != shownColumns
    guard needsWorkspace || needsColumns else { return }
    if RibbonProxyStore.shared.isMoving {
      deferUntilMotionStops()
      return
    }
    guard startDisplayLink() else {
      if let target, needsWorkspace { show(target) }
      if let columnsLayout, needsColumns { showColumns(columnsLayout) }
      return
    }
    if let shown, needsWorkspace { animation = (shown, now) }
    if let shownColumns, needsColumns { columnsAnimation = (shownColumns, now) }
  }

  /// Ticks at the refresh of the menu bar's display; false without a display to animate on.
  private func startDisplayLink() -> Bool {
    if displayLink != nil { return true }
    guard let screen = item.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return false }
    let link = screen.displayLink(target: self, selector: #selector(tick))
    let rate = Float(max(screen.maximumFramesPerSecond, 60))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: rate, preferred: rate)
    link.add(to: .main, forMode: .common)
    displayLink = link
    return true
  }

  @objc private func tick(_ link: CADisplayLink) {
    if RibbonProxyStore.shared.isMoving {
      deferUntilMotionStops()
      return
    }
    step(at: link.targetTimestamp)
    stepColumns(at: link.targetTimestamp)
    guard animation == nil, columnsAnimation == nil else { return }
    link.invalidate()
    displayLink = nil
  }

  @objc private func accessibilityDisplayOptionsChanged() { render() }

  @objc private func columnsClicked(_ sender: NSStatusBarButton) {
    if let event = NSApp.currentEvent, event.type == .leftMouseUp, !event.modifierFlags.contains(.control),
      let layout = columnsLayout, let image = sender.image, let window = sender.window
    {
      let pointer = sender.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
      if let windowID = layout.windowID(atX: pointer.x - (sender.bounds.width - image.size.width) / 2) {
        return commandHandler("focus-window-id \(windowID)")
      }
    }
    openMenu(from: columnsItem, sender)
  }

  @objc private func clicked(_ sender: NSStatusBarButton) {
    if let event = NSApp.currentEvent, event.type == .leftMouseUp, !event.modifierFlags.contains(.control),
      let shown, let image = sender.image, let window = sender.window
    {
      // The action's event is not always located in the button's window, so read the pointer instead.
      let pointer = sender.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
      let x = pointer.x - (sender.bounds.width - image.size.width) / 2
      if let workspace = shown.workspace(atX: x) {
        return commandHandler("workspace \(workspace)")
      }
    }
    openMenu(from: item, sender)
  }

  private func openMenu(from item: NSStatusItem, _ sender: NSStatusBarButton) {
    state.refreshAccessibilityPermission()
    item.menu = menu
    sender.performClick(nil)
    item.menu = nil
  }
}
