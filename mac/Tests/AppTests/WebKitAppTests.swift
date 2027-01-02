#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowLibrary
import ImageFlowOpenBook
import XCTest

/// Books shown with WebKit (`WebKitEngine`), beside the app's own engine: what reads and draws templates then. The live page is that of `WebPagesTests`.
@MainActor
final class WebKitAppTests: AppTestCase {
    /// The library asks each template in WebKit what it declares, and draws in WebKit a picture of one that brings none.
    func testTheTemplatesOfTheLibraryAreReadAndDrawnInWebKit() async throws {
        let engine = WebKitEngine(), pages = engine.makeDeclarationPages()
        XCTAssertFalse(type(of: pages) == type(of: engine.makeHiddenPages()), "What is checked and printed is Chromium's")
        let templates = AppTemplates(folder.appendingPathComponent("settings", isDirectory: true), engine: engine, caches: services.caches, trash: services.trashTemplate), found = await templates.current()
        XCTAssertFalse(found.isEmpty)
        for template in found { XCTAssertNil(template.unavailable, template.id) }
        XCTAssertTrue(found.allSatisfy { !$0.layouts.isEmpty })
        let bare = found.filter { $0.picture == nil && $0.openingSpreads > 0 }.map(\.id)
        try await wait(for: "the pictures of \(bare)") {
            let now = await templates.current()
            return now.filter { bare.contains($0.id) }.allSatisfy { $0.picture != nil }
        }
    }

    /// A page of WebKit is no PDF of the embedded Chromium's.
    func testWebKitPrintsNothing() async throws {
        let parts = BookParts(WebKitEngine())
        XCTAssertNotNil(parts.previews)
        XCTAssertFalse(type(of: try XCTUnwrap(parts.previews)) == type(of: parts.pages))
        let reply = try await XCTUnwrap(parts.previews).print(.init(page: "p", path: "/tmp/p.pdf", timeoutMs: 1000, paperWidthInches: 8, paperHeightInches: 8, scale: 1, preferCSSPageSize: true, printBackground: true))
        XCTAssertNotNil(reply.failure)
    }
}
#endif
