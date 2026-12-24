import XCTest
@testable import ImageFlowBookTemplate
@testable import ImageFlowTemplateCompiler

/// What the page that runs a template is served, and what not.
final class DeclarationsPageTests: XCTestCase {
    private var work = URL(fileURLWithPath: "/")
    private var app: URL { work.appendingPathComponent("editor", isDirectory: true) }

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("declarations-page-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("assets/folder.js"), withIntermediateDirectories: true)
        for (name, text) in ["index.html": "<!doctype html>", "assets/render-1.js": "//", "assets/.hidden": "", "../secret": "not for a page"] {
            try Data(text.utf8).write(to: app.appendingPathComponent(name))
        }
    }
    override func tearDown() { try? FileManager.default.removeItem(at: work) }

    private let bundle = TemplateBundle(files: ["template.js": Data("export default 1".utf8), "template.css": Data("a{}".utf8), "asset-é.png": Data([1, 2])],
                                        urls: ["assets/é.png": "asset-é.png"], pictureScopes: ["index.tsx": "ab"], warnings: ["not for the page"])

    private func text(_ answer: DeclarationsPage.Answer?) -> String? {
        guard case .data(let data)? = answer?.body else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func testItIsServedTheBuiltAppAndTheTemplate() throws {
        let page = try XCTUnwrap(DeclarationsPage(bundle, name: "abc", app: app, templateID: "field-\"book"))
        XCTAssertEqual(page.url, "https://render/render/abc?view=declarations")
        let document = try XCTUnwrap(page.answer(page.url))
        XCTAssertEqual(document.body, .file(app.appendingPathComponent("index.html")))
        let policy = try XCTUnwrap(document.headers["content-security-policy"])
        for rule in ["default-src 'none'", "script-src 'self'", "connect-src 'self'", "frame-ancestors 'none'"] { XCTAssertTrue(policy.contains(rule + ";"), policy) }
        XCTAssertEqual(document.headers["x-content-type-options"], "nosniff")
        XCTAssertEqual(page.answer("https://render/assets/render-1.js")?.body, .file(app.appendingPathComponent("assets/render-1.js")))
        XCTAssertEqual(page.answer("https://render/assets/render-1.js")?.headers["content-type"], "text/javascript")

        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(text(page.answer("https://render/render/abc/data"))).utf8)) as? NSDictionary)
        let base = "https://render/render/abc/template/"
        // No styles and no format: what the page is told is as little as it takes.
        XCTAssertEqual(data, ["project": ["title": "", "template": ["id": "field-\"book"], "spreads": []] as NSDictionary, "mode": "edit", "photos": [:] as NSDictionary, "texts": [:] as NSDictionary,
                              "files": [:] as NSDictionary, "template": ["script": base + "template.js", "assets": ["assets/é.png": base + "asset-é.png"], "pictureScopes": ["index.tsx": "ab"]] as NSDictionary])
        XCTAssertEqual(text(page.answer(base + "template.js")), "export default 1")
        XCTAssertEqual(page.answer(base + "asset-%C3%A9.png")?.headers["content-type"], "image/png")
    }

    func testEverythingElseIsRefused() throws {
        let page = try XCTUnwrap(DeclarationsPage(bundle, name: "abc", app: app, templateID: "t"))
        for other in ["https://example.com/", "http://render/render/abc", "https://render:8443/render/abc", "https://me@render/render/abc", "https://render/", "https://render/index.html", "https://render/render/abc/",
                      "https://render/assets/", "https://render/assets/missing.js", "https://render/assets/folder.js", "https://render/assets/.hidden", "https://render/assets/../../secret",
                      "https://render/assets/%2e%2e%2f%2e%2e%2fsecret", "https://render/assets/..%2findex.html", "https://render/assets/render-1.js%0a", "https://render/render/abc/template/..%2F..%2Fsecret",
                      "https://render/render/abc/template/missing.js", "https://render/render/abc/template/%", "https://render/render/another/template/template.js", "https://render/render/abc/photo/1", ""] {
            XCTAssertNil(page.answer(other), other)
        }
    }

    /// As the cache keeps it; the same bundle has the same addresses, which a template may put into its declarations.
    func testItReadsTheFileOfABundle() throws {
        let cache = TemplateBundleCache(folder: work.appendingPathComponent("cache")), file = try cache.store(bundle, templateHash: "hash", compiler: "test")
        let page = try XCTUnwrap(DeclarationsPage(bundle: file, app: app, templateID: "t"))
        XCTAssertEqual(page.url, DeclarationsPage(bundle: file, app: app, templateID: "t")?.url)
        XCTAssertEqual(text(page.answer(page.url.replacingOccurrences(of: "?view=declarations", with: "/template/template.js"))), "export default 1")
        try Data("half".utf8).write(to: file)
        XCTAssertNil(DeclarationsPage(bundle: file, app: app, templateID: "t"))
    }
}
