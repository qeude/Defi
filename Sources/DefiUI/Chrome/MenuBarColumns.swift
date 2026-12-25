import AppKit
import DefiConfig
import DefiMacOS

/// The columns item: one bar per column of the focused display's active workspace, in image points.
struct MenuBarColumnsLayout: Equatable {
  struct Bar: Equatable {
    var windowID: UInt64
    var rect: CGRect
    var windows: Int
    var alpha: CGFloat
    var tabbed = false
    /// The apps whose icons the bar shows, one per window; empty for plain bars.
    var processIDs: [Int32?] = []
    var focusedWindow = 0
    var isFocused = false
    var iconAlpha: CGFloat = 1
    /// The bar behind the other windows of a focused stack.
    var siblingAlpha: CGFloat = 1
  }

  var size: CGSize
  var bars: [Bar]
  /// The screen, over the columns it shows.
  var frame: CGRect
  /// Fills the bars behind icons with the apps' colors.
  var appColors = false
  var increaseContrast = false

  func windowID(atX x: CGFloat) -> UInt64? {
    bars.first { $0.rect.minX <= x && x <= $0.rect.maxX }?.windowID
      ?? bars.min { abs($0.rect.midX - x) < abs($1.rect.midX - x) }
        .flatMap { abs($0.rect.midX - x) <= $0.rect.width / 2 + menuBarColumnGap ? $0.windowID : nil }
  }
}

private let menuBarColumnGap: CGFloat = 2
private let menuBarColumnPadding: CGFloat = 3
private let menuBarColumnMinimum: CGFloat = 2
/// Points one screen width of columns takes while the item has room.
private let menuBarColumnsPerScreen: CGFloat = 18
private let menuBarColumnRailWidth: CGFloat = 2.6
private let menuBarColumnIconSize: CGFloat = 10
/// With icons, bars are wider and further apart, and always show around the icon.
private let menuBarIconColumnsPerScreen: CGFloat = 32
private let menuBarIconColumnGap: CGFloat = 3
private let menuBarIconColumnMinimum: CGFloat = 14
private let menuBarIconColumnRailWidth: CGFloat = 3

