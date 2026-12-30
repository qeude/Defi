import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

@MainActor
struct PointerSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest
  @State private var gestureDemo = SettingsPointerDemo.swipe
  @State private var mouseBindingSheet: MouseBindingSheet?

  var body: some View {
    let input = model.config.input
    Form {
      Section("Pointer", symbol: "cursorarrow", color: .blue) {
        Toggle(isOn: boolBinding(model, table: "input", key: "focus_follows_mouse", value: input.focusFollowsMouse)) {
          SettingsInfoLabel(SettingsOption.focusFollowsPointer.title,
            "Moving the pointer onto a window focuses it, without a click.")
        }
          .settingsSearchTarget(.focusFollowsPointer)
        if input.focusFollowsMouse || request.reveals(.pointerFocusDelay, .pointerFocusScroll) {
          SettingsNumberRow(
            title: SettingsOption.pointerFocusDelay.title,
            value: Double(input.focusFollowsMouseDelayMS),
            range: 0...1_000, step: 10, unit: "ms",
            info: "How long the pointer must rest on a window before it takes focus. 0 ms focuses at once.",
            onChange: { model.set(table: "input", key: "focus_follows_mouse_delay_ms", value: wholeNumber($0)) }
          )
            .settingsSearchTarget(.pointerFocusDelay)
          SettingsNumberRow(
            title: SettingsOption.pointerFocusScroll.title,
            value: (input.focusFollowsMouseMaxScrollAmount ?? 0) * 100,
            range: 0...100, step: 1, unit: "%",
            info: "How far the strip may scroll to focus a window under the pointer, as a share of the screen width. 0 % focuses only windows already fully in view.",
            onChange: { model.set(table: "input", key: "focus_follows_mouse_max_scroll_amount", value: String($0 / 100)) }
          )
            .settingsSearchTarget(.pointerFocusScroll)
        }
        Toggle(isOn: boolBinding(model, table: "input", key: "mouse_follows_focus", value: input.mouseFollowsFocus)) {
          SettingsInfoLabel(SettingsOption.pointerFollowsFocus.title,
            "Moves the pointer to the center of a window you focus with the keyboard, unless it is already inside.")
        }
          .settingsSearchTarget(.pointerFollowsFocus)
        Toggle(isOn: boolBinding(model, table: "input", key: "mod_drag_moves_windows", value: input.modDragMovesWindows)) {
          SettingsInfoLabel(SettingsOption.modDragMovesWindows.title,
            "Hold your shortcut modifier and drag anywhere in a window. Apps then no longer get clicks made with exactly that modifier: if it is only Option or only Command, turn this off to keep their Option-click or Command-click.")
        }
          .settingsSearchTarget(.modDragMovesWindows)
      }
      Section("Mouse Buttons", symbol: "computermouse", color: .indigo) {
        ForEach(model.config.mouseBindings.keys.sorted(), id: \.self) { accelerator in
          HStack {
            Button {
              mouseBindingSheet = MouseBindingSheet(accelerator: accelerator)
            } label: {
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
        Button { mouseBindingSheet = MouseBindingSheet() } label: {
          SettingsAddLabel(title: SettingsOption.mouseButtons.title)
        }
        .buttonStyle(.settingsNavigation)
        .settingsSearchTarget(.mouseButtons)
        Text("Assign commands to mouse buttons, with optional modifiers. Unassigned buttons keep their normal behavior.")
          .settingsNote()
      }
      Section("Mouse Wheel", symbol: "arrow.up.and.down", color: .orange) {
        let wheelMoves = input.scrollGestures && model.config.scrollGestureModifier != "none"
        Toggle(isOn: boolBinding(model, table: "input", key: "scroll_gesture_wheel_smooth", value: input.scrollGestureWheelSmooth)) {
          SettingsInfoLabel(SettingsOption.scrollGestureWheelSmooth.title,
            "The strip follows the wheel while you hold the modifier, and settles when you release it. Needs Screen Recording and animations; without them, the wheel moves by columns.")
        }
          .settingsSearchTarget(.scrollGestureWheelSmooth)
          .disabled(!wheelMoves)
        if input.scrollGestureWheelSmooth || request.reveals(.scrollGestureWheelSpeed) {
          SettingsNumberRow(
            title: SettingsOption.scrollGestureWheelSpeed.title,
            value: input.scrollGestureWheelSpeed * 100,
            range: 25...400, step: 5, unit: "%",
            onChange: { model.set(table: "input", key: "scroll_gesture_wheel_speed", value: String($0 / 100)) }
          )
            .settingsSearchTarget(.scrollGestureWheelSpeed)
            .disabled(!wheelMoves)
        }
        if !input.scrollGestureWheelSmooth || request.reveals(.scrollGestureWheelNotches) {
          SettingsNumberRow(
            title: SettingsOption.scrollGestureWheelNotches.title,
            value: Double(input.scrollGestureWheelNotches),
            range: 1...10, step: 1, unit: "",
            info: "How far to turn the mouse wheel, with the modifier held, to move one column. Raise it if columns go by too fast.",
            onChange: { model.set(table: "input", key: "scroll_gesture_wheel_notches", value: wholeNumber($0)) }
          )
            .settingsSearchTarget(.scrollGestureWheelNotches)
            .disabled(!wheelMoves)
        }
        if !wheelMoves {
          Text(input.scrollGestures
            ? "To use the wheel, turn on “Only while holding the modifier” under Trackpad."
            : "To use the wheel, turn on “Move the strip with swipes” under Trackpad.")
            .settingsNote()
        }
      }
      Section("Trackpad", symbol: "hand.draw", color: .teal) {
        SettingsPointerDemoView(demo: gestureDemo, input: input)
        ScrollGestureSettings(model: model, request: request)
          .onHover { if $0 { gestureDemo = .swipe } }
        if input.scrollGestures || request.reveals(.scrollGestureSpeed, .scrollGestureSnap) {
          SettingsNumberRow(
            title: SettingsOption.scrollGestureSpeed.title,
            value: input.scrollGestureSpeed * 100,
            range: 25...400, step: 5, unit: "%",
            onChange: { model.set(table: "input", key: "scroll_gesture_speed", value: String($0 / 100)) }
          )
            .settingsSearchTarget(.scrollGestureSpeed)
            .onHover { if $0 { gestureDemo = .swipe } }
          Toggle(isOn: boolBinding(model, table: "input", key: "scroll_gesture_snap", value: input.scrollGestureSnap)) {
            SettingsInfoLabel(SettingsOption.scrollGestureSnap.title, input.scrollGestureSnap
              ? "The strip lands on the nearest column."
              : "The strip stops where you let go. The column in the middle gets focus.")
          }
            .settingsSearchTarget(.scrollGestureSnap)
            .onHover { if $0 { gestureDemo = .swipe } }
        }
        Toggle(isOn: boolBinding(model, table: "input", key: "haptics", value: input.haptics)) {
          SettingsInfoLabel(SettingsOption.haptics.title,
            "Taps a Force Touch trackpad as a swipe or a dragged window reaches another column or workspace, or a resized window its width limit.")
        }
          .settingsSearchTarget(.haptics)
        OverviewGestureSettings(model: model, request: request)
          .onHover { if $0 { gestureDemo = .overview } }
        WindowTilingConflict()
      }
    }
    .formStyle(.settingsCards)
    .animation(.smooth(duration: 0.3), value: input.focusFollowsMouse)
    .animation(.smooth(duration: 0.3), value: input.scrollGestures)
    .animation(.smooth(duration: 0.3), value: input.scrollGestureWheelSmooth)
    .modifier(SettingsRevealModifier(request: request))
    .settingsSubpage(item: $mouseBindingSheet, title: { _ in Text("Mouse Button Binding") }) { sheet in
      SettingsShortcutEditor(model: model, recordsMouse: true, mouseBinding: sheet.accelerator)
    }
  }
}

private struct MouseBindingSheet: Identifiable {
  let id = UUID()
  var accelerator: String?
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
    Toggle(SettingsOption.scrollGestures.title,
      isOn: boolBinding(model, table: "input", key: "scroll_gestures", value: input.scrollGestures))
      .settingsSearchTarget(.scrollGestures)
    if input.scrollGestures || request.reveals(.scrollGestureFingers, .scrollGestureModifier) {
      Picker(SettingsOption.scrollGestureFingers.title, selection: Binding(
        get: { fingers }, set: model.setScrollGestureFingers
      )) {
        Text("Two").tag(2)
        Text("Three").tag(3)
        Text("Four").tag(4)
      }
      .settingsSearchTarget(.scrollGestureFingers)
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
        SettingsInfoLabel(SettingsOption.scrollGestureModifier.title, verbatim: caption(fingers: fingers, modifier: modifier, system: system))
      }
        .settingsSearchTarget(.scrollGestureModifier)
        .disabled(!input.scrollGestures || fingers == 2)
      if let conflict = conflict(fingers: fingers, system: system) {
        HStack(alignment: .firstTextBaseline) {
          Label(conflict, systemImage: "exclamationmark.triangle")
            .font(.caption)
          Spacer()
          MoreGesturesButton()
        }
      }
    }
  }

  private func caption(fingers: Int, modifier: String, system: (horizontal: Bool, vertical: Bool)) -> String {
    let count = fingers == 2 ? String(localized: "Two fingers")
      : fingers == 3 ? String(localized: "Three fingers") : String(localized: "Four fingers")
    let hand = modifier == "none" ? count : String(localized: "\(count) with \(modifier) held")
    // Only the directions macOS leaves to Defi.
    let axes = [system.horizontal ? nil : String(localized: "left or right for columns"),
      system.vertical || model.config.input.sharesSwipeFingers ? nil : String(localized: "up or down for workspaces")].compactMap { $0 }
    let wheel = modifier == "none" ? "" : String(localized: "The mouse wheel works too.")
    guard !axes.isEmpty else { return wheel }
    let directions = String(localized: "\(hand): \(axes.joined(separator: ", ")).")
    return wheel.isEmpty ? directions : "\(directions) \(wheel)"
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
        HStack(alignment: .firstTextBaseline) {
          Label(message, systemImage: "exclamationmark.triangle")
            .font(.caption)
          Spacer()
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

/// Which fingers swipe the Overview open, and what keeps that swipe from working.
@MainActor
struct OverviewGestureSettings: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest

  var body: some View {
    let input = model.config.input
    Picker(SettingsOption.overviewGesture.title, selection: Binding(
      get: { input.overviewGesture ? input.overviewGestureFingers : 0 },
      set: { model.setOverviewGestureFingers($0 == 0 ? nil : $0) }
    )) {
      Text("Off").tag(0)
      Text("Three fingers").tag(3)
      Text("Four fingers").tag(4)
    }
    .settingsSearchTarget(.overviewGesture)
    if input.sharesSwipeFingers {
      Text("Same fingers as the strip: left or right moves the columns, up or down opens and closes the Overview. To swipe between workspaces, choose different numbers of fingers.")
        .settingsNote()
    }
    if input.overviewGesture, systemTrackpadSwipes(fingers: input.overviewGestureFingers).vertical {
      let three = input.overviewGestureFingers == 3
      HStack(alignment: .firstTextBaseline) {
        Label(three ? "macOS already uses three-finger swipes up and down. Set Mission Control's gesture to Off or another number of fingers in More Gestures; Mission Control stays on its key."
          : "macOS already uses four-finger swipes up and down. Set Mission Control's gesture to Off or another number of fingers in More Gestures; Mission Control stays on its key.",
          systemImage: "exclamationmark.triangle")
          .font(.caption)
        Spacer()
        MoreGesturesButton()
      }
    }
    if input.overviewGesture || request.reveals(.overviewGestureFocusesHovered) {
      Toggle(isOn: Binding(
        get: { input.overviewGestureFocusesHovered },
        set: { model.set(table: "input", key: "overview_gesture_focuses_hovered", value: $0 ? "true" : "false") }
      )) {
        SettingsInfoLabel(SettingsOption.overviewGestureFocusesHovered.title,
          "Like Mission Control: point at a window in the Overview, then swipe down to focus it.")
      }
        .settingsSearchTarget(.overviewGestureFocusesHovered)
        .disabled(!input.overviewGesture)
    }
  }
}
