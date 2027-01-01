// The decisions about hidden pages that need no browser: what one may load, how long a job on one may take and how
// its result is read. The browser itself is the CEF build's (Editor/CEF/CEFHiddenPages.swift).
import Foundation
import Synchronization

/// An origin a book's template may reach over the network (ADR 0006), as its declaration writes it: the pattern
/// desktop/network-gate.ts reads, and matched as the page's security policy matches it.
public struct HiddenPageOrigin: Equatable, Sendable {
    /// "http" also allows https, as a policy source does.
    public let scheme: String
    public let host: String
    /// `https://*.maps.example` stands for the subdomains of its host, not for the host itself.
    public let subdomains: Bool
    /// Nil for the scheme's own port.
    public let port: Int?

    private static let pattern = try! NSRegularExpression(
        pattern: #"^(https?)://(\*\.)?([a-z0-9-]+(?:\.[a-z0-9-]+)*)(?::(\d{1,5}))?\z"#)

    init?(_ origin: String) {
        let text = origin as NSString
        guard let match = Self.pattern.firstMatch(in: origin, range: NSRange(location: 0, length: text.length))
        else { return nil }
        let part = { (index: Int) -> String? in
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : text.substring(with: range)
        }
        scheme = part(1)!
        subdomains = part(2) != nil
        host = part(3)!
        port = part(4).flatMap { Int($0) }
    }

    /// Whether the origin names this machine or the local network, which Chromium keeps a public page from unless the
    /// page is permitted to (Local Network Access). A public name that resolves there stays kept from it.
    public var isLocal: Bool {
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".")
        let numbers = parts.compactMap { UInt8($0) }
        guard parts.count == 4, numbers.count == 4 else { return false }
        return switch (numbers[0], numbers[1]) {
        case (10, _), (127, _), (169, 254), (192, 168), (172, 16...31): true
        default: false
        }
    }

    private static func defaultPort(_ scheme: String) -> Int { scheme == "http" ? 80 : 443 }

    private var schemes: [String] { scheme == "http" ? ["http", "https"] : ["https"] }

    func allows(_ parts: URLComponents) -> Bool {
        guard let scheme = parts.scheme, schemes.contains(scheme), let asked = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil,
              (parts.port ?? Self.defaultPort(scheme)) == (port ?? Self.defaultPort(scheme)) else { return false }
        return subdomains ? asked.hasSuffix("." + host) && asked.count > host.count + 1 : asked == host
    }

    /// The addresses of the origin as the patterns of a WebKit content rule list, whose expressions know no alternatives. An engine leaves a scheme's own port out of an address.
    public var contentRules: [String] {
        let name = (subdomains ? "([^/:@?#]+\\.)+" : "") + host.replacingOccurrences(of: ".", with: "\\.")
        return schemes.map { "^\($0)://\(name)" + (port.flatMap { [scheme] number in number == Self.defaultPort(scheme) ? nil : ":\(number)" } ?? "") + "/" }
    }

    /// The entries of Chromium's proxy bypass list that let the origin, and nothing else, around the dead proxy.
    var bypass: [String] {
        schemes.map { "\($0)://\(subdomains ? "*." : "")\(host):\(port ?? Self.defaultPort($0))" }
    }
}

/// The sites that the template of one open book may reach now. Every page of the book asks here for each request: its editor, and a hidden page,
/// which reaches those of them that it was made with. Safe on any thread.
public final class ReachableSites: Sendable {
    private struct State {
        var names: Set<String> = [], origins: [HiddenPageOrigin] = []
    }
    private let state = Mutex(State())
    /// Only the main thread sets the sites and follows them.
    @MainActor private var followers: [@MainActor () -> Bool] = []

    public init() {}

