import AppKit
import DefiModel
import QuartzCore
import SwiftUI
import DefiMacOS

/// The name of the workspace a display just switched to, centered on that display on the cheat
/// sheet's surface. Never takes focus; a newer switch replaces the name and restarts the timer.
@MainActor
public final class WorkspaceNameController {
  static let panelTitle = "Defi workspace name"
  private static let hold: TimeInterval = 0.8
  private static let fadeIn: TimeInterval = 0.12
  private static let fadeOut: TimeInterval = 0.2

  private var panel: NSPanel?
  private var hosting: NSHostingView<WorkspaceNameView>?
  private var hide: Task<Void, Never>?

  public init() {}

  public func show(_ name: String, on monitorID: MonitorID, animates: Bool) {
    guard let screen = screenForMonitor(monitorID) else { return }
    if panel == nil { makePanel() }
    guard let panel, let hosting, let layer = hosting.layer else { return }
    hosting.rootView = WorkspaceNameView(name: name)
    let size = hosting.fittingSize
    let bounds = screen.visibleFrame
    panel.setFrame(CGRect(
      x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
      width: size.width, height: size.height), display: false)
    let animates = animates && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let rate = displayFrameRateRange(screen)
    // A name already on screen swaps in place; a new one fades in like a system HUD.
    let entering = !panel.isVisible || layer.animation(forKey: "fade") != nil
    animateOpacity(of: layer, from: panel.isVisible ? nil : 0, to: 1,
      duration: animates && entering ? Self.fadeIn : 0, timing: .easeOut, rate: rate)
    panel.orderFrontRegardless()
    hide?.cancel()
    hide = Task { [weak self] in
      try? await Task.sleep(for: .seconds(Self.hold))
      guard !Task.isCancelled else { return }
      self?.fade(animates: animates, rate: rate)
    }
  }

  /// Hides the name at once and keeps its panel for the next switch.
  public func close() {
    hide?.cancel()
    hide = nil
    panel?.orderOut(nil)
  }

  private func fade(animates: Bool, rate: CAFrameRateRange) {
    guard let panel, let layer = hosting?.layer else { return }
    guard animates else { return panel.orderOut(nil) }
    animateOpacity(of: layer, to: 0, duration: Self.fadeOut, timing: .easeIn, rate: rate)
    hide = Task { [weak self] in
      try? await Task.sleep(for: .seconds(Self.fadeOut))
      guard !Task.isCancelled else { return }
      self?.panel?.orderOut(nil)
    }
  }

  private func animateOpacity(
    of layer: CALayer, from start: Float? = nil, to opacity: Float, duration: TimeInterval,
    timing: CAMediaTimingFunctionName, rate: CAFrameRateRange
  ) {
    let from = start ?? (layer.presentation() ?? layer).opacity
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: "fade")
    layer.opacity = opacity
    if duration > 0, from != opacity {
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = from
      fade.toValue = opacity
      fade.duration = duration
      fade.timingFunction = CAMediaTimingFunction(name: timing)
      fade.preferredFrameRateRange = rate
      layer.add(fade, forKey: "fade")
      MotionSignpost.span("chrome", duration)
    }
    CATransaction.commit()
  }

  private func makePanel() {
    let panel = ChromeHUDPanel(
      title: Self.panelTitle,
      accessibilityLabel: "Workspace name",
      ignoresMouseEvents: true
    )
    let hosting = NSHostingView(rootView: WorkspaceNameView(name: ""))
    hosting.sizingOptions = []
    hosting.wantsLayer = true
    panel.contentView = hosting
    self.panel = panel
    self.hosting = hosting
  }
}

@MainActor
final class ChromeHUDPanel: NSPanel {
  private let allowsKey: Bool
  override var canBecomeKey: Bool { allowsKey }
  override var canBecomeMain: Bool { false }

  init(
    contentRect: CGRect = .zero,
    styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel],
    title: String,
    accessibilityLabel: LocalizedStringResource? = nil,
    transparent: Bool = true,
    hasShadow: Bool = false,
    ignoresMouseEvents: Bool = false,
    allowsKey: Bool = false
  ) {
    self.allowsKey = allowsKey
    super.init(contentRect: contentRect, styleMask: styleMask, backing: .buffered, defer: false)
    self.title = title
    if let accessibilityLabel { setAccessibilityLabel(String(localized: accessibilityLabel)) }
    if transparent {
      isOpaque = false
      backgroundColor = .clear
      self.hasShadow = hasShadow
    }
    self.ignoresMouseEvents = ignoresMouseEvents
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    isExcludedFromWindowsMenu = true
    animationBehavior = .none
    level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
  }
}

@MainActor
func screenForMonitor(_ monitorID: MonitorID?) -> NSScreen? {
  guard let rawValue = monitorID?.rawValue else { return nil }
  return NSScreen.screens.first {
    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint64Value == rawValue
  }
}

struct WorkspaceNameView: View {
  let name: String

  var body: some View {
    Text(name)
      .font(.system(size: 28, weight: .semibold))
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 32)
      .padding(.vertical, 18)
      .frame(minWidth: 120)
      .defiPanelSurface(fadeHeight: 1.6)
  }
}
