// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MacFileExplorer",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MacFileExplorer", path: "Sources/MacFileExplorer")
    ]
)
