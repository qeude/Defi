import AppKit
import DefiModel
import SwiftUI
import DefiMacOS

public struct RecentWindowsEntry: Equatable, Sendable {
  public let id: WindowID
  public let title: String
  public let processID: Int32?

  public init(id: WindowID, title: String, processID: Int32?) {
    self.id = id
    self.title = title
    self.processID = processID
  }
}

/// The recent windows switcher, on the cheat sheet's surface: one card per window, a
/// picture when Screen Recording allows it, else the app icon. It never takes focus and,
/// like Command-Tab, shows without animation.
@MainActor
public final class RecentWindowsController {
  static let panelTitle = "Defi recent windows"

  // Kept ordered out between uses, so a switch shows without creating a window. Not for good: each opening makes a
  // scroll view, and AppKit frees what it notes about one only with the window (macOS 27.3).
  private var panel: NSPanel?
  private(set) var release: Task<Void, Never>?
  static var releaseDelay = Duration.seconds(30)
  private(set) var hosting: NSHostingView<RecentWindowsView>?
  private let selection = RecentWindowsSelection()
  /// Tests keep the panel off the desktop.
  var orderFront: (NSPanel) -> Void = { $0.orderFrontRegardless() }
  private var generation = 0
  private var shown: (entries: [RecentWindowsEntry], monitorID: MonitorID?, previews: Bool)?

  public init() {}

  public var isVisible: Bool { panel?.isVisible ?? false }

  public func show(
    _ entries: [RecentWindowsEntry], selection: Int, on monitorID: MonitorID?, previews: Bool
  ) {
    guard !entries.isEmpty else { return close() }
    let previews = previews && ScreenCaptureAccess.shared.isGranted()
    self.selection.index = selection
    if isVisible, shown?.entries == entries, shown?.monitorID == monitorID, shown?.previews == previews {
      return
    }
    build(entries, on: monitorID, previews: previews)
  }

  public func close() {
    panel?.orderOut(nil)
    // Drops the cards' pictures with the switcher.
    hosting?.rootView = RecentWindowsView(cards: [], selection: selection)
    shown = nil
    guard panel != nil else { return }
    release?.cancel()
    release = Task { [weak self] in
      try? await Task.sleep(for: Self.releaseDelay)
      guard !Task.isCancelled, let self else { return }
      panel?.close()
      (panel, hosting) = (nil, nil)
    }
  }

  private func build(_ entries: [RecentWindowsEntry], on monitorID: MonitorID?, previews: Bool) {
    guard let screen = screenForMonitor(monitorID) ?? NSScreen.main else { return }
    // The same windows keep their scroll view: a title that changes updates in place.
    if shown?.entries.map(\.id) != entries.map(\.id) { generation &+= 1 }
    shown = (entries, monitorID, previews)
    let cards = entries.map { RecentWindowCard(entry: $0, previews: previews) }
    let bounds = screen.visibleFrame
    let size = CGSize(
      width: min(RecentWindowsView.contentWidth(count: cards.count), bounds.width - 96),
      height: RecentWindowsView.height)
    let frame = CGRect(
      x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
      width: size.width, height: size.height)
    release?.cancel()
    let panel = panel ?? makePanel()
    hosting?.rootView = RecentWindowsView(cards: cards, selection: selection, generation: generation)
    panel.setFrame(frame, display: false)
    orderFront(panel)
  }

  private func makePanel() -> NSPanel {
    // Liquid Glass draws its own shadow; a window shadow would double it.
    let hasShadow: Bool
    if #available(macOS 26, *) { hasShadow = false } else { hasShadow = true }
    let panel = ChromeHUDPanel(
      title: Self.panelTitle,
      accessibilityLabel: "Recent windows",
      hasShadow: hasShadow
    )
    let hosting = NSHostingView(rootView: RecentWindowsView(cards: [], selection: selection))
    hosting.sizingOptions = []
    panel.contentView = hosting
    self.panel = panel
    self.hosting = hosting
    return panel
  }
}

/// The selected card, observed on its own: moving it sets no new root view.
@MainActor @Observable
final class RecentWindowsSelection {
  var index = 0
}

struct RecentWindowCard {
  static let preview = CGSize(width: 176, height: 110)
  // App icons by process: an icon resolves its representations once, not on every switch.
  @MainActor private static var icons: [Int32: NSImage] = [:]

  let title: String
  let appName: String
  let icon: NSImage?
  /// The capture's layer contents and its size in points, when previews are allowed.
  let picture: (contents: AnyObject, size: CGSize)?

