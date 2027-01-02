import CoreGraphics
import Foundation
import ImageFlowLiveEditor
import ImageFlowOpenBook
@testable import ImageFlowPageChannel
import ImageFlowUI
import XCTest

/// A page that is only its messages, and the window around it, which notes what it hears.
@MainActor
final class FakePage: PageTransport, LivePageHost, EditorPageView {
    private(set) var page: LivePage!
    let drafts: BookDrafts
    private var name = "p1", seq = 0, connection = 0
    /// What the page was asked and has not answered, in the order in which it came.
    private(set) var asked: [(id: Int, kind: String, body: [String: Any])] = []
    /// Answers a kind at once, before the app's call returns.
    var replies: [String: ([String: Any]) -> [String: Any]?] = [:]
    /// In order, all that happened: what the page was asked, what was composed, pictured and told.
    private(set) var log: [String] = []
    private(set) var news: [LivePage.News] = []
    private(set) var failures: [PageErrorCode] = []
    private(set) var ends: [LivePage.Edits] = []
    var pictures: (CGRect) async throws -> Data = { _ in Data("png".utf8) }

    init(drafts: BookDrafts = BookDrafts(folder: nil), connects: Bool = true) {
        self.drafts = drafts
        page = LivePage(channel: PageChannel(log: { _ in }), drafts: drafts, host: self)
        page.view = self
        page.channel.attach(self)
        if connects { page.channel.pageMayHaveChanged() }
    }

    // MARK: The page

    func introduce(nonce: String, then: @escaping @MainActor (String?) -> Void) {
        seq = 0
        receive("{\"type\":\"hello\",\"page\":\"\(name)\",\"nonce\":\"\(nonce)\",\"version\":\(PageProtocol.version)}\nnull")
        then(name)
    }
    func post(_ text: String, to sender: Int, then: @escaping @MainActor (String?) -> Void) {
        let parts = text.split(separator: "\n", maxSplits: 1).map { Data($0.utf8) }
        let header = (try? JSONSerialization.jsonObject(with: parts[0])) as? [String: Any] ?? [:]
        let body = (try? JSONSerialization.jsonObject(with: parts[1], options: .fragmentsAllowed)) as? [String: Any] ?? [:]
        if header["type"] as? String == "welcome" { connection = header["connection"] as? Int ?? 0 }
        if header["type"] as? String == "request", let id = header["id"] as? Int, let kind = header["kind"] as? String {
            log.append(kind)
            if let reply = replies[kind]?(body) { say("\"type\":\"reply\",\"id\":\(id)", reply) } else { asked.append((id, kind, body)) }
        }
        then(nil)
    }
    private func receive(_ text: String) { page.channel.received(Data(text.utf8), length: text.utf16.count, from: 7) }
    private func say(_ header: String, _ body: [String: Any]) {
        seq += 1
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        receive("{\"page\":\"\(name)\",\"connection\":\(connection),\"seq\":\(seq),\(header)}\n\(json)")
    }
    func event(_ kind: String, _ body: [String: Any]) { say("\"type\":\"event\",\"kind\":\"\(kind)\"", body) }
    private var bars = 0
    /// The text field that is open, or none.
    func text(_ text: String?, session: String = "s1", field: String = "title", before: String = "Old") {
        bars += 1
        event("editBar", text.map { ["kind": "text", "version": bars, "takesText": true, "draft": ["field": field, "session": session, "text": $0, "before": before]] } ?? ["kind": "none", "version": bars])
    }
    func reply(_ kind: String, _ body: [String: Any] = [:]) {
        guard let at = asked.firstIndex(where: { $0.kind == kind }) else { return XCTFail("The page was not asked for \(kind).") }
        say("\"type\":\"reply\",\"id\":\(asked.remove(at: at).id)", body)
    }
    func replyAgain(_ id: Int, _ body: [String: Any] = [:]) { say("\"type\":\"reply\",\"id\":\(id)", body) }
    func refuse(_ kind: String, _ message: String) {
        guard let at = asked.firstIndex(where: { $0.kind == kind }) else { return XCTFail("The page was not asked for \(kind).") }
        say("\"type\":\"error\",\"id\":\(asked.remove(at: at).id)", ["code": "failed", "message": message])
    }
    func count(_ kind: String) -> Int { log.filter { $0 == kind }.count }
    /// Another document takes its place, as after a reload.
    func reload() {
        name += "'"
        asked = []
        page.channel.pageMayHaveChanged()
    }

    // MARK: The window

    func page(_ page: LivePage, hasTold news: LivePage.News) { self.news.append(news) }
    func page(_ page: LivePage, couldNotFinish failure: PageFailure) { failures.append(failure.code) }
    func page(_ page: LivePage, hasEndedWith edits: LivePage.Edits) { ends.append(edits) }
    func page(_ page: LivePage, asksFor menu: AppAsksContextMenu) { log.append("menu of \(menu.box?.id ?? "the sheet")") }
    func page(_ page: LivePage, pressed key: AppAsksCanvasKey) -> Bool { log.append("key \(key.key)"); return key.key == "up" }
    func page(_ page: LivePage, asksFor caption: AppAsksEditCaption) -> Bool { log.append("caption of \(caption.box)"); return true }
    func page(_ page: LivePage, asksFor files: AppAsksChooseFiles) -> Bool { true }
    func page(_ page: LivePage, hasGuides info: AppAsksCanvasInfo) {}
    func page(_ page: LivePage, says notice: AppAsksShowNotice) { log.append("notice \(notice.text)") }
    func page(_ page: LivePage, asksFor action: AppAsksSourceAction) -> String? { "No \(action.action)" }

    // MARK: The engine

    func finishComposing() { log.append("composed") }
    func picture(of rect: CGRect) async throws -> Data {
        log.append("picture")
        return try await pictures(rect)
    }
}

/// Lets the tasks that can go on do so, until it is so.
@MainActor
func waitUntil(_ what: String, _ isSo: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
    let end = ContinuousClock.now + .seconds(5)
    while !isSo() {
        guard ContinuousClock.now < end else { return XCTFail("Waited in vain: \(what)", file: file, line: line) }
        try? await Task.sleep(for: .milliseconds(2))
    }
}
