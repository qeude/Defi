import AppKit
import DefiMacOS

/// An app's icon without its transparent margin, which wastes a fifth of a few points, and its main color.
struct MenuBarAppIcon {
  let image: NSImage
  let color: NSColor
  /// How light the icon is overall, from 0 to 1.
  let luminance: Double
  /// `NSColor.gray` has no hue or saturation to read, and raises.
  private static let gray = NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)

  init(_ icon: CGImage) {
    let side = 64
    guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else {
      image = NSImage(cgImage: icon, size: .zero)
      color = Self.gray
      luminance = 0.5
      return
    }
    context.interpolationQuality = .high
    context.draw(icon, in: CGRect(x: 0, y: 0, width: side, height: side))
    var bounds = CGRect.null
    var light = 0.0, count = 0.0
    // Similar colors count together, vivid ones more: a white glyph's plate names the app.
    var groups: [Int: (weight: Double, red: Double, green: Double, blue: Double)] = [:]
    if let pixels = context.data?.assumingMemoryBound(to: UInt8.self) {
      for y in 0..<side {
        for x in 0..<side {
          let pixel = pixels + (y * side + x) * 4
          // Skips the shadow and the antialiased rim.
          guard pixel[3] > 200 else { continue }
          bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
          let red = Double(pixel[0]) / 255, green = Double(pixel[1]) / 255, blue = Double(pixel[2]) / 255
          light += 0.2126 * red + 0.7152 * green + 0.0722 * blue
          count += 1
          let weight = 0.08 + max(red, green, blue) - min(red, green, blue)
          var group = groups[Int(red * 5) * 36 + Int(green * 5) * 6 + Int(blue * 5)] ?? (0, 0, 0, 0)
          group.weight += weight
          group.red += red * weight
          group.green += green * weight
          group.blue += blue * weight
          groups[Int(red * 5) * 36 + Int(green * 5) * 6 + Int(blue * 5)] = group
        }
      }
    }
    color = groups.values.max { $0.weight < $1.weight }.map {
      NSColor(srgbRed: $0.red / $0.weight, green: $0.green / $0.weight, blue: $0.blue / $0.weight, alpha: 1)
    } ?? Self.gray
    luminance = count > 0 ? light / count : 0.5
    let length = max(bounds.width, bounds.height)
    let square = CGRect(x: bounds.midX - length / 2, y: bounds.midY - length / 2, width: length, height: length)
      .integral.intersection(CGRect(x: 0, y: 0, width: side, height: side))
    let full = context.makeImage()
    image = NSImage(cgImage: (bounds.isNull ? nil : full?.cropping(to: square)) ?? icon, size: .zero)
  }

  /// The color for the bar behind the icon. A focused bar is opaque, so it moves away from the icon's own color.
  func plateColor(dark: Bool, focused: Bool, increaseContrast: Bool) -> NSColor {
    // A black or white icon would vanish into its own color.
    if color.saturationComponent < 0.2 {
      guard focused else { return NSColor(white: dark ? 0.8 : 0.4, alpha: 1) }
      return NSColor(white: dark ? (increaseContrast ? 1 : 0.92) : (increaseContrast ? 0.3 : 0.33), alpha: 1)
    }
    // Darkened, yellow turns olive; amber stays warm.
    let isYellow = (0.1...0.2).contains(color.hueComponent)
    if isYellow, dark != focused {
      return NSColor(hue: 0.115, saturation: color.saturationComponent, brightness: !focused ? 1 : increaseContrast ? 0.6 : 0.7, alpha: 1)
    }
    guard focused else { return dark ? color.blended(withFraction: 0.3, of: .white) ?? color : color }
    let fraction = dark ? (increaseContrast ? 0.8 : 0.65) : (increaseContrast ? 0.6 : 0.38)
    return color.blended(withFraction: fraction, of: dark ? .white : .black) ?? color
  }

  @MainActor private static var cache: [Int32: (source: CGImage, icon: MenuBarAppIcon)] = [:]

  @MainActor
  static func of(_ processID: Int32) -> MenuBarAppIcon? {
    guard let source = applicationIcon(processID) else { return nil }
    if let cached = cache[processID], cached.source === source { return cached.icon }
    if cache.count > 64 { cache.removeAll() }
    let icon = MenuBarAppIcon(source)
    cache[processID] = (source, icon)
    return icon
  }
}
