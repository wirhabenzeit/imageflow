import AppKit
import Foundation
import WebKit

enum Surface: String { case interior, cover }

/// Exports a book with WebKit as #519 measured it: an export frame in a window that WebKit keeps painting but nobody
/// sees, every `.if-print-page` captured on its own with `createPDF(rect:)` once its photos are decoded and painted,
/// then the Node post-processor (postprocess.ts) for exact page boxes, JPEG photos and preflight.
@MainActor
final class Exporter: NSObject, WKNavigationDelegate {
    let server: BookServer
    let repo: URL
    let progress: (String) -> Void
    private var window: NSWindow?
    private var loaded: CheckedContinuation<Void, Error>?

    init(server: BookServer, repo: URL, progress: @escaping (String) -> Void) {
        self.server = server
        self.repo = repo
        self.progress = progress
    }

    struct PageInfo: Codable { let x: Double; let y: Double; let width: Double; let height: Double; let images: Int }

    func export(_ surface: Surface, to output: URL) async throws -> String {
        let folder = server.dump.appendingPathComponent("export")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let started = CFAbsoluteTimeGetCurrent()

        // Ordered behind everything with alpha 0 rather than ordered out: WebKit then still counts the view as
        // visible and paints it, which createPDF needs for its photos (#519).
        let configuration = WKWebViewConfiguration()
        // Proxies unless SHELL_FULL_PHOTOS is set: WebKit drew some full-size photos into the PDF partly or not at all.
        let handler = ProcessInfo.processInfo.environment["SHELL_FULL_PHOTOS"] == nil ? BookServer(proxying: server) : server
        configuration.setURLSchemeHandler(handler, forURLScheme: "imageflow")
        configuration.suppressesIncrementalRendering = true
        if ProcessInfo.processInfo.environment["SHELL_TRACE"] != nil {
            // The frame's errors and warnings, on stderr.
            configuration.userContentController.add(ConsoleRelay(progress), name: "console")
            configuration.userContentController.addUserScript(WKUserScript(source: """
                for (const level of ['error', 'warn']) {
                  const original = console[level];
                  console[level] = (...args) => { webkit.messageHandlers.console.postMessage(level + ': ' + args.map(String).join(' ')); original(...args); };
                }
                addEventListener('error', (event) => webkit.messageHandlers.console.postMessage('uncaught: ' + event.message));
                addEventListener('unhandledrejection', (event) => webkit.messageHandlers.console.postMessage('rejection: ' + event.reason));
                """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        let frame = NSRect(x: 0, y: 0, width: 1200, height: 1200)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.stationary, .ignoresCycle, .transient]
        let webView = WKWebView(frame: frame, configuration: configuration)
        // A window nobody sees counts as occluded, and WebKit then runs no animation frames: tell it not to look
        // (private SPI, WKWebViewPrivate.h).
        if ProcessInfo.processInfo.environment["SHELL_OCCLUSION"] == nil { disableOcclusionDetection(webView) }
        webView.navigationDelegate = self
        window.contentView = webView
        window.orderBack(nil)
        self.window = window
        defer { window.orderOut(nil); window.close(); self.window = nil }

        progress(surface == .cover ? "Rendering cover…" : "Rendering spreads…")
        var url = server.bookURL
        if surface == .cover { url = URL(string: url.absoluteString + "?view=cover")! }
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.load(URLRequest(url: url))
        }
        let statusJSON = try await renderStatus(webView)
        let status = try JSONSerialization.jsonObject(with: Data(statusJSON.utf8)) as! [String: Any]
        if status["state"] as? String == "error" { throw ShellError("The book did not render: \(status["message"] ?? "")") }

        if let script = ProcessInfo.processInfo.environment["SHELL_EVAL"] {
            // Debugging: a JS expression evaluated in the rendered export frame, printed as JSON.
            let value = try await webView.callAsyncJavaScript("return JSON.stringify(await (async () => (\(script)))())", in: nil, contentWorld: .page)
            progress("SHELL_EVAL: \(value ?? "null")")
        }
        // Gradients whose alpha varies, drawn as PNGs: WebKit's PDF would print them opaque (Flatten.swift).
        var transparencyJSON = "null"
        if ProcessInfo.processInfo.environment["SHELL_KEEP_GRADIENTS"] == nil {
            transparencyJSON = try await webView.callAsyncJavaScript(flattenTranslucentGradients, in: nil, contentWorld: .page) as? String ?? "null"
            progress("Gradients: \(transparencyJSON)")
        }
        let pages = try await pageInfo(webView)
        guard let first = pages.first else { throw ShellError("The export frame has no .if-print-page.") }
        // A window one page in size, so a page scrolled into view is painted whole.
        let pageSize = NSSize(width: ceil(first.width), height: ceil(first.height))
        window.setContentSize(pageSize)
        webView.frame = NSRect(origin: .zero, size: pageSize)

        progress("Printing \(pages.count) pages…")
        for (index, page) in pages.enumerated() {
            let t = CFAbsoluteTimeGetCurrent()
            try await paintPage(webView, index)
            if ProcessInfo.processInfo.environment["SHELL_TRACE"] != nil { progress(String(format: "  page %d painted in %.0f ms", index + 1, (CFAbsoluteTimeGetCurrent() - t) * 1000)) }
            let pdf = WKPDFConfiguration()
            pdf.rect = CGRect(x: page.x, y: page.y, width: page.width, height: page.height)
            let data = try await webView.pdf(configuration: pdf)
            try data.write(to: folder.appendingPathComponent("page-\(index + 1).pdf"))
        }
        let webkitMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
        _ = try await server.renditions.write(to: folder.appendingPathComponent("renditions"))

        let pagesJSON = try JSONEncoder().encode(pages.map { ShellPage(images: $0.images, rect: .init(width: $0.width, height: $0.height)) })
        let shell = "{\"surface\":\"\(surface.rawValue)\",\"webkitMs\":\(webkitMs),\"pages\":\(String(decoding: pagesJSON, as: UTF8.self)),\"gradients\":\(transparencyJSON),\"status\":\(statusJSON)}"
        try shell.write(to: folder.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)

        progress("Post-processing PDF…")
        return try await postprocess(to: output)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in loaded?.resume(); loaded = nil }
    }
    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in loaded?.resume(throwing: error); loaded = nil }
    }
    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in loaded?.resume(throwing: error); loaded = nil }
    }

    /// Waits for `window.imageflowRenderStatus` as desktop/export.ts does (without its idle budget: a fixed 3 minutes).
    private func renderStatus(_ webView: WKWebView) async throws -> String {
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            if let json = try await webView.evaluateJavaScript("window.imageflowRenderStatus ? JSON.stringify(window.imageflowRenderStatus) : null") as? String {
                return json
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ShellError("Timed out rendering the book.")
    }

    /// Each print page in document coordinates, and how many photos it places.
    private func pageInfo(_ webView: WKWebView) async throws -> [PageInfo] {
        let json = try await webView.evaluateJavaScript("""
            JSON.stringify([...document.querySelectorAll('.if-print-page')].map((page) => {
              const r = page.getBoundingClientRect();
              // Only photos that show on this page: a page holds its whole sheet, clipped to the page, and a photo's
              // box clips it too.
              const visible = (img) => {
                let box = img.getBoundingClientRect();
                box = { left: box.left, top: box.top, right: box.right, bottom: box.bottom };
                for (let e = img.parentElement; e && e !== page.parentElement; e = e.parentElement) {
                  if (getComputedStyle(e).overflow === 'visible' && e !== page) continue;
                  const c = e.getBoundingClientRect();
                  box = { left: Math.max(box.left, c.left), top: Math.max(box.top, c.top), right: Math.min(box.right, c.right), bottom: Math.min(box.bottom, c.bottom) };
                }
                return box.right - box.left > 2 && box.bottom - box.top > 2;
              };
              const images = new Set([...page.querySelectorAll('img')].filter((img) => (img.currentSrc || img.src) && visible(img))
                .map((img) => img.currentSrc || img.src));
              return { x: r.left + scrollX, y: r.top + scrollY, width: r.width, height: r.height, images: images.size };
            }))
            """) as! String
        return try JSONDecoder().decode([PageInfo].self, from: Data(json.utf8))
    }

    /// Scrolls page `index` into view, decodes its photos, waits two frames and forces a paint commit (#519).
    private func paintPage(_ webView: WKWebView, _ index: Int) async throws {
        let framed = try await webView.callAsyncJavaScript("""
            const page = document.querySelectorAll('.if-print-page')[index];
            page.scrollIntoView({ block: 'start' });
            for (const img of page.querySelectorAll('img')) { img.loading = 'eager'; img.decoding = 'sync'; }
            const images = [...page.querySelectorAll('img')];
            const decoded = await Promise.allSettled(images.map((img) => img.decode()));
            // An occluded window may never run animation frames: give up on them after half a second.
            const framed = await Promise.race([
              new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)))),
              new Promise((resolve) => setTimeout(() => resolve(false), 500)),
            ]);
            const problems = images.map((img, i) => ({ src: (img.currentSrc || img.src).split('/').slice(-2).join('/'), complete: img.complete,
              width: img.naturalWidth, decoded: decoded[i].status === 'fulfilled' ? 'ok' : String(decoded[i].reason) }))
              .filter((image) => !image.complete || !image.width || image.decoded !== 'ok');
            return JSON.stringify({ framed, problems });
            """, arguments: ["index": index], in: nil, contentWorld: .page)
        let result = (framed as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        if result?["framed"] as? Bool != true { progress("  page \(index + 1): no animation frame within 500 ms") }
        if let problems = result?["problems"] as? [Any], !problems.isEmpty { progress("  page \(index + 1): images \(problems)") }
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        snapshot.afterScreenUpdates = true
        let snapped = try await withTimeout(seconds: 5) { try await webView.takeSnapshot(configuration: snapshot) }
        if snapped == nil { progress("  page \(index + 1): snapshot timed out") }
    }

    private func postprocess(to output: URL) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", "spikes/swiftui-webkit/run.mjs", "postprocess", server.dump.path, output.path]
        process.currentDirectoryURL = repo
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = await Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }.value
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else { throw ShellError("Post-processing failed:\n\(text)") }
        return text
    }
}

/// A page as postprocess.ts reads it.
struct ShellPage: Encodable {
    struct Size: Encodable { let width: Double; let height: Double }
    let images: Int
    let rect: Size
}

/// The operation's result, or nil if it takes longer than `seconds`.
@MainActor
func withTimeout<T>(seconds: Double, _ operation: @escaping @MainActor () async throws -> T) async throws -> T? {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { @MainActor in try await operation() }
        group.addTask { try await Task.sleep(for: .seconds(seconds)); return nil }
        let first = try await group.next()!
        group.cancelAll()
        return first
    }
}

/// `-[WKWebView _setWindowOcclusionDetectionEnabled:NO]`, if this WebKit has it.
@MainActor
func disableOcclusionDetection(_ webView: WKWebView) {
    let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
    guard let method = class_getInstanceMethod(WKWebView.self, selector) else { return }
    typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
    unsafeBitCast(method_getImplementation(method), to: Setter.self)(webView, selector, false)
}

final class ConsoleRelay: NSObject, WKScriptMessageHandler {
    let log: (String) -> Void
    init(_ log: @escaping (String) -> Void) { self.log = log }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        log("  console \(message.body)")
    }
}
