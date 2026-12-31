import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

private enum ShortcutsSubpage: Identifiable {
  case modifierOptions, newShortcut
  var id: Self { self }
}

@MainActor
struct ShortcutsSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest
  @AppStorage(displayModDefaultsKey) private var displayMod = false
  @State private var subpage: ShortcutsSubpage?
  @State private var search = ShortcutSearch()
  @State private var slotsCache = SettingsShortcutSlotsCache()

  var body: some View {
    let commands = SettingsShortcutActions.commands(workspaces: model.keyboard.shown.workspaceNames, rows: model.keyboard.shown.rows)
    let slots = slotsCache.slots(model: model, displayMod: displayMod)

    // Only the field and the list read the search, so a keystroke never evaluates this page.
    return ShortcutList(model: model, commands: commands, slots: slots, search: search) { subpage = .modifierOptions }
    .settingsPinnedBar { ShortcutSearchBar(search: search) { subpage = .newShortcut } }
    .modifier(SettingsRevealModifier(request: request, ready: revealReady, prepare: prepareReveal))
    .onChange(of: commands) { _, commands in
      if case .command(let command) = search.filter, !commands.contains(command) {
        search.set(.query(""))
      }
    }
    .settingsSubpage(item: $subpage, title: { $0 == .newShortcut ? Text("New Shortcut") : Text("Modifier options") }) {
      switch $0 {
      case .modifierOptions: ShortcutModifierOptions(model: model)
      case .newShortcut: SettingsShortcutEditor(model: model)
      }
    }
  }

  private var revealReady: Bool {
    // Reads the filter only for a shortcut reveal, so typing a search leaves this page alone.
    if case .shortcut(let command) = request.destination {
      return search.filter == .command(command)
        && SettingsShortcutActions.commands(workspaces: model.keyboard.shown.workspaceNames, rows: model.keyboard.shown.rows).contains(command)
    }
    return true
  }

  private func prepareReveal() {
    let commands = SettingsShortcutActions.commands(workspaces: model.keyboard.shown.workspaceNames, rows: model.keyboard.shown.rows)
    if let filter = shortcutFilter(revealing: request.destination, from: search.filter, commands: commands) {
      search.set(filter)
    }
    guard request.destination.anchor != nil else { return }
    subpage = request.reveals(.modKeySide, .modSymbol) ? .modifierOptions : nil
  }
}

/// The shortcut search a reveal leaves the Shortcuts page on; nil keeps the current one.
func shortcutFilter(
  revealing destination: SettingsDestination, from current: SettingsShortcutFilter, commands: [String]
) -> SettingsShortcutFilter? {
  if case .shortcut(let command) = destination, commands.contains(command) {
    return .command(command)
  } else if case .command = current {
    return .query("")
  } else if case .option = destination, current.isActive {
    // A typed shortcut search hides the full list that holds the option; a plain page switch keeps it.
    return .query("")
  }
  return nil
}

/// The shortcut search, apart from the page: the field writes the text and the list reads the filter.
@MainActor
@Observable
final class ShortcutSearch {
  var query = ""
  private(set) var filter = SettingsShortcutFilter.query("")
  /// The actions listed while no search is showing; nil lists them all.
  private(set) var category: CommandCategory? = .column

  func filter(_ filter: SettingsShortcutFilter) { self.filter = filter }

  func show(_ category: CommandCategory?) {
    self.category = category
    set(.query(""))
  }

  /// Shows `filter` and puts its text in the field.
  func set(_ filter: SettingsShortcutFilter) {
    self.filter(filter)
    if query != filter.text { query = filter.text }
  }
}

