import XCTest
import Foundation

/// The core has to run wherever Swift and Foundation do, an iPad included (docs/decisions/0018-native-app-swift-session.md).
final class PortabilityTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/BookCore")

    /// What in a source file would tie the core to the Mac, or to a part of the app.
    static func problems(in source: String) -> [String] {
        source.split { $0.isNewline || $0 == ";" }.compactMap { line in
            let words = line.split { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "@" && $0 != "#" && $0 != "/" }.map(String.init)
            if words.first?.hasPrefix("//") == true { return nil }
            // Only attributes and an access level stand before it: anywhere else it is a word of a text.
            let before = ["public", "package", "internal", "fileprivate", "private"]
            if let at = words.firstIndex(of: "import"), words[..<at].allSatisfy({ $0.hasPrefix("@") || before.contains($0) }) {
                // `import Foundation`, also as `@preconcurrency import` or `import struct Foundation.Data`.
                let kinds = ["struct", "class", "enum", "protocol", "typealias", "func", "var", "let"]
                let module = words[(at + 1)...].first { !kinds.contains($0) }
                return module == "Foundation" ? nil : String(line)
            }
            return words.contains { ["#if", "canImport", "Process", "NSWorkspace", "FileManager", "UserDefaults", "Bundle"].contains($0) } ? String(line) : nil
        }
    }

    func testTheCoreImportsFoundationOnly() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 40)
        for file in files { XCTAssertEqual(Self.problems(in: try String(contentsOf: file, encoding: .utf8)), [], file.lastPathComponent) }
        // Its target has no dependency either.
        let package = try String(contentsOf: Self.sources.appendingPathComponent("../../Package.swift").standardizedFileURL, encoding: .utf8)
        XCTAssertTrue(package.contains(#".target(name: "ImageFlowBookCore", path: "Sources/BookCore"),"#))
    }
    func testTheCheckFindsAnImport() {
        for line in ["import AppKit", "  import CoreServices", "@preconcurrency import AppKit", "import struct CoreGraphics.CGRect", "@testable import ImageFlowBook", "import class AppKit.NSImage", "public import AppKit", "#if os(macOS)", "let p = Process()", "import Foundation; import AppKit"] {
            XCTAssertFalse(Self.problems(in: "import Foundation\n" + line).isEmpty, line)
        }
        XCTAssertEqual(Self.problems(in: "import Foundation\nimport struct Foundation.Data\n// import AppKit\nlet important = 1\nlet words = \"nothing to import\""), [])
    }

    /// The same sources for an iPad: compiled as far as their types, which takes seconds. Only in the full run, and left out where no iOS SDK is installed.
    func testTheCoreCompilesForIOS() throws {
        try XCTSkipUnless(isFullRun, "IMAGEFLOW_FULL_TESTS=1 compiles it")
        func run(_ arguments: [String]) throws -> (status: Int32, output: String) {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return (process.terminationStatus, output)
        }
        let sdk = try run(["--sdk", "iphonesimulator", "--show-sdk-path"])
        guard sdk.status == 0, let path = sdk.output.split(separator: "\n").last(where: { $0.hasPrefix("/") }) else { throw XCTSkip("No iOS SDK is installed.") }
        let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)).compactMap { ($0 as? URL)?.path }.filter { $0.hasSuffix(".swift") }
        let check = try run(["swiftc", "-typecheck", "-module-name", "ImageFlowBookCore", "-swift-version", "5", "-target", "arm64-apple-ios16.0-simulator", "-sdk", String(path)] + files)
        XCTAssertEqual(check.status, 0, check.output)
    }
}
