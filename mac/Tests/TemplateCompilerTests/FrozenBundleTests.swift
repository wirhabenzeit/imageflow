import CryptoKit
import Foundation
import XCTest
@testable import ImageFlowTemplateBundles
@testable import ImageFlowTemplateCompiler

/// The bundles that the Electron app's `bundleTemplate` made of four templates, written once from its last code on `main` (#794): those of the compatibility books, which never
/// change, and a small one (Fixtures/assets) with what they lack: pictures that nothing imports, drawn pictures in a file of their own, JSON, a stylesheet of a stylesheet and
/// packages that were never saved.
///
/// Fixtures/bundles.json has the digest of each file of a bundle, and Fixtures/assets/bundle the script and the styles of the small one, to see what differs.
/// Another version of esbuild, or a new export of `imageflow` or React, changes every bundle. If the difference is only that,
/// `TEST_RUNNER_IMAGEFLOW_WRITE_BUNDLES=1 npm run test:mac:unit -- -only-testing:TemplateCompilerTests/FrozenBundleTests` writes them again.
final class FrozenBundleTests: XCTestCase {
    private struct Frozen: Codable, Equatable {
        var templateHash: String
        var files, urls, pictureScopes: [String: String]
        var warnings: [String]
    }

    func testTemplatesCompileToTheBundlesOfTheElectronApp() async throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures"), list = fixtures.appendingPathComponent("bundles.json")
        let compiler = EsbuildTemplateCompiler(executable: try esbuild()), frozen = try JSONDecoder().decode([String: Frozen].self, from: Data(contentsOf: list))
        XCTAssertEqual(frozen.count, 4)
        let small = fixtures.appendingPathComponent("assets/bundle"), writes = ProcessInfo.processInfo.environment["IMAGEFLOW_WRITE_BUNDLES"] == "1"
        var made: [String: Frozen] = [:]
        for (book, expected) in frozen {
            let template = try TemplateSnapshot(folder: repository.appendingPathComponent(book + "/template")), bundle = try await compiler.compile(template)
            let found = Frozen(templateHash: try XCTUnwrap(template.templateHash), files: bundle.files.mapValues { hexadecimal(SHA256.hash(data: $0)) }, urls: bundle.urls,
                               pictureScopes: bundle.pictureScopes, warnings: bundle.warnings)
            made[book] = found
            if book.hasSuffix("/assets") {
                for name in ["template.js", "template.css"] {
                    let bytes = try XCTUnwrap(bundle.files[name]), file = small.appendingPathComponent(name)
                    if writes { try bytes.write(to: file) } else { XCTAssertEqual(String(decoding: bytes, as: UTF8.self), try String(contentsOf: file, encoding: .utf8), name) }
                }
            }
            guard !writes else { continue }
            XCTAssertEqual(found.templateHash, expected.templateHash, book)
            XCTAssertEqual(found.files, expected.files, book)
            XCTAssertEqual(found.urls, expected.urls, book)
            XCTAssertEqual(found.pictureScopes, expected.pictureScopes, book)
            XCTAssertEqual(found.warnings, expected.warnings, book)
        }
        if writes {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try (encoder.encode(made) + Data("\n".utf8)).write(to: list)
        }
    }
}
