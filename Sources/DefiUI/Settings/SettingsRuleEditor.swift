import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

/// One app's settings: those that always apply, then those of each display.
@MainActor
struct SettingsRuleEditor: View {
  let model: DefiSettingsModel
  @State private var draft: SettingsRuleDraft
  @State private var customApplication: Bool
  @State private var advancedExpanded: Bool
  @State private var conditionsExpanded: Bool
  /// Workspaces named here, written with the rules.
  @State private var newWorkspaces: [String] = []
  @State private var workspaceTarget: WorkspaceTarget?
  @State private var newWorkspaceName = ""
  /// Parts whose width is typed instead of picked.
  @State private var customWidths: Set<UUID> = []
  @State private var saveError: String?
  @State private var originalWasRemoved = false
  @Environment(\.closeSettingsSubpage) private var dismiss

  private struct WorkspaceTarget: Equatable { let partID: UUID }

  init(model: DefiSettingsModel, rules: [Rule]) {
    self.model = model
    let draft = SettingsRuleDraft(rules: rules)
    _draft = State(initialValue: draft)
    _customApplication = State(initialValue: Self.namesNoApplication(draft, model: model))
    _advancedExpanded = State(initialValue: draft.usesAdvanced)
    _conditionsExpanded = State(initialValue: draft.matchesOnlySomeWindows)
  }

  private static func namesNoApplication(_ draft: SettingsRuleDraft, model: DefiSettingsModel) -> Bool {
    draft.matcher.appID != nil && model.application(draft.matcher.appID) == nil
  }

  private var connectedDisplays: [String] { model.displayNames }

  /// Connected displays, then the others the config names, without those this app has settings for.
  private var addableDisplays: [String] {
    let known = connectedDisplays + model.config.layout.monitors.keys.sorted()
      + model.config.rules.compactMap(\.monitor)
    return known.reduce(into: []) { names, name in
      if !names.contains(where: { sameDisplay($0, name) }),
        !draft.displays.contains(where: { sameDisplay($0.rule.monitor, name) }) { names.append(name) }
    }
  }

  private var isValid: Bool {
    draft.hasMatcher && draft.edits.contains { $0.rule != nil }
      && (!customApplication || draft.matcher.appID?.isEmpty == false)
  }

