// swift-tools-version: 6.0
// `compile` runs on the Mac, `spike` in the iPad simulator (build.sh).
import PackageDescription
let modules: [Target.Dependency] = [.product(name: "ImageFlowPortable", package: "ImageFlowMac")]
let package = Package(name: "ipad-webkit", platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.executable(name: "compile", targets: ["compile"]), .executable(name: "spike", targets: ["spike"])],
    dependencies: [.package(name: "ImageFlowMac", path: "../../mac")],
    targets: [.executableTarget(name: "compile", dependencies: modules, path: "compile"), .executableTarget(name: "spike", dependencies: modules, path: "Sources")],
    swiftLanguageModes: [.v5])
