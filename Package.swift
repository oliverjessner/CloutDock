// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CloutDock",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CloutDock", targets: ["CloutDock"])],
    targets: [
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .executableTarget(name: "CloutDock", dependencies: ["CSQLite"], path: "Sources/CloutDock", resources: [.copy("BrandAssets"), .process("Localization")]),
        .testTarget(name: "CloutDockTests", dependencies: ["CloutDock", "CSQLite"], path: "tests/CloutDockTests")
    ]
)
