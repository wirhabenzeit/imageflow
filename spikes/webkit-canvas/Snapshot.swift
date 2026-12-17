import AppKit
import WebKit

// A reusable WebKit sheet snapshotter for the canvas spike.
//
// usage:
//   let snapshotter = SheetSnapshotter()
//   let png = try await snapshotter.png(url: renderURL, pixelWidth: 2400, aspect: 2400.0 / 1212.0)
//
// The renderer page (`?view=sheet&spread=...`) fits one sheet to the viewport width and publishes
// `window.imageflowRenderStatus` as 'ready' or 'error'. The WKWebView is sized so the CSS viewport is
// `pixelWidth` points wide and `pixelWidth / aspect` points tall, so the sheet exactly fills it.
//
// Background visibility
// ---------------------
// WebKit decides whether a page is visible (document.visibilityState, requestAnimationFrame, timer
// throttling) from its window's occlusion state. Measured on macOS 27.3 with the display asleep and the
// session locked (every window reports not visible at the WindowServer level, occlusionState raw value
// 8192, `contains(.visible) == false`):
//
//   configuration                                        visibility  rAF in 3 s  setTimeout(50) ticks in 3 s
//   detached view (no window), default preferences       hidden      0           12
//   detached view, inactiveSchedulingPolicy = .none       hidden      0           13
//   borderless window offscreen, orderFront, default      hidden      0           12
//   borderless window offscreen, orderFront, .none        hidden      0           12
//   borderless window onscreen, orderFront, .none         hidden      0           12
//   borderless window + hidden-timer prefs disabled       hidden      0           30
//   borderless window + NSWindow.occlusionState override  visible     182         58
//   borderless window + _setWindowOcclusionDetectionEnabled(false)  visible  182  58
//   detached view + all of the above                      hidden      0           31
//
// So neither a window alone nor `inactiveSchedulingPolicy = .none` makes a background snapshotter
// prompt when the window is occluded (offscreen, locked display, or behind another window). Two things do:
//   1. A borderless NSWindow that is ordered front. The view must be in a window.
//   2. Convincing WebKit the window is visible: either override `occlusionState` on an NSWindow subclass
//      to report `.visible` (public AppKit API, used here), or call the WebKit private but stable
//      `-[WKWebView _setWindowOcclusionDetectionEnabled:]` with NO (also called here when available).
//      Either alone is enough; together they do not depend on one mechanism staying unchanged.
// `inactiveSchedulingPolicy = .none` is still set for the awake-display case where the app is in the
// background with a visible window (that state could not be reproduced while the session is locked).
// Whether the overrides keep rendering prompt on an awake, unlocked display (including a display that
// sleeps mid-snapshot) is the one condition not verified in this session.
//
// The window is placed far offscreen at (-20000, -20000) and never activated. The page still paints
// through WebKit's normal compositor, which `takeSnapshot(with:)` reads with afterScreenUpdates = true.
// Snapshot size: WKWebView reports devicePixelRatio 2 on the Retina main display even when the window
// is offscreen; `snapshotWidth` is in points and the returned CGImage is snapshotWidth * backingScale
// pixels wide, so snapshotWidth is set to pixelWidth / backingScale to get exactly pixelWidth pixels.

enum SheetSnapshotError: LocalizedError {
    case invalidRequest(String)
    case navigationFailed(String)
    case renderError(String)
    case timedOut(String)
    case invalidBounds(String)
    case snapshotUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidRequest(let message): return message
        case .navigationFailed(let message): return "Could not load the sheet renderer: \(message)"
        case .renderError(let message): return "Sheet failed to render: \(message)"
        case .timedOut(let message): return message
        case .invalidBounds(let message): return message
        case .snapshotUnavailable: return "WebKit did not return a snapshot image."
        }
    }
}

