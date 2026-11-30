// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ActiveWork",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ActiveWork",
            path: "Sources/ActiveWork",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
