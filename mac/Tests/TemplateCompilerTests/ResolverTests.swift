import Foundation
import XCTest
@testable import ImageFlowTemplateCompiler

/// The rules that need no esbuild, so they hold where none is installed. That they are the service's is for ServiceBundleTests.
final class ResolverTests: XCTestCase {
    private func resolver(_ files: [String], leftOut: [String] = [], links: [String: String?] = [:], manifest: String? = nil) throws -> TemplateResolver {
        var contents = Dictionary(uniqueKeysWithValues: files.map { ($0, Data()) })
        if let manifest { contents["vendor/manifest.json"] = Data(manifest.utf8) }
        let template = TemplateSnapshot(files: contents, leftOut: leftOut, links: links)
        return TemplateResolver(template, dependencies: try SavedDependencies(template))
    }
    private func resolve(_ resolver: TemplateResolver, _ path: String, from file: String = "index.tsx", kind: String = "import-statement") -> TemplateResolver.Module {
        let path = path, importer = TemplateResolver.path(file)
        return resolver.resolve(path, kind: kind, from: .init(path: importer, isFile: true, folder: parent(importer)))
    }
    private func isRefused(_ module: TemplateResolver.Module, _ part: String) -> Bool { if case .refused(let why) = module { return why.contains(part) }; return false }

    func testOnlyTheTemplateItsSavedPackagesAndTheAppCanBeReached() throws {
        let saved = #"{"version":1,"lockfile":"","packages":{},"untyped":[],"licenses":{},"modules":{"tiny":{"js":"modules/m0.js","exports":["default"]}}}"#
        let resolver = try resolver(["index.tsx", "parts/a.ts", "parts/a.css"], leftOut: ["node_modules/", ".git/", "parts/.secret.ts"], links: ["away.ts": nil, "near.ts": "parts/a.ts"], manifest: saved)
        XCTAssertEqual(resolve(resolver, "tiny"), .package("tiny"))
        XCTAssertEqual(resolver.dependencies?.source("tiny"), "export * from \"./vendor/modules/m0.js\";\nexport { default } from \"./vendor/modules/m0.js\";\n")
        XCTAssertEqual(resolve(resolver, "react"), .host("react"))
        XCTAssertEqual(resolve(resolver, "imageflow", from: "parts/a.ts"), .host("imageflow?parts/a.ts"))
        XCTAssertEqual(resolve(resolver, "./parts/a"), .file("parts/a.ts"))
        XCTAssertEqual(resolve(resolver, "./parts/a", kind: "import-rule"), .file("parts/a.css"))
        XCTAssertEqual(resolve(resolver, "../parts/A.js?x", from: "parts/a.ts"), .file("parts/a.ts"))
        XCTAssertEqual(resolve(resolver, "./near"), .file("parts/a.ts"))
        XCTAssertTrue(isRefused(resolve(resolver, "react-dom"), "not in its saved dependency bundle"))
        XCTAssertTrue(isRefused(resolve(resolver, "node:fs"), "Use a relative template import"))
        XCTAssertTrue(isRefused(resolve(resolver, "/etc/hosts"), "Use a relative template import"))
        for path in ["../outside", "./parts/../../project.json", "./away", "../../../../../etc/hosts"] { XCTAssertTrue(isRefused(resolve(resolver, path), "points outside template/."), path) }
        for path in ["./node_modules/x/index.js", "./.git/config", "./parts/.secret"] { XCTAssertTrue(isRefused(resolve(resolver, path), " is "), path) }
        for path in ["./parts", "./parts/b", "./index.tsx/a"] { XCTAssertEqual(resolve(resolver, path), .refused("Could not resolve \"\(path)\"")) }
    }

    func testAnInvalidManifestIsAFaultOfTheTemplate() {
        for text in ["", "{}", #"{"version":2,"lockfile":"","packages":{},"untyped":[],"licenses":{},"modules":{}}"#] {
            XCTAssertThrowsError(try resolver(["index.tsx"], manifest: text)) { XCTAssertEqual(($0 as? TemplateCompileError)?.message, "template/vendor/manifest.json is invalid. Rebuild the template dependencies.") }
        }
    }

    func testPacketsAreReadAsWritten() throws {
        let packet = EsbuildPacket(id: 7, isRequest: false, value: .object(["a": .array([.null, .bool(true), .int(300)]), "ü": .string("é"), "b": .bytes(Data([0, 255]))]))
        let body = Array(packet.encoded.dropFirst(4))
        XCTAssertEqual(Array(packet.encoded.prefix(4)), [UInt8(body.count), 0, 0, 0])
        XCTAssertEqual(EsbuildPacket(body), packet)
        for count in 0..<body.count { XCTAssertNil(EsbuildPacket(Array(body.prefix(count)))) }
    }

    /// An iPad app can take all but the child process: no other file may name what only a Mac has.
    func testOnlyWhatRunsAChildProcessIsTiedToTheMac() throws {
        let sources = repository.appendingPathComponent("mac/Sources/TemplateCompiler")
        for name in try FileManager.default.contentsOfDirectory(atPath: sources.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            if ["ChildProcess.swift", "EsbuildTemplateCompiler.swift", "NativeTypeChecker.swift",
                "ExternalProgram.swift", "NpmInstall.swift", "NpmTemplatePackages.swift", "PackageTypes.swift"].contains(name) { XCTAssertTrue(text.hasPrefix("#if os(macOS)\n") && text.hasSuffix("#endif\n")); continue }
            for line in text.split(separator: "\n") where line.hasPrefix("import ") { XCTAssertTrue(["import Foundation", "import CryptoKit", "import ImageFlowBookCore"].contains(line), "\(name): \(line)") }
            XCTAssertFalse(text.contains("Process()"), name)
        }
    }
}
