// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CloutDock",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CloutDock", targets: ["CloutDock"])],
    targets: [
        .executableTarget(name: "CloutDock", path: "Sources/CloutDock"),
        .testTarget(name: "CloutDockTests", dependencies: ["CloutDock"], path: "tests/CloutDockTests")
    ]
)
