import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

private enum PointerSubpage: Identifiable {
  case fineTune, buttons
  /// The editor of one mouse button, or of a new one.
  case binding(String?)

  var id: String {
    switch self {
    case .fineTune: "fine-tune"
    case .buttons: "buttons"
    case .binding(let accelerator): "binding \(accelerator ?? "")"
    }
  }

  var parent: PointerSubpage? {
    if case .binding = self { .buttons } else { nil }
  }

  var title: Text {
    switch self {
    case .fineTune: Text("Swipe and wheel options")
    case .buttons: Text("Mouse Buttons")
    case .binding: Text("Mouse Button Binding")
    }
  }
}

@MainActor
struct PointerSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest
  @State private var subpage: PointerSubpage?

  var body: some View {
    let input = model.config.input
    Form {
      Section { SettingsPointerDemoView(input: input) }
      Section {
        ScrollGestureSettings(model: model, request: request)
        Toggle(isOn: boolBinding(model, table: "input", key: "haptics", value: input.haptics)) {
          SettingsLabel(SettingsOption.haptics.title,
            "Taps a Force Touch trackpad as a swipe or a dragged window reaches another column or workspace, or a resized window its width limit.")
        }
        .settingsSearchTarget(.haptics)
        Button { subpage = .fineTune } label: {
          SettingsLabel("Swipe and wheel options", input.scrollGestureSnap
            ? "Speed \(percent(input.scrollGestureSpeed)), stops on a column"
            : "Speed \(percent(input.scrollGestureSpeed)), stops where you let go")
        }
        .buttonStyle(.settingsNavigation)
        .disabled(!input.scrollGestures)
      } header: {
        SettingsSectionTitle("Swipes and wheel", symbol: "hand.draw", color: .teal)
      } footer: {
        Button("The swipe that opens the Overview is on the Overview page.") {
          DefiSettingsRuntimeStatus.shared.requestedSettings = .option(.overviewGesture)
        }
        .buttonStyle(.link)
      }
      Section {
        Toggle(isOn: boolBinding(model, table: "input", key: "focus_follows_mouse", value: input.focusFollowsMouse)) {
          SettingsLabel(SettingsOption.focusFollowsPointer.title, "Moving the pointer onto a window focuses it, without a click.")
        }
        .settingsSearchTarget(.focusFollowsPointer)
        if input.focusFollowsMouse || request.reveals(.pointerFocusDelay, .pointerFocusScroll) {
          SettingsNumberRow(
            title: SettingsOption.pointerFocusDelay.title, value: Double(input.focusFollowsMouseDelayMS),
            range: 0...1_000, step: 10, unit: "ms",
            info: "How long the pointer must rest on a window before it takes focus. 0 ms focuses at once.",
            onChange: { model.set(table: "input", key: "focus_follows_mouse_delay_ms", value: wholeNumber($0)) }
          )
          .settingsSearchTarget(.pointerFocusDelay)
          SettingsNumberRow(
            title: SettingsOption.pointerFocusScroll.title, value: (input.focusFollowsMouseMaxScrollAmount ?? 0) * 100,
            range: 0...100, step: 1, unit: "%",
            info: "How far the strip may scroll to focus a window under the pointer, as a share of the screen width. 0 % focuses only windows already fully in view.",
            onChange: { model.set(table: "input", key: "focus_follows_mouse_max_scroll_amount", value: String($0 / 100)) }
          )
          .settingsSearchTarget(.pointerFocusScroll)
        }
        Toggle(isOn: boolBinding(model, table: "input", key: "mouse_follows_focus", value: input.mouseFollowsFocus)) {
          SettingsLabel(SettingsOption.pointerFollowsFocus.title,
            "Moves the pointer to the center of a window you focus with the keyboard, unless it is already inside.")
        }
        .settingsSearchTarget(.pointerFollowsFocus)
        Toggle(isOn: boolBinding(model, table: "input", key: "mod_drag_moves_windows", value: input.modDragMovesWindows)) {
          SettingsLabel(SettingsOption.modDragMovesWindows.title,
            "Apps then no longer get clicks made with exactly that modifier. If it is only Option or only Command, turn this off to keep their Option-click or Command-click.")
        }
        .settingsSearchTarget(.modDragMovesWindows)
        WindowTilingConflict()
        Button { subpage = .buttons } label: { SettingsLabel("Buttons", verbatim: buttonsSummary) }
          .buttonStyle(.settingsNavigation)
      } header: {
        SettingsSectionTitle("Mouse", symbol: "cursorarrow", color: .blue)
      }
    }
    .formStyle(.settingsCards)
    .animation(.smooth(duration: 0.3), value: input.focusFollowsMouse)
    .animation(.smooth(duration: 0.3), value: input.scrollGestures)
    .modifier(SettingsRevealModifier(request: request, prepare: prepareReveal))
    .settingsSubpage(item: $subpage, parent: \.parent, title: \.title) {
      switch $0 {
      case .fineTune: SwipeOptions(model: model)
      case .buttons: MouseButtonsList(model: model) { subpage = .binding($0) }
      case .binding(let accelerator): SettingsShortcutEditor(model: model, recordsMouse: true, mouseBinding: accelerator)
      }
    }
  }

  private var buttonsSummary: String {
    let bindings = model.config.mouseBindings
    guard !bindings.isEmpty else { return String(localized: "Give the middle and side buttons a command") }
    return bindings.keys.sorted().map {
      "\(mouseButtonLabel($0, aliases: model.config.modifierAliases)): \(SettingsSearchCatalog.commandTitle(bindings[$0] ?? ""))"
    }.joined(separator: ", ")
  }

  private func prepareReveal() {
    guard request.destination.anchor != nil else { return }
    subpage = request.reveals(.scrollGestureSpeed, .scrollGestureSnap, .scrollGestureWheelNotches) ? .fineTune
      : request.reveals(.mouseButtons) ? .buttons : nil
  }
}

