import AppKit
import DefiConfig
import DefiCore
import DefiModel
import QuartzCore
import DefiMacOS

let overviewSelectionFadeDuration: TimeInterval = 0.1
let overviewFilterDimmedOpacity: Float = 0.3
// Ease-out cubic, as the Overview's other transitions (`animatedScalar`).
@MainActor let overviewEaseOut = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1)

struct OverviewFilterPresentation: Equatable {
  var query = ""
  var matchCount = 0
  var dimmedWindowIDs = Set<WindowID>()
}

// The overview is a retained layer tree: a refresh moves existing textures and the
// compositor blends them, so no frame rasterizes the panel on the main thread.
@MainActor
final class OverviewView: NSView {
  let monitorID: MonitorID
  private weak var delegate: OverviewViewDelegate?
  private var snapshot: OverviewSnapshot?
  private var projection: OverviewProjection?
  private var selection: OverviewSelection?
  // Stable per window, so VoiceOver keeps its place across reads.
  private var accessibilityCards: [WindowID: OverviewAccessibilityElement] = [:]
  private var drag: OverviewDragPresentation?
  private var borderStyle = WindowBorderStyle(config: BordersConfig())
  private var windowCornerRadius = OverviewStyle.standard.cornerRadius
  private(set) var desktopImage: NSImage?
  // Cross-fades the wallpaper on the next render; Core Animation runs the fade.
  private var desktopFadeDuration: TimeInterval = 0
  var animatesSelection = false
  var filter = OverviewFilterPresentation() {
    didSet {
      guard oldValue != filter else { return }
      needsDisplay = true
      filterField.update(query: filter.query, matchCount: filter.matchCount)
      showFilterField(animated: animatesSelection && !AccessibilityDisplayOptions.shared.reduceMotion)
    }
  }
  /// `[overview].search_bar`: a band above the cards keeps the field; otherwise it shows only with a query.
  var showsSearchBar = true {
    didSet {
      guard oldValue != showsSearchBar else { return }
      needsDisplay = true
      showFilterField(animated: false)
    }
  }
  let filterField = OverviewFilterField()
  // Cards darken as they pass under the band. A backdrop blur here dropped most frames of the zoom.
  private let bandShade = CAGradientLayer()
  private var bandShadeOpacity: CGFloat = 0
  var hasDesktopImage: Bool { desktopImage != nil }
  private var previews: [WindowID: WindowPicture] = [:]
  private var blurredPreviews: [WindowID: CGImage] = [:]
  var surfaceWindowIDs = Set<WindowID>() {
    didSet { if oldValue != surfaceWindowIDs { needsDisplay = true } }
  }
  var suppressedSurfaceWindowIDs = Set<WindowID>() {
    didSet { if oldValue != suppressedSurfaceWindowIDs { needsDisplay = true } }
  }
  private var previewOpacities: [WindowID: Double] = [:]
  // Image being replaced, kept underneath until the new preview finishes fading in.
  private var outgoingPreviews: [WindowID: WindowPicture] = [:]
  /// Previews that arrived below full opacity: their next render starts a Core Animation fade.
  private var revealing = Set<WindowID>()
  /// Where the pointer last moved while the Overview is open; a hand shows over a card or a scroll arrow.
  var pointer: NSPoint? {
    didSet { if pointer != nil || oldValue != nil { showCursor() } }
  }
  private(set) var showsHand = false
  private var mouseDownPoint: NSPoint?
  private var mouseDownWindowID: WindowID?
  private var mouseDownOverflow: (workspaceID: WorkspaceID, direction: Int)?
  private var leftDragStarted = false
  private var rightDragPoint: NSPoint?
  /// Command held as a scroll starts keeps it on the strip under the pointer, momentum included.
  private var scrollsStrip = false
  private var springsBack = false
  private var iconCache: [String: NSImage] = [:]
  private let titleScrimImage = overviewLabelBitmap(size: CGSize(width: 1, height: 128), scale: 1) {
    let stop: (CGFloat) -> (NSColor, CGFloat) = { (NSColor.black.withAlphaComponent(overviewTitleScrimAlpha(progress: $0, opacity: 1)), $0) }
    NSGradient(colorsAndLocations: stop(0), stop(0.25), stop(0.5), stop(0.75), stop(0.9), stop(0.97), (.clear, 1))?
      .draw(from: NSPoint(x: 0.5, y: 0), to: NSPoint(x: 0.5, y: 128), options: [])
  }
  private let titleCache = OverviewTitleCache()
  /// Each tab icon on a card, which names its window on hover.
  private struct TabToolTip: Equatable { let cardWindowID: WindowID; let windowID: WindowID; let rect: CGRect }
  private var tabToolTips: [TabToolTip] = []
  /// Resolved once per render for the tabbed cards.
  private var tabColors = TabIndicatorColors(appearance: NSAppearance(named: .aqua)!)
  var titleRasterizationCount: Int { titleCache.rasterizationCount }
  var titleByteCount: Int { titleCache.byteCount }
  private var labelImages: [String: NSImage] = [:]
  private(set) var presentationUpdateCount = 0
  private(set) var renderCount = 0

  private let canvas = CALayer()
  private var workspaceLayers: [WorkspaceID: OverviewWorkspaceLayers] = [:]
  private var cardLayers: [WindowID: OverviewCardLayers] = [:]
  private var borderLayers: [WindowID: CALayer] = [:]
  private var ringStates: [WindowID: OverviewRingState] = [:]
  private let overlayLayer = CALayer()
  private let dragLayer = CALayer()
  private let dragPreview = CALayer()
  private let dragBorder = CALayer()
  private let dragTitle = CATextLayer()
  private let dropBand = CALayer()
  private let dropLine = CALayer()

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  init(monitorID: MonitorID, delegate: OverviewViewDelegate) {
    self.monitorID = monitorID
    self.delegate = delegate
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    dragLayer.backgroundColor = NSColor(calibratedWhite: 0.18, alpha: 0.94).cgColor
    dragBorder.borderWidth = 3
    dragTitle.isWrapped = true
    dragPreview.masksToBounds = true
    dragLayer.addSublayer(dragPreview)
    dragLayer.addSublayer(dragBorder)
    dragLayer.addSublayer(dragTitle)
    dropBand.cornerRadius = 10
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(String(localized: "Defi Overview"))
    bandShade.zPosition = 999
    addSubview(filterField)
    filterField.onMarkedTextChanged = { [weak self] _ in
      self?.filterMarkedTextChanged()
    }
  }

  private func filterMarkedTextChanged() {
    showFilterField(animated: animatesSelection && !AccessibilityDisplayOptions.shared.reduceMotion)
  }

