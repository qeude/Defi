import AppKit
import DefiConfig
import SwiftUI
import DefiMacOS

private enum OverviewSubpage: Identifiable {
  case fineTune
  var id: Self { self }
}

@MainActor
struct OverviewSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest
  @AppStorage(displayModDefaultsKey) private var displayMod = false
  @State private var subpage: OverviewSubpage?

  var body: some View {
    let overview = model.config.overview
    Form {
      Section { SettingsOverviewPreview(overview: overview) }
      Section("Open the Overview", symbol: "hand.draw", color: .teal) {
        Button { DefiSettingsRuntimeStatus.shared.requestedSettings = .shortcut("toggle-overview") } label: {
          HStack {
            Text("Shortcut")
            Spacer(minLength: 8)
            shortcut.foregroundStyle(.secondary)
          }
        }
        .buttonStyle(.settingsNavigation)
        OverviewGestureSettings(model: model, request: request)
      }
      Section("In the Overview", symbol: "square.grid.2x2", color: .pink) {
        Toggle(isOn: boolBinding(model, table: "overview", key: "window_previews", value: overview.windowPreviews)) {
          SettingsInfoLabel(SettingsOption.windowPreviews.title, "Uses Screen Recording. Off, each window is a card with its icon.")
        }
        .settingsSearchTarget(.windowPreviews)
        settingsToggle(model, title: SettingsOption.overviewSearchBar.title, table: "overview", key: "search_bar", value: overview.searchBar)
          .settingsSearchTarget(.overviewSearchBar)
        settingsToggle(model, title: SettingsOption.overviewFreeScroll.title, table: "overview", key: "free_scroll", value: overview.freeScroll)
          .settingsSearchTarget(.overviewFreeScroll)
        settingsToggle(model, title: SettingsOption.overviewPinchZoom.title, table: "overview", key: "pinch_zoom", value: overview.pinchZoom)
          .settingsSearchTarget(.overviewPinchZoom)
        Button { subpage = .fineTune } label: {
          SettingsSummaryLabel("Zoom and corners", "Zoom \(percent(overview.zoom)), corners \(overview.windowCornerRadius.formatted()) px")
        }
        .buttonStyle(.settingsNavigation)
      }
    }
    .formStyle(.settingsCards)
    .modifier(SettingsRevealModifier(request: request, prepare: prepareReveal))
    .settingsSubpage(item: $subpage, title: { _ in Text("Zoom and corners") }) { _ in
      Form {
        Section {
          SettingsPercentRow(title: SettingsOption.overviewScale.title, value: model.config.overview.zoom * 100, range: 0...75) {
            model.set(table: "overview", key: "zoom", value: String($0 / 100))
          }
          SettingsNumberRow(
            title: SettingsOption.overviewCornerRadius.title, value: model.config.overview.windowCornerRadius,
            range: 0...64, step: 1, unit: "px",
            onChange: { model.set(table: "overview", key: "window_corner_radius", value: String($0)) }
          )
        }
      }
      .formStyle(.settingsCards)
    }
  }

  private var shortcut: Text {
    let keyboard = model.keyboard
    guard let row = keyboard.shown.rows.first(where: { $0.command == "toggle-overview" && $0.isEnabled }) else {
      return Text("Not assigned")
    }
    return keyLabelText(
      shortcutKeyLabel(row.accelerator, aliases: keyboard.shown.modifierAliases, displayMod: displayMod, resolved: keyboard.resolution),
      size: NSFont.systemFontSize, weight: .medium, design: .monospaced)
  }

  private func prepareReveal() {
    guard request.destination.anchor != nil else { return }
    subpage = request.reveals(.overviewScale, .overviewCornerRadius) ? .fineTune : nil
  }
}

