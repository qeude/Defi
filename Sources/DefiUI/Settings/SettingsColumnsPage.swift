import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

@MainActor
struct ColumnsSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest

  var body: some View {
    let layout = model.config.layout
    Form {
      Section("New windows", symbol: "rectangle.split.3x1", color: .teal) {
        SettingsColumnsPreview(layout: layout)
        SettingsPercentRow(title: SettingsOption.defaultColumnWidth.title, value: layout.defaultColumnWidth * 100, range: 5...100) {
          model.set(table: "layout", key: "default_column_width", value: String($0 / 100))
        }
        .settingsSearchTarget(.defaultColumnWidth)
        Picker(
          SettingsOption.newColumns.title,
          selection: stringBinding(
            model, table: "layout", key: "default_column_display", value: layout.defaultColumnDisplay.rawValue)
        ) {
          Text("Stacked").tag(ColumnDisplay.normal.rawValue)
          Text("Tabs").tag(ColumnDisplay.tabbed.rawValue)
        }
        .pickerStyle(.segmented)
        .settingsSearchTarget(.newColumns)
        if !model.monitorLayoutNames.isEmpty {
          Button { DefiSettingsRuntimeStatus.shared.requestedSettings = .option(.displayLayouts) } label: {
            SettingsSummaryLabel("Other widths on one display", verbatim: model.monitorLayoutNames.joined(separator: ", "))
          }
          .buttonStyle(.settingsNavigation)
        }
      }
      Section(SettingsOption.focusedColumn.title, symbol: "scope", color: .blue) {
        FocusedColumnChoices(selection: Binding(
          get: { layout.centerFocusedColumn },
          set: { model.set(table: "layout", key: "center_focused_column", value: tomlString($0.rawValue)) }
        ))
        .settingsSearchTarget(.focusedColumn)
        settingsToggle(
          model, title: SettingsOption.centerLoneColumn.title, table: "layout",
          key: "always_center_single_column", value: layout.alwaysCenterSingleColumn
        )
        .settingsSearchTarget(.centerLoneColumn)
      }
      PresetsSection(
        title: SettingsOption.widthPresets.title, info: "Cycle Width switches between these sizes in list order. Click a drawing to change its size or remove it.",
        kind: .width, values: layout.presetColumnWidths, centering: layout.centerFocusedColumn
      ) {
        model.set(table: "layout", key: "preset_column_widths", value: tomlArray($0))
      }
      .settingsSearchTarget(.widthPresets)
      PresetsSection(
        title: SettingsOption.heightPresets.title,
        info: "Switch Preset Window Height gives a stacked window these shares of its column in list order. Click a drawing to change its size or remove it.",
        kind: .height, values: layout.presetWindowHeights, centering: layout.centerFocusedColumn
      ) {
        model.set(table: "layout", key: "preset_window_heights", value: tomlArray($0))
      }
      .settingsSearchTarget(.heightPresets)
    }
    .formStyle(.settingsCards)
    .modifier(SettingsRevealModifier(request: request))
  }
}

