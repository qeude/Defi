// Prints defect counts per scenario for glitch_bench runs side by side.
// Usage: script/dev.sh glitch-table LABEL=RUN_DIR [...]   (RUN_DIR holds summary.json)
import Foundation

public enum GlitchTable {
  public static func main(_ arguments: [String]) throws {
    let runs: [(String, [String: Any])] = try arguments.map { argument in
      let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
      let data = try Data(contentsOf: URL(fileURLWithPath: parts[1] + "/summary.json"))
      return (parts[0], try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
    }
    func scenarios(_ summary: [String: Any]) -> [String: [String: Int]] {
      summary["scenarios"] as? [String: [String: Int]] ?? [:]
    }
    // str() of a JSON number or null, as Python prints it.
    func text(_ value: Any?) -> String {
      guard let number = value as? NSNumber else { return "None" }
      return CFNumberIsFloatType(number) ? "\(number.doubleValue)" : "\(number.intValue)"
    }
    let kinds = Set(runs.flatMap { scenarios($0.1).values.flatMap(\.keys) }).subtracting(["checks", "defects"]).sorted()
    let names = Set(runs.flatMap { scenarios($0.1).keys }).sorted()
    print("| scenario | defect | " + runs.map(\.0).joined(separator: " | ") + " |")
    print("|---|---|" + String(repeating: "---:|", count: runs.count))
    for scenario in names {
      for kind in kinds + ["defects"] {
        let values = runs.map { scenarios($0.1)[scenario]?[kind] ?? 0 }
        if values.contains(where: { $0 != 0 }) {
          print("| \(scenario) | \(kind) | " + values.map(String.init).joined(separator: " | ") + " |")
        }
      }
    }
    print("| all | start p50/p90 | " + runs.map { run in
      let start = run.1["start_fraction"] as? [String: Any] ?? [:]
      return "\(text(start["p50"]))/\(text(start["p90"]))"
    }.joined(separator: " | ") + " |")
    print("| all | blind actions | " + runs.map { text($0.1["blind_actions"]) }.joined(separator: " | ") + " |")
  }
}