  override func layout() {
    super.layout()
    layoutFilterField()
  }

  private func showFilterField(animated: Bool) {
    filterField.compact = !showsSearchBar
    filterField.setShown(showsSearchBar || !filter.query.isEmpty || filterField.isComposing, animated: animated)
    layoutFilterField()
  }

  /// The strip above the cards that holds the filter field, below the menu bar.
  var reservedTop: CGFloat {
    guard showsSearchBar else { return 0 }
    let menuBar = window?.screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 0
    return menuBar + 20 + OverviewFilterField.height + 20
  }

  /// Where workspaces project: the whole view below the band.
  var projectionBounds: CGRect {
    CGRect(x: 0, y: reservedTop, width: bounds.width, height: max(bounds.height - reservedTop, 1))
  }

  private func layoutFilterField() {
    let size = filterField.fittingSize
    let band = reservedTop
    // Without the band, above the Dock, or the bottom edge when the Dock is elsewhere.
    let bottomInset = window?.screen.map { $0.visibleFrame.minY - $0.frame.minY } ?? 0
    filterField.frame = NSRect(x: (bounds.width - size.width) / 2,
      y: showsSearchBar ? band - 20 - size.height : bounds.height - bottomInset - 32 - size.height,
      width: size.width, height: size.height)
    guard showsSearchBar, let layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if bandShade.superlayer !== layer { layer.addSublayer(bandShade) }
    bandShade.frame = CGRect(x: 0, y: 0, width: bounds.width, height: band + 64)
    bandShade.locations = [0, NSNumber(value: Double(band / (band + 64))), 1]
    CATransaction.commit()
  }

  func discardPreviewImages() {
    previews.removeAll(keepingCapacity: false)
    blurredPreviews.removeAll(keepingCapacity: false)
    outgoingPreviews.removeAll(keepingCapacity: false)
    previewOpacities.removeAll()
    revealing.removeAll()
    drag = nil
    dragLayer.isHidden = true
    dragTitle.string = nil
    dragPreview.contents = nil
    if let snapshot {
      let apps = Set(snapshot.windows.values.map(\.appID))
      iconCache = iconCache.filter { apps.contains($0.key) }
    }
    // Titles and icons stay: bounded (4 MB, current windows only), and drawing them again cost
    // every opening ~15 ms.
    titleCache.trim()
    // Layers retain their textures; dropping them releases the images with the caches.
    for card in cardLayers.values { card.root.removeFromSuperlayer() }
    cardLayers.removeAll()
    needsDisplay = true
  }

