import AppKit
import DefiModel
import Observation
import SwiftUI

public struct FullscreenSwipeTarget: Sendable, Equatable {
  public enum Direction: Sendable, Equatable {
    case left, right, up, down

    var symbolName: String {
      switch self {
      case .left: "chevron.left"
      case .right: "chevron.right"
      case .up: "chevron.up"
      case .down: "chevron.down"
      }
    }
  }

  public let direction: Direction
  public let label: String
  public let processID: Int32?
  public let isWorkspace: Bool

  public init(direction: Direction, label: String, processID: Int32? = nil, isWorkspace: Bool = false) {
    self.direction = direction
    self.label = label
    self.processID = processID
    self.isWorkspace = isWorkspace
  }
}

public struct FullscreenSwipeHUDState: Sendable, Equatable {
  public let target: FullscreenSwipeTarget
  /// 0...1 progress toward the commit threshold (1 once armed).
  public let progress: Double
  /// 0...1 asymptotic elastic give past the commit threshold.
  public let overpull: Double
  /// True once releasing at this travel will commit the move.
  public let armed: Bool
}

/// Travel, as a fraction of a step, under which the HUD stays hidden.
private let fullscreenSwipeHUDThreshold = 0.04
private let fullscreenSwipeHUDCommit = 0.5

/// Nothing at the threshold the pill shows from, so the fingers bring it in and take it back.
package func fullscreenSwipePillOpacity(progress: Double) -> Double {
  let threshold = fullscreenSwipeHUDThreshold / fullscreenSwipeHUDCommit
  return min(max((progress - threshold) / 0.25, 0), 1) * (0.45 + 0.45 * progress)
}

/// Computes the HUD state for a blind fullscreen single-step swipe.
/// `negative` is reached when `travel > 0` (left / up); `positive` when `travel < 0` (right / down).
public func fullscreenSwipeHUDState(
  travel: Double,
  scale: Double,
  stepSize: Double,
  negative: FullscreenSwipeTarget?,
  positive: FullscreenSwipeTarget?
) -> FullscreenSwipeHUDState? {
  guard stepSize > 0 else { return nil }
  let raw = -(travel * scale) / stepSize
  guard abs(raw) >= fullscreenSwipeHUDThreshold else { return nil }
  let target = raw < 0 ? negative : positive
  guard let target else { return nil }
  let magnitude = abs(raw)
  let armed = Int(raw.rounded()) != 0
  let progress = min(magnitude / fullscreenSwipeHUDCommit, 1.0)
  let overpull = magnitude > fullscreenSwipeHUDCommit ? 1 - exp(-(magnitude - fullscreenSwipeHUDCommit) * 1.4) : 0
  return FullscreenSwipeHUDState(target: target, progress: progress, overpull: overpull, armed: armed)
}

@MainActor
@Observable
final class FullscreenSwipeHUDModel {
  var direction: FullscreenSwipeTarget.Direction = .left
  var label: String = ""
  var icon: NSImage?
  var isWorkspace: Bool = false
  var progress: Double = 0
  var overpull: Double = 0
  var armed: Bool = false
  var visible: Bool = false
}

/// Edge-anchored Liquid Glass pill shown over a native fullscreen Space while a swipe is in
/// progress. The NSPanel is positioned once per target; per-frame motion runs purely on GPU
/// transforms inside SwiftUI so tracking stays 120 fps.
@MainActor
public final class FullscreenSwipeHUDController {
  static let panelTitle = "Defi fullscreen swipe"
  /// Fixed transparent stage around the pill so slide and spring pop never move or resize the NSWindow.
  static let stagePadding: CGFloat = 24
  static let stageSize = CGSize(width: 320, height: 120)
  private static let edgeMargin: CGFloat = 6
  private static let dismissDuration: TimeInterval = 0.14
  private static var icons: [Int32: NSImage] = [:]

  private let model = FullscreenSwipeHUDModel()
  private var panel: NSPanel?
  private var activeTarget: FullscreenSwipeTarget?
  private var activeMonitorID: MonitorID?
  private var hideTask: Task<Void, Never>?

  public init() {}

