import Foundation
import desktop_presence
import flight_recorder
import film_kit
import fluidity_probe
import fluidity_report
import glitch_bench
import glitch_table
import perf_report

let commands: [String: ([String]) throws -> Void] = [
  "perf-report": PerfReport.main,
  "fluidity-probe": FluidityProbe.main,
  "fluidity-report": FluidityReport.main,
  "glitch-bench": GlitchBench.main,
  "glitch-table": GlitchTable.main,
  "flight-recorder": FlightRecorder.main,
  "desktop-presence": DesktopPresence.main,
  "film-kit": FilmKit.main,
]

let arguments = CommandLine.arguments.dropFirst()
guard let name = arguments.first, let command = commands[name] else {
  print("usage: defi-dev COMMAND [ARGS...]\ncommands: \(commands.keys.sorted().joined(separator: ", "))")
  exit(arguments.isEmpty || ["-h", "--help"].contains(arguments.first!) ? 0 : 2)
}
do { try command(Array(arguments.dropFirst())) } catch {
  FileHandle.standardError.write(Data("\(name): \(error)\n".utf8))
  exit(1)
}
