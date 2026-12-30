import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

/// The strip opening windows at the default width, then focus walking right: the scroll follows the
/// focused-column choice, and a lone column sits where the centering choice puts it.
struct SettingsColumnsPreview: View {
  let layout: LayoutConfig
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.controlActiveState) private var activeState
  @Environment(SettingsPageVisibility.self) private var visibility: SettingsPageVisibility?

  var body: some View {
    let rules = "\(layout.centerFocusedColumn.rawValue)-\(layout.alwaysCenterSingleColumn)"
    ZStack {
      // A changed rule crossfades to the new motion; a changed width eases.
      ColumnsCanvas(layout: layout, width: layout.defaultColumnWidth, paused: reduceMotion || activeState == .inactive || visibility?.visible == false,
        frozen: reduceMotion)
        .id(rules)
        .transition(.opacity)
    }
    .animation(.easeInOut(duration: 0.3), value: rules)
    .animation(.smooth(duration: 0.35), value: layout.defaultColumnWidth)
    .settingsStage(height: 170)
    .accessibilityElement()
    .accessibilityLabel("Preview of new columns and how the strip follows focus")
  }

}

private struct ColumnsCanvas: View, Animatable {
  let layout: LayoutConfig
  var width: Double
  let paused: Bool
  let frozen: Bool

  nonisolated var animatableData: Double {
    get { width }
    set { width = newValue }
  }

  private static let period = 7.0
  /// Phase, window count and focused column of each beat.
  private static let beats: [(Double, Int, Int)] = [
    (0, 1, 0), (0.18, 4, 0), (0.34, 4, 1), (0.5, 4, 2), (0.66, 4, 3), (0.86, 1, 0),
  ]

  var body: some View {
    TimelineView(.animation(minimumInterval: nil, paused: paused)) { timeline in
      let time = frozen ? Self.period * 0.55 : timeline.date.timeIntervalSinceReferenceDate
      Canvas { context, size in
        draw(in: &context, size: size, phase: time.truncatingRemainder(dividingBy: Self.period) / Self.period)
      }
    }
  }

  private func draw(in context: inout GraphicsContext, size: CGSize, phase: Double) {
    // A 16:9 display, whatever the card's width.
    let displayWidth = min(size.width * 0.76, (size.height - 28) * 16 / 9)
    let display = CGRect(x: (size.width - displayWidth) / 2, y: 14, width: displayWidth, height: size.height - 28)
    context.fill(Path(roundedRect: display, cornerRadius: 10), with: .color(Color(hex: 0x0D0E12)))
    let screen = display.insetBy(dx: 5, dy: 5)
    var inner = context
    inner.clip(to: Path(roundedRect: screen, cornerRadius: 6))
    inner.fill(Path(screen), with: .linearGradient(
      Gradient(colors: [Color(hex: 0x14295F), Color(hex: 0x0B1330)]),
      startPoint: CGPoint(x: screen.minX, y: screen.minY), endPoint: CGPoint(x: screen.maxX, y: screen.maxY)))

    let margin: CGFloat = 6
    let width = (screen.width - 2 * margin) * CGFloat(min(max(width, 0.05), 1))
    let pitch = width + 5
    let scrolls = Self.scrolls(screen: screen.width, margin: margin, width: width, pitch: pitch, layout: layout)
    let (index, progress) = Self.beat(at: phase)
    let previous = Self.beats[max(index - 1, 0)]
    let current = Self.beats[index]
    let eased = Self.smooth(progress)
    let scroll = scrolls[max(index - 1, 0)] + (scrolls[index] - scrolls[max(index - 1, 0)]) * eased
    let height = screen.height - 2 * margin
    for column in 0..<4 {
      let was = column < previous.1 ? 1.0 : 0
      let now = column < current.1 ? 1.0 : 0
      let shown = was + (now - was) * eased
      guard shown > 0.01 else { continue }
      let rect = CGRect(x: screen.minX + scroll + CGFloat(column) * pitch, y: screen.minY + margin, width: width, height: height)
        .insetBy(dx: (1 - shown) * width * 0.08, dy: (1 - shown) * height * 0.08)
      var layer = inner
      layer.opacity = shown
      drawSettingsMockWindow(in: &layer, rect: rect, radius: 6, tint: [Color.blue, .orange, .green, .purple][column], shadow: false)
      let focusedNow = current.2 == column
      let focusedBefore = previous.2 == column
      let focus = (focusedBefore ? 1 - eased : 0) + (focusedNow ? eased : 0)
      if focus > 0.01 {
        layer.stroke(Path(roundedRect: rect.insetBy(dx: -1.5, dy: -1.5), cornerRadius: 7.5),
          with: .color(.white.opacity(focus)), lineWidth: 2)
      }
      layer.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(.black.opacity(0.35 * (1 - focus))))
    }
    context.stroke(Path(roundedRect: display, cornerRadius: 10), with: .color(.white.opacity(0.14)), lineWidth: 1)

  }

  /// The strip's left edge on screen after each beat, by the configured rules.
  private static func scrolls(screen: CGFloat, margin: CGFloat, width: CGFloat, pitch: CGFloat, layout: LayoutConfig) -> [CGFloat] {
    var scroll: CGFloat = margin
    return beats.map { _, count, focused in
      let left = CGFloat(focused) * pitch
      if count == 1 {
        scroll = layout.alwaysCenterSingleColumn ? (screen - width) / 2 : margin
        return scroll
      }
      let visible = scroll + left >= margin - 0.5 && scroll + left + width <= screen - margin + 0.5
      switch layout.centerFocusedColumn {
      case .always:
        scroll = (screen - width) / 2 - left
      case .onOverflow:
        if !visible { scroll = (screen - width) / 2 - left }
      case .never:
        if scroll + left < margin { scroll = margin - left }
        if scroll + left + width > screen - margin { scroll = screen - margin - width - left }
      }
      return scroll
    }
  }

  private static func beat(at phase: Double) -> (Int, Double) {
    let index = beats.lastIndex { $0.0 <= phase } ?? 0
    return (index, min(max((phase - beats[index].0) / 0.08, 0), 1))
  }

  private static func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
}

