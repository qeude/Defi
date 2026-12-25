import AppKit
import DefiConfig
import DefiMacOS

/// The columns item: one bar per column of the focused display's active workspace, in image points.
struct MenuBarColumnsLayout: Equatable {
  struct Bar: Equatable {
    var windowID: UInt64
    var rect: CGRect
  }

  /// The part of a bar one window takes. A window keeps its cell from one column to the next.
  struct Cell: Equatable {
    var windowID: UInt64
    var processID: Int32?
    var column: Int
    var row: Int
    var rect: CGRect
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var alpha: CGFloat
    /// From 0 to 1, for the focused window.
    var focus: CGFloat = 0
    var iconSize: CGFloat = 0
    var iconAlpha: CGFloat = 0
    /// The window that had this place, while its icon fades out.
    var replaced: Replaced?
  }

  struct Replaced: Equatable {
    var processID: Int32?
    var iconAlpha: CGFloat
    var progress: CGFloat
  }

  /// The line left of a tabbed column.
  struct Rail: Equatable {
    var windowID: UInt64
    var rect: CGRect
    var alpha: CGFloat
  }

  var size: CGSize
  var bars: [Bar] = []
  var cells: [Cell] = []
  var rails: [Rail] = []
  /// The screen, over the columns it shows.
  var frame: CGRect
  var leftRadius: CGFloat = 3
  var rightRadius: CGFloat = 3
  var style = MenuBarColumnsStyle.bars
  /// Fills the bars behind icons with the apps' colors.
  var appColors = false
  var increaseContrast = false
  /// Between two layouts, where nothing snaps to pixels.
  var isMoving = false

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
  let icons = style == .icons
  guard let monitor, !monitor.columns.isEmpty, monitor.screenWidth > 0 else {
    return icons
      ? MenuBarColumnsLayout(size: CGSize(width: 12, height: height), frame: CGRect(x: 1.5, y: 0.5, width: 9, height: 17),
        leftRadius: 4.5, rightRadius: 4.5, style: style, appColors: appColors, increaseContrast: increaseContrast)
      : MenuBarColumnsLayout(size: CGSize(width: 12, height: height), frame: CGRect(x: 1, y: 0.75, width: 10, height: 16.5))
  }
  let columns = monitor.columns
  let total = columns.reduce(0) { $0 + $1.width }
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
  var cells: [MenuBarColumnsLayout.Cell] = []
  var rails: [MenuBarColumnsLayout.Rail] = []
  // With icons, the bar tells the focused column and the icon tells what is on screen.
  let strength: (focused: CGFloat, onScreen: CGFloat, offScreen: CGFloat) = !icons ? (1, 0.55, 0.28)
    : appColors ? (1, 0.45, 0.25) : (increaseContrast ? 0.95 : 0.8, 0.2, 0.12)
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
    let isFocused = index == monitor.focusedColumn
    let quiet = menuBarContrastAlpha(onScreen ? strength.onScreen : strength.offScreen,
      increaseContrast: increaseContrast, lift: icons ? 0.12 : 0.25)
    let windowID = column.windows.indices.contains(column.focusedWindow) ? column.windows[column.focusedWindow].id : 0
    bars.append(.init(windowID: windowID, rect: rect))
    var body = rect
    // A tabbed column: a thin rail line left of its bar, as on the desktop.
    if column.tabbed, rect.width >= 6 {
      let line = icons ? CGSize(width: 1.5, height: 10) : CGSize(width: 1.4, height: 9)
      rails.append(.init(windowID: windowID,
        rect: CGRect(origin: CGPoint(x: rect.minX, y: rect.midY - line.height / 2), size: line),
        alpha: (isFocused ? strength.focused : quiet) * (appColors && icons ? 0.7 : 1)))
      let inset = icons ? menuBarIconColumnRailWidth : menuBarColumnRailWidth
      body = CGRect(x: rect.minX + inset, y: rect.minY, width: rect.width - inset, height: rect.height)
    }
    // Past three windows the slices would be thinner than a point, so a taller stack shows the three around
    // the focused one.
    let count = min(column.windows.count, 3)
    let first = min(max(column.focusedWindow - 1, 0), column.windows.count - count)
    let slice = (body.height - CGFloat(count - 1)) / CGFloat(max(count, 1))
    for row in 0..<count {
      let window = column.windows[first + row]
      let focused = isFocused && (!icons || first + row == column.focusedWindow)
      cells.append(.init(windowID: window.id, processID: icons ? window.processID : nil, column: index, row: row,
        rect: CGRect(x: body.minX, y: body.minY + CGFloat(row) * (slice + 1), width: body.width, height: slice),
        topRadius: !icons ? 1.5 : row == 0 ? 3 : 1, bottomRadius: !icons ? 1.5 : row == count - 1 ? 3 : 1,
        alpha: focused ? strength.focused : quiet, focus: focused ? 1 : 0,
        iconSize: !icons ? 0 : count == 1 ? menuBarColumnIconSize : count == 2 ? 6 : slice,
        iconAlpha: !icons ? 0 : onScreen || isFocused ? 1 : increaseContrast ? 0.85 : 0.75))
    }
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
  // Around whole columns the corners follow their bars. Across a column they are tighter, or no straight
  // line would show above and below its icon.
  func radius(_ x: CGFloat) -> CGFloat {
    !icons ? 3 : bars.contains { $0.rect.minX < x && x < $0.rect.maxX } ? 2.5 : 4.5
  }
  return MenuBarColumnsLayout(
    size: CGSize(width: width, height: height), bars: bars, cells: cells, rails: rails,
    frame: CGRect(x: minX, y: inset, width: max(maxX - minX, 3), height: height - 2 * inset),
    leftRadius: radius(minX), rightRadius: radius(maxX), style: style, appColors: icons && appColors,
    increaseContrast: icons && increaseContrast)
}

