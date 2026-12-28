import ImageFlowOpenBook
import XCTest

/// What a check changes of the pages of a book: without their security policies, and with the probe script for their workers.
final class TestPagesTests: XCTestCase {
    /// Turns the check mode on, as `mac/checks/run.mjs` does, before anything has asked for it.
    private func beAsked(to probe: String) {
        setenv("IMAGEFLOW_TEST_CONTROL", "1", 1)
        setenv("IMAGEFLOW_TEST_PROBE", probe, 1)
    }

    func testServesTheProbeScriptForTheWorkersOfATemplate() throws {
        let probe = NSTemporaryDirectory() + "imageflow-probe.js"
        try "self.probe = 'template-trust';".write(toFile: probe, atomically: true, encoding: .utf8)
        beAsked(to: probe)

        let answer = TestPages.changed("https://render.example/render/abc/template/probe.js?template=xyz", nil)
        let response = try XCTUnwrap(answer)
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.headers["content-type"], "text/javascript")
        guard case .file(let file) = response.body else { return XCTFail("the probe script is a file") }
        XCTAssertEqual(file, probe)
    }

    func testLeavesThePoliciesOutAndTheRestAsItIs() throws {
        let probe = NSTemporaryDirectory() + "imageflow-probe.js"
        try "".write(toFile: probe, atomically: true, encoding: .utf8)
        beAsked(to: probe)

        let withPolicy = HiddenPageResponse(status: 200, headers: ["content-security-policy": "script-src 'none'", "content-type": "text/html"], body: Data("<html></html>".utf8))
        let answer = try XCTUnwrap(TestPages.changed("https://render.example/render/abc/data", withPolicy))
        XCTAssertFalse(answer.headers.keys.contains("content-security-policy"), "the check tries the app's own filter alone")
        XCTAssertEqual(answer.headers["content-type"], "text/html")
        guard case .data(let body) = answer.body else { return XCTFail("the body is unchanged") }
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "<html></html>")

        // A page the probe does not answer, and that had nothing, is refused.
        XCTAssertNil(TestPages.changed("https://render.example/render/abc/missing", nil))
    }
}
