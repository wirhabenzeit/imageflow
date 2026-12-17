import AppKit
import WebKit

// One WKWebView in a window nobody sees, driven by JSON lines on stdin, answered by JSON lines on stdout:
//   {"op": "load", "html": "<…>"}        → {"ok": true}
//   {"op": "eval", "script": "<body>"}   → {"value": <the body's return value>} or {"error": "…"}
//   {"op": "pdf", "rect": [x, y, w, h], "path": "…"} → {"ok": true}: createPDF(rect:) of that part of the page, as the
//                                                     shell's exporter captures a page
// `script` is the body of an async function (callAsyncJavaScript); return JSON-serializable values.
@MainActor
final class Page: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    let window: NSWindow
    private var loaded: CheckedContinuation<Void, Error>?

    override init() {
        let frame = NSRect(x: 0, y: 0, width: 1400, height: 1000)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        webView = WKWebView(frame: frame, configuration: WKWebViewConfiguration())
        super.init()
        webView.navigationDelegate = self
        window.contentView = webView
        window.orderBack(nil)
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if let method = class_getInstanceMethod(WKWebView.self, selector) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(method_getImplementation(method), to: Setter.self)(webView, selector, false)
        }
    }

    func load(_ html: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: URL(string: "about:blank"))
        }
    }

    func evaluate(_ script: String) async throws -> Any? {
        // Through JSON, so any value the page returns arrives as the page meant it.
        let json = try await webView.callAsyncJavaScript("const value = await (async () => { \(script) })(); return JSON.stringify(value === undefined ? null : value);",
                                                         in: nil, contentWorld: .page) as? String
        return try json.map { try JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in loaded?.resume(); loaded = nil }
    }
    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in loaded?.resume(throwing: error); loaded = nil }
    }
}

func reply(_ object: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: .fragmentsAllowed)) ?? Data("{\"error\":\"unserializable\"}".utf8)
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    let page = Page()
    let lines = AsyncStream<String> { continuation in
        Thread.detachNewThread {
            while let line = readLine(strippingNewline: true) { continuation.yield(line) }
            continuation.finish()
        }
    }
    for await line in lines {
        guard let request = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { reply(["error": "bad request"]); continue }
        do {
            switch request["op"] as? String {
            case "load": try await page.load(request["html"] as? String ?? ""); reply(["ok": true])
            case "eval": reply(["value": try await page.evaluate(request["script"] as? String ?? "") ?? NSNull()])
            case "pdf":
                let rect = (request["rect"] as? [Double]) ?? []
                let configuration = WKPDFConfiguration()
                if rect.count == 4 { configuration.rect = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]) }
                let data = try await page.webView.pdf(configuration: configuration)
                try data.write(to: URL(fileURLWithPath: request["path"] as? String ?? "page.pdf"))
                reply(["ok": true])
            default: reply(["error": "unknown op"])
            }
        } catch {
            reply(["error": String(describing: error)])
        }
    }
    exit(0)
}
app.run()
