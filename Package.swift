// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "feuz",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "feuz", targets: ["feuz"]),
    ],
    targets: [
        .target(name: "FeuzKit"),
        .executableTarget(name: "feuz", dependencies: ["FeuzKit"]),
        .testTarget(name: "FeuzKitTests", dependencies: ["FeuzKit"]),
    ],
    swiftLanguageModes: [.v5]
)
