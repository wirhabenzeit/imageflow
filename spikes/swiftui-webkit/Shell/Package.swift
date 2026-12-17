// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ImageFlowShell",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ImageFlowShell", path: "Sources/ImageFlowShell"),
        // A WKWebView driven over stdin, for running page checks (scripts/check-flow.mjs) in WebKit: flow-webkit.mjs.
        .executableTarget(name: "WebKitPage", path: "Sources/WebKitPage"),
    ]
)
