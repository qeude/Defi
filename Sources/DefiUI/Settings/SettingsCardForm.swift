import AppKit
import SwiftUI
import DefiMacOS

/// Grouped settings drawn as light cards over the window's glass: the system grouped style
/// shades its sections darker than the background, and no modifier changes that fill.
struct SettingsCardFormStyle: FormStyle {
  /// Builds only the cards and rows on screen, for content replaced too often to build whole, such as
  /// search results. Scrolling then builds rows, and search can scroll only to cards.
  var lazy = false

  func makeBody(configuration: Configuration) -> some View {
    ScrollView {
      Group {
        if lazy {
          LazyVStack(alignment: .leading, spacing: 18) { cards(configuration) }
        } else {
          VStack(alignment: .leading, spacing: 18) { cards(configuration) }
        }
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .modifier(SettingsTopFade(barHeight: 0))
    .labeledContentStyle(SettingsRowLabeledContentStyle())
    .toggleStyle(SettingsRowToggleStyle())
  }

  private func cards(_ configuration: Configuration) -> some View {
    ForEach(sections: configuration.content) { section in
      SettingsCard(section: section, lazy: lazy)
    }
  }
}

extension FormStyle where Self == SettingsCardFormStyle {
  static var settingsCards: SettingsCardFormStyle { SettingsCardFormStyle() }
  static func settingsCards(lazy: Bool) -> SettingsCardFormStyle { SettingsCardFormStyle(lazy: lazy) }
}

private struct SettingsCard: View {
  let section: SectionConfiguration
  let lazy: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      // A mask renders offscreen while scrolling; only a card with an edge-to-edge row needs it.
      if hasEdgeToEdgeRow {
        rows
          .background(SettingsCardBackground())
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      } else {
        rows.background(SettingsCardBackground())
      }
      if !section.footer.isEmpty {
        section.footer
          .font(.footnote)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 12)
      }
    }
  }

  private var hasEdgeToEdgeRow: Bool {
    section.content.contains { $0.containerValues.isSettingsEdgeToEdge }
  }

  @ViewBuilder private var rows: some View {
    if lazy && section.content.count > 24 {
      LazyVStack(alignment: .leading, spacing: 0) { cardRows }
    } else {
      VStack(alignment: .leading, spacing: 0) { cardRows }
    }
  }

  /// The rows right under a picture, whose edge already separates them.
  private var rowsUnderPictures: Set<Subview.ID> {
    guard hasEdgeToEdgeRow else { return [] }
    return Set(zip(section.content, section.content.dropFirst())
      .filter { $0.0.containerValues.isSettingsEdgeToEdge }.map(\.1.id))
  }

  @ViewBuilder private var cardRows: some View {
    let underPictures = rowsUnderPictures
    if !section.header.isEmpty {
      section.header
        .font(.body.weight(.medium))
        .foregroundStyle(.primary)
        .textCase(nil)
        .settingsRow()
      if let first = section.content.first, !first.containerValues.isSettingsEdgeToEdge { SettingsRowDivider() }
    }
    ForEach(subviews: section.content) { row in
      if row.containerValues.isSettingsEdgeToEdge {
        row
      } else if row.containerValues.isSettingsNote {
        row
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 12)
          .padding(.top, -4)
          .padding(.bottom, 8)
          .settingsTopBlur()
      } else {
        if row.id != section.content.first?.id && !underPictures.contains(row.id) { SettingsRowDivider() }
        row.settingsRow()
      }
    }
  }
}

struct SettingsRowDivider: View {
  var body: some View { Divider().padding(.horizontal, 12) }
}

extension ContainerValues {
  @Entry var isSettingsNote = false
  @Entry var isSettingsEdgeToEdge = false
}

extension View {
  /// A short explanation drawn under the row above it, inside the same card.
  func settingsNote() -> some View {
    font(.caption)
      .foregroundStyle(.secondary)
      .containerValue(\.isSettingsNote, true)
  }
}

extension View {
  /// A row that fills its card to the edges, such as a preview.
  func settingsEdgeToEdge() -> some View {
    containerValue(\.isSettingsEdgeToEdge, true)
  }
}

extension EnvironmentValues {
  /// Where rows blur under the title. Nil outside a page.
  @Entry var settingsTopFadeZone: SettingsTopFadeZone?
  @Entry var isSettingsPageScrolled = false
  /// Set in the copy a tall row draws blurred under the title.
  @Entry var isSettingsBlurredCopy = false
}