/// Pinned above the list, so a search is one click away however far the list scrolled. Native: a
/// SwiftUI text field dropped a frame on every keystroke.
@MainActor
struct ShortcutSearchBar: View {
  let search: ShortcutSearch
  let add: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      SettingsSearchField(text: Bindable(search).query, prompt: "Search shortcuts")
      Picker("Category", selection: Binding(get: { search.category }, set: { search.show($0) })) {
        ForEach(CommandCategory.allCases, id: \.self) { Text(shortcutSectionTitle(for: $0)).tag(Optional($0)) }
        Divider()
        Text("All actions").tag(CommandCategory?.none)
      }
      .labelsHidden()
      .fixedSize()
      Button("Add…", action: add)
        .buttonStyle(.borderedProminent)
        .help(SettingsOption.customShortcut.title)
        .id(SettingsSearchAnchor.option(.customShortcut))
    }
      // SwiftUI sets the native field's size from its environment, over one set on the field itself.
      .controlSize(.large)
      .padding(.horizontal, 20)
      .padding(.top, 14)
      .padding(.bottom, 4)
      // The filter follows the text a beat later, so a keystroke draws before the rows change.
      .task(id: search.query) {
        guard search.query != search.filter.text else { return }
        try? await Task.sleep(for: .milliseconds(30))
        guard !Task.isCancelled else { return }
        search.filter(.query(search.query))
      }
  }
}

/// The modifier, then the actions of one category; or only the actions a search finds. One card whose
/// rows sit directly in the scroll view's lazy stack: a card stack nested in it measured every row.
@MainActor
struct ShortcutList: View {
  let model: DefiSettingsModel
  let commands: [String]
  let slots: SettingsShortcutSlots
  let search: ShortcutSearch
  let openModifierOptions: () -> Void

  var body: some View {
    let filter = search.filter
    let visible = commands.filter {
      filter.isActive ? filter.includes($0) : search.category == nil || SettingsShortcutActions.category(of: $0) == search.category
    }
    ScrollView {
      if !filter.isActive {
        ShortcutModifierCard(model: model, openOptions: openModifierOptions)
      }
      LazyVStack(alignment: .leading, spacing: 0) {
        if !filter.isActive {
          let style = SettingsShortcutActions.style(search.category)
          SettingsSectionTitle(
            search.category.map { shortcutSectionTitle(for: $0) } ?? "All actions", symbol: style.symbol, color: style.color,
            info: "Click a shortcut to change it. Right-click it to choose the left or right key, to reset it, or to remove it. A lock marks a shortcut that pauses in password fields.")
            .fontWeight(.medium)
            .settingsRow()
          SettingsRowDivider()
        }
        ForEach(visible, id: \.self) { command in
          VStack(spacing: 0) {
            if command != visible.first { SettingsRowDivider() }
            SettingsShortcutActionRow(command: command, slots: slots[command], live: filter == .command(command), model: model)
              .equatable()
              .settingsRow()
          }
        }
        if filter.isActive && visible.isEmpty {
          Text("No matching actions.")
            .foregroundStyle(.secondary)
            .settingsRow()
        }
      }
      .background(SettingsCardBackground())
      .id(SettingsSearchAnchor.keyboardShortcuts)
      .padding(.horizontal, 20)
      .padding(.vertical, 10)
    }
  }
}

/// One action's shortcuts, read once for the whole page: each row filtering every binding made a long
/// page slow to scroll and to search.
struct SettingsShortcutSlots: Equatable {
  struct Slot: Equatable {
    let row: SettingsShortcutRow?
    let label: String
    var pause: PasswordFieldPause?
  }

  private let byCommand: [String: [Slot]]

  init(keyboard: SettingsKeyboardState, displayMod: Bool) {
    let aliases = keyboard.shown.modifierAliases
    let resolution = keyboard.resolution
    byCommand = Dictionary(grouping: keyboard.shown.rows, by: \.command).mapValues { rows in
      rows.map { Slot(row: $0, label: shortcutKeyLabel($0.accelerator, aliases: aliases, displayMod: displayMod,
        resolved: resolution), pause: passwordFieldPause($0.accelerator, aliases: aliases, resolved: resolution)) }
    }
  }

  subscript(command: String) -> [Slot] { byCommand[command] ?? [Slot(row: nil, label: String(localized: "Record Shortcut…"))] }
}

/// The modifier every built-in shortcut uses, above the list of them.
@MainActor
struct ShortcutModifierCard: View {
  let model: DefiSettingsModel
  let openOptions: () -> Void
  @AppStorage(displayModDefaultsKey) private var displayMod = false