  func setDesktopImage(_ image: NSImage?, fadeDuration: TimeInterval = 0) {
    desktopFadeDuration = desktopImage != nil && image != nil ? fadeDuration : 0
    desktopImage = image
    needsDisplay = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @discardableResult
  func update(
    snapshot: OverviewSnapshot,
    projection: OverviewProjection,
    selection: OverviewSelection?,
    drag: OverviewDragPresentation?,
    borderStyle: WindowBorderStyle,
    windowCornerRadius: Double,
    previews: [WindowID: WindowPicture],
    blurredPreviews: [WindowID: CGImage] = [:],
    previewOpacities: [WindowID: Double]
  ) -> Bool {
    var visibleWindowIDs = Set(projection.workspaces.flatMap(\.windows).map(\.windowID))
    // A card dragged in from another display brings its picture along.
    if let drag, drag.localPoint != nil { visibleWindowIDs.insert(drag.windowID) }
    let visiblePreviews = previews.filter { visibleWindowIDs.contains($0.key) }
    let visibleBlurs = blurredPreviews.filter { visiblePreviews[$0.key] != nil }
    let visibleOpacities = previewOpacities.filter { visiblePreviews[$0.key] != nil }
    guard self.snapshot != snapshot || self.projection != projection
      || self.selection != selection || self.drag != drag
      || self.borderStyle != borderStyle || self.windowCornerRadius != windowCornerRadius
      || self.previews != visiblePreviews || self.previewOpacities != visibleOpacities
      || self.blurredPreviews != visibleBlurs
    else { return false }
    presentationUpdateCount += 1
    if self.snapshot != snapshot { titleCache.prune(windowIDs: Set(snapshot.windows.keys)) }
    let selectionChanged = self.selection?.windowID != selection?.windowID
    self.snapshot = snapshot
    self.projection = projection
    self.selection = selection
    if let pointer, !leftDragStarted, pointsAtCardOrArrow(pointer) != showsHand { showCursor() }
    if selectionChanged, !accessibilityCards.isEmpty {
      for (windowID, element) in accessibilityCards {
        element.setAccessibilitySelected(selection?.windowID == windowID)
      }
      NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }
    self.drag = drag
    self.borderStyle = borderStyle
    self.windowCornerRadius = windowCornerRadius
    self.previews = visiblePreviews
    self.blurredPreviews = visibleBlurs
    self.previewOpacities = visibleOpacities
    dropSettledOutgoingPreviews()
    needsDisplay = true
    return true
  }

  func updatePreview(_ picture: WindowPicture, blurred: CGImage?, for windowID: WindowID, opacity: Double) {
    if let current = previews[windowID], current != picture, opacity < 1 {
      outgoingPreviews[windowID] = current
    }
    previews[windowID] = picture
    blurredPreviews[windowID] = blurred
    previewOpacities[windowID] = opacity
    if opacity < 1 { revealing.insert(windowID) }
    dropSettledOutgoingPreviews()
    needsDisplay = true
  }

  func updatePreviewOpacities(_ opacities: [WindowID: Double]) {
    let visible = opacities.filter { previews[$0.key] != nil }
    guard visible != previewOpacities else { return }
    previewOpacities = visible
    dropSettledOutgoingPreviews()
    needsDisplay = true
  }

  private func dropSettledOutgoingPreviews() {
    outgoingPreviews = outgoingPreviews.filter { (previewOpacities[$0.key] ?? 1) < 1 }
  }

  override func updateLayer() {
    guard let projection, let snapshot else { return }
    renderCount += 1
    let previousToolTips = tabToolTips
    tabToolTips = []
    defer { if tabToolTips != previousToolTips { registerTabToolTips() } }
    if canvas.superlayer !== layer { layer?.addSublayer(canvas) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    tabColors = TabIndicatorColors(appearance: effectiveAppearance)
    var colors = OverviewLayerColors()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      colors = OverviewLayerColors(
        background: NSColor.windowBackgroundColor.cgColor,
        accent: NSColor.controlAccentColor.cgColor
      )
    }
    setFrame(canvas, bounds)
    let shadeOpacity: CGFloat = !showsSearchBar ? 0
      : AccessibilityDisplayOptions.shared.reduceTransparency ? 0.85 : 0.55
    if shadeOpacity != bandShadeOpacity {
      bandShadeOpacity = shadeOpacity
      bandShade.isHidden = shadeOpacity == 0
      bandShade.colors = [shadeOpacity, shadeOpacity * 0.7, 0].map { NSColor.black.withAlphaComponent($0).cgColor }
    }
    var groups: [CALayer] = []
    var overlay: [CALayer] = []
    var liveWorkspaces = Set<WorkspaceID>()
    var liveWindows = Set<WindowID>()
    for workspace in projection.workspaces {
      let layers = workspaceLayers[workspace.workspaceID] ?? OverviewWorkspaceLayers()
      workspaceLayers[workspace.workspaceID] = layers
      liveWorkspaces.insert(workspace.workspaceID)
      groups.append(layers.group)
      overlay += renderWorkspace(workspace, layers: layers, snapshot: snapshot, colors: colors,
        liveWindows: &liveWindows)
    }
    desktopFadeDuration = 0
    for (id, layers) in workspaceLayers where !liveWorkspaces.contains(id) {
      layers.group.removeFromSuperlayer()
      workspaceLayers[id] = nil
    }
    for (id, card) in cardLayers where !liveWindows.contains(id) {
      card.root.removeFromSuperlayer()
      cardLayers[id] = nil
    }
    for (id, border) in borderLayers where !liveWindows.contains(id) {
      border.removeFromSuperlayer()
      borderLayers[id] = nil
      ringStates[id] = nil
    }
    titleCache.trim(keeping: liveWindows)
    setSublayers(overlayLayer, overlay)
    setFrame(overlayLayer, bounds)
    renderDraggedCard(snapshot: snapshot, colors: colors)
    renderDropTarget(projection: projection, colors: colors)
    setSublayers(canvas, groups + [overlayLayer, dropBand, dropLine, dragLayer])
  }

  /// Lays out one workspace and returns the overlay card's layers, which stack above
  /// every workspace.
  private func renderWorkspace(
    _ workspace: OverviewWorkspaceProjection,
    layers: OverviewWorkspaceLayers,
    snapshot: OverviewSnapshot,
    colors: OverviewLayerColors,
    liveWindows: inout Set<WindowID>
  ) -> [CALayer] {
    let frame = cgRect(workspace.frame)
    let visibleFrame = cgRect(workspace.visibleFrame)
    let scale = contentScale(for: workspace, snapshot: snapshot)
    let borderWidth = borderStyle.width * scale
    setFrame(layers.group, bounds)
    setFrame(layers.desktop, visibleFrame)
    setFrame(layers.dim, CGRect(origin: .zero, size: visibleFrame.size))
    layers.desktop.cornerRadius = windowCornerRadius
    if (layers.desktop.contents as AnyObject?) !== desktopImage {
      if desktopFadeDuration > 0, layers.desktop.contents != nil {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = desktopFadeDuration
        transition.preferredFrameRateRange = overviewAnimationFrameRate
        layers.desktop.add(transition, forKey: "desktopImage")
      } else {
        layers.desktop.removeAnimation(forKey: "desktopImage")
      }
      layers.desktop.contents = desktopImage
    }
    layers.desktop.backgroundColor = desktopImage == nil ? colors.background : nil
    setFrame(layers.tiled, frame)
    setFrame(layers.floating, visibleFrame)
    setFrame(layers.tiledBorders, frame.insetBy(dx: -borderWidth, dy: -borderWidth))
    setFrame(layers.floatingBorders, visibleFrame.insetBy(dx: -borderWidth, dy: -borderWidth))

    var tiled: [CALayer] = [], floating: [CALayer] = []
    var tiledBorders: [CALayer] = [], floatingBorders: [CALayer] = []
    var overlay: [CALayer] = []
    for card in workspace.windows {
      guard let window = snapshot.windows[card.windowID] else { continue }
      liveWindows.insert(card.windowID)
      let cardLayer = cardLayers[card.windowID] ?? OverviewCardLayers()
      cardLayers[card.windowID] = cardLayer
      let border = borderLayers[card.windowID] ?? CALayer()
      borderLayers[card.windowID] = border
      let isFloating = card.layer == .floating
      let isOverlay = projection?.overlayWindowID == card.windowID
      let (container, borderContainer) = if isOverlay {
        (overlayLayer, overlayLayer)
      } else if isFloating {
        (layers.floating, layers.floatingBorders)
      } else {
        (layers.tiled, layers.tiledBorders)
      }
      renderCard(card, window: window, layers: cardLayer, origin: container.frame.origin)
      renderBorder(card, scale: scale, layer: border, origin: borderContainer.frame.origin)
      if isOverlay {
        overlay += [cardLayer.root, border]
      } else if drag?.windowID != card.windowID {
        if isFloating {
          floating.append(cardLayer.root)
          floatingBorders.append(border)
        } else {
          tiled.append(cardLayer.root)
          tiledBorders.append(border)
        }
      }
    }
    setSublayers(layers.tiled, tiled)
    setSublayers(layers.floating, floating)
    setSublayers(layers.tiledBorders, tiledBorders)
    setSublayers(layers.floatingBorders, floatingBorders)
    renderOverflowIndicator(layers.leading, count: workspace.hiddenTiledWindowCountBefore,
      leading: true, in: frame)
    renderOverflowIndicator(layers.trailing, count: workspace.hiddenTiledWindowCountAfter,
      leading: false, in: frame)
    return overlay
  }

  /// A still copy of a window's card, for the zooms.
  func cardCopy(_ windowID: WindowID) -> CALayer? {
    guard let root = cardLayers[windowID]?.root, root.bounds.width > 0, root.bounds.height > 0 else { return nil }
    let copy = overviewLayerCopy(root)
    // The zoom rounds its own corners.
    copy.cornerRadius = 0
    return copy
  }

  private func renderCard(
    _ card: OverviewWindowProjection,
    window: Window,
    layers: OverviewCardLayers,
    origin: CGPoint
  ) {
    let frame = cgRect(card.frame)
    let size = frame.size
    setFrame(layers.root, frame.offsetBy(dx: -origin.x, dy: -origin.y))
    layers.root.isHidden = suppressedSurfaceWindowIDs.contains(card.windowID)
    setFilterOpacity(layers.root, dimmed: filter.dimmedWindowIDs.contains(card.windowID))
    layers.root.cornerRadius = windowCornerRadius
    layers.root.backgroundColor = card.isNativeFullscreen
      ? OverviewCardLayers.fullscreenBackground : OverviewCardLayers.background
    let bounds = CGRect(origin: .zero, size: size)
    let icons = renderOverviewTabs(card, icons: card.tabs.map { snapshot?.windows[$0]?.processID.flatMap(applicationIcon) },
      colors: tabColors, in: layers.tabs, size: size)
    for (tab, icon) in zip(card.tabs, icons) {
      tabToolTips.append(TabToolTip(cardWindowID: card.windowID, windowID: tab,
        rect: icon.offsetBy(dx: frame.minX, dy: frame.minY)))
    }
    let preview = previews[card.windowID]
    if surfaceWindowIDs.contains(card.windowID), let preview {
      show(layers.preview, preview.contents, in: bounds)
      layers.preview.opacity = 1
      for layer in [layers.outgoing, layers.blur, layers.scrim, layers.icon, layers.title, layers.fullScreen] {
        layer.isHidden = true
      }
      return
    }
    let iconSize = overviewWindowTitleIconSize(cardHeight: size.height)
    let titleBandHeight = overviewWindowTitleBandHeight(iconSize: iconSize)
    if let preview {
      let opacity = previewOpacities[card.windowID] ?? 1
      let outgoing = outgoingPreviews[card.windowID]
      if let outgoing {
        show(layers.outgoing, outgoing.contents, in: bounds,
          contentsRect: overviewAspectFillContentsRect(for: outgoing.size, in: size))
      } else {
        layers.outgoing.isHidden = true
      }
      let contentsRect = overviewAspectFillContentsRect(for: preview.size, in: size)
      show(layers.preview, preview.contents, in: bounds, contentsRect: contentsRect)
      let fades = revealing.remove(card.windowID) != nil && opacity < 1
      if fades { fadeIn(layers.preview, from: opacity) }
      layers.preview.opacity = 1
      let fadeHeight = overviewPreviewBlurFadeHeight(
        titleBandHeight: titleBandHeight, imageScale: 1, imageHeight: size.height)
      // The blurred band holds the picture's top rows with its fade and scrim baked in.
      let band = CGRect(x: 0, y: 0, width: size.width, height: fadeHeight)
      let blurred = blurredPreviews[card.windowID]
      if blurred != nil, layers.blur.contents == nil, opacity >= 1 {
        for (layer, from, to) in [(layers.blur, 0.0, 1.0), (layers.scrim, 1.0, 0.0)] {
          addOverviewAnimation(overviewBasicAnimation("opacity", from: from, to: to),
            to: layer, key: "reveal", duration: 0.2)
        }
      }
      show(layers.blur, blurred, in: band,
        contentsRect: CGRect(x: contentsRect.minX, y: 0, width: contentsRect.width, height: 1))
      // The plain scrim keeps the title readable until the band is ready.
      show(layers.scrim, titleScrimImage, in: band)
      // Cross-fades keep the scrim steady; only a first reveal fades it in.
      if fades, outgoing == nil { fadeIn(blurred == nil ? layers.scrim : layers.blur, from: opacity) }
      layers.blur.opacity = 1
      layers.scrim.opacity = blurred == nil ? 1 : 0
    } else {
      for layer in [layers.preview, layers.outgoing, layers.blur, layers.scrim] { layer.isHidden = true }
    }
    let title = window.title.isEmpty ? window.appID : window.title
    // One drawing per title, scaled to each card size: a pinch redraws no title on each frame.
    let fontSize = (min(13, max(size.height * 0.09, 10)) * 2).rounded() / 2
    let label = titleCache.label(for: card.windowID, text: title, fontSize: fontSize,
      maximumWidth: overviewTitleMaximumWidth, scale: windowBackingScale)
    let titleLayout = overviewWindowTitleLayout(
      cardFrame: bounds, iconSize: iconSize, titleSize: label?.intrinsicSize ?? .zero, blurHeight: titleBandHeight
    )
    show(layers.icon, icon(for: window), in: titleLayout.iconFrame)
    if let label {
      // A card narrower than its title shows the title's start rather than squeezing it.
      show(layers.title, label.image, in: titleLayout.titleFrame, contentsRect: CGRect(
        x: 0, y: 0, width: min(titleLayout.titleFrame.width / max(label.drawnWidth, 1), 1), height: 1))
    } else {
      layers.title.isHidden = true
    }
    if card.isNativeFullscreen, let fullScreen = labelImage(String(localized: "Full Screen"), size: nil, attributes: [
      .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
      .foregroundColor: NSColor.white.withAlphaComponent(0.58),
    ]) {
      show(layers.fullScreen, fullScreen, in: CGRect(
        origin: CGPoint(x: 10, y: size.height - 26), size: fullScreen.size))
    } else {
      layers.fullScreen.isHidden = true
    }
  }

  private func renderBorder(_ card: OverviewWindowProjection, scale: Double, layer: CALayer, origin: CGPoint) {
    let selected = selection?.windowID == card.windowID && selection?.location.monitorID == monitorID
    let frame = cgRect(card.frame)
    let previous = ringStates.updateValue(OverviewRingState(selected: selected, frame: frame), forKey: card.windowID)
    // A dissolve shows the ring where it stood when it began: once the card moves, that ring
    // would trail behind it. Core Animation files every transition under this key.
    let moved = previous.map { $0.frame != frame } ?? false
    if moved { layer.removeAnimation(forKey: kCATransition) }
    // The ring moves between cards at a key press: it dissolves in place.
    if let previous, previous.selected != selected,
      animatesSelection, !moved, !AccessibilityDisplayOptions.shared.reduceMotion {
      let transition = CATransition()
      transition.type = .fade
      addOverviewAnimation(transition, to: layer, key: "selection", duration: overviewSelectionFadeDuration)
    }
    setFilterOpacity(layer, dimmed: filter.dimmedWindowIDs.contains(card.windowID))
    guard let border = overviewWindowBorderAppearance(
      isSelected: selected, isFloating: card.layer == .floating, style: borderStyle, scale: scale
    ) else {
      layer.isHidden = true
      return
    }
    let geometry = overviewWindowBorderGeometry(
      cardFrame: card.frame, cardRadius: windowCornerRadius, width: border.width, placement: borderStyle.placement
    )
    // A layer border lies inside its bounds; widen it by half so it covers the
    // same band as a stroke centred on the border path.
    let half = border.width / 2
    setFrame(layer, cgRect(geometry.frame).insetBy(dx: -half, dy: -half).offsetBy(dx: -origin.x, dy: -origin.y))
    layer.cornerRadius = geometry.radius + half
    layer.borderWidth = border.width
    layer.borderColor = overviewBorderColor(border.color)
    layer.isHidden = false
  }

  /// A reused panel opens unfiltered instead of fading out the last session's filter.
  func clearFilter() {
    let animates = animatesSelection
    animatesSelection = false
    filterField.discardMarkedText()
    filter = OverviewFilterPresentation()
    animatesSelection = animates
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for layer in cardLayers.values.map(\.root) + borderLayers.values {
      layer.removeAnimation(forKey: "filter")
      layer.opacity = 1
    }
    CATransaction.commit()
  }

  /// Cards that do not match the filter dim in place; nothing moves.
  private func setFilterOpacity(_ layer: CALayer, dimmed: Bool) {
    let opacity = dimmed ? overviewFilterDimmedOpacity : 1
    guard layer.opacity != opacity else { return }
    if animatesSelection, !AccessibilityDisplayOptions.shared.reduceMotion {
      addOverviewAnimation(
        overviewBasicAnimation("opacity", from: layer.presentation()?.opacity ?? layer.opacity),
        to: layer, key: "filter", duration: overviewTransitionDuration, timing: overviewEaseOut
      )
    }
    layer.opacity = opacity
  }

  private func renderOverflowIndicator(_ layer: CALayer, count: Int, leading: Bool, in frame: CGRect) {
    let indicatorFrame = horizontalOverflowIndicatorFrame(leading: leading, in: frame)
    guard count > 0, let image = labelImage(
      leading ? "\u{2190} \(count)" : "\(count) \u{2192}",
      size: indicatorFrame.insetBy(dx: 8, dy: 6).size, attributes: overflowAttributes
    ) else {
      layer.isHidden = true
      return
    }
    setFrame(layer, indicatorFrame)
    show(layer.sublayers![0], image, in: CGRect(x: 8, y: 6,
      width: indicatorFrame.width - 16, height: indicatorFrame.height - 12))
    layer.isHidden = false
  }

  private func renderDraggedCard(snapshot: OverviewSnapshot, colors: OverviewLayerColors) {
    guard let drag, let point = drag.localPoint, let window = snapshot.windows[drag.windowID] else {
      guard !dragLayer.isHidden else { return }
      dragLayer.isHidden = true
      dragTitle.string = nil
      dragPreview.contents = nil
      return
    }
    let frame = CGRect(
      x: point.x - drag.cardSize.width / 2, y: point.y - drag.cardSize.height / 2,
      width: drag.cardSize.width, height: drag.cardSize.height
    )
    setFrame(dragLayer, frame)
    dragLayer.cornerRadius = windowCornerRadius
    let bounds = CGRect(origin: .zero, size: frame.size)
    setFrame(dragBorder, bounds.insetBy(dx: -1.5, dy: -1.5))
    dragBorder.cornerRadius = windowCornerRadius + 1.5
    dragBorder.borderColor = colors.accent
    let preview = previews[drag.windowID]
    show(dragPreview, preview?.contents, in: bounds,
      contentsRect: preview.map { overviewAspectFillContentsRect(for: $0.size, in: frame.size) } ?? CGRect(x: 0, y: 0, width: 1, height: 1))
    dragPreview.cornerRadius = windowCornerRadius
    dragTitle.isHidden = preview != nil
    setFrame(dragTitle, bounds.insetBy(dx: 12, dy: 10))
    let title = window.title.isEmpty ? window.appID : window.title
    if (dragTitle.string as? NSAttributedString)?.string != title {
      dragTitle.string = NSAttributedString(string: title, attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        .foregroundColor: NSColor.white,
      ])
    }
    dragTitle.contentsScale = windowBackingScale
    dragLayer.isHidden = false
  }

