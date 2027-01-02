import CFNetwork
import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowOpenBook
import Synchronization

extension CEFEngine {
    func makeHiddenPages() -> HiddenPageHost { CEFHiddenPages() }
}

extension HiddenPageProxy {
    /// The proxy the system reaches an origin through, where its settings name one; a proxy auto-configuration file is
    /// not run.
    static func systemRoute(_ origin: HiddenPageOrigin) -> String? {
        let port = origin.port.map { ":\($0)" } ?? ""
        guard let url = URL(string: "\(origin.scheme)://\(origin.host)\(port)/"),
              let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let first = (CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]])?.first,
              let type = first[kCFProxyTypeKey as String] as? String,
              let host = first[kCFProxyHostNameKey as String] as? String,
              let number = first[kCFProxyPortNumberKey as String] as? Int else { return nil }
        switch type as CFString {
        case kCFProxyTypeHTTP, kCFProxyTypeHTTPS: return "PROXY \(host):\(number)"
        case kCFProxyTypeSOCKS: return "SOCKS5 \(host):\(number)"
        default: return nil
        }
    }
}

/// Hidden pages in the app's CEF (HiddenPage.inc): their jobs, deadlines and requests.
@MainActor
private final class CEFHiddenPages: HiddenPageHost {
    /// The most pages that may be open for one answer: a template's declarations, a check, an export. More than a few is a fault.
    private static let maxPages = 8
    /// The most pages that stay open for previews, which must neither use up the share of the others nor be refused
    /// when those have. A book has two for the sheets, two for those that wait for their
    /// pictures, twice as many while one pass takes over from another, and one for the layout picker.
    private static let maxViews = 8

    @MainActor
    private final class Page {
        let rule: HiddenPageRule
        var native: IFHiddenPage?
        /// Nil once the document has arrived, or why it never will. A new one for each document.
        var loaded = HiddenPageJob<HiddenPageReply?>()
        var isLoaded = false
        /// Why the page is of no use any more.
        var gone: HiddenPageReply?
        /// What the jobs in flight are told when the page is of no more use.
        var jobs: [UUID: @MainActor (HiddenPageReply) -> Void] = [:]
        var loads: [UUID: Task<Void, Never>] = [:]
        let requests: HiddenPageRequests
        var refusedUploads = 0
        /// Opened for printing.
        let printing: Bool
        /// Opened by the app for its previews.
        let isView: Bool

        init(_ rule: HiddenPageRule, maxRequests: Int, printing: Bool = false, isView: Bool = false) {
            self.rule = rule
            requests = HiddenPageRequests(max: maxRequests)
            self.printing = printing
            self.isView = isView
        }
    }

    var printFolder: String?
    var sites: ReachableSites?

    private var pages: [String: Page] = [:]
    /// Pages closed by name. A close can overtake its own open, which then must not make the page.
    private var closed: Set<String> = []
    private var stopped = false
    #if IMAGEFLOW_RELEASE
    private let records: HiddenPageRecords? = nil
    #else
    /// What the checks read of the pages.
    private let records: HiddenPageRecords? = HiddenPageRecords()
    #endif

    func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply {
        let id = request.page
        if stopped || closed.contains(id) { return .closed }
        guard pages[id] == nil else { return .failed("A page of this name is open.") }
        guard pages.values.filter({ !$0.isView }).count < Self.maxPages else { return .failed("Too many hidden pages are open.") }
        guard let rule = HiddenPageRule(url: request.url, network: request.network ?? [], sites: sites)
        else { return .failed("No hidden page is made for this address.") }
        let page = Page(rule, maxRequests: HiddenPageRule.requestLimit(request.maxRequests), printing: request.print == true)
        // Where WebKit shows the books, this may be the first page that needs Chromium. Once it runs this does nothing.
        if let problem = IFStartCEF() { return .failed(problem) }
        guard make(id, page, url: request.url, viewport: CGSize(width: 1200, height: 900), scale: 1, load: load)
        else { return .failed("The page could not be made.") }
        let limits = HiddenPageLimits(timeoutMs: request.timeoutMs, maxLength: request.maxLength)
        return await job(id, page, limits) {
            if let failure = await page.loaded.value(cancelled: .closed) { return failure }
            return await self.value(of: request.script, in: page, maxLength: limits.maxLength)
        }
    }