func menuBarColumnsLayout(
  _ monitor: MenuMonitor?, maxWidth: CGFloat, style: MenuBarColumnsStyle = .bars, appColors: Bool = false,
  increaseContrast: Bool = false
) -> MenuBarColumnsLayout {
  let height: CGFloat = 18
  guard let monitor, !monitor.columns.isEmpty, monitor.screenWidth > 0 else {
    return MenuBarColumnsLayout(size: CGSize(width: 12, height: height), bars: [],
      frame: CGRect(x: 1, y: 0.75, width: 10, height: 16.5))
  }
  let columns = monitor.columns
  let total = columns.reduce(0) { $0 + $1.width }
  let icons = style == .icons
  let gap = icons ? menuBarIconColumnGap : menuBarColumnGap
  let room = maxWidth - 2 * menuBarColumnPadding - gap * CGFloat(columns.count - 1)
  var scale = min((icons ? menuBarIconColumnsPerScreen : menuBarColumnsPerScreen) / monitor.screenWidth,
    max(room, 0) / max(total, 1))
  let minimums = columns.map { column in
    icons ? menuBarIconColumnMinimum + (column.tabbed ? menuBarIconColumnRailWidth : 0) : menuBarColumnMinimum
  }
  if icons {
    // Columns at their minimum leave less room to the others: each pass finds more of them.
    for _ in columns {
      let wide = zip(columns, minimums).filter { $0.width * scale > $1 }
      let narrow = zip(columns, minimums).filter { $0.width * scale <= $1 }.reduce(0) { $0 + $1.1 }
      guard !wide.isEmpty else { break }
      scale = min(scale, max(room - narrow, 0) / wide.reduce(0) { $0 + $1.0.width })
    }
  }
  var x = menuBarColumnPadding
  var bars: [MenuBarColumnsLayout.Bar] = []
  for (index, column) in columns.enumerated() {
    var width = max(minimums[index], column.width * scale)
    // An even number of whole points keeps the icons sharp and centered on every display.
    if icons {
      let rail = column.tabbed ? menuBarIconColumnRailWidth : 0
      width = ((width - rail) / 2).rounded(.down) * 2 + rail
    }
    let rect = CGRect(x: x, y: icons ? 2 : 3, width: width, height: icons ? 14 : 12)
    let center = column.x + column.width / 2
    let onScreen = center > 0 && center < monitor.screenWidth
    // With icons, the bar tells the focused column and the icon tells what is on screen.
    let strength: (focused: CGFloat, onScreen: CGFloat, offScreen: CGFloat) = !icons ? (1, 0.55, 0.28)
      : appColors ? (1, 0.45, 0.25) : (increaseContrast ? 0.95 : 0.8, 0.2, 0.12)
    let quiet = menuBarContrastAlpha(onScreen ? strength.onScreen : strength.offScreen,
      increaseContrast: increaseContrast, lift: icons ? 0.12 : 0.25)
    let alpha = index == monitor.focusedColumn ? strength.focused : quiet
    bars.append(.init(windowID: column.windowID, rect: rect, windows: column.windows, alpha: alpha,
      tabbed: column.tabbed, processIDs: icons ? column.processIDs : [], focusedWindow: icons ? column.focusedWindow : 0,
      isFocused: index == monitor.focusedColumn,
      iconAlpha: onScreen || index == monitor.focusedColumn ? 1 : increaseContrast ? 0.85 : 0.75, siblingAlpha: quiet))
    x = rect.maxX + gap
  }
  let width = (x - gap + menuBarColumnPadding - 0.001).rounded(.up)
  // Bars have gaps and minimum widths, so map each screen edge through the column it falls in.
  // An edge on a column boundary belongs to the column on screen: the next one for the left edge.
  func imageX(_ point: Double, leading: Bool) -> CGFloat {
    var previous: (end: Double, maxX: CGFloat)?
    for (column, bar) in zip(columns, bars) {
      if point < column.x {
        guard let previous, column.x > previous.end else { return bar.rect.minX - CGFloat(column.x - point) * scale }
        // A screen edge between two windows frames the whole column on screen.
        return leading ? bar.rect.minX : previous.maxX
      }
      if leading ? point < column.x + column.width : point <= column.x + column.width {
        return bar.rect.minX + CGFloat((point - column.x) / max(column.width, 1)) * bar.rect.width
      }
      previous = (column.x + column.width, bar.rect.maxX)
    }
    return bars[bars.count - 1].rect.maxX + CGFloat(point - (previous?.end ?? 0)) * scale
  }
  let inset: CGFloat = icons ? 0.5 : 0.75
  var minX = max(inset, imageX(0, leading: true) - 1.5)
  var maxX = min(width - inset, imageX(monitor.screenWidth, leading: false) + 1.5)
  // The one-point line fills whole pixels when centered on a half point.
  if icons { (minX, maxX) = (minX.rounded(.down) + 0.5, maxX.rounded(.up) - 0.5) }
  return MenuBarColumnsLayout(
    size: CGSize(width: width, height: height), bars: bars,
    frame: CGRect(x: minX, y: inset, width: max(maxX - minX, 3), height: height - 2 * inset), appColors: icons && appColors,
    increaseContrast: icons && increaseContrast)
}

func interpolate(_ from: MenuBarColumnsLayout, _ to: MenuBarColumnsLayout, _ t: CGFloat) -> MenuBarColumnsLayout {
  if t <= 0 { return from }
  if t >= 1 { return to }
  func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
  func mix(_ a: CGRect, _ b: CGRect) -> CGRect {
    CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: mix(a.width, b.width), height: mix(a.height, b.height))
  }
  let sources = Dictionary(from.bars.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
  let bars = to.bars.map { target -> MenuBarColumnsLayout.Bar in
    // A new column fades in where it lands.
    guard let source = sources[target.windowID] else { return .init(windowID: target.windowID, rect: target.rect,
      windows: target.windows, alpha: target.alpha * t, tabbed: target.tabbed,
      processIDs: target.processIDs, focusedWindow: target.focusedWindow, isFocused: target.isFocused, iconAlpha: target.iconAlpha * t,
      siblingAlpha: target.siblingAlpha * t) }
    return .init(windowID: target.windowID, rect: mix(source.rect, target.rect),
      windows: t < 0.5 ? source.windows : target.windows, alpha: mix(source.alpha, target.alpha),
      tabbed: t < 0.5 ? source.tabbed : target.tabbed,
      processIDs: t < 0.5 ? source.processIDs : target.processIDs,
      focusedWindow: t < 0.5 ? source.focusedWindow : target.focusedWindow,
      isFocused: t < 0.5 ? source.isFocused : target.isFocused,
      iconAlpha: mix(source.iconAlpha, target.iconAlpha), siblingAlpha: mix(source.siblingAlpha, target.siblingAlpha))
  }
  // Fixed widest width, content right-aligned: see the workspace marks.
  let width = max(from.size.width, to.size.width)
  let dx = width - mix(from.size.width, to.size.width)
  return MenuBarColumnsLayout(size: CGSize(width: width, height: to.size.height),
    bars: bars.map { var bar = $0; bar.rect.origin.x += dx; return bar },
    frame: mix(from.frame, to.frame).offsetBy(dx: dx, dy: 0), appColors: to.appColors, increaseContrast: to.increaseContrast)
}

