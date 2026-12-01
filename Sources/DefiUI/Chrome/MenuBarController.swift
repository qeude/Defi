import AppKit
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
  private var columnsAnimation: (from: MenuBarColumnsLayout, start: TimeInterval, timer: Timer)?
  private lazy var menu = NSHostingMenu(rootView: MenuBarContent(state: state, commandHandler: commandHandler))
  private var target: MenuBarLayout?
  private var shown: MenuBarLayout?
  private var animation: (from: MenuBarLayout, start: TimeInterval, timer: Timer)?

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
      button.setAccessibilityLabel("Defi columns")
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
    item.button?.setAccessibilityLabel("Defi workspace \(state.activeLabel)")
    item.button?.toolTip = "Defi workspace \(state.activeLabel)"
    let next = menuBarLayout(state.displayedMonitors, config: state.config,
      increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    guard next != target else { return }
    target = next
    animation?.timer.invalidate()
    animation = nil
    guard let shown, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      shown.marks.contains(where: { mark in next.marks.contains { $0.workspaceID == mark.workspaceID } })
    else { return show(next) }
    let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.step() }
    }
    RunLoop.main.add(timer, forMode: .common)
    animation = (shown, ProcessInfo.processInfo.systemUptime, timer)
  }

  private func step() {
    guard let animation, let target else { return }
    let t = min((ProcessInfo.processInfo.systemUptime - animation.start) / 0.2, 1)
    if t >= 1 {
      animation.timer.invalidate()
      self.animation = nil
      return show(target)
    }
    show(interpolate(animation.from, target, 1 - pow(1 - t, 3)))
  }

  private func show(_ layout: MenuBarLayout) {
    shown = layout
    item.button?.image = menuBarImage(layout)
  }

  private func renderColumns() {
    columnsItem.isVisible = state.isInserted && state.config.columns
    guard columnsItem.isVisible else { return }
    let next = menuBarColumnsLayout(state.focusedMonitor, maxWidth: state.config.columnsWidth,
      increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    guard next != columnsLayout else { return }
    columnsLayout = next
    columnsAnimation?.timer.invalidate()
    columnsAnimation = nil
    guard let shownColumns, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      shownColumns.bars.contains(where: { bar in next.bars.contains { $0.windowID == bar.windowID } })
    else { return showColumns(next) }
    let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.stepColumns() }
    }
    RunLoop.main.add(timer, forMode: .common)
    columnsAnimation = (shownColumns, ProcessInfo.processInfo.systemUptime, timer)
  }

  private func stepColumns() {
    guard let columnsAnimation, let columnsLayout else { return }
    let t = min((ProcessInfo.processInfo.systemUptime - columnsAnimation.start) / 0.2, 1)
    if t >= 1 {
      columnsAnimation.timer.invalidate()
      self.columnsAnimation = nil
      return showColumns(columnsLayout)
    }
    showColumns(interpolate(columnsAnimation.from, columnsLayout, 1 - pow(1 - t, 3)))
  }

  private func showColumns(_ layout: MenuBarColumnsLayout) {
    shownColumns = layout
    columnsItem.button?.image = menuBarColumnsImage(layout)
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