    func openView(_ id: String, url: String, network: [String], viewport: CGSize, scale: Double,
                  load: @escaping HiddenPageLoad, answer: HiddenPageAnswer?) -> HiddenView? {
        guard !stopped, !closed.contains(id), pages[id] == nil, pages.values.filter(\.isView).count < Self.maxViews,
              let rule = HiddenPageRule(url: url, network: network, sites: sites, storesPictures: true), IFStartCEF() == nil else { return nil }
        // A book's render asks once for each picture, as the check's and an export's do.
        let page = Page(rule, maxRequests: HiddenPageRule.requestLimit(100_000), isView: true)
        guard make(id, page, url: url, viewport: viewport, scale: scale, load: load, answer: answer) else { return nil }
        return View(host: self, id: id, page: page, viewport: viewport)
    }

    private func make(_ id: String, _ page: Page, url: String, viewport: CGSize, scale: Double,
                      load: @escaping HiddenPageLoad, answer: HiddenPageAnswer? = nil) -> Bool {
        pages[id] = page
        records?.opened(id, url: url)
        let delegate = delegate(for: id, page, load)
        delegate.viewport = viewport
        delegate.deviceScale = scale
        if let answer { Self.answer(delegate, id, page.requests, records, answer) }
        page.native = IFHiddenPage(url: url, delegate: delegate)
        if let native = page.native {
            follow(native, page.rule)
            return true
        }
        close(id)
        return false
    }

    /// Keeps the proxy of a page, for what no request handler sees, to the sites of now. The page is held weakly and not by its name: a closed one runs until Chromium has ended it.
    private func follow(_ native: IFHiddenPage, _ rule: HiddenPageRule) {
        guard let sites, !rule.origins.isEmpty else { return }
        var known = rule.reachable
        sites.follow { [weak native] in
            guard let native else { return false }
            let now = rule.reachable
            if now != known { native.setProxy(HiddenPageProxy(now, route: HiddenPageProxy.systemRoute).preference) }
            known = now
            return true
        }
    }

    func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply {
        guard let page = pages[request.page] else { return .closed }
        guard page.isLoaded else { return .failed("The page has not loaded.") }
        let limits = HiddenPageLimits(timeoutMs: request.timeoutMs, maxLength: request.maxLength)
        return await job(request.page, page, limits) {
            await self.value(of: request.script, in: page, maxLength: limits.maxLength)
        }
    }

    func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply {
        guard let page = pages[request.page] else { return .closed }
        guard page.printing, page.isLoaded else { return .failed("The page was not opened to be printed.") }
        guard HiddenPagePrintPath.allows(request.path, in: printFolder) else {
            records?.refused(request.page, "print", request.path)
            return .failed("A page is not printed there.")
        }
        return await job(request.page, page, HiddenPageLimits(timeoutMs: request.timeoutMs, maxLength: 0)) {
            guard let native = page.native, page.gone == nil else { return page.gone ?? .closed }
            let printed: Bool = await withCheckedContinuation { continuation in
                native.print(toPDF: request.path, paperWidth: request.paperWidthInches,
                             paperHeight: request.paperHeightInches, scale: request.scale,
                             preferCSSPageSize: request.preferCSSPageSize,
                             printBackground: request.printBackground) { continuation.resume(returning: $0) }
            }
            return printed ? HiddenPageReply(value: "") : .failed("The page could not be printed.")
        }
    }

    func close(_ id: String) {
        closed.insert(id)
        guard let page = pages.removeValue(forKey: id) else { return }
        page.requests.end()
        fail(page, .closed)
        for load in page.loads.values { load.cancel() }
        page.native?.close()
    }

    func closeAll() {
        stopped = true
        for id in Array(pages.keys) { close(id) }
    }

    /// One piece of work on a page, under its deadline. A page that did not meet it can only be closed: script that
    /// loops hears nothing else. What a cancelled task waited for is not wanted, so that closes the page too.
    private func run<Value: Sendable>(_ id: String, _ page: Page, _ timeout: Duration,
                                      _ work: @escaping @MainActor () async -> Result<Value, HiddenPageFailure>)
        async -> Result<Value, HiddenPageFailure> {
        let job = HiddenPageJob<Result<Value, HiddenPageFailure>>()
        let key = UUID()
        page.jobs[key] = { job.settle(.failure(HiddenPageFailure($0))) }
        if let gone = page.gone { job.settle(.failure(HiddenPageFailure(gone))) }
        let working = Task { job.settle(await work()) }
        let result = await job.value(within: timeout, expired: .failure(HiddenPageFailure(.timedOut)),
                                     cancelled: .failure(HiddenPageFailure(.closed)))
        working.cancel()
        page.jobs[key] = nil
        if case .failure(let failure) = result,
           let kind = failure.reply.failure, ["timeout", "crashed", "closed"].contains(kind) { close(id) }
        return result
    }

