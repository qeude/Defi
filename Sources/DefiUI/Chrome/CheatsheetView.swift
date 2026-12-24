import SwiftUI
import DefiMacOS

struct CheatsheetView: View {
  let columns: [[ShortcutGroup]]
  let layout: CheatsheetLayout

  var body: some View {
    ScrollView([.horizontal, .vertical]) {
      CheatsheetContent(columns: columns)
        .scaleEffect(layout.scale, anchor: .topLeading)
        .frame(width: layout.scaledSize.width, height: layout.scaledSize.height, alignment: .topLeading)
    }
    .scrollIndicators(.never)
    .scrollDisabled(layout.panelSize == layout.scaledSize)
    .frame(width: layout.panelSize.width, height: layout.panelSize.height)
    .defiPanelSurface()
  }
}

/// The surface of Defi's floating panels: the cheat sheet, the recent windows switcher, the workspace name.
private struct DefiPanelSurface: ViewModifier {
  let cornerRadius: CGFloat
  /// How many panel heights the fade spans: a short panel keeps a taller panel's fade, cut off.
  let fadeHeight: Double
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  func body(content: Content) -> some View {
    if reduceTransparency {
      content.background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: cornerRadius))
    } else {
      translucent(content)
    }
  }

  @ViewBuilder private func translucent(_ content: Content) -> some View {
    // Solid at the top for legibility, then a smoothstep fade into the glass, with no kink where it starts.
    let core: Color = colorScheme == .dark ? .black : .white
    let tinted = content.background(
      LinearGradient(
        stops: (0...10).map { step in
          let t = Double(step) / 10
          return .init(color: core.opacity(0.94 * (1 - t * t * (3 - 2 * t))), location: 0.25 + 0.75 * t)
        },
        startPoint: .top, endPoint: UnitPoint(x: 0.5, y: fadeHeight)
      ),
      in: .rect(cornerRadius: cornerRadius)
    )
    if #available(macOS 26, *) {
      tinted.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    } else {
      tinted.background(.regularMaterial, in: .rect(cornerRadius: cornerRadius))
    }
  }
}

extension View {
  func defiPanelSurface(cornerRadius: CGFloat = 20, fadeHeight: Double = 1) -> some View {
    modifier(DefiPanelSurface(cornerRadius: cornerRadius, fadeHeight: fadeHeight))
  }
}

struct CheatsheetContent: View {
  let columns: [[ShortcutGroup]]

  var body: some View {
    HStack(alignment: .top, spacing: 44) {
      // Section titles are unique: a column is known by its first one.
      ForEach(columns, id: \.first?.title) { CheatsheetColumn(groups: $0) }
    }
    .fixedSize(horizontal: true, vertical: true)
    .padding(28)
  }

  /// Sections keep reading order; the split minimizes the tallest column.
  static func columns(_ groups: [ShortcutGroup], count columnCount: Int) -> [[ShortcutGroup]] {
    let weights = groups.map { $0.rows.count + 2 }
    func split(from start: Int, into count: Int) -> (height: Int, cuts: [Int]) {
      if count <= 1 { return (weights[start...].reduce(0, +), []) }
      var best = (height: Int.max, cuts: [Int]())
      var height = 0
      for end in start..<(weights.count - count + 1) {
        height += weights[end]
        let rest = split(from: end + 1, into: count - 1)
        // `<=` favors a taller left column when splits tie.
        if max(height, rest.height) <= best.height {
          best = (max(height, rest.height), [end + 1] + rest.cuts)
        }
      }
      return best
    }
    guard !groups.isEmpty else { return [] }
    let bounds = [0] + split(from: 0, into: min(columnCount, groups.count)).cuts + [groups.count]
    return zip(bounds, bounds.dropFirst()).map { Array(groups[$0..<$1]) }
  }
}

/// One grid per column keeps keys and labels aligned across sections.
private struct CheatsheetColumn: View {
  let groups: [ShortcutGroup]

  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
      ForEach(Array(groups.enumerated()), id: \.element.title) { index, group in
        Text(group.title)
          .font(.system(size: 15, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
          .padding(.top, index == 0 ? 0 : 16)
          .padding(.bottom, 2)
          .gridCellUnsizedAxes(.horizontal)
        ForEach(group.rows, id: \.self) { row in
          GridRow {
            // Keys sit against their label however wide the column's longest chord.
            Chord(modifiers: row.modifiers, key: row.key).gridColumnAlignment(.trailing)
            Text(row.action).fixedSize()
            if let shifted = row.shifted {
              Chord(modifiers: shifted.modifiers, key: row.key)
                .padding(.leading, 12)
                .gridColumnAlignment(.trailing)
              Text(shifted.action).fixedSize()
            }
          }
          .accessibilityElement(children: .combine)
        }
      }
    }
    .font(.system(size: 15))
    .fixedSize()
  }
}

private struct Chord: View {
  let modifiers: String
  let key: String

  var body: some View {
    HStack(spacing: 4) {
      if !modifiers.isEmpty { KeyCap(label: modifiers) }
      KeyCap(label: key)
    }
  }
}

private struct KeyCap: View {
  let label: String

  var body: some View {
    keyLabelText(label, size: 14, weight: .semibold)
      .padding(.horizontal, 7)
      .frame(minWidth: 26, minHeight: 26)
      .background(.quaternary, in: .rect(cornerRadius: 6))
      .fixedSize()
      .accessibilityLabel(spokenKeyLabel(label).replacingOccurrences(of: "✧", with: String(localized: "Hyper") + " "))
  }
}

struct CheatsheetLayout: Equatable {
  /// Below this, labels stop being comfortable to read; the panel scrolls instead.
  static let minimumScale: CGFloat = 0.85

  let columns: Int
  let scale: CGFloat
  /// The content at `scale`, which scrolls when larger than `panelSize`.
  let scaledSize: CGSize
  let panelSize: CGSize

  /// Picks the column count that needs the least shrinking, then the one shaped most
  /// like the screen, so wide, tall, and small displays all get a balanced panel.
  /// `contentSizes[i]` is the natural size with `i + 1` columns.
  init(contentSizes: [CGSize], available: CGSize) {
    func fit(_ size: CGSize) -> CGFloat {
      min(1, available.width / size.width, available.height / size.height)
    }
    func mismatch(_ size: CGSize) -> CGFloat {
      abs(log((size.width / size.height) / (available.width / available.height)))
    }
    let best = contentSizes.indices.max { a, b in
      let (fitA, fitB) = (fit(contentSizes[a]), fit(contentSizes[b]))
      return fitA != fitB ? fitA < fitB : mismatch(contentSizes[a]) > mismatch(contentSizes[b])
    } ?? 0
    let content = contentSizes.indices.contains(best) ? contentSizes[best] : .zero
    columns = best + 1
    scale = max(Self.minimumScale, fit(content))
    scaledSize = CGSize(width: content.width * scale, height: content.height * scale)
    panelSize = CGSize(
      width: min(scaledSize.width, available.width), height: min(scaledSize.height, available.height)
    )
  }
}
