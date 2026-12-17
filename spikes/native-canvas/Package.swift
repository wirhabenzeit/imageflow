// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "NativeCanvas",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "NativeCanvas", path: "Sources"),
        .testTarget(name: "CanvasTests", dependencies: ["NativeCanvas"], path: "Tests")
    ]
)