  @MainActor
  init(entry: RecentWindowsEntry, previews: Bool) {
    let application = entry.processID.flatMap { NSRunningApplication(processIdentifier: $0) }
    appName = application?.localizedName ?? ""
    title = entry.title.isEmpty ? appName : entry.title
    if let processID = entry.processID, let cached = Self.icons[processID] {
      icon = cached
    } else {
      icon = application?.icon
      if let processID = entry.processID, let icon {
        if Self.icons.count > 64 { Self.icons.removeAll() }
        Self.icons[processID] = icon
      }
    }
    picture = (previews ? WindowCaptureStore.shared.picture(entry.id) : nil)
      .flatMap { $0.size.width > 0 && $0.size.height > 0 ? ($0.contents, $0.size) : nil }
  }

  /// The picture fitted inside the preview box, never scaled up.
  var pictureSize: CGSize? {
    picture.map {
      let scale = min(Self.preview.width / $0.size.width, Self.preview.height / $0.size.height, 1)
      return CGSize(width: $0.size.width * scale, height: $0.size.height * scale)
    }
  }
}

struct RecentWindowsView: View {
  static let cardWidth = RecentWindowCard.preview.width + 16
  static let spacing: CGFloat = 8
  static let padding: CGFloat = 20
  static let cardRadius: CGFloat = 14
  static let height = RecentWindowCard.preview.height + 54 + 2 * padding

  static func contentWidth(count: Int) -> CGFloat {
    CGFloat(count) * cardWidth + CGFloat(max(count - 1, 0)) * spacing + 2 * padding
  }

  let cards: [RecentWindowCard]
  let selection: RecentWindowsSelection
  /// A new list of windows starts a new scroll view, centered on its selection.
  var generation = 0
  @State private var hidden = [0, 0]
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        HStack(spacing: Self.spacing) {
          ForEach(cards.indices, id: \.self) { index in
            card(cards[index], selected: index == selection.index).id(index)
          }
        }
        .padding(Self.padding)
      }
      .scrollIndicators(.never)
      .onScrollGeometryChange(for: [Int].self) { geometry in
        // Cards not fully in view on each side, counted like the Overview's overflow badges.
        let visible = (geometry.contentOffset.x - Self.padding)...(geometry.contentOffset.x
          + geometry.containerSize.width - Self.padding)
        let starts = cards.indices.map { CGFloat($0) * (Self.cardWidth + Self.spacing) }
        return [
          starts.filter { $0 < visible.lowerBound - 0.5 }.count,
          starts.filter { $0 + Self.cardWidth > visible.upperBound + 0.5 }.count,
        ]
      } action: { _, counts in hidden = counts }
      .overlay(alignment: .leading) { overflowBadge("\u{2190} \(hidden[0])", count: hidden[0]) }
      .overlay(alignment: .trailing) { overflowBadge("\(hidden[1]) \u{2192}", count: hidden[1]) }
      .onAppear { proxy.scrollTo(selection.index, anchor: .center) }
      // Centered, so the selection never sits under an overflow badge.
      .onChange(of: selection.index) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { proxy.scrollTo(selection.index, anchor: .center) }
      }
    }
    .id(generation)
    // Concentric with the cards, like Command-Tab.
    .defiPanelSurface(cornerRadius: Self.cardRadius + Self.padding)
  }

  private func card(_ card: RecentWindowCard, selected: Bool) -> some View {
    VStack(spacing: 8) {
      Group {
        if let picture = card.picture, let size = card.pictureSize {
          WindowPictureView(contents: picture.contents)
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottomLeading) { appIcon(card, size: 32).offset(x: -6, y: 6) }
        } else {
          appIcon(card, size: 64)
        }
      }
      .frame(width: RecentWindowCard.preview.width, height: RecentWindowCard.preview.height)
      Text(card.title)
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .padding(8)
    .frame(width: Self.cardWidth)
    .background(selected ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Self.cardRadius))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(card.appName.isEmpty || card.appName == card.title
      ? card.title : "\(card.title), \(card.appName)")
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }

  /// The Overview's overflow badge: how many windows lie past this side.
  @ViewBuilder private func overflowBadge(_ label: String, count: Int) -> some View {
    if count > 0 {
      Text(label)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white.opacity(0.92))
        .frame(width: 46, height: 30)
        .background(.black.opacity(0.72), in: .capsule)
        .padding(.horizontal, 12)
        .accessibilityHidden(true)
    }
  }

  @ViewBuilder private func appIcon(_ card: RecentWindowCard, size: CGFloat) -> some View {
    if let icon = card.icon {
      Image(nsImage: icon).resizable().frame(width: size, height: size)
    }
  }
}

/// A capture is a CGImage or an IOSurface: a layer shows either without copying it.
private struct WindowPictureView: NSViewRepresentable {
  let contents: AnyObject

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.wantsLayer = true
    view.layer?.contentsGravity = .resizeAspect
    // A full capture at a twelfth of its size: linear filtering skips most pixels and breaks text into dots.
    view.layer?.minificationFilter = .trilinear
    view.layer?.cornerRadius = 6
    view.layer?.cornerCurve = .continuous
    view.layer?.masksToBounds = true
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    if (view.layer?.contents as AnyObject?) !== contents { view.layer?.contents = contents }
  }
}
