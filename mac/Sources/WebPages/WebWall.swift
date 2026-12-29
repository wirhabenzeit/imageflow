import CryptoKit
import Foundation
import ImageFlowPageChannel
import WebKit

/// What a web view may load over the network: nothing but the sites that the template may reach. WebKit asks the app only for the app's own schemes, and has neither a request filter
/// nor a proxy for one view as the embedded Chromium has; a content rule list is what it has below the pages' own security policies. It covers sockets, beacons and workers as well.
/// WebRTC it does not cover: `WebPages.configuration` takes that away.
@MainActor
enum WebWall {
    private static var made: [String: WKContentRuleList] = [:]

    /// Everything is refused but what the app answers, what a page made itself, and these sites, which get no cookies.
    nonisolated static func source(_ sites: [HiddenPageOrigin]) -> String {
        let own = ["^imageflow-render://render/", "^imageflow-editor://editor/", "^data:", "^blob:", "^about:"]
        let rules: [[String: [String: String]]] = [["trigger": ["url-filter": ".*"], "action": ["type": "block"]]]
            + (own + sites.flatMap(\.contentRules)).map { ["trigger": ["url-filter": $0], "action": ["type": "ignore-previous-rules"]] }
            + [["trigger": ["url-filter": ".*"], "action": ["type": "block-cookies"]]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    static func rules(_ sites: [HiddenPageOrigin]) async throws -> WKContentRuleList {
        guard WebPages.isClosed else { throw HiddenPageFailureText("This version of WebKit cannot keep a template from the network.") }
        let source = source(sites)
        if let known = made[source] { return known }
        let name = "imageflow-" + SHA256.hash(data: Data(source.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: name, encodedContentRuleList: source)
        guard let list else { throw HiddenPageFailureText("WebKit made no rules for the network.") }
        made[source] = list
        return list
    }
}

struct HiddenPageFailureText: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Keeps the wall of one web view at the sites of now. A site that is taken away is closed at once, before the new rules are ready.
@MainActor
final class WebGate {
    private weak var controller: WKUserContentController?
    private let sites: () -> [HiddenPageOrigin]
    private var shown: [HiddenPageOrigin]?, closed: WKContentRuleList?, setting: Task<Void, Never>?
    init(_ controller: WKUserContentController, _ sites: @escaping () -> [HiddenPageOrigin]) { (self.controller, self.sites) = (controller, sites) }

    /// Nothing may be loaded before this returns. Throws when there can be no wall; then there must be no page.
    func close() async throws {
        let closed = try await WebWall.rules([])
        self.closed = closed
        controller?.add(closed)
        shown = []
        await follow()?.value
    }
    /// The sites are others.
    @discardableResult
    func follow() -> Task<Void, Never>? {
        guard let closed, let controller else { return nil }
        let next = sites()
        guard next != shown else { return setting }
        shown = next
        setting?.cancel()
        controller.removeAllContentRuleLists()
        controller.add(closed)
        guard !next.isEmpty else { setting = nil; return nil }
        let task = Task { [weak self] in
            // Without rules of their own the sites stay closed.
            guard let rules = try? await WebWall.rules(next), let self, !Task.isCancelled, self.shown == next, let controller = self.controller else { return }
            controller.removeAllContentRuleLists()
            controller.add(rules)
        }
        setting = task
        return task
    }
}
