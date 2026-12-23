import AppKit
import CoreFoundation
import Darwin
import DefiConfig
import DefiCore
import DefiModel

package struct WindowBorderStyle: Equatable, Sendable {
  package let enabled: Bool
  package let width: Double
  package let activeColor: UInt32
  /// The focused floating window's ring; defaults to `activeColor`.
  package let floatingColor: UInt32
  package let inactiveEnabled: Bool
  package let inactiveColor: UInt32
  /// Opacity of the black laid over unfocused tiled windows; 0 draws nothing.
  package let inactiveDim: Float
  package let captureEnabled: Bool
  package let placement: WindowBorderPlacement

  package init(
    enabled: Bool,
    width: Double,
    activeColor: UInt32,
    floatingColor: UInt32? = nil,
    inactiveEnabled: Bool,
    inactiveColor: UInt32,
    inactiveDim: Float = 0,
    captureEnabled: Bool,
    placement: WindowBorderPlacement = .inside
  ) {
    self.enabled = enabled
    self.width = width
    self.activeColor = activeColor
    self.floatingColor = floatingColor ?? activeColor
    self.inactiveEnabled = inactiveEnabled
    self.inactiveColor = inactiveColor
    self.inactiveDim = inactiveDim
    self.captureEnabled = captureEnabled
    self.placement = placement
  }

  /// Increase Contrast makes a visible focus ring opaque and deepens a configured dim; the
  /// width stays, since an outside ring reserves layout room.
  package init(config: BordersConfig, increaseContrast: Bool = false) {
    let activeColor = parseBorderColor(config.color) ?? 0xff7f_c8ff
    let floatingColor = config.floatingColor.flatMap(parseBorderColor) ?? activeColor
    let inactiveDim = Float(config.inactiveDim)
    self.init(
      enabled: config.enabled,
      width: config.width,
      activeColor: increaseContrast && windowBorderAlpha(of: activeColor) > 0
        ? activeColor | 0xff00_0000 : activeColor,
      floatingColor: increaseContrast && windowBorderAlpha(of: floatingColor) > 0
        ? floatingColor | 0xff00_0000 : floatingColor,
      inactiveEnabled: config.inactiveEnabled,
      inactiveColor: parseBorderColor(config.inactiveColor) ?? 0x667f_c8ff,
      inactiveDim: increaseContrast && inactiveDim > 0 ? max(inactiveDim, 0.3) : inactiveDim,
      captureEnabled: config.captureEnabled,
      placement: WindowBorderPlacement(configValue: config.placement)
    )
  }

  var drawsRings: Bool { enabled && width > 0 }

  var drawsAnything: Bool { drawsRings || inactiveDim > 0 }

  func activeColor(floating: Bool) -> UInt32 {
    floating ? floatingColor : activeColor
  }

  var ringsFocusedWindow: Bool { ringsFocusedWindow(floating: false) }

  func ringsFocusedWindow(floating: Bool) -> Bool {
    drawsRings && windowBorderAlpha(of: activeColor(floating: floating)) > 0
  }

  /// This style, with a ring on the focused window even where it draws none. That ring
  /// lies inside the window, where no layout reserved room for it, and is all but
  /// transparent: it only carries a flash.
  var ringingFocusedWindow: WindowBorderStyle { ringingFocusedWindow(floating: false) }

  func ringingFocusedWindow(floating: Bool) -> WindowBorderStyle {
    ringsFocusedWindow(floating: floating) ? self : WindowBorderStyle(
      enabled: true, width: width > 0 ? width : 4, activeColor: 0x01ff_ffff,
      floatingColor: 0x01ff_ffff,
      inactiveEnabled: inactiveEnabled && drawsRings, inactiveColor: inactiveColor,
      inactiveDim: inactiveDim, captureEnabled: captureEnabled,
      placement: drawsRings ? placement : .inside)
  }
}

struct WindowBorderRenderPlan: Equatable, Sendable {
  let active: FrameAssignment?
  let inactive: [FrameAssignment]
  let tracked: [FrameAssignment]
  let style: WindowBorderStyle
  /// Unfocused windows under the inactive dim.
  var dimmed: [FrameAssignment] = []
  /// Floating windows, which never take the inactive dim or ring.
  var floating: Set<WindowID> = []
}

public struct WindowBorderPerformance: Equatable, Sendable {
  public let allocated: Int
  public let visible: Int
  public let dormant: Int
  public let activeOpacity: Double
  public let estimatedSurfacePixels: Int
  public let appliedPlans: Int
  public let skippedPlans: Int
  public let geometryUpdates: Int
  public let captureEnabled: Bool

  public init(
    allocated: Int,
    visible: Int,
    dormant: Int,
    activeOpacity: Double,
    estimatedSurfacePixels: Int,
    appliedPlans: Int,
    skippedPlans: Int,
    geometryUpdates: Int,
    captureEnabled: Bool
  ) {
    self.allocated = allocated
    self.visible = visible
    self.dormant = dormant
    self.activeOpacity = activeOpacity
    self.estimatedSurfacePixels = estimatedSurfacePixels
    self.appliedPlans = appliedPlans
    self.skippedPlans = skippedPlans
    self.geometryUpdates = geometryUpdates
    self.captureEnabled = captureEnabled
  }
}

