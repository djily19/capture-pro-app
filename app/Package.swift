// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "CapturePro",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "CapturePro",
            path: "Sources/CapturePro"
        )
    ],
    swiftLanguageModes: [.v5]
)
