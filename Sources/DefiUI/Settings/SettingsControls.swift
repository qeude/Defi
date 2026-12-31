import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

/// A field also commits as it loses focus, with the rounded value it shows.
/// One left as it was must not write that back over an inherited or more precise value.
func fieldBinding(
  _ value: Double, format: FloatingPointFormatStyle<Double>, commit: @escaping (Double) -> Void
) -> Binding<Double> {
  Binding(get: { value }, set: { if $0.formatted(format) != value.formatted(format) { commit($0) } })
}

struct SettingsNumberRow: View {
  let title: LocalizedStringResource
  let value: Double
  let range: ClosedRange<Double>
  let step: Double
  let unit: String
  var info: LocalizedStringResource?
  let onChange: (Double) -> Void

  var body: some View {
    let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
    let valueBinding = fieldBinding(value, format: format, commit: onChange)
    HStack(spacing: 8) {
      if let info { SettingsInfoLabel(title, info) } else { Text(title) }
      Spacer()
      TextField(title, value: valueBinding, format: format)
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .frame(width: 64)
      Text(unit).foregroundStyle(.secondary).frame(width: 20, alignment: .leading)
      Stepper(title, value: valueBinding, in: range, step: step)
        .labelsHidden()
    }
  }
}

/// A percentage set by dragging or typing.
struct SettingsPercentRow: View {
  let title: LocalizedStringResource
  let value: Double
  let range: ClosedRange<Double>
  var step = 5.0
  let onChange: (Double) -> Void

  var body: some View {
    let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
    let commit = fieldBinding(value, format: format, commit: onChange)
    HStack(spacing: 8) {
      Text(title)
      Spacer()
      // Rounded here: a slider given the step itself draws a tick for each one.
      Slider(value: Binding(get: { value }, set: { commit.wrappedValue = ($0 / step).rounded() * step }), in: range)
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 170)
        .accessibilityLabel(Text(title))
      TextField(title, value: commit, format: format)
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .frame(width: 48)
      Text(verbatim: "%").foregroundStyle(.secondary).frame(width: 20, alignment: .leading)
    }
  }
}

struct SettingsTextRow: View {
  let title: LocalizedStringResource
  @Binding var text: String
  /// An example; the row already names the field, so an empty one never repeats its title.
  var prompt = Text(verbatim: "")
  var font: Font?
  var info: LocalizedStringResource?
  var note: LocalizedStringResource?

  var body: some View {
    HStack(spacing: 12) {
      if let info { SettingsInfoLabel(title, info, note: note) } else { Text(title) }
      Spacer(minLength: 0)
      TextField(title, text: $text, prompt: prompt)
        .labelsHidden()
        .font(font)
        .frame(maxWidth: 300)
    }
  }
}

@MainActor
func boolBinding(_ model: DefiSettingsModel, table: String, key: String, value: Bool) -> Binding<Bool> {
  Binding(get: { value }, set: { model.set(table: table, key: key, value: $0 ? "true" : "false") })
}

@MainActor
func settingsToggle(
  _ model: DefiSettingsModel, title: LocalizedStringResource, table: String, key: String, value: Bool
) -> some View {
  Toggle(title, isOn: boolBinding(model, table: table, key: key, value: value))
}

@MainActor
func stringBinding(_ model: DefiSettingsModel, table: String, key: String, value: String) -> Binding<String> {
  Binding(get: { value }, set: { model.set(table: table, key: key, value: tomlString($0)) })
}

@MainActor
func rawBinding<T: RawRepresentable>(
  _ model: DefiSettingsModel, table: String, key: String, value: T
) -> Binding<T> where T.RawValue == String {
  Binding(get: { value }, set: { model.set(table: table, key: key, value: tomlString($0.rawValue)) })
}

func percent(_ value: Double) -> String {
  "\(Int((value * 100).rounded()))%"
}

/// The borders default, parsed so it keeps the `#AARRGGBB` order `settingsColor` reads.
let defaultBorderColor = parseBorderColor(BordersConfig().color) ?? 0

func settingsColor(_ value: String) -> Color {
  let bits = parseBorderColor(value) ?? defaultBorderColor
  return Color(
    .sRGB,
    red: Double((bits >> 16) & 0xFF) / 255,
    green: Double((bits >> 8) & 0xFF) / 255,
    blue: Double(bits & 0xFF) / 255,
    opacity: Double((bits >> 24) & 0xFF) / 255
  )
}