/// One slice per window. Past three they would be too thin, so a taller stack shows the three around
/// the focused window.
func menuBarIconSlices(
  _ bar: MenuBarColumnsLayout.Bar, in body: CGRect, scale: CGFloat = 2
) -> [(rect: CGRect, processID: Int32?, isFocused: Bool)] {
  let count = min(bar.processIDs.count, 3)
  let first = min(max(bar.focusedWindow - 1, 0), bar.processIDs.count - count)
  // Two slices around one point would end between pixels without Retina.
  let gap: CGFloat = count == 2 && scale < 2 ? 2 : 1
  let height = (body.height - gap * CGFloat(count - 1)) / CGFloat(count)
  return (0..<count).map { index in
    (CGRect(x: body.minX, y: body.minY + CGFloat(index) * (height + gap), width: body.width, height: height),
      bar.processIDs[first + index], first + index == bar.focusedWindow)
  }
}

private func menuBarIconRect(in slice: CGRect, count: Int, scale: CGFloat) -> CGRect {
  let size: CGFloat = switch count {
  case 1: menuBarColumnIconSize
  case 2: 6
  default: slice.height
  }
  func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
  return CGRect(x: snap(slice.midX - size / 2), y: snap(slice.midY - size / 2), width: size, height: size)
}

private func menuBarFramePath(_ rect: CGRect, left: CGFloat, right: CGFloat) -> NSBezierPath {
  let limit = min(rect.width, rect.height) / 2
  let (left, right) = (min(left, limit), min(right, limit))
  let path = NSBezierPath()
  path.move(to: CGPoint(x: rect.minX + left, y: rect.minY))
  for (corner, next, radius) in [
    (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), right),
    (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY), right),
    (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY), left),
    (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), left),
  ] {
    path.appendArc(from: corner, to: next, radius: radius)
  }
  path.close()
  return path
}

/// The part of a bar right of its tab line.
private func menuBarColumnBody(_ bar: MenuBarColumnsLayout.Bar) -> CGRect {
  guard bar.tabbed, bar.rect.width >= 6 else { return bar.rect }
  let rail = bar.processIDs.isEmpty ? menuBarColumnRailWidth : menuBarIconColumnRailWidth
  return CGRect(x: bar.rect.minX + rail, y: bar.rect.minY, width: bar.rect.width - rail, height: bar.rect.height)
}

/// The bar of a column with icons: one rounded shape, split between its windows.
@MainActor
private func drawMenuBarIconColumn(
  _ bar: MenuBarColumnsLayout.Bar, in body: CGRect, icons: [Int32: MenuBarAppIcon], layout: MenuBarColumnsLayout, scale: CGFloat,
  ink: NSColor
) {
  guard let context = NSGraphicsContext.current else { return }
  let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  let slices = menuBarIconSlices(bar, in: body, scale: scale)
  context.saveGraphicsState()
  defer { context.restoreGraphicsState() }
  context.imageInterpolation = .high
  NSBezierPath(roundedRect: body, xRadius: 3, yRadius: 3).addClip()
  for slice in slices {
    let icon = slice.processID.flatMap { icons[$0] }
    let isFocused = bar.isFocused && slice.isFocused
    let color = layout.appColors
      ? icon?.plateColor(dark: dark, focused: isFocused, increaseContrast: layout.increaseContrast) ?? ink : ink
    // On a light bar, a full-strength plate would swallow black icons.
    let focusedAlpha = layout.appColors || dark || !isFocused ? bar.alpha : bar.alpha * 0.75
    color.withAlphaComponent(slice.isFocused ? focusedAlpha : bar.siblingAlpha).setFill()
    let radius: CGFloat = slices.count > 1 ? 1 : 0
    NSBezierPath(roundedRect: slice.rect, xRadius: radius, yRadius: radius).fill()
    guard let icon else { continue }
    context.saveGraphicsState()
    // A black icon on a dark bar, or a white one on a light bar, keeps its outline through a faint halo.
    let onDark = dark != isFocused
    if onDark ? icon.luminance < 0.3 : icon.luminance > 0.7 {
      let halo = NSShadow()
      // Shadows ignore the drawing scale.
      halo.shadowBlurRadius = 1.2 * scale
      halo.shadowOffset = .zero
      halo.shadowColor = onDark ? NSColor(white: 1, alpha: 0.7) : NSColor(white: 0, alpha: 0.35)
      halo.set()
    }
    icon.image.draw(in: menuBarIconRect(in: slice.rect, count: slices.count, scale: scale), from: .zero, operation: .sourceOver,
      fraction: bar.iconAlpha, respectFlipped: true, hints: nil)
    context.restoreGraphicsState()
  }
}

