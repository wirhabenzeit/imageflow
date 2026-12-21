// swift-tools-version: 5.9
// The canvas and sidebar build as a library here so they can be unit tested with `swift test`.
// The app itself (with its CEF or WebKit editor) is built by build.sh.
import PackageDescription

let package = Package(
    name: "ImageFlowMac",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "ImageFlowCanvas", path: "Sources", sources: ["Protocol", "Canvas", "Sidebar", "Assets", "Inspector", "Photos"]),
        .target(name: "ImageFlowDocument", path: "Sources/App", sources: ["DocumentCoordinator.swift", "ServiceRestart.swift"]),
        .target(name: "ImageFlowNavigation", path: "Sources/Navigation"),
        .testTarget(name: "CanvasTests", dependencies: ["ImageFlowCanvas"], path: "Tests/CanvasTests"),
        .testTarget(name: "PhotosTests", dependencies: ["ImageFlowCanvas"], path: "Tests/PhotosTests"),
        .testTarget(name: "DocumentTests", dependencies: ["ImageFlowDocument"], path: "Tests/DocumentTests"),
        .testTarget(name: "NavigationTests", dependencies: ["ImageFlowNavigation"], path: "Tests/NavigationTests"),
    ]
)
