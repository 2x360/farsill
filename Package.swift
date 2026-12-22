// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "FarsillCore", targets: [
    .target(name: "FarsillCore", path: "Farsill/Core"),
    .testTarget(name: "FarsillCoreTests", dependencies: ["FarsillCore"], path: "Tests")
])
