import CoreGraphics
import Foundation
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageIO
import UniformTypeIdentifiers
import WebKit
#if os(macOS)
import AppKit
public typealias WebPlatformView = NSView
#else
import UIKit
public typealias WebPlatformView = UIView
#endif

/// Answers a request of a page; nil or an error refuses it. Off the main thread.
typealias WebAnswer = @Sendable (_ url: String, _ upload: HiddenPageUpload?) async throws -> HiddenPageResponse?

/// Answers `imageflow-render:` and `imageflow-editor:` for one web view. WebKit raises an exception for a word about a request that it has given up, so every word is said on the
/// main thread, after a look whether it still waits.
@MainActor
final class WebSchemes: NSObject, WKURLSchemeHandler {
    /// `PageOrigins.app` of BookPages.
    nonisolated static let names: Set<String> = ["imageflow-render", "imageflow-editor"]
    private let answer: WebAnswer, mayAsk: () -> Bool
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(mayAsk: @escaping () -> Bool = { true }, _ answer: @escaping WebAnswer) { (self.answer, self.mayAsk) = (answer, mayAsk) }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let request = task.request, id = ObjectIdentifier(task), method = request.httpMethod ?? "GET"
        guard let url = request.url, ["GET", "PUT", "OPTIONS"].contains(method), mayAsk() else { return task.didFailWithError(URLError(.noPermissionsToReadFile)) }
        let isOfTemplate = url.scheme == "imageflow-render"
        // Whether it may put a picture, a page of no origin asks first.
        guard method != "OPTIONS" else {
            guard isOfTemplate, let answer = HTTPURLResponse(url: url, statusCode: 204, httpVersion: "HTTP/1.1", headerFields: WebPages.shared.merging(["access-control-allow-methods": "GET, PUT", "access-control-allow-headers": "content-type"]) { $1 })
            else { return task.didFailWithError(URLError(.noPermissionsToReadFile)) }
            task.didReceive(answer)
            return task.didFinish()
        }
        let upload = method == "PUT" ? HiddenPageUpload(data: Self.body(of: request), type: request.value(forHTTPHeaderField: "content-type") ?? "") : nil
        running[id] = Task { [answer] in
            let made = await Task.detached(priority: .userInitiated) { () -> (HTTPURLResponse, Data)? in
                guard let given = try? await answer(url.absoluteString, upload) else { return nil }
                var data: Data
                switch given.body {
                case .data(let bytes): data = bytes
                case .file(let path):
                    guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
                    data = bytes
                }
                if isOfTemplate, given.headers.contains(where: { $0.key.lowercased() == "content-type" && $0.value.hasPrefix("text/css") }) { data = WebPages.evenlyWrapped(data) }
                var headers = isOfTemplate ? WebPages.apart(given.headers) : given.headers
                headers["content-length"] = String(data.count)
                return HTTPURLResponse(url: url, statusCode: given.status, httpVersion: "HTTP/1.1", headerFields: headers).map { ($0, data) }
            }.value
            guard running.removeValue(forKey: id) != nil else { return }
            guard let made else { return task.didFailWithError(URLError(.resourceUnavailable)) }
            task.didReceive(made.0)
            task.didReceive(made.1)
            task.didFinish()
        }
    }
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { running.removeValue(forKey: ObjectIdentifier(task))?.cancel() }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 64 << 10)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return data
    }
}

/// What the live page and the hidden pages have in common.
@MainActor
enum WebPages {
    /// Lets a page that has no origin read what it is answered.
    nonisolated static let shared = ["access-control-allow-origin": "*"]
    /// A page of a template has an origin that no other page shares, not even a frame that it makes itself.
    ///
    /// This keeps WebRTC from it, which reaches any server over UDP and which neither a security policy nor a rule list governs. `prepare` takes its names out of each window, but in a frame
    /// that has just been made no script has run yet: a page that could reach into that window would find them there. Neither is enough alone (spikes/webkit-isolation).
    nonisolated static func apart(_ headers: [String: String]) -> [String: String] {
        var headers = headers.merging(shared) { $1 }
        guard headers.first(where: { $0.key.lowercased() == "content-type" })?.value.hasPrefix("text/html") == true else { return headers }
        let name = headers.keys.first { $0.lowercased() == "content-security-policy" } ?? "content-security-policy"
        headers[name] = headers[name].map { $0 + ", sandbox allow-scripts" } ?? "sandbox allow-scripts"
        return headers
    }