/// The three ways the strip follows focus, each drawn as where the focused column lands on screen.
private struct FocusedColumnChoices: View {
  @Binding var selection: CenterFocusedColumn

  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      choice(.never, title: "Scroll just enough", caption: "Shows it whole, no more")
      choice(.always, title: "Always center", caption: "Even the first and last")
      choice(.onOverflow, title: "Center if it doesn’t fit", caption: "Beside the one you left")
    }
    .padding(.vertical, 6)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(SettingsOption.focusedColumn.title))
  }

  private func choice(
    _ value: CenterFocusedColumn, title: LocalizedStringResource, caption: LocalizedStringResource
  ) -> some View {
    let selected = selection == value
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    return Button { selection = value } label: {
      VStack(spacing: 2) {
        Canvas { context, size in Self.draw(value, in: &context, size: size) }
          .frame(height: 70)
          .background(LinearGradient(colors: [Color(hex: 0x1B3A8C), Color(hex: 0x0B1330)], startPoint: .bottomLeading, endPoint: .topTrailing))
          .clipShape(shape)
          .overlay { shape.inset(by: -3).strokeBorder(Color.accentColor, lineWidth: 2.5).opacity(selected ? 1 : 0) }
          .settingsTallRowTopBlur()
          .padding(.bottom, 6)
        Text(title).fontWeight(selected ? .semibold : .regular).settingsTopBlur()
        Text(caption).font(.caption).foregroundStyle(.secondary).settingsTopBlur()
      }
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private static func draw(_ value: CenterFocusedColumn, in context: inout GraphicsContext, size: CGSize) {
    let screen = CGRect(x: size.width * 0.27, y: 9, width: size.width * 0.46, height: size.height - 18)
    let gap = 4.0
    // Two columns fit on this screen, except where the choice is about one that does not.
    let width = value == .onOverflow ? screen.width * 0.74 : (screen.width - 3 * gap) / 2
    let left = value == .never ? screen.maxX - gap - width : screen.midX - width / 2
    for index in -3...3 {
      let column = CGRect(x: left + Double(index) * (width + gap), y: screen.minY + gap, width: width, height: screen.height - 2 * gap)
      context.fill(Path(roundedRect: column, cornerRadius: 3), with: .color(index == 0 ? Color(hex: 0x8EC5FF) : .white.opacity(0.2)))
    }
    context.stroke(Path(roundedRect: screen, cornerRadius: 6), with: .color(.white.opacity(0.6)), lineWidth: 1.5)
  }
}

enum PresetKind {
  case width, height

  /// Matches the validation in DefiConfig: a stacked window never takes the whole column.
  var maximum: Double { self == .width ? 100 : 95 }

  /// Percentages the add menu offers.
  func addableChoices(to values: [Double]) -> [Int] {
    [25, 33, 50, 67, 75, 100].filter { Double($0) <= maximum && !Self.duplicates(Double($0), in: values) }
  }

  /// A duplicate preset would stop the preset cycle on its first copy.
  static func duplicates(_ percentage: Double, in values: [Double], except index: Int? = nil) -> Bool {
    values.indices.contains { $0 != index && abs(values[$0] * 100 - percentage) < 0.5 }
  }
}

/// Presets as drawings: a click edits one, the plus adds one.
@MainActor
private struct PresetsSection: View {
  let title: LocalizedStringResource
  let info: LocalizedStringResource
  let kind: PresetKind
  let values: [Double]
  let centering: CenterFocusedColumn
  let save: ([Double]) -> Void

  var body: some View {
    Section {
      SettingsPresetsPreview(kind: kind, values: values, centering: centering, save: save)
    } header: {
      HStack {
        SettingsSectionTitle(title, symbol: kind == .width ? "arrow.left.and.right" : "arrow.up.and.down",
          color: kind == .width ? .orange : .indigo, info: info)
        Spacer()
        AddPresetMenu(kind: kind, values: values, save: save)
      }
    }
  }
}

/// Presets as chips on one row: a click edits one, the plus adds one.
@MainActor
struct PresetsRow: View {
  let title: LocalizedStringResource
  let kind: PresetKind
  let values: [Double]
  let save: ([Double]) -> Void

  var body: some View {
    HStack(spacing: 12) {
      Text(title)
      Spacer(minLength: 8)
      ViewThatFits(in: .horizontal) {
        PresetChips(kind: kind, values: values, save: save)
        ScrollView(.horizontal, showsIndicators: false) {
          PresetChips(kind: kind, values: values, save: save)
        }
      }
      AddPresetMenu(kind: kind, values: values, save: save)
    }
  }
}

@MainActor
private struct AddPresetMenu: View {
  let kind: PresetKind
  let values: [Double]
  let save: ([Double]) -> Void

  var body: some View {
    Menu {
      ForEach(kind.addableChoices(to: values), id: \.self) { percentage in
        Button("\(percentage)%") {
          save(values + [Double(percentage) / 100])
        }
      }
    } label: {
      Image(systemName: "plus")
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel(kind == .width ? "Add width preset" : "Add height preset")
  }
}

func tomlArray(_ widths: [Double]) -> String {
  "[\(widths.map { String($0) }.joined(separator: ", "))]"
}

func percentages(_ widths: [Double]) -> String {
  widths.map { "\(Int(($0 * 100).rounded()))" }.joined(separator: ", ") + "%"
}

