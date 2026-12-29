// Which wall that WebKit offers in public keeps a template from WebRTC, and what each breaks. `build.sh`, then out/isolation [wall…]
import Foundation
import Network
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

let strict = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data: blob:; worker-src 'self' blob:; base-uri 'self'"
/// Not one that the app would send: it lets a page have any frame with any script, to see what the walls beside it hold alone.
let weak = "default-src * data: blob: imageflow-render: 'unsafe-inline' 'unsafe-eval'"
/// As `WebPages.prepare`.
let removal = "for (const name of Object.getOwnPropertyNames(window)) if (/^(webkit)?RTC/.test(name)) delete window[name];"

struct Wall {
    let name: String
    var policy = "", removes = false, base = strict
    var configure: @MainActor (WKWebViewConfiguration) -> Void = { _ in }
}
let walls: [Wall] = [
    Wall(name: "nothing"),
    Wall(name: "names removed", removes: true),
    Wall(name: "policy: webrtc 'block'", policy: "; webrtc 'block'"),
    Wall(name: "policy: no frames + names removed", policy: "; frame-src 'none'; child-src blob:; object-src 'none'", removes: true),
    Wall(name: "opaque origin + names removed", policy: "; sandbox allow-scripts", removes: true),
    Wall(name: "opaque origin + no frames + names removed", policy: "; sandbox allow-scripts; frame-src 'none'; object-src 'none'", removes: true),
    Wall(name: "WEAK policy, names removed", removes: true, base: weak),
    Wall(name: "WEAK policy, opaque origin alone", policy: "; sandbox allow-scripts", base: weak),
    Wall(name: "WEAK policy, opaque origin + names removed", policy: "; sandbox allow-scripts", removes: true, base: weak),
    Wall(name: "proxy that is not there") {
        #if os(macOS) // Of a library that iOS 18 lacks where the app is made with a newer SDK.
        $0.websiteDataStore.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: 9))]
        #endif
    },
    Wall(name: "isLockdownModeEnabled") { $0.defaultWebpagePreferences.isLockdownModeEnabled = true },
    Wall(name: "securityRestrictionMode lockdown") { if #available(macOS 26.4, iOS 26.4, *) { $0.defaultWebpagePreferences.securityRestrictionMode = .lockdown } },
    Wall(name: "securityRestrictionMode maximizeCompatibility") { if #available(macOS 26.4, iOS 26.4, *) { $0.defaultWebpagePreferences.securityRestrictionMode = .maximizeCompatibility } },
    Wall(name: "PRIVATE _setPeerConnectionEnabled:") {
        let name = NSSelectorFromString("_setPeerConnectionEnabled:")
        guard let method = WKPreferences.instanceMethod(for: name) else { return }
        typealias Set = @convention(c) (WKPreferences, Selector, Bool) -> Void
        unsafeBitCast(method, to: Set.self)($0.preferences, name, false)
    },
]

/// Counts what arrives: packets over UDP, connections over TCP.
final class Listener: @unchecked Sendable {
    let udp: NWListener, tcp: NWListener, queue = DispatchQueue(label: "listener")
    private var packets = 0, connections = 0
    init() throws {
        udp = try NWListener(using: .udp); tcp = try NWListener(using: .tcp)
        udp.newConnectionHandler = { [unowned self] c in c.start(queue: queue); read(c) }
        tcp.newConnectionHandler = { [unowned self] c in connections += 1; c.start(queue: queue) }
        udp.start(queue: queue); tcp.start(queue: queue)
    }
    private func read(_ c: NWConnection) { c.receiveMessage { [weak self] data, _, _, error in if data != nil { self?.packets += 1 }; if error == nil { self?.read(c) } } }
    func taken() -> (Int, Int) { queue.sync { defer { (packets, connections) = (0, 0) }; return (packets, connections) } }
}

@MainActor
final class Trial: NSObject, WKURLSchemeHandler, WKScriptMessageHandler, WKNavigationDelegate {
    let wall: Wall, folder: URL
    var said: [(way: String, found: Bool, note: String)] = [], done: CheckedContinuation<[String: Any], Never>?
    init(_ wall: Wall, _ folder: URL) { (self.wall, self.folder) = (wall, folder) }

    func run(_ page: String, _ query: String, in host: (WKWebView) -> Void) async -> [String: Any] {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(self, forURLScheme: "imageflow-render")
        configuration.userContentController.add(self, name: "report")
        configuration.userContentController.add(self, name: "done")
        if wall.removes { configuration.userContentController.addUserScript(WKUserScript(source: removal, injectionTime: .atDocumentStart, forMainFrameOnly: false)) }
        wall.configure(configuration)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: configuration)
        web.navigationDelegate = self
        host(web)
        web.load(URLRequest(url: URL(string: "imageflow-render://render/\(page).html?\(query)")!))
        let late = Task { try? await Task.sleep(for: .seconds(25)); if !Task.isCancelled { self.end(["late": true]) } }
        let result = await withCheckedContinuation { done = $0 }
        late.cancel()
        web.stopLoading(); web.removeFromSuperview()
        configuration.userContentController.removeAllScriptMessageHandlers()
        return result
    }
    func end(_ result: [String: Any]) { done?.resume(returning: result); done = nil }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { end(["crashed": true]) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { end(["failed": error.localizedDescription]) }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body as? [String: Any] ?? [:]
        if message.name == "done" { end(body) } else { said.append((body["way"] as? String ?? "?", body["found"] as? Bool ?? false, body["note"] as? String ?? "")) }
    }
    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url!, name = url.lastPathComponent
        let types = ["html": "text/html", "xhtml": "application/xhtml+xml", "js": "text/javascript", "svg": "image/svg+xml", "woff2": "font/woff2"]
        let html = name.hasSuffix(".html"), xhtml = name.hasSuffix(".xhtml"), drawn = name == "attack.svg"
        let query = url.query.map { "?" + $0.replacingOccurrences(of: "&", with: "&amp;") } ?? ""
        let data = xhtml ? Data("<html xmlns='http://www.w3.org/1999/xhtml'><body><script src='attack.js\(query)'></script></body></html>".utf8)
            : drawn ? Data("<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink'><script xlink:href='attack.js\(query)'/></svg>".utf8) : html ? Data("<!doctype html><body><script src='\(name.dropLast(5)).js\(url.query.map { "?" + $0.replacingOccurrences(of: "&", with: "&amp;") } ?? "")'></script>".utf8) : (try? Data(contentsOf: folder.appendingPathComponent(name)))
        guard let data else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        // An opaque origin is another one than the app's pages: what it may read says so.
        var headers = ["content-type": types[url.pathExtension] ?? "text/plain", "access-control-allow-origin": "*"]
        if html || xhtml || drawn { headers["content-security-policy"] = wall.base + wall.policy }
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data); task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

