// swift-tools-version: 6.0
// The Mac bench: the app's own CEF sources and the spike's WebKit engine around one book. Vendor/ is filled by run.sh.
import PackageDescription
let vendor = Context.packageDirectory + "/Vendor"
let package = Package(name: "engines", platforms: [.macOS(.v15)],
    dependencies: [.package(name: "ImageFlowMac", path: "Vendor/mac")],
    targets: [
        .target(name: "CEFBridge", path: "Vendor/CEFBridge", sources: ["Bridge.mm"], publicHeadersPath: "include",
                cxxSettings: [.unsafeFlags(["-I\(vendor)/cef", "-fobjc-arc", "-w"])]),
        .executableTarget(name: "bench", dependencies: ["CEFBridge", .product(name: "ImageFlowModules", package: "ImageFlowMac")], path: "Sources",
            swiftSettings: [.unsafeFlags(["-import-objc-header", "\(vendor)/CEFBridge/Bridge.h"])],
            linkerSettings: [.unsafeFlags(["-F\(vendor)/cef/Release", "-framework", "Chromium Embedded Framework", "-lc++"]),
                             .linkedFramework("Metal"), .linkedFramework("IOSurface"), .linkedFramework("QuartzCore"), .linkedFramework("WebKit")]),
    ], swiftLanguageModes: [.v5], cxxLanguageStandard: .cxx20)