/// Calls a private-but-stable Objective-C boolean setter (for example WKWebView's
/// `_setWindowOcclusionDetectionEnabled:`) without requiring a header declaration.
private func setBoolSPI(_ object: AnyObject, _ selectorName: String, _ value: Bool) -> Bool {
    let selector = NSSelectorFromString(selectorName)
    guard object.responds(to: selector), let implementation = object.method(for: selector) else {
        return false
    }
    typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
    unsafeBitCast(implementation, to: Setter.self)(object, selector, value)
    return true
}

/// An offscreen window whose page is always treated as visible by AppKit and WebKit.
/// The real WindowServer state is still "not visible" when locked or offscreen; this only keeps
/// WebKit from marking the page hidden and stopping animation frames / throttling timers.
private final class SheetSnapshotWindow: NSWindow {
    override var occlusionState: NSWindow.OcclusionState { [.visible] }
}

@MainActor
private final class SheetSnapshotNavigationDelegate: NSObject, WKNavigationDelegate {
    weak var owner: SheetSnapshotter?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        owner?.navigationDidFinish(navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        owner?.navigationDidFail(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        owner?.navigationDidFail(navigation, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        owner?.webContentProcessDidTerminate()
    }
}

@MainActor
final class SheetSnapshotter {
    private enum NavigationOutcome {
        case pending
        case finished
        case failed(Error)
    }

    private var window: SheetSnapshotWindow?
    private var webView: WKWebView?
    private var websiteDataStore: WKWebsiteDataStore?
    private let navigationDelegate = SheetSnapshotNavigationDelegate()
    private var activeNavigation: WKNavigation?
    private var navigationOutcome: NavigationOutcome = .pending

    // Serializes concurrent png() calls; the web view and window are reused.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init() {}

    /// Releases the web view, its window, its private data store and process pool so the snapshotter's
    /// WebContent process can exit. The next png() call would recreate them; cookies set before are
    /// kept only if `setCookie` is called again.
    func discard() async {
        await acquire()
        defer { release() }
        navigationDelegate.owner = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        window?.orderOut(nil)
        window?.contentView = nil
        window?.close()
        webView = nil
        window = nil
        websiteDataStore = nil
        activeNavigation = nil
    }

    /// Adds a cookie, such as the editor session the render origin requires, to the snapshot store.
    func setCookie(_ cookie: HTTPCookie) async {
        let (web, _) = ensureWebView()
        await web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
    }

    /// Renders `url` into a PNG of the visible sheet, exactly `pixelWidth` pixels wide with the
    /// height implied by `aspect` (sheet width / sheet height). With `aspect` nil the sheet's own
    /// layout size decides, and the viewport is resized to it before the snapshot.
    func png(url: URL, pixelWidth: Int, aspect: Double? = nil) async throws -> Data {
        guard pixelWidth > 0 else {
            throw SheetSnapshotError.invalidRequest("pixelWidth must be positive.")
        }
        if let aspect, !(aspect.isFinite && aspect > 0) {
            throw SheetSnapshotError.invalidRequest("aspect must be a positive finite number.")
        }

        await acquire()
        defer { release() }

        let (web, window) = ensureWebView()
        let height = max(1, Int((Double(pixelWidth) / (aspect ?? 2)).rounded()))
        resize(window: window, webView: web, width: pixelWidth, height: height)

        // Load the sheet page and wait for the main navigation to finish. Waiting for a fresh document
        // before polling also prevents reading the previous sheet's status on a reused web view.
        navigationOutcome = .pending
        guard let navigation = web.load(URLRequest(url: url)) else {
            throw SheetSnapshotError.navigationFailed("WebKit rejected the URL.")
        }
        activeNavigation = navigation

        let navigationDeadline = ContinuousClock.now + .seconds(15)
        while true {
            switch navigationOutcome {
            case .finished:
                break
            case .failed(let error):
                throw SheetSnapshotError.navigationFailed(error.localizedDescription)
            case .pending:
                if ContinuousClock.now >= navigationDeadline {
                    web.stopLoading()
                    activeNavigation = nil
                    throw SheetSnapshotError.timedOut("Timed out loading the sheet renderer (15 s).")
                }
                try await Task.sleep(for: .milliseconds(10))
                continue
            }
            break
        }

        // Poll the renderer status with callAsyncJavaScript (independent of page timers).
        let readyDeadline = ContinuousClock.now + .seconds(30)
        var lastScriptError: String?
        while true {
            let script = """
                const status = window.imageflowRenderStatus;
                if (!status) return JSON.stringify({ state: 'pending' });
                if (status.state === 'error') {
                  return JSON.stringify({ state: 'error', message: String(status.message ?? 'unknown render error') });
                }
                const sheet = [...document.querySelectorAll('.if-view-sheet .if-sheet')]
                  .find((node) => !node.closest('[hidden]') && node.getBoundingClientRect().width > 0 && node.getBoundingClientRect().height > 0);
                if (status.state === 'ready' && sheet) return JSON.stringify({ state: 'ready' });
                return JSON.stringify({ state: 'pending' });
                """
            do {
                let raw = try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
                if let text = raw as? String,
                   let data = text.data(using: .utf8),
                   let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let state = object["state"] as? String {
                    if state == "error" {
                        let message = object["message"] as? String ?? "unknown render error"
                        throw SheetSnapshotError.renderError(message)
                    }
                    if state == "ready" {
                        break
                    }
                }
            } catch let error as SheetSnapshotError {
                throw error
            } catch {
                lastScriptError = error.localizedDescription
            }
            if ContinuousClock.now >= readyDeadline {
                let detail = lastScriptError.map { " Last script error: \($0)" } ?? ""
                throw SheetSnapshotError.timedOut("Timed out waiting for the sheet renderer (30 s).\(detail)")
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        if aspect == nil {
            // The template decides the sheet's size; fit the viewport to its unscaled layout box.
            let raw = try? await web.callAsyncJavaScript(
                "const s = [...document.querySelectorAll('.if-view-sheet .if-sheet')].find((n) => !n.closest('[hidden]') && n.offsetWidth > 0 && n.offsetHeight > 0); return s ? s.offsetWidth / s.offsetHeight : 0",
                arguments: [:], in: nil, contentWorld: .page)
            if let measured = (raw as? NSNumber)?.doubleValue, measured.isFinite, measured > 0 {
                let fitted = max(1, Int((Double(pixelWidth) / measured).rounded()))
                if fitted != height {
                    resize(window: window, webView: web, width: pixelWidth, height: fitted)
                    // The renderer refits on resize; wait until the sheet spans the new width.
                    for _ in 0..<100 {
                        let width = try? await web.callAsyncJavaScript(
                            "const s = document.querySelector('.if-view-sheet .if-sheet'); return s ? s.getBoundingClientRect().width : 0",
                            arguments: [:], in: nil, contentWorld: .page)
                        if let width = (width as? NSNumber)?.doubleValue, abs(width - Double(pixelWidth)) <= 1 { break }
                        try await Task.sleep(for: .milliseconds(10))
                    }
                }
            }
        }

        // Wait for fonts, image loading and decoding, then one painted frame (two animation frames,
        // with a timer fallback in case the page is hidden after all). Measure the sheet rectangle.
        let paintScript = """
            const status = window.imageflowRenderStatus;
            if (!status || status.state !== 'ready') return JSON.stringify({ ok: false, reason: 'not-ready' });
            const sheet = [...document.querySelectorAll('.if-view-sheet .if-sheet')]
              .find((node) => !node.closest('[hidden]') && node.getBoundingClientRect().width > 0 && node.getBoundingClientRect().height > 0);
            if (!sheet) return JSON.stringify({ ok: false, reason: 'no-sheet' });
            await document.fonts.ready;
            const images = [...document.images];
            await Promise.all(images.map((image) => image.complete ? Promise.resolve() : new Promise((resolve) => {
              image.addEventListener('load', resolve, { once: true });
              image.addEventListener('error', resolve, { once: true });
            })));
            await Promise.all(images.map((image) => typeof image.decode === 'function'
              ? image.decode().catch(() => {}) : Promise.resolve()));
            await new Promise((resolve) => {
              let settled = false;
              const finish = () => { if (settled) return; settled = true; clearTimeout(timer); resolve(); };
              const timer = setTimeout(finish, 250);
              requestAnimationFrame(() => requestAnimationFrame(finish));
            });
            const rect = sheet.getBoundingClientRect();
            return JSON.stringify({
              ok: true, x: rect.left, y: rect.top, width: rect.width, height: rect.height,
              visibility: document.visibilityState, devicePixelRatio: window.devicePixelRatio || 1,
            });
            """
        var sheetRect = CGRect.zero
        for attempt in 0...3 {
            let prepared: [String: Any]
            do {
                let raw = try await web.callAsyncJavaScript(paintScript, arguments: [:], in: nil, contentWorld: .page)
                guard let text = raw as? String,
                      let data = text.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw SheetSnapshotError.snapshotUnavailable
                }
                prepared = object
            } catch let error as SheetSnapshotError {
                throw error
            } catch {
                throw SheetSnapshotError.snapshotUnavailable
            }
            guard prepared["ok"] as? Bool == true,
                  let x = (prepared["x"] as? NSNumber)?.doubleValue,
                  let y = (prepared["y"] as? NSNumber)?.doubleValue,
                  let width = (prepared["width"] as? NSNumber)?.doubleValue,
                  let sheetHeight = (prepared["height"] as? NSNumber)?.doubleValue else {
                let reason = prepared["reason"] as? String ?? "unknown reason"
                throw SheetSnapshotError.timedOut("The rendered sheet is not visible (\(reason)).")
            }

            let viewBounds = web.bounds
            sheetRect = CGRect(x: x, y: y, width: width, height: sheetHeight)
            // The renderer places the sheet at the viewport origin; clamp against the view bounds.
            sheetRect = sheetRect.intersection(CGRect(origin: .zero, size: viewBounds.size))
            guard !sheetRect.isNull, !sheetRect.isEmpty,
                  sheetRect.width >= 1, sheetRect.height >= 1 else {
                throw SheetSnapshotError.invalidBounds(
                    "The renderer reported invalid sheet bounds: \(x), \(y), \(width) × \(sheetHeight).")
            }

            // A sheet taller (or wider) than the viewport would be clipped by the clamp above and give a
            // preview with the wrong shape; fit the viewport to the sheet and measure again instead.
            let fittedHeight = max(1, Int((Double(pixelWidth) * sheetHeight / width).rounded()))
            if attempt < 3, sheetHeight > viewBounds.height + 0.5 || width > viewBounds.width + 0.5 {
                resize(window: window, webView: web, width: pixelWidth, height: fittedHeight)
                for _ in 0..<100 {
                    let fit = try? await web.callAsyncJavaScript(
                        "const s = [...document.querySelectorAll('.if-view-sheet .if-sheet')].find((n) => !n.closest('[hidden]') && n.getBoundingClientRect().width > 0); return s ? s.getBoundingClientRect().width : 0",
                        arguments: [:], in: nil, contentWorld: .page)
                    if let fit = (fit as? NSNumber)?.doubleValue, abs(fit - Double(pixelWidth)) <= 1 { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                continue
            }
            break
        }
        let backingScale = max(1, window.backingScaleFactor)
        let snapshotConfiguration = WKSnapshotConfiguration()
        snapshotConfiguration.rect = sheetRect
        snapshotConfiguration.snapshotWidth = NSNumber(value: Double(pixelWidth) / Double(backingScale))
        snapshotConfiguration.afterScreenUpdates = true

        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            web.takeSnapshot(with: snapshotConfiguration) { image, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let image = image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: SheetSnapshotError.snapshotUnavailable)
                }
            }
        }

        var proposed = NSRect(origin: .zero, size: image.size)
        guard let snapshot = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
            throw SheetSnapshotError.snapshotUnavailable
        }
        let targetHeight = max(1, Int((Double(pixelWidth) * Double(sheetRect.height) / Double(sheetRect.width)).rounded()))
        let finalImage: CGImage
        if snapshot.width == pixelWidth && snapshot.height == targetHeight {
            finalImage = snapshot
        } else {
            guard let context = CGContext(data: nil, width: pixelWidth, height: targetHeight,
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: snapshot.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw SheetSnapshotError.snapshotUnavailable
            }
            context.interpolationQuality = .high
            context.draw(snapshot, in: CGRect(x: 0, y: 0, width: pixelWidth, height: targetHeight))
            guard let resized = context.makeImage() else {
                throw SheetSnapshotError.snapshotUnavailable
            }
            finalImage = resized
        }

        let representation = NSBitmapImageRep(cgImage: finalImage)
        representation.size = NSSize(width: CGFloat(pixelWidth) / backingScale, height: CGFloat(targetHeight) / backingScale)
        guard let png = representation.representation(using: .png, properties: [:]) else {
            throw SheetSnapshotError.snapshotUnavailable
        }
        return png
    }

    // MARK: - Navigation callbacks

    fileprivate func navigationDidFinish(_ navigation: WKNavigation?) {
        guard navigation === activeNavigation, case .pending = navigationOutcome else { return }
        navigationOutcome = .finished
    }

    fileprivate func navigationDidFail(_ navigation: WKNavigation?, error: Error) {
        guard navigation === activeNavigation, case .pending = navigationOutcome else { return }
        navigationOutcome = .failed(error)
    }

    fileprivate func webContentProcessDidTerminate() {
        if case .pending = navigationOutcome {
            navigationOutcome = .failed(NSError(domain: "SheetSnapshotter", code: 1,
                                                userInfo: [NSLocalizedDescriptionKey: "The web content process terminated."]))
        }
    }

    // MARK: - Web view / window

    private func ensureWebView() -> (WKWebView, SheetSnapshotWindow) {
        if let webView, let window {
            return (webView, window)
        }
        // A private data store gives the snapshotter its own session and process; releasing it in
        // discard() lets the WebContent process exit once the web view is gone.
        let store = WKWebsiteDataStore.nonPersistent()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        websiteDataStore = store
        let pagePreferences = WKWebpagePreferences()
        pagePreferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = pagePreferences
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.suppressesIncrementalRendering = false

        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 2400, height: 1212), configuration: configuration)
        // Keep WebKit from marking the page hidden when the offscreen window is reported occluded.
        _ = setBoolSPI(web, "_setWindowOcclusionDetectionEnabled:", false)
        web.allowsMagnification = false
        web.allowsBackForwardNavigationGestures = false
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = navigationDelegate
        navigationDelegate.owner = self

        let offscreenOrigin = NSPoint(x: -20000, y: -20000)
        let window = SheetSnapshotWindow(contentRect: NSRect(origin: offscreenOrigin,
                                                            size: NSSize(width: 2400, height: 1212)),
                                         styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.isMovable = false
        window.ignoresMouseEvents = true
        window.contentView = web
        window.orderFrontRegardless()

        self.webView = web
        self.window = window
        return (web, window)
    }

    private func resize(window: SheetSnapshotWindow, webView: WKWebView, width: Int, height: Int) {
        let size = NSSize(width: width, height: height)
        let frame = NSRect(x: window.frame.origin.x, y: window.frame.origin.y, width: size.width, height: size.height)
        if window.frame != frame {
            window.setFrame(frame, display: true)
        }
        if webView.frame.size != size || webView.frame.origin != .zero {
            webView.frame = NSRect(origin: .zero, size: size)
        }
        webView.needsLayout = true
        webView.layoutSubtreeIfNeeded()
    }

    // MARK: - Async mutex

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}
