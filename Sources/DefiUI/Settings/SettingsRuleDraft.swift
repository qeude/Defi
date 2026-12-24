import DefiConfig
import Foundation

/// One change to the rules in the file: `original` replaced by `rule`. Nil adds or removes.
public struct SettingsRuleEdit: Equatable, Sendable {
  public var original: Rule?
  public var rule: Rule?

  public init(original: Rule? = nil, rule: Rule? = nil) {
    self.original = original
    self.rule = rule
  }
}

/// The rules matching the same windows, which Settings shows as one app.
struct SettingsRuleGroup: Identifiable, Equatable {
  /// The first rule's row.
  let id: UUID
  var rows: [SettingsRuleRow]

  var rules: [Rule] { rows.map(\.rule) }
}

func settingsRuleGroups(_ rows: [SettingsRuleRow]) -> [SettingsRuleGroup] {
  var groups: [SettingsRuleGroup] = []
  for row in rows {
    if let index = groups.firstIndex(where: { $0.rows[0].rule.matchesSameWindows(as: row.rule) }) {
      groups[index].rows.append(row)
    } else {
      groups.append(SettingsRuleGroup(id: row.id, rows: [row]))
    }
  }
  return groups
}

/// An app's settings as the editor shows them: those that always apply, then those of each display.
struct SettingsRuleDraft: Equatable {
  struct Part: Identifiable, Equatable {
    var id = UUID()
    /// Its matcher is ignored: the draft's `matcher` stands for every part.
    var rule: Rule
    var originals: [Rule] = []
  }

  /// Only its matcher counts.
  var matcher: Rule
  var normal: Part
  /// First connected display first.
  var displays: [Part]
  /// Rules of the displays removed here, still in the file until saved.
  private(set) var removed: [Rule] = []

  /// `rules` holds an app's rules, or one that only names an app Settings has no rule for yet.
  init(rules: [Rule]) {
    matcher = rules.first ?? Rule()
    normal = Part(rule: Rule())
    displays = []
    for rule in rules where rule.hasActions {
      if let monitor = rule.monitor {
        if let index = displays.firstIndex(where: { sameDisplay($0.rule.monitor, monitor) }) {
          displays[index].add(rule)
        } else {
          displays.append(Part(rule: rule, originals: [rule]))
        }
      } else if normal.originals.isEmpty {
        normal.rule = rule
        normal.originals = [rule]
      } else {
        normal.add(rule)
      }
    }
  }

  var hasMatcher: Bool {
    [matcher.appID, matcher.title, matcher.titleRegex, matcher.role].contains { $0?.isEmpty == false }
  }

  var matchesOnlySomeWindows: Bool {
    matcher.title != nil || matcher.titleRegex != nil || matcher.role != nil || matcher.subrole != nil
  }

  var usesAdvanced: Bool {
    normal.rule.pin != nil || normal.rule.window != nil || normal.rule.intrinsicSize
      || normal.rule.includeInitialWidthInCycle || matchesOnlySomeWindows
  }

  /// The part in effect with these displays connected.
  func activePartID(connected: [String]) -> UUID {
    displays.first { part in connected.contains { sameDisplay($0, part.rule.monitor) } }?.id ?? normal.id
  }

  /// The rules in the file this draft replaces.
  var originals: [Rule] { ([normal] + displays).flatMap(\.originals) + removed }

  mutating func removeDisplay(_ id: UUID) {
    removed += displays.filter { $0.id == id }.flatMap(\.originals)
    displays.removeAll { $0.id == id }
  }

  var edits: [SettingsRuleEdit] {
    ([normal] + displays).flatMap { part -> [SettingsRuleEdit] in
      let rule = part.rule.matching(matcher)
      let kept = rule.hasActions ? rule : nil
      guard let first = part.originals.first else { return kept.map { [SettingsRuleEdit(rule: $0)] } ?? [] }
      return [SettingsRuleEdit(original: first, rule: kept)]
        + part.originals.dropFirst().map { SettingsRuleEdit(original: $0) }
    } + removed.map { SettingsRuleEdit(original: $0) }
  }
}

func sameDisplay(_ lhs: String?, _ rhs: String?) -> Bool {
  guard let lhs, let rhs else { return false }
  return lhs.caseInsensitiveCompare(rhs) == .orderedSame
}

extension SettingsRuleDraft.Part {
  /// Folds in a later rule of the same part, as `Config.decision` does.
  fileprivate mutating func add(_ later: Rule) {
    originals.append(later)
    rule.workspace = later.workspace ?? rule.workspace
    rule.openFocused = later.openFocused ?? rule.openFocused
    rule.initialColumnWidth = later.initialColumnWidth ?? rule.initialColumnWidth
    rule.pin = later.pin ?? rule.pin
    rule.window = later.window ?? rule.window
    rule.followFocus = rule.followFocus || later.followFocus
    rule.intrinsicSize = rule.intrinsicSize || later.intrinsicSize
    rule.includeInitialWidthInCycle = rule.includeInitialWidthInCycle || later.includeInitialWidthInCycle
  }
}

extension Rule {
  func matchesSameWindows(as other: Rule) -> Bool {
    appID?.lowercased() == other.appID?.lowercased() && title == other.title && titleRegex == other.titleRegex
      && role == other.role && subrole == other.subrole
  }

  fileprivate func matching(_ matcher: Rule) -> Rule {
    var rule = self
    rule.appID = matcher.appID
    rule.title = matcher.title
    rule.titleRegex = matcher.titleRegex
    rule.role = matcher.role
    rule.subrole = matcher.subrole
    return rule
  }
}
