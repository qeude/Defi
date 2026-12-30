import AppKit
import DefiCore
import DefiModel
import QuartzCore
import SwiftUI

/// The radius of each corner of a window. macOS 27 fits the bottom ones to a display with round corners.
package struct WindowCorners: Hashable, Sendable {
  package var top: Double
  package var bottomLeft: Double
  package var bottomRight: Double

  package init(top: Double, bottomLeft: Double, bottomRight: Double) {
    self.top = top
    self.bottomLeft = bottomLeft
    self.bottomRight = bottomRight
  }

  package init(_ radius: Double) { self.init(top: radius, bottomLeft: radius, bottomRight: radius) }

  var areEven: Bool { top == bottomLeft && top == bottomRight }
  var largest: Double { max(top, bottomLeft, bottomRight) }

  func outset(by distance: Double) -> WindowCorners {
    WindowCorners(top: top + distance, bottomLeft: bottomLeft + distance, bottomRight: bottomRight + distance)
  }
}

/// A display with round corners, in the coordinates windows are laid out in.
struct RoundScreen: Equatable, Sendable {
  let frame: Rect
  let radius: Double
}

/// The corners macOS 27.3 gives a window that has `radius` elsewhere, measured on AppKit's own windows:
/// from the display's radius in its very corner, evenly down to `radius` at that distance from it.
func windowCorners(radius: Double, frame: Rect, screens: [RoundScreen]) -> WindowCorners {
  var corners = WindowCorners(radius)
  guard radius > 0 else { return corners }
  for screen in screens where screen.radius > radius {
    func fitted(_ side: Double) -> Double {
      let gap = max(side, abs(screen.frame.y + screen.frame.height - frame.y - frame.height))
      return max(radius, screen.radius - gap * (screen.radius - radius) / screen.radius)
    }
    corners.bottomLeft = max(corners.bottomLeft, fitted(abs(frame.x - screen.frame.x)))
    corners.bottomRight = max(
      corners.bottomRight, fitted(abs(screen.frame.x + screen.frame.width - frame.x - frame.width)))
  }
  return corners
}

/// Zero when macOS does not say or layers cannot draw uneven corners: every corner then keeps the window's radius.
@MainActor
func screenCornerRadius(_ screen: NSScreen, layersTakeCornerRadii: Bool = layersTakeCornerRadii) -> Double {
  guard layersTakeCornerRadii, screen.responds(to: NSSelectorFromString("_cornerRadius")),
    let radius = (screen.value(forKey: "_cornerRadius") as? NSNumber)?.doubleValue, radius.isFinite
  else { return 0 }
  return max(radius, 0)
}

private let layerCornerRadiiType = "{CACornerRadii={CGSize=dd}{CGSize=dd}{CGSize=dd}{CGSize=dd}}"

private let layersTakeCornerRadii: Bool = {
  guard let setter = class_getInstanceMethod(CALayer.self, NSSelectorFromString("setCornerRadii:")),
    let type = method_copyArgumentType(setter, 2) else { return false }
  defer { free(type) }
  return String(cString: type) == layerCornerRadiiType
}()

extension CALayer {
  /// Rounds a layer whose y axis points up. Uneven corners are free on a layer that clips its
  /// sublayers; its own border or fill then costs the GPU over ten times more, for its whole area. Once set, the four radii win over `cornerRadius`,
  /// so a layer rounded here is always rounded here.
  func setWindowCorners(_ corners: WindowCorners) {
    cornerRadius = corners.top
    guard layersTakeCornerRadii else { return }
    let radii = [corners.top, corners.top, corners.bottomRight, corners.bottomLeft].map { CGSize(width: $0, height: $0) }
    radii.withUnsafeBytes {
      setValue(NSValue(bytes: $0.baseAddress!, objCType: layerCornerRadiiType), forKey: "cornerRadii")
    }
  }
}

/// A dim cut to its window by the clip alone. The fill outgrows any window, so no resize has to move it.
func makeWindowDimLayer() -> CALayer {
  let dim = CALayer(), fill = CALayer()
  dim.cornerCurve = .continuous
  dim.masksToBounds = true
  fill.frame = CGRect(x: 0, y: 0, width: 16_384, height: 16_384)
  fill.backgroundColor = CGColor(gray: 0, alpha: 1)
  dim.addSublayer(fill)
  return dim
}

/// A ring with uneven corners, stretched between them by the compositor: `corners` are its outer ones.
struct WindowRingImage {
  let contents: CGImage
  let scale: Double
  let center: CGRect

  /// The first image of a process takes over 2 ms, the next ones far less: drawn before a motion needs one.
  static let warmUp: Void = DispatchQueue.global(qos: .userInitiated).async {
    _ = WindowRingImage(corners: WindowCorners(top: 16, bottomLeft: 26, bottomRight: 16), width: 4,
      color: CGColor(gray: 1, alpha: 1), scale: 2)
  }

  init?(corners: WindowCorners, width: Double, color: CGColor, scale: Double) {
    // A continuous corner reaches about 1.53 times its radius along each side.
    let reach = (corners.largest * 1.6 + width).rounded(.up), side = reach * 2 + 1
    let pixels = Int((side * scale).rounded(.up))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.scaleBy(x: scale, y: scale)
    for inset in [0, width] {
      // SwiftUI's y axis points down: its top is the bottom of the bitmap.
      let shape = UnevenRoundedRectangle(
        topLeadingRadius: max(corners.bottomLeft - inset, 0), bottomLeadingRadius: max(corners.top - inset, 0),
        bottomTrailingRadius: max(corners.top - inset, 0), topTrailingRadius: max(corners.bottomRight - inset, 0),
        style: .continuous)
      context.addPath(shape.path(in: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: inset, dy: inset)).cgPath)
    }
    context.setFillColor(color)
    context.fillPath(using: .evenOdd)
    guard let image = context.makeImage() else { return nil }
    contents = image
    self.scale = scale
    center = CGRect(x: reach / side, y: reach / side, width: 1 / side, height: 1 / side)
  }
}
