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
            XCTAssertEqual(rule.access(allowed, method: "GET"), .own, allowed)
        }
        for refused in ["http://render/assets/a.js", "https://example.com/", "https://render.example.com/",
                        "https://renderer/", "https://render:8443/", "https://user@render/", "https://example.com@render/",
                        "ws://render/", "wss://render/", "file:///etc/passwd", "http://127.0.0.1:9/", "chrome://version",
                        "ftp://render/"] {
            XCTAssertEqual(rule.access(refused, method: "GET"), .refused, refused)
        }
        for method in ["POST", "PUT", "DELETE", "HEAD", "OPTIONS"] {
            XCTAssertEqual(rule.access(url, method: method), .refused, method)
        }
    }

    func testAPageReachesTheOriginsItWasGivenAndNoOthers() throws {
        let rule = try XCTUnwrap(HiddenPageRule(url: url, network: [
            "https://tiles.example", "https://*.maps.example", "http://localhost:8080", "https://render",
        ]))
        for reached in ["https://tiles.example/1/2.png", "https://tiles.example:443/x", "https://TILES.example/",
                        "https://a.maps.example/", "https://a.b.maps.example/", "http://localhost:8080/",
                        "https://localhost:8080/"] {
            XCTAssertEqual(rule.access(reached, method: "GET"), .network, reached)
        }
        XCTAssertEqual(rule.access("https://tiles.example/", method: "POST"), .network, "as a policy source allows")
        for refused in ["http://tiles.example/", "https://tiles.example:8443/", "https://user@tiles.example/",
                        "https://tiles.example.org/", "https://eviltiles.example/", "https://maps.example/",
                        "https://amaps.example/", "http://localhost/", "http://localhost:8081/", "http://127.0.0.1:8080/",
                        "wss://tiles.example/", "ws://localhost:8080/", "ftp://tiles.example/"] {
            XCTAssertEqual(rule.access(refused, method: "GET"), .refused, refused)
        }
        // The page's own host is the service's to answer, whatever the list says.
        XCTAssertEqual(rule.access("https://render/x", method: "GET"), .own)
        XCTAssertEqual(rule.access("https://render/x", method: "POST"), .refused)
        XCTAssertEqual(try XCTUnwrap(HiddenPageRule(url: url)).access("https://tiles.example/", method: "GET"), .refused,
                       "nothing without a list")
    }

    func testAnEntryThatIsNoOriginAllowsNothing() {
        for entry in ["", "*", "https://*", "https://a.example/path", "https://a.example; x", "ws://a.example",
                      "https://user@a.example", "https://a.example\n", "HTTPS://a.example", "https://[::1]"] {
            XCTAssertNil(HiddenPageOrigin(entry), entry)
        }
    }

    func testTheProxyIsNowhereButForTheAllowedOrigins() throws {
        XCTAssertEqual(HiddenPageProxy([]), .fixed(bypass: "<-loopback>"))
        let origins = try ["https://*.maps.example", "http://localhost:8080"].map { try XCTUnwrap(HiddenPageOrigin($0)) }
        let direct = HiddenPageProxy(origins)
        XCTAssertEqual(direct, .fixed(bypass: "<-loopback>;https://*.maps.example:443;http://localhost:8080;https://localhost:8080"))
        XCTAssertEqual(direct.preference["server"], "127.0.0.1:9")
        // Where the system sends one origin through a proxy, a script says so, and still sends the rest nowhere.
        let routed = HiddenPageProxy(origins) { $0.host == "maps.example" ? "PROXY proxy.example:3128" : nil }
        guard case .script(let script) = routed else { return XCTFail("\(routed)") }
        XCTAssertTrue(script.contains(#"["maps.example",true,"PROXY proxy.example:3128"]"#))
        XCTAssertTrue(script.contains(#"["localhost",false,"DIRECT"]"#))
        XCTAssertTrue(script.contains(#"return "PROXY 127.0.0.1:9";"#))
        XCTAssertEqual(routed.preference["mode"], "pac_script")
        // A route that could break out of the script's string is not written into it.
        guard case .script(let safe) = HiddenPageProxy(origins, route: { _ in "PROXY \"];evil()//" }) else { return XCTFail() }
        XCTAssertFalse(safe.contains("evil"))
    }

    func testOnlyAnOriginOnThisMachineOrNetworkAsksForIt() throws {
        for local in ["http://localhost", "https://a.localhost", "https://printer.local", "http://127.0.0.1:8080",
                      "https://10.1.2.3", "https://192.168.0.4", "https://172.31.0.1", "https://169.254.1.1"] {
            XCTAssertTrue(try XCTUnwrap(HiddenPageOrigin(local)).isLocal, local)
        }
        for other in ["https://tiles.example", "https://localhost.example", "https://8.8.8.8", "https://172.32.0.1",
                      "https://10.example", "https://127.0.0.1.example"] {
            XCTAssertFalse(try XCTUnwrap(HiddenPageOrigin(other)).isLocal, other)
        }
    }

    func testRequestLimits() {
        XCTAssertEqual(HiddenPageRule.requestLimit(nil), 5000)
        XCTAssertEqual(HiddenPageRule.requestLimit(100_000), 100_000)
        XCTAssertEqual(HiddenPageRule.requestLimit(.max), 200_000)
        XCTAssertEqual(HiddenPageRule.requestLimit(-1), 0)
    }

    func testAPageIsPrintedOnlyToANewPDFInTheServicesFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("print-" + UUID().uuidString)
        let folder = root.appendingPathComponent("pages")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("there.pdf"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.pdf"),
                                                   withDestinationURL: root.appendingPathComponent("elsewhere.pdf"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("out"), withDestinationURL: root)
        let path = folder.path
        XCTAssertTrue(HiddenPagePrintPath.allows(path + "/a-1_b.pdf", in: path))
        for refused in ["/a.txt", "/.pdf", "/.hidden.pdf", "/there.pdf", "/link.pdf", "/sub/a.pdf", "/out/a.pdf",
                        "/../a.pdf", "/sub/../a.pdf", "/./a.pdf", "/missing/a.pdf", "/a.pdf\n"] {
            XCTAssertFalse(HiddenPagePrintPath.allows(path + refused, in: path), refused)
        }
        XCTAssertFalse(HiddenPagePrintPath.allows(root.path + "/a.pdf", in: path))
        XCTAssertFalse(HiddenPagePrintPath.allows("a.pdf", in: path))
        XCTAssertFalse(HiddenPagePrintPath.allows(path + "/a.pdf", in: nil), "no folder was named")
    }

    func testAPrintedPageIsSandboxedFromPrintingItself() {
        let sandbox = "sandbox allow-scripts allow-same-origin"
        XCTAssertEqual(HiddenPageRule.unableToPrintItself(["content-type": "text/html"]),
                       ["content-type": "text/html", "content-security-policy": sandbox])
        XCTAssertEqual(HiddenPageRule.unableToPrintItself(["Content-Security-Policy": "default-src 'none'"]),
                       ["Content-Security-Policy": "default-src 'none', " + sandbox])
    }

    func testAPageNavigatesToItsDocumentOnceAndNowhereElse() throws {
        let rule = try XCTUnwrap(HiddenPageRule(url: url))
        XCTAssertFalse(rule.mayNavigate("https://render/", isMainFrame: true))
        XCTAssertFalse(rule.mayNavigate(url, isMainFrame: false), "no frames")
        XCTAssertTrue(rule.mayNavigate(url, isMainFrame: true))
        XCTAssertFalse(rule.mayNavigate(url, isMainFrame: true), "not even a reload")
    }

    func testOnlyAPreviewsPageStoresAndOnlyPicturesOfARender() throws {
        let render = "https://render/render/0f0f0f0f-0000-4000-8000-000000000000"
        let digest = String(repeating: "ab", count: 32)
        let preview = try XCTUnwrap(HiddenPageRule(url: url, storesPictures: true))
        for kind in ["picture", "place"] {
            XCTAssertEqual(preview.access("\(render)/\(kind)/\(digest)", method: "PUT"), .own, kind)
        }
        let plain = try XCTUnwrap(HiddenPageRule(url: url))
        XCTAssertEqual(plain.access("\(render)/picture/\(digest)", method: "PUT"), .refused, "a check or export page")
        for refused in ["\(render)/data", "\(render)/picture/abc", "\(render)/picture/\(digest)/x",
                        "\(render)/picture/\(digest)%0A", "https://example.com/render/abc/picture/\(digest)"] {
            XCTAssertEqual(preview.access(refused, method: "PUT"), .refused, refused)
        }
        for method in ["POST", "DELETE", "OPTIONS"] {
            XCTAssertEqual(preview.access("\(render)/picture/\(digest)", method: method), .refused, method)
        }
    }

    /// A preview's page is reused: the app sends it on, and it still goes nowhere by itself.
    func testAReusedPageGoesOnlyWhereTheAppSendsItAndOnce() throws {
        let rule = try XCTUnwrap(HiddenPageRule(url: url))
        let next = "https://render/render/def?view=sheet&spread=two"
        XCTAssertTrue(rule.mayNavigate(url, isMainFrame: true))
        XCTAssertFalse(rule.mayNavigate(next, isMainFrame: true), "not before the app asks")
        XCTAssertTrue(rule.expect(next))
        XCTAssertFalse(rule.mayNavigate(url, isMainFrame: true), "the document it left is stale")
        XCTAssertFalse(rule.mayNavigate(next, isMainFrame: false), "no frames")
        XCTAssertTrue(rule.mayNavigate(next, isMainFrame: true))
        XCTAssertFalse(rule.mayNavigate(next, isMainFrame: true), "not even a reload")
        for refused in ["https://example.com/", "http://render/render/def", "data:text/html,x"] {
            XCTAssertFalse(rule.expect(refused), refused)
            XCTAssertFalse(rule.mayNavigate(refused, isMainFrame: true), refused)
        }
        // A later address replaces one the page has not gone to yet.
        XCTAssertTrue(rule.expect(url))
        XCTAssertTrue(rule.expect(next))
        XCTAssertFalse(rule.mayNavigate(url, isMainFrame: true))
        XCTAssertTrue(rule.mayNavigate(next, isMainFrame: true))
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

    func testTheEditorLoadsWhatTheAppServesAndTheSitesOfNow() {
        let sites = ReachableSites()
        let rule = EditorRequestRule(served: ["http://127.0.0.1:5001/secret/", "http://localhost:5002/render/a?view=sheet"], sites: sites)
        for url in ["http://127.0.0.1:5001/assets/a.js", "http://localhost:5002/render/b/data", "data:text/plain,a", "blob:http://localhost:5002/a", "about:blank"] {
            XCTAssertTrue(rule.allows(url), url)
        }
        let tile = "https://a.tiles.example/1.png"
        for url in [tile, "http://127.0.0.1:5003/", "https://127.0.0.1:5001/", "http://127.0.0.1:5001.away.example/", "http://user@127.0.0.1:5001/", "file:///etc/hosts", "ws://127.0.0.1:5001/", "no url"] {
            XCTAssertFalse(rule.allows(url), url)
        }
        sites.set(["https://*.tiles.example"])
        XCTAssertTrue(rule.allows(tile), "the user has allowed it meanwhile")
        XCTAssertFalse(rule.allows("https://other.example/"))
        XCTAssertFalse(rule.allows("http://a.tiles.example/1.png"))
        XCTAssertEqual(sites.among(["https://other.example", "https://*.tiles.example"]), ["https://*.tiles.example"])
        sites.set([])
        XCTAssertFalse(rule.allows(tile))
    }

    func testTheEditorsProxyLeadsToWhatTheAppServesAndTheSitesOfNow() {
        let sites = ReachableSites(), served = ["http://127.0.0.1:5001/secret/", "http://localhost:5002/render/a?view=sheet"]
        let own = "<-loopback>;http://127.0.0.1:5001;http://localhost:5002"
        XCTAssertEqual(sites.proxy(served: served), .fixed(bypass: own))
        var heard: [HiddenPageProxy] = []
        sites.follow {
            heard.append(sites.proxy(served: served))
            return heard.count < 2
        }
        sites.set(["https://tiles.example"])
        sites.set([])
        sites.set(["https://tiles.example"])
        XCTAssertEqual(heard, [.fixed(bypass: own + ";https://tiles.example:443"), .fixed(bypass: own)], "until it wants to hear no more")
        guard case .script(let script) = sites.proxy(served: served, route: { _ in "PROXY proxy.example:3128" }) else { return XCTFail("no script") }
        XCTAssertTrue(script.contains(#"["http://127.0.0.1:5001/","http://localhost:5002/"]"#))
        XCTAssertTrue(script.contains(#"["tiles.example",false,"PROXY proxy.example:3128"]"#))
    }

    func testTheWrappedScriptHoldsTheLimit() {
        let script = HiddenPageEvaluation.wrap("'a' // ends in a comment", maxLength: 7)
        XCTAssertTrue(script.contains("'a' // ends in a comment\n)"), "a trailing comment does not swallow the wrapper")
        XCTAssertTrue(script.contains("value.length <= 7 ? value : value.length"))
        XCTAssertTrue(script.contains("catch (error)") && script.contains(".slice(0, 2000)"), "a thrown error comes back cut short")
        XCTAssertGreaterThanOrEqual(HiddenPageEvaluation.maxBytes(maxLength: 7), 7 * 6)
    }
}