  private func renderDropTarget(projection: OverviewProjection, colors: OverviewLayerColors) {
    dropBand.isHidden = true
    dropLine.isHidden = true
    dropBand.backgroundColor = colors.accent.copy(alpha: 0.18)
    dropLine.backgroundColor = colors.accent
    switch drag?.target {
    case .newColumn(_, let workspaceID, let columnIndex):
      guard let workspace = projection.workspaces.first(where: {
        $0.workspaceID == workspaceID
      }) else { return }
      let columns = workspace.windows.compactMap { window -> (Int, Rect)? in
        guard case .tiled(let index, _) = window.layer else { return nil }
        return (index, window.frame)
      }
      let x = columns.filter { $0.0 == columnIndex }.map(\.1.x).min()
        ?? columns.map { $0.1.x + $0.1.width }.max()
        ?? workspace.frame.x + 8
      setFrame(dropBand, CGRect(x: x - 10, y: workspace.frame.y + 8,
        width: 20, height: workspace.frame.height - 16))
      setFrame(dropLine, CGRect(x: x - 1.5, y: workspace.frame.y + 12,
        width: 3, height: workspace.frame.height - 24))
      dropBand.isHidden = false
      dropLine.isHidden = false
    case .stack(_, let workspaceID, let columnIndex, let windowIndex):
      let cards = projection.workspaces.first(where: {
        $0.workspaceID == workspaceID
      })?.windows.filter {
        if case .tiled(let index, _) = $0.layer { return index == columnIndex }
        return false
      }.sorted { $0.frame.y < $1.frame.y } ?? []
      guard let first = cards.first, let last = cards.last else { return }
      let y = windowIndex < cards.count
        ? cards[windowIndex].frame.y
        : last.frame.y + last.frame.height
      setFrame(dropLine, CGRect(x: first.frame.x + 8, y: y - 2,
        width: first.frame.width - 16, height: 4))
      dropLine.isHidden = false
    case .newWorkspace(_, let index):
      // Niri's insertion hint: a bar across three quarters of the strip, centered in the gap.
      guard let workspaceIDs = snapshot?.monitors.first(where: { $0.id == projection.monitorID })?
        .workspaces.map(\.id) else { return }
      func strip(_ index: Int) -> Rect? {
        guard workspaceIDs.indices.contains(index) else { return nil }
        return projection.workspaces.first { $0.workspaceID == workspaceIDs[index] }?.frame
      }
      let above = strip(index - 1).map { $0.y + $0.height }
      let below = strip(index)?.y
      guard let reference = strip(index) ?? strip(index - 1) else { return }
      let gap = above.flatMap { above in below.map { $0 - above } } ?? overviewDefaultWorkspaceGap
      let top = above ?? reference.y - gap
      let width = reference.width * 0.75
      setFrame(dropBand, CGRect(x: reference.x + (reference.width - width) / 2, y: top + gap * 0.1,
        width: width, height: gap * 0.8))
      setFrame(dropLine, CGRect(x: reference.x + (reference.width - width) / 2 + 8, y: top + gap / 2 - 1.5,
        width: width - 16, height: 3))
      dropBand.isHidden = false
      dropLine.isHidden = false
    case .floating, nil:
      break
    }
  }