func settingsHexColor(_ color: Color) -> String {
  let value = (NSColor(color).usingColorSpace(.deviceRGB) ?? NSColor(color))
  return String(
    format: "#%02X%02X%02X%02X",
    Int((value.alphaComponent * 255).rounded()),
    Int((value.redComponent * 255).rounded()),
    Int((value.greenComponent * 255).rounded()),
    Int((value.blueComponent * 255).rounded())
  )
}

extension DynamicViewContent {
  @ViewBuilder
  func settingsReorderable() -> some View {
    #if canImport(SwiftUI, _version: 8.0)
    if #available(macOS 27, *) {
      reorderable()
    } else {
      self
    }
    #else
    self
    #endif
  }
}

struct SettingsReorderContainer<Item, ID: Hashable & Sendable>: ViewModifier {
  let itemID: KeyPath<Item, ID>
  let move: ([ID], ID?) -> Void

  @ViewBuilder
  func body(content: Content) -> some View {
    #if canImport(SwiftUI, _version: 8.0)
    if #available(macOS 27, *) {
      content.reorderContainer(for: Item.self, itemID: itemID) { difference in
        switch difference.destination.position {
        case .before(let id): move(difference.sources, id)
        case .end: move(difference.sources, nil)
        }
      }
    } else {
      content
    }
    #else
    content
    #endif
  }
}

struct SettingsAdvancedButton: View {
  @Binding var expanded: Bool

  var body: some View {
    Button { expanded.toggle() } label: {
      HStack {
        Text("Advanced").foregroundStyle(.secondary)
        Spacer()
        Image(systemName: "chevron.forward")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tertiary)
          .rotationEffect(.degrees(expanded ? 90 : 0))
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(expanded ? "Hide advanced settings" : "Show advanced settings")
  }
}

/// A row's name with an explanation one click away.
struct SettingsInfoLabel: View {
  let title: LocalizedStringResource
  let text: Text
  let note: LocalizedStringResource?
  @State private var isPresented = false

  init(_ title: LocalizedStringResource, _ text: LocalizedStringResource, note: LocalizedStringResource? = nil) {
    self.title = title
    self.text = Text(text)
    self.note = note
  }

  init(_ title: LocalizedStringResource, verbatim text: String) {
    self.title = title
    self.text = Text(verbatim: text)
    self.note = nil
  }

  var body: some View {
    HStack(spacing: 4) {
      Text(title)
      Button { isPresented = true } label: { Image(systemName: "info.circle") }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel("About \(Text(title))")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
          VStack(alignment: .leading, spacing: 8) {
            text
            if let note { Text(note).foregroundStyle(.secondary) }
          }
          .fixedSize(horizontal: false, vertical: true)
          .frame(width: 280, alignment: .leading)
          .padding()
        }
    }
  }
}

/// A row's name with its current state, or what it leads to, under it.
struct SettingsLabel: View {
  let title: Text
  let caption: Text

  init(_ title: LocalizedStringResource, _ caption: LocalizedStringResource) {
    self.init(title: Text(title), caption: Text(caption))
  }

  init(title: Text, caption: Text) {
    self.title = title
    self.caption = caption
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      title
      caption
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// A row's name with its current state across from it, so the row is as tall as the others; under it when both do not fit.
struct SettingsSummaryLabel: View {
  let title: Text
  let summary: Text

  init(_ title: LocalizedStringResource, _ summary: LocalizedStringResource) {
    self.init(title: Text(title), summary: Text(summary))
  }

  init(_ title: LocalizedStringResource, verbatim summary: String) {
    self.init(title: Text(title), summary: Text(verbatim: summary))
  }

  init(title: Text, summary: Text) {
    self.title = title
    self.summary = summary
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        title
        Spacer(minLength: 8)
        summary.foregroundStyle(.secondary)
      }
      .lineLimit(1)
      SettingsLabel(title: title, caption: summary)
    }
  }
}

/// Something outside Defi that keeps the setting above it from working, with a way to fix it.
struct SettingsWarning<Action: View>: View {
  let text: String
  @ViewBuilder let action: Action

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
        .accessibilityHidden(true)
      Text(text)
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      action
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(Color.orange.opacity(0.12))
    .settingsTopBlur()
    .settingsEdgeToEdge()
  }
}

/// A typed number as TOML text. One too large for an integer stays out of range, so the config refuses it.
func wholeNumber(_ value: Double) -> String {
  String(Int(exactly: value.rounded()) ?? (value < 0 ? .min : .max))
}