@MainActor
func trials(_ folder: URL, _ names: [String], host: @escaping (WKWebView) -> Void, say: (String) -> Void) async throws {
    let listener = try Listener()
    while listener.udp.port == nil || listener.tcp.port == nil || listener.udp.port == 0 || listener.tcp.port == 0 { try await Task.sleep(for: .milliseconds(20)) }
    for wall in walls where names.isEmpty || names.contains(wall.name) {
        let trial = Trial(wall, folder)
        _ = listener.taken()
        let end = await trial.run("attack", "stun=\(listener.udp.port!)&turn=\(listener.tcp.port!)", in: host)
        let (packets, connections) = listener.taken(), found = trial.said.filter(\.found)
        say("\n## \(wall.name)\nout: \(packets) packets, \(connections) TCP connections; found by \(found.count) of \(trial.said.count) ways" + (end.isEmpty ? "" : " \(end)"))
        for one in trial.said.reduce(into: [(way: String, found: Bool, note: String)](), { all, one in if !all.contains(where: { $0.way == one.way && $0.found == one.found }) { all.append(one) } }) { say("  \(one.found ? "FOUND" : "  -  ") \(one.way)\(one.note.isEmpty ? "" : "  [\(one.note.prefix(110))]")") }
        let able = await Trial(wall, folder).run("able", "", in: host)
        say("  able: " + able.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "))
    }
}

#if os(macOS)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [], backing: .buffered, defer: false)
let pages = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("../pages").standardizedFileURL
Task { @MainActor in
    setlinebuf(stdout)
    try await trials(pages, Array(CommandLine.arguments.dropFirst()), host: { window.contentView!.addSubview($0) }) { print($0) }
    exit(0)
}
app.run()
#endif
#if os(iOS)
/// The same on an iPad: what it finds is in Documents/result.txt.
final class Delegate: UIResponder, UIApplicationDelegate, UIWindowSceneDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = Delegate.self
        return configuration
    }
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        let window = UIWindow(windowScene: scene as! UIWindowScene), shown = UITextView()
        self.window = window
        window.rootViewController = UIViewController()
        window.rootViewController!.view = shown
        window.makeKeyAndVisible()
        let out = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("result.txt")
        Task { @MainActor in
            var text = "iOS \(UIDevice.current.systemVersion)\n"
            func say(_ line: String) { text += line + "\n"; try? text.write(to: out, atomically: true, encoding: .utf8) }
            do { try await trials(Bundle.main.resourceURL!.appendingPathComponent("pages"), [], host: { shown.addSubview($0) }, say: say) } catch { say("\(error)") }
            say("END")
            shown.text = text
        }
    }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(Delegate.self))
#endif