@MainActor
private struct SwipeOptions: View {
  let model: DefiSettingsModel

  var body: some View {
    let input = model.config.input
    let wheelMoves = input.scrollGestures && model.config.scrollGestureModifier != "none"
    Form {
      Section("Trackpad") {
        SettingsNumberRow(
          title: SettingsOption.scrollGestureSpeed.title, value: input.scrollGestureSpeed * 100,
          range: 25...400, step: 5, unit: "%",
          onChange: { model.set(table: "input", key: "scroll_gesture_speed", value: String($0 / 100)) }
        )
        Toggle(isOn: boolBinding(model, table: "input", key: "scroll_gesture_snap", value: input.scrollGestureSnap)) {
          SettingsLabel(SettingsOption.scrollGestureSnap.title, input.scrollGestureSnap
            ? "The strip lands on the nearest column."
            : "The strip stops where you let go. The column in the middle gets focus.")
        }
      }
      .disabled(!input.scrollGestures)
      Section("Mouse wheel") {
        SettingsNumberRow(
          title: SettingsOption.scrollGestureWheelNotches.title, value: Double(input.scrollGestureWheelNotches),
          range: 1...10, step: 1, unit: "",
          info: "How far to turn the mouse wheel, with the modifier held, to move one column. Raise it if columns go by too fast.",
          onChange: { model.set(table: "input", key: "scroll_gesture_wheel_notches", value: wholeNumber($0)) }
        )
        .disabled(!wheelMoves)
        if !wheelMoves {
          Text(input.scrollGestures
            ? "To use the wheel, turn on “Only while holding the modifier” in Mouse & Trackpad."
            : "To use the wheel, turn on “Swipe between columns and workspaces” in Mouse & Trackpad.")
            .settingsNote()
        }
      }
    }
    .formStyle(.settingsCards)
  }
}

@MainActor
private struct MouseButtonsList: View {
  let model: DefiSettingsModel
  let edit: (String?) -> Void

  var body: some View {
    Form {
      Section {
        ForEach(model.config.mouseBindings.keys.sorted(), id: \.self) { accelerator in
          HStack {
            Button { edit(accelerator) } label: {
              LabeledContent {
                Text(SettingsSearchCatalog.commandTitle(model.config.mouseBindings[accelerator] ?? ""))
              } label: {
                keyLabelText(mouseButtonLabel(accelerator, aliases: model.config.modifierAliases),
                  size: NSFont.systemFontSize, weight: .regular)
              }
            }
            .buttonStyle(.plain)
            Button { model.removeMouseBinding(accelerator) } label: {
              Image(systemName: "minus.circle").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove mouse binding for \(accelerator)")
          }
        }
        Button { edit(nil) } label: { SettingsAddLabel(title: SettingsOption.mouseButtons.title) }
          .buttonStyle(.settingsNavigation)
      } footer: {
        Text("Assign commands to mouse buttons, with optional modifiers. Unassigned buttons keep their normal behavior.")
      }
    }
    .formStyle(.settingsCards)
  }
}

/// Which fingers swipe the strip, whether the modifier must be held, and what macOS
/// already does with those swipes.
@MainActor
struct ScrollGestureSettings: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest

