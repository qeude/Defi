import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

private enum AppearanceSubpage: Identifiable {
  case borders, spring
  var id: Self { self }
}

@MainActor
struct AppearanceSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest
  @State private var subpage: AppearanceSubpage?

  var body: some View {
    let borders = model.config.decorations.borders
    let animation = model.config.animation
    Form {
      Section { SettingsBorderPreview(config: model.config) }
      Section("Focused window", symbol: "square.dashed.inset.filled", color: .purple) {
        settingsToggle(model, title: "Border", table: "decorations.borders", key: "enabled", value: borders.enabled)
          .settingsSearchTarget(.focusedBorder)
        if borders.enabled || request.reveals(.borderWidth, .focusedBorderColor, .borderPlacement) {
          ColorPicker("Color", selection: model.borderColorBinding("color"), supportsOpacity: true)
            .settingsSearchTarget(.focusedBorderColor)
          SettingsNumberRow(
            title: "Width", value: borders.width, range: 0...64, step: 1, unit: "px",
            onChange: { model.set(table: "decorations.borders", key: "width", value: String($0)) }
          )
          .settingsSearchTarget(.borderWidth)
          Picker("Position", selection: stringBinding(
            model, table: "decorations.borders", key: "placement", value: borders.placement
          )) {
            Text("Inside").tag("inside")
            Text("Outside").tag("outside")
          }
          .pickerStyle(.segmented)
          .settingsSearchTarget(.borderPlacement)
          Button { subpage = .borders } label: {
            SettingsLabel("More border options", verbatim: [
              model.separatesFloatingBorderColor ? String(localized: "Own color for floating windows")
                : String(localized: "Same color for floating windows"),
              borders.captureEnabled ? String(localized: "shown in screenshots") : String(localized: "left out of screenshots"),
            ].joined(separator: ", "))
          }
          .buttonStyle(.settingsNavigation)
        }
      }
      Section("Other windows", symbol: "circle.lefthalf.filled", color: .gray) {
        SettingsPercentRow(title: "Dim", value: borders.inactiveDim * 100, range: 0...90) {
          model.set(table: "decorations.borders", key: "inactive_dim", value: String($0 / 100))
        }
        .settingsSearchTarget(.unfocusedDim)
        settingsToggle(model, title: "Border", table: "decorations.borders", key: "inactive_enabled", value: borders.inactiveEnabled)
          .settingsSearchTarget(.unfocusedBorders)
        if borders.inactiveEnabled || request.reveals(.unfocusedBorderColor) {
          ColorPicker("Color", selection: model.borderColorBinding("inactive_color"), supportsOpacity: true)
            .settingsSearchTarget(.unfocusedBorderColor)
        }
      }
      Section("Motion", symbol: "wand.and.stars", color: .pink) {
        settingsToggle(model, title: SettingsOption.animations.title, table: "animation", key: "enabled", value: animation.enabled)
          .settingsSearchTarget(.animations)
        if animation.enabled {
          Button { subpage = .spring } label: {
            SettingsLabel("Fine-tune the spring", "Stiffness \(animation.stiffness.formatted()), damping \(animation.dampingRatio.formatted())")
          }
          .buttonStyle(.settingsNavigation)
        }
      }
    }
    .formStyle(.settingsCards)
    .animation(.smooth(duration: 0.3), value: borders.enabled)
    .animation(.smooth(duration: 0.3), value: borders.inactiveEnabled)
    .animation(.smooth(duration: 0.3), value: animation.enabled)
    .modifier(SettingsRevealModifier(request: request, prepare: prepareReveal))
    .settingsSubpage(item: $subpage, title: { $0 == .borders ? Text("More border options") : Text("Fine-tune the spring") }) {
      switch $0 {
      case .borders: BorderOptions(model: model)
      case .spring: SpringOptions(model: model)
      }
    }
  }

  private func prepareReveal() {
    guard request.destination.anchor != nil else { return }
    subpage = request.reveals(.floatingBorderColor, .captureBorders) ? .borders
      : request.reveals(.animationStiffness, .animationDamping) ? .spring : nil
  }
}

@MainActor
private struct BorderOptions: View {
  let model: DefiSettingsModel

  var body: some View {
    let floating = model.separatesFloatingBorderColor
    Form {
      Section("Floating windows", symbol: "macwindow.on.rectangle", color: .purple) {
        Toggle("Use another color", isOn: Binding(
          get: { floating },
          set: { separate in
            if separate {
              model.setBorderColor(
                "floating_color", hex: model.pendingBorderColors["color"] ?? model.config.decorations.borders.color)
            } else {
              model.resetBorderColor("floating_color")
            }
          }
        ))
        if floating {
          ColorPicker("Color", selection: model.borderColorBinding("floating_color"), supportsOpacity: true)
        }
      }
      Section("Screenshots", symbol: "camera.viewfinder", color: .gray) {
        settingsToggle(model, title: "Include borders", table: "decorations.borders",
          key: "capture_enabled", value: model.config.decorations.borders.captureEnabled)
      }
    }
    .formStyle(.settingsCards)
    .animation(.smooth(duration: 0.3), value: floating)
  }
}

@MainActor
private struct SpringOptions: View {
  let model: DefiSettingsModel

  var body: some View {
    Form {
      Section {
        SettingsNumberRow(
          title: SettingsOption.animationStiffness.title, value: model.config.animation.stiffness,
          range: 100...2_000, step: 50, unit: "",
          info: "Spring stiffness of every motion. Higher is faster.",
          onChange: { model.set(table: "animation", key: "stiffness", value: String($0)) }
        )
        SettingsNumberRow(
          title: SettingsOption.animationDamping.title, value: model.config.animation.dampingRatio,
          range: 0.5...1, step: 0.05, unit: "",
          info: "1 never overshoots. Lower values arrive sooner and overshoot slightly.",
          onChange: { model.set(table: "animation", key: "damping_ratio", value: String($0)) }
        )
      }
    }
    .formStyle(.settingsCards)
  }
}

extension DefiSettingsModel {
  fileprivate var separatesFloatingBorderColor: Bool {
    pendingBorderColors["floating_color"] != nil || config.decorations.borders.floatingColor != nil
  }

  fileprivate func borderColorBinding(_ key: String) -> Binding<Color> {
    let borders = config.decorations.borders
    let configured = switch key {
    case "color": borders.color
    case "floating_color": borders.floatingColor ?? borders.color
    default: borders.inactiveColor
    }
    return Binding(
      get: { settingsColor(self.pendingBorderColors[key] ?? configured) },
      set: { self.setBorderColor(key, hex: settingsHexColor($0)) }
    )
  }
}
