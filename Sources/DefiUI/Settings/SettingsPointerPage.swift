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
  @State private var bindingSheet: PointerBindingSheet?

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
        ForEach(model.config.mouseBindings.keys.sorted(), id: \.self) { bindingRow($0, trigger: .mouse) }
        Button { bindingSheet = PointerBindingSheet(trigger: .mouse) } label: {
          SettingsAddLabel(title: SettingsOption.mouseButtons.title)
        }
        .buttonStyle(.settingsNavigation)
        .settingsSearchTarget(.mouseButtons)
        Text("Assign commands to mouse buttons, with optional modifiers. Unassigned buttons keep their normal behavior.")
          .settingsNote()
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
      Section("Swipe Commands", symbol: "hand.point.up.left", color: .purple) {
        ForEach(model.config.swipeBindings.keys.sorted(), id: \.self) { bindingRow($0, trigger: .swipe) }
        Button { bindingSheet = PointerBindingSheet(trigger: .swipe) } label: {
          SettingsAddLabel(title: SettingsOption.swipeCommands.title)
        }
        .buttonStyle(.settingsNavigation)
        .settingsSearchTarget(.swipeCommands)
        Text("Assign commands to swipes with three or four fingers. They come before the strip's and the Overview's own swipes.")
          .settingsNote()
        SwipeCommandConflict(bindings: model.config.swipeBindings.keys.sorted(), aliases: model.config.modifierAliases)
      }
    }
    .formStyle(.settingsCards)
    .animation(.smooth(duration: 0.3), value: input.focusFollowsMouse)
    .animation(.smooth(duration: 0.3), value: input.scrollGestures)
    .modifier(SettingsRevealModifier(request: request))
    .settingsSubpage(item: $bindingSheet, title: { sheet in
      sheet.trigger == .swipe ? Text("Swipe Command") : Text("Mouse Button Binding")
    }) { sheet in
      SettingsShortcutEditor(model: model, trigger: sheet.trigger, pointerBinding: sheet.accelerator)
    }
  }

  private func bindingRow(_ accelerator: String, trigger: ShortcutTrigger) -> some View {
    let aliases = model.config.modifierAliases
    let label = trigger == .swipe ? swipeLabel(accelerator, aliases: aliases) : mouseButtonLabel(accelerator, aliases: aliases)
    return HStack {
      Button {
        bindingSheet = PointerBindingSheet(trigger: trigger, accelerator: accelerator)
      } label: {
        LabeledContent {
          Text(SettingsSearchCatalog.commandTitle(model.config.keys[accelerator] ?? ""))
        } label: {
          keyLabelText(label, size: NSFont.systemFontSize, weight: .regular)
        }
      }
      .buttonStyle(.plain)
      Button { model.removePointerBinding(accelerator) } label: {
        Image(systemName: "minus.circle").foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Remove binding for \(label)")
    }
  }
}

private struct PointerBindingSheet: Identifiable {
  let id = UUID()
  let trigger: ShortcutTrigger
  var accelerator: String?
}

/// Bound swipes macOS keeps for itself, which Defi then leaves alone.
struct SwipeCommandConflict: View {
  let bindings: [String]
  let aliases: [String: String]

  var body: some View {
    let taken = bindings.filter { accelerator in
      guard let normalized = normalizedPointerAccelerator(accelerator, aliases: aliases),
        let swipe = TrackpadSwipe(name: acceleratorKey(normalized)) else { return false }
      let system = systemTrackpadSwipes(fingers: swipe.fingers)
      return swipe.isVertical ? system.vertical : system.horizontal
    }
    if !taken.isEmpty {
      let labels = taken.map { swipeLabel($0, aliases: aliases) }.joined(separator: ", ")
      HStack(alignment: .firstTextBaseline) {
        Label("macOS already uses \(labels). Change it in More Gestures to use it here.", systemImage: "exclamationmark.triangle")
          .font(.caption)
        Spacer()
        MoreGesturesButton()
      }
    }
  }
}

/// Picks a swipe and its modifiers. The accelerator always names a complete swipe.
struct SettingsSwipePicker: View {
  @Binding var accelerator: String
  let aliases: [String: String]

  private var swipe: TrackpadSwipe {
    normalizedPointerAccelerator(accelerator, aliases: aliases).flatMap { TrackpadSwipe(name: acceleratorKey($0)) }
      ?? TrackpadSwipe(fingers: 3, direction: .left)
  }
  /// As written, so `mod` stays `mod`.
  private var modifiers: String { accelerator.split(separator: "-").dropLast().joined(separator: "-") }

  var body: some View {
    Picker("Fingers", selection: Binding(get: { swipe.fingers }, set: { set(TrackpadSwipe(fingers: $0, direction: swipe.direction)) })) {
      Text("Three").tag(3)
      Text("Four").tag(4)
    }
    Picker("Direction", selection: Binding(get: { swipe.direction }, set: { set(TrackpadSwipe(fingers: swipe.fingers, direction: $0)) })) {
      Text("Left").tag(Direction.left)
      Text("Right").tag(Direction.right)
      Text("Up").tag(Direction.up)
      Text("Down").tag(Direction.down)
    }
    Picker("Modifier", selection: Binding(get: { modifiers }, set: { set(swipe, modifiers: $0) })) {
      Text("None").tag("")
      Text(verbatim: symbols("mod")).tag("mod")
      if !["", "mod"].contains(modifiers) { Text(verbatim: symbols(modifiers)).tag(modifiers) }
    }
    Text("The direction is the one your fingers move in.")
      .settingsNote()
  }