  var body: some View {
    let selection = ModKeySelection(model: model)
    let sides = modifierOrder.filter { selection.contains($0.name) }
      .map { ModifierSidePicker.title(of: selection.side(of: $0.name), $0.symbol) }
    VStack(alignment: .leading, spacing: 0) {
      if let keyboardMessage = DefiSettingsRuntimeStatus.shared.keyboardMessage {
        Text(keyboardMessage).foregroundStyle(.secondary).settingsRow()
        SettingsRowDivider()
      }
      SettingsSectionTitle("Modifier key", symbol: "command", color: .gray)
        .fontWeight(.medium)
        .settingsRow()
      SettingsRowDivider()
      ModKeyRow(model: model)
        .settingsRow()
        .settingsSearchTarget(.modKey)
      SettingsRowDivider()
      settingsToggle(model, title: SettingsOption.cheatsheet.title, table: "",
        key: "show_cheatsheet_on_modifier_hold", value: model.keyboard.shown.showsCheatsheetOnModifierHold)
        .settingsRow()
        .settingsSearchTarget(.cheatsheet)
      SettingsRowDivider()
      Button(action: openOptions) {
        SettingsSummaryLabel("Modifier options",
          verbatim: (sides + (displayMod ? [String(localized: "shown as ✧")] : [])).joined(separator: " · "))
      }
      .buttonStyle(.settingsNavigation)
      .settingsRow()
    }
    .toggleStyle(SettingsRowToggleStyle())
    .background(SettingsCardBackground())
    .padding(.horizontal, 20)
    .padding(.top, 10)
  }
}

@MainActor
private struct ShortcutModifierOptions: View {
  let model: DefiSettingsModel
  @AppStorage(displayModDefaultsKey) private var displayMod = false

  var body: some View {
    Form {
      Section {
        ModKeySideRow(model: model)
        Toggle(
          String(localized: "Show mod (\(shortcutKeyLabel("mod-a", aliases: model.keyboard.shown.modifierAliases).dropLast())) as ✧"),
          isOn: $displayMod
        )
        HStack {
          Text("Default modifier")
          Spacer(minLength: 8)
          Button("Use Control–Option") { model.set(table: "", key: "mod", value: nil) }
            .disabled(model.keyboard.shown.mod == Config.defaultMod)
        }
      }
    }
    .formStyle(.settingsCards)
  }
}

/// Keeps the slots between keystrokes of a search: labels are parsed once per change of the shortcuts.
@MainActor
final class SettingsShortcutSlotsCache {
  private var key: (version: Int, displayMod: Bool)?
  private var slots: SettingsShortcutSlots?

  func slots(model: DefiSettingsModel, displayMod: Bool) -> SettingsShortcutSlots {
    let keyboard = model.keyboard
    if let key, let slots, key == (keyboard.version, displayMod) { return slots }
    let slots = SettingsShortcutSlots(keyboard: keyboard, displayMod: displayMod)
    key = (keyboard.version, displayMod)
    self.slots = slots
    return slots
  }
}

@MainActor
struct SettingsShortcutActionRow: View, Equatable {
  let command: String
  let slots: [SettingsShortcutSlots.Slot]
  let live: Bool
  let model: DefiSettingsModel

