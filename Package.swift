// swift-tools-version: 6.0

import Foundation
import PackageDescription

// Standalone CLT ships the interop library outside the default linker paths.
let developer =
  ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? "/Library/Developer/CommandLineTools"
let interop = developer + "/Library/Developer/usr/lib"
let testLinker: [LinkerSetting] =
  FileManager.default.fileExists(atPath: interop + "/lib_TestingInterop.dylib")
  ? [.unsafeFlags(["-L" + interop, "-Xlinker", "-rpath", "-Xlinker", interop])] : []

let package = Package(
  name: "Flit",
  platforms: [.macOS(.v14)],
  dependencies: [.package(url: "https://github.com/swiftlang/swift-testing.git", exact: "6.3.2")],
  targets: [
    .executableTarget(name: "Flit"),
    .testTarget(
      name: "FlitTests",
      dependencies: ["Flit", .product(name: "Testing", package: "swift-testing")],
      linkerSettings: testLinker),
  ]
)
