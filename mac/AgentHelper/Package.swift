// swift-tools-version: 6.2.3
// The program agents start to reach the app (`Contents/Helpers/imageflow-mcp`), a package of its own so that the MCP SDK and what it
// depends on stay out of the app. mac/build.sh builds it with the versions in Package.resolved.
import PackageDescription

let package = Package(
    name: "AgentHelper",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk", exact: "1.0.0"),
        .package(path: ".."),
    ],
    targets: [
        .target(name: "AgentHelper", dependencies: [.product(name: "MCP", package: "swift-sdk"), .product(name: "ImageFlowAgentLink", package: "mac")]),
        .executableTarget(name: "imageflow-mcp", dependencies: ["AgentHelper"]),
        .testTarget(name: "AgentHelperTests", dependencies: ["AgentHelper", .product(name: "MCP", package: "swift-sdk"), .product(name: "ImageFlowAgentLink", package: "mac")]),
    ]
)