  public func update(_ state: FullscreenSwipeHUDState?, on monitorID: MonitorID) {
    guard let state, let screen = screenForMonitor(monitorID) else {
      if model.visible {
        model.progress = 0
        model.overpull = 0
        model.armed = false
        model.visible = false
      }
      return
    }
    hideTask?.cancel()
    hideTask = nil
    if panel == nil { makePanel() }
    guard let panel else { return }

    let targetChanged = activeTarget != state.target || activeMonitorID != monitorID
    if targetChanged {
      let (displayName, icon) = resolvedPresentation(for: state.target)
      model.direction = state.target.direction
      model.label = displayName
      model.icon = icon
      model.isWorkspace = state.target.isWorkspace
      activeTarget = state.target
      activeMonitorID = monitorID
      let size = Self.stageSize
      let origin = panelOrigin(
        for: state.target.direction, size: size, frame: screen.frame, visibleFrame: screen.visibleFrame)
      panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    model.progress = state.progress
    model.overpull = state.overpull
    if model.armed != state.armed {
      let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      withAnimation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.28)) {
        model.armed = state.armed
      }
    }
    if !model.visible {
      model.visible = true
    }
    if !panel.isVisible {
      panel.orderFrontRegardless()
    }
  }

  public func close() {
    hideTask?.cancel()
    hideTask = nil
    guard let panel, panel.isVisible else {
      activeTarget = nil
      activeMonitorID = nil
      return
    }
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if reduceMotion {
      model.visible = false
      model.armed = false
      model.progress = 0
      model.overpull = 0
      activeTarget = nil
      activeMonitorID = nil
      panel.orderOut(nil)
      return
    }
    withAnimation(.easeOut(duration: Self.dismissDuration)) {
      model.visible = false
      model.armed = false
    }
    hideTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(Self.dismissDuration))
      guard !Task.isCancelled, let self else { return }
      self.activeTarget = nil
      self.activeMonitorID = nil
      self.model.progress = 0
      self.model.overpull = 0
      self.panel?.orderOut(nil)
    }
  }

  private func panelOrigin(
    for direction: FullscreenSwipeTarget.Direction, size: CGSize, frame: CGRect, visibleFrame: CGRect
  ) -> CGPoint {
    // Keep the panel strictly inside screen bounds; anchor `.up` below the menu bar / notch.
    let margin = Self.edgeMargin
    switch direction {
    case .left:
      return CGPoint(x: frame.minX + margin, y: frame.midY - size.height / 2)
    case .right:
      return CGPoint(x: frame.maxX - size.width - margin, y: frame.midY - size.height / 2)
    case .up:
      return CGPoint(x: frame.midX - size.width / 2, y: visibleFrame.maxY - size.height - margin)
    case .down:
      return CGPoint(x: frame.midX - size.width / 2, y: frame.minY + margin)
    }
  }

  private func makePanel() {
    let panel = ChromeHUDPanel(
      contentRect: CGRect(origin: .zero, size: Self.stageSize),
      title: Self.panelTitle,
      accessibilityLabel: "Fullscreen swipe target",
      ignoresMouseEvents: true
    )
    let hosting = NSHostingView(rootView: FullscreenSwipeHUDView(model: model))
    hosting.sizingOptions = []
    hosting.wantsLayer = true
    hosting.frame = CGRect(origin: .zero, size: Self.stageSize)
    panel.contentView = hosting
    self.panel = panel
  }

  private func resolvedPresentation(for target: FullscreenSwipeTarget) -> (String, NSImage?) {
    guard !target.isWorkspace, let pid = target.processID else {
      return (target.label, nil)
    }
    let app = NSRunningApplication(processIdentifier: pid)
    let name = app?.localizedName.flatMap { $0.isEmpty ? nil : $0 } ?? target.label
    if let cached = Self.icons[pid] {
      return (name, cached)
    }
    let icon = app?.icon
    if let icon {
      if Self.icons.count > 64 { Self.icons.removeAll() }
      Self.icons[pid] = icon
    }
    return (name, icon)
  }
}

private struct FullscreenSwipeHUDView: View {
  let model: FullscreenSwipeHUDModel

  private var slideOffset: CGSize {
    let travel = CGFloat(20 * model.progress + 10 * model.overpull)
    switch model.direction {
    case .left: return CGSize(width: travel - 12, height: 0)
    case .right: return CGSize(width: 12 - travel, height: 0)
    case .up: return CGSize(width: 0, height: travel - 12)
    case .down: return CGSize(width: 0, height: 12 - travel)
    }
  }

  private var barAnchor: UnitPoint {
    switch model.direction {
    case .left: .leading
    case .right: .trailing
    case .up, .down: .center
    }
  }

  private var pillOpacity: Double {
    guard model.visible else { return 0 }
    return model.armed ? 1.0 : fullscreenSwipePillOpacity(progress: model.progress)
  }

  private var pillScale: CGFloat {
    guard model.visible else { return 0.92 }
    return model.armed ? 1.04 : CGFloat(0.95 + 0.05 * model.progress)
  }

  private var stageAlignment: Alignment {
    switch model.direction {
    case .left: .leading
    case .right: .trailing
    case .up: .top
    case .down: .bottom
    }
  }

  var body: some View {
    VStack(spacing: 7) {
      HStack(spacing: 10) {
        if model.direction == .left {
          chevron
        }
        if let icon = model.icon {
          Image(nsImage: icon)
            .resizable()
            .interpolation(.high)
            .frame(width: 24, height: 24)
        } else if model.isWorkspace {
          Image(systemName: "rectangle.stack")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(model.armed ? Color.primary : Color.secondary)
        }
        Text(model.label)
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(model.armed ? Color.primary : Color.secondary)
          .lineLimit(1)
          .frame(maxWidth: 190, alignment: .leading)
        if model.direction != .left {
          chevron
        }
      }

      Capsule()
        .fill(Color.primary.opacity(0.14))
        .frame(height: 3.5)
        .overlay {
          Capsule()
            .fill(model.armed ? Color.accentColor : Color.primary.opacity(0.55))
            .scaleEffect(x: max(0.001, model.progress), y: 1, anchor: barAnchor)
        }
        .clipShape(Capsule())
    }
    .fixedSize(horizontal: true, vertical: true)
    .padding(.horizontal, 18)
    .padding(.vertical, 12)
    .defiPanelSurface(cornerRadius: 22, fadeHeight: 1.5)
    .overlay {
      RoundedRectangle(cornerRadius: 22, style: .continuous)
        .strokeBorder(
          model.armed ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.1),
          lineWidth: model.armed ? 1.5 : 0.75
        )
    }
    .scaleEffect(pillScale)
    .offset(slideOffset)
    .opacity(pillOpacity)
    .padding(FullscreenSwipeHUDController.stagePadding)
    .frame(
      width: FullscreenSwipeHUDController.stageSize.width,
      height: FullscreenSwipeHUDController.stageSize.height,
      alignment: stageAlignment
    )
  }

  private var chevron: some View {
    Image(systemName: model.direction.symbolName)
      .font(.system(size: 13, weight: .bold))
      .foregroundStyle(model.armed ? Color.accentColor : Color.secondary)
  }
}
