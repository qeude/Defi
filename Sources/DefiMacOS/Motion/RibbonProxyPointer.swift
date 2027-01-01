import AppKit
import CoreMedia
import CoreVideo
import DefiConfig
import DefiCore
import DefiModel
import OSLog
import QuartzCore
import ScreenCaptureKit
import Synchronization
import VideoToolbox


enum RibbonProxyDrag: Equatable {
  case idle
  case carrying(WindowID)
  /// A tiled window resized by the pointer: its proxy follows the native frame.
  case stretching(WindowID)
  /// Another display's carried window is over this one: it previews the drop here.
  case hosting(WindowID)
  case dropping(WindowID)
  /// A scroll gesture moves the whole ribbon.
  case panning

  var heldWindowID: WindowID? {
    switch self {
    case .carrying(let id), .stretching(let id), .hosting(let id): id
    case .idle, .dropping, .panning: nil
    }
  }
}


/// Global top-left coordinates to the overlay's layer space. The panel's layer tree
/// keeps AppKit's bottom-left origin (a layer-backed root is never geometry-flipped).
func ribbonProxyLocal(_ frame: Rect, in area: Rect) -> CGRect {
  CGRect(x: frame.x - area.x, y: area.y + area.height - frame.y - frame.height,
    width: frame.width, height: frame.height)
}

func ribbonProxyLocal(_ point: CGPoint, in area: Rect) -> CGPoint {
  CGPoint(x: point.x - area.x, y: area.y + area.height - point.y)
}

