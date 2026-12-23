import Foundation
import TOMLDecoder

extension Config {
  /// Dotted paths of the keys Defi does not read, such as `animation.duration_ms`, in
  /// alphabetical order. Rules count from 1, as in `defi config set rules.1.app_id`.
  /// Empty when the file does not parse: decoding reports that problem.
  public static func unknownKeys(in data: Data) -> [String] {
    guard let root = try? TOMLTable(source: data) else { return [] }
    return unknownKeys(in: root, known: .config, path: []).sorted()
  }

  /// See `unknownKeys(in:)`. Empty when there is no file.
  public static func unknownKeys(at url: URL = defaultURL) -> [String] {
    (try? Data(contentsOf: url)).map(unknownKeys(in:)) ?? []
  }

  /// One sentence for a log, a command or an alert. Nil when Defi reads every key.
  public static func unknownKeysNotice(_ keys: [String]) -> String? {
    keys.isEmpty ? nil : "Defi ignores unknown keys: \(keys.joined(separator: ", "))"
  }

  private static func unknownKeys(in table: TOMLTable, known: KnownKeys, path: [String]) -> [String] {
    table.keys.flatMap { key -> [String] in
      let path = path + [LosslessTOMLDocument.quotedKey(key)]
      guard let value = known.keys[key] else { return [path.joined(separator: ".")] }
      switch value {
      case .any:
        return []
      case .table(let known):
        return (try? table.table(forKey: key)).map { unknownKeys(in: $0, known: known, path: path) } ?? []
      case .namedTables(let known):
        guard let tables = try? table.table(forKey: key) else { return [] }
        return tables.keys.flatMap { name in
          (try? tables.table(forKey: name)).map {
            unknownKeys(in: $0, known: known, path: path + [LosslessTOMLDocument.quotedKey(name)])
          } ?? []
        }
      case .tables(let known):
        guard let tables = try? table.array(forKey: key) else { return [] }
        return (0..<tables.count).flatMap { index in
          (try? tables.table(atIndex: index)).map {
            unknownKeys(in: $0, known: known, path: path + ["\(index + 1)"])
          } ?? []
        }
      }
    }
  }
}

/// The keys a table of the configuration may hold, taken from what decodes it.
private struct KnownKeys {
  indirect enum Value {
    /// A value, or a table whose keys the user chooses.
    case any
    case table(KnownKeys)
    /// Tables under names the user chooses.
    case namedTables(KnownKeys)
    case tables(KnownKeys)
  }

  var keys: [String: Value]

  init<Key: CodingKey & CaseIterable>(_: Key.Type, _ tables: [Key: Value] = [:]) {
    keys = Dictionary(uniqueKeysWithValues: Key.allCases.map { ($0.stringValue, tables[$0] ?? .any) })
  }

  static let config = KnownKeys(RawConfig.CodingKeys.self, [
    .input: .table(KnownKeys(InputConfig.CodingKeys.self)),
    .layout: .table(KnownKeys(LayoutConfig.CodingKeys.self, [
      .monitors: .namedTables(KnownKeys(MonitorLayoutConfig.CodingKeys.self))
    ])),
    .animation: .table(KnownKeys(AnimationConfig.CodingKeys.self)),
    .overview: .table(KnownKeys(OverviewConfig.CodingKeys.self)),
    .decorations: .table(KnownKeys(DecorationsConfig.CodingKeys.self, [
      .borders: .table(KnownKeys(BordersConfig.CodingKeys.self))
    ])),
    .menuBar: .table(KnownKeys(MenuBarConfig.CodingKeys.self)),
    .workspaces: .table(KnownKeys(WorkspacesConfig.CodingKeys.self)),
    .rules: .tables(KnownKeys(Rule.CodingKeys.self)),
  ])
}