struct PresetChips: View {
  let kind: PresetKind
  let values: [Double]
  let save: ([Double]) -> Void
  @State private var hovered: Int?
  @State private var editing: Int?

  var body: some View {
    HStack(spacing: 8) {
      ForEach(values.indices, id: \.self) { index in
        Button { editing = index } label: {
          Text("\(Int((values[index] * 100).rounded()))%")
            .font(.body.monospacedDigit().weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(hovered == index || editing == index ? AnyShapeStyle(Color.accentColor.opacity(0.25))
              : AnyShapeStyle(.quaternary), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? index : (hovered == index ? nil : hovered) }
        .popover(isPresented: Binding(get: { editing == index }, set: { if !$0 { editing = nil } }), arrowEdge: .bottom) {
          PresetEditor(kind: kind, values: values, index: index, save: save, close: { editing = nil })
        }
        .accessibilityLabel("Preset \(index + 1), \(Int((values[index] * 100).rounded())) percent")
        .accessibilityHint("Edit")
      }
    }
    .animation(.smooth(duration: 0.25), value: values)
  }
}

private struct PresetEditor: View {
  let kind: PresetKind
  let values: [Double]
  let index: Int
  let save: ([Double]) -> Void
  let close: () -> Void
  /// Set by Remove Preset. Closing the popover ends editing in the focused
  /// field, which commits its value with the list from before the removal and
  /// would save that list back; edits after a removal are ignored instead.
  @State private var removed = false

  var body: some View {
    let value = values.indices.contains(index) ? values[index] * 100 : 50
    let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
    VStack(alignment: .leading, spacing: 10) {
      Text("Preset \(index + 1)").font(.headline)
      HStack {
        Slider(value: Binding(get: { value }, set: { update($0) }), in: 5...kind.maximum, step: 5)
          .accessibilityLabel(kind == .width ? "Preset \(index + 1) width" : "Preset \(index + 1) height")
        TextField(kind == .width ? "Width" : "Height", value: fieldBinding(value, format: format, commit: update),
          format: format)
          .labelsHidden()
          .multilineTextAlignment(.trailing)
          .frame(width: 56)
        Text(verbatim: "%").foregroundStyle(.secondary)
      }
      Button(role: .destructive) {
        guard !removed, values.indices.contains(index) else { return }
        var values = values
        values.remove(at: index)
        removed = true
        close()
        save(values)
      } label: {
        Label("Remove Preset", systemImage: "trash")
      }
      .disabled(values.count == 1)
    }
    .padding(14)
    .frame(width: 280)
  }

  private func update(_ percentage: Double) {
    guard !removed, values.indices.contains(index), !PresetKind.duplicates(percentage, in: values, except: index) else { return }
    var values = values
    values[index] = percentage / 100
    save(values)
  }
}