  override func accessibilitySelectedChildren() -> [Any]? {
    _ = accessibilityChildren()
    // Swift 6.3's CopyPropagation crashes on the optional-chain form of this lookup in release builds.
    guard let windowID = selection?.windowID, let card = accessibilityCards[windowID] else { return [] }
    return [card]
  }

  override func accessibilityChildren() -> [Any]? {
    guard let projection, let snapshot, let window else { return [] }
    var cards: [WindowID: OverviewAccessibilityElement] = [:]
    defer { accessibilityCards = cards }
    return projection.workspaces.flatMap { workspace -> [NSAccessibilityElement] in
      let workspaceElement = NSAccessibilityElement()
      workspaceElement.setAccessibilityParent(self)
      workspaceElement.setAccessibilityRole(.group)
      workspaceElement.setAccessibilityEnabled(true)
      workspaceElement.setAccessibilityLabel(String(localized: "Workspace \(workspace.label)"))
      workspaceElement.setAccessibilityFrame(
        window.convertToScreen(convert(cgRect(workspace.frame), to: nil))
      )
      let windowElements = workspace.windows.compactMap { card -> NSAccessibilityElement? in
        guard let managedWindow = snapshot.windows[card.windowID] else { return nil }
        let visibleFrame = cgRect(card.frame).intersection(cgRect(workspace.frame))
        guard !visibleFrame.isEmpty else { return nil }
        let element = accessibilityCards[card.windowID] ?? OverviewAccessibilityElement()
        cards[card.windowID] = element
        element.press = { [weak self] in
          guard let self else { return }
          self.delegate?.overviewView(self, pressed: card.windowID)
        }
        element.setAccessibilityParent(self)
        element.setAccessibilityRole(.button)
        element.setAccessibilityEnabled(true)
        element.setAccessibilityLabel(
          managedWindow.title.isEmpty ? managedWindow.appID : managedWindow.title
        )
        element.setAccessibilityHelp(filter.dimmedWindowIDs.contains(card.windowID)
          ? String(localized: "Workspace \(workspace.label), does not match the filter")
          : String(localized: "Workspace \(workspace.label)"))
        element.setAccessibilitySelected(selection?.windowID == card.windowID)
        element.setAccessibilityFrame(
          window.convertToScreen(convert(visibleFrame, to: nil))
        )
        return element
      }
      return [workspaceElement] + windowElements
    } + (filterField.isHidden ? [] : [filterField])
  }

