// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NightWatch",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "NightWatch", targets: ["NightWatch"])],
    targets: [
        .target(name: "NightWatchCore"),
        .executableTarget(name: "NightWatch", dependencies: ["NightWatchCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "NightWatchChecks", dependencies: ["NightWatchCore"], path: "Tests/NightWatchCoreTests")
    ]
)
