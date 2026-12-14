// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Notchling",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Notchling",
            path: "Sources/Notchling"
        )
    ]
)
