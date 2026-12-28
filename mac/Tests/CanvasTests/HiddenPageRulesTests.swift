import XCTest
@testable import ImageFlowPageChannel

@MainActor
final class HiddenPageRulesTests: XCTestCase {
    private let url = "https://render/render/abc?view=declarations"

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
        // The page's own host is the app's to answer, whatever the list says.
        XCTAssertEqual(rule.access("https://render/x", method: "GET"), .own)
        XCTAssertEqual(rule.access("https://render/x", method: "POST"), .refused)
        XCTAssertEqual(try XCTUnwrap(HiddenPageRule(url: url)).access("https://tiles.example/", method: "GET"), .refused,
                       "nothing without a list")
    }

    func testAPageThatIsThereLosesTheSitesThatItsBookLoses() throws {
        let sites = ReachableSites(), tile = "https://tiles.example/1.png", other = "https://other.example/"
        sites.set(["https://tiles.example"])
        let rule = try XCTUnwrap(HiddenPageRule(url: url, network: ["https://tiles.example"], sites: sites))
        XCTAssertEqual(rule.access(tile, method: "GET"), .network)
        sites.set([])
        XCTAssertEqual(rule.access(tile, method: "GET"), .refused, "the trust was taken back")
        XCTAssertEqual(rule.reachable, [])
        XCTAssertEqual(rule.access(url, method: "GET"), .own)
        sites.set(["https://tiles.example", "https://other.example"])
        XCTAssertEqual(rule.access(tile, method: "GET"), .network)
        XCTAssertEqual(rule.access(other, method: "GET"), .refused, "it was made without this one")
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

    private func reply(_ result: String, maxLength: Int = 8) -> HiddenPageReply {
        HiddenPageEvaluation.reply(Data(result.utf8), maxLength: maxLength)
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
}