  @State private var hovered = false

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.command == rhs.command && lhs.slots == rhs.slots && lhs.live == rhs.live
  }

  private var removable: [(row: SettingsShortcutRow, label: String)] {
    slots.compactMap { slot in slot.row.flatMap { $0.isEnabled ? ($0, slot.label) : nil } }
  }

  var body: some View {
    HStack(spacing: 8) {
      Text(SettingsSearchCatalog.commandTitle(command))
        .frame(maxWidth: .infinity, alignment: .leading)
      // More than two would push the title out of the row.
      let layout = slots.count > 2
        ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
      layout {
        // Keyed by position, not by keys: a new shortcut morphs the same pill instead of replacing it.
        ForEach(Array(slots.enumerated()), id: \.offset) { _, slot in
          if let row = slot.row, !row.isEnabled {
            HStack(spacing: 8) {
              Text("Disabled").foregroundStyle(.secondary)
              Button("Reset to Default") { model.restoreShortcut(row) }
            }
          } else {
            recorder(slot)
          }
        }
      }
      // Built under the pointer only: a control in every row made the list slow to scroll.
      Group { if hovered { removeControl } }
        .frame(width: 18)
    }
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .accessibilityActions {
      ForEach(removable, id: \.row.accelerator) { shortcut in
        Button("Remove \(shortcut.label)") { model.removeShortcut(shortcut.row) }
      }
    }
  }

  @ViewBuilder private var removeControl: some View {
    let icon = Image(systemName: "minus.circle").foregroundStyle(.secondary)
    if let only = removable.first, removable.count == 1 {
      Button { model.removeShortcut(only.row) } label: { icon }
        .buttonStyle(.plain)
        .help("Remove \(only.label)")
    } else if !removable.isEmpty {
      Menu {
        ForEach(removable, id: \.row.accelerator) { shortcut in
          Button("Remove \(shortcut.label)") { model.removeShortcut(shortcut.row) }
        }
      } label: { icon }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
  }

  private func recorder(_ slot: SettingsShortcutSlots.Slot) -> some View {
    SettingsShortcutField(
      label: slot.label, command: command, live: live, unset: slot.row == nil, pause: slot.pause,
      onRecord: { model.saveShortcut(slot.row, accelerator: $0, command: command) }
    )
    .fixedSize()
    // One branch whatever the row: a new shortcut becomes restorable, and swapping views lost the morph.
    .contextMenu {
      if let row = slot.row {
        ForEach(model.modifiers(of: row), id: \.name) { modifier in
          ModifierSidePicker(modifier: modifier, side: Binding(
            get: { model.side(of: modifier.name, in: row) }, set: { model.setSide($0, of: modifier.name, in: row) }
          ))
        }
        Divider()
        if row.canRestore {
          Button("Reset to Default") { model.restoreShortcut(row) }
        }
        Button("Remove \(slot.label)") { model.removeShortcut(row) }
      }
    }
  }
}

@MainActor
struct SettingsShortcutEditor: View {
  @AppStorage(displayModDefaultsKey) private var displayMod = false
  let model: DefiSettingsModel
  var recordsMouse = false
  var mouseBinding: String? = nil
  @Environment(\.closeSettingsSubpage) private var dismiss
  @State private var accelerator = ""
  @State private var action = "focus-column"
  @State private var argument = "left"
  @State private var customCommand = "focus-column left"
  @State private var usesCustomCommand = false

  private var argumentKind: CommandArgument {
    SettingsShortcutActions.argumentKind(for: action)
  }

  private var isArgumentValid: Bool {
    SettingsShortcutActions.accepted(
      argument, for: action, workspaces: model.config.workspaces.names)
  }