/// Windows in both layouts move to their new place. Another window at the same place fades into it, so
/// changing workspace morphs its columns. The rest fades in or out where it stands.
func interpolate(_ from: MenuBarColumnsLayout, _ to: MenuBarColumnsLayout, _ t: CGFloat) -> MenuBarColumnsLayout {
  if t <= 0 { return from }
  if t >= 1 { return to }
  // The last frame before the end stays on screen when the item keeps its size, so it lands exactly.
  let isMoving = t < 0.9999, t = isMoving ? t : 1
  func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { isMoving ? a + (b - a) * t : b }
  func mix(_ a: CGRect, _ b: CGRect) -> CGRect {
    CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: mix(a.width, b.width), height: mix(a.height, b.height))
  }
  // Fixed widest width, content right-aligned: see the workspace marks.
  let width = max(from.size.width, to.size.width)
  let (fromX, toX) = (width - from.size.width, width - to.size.width)

  let targets = Set(to.cells.map(\.windowID))
  let sources = Dictionary(from.cells.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
  var leaving = from.cells.filter { !targets.contains($0.windowID) }
  let arriving = to.cells.map { target -> MenuBarColumnsLayout.Cell in
    var cell = target
    var source = sources[target.windowID]
    if source == nil, let index = leaving.firstIndex(where: { $0.column == target.column && $0.row == target.row }) {
      source = leaving.remove(at: index)
    }
    guard let source else {
      cell.rect.origin.x += toX
      cell.alpha *= t
      cell.iconAlpha *= t
      return cell
    }
    cell.rect = mix(source.rect.offsetBy(dx: fromX, dy: 0), target.rect.offsetBy(dx: toX, dy: 0))
    cell.topRadius = mix(source.topRadius, target.topRadius)
    cell.bottomRadius = mix(source.bottomRadius, target.bottomRadius)
    cell.alpha = mix(source.alpha, target.alpha)
    cell.focus = mix(source.focus, target.focus)
    cell.iconSize = mix(source.iconSize, target.iconSize)
    if source.processID == target.processID {
      cell.iconAlpha = mix(source.iconAlpha, target.iconAlpha)
    } else {
      cell.iconAlpha = target.iconAlpha * t
      cell.replaced = .init(processID: source.processID, iconAlpha: source.iconAlpha * (1 - t), progress: t)
    }
    return cell
  }
  let departing = leaving.map { source -> MenuBarColumnsLayout.Cell in
    var cell = source
    cell.rect.origin.x += fromX
    cell.alpha *= 1 - t
    cell.iconAlpha *= 1 - t
    cell.replaced = nil
    return cell
  }

  let rails = to.rails.map { target -> MenuBarColumnsLayout.Rail in
    var rail = target
    if let source = from.rails.first(where: { $0.windowID == target.windowID }) {
      rail.rect = mix(source.rect.offsetBy(dx: fromX, dy: 0), target.rect.offsetBy(dx: toX, dy: 0))
      rail.alpha = mix(source.alpha, target.alpha)
    } else {
      rail.rect.origin.x += toX
      rail.alpha *= t
    }
    return rail
  } + from.rails.filter { source in !to.rails.contains { $0.windowID == source.windowID } }.map { source in
    .init(windowID: source.windowID, rect: source.rect.offsetBy(dx: fromX, dy: 0), alpha: source.alpha * (1 - t))
  }

  var layout = to
  layout.size.width = width
  layout.bars = to.bars.map { .init(windowID: $0.windowID, rect: $0.rect.offsetBy(dx: toX, dy: 0)) }
  layout.cells = departing + arriving
  layout.rails = rails
  layout.frame = mix(from.frame.offsetBy(dx: fromX, dy: 0), to.frame.offsetBy(dx: toX, dy: 0))
  layout.leftRadius = mix(from.leftRadius, to.leftRadius)
  layout.rightRadius = mix(from.rightRadius, to.rightRadius)
  layout.isMoving = isMoving
  return layout
}