  private func show(
    _ layer: CALayer,
    _ image: AnyObject?,
    in frame: CGRect,
    contentsRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
  ) {
    if (layer.contents as AnyObject?) !== image { layer.contents = image }
    setFrame(layer, frame)
    if layer.contentsRect != contentsRect { layer.contentsRect = contentsRect }
    layer.isHidden = image == nil
  }

  // Unchanged geometry is not reassigned, so an idle card adds nothing to the commit.
  private func setFrame(_ layer: CALayer, _ frame: CGRect) {
    if layer.frame != frame { layer.frame = frame }
  }

  private func setSublayers(_ layer: CALayer, _ sublayers: [CALayer]) {
    let current = layer.sublayers ?? []
    guard current.count != sublayers.count
      || zip(current, sublayers).contains(where: { $0 !== $1 })
    else { return }
    layer.sublayers = sublayers
  }

  private func contentScale(
    for workspace: OverviewWorkspaceProjection,
    snapshot: OverviewSnapshot
  ) -> Double {
    guard let monitorFrame = snapshot.monitorFrames[monitorID], monitorFrame.height > 0 else {
      return 1
    }
    return workspace.frame.height / monitorFrame.height
  }

  private var centeredParagraphStyle: NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    return style
  }

  // Short fixed labels are rasterized once per text and reused by every card.
  private func labelImage(
    _ text: String,
    size: CGSize?,
    attributes: [NSAttributedString.Key: Any]
  ) -> NSImage? {
    let key = "\(text)|\(size.map { "\($0.width)x\($0.height)" } ?? "")@\(windowBackingScale)"
    if let cached = labelImages[key] { return cached }
    let string = text as NSString
    let imageSize = size ?? string.size(withAttributes: attributes)
    let image = overviewLabelBitmap(size: imageSize, scale: windowBackingScale) {
      string.draw(in: CGRect(origin: .zero, size: imageSize), withAttributes: attributes)
    }
    labelImages[key] = image
    return image
  }

  /// Loads the icons ahead of the first opening, whose zoom would show placeholders.
  func prepareIcons(for windows: some Sequence<Window>) {
    for window in windows { _ = icon(for: window) }
  }

  private func icon(for window: Window) -> NSImage {
    if let cached = iconCache[window.appID] { return cached }
    iconCache[window.appID] = overviewPlaceholderIcon
    if let processID = window.processID {
      Task { @MainActor [weak self] in
        let loaded = await Task.detached(priority: .utility) {
          NSRunningApplication(processIdentifier: processID)?.icon.map(overviewRasterizedIcon)
        }.value
        guard let self, let loaded else { return }
        self.iconCache[window.appID] = loaded
        self.needsDisplay = true
      }
    }
    return overviewPlaceholderIcon
  }

  private var windowBackingScale: CGFloat { window?.backingScaleFactor ?? 2 }

  private func fadeIn(_ layer: CALayer, from opacity: Double) {
    addOverviewAnimation(
      overviewBasicAnimation("opacity", from: opacity, to: 1),
      to: layer, key: "previewFade", duration: overviewPreviewFadeDuration * (1 - opacity),
      timing: CAMediaTimingFunction(name: .easeInEaseOut)
    )
  }

  // Built once: each was created per card and per frame of every zoom.
  private lazy var overflowAttributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
    .foregroundColor: NSColor.white.withAlphaComponent(0.92),
    .paragraphStyle: centeredParagraphStyle,
  ]
  private var borderColors: [UInt32: CGColor] = [:]

  private func overviewBorderColor(_ value: UInt32) -> CGColor {
    if let color = borderColors[value] { return color }
    let color = CGColor(
      srgbRed: CGFloat((value >> 16) & 0xff) / 255,
      green: CGFloat((value >> 8) & 0xff) / 255,
      blue: CGFloat(value & 0xff) / 255,
      alpha: CGFloat(windowBorderAlpha(of: value)) / 255
    )
    borderColors[value] = color
    return color
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if trackingAreas.isEmpty {
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
  }

  override func mouseMoved(with event: NSEvent) {
    delegate?.overviewView(self, movedPointerTo: convert(event.locationInWindow, from: nil))
  }

  override func mouseExited(with event: NSEvent) { pointer = nil }

  private func showCursor() {
    // The search field sets its own cursor.
    if let pointer, !filterField.isHidden, filterField.frame.contains(pointer) {
      showsHand = false
      return
    }
    showsHand = pointer.map(pointsAtCardOrArrow) ?? false
    (showsHand ? NSCursor.pointingHand : .arrow).set()
  }

  private func pointsAtCardOrArrow(_ point: NSPoint) -> Bool {
    if horizontalOverflowAction(at: point) != nil { return true }
    // A click between the cards goes to that workspace, but rows span the display: a hand there would be everywhere.
    guard case .window = projection?.hitTest(OverviewPoint(x: point.x, y: point.y)) else { return false }
    return true
  }

  // A drop focuses the dropped window's app, so the next press reaches an inactive panel.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    mouseDownPoint = point
    mouseDownOverflow = horizontalOverflowAction(at: point)
    if mouseDownOverflow == nil,
      case .window(let windowID, _, _) = projection?.hitTest(OverviewPoint(x: point.x, y: point.y))
    {
      mouseDownWindowID = windowID
    } else {
      mouseDownWindowID = nil
    }
    leftDragStarted = false
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start = mouseDownPoint, let windowID = mouseDownWindowID else { return }
    let point = convert(event.locationInWindow, from: nil)
    let screenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? .zero
    if !leftDragStarted, hypot(point.x - start.x, point.y - start.y) >= 5 {
      leftDragStarted = true
      delegate?.overviewView(self, beganDragging: windowID, at: screenPoint)
    }
    if leftDragStarted { delegate?.overviewView(self, draggedTo: screenPoint) }
  }

  override func mouseUp(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if leftDragStarted {
      delegate?.overviewView(self, endedDraggingAt: window?.convertPoint(toScreen: event.locationInWindow) ?? .zero)
    } else if let pressed = mouseDownOverflow, let released = horizontalOverflowAction(at: point),
      pressed.workspaceID == released.workspaceID, pressed.direction == released.direction
    {
      delegate?.overviewView(self, pageWorkspace: released.workspaceID, direction: released.direction)
    } else {
      delegate?.overviewView(self, clickedAt: point)
    }
    mouseDownPoint = nil
    mouseDownWindowID = nil
    mouseDownOverflow = nil
    let dropped = leftDragStarted
    leftDragStarted = false
    // A drag sends no move, and closing the Overview meanwhile clears the pointer.
    if dropped, pointer != nil { pointer = bounds.contains(point) ? point : nil }
  }

  override func rightMouseDown(with event: NSEvent) {
    rightDragPoint = convert(event.locationInWindow, from: nil)
  }

  override func rightMouseDragged(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    guard let previous = rightDragPoint else { return }
    delegate?.overviewView(self, rightDraggedBy: point.x - previous.x, at: point)
    rightDragPoint = point
  }

  override func rightMouseUp(with event: NSEvent) { rightDragPoint = nil }

  override func scrollWheel(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if event.phase == .mayBegin || event.phase == .began || event.phase.isEmpty && event.momentumPhase.isEmpty {
      scrollsStrip = event.modifierFlags.contains(.command)
      springsBack = false
    }
    // A view springing back from past the windows drops the fling, as a bounce would.
    if springsBack, !event.momentumPhase.isEmpty { return }
    delegate?.overviewView(
      self, scrolled: NSPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY),
      hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas, scrollsStrip: scrollsStrip, at: point
    )
    if event.phase == .ended || event.phase == .cancelled {
      springsBack = delegate?.overviewViewEndedScroll(self) ?? false
    } else if event.momentumPhase == .ended {
      _ = delegate?.overviewViewEndedScroll(self)
    }
  }

  private func cgRect(_ rect: Rect) -> CGRect {
    CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
  }

  private func horizontalOverflowAction(at point: NSPoint) -> (workspaceID: WorkspaceID, direction: Int)? {
    guard let projection else { return nil }
    for workspace in projection.workspaces.reversed() {
      let frame = cgRect(workspace.frame)
      if workspace.hiddenTiledWindowCountBefore > 0,
        horizontalOverflowIndicatorFrame(leading: true, in: frame).contains(point) { return (workspace.workspaceID, -1) }
      if workspace.hiddenTiledWindowCountAfter > 0,
        horizontalOverflowIndicatorFrame(leading: false, in: frame).contains(point) { return (workspace.workspaceID, 1) }
    }
    return nil
  }

  private func horizontalOverflowIndicatorFrame(leading: Bool, in frame: NSRect) -> NSRect {
    let size = NSSize(width: 46, height: 30)
    return NSRect(x: leading ? frame.minX + 12 : frame.maxX - size.width - 12,
      y: frame.midY - size.height / 2, width: size.width, height: size.height)
  }
}

