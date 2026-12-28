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
  private var columnsMorph: MenuBarMorph<MenuBarColumnsLayout>?
  private lazy var menu = NSHostingMenu(rootView: MenuBarContent(state: state, commandHandler: commandHandler))
  private var target: MenuBarLayout?
  private var updateAvailable = false
  private var morph: MenuBarMorph<MenuBarLayout>?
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
    observeUpdates()
  }

  private func observeUpdates() {
    updateAvailable = withObservationTracking {
      AppUpdater.shared.availableVersion != nil
    } onChange: { [weak self] in
      // Runs before the value changes.
      Task { @MainActor in self?.observeUpdates() }
    }
    render()
  }

  private func render() {
    // macOS copies a status item for every change it is given, even to the same value.
    if item.isVisible != state.isInserted { item.isVisible = state.isInserted }
    renderColumns()
    let label = updateAvailable
      ? String(localized: "Defi workspace \(state.activeLabel), update available")
      : String(localized: "Defi workspace \(state.activeLabel)")
    if let button = item.button, button.toolTip != label {
      button.setAccessibilityLabel(label)
      button.toolTip = label
    }
    let next = menuBarLayout(state.displayedMonitors, config: state.config, updateAvailable: updateAvailable,
      increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    guard next != target else { return }
    target = next
    guard let shown = morph?.layout(at: CACurrentMediaTime()), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      shown.marks.contains(where: { mark in next.marks.contains { $0.workspaceID == mark.workspaceID } })
    else { return show(next) }
    if RibbonProxyStore.shared.isMoving {
      deferUntilMotionStops()
      return
    }
    show(next, from: shown)
  }

  private func show(_ layout: MenuBarLayout, from: MenuBarLayout? = nil) {
    let morph = MenuBarMorph(from: from ?? layout, to: layout, mix: interpolate)
    self.morph = morph
    MotionSignpost.cause("menubar") {
      item.button?.show(morph, image: menuBarImage) { [weak self] in self?.morph?.start == morph.start }
    }
  }

  private func renderColumns() {
    let isVisible = state.isInserted && state.config.columns
    if columnsItem.isVisible != isVisible { columnsItem.isVisible = isVisible }
    guard isVisible else { return }
    let next = menuBarColumnsLayout(state.focusedMonitor, maxWidth: state.config.columnsWidth,
      style: state.config.columnsStyle, appColors: state.config.columnsAppColors,
      increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    guard next != columnsLayout else { return }
    columnsLayout = next
    guard let shownColumns = columnsMorph?.layout(at: CACurrentMediaTime()), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    else { return showColumns(next) }
    if RibbonProxyStore.shared.isMoving {
      deferUntilMotionStops()
      return
    }
    showColumns(next, from: shownColumns)
  }

  private func showColumns(_ layout: MenuBarColumnsLayout, from: MenuBarColumnsLayout? = nil) {
    let morph = MenuBarMorph(from: from ?? layout, to: layout, mix: interpolate)
    columnsMorph = morph
    MotionSignpost.cause("menubar") {
      columnsItem.button?.show(morph, image: menuBarColumnsImage) { [weak self] in
        self?.columnsMorph?.start == morph.start
      }
    }
  }

  private func deferUntilMotionStops() {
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
    if RibbonProxyStore.shared.isMoving {
      deferUntilMotionStops()
      return
    }
    let now = CACurrentMediaTime()
    if let target, let morph, morph.to != target { show(target, from: morph.layout(at: now)) }
    if columnsItem.isVisible, let columnsLayout, let columnsMorph, columnsMorph.to != columnsLayout {
      showColumns(columnsLayout, from: columnsMorph.layout(at: now))
    }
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
      let shown = morph?.layout(at: CACurrentMediaTime()), let image = sender.image, let window = sender.window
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

/// An image that can also draw straight into a frame of a morph: AppKit draws an image into a picture of its own
/// first, which costs more than what it shows.
final class MenuBarDrawing: NSImage {
  nonisolated(unsafe) private var paint: (() -> Void)?

  convenience init(size: NSSize, flipped: Bool, paint: @escaping () -> Void) {
    self.init(size: size, flipped: flipped) { _ in
      paint()
      return true
    }
    self.paint = {
      guard flipped, let context = NSGraphicsContext.current?.cgContext else { return paint() }
      context.translateBy(x: 0, y: size.height)
      context.scaleBy(x: 1, y: -1)
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      // The icons read which way up they are drawn.
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      paint()
    }
  }

  func paint(in place: CGRect) {
    guard let paint, let context = NSGraphicsContext.current?.cgContext else { return draw(in: place) }
    context.saveGState()
    defer { context.restoreGState() }
    context.clip(to: place)
    context.translateBy(x: place.minX, y: place.minY)
    context.scaleBy(x: place.width / size.width, y: place.height / size.height)
    paint()
  }
}

/// A menu bar image on its way from one layout to another.
struct MenuBarMorph<Layout: Equatable> {
  static var duration: CFTimeInterval { 0.2 }
  let from: Layout
  let to: Layout
  let mix: (Layout, Layout, CGFloat) -> Layout
  let start = CACurrentMediaTime()

  func layout(at time: CFTimeInterval) -> Layout { layout(progress: (time - start) / Self.duration) }

  func layout(progress: Double) -> Layout {
    progress >= 1 ? to : mix(from, to, 1 - pow(1 - max(progress, 0), 3))
  }
}

extension NSStatusBarButton {
  /// Shows the final image once and lets the render server play the frames before it: AppKit lays out,
  /// redraws and copies a status item for every image it is given, several milliseconds each.
  fileprivate func show<Layout>(
    _ morph: MenuBarMorph<Layout>, image: (Layout) -> NSImage, stillCurrent: @escaping @MainActor () -> Bool
  ) {
    let final = image(morph.to)
    pixelLayer?.removeAnimation(forKey: "morph")
    // Reads the screen after the image, whose first assignment gives the item its window.
    guard morph.from != morph.to, let screen = window?.screen else { return self.image = final }
    // A morph keeps the widest of both sizes, so the item changes length once, after it.
    let settled = image(morph.mix(morph.from, morph.to, CGFloat(1).nextDown))
    self.image = settled
    window?.layoutIfNeeded()
    let rate = Double(max(screen.maximumFramesPerSecond, 60))
    let count = Int((MenuBarMorph<Layout>.duration * rate).rounded())
    let frames = menuBarFrames((0..<count).map { index in
      image(morph.layout(progress: (Double(index) + 0.5) / Double(count)))
    })
    guard frames.count == count, let pixelLayer else { return self.image = final }
    let animation = CAKeyframeAnimation(keyPath: "contents")
    animation.values = frames
    animation.calculationMode = .discrete
    animation.duration = MenuBarMorph<Layout>.duration
    animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: Float(rate), preferred: Float(rate))
    pixelLayer.add(animation, forKey: "morph")
    guard settled.size != final.size else { return }
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(MenuBarMorph<Layout>.duration))
      if stillCurrent() { self?.image = final }
    }
  }

  /// AppKit draws the button into a layer nested in its own on macOS 26, into its own before.
  private var pixelLayer: CALayer? { layer?.sublayers?.last { $0.contents != nil } ?? layer }

  /// What the button would draw with these images of one size. Its cell draws one solid image,
  /// for the menu bar's tint and the place: every frame through it cost three times as much.
  func menuBarFrames(_ images: [NSImage]) -> [CGImage] {
    guard let size = images.first?.size, let cell = cell?.copy() as? NSButtonCell else { return [] }
    let solid = NSImage(size: size, flipped: false) { rect in
      NSColor.black.setFill()
      rect.fill()
      return true
    }
    solid.isTemplate = true
    cell.image = solid
    var place = backingAlignedRect(cell.imageRect(forBounds: bounds), options: .alignAllEdgesNearest)
    // The cell rounds the size on its own: rounding both edges squeezes the labels by a pixel at 1x.
    place.size = backingAlignedRect(NSRect(origin: .zero, size: size), options: .alignAllEdgesNearest).size
    guard let sample = menuBarBitmap({ cell.draw(withFrame: bounds, in: self) }),
      let tint = sample.colorAt(x: sample.pixelsWide / 2, y: sample.pixelsHigh / 2), tint.alphaComponent > 0
    else { return [] }
    return images.compactMap { image in
      menuBarBitmap {
        if isFlipped, let context = NSGraphicsContext.current?.cgContext {
          // The cell turns its image over for a flipped view.
          context.translateBy(x: 0, y: 2 * place.midY)
          context.scaleBy(x: 1, y: -1)
        }
        if let image = image as? MenuBarDrawing { image.paint(in: place) } else { image.draw(in: place) }
        guard image.isTemplate else { return }
        tint.setFill()
        place.fill(using: .sourceIn)
      }?.cgImage
    }
  }

  func menuBarBitmap(_ draw: () -> Void) -> NSBitmapImageRep? {
    guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds),
      let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    if pixelLayer?.contentsAreFlipped() == true {
      context.cgContext.translateBy(x: 0, y: bounds.height)
      context.cgContext.scaleBy(x: 1, y: -1)
    }
    effectiveAppearance.performAsCurrentDrawingAppearance(draw)
    return bitmap
  }
}
