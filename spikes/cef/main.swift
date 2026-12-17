import AppKit
import CryptoKit

struct SidebarState: Decodable {
    let ids: [String]
    let movable: [Bool]
    let swappable: [Bool]
    let canUndo: Bool
    let canRedo: Bool
}

struct Reply: Decodable {
    var sheet: Int? = nil
    var sidebar: SidebarState? = nil
    let id: Int
    let url: String?
    let path: String?
    let error: String?
    /// Node service only: render URLs for native previews, at startup and after a finish.
    let previews: [String]?
    let preview: String?
}

struct CanvasPreviewError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct CEFBridgeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class CanvasApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 840),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
    let canvas = CanvasScrollView(frame: .zero)
    let status = NSTextField(labelWithString: "Starting Chromium…")
    let hint = NSTextField(labelWithString: "Temporary starter book")
    let worker = Process()
    let input = Pipe()
    var browser: NSView?
    var previewTask: Task<Void, Never>?
    var base: URL?
    var active: Int?
    var pending: Int?
    var serial = 0
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    #if WEBKIT
    let engine = "WebKit"
    #else
    let engine = "CEF"
    let benchmark = CanvasBenchmark()
    private var queuedClick: CGPoint?

    private func deliverClickIfReady() {
        guard let point = queuedClick, pending == nil, active == requested,
              let browser, browser.alphaValue == 1 else { return }
        queuedClick = nil
        IFClickBrowser(browser, Int32(point.x * browser.bounds.width), Int32(point.y * browser.bounds.height))
    }
    #endif
    var smoke: Bool { ProcessInfo.processInfo.environment[engine.uppercased() + "_SMOKE"] == "1" }
    var success = false
    var requested = 0
    var operation = ""
    var started = 0.0
    var settling: DispatchWorkItem?
    var lastSelection = 0.0
    var wheelMonitor: Any?
    #if !WEBKIT
    var sidebar: SidebarHost?
    var gestures: GestureBench?
    #endif
    var probed = false
    #if WEBKIT
    var snapshotter: SheetSnapshotter? = SheetSnapshotter()
    #endif
    var previewURLs: [String] = []
    /// Latest book revision in the render/preview URLs, and the one when the current edit session opened.
    var currentRevision: String?
    var sessionRevision: String?
    private var shutdownState = 0

    struct PreviewCacheIdentity {
        let bookKey: String
        let contentKey: String
        let templateHash: String?
    }

    struct PreviewCacheLoad {
        let identity: PreviewCacheIdentity?
        let cachedIndices: Set<Int>
        let allCached: Bool
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        if smoke {
            DispatchQueue.main.asyncAfter(deadline: .now() + 75) {
                self.report("Editor handoff timed out (window visible: \(self.window.occlusionState.contains(.visible)), app active: \(NSApp.isActive))")
                NSApp.terminate(nil)
            }
        }
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Canvas\(engine)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        let actions = NSMenu(title: "Edit")
        for (title, key) in [("Undo","z"),("Cut","x"),("Copy","c"),("Paste","v"),("Select All","a")] {
            actions.addItem(withTitle: title, action: NSSelectorFromString(title == "Select All" ? "selectAll:" : title.lowercased() + ":"), keyEquivalent: key)
        }
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = actions
        NSApp.mainMenu = menu
        window.isReleasedWhenClosed = false
        window.title = "ImageFlow · \(engine)"
        window.minSize = NSSize(width: 620, height: 440)
        window.delegate = self
        let content = window.contentView!
        hint.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var workspace: NSView = canvas
        var statusStart = content.leadingAnchor
        #if !WEBKIT
        if ProcessInfo.processInfo.environment["CANVAS_SIDEBAR"] == "1" {
            let host = SidebarHost(self)
            sidebar = host
            workspace = host.split
            let button = host.installControls(in: content, menu: menu)
            statusStart = button.trailingAnchor
        }
        #endif
        for view in [workspace, status, hint] {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        #if !WEBKIT
        // Constrain the toggle only once `hint` shares its superview; earlier activation throws.
        if let button = sidebar?.toggleButton {
            button.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10).isActive = true
            button.centerYAnchor.constraint(equalTo: hint.centerYAnchor).isActive = true
        }
        #endif
        NSLayoutConstraint.activate([
            hint.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            hint.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            status.leadingAnchor.constraint(equalTo: statusStart, constant: 18),
            status.trailingAnchor.constraint(lessThanOrEqualTo: hint.leadingAnchor, constant: -8),
            status.centerYAnchor.constraint(equalTo: hint.centerYAnchor),
            workspace.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
            workspace.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            workspace.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            workspace.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
        if ProcessInfo.processInfo.environment["CANVAS_FLOAT"] == "1" {
            // Test only: keep the window unoccluded without activating the app.
            window.level = .floating
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "png" }.sorted { $0.path < $1.path }
            // Without previews on disk, the Node service's render URLs provide them.
            if !files.isEmpty { showItems(files.map(SheetItem.init)) } else { report("Rendering previews…") }
            canvas.document.onSelect = { [weak self] index in self?.select(index) }
            #if !WEBKIT
            // Only clicks that began on the native preview reach this callback.
            // The editor may have become ready between mouse down and mouse up.
            canvas.document.onSelectedClick = { [weak self] index, point in
                guard let self, index == self.requested else { return }
                self.queuedClick = point
                self.deliverClickIfReady()
            }
            #endif
            canvas.onViewportChange = { [weak self] in self?.viewportChanged() }
            // Keep ordinary trackpad scroll native over the embedded browser too.
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window, let browser = self.browser,
                      !event.modifierFlags.contains(.control),
                      browser.bounds.contains(browser.convert(event.locationInWindow, from: nil)) else { return event }
                self.canvas.scrollWheel(with: event)
                return nil
            }
            try startWorker()
            #if !WEBKIT
            gestures = GestureBench(self)
            #endif
        } catch { report(error.localizedDescription) }
    }

    func showItems(_ items: [SheetItem]) {
        canvas.document.integralSheetFrames = true
        canvas.document.sheets = items
        #if !WEBKIT
        sidebar?.sync()
        #endif
        window.contentView!.layoutSubtreeIfNeeded()
        canvas.updateDocumentLayout(preservingViewport: false)
    }

    /// The book revision embedded in a render/preview URL (`/render/<revision>?…`).
    func revision(ofPreviewURL string: String) -> String? {
        guard let url = URL(string: string),
              let range = url.path.range(of: "/render/") else { return nil }
        return url.path[range.upperBound...].split(separator: "/").first.map(String.init)
    }

    /// The spread id in a preview URL's `spread` query item.
    func spread(ofPreviewURL string: String) -> String? {
        guard let components = URLComponents(string: string) else { return nil }
        return components.queryItems?.first(where: { $0.name == "spread" })?.value
    }

    /// The editor session secret in the base URL's `/s/<secret>/` path.
    func previewSessionSecret() -> String? {
        guard let base, let range = base.path.range(of: "/s/") else { return nil }
        return base.path[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Gives the preview renderer the editor session the render origin requires.
    func authorizePreviews() async throws {
        guard let secret = previewSessionSecret(), let base else {
            throw CanvasPreviewError("The document service URL has no preview session.")
        }
        #if WEBKIT
        guard let snapshotter else { throw CanvasPreviewError("The WebKit snapshotter is unavailable.") }
        if let cookie = HTTPCookie(properties: [.name: "if_session", .value: secret, .domain: "127.0.0.1", .path: "/"]) {
            await snapshotter.setCookie(cookie)
        }
        #else
        guard IFSetSessionCookie(base.absoluteString, "if_session", secret) else {
            throw CanvasPreviewError("Could not set the CEF preview session cookie.")
        }
        #endif
    }

    func writePreview(_ png: Data, index: Int, dump: String?) throws -> URL {
        let file = previewFile(index)
        try png.write(to: file, options: .atomic)
        if let dump {
            try? png.write(to: URL(fileURLWithPath: dump).appendingPathComponent(String(format: "snapshotter-%03d.png", index + 1)))
        }
        return file
    }

    // MARK: - Persistent preview cache

    /// Base directory for persistent previews. `CANVAS_PREVIEW_CACHE` overrides the
    /// user Caches location for benchmarks and tests; each book gets a subdirectory.
    var previewCacheRoot: URL {
        if let override = ProcessInfo.processInfo.environment["CANVAS_PREVIEW_CACHE"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches", isDirectory: true)
        return caches.appendingPathComponent("ImageFlowSpike/previews", isDirectory: true)
    }

    func previewCacheDirectory(for bookKey: String) -> URL {
        previewCacheRoot.appendingPathComponent(bookKey, isDirectory: true)
    }

    func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Ask the editor bridge for the current book summary. The summary contains the
    /// document content (project, photoIndex, photo revisions, texts, source digests
    /// and template hash) without starting a preview browser.
    func fetchProjectSummary() async throws -> [String: Any] {
        guard let base, let secret = previewSessionSecret(),
              let url = URL(string: base.absoluteString + "__imageflow/bridge/currentProject") else {
            throw CanvasPreviewError("The document service URL has no preview session.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(secret, forHTTPHeaderField: "x-imageflow-secret")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = Data("{\"args\":[]}".utf8)
        request.timeoutInterval = 10
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw CanvasPreviewError("Preview cache could not read the book summary.")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let value = result["value"] as? [String: Any] else {
            throw CanvasPreviewError("Preview cache received an invalid book summary.")
        }
        return value
    }

    /// Canonical content snapshot: everything that can affect rendered pixels, minus
    /// per-launch ids, ports, secrets, URLs, undo history, and photoRevisions (whose
    /// rendition keys include each copied book's inode/mtime observation stamp).
    func stableSummaryData(_ summary: [String: Any]) throws -> Data {
        var stable = summary
        for key in ["id", "handle", "history", "viewKey", "network", "photos", "folder", "photoRevisions"] {
            stable.removeValue(forKey: key)
        }
        if let sources = stable["sources"] as? [String: Any] {
            var normalized: [String: Any] = [:]
            for (key, raw) in sources {
                guard let status = raw as? [String: Any] else { continue }
                var entry: [String: Any] = [:]
                for field in ["key", "kind", "id", "name", "path", "linked", "state", "digest", "problem"] {
                    if let value = status[field] { entry[field] = value }
                }
                normalized[key] = entry
            }
            stable["sources"] = normalized
        }
        return try JSONSerialization.data(withJSONObject: stable, options: [.sortedKeys])
    }

    func fetchPreviewCacheIdentity() async -> PreviewCacheIdentity? {
        do {
            let summary = try await fetchProjectSummary()
            let contentKey = sha256Hex(try stableSummaryData(summary))
            let project = summary["project"] as? [String: Any] ?? [:]
            let template = project["template"] as? [String: Any] ?? [:]
            let identity: [String: Any] = [
                "title": project["title"] as? String ?? "",
                "templateId": template["id"] as? String ?? "",
                "templateVersion": template["version"] as? String ?? "",
                "folder": summary["folder"] as? String ?? "",
            ]
            let bookKey = sha256Hex(try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]))
            return PreviewCacheIdentity(bookKey: bookKey, contentKey: contentKey,
                                         templateHash: summary["templateHash"] as? String)
        } catch {
            fputs("Preview cache unavailable: \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    /// Cache file for one sheet at the fixed 2400 px preview width. The key covers the
    /// stable book content revision, template hash, engine, build version, spread id,
    /// sheet index and width.
    func previewCacheURL(index: Int, spread: String?, identity: PreviewCacheIdentity) -> URL {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let parts: [String: Any] = [
            "format": "imageflow-preview-v1",
            "engine": engine,
            "build": build,
            "template": identity.templateHash ?? "none",
            "content": identity.contentKey,
            "index": index,
            "spread": spread ?? "",
            "width": 2400,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: parts, options: [.sortedKeys])) ?? Data()
        let key = sha256Hex(data)
        let name = String(format: "sheet-%03d-", index + 1) + key + ".png"
        return previewCacheDirectory(for: identity.bookKey).appendingPathComponent(name)
    }

    func isValidCachedPreview(_ url: URL) -> Bool {
        let item = SheetItem(url: url)
        return item.isReadable && abs(item.pixelSize.width - 2400) <= 1
    }

    func materializePreview(from source: URL, to destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            try manager.removeItem(at: destination)
        }
        do {
            try manager.linkItem(at: source, to: destination)
        } catch {
            let data = try Data(contentsOf: source)
            try data.write(to: destination, options: .atomic)
        }
    }

    func pruneBookCache(directory: URL, expected: [URL]) {
        let expectedNames = Set(expected.map { $0.lastPathComponent })
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix("sheet-") && name.hasSuffix(".png") {
            if !expectedNames.contains(name) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    func pruneSheetCache(directory: URL, sheetNumber: Int, keeping: URL) {
        let prefix = String(format: "sheet-%03d-", sheetNumber)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".png") && name != keeping.lastPathComponent {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    @discardableResult
    func storePreviewInCache(_ png: Data, index: Int, spread spreadId: String?,
                             identity: PreviewCacheIdentity) -> Bool {
        let directory = previewCacheDirectory(for: identity.bookKey)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = previewCacheURL(index: index, spread: spreadId, identity: identity)
            try png.write(to: url, options: .atomic)
            pruneSheetCache(directory: directory, sheetNumber: index + 1, keeping: url)
            return true
        } catch {
            fputs("Preview cache write failed for sheet \(index + 1): \(error.localizedDescription)\n", stderr)
            return false
        }
    }

    /// Resize a live snapshot to the cache's 2400 px preview width before storing it.
    func canonicalPreviewPNG(_ data: Data, pixelWidth: Int) -> Data? {
        guard let source = NSBitmapImageRep(data: data), let snapshot = source.cgImage else { return nil }
        let targetHeight = max(1, Int((Double(pixelWidth) * Double(snapshot.height) / Double(snapshot.width)).rounded()))
        if snapshot.width == pixelWidth && snapshot.height == targetHeight { return data }
        guard let colorSpace = snapshot.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixelWidth, height: targetHeight,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(snapshot, in: CGRect(x: 0, y: 0, width: pixelWidth, height: targetHeight))
        guard let resized = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: resized).representation(using: .png, properties: [:])
    }

    func storeLivePreviewInCache(_ png: Data, index: Int, previewURL: String) async {
        guard let identity = await fetchPreviewCacheIdentity() else { return }
        guard let canonical = canonicalPreviewPNG(png, pixelWidth: 2400) else {
            fputs("Preview cache could not normalize sheet \(index + 1)\n", stderr)
            return
        }
        if storePreviewInCache(canonical, index: index, spread: spread(ofPreviewURL: previewURL), identity: identity) {
            fputs("Preview cached: sheet \(index + 1)\n", stderr)
        }
    }

    /// Load any matching cached previews, prune stale entries for this book, and if
    /// anything was cached show the sheet stack and open the selected editor at once.
    func preparePreviewCache(urls: [String], first: Int, dump: String?,
                             started: TimeInterval) async -> PreviewCacheLoad {
        guard let identity = await fetchPreviewCacheIdentity() else {
            return PreviewCacheLoad(identity: nil, cachedIndices: [], allCached: false)
        }
        let bookDirectory = previewCacheDirectory(for: identity.bookKey)
        try? FileManager.default.createDirectory(at: bookDirectory, withIntermediateDirectories: true)
        let expected = urls.indices.map {
            previewCacheURL(index: $0, spread: spread(ofPreviewURL: urls[$0]), identity: identity)
        }
        pruneBookCache(directory: bookDirectory, expected: expected)

        var cachedItems: [Int: SheetItem] = [:]
        for index in urls.indices {
            let source = expected[index]
            guard isValidCachedPreview(source) else { continue }
            do {
                let destination = previewFile(index)
                try materializePreview(from: source, to: destination)
                let item = SheetItem(url: destination)
                guard item.isReadable, abs(item.pixelSize.width - 2400) <= 1 else { continue }
                cachedItems[index] = item
            } catch {
                continue
            }
        }
        let cachedIndices = Set(cachedItems.keys)
        let result = PreviewCacheLoad(identity: identity, cachedIndices: cachedIndices,
                                      allCached: cachedIndices.count == urls.count)
        fputs("Preview cache: \(cachedIndices.count) of \(urls.count) sheets cached\n", stderr)
        guard !cachedIndices.isEmpty else { return result }

        let reference = cachedItems[first] ?? cachedIndices.sorted().compactMap { cachedItems[$0] }.first
        let placeholderSize = reference?.pixelSize ?? CGSize(width: 2400, height: 1600)
        previewURLs = urls
        currentRevision = revision(ofPreviewURL: urls[first])
        showItems(urls.indices.map { index in
            if let item = cachedItems[index] { return item }
            return SheetItem(url: previewFile(index), placeholderSize: placeholderSize)
        })
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        if cachedIndices.contains(first) {
            fputs("First preview: sheet \(first + 1) from cache in \(elapsed) ms\n", stderr)
        } else {
            fputs("First preview: sheet \(first + 1) from cached placeholders in \(elapsed) ms\n", stderr)
        }
        select(first)
        return result
    }

    #if !WEBKIT
    func cefEvaluate(_ view: NSView, _ script: String) async throws -> String? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
            IFCEFEvaluateJavaScript(view, script) { result, error in
                if let error {
                    continuation.resume(throwing: CEFBridgeError(error))
                } else {
                    continuation.resume(returning: result)
                }
            }
        }
    }

    func cefCapture(_ view: NSView, x: Double, y: Double, width: Double, height: Double, scale: Double) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            IFCEFCapturePNG(view, x, y, width, height, scale) { png, error in
                if let error {
                    continuation.resume(throwing: CEFBridgeError(error))
                } else if let png {
                    continuation.resume(returning: png)
                } else {
                    continuation.resume(throwing: CEFBridgeError("CEF returned no snapshot image."))
                }
            }
        }
    }

    func normalizedPNG(_ data: Data, pixelWidth: Int) throws -> Data {
        guard let source = NSBitmapImageRep(data: data), let snapshot = source.cgImage else {
            throw CanvasPreviewError("The CEF snapshot was not a PNG image.")
        }
        let targetHeight = max(1, Int((Double(pixelWidth) * Double(snapshot.height) / Double(snapshot.width)).rounded()))
        let finalImage: CGImage
        if snapshot.width == pixelWidth && snapshot.height == targetHeight {
            return data
        } else {
            guard let colorSpace = snapshot.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: pixelWidth, height: targetHeight,
                                          bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw CanvasPreviewError("Could not resize the CEF preview image.")
            }
            context.interpolationQuality = .high
            context.draw(snapshot, in: CGRect(x: 0, y: 0, width: pixelWidth, height: targetHeight))
            guard let resized = context.makeImage() else {
                throw CanvasPreviewError("Could not resize the CEF preview image.")
            }
            finalImage = resized
        }
        let representation = NSBitmapImageRep(cgImage: finalImage)
        guard let png = representation.representation(using: .png, properties: [:]) else {
            throw CanvasPreviewError("Could not encode the CEF preview image.")
        }
        return png
    }

    static func jsonStringLiteral(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value])) ?? Data("[\"\"]".utf8)
        let text = String(decoding: data, as: UTF8.self)
        return String(text.dropFirst().dropLast())
    }

    static func cefRenderReadyScript(expectedURL: String, timeoutMs: Int) -> String {
        let urlLiteral = Self.jsonStringLiteral(expectedURL)
        return """
        (async () => {
          const expected = new URL(\(urlLiteral));
          const here = new URL(location.href);
          if (here.origin !== expected.origin || here.pathname !== expected.pathname ||
              here.searchParams.get('view') !== expected.searchParams.get('view') ||
              here.searchParams.get('spread') !== expected.searchParams.get('spread')) {
            return JSON.stringify({ state: 'navigate', href: here.href });
          }
          const deadline = Date.now() + \(timeoutMs);
          let rawStatus;
          const visibleSheet = () => [...document.querySelectorAll('.if-view-sheet .if-sheet')]
            .find((node) => !node.closest('[hidden]') && node.getBoundingClientRect().width > 0 && node.getBoundingClientRect().height > 0);
          while (Date.now() < deadline) {
            const status = window.imageflowRenderStatus;
            if (status) {
              rawStatus = status;
              if (status.state === 'error') return JSON.stringify({ state: 'error', message: String(status.message ?? 'unknown render error') });
              if (status.state === 'ready' && visibleSheet()) break;
            }
            await new Promise((resolve) => setTimeout(resolve, 50));
          }
          if (!rawStatus) return JSON.stringify({ state: 'error', message: 'Timed out waiting for the renderer.' });
          if (Date.now() >= deadline) return JSON.stringify({ state: 'error', message: 'Timed out waiting for the sheet artwork.' });
          await document.fonts.ready;
          const images = [...document.images];
          await Promise.all(images.map((image) => image.complete ? Promise.resolve() : new Promise((resolve) => {
            image.addEventListener('load', resolve, { once: true });
            image.addEventListener('error', resolve, { once: true });
          })));
          await Promise.all(images.map((image) => typeof image.decode === 'function' ? image.decode().catch(() => {}) : Promise.resolve()));
          await new Promise((resolve) => {
            let settled = false;
            const finish = () => { if (settled) return; settled = true; clearTimeout(timer); resolve(); };
            const timer = setTimeout(finish, 250);
            requestAnimationFrame(() => requestAnimationFrame(finish));
          });
          const sheet = visibleSheet();
          if (!sheet) return JSON.stringify({ state: 'error', message: 'The rendered sheet is not visible.' });
          const rect = sheet.getBoundingClientRect();
          return JSON.stringify({ state: 'ready', x: rect.left, y: rect.top, width: rect.width, height: rect.height, dpr: window.devicePixelRatio || 1 });
        })()
        """
    }

    func cefSnapshotRenderPreview(_ view: NSView, url: String, pixelWidth: Int) async throws -> Data {
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        var lastProblem = "the renderer did not respond"
        while ProcessInfo.processInfo.systemUptime < deadline {
            let remainingMs = max(500, Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000))
            let script = Self.cefRenderReadyScript(expectedURL: url, timeoutMs: min(remainingMs, 30000))
            do {
                let raw = try await cefEvaluate(view, script)
                guard let raw,
                      let data = raw.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let state = object["state"] as? String else {
                    lastProblem = "unreadable renderer response"
                    try await Task.sleep(nanoseconds: 50_000_000)
                    continue
                }
                if state == "error" {
                    throw CanvasPreviewError(object["message"] as? String ?? "Sheet failed to render.")
                }
                if state == "ready" {
                    guard let x = (object["x"] as? NSNumber)?.doubleValue,
                          let y = (object["y"] as? NSNumber)?.doubleValue,
                          let width = (object["width"] as? NSNumber)?.doubleValue,
                          let height = (object["height"] as? NSNumber)?.doubleValue,
                          width >= 1, height >= 1 else {
                        throw CanvasPreviewError("The renderer reported invalid sheet bounds.")
                    }
                    let png = try await cefCapture(view, x: x, y: y, width: width, height: height,
                                                   scale: Double(pixelWidth) / (width * window.backingScaleFactor))
                    return try normalizedPNG(png, pixelWidth: pixelWidth)
                }
                lastProblem = state == "navigate" ? "navigation did not commit" : "unexpected renderer state \(state)"
            } catch let error as CanvasPreviewError {
                throw error
            } catch {
                lastProblem = error.localizedDescription
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw CanvasPreviewError("Timed out preparing the sheet preview: \(lastProblem)")
    }

    func cefSnapshotLiveSheet(_ view: NSView,
                              expectedRevision: String?, expectedSpread: String?) async throws -> Data {
        let hideID = "imageflow-native-sheet-snapshot-hide"
        let revisionLiteral = Self.jsonStringLiteral(expectedRevision ?? "")
        let spreadLiteral = Self.jsonStringLiteral(expectedSpread ?? "")
        let hideLiteral = Self.jsonStringLiteral(hideID)
        let prepareScript = """
        (async () => {
          const hideID = \(hideLiteral);
          const expectedRevision = \(revisionLiteral);
          const expectedSpread = \(spreadLiteral);
          const deadline = Date.now() + 10000;
          const raf = () => new Promise((resolve) => {
            let settled = false;
            const finish = () => { if (settled) return; settled = true; clearTimeout(timer); resolve(); };
            const timer = setTimeout(finish, 120);
            requestAnimationFrame(finish);
          });
          let frame = null;
          for (;;) {
            frame = [...document.querySelectorAll('iframe.canvas-live-frame')].find((node) => {
              const sheet = node.closest('.canvas-sheet');
              if (!sheet) return false;
              const style = getComputedStyle(sheet);
              if (style.display === 'none' || style.visibility === 'hidden') return false;
              if (!node.hasAttribute('data-current') || !node.hasAttribute('data-ready')) return false;
              if (expectedRevision && node.dataset.revision !== expectedRevision) return false;
              if (expectedSpread && node.dataset.spread !== expectedSpread) return false;
              const rect = node.getBoundingClientRect();
              return rect.width > 0 && rect.height > 0;
            });
            if (frame) break;
            if (Date.now() >= deadline) {
              const visible = [...document.querySelectorAll('iframe.canvas-live-frame')].map((node) => ({
                spread: node.dataset.spread || '', revision: node.dataset.revision || '',
                ready: node.hasAttribute('data-ready'), current: node.hasAttribute('data-current'),
                width: node.getBoundingClientRect().width, height: node.getBoundingClientRect().height,
              }));
              return JSON.stringify({ ok: false, reason: 'live sheet iframe not ready', visible });
            }
            await raf();
          }
          let style = document.getElementById(hideID);
          if (!style) {
            style = document.createElement('style');
            style.id = hideID;
            (document.head || document.documentElement).appendChild(style);
          }
          style.textContent = `
            .inline-text-editor, .inline-editor-bar, .crop-editor, .crop-toolbar, .edit-popover,
            .item-controls.editing-bar, .element-editor, .guides, .cover-guides,
            .sheet-selection, .facing-page-selection, .active-spread-page,
            .canvas-sheet-hover, .sheet-hover { visibility: hidden !important; }
            html, body, iframe.canvas-live-frame { caret-color: transparent !important; }
          `;
          await raf();
          await raf();
          const rect = frame.getBoundingClientRect();
          const fillsView = Math.abs(rect.left) <= 1 && Math.abs(rect.top) <= 1 &&
            Math.abs(innerWidth - rect.right) <= 1 && Math.abs(innerHeight - rect.bottom) <= 1;
          return JSON.stringify({ ok: fillsView, width: innerWidth, height: innerHeight, dpr: devicePixelRatio });
        })()
        """
        let raw: String?
        do {
            raw = try await cefEvaluate(view, prepareScript)
        } catch {
            throw CanvasPreviewError("Live sheet snapshot script failed: \(error.localizedDescription)")
        }
        let restoreScript = "document.getElementById(\(hideLiteral))?.remove(); true;"
        guard let raw,
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["ok"] as? Bool == true,
              let width = (object["width"] as? NSNumber)?.doubleValue,
              let height = (object["height"] as? NSNumber)?.doubleValue,
              let dpr = (object["dpr"] as? NSNumber)?.doubleValue,
              width >= 1, height >= 1, dpr > 0 else {
            _ = try? await cefEvaluate(view, restoreScript)
            let detail = raw ?? "no result"
            throw CanvasPreviewError("Live sheet is not ready: \(detail)")
        }
        do {
            // The live iframe fills the view. Capture it at its existing backing
            // size so Chromium never zooms the outgoing spread during the handoff.
            let png = try await cefCapture(view, x: 0, y: 0, width: 0, height: 0, scale: 1)
            if smoke {
                guard let image = NSBitmapImageRep(data: png),
                      abs(Double(image.pixelsWide) - width * dpr) <= 1,
                      abs(Double(image.pixelsHigh) - height * dpr) <= 1 else {
                    throw CanvasPreviewError("The live capture changed the viewport size.")
                }
            }
            _ = try? await cefEvaluate(view, restoreScript)
            return png
        } catch {
            _ = try? await cefEvaluate(view, restoreScript)
            throw CanvasPreviewError("Could not capture the live sheet: \(error.localizedDescription)")
        }
    }
    #endif

    func startWorker() throws {
        let output = Pipe()
        worker.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
        worker.arguments = [CommandLine.arguments[3], "--cef", directory.appendingPathComponent("edits").path]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.standardError
        try worker.run()
        Task {
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    if let reply = try? JSONDecoder().decode(Reply.self, from: Data(line.utf8)) {
                        receive(reply)
                    } else { fputs(line + "\n", stderr) }
                }
                report("Document service stopped")
            } catch { report(error.localizedDescription) }
        }
    }

    func report(_ message: String) {
        status.stringValue = message
        fputs(message + "\n", stderr)
    }

    func placeBrowser() {
        guard let active, let browser else { return }
        let rect = canvas.document.sheetFrames[active]
        if browser.frame != rect { browser.frame = rect }
    }

    func viewportChanged() {
        placeBrowser()
        #if !WEBKIT
        // Neither benchmark picks a new spread on scroll: the switch benchmark selects its own, and the gesture
        // benchmark keeps the live spread, as the Electron editor does on scroll.
        guard benchmark == nil, gestures == nil, sidebar?.busy != true else { return }
        #endif
        guard !smoke else { return }
        settling?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Only a scroll that moves the edited sheet fully out of view picks a new one,
            // and never right after a click (focus/zoom changes also move the viewport).
            guard ProcessInfo.processInfo.systemUptime - self.lastSelection > 0.4 else { return }
            let visible = self.canvas.documentVisibleRect
            let frames = self.canvas.document.sheetFrames
            if frames.indices.contains(self.requested), frames[self.requested].intersects(visible) { return }
            guard let index = frames.firstIndex(where: { $0.minY <= visible.midY && $0.maxY >= visible.midY }) else { return }
            if index != self.requested { self.select(index) }
        }
        settling = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: task)
    }

    func select(_ index: Int) {
        settling?.cancel()
        lastSelection = ProcessInfo.processInfo.systemUptime
        #if !WEBKIT
        if sidebar?.busy == true { return }
        if index != requested { queuedClick = nil }
        #endif
        requested = index
        if canvas.document.selection != index { canvas.document.selection = index }
        #if !WEBKIT
        sidebar?.sync()
        #endif
        advance()
    }

    func snapshotLiveSheet(_ view: NSView, pixelWidth: Int,
                           expectedRevision: String?, expectedSpread: String?) async throws -> Data {
        #if WEBKIT
        return try await webKitSnapshotSheet(view, pixelWidth: pixelWidth,
                                             expectedRevision: expectedRevision,
                                             expectedSpread: expectedSpread)
        #else
        return try await cefSnapshotLiveSheet(view,
                                              expectedRevision: expectedRevision,
                                              expectedSpread: expectedSpread)
        #endif
    }

    func advance() {
        guard let base, pending == nil else { return }
        #if !WEBKIT
        if let sidebar, sidebar.busy {
            queuedClick = nil
            if let active { send("finish", active) }
            else { sidebar.sendEdit() }
            return
        }
        #endif
        guard active != requested else { return }
        if let active {
            send("finish", active)
            return
        }
        let index = requested
        active = index
        sessionRevision = currentRevision
        #if !WEBKIT
        if benchmark != nil { canvas.focusSheetForEditing(index) }
        #endif
        if smoke { canvas.focusSheetForEditing(index) }
        let rect = canvas.document.sheetFrames[index]
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "sheet", value: String(index))]
        let editorURL = parts.url!.absoluteString
        if let browser {
            browser.frame = rect
        } else {
            guard let view = IFCreateBrowser(rect, editorURL) else {
                active = nil
                report("Cannot create embedded browser")
                return
            }
            browser = view
            view.alphaValue = 0.01
            canvas.document.addSubview(view)
        }
        report("Preparing spread \(index + 1)…")
        send("open", index)
    }

    func send(_ action: String, _ index: Int, extra: [String: Any] = [:]) {
        serial += 1
        pending = serial
        operation = action
        started = ProcessInfo.processInfo.systemUptime
        do {
            var command = extra
            command["id"] = serial
            command["action"] = action
            command["sheet"] = index
            var data = try JSONSerialization.data(withJSONObject: command)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch {
            pending = nil
            #if !WEBKIT
            if let sidebar, sidebar.busy { sidebar.fail(error.localizedDescription); return }
            #endif
            report(error.localizedDescription)
        }
    }

    func receive(_ reply: Reply) {
        if reply.id == 0, let url = reply.url {
            base = URL(string: url)
            #if !WEBKIT
            sidebar?.accept(reply.sidebar)
            #endif
            if let previews = reply.previews {
                if canvas.document.sheets.isEmpty {
                    let first = smoke ? (Int(ProcessInfo.processInfo.environment["PROBE_SHEET"] ?? "") ?? 3) : requested
                    previewTask = Task { @MainActor in
                        defer { self.previewTask = nil }
                        do {
                            try await self.generatePreviews(previews, first: first)
                        } catch is CancellationError { return }
                        catch {
                            self.report("Previews failed: \(error.localizedDescription)")
                            if self.smoke { NSApp.terminate(nil) }
                        }
                    }
                    return
                }
                previewURLs = previews
                currentRevision = previews.lazy.compactMap { self.revision(ofPreviewURL: $0) }.first
            }
            select(smoke ? (Int(ProcessInfo.processInfo.environment["PROBE_SHEET"] ?? "") ?? 3) : requested)
            return
        }
        guard reply.id == pending else { return }
        #if !WEBKIT
        if operation == "sidebar", let sidebar {
            pending = nil
            sidebar.receive(reply)
            return
        }
        sidebar?.accept(reply.sidebar)
        #endif
        guard let index = active else { return }
        pending = nil
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        fputs("\(operation) spread \(index + 1): \(elapsed) ms\n", stderr)
        if let error = reply.error {
            #if !WEBKIT
            queuedClick = nil
            if sidebar?.busy == true { sidebar?.fail(error) }
            #endif
            report(error)
            if operation == "open" { active = nil }
            if smoke { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) } }
            return
        }
        if operation == "probe" {
            probed = true
            select(index == 2 ? 3 : 1)
            return
        }
        if operation == "finish", let preview = reply.preview, index < previewURLs.count {
            let previewRevision = revision(ofPreviewURL: preview)
            // A save always changes the global book revision, including for sheets that were not edited.
            // Capture a save or fill a missing preview if we reached this sheet
            // before the background renderer. Never leave a blank sheet behind.
            // CANVAS_SNAPSHOT_FORCE is test-only: snapshot even when the sheet was not edited.
            let forced = ProcessInfo.processInfo.environment["CANVAS_SNAPSHOT_FORCE"] == "1"
            let edited = preview != previewURLs[index] && (forced || previewRevision == nil || previewRevision != sessionRevision)
            if let previewRevision { currentRevision = previewRevision }
            if edited || !canvas.document.sheets[index].isReadable {
                previewURLs[index] = preview
                pending = serial
                let browser = self.browser
                let revision = previewRevision
                let spread = spread(ofPreviewURL: preview)
                Task { @MainActor in
                    let started = ProcessInfo.processInfo.systemUptime
                    if let browser {
                        do {
                            // Snapshot the live editor's sheet rather than spinning up a second browser.
                            let data = try await self.snapshotLiveSheet(browser, pixelWidth: 2400,
                                                                        expectedRevision: revision, expectedSpread: spread)
                            let file = self.previewFile(index)
                            try data.write(to: file, options: .atomic)
                            if let dump = ProcessInfo.processInfo.environment["CANVAS_SNAPSHOT_DUMP"] {
                                try? data.write(to: URL(fileURLWithPath: dump).appendingPathComponent(String(format: "live-%03d.png", index + 1)))
                            }
                            let item = SheetItem(url: file)
                            let frame = self.canvas.document.sheetFrames[index]
                            if frame.intersects(self.canvas.document.visibleRect) {
                                let pixels = frame.width * self.window.backingScaleFactor * self.canvas.magnification
                                await SheetImageCache.shared.prepareReplacement(item, pixelWidth: pixels)
                            }
                            self.canvas.document.sheets[index] = item
                            #if !WEBKIT
                            self.sidebar?.previewReady(index)
                            #endif
                            self.canvas.document.displayIfNeeded()
                            // Store the recaptured sheet under the new content revision so a
                            // later launch with this edited book reuses it instead of the old preview.
                            await self.storeLivePreviewInCache(data, index: index, previewURL: preview)
                        } catch {
                            fputs("live preview spread \(index + 1) failed: \(error.localizedDescription)\n", stderr)
                            if self.smoke { NSApp.terminate(nil) }
                        }
                    }
                    fputs("preview spread \(index + 1): \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
                    // Re-enter the ordinary finish path; `pending` still names this command.
                    self.receive(Reply(id: self.serial, url: nil, path: nil, error: nil, previews: nil, preview: nil))
                }
                return
            }
            // Revision-only URL change on an unedited sheet: keep the existing preview PNG.
            previewURLs[index] = preview
        }
        if operation == "finish" {
            if let path = reply.path {
                let url = URL(fileURLWithPath: path)
                let item = SheetItem(url: url)
                guard item.image != nil else { report("Unreadable artwork"); return }
                canvas.document.sheets[index] = item
                try? FileManager.default.removeItem(at: url)
                canvas.document.displayIfNeeded()
            }
            browser?.alphaValue = 0.01
            #if WEBKIT
            window.makeFirstResponder(canvas)
            #else
            if sidebar?.hasFocus != true { window.makeFirstResponder(canvas) }
            #endif
            active = nil
            advance()
            return
        }
        #if !WEBKIT
        if sidebar?.busy == true { advance(); return }
        #endif
        if requested != index { advance(); return }
        placeBrowser()
        browser?.alphaValue = 1
        report("Spread \(index + 1) · Click a photo or text to edit")
        #if !WEBKIT
        deliverClickIfReady()
        benchmark?.ready(self)
        #endif
        if smoke {
            precondition(browser?.window === window && browser?.superview === canvas.document)
            precondition(browser?.subviews.isEmpty == false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                #if !WEBKIT
                if ProcessInfo.processInfo.environment["CEF_RAPID_CLICK"] == "1" {
                    self.rapidClickProbe(index)
                    return
                }
                #endif
                if !self.probed {
                    #if WEBKIT
                    Task { @MainActor in
                        do {
                            try await probeWebKit(self.browser!)
                            self.probed = true
                            self.select(1)
                        } catch {
                            self.report("WebKit probe failed \(error)")
                            NSApp.terminate(nil)
                        }
                    }
                    #else
                    self.send("probe", index)
                    #endif
                }
                else if index == 1 { self.select(3) }
                else {
                    self.success = true
                    let hold = Double(ProcessInfo.processInfo.environment["CANVAS_HOLD"] ?? "") ?? 0
                    if hold > 0 {
                        fputs("Holding \(hold) s before exit\n", stderr)
                        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { NSApp.terminate(nil) }
                    } else {
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Let any in-flight preview render finish while the document service and
        // disposable book still exist. Closing stdin first deletes the book copy
        // and turns the pending render into a logged missing-file error.
        if shutdownState == 2 { return .terminateNow }
        if shutdownState == 1 { return .terminateCancel }
        guard let task = previewTask else { return .terminateNow }
        shutdownState = 1
        task.cancel()
        // Cancel this termination request and request it again once the preview
        // pass has stopped; terminateLater stalls Swift's main-actor queue.
        Task { @MainActor in
            await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    await task.value
                    return true
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(5))
                    return false
                }
                let finished = await group.next() ?? false
                group.cancelAll()
                if !finished { fputs("Preview pass did not stop before termination\n", stderr) }
            }
            self.shutdownState = 2
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) {
        previewTask?.cancel()
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        try? input.fileHandleForWriting.close()
        IFStopCEF()
        if smoke { exit(success ? 0 : 1) }
    }
}

guard MainActor.assumeIsolated({ IFPrepareApplication(); return IFStartCEF() }) else { fatalError("Editor startup failed") }
let application = NSApplication.shared
application.setActivationPolicy(.regular)
let delegate = MainActor.assumeIsolated { CanvasApp() }
application.delegate = delegate
application.run()