    @MainActor public func set(_ sites: [String]) {
        let origins = sites.compactMap(HiddenPageOrigin.init)
        state.withLock { ($0.names, $0.origins) = (Set(sites), origins) }
        followers.removeAll { !$0() }
    }
    /// Calls `change` on the main thread after every `set`, until it answers false.
    @MainActor public func follow(_ change: @escaping @MainActor () -> Bool) { followers.append(change) }
    /// The way out for what no request handler sees: only to what the app serves (`served`: any address of each origin) and to these sites.
    public func proxy(served: [String], route: (HiddenPageOrigin) -> String? = { _ in nil }) -> HiddenPageProxy {
        let known: [HiddenPageOrigin] = state.withLock { $0.origins }
        return HiddenPageProxy(known, served: served.compactMap { URLComponents(string: $0).flatMap(EditorRequestRule.origin) }, route: route)
    }
    public var all: [HiddenPageOrigin] { state.withLock { $0.origins } }
    /// Those of a list that may be reached.
    public func among(_ sites: [String]) -> [String] {
        let known: Set<String> = state.withLock { $0.names }
        return sites.filter { known.contains($0) }
    }
    public func among(_ sites: [HiddenPageOrigin]) -> [HiddenPageOrigin] {
        let known: [HiddenPageOrigin] = state.withLock { $0.origins }
        return sites.filter(known.contains)
    }
    public func allow(_ url: URLComponents) -> Bool {
        let known: [HiddenPageOrigin] = state.withLock { $0.origins }
        return known.contains { $0.allows(url) }
    }
}

/// What the page of the editor and the frames of the template in it may load: what the app serves for them, and the sites that the template may reach. Everything else is
/// refused, whatever a page's own security policy says.
public struct EditorRequestRule: Sendable {
    private let own: Set<String>
    private let sites: ReachableSites

    /// `served`: any address of each origin that the app serves the editor from.
    public init(served: [String], sites: ReachableSites) {
        own = Set(served.compactMap { URLComponents(string: $0).flatMap(Self.origin) })
        self.sites = sites
    }
    public static func origin(_ url: URLComponents) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return nil }
        // A scheme of the app's own (`HiddenPageRule.appSchemes`) has no port.
        let port = url.port ?? (HiddenPageRule.isAppScheme(scheme) ? nil : scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }

    /// `data:`, `blob:` and `about:` hold what a page made itself and reach nothing.
    public func allows(_ url: String) -> Bool {
        if ["data:", "blob:", "about:"].contains(where: url.hasPrefix) { return true }
        guard let parts = URLComponents(string: url) else { return false }
        return Self.origin(parts).map(own.contains) ?? false || sites.allow(parts)
    }
}

/// Where Chromium sends what a page asks for. Everything goes to a proxy that is not there (the discard port), loopback
/// too, except the origins the page may reach. That covers what no request handler sees: a socket, a preconnect,
/// WebRTC over TCP.
public enum HiddenPageProxy: Equatable, Sendable {
    static let nowhere = "127.0.0.1:9"
    /// The allowed origins are reached directly.
    case fixed(bypass: String)
    /// The system sends one of them through a proxy of its own: a script, as Electron's (desktop/network-gate.ts).
    case script(String)

