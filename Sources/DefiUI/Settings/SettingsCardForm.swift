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
  /// The height of the bar pinned over the page, 0 without one: rows blur there. Nil outside a page.
  @Entry var settingsTopFadeHeight: CGFloat?
}

extension View {
  /// Pins `bar` over a scrolling page, whose rows blur and fade away under it. The system's soft scroll
  /// edge still ends in a line in this window, and a masked material tints its glass.
  func settingsPinnedBar(@ViewBuilder _ bar: () -> some View) -> some View {
    modifier(SettingsPinnedBarModifier(bar: bar()))
  }

  func settingsRow() -> some View { modifier(SettingsRowModifier()) }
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

/// Blurs and fades the rows of a scrolling page as they go under the window title, or the bar pinned there.
private struct SettingsTopFade: ViewModifier {
  let barHeight: CGFloat
  /// The window title's height, which the page scrolls under.
  @State private var titleHeight: CGFloat = 0

  func body(content: Content) -> some View {
    // Ends above the first card of a page that is not scrolled, and starts under the title's text.
    let end = barHeight + 10
    let start = barHeight > 0 ? barHeight - 34 : -min(titleHeight, 24)
    return content
      .contentMargins(.top, barHeight, for: .scrollContent)
      .environment(\.settingsTopFadeHeight, barHeight)
      .modifier(HiddenTopScrollEdge())
      .mask {
        VStack(spacing: 0) {
          Color.clear.frame(height: titleHeight + start)
          LinearGradient(stops: Self.easedStops, startPoint: .top, endPoint: .bottom).frame(height: end - start)
          Color.black
        }
        .padding(.top, -titleHeight)
      }
      .coordinateSpace(.named("settingsTopFade"))
      .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { titleHeight = $0 }
  }

  /// A linear fade shows where it starts and ends.
  private static let easedStops = stride(from: 0.0, through: 1, by: 0.125).map { position in
    Gradient.Stop(color: .black.opacity(position * position * (3 - 2 * position)), location: position)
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

private struct SettingsRowModifier: ViewModifier {
  @Environment(\.settingsTopFadeHeight) private var barHeight

  func body(content: Content) -> some View {
    let row = content
      .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
    if let barHeight {
      row.visualEffect { row, geometry in
        let depth = barHeight + 24 - geometry.frame(in: .named("settingsTopFade")).midY
        return row.blur(radius: min(max(depth / 5, 0), 10))
      }
    } else {
      row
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
