// swift-tools-version: 6.2

import Foundation
import PackageDescription

private let identity = URL(filePath: Context.packageDirectory).appending(path: "../..").standardizedFileURL.lastPathComponent
  .lowercased().replacing("-", with: "_")

// Links the Swift engine and the Blood one into one binary and compares them. Run ../parity.sh.
let package = Package(
  name: "parity",
  platforms: [.macOS("15.4")],
  dependencies: [.package(name: "Defi", path: "../..")],
  targets: [
    .systemLibrary(name: "CDefi"),
    .executableTarget(
      name: "parity",
      dependencies: [
        "CDefi",
        .product(name: "DefiCore", package: "Defi"),
        .product(name: "DefiConfig", package: "Defi"),
        .product(name: "DefiModel", package: "Defi"),
        .product(name: "DefiRuntime", package: "Defi"),
        .product(name: "DefiIPC", package: "Defi"),
        .product(name: "DefiMacOS", package: "Defi"),
        .product(name: "DefiUI", package: "Defi"),
      ],
      packageAccess: false,
      // The harness reads what Defi keeps to its own package.
      swiftSettings: [.unsafeFlags(["-package-name", identity])],
      linkerSettings: [.unsafeFlags(["-L\(Context.packageDirectory)/../build"])]
    ),
  ]
)