  var body: some View {
    let input = model.config.input
    let fingers = input.scrollGestureFingers
    let modifier = model.config.scrollGestureModifier
    let system = systemTrackpadSwipes(fingers: fingers)
    Toggle(isOn: boolBinding(model, table: "input", key: "scroll_gestures", value: input.scrollGestures)) {
      SettingsLabel(SettingsOption.scrollGestures.title, verbatim: caption(fingers: fingers, modifier: modifier, system: system))
    }
      .settingsSearchTarget(.scrollGestures)
    if input.scrollGestures || request.reveals(.scrollGestureFingers, .scrollGestureModifier) {
      Picker(SettingsOption.scrollGestureFingers.title, selection: Binding(
        get: { fingers }, set: model.setScrollGestureFingers
      )) {
        ForEach(2...4, id: \.self) { Text(verbatim: "\($0)").tag($0) }
      }
      .pickerStyle(.segmented)
      .settingsSearchTarget(.scrollGestureFingers)
      if let conflict = conflict(fingers: fingers, system: system) {
        SettingsWarning(text: conflict) { MoreGesturesButton() }
      }
      Toggle(isOn: Binding(
        get: { modifier != "none" },
        set: { held in
          if held {
            model.reset(table: "input", key: "scroll_gesture_modifier")
          } else {
            model.set(table: "input", key: "scroll_gesture_modifier", value: tomlString("none"))
          }
        }
      )) {
        SettingsLabel(SettingsOption.scrollGestureModifier.title, "Required with two fingers. The mouse wheel then moves the strip too.")
      }
        .settingsSearchTarget(.scrollGestureModifier)
        .disabled(!input.scrollGestures || fingers == 2)
    }
  }

  private func caption(fingers: Int, modifier: String, system: (horizontal: Bool, vertical: Bool)) -> String {
    let count = fingers == 2 ? String(localized: "Two fingers")
      : fingers == 3 ? String(localized: "Three fingers") : String(localized: "Four fingers")
    let keys = modifierSymbols(Set(modifier.split(separator: "+").map(String.init)))
    let hand = modifier == "none" ? count : String(localized: "\(count) with \(keys.isEmpty ? modifier : keys) held")
    // Only the directions macOS leaves to Defi.
    let axes = [system.horizontal ? nil : String(localized: "left or right for columns"),
      system.vertical || model.config.input.sharesSwipeFingers ? nil : String(localized: "up or down for workspaces")].compactMap { $0 }
    guard !axes.isEmpty else { return String(localized: "macOS keeps these swipes for itself.") }
    return String(localized: "\(hand): \(axes.joined(separator: ", ")).")
  }

  private func conflict(fingers: Int, system: (horizontal: Bool, vertical: Bool)) -> String? {
    let three = fingers == 3
    let swipes: String
    switch (system.horizontal, system.vertical && !model.config.input.sharesSwipeFingers) {
    case (true, true):
      swipes = three ? String(localized: "macOS already uses three-finger swipes.")
        : String(localized: "macOS already uses four-finger swipes.")
    case (false, true):
      swipes = three ? String(localized: "macOS already uses three-finger swipes up or down.")
        : String(localized: "macOS already uses four-finger swipes up or down.")
    case (true, false):
      swipes = three ? String(localized: "macOS already uses three-finger swipes left or right.")
        : String(localized: "macOS already uses four-finger swipes left or right.")
    case (false, false): return nil
    }
    return "\(swipes) \(String(localized: "Change them in More Gestures to use them here."))"
  }
}

/// macOS tiling takes a window released where a title-bar drag drops it at an edge.
struct WindowTilingConflict: View {
  @State private var tiling = systemWindowTilingByEdgeDrag()

  var body: some View {
    Group {
      if let message {
        SettingsWarning(text: message) {
          Button("Desktop & Dock…") { openDesktopAndDockSettings() }
        }
      }
    }
    // Picks up a change made in System Settings on the way back.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      tiling = systemWindowTilingByEdgeDrag()
    }
  }

  private var message: String? {
    switch (tiling.sides, tiling.top) {
    case (true, true):
      String(localized: "macOS also tiles a window you drag to a screen edge or the menu bar, then Defi puts it back. Turn off its tiling in Desktop & Dock to drag there smoothly.")
    case (true, false):
      String(localized: "macOS also tiles a window you drag to a screen's side edge, then Defi puts it back. Turn off its tiling in Desktop & Dock to drag there smoothly.")
    case (false, true):
      String(localized: "macOS also tiles a window you drag to the menu bar, then Defi puts it back. Turn off its tiling in Desktop & Dock to drag there smoothly.")
    case (false, false): nil
    }
  }
}

/// Opens the More Gestures tab of the Trackpad settings, where macOS assigns swipes.
struct MoreGesturesButton: View {
  var body: some View {
    Button("More Gestures…") {
      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension?MoreGestures")!)
    }
  }
}
