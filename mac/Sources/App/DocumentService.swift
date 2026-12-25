import Foundation

/// Runs the Node document service (mac/service/worker.mjs) and connects its stdin and stdout to a `ServiceChannel`,
/// which carries the requests, replies and events of src/service-protocol.ts.
@MainActor
final class DocumentService {
    /// The service exited, or its output could not be read, without `stop()` having asked for it.
    var onStop: ((String) -> Void)?
    var onEvent: ((ServiceEvent) -> Void)? {
        didSet { channel.onEvent = { [weak self] event in self?.onEvent?(event) } }
    }

    /// The service asks whether the user trusts the book's template with the sites it declares; true if they do. Without
    /// a window to ask on, the answer is no.
    var onTrustQuestion: (@MainActor ([String]) async -> Bool)?

    private let process = Process()
    private let input = Pipe()
    private let channel: ServiceChannel
    private var stopped = false
    /// The pages the service has template code run in; nil where the editor engine has none, and the service uses a
    /// browser of its own.
    let pages: HiddenPageHost?
    /// The sites that a page of the template may reach, whatever the service says of it. nil for a book of the service's own, for which the service decides.
    let sites: ReachableSites?
    var hostsHiddenPages: Bool { pages != nil }
    /// What answers the service's questions about the Photos library, and tells it what changes there (nil without a
    /// library: the service then reads Photos itself, and says it cannot).
    let photos: PhotosBridge?
    /// The process is still there (a service whose output ended may not be gone yet).
    var isRunning: Bool { process.isRunning }
    /// The service's process ID, for the window checks that end it.
    var processID: Int32 { process.processIdentifier }

    /// `follows`: it is told which book to show (`ServiceFollower`), and the environment says nothing.
    /// `copyOf`: the book to show a disposable copy of, whatever the environment says. The service then never opens one in place.
    init(node: URL, script: URL, directory: URL, copyOf: URL? = nil, follows: Bool = false, sites: ReachableSites? = nil, pages: HiddenPageHost?, photos: PhotosLibraryPort? = nil) {
        (self.pages, self.sites) = (pages, sites)
        var environment = ProcessInfo.processInfo.environment
        if copyOf != nil || follows {
            for name in ["IMAGEFLOW_EDIT", "IMAGEFLOW_EDIT_LAUNCH", "IMAGEFLOW_BOOK"] { environment[name] = nil }
            if let copyOf { environment["IMAGEFLOW_BOOK"] = copyOf.path }
        }
        // Node reads files and sharp scales pictures on the same threads, four by default: while the previews of a book's
        // Lightroom photos came in, each load of the book waited seconds for its files, and an opening sheet for the load.
        if environment["UV_THREADPOOL_SIZE"] == nil { environment["UV_THREADPOOL_SIZE"] = "16" }
        process.environment = environment
        process.executableURL = node
        process.arguments = [script.path, directory.appendingPathComponent("edits").path]
        let writer = input.fileHandleForWriting
        let channel = ServiceChannel(write: { try writer.write(contentsOf: $0) })
        self.channel = channel
        self.photos = photos.map { PhotosBridge(library: $0, channel: channel, isWatched: !follows) }
        // Test only: of the direction from the service to the app.
        channel.answer(PingRequest.self) { PingResult(message: $0.message) }
        channel.answer(ConfirmBookTrustRequest.self) { [weak self] request in
            BookTrustAnswer(trusted: await self?.onTrustQuestion?(request.origins) ?? false)
        }
        answerHiddenPages()
    }

    private func answerHiddenPages() {
        guard let pages else { return }
        channel.answer(OpenHiddenPageRequest.self) { [weak self, sites] request in
            var request = request
            if let sites { request.network = sites.among(request.network ?? []) }
            let page = request.page
            return await pages.open(request) { url, _ in
                guard let self else { throw CancellationError() }
                return try await self.resource(page: page, url: url, upload: nil)
            }
        }
        channel.answer(EvaluateHiddenPageRequest.self) { await pages.evaluate($0) }
        channel.answer(PrintHiddenPageRequest.self) { await pages.print($0) }
        channel.answer(CloseHiddenPageRequest.self) {
            pages.close($0.page)
            return HiddenPageClosed()
        }
    }