/// Which fingers swipe the Overview open, and what keeps that swipe from working.
@MainActor
private struct OverviewGestureSettings: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest

  var body: some View {
    let input = model.config.input
    Picker(selection: Binding(
      get: { input.overviewGesture ? input.overviewGestureFingers : 0 },
      set: { model.setOverviewGestureFingers($0 == 0 ? nil : $0) }
    )) {
      Text("Off").tag(0)
      Text("3 fingers").tag(3)
      Text("4 fingers").tag(4)
    } label: {
      if input.sharesSwipeFingers {
        SettingsInfoLabel(SettingsOption.overviewGesture.title,
          "Same fingers as the strip: left or right moves the columns, up or down opens and closes the Overview. To swipe between workspaces, choose different numbers of fingers.")
      } else {
        Text(SettingsOption.overviewGesture.title)
      }
    }
    .pickerStyle(.segmented)
    .settingsSearchTarget(.overviewGesture)
    if input.overviewGesture, systemTrackpadSwipes(fingers: input.overviewGestureFingers).vertical {
      SettingsWarning(text: input.overviewGestureFingers == 3
        ? String(localized: "macOS already uses three-finger swipes up and down. Set Mission Control's gesture to Off or another number of fingers in More Gestures; Mission Control stays on its key.")
        : String(localized: "macOS already uses four-finger swipes up and down. Set Mission Control's gesture to Off or another number of fingers in More Gestures; Mission Control stays on its key.")
      ) { MoreGesturesButton() }
    }
    if input.overviewGesture || request.reveals(.overviewGestureFocusesHovered) {
      Toggle(isOn: boolBinding(model, table: "input", key: "overview_gesture_focuses_hovered", value: input.overviewGestureFocusesHovered)) {
        SettingsInfoLabel(SettingsOption.overviewGestureFocusesHovered.title, "As in Mission Control.")
      }
      .settingsSearchTarget(.overviewGestureFocusesHovered)
      .disabled(!input.overviewGesture)
    }
  }
}

/// The Overview in miniature: the active workspace, the one above it, and what the options change.
private struct SettingsOverviewPreview: View {
  let overview: OverviewConfig

  var body: some View {
    Canvas { context, size in draw(in: &context, size: size) }
      .overlay(alignment: .top) {
        if overview.searchBar {
          Text("Type to filter")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(width: 200, height: 22)
            .background(.white.opacity(0.14), in: Capsule())
            .padding(.top, 12)
            .transition(.opacity)
        }
      }
      .animation(.smooth(duration: 0.3), value: overview.searchBar)
      .settingsStage(height: 196)
      .accessibilityElement()
      .accessibilityLabel("Preview of the Overview")
  }

  private static let rows: [[(width: Double, tint: Color)]] = [
    [(96, .green), (120, .teal), (90, .indigo)],
    [(96, .orange), (152, .blue), (110, .green), (96, .purple)],
  ]

  private func draw(in context: inout GraphicsContext, size: CGSize) {
    // The default zoom of one half draws at the size these numbers were chosen for.
    let scale = 0.6 + 0.8 * overview.zoom
    let height = 62 * scale
    let gap = 7 * scale
    let radius = min(overview.windowCornerRadius * 0.42 * scale, height / 2)
    let activeY = size.height - 14 - height
    for (row, windows) in Self.rows.enumerated() {
      let active = row == 1
      let width = windows.reduce(0) { $0 + $1.width * scale } + gap * Double(windows.count - 1)
      var x = (size.width - width) / 2
      var layer = context
      layer.opacity = active ? 1 : 0.6
      for (index, window) in windows.enumerated() {
        let rect = CGRect(x: x, y: active ? activeY : activeY - height - 12 * scale, width: window.width * scale, height: height)
        x = rect.maxX + gap
        if overview.windowPreviews {
          drawSettingsMockWindow(in: &layer, rect: rect, radius: radius, tint: window.tint, shadow: active)
        } else {
          layer.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(Color(hex: 0x2A2C34)))
          let side = height * 0.42
          let icon = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
          layer.fill(Path(roundedRect: icon, cornerRadius: side * 0.24), with: .color(window.tint.opacity(0.8)))
        }
        if active && index == 1 {
          layer.stroke(Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: radius + 1),
            with: .color(Color(hex: 0x8EC5FF)), lineWidth: 2)
        }
      }
    }
  }
}
