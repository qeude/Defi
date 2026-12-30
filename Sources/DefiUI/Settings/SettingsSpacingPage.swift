import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

@MainActor
struct SpacingSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest
  @State private var editingDisplay: DisplayLayoutSheet?

  var body: some View {
    let layout = model.config.layout
    Form {
      Section(SettingsOption.screenMargins.title, symbol: "square.dashed", color: .green,
        info: "Margins at each screen edge, the gap between windows, and the areas kept free at the top and bottom of the screen.") {
        SpacingEditor(model: model)
          .settingsEdgeToEdge()
          .settingsSearchTarget(.screenMargins)
      }
      Section("Hidden windows", symbol: "eye.slash", color: .gray) {
        Toggle(isOn: boolBinding(model, table: "layout", key: "hide_parked_edges", value: layout.hideParkedEdges)) {
          SettingsInfoLabel(SettingsOption.hideParkedEdges.title,
            "macOS always keeps one point of a hidden window visible. Defi draws your wallpaper over it, or a thin black line without Screen Recording.")
        }
        .settingsSearchTarget(.hideParkedEdges)
        Toggle(isOn: boolBinding(model, table: "layout", key: "park_in_corners", value: layout.parkInCorners)) {
          SettingsInfoLabel(SettingsOption.parkInCorners.title, "Their shadows then stay off the sides of the screen.")
        }
        .settingsSearchTarget(.parkInCorners)
      }
      DisplayLayoutsSection(model: model, editing: $editingDisplay)
        .settingsSearchTarget(.displayLayouts)
    }
    .formStyle(.settingsCards)
    .modifier(SettingsRevealModifier(request: request, prepare: {
      if request.destination.anchor != nil { editingDisplay = nil }
    }))
    .settingsSubpage(item: $editingDisplay, title: { Text(verbatim: $0.id) }) { DisplayLayoutEditor(model: model, name: $0.id) }
  }
}

struct DisplayLayoutSheet: Identifiable {
  let id: String
}

/// One row per display; its widths open in a sheet so the page stays short with many displays.
@MainActor
struct DisplayLayoutsSection: View {
  let model: DefiSettingsModel
  @Binding var editing: DisplayLayoutSheet?

  var body: some View {
    Section {
      ForEach(Array(model.monitorLayoutNames.enumerated()), id: \.offset) { _, name in
        Button { editing = DisplayLayoutSheet(id: name) } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(name)
            Text(summary(name)).font(.caption).foregroundStyle(.secondary)
          }
        }
        .buttonStyle(.settingsNavigation)
        .accessibilityHint("Customize widths and outer gaps on this display")
      }
    } header: {
      SettingsSectionTitle(SettingsOption.displayLayouts.title, symbol: "display", color: .cyan)
    }
  }

  private func summary(_ name: String) -> String {
    let connection = model.displayNames.contains(name) ? [] : [String(localized: "Not connected")]
    guard let override = model.monitorLayout(name) else {
      return (connection + [String(localized: "Same as all displays")]).joined(separator: " · ")
    }
    let width = override.defaultColumnWidth.map(percent) ?? String(localized: "same width")
    let presets = override.presetColumnWidths.map { String(localized: "presets \(percentages($0))") }
      ?? String(localized: "same presets")
    let gaps = ScreenEdge.allCases.compactMap { edge in
      edge.override(in: override).map { "\(edge.name.lowercased()) \(gapPoints($0))" }
    }
    return (connection + [width, presets] + (gaps.isEmpty ? [] : [String(localized: "gaps \(gaps.joined(separator: ", "))")]))
      .joined(separator: " · ")
  }
}

private func gapPoints(_ value: Double) -> String {
  "\(value.formatted(.number.precision(.fractionLength(0...2)))) pt"
}

/// Each value inherits the global one until customized; clearing the last one removes the display's table.
@MainActor
struct DisplayLayoutEditor: View {
  let model: DefiSettingsModel
  let name: String
  @Environment(\.closeSettingsSubpage) private var dismiss

  var body: some View {
    let override = model.monitorLayout(name)
    let layout = model.config.layout
    Form {
        Section {
          Toggle("Same as all displays", isOn: Binding(
            get: { override?.defaultColumnWidth == nil },
            set: { model.setMonitorLayout(name, key: "default_column_width", value: $0 ? nil : String(layout.defaultColumnWidth)) }
          ))
          if let width = override?.defaultColumnWidth {
            SettingsNumberRow(
              title: "Width", value: width * 100, range: 5...100, step: 5, unit: "%",
              onChange: {
                // Unmounting a focused field commits on blur; ignore if the toggle just cleared the override.
                guard model.monitorLayout(name)?.defaultColumnWidth != nil else { return }
                model.setMonitorLayout(name, key: "default_column_width", value: String($0 / 100))
              }
            )
          } else {
            LabeledContent("Width", value: percent(layout.defaultColumnWidth))
              .foregroundStyle(.secondary)
          }
        } header: {
          SettingsInfoLabel(SettingsOption.defaultColumnWidth.title, "New windows on \(name) open at this width.")
        }
        Section {
          Toggle("Same as all displays", isOn: Binding(
            get: { override?.presetColumnWidths == nil },
            set: {
              model.setMonitorLayout(
                name, key: "preset_column_widths", value: $0 ? nil : tomlArray(layout.presetColumnWidths))
            }
          ))
          if let presets = override?.presetColumnWidths {
            let save = { model.setMonitorLayout(name, key: "preset_column_widths", value: tomlArray($0)) }
            PresetsRow(title: "Widths", kind: .width, values: presets, save: save)
          } else {
            LabeledContent("Presets", value: percentages(layout.presetColumnWidths))
              .foregroundStyle(.secondary)
          }
        } header: {
          SettingsInfoLabel("Sizes to cycle through", "Cycle Width steps through these on \(name).")
        }
        Section {
          ForEach(ScreenEdge.allCases, id: \.self) { edge in
            let value = override.flatMap { edge.override(in: $0) }
            let inherited = edge.value(in: layout)
            Toggle(isOn: Binding(
              get: { value != nil },
              set: { isOn in
                model.setMonitorLayout(
                  name, key: edge.key, value: isOn ? String(inherited) : nil)
              }
            )) {
              HStack {
                Text(edge.name)
                Spacer()
                Text(gapPoints(value ?? inherited)).foregroundStyle(.secondary)
              }
            }
            if let value {
              SettingsNumberRow(
                title: "\(edge.name) gap", value: value, range: 0...256, step: 1, unit: "pt",
                onChange: {
                  // Unmounting a focused field commits on blur; ignore if the toggle just cleared the override.
                  guard model.monitorLayout(name).flatMap({ edge.override(in: $0) }) != nil else { return }
                  model.setMonitorLayout(name, key: edge.key, value: String($0))
                }
              )
            }
          }
        } header: {
          SettingsInfoLabel(
            "Outer gaps",
            "Each edge uses the same value as all displays until you turn it on for \(name).")
        }
    }
    .formStyle(.settingsCards)
    .safeAreaInset(edge: .bottom) {
      SettingsSubpageActions { Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
    }
  }
}
