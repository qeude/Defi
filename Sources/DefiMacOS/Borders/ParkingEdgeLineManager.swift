import AppKit
import DefiCore

/// Without Screen Recording, for want of the wallpaper `ParkingCoverManager` draws there: a black line along
/// both side edges of the display, over the one-point slivers parked windows leave. It never blinks.
@MainActor
final class ParkingEdgeLineManager {
  static let shared = ParkingEdgeLineManager()

  private var panels: [NSPanel] = []
  /// `layout.hide_parked_edges`; off until the daemon starts managing windows.
  var enabled = false { didSet { if enabled != oldValue { refresh() } } }

  /// The pointer passes through the lines: Defi's hit test skips them.
  var surfaceWindowIDs: Set<CGWindowID> {
    Set(panels.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
  }

  /// When enabled or disabled, and whenever the displays change.
  func refresh() {
    // Below the menu bar, where parked windows stay: AppKit pushes a panel there down anyway.
    // No display ever adjoins a side edge: the staircase leaves displays touching at corners only.
    let uncovered = NSScreen.screens.filter { $0.displayID.map(ParkingCoverManager.shared.covers) != true }
    let lines = !enabled ? [] : uncovered.flatMap { screen in
      let frame = screen.frame, height = screen.visibleFrame.maxY - frame.minY
      return [frame.minX, frame.maxX - parkedSliverWidth].map {
        CGRect(x: $0, y: frame.minY, width: parkedSliverWidth, height: height)
      }
    }
    while panels.count < lines.count { panels.append(makePanel()) }
    for (panel, frame) in zip(panels, lines) {
      if panel.frame != frame { panel.setFrame(frame, display: false) }
      if !panel.isVisible {
        panel.orderFrontRegardless()
        ribbonProxyClearEventShape?(panel.windowNumber)
      }
    }
    for panel in panels.dropFirst(lines.count) { panel.orderOut(nil) }
    panels.removeLast(max(0, panels.count - lines.count))
  }

  private func makePanel() -> NSPanel {
    // Above parked windows, which their app raises with it, and above the motion overlay, which
    // draws their slivers too. No .fullScreenAuxiliary: a fullscreen Space shows no sliver.
    let panel = makeOverlayPanel(level: NSWindow.Level(rawValue: elevatedWindowDimLevel + 2),
      collectionBehavior: [.canJoinAllSpaces, .stationary, .ignoresCycle])
    panel.title = "Defi Edge Line"
    panel.isOpaque = true
    panel.backgroundColor = .black
    return panel
  }
}