  var body: some View {
    Form {
      Section("Shortcut") {
        if recordsMouse {
          SettingsMouseButtonRecorder(accelerator: $accelerator, aliases: model.config.modifierAliases)
          Text("Click Record, then press a middle or additional mouse button. Modifiers are optional. Escape cancels.")
            .settingsNote()
        } else {
          SettingsShortcutField(
            label: accelerator.isEmpty
              ? String(localized: "Record Shortcut…")
              : shortcutKeyLabel(accelerator, aliases: model.config.modifierAliases,
                displayMod: displayMod,
                resolved: model.shortcutResolution),
            command: String(localized: "New shortcut"),
            unset: accelerator.isEmpty,
            onRecord: { accelerator = $0; return true }
          )
          .frame(maxWidth: .infinity, alignment: .trailing)
          Text("Use Control, Option, or Command with a supported key.")
            .settingsNote()
          if !accelerator.isEmpty, let pause = passwordFieldPause(
            accelerator, aliases: model.config.modifierAliases, resolved: model.shortcutResolution) {
            Text(pause.explanation)
              .settingsNote()
          }
        }
      }
      Section("Action") {
        Toggle("Custom command…", isOn: $usesCustomCommand)
        if usesCustomCommand {
          SettingsTextRow(title: "Command", text: $customCommand, font: .body.monospaced())
          Text("Use any command documented in the configuration guide.")
            .settingsNote()
        } else {
          Picker("Action", selection: $action) {
            ForEach(SettingsShortcutActions.actions, id: \.self) { value in
              Text(value.replacingOccurrences(of: "-", with: " ").capitalized).tag(value)
            }
          }
          if argumentKind != .none {
            switch argumentKind {
            case .workspaceOrRelative:
              Picker("Workspace target", selection: $argument) {
                Text("Up").tag("up")
                Text("Down").tag("down")
                ForEach(model.config.workspaces.names, id: \.self) { name in Text(name).tag(name) }
              }
            case .workspaceName:
              Picker("Workspace", selection: $argument) {
                ForEach(model.config.workspaces.names, id: \.self) { name in Text(name).tag(name) }
              }
            case .keywords(let options):
              Picker("Argument", selection: $argument) {
                if !options.contains(argument) { Text(argument).tag(argument) }
                ForEach(options, id: \.self) { Text($0.capitalized).tag($0) }
              }
            case .workspacePosition:
              SettingsTextRow(title: "Position", text: $argument)
                .help("Enter a 1-based workspace position.")
            case .text, .none:
              SettingsTextRow(title: "Argument", text: $argument)
                .help("Enter the argument accepted by this action.")
            }
          }
        }
      }
    }
    .formStyle(.settingsCards)
    .safeAreaInset(edge: .bottom) {
      SettingsSubpageActions {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") {
          model.dismissMessage()
          let command = usesCustomCommand
            ? customCommand
            : argumentKind == .none ? action : "\(action) \(argument)"
          if recordsMouse {
            model.saveMouseBinding(mouseBinding, accelerator: accelerator, command: command)
          } else {
            model.saveShortcut(nil, accelerator: accelerator, command: command)
          }
          if model.message == nil { dismiss() }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(accelerator.isEmpty || (usesCustomCommand ? customCommand.isEmpty : !isArgumentValid))
      }
    }
    .onChange(of: action) { _, newAction in
      let kind = SettingsShortcutActions.argumentKind(for: newAction)
      switch kind {
      case .keywords(let options):
        if !options.contains(argument) { argument = options[0] }
      case .workspaceName:
        if !model.config.workspaces.names.contains(argument) {
          argument = model.config.workspaces.names.first ?? ""
        }
      case .workspaceOrRelative:
        if !["up", "down"].contains(argument), !model.config.workspaces.names.contains(argument) {
          argument = model.config.workspaces.names.first ?? "up"
        }
      case .workspacePosition:
        if !(Int(argument).map { $0 > 0 } ?? false) { argument = "1" }
      case .text, .none:
        break
      }
    }
    .onAppear {
      if let mouseBinding, let command = model.config.mouseBindings[mouseBinding] {
        accelerator = mouseBinding
        customCommand = command
        if let picked = SettingsShortcutActions.picked(command, workspaces: model.config.workspaces.names) {
          (action, argument) = picked
        } else {
          usesCustomCommand = true
        }
      }
    }
  }
}

/// Modifiers in macOS display order: config name, symbol, and spoken name.
let modifierOrder: [(name: String, symbol: String, title: String)] = [
  ("ctrl", "⌃", String(localized: "Control")), ("alt", "⌥", String(localized: "Option")), ("shift", "⇧", String(localized: "Shift")), ("cmd", "⌘", String(localized: "Command")),
]

/// The keys of a pair that a modifier stands for, such as left Option in `lalt`.
enum ModifierSide: Hashable {
  case either, left, right, both

  init(of base: String, in names: Set<String>) {
    self = switch (names.contains("l" + base), names.contains("r" + base)) {
    case (true, true): .both
    case (true, false): .left
    case (false, true): .right
    case (false, false): .either
    }
  }

  /// `names` with `base` on this side.
  func applied(to base: String, in names: Set<String>) -> Set<String> {
    let sided: Set<String> = switch self {
    case .either: [base]
    case .left: ["l" + base]
    case .right: ["r" + base]
    case .both: ["l" + base, "r" + base]
    }
    return names.filter { modifierParts($0)?.base != base }.union(sided)
  }
}

struct ModifierSidePicker: View {
  let modifier: (name: String, symbol: String, title: String)
  @Binding var side: ModifierSide

  var body: some View {
    Picker(modifier.title, selection: $side) {
      ForEach(sides, id: \.self) { Text(Self.title(of: $0, modifier.symbol)) }
    }
    // In a menu, the choices are toggles: the settings row style splits each into two dead items.
    .toggleStyle(.automatic)
  }

  // Only a config file asks for the two keys at once.
  private var sides: [ModifierSide] { side == .both ? [.either, .left, .right, .both] : [.either, .left, .right] }

