import XCTest
@testable import ImageFlowBookPages

/// The pages around a book's, at both kinds of addresses: Chromium's `https`, and the app's own schemes for WebKit.
final class PageOriginsTests: XCTestCase {
    private var app: URL!
    override func setUpWithError() throws {
        app = FileManager.default.temporaryDirectory.appendingPathComponent("page-origins-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("assets"), withIntermediateDirectories: true)
        for (name, text) in [("index.html", "<!doctype html><script src=\"/assets/index-1.js\"></script>"), ("sheet-editor.js", "1"), ("assets/index-1.js", "1")] { try Data(text.utf8).write(to: app.appendingPathComponent(name)) }
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: app) }

    func testTheEditorsPagesNameTheOriginOfTheBooksPages() async throws {
        XCTAssertEqual([PageOrigins.https.render, PageOrigins.https.editor], ["https://render", "https://editor"])
        #if os(macOS)
        XCTAssertEqual([BookPageServer.origin, BookPageServer.editorOrigin, EditorPage.url], ["https://render", "https://editor", "https://editor/"])
        #endif
        for (origins, other) in [(PageOrigins.https, PageOrigins.app), (.app, .https)] {
            let server = BookPageServer(app: app, files: nil, store: PageStore(limit: 100, largest: 60, most: 4), origins: origins), page = EditorPage(server, scope: "scope") { Data("{}".utf8) }
            func status(_ url: String, _ upload: BookPageServer.Upload? = nil) async -> Int? { await page.answer(url, upload: upload)?.status }
            let presentation = EditorPage.presentation(from: "a b", origins: origins)
            XCTAssertEqual(presentation, origins.editor + "/presentation?spread=a%20b")
            for url in [origins.editor + "/", presentation] {
                let answer = await page.answer(url)
                XCTAssertEqual(answer?.status, 200, url)
                XCTAssertEqual(answer?.headers["content-security-policy"], "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data: blob: "
                    + "\(origins.render); frame-src \(origins.render); frame-ancestors 'none'; base-uri 'none'; form-action 'none'", url)
            }
            var found = [await status(origins.editor + "/__imageflow/sheet-editor.js"), await status(origins.editor + "/__imageflow/template"), await status(origins.editor + "/assets/index-1.js")]
            XCTAssertEqual(found, [200, 200, 200])
            // What the frames ask for goes on to the book's pages, which have nothing of the editor's.
            found = [await status(origins.render + "/assets/index-1.js"), await status(origins.render + "/__imageflow/template"), await status(origins.editor + "/render/a"), await status(origins.editor + "/", .init(type: "image/png", body: Data([1])))]
            XCTAssertEqual(found, [200, 404, 404, 405])
            for url in [other.editor + "/", other.render + "/assets/index-1.js", "http://editor/", "file://editor/", origins.editor + ":8443/", origins.editor.replacingOccurrences(of: "://", with: "://me@") + "/", "https://editor.example.org/"] {
                let answer = await page.answer(url)
                XCTAssertNil(answer, url)
            }
        }
    }

    func testOnlyTheAppsOwnSchemesAndTwoOriginsWillDo() {
        XCTAssertNotNil(PageOrigins(render: "imageflow://render", editor: "imageflow://editor"))
        for render in ["http://render", "file://render", "data://render", "javascript://render", "evil-imageflow://render", "imageflowx://render", "imageflow-render:render", "https://render/", "https://render:1", "https://me@render",
                       "https://render; script-src *", "https://render\n", "https://editor", ""] {
            XCTAssertNil(PageOrigins(render: render, editor: "https://editor"), render)
        }
    }
}
