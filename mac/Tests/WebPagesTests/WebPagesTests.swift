import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageIO
import Network
import WebKit
import XCTest
@testable import ImageFlowWebPages

/// Counts who comes, over TCP and UDP, at one port of this Mac.
private final class Listener: @unchecked Sendable {
    private let lock = NSLock(), queue = DispatchQueue(label: "listener")
    private var tcp: NWListener!, udp: NWListener!, count = 0
    private(set) var port = 0
    var came: Int { lock.withLock { count } }
    func forget() { lock.withLock { count = 0 } }
    init() async throws {
        tcp = try NWListener(using: .tcp)
        try await begin(tcp) { connection in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 9000) { data, _, _, _ in
                guard data != nil else { return }
                connection.send(content: Data("HTTP/1.1 200 OK\r\ncontent-length: 2\r\naccess-control-allow-origin: *\r\nset-cookie: a=b\r\nconnection: close\r\n\r\nhi".utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        port = Int(tcp.port!.rawValue)
        udp = try NWListener(using: .udp, on: tcp.port!)
        try await begin(udp) { _ in }
    }
    private func begin(_ listener: NWListener, _ then: @escaping @Sendable (NWConnection) -> Void) async throws {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.count += 1 }
            connection.start(queue: self.queue)
            then(connection)
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; ready.resume()
                case .failed(let error): listener.stateUpdateHandler = nil; ready.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }
    func end() { tcp.cancel(); udp.cancel() }
}

#if os(macOS)
/// Has the keys, whatever the user of this Mac does meanwhile.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}
#endif

@MainActor
final class WebPagesTests: XCTestCase {
    private nonisolated static let page = PageOrigins.app.render + "/render/book"
    private var host: WebHiddenPages!
    override func setUp() async throws { host = WebHiddenPages(on: WebStage()) }
    override func tearDown() async throws { host.closeAll() }

    /// No security policy comes with it, so that only what is under the pages is left to refuse something.
    private func document(_ body: String = "", type: String = "text/html") -> HiddenPageAnswer {
        { url, _ in
            guard url.hasPrefix(Self.page) else { throw CancellationError() }
            return HiddenPageResponse(status: 200, headers: ["content-type": type], body: Data(("<!doctype html><html><head><style>body { margin: 0 }</style></head><body>" + body + "</body></html>").utf8))
        }
    }
    private func open(_ name: String = "a", _ body: String = "", network: [String] = [], size: CGSize = CGSize(width: 400, height: 300), scale: Double = 2, answer: HiddenPageAnswer? = nil) async throws -> HiddenView {
        let view = try XCTUnwrap(host.openView(name, url: Self.page, network: network, viewport: size, scale: scale, load: { _, _ in throw CancellationError() }, answer: answer ?? document(body)))
        try await view.loaded(timeout: .seconds(20))
        return view
    }

    /// As of two windows, or of two scenes: neither knows of the other's.
    func testThePagesOfOneBookDoNotGoWithThoseOfAnother() async throws {
        let other = WebHiddenPages(on: WebStage())
        let here = try await open("a", "here"), there = try XCTUnwrap(other.openView("a", url: Self.page, network: [], viewport: CGSize(width: 400, height: 300), scale: 1, load: { _, _ in throw CancellationError() }, answer: document("there")))
        try await there.loaded(timeout: .seconds(20))
        other.closeAll()
        XCTAssertTrue(there.isGone)
        XCTAssertFalse(here.isGone)
        let drawn = await here.evaluate("new Promise((done) => requestAnimationFrame(() => done(document.body.textContent)))", timeout: .seconds(10))
        XCTAssertEqual(drawn, HiddenPageReply(value: "here"), "It still gets frames")
    }

    // MARK: Out of a page

    func testNothingLeavesAPageWithoutSites() async throws {
        let listener = try await Listener()
        defer { listener.end() }
        let view = try await open()
        let reply = await view.evaluate("""
            (async () => {
              const at = '127.0.0.1:\(listener.port)', web = 'http://' + at, tried = [];
              const attempt = async (name, work) => { try { await work(); tried.push(name); } catch (error) { tried.push(name + '!'); } };
              const link = (rel) => { const node = document.createElement('link'); node.rel = rel; node.href = web + '/' + rel; node.as = 'script'; document.head.append(node); };
              await attempt('fetch', () => fetch(web, { mode: 'no-cors' }));
              await attempt('beacon', () => navigator.sendBeacon(web + '/beacon', 'x'));
              await attempt('image', () => { new Image().src = web + '/image'; });
              await attempt('socket', () => new WebSocket('ws://' + at));
              await attempt('events', () => new EventSource(web));
              await attempt('worker', () => new Worker(URL.createObjectURL(new Blob([`fetch('${web}/worker', { mode: 'no-cors' })`]))));
              await attempt('style', () => { document.body.style.background = `url(${web}/style)`; });
              for (const rel of ['preconnect', 'dns-prefetch', 'prefetch', 'preload', 'modulepreload', 'stylesheet', 'icon']) await attempt(rel, () => link(rel));
              await attempt('frame', () => { const node = document.createElement('iframe'); node.src = web + '/frame'; document.body.append(node); });
              await attempt('popup', () => open(web + '/popup'));
              await attempt('form', () => { const node = document.createElement('form'); node.action = web + '/form'; document.body.append(node); node.submit(); });
              await attempt('page', () => { location.href = web + '/page'; });
              await new Promise((done) => setTimeout(done, 1500));
              return tried.join(' ');
            })()
            """, timeout: .seconds(20))
        XCTAssertNotNil(reply.value, reply.message ?? "")
        XCTAssertEqual(listener.came, 0, reply.value ?? "")
    }

    func testNoDocumentOfAPageHasWebRTC() async throws {
        let view = try await open()
        let reply = await view.evaluate("""
            (async () => {
              const has = (view) => { try { return names(view); } catch { return 'apart'; } };
              const names = (view) => ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel'].filter((name) => name in view || typeof view[name] !== 'undefined').length;
              const found = [has(window)];
              // At once, before anything of the frame has loaded.
              const blank = document.createElement('iframe');
              document.body.append(blank);
              found.push(has(blank.contentWindow));
              const filled = document.createElement('iframe');
              filled.srcdoc = '<p>a</p>';
              document.body.append(filled);
              found.push(has(filled.contentWindow));
              return found.join();
            })()
            """, timeout: .seconds(10))
        XCTAssertEqual(reply.value, "0,apart,apart", reply.message ?? "")
    }

    /// A site is `http` here only because the test has no certificate.
    func testAPageReachesItsSitesUntilTheyAreTakenAway() async throws {
        let listener = try await Listener(), sites = ReachableSites(), site = "http://127.0.0.1:\(listener.port)"
        defer { listener.end() }
        sites.set([site])
        host.sites = sites
        let view = try await open(network: [site])
        let ask = "fetch('\(site)/a').then((answer) => answer.text(), () => 'refused')"
        let first = await view.evaluate(ask, timeout: .seconds(10))
        XCTAssertEqual(first.value, "hi", first.message ?? "")
        listener.forget()
        sites.set([])
        let second = await view.evaluate(ask, timeout: .seconds(10))
        XCTAssertEqual(second.value, "refused")
        XCTAssertEqual(listener.came, 0)
    }

    func testTheRulesNameASiteAsItsDeclarationMeansIt() {
        func origin(_ text: String) -> [String] { let sites = ReachableSites(); sites.set([text]); return sites.all.flatMap(\.contentRules) }
        XCTAssertEqual(origin("https://tiles.example"), [#"^https://tiles\.example/"#])
        XCTAssertEqual(origin("https://*.tiles.example:8443"), [#"^https://([^/:@?#]+\.)+tiles\.example:8443/"#])
        XCTAssertEqual(origin("http://a.example"), [#"^http://a\.example/"#, #"^https://a\.example/"#])
        XCTAssertTrue(WebWall.source([]).hasPrefix(#"[{"action":{"type":"block"},"trigger":{"url-filter":".*"}}"#))
    }

    // MARK: What the app asks of a page

    func testAPageAnswersWithinItsLimits() async throws {
        let body = document()
        func ask(_ script: String, timeoutMs: Int = 10_000) async -> HiddenPageReply {
            let name = UUID().uuidString
            defer { host.close(name) }
            return await host.open(OpenHiddenPageRequest(page: name, script: script, timeoutMs: timeoutMs, maxLength: 20, url: Self.page)) { try await body($0, $1) }
        }
        let text = await ask("Promise.resolve('é' + location.search.length)"), long = await ask("'x'.repeat(21)"), number = await ask("({})"), thrown = await ask("(() => { throw new Error('no') })()"), slow = await ask("new Promise(() => {})", timeoutMs: 1500)
        XCTAssertEqual(text, HiddenPageReply(value: "é0"))
        XCTAssertEqual(long, .tooLarge)
        XCTAssertEqual(number.failure, HiddenPageReply.failed("").failure)
        XCTAssertTrue(thrown.message?.contains("no") == true, thrown.message ?? "")
        XCTAssertEqual(slow.failure, "timeout")
        let elsewhere = await host.open(OpenHiddenPageRequest(page: "b", script: "''", timeoutMs: 1000, maxLength: 20, url: "https://elsewhere.example/")) { _, _ in throw CancellationError() }
        XCTAssertNotNil(elsewhere.failure)
    }

    func testAViewGoesFromDocumentToDocumentAndKeepsPictures() async throws {
        let kept = Kept(), key = String(repeating: "a", count: 64), book = "00000000-0000-0000-0000-000000000000", first = document("<p id=a>1</p>")
        let view = try await open(answer: { url, upload in
            if let upload { await kept.keep(upload); return HiddenPageResponse(status: 204, headers: [:], body: Data()) }
            return try await first(url, nil)
        })
        XCTAssertFalse(view.navigate(to: "imageflow-editor://editor/"))
        XCTAssertTrue(view.navigate(to: Self.page + "?second"))
        try await view.loaded(timeout: .seconds(10))
        let at = await view.evaluate("location.search", timeout: .seconds(5))
        XCTAssertEqual(at.value, "?second")
        let put = await view.evaluate("fetch('/render/\(book)/picture/\(key)', { method: 'PUT', headers: { 'content-type': 'image/png' }, body: new Uint8Array([1, 0, 255]) }).then((answer) => String(answer.status))", timeout: .seconds(5))
        XCTAssertEqual(put.value, "204", put.message ?? "")
        let uploads = await kept.all
        XCTAssertEqual(uploads.map(\.data), [Data([1, 0, 255])])
        view.close()
        XCTAssertTrue(view.isGone)
        let after = await view.evaluate("''", timeout: .seconds(1))
        XCTAssertEqual(after.failure, "closed")
    }
    private actor Kept { private(set) var all: [HiddenPageUpload] = []; func keep(_ one: HiddenPageUpload) { all.append(one) } }

    func testAPictureHasTheAskedPixelsInSRGB() async throws {
        let view = try await open("a", "<div style='width:200px;height:300px;background:#f00'></div>")
        let png = try await view.capture(CGRect(x: 0, y: 0, width: 400, height: 300), scale: 1.5, timeout: .seconds(10))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil)), image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual([image.width, image.height, image.bitsPerComponent], [1200, 900, 8])
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.sRGB)
        let bytes = try XCTUnwrap(image.dataProvider?.data as Data?), step = image.bitsPerPixel / 8
        func pixel(_ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(bytes[y * image.bytesPerRow + x * step + $0]) } }
        for (found, wanted) in zip(pixel(100, 450) + pixel(1100, 450), [255, 0, 0, 255, 255, 255]) { XCTAssertEqual(found, wanted, accuracy: 2) }
        let jpeg = try await view.capture(CGRect(x: 0, y: 0, width: 400, height: 300), scale: 1, jpegQuality: 80, timeout: .seconds(10))
        XCTAssertEqual(jpeg.prefix(2), Data([0xff, 0xd8]))
    }

    // MARK: The live page

    /// The page's function is only the page's, and a frame that finds the way to the app all the same is not listened to.
    /// The template's frame, and a document that it makes, have no WebRTC here either.
    func testOnlyThePageSpeaksOnTheChannel() async throws {
        let channel = PageChannel(log: { _ in }), editor = PageOrigins.app.editor + "/"
        let page = WebEditorPage(url: editor, frames: PageOrigins.app.render + "/", sites: nil, channel: channel, answer: { url, _ in
            let body = url == editor ? "<script>addEventListener('message', ({ data }) => { window.said = data; })</script><iframe src='\(Self.page)'></iframe>"
                : "<script>webkit.messageHandlers.imageflow.postMessage('x'); const f = document.createElement('iframe'); f.srcdoc = '<p>a</p>'; "
                + "f.onload = () => parent.postMessage([typeof window.__imageflowToApp, typeof RTCPeerConnection, (() => { try { return typeof f.contentWindow.RTCPeerConnection; } catch { return 'apart'; } })()].join(), '*'); document.documentElement.append(f)</script>"
            return HiddenPageResponse(status: 200, headers: ["content-type": "text/html"], body: Data(("<!doctype html>" + body).utf8))
        }, make: { WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), configuration: $0) })
        defer { page.close() }
        var said: String?
        for _ in 0..<100 where said == nil {
            try await Task.sleep(for: .milliseconds(50))
            said = try? await page.evaluate("window.said")
        }
        XCTAssertEqual(said, "undefined,undefined,apart")
        XCTAssertEqual(channel.refused, 1)
        XCTAssertFalse(channel.isConnected)
        let value = try await page.evaluate("Promise.resolve({ a: 1 })")
        XCTAssertEqual(value, #"{"a":1}"#)
    }

    /// What a map needs: frames, though nobody sees the page, and a worker of its own that asks a site.
    func testAPageGetsFramesAndItsWorkersReachItsSites() async throws {
        let listener = try await Listener(), site = "http://127.0.0.1:\(listener.port)"
        defer { listener.end() }
        let view = try await open(network: [site])
        let frames = await view.evaluate("new Promise((done) => { let left = 10; const next = () => { if (left-- > 0) requestAnimationFrame(next); else done('ten'); }; next(); })", timeout: .seconds(5))
        XCTAssertEqual(frames.value, "ten", frames.message ?? "")
        let asked = await view.evaluate("""
            new Promise((done) => {
              const code = "onmessage = async ({ data }) => postMessage(await fetch(data).then((answer) => answer.text(), String))";
              const worker = new Worker(URL.createObjectURL(new Blob([code], { type: 'text/javascript' })));
              worker.onmessage = ({ data }) => done(data);
              worker.onerror = ({ message }) => done('error ' + message);
              worker.postMessage('\(site)/a');
            })
            """, timeout: .seconds(5))
        XCTAssertEqual(asked.value, "hi", asked.message ?? "")
    }

    func testStylesWrapEvenly() {
        func wrapped(_ styles: String) -> String { String(decoding: WebPages.evenlyWrapped(Data(styles.utf8)), as: UTF8.self) }
        XCTAssertEqual(wrapped("p{text-wrap:pretty}h1{ text-wrap-style : pretty !important; color: red }"), "p{text-wrap:auto}h1{ text-wrap-style : auto !important; color: red }")
        XCTAssertEqual(wrapped("p { text-wrap: wrap pretty }"), "p { text-wrap: wrap auto }")
        for same in [".pretty { text-wrap: balance }", "p { text-wrap: nowrap } .pretty { color: red }", "p::before { content: 'pretty' }"] { XCTAssertEqual(wrapped(same), same) }
    }

    #if os(macOS)
    // MARK: A sheet of the canvas

    private static let words = (0..<400).map { ["photo", "a", "mountain", "of", "Wanderung", "fjord,", "1998", "illustrated", "in", "Åre"][($0 * 7 + $0 / 3) % 10] }.joined(separator: " ")
    private func sheet(_ body: String, height: CGFloat = 400) async throws -> (window: NSWindow, view: WebSheetView) {
        let editor = PageOrigins.app.editor + "/"
        let view = WebSheetView(frame: NSRect(x: 0, y: 0, width: 600, height: height), url: editor, frames: PageOrigins.app.render + "/", sites: nil, channel: PageChannel(log: { _ in }), answer: { url, _ in
            if url.hasSuffix("/template.css") { return HiddenPageResponse(status: 200, headers: ["content-type": "text/css"], body: Data("#text { text-wrap: pretty }".utf8)) }
            // Neither the page nor a sheet scrolls (render.css): scroll bars that are always shown, as with a mouse and on the Macs that run the checks, would take from their width.
            let own = "<!doctype html><style>html { overflow: hidden } body { margin: 0; font: 17px/1.4 Georgia } iframe { position: absolute; inset: 0; width: 100%; height: 100%; border: 0 }</style>"
            return HiddenPageResponse(status: 200, headers: ["content-type": "text/html"], body: Data((own + (url == editor ? "<iframe src='\(Self.page)'></iframe><script>addEventListener('message', ({ data }) => { window.said = data; })</script>" : body)).utf8))
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // WebKit draws only in a window that is on the screen. Nobody sees this one.
        window.alphaValue = 0.001
        window.ignoresMouseEvents = true
        window.contentView?.addSubview(view)
        return (window, view)
    }
    /// Until the page says so: a busy Mac takes its time to bring a page up.
    private func wait(for what: String, in view: WebSheetView, _ isSo: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if (try? await view.page.evaluate(isSo)) == "true" { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Not within 10 s: " + what, file: file, line: line)
    }
    private func said(_ view: WebSheetView, _ isIt: (String) -> Bool) async throws -> String? {
        var said: String?
        for _ in 0..<60 {
            said = try? await view.page.evaluate("window.said")
            if let said, isIt(said) { return said }
            try await Task.sleep(for: .milliseconds(50))
        }
        return said
    }

    /// Whatever the zoom of the canvas, the page is as wide as its sheet, and its lines break at the same words.
    func testASheetIsLaidOutTheSameAtEveryZoom() async throws {
        // The styles of the template ask for `text-wrap: pretty`, with which WebKit breaks the lines at other words at each zoom (`WebPages.evenlyWrapped`).
        let body = "<link rel=stylesheet href='/template.css'><div id=text style='width: 437px'>\(Self.words)</div><script>const t = document.querySelector('#text').firstChild, r = document.createRange();"
            + "function lines() { let last, all = []; for (let i = 0; i < t.length; i++) { if (t.data[i - 1] !== ' ') continue; r.setStart(t, i); r.setEnd(t, i + 1); const y = r.getBoundingClientRect().top; if (last !== undefined && y - last > 5) all.push(i); last = y; } return all.join(' '); }"
            + "setInterval(() => parent.postMessage([innerWidth, innerHeight, Math.round(devicePixelRatio * 100) / 100, lines(), Math.round(document.documentElement.getBoundingClientRect().width * 100) / 100].join('|'), '*'), 40)</script>"
        let (window, view) = try await sheet(body)
        defer { view.page.close(); window.close() }
        var lines: Set<String> = [], sizes: Set<String> = [], report: [String] = []
        // As the canvas has them: neither the sheet nor the zoom is a whole number of points.
        var zooms: [(CGFloat, CGFloat)] = [(600, 0.31), (607.37, 1.37), (1103.9, 1.2), (600.4, 3.3)]
        // And where the page is not zoomed out but its picture is shrunk, as before macOS 27 (`leastZoom`), which a newer Mac would not try.
        let least = WebSheetView.leastZoom, shrunk = least < 1 ? zooms.prefix(1) : []
        defer { WebSheetView.leastZoom = least }
        zooms += shrunk
        for (at, (width, scale)) in zooms.enumerated() {
            if at == zooms.count - shrunk.count { WebSheetView.leastZoom = 1 }
            view.frame.size = NSSize(width: width, height: width * 0.50397)
            view.fit(scale: scale)
            XCTAssertEqual(view.bounds.width, 1200, accuracy: 0.01)
            XCTAssertEqual(view.bounds.height, 604, accuracy: 0.01)
            try await Task.sleep(for: .milliseconds(300))
            // What it said before, and what is still on its way, is of another zoom.
            _ = try await view.page.evaluate("window.said = ''")
            try await Task.sleep(for: .milliseconds(100))
            _ = try await view.page.evaluate("window.said = ''")
            let parts = try await said(view) { !$0.isEmpty }?.split(separator: "|").map(String.init) ?? []
            guard parts.count == 5, let height = Double(parts[1]) else { XCTFail("the page says nothing at \(scale)"); continue }
            sizes.insert(parts[0] + ", " + parts[4])
            // In whole points, cut off.
            XCTAssertEqual(height + 0.5, 604, accuracy: view.slack + 0.5)
            // The pictures of a sheet, as its maps, are kept by it: with another number at each zoom every one would be drawn anew.
            XCTAssertEqual(Double(parts[2]), WebEditorPage.screenScale)
            lines.insert(parts[3])
            report.append("\(width) × \(scale)\(WebSheetView.leastZoom == least ? "" : ", shrunk"): " + parts.joined(separator: "|"))
        }
        XCTAssertEqual(sizes, ["1200, 1200"], report.joined(separator: "\n"))
        XCTAssertEqual(lines.count, 1, report.joined(separator: "\n"))
    }

    /// The drawing of before stays, stretched, until the page is drawn at the new zoom: else it is there for some frames in the wrong size.
    func testAZoomIsCoveredUntilThePageIsDrawn() async throws {
        let (window, view) = try await sheet("<body style='background: linear-gradient(90deg, rgb(255, 0, 0) 50%, rgb(0, 0, 255) 50%)'><script>parent.postMessage('here', '*')</script>")
        defer { view.page.close(); window.close() }
        // Before macOS 27 the page is never zoomed out (`leastZoom`), and nothing would be redrawn here: the cover is the same on every Mac, so it is tried without that limit.
        let least = WebSheetView.leastZoom
        defer { WebSheetView.leastZoom = least }
        WebSheetView.leastZoom = 0
        window.orderFrontRegardless()
        view.fit(scale: 1)
        _ = try await said(view) { $0 == "here" }
        try await Task.sleep(for: .milliseconds(300))
        let web = view.page.web
        /// Every change of the zoom that comes within the time, and whether it was covered; and whether the page is bare again at the end.
        func changes(within time: Duration, to target: CGFloat? = nil) async throws -> [Bool] {
            var zoom = web.pageZoom, covered: [Bool] = []
            let seen = web.observe(\.pageZoom) { web, _ in MainActor.assumeIsolated {
                if web.pageZoom != zoom { covered.append(view.cover != nil) }
                zoom = web.pageZoom
            } }
            defer { seen.invalidate() }
            let end = ContinuousClock.now + time
            func isDone() -> Bool { view.cover == nil && (target.map { abs(web.pageZoom - $0) < 0.001 } ?? !covered.isEmpty) }
            while ContinuousClock.now < end, !isDone() { try await Task.sleep(for: .milliseconds(5)) }
            // And nothing comes after it.
            try await Task.sleep(for: .milliseconds(250))
            return covered
        }
        for scale in [1.4, 0.9] as [CGFloat] {
            let before = web.pageZoom
            view.fit(scale: scale)
            XCTAssertEqual(web.pageZoom, before, "not while the zoom may still move")
            // The canvas lays itself out again.
            view.fit(scale: scale)
            let covered = try await changes(within: .milliseconds(3000))
            XCTAssertEqual(covered, [true], "to \(scale)")
            XCTAssertNil(view.cover)
            XCTAssertNotEqual(web.pageZoom, before)
        }
        // Zoomed on before the redraw is done: it ends at the last zoom, with nothing over the page.
        view.fit(scale: 1.6)
        try await Task.sleep(for: .milliseconds(95))
        view.fit(scale: 1.2)
        let backing = window.backingScaleFactor
        _ = try await changes(within: .milliseconds(3000), to: max(WebSheetView.leastZoom, 1.2 * 600 / 1200 / backing))
        XCTAssertNil(view.cover)
        XCTAssertEqual(web.pageZoom, max(WebSheetView.leastZoom, 1.2 * 600 / 1200 / backing), accuracy: 0.001)
        // A WebKit that does not answer in time holds nothing up.
        let patience = WebSheetView.patience
        defer { WebSheetView.patience = patience }
        WebSheetView.patience = 0
        view.fit(scale: 2)
        _ = try await changes(within: .milliseconds(3000), to: max(WebSheetView.leastZoom, 2 * 600 / 1200 / backing))
        XCTAssertNil(view.cover)
        XCTAssertEqual(web.pageZoom, max(WebSheetView.leastZoom, 2 * 600 / 1200 / backing), accuracy: 0.001)
    }

    /// The canvas keeps its preview of a sheet until the page is drawn: it says that a sheet is open before WebKit shows it, and was white for a moment.
    func testASheetIsShownOnlyOnceItIsDrawn() async throws {
        let (window, view) = try await sheet("<script>parent.postMessage('here', '*')</script>")
        defer { view.page.close(); window.close() }
        window.orderFrontRegardless()
        view.fit(scale: 1)
        _ = try await said(view) { $0 == "here" }
        XCTAssertFalse(view.isWaitingToShow, "one that nobody hid, as a presentation, is there from the start")
        let web = view.page.web, lens = try XCTUnwrap(web.superview)
        func shown(within time: Duration) async throws -> Bool {
            let end = ContinuousClock.now + time
            while lens.alphaValue == 0, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
            return lens.alphaValue == 1
        }
        view.setShown(false)
        XCTAssertEqual(lens.alphaValue, 0)
        // A page that takes long to draw what it has now.
        _ = try await view.page.evaluate("void requestAnimationFrame(() => { const end = performance.now() + 300; while (performance.now() < end); window.drawn = true; })")
        view.setShown(true)
        XCTAssertTrue(view.isWaitingToShow)
        let soon = try await shown(within: .milliseconds(3000))
        XCTAssertTrue(soon)
        // Hidden again before it was drawn: the wait of before shows nothing.
        view.setShown(false)
        view.setShown(true)
        view.setShown(false)
        let never = try await shown(within: .milliseconds(1300))
        XCTAssertFalse(never)
        // The canvas is zoomed while it is hidden and while it waits: it comes at that zoom, with nothing over it.
        view.fit(scale: 1.5)
        view.setShown(true)
        let zoomed = try await shown(within: .milliseconds(3000))
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertTrue(zoomed)
        XCTAssertNil(view.cover)
        XCTAssertEqual(web.pageZoom, max(WebSheetView.leastZoom, 1.5 * 600 / 1200 / window.backingScaleFactor), accuracy: 0.001)
    }

    /// A click lands where the canvas shows it, and what is typed is undone in the text, not in the book.
    func testClicksAndTypingInASheet() async throws {
        let (window, view) = try await sheet("<input style='position: absolute; left: 900px; top: 600px; width: 100px'><script>addEventListener('mousedown', (e) => parent.postMessage('at ' + e.clientX + ' ' + e.clientY, '*'));"
            + "addEventListener('input', (e) => parent.postMessage('has ' + e.target.value, '*')); parent.postMessage('here', '*')</script>")
        defer { view.page.close(); window.close() }
        view.fit(scale: 1.4)
        _ = try await said(view) { $0 == "here" }
        try await Task.sleep(for: .milliseconds(200))
        view.click(at: CGPoint(x: 940, y: 610))
        let at = try await said(view) { $0.hasPrefix("at") }
        let place = (at ?? "").split(separator: " ").dropFirst().compactMap { Double($0) }
        XCTAssertEqual(place.count, 2)
        for (found, wanted) in zip(place, [940.0, 610.0]) { XCTAssertEqual(found, wanted, accuracy: 2) }
        let web = view.page.web
        web.insertText("abc")
        let typed = try await said(view) { $0 == "has abc" }
        XCTAssertEqual(typed, "has abc")
        XCTAssertFalse(web.undoManager === window.undoManager)
        XCTAssertFalse(window.undoManager?.canUndo ?? false)
        web.perform(Selector(("undo:")), with: nil)
        let undone = try await said(view) { $0 == "has" || $0 == "has " }
        XCTAssertEqual(undone, "has ")
    }

    /// A click on a text opens a field in a frame of the template's own, which asks for the keys once it is loaded, well after the click.
    func testAFieldThatOpensAfterAClickHasTheKeys() async throws {
        let editor = PageOrigins.app.editor + "/", field = PageOrigins.app.render + "/render/book?view=inline-text"
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = WebSheetView(frame: NSRect(x: 0, y: 0, width: 600, height: 300), url: editor, frames: PageOrigins.app.render + "/", sites: nil, channel: PageChannel(log: { _ in }), answer: { url, _ in
            let body = url == editor ? "<main tabindex=0 style='position: fixed; inset: 0'></main><script>addEventListener('message', ({ data }) => { if (data === 'ready') window.ready = true; else window.said = data; });"
                + "document.querySelector('main').addEventListener('click', () => { const f = document.createElement('iframe'); f.src = '\(field)'; document.body.append(f); }); window.here = true</script>"
                : "<div contenteditable=true>old</div><script>const n = document.querySelector('div'); setTimeout(() => { parent.postMessage('ready', '*'); n.focus(); getSelection().selectAllChildren(n); }, 1200); n.addEventListener('input', () => parent.postMessage('has ' + n.textContent, '*'))</script>"
            return HiddenPageResponse(status: 200, headers: ["content-type": "text/html"], body: Data(("<!doctype html><body>" + body).utf8))
        })
        defer { view.page.close(); window.close() }
        window.contentView?.addSubview(view)
        view.fit(scale: 2)
        // Not after a time that this Mac needs: the page is there before the click, and the field has asked for the keys before anything is typed.
        try await wait(for: "the page", in: view, "window.here === true")
        try await Task.sleep(for: .milliseconds(200))
        view.click(at: CGPoint(x: 900, y: 500))
        try await wait(for: "the field", in: view, "window.ready === true")
        try await Task.sleep(for: .milliseconds(200))
        view.page.web.insertText("new")
        let has = try await said(view) { $0.hasPrefix("has") }
        let state = try? await view.page.evaluate("[document.querySelectorAll('iframe').length + ' frames', 'in ' + document.activeElement?.tagName, document.hasFocus() ? 'has the focus' : 'no focus', window.ready ? 'the field is ready' : 'no field yet'].join(', ')")
        XCTAssertEqual(has, "has new", state ?? "the page does not answer")
    }

    /// A right click on a sheet is the app's, which has its own menu for what is there, although the sheet is drawn by a frame that lies there and takes no clicks.
    func testARightClickOnASheetIsThePages() async throws {
        let editor = PageOrigins.app.editor + "/"
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = WebSheetView(frame: NSRect(x: 0, y: 0, width: 600, height: 300), url: editor, frames: PageOrigins.app.render + "/", sites: nil, channel: PageChannel(log: { _ in }), answer: { url, _ in
            HiddenPageResponse(status: 200, headers: ["content-type": "text/html"], body: Data((url == editor ? "<!doctype html><body><iframe src='\(Self.page)?view=sheet' style='position: fixed; inset: 0; width: 100%; height: 100%; pointer-events: none'></iframe><script>window.said = ''; "
                + "for (const t of ['pointerdown', 'mousedown', 'mouseup', 'contextmenu']) addEventListener(t, (e) => { window.said += t + e.button + ' '; if (t === 'contextmenu') e.preventDefault(); }, true)</script>"
                : "<!doctype html><p>a sheet</p>").utf8))
        })
        defer { view.page.close(); window.close() }
        window.contentView?.addSubview(view)
        view.fit(scale: 2)
        try await Task.sleep(for: .milliseconds(700))
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 20, y: 280), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .rightMouseDown { view.rightMouseDown(with: event) } else { view.rightMouseUp(with: event) }
        }
        try await Task.sleep(for: .milliseconds(500))
        let said = try await view.page.evaluate("window.said")
        XCTAssertEqual(said.map { Set($0.split(separator: " ")) }, ["pointerdown2", "mousedown2", "contextmenu2", "mouseup2"], said ?? "")
    }

    /// Of the page as it is laid out, whatever the zoom.
    func testThePictureOfASheet() async throws {
        let (window, view) = try await sheet("<div style='position: absolute; right: 0; bottom: 0; width: 600px; height: 400px; background: rgb(255, 0, 0)'></div><script>parent.postMessage('here', '*')</script>")
        defer { view.page.close(); window.close() }
        view.fit(scale: 0.7)
        _ = try await said(view) { $0 == "here" }
        try await Task.sleep(for: .milliseconds(200))
        let data = try await view.page.picture(width: 2400)
        let image = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual([image.pixelsWide, image.pixelsHigh], [2400, 1600])
        XCTAssertEqual(try XCTUnwrap(image.colorAt(x: 2300, y: 1500)).redComponent, 1, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(image.colorAt(x: 2300, y: 1500)).greenComponent, 0, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(image.colorAt(x: 1100, y: 1500)).greenComponent, 1, accuracy: 0.02)
    }
    #endif
}