    /// A job whose result is a reply.
    private func job(_ id: String, _ page: Page, _ limits: HiddenPageLimits,
                     _ work: @escaping @MainActor () async -> HiddenPageReply) async -> HiddenPageReply {
        let started = ContinuousClock.now
        let result: Result<HiddenPageReply, HiddenPageFailure> = await run(id, page, limits.timeout) {
            let reply = await work()
            return reply.failure == nil ? .success(reply) : .failure(HiddenPageFailure(reply))
        }
        let reply = switch result {
        case .success(let reply): reply
        case .failure(let failure): failure.reply
        }
        records?.replied(id, reply, started.duration(to: .now))
        return reply
    }

    @MainActor
    private final class View: HiddenView {
        private weak var host: CEFHiddenPages?
        private let id: String
        private let page: Page
        private(set) var viewport: CGSize

        init(host: CEFHiddenPages, id: String, page: Page, viewport: CGSize) {
            self.host = host
            self.id = id
            self.page = page
            self.viewport = viewport
        }

        var isGone: Bool { host?.pages[id] !== page || page.gone != nil }

        private func run<Value: Sendable>(_ timeout: Duration,
                                          _ work: @escaping @MainActor (CEFHiddenPages) async
                                          -> Result<Value, HiddenPageFailure>) async -> Result<Value, HiddenPageFailure> {
            guard let host, !isGone else { return .failure(HiddenPageFailure(page.gone ?? .closed)) }
            return await host.run(id, page, timeout) { await work(host) }
        }

        func loaded(timeout: Duration) async throws {
            let page = page
            let result: Result<Bool, HiddenPageFailure> = await run(timeout) { _ in
                if let failure = await page.loaded.value(cancelled: .closed) { return .failure(HiddenPageFailure(failure)) }
                return .success(true)
            }
            _ = try result.get()
        }

        func navigate(to url: String) -> Bool {
            guard !isGone, let native = page.native, page.rule.expect(url) else { return false }
            page.isLoaded = false
            page.loaded = HiddenPageJob()
            page.requests.begin()
            host?.records?.navigated(id, url)
            native.load(url)
            return true
        }

        func resize(_ size: CGSize) {
            guard !isGone else { return }
            viewport = size
            page.native?.resize(size)
        }

        func evaluate(_ script: String, timeout: Duration) async -> HiddenPageReply {
            let page = page
            let result: Result<HiddenPageReply, HiddenPageFailure> = await run(timeout) { host in
                .success(await host.value(of: script, in: page, maxLength: 32 * 1024 * 1024))
            }
            return switch result {
            case .success(let reply): reply
            case .failure(let failure): failure.reply
            }
        }

        func capture(_ rect: CGRect, scale: Double, jpegQuality: Int, timeout: Duration) async throws -> Data {
            let page = page
            let result: Result<Data, HiddenPageFailure> = await run(timeout) { _ in
                guard let native = page.native, page.gone == nil else {
                    return .failure(HiddenPageFailure(page.gone ?? .closed))
                }
                let (json, error): (Data?, String?) = await withCheckedContinuation { continuation in
                    native.captureX(rect.minX, y: rect.minY, width: rect.width, height: rect.height, scale: scale, jpegQuality: Int32(jpegQuality)) {
                        continuation.resume(returning: ($0, $1))
                        _ = $2
                    }
                }
                // Off the main thread: the image is large.
                guard let json, let image = await offMain({ IFHiddenPageImage(json) }) else { return .failure(HiddenPageFailure(.failed(error ?? "The page gave no image."))) }
                return .success(image)
            }
            return try result.get()
        }

        /// Counts the parts asked for: their marks have its color.
        private var parts = 0

        func paint(_ part: PagePart, timeout: Duration) async throws -> CGImage? {
            let page = page
            parts += 1
            let color = PagePart.color(parts)
            // Without such a frame the page is still of use, so it is not closed as after a job that does not end.
            let result: Result<CGImage, HiddenPageFailure> = await run(timeout + .seconds(5)) { host in
                guard let native = page.native, page.gone == nil else { return .failure(HiddenPageFailure(page.gone ?? .closed)) }
                let frame = HiddenPageJob<CGImage?>()
                native.painted = { [weak native] pixels, width, height in
                    guard part.isShown(pixels, width: width, height: height, color: color) else { return }
                    native?.painted = nil
                    frame.settle(part.image(pixels))
                }
                defer { native.painted = nil }
                native.showPartX(part.origin.x, y: part.origin.y, scale: part.scale, pixels: CGSize(width: part.width, height: part.height))
                let marked = await host.value(of: part.script(color: color), in: page, maxLength: 100)
                if marked.failure != nil { return .failure(HiddenPageFailure(marked)) }
                // A frame can get lost.
                let again = Task { while (try? await Task.sleep(for: .milliseconds(500))) != nil { native.paintAgain() } }
                defer { again.cancel() }
                guard let image = await frame.value(within: timeout, cancelled: nil) else { return .failure(HiddenPageFailure(.failed("The page did not paint the part."))) }
                return .success(image)
            }
            return try result.get()
        }