private struct OverviewLayerColors {
  var background = CGColor(gray: 0.2, alpha: 1)
  var accent = CGColor(gray: 1, alpha: 1)
}

// One workspace in draw order: wallpaper, clipped cards, borders, then overflow badges.
@MainActor
private final class OverviewWorkspaceLayers {
  let group = CALayer()
  let desktop = CALayer()
  let dim = CALayer()
  let tiled = CALayer()
  let floating = CALayer()
  let tiledBorders = CALayer()
  let floatingBorders = CALayer()
  let leading = CALayer()
  let trailing = CALayer()

  init() {
    desktop.masksToBounds = true
    desktop.contentsGravity = .resizeAspectFill
    dim.backgroundColor = CGColor(gray: 0, alpha: 0.12)
    desktop.addSublayer(dim)
    for clip in [tiled, floating, tiledBorders, floatingBorders] { clip.masksToBounds = true }
    for indicator in [leading, trailing] {
      indicator.cornerRadius = 15
      indicator.backgroundColor = CGColor(gray: 0, alpha: 0.72)
      indicator.addSublayer(CALayer())
    }
    group.sublayers = [desktop, tiled, floating, tiledBorders, floatingBorders, leading, trailing]
  }
}

@MainActor
private final class OverviewCardLayers {
  static let background = NSColor(calibratedWhite: 0.15, alpha: 1).cgColor
  static let fullscreenBackground = NSColor(calibratedWhite: 0.19, alpha: 1).cgColor
  let root = CALayer()
  let outgoing = CALayer()
  let preview = CALayer()
  let blur = CALayer()
  let scrim = CALayer()
  let icon = CALayer()
  let title = CALayer()
  let fullScreen = CALayer()
  /// A tabbed column's tabs, as a page control at the bottom of its card.
  let tabs = CALayer()
  init() {
    root.masksToBounds = true
    for layer in [outgoing, preview, blur, scrim] { layer.contentsGravity = .resize }
    root.sublayers = [outgoing, preview, blur, scrim, icon, title, fullScreen, tabs]
  }
}

