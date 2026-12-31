import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

@MainActor
struct AppRulesSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest
  @State private var editor: RuleSheet?
  @State private var search = ""
  @State private var uninstalledToRemove: [String]?
  @State private var choosesApplication = false
  @Environment(SettingsPageVisibility.self) private var visibility: SettingsPageVisibility?

  var body: some View {
    Form {
      Section {
        if model.config.rules.isEmpty {
          Text("No apps yet. Add one to choose where its windows open.")
            .foregroundStyle(.secondary)
        }
        if !model.config.rules.isEmpty && filteredGroups.isEmpty {
          Text("No matching rules.").foregroundStyle(.secondary)
        }
        ForEach(filteredGroups) { groupRow($0) }
        Button { choosesApplication = true } label: {
          SettingsAddLabel(title: SettingsOption.addAppRule.title, iconWidth: 28)
        }
          .buttonStyle(.settingsNavigation)
          .settingsSearchTarget(.addAppRule)
      } header: {
        HStack {
          SettingsSectionTitle("Application rules", symbol: "app.badge", color: .orange,
            info: "An app’s settings apply to the windows it opens next. Settings for a display also apply to open windows when you connect it, and are undone when you disconnect it. What you change by hand stays.")
          Spacer()
          let uninstalled = uninstalledRuleIndices(model.config.rules, known: model.applications.map(\.bundleIdentifier),
            isInstalled: applicationIsInstalled)
          if !uninstalled.isEmpty {
            let names = Set(uninstalled.compactMap { model.config.rules[$0].appID }).sorted()
            Button { uninstalledToRemove = names } label: {
              Label("\(names.count) uninstalled", systemImage: "trash")
                .font(.callout)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Remove the rules of apps that are no longer installed")
          }
          if !model.config.rules.isEmpty {
            TextField("Search rules", text: $search, prompt: Text("Search rules"))
              .labelsHidden()
              .textFieldStyle(.roundedBorder)
              .font(.body)
              .frame(width: 220)
          }
        }
      }
      .settingsSearchTarget(.appRules)
    }
    .formStyle(.settingsCards)
    .confirmationDialog(
      uninstalledToRemove?.count == 1 ? "Remove the rule for an uninstalled app?" : "Remove rules for uninstalled apps?",
      isPresented: Binding(get: { uninstalledToRemove != nil }, set: { if !$0 { uninstalledToRemove = nil } })
    ) {
      Button("Remove", role: .destructive) {
        // The config can reload while the dialog is open: remove what is still uninstalled now, never stale indices.
        if let shown = uninstalledToRemove {
          model.removeRules(at: uninstalledRuleIndices(model.config.rules, known: model.applications.map(\.bundleIdentifier)) {
            !shown.contains($0) || applicationIsInstalled($0)
          })
        }
        uninstalledToRemove = nil
      }
    } message: {
      Text((uninstalledToRemove ?? []).joined(separator: ", "))
    }
    .modifier(SettingsRevealModifier(request: request, prepare: {
      search = ""
      if request.destination.anchor != nil { editor = nil }
    }))
    // The page is built hidden while the window idles; scan apps only once it shows.
    .onChange(of: visibility?.visible ?? true, initial: true) { _, visible in
      if visible { model.refreshApplications() }
    }
    .sheet(isPresented: $choosesApplication) {
      ApplicationPickerView(applications: model.applications) { application in
        editor = sheet(for: application)
      }
    }
    .settingsSubpage(item: $editor, title: { sheet in
      sheet.title.map { Text(verbatim: $0) } ?? Text("New Rule")
    }) { sheet in
      SettingsRuleEditor(model: model, rules: sheet.rules)
    }
  }

  private var groups: [SettingsRuleGroup] { settingsRuleGroups(model.ruleRows) }

  private var filteredGroups: [SettingsRuleGroup] {
    groups.filter { group in
      let text = ([name(of: group), group.rules[0].appID ?? ""] + summaries(of: group)).joined(separator: " ")
      return search.isEmpty || text.localizedCaseInsensitiveContains(search)
    }
  }

  private func name(of group: SettingsRuleGroup) -> String {
    model.ruleName(group.rules[0], index: model.ruleRows.firstIndex { $0.id == group.id } ?? 0)
  }

  /// An app that has settings opens them instead of starting a second entry.
  private func sheet(for application: SettingsApplicationOption?) -> RuleSheet {
    guard let application else { return RuleSheet(title: nil, rules: [Rule(appID: "")]) }
    let existing = groups.first { group in
      let draft = SettingsRuleDraft(rules: group.rules)
      return !draft.matchesOnlySomeWindows
        && draft.matcher.appID?.caseInsensitiveCompare(application.bundleIdentifier) == .orderedSame
    }
    return RuleSheet(title: application.name, rules: existing?.rules ?? [Rule(appID: application.bundleIdentifier)])
  }

  private func groupRow(_ group: SettingsRuleGroup) -> some View {
    HStack(spacing: 12) {
      SettingsApplicationIcon(
        application: model.application(group.rules[0].appID), fallbackLabel: "Custom application rule")
      VStack(alignment: .leading, spacing: 3) {
        Text(name(of: group))
        ForEach(Array(summaries(of: group).enumerated()), id: \.offset) { _, line in
          Text(line)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button("Edit…") { editor = RuleSheet(title: name(of: group), rules: group.rules) }
        .buttonStyle(.borderless)
      Button(role: .destructive) { remove(group) } label: {
        Image(systemName: "minus.circle")
      }
      .buttonStyle(.borderless)
      .help("Remove application rule")
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
    .contextMenu {
      // Order only matters between an app’s settings and those of some of its windows.
      Button("Move rule earlier") { move(group, by: -1) }.disabled(groups.first?.id == group.id)
      Button("Move rule later") { move(group, by: 1) }.disabled(groups.last?.id == group.id)
    }
  }

  private func remove(_ group: SettingsRuleGroup) {
    let ids = Set(group.rows.map(\.id))
    model.removeRules(at: model.ruleRows.indices.filter { ids.contains(model.ruleRows[$0].id) })
  }

  private func move(_ group: SettingsRuleGroup, by offset: Int) {
    let groups = groups
    guard let index = groups.firstIndex(where: { $0.id == group.id }), groups.indices.contains(index + offset) else { return }
    // A group's rules may lie apart: the later group moves whole before the earlier one.
    let earlier = groups[min(index, index + offset)], later = groups[max(index, index + offset)]
    model.reorderRules(later.rows.map(\.id), before: earlier.id)
  }

  private func summaries(of group: SettingsRuleGroup) -> [String] {
    let draft = SettingsRuleDraft(rules: group.rules)
    var lines: [String] = []
    let matcher = draft.matcher
    if let title = matcher.title { lines.append(String(localized: "Only windows titled ‘\(title)’")) }
    if let pattern = matcher.titleRegex { lines.append(String(localized: "Only windows whose title matches ‘\(pattern)’")) }
    if matcher.appID != nil, let role = matcher.role { lines.append(String(localized: "Only windows with the role \(role)")) }
    if let subrole = matcher.subrole { lines.append(String(localized: "Only windows with the subrole \(subrole)")) }
    let normal = ruleActions(draft.normal.rule)
    if !normal.isEmpty { lines.append(normal.prefix(1).localizedUppercase + normal.dropFirst()) }
    for part in draft.displays {
      lines.append(String(localized: "When \(part.rule.monitor ?? "") is connected: \(ruleActions(part.rule))"))
    }
    return lines
  }
}

func ruleActions(_ rule: Rule) -> String {
  var actions: [String] = []
  if let workspace = rule.workspace {
    actions.append(String(localized: "opens in ‘\(workspace)’"))
  } else if rule.monitor != nil, rule.pin == nil {
    actions.append(String(localized: "opens there"))
  }
  if let pin = rule.pin { actions.append(pin == .left ? String(localized: "pinned left") : String(localized: "pinned right")) }
  if let width = rule.initialColumnWidth { actions.append(String(localized: "\(percent(width)) wide")) }
  if rule.followFocus { actions.append(String(localized: "switches to it")) }
  if let openFocused = rule.openFocused {
    actions.append(openFocused ? String(localized: "takes focus") : String(localized: "opens in the background"))
  }
  if let window = rule.window { actions.append(window == .forceFloating ? String(localized: "always floats") : String(localized: "always tiled")) }
  if rule.intrinsicSize { actions.append(String(localized: "keeps its own size")) }
  return actions.joined(separator: ", ")
}

@MainActor
struct SettingsApplicationIcon: View {
  let application: SettingsApplicationOption?
  let fallbackLabel: LocalizedStringResource

  var body: some View {
    Group {
      if let application {
        Image(nsImage: NSWorkspace.shared.icon(forFile: application.path))
          .resizable()
      } else {
        Image(systemName: "app.dashed")
          .font(.system(size: 23))
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: 28, height: 28)
    .accessibilityLabel(application.map { Text(verbatim: $0.name) } ?? Text(fallbackLabel))
  }
}

struct RuleSheet: Identifiable {
  let id = UUID()
  let title: String?
  let rules: [Rule]
}

@MainActor
struct ApplicationPickerView: View {
  let applications: [SettingsApplicationOption]
  let select: (SettingsApplicationOption?) -> Void
  @State private var search = ""
  @Environment(\.dismiss) private var dismiss

  private var openApplications: [SettingsApplicationOption] {
    applications.filter { $0.openWindowCount > 0 && matches($0) }
  }

  private var installedApplications: [SettingsApplicationOption] {
    applications.filter { $0.openWindowCount == 0 && matches($0) }
  }

  var body: some View {
    NavigationStack {
      List {
        if !openApplications.isEmpty {
          Section("Open windows") {
            ForEach(openApplications) { row($0) }
          }
        }
        Section("Installed applications") {
          ForEach(installedApplications) { row($0) }
        }
        Section {
          Button {
            select(nil)
            dismiss()
          } label: {
            Label("Use a custom bundle identifier…", systemImage: "pencil")
          }
        }
      }
      .searchable(text: $search, prompt: "Search applications")
      .navigationTitle("Choose Application")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      }
    }
    .frame(minWidth: 440, minHeight: 520)
  }

  private func row(_ application: SettingsApplicationOption) -> some View {
    Button {
      select(application)
      dismiss()
    } label: {
      HStack(spacing: 10) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: application.path))
          .resizable()
          .frame(width: 28, height: 28)
        VStack(alignment: .leading) {
          Text(application.name)
          Text(application.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if application.openWindowCount > 0 {
          Text("\(application.openWindowCount) open")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func matches(_ application: SettingsApplicationOption) -> Bool {
    search.isEmpty || application.name.localizedCaseInsensitiveContains(search)
      || application.bundleIdentifier.localizedCaseInsensitiveContains(search)
  }
}

extension RuleWindow {
  var settingsTitle: String {
    switch self {
    case .forceFloating: String(localized: "Force floating")
    case .forceTiled: String(localized: "Force tiled")
    }
  }
}