        func close() { host?.close(id) }
    }

    private func value(of script: String, in page: Page, maxLength: Int) async -> HiddenPageReply {
        let expression = HiddenPageEvaluation.wrap(script, maxLength: maxLength)
        for attempt in 0... {
            guard let native = page.native, page.gone == nil else { return page.gone ?? .closed }
            let (json, error, tooLarge): (Data?, String?, Bool) = await withCheckedContinuation { continuation in
                native.evaluate(expression, maxBytes: UInt(HiddenPageEvaluation.maxBytes(maxLength: maxLength))) {
                    continuation.resume(returning: ($0, $1, $2))
                }
            }
            if tooLarge { return .tooLarge }
            // Off the main thread: the result can be large.
            if let json {
                return await Task.detached(priority: .userInitiated) {
                    HiddenPageEvaluation.reply(json, maxLength: maxLength)
                }.value
            }
            let problem = error ?? "The page gave no answer."
            // Asked while the document was still replacing the browser's blank one.
            let early = problem.contains("context was destroyed") || problem.contains("Cannot find default execution context")
            guard early, attempt < 20 else { return .failed(problem) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return .closed
    }

    private func fail(_ page: Page, _ why: HiddenPageReply) {
        let failure = page.gone ?? why
        page.gone = failure
        page.loaded.settle(failure)
        for tell in page.jobs.values { tell(failure) }
    }

    /// The page's renderer ended, or it did not load: what waits for it hears so, and it is closed.
    /// How many requests over the upload limits a page may send before it is closed.
    private static let maxRefusedUploads = 4

    private func gone(_ id: String, _ page: Page, _ kind: String, _ message: String) {
        guard pages[id] === page else { return }  // closing it says "closed" once more
        records?.gone(id, kind)
        fail(page, HiddenPageReply(failure: kind, message: message))
        close(id)
    }

    private func load(_ id: String, _ page: Page, _ url: String, _ upload: HiddenPageUpload?,
                      _ load: @escaping HiddenPageLoad, _ respond: @escaping IFHiddenPageRespond) {
        guard pages[id] === page, page.requests.take() else {
            records?.refused(id, "request", url)
            return respond(0, nil, nil, nil)
        }
        let key = UUID()
        page.loads[key] = Task {
            do {
                let response = try await load(url, upload)
                records?.served(id, url)
                let headers = page.printing ? HiddenPageRule.unableToPrintItself(response.headers) : response.headers
                switch response.body {
                case .data(let data): respond(Int32(response.status), headers, data, nil)
                case .file(let path): respond(Int32(response.status), headers, nil, path)
                }
            } catch {
                records?.refused(id, "resource", url)
                respond(0, nil, nil, nil)
            }
            page.loads[key] = nil
        }
    }

    /// Has the page's requests answered without the main thread.
    private static func answer(_ delegate: IFHiddenPageDelegate, _ id: String, _ requests: HiddenPageRequests, _ records: HiddenPageRecords?, _ answer: @escaping HiddenPageAnswer) {
        delegate.loadAnywhere = { url, body, type, respond in
            guard requests.take() else {
                records?.refused(id, "request", url)
                return respond(0, nil, nil, nil)
            }
            let upload = body.map { HiddenPageUpload(data: $0, type: type ?? "") }
            Task.detached(priority: .userInitiated) {
                do {
                    let response = try await answer(url, upload)
                    records?.served(id, url)
                    switch response.body {
                    case .data(let data): respond(Int32(response.status), response.headers, data, nil)
                    case .file(let path): respond(Int32(response.status), response.headers, nil, path)
                    }
                } catch {
                    records?.refused(id, "resource", url)
                    respond(0, nil, nil, nil)
                }
            }
        }
    }

    private func delegate(for id: String, _ page: Page, _ load: @escaping HiddenPageLoad) -> IFHiddenPageDelegate {
        let delegate = IFHiddenPageDelegate()
        let rule = page.rule
        let records = self.records
        delegate.printing = page.printing
        delegate.isView = page.isView
        delegate.proxy = HiddenPageProxy(rule.reachable, route: HiddenPageProxy.systemRoute).preference
        delegate.localNetwork = rule.origins.contains(where: \.isLocal)
        // These three come on CEF's IO thread and must not touch the host.
        delegate.access = { url, method in
            switch rule.access(url, method: method) {
            case .refused: .refused
            case .own: .own
            case .network: .network
            }
        }
        delegate.sentCookie = { cookie in records?.cookie(id, cookie) }
        delegate.refused = { [weak self, weak page] kind, url in
            records?.refused(id, kind, url)
            guard kind == "upload" else { return }
            // Refusing a request does not free what the page has already queued in Chromium, and a page can queue
            // without end. One that keeps sending more than it may is closed: its preview fails, the app stays up.
            Task { @MainActor in
                guard let self, let page else { return }
                page.refusedUploads += 1
                if page.refusedUploads >= Self.maxRefusedUploads {
                    self.gone(id, page, "failed", "The page sent more than it may.")
                }
            }
        }
        delegate.mayNavigate = { rule.mayNavigate($0, isMainFrame: $1) }
        delegate.load = { [weak self, weak page] url, body, type, respond in
            guard let self, let page else { return respond(0, nil, nil, nil) }
            self.load(id, page, url, body.map { HiddenPageUpload(data: $0, type: type ?? "") }, load, respond)
        }
        delegate.committed = { [weak page] in
            page?.isLoaded = true
            page?.loaded.settle(nil)
        }
        delegate.gone = { [weak self, weak page] kind, message in
            guard let self, let page else { return }
            self.gone(id, page, kind, message)
        }
        return delegate
    }

    func record() async -> [String: Any] {
        var recorded = records?.all() ?? []
        for (index, entry) in recorded.enumerated() {
            guard let id = entry["page"] as? String, let native = pages[id]?.native else { continue }
            recorded[index]["open"] = true
            recorded[index]["cookies"] = await withCheckedContinuation { continuation in
                native.cookieNames { continuation.resume(returning: $0) }
            }
        }
        let editor: [String] = await withCheckedContinuation { continuation in
            IFEditorCookieNames { continuation.resume(returning: $0) }
        }
        return ["pages": recorded, "editorCookies": editor, "printFolder": printFolder ?? ""]
    }
}

/// How many requests a page has sent for the document it is at, and whether it may send another.
private final class HiddenPageRequests: Sendable {
    private let max: Int
    private struct State {
        var sent = 0, isOver = false
    }
    private let state = Mutex(State())
    init(max: Int) { self.max = max }
    func begin() { state.withLock { $0.sent = 0 } }
    func end() { state.withLock { $0.isOver = true } }
    func take() -> Bool {
        state.withLock { state in
            state.sent += 1
            return !state.isOver && state.sent <= max
        }
    }
}

/// What the latest hidden pages did, for the window checks: written from the main and the IO thread.
private final class HiddenPageRecords: Sendable {
    private struct State {
        var order: [String] = []
        var entries: [String: [String: any Sendable]] = [:]
    }
    private let state = Mutex(State())

    private func add(_ id: String, _ key: String, _ value: any Sendable) {
        state.withLock { state in
            guard var entry = state.entries[id] else { return }
            var list = entry[key] as? [any Sendable] ?? []
            if list.count < 200 { list.append(value) }
            entry[key] = list
            state.entries[id] = entry
        }
    }

    func opened(_ id: String, url: String) {
        state.withLock { state in
            state.order.append(id)
            state.entries[id] = ["page": id, "url": url, "open": false]
            if state.order.count > 32 { state.entries[state.order.removeFirst()] = nil }
        }
    }

    func navigated(_ id: String, _ url: String) { add(id, "navigated", url) }

    func served(_ id: String, _ url: String) { add(id, "served", url) }
    func refused(_ id: String, _ kind: String, _ url: String) { add(id, "refused", ["kind": kind, "url": String(url.prefix(300))]) }
    func cookie(_ id: String, _ cookie: String) { add(id, "cookieHeaders", cookie) }
    func gone(_ id: String, _ kind: String) { add(id, "gone", kind) }

    func replied(_ id: String, _ reply: HiddenPageReply, _ took: Duration) {
        let (seconds, attoseconds) = took.components
        var value: [String: any Sendable] = ["ms": Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)]
        if let text = reply.value { value["value"] = text }
        if let failure = reply.failure { value["failure"] = failure }
        add(id, "replies", value)
    }

    func all() -> [[String: any Sendable]] { state.withLock { state in state.order.compactMap { state.entries[$0] } } }
}
