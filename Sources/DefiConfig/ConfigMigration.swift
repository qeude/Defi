import Foundation
import TOMLDecoder

/// Rewrites keys that Defi renamed, oldest first. Each returns nil when it has nothing to do.
/// A file it cannot rewrite still fails on `removedConfigKeys`. See CONTRIBUTING.md.
private let configMigrations: [@Sendable (String) -> String?] = [
  migratingLegacyRuleKeys,
  migratingLegacyModifierKeys,
]

/// The source with today's keys, or nil when it already uses them.
func migratingLegacyConfiguration(in source: String) -> String? {
  let migrated = configMigrations.reduce(source) { $1($0) ?? $0 }
  return migrated == source ? nil : migrated
}

/// Rewrites rule keys that `window` replaced, keeping comments and layout, or nil when none remain.
func migratingLegacyRuleKeys(in source: String) -> String? {
  var document = LosslessTOMLDocument(source)
  var changed = false
  for index in 0..<document.arrayTableCount("rules") {
    let floating = document.value(table: "rules", key: "floating", occurrence: index)
    let forceTiling = document.value(table: "rules", key: "force_tiling", occurrence: index)
    guard floating != nil || forceTiling != nil else { continue }
    changed = true
    document.set(table: "rules", key: "floating", value: nil, occurrence: index)
    document.set(table: "rules", key: "force_tiling", value: nil, occurrence: index)
    // force_tiling took precedence over floating.
    let window = forceTiling == "true" ? "force-tiled" : floating == "true" ? "force-floating" : nil
    if let window, document.value(table: "rules", key: "window", occurrence: index) == nil {
      document.set(table: "rules", key: "window", value: "\"\(window)\"", occurrence: index)
    }
  }
  return changed ? document.render() : nil
}

/// Replaces `default_key_modifier` and `[modifier_combinations]` with `mod`, or nil when neither is set.
/// Accelerators that used an alias spell `mod` when the alias matched it, else its modifiers.
func migratingLegacyModifierKeys(in source: String) -> String? {
  guard let root = try? TOMLTable(source: source),
    root.contains(key: "default_key_modifier") || root.contains(key: "modifier_combinations")
  else { return nil }
  var aliases: [String: String] = [:]
  if let table = try? root.table(forKey: "modifier_combinations") {
    for key in table.keys { aliases[key.lowercased()] = try? table.string(forKey: key) }
  }
  // Modifier names in display order, or nil for an invalid prefix or one that names a side of the keyboard.
  func modifiers(_ prefix: String) -> [String]? {
    guard let normalized = normalizedAccelerator("\(prefix)-a", aliases: aliases) else { return nil }
    let names = Set(normalized.split(separator: "-").dropLast().map(String.init))
    let sideless = ["ctrl", "alt", "shift", "cmd"].filter(names.contains)
    return sideless.count == names.count ? sideless : nil
  }
  let oldDefault = (try? root.string(forKey: "default_key_modifier")) ?? "ctrl-alt"
  // A `mod` the user already wrote wins over the old prefix.
  let writtenMod = try? root.string(forKey: "mod")
  let mod = modifiers(writtenMod ?? oldDefault)
  func rewritten(_ accelerator: String) -> String {
    let parts = accelerator.lowercased().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
    guard parts.dropLast().contains(where: { aliases[$0] != nil }) else { return accelerator }
    return parts.enumerated().map { index, part in
      guard index < parts.count - 1, aliases[part] != nil, let names = modifiers(part) else { return part }
      return names == mod ? "mod" : names.joined(separator: "-")
    }.joined(separator: "-")
  }

  var document = LosslessTOMLDocument(source)
  document.removeTable("modifier_combinations")
  let modValue = mod?.joined(separator: "+") ?? oldDefault
  if modValue == Config.defaultMod || writtenMod != nil {
    document.set(table: "", key: "default_key_modifier", value: nil)
  } else {
    // Keep the line and its comment where the user wrote the old prefix.
    if document.defines(table: "", key: "default_key_modifier") {
      document.renameKey(table: "", from: "default_key_modifier", to: "mod")
    }
    document.set(table: "", key: "mod", value: tomlString(modValue))
  }
  if let keys = try? root.table(forKey: "keys") {
    let renames = keys.keys.sorted().map { ($0, rewritten($0)) }.filter { $0.0 != $0.1 }
    // Stage through placeholders so a new name never shadows a key still to rename.
    for (index, rename) in renames.enumerated() {
      document.renameKey(table: "keys", from: rename.0, to: "defi-migrating-\(index)")
    }
    for (index, rename) in renames.enumerated() {
      document.renameKey(table: "keys", from: "defi-migrating-\(index)", to: rename.1)
    }
  }
  if let disabled = try? root.array(forKey: "disabled_keys") {
    let accelerators = (0..<disabled.count).compactMap { try? disabled.string(atIndex: $0) }
    let replaced = accelerators.map(rewritten)
    if replaced != accelerators {
      document.set(table: "", key: "disabled_keys", value: tomlStrings(replaced))
    }
  }
  return document.render()
}

extension Config {
  /// Rewrites a file that still uses renamed keys, keeping the user's own text in `<file>.bak` beside it,
  /// and returns where that copy is. Leaves a read-only file alone, and one that would not load afterwards.
  public static func migrateFile(at url: URL) throws -> URL? {
    let target = url.resolvingSymlinksInPath()
    guard FileManager.default.isWritableFile(atPath: target.path),
      let data = try? Data(contentsOf: target), let source = String(data: data, encoding: .utf8),
      let migrated = migratingLegacyConfiguration(in: source), (try? decode(Data(migrated.utf8))) != nil
    else { return nil }
    let copy = unusedCopyURL(for: target)
    try FileManager.default.copyItem(at: target, to: copy)
    do {
      try Data(migrated.utf8).write(to: target, options: .atomic)
    } catch {
      try? FileManager.default.removeItem(at: copy)
      throw error
    }
    return copy
  }

  private static func unusedCopyURL(for url: URL) -> URL {
    let copies = [url.appendingPathExtension("bak")] + (2...99).map { url.appendingPathExtension("bak\($0)") }
    return copies.first { !FileManager.default.fileExists(atPath: $0.path) } ?? copies[0]
  }
}