extension View {
  /// Pins `bar` over a scrolling page, whose rows blur and fade away under it.
  func settingsPinnedBar(@ViewBuilder _ bar: () -> some View) -> some View {
    modifier(SettingsPinnedBarModifier(bar: bar()))
  }

  func settingsRow() -> some View {
    frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .settingsTopBlur()
  }

  /// Blurs a line as it goes under the title. A tall row blurs through `settingsTallRowTopBlur` instead.
  func settingsTopBlur() -> some View { modifier(SettingsTopBlurModifier()) }

  func settingsTallRowTopBlur() -> some View { modifier(SettingsTallRowModifier()) }

  /// A popover from inside a tall row, which its blurred copy does not open a second time.
  func settingsRowPopover(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
    modifier(SettingsRowPopoverModifier(isPresented: isPresented, popover: content))
  }
}

private struct SettingsPinnedBarModifier<Bar: View>: ViewModifier {
  let bar: Bar
  @State private var height: CGFloat = 46

  func body(content: Content) -> some View {
    ZStack(alignment: .top) {
      content.modifier(SettingsTopFade(barHeight: height))
      bar.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
  }
}

/// Blurs a scrolling page progressively under the window title, or the bar pinned there, as iOS does. The
/// system's own effect ends in a line in this window, so each row blurs itself and the page fades here.
private struct SettingsTopFade: ViewModifier {
  let barHeight: CGFloat
  /// The window title's height, which the page scrolls under.
  @State private var titleHeight: CGFloat = 0
  /// 0 while the page rests at its top, where nothing goes under the title, and 1 once scrolled.
  @State private var strength: Double = 0

  func body(content: Content) -> some View {
    let zone = SettingsTopFadeZone(titleHeight: titleHeight, barHeight: barHeight)
    content
      .contentMargins(.top, barHeight, for: .scrollContent)
      .modifier(HiddenTopScrollEdge())
      .environment(\.settingsTopFadeZone, zone)
      .environment(\.isSettingsPageScrolled, strength > 0)
      .onScrollGeometryChange(for: Double.self) {
        min(max(($0.contentOffset.y + $0.contentInsets.top) / 24, 0), 1)
      } action: { _, new in strength = new }
      .mask {
        VStack(spacing: 0) {
          zone.gradient { 1 - 0.6 * strength * $0 }
          Color.black
        }
        .padding(.top, -titleHeight)
      }
      .coordinateSpace(.named(SettingsTopFadeZone.space))
      .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { titleHeight = $0 }
  }
}

/// Where a page blurs: from the window's top to a little under the title, or under the bar pinned there.
struct SettingsTopFadeZone: Equatable {
  /// The page's coordinates, which start under the title.
  static let space = "settingsTopFade"
  let titleHeight: CGFloat
  let barHeight: CGFloat

  var bottom: CGFloat { barHeight + 30 }

  /// `opacity` of 1 behind the title, eased to 0 at the bottom: a straight ramp shows where it starts and ends.
  func gradient(_ opacity: (Double) -> Double) -> some View {
    LinearGradient(stops: stride(from: 0.0, through: 1, by: 0.05).map { position in
      let ramp = min((1 - position) / 0.65, 1)
      return Gradient.Stop(color: .black.opacity(opacity(ramp * ramp * (3 - 2 * ramp))), location: position)
    }, startPoint: .top, endPoint: .bottom)
    .frame(height: titleHeight + bottom)
  }
}

/// Blurs a tall row progressively under the title, where one blur for the whole row would come too late:
/// a blurred copy shows through a gradient. The copy takes no clicks and must open no popover of its own.
private struct SettingsTallRowModifier: ViewModifier {
  @Environment(\.settingsTopFadeZone) private var zone
  @Environment(\.isSettingsPageScrolled) private var isScrolled
  @State private var isUnderTitle = false