private func menuBarFramePath(_ rect: CGRect, left: CGFloat, right: CGFloat) -> NSBezierPath {
  menuBarRoundedPath(rect, topLeft: left, topRight: right, bottomRight: right, bottomLeft: left)
}

/// In a flipped image, where the top is the smallest y.
private func menuBarRoundedPath(
  _ rect: CGRect, topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat
) -> NSBezierPath {
  if topLeft == topRight, topRight == bottomRight, bottomRight == bottomLeft {
    return NSBezierPath(roundedRect: rect, xRadius: topLeft, yRadius: topLeft)
  }
  // A thin slice rounds one side past half its height when the other side leaves the room.
  func fit(_ radius: CGFloat, across vertical: CGFloat, beside horizontal: CGFloat) -> CGFloat {
    min(radius, max(rect.height / 2, rect.height - vertical), max(rect.width / 2, rect.width - horizontal))
  }
  let start = fit(topLeft, across: bottomLeft, beside: topRight)
  let path = NSBezierPath()
  path.move(to: CGPoint(x: rect.minX + start, y: rect.minY))
  for (corner, next, radius) in [
    (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY),
      fit(topRight, across: bottomRight, beside: topLeft)),
    (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
      fit(bottomRight, across: topRight, beside: bottomLeft)),
    (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY),
      fit(bottomLeft, across: topLeft, beside: bottomRight)),
    (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), start),
  ] {
    path.appendArc(from: corner, to: next, radius: radius)
  }
  path.close()
  return path
}

private extension MenuBarColumnsLayout {
  func rect(of cell: Cell, scale: CGFloat) -> CGRect {
    guard style == .icons, !isMoving else { return cell.rect }
    // Slices of 6.5 points would end between pixels without Retina.
    let minY = (cell.rect.minY * scale).rounded(.up) / scale, maxY = (cell.rect.maxY * scale).rounded(.down) / scale
    return CGRect(x: cell.rect.minX, y: minY, width: cell.rect.width, height: maxY - minY)
  }

  func iconRect(of cell: Cell, scale: CGFloat) -> CGRect {
    let rect = rect(of: cell, scale: scale)
    func snap(_ value: CGFloat) -> CGFloat { isMoving ? value : (value * scale).rounded() / scale }
    return CGRect(x: snap(rect.midX - cell.iconSize / 2), y: snap(rect.midY - cell.iconSize / 2),
      width: cell.iconSize, height: cell.iconSize)
  }
}