func overviewWindowTitleIconSize(cardHeight: CGFloat) -> CGFloat {
  min(24, max(cardHeight * 0.16, 14))
}

func overviewWindowTitleBandHeight(iconSize: CGFloat) -> CGFloat {
  iconSize + 20
}

func overviewTitleScrimAlpha(progress: CGFloat, opacity: CGFloat) -> CGFloat {
  let remaining = 1 - min(max(progress, 0), 1)
  return 0.48 * opacity * remaining * remaining
}

/// Titles are drawn once at this width, then clipped to their card.
let overviewTitleMaximumWidth: CGFloat = 1_200

func overviewWindowTitleLayout(
  cardFrame: CGRect, iconSize: CGFloat, titleSize: CGSize, blurHeight: CGFloat
) -> (iconFrame: CGRect, titleFrame: CGRect) {
  let spacing = 8.0
  let titleWidth = min(titleSize.width, max(cardFrame.width - iconSize - spacing - 20, 1))
  let iconX = cardFrame.minX + 10
  let centerY = cardFrame.minY + blurHeight / 2
  return (
    CGRect(x: iconX, y: centerY - iconSize / 2, width: iconSize, height: iconSize),
    CGRect(x: iconX + iconSize + spacing, y: centerY - titleSize.height / 2, width: titleWidth, height: titleSize.height)
  )
}

@MainActor
final class OverviewAccessibilityElement: NSAccessibilityElement {
  // Written on the main thread only; Accessibility reads it there too.
  nonisolated(unsafe) var press: @MainActor @Sendable () -> Void = {}

  nonisolated override func accessibilityPerformPress() -> Bool {
    let press = press
    Task { @MainActor in press() }
    return true
  }
}

// The unit rectangle of the image that fills `size`, anchored to the leading edge
// like the window's own content.
func overviewAspectFillContentsRect(for imageSize: CGSize, in size: CGSize) -> CGRect {
  guard imageSize.width > 0, imageSize.height > 0, size.width > 0, size.height > 0
  else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
  let imageRatio = imageSize.width / imageSize.height
  let frameRatio = size.width / size.height
  if imageRatio > frameRatio {
    return CGRect(x: 0, y: 0, width: frameRatio / imageRatio, height: 1)
  }
  let height = imageRatio / frameRatio
  return CGRect(x: 0, y: (1 - height) / 2, width: 1, height: height)
}

/// The rows of a picture, as shares of its height from the top, under a card's blurred title band.
func overviewBlurRows(pictureSize: CGSize, cardSize: CGSize) -> ClosedRange<CGFloat> {
  let shown = overviewAspectFillContentsRect(for: pictureSize, in: cardSize)
  let band = overviewPreviewBlurFadeHeight(
    titleBandHeight: overviewWindowTitleBandHeight(iconSize: overviewWindowTitleIconSize(cardHeight: cardSize.height)),
    imageScale: 1, imageHeight: cardSize.height)
  return shown.minY...min(shown.minY + shown.height * band / max(cardSize.height, 1), 1)
}

/// Where a tabbed column's card shows its tabs: the capsule, and each tab's icon in it,
/// first tab first, in the card's flipped coordinates. The desktop's tab rail laid flat and
/// scaled up. Empty for a single window, or a card too narrow to hold it.
func overviewTabIconFrames(_ card: OverviewWindowProjection, size: CGSize) -> (capsule: CGRect, icons: [CGRect]) {
  guard card.tabs.count > 1 else { return (.zero, []) }
  let icon = min(24, max(16, (size.height * 0.06).rounded()))
  let scale = icon / tabRailIcon
  let gap = tabRailGap * scale, inset = tabRailInset * scale
  let count = Double(card.tabs.count)
  let width = count * icon + (count - 1) * gap + inset * 2
  let height = icon + inset * 2
  let capsule = CGRect(x: ((size.width - width) / 2).rounded(), y: (size.height - height - inset * 3).rounded(),
    width: width, height: height)
  // Narrower than the card, it would only cover the picture.
  guard capsule.minX > inset else { return (.zero, []) }
  let icons = card.tabs.indices.map { index in
    CGRect(x: capsule.minX + inset + Double(index) * (icon + gap), y: capsule.minY + inset,
      width: icon, height: icon)
  }
  return (capsule, icons)
}

/// The card of a tabbed column shows its tabs as the desktop's rail does, laid flat: each
/// tab's app icon on a capsule, the shown one on a disc, the others dimmed. `icons` holds each
/// tab's app icon, in tab order. `layer` is flipped, like the cards. Returns the icons' frames.
@MainActor @discardableResult
func renderOverviewTabs(
  _ card: OverviewWindowProjection, icons: [CGImage?], colors: TabIndicatorColors, in layer: CALayer, size: CGSize
) -> [CGRect] {
  let (capsule, frames) = overviewTabIconFrames(card, size: size)
  guard !frames.isEmpty, let selected = card.tabs.firstIndex(of: card.windowID) else {
    layer.isHidden = true
    return []
  }
  layer.isHidden = false
  if layer.frame != capsule { layer.frame = capsule }
  let local = frames.map { $0.offsetBy(dx: -capsule.minX, dy: -capsule.minY) }
  let grow = (tabRailSelection - tabRailIcon) / 2 * local[0].width / tabRailIcon
  layoutTabRail(layer, style: TabRailStyle(
    selection: local[selected].insetBy(dx: -grow, dy: -grow), selectionColor: colors.selection,
    opacities: card.tabs.indices.map { $0 == selected ? 1 : colors.iconOpacity }),
    icons: icons, iconFrames: local, colors: colors)
  return frames
}

extension OverviewView: NSViewToolTipOwner {
  fileprivate func registerTabToolTips() {
    removeAllToolTips()
    for tip in tabToolTips { addToolTip(tip.rect, owner: self, userData: nil) }
  }

  func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
    guard let tip = tabToolTips.first(where: { $0.rect.contains(point) }),
      let window = snapshot?.windows[tip.windowID] else { return "" }
    return window.title.isEmpty ? window.appID : window.title
  }

  /// The tab whose icon holds `point` on the card of `cardWindowID`, which a floating card may cover.
  func tabWindowID(at point: NSPoint, onCardOf cardWindowID: WindowID) -> WindowID? {
    tabToolTips.first { $0.cardWindowID == cardWindowID && $0.rect.contains(point) }?.windowID
  }
}

/// What a card's ring showed at the last render. Kept here, not in the layer's key-value store:
/// a running daemon reads a layer's "selected" key back as false.
private struct OverviewRingState {
  let selected: Bool
  let frame: CGRect
}