  func body(content: Content) -> some View {
    let blurs = isUnderTitle && isScrolled
    content
      .mask {
        // The sharp row leaves once its copy covers it, so its edges blur too.
        if blurs, let zone {
          pinned(zone) {
            VStack(spacing: 0) {
              zone.gradient { min((1 - $0) / 0.3, 1) }
              Color.black.frame(height: 2000)
            }
          }
        } else {
          // Past the row's edges, where a selection ring is drawn.
          Color.black.padding(-30)
        }
      }
      .overlay {
        if blurs, let zone {
          content
            .environment(\.isSettingsBlurredCopy, true)
            .blur(radius: 9)
            .mask { pinned(zone) { zone.gradient { $0 } } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .onGeometryChange(for: Bool.self) { [bottom = zone?.bottom ?? -.infinity] in
        let frame = $0.frame(in: .named(SettingsTopFadeZone.space))
        return frame.minY < bottom && frame.maxY > -80
      } action: { isUnderTitle = $0 }
  }

  /// Holds `content` at the window's top while the row scrolls, and lets it reach past the row's edges.
  private func pinned(_ zone: SettingsTopFadeZone, @ViewBuilder content: () -> some View) -> some View {
    Color.clear.overlay(alignment: .top) {
      content()
        .padding(.horizontal, -30)
        .visualEffect { view, geometry in
          view.offset(y: -zone.titleHeight - geometry.frame(in: .named(SettingsTopFadeZone.space)).minY)
        }
    }
  }
}

private struct HiddenTopScrollEdge: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 26, *) {
      content.scrollEdgeEffectHidden(true, for: .top)
    } else {
      content
    }
  }
}

private struct SettingsRowPopoverModifier<Popover: View>: ViewModifier {
  @Environment(\.isSettingsBlurredCopy) private var isCopy
  @Binding var isPresented: Bool
  @ViewBuilder let popover: () -> Popover

  func body(content: Content) -> some View {
    if isCopy {
      content
    } else {
      content.popover(isPresented: $isPresented, arrowEdge: .bottom, content: popover)
    }
  }
}

private struct SettingsTopBlurModifier: ViewModifier {
  @Environment(\.settingsTopFadeZone) private var zone

  func body(content: Content) -> some View {
    content.visualEffect { [zone] view, geometry in
      let frame = geometry.frame(in: .named(SettingsTopFadeZone.space))
      let depth = zone.map { $0.bottom - 6 - frame.midY } ?? 0
      return view.blur(radius: frame.height > 80 ? 0 : min(max(depth / 8, 0), 6))
    }
  }
}

/// A card's title row: a colored icon beside the title, as the first row of the card.
struct SettingsSectionTitle: View {
  let title: LocalizedStringResource
  let symbol: String
  let color: Color
  var info: LocalizedStringResource?

  init(_ title: LocalizedStringResource, symbol: String, color: Color, info: LocalizedStringResource? = nil) {
    self.title = title
    self.symbol = symbol
    self.color = color
    self.info = info
  }

  var body: some View {
    Label {
      if let info { SettingsInfoLabel(title, info) } else { Text(title) }
    } icon: {
      SettingsIcon(symbol: symbol, color: color, size: 24)
    }
    .labelStyle(SettingsTitleLabelStyle())
    .accessibilityAddTraits(.isHeader)
  }
}

private struct SettingsTitleLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 10) {
      configuration.icon
      configuration.title
    }
  }
}

extension Section where Parent == SettingsSectionTitle, Content: View, Footer == EmptyView {
  @MainActor init(
    _ title: LocalizedStringResource, symbol: String, color: Color, info: LocalizedStringResource? = nil, @ViewBuilder content: () -> Content
  ) {
    self.init(content: content) { SettingsSectionTitle(title, symbol: symbol, color: color, info: info) }
  }
}

struct SettingsCardBackground: View {
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    shape
      .fill(Color.settingsCard)
      .overlay(shape.strokeBorder(.primary.opacity(0.06), lineWidth: 0.5))
      .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
  }
}

extension Color {
  static let settingsCard = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      ? NSColor.white.withAlphaComponent(0.08) : NSColor.white.withAlphaComponent(0.72)
  })
}

private struct SettingsRowLabeledContentStyle: LabeledContentStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 12) {
      configuration.label
      Spacer(minLength: 8)
      configuration.content
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.trailing)
    }
  }
}

struct SettingsRowToggleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 12) {
      configuration.label
      Spacer(minLength: 8)
      Toggle(isOn: configuration.$isOn) { configuration.label }
        .toggleStyle(.switch)
        .labelsHidden()
    }
  }
}
