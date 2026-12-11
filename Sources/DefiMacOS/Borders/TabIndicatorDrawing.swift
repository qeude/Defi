import AppKit
import DefiCore
import DefiModel
import QuartzCore

/// The tab rail's colours, resolved for an appearance on the main thread, so the overlay
/// can draw them off it.
package struct TabIndicatorColors: @unchecked Sendable {
  package let fill: CGColor
  package let edge: CGColor
  package let shadowOpacity: Float
  /// The disc behind the shown tab's icon, and behind it in a column without the focus.
  package let selection: CGColor
  package let unfocusedSelection: CGColor
  /// A tab whose app has no icon.
  package let dot: CGColor
  /// The icons of the tabs not shown, and of the one under the pointer.
  package let iconOpacity: Float
  package let hoveredOpacity: Float

  @MainActor
  package init(appearance: NSAppearance) {
    let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let opaque = contrast || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    // The rail sits on the wallpaper, so it brings its own backdrop, as a page control does.
    fill = NSColor(white: dark ? 0.17 : 0.985, alpha: opaque ? 1 : 0.93).cgColor
    edge = (dark ? NSColor(white: 1, alpha: contrast ? 0.5 : 0.13) : NSColor(white: 0, alpha: contrast ? 0.45 : 0.09)).cgColor
    shadowOpacity = dark ? 0.45 : 0.16
    let label = NSColor(white: dark ? 1 : 0, alpha: 1)
    selection = label.withAlphaComponent(contrast ? 0.3 : dark ? 0.2 : 0.12).cgColor
    unfocusedSelection = label.withAlphaComponent(contrast ? 0.18 : dark ? 0.1 : 0.06).cgColor
    dot = label.withAlphaComponent(contrast ? 0.45 : 0.25).cgColor
    iconOpacity = contrast ? 0.75 : 0.5
    hoveredOpacity = 0.9
  }
}

/// Icon size, room between icons, the rail's padding, and the disc behind the shown tab.
package let tabRailIcon = 14.0
package let tabRailGap = 4.0
package let tabRailInset = (tabIndicatorWidth - tabRailIcon) / 2
package let tabRailSelection = tabIndicatorWidth - 2

/// The rail's height for `count` tabs.
func tabRailHeight(count: Int) -> Double {
  guard count > 0 else { return 0 }
  return 2 * tabRailInset + Double(count) * tabRailIcon + Double(count - 1) * tabRailGap
}

/// The rail's frame beside a window `height` tall, in a layer whose origin is the window's
/// bottom-left corner: centred in the room the column keeps left of the window.
func tabRailFrame(count: Int, windowHeight height: Double) -> CGRect {
  let railHeight = min(tabRailHeight(count: count), height)
  return CGRect(x: -tabIndicatorReserve, y: ((height - railHeight) / 2).rounded(),
    width: tabIndicatorWidth, height: railHeight)
}

/// Each tab's icon in the rail, first tab on top, origin at the rail's bottom.
func tabRailIconFrames(count: Int) -> [CGRect] {
  let top = tabRailHeight(count: count) - tabRailInset
  return (0..<count).map { index in
    CGRect(x: tabRailInset, y: top - tabRailIcon - Double(index) * (tabRailIcon + tabRailGap),
      width: tabRailIcon, height: tabRailIcon)
  }
}

/// What the rail shows: the disc under the shown tab, and how strongly each icon draws.
package struct TabRailStyle: Equatable {
  package var selection: CGRect
  package var selectionColor: CGColor
  package var opacities: [Float]

  package init(selection: CGRect, selectionColor: CGColor, opacities: [Float]) {
    self.selection = selection
    self.selectionColor = selectionColor
    self.opacities = opacities
  }
}

func tabRailStyle(
  _ indicator: TabIndicator, focused: Bool, colors: TabIndicatorColors, hovered: Int? = nil
) -> TabRailStyle {
  let frames = tabRailIconFrames(count: indicator.tabs.count)
  let shown = frames[indicator.selected]
  let inset = (tabRailSelection - tabRailIcon) / 2
  return TabRailStyle(
    selection: shown.insetBy(dx: -inset, dy: -inset),
    selectionColor: focused ? colors.selection : colors.unfocusedSelection,
    opacities: indicator.tabs.indices.map { index in
      index == indicator.selected ? 1 : index == hovered ? colors.hoveredOpacity : colors.iconOpacity
    })
}

/// Styles `rail` as the tab rail, a capsule with each tab's app icon and a disc behind the
/// shown one, and gives it `style`. `icons` holds each tab's app icon, in tab order, placed at
/// `iconFrames`: down the rail beside a column, unless the Overview lays it flat. The caller
/// places the rail.
package func layoutTabRail(
  _ rail: CALayer, style: TabRailStyle, icons: [CGImage?], iconFrames: [CGRect]? = nil, colors: TabIndicatorColors
) {
  CATransaction.begin()
  CATransaction.setDisableActions(true)
  let radius = min(rail.bounds.width, rail.bounds.height) / 2
  rail.backgroundColor = colors.fill
  rail.cornerRadius = radius
  rail.cornerCurve = .continuous
  rail.borderColor = colors.edge
  rail.borderWidth = 0.5
  rail.shadowColor = .black
  rail.shadowOpacity = colors.shadowOpacity
  rail.shadowRadius = 3
  rail.shadowOffset = CGSize(width: 0, height: -1)
  rail.shadowPath = CGPath(roundedRect: rail.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
  if !(rail.sublayers ?? []).contains(where: { $0.name == "selection" }) {
    let selection = CALayer()
    selection.name = "selection"
    rail.insertSublayer(selection, at: 0)
  }
  var tabs = tabRailIcons(rail)
  while tabs.count < icons.count {
    let tab = CALayer()
    tab.name = "tab"
    tab.contentsGravity = .resizeAspect
    tab.minificationFilter = .trilinear
    rail.addSublayer(tab)
    tabs.append(tab)
  }
  for extra in tabs.dropFirst(icons.count) { extra.removeFromSuperlayer() }
  for (tab, (icon, frame)) in zip(tabs, zip(icons, iconFrames ?? tabRailIconFrames(count: icons.count))) {
    tab.contents = icon
    // An app without an icon keeps the plain dot.
    tab.frame = icon == nil ? frame.insetBy(dx: frame.width * 2 / 7, dy: frame.height * 2 / 7) : frame
    tab.cornerRadius = icon == nil ? tab.frame.width / 2 : 0
    tab.backgroundColor = icon == nil ? colors.dot : nil
  }
  applyTabRailStyle(rail, style)
  CATransaction.commit()
}

func tabRailIcons(_ rail: CALayer) -> [CALayer] { (rail.sublayers ?? []).filter { $0.name == "tab" } }

/// The rail's current style, as drawn.
func tabRailCurrentStyle(_ rail: CALayer) -> TabRailStyle? {
  guard let selection = (rail.sublayers ?? []).first(where: { $0.name == "selection" }),
    let color = selection.backgroundColor else { return nil }
  return TabRailStyle(selection: selection.frame, selectionColor: color,
    opacities: tabRailIcons(rail).map(\.opacity))
}

func applyTabRailStyle(_ rail: CALayer, _ style: TabRailStyle) {
  if let selection = (rail.sublayers ?? []).first(where: { $0.name == "selection" }) {
    selection.frame = style.selection
    selection.cornerRadius = style.selection.width / 2
    selection.backgroundColor = style.selectionColor
  }
  for (tab, opacity) in zip(tabRailIcons(rail), style.opacities) { tab.opacity = opacity }
}