    /// A template's styles without `text-wrap: pretty`, which WebKit takes for a narrower column, and for another one at each zoom of the page: 320 points of text had 35 lines at 1, 39 at
    /// 0.6 and 96 at 0.2, where every other way to wrap has 32 at each. So the text of a sheet broke at other words once the sheet was opened. Chromium only looks after the last lines.
    nonisolated static func evenlyWrapped(_ styles: Data) -> Data {
        guard styles.range(of: Data("pretty".utf8)) != nil, let text = String(data: styles, encoding: .utf8) else { return styles }
        return Data(text.replacingOccurrences(of: #"(\btext-wrap(?:-style)?\s*:[^;{}]*?)\bpretty\b"#, with: "$1auto", options: [.regularExpression, .caseInsensitive]).utf8)
    }

    /// Runs before any script of a page, in each of its frames.
    /// - The names of WebRTC go (`apart`).
    /// - A page starts no drag of the system: the app's own begin where the page says so (`PageEventCarrying`), and the embedded Chromium starts none either.
    private static let prepare = """
        for (const name of Object.getOwnPropertyNames(window)) if (/^(webkit)?RTC/.test(name)) delete window[name];
        addEventListener('dragstart', (event) => event.preventDefault(), true);
        """
    static func configuration(_ schemes: WebSchemes) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        for name in WebSchemes.names { configuration.setURLSchemeHandler(schemes, forURLScheme: name) }
        // Behind other windows and under a locked screen a page goes on drawing previews, and an edit goes on being saved.
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(WKUserScript(source: prepare, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        #if os(iOS)
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        #endif
        return configuration
    }

    /// The value of an expression, or of the promise it is: a text as it is, anything else as JSON, nil for `undefined`.
    static func value(of expression: String, in web: WKWebView) async throws -> String? {
        do {
            return try await web.callAsyncJavaScript("const value = await (\(expression)\n); return typeof value === 'string' ? value : value === undefined ? null : JSON.stringify(value);",
                                                     arguments: [:], in: nil, contentWorld: .page) as? String
        } catch { throw HiddenPageFailureText(words(error)) }
    }
    static func words(_ error: Error) -> String { (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription }

    /// A PNG in sRGB, or a JPEG, of a part of what the view shows, `width` pixels wide.
    static func picture(of web: WKWebView, _ rect: CGRect, width: Int, jpegQuality: Int = 0) async throws -> Data {
        #if os(macOS)
        let scale = web.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        #else
        let scale = web.traitCollection.displayScale
        #endif
        let asked = WKSnapshotConfiguration()
        asked.rect = rect
        asked.snapshotWidth = NSNumber(value: Double(width) / scale)
        let image = try await web.takeSnapshot(configuration: asked)
        #if os(macOS)
        let drawn = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let drawn = image.cgImage
        #endif
        guard let drawn else { throw HiddenPageFailureText("The page gave no image.") }
        nonisolated(unsafe) let picture = drawn
        // Not on the main thread: it is large.
        return try await Task.detached(priority: .userInitiated) { try encoded(picture, width: width, jpegQuality: jpegQuality) }.value
    }
    /// WebKit answers in the display's own colours, with more bits than a PNG of the app has.
    nonisolated static func encoded(_ image: CGImage, width: Int, jpegQuality: Int) throws -> Data {
        let height = Int((Double(width) * Double(image.height) / Double(image.width)).rounded())
        guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw HiddenPageFailureText("The page gave no image.") }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = image.width == width ? .none : .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData(), isJPEG = (1...100).contains(jpegQuality)
        guard let made = context.makeImage(), let out = CGImageDestinationCreateWithData(data, (isJPEG ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil)
        else { throw HiddenPageFailureText("The page gave no image.") }
        CGImageDestinationAddImage(out, made, isJPEG ? [kCGImageDestinationLossyCompressionQuality: Double(jpegQuality) / 100] as CFDictionary : nil)
        guard CGImageDestinationFinalize(out) else { throw HiddenPageFailureText("The page's image could not be kept.") }
        return data as Data
    }
}
