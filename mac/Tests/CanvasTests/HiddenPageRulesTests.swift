import XCTest
@testable import ImageFlowCanvas

@MainActor
final class HiddenPageRulesTests: XCTestCase {
    private let url = "https://render/render/abc?view=declarations"

    func testAPageIsOnlyMadeForAnHTTPSURLOnAPlainHost() {
        XCTAssertNotNil(HiddenPageRule(url: url))
        for refused in ["http://render/", "file:///etc/passwd", "data:text/html,x", "about:blank", "chrome://settings",
                        "https://", "https://render:8443/", "https://user@render/", "https://user:secret@render/", ""] {
            XCTAssertNil(HiddenPageRule(url: refused), refused)
        }
    }

    func testAPageMayAskOnlyItsOwnOrigin() throws {
        let rule = try XCTUnwrap(HiddenPageRule(url: url))
        for allowed in [url, "https://render/assets/a.js", "https://render/render/abc/data", "data:image/png;base64,AA",
                        "blob:https://render/1"] {
            XCTAssertTrue(rule.mayRequest(allowed, method: "GET"), allowed)
        }
        for refused in ["http://render/assets/a.js", "https://example.com/", "https://render.example.com/",
                        "https://renderer/", "https://render:8443/", "https://user@render/", "https://example.com@render/",
                        "ws://render/", "wss://render/", "file:///etc/passwd", "http://127.0.0.1:9/", "chrome://version",
                        "ftp://render/"] {
            XCTAssertFalse(rule.mayRequest(refused, method: "GET"), refused)
        }
        for method in ["POST", "PUT", "DELETE", "HEAD", "OPTIONS"] {
            XCTAssertFalse(rule.mayRequest(url, method: method), method)
        }
    }

    func testAPageNavigatesToItsDocumentOnceAndNowhereElse() throws {
        let rule = try XCTUnwrap(HiddenPageRule(url: url))
        XCTAssertFalse(rule.mayNavigate("https://render/", isMainFrame: true))
        XCTAssertFalse(rule.mayNavigate(url, isMainFrame: false), "no frames")
        XCTAssertTrue(rule.mayNavigate(url, isMainFrame: true))
        XCTAssertFalse(rule.mayNavigate(url, isMainFrame: true), "not even a reload")
    }

    func testAJobSettlesOnceWithWhatComesFirst() async {
        let job = HiddenPageJob<Int>()
        job.settle(1)
        job.settle(2)
        let first = await job.value(within: .seconds(1), expired: 3, cancelled: 4)
        XCTAssertEqual(first, 1)

        let late = HiddenPageJob<Int>()
        Task { late.settle(1) }
        let answered = await late.value(within: .seconds(30), expired: 3, cancelled: 4)
        XCTAssertEqual(answered, 1)
    }

    func testAJobPastItsDeadlineExpiresForEveryoneWaiting() async {
        let job = HiddenPageJob<Int>()
        async let other = job.value(cancelled: 4)
        let mine = await job.value(within: .milliseconds(20), expired: 3, cancelled: 4)
        let theirs = await other
        XCTAssertEqual(mine, 3)
        XCTAssertEqual(theirs, 3)
        job.settle(1)
        let after = await job.value(cancelled: 4)
        XCTAssertEqual(after, 3, "an answer after the deadline is not taken")
    }

    func testACancelledWaitSettlesTheJob() async {
        let job = HiddenPageJob<Int>()
        let waiting = Task { await job.value(within: .seconds(30), expired: 3, cancelled: 4) }
        await Task.yield()
        waiting.cancel()
        let value = await waiting.value
        XCTAssertEqual(value, 4)
    }

    func testLimitsStayWithinWhatTheAppGivesAnyJob() {
        XCTAssertEqual(HiddenPageLimits(timeoutMs: 30_000, maxLength: 1024).timeout, .seconds(30))
        XCTAssertEqual(HiddenPageLimits(timeoutMs: 0, maxLength: -1), HiddenPageLimits(timeoutMs: 1, maxLength: 0))
        let largest = HiddenPageLimits(timeoutMs: .max, maxLength: .max)
        XCTAssertEqual(largest.timeout, .seconds(600))
        XCTAssertEqual(largest.maxLength, 64 * 1024 * 1024)
    }

    private func reply(_ result: String, maxLength: Int = 8) -> HiddenPageReply {
        HiddenPageEvaluation.reply(Data(result.utf8), maxLength: maxLength)
    }

    func testAResultIsReadAsTextWithinItsLimit() {
        XCTAssertEqual(reply(#"{"result":{"type":"string","value":"ab"}}"#).value, "ab")
        // Counted as JavaScript counts: an emoji is two code units.
        XCTAssertEqual(reply(#"{"result":{"type":"string","value":"😀"}}"#, maxLength: 2).value, "😀")
        XCTAssertEqual(reply(#"{"result":{"type":"string","value":"😀"}}"#, maxLength: 1).failure, "too-large")
        // What the wrapper answers for a value over the limit.
        XCTAssertEqual(reply(#"{"result":{"type":"number","value":9000000,"description":"9000000"}}"#).failure, "too-large")
        for notText in [#"{"result":{"type":"object","subtype":"null","value":null}}"#, #"{"result":{"type":"undefined"}}"#,
                        #"{}"#, "not JSON"] {
            XCTAssertEqual(reply(notText).failure, "failed", notText)
            XCTAssertNil(reply(notText).value, notText)
        }
        let thrown = reply(#"{"result":{"type":"object","subtype":"error","value":{}},"exceptionDetails":{"text":"Uncaught","exception":{"description":"Error: no"}}}"#)
        XCTAssertEqual(thrown.failure, "failed")
        XCTAssertEqual(thrown.message, "Error: no")
        // What the wrapper answers for a script that threw: the start of the error's text.
        let caught = reply(#"{"result":{"type":"object","value":{"error":"Error: no\n    at <anonymous>:1:7"}}}"#)
        XCTAssertEqual(caught.failure, "failed")
        XCTAssertEqual(caught.message, "Error: no\n    at <anonymous>:1:7")
    }

    func testTheWrappedScriptHoldsTheLimit() {
        let script = HiddenPageEvaluation.wrap("'a' // ends in a comment", maxLength: 7)
        XCTAssertTrue(script.contains("'a' // ends in a comment\n)"), "a trailing comment does not swallow the wrapper")
        XCTAssertTrue(script.contains("value.length <= 7 ? value : value.length"))
        XCTAssertTrue(script.contains("catch (error)") && script.contains(".slice(0, 2000)"), "a thrown error comes back cut short")
        XCTAssertGreaterThanOrEqual(HiddenPageEvaluation.maxBytes(maxLength: 7), 7 * 6)
    }
}
