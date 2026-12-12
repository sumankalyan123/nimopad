// swift-tools-version: 6.0
// NimoCore: pure Swift logic (no AppKit). Everything here is unit-tested.
import PackageDescription

let package = Package(
    name: "NimoCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NimoCore", targets: ["NimoCore"])
    ],
    targets: [
        .target(name: "NimoCore"),
        .testTarget(name: "NimoCoreTests", dependencies: ["NimoCore"])
    ]
)