    /// `route` is how the system reaches an origin: "PROXY host:port" or "SOCKS5 host:port", or nil for directly. `served`: what the app itself serves, reached directly.
    public init(_ origins: [HiddenPageOrigin], served: [String] = [], route: (HiddenPageOrigin) -> String? = { _ in nil }) {
        let routes = origins.map(route)
        guard routes.contains(where: { $0 != nil }) else {
            self = .fixed(bypass: (["<-loopback>"] + served + origins.flatMap(\.bypass)).joined(separator: ";"))
            return
        }
        // Hosts and routes hold nothing that needs escaping (the origin pattern; `route` is checked).
        let table = zip(origins, routes).map { origin, route in
            let via = route.flatMap { $0.range(of: #"^[A-Za-z0-9 .:\[\]_-]+\z"#, options: .regularExpression) != nil ? $0 : nil }
            return "[\"\(origin.host)\",\(origin.subdomains),\"\(via ?? "DIRECT")\"]"
        }
        self = .script("""
        function FindProxyForURL(url, host) {
          host = String(host).toLowerCase();
          var served = [\(served.map { "\"\($0)/\"" }.joined(separator: ","))];
          for (var j = 0; j < served.length; j++) if (String(url).indexOf(served[j]) === 0) return "DIRECT";
          var routes = [\(table.joined(separator: ","))];
          for (var i = 0; i < routes.length; i++) {
            var name = routes[i][0];
            if (routes[i][1] ? host.length > name.length + 1 && host.slice(-name.length - 1) === "." + name : host === name) return routes[i][2];
          }
          return "PROXY \(Self.nowhere)";
        }
        """)
    }

    /// The value of Chromium's `proxy` preference.
    public var preference: [String: String] {
        switch self {
        case .fixed(let bypass): ["mode": "fixed_servers", "server": Self.nowhere, "bypass_list": bypass]
        case .script(let script):
            ["mode": "pac_script",
             "pac_url": "data:application/x-ns-proxy-autoconfig;base64," + Data(script.utf8).base64EncodedString()]
        }
    }
}

/// What a hidden page may do: load its own document once, ask for what lies on that document's origin, and reach the
/// network origins it was given. Everything else is refused, whatever the page's own security policy says.
public final class HiddenPageRule: Sendable {
    /// The most requests of its own origin a page may make when its opener names no number. The app answers each,
    /// so a page that asks without end must run out.
    static let maxRequests = 5000

    public static func requestLimit(_ asked: Int?) -> Int { min(max(asked ?? maxRequests, 0), 200_000) }

    public enum Access: Equatable, Sendable {
        case refused
        /// Answered by the app: what the page itself made, or what the app serves for it.
        case own
        /// Loaded by Chromium from an allowed origin, without cookies.
        case network
    }

    public let url: String
    public let origins: [HiddenPageOrigin]
    /// What the book may reach now, which can be less than when the page was made. Nil for a page of no open book.
    private let sites: ReachableSites?
    /// `https`, or that of the app's own schemes which the page is at.
    private let scheme: String
    private let host: String
    private let appSchemes: Set<String>
    /// Whether the page may `PUT` pictures into the book's picture cache: a preview's page, as the editor's frames do
    /// (desktop/preview-picture-cache.ts). No other page sends anything.
    private let storesPictures: Bool
    /// The document the app sends the page to, and whether it has gone there.
    @MainActor private var destination: String
    @MainActor private var navigated = false

    /// The app's own schemes, which its pages have where the browser gives it no `https` to answer: WebKit's, on an iPad (`PageOrigins` in BookPages).
    #if os(macOS)
    public static let appSchemes: Set<String> = []
    #else
    public static let appSchemes: Set<String> = ["imageflow-render", "imageflow-editor"]
    #endif
    /// Whether a scheme can be one of the app's own at all: no other is taken for one, whoever names it.
    static func isAppScheme(_ scheme: String) -> Bool { scheme.range(of: #"^imageflow(-[a-z0-9]+)*\z"#, options: .regularExpression) != nil }

    /// Nil for a URL no hidden page is made for: anything but `https`, or one of `appSchemes`, on a plain host name. A
    /// network entry that is no origin allows nothing.
    public init?(url: String, network: [String] = [], sites: ReachableSites? = nil, storesPictures: Bool = false, appSchemes: Set<String> = HiddenPageRule.appSchemes) {
        guard let (scheme, host) = Self.pageOrigin(url, appSchemes) else { return nil }
        self.url = url
        self.scheme = scheme
        self.host = host
        self.appSchemes = appSchemes
        self.sites = sites
        self.storesPictures = storesPictures
        destination = url
        origins = network.compactMap(HiddenPageOrigin.init)
    }

    /// The origins that the page may still reach, for its proxy.
    public var reachable: [HiddenPageOrigin] { sites?.among(origins) ?? origins }

    private static func pageOrigin(_ url: String, _ appSchemes: Set<String>) -> (scheme: String, host: String)? {
        guard let parts = URLComponents(string: url), let scheme = parts.scheme,
              scheme == "https" || appSchemes.contains(scheme) && isAppScheme(scheme), let host = parts.host, !host.isEmpty,
              parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        return (scheme, host)
    }

    /// Safe on any thread. `data:` and `blob:` hold what the page made itself and reach nothing. The page's own origin
    /// is only read, but for a stored picture, and is never the network's, whatever the list says.
    public func access(_ url: String, method: String) -> Access {
        if url.hasPrefix("data:") || url.hasPrefix("blob:") { return .own }
        guard let parts = URLComponents(string: url) else { return .refused }
        if parts.host?.lowercased() == host {
            guard parts.scheme == scheme, parts.port == nil, parts.user == nil, parts.password == nil else { return .refused }
            return method == "GET" || (method == "PUT" && storesPictures && Self.isPicture(parts.percentEncodedPath))
                ? .own : .refused
        }
        return origins.contains { $0.allows(parts) } && sites?.allow(parts) != false ? .network : .refused
    }

    /// An entry of a render's picture cache.
    private static func isPicture(_ path: String) -> Bool {
        path.range(of: #"^/render/[a-f0-9-]{36}/(picture|place)/[a-f0-9]{64}\z"#, options: .regularExpression) != nil
    }

    /// A page to be printed may print, so what it is answered with is sandboxed against `window.print()`, which would
    /// open a dialog over the app (and `alert` and the like). Scripts and the page's own origin stay as they were.
    /// Added as a second policy beside the response's own, which both then hold.
    public static func unableToPrintItself(_ headers: [String: String]) -> [String: String] {
        let sandbox = "sandbox allow-scripts allow-same-origin"
        var headers = headers
        let name = headers.keys.first { $0.lowercased() == "content-security-policy" } ?? "content-security-policy"
        headers[name] = headers[name].map { $0 + ", " + sandbox } ?? sandbox
        return headers
    }

    /// Lets the app send the page to another document of its own origin. False for any other address.
    @MainActor public func expect(_ url: String) -> Bool {
        guard let origin = Self.pageOrigin(url, appSchemes), origin == (scheme, host) else { return false }
        destination = url
        navigated = false
        return true
    }

    /// The document the app sent the page to, once: it cannot go anywhere else, nor load itself again, and has no
    /// frames.
    @MainActor public func mayNavigate(_ url: String, isMainFrame: Bool) -> Bool {
        guard isMainFrame, !navigated, url == destination else { return false }
        navigated = true
        return true
    }
}

/// Where a page may be printed to: a new PDF file directly inside the folder of the export
/// (`HiddenPageHost.printFolder`). The path comes with a job, and nothing else on disk is to be written or overwritten by one.
public enum HiddenPagePrintPath {
    public static func allows(_ path: String, in folder: String?) -> Bool {
        guard let folder, folder.hasPrefix("/"), path.hasPrefix("/"),
              path.range(of: #"/[A-Za-z0-9_-][A-Za-z0-9._-]*\.pdf\z"#, options: .regularExpression) != nil,
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              let parent = resolved((path as NSString).deletingLastPathComponent), parent == resolved(folder)
        else { return false }
        // Nothing there yet, not even a link.
        var found = stat()
        return lstat(path, &found) != 0 && errno == ENOENT
    }

    private static func resolved(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}

/// A value that arrives exactly once: from whoever settles it first, which may be a deadline or a cancelled wait.
/// What settles it later is ignored.
@MainActor
public final class HiddenPageJob<Value: Sendable> {
    private var result: Value?
    private var waiting: [CheckedContinuation<Value, Never>] = []

    public init() {}

    public func settle(_ value: Value) {
        guard result == nil else { return }
        result = value
        let continuations = waiting
        waiting = []
        for continuation in continuations { continuation.resume(returning: value) }
    }

    /// The value, once there is one. Without one after `timeout` the job settles as `expired`, and if the task that
    /// waits is cancelled, as `cancelled`.
    public func value(within timeout: Duration? = nil, expired: Value? = nil, cancelled: Value) async -> Value {
        let deadline = timeout.map { timeout in
            Task { [weak self] in
                do { try await Task.sleep(for: timeout) } catch { return }
                self?.settle(expired ?? cancelled)
            }
        }
        defer { deadline?.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let result { continuation.resume(returning: result) }
                else if Task.isCancelled { settle(cancelled); continuation.resume(returning: cancelled) }
                else { waiting.append(continuation) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.settle(cancelled) }
        }
    }
}

/// The deadline and the size a job asked for, within what the app gives any job.
public struct HiddenPageLimits: Equatable, Sendable {
    public let timeout: Duration
    /// In UTF-16 code units, as JavaScript counts a string.
    public let maxLength: Int

    public init(timeoutMs: Int, maxLength: Int) {
        timeout = .milliseconds(min(max(timeoutMs, 1), 600_000))
        self.maxLength = min(max(maxLength, 0), 64 * 1024 * 1024)
    }
}

extension HiddenPageReply {
    public static let timedOut = HiddenPageReply(failure: "timeout", message: "The page did not finish in time.")
    public static let closed = HiddenPageReply(failure: "closed", message: "The page is closed.")
    public static let tooLarge = HiddenPageReply(failure: "too-large", message: "The page's result is too large.")
    public static func failed(_ message: String) -> HiddenPageReply { HiddenPageReply(failure: "failed", message: message) }
}

/// A job's script and its result, as DevTools' Runtime.evaluate carries them.
public enum HiddenPageEvaluation {
    /// The script, wrapped so that the page itself answers a value over the limit with its length alone, and an
    /// error with the start of its text alone: DevTools would send what the page throws at any size, and the app
    /// would hold it all before it could refuse it. The page could get round this, so `maxBytes` is what the app
    /// holds it to.
    public static func wrap(_ script: String, maxLength: Int) -> String {
        "(async () => { try { const value = await (\(script)\n); return typeof value !== 'string' ? null"
            + " : value.length <= \(maxLength) ? value : value.length; }"
            + " catch (error) { try { const said = String(error), at = String((error && error.stack) || '');"
            // Only Chromium's stack begins with the message.
            + " return { error: (at.includes(said) ? at : said + '\\n' + at).slice(0, \(maxError)) }; }"
            + " catch { return { error: 'The script failed.' }; } } })()"
    }

    /// How much of a thrown error's text is kept.
    static let maxError = 2000

    /// The most bytes the result of a value within the limit takes: a code unit is at most six in JSON (`\u0000`).
    public static func maxBytes(maxLength: Int) -> Int { maxLength * 6 + 4096 }

    private struct Result: Decodable {
        struct Value: Decodable { var value: String? }
        var result: Value
    }

    /// What the wrapper answers for a script that threw.
    private struct Thrown: Decodable {
        struct Value: Decodable {
            struct Caught: Decodable { var error: String }
            var value: Caught
        }
        var result: Value
    }

    /// The parts of a result that say what it is, whatever its value holds.
    private struct Outcome: Decodable {
        struct Value: Decodable { var type: String }
        struct Exception: Decodable {
            struct Thrown: Decodable { var description: String? }
            var text: String?
            var exception: Thrown?
        }
        var result: Value?
        var exceptionDetails: Exception?
    }

    /// Reads a result that fits in `maxBytes`. Not for the main thread: it can be large.
    public static func reply(_ json: Data, maxLength: Int) -> HiddenPageReply {
        let decoder = JSONDecoder()
        guard let outcome = try? decoder.decode(Outcome.self, from: json) else { return .failed("The page's result cannot be read.") }
        // First: a thrown error comes with a value too, an empty object.
        if let exception = outcome.exceptionDetails {
            return .failed(String((exception.exception?.description ?? exception.text ?? "The script failed.").prefix(maxError)))
        }
        if outcome.result?.type == "object", let thrown = (try? decoder.decode(Thrown.self, from: json))?.result.value.error {
            return .failed(String(thrown.prefix(maxError)))
        }
        // A number is the length of a value the page found too long.
        if outcome.result?.type == "number" { return .tooLarge }
        guard outcome.result?.type == "string", let value = (try? decoder.decode(Result.self, from: json))?.result.value
        else { return .failed("The page gave no text.") }
        return value.utf16.count <= maxLength ? HiddenPageReply(value: value) : .tooLarge
    }
}
