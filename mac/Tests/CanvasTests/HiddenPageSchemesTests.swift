import XCTest
@testable import ImageFlowPageChannel

/// The rules of `HiddenPageRulesTests` for a page at one of the app's own schemes, as WebKit has them on an iPad.
@MainActor
final class HiddenPageSchemesTests: XCTestCase {
    private let own: Set<String> = ["imageflow-render", "imageflow-editor"], url = "imageflow-render://render/render/abc?view=sheet"

    func testAPageOfTheAppsOwnSchemeKeepsToItsOrigin() throws {
        let rule = try XCTUnwrap(HiddenPageRule(url: url, network: ["https://tiles.example", "https://render", "imageflow-editor://editor"], storesPictures: true, appSchemes: own))
        for allowed in [url, "imageflow-render://render/assets/a.js", "data:image/png;base64,AA", "blob:imageflow-render://render/1"] { XCTAssertEqual(rule.access(allowed, method: "GET"), .own, allowed) }
        XCTAssertEqual(rule.access("https://tiles.example/1.png", method: "GET"), .network)
        for refused in ["https://render/assets/a.js", "http://render/assets/a.js", "file://render/etc/passwd", "file:///etc/passwd", "imageflow-editor://editor/__imageflow/project", "imageflow-editor://render/", "imageflow-render://other/",
                        "imageflow-render://render:80/", "imageflow-render://me@render/", "other://render/"] {
            XCTAssertEqual(rule.access(refused, method: "GET"), .refused, refused)
        }
        let picture = "imageflow-render://render/render/\(UUID().uuidString.lowercased())/picture/" + String(repeating: "a", count: 64)
        XCTAssertEqual([rule.access(picture, method: "PUT"), rule.access(url, method: "PUT"), rule.access(url, method: "POST")], [.own, .refused, .refused])

        XCTAssertTrue(rule.mayNavigate(url, isMainFrame: true))
        for refused in ["https://render/render/def", "imageflow-editor://editor/", "imageflow-editor://render/", "imageflow-render://other/", "data:text/html,x"] { XCTAssertFalse(rule.expect(refused), refused) }
        XCTAssertTrue(rule.expect("imageflow-render://render/render/def"))
        // A page at https stays there as well.
        let web = try XCTUnwrap(HiddenPageRule(url: "https://render/render/abc", appSchemes: own))
        XCTAssertEqual(web.access("imageflow-render://render/render/abc", method: "GET"), .refused)
        XCTAssertFalse(web.expect("imageflow-render://render/render/abc"))
    }

    func testNoOtherSchemeIsTakenForTheAppsOwn() {
        #if os(macOS)
        XCTAssertNil(HiddenPageRule(url: url), "Chromium has none")
        #endif
        XCTAssertNil(HiddenPageRule(url: "imageflow-other://render/", appSchemes: own))
        // Not even one that is named by mistake.
        for scheme in ["http", "file", "data", "javascript", "ws", "other", "imageflowx"] { XCTAssertNil(HiddenPageRule(url: scheme + "://render/", appSchemes: own.union([scheme])), scheme) }
    }

    func testTheEditorLoadsWhatTheAppServesAtItsOwnSchemes() {
        let rule = EditorRequestRule(served: ["imageflow-editor://editor/", url], sites: ReachableSites())
        for url in ["imageflow-editor://editor/__imageflow/project", "imageflow-render://render/assets/a.js", "blob:imageflow-render://render/a"] { XCTAssertTrue(rule.allows(url), url) }
        for url in ["https://editor/", "imageflow-render://editor/", "imageflow-render://render:80/", "imageflow-render://me@render/", "imageflow-other://render/"] { XCTAssertFalse(rule.allows(url), url) }
    }
}