  private func symbols(_ modifiers: String) -> String {
    modifierSymbols(Set(normalizedAccelerator("\(modifiers)-a", aliases: aliases)?.split(separator: "-").dropLast().map(String.init) ?? []))
  }

  private func set(_ swipe: TrackpadSwipe, modifiers: String? = nil) {
    let modifiers = modifiers ?? self.modifiers
    accelerator = modifiers.isEmpty ? swipe.name : "\(modifiers)-\(swipe.name)"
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
    let overviewFingers = input.overviewGesture ? input.overviewGestureFingers : nil
    let activationBlocked = !input.scrollGestures && fingers == overviewFingers
    Group {
      Toggle(SettingsOption.scrollGestures.title, isOn: Binding(
        get: { input.scrollGestures },
        set: { model.setScrollGesturesEnabled($0) }
      ))
        .settingsSearchTarget(.scrollGestures)
        .disabled(activationBlocked)
      if activationBlocked {
        Text("The Overview uses this gesture. Choose a different number of fingers to enable scrolling.")
          .settingsNote()
      }
      if input.scrollGestures || activationBlocked || request.reveals(.scrollGestureFingers, .scrollGestureModifier) {
        details(input: input, fingers: fingers, modifier: modifier, system: system, overviewFingers: overviewFingers)
      }
    }
  }

  @ViewBuilder private func details(
    input: InputConfig, fingers: Int, modifier: String, system: (horizontal: Bool, vertical: Bool), overviewFingers: Int?
  ) -> some View {
      GestureFingersMenu(
        title: SettingsOption.scrollGestureFingers.title,
        choices: [(2, "Two"), (3, "Three"), (4, "Four")],
        selection: fingers, reservedFingers: overviewFingers, reservation: "used by the Overview",
        select: model.setScrollGestureFingers
      )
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

  private func caption(fingers: Int, modifier: String, system: (horizontal: Bool, vertical: Bool)) -> String {
    let count = fingers == 2 ? String(localized: "Two fingers")
      : fingers == 3 ? String(localized: "Three fingers") : String(localized: "Four fingers")
    let hand = modifier == "none" ? count : String(localized: "\(count) with \(modifier) held")
    // Only the directions macOS leaves to Defi.
    let axes = [system.horizontal ? nil : String(localized: "left or right for columns"),
      system.vertical ? nil : String(localized: "up or down for workspaces")].compactMap { $0 }
    let wheel = modifier == "none" ? "" : String(localized: "The mouse wheel works too.")
    guard !axes.isEmpty else { return wheel }
    let directions = String(localized: "\(hand): \(axes.joined(separator: ", ")).")
    return wheel.isEmpty ? directions : "\(directions) \(wheel)"
  }

  private func conflict(fingers: Int, system: (horizontal: Bool, vertical: Bool)) -> String? {
    let three = fingers == 3
    let swipes: String
    switch (system.horizontal, system.vertical) {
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
    let scrollFingers = input.scrollGestures ? input.scrollGestureFingers : nil
    GestureFingersMenu(
      title: SettingsOption.overviewGesture.title,
      choices: [(0, "Off"), (3, "Three fingers"), (4, "Four fingers")],
      selection: input.overviewGesture ? input.overviewGestureFingers : 0,
      reservedFingers: scrollFingers, reservation: "used by scrolling",
      select: { model.setOverviewGestureFingers($0 == 0 ? nil : $0) }
    )
      .settingsSearchTarget(.overviewGesture)
    if input.overviewGesture, input.overviewSwipesMoveStrip || systemTrackpadSwipes(fingers: input.overviewGestureFingers).vertical {
      caption(input)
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

  @ViewBuilder
  private func caption(_ input: InputConfig) -> some View {
    let three = input.overviewGestureFingers == 3
    if input.overviewSwipesMoveStrip {
      Label(three ? "Three-finger swipes move the strip. Choose another number of fingers for one of them."
        : "Four-finger swipes move the strip. Choose another number of fingers for one of them.",
        systemImage: "exclamationmark.triangle")
        .font(.caption)
    } else if systemTrackpadSwipes(fingers: input.overviewGestureFingers).vertical {
      HStack(alignment: .firstTextBaseline) {
        Label(three ? "macOS already uses three-finger swipes up and down. Set Mission Control's gesture to Off or another number of fingers in More Gestures; Mission Control stays on its key."
          : "macOS already uses four-finger swipes up and down. Set Mission Control's gesture to Off or another number of fingers in More Gestures; Mission Control stays on its key.",
          systemImage: "exclamationmark.triangle")
          .font(.caption)
        Spacer()
        MoreGesturesButton()
      }
    }
  }
}

struct GestureFingersMenu: View {
  let title: LocalizedStringResource
  let choices: [(fingers: Int, title: LocalizedStringResource)]
  let selection: Int
  let reservedFingers: Int?
  let reservation: LocalizedStringResource
  let select: (Int) -> Void

  var body: some View {
    let selectedTitle = choices.first { $0.fingers == selection }.map { String(localized: $0.title) } ?? ""
    LabeledContent {
      // A macOS menu-style Picker ignores disabled modifiers on individual choices.
      Menu {
        ForEach(choices, id: \.fingers) { choice in
          let name = String(localized: choice.title)
          let label = choice.fingers == reservedFingers ? "\(name) · \(String(localized: reservation))" : name
          Button {
            select(choice.fingers)
          } label: {
            if choice.fingers == selection {
              Label(label, systemImage: "checkmark")
            } else {
              Text(label)
            }
          }
          .disabled(choice.fingers == reservedFingers)
        }
      } label: {
        Text(selectedTitle)
      }
      .accessibilityLabel(Text(title))
      .accessibilityValue(selectedTitle)
    } label: {
      Text(title)
    }
  }
}
