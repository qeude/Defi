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
    .modifier(SettingsTopBlur(barHeight: 0))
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

extension View {
  /// Pins `bar` over a scrolling page, which blurs away under it. The system's soft scroll edge ends in a
  /// line in this window.
  func settingsPinnedBar(@ViewBuilder _ bar: () -> some View) -> some View {
    modifier(SettingsPinnedBarModifier(bar: bar()))
  }

  func settingsRow() -> some View {
    frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
  }
}

private struct SettingsPinnedBarModifier<Bar: View>: ViewModifier {
  let bar: Bar
  @State private var height: CGFloat = 46

  func body(content: Content) -> some View {
    ZStack(alignment: .top) {
      content.modifier(SettingsTopBlur(barHeight: height))
      bar.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
  }
}

/// Blurs a scrolling page under the window title, or the bar pinned there, more and more towards the top.
private struct SettingsTopBlur: ViewModifier {
  let barHeight: CGFloat
  /// The window title's height, which the page scrolls under.
  @State private var titleHeight: CGFloat = 0
  /// 0 while the page rests at its top, where nothing goes under the title, and 1 once scrolled.
  @State private var strength: Double = 0

  func body(content: Content) -> some View {
    let height = titleHeight + barHeight + 20
    // Half gone behind the title, which stays readable over a dark drawing; all gone where nothing can blur.
    let blurs = ProgressiveBlurView.isAvailable
    let fade = blurs ? 0.5 : 1
    // Without the blur, a sharp row would show through the controls of a pinned bar.
    let faded = blurs || barHeight == 0 ? 0.35 : 1 - 28 / height
    content
      .contentMargins(.top, barHeight, for: .scrollContent)
      .modifier(HiddenTopScrollEdge())
      .onScrollGeometryChange(for: Double.self) {
        min(max(($0.contentOffset.y + $0.contentInsets.top) / 24, 0), 1)
      } action: { _, new in strength = new }
      .overlay(alignment: .top) {
        ProgressiveBlur()
          .frame(height: height)
          .padding(.top, -titleHeight)
          .opacity(strength)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
      .mask {
        VStack(spacing: 0) {
          LinearGradient(stops: Self.stops(faded: faded) { 1 - fade * strength * $0 }, startPoint: .top, endPoint: .bottom)
            .frame(height: height)
          Color.black
        }
        .padding(.top, -titleHeight)
      }
      .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { titleHeight = $0 }
  }

  /// Fades fully over the top `faded` share. A straight ramp shows where it starts and ends.
  private static func stops(faded: Double, _ opacity: (Double) -> Double) -> [Gradient.Stop] {
    stride(from: 0.0, through: 1, by: 0.05).map { position in
      let ramp = min((1 - position) / (1 - faded), 1)
      return Gradient.Stop(color: .black.opacity(opacity(ramp * ramp * (3 - 2 * ramp))), location: position)
    }
  }
}

private struct ProgressiveBlur: NSViewRepresentable {
  func makeNSView(context: Context) -> ProgressiveBlurView {
    ProgressiveBlurView(radius: 10) { pow(min($0 / 0.75, 1), 1.3) }
  }

  func updateNSView(_ view: ProgressiveBlurView, context: Context) {}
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
