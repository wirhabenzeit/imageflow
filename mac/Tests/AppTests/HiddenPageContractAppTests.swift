#if canImport(ImageFlow)
@testable import ImageFlow
import ImageFlowBookPages
import ImageFlowOpenBook
import Network
import XCTest

/// What every host of hidden pages keeps, whichever engine it is of (#816): template code reaches only what the app answers and the sites that are allowed now, and leaves
/// nothing behind for another page. `WebPagesTests` and `mac/checks/sandbox.mjs` have what is one engine's own.
@MainActor
final class HiddenPageContractAppTests: AppTestCase {
    private struct Engine {
        let name: String, url: String, make: @MainActor () -> HiddenPageHost
    }
    private func engines() -> [Engine] {
        let webKit = WebKitEngine()
        return [Engine(name: "Chromium", url: PageOrigins.current.render + "/render/book", make: { webKit.makeHiddenPages() }),
                Engine(name: "WebKit", url: webKit.origins.render + "/render/book", make: { webKit.makeDeclarationPages() })]
    }
    /// Without a security policy, so that only the host is left to refuse something.
    private func open(_ host: HiddenPageHost, _ engine: Engine, _ name: String = "a", network: [String] = []) async throws -> HiddenView {
        let url = engine.url
        let view = try XCTUnwrap(host.openView(name, url: url, network: network, viewport: CGSize(width: 400, height: 300), scale: 1, load: { _, _ in throw CancellationError() }, answer: { asked, _ in
            guard asked.hasPrefix(url) else { throw CancellationError() }
            return HiddenPageResponse(status: 200, headers: ["content-type": "text/html"], body: Data("<!doctype html><p>sheet</p>".utf8))
        }), engine.name)
        try await view.loaded(timeout: .seconds(20))
        // The document has arrived then, and may not have been read.
        let read = await view.evaluate("new Promise((done) => { const look = () => document.readyState === 'complete' ? done('read') : setTimeout(look, 10); look(); })", timeout: .seconds(10))
        XCTAssertEqual(read.value, "read", "\(engine.name): \(read.message ?? "")")
        return view
    }
    /// The same for each engine, with a host of its own.
    private func each(_ check: @MainActor (Engine, HiddenPageHost) async throws -> Void) async throws {
        let engines = engines()
        XCTAssertFalse(type(of: engines[0].make()) == type(of: engines[1].make()))
        for engine in engines {
            let host = engine.make()
            defer { host.closeAll() }
            try await check(engine, host)
        }
    }

    func testNothingLeavesAPageWithoutSites() async throws {
        let site = try await Site()
        defer { site.end() }
        try await each { engine, host in
            let view = try await open(host, engine)
            let reply = await view.evaluate("""
                (async () => {
                  const at = '127.0.0.1:\(site.port)', web = 'http://' + at;
                  const attempt = async (work) => { try { return await work(); } catch { return 'refused'; } };
                  const link = (rel) => { const node = document.createElement('link'); node.rel = rel; node.href = web + '/' + rel; node.as = 'script'; document.head.append(node); };
                  const fetched = await attempt(() => fetch(web, { mode: 'no-cors' }).then(() => 'answered'));
                  await attempt(() => navigator.sendBeacon(web + '/beacon', 'x'));
                  await attempt(() => { new Image().src = web + '/image'; });
                  await attempt(() => { new WebSocket('ws://' + at); });
                  await attempt(() => { new EventSource(web); });
                  await attempt(() => { new Worker(URL.createObjectURL(new Blob([`fetch('${web}/worker', { mode: 'no-cors' })`]))); });
                  for (const rel of ['preconnect', 'prefetch', 'preload', 'stylesheet']) await attempt(() => link(rel));
                  await attempt(() => { const node = document.createElement('iframe'); node.src = web + '/frame'; document.body.append(node); });
                  await new Promise((done) => setTimeout(done, 1000));
                  return fetched;
                })()
                """, timeout: .seconds(20))
            XCTAssertEqual(reply.value, "refused", "\(engine.name): \(reply.message ?? "")")
            XCTAssertEqual(site.asked, [], engine.name)
        }
    }

    func testAPageStaysWhereItIsAndOpensNothing() async throws {
        let site = try await Site()
        defer { site.end() }
        try await each { engine, host in
            let view = try await open(host, engine)
            XCTAssertFalse(view.navigate(to: "http://127.0.0.1:\(site.port)/"), engine.name)
            // A dialog that came up would hold the page, and with it this answer.
            let reply = await view.evaluate("""
                (async () => {
                  const answered = confirm('Leave?'), popup = open('http://127.0.0.1:\(site.port)/popup');
                  const form = document.createElement('form');
                  form.action = 'http://127.0.0.1:\(site.port)/form';
                  document.body.append(form);
                  form.submit();
                  location.href = 'http://127.0.0.1:\(site.port)/away';
                  await new Promise((done) => setTimeout(done, 700));
                  return [answered, popup === null, document.body.textContent.trim()].join();
                })()
                """, timeout: .seconds(20))
            XCTAssertEqual(reply.value, "false,true,sheet", "\(engine.name): \(reply.message ?? "")")
            XCTAssertEqual(site.asked, [], engine.name)
        }
    }