let ribbonProxyShadowPad: CGFloat = 36
let ribbonProxyRestingShadowOpacity: Float = 0.67
private let ribbonProxyShadowCorner: CGFloat = 12
/// A blurred rounded rectangle, nine-sliced over each window: drawn once, then only
/// stretched by the compositor.
let ribbonProxyShadowImage: CGImage? = {
  let side = 2 * (ribbonProxyShadowPad + ribbonProxyShadowCorner) + 2, scale: CGFloat = 2
  guard let context = CGContext(data: nil, width: Int(side * scale), height: Int(side * scale),
    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
  context.scaleBy(x: scale, y: scale)
  // The shape sits outside the canvas; only its shadow lands inside.
  let shape = CGRect(x: ribbonProxyShadowPad, y: ribbonProxyShadowPad,
    width: side - 2 * ribbonProxyShadowPad, height: side - 2 * ribbonProxyShadowPad)
  context.setShadow(offset: CGSize(width: 1_000 * scale, height: 0), blur: 28,
    color: CGColor(gray: 0, alpha: 0.45))
  context.addPath(CGPath(roundedRect: shape.offsetBy(dx: -1_000, dy: 0),
    cornerWidth: ribbonProxyShadowCorner, cornerHeight: ribbonProxyShadowCorner, transform: nil))
  context.setFillColor(CGColor(gray: 0, alpha: 1))
  context.fillPath()
  return context.makeImage()
}()
package let ribbonProxyShadowCenter: CGRect = {
  let side = 2 * (ribbonProxyShadowPad + ribbonProxyShadowCorner) + 2
  let edge = (ribbonProxyShadowPad + ribbonProxyShadowCorner) / side
  return CGRect(x: edge, y: edge, width: 2 / side, height: 2 / side)
}()

/// Commits and flushes now; a commit slow enough to cost the compositor a frame is logged.
func ribbonProxyCommit(_ line: Int) {
  let start = CACurrentMediaTime()
  MotionSignpost.cause("commit") {
    CATransaction.commit()
    CATransaction.flush()
  }
  let ms = (CACurrentMediaTime() - start) * 1_000
  if ms > 2 { ribbonProxyLogger.notice("slow-commit line=\(line) ms=\(Int(ms))") }
}

package let ribbonProxyCornersKey = "defiWindowCorners"

func ribbonProxyCorners(_ layer: CALayer) -> WindowCorners {
  layer.value(forKey: ribbonProxyCornersKey) as? WindowCorners ?? WindowCorners(defaultWindowCornerRadius)
}
let ribbonProxyTabCountKey = "defiTabCount"

func ribbonProxySublayerFrames(_ layer: CALayer, size: CGSize,
  borderStyle: WindowBorderStyle?) -> [(CALayer, CGRect)] {
  (layer.sublayers ?? []).compactMap { sublayer in
    switch sublayer.name {
    case "content", "fresh", "card": return (sublayer, CGRect(origin: .zero, size: size))
    case "dim":
      sublayer.setWindowCorners(ribbonProxyCorners(layer))
      return (sublayer, CGRect(origin: .zero, size: size))
    // The shadow falls 6 pt below the window, like the system's.
    case "shadow":
      let pad = ribbonProxyShadowPad
      return (sublayer, CGRect(x: -pad, y: -pad - 6, width: size.width + 2 * pad, height: size.height + 2 * pad))
    case "icon":
      return (sublayer, CGRect(x: size.width / 2 - 32, y: size.height / 2 - 32, width: 64, height: 64))
    case "badge":
      return (sublayer, nativeFullscreenBadgeFrame(sublayer.bounds.size, in: size))
    case "border":
      guard let borderStyle else { return nil }
      // The native ring exactly: outside, it starts at the window edge and keeps its curve.
      let outset = borderStyle.placement == .outside ? borderStyle.width : 0
      sublayer.setWindowCorners(ribbonProxyCorners(layer).outset(by: outset))
      return (sublayer, CGRect(x: -outset, y: -outset, width: size.width + 2 * outset,
        height: size.height + 2 * outset))
    case "tabs":
      // It stays centred beside the card, as the native rail beside the window.
      return (sublayer, tabRailFrame(
        count: sublayer.value(forKey: ribbonProxyTabCountKey) as? Int ?? 0, windowHeight: size.height))
    default: return nil
    }
  }
}

/// Flashes an accent ring on a stretched window as it meets the app's width limit.
func ribbonProxyLimitPulse(_ layer: CALayer, borderStyle: WindowBorderStyle?) {
  let ring = layer.sublayers?.first { $0.name == "limit" } ?? {
    let ring = CALayer()
    ring.name = "limit"; ring.cornerCurve = .continuous; ring.borderWidth = 3; ring.opacity = 0
    layer.addSublayer(ring)
    return ring
  }()
  ring.frame = layer.bounds
  ring.setWindowCorners(ribbonProxyCorners(layer))
  ring.borderColor = ribbonProxyAccentColor(borderStyle)
  let flash = CAKeyframeAnimation(keyPath: "opacity")
  flash.values = [0, 1, 0]
  flash.keyTimes = [0, 0.25, 1]
  flash.duration = 0.3
  ribbonProxyStartNow(flash, on: ring, key: "limit")
}

struct RibbonProxyStretchSibling {
  let layer: CALayer
  let base: Rect
  let pictureSize: CGSize
  let edgeColor: CGColor?
}

struct RibbonProxyStretch {
  let id: WindowID
  let layer: CALayer
  let area: Rect
  /// The held window's frame when the gesture started, and every other ribbon window's.
  let base: Rect
  /// The window's own width bounds: the app refuses to go past them.
  let widths: ClosedRange<Double>
  /// Other windows stacked in the same column, stretched horizontally in lockstep.
  let siblings: [RibbonProxyStretchSibling]
  let ribbon: [(CALayer, Rect)]
  /// Set when the held window is pinned: the whole strip follows its inner edge.
  var pin: PinnedColumnReach?
  /// The workspace's own pinned columns when the held one is the display's: they keep against it and yield to it.
  var yielding: [(pin: ColumnPin, window: RibbonProxyStretchSibling)] = []
  /// The wallpaper around the pinned columns on the held one's side, which grows and shrinks with them.
  var cover: RibbonProxyPinCover?
  let borderStyle: WindowBorderStyle?
  /// The captured picture's size and edge colour, read once: a frame pulled wider than the
  /// picture shows the edge colour beyond it, never the wallpaper.
  let pictureSize: CGSize
  let edgeColor: CGColor?
  /// A trackpad tap marks the width limit; `input.haptics` and a trackpad drag only.
  var haptics = false
  /// Whether the pointer pulls past a width limit, so only reaching it gives feedback.
  var clamped = false
  /// Fixed at the first event: the pointer's start, the native frame then, which edge moves.
  var anchor: (pointerX: Double, frame: Rect, movesLeft: Bool)?
}

struct RibbonProxyPinCover {
  let layer: CALayer
  let span: ClosedRange<Double>
  let bounds: CGSize
  let wallpaper: CGRect

  func place(_ span: ClosedRange<Double>) {
    layer.frame = CGRect(x: span.lowerBound, y: 0, width: span.upperBound - span.lowerBound, height: bounds.height)
    layer.contentsRect = CGRect(
      x: wallpaper.minX + wallpaper.width * layer.frame.minX / bounds.width, y: wallpaper.minY,
      width: wallpaper.width * layer.frame.width / bounds.width, height: wallpaper.height)
  }

  /// Follows the inner edge, `shift` points from where the drag began.
  func follow(_ shift: Double, left: Bool) {
    place(left ? 0...max(span.upperBound + shift, 0)
      : min(span.lowerBound + shift, span.upperBound)...span.upperBound)
  }
}

func ribbonInnerEdgeShift(_ pin: PinnedColumnReach, held: Rect, originalBase: Rect) -> Double {
  pin.edge.isLeft ? held.x + held.width - originalBase.x - originalBase.width : held.x - originalBase.x
}

/// Computes how another window in the strip reacts when `originalBase` stretches horizontally to `held`.
func ribbonStretchWindowRect(_ window: Rect, held: Rect, originalBase: Rect, pin: PinnedColumnReach? = nil) -> Rect {
  if let pin {
    let shift = pin.stripShift(innerEdge: ribbonInnerEdgeShift(pin, held: held, originalBase: originalBase))
    return Rect(x: window.x + shift, y: window.y, width: window.width, height: window.height)
  }
  if abs(window.x - originalBase.x) < 1 && abs(window.width - originalBase.width) < 1 {
    return Rect(x: held.x, y: window.y, width: held.width, height: window.height)
  }
  let left = held.x - originalBase.x
  let right = held.x + held.width - originalBase.x - originalBase.width
  let shift = window.x >= originalBase.x + originalBase.width - 1 ? right
    : window.x + window.width <= originalBase.x + 1 ? left : 0
  return Rect(x: window.x + shift, y: window.y, width: window.width, height: window.height)
}

/// The ribbon following a scroll gesture: each layer's resting centre, shifted by the
/// travel. Past `bounds` the shift meets the rubber band.
struct RibbonProxyPan {
  let id: UInt64
  let area: Rect
  let ribbon: [(CALayer, CGPoint)]
  /// Down the workspace stack instead of along the strip; shifts are in global
  /// coordinates (y grows downward).
  let vertical: Bool
  /// Where the ribbon is drawn when the gesture starts, from rest.
  let start: Double
  let scale: Double
  let bounds: ClosedRange<Double>
  let dimension: Double
  let stiffness: Double

  func shift(travel: Double) -> Double {
    rubberBanded(start + travel * scale, bounds: bounds, dimension: dimension, stiffness: stiffness)
  }

  /// The travel kept within the strip's ends, or `slack` past them.
  func limited(_ travel: Double, slack: Double = 0) -> Double {
    min(max(travel, (bounds.lowerBound - start) / scale - slack), (bounds.upperBound - start) / scale + slack)
  }
}

/// The resting bounds widened to where the overlay drew the strip, so a gesture starting
/// mid-motion does not jump into the rubber band.
public func ribbonPanBounds(_ bounds: ClosedRange<Double>, start: Double) -> ClosedRange<Double> {
  min(bounds.lowerBound, start)...max(bounds.upperBound, start)
}

/// Follows the pointer on the main thread at every display refresh. Mouse events
/// were not enough: while the WindowServer drags a window by its title bar they
/// arrive irregularly, and the proxy jumped between them.
final class RibbonProxyPointerTrack: @unchecked Sendable {
  enum Mode {
    /// The carried proxy keeps the native window's offset from the pointer.
    case carry(id: WindowID, layer: CALayer, area: Rect, grab: CGPoint?)
    /// The held edge follows the pointer; the ribbon shifts with it.
    case stretch(RibbonProxyStretch)
    /// The ribbon follows a scroll gesture's travel.
    case pan(RibbonProxyPan)
  }

  package static let shared = RibbonProxyPointerTrack()
  private let lock = NSLock()
  private var mode: Mode?
  /// Copies of the carried window on the other displays previewing its drop.
  private var guests: [(layer: CALayer, area: Rect)] = []
  /// The running scroll gesture's travel, written from the input thread.
  private var panTravel: (id: UInt64, samples: PanResampler, wheel: WheelGlide?)?
  /// The last pan the overlay could not draw.
  private var refusedPan: UInt64?
  /// Whether motions are drawn on the overlay at all.
  private var enabled = false
  /// What the layers show: the pointer, or a pan's travel as x. The same input again
  /// changes nothing on screen, so its frame commits nothing.
  private var drawnInput: CGPoint?
  /// The pointer the display link read last, and the refresh that shows it.
  private var pointerFrame: (point: CGPoint, time: CFTimeInterval)?
  /// Counts modes, so a frame drawn for one never writes back into the next.
  private var modeGeneration: UInt64 = 0

  /// `time` is when the fingers were there, on the display link's clock.
  func setPanTravel(_ pan: (id: UInt64, travel: Double), at time: TimeInterval, isWheel: Bool = false) {
    let now = CACurrentMediaTime()
    lock.withLock {
      if panTravel?.id != pan.id { panTravel = (pan.id, PanResampler(), isWheel ? WheelGlide() : nil) }
      if isWheel { panTravel?.wheel?.target = pan.travel } else { panTravel?.samples.add(pan.travel, time: time, now: now) }
    }
  }

  var isEnabled: Bool {
    get { lock.withLock { enabled } }
    set { lock.withLock { enabled = newValue } }
  }

  func refusePan(_ id: UInt64) { lock.withLock { refusedPan = id } }
  func refused(_ id: UInt64) -> Bool { lock.withLock { refusedPan == id } }

  /// A wheel pan's travel kept within the strip's ends, which a wheel cannot spring back from. A point more, never
  /// drawn, tells the release it pushed against that end: the column there takes focus, as after a swipe. Nil once
  /// something else took the overlay from it.
  func wheelTravel(_ pan: (id: UInt64, travel: Double)) -> Double? {
    lock.withLock {
      guard case .pan(let drawn) = mode, drawn.id == pan.id else {
        return panTravel?.id == pan.id && panTravel?.wheel?.isDrawn == true ? nil : pan.travel
      }
      return drawn.limited(pan.travel, slack: 1)
    }
  }

  func set(_ mode: Mode?, display: CGDirectDisplayID? = nil) {
    lock.withLock {
      self.mode = mode; drawnInput = nil; modeGeneration &+= 1
      if mode == nil { guests = []; pointerFrame = nil }
    }
    let displayID: CGDirectDisplayID? = mode == nil ? nil : display
    DispatchQueue.main.async { MainActor.assumeIsolated { RibbonProxyPointerTicker.shared.run(on: displayID) } }
  }

  var isStretching: Bool { lock.withLock { if case .stretch = mode { true } else { false } } }
  /// A pan follows the fingers, not the pointer.
  var followsPointer: Bool {
    lock.withLock {
      switch mode {
      case .carry, .stretch: true
      case .pan, nil: false
      }
    }
  }
  /// Where the display link last read the pointer (global top-left coordinates), and the
  /// refresh that shows it: what the held window follows, so a drag reads the same.
  var latestPointer: (point: CGPoint, time: CFTimeInterval)? { lock.withLock { pointerFrame } }

  /// Another motion moved the layers this track holds: the next frame places them again.
  func redraw() { lock.withLock { drawnInput = nil } }

  func addGuest(_ layer: CALayer, area: Rect) { lock.withLock { guests.append((layer, area)); drawnInput = nil } }
  func removeGuest(_ layer: CALayer?) { lock.withLock { guests.removeAll { $0.layer === layer } } }

  /// `point` is in global top-left coordinates, shown at the refresh at `time`; a pan ignores it.
  func move(to point: CGPoint, at time: CFTimeInterval? = nil) {
    guard let (current, guests, input, generation) = lock.withLock({
      () -> (Mode, [(layer: CALayer, area: Rect)], CGPoint, UInt64)? in
      guard let activeMode = self.mode else { return nil }
      var input = point
      if case .pan(let pan) = activeMode {
        var travel: Double?
        if self.panTravel?.id == pan.id {
          // The first notch came before the strip's ends were known.
          if let target = self.panTravel?.wheel?.target { self.panTravel?.wheel?.target = pan.limited(target) }
          travel = self.panTravel?.wheel?.advance(to: time)
            ?? self.panTravel?.samples.travel(at: time ?? CACurrentMediaTime())
        }
        input = CGPoint(x: travel ?? 0, y: 0)
      } else if let time {
        self.pointerFrame = (point, time)
      }
      return input == self.drawnInput ? nil : (activeMode, self.guests, input, self.modeGeneration)
    })
    else { return }
    var mode = current
    var drawn: CGPoint? = input
    CATransaction.begin(); CATransaction.setDisableActions(true)
    switch mode {
    case .carry(let id, let layer, let area, let grab):
      let local = ribbonProxyLocal(point, in: area)
      // Read with the pointer, at the same instant: the window kept moving since the
      // drag was detected, and an older position left the proxy trailing the cursor.
      let offset = grab ?? ribbonProxyNativeFrames([id])[id].map { native in
        let frame = ribbonProxyLocal(native, in: area)
        return CGPoint(x: frame.midX - local.x, y: frame.midY - local.y)
      } ?? CGPoint(x: layer.position.x - local.x, y: layer.position.y - local.y)
      layer.removePositionAnimations()
      var position = CGPoint(x: local.x + offset.x, y: local.y + offset.y)
      // Like the native window it stands for, the proxy stops at the menu bar: under it,
      // the menu bar shows the wallpaper and hid the window's top.
      if let visibleTop = RibbonProxyStore.shared.screen(containing: area)?.visibleFrame.y {
        position.y = min(position.y, area.y + area.height - visibleTop - layer.bounds.height / 2)
      }
      layer.position = position
      for guest in guests {
        let there = ribbonProxyLocal(point, in: guest.area)
        guest.layer.removePositionAnimations()
        guest.layer.position = CGPoint(x: there.x + offset.x, y: there.y + offset.y)
      }
      mode = .carry(id: id, layer: layer, area: area, grab: offset)
    case .stretch(var stretch):
      if stretch.anchor == nil, let start = ribbonProxyNativeFrames([stretch.id])[stretch.id] {
        // The pointer is on the held edge; a fast drag may already have resized the native frame.
        stretch.anchor = (Double(point.x), start, Double(point.x) < start.x + start.width / 2)
      }
      if let anchor = stretch.anchor {
        let delta = point.x - anchor.pointerX
        let pulled = anchor.frame.width + (anchor.movesLeft ? -delta : delta)
        let width = min(max(pulled, stretch.widths.lowerBound), stretch.widths.upperBound)
        let clamped = width != pulled
        if clamped, !stretch.clamped {
          ribbonProxyLimitPulse(stretch.layer, borderStyle: stretch.borderStyle)
          if stretch.haptics { DispatchQueue.main.async { playAlignmentHaptic() } }
        }
        stretch.clamped = clamped
        func applyStretched(_ layer: CALayer, rect: Rect, pictureSize: CGSize, edgeColor: CGColor?) {
          let frame = ribbonProxyLocal(rect, in: stretch.area)
          layer.removeAllAnimations()
          layer.frame = frame
          for (sublayer, subframe) in ribbonProxySublayerFrames(layer, size: frame.size,
            borderStyle: stretch.borderStyle) {
            sublayer.removeAllAnimations(); sublayer.frame = subframe
            if sublayer.name == "content" {
              let fills = frame.width > pictureSize.width + 0.5 || frame.height > pictureSize.height + 0.5
              sublayer.backgroundColor = fills ? edgeColor : nil
            }
          }
        }
        let held = Rect(x: anchor.movesLeft ? anchor.frame.x + anchor.frame.width - width : anchor.frame.x,
          y: anchor.frame.y, width: width, height: anchor.frame.height)
        applyStretched(stretch.layer, rect: held, pictureSize: stretch.pictureSize, edgeColor: stretch.edgeColor)
        for sibling in stretch.siblings {
          applyStretched(sibling.layer,
            rect: ribbonStretchWindowRect(sibling.base, held: held, originalBase: stretch.base),
            pictureSize: sibling.pictureSize, edgeColor: sibling.edgeColor)
        }
        if let pin = stretch.pin {
          let shift = ribbonInnerEdgeShift(pin, held: held, originalBase: stretch.base)
          stretch.cover?.follow(pin.innermostShift(innerEdge: shift), left: pin.edge.isLeft)
          for (place, window) in stretch.yielding {
            applyStretched(window.layer, rect: pin.yieldingFrame(window.base, at: place, innerEdge: shift),
              pictureSize: window.pictureSize, edgeColor: window.edgeColor)
          }
        }
        for (layer, base) in stretch.ribbon {
          let moved = ribbonProxyLocal(ribbonStretchWindowRect(base, held: held, originalBase: stretch.base,
            pin: stretch.pin), in: stretch.area)
          layer.removePositionAnimations()
          layer.position = CGPoint(x: moved.midX, y: moved.midY)
        }
      } else {
        // Nothing drawn yet: the next frame reads the native frame again.
        drawn = nil
      }
      mode = .stretch(stretch)
    case .pan(let pan):
      let shift = pan.shift(travel: Double(input.x))
      for (layer, rest) in pan.ribbon {
        layer.removePositionAnimations(keepingDrift: true)
        layer.position = pan.vertical ? CGPoint(x: rest.x, y: rest.y - shift) : CGPoint(x: rest.x + shift, y: rest.y)
      }
    }
    ribbonProxyCommit(#line)
    let updated = mode
    lock.withLock {
      guard modeGeneration == generation else { return }
      self.mode = updated
      drawnInput = drawn
    }
  }
}

/// A CGImage carrying the capture's colour space: an untagged IOSurface is read as
/// sRGB and Display P3 windows looked washed out next to the real ones.
func ribbonProxyTaggedImage(_ buffer: CVPixelBuffer) -> CGImage? {
  var image: CGImage?
  VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
  return image
}


/// Reads the cursor once per frame while a window is held, and moves a pan's ribbon.
@MainActor
final class RibbonProxyPointerTicker: NSObject {
  package static let shared = RibbonProxyPointerTicker()
  private var link: CADisplayLink?
  private var displayID: CGDirectDisplayID?
  /// The screen the link ticks with (AppKit coordinates), and the primary screen's height.
  private var linkScreen = CGRect.null
  private var primaryHeight: CGFloat = 0

  /// Ticks at the refresh of the display holding the window, none without one.
  func run(on displayID: CGDirectDisplayID?) {
    guard displayID != self.displayID else { return }
    self.displayID = displayID
    guard let displayID, let screen = NSScreen.screens.first(where: { $0.displayID == displayID })
      ?? NSScreen.screens.first
    else {
      link?.invalidate(); link = nil
      return
    }
    tick(with: screen)
  }

  private func tick(with screen: NSScreen) {
    link?.invalidate()
    let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
    let rate = RibbonProxyStore.shared.allScreens.first { $0.displayID == screen.displayID }?.refreshRate
      ?? Double(screen.maximumFramesPerSecond)
    link.preferredFrameRateRange = ribbonProxyFrameRateRange(rate)
    link.add(to: .main, forMode: .common)
    self.link = link
    linkScreen = screen.frame
    primaryHeight = NSScreen.screens.first?.frame.height ?? 0
  }

  @objc private func tick(_ link: CADisplayLink) {
    let track = RibbonProxyPointerTrack.shared
    guard track.followsPointer else { return track.move(to: .zero, at: link.timestamp) }
    let system = NSEvent.mouseLocation
    let pointer = mousePointerLocation(system: CGPoint(x: system.x, y: primaryHeight - system.y))
    let location = CGPoint(x: pointer.x, y: primaryHeight - pointer.y)
    track.move(to: pointer, at: link.targetTimestamp)
    // A window carried onto another display follows the pointer at that display's refresh.
    if !linkScreen.contains(location), let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) {
      tick(with: screen)
    }
  }
}

extension NSScreen {
  var displayID: CGDirectDisplayID? {
    (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
  }
}
