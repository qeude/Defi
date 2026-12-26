import DefiModel

package enum WorkspaceEditError: Error, Equatable {
  case unknown(String)
  case exists(String)
  case invalid(String)
  /// Rules that would lose their workspace; pass `clearingRules` to go on.
  case referencedByRules([Int])
  /// Shortcut accelerators whose command names the workspace.
  case referencedByShortcuts([String])
}

extension Config {
  /// The trimmed name, if it can name a new workspace (or rename `oldName`).
  package func validatedWorkspaceName(_ rawName: String, renaming oldName: String? = nil) throws(WorkspaceEditError)
    -> String
  {
    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard name != oldName, !workspaces.names.contains(name) else { throw .exists(name) }
    guard !name.isEmpty, name.allSatisfy({ !$0.isWhitespace }), !name.hasPrefix(WorkspaceID.dynamicPrefix) else {
      throw .invalid(name)
    }
    return name
  }

  package func shortcutsReferencingWorkspace(_ name: String) -> [String] {
    keyOverrides.filter { commandByRenamingWorkspace($0.value, from: name, to: "") != nil }.map(\.key).sorted()
  }
}

extension Rule {
  package var hasActions: Bool {
    workspace != nil || monitor != nil || followFocus || openFocused != nil
      || window != nil || intrinsicSize || initialColumnWidth != nil || includeInitialWidthInCycle
      || pin != nil
  }
}

extension LosslessTOMLDocument {
  @discardableResult
  package mutating func addWorkspace(_ rawName: String, in config: Config) throws(WorkspaceEditError) -> String {
    let name = try config.validatedWorkspaceName(rawName)
    set(table: "workspaces", key: "names", value: tomlStrings(config.workspaces.names + [name]))
    return name
  }

  /// Renames a named workspace and every place `config` refers to it: icons, displays,
  /// the default, rules, and keyboard and mouse bindings. Returns the trimmed new name.
  @discardableResult
  package mutating func renameWorkspace(_ oldName: String, to rawName: String, in config: Config)
    throws(WorkspaceEditError) -> String
  {
    var names = config.workspaces.names
    guard let index = names.firstIndex(of: oldName) else { throw .unknown(oldName) }
    let name = try config.validatedWorkspaceName(rawName, renaming: oldName)
    let hasExplicitDefault = defines(table: "workspaces", key: "default")
    names[index] = name
    var ids = config.workspaces.monitorIDs
    if let value = ids.removeValue(forKey: oldName) { ids[name] = value }
    var positions = config.workspaces.monitors
    if let value = positions.removeValue(forKey: oldName) { positions[name] = value }
    var icons = config.workspaces.icons
    if let value = icons.removeValue(forKey: oldName) { icons[name] = value }
    setMap(table: "workspaces", key: "icons", values: icons.mapValues(tomlString))
    set(table: "workspaces", key: "names", value: tomlStrings(names))
    setMap(table: "workspaces", key: "monitor_ids", values: tomlMonitorIDs(ids))
    setMap(table: "workspaces", key: "monitors", values: positions.mapValues(String.init))
    if hasExplicitDefault, config.workspaces.defaultName == oldName {
      set(table: "workspaces", key: "default", value: tomlString(name))
    }
    for (ruleIndex, rule) in config.rules.enumerated() where rule.workspace == oldName {
      set(table: "rules", key: "workspace", value: tomlString(name), occurrence: ruleIndex)
    }
    for (accelerator, command) in config.keyOverrides {
      if let rewritten = commandByRenamingWorkspace(command, from: oldName, to: name) {
        set(table: "keys", key: accelerator, value: tomlString(rewritten))
      }
    }
    return name
  }

  /// Removes a named workspace with its icon, displays, and default. A rule that assigned
  /// it loses that assignment, or goes away when nothing else is left in it.
  package mutating func removeWorkspace(_ name: String, in config: Config, clearingRules: Bool)
    throws(WorkspaceEditError)
  {
    guard config.workspaces.names.contains(name) else { throw .unknown(name) }
    let rules = config.rules.indices.filter { config.rules[$0].workspace == name }
    guard rules.isEmpty || clearingRules else { throw .referencedByRules(rules) }
    let shortcuts = config.shortcutsReferencingWorkspace(name)
    guard shortcuts.isEmpty else { throw .referencedByShortcuts(shortcuts) }
    let names = config.workspaces.names.filter { $0 != name }
    var monitorIDs = config.workspaces.monitorIDs
    var positions = config.workspaces.monitors
    var icons = config.workspaces.icons
    monitorIDs.removeValue(forKey: name)
    positions.removeValue(forKey: name)
    icons.removeValue(forKey: name)
    setMap(table: "workspaces", key: "icons", values: icons.mapValues(tomlString))
    set(table: "workspaces", key: "names", value: tomlStrings(names))
    if config.workspaces.defaultName == name, defines(table: "workspaces", key: "default") {
      set(table: "workspaces", key: "default", value: names.first.map(tomlString))
    }
    setMap(table: "workspaces", key: "monitor_ids", values: tomlMonitorIDs(monitorIDs))
    setMap(table: "workspaces", key: "monitors", values: positions.mapValues(String.init))
    for index in rules.reversed() {
      var remaining = config.rules[index]
      remaining.workspace = nil
      if remaining.hasActions {
        set(table: "rules", key: "workspace", value: nil, occurrence: index)
      } else {
        removeArrayTable("rules", occurrence: index)
      }
    }
  }
}

private func commandByRenamingWorkspace(_ command: String, from oldName: String, to newName: String) -> String? {
  guard let parsed = try? parseCommand(command) else { return nil }
  let target: String
  switch parsed {
  case .switchWorkspace(let id), .moveWindowToWorkspace(let id), .sendWindowToWorkspace(let id):
    target = id.rawValue
  case .focusWorkspace(.named(let name)), .moveColumnToWorkspace(.named(let name), _),
    .moveWindowToWorkspaceTarget(.named(let name), _):
    target = name
  default:
    return nil
  }
  guard target == oldName else { return nil }
  var parts = command.split(whereSeparator: \.isWhitespace).map(String.init)
  parts[1] = newName
  // These verbs read `up` and `down` as relative moves; their -name forms always take a name.
  let relativeVerbs = ["move-window-to-workspace", "send-window-to-workspace", "move-column-to-workspace",
    "send-column-to-workspace"]
  if ["up", "down"].contains(newName), relativeVerbs.contains(parts[0]) { parts[0] += "-name" }
  return parts.joined(separator: " ")
}

package func tomlString(_ value: String) -> String {
  "\"\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n"))\""
}

package func tomlStrings(_ values: [String]) -> String {
  "[\(values.map(tomlString).joined(separator: ", "))]"
}

package func tomlMonitorIDs(_ values: [String: [String]]) -> [String: String] {
  values.mapValues { $0.count == 1 ? tomlString($0[0]) : tomlStrings($0) }
}
