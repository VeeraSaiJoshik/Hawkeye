// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Hawkeye",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "Hawkeye"),
        .testTarget(name: "HawkeyeTests", dependencies: ["Hawkeye"])
    ],
    swiftLanguageModes: [.v5]
)
