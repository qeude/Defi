// swift-tools-version: 6.0
// Developer tools, one `defi-dev` binary; kept out of Defi's own package.
import PackageDescription

let tools = ["perf_report", "fluidity_probe", "fluidity_report", "glitch_bench", "glitch_table", "flight_recorder", "desktop_presence", "film_kit"]

let package = Package(
  name: "defi-dev",
  platforms: [.macOS(.v15)],
  targets: tools.map { .target(name: $0, path: $0) } + [
    .executableTarget(name: "defi-dev", dependencies: tools.map { .target(name: $0) }, path: "defi-dev"),
  ]
)
