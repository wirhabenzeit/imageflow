import CFNetwork
import Foundation

extension CEFEngine: HiddenPageProviding {
    func makeHiddenPages() -> HiddenPageHost { CEFHiddenPages() }
}

/// Hidden pages in the app's CEF (HiddenPage.inc): their jobs, deadlines and requests.
@MainActor
private final class CEFHiddenPages: HiddenPageHost {
    /// The reader keeps three per book (template-reader.ts), and the check and an export render one each; more than a
    /// few is a fault.
    private static let maxPages = 8

    @MainActor
    private final class Page {
        let rule: HiddenPageRule
        var native: IFHiddenPage?
        /// Nil once the document has arrived, or why it never will.
        let loaded = HiddenPageJob<HiddenPageReply?>()
        var isLoaded = false
        /// Why the page is of no use any more.
        var gone: HiddenPageReply?
        var jobs: [UUID: HiddenPageJob<HiddenPageReply>] = [:]
        var loads: [UUID: Task<Void, Never>] = [:]
        var requests = 0
        let maxRequests: Int
        /// Opened for printing.
        let printing: Bool

        init(_ rule: HiddenPageRule, _ request: OpenHiddenPageRequest) {
            self.rule = rule
            maxRequests = HiddenPageRule.requestLimit(request.maxRequests)
            printing = request.print == true
        }
    }

    var printFolder: String?

