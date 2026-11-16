// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AIWatcher",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "AIWatcher", path: "Sources/AIWatcher")
    ]
)
