import Foundation
import XCTest
@testable import ImageFlowTemplateBundles
@testable import ImageFlowTemplateCompiler

let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL

/// The binary the repository's `npm ci` installs, which mac/build.sh puts into the app.
func esbuild() throws -> URL {
    #if arch(arm64)
    let platform = "darwin-arm64"
    #else
    let platform = "darwin-x64"
    #endif
    let binary = repository.appendingPathComponent("node_modules/@esbuild/\(platform)/bin/esbuild")
    guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw XCTSkip("No esbuild in the repository's node_modules (run npm ci).") }
    return binary
}