    private var pages: [String: Page] = [:]
    /// Pages closed by name. A close can overtake its own open, which then must not make the page.
    private var closed: Set<String> = []
    private var stopped = false
    private let records = ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] == "1" ? HiddenPageRecords() : nil

    func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply {
        let id = request.page
        if stopped || closed.contains(id) { return .closed }
        guard pages[id] == nil else { return .failed("A page of this name is open.") }
        guard pages.count < Self.maxPages else { return .failed("Too many hidden pages are open.") }
        guard let rule = HiddenPageRule(url: request.url, network: request.network ?? [])
        else { return .failed("No hidden page is made for this address.") }
        let page = Page(rule, request)
        pages[id] = page
        records?.opened(id, url: request.url)
        page.native = IFHiddenPage(url: request.url, delegate: delegate(for: id, page, load))
        guard page.native != nil else {
            close(id)
            return .failed("The page could not be made.")
        }
        return await run(id, page, HiddenPageLimits(timeoutMs: request.timeoutMs, maxLength: request.maxLength)) {
            if let failure = await page.loaded.value(cancelled: .closed) { return failure }
            return await self.value(of: request.script, in: page, maxLength: $0)
        }
    }

    func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply {
        guard let page = pages[request.page] else { return .closed }
        guard page.isLoaded else { return .failed("The page has not loaded.") }
        return await run(request.page, page, HiddenPageLimits(timeoutMs: request.timeoutMs, maxLength: request.maxLength)) {
            await self.value(of: request.script, in: page, maxLength: $0)
        }
    }

    func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply {
        guard let page = pages[request.page] else { return .closed }
        guard page.printing, page.isLoaded else { return .failed("The page was not opened to be printed.") }
        guard HiddenPagePrintPath.allows(request.path, in: printFolder) else {
            records?.refused(request.page, "print", request.path)
            return .failed("A page is not printed there.")
        }
        return await run(request.page, page, HiddenPageLimits(timeoutMs: request.timeoutMs, maxLength: 0)) { _ in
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
        fail(page, .closed)
        for load in page.loads.values { load.cancel() }
        page.native?.close()
    }

    func closeAll() {
        stopped = true
        for id in Array(pages.keys) { close(id) }
    }

    /// One job on a page, under its deadline. A page that did not meet it can only be closed: script that loops
    /// hears nothing else.
    private func run(_ id: String, _ page: Page, _ limits: HiddenPageLimits,
                     _ work: @escaping @MainActor (Int) async -> HiddenPageReply) async -> HiddenPageReply {
        let job = HiddenPageJob<HiddenPageReply>()
        let key = UUID()
        page.jobs[key] = job
        if let gone = page.gone { job.settle(gone) }
        let started = ContinuousClock.now
        let working = Task { job.settle(await work(limits.maxLength)) }
        let reply = await job.value(within: limits.timeout, expired: .timedOut, cancelled: .closed)
        working.cancel()
        page.jobs[key] = nil
        records?.replied(id, reply, started.duration(to: .now))
        if let failure = reply.failure, ["timeout", "crashed", "closed"].contains(failure) { close(id) }
        return reply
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
        for job in page.jobs.values { job.settle(failure) }
    }

    /// The page's renderer ended, or it did not load: what waits for it hears so, and it is closed.
    private func gone(_ id: String, _ page: Page, _ kind: String, _ message: String) {
        guard pages[id] === page else { return }  // closing it says "closed" once more
        records?.gone(id, kind)
        fail(page, HiddenPageReply(failure: kind, message: message))
        close(id)
    }

    private func load(_ id: String, _ page: Page, _ url: String, _ load: @escaping HiddenPageLoad,
                      _ respond: @escaping IFHiddenPageRespond) {
        page.requests += 1
        guard pages[id] === page, page.requests <= page.maxRequests else {
            records?.refused(id, "request", url)
            return respond(0, nil, nil, nil)
        }
        let key = UUID()
        page.loads[key] = Task {
            do {
                let response = try await load(url)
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

    private func delegate(for id: String, _ page: Page, _ load: @escaping HiddenPageLoad) -> IFHiddenPageDelegate {
        let delegate = IFHiddenPageDelegate()
        let rule = page.rule
        let records = self.records
        delegate.printing = page.printing
        delegate.proxy = HiddenPageProxy(rule.origins, route: Self.systemRoute).preference
        delegate.localNetwork = rule.origins.contains(where: \.isLocal)
        // These three come on CEF's IO thread and must not touch the host.
        delegate.access = { @Sendable url, method in
            switch rule.access(url, method: method) {
            case .refused: .refused
            case .own: .own
            case .network: .network
            }
        }
        delegate.sentCookie = { @Sendable cookie in records?.cookie(id, cookie) }
        delegate.refused = { @Sendable kind, url in records?.refused(id, kind, url) }
        delegate.mayNavigate = { rule.mayNavigate($0, isMainFrame: $1) }
        delegate.load = { [weak self, weak page] url, respond in
            guard let self, let page else { return respond(0, nil, nil, nil) }
            self.load(id, page, url, load, respond)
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

    /// The proxy the system reaches an origin through, where its settings name one; a proxy auto-configuration file is
    /// not run.
    private nonisolated static func systemRoute(_ origin: HiddenPageOrigin) -> String? {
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
            IFGlobalCookieNames { continuation.resume(returning: $0) }
        }
        return ["pages": recorded, "editorCookies": editor, "printFolder": printFolder ?? ""]
    }
}

/// What the latest hidden pages did, for the window checks: written from the main and the IO thread.
private final class HiddenPageRecords: @unchecked Sendable {
    private let lock = NSLock()
    private var order: [String] = []
    private var entries: [String: [String: Any]] = [:]

    private func add(_ id: String, _ key: String, _ value: Any) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[id] else { return }
        var list = entry[key] as? [Any] ?? []
        if list.count < 200 { list.append(value) }
        entry[key] = list
        entries[id] = entry
    }

    func opened(_ id: String, url: String) {
        lock.lock()
        defer { lock.unlock() }
        order.append(id)
        entries[id] = ["page": id, "url": url, "open": false]
        if order.count > 16 { entries[order.removeFirst()] = nil }
    }

    func served(_ id: String, _ url: String) { add(id, "served", url) }
    func refused(_ id: String, _ kind: String, _ url: String) { add(id, "refused", ["kind": kind, "url": String(url.prefix(300))]) }
    func cookie(_ id: String, _ cookie: String) { add(id, "cookieHeaders", cookie) }
    func gone(_ id: String, _ kind: String) { add(id, "gone", kind) }

    func replied(_ id: String, _ reply: HiddenPageReply, _ took: Duration) {
        let (seconds, attoseconds) = took.components
        var value: [String: Any] = ["ms": Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)]
        if let text = reply.value { value["value"] = text }
        if let failure = reply.failure { value["failure"] = failure }
        add(id, "replies", value)
    }

    func all() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return order.compactMap { entries[$0] }
    }
}
