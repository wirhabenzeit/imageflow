import XCTest
@testable import ImageFlowNavigation

final class NavigationRuleTests: XCTestCase {
    private let page = "http://127.0.0.1:5000/s/secret/?sheet=2"
    private let frames = "http://127.0.0.1:5001/render/0f8b2c1e-1111-2222-3333-444455556666?view=sheet&spread=a"

    private var editor: NavigationRule { NavigationRule(page: page, frames: frames) }

    func testThePageLoadsOnlyWhatTheAppSentItTo() {
        XCTAssertTrue(editor.allows(page, isMainFrame: true))
        XCTAssertTrue(editor.allows(page + "#part", isMainFrame: true))
        for url in ["https://example.com/", "http://example.com/", "http://127.0.0.1:5000/s/secret/?sheet=3",
                    "http://127.0.0.1:5000/s/secret/", "http://127.0.0.1:5001/s/secret/?sheet=2",
                    "http://localhost:5000/s/secret/?sheet=2", "https://127.0.0.1:5000/s/secret/?sheet=2",
                    "http://user@127.0.0.1:5000/s/secret/?sheet=2", "http://127.0.0.1:9/", "about:blank",
                    "data:text/html,x", "blob:http://127.0.0.1:5000/id", "file:///etc/passwd", "mailto:a@b.c", ""] {
            XCTAssertFalse(editor.allows(url, isMainFrame: true), url)
        }
    }

    func testTheAppCanSendThePageElsewhere() {
        let rule = NavigationRule(page: frames)
        let next = "http://127.0.0.1:5001/render/0f8b2c1e-1111-2222-3333-444455556666?view=sheet&spread=b"
        XCTAssertFalse(rule.allows(next, isMainFrame: true))
        rule.page = next
        XCTAssertTrue(rule.allows(next, isMainFrame: true))
        XCTAssertFalse(rule.allows(frames, isMainFrame: true))
    }

    /// Chromium writes `'` as `%27` in a query where JavaScript's encodeURIComponent leaves it.
    func testTheEnginesSpellingOfTheSameURLIsAllowed() {
        let rule = NavigationRule(page: "http://127.0.0.1:5001/render/a?spread=it's%20here")
        XCTAssertTrue(rule.allows("http://127.0.0.1:5001/render/a?spread=it%27s%20here", isMainFrame: true))
    }

    func testFramesLoadRenderViews() {
        for url in ["http://127.0.0.1:5001/render/abc-123", "http://127.0.0.1:5001/render/other-id?view=editor#x",
                    "about:blank", "about:srcdoc", "about:blank#x"] {
            XCTAssertTrue(editor.allows(url, isMainFrame: false), url)
        }
        for url in ["https://example.com/", "http://127.0.0.1:5000/render/abc", "http://127.0.0.1:9/render/abc",
                    "http://localhost:5001/render/abc", page, "http://127.0.0.1:5001/",
                    "http://127.0.0.1:5001/render/abc/", "http://127.0.0.1:5001/render/abc/data",
                    "http://127.0.0.1:5001/render/abc/template/x.svg", "http://127.0.0.1:5001/render/abc%2Fdata",
                    "http://127.0.0.1:5001/render/..", "http://127.0.0.1:5001/assets/index.js",
                    "blob:http://127.0.0.1:5001/id", "data:text/html,x", "about:config", "javascript:1"] {
            XCTAssertFalse(editor.allows(url, isMainFrame: false), url)
        }
    }

    /// The app answers `https://editor/` and `https://render/` in its own process.
    func testThePagesThatTheAppAnswersItself() {
        let own = NavigationRule(page: "https://editor/", frames: "https://render/")
        XCTAssertTrue(own.allows("https://editor/", isMainFrame: true))
        XCTAssertTrue(own.allows("https://render/render/abc-1?view=sheet", isMainFrame: false))
        for url in ["https://render/render/abc-1/data", "https://render:8443/render/abc-1", "https://example.com/render/abc-1", "http://render/render/abc-1"] {
            XCTAssertFalse(own.allows(url, isMainFrame: false), url)
        }
        XCTAssertFalse(own.allows("https://example.com/", isMainFrame: true))
        XCTAssertFalse(NavigationRule(page: "https://example.com/").allows("https://example.com/", isMainFrame: true))
    }

    func testAPreviewPageEmbedsOnlyItsOwnDocuments() {
        let preview = NavigationRule(page: frames)
        XCTAssertTrue(preview.allows("about:blank", isMainFrame: false))
        XCTAssertTrue(preview.allows("blob:http://127.0.0.1:5001/0f8b", isMainFrame: false))
        for url in ["http://127.0.0.1:5001/render/abc", "blob:http://127.0.0.1:5000/0f8b", "blob:https://example.com/0f8b",
                    "blob:null/0f8b", "data:text/html,x", "https://example.com/"] {
            XCTAssertFalse(preview.allows(url, isMainFrame: false), url)
        }
        XCTAssertFalse(preview.allows("blob:http://127.0.0.1:5001/0f8b", isMainFrame: true))
    }
}