    /// Asks the service what a hidden page's request is answered with: only the service knows the book. A cancelled
    /// task, of a page that was closed, stops waiting. What the page sends goes by a file in the service's folder.
    func resource(page: String, url: String, upload: HiddenPageUpload?) async throws -> HiddenPageResponse {
        var file: String?
        if let upload {
            guard let folder = pages?.printFolder else { throw ServiceFailure(message: "There is nowhere to put it.") }
            let path = (folder as NSString).appendingPathComponent(UUID().uuidString + ".upload")
            // Off the main thread: a picture can be large.
            try await Task.detached(priority: .userInitiated) {
                try upload.data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
            }.value
            file = path
        }
        defer { if let file { Task.detached { try? FileManager.default.removeItem(atPath: file) } } }
        let resource = try await ask(PageResourceRequest(page: page, url: url, upload: file, type: upload?.type))
        // Off the main thread: an inline body is decoded.
        return try await Task.detached(priority: .userInitiated) { try HiddenPageResponse(resource) }.value
    }

    /// Answers what the service asks, beside what it always may.
    func answer<R: ServiceRequest>(_ request: R.Type, _ handler: @escaping @MainActor (R) async throws -> R.Reply) { channel.answer(request, handler) }

    /// Sends a request and waits for its reply. A cancelled task stops waiting, and no request is sent for one that
    /// was cancelled before.
    func ask<R: ServiceRequest>(_ request: R) async throws -> R.Reply where R.Reply: Sendable {
        try Task.checkCancellation()
        let answer = HiddenPageJob<Result<R.Reply, ServiceFailure>>()
        send(request) { answer.settle($0) }
        return try await answer.value(cancelled: .failure(ServiceFailure(message: "Cancelled."))).get()
    }

    func start() throws {
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        // Reaps the worker when it exits, so `isRunning` stays truthful without waitUntilExit.
        process.terminationHandler = { _ in }
        try process.run()
        // A thread of its own reads and decodes, so a large reply costs the main thread nothing; it ends with the
        // service's output.
        let handle = output.fileHandleForReading
        let channel = channel
        let thread = Thread { [weak self] in
            var buffer = LineBuffer()
            var open = true
            while open {
                // `availableData` hands out autoreleased data, and this thread has no pool of its own: without one
                // here, everything the service ever sent would stay in memory until the service ends.
                autoreleasepool {
                    let chunk = handle.availableData
                    if chunk.isEmpty { open = false; return }
                    for line in buffer.append(chunk) {
                        guard let deliver = channel.receive(line) else { continue }
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated { if self?.stopped == false { deliver() } }
                        }
                    }
                }
            }
            // No reply can come any more: whatever still waits for one hears that, before the window does.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.pages?.closeAll(); self?.photos?.stop() } }
            let message = ServiceFailure.stoppedMessage
            let failed = channel.fail(waiting: message)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self?.stopped == false else { return }
                    for deliver in failed { deliver() }
                    self?.onStop?(message)
                }
            }
        }
        thread.name = "ImageFlow document service output"
        thread.start()
    }

    /// Sends a request; `completion` runs on the main thread with its reply, unless the service is stopped first.
    @discardableResult
    func send<R: ServiceRequest>(_ request: R, then completion: @escaping ServiceChannel.Completion<R>) -> Int {
        channel.send(request, then: completion)
    }

    func cancel(_ id: Int) {
        channel.cancel(id)
    }

    /// Waits until the process is gone, for at most `timeout`; one that is not by then is ended. A new service starts
    /// only after the old one has released the book's writer lock, which its exit does.
    func waitForExit(timeout: Duration = .seconds(3)) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while process.isRunning, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(25)) }
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<40 where process.isRunning { try? await Task.sleep(for: .milliseconds(25)) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    /// Has the service end by itself, which the window hears as `onStop`.
    func finish() { try? input.fileHandleForWriting.close() }

    /// Closing stdin ends the service, which releases a book it edits in place or deletes its disposable copy. A worker that ignores that is
    /// terminated after a grace period, so a hung one cannot outlive the window.
    func stop() {
        guard !stopped else { return }
        stopped = true
        pages?.closeAll()
        photos?.stop()
        channel.close()
        try? input.fileHandleForWriting.close()
        guard process.isRunning else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.process.isRunning else { return }
            }
            self?.process.terminate()
        }
    }
}

/// Parts of the URLs the document service hands out.
enum ServiceURL {
    /// The book revision in a render URL (`/render/<revision>?…`).
    static func revision(_ string: String) -> String? {
        guard let url = URL(string: string), let range = url.path.range(of: "/render/") else { return nil }
        return url.path[range.upperBound...].split(separator: "/").first.map(String.init)
    }

    /// The spread ID in a render URL's `spread` query item.
    static func spread(_ string: String) -> String? {
        URLComponents(string: string)?.queryItems?.first { $0.name == "spread" }?.value
    }

    /// The editor session secret in the editor URL's `/s/<secret>/` path.
    static func secret(_ base: URL) -> String? {
        guard let range = base.path.range(of: "/s/") else { return nil }
        return base.path[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
