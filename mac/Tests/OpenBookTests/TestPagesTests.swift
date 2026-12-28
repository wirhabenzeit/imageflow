import ImageFlowOpenBook
import XCTest

/// What a check changes of the pages of a book: without their security policies, and with the probe script for their workers.
final class TestPagesTests: XCTestCase {
    func testServesTheProbeScriptForTheWorkersOfATemplate() throws {
        let probe = NSTemporaryDirectory() + "imageflow-probe.js"
        try "self.probe = 'template-trust';".write(toFile: probe, atomically: true, encoding: .utf8)

        let answer = TestPages.changed("https://render.example/render/abc/template/probe.js?template=xyz", nil, probe: probe)
        let response = try XCTUnwrap(answer)
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.headers["content-type"], "text/javascript")
        guard case .file(let file) = response.body else { return XCTFail("the probe script is a file") }
        XCTAssertEqual(file, probe)
    }

    func testLeavesThePoliciesOutAndTheRestAsItIs() throws {
        let probe = NSTemporaryDirectory() + "imageflow-probe.js"
        try "".write(toFile: probe, atomically: true, encoding: .utf8)

        let withPolicy = HiddenPageResponse(status: 200, headers: ["content-security-policy": "script-src 'none'", "content-type": "text/html"], body: Data("<html></html>".utf8))
        let answer = try XCTUnwrap(TestPages.changed("https://render.example/render/abc/data", withPolicy, probe: probe))
        XCTAssertFalse(answer.headers.keys.contains("content-security-policy"), "the check tries the app's own filter alone")
        XCTAssertEqual(answer.headers["content-type"], "text/html")
        guard case .data(let body) = answer.body else { return XCTFail("the body is unchanged") }
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "<html></html>")

        // A page the probe does not answer, and that had nothing, is refused.
        XCTAssertNil(TestPages.changed("https://render.example/render/abc/missing", nil, probe: probe))
        // Without a probe every answer stays as it is.
        XCTAssertEqual(TestPages.changed("https://render.example/render/abc/data", withPolicy, probe: nil)?.headers, withPolicy.headers)
    }
}