  static func title(of side: ModifierSide, _ symbol: String) -> String {
    switch side {
    case .either: String(localized: "Left or right \(symbol)")
    case .left: String(localized: "Left \(symbol)")
    case .right: String(localized: "Right \(symbol)")
    case .both: String(localized: "Both \(symbol)")
    }
  }
}

/// `mod` as Settings edits it: the modifiers, and for each the side of the keyboard it must be on.
@MainActor
struct ModKeySelection {
  let model: DefiSettingsModel

  /// Names in `mod`, such as `alt` or `lalt`; the config already rejects anything else.
  private var names: Set<String> {
    Set((normalizedAccelerator("mod-a", aliases: model.keyboard.shown.modifierAliases) ?? "").split(separator: "-").dropLast()
      .map(String.init))
  }

  func contains(_ name: String) -> Bool { names.contains { modifierParts($0)?.base == name } }

  func side(of name: String) -> ModifierSide { ModifierSide(of: name, in: names) }

  func set(_ name: String, held: Bool) {
    let others = names.filter { modifierParts($0)?.base != name }
    let changed = held ? others.union([name]) : others
    if !changed.isEmpty { save(changed) }
  }

  func set(_ name: String, side: ModifierSide) { save(side.applied(to: name, in: names)) }

  private func save(_ names: Set<String>) {
    let value = modifierOrder.flatMap { modifier in ["", "l", "r"].map { $0 + modifier.name }.filter(names.contains) }
      .joined(separator: "+")
    model.set(table: "", key: "mod", value: value == Config.defaultMod ? nil : tomlString(value))
  }
}

@MainActor
struct ModKeyRow: View {
  let model: DefiSettingsModel

  var body: some View {
    let selection = ModKeySelection(model: model)
    let held = Set(modifierOrder.map(\.name).filter(selection.contains))
    HStack {
      Text(SettingsOption.modKey.title)
        .help("Every built-in shortcut and each mod- shortcut you write uses these modifiers.")
      Spacer()
      HStack(spacing: 4) {
        ForEach(modifierOrder, id: \.name) { modifier in
          Toggle(modifier.symbol, isOn: Binding(
            get: { held.contains(modifier.name) },
            set: { selection.set(modifier.name, held: $0) }
          ))
          .toggleStyle(.button)
          .help(modifier.title)
          .accessibilityLabel(modifier.title)
        }
      }
    }
  }
}

@MainActor
struct ModKeySideRow: View {
  let model: DefiSettingsModel

  var body: some View {
    let selection = ModKeySelection(model: model)
    HStack {
      SettingsInfoLabel(SettingsOption.modKeySide.title,
        "With one side, the same key on the other side stays free for typing and for your apps. Shortcuts then pause while a password field has the keyboard.")
      Spacer()
      ForEach(modifierOrder.filter { selection.contains($0.name) }, id: \.name) { modifier in
        ModifierSidePicker(modifier: modifier, side: Binding(
          get: { selection.side(of: modifier.name) }, set: { selection.set(modifier.name, side: $0) }
        ))
        .labelsHidden()
        .fixedSize()
      }
    }
  }
}

extension DefiSettingsModel {
  private func modifierNames(of row: SettingsShortcutRow) -> (names: Set<String>, key: String)? {
    var parts = normalizedAccelerator(row.accelerator, aliases: keyboard.shown.modifierAliases)?.split(separator: "-").map(String.init) ?? []
    return parts.popLast().map { (Set(parts), $0) }
  }

  func modifiers(of row: SettingsShortcutRow) -> [(name: String, symbol: String, title: String)] {
    let bases = Set(modifierNames(of: row)?.names.compactMap { modifierParts($0)?.base } ?? [])
    return modifierOrder.filter { bases.contains($0.name) }
  }

  func side(of name: String, in row: SettingsShortcutRow) -> ModifierSide {
    ModifierSide(of: name, in: modifierNames(of: row)?.names ?? [])
  }

  func setSide(_ side: ModifierSide, of name: String, in row: SettingsShortcutRow) {
    guard let (names, key) = modifierNames(of: row) else { return }
    moveShortcut(row, to: (side.applied(to: name, in: names).sorted() + [key]).joined(separator: "-"))
  }
}