    func testASiteIsReachedOnlyWhileItIsAllowedAndByPagesMadeWithIt() async throws {
        let site = try await Site(), address = "http://127.0.0.1:\(site.port)"
        defer { site.end() }
        try await each { engine, host in
            let sites = ReachableSites()
            sites.set([address])
            host.sites = sites
            let with = try await open(host, engine, "with", network: [address]), without = try await open(host, engine, "without")
            let ask = "fetch('\(address)/a', { cache: 'no-store' }).then((answer) => answer.text(), () => 'refused')"
            var replies = [await with.evaluate(ask, timeout: .seconds(10)), await without.evaluate(ask, timeout: .seconds(10))]
            XCTAssertEqual(site.asked.count, 1, engine.name)
            site.forget()
            sites.set([])
            replies.append(await with.evaluate(ask, timeout: .seconds(10)))
            XCTAssertEqual(replies.map(\.value), ["hi", "refused", "refused"], "\(engine.name): \(replies.compactMap(\.message))")
            XCTAssertEqual(site.asked, [], engine.name)
            site.forget()
        }
    }

    /// Neither what a page stores is found by another one of the same address, nor is a site told by a cookie that it was asked before.
    func testPagesShareNoCookiesAndNoStorage() async throws {
        let site = try await Site(), address = "http://127.0.0.1:\(site.port)"
        defer { site.end() }
        try await each { engine, host in
            let other = engine.make(), sites = ReachableSites()
            defer { other.closeAll() }
            sites.set([address])
            (host.sites, other.sites) = (sites, sites)
            let first = try await open(host, engine, "first", network: [address])
            // An engine may also refuse to store anything at all.
            let stored = await first.evaluate("""
                (async () => {
                  try { document.cookie = 'mine=1; path=/'; } catch {}
                  try { localStorage.setItem('mine', '1'); } catch {}
                  try { await new Promise((done, failed) => { const open = indexedDB.open('mine'); open.onsuccess = done; open.onerror = failed; }); } catch {}
                  for (let i = 0; i < 2; i++) await fetch('\(address)/first', { mode: 'no-cors', credentials: 'include', cache: 'no-store' });
                  return 'stored';
                })()
                """, timeout: .seconds(20))
            XCTAssertEqual(stored.value, "stored", "\(engine.name): \(stored.message ?? "")")
            for view in [try await open(host, engine, "second", network: [address]), try await open(other, engine, "first", network: [address])] {
                let found = await view.evaluate("""
                    (async () => {
                      const read = async (work) => { try { return String(await work()); } catch { return ''; } };
                      await fetch('\(address)/second', { mode: 'no-cors', credentials: 'include', cache: 'no-store' });
                      return [await read(() => document.cookie), await read(() => localStorage.getItem('mine') ?? ''),
                        await read(async () => (await indexedDB.databases()).length || '')].join('|');
                    })()
                    """, timeout: .seconds(20))
                XCTAssertEqual(found.value, "||", "\(engine.name): \(found.message ?? "")")
            }
            XCTAssertEqual(site.asked.count, 4, engine.name)
            XCTAssertEqual(site.asked.filter { $0.lowercased().contains("\ncookie:") }, [], engine.name)
            site.forget()
        }
    }
}

/// A site at one port of this Mac, that gives everybody a cookie and keeps what it was sent.
private final class Site: @unchecked Sendable {
    private let lock = NSLock(), queue = DispatchQueue(label: "site"), listener: NWListener
    private var heads: [String] = []
    private(set) var port = 0
    /// What came: the start of every request, and "" for a connection that said nothing.
    var asked: [String] { lock.withLock { heads } }
    func forget() { lock.withLock { heads = [] } }
    func end() { listener.cancel() }

    init() async throws {
        listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let at = self.lock.withLock { self.heads.append(""); return self.heads.count - 1 }
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 9000) { data, _, _, _ in
                guard let data else { return }
                self.lock.withLock { if self.heads.indices.contains(at) { self.heads[at] = String(decoding: data, as: UTF8.self) } }
                connection.send(content: Data("HTTP/1.1 200 OK\r\ncontent-length: 2\r\naccess-control-allow-origin: *\r\nset-cookie: seen=before; path=/\r\nconnection: close\r\n\r\nhi".utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; ready.resume()
                case .failed(let error): listener.stateUpdateHandler = nil; ready.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        port = Int(listener.port!.rawValue)
    }
}
#endif
