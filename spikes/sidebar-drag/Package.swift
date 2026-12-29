// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SidebarDrag",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "ImageFlowMac", path: "../../mac")],
    targets: [
        // The app's own list stands beside the prototype, to compare the two.
        .executableTarget(name: "SidebarDrag", dependencies: [.product(name: "ImageFlowModules", package: "ImageFlowMac")]),
    ],
    swiftLanguageModes: [.v5]
)