@MainActor
func menuBarColumnsImage(_ layout: MenuBarColumnsLayout) -> NSImage {
  var icons: [Int32: MenuBarAppIcon] = [:]
  for case let processID? in layout.bars.flatMap(\.processIDs) where icons[processID] == nil {
    icons[processID] = MenuBarAppIcon.of(processID)
  }
  // A template would flatten the icons to one color, so the rest follows the menu bar's appearance itself.
  let ink = icons.isEmpty ? NSColor.black : .labelColor
  let quiet = !icons.isEmpty
  func strokeFrame(scale: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    // The screen edge passes behind the icons of a column half off screen.
    for bar in layout.bars where !bar.processIDs.isEmpty {
      let slices = menuBarIconSlices(bar, in: menuBarColumnBody(bar), scale: scale)
      let icons = slices.reduce(CGRect.null) { $0.union(menuBarIconRect(in: $1.rect, count: slices.count, scale: scale)) }
      let clip = NSBezierPath(rect: CGRect(origin: .zero, size: layout.size))
      clip.append(NSBezierPath(roundedRect: icons, xRadius: icons.width * 0.22, yRadius: icons.width * 0.22))
      clip.windingRule = .evenOdd
      clip.addClip()
    }
    ink.withAlphaComponent(quiet && !layout.increaseContrast ? 0.5 : 0.9).setStroke()
    // Around whole columns the corners follow their plates. Across a column they are tighter, or no straight
    // line would show above and below its icon.
    func radius(_ x: CGFloat) -> CGFloat {
      guard quiet else { return 3 }
      return layout.bars.contains { $0.rect.minX < x && x < $0.rect.maxX } ? 2.5 : 4.5
    }
    let path = menuBarFramePath(layout.frame, left: radius(layout.frame.minX), right: radius(layout.frame.maxX))
    path.lineWidth = quiet ? 1 : 1.2
    path.stroke()
  }
  let image = NSImage(size: layout.size, flipped: true) { _ in
    let scale = max(abs(NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform.a ?? 2), 1)
    if quiet { strokeFrame(scale: scale) }
    for bar in layout.bars {
      ink.withAlphaComponent(layout.appColors ? bar.alpha * 0.7 : bar.alpha).setFill()
      let body = menuBarColumnBody(bar)
      // A tabbed column: a thin rail line left of its bar, as on the desktop.
      if bar.tabbed, bar.rect.width >= 6 {
        let line = quiet ? CGSize(width: scale < 2 ? 1 : 1.5, height: 10) : CGSize(width: 1.4, height: 9)
        NSBezierPath(roundedRect: CGRect(origin: CGPoint(x: bar.rect.minX, y: body.midY - line.height / 2), size: line),
          xRadius: 0.7, yRadius: 0.7).fill()
      }
      if !bar.processIDs.isEmpty {
        drawMenuBarIconColumn(bar, in: body, icons: icons, layout: layout, scale: scale, ink: ink)
        continue
      }
      // Past three stacked windows the slices would be thinner than a point.
      let count = min(bar.windows, 3)
      let slice = (body.height - CGFloat(count - 1)) / CGFloat(count)
      for index in 0..<count {
        let rect = CGRect(x: body.minX, y: body.minY + CGFloat(index) * (slice + 1),
          width: body.width, height: slice)
        NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
      }
    }
    if !quiet { strokeFrame(scale: scale) }
    return true
  }
  image.isTemplate = icons.isEmpty
  return image
}