@MainActor
private func drawMenuBarIconCell(
  _ cell: MenuBarColumnsLayout.Cell, icons: [Int32: MenuBarAppIcon], layout: MenuBarColumnsLayout, scale: CGFloat
) {
  guard let context = NSGraphicsContext.current else { return }
  let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  func plate(_ processID: Int32?) -> NSColor {
    guard layout.appColors, let icon = processID.flatMap({ icons[$0] }) else { return .labelColor }
    func color(_ focused: Bool) -> NSColor {
      icon.plateColor(dark: dark, focused: focused, increaseContrast: layout.increaseContrast)
    }
    return cell.focus <= 0 ? color(false) : cell.focus >= 1 ? color(true)
      : color(false).blended(withFraction: cell.focus, of: color(true)) ?? color(true)
  }
  var color = plate(cell.processID)
  if let replaced = cell.replaced, layout.appColors {
    color = plate(replaced.processID).blended(withFraction: replaced.progress, of: color) ?? color
  }
  // On a light bar, a full-strength plate would swallow black icons.
  let alpha = layout.appColors || dark ? cell.alpha : cell.alpha * (1 - 0.25 * cell.focus)
  let path = menuBarRoundedPath(layout.rect(of: cell, scale: scale), topLeft: cell.topRadius, topRight: cell.topRadius,
    bottomRight: cell.bottomRadius, bottomLeft: cell.bottomRadius)
  color.withAlphaComponent(alpha).setFill()
  path.fill()

  context.saveGraphicsState()
  defer { context.restoreGraphicsState() }
  context.imageInterpolation = .high
  path.addClip()
  func draw(_ processID: Int32?, alpha: CGFloat) {
    guard alpha > 0, let icon = processID.flatMap({ icons[$0] }) else { return }
    context.saveGraphicsState()
    defer { context.restoreGraphicsState() }
    // A black icon on a dark bar, or a white one on a light bar, keeps its outline through a faint halo.
    let onDark = dark != (cell.focus > 0.5)
    if onDark ? icon.luminance < 0.3 : icon.luminance > 0.7 {
      let halo = NSShadow()
      // Shadows ignore the drawing scale.
      halo.shadowBlurRadius = 1.2 * scale
      halo.shadowOffset = .zero
      halo.shadowColor = onDark ? NSColor(white: 1, alpha: 0.7) : NSColor(white: 0, alpha: 0.35)
      halo.set()
    }
    icon.image.draw(in: layout.iconRect(of: cell, scale: scale), from: .zero, operation: .sourceOver,
      fraction: alpha, respectFlipped: true, hints: nil)
  }
  if let replaced = cell.replaced { draw(replaced.processID, alpha: replaced.iconAlpha) }
  draw(cell.processID, alpha: cell.iconAlpha)
}

@MainActor
func menuBarColumnsImage(_ layout: MenuBarColumnsLayout) -> NSImage {
  let showsIcons = layout.style == .icons
  var icons: [Int32: MenuBarAppIcon] = [:]
  for case let processID? in layout.cells.flatMap({ [$0.processID, $0.replaced?.processID] }) where icons[processID] == nil {
    icons[processID] = MenuBarAppIcon.of(processID)
  }
  // A template would flatten the icons to one color, so the rest follows the menu bar's appearance itself.
  let ink = showsIcons ? NSColor.labelColor : .black
  func strokeFrame(scale: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    if showsIcons {
      // The screen edge passes behind the icons of a column half off screen, and between those of a stack.
      let visible = layout.cells.filter { $0.iconAlpha > 0.5 }
      let covered = layout.isMoving ? visible.map { layout.iconRect(of: $0, scale: scale) }
        : Dictionary(grouping: visible, by: \.column).values.map { cells in
          cells.reduce(CGRect.null) { $0.union(layout.iconRect(of: $1, scale: scale)) }
        }
      for rect in covered {
        let clip = NSBezierPath(rect: CGRect(origin: .zero, size: layout.size))
        clip.append(NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.22, yRadius: rect.width * 0.22))
        clip.windingRule = .evenOdd
        clip.addClip()
      }
    }
    ink.withAlphaComponent(showsIcons && !layout.increaseContrast ? 0.5 : 0.9).setStroke()
    let path = menuBarFramePath(layout.frame, left: layout.leftRadius, right: layout.rightRadius)
    path.lineWidth = showsIcons ? 1 : 1.2
    path.stroke()
  }
  let image = NSImage(size: layout.size, flipped: true) { _ in
    let scale = max(abs(NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform.a ?? 2), 1)
    if showsIcons { strokeFrame(scale: scale) }
    for rail in layout.rails {
      var rect = rail.rect
      if showsIcons, scale < 2 { rect.size.width = 1 }
      ink.withAlphaComponent(rail.alpha).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 0.7, yRadius: 0.7).fill()
    }
    for cell in layout.cells {
      if showsIcons {
        drawMenuBarIconCell(cell, icons: icons, layout: layout, scale: scale)
      } else {
        ink.withAlphaComponent(cell.alpha).setFill()
        NSBezierPath(roundedRect: cell.rect, xRadius: cell.topRadius, yRadius: cell.topRadius).fill()
      }
    }
    if !showsIcons { strokeFrame(scale: scale) }
    return true
  }
  image.isTemplate = !showsIcons
  return image
}