func planWindowBorders(
  frames: [FrameAssignment],
  selectedWindowID: WindowID?,
  hiddenWindowIDs: Set<WindowID>,
  monitorFrames: [Rect],
  floatingWindowIDs: Set<WindowID> = [],
  otherMonitorSelections: Set<WindowID> = [],
  style: WindowBorderStyle
) -> WindowBorderRenderPlan {
  guard style.drawsAnything else {
    return WindowBorderRenderPlan(active: nil, inactive: [], tracked: [], style: style)
  }
  let isVisible: (FrameAssignment) -> Bool = { assignment in
    (!hiddenWindowIDs.contains(assignment.windowID)
      || assignment.windowID == selectedWindowID)
      && monitorFrames.contains { targetIntersects(assignment.frame, monitor: $0) }
  }
  let tracked = frames.filter(isVisible).sorted { $0.windowID.rawValue < $1.windowID.rawValue }
  // A floating window, such as a dialog, gets only the focus ring: it may sit under other apps.
  let unfocused = tracked.filter { $0.windowID != selectedWindowID && !floatingWindowIDs.contains($0.windowID) }
  // Each other monitor keeps its own selection lit, as the window the user reads there.
  let dimmed = style.inactiveDim > 0 ? unfocused.filter { !otherMonitorSelections.contains($0.windowID) } : []
  let selectedIsFloating = selectedWindowID.map(floatingWindowIDs.contains) ?? false
  let active =
    style.drawsRings && windowBorderAlpha(of: style.activeColor(floating: selectedIsFloating)) > 0
    ? tracked.first { $0.windowID == selectedWindowID } : nil
  guard style.drawsRings, style.inactiveEnabled, windowBorderAlpha(of: style.inactiveColor) > 0 else {
    return WindowBorderRenderPlan(active: active, inactive: [], tracked: tracked, style: style, dimmed: dimmed,
      floating: floatingWindowIDs)
  }
  let inactive = tracked.filter { $0.windowID != active?.windowID && !floatingWindowIDs.contains($0.windowID) }
  return WindowBorderRenderPlan(active: active, inactive: inactive, tracked: tracked, style: style, dimmed: dimmed,
      floating: floatingWindowIDs)
}

package func overviewWindowBorderAppearance(
  isSelected: Bool,
  isFloating: Bool = false,
  style: WindowBorderStyle,
  scale: Double
) -> (color: UInt32, width: Double)? {
  let width = style.width * scale
  guard style.enabled, width > 0 else { return nil }
  if isSelected {
    let color = style.activeColor(floating: isFloating)
    if windowBorderAlpha(of: color) > 0 {
      return (color, width)
    }
    if isFloating { return nil }
  }
  guard style.inactiveEnabled, windowBorderAlpha(of: style.inactiveColor) > 0 else {
    return nil
  }
  return (style.inactiveColor, width)
}

package func overviewWindowBorderGeometry(
  cardFrame: Rect,
  cardRadius: Double,
  width: Double,
  placement: WindowBorderPlacement
) -> (frame: Rect, radius: Double) {
  let inset = placement == .inside ? width / 2 : -width / 2
  return (
    Rect(
      x: cardFrame.x + inset,
      y: cardFrame.y + inset,
      width: cardFrame.width - inset * 2,
      height: cardFrame.height - inset * 2
    ),
    max(cardRadius - inset, 0)
  )
}

func borderCornerRadius(windowRadius: Double) -> Double {
  max(windowRadius, 0)
}

/// A window's corner radius when macOS does not say: borders and the ribbon's cards agree on it.
package let defaultWindowCornerRadius = 12.0

func resolvedWindowBorderRadius(nativeRadius: Double?) -> Double {
  guard let nativeRadius, nativeRadius.isFinite, nativeRadius >= 0 else {
    return defaultWindowCornerRadius
  }
  return nativeRadius
}

func resolvedWindowBorderFrame(
  nativeFrame: Rect?,
  observedFrame: Rect?,
  plannedFrame: Rect?
) -> Rect? {
  nativeFrame ?? observedFrame ?? plannedFrame
}

// Unverified position writes do not update observations, so the border follows
// a newer write. Observed size wins: unverified size writes may be clamped.
func displayedWindowBorderFrame(
  observed: (frame: Rect, sampledAt: TimeInterval)?,
  written: (point: CGPoint, size: CGSize?, writtenAt: TimeInterval)?
) -> Rect? {
  guard let written, written.writtenAt > observed?.sampledAt ?? -.infinity else {
    return observed?.frame
  }
  let size = observed.map { CGSize(width: $0.frame.width, height: $0.frame.height) } ?? written.size
  guard let size else { return nil }
  return Rect(x: written.point.x, y: written.point.y, width: size.width, height: size.height)
}

package func windowBorderAlpha(of color: UInt32) -> UInt8 {
  UInt8((color >> 24) & 0xff)
}

func borderOpacity(_ color: UInt32) -> Float {
  Float(windowBorderAlpha(of: color)) / 255
}

/// Focus moving to another monitor leaves the previous selection as that monitor's own, undimmed.
func selectionLeavesMonitor(from previous: Rect?, to next: Rect?, monitorFrames: [Rect]) -> Bool {
  guard let previous, let next, let monitor = monitorFrames.first(where: { $0.contains(centerOf: previous) })
  else { return false }
  return !monitor.contains(centerOf: next)
}