  var body: some View {
    let activeID = draft.displays.isEmpty ? nil : draft.activePartID(connected: connectedDisplays)
    Form {
      if customApplication || draft.matcher.appID == nil {
        Section("Application") {
          TextField(text: optionalStringBinding(\.appID), prompt: Text(verbatim: "com.example.app")) {
            SettingsInfoLabel("Bundle identifier or suffix",
              "Matches the app’s bundle identifier, or its end, in any case. For example, “com.apple.Notes” or “Notes”.")
          }
        }
      }
      Section {
        workspacePicker($draft.normal)
        if draft.normal.rule.workspace != nil {
          Toggle(isOn: $draft.normal.rule.followFocus) {
            SettingsInfoLabel("Switch to this workspace", "Switches to that workspace when the new window takes focus.")
          }
        }
        widthRows($draft.normal, unset: "Default")
        Picker(selection: $draft.normal.rule.openFocused) {
          Text("Automatic").tag(Bool?.none)
          Text("Focus the window").tag(Optional(true))
          Text("Keep current focus").tag(Optional(false))
        } label: {
          SettingsInfoLabel("Focus",
            "Automatic focuses a window opened from the app you are using. Keep current focus opens it in the background without scrolling.")
        }
      } header: {
        partHeader(Text("Normally"), isActive: activeID == draft.normal.id)
      }
      ForEach($draft.displays) { $part in
        Section {
          workspacePicker($part)
          if part.rule.workspace == nil || part.rule.pin != nil {
            VStack(alignment: .leading, spacing: 2) {
              pinPicker("Pin column", $part, unset: draft.normal.rule.pin == nil ? "Off" : "Same as normally", style: .segmented)
              if part.rule.pin != nil {
                Text("Visible on every workspace of this display")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }
          widthRows($part, unset: "Same as normally")
        } header: {
          HStack {
            partHeader(Text("When \(part.rule.monitor ?? "") is connected"), isActive: activeID == part.id)
            Spacer()
            Button("Remove") { draft.displays.removeAll { $0.id == part.id } }
              .buttonStyle(.borderless)
          }
        }
      }
      if !addableDisplays.isEmpty || !draft.displays.isEmpty {
        Section {
          if !addableDisplays.isEmpty { addDisplayMenu }
        } footer: {
          if !draft.displays.isEmpty {
            Text("Connecting a display also moves windows already open. Disconnecting it puts them back.")
          }
          if draft.displays.count > 1 {
            Text("If several of these displays are connected, the first one wins.")
          }
        }
      }
      Section {
        SettingsAdvancedButton(expanded: $advancedExpanded)
        if advancedExpanded { advancedRows }
      }
    }
    .formStyle(.settingsCards)
    .safeAreaInset(edge: .bottom) {
      SettingsSubpageActions {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") { save() }
          .keyboardShortcut(.defaultAction)
          .disabled(!isValid || originalWasRemoved)
      }
    }
    .alert("New Workspace", isPresented: Binding(
      get: { workspaceTarget != nil }, set: { if !$0 { workspaceTarget = nil } }
    )) {
      TextField("Workspace name", text: $newWorkspaceName, prompt: Text("e.g. design"))
      Button("Cancel", role: .cancel) {}
      Button("Add") { addWorkspace() }
        .keyboardShortcut(.defaultAction)
        .disabled(newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .alert("Couldn’t Save Rule", isPresented: Binding(
      get: { saveError != nil }, set: { if !$0 { saveError = nil } }
    )) {
      Button("OK", role: .cancel) { saveError = nil }
    } message: {
      Text(saveError ?? "")
    }
    .onChange(of: model.config.rules) { _, rules in
      let originals = ([draft.normal] + draft.displays).flatMap(\.originals)
      guard !originals.isEmpty, !originals.allSatisfy(rules.contains) else { return }
      // Edited outside Settings: show the app's current rules, or stop when it has none left.
      let current = settingsRuleGroups(model.ruleRows).first {
        $0.rules[0].appID == originals[0].appID && $0.rules[0].title == originals[0].title
          && $0.rules[0].titleRegex == originals[0].titleRegex && $0.rules[0].role == originals[0].role
          && $0.rules[0].subrole == originals[0].subrole
      }
      if let current {
        draft = SettingsRuleDraft(rules: current.rules)
        originalWasRemoved = false
      } else {
        originalWasRemoved = true
        saveError = String(localized: "This rule changed or was removed by an external configuration edit. Close it and reopen the latest rule.")
      }
    }
  }

  private func partHeader(_ title: Text, isActive: Bool) -> some View {
    HStack(spacing: 8) {
      title.accessibilityAddTraits(.isHeader)
      if isActive {
        Text("Active now")
          .font(.caption.weight(.medium))
          .foregroundStyle(Color.accentColor)
          .padding(.horizontal, 7)
          .padding(.vertical, 1)
          .background(Color.accentColor.opacity(0.14), in: Capsule())
      }
    }
  }

  private var addDisplayMenu: some View {
    Menu {
      ForEach(addableDisplays, id: \.self) { name in
        Button(ruleDisplayTitle(name)) {
          draft.displays.append(.init(rule: Rule(monitor: name)))
        }
      }
    } label: {
      SettingsAddLabel(title: "Add settings for a display…")
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func ruleDisplayTitle(_ name: String) -> String {
    connectedDisplays.contains { sameDisplay($0, name) } ? name : String(localized: "\(name) (not connected)")
  }

  private enum WorkspaceChoice: Hashable {
    case unset
    case named(String)
    case new
  }

  private func workspacePicker(_ part: Binding<SettingsRuleDraft.Part>) -> some View {
    let isDisplay = part.wrappedValue.rule.monitor != nil
    return Picker(selection: Binding<WorkspaceChoice>(
      get: { part.wrappedValue.rule.workspace.map(WorkspaceChoice.named) ?? .unset },
      set: { choice in
        switch choice {
        case .unset:
          part.wrappedValue.rule.workspace = nil
          part.wrappedValue.rule.followFocus = false
        case .named(let name): choose(name, for: part)
        case .new:
          newWorkspaceName = ""
          workspaceTarget = WorkspaceTarget(partID: part.wrappedValue.id)
        }
      }
    )) {
      Text(isDisplay ? "This display" : "Current workspace").tag(WorkspaceChoice.unset)
      Divider()
      ForEach(model.config.workspaces.names + newWorkspaces, id: \.self) {
        Text(verbatim: $0).tag(WorkspaceChoice.named($0))
      }
      Divider()
      Text("New Workspace…").tag(WorkspaceChoice.new)
    } label: {
      if isDisplay {
        SettingsInfoLabel("Open in", "This display opens the window on the workspace you see there.")
      } else {
        SettingsInfoLabel("Open in", "Current workspace opens the window where you are. A named workspace always receives it.")
      }
    }
  }

  private func choose(_ name: String, for part: Binding<SettingsRuleDraft.Part>) {
    part.wrappedValue.rule.workspace = name
    // A pinned column belongs to its display, not to a workspace.
    if part.wrappedValue.rule.monitor != nil { part.wrappedValue.rule.pin = nil }
  }

  private func addWorkspace() {
    model.dismissMessage()
    guard let target = workspaceTarget, let name = model.newWorkspaceName(newWorkspaceName) else {
      saveError = model.message
      return
    }
    if !newWorkspaces.contains(name) { newWorkspaces.append(name) }
    if target.partID == draft.normal.id {
      choose(name, for: $draft.normal)
    } else if let index = draft.displays.firstIndex(where: { $0.id == target.partID }) {
      choose(name, for: $draft.displays[index])
    }
  }

  private enum WidthChoice: Hashable {
    case unset
    case fraction(Double)
    case custom
  }

  @ViewBuilder
  private func widthRows(
    _ part: Binding<SettingsRuleDraft.Part>, unset: LocalizedStringResource
  ) -> some View {
    let presets = model.config.layout.presetColumnWidths
    let width = part.wrappedValue.rule.initialColumnWidth
    let isCustom = width != nil && (customWidths.contains(part.wrappedValue.id) || !presets.contains(width ?? 0))
    Picker(selection: Binding<WidthChoice>(
      get: { isCustom ? .custom : width.map(WidthChoice.fraction) ?? .unset },
      set: { choice in
        customWidths.remove(part.wrappedValue.id)
        switch choice {
        case .unset: part.wrappedValue.rule.initialColumnWidth = nil
        case .fraction(let value): part.wrappedValue.rule.initialColumnWidth = value
        case .custom:
          customWidths.insert(part.wrappedValue.id)
          part.wrappedValue.rule.initialColumnWidth = width ?? model.config.layout.defaultColumnWidth
        }
      }
    )) {
      Text(unset).tag(WidthChoice.unset)
      Divider()
      ForEach(presets, id: \.self) { Text(verbatim: percent($0)).tag(WidthChoice.fraction($0)) }
      Divider()
      Text("Custom…").tag(WidthChoice.custom)
    } label: {
      SettingsInfoLabel("Column width", "The width the window’s column opens at. You can still resize it.")
    }
    if isCustom, let width {
      SettingsNumberRow(
        title: "Custom width", value: width * 100, range: 5...100, step: 5, unit: "%",
        onChange: {
          // Unmounting a focused field commits on blur; ignore if the picker just cleared the width.
          guard part.wrappedValue.rule.initialColumnWidth != nil else { return }
          part.wrappedValue.rule.initialColumnWidth = $0 / 100
        }
      )
    }
  }

  private enum PinPickerStyle { case segmented, menu }

  @ViewBuilder
  private func pinPicker(
    _ title: LocalizedStringResource, _ part: Binding<SettingsRuleDraft.Part>, unset: LocalizedStringResource,
    style: PinPickerStyle
  ) -> some View {
    let picker = Picker(selection: part.rule.pin) {
      Text(unset).tag(ColumnPin?.none)
      Text("Left edge").tag(Optional(ColumnPin.left))
      Text("Right edge").tag(Optional(ColumnPin.right))
    } label: {
      SettingsInfoLabel(title,
        "Keeps the window’s column at this edge of the screen, on every workspace, while the other columns scroll beside it.",
        note: "Applies only while this edge has no pinned column.")
    }
    switch style {
    case .segmented: picker.pickerStyle(.segmented)
    case .menu: picker
    }
  }

  @ViewBuilder
  private var advancedRows: some View {
    pinPicker("Pin column normally", $draft.normal, unset: "Off", style: .menu)
    Picker(selection: $draft.normal.rule.window) {
      Text("Automatic").tag(RuleWindow?.none)
      ForEach(RuleWindow.allCases, id: \.self) { Text($0.settingsTitle).tag(Optional($0)) }
    } label: {
      SettingsInfoLabel("Tiling",
        "Automatic suits most apps: app windows tile, while dialogs, progress, and fixed-size windows float.",
        note: "Force only for a window Defi gets wrong. Force tiled also tiles the app’s dialogs; add a title to target one window.")
    }
    Toggle(isOn: $draft.normal.rule.intrinsicSize) {
      SettingsInfoLabel("Keep the window’s own size", "Keeps the window’s own size inside its column instead of filling it.")
    }
    if draft.normal.rule.initialColumnWidth != nil || draft.normal.rule.includeInitialWidthInCycle {
      Toggle(isOn: $draft.normal.rule.includeInitialWidthInCycle) {
        SettingsInfoLabel("Include width in Cycle Width", "Adds this width to the sizes Cycle Width steps through.")
      }
    }
    DisclosureGroup("Match only some windows", isExpanded: $conditionsExpanded) {
      TextField(text: optionalStringBinding(\.title), prompt: nil) {
        SettingsInfoLabel("Title contains",
          "Matches windows whose title contains this text, in any case. For example, “picture-in-picture” for a browser’s floating video.",
          note: "Match the app alone when you can: titles change with the system language and some appear late.")
      }
      TextField(text: optionalStringBinding(\.titleRegex), prompt: nil) {
        SettingsInfoLabel("Title matches pattern",
          "Matches windows whose title matches this regular expression, in any case. For example, “^note-[0-9]+$”.")
      }
      TextField(text: optionalStringBinding(\.role), prompt: nil) {
        SettingsInfoLabel("Accessibility role",
          "Matches the window’s accessibility role exactly, such as “AXWindow”. Rarely needed.")
      }
      TextField(text: optionalStringBinding(\.subrole), prompt: nil) {
        SettingsInfoLabel("Accessibility subrole", "Matches the window’s accessibility subrole exactly, such as “AXStandardWindow”. Unset matches any subrole, so a role-only rule still matches standard windows and dialogs.")
      }
    }
  }

  private func optionalStringBinding(_ keyPath: WritableKeyPath<Rule, String?>) -> Binding<String> {
    Binding(
      get: { draft.matcher[keyPath: keyPath] ?? "" },
      set: { draft.matcher[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
    )
  }

  private func save() {
    guard !originalWasRemoved else { return }
    model.dismissMessage()
    let edits = draft.edits
    let used = Set(edits.compactMap { $0.rule?.workspace })
    model.saveRules(edits, addingWorkspaces: newWorkspaces.filter(used.contains))
    if model.message == nil { dismiss() } else { saveError = model.message }
  }
}
