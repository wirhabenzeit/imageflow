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
}
