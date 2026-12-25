import AppKit
import WebKit

@MainActor
func makeEditorEngine() -> EditorEngine { WebKitEngine() }

/// The editor in a WKWebView: no bundled browser, but slower artwork and export than Chromium (measured in the
/// #519 spikes, PR #528).
@MainActor
final class WebKitEngine: EditorEngine {
    let name = "WebKit"
    let forwardsClicks = false

    func start() throws {
        if !WebKitRuntime.shared.start() { throw EditorError("WebKit could not start.") }
    }

    /// `sites`: only for books opened as documents, which this engine does not open.
    func makeEditorView(frame: NSRect, url: String, renderURL: String?, sites: ReachableSites?, channel: PageChannel, server: EditorAnswer?) -> NSView? {
        guard let initial = URL(string: url) else { return nil }
        return WebKitRuntime.shared.createBrowser(frame: frame, initialURL: initial,
                                                  rule: NavigationRule(page: url, frames: renderURL), channel: channel)
    }

    func closeEditorView(_ view: NSView) {
        (view as? WebKitBrowserView)?.stop()
        view.removeFromSuperview()
    }

    func click(_ view: NSView, at point: CGPoint) {}

    /// Every frame has the message handler already.
    func exposeChannelToFrames(_ view: NSView) {}

    func evaluate(_ view: NSView, _ expression: String) async throws -> String? {
        guard let webView = WebKitViewLookup.webView(in: view) else { throw WebKitError.browserNotFound }
        // The newline keeps a `)` after an expression ending in a // comment from being swallowed.
        let value = try await webView.callAsyncJavaScript("return await (\(expression)\n);", arguments: [:], in: nil, contentWorld: .page)
        switch value {
        case nil, is NSNull: return nil
        case let string as String: return string
        case let other?:
            guard JSONSerialization.isValidJSONObject(other) else { return String(describing: other) }
            return String(decoding: try JSONSerialization.data(withJSONObject: other), as: UTF8.self)
        }
    }

    func captureLiveSheet(_ view: NSView, rect: CGRect) async throws -> Data {
        guard let webView = WebKitViewLookup.webView(in: view) else { throw WebKitError.browserNotFound }
        let sheet = rect.intersection(webView.bounds)
        guard !sheet.isNull, sheet.width >= 1, sheet.height >= 1 else { throw WebKitError.snapshotUnavailable }
        let scale = max(1, webView.window?.backingScaleFactor ?? 2)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = sheet
        configuration.snapshotWidth = NSNumber(value: Double(Self.previewWidth) / Double(scale))
        configuration.afterScreenUpdates = true
        let image = try await webView.takeSnapshot(configuration: configuration)
        var proposed = NSRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
            throw WebKitError.snapshotUnavailable
        }
        return try PreviewImage.png(png, pixelWidth: Self.previewWidth)
    }

    private static let previewWidth = 2400

    func makePreviewRenderer(window: NSWindow, source: PreviewSource) async throws -> PreviewRenderer {
        guard let (base, cookieName, secret) = source.session else { throw EditorError("The book has no session for its previews.") }
        let snapshotter = SheetSnapshotter()
        // Parsed from a header because HTTPCookiePropertyKey has no HttpOnly: page script must not read the secret.
        let header = "\(cookieName)=\(secret); Path=/; HttpOnly; SameSite=Strict"
        guard let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: base).first else {
            throw EditorError("Could not set the preview session cookie.")
        }
        await snapshotter.setCookie(cookie)
        return WebKitPreviewRenderer(snapshotter)
    }

    /// Nothing to remove: every web view has a non-persistent store of its own, released with the view.
    func removeSessionCookie(base: URL, name: String) {}

    func stop() { WebKitRuntime.shared.stop() }
}

@MainActor
private final class WebKitPreviewRenderer: PreviewRenderer {
    private let snapshotter: SheetSnapshotter
    var beforePictured: (@MainActor () async -> Void)?
    init(_ snapshotter: SheetSnapshotter) { self.snapshotter = snapshotter }

    func sheet(url: String, pixelWidth: Int, waitForPictures: Bool) async throws -> SheetPreview {
        guard let location = URL(string: url) else { throw EditorError("Invalid preview URL.") }
        return try await snapshotter.sheet(url: location, pixelWidth: pixelWidth, waitForPictures: waitForPictures)
    }

    func pngBatch(url: String, tilePixelWidth: Int, waitForPictures: Bool) async throws -> PreviewBatchResult {
        guard let location = URL(string: url) else { throw EditorError("Invalid preview URL.") }
        return try await snapshotter.pngBatch(url: location, tilePixelWidth: tilePixelWidth)
    }

    func close() async { await snapshotter.discard() }
}
