import CryptoKit
import Foundation

// What the window decides when its document service ends by itself (a crash, an out-of-memory kill, a signal), and what
// it does not want to lose meanwhile. No AppKit, browser or process here: `BookWindowController+Restart.swift` carries
// these decisions out, and the unit tests run them without a window.

// MARK: - Whether to start a new service

/// Whether the window starts a new service when the one it has ends, and when it stops trying.
///
/// A service that ends within a minute of the last restarts is not worth another: after `limit` deaths inside `window`
/// seconds (counting those of services that died while the book was still opening) the window stays as it is and offers
/// "Try Again" and "Close Book". A book that did not open the first time never restarts: that is a start that fails, with
/// its own reason (a book another session holds), not a crash.
struct ServiceSupervisor: Equatable {
    enum Phase: Equatable {
        /// The service is up and the book is open (or it is the first start, which has no phase of its own).
        case running
        /// The service ended and a new one is starting, opening the book again, or the window is rebuilding from it.
        case reconnecting
        /// The window gave up, for this reason; only the user starts it again.
        case stopped(String)
    }

    enum Decision: Equatable {
        case restart
        /// No more attempts, for this reason.
        case stop(String)
        /// Not a crash to answer: the window is closing, the book never opened, or it already gave up.
        case ignore
    }

    let limit: Int
    let window: TimeInterval
    private(set) var phase: Phase = .running
    /// The book opened at least once: only then is an end of the service a crash.
    private(set) var hasOpened = false
    /// How many new services this window started, for the user's notice and the checks.
    private(set) var restarts = 0
    private var deaths: [TimeInterval] = []

    init(limit: Int = 3, window: TimeInterval = 60) {
        self.limit = limit
        self.window = window
    }

    /// The book opened, the first time or again after a restart.
    mutating func opened() {
        hasOpened = true
        phase = .running
    }

    /// The service ended. `now` is a monotonic time in seconds.
    mutating func died(at now: TimeInterval, closing: Bool) -> Decision {
        guard hasOpened, !closing else { return .ignore }
        if case .stopped = phase { return .ignore }
        deaths.append(now)
        deaths.removeAll { now - $0 > window }
        if deaths.count >= limit {
            let reason = "The document service stopped \(deaths.count) times within \(Int(window)) seconds."
            phase = .stopped(reason)
            return .stop(reason)
        }
        phase = .reconnecting
        restarts += 1
        return .restart
    }

    /// The window ends the service itself to have another one, which is no death. False unless all is well with it.
    mutating func replace() -> Bool {
        guard hasOpened, phase == .running else { return false }
        phase = .reconnecting
        return true
    }

    /// The new service could not open the book again (its own reason, such as a lock that is stuck): no loop. A service
    /// that ended while it opened the book is not that: its end is a death like any other (`died`), counted there, so
    /// the window tries again until the limit. Returns whether the window gave up.
    @discardableResult
    mutating func reopenFailed(_ message: String, serviceEnded: Bool = false) -> Bool {
        guard hasOpened, !serviceEnded else { return false }
        phase = .stopped(message)
        return true
    }

    /// "Try Again": a fresh start, with the earlier deaths forgotten. False unless the window had given up.
    mutating func retry() -> Bool {
        guard case .stopped = phase else { return false }
        deaths = []
        phase = .reconnecting
        restarts += 1
        return true
    }

    var isReconnecting: Bool { phase == .reconnecting }
    var stoppedReason: String? {
        if case .stopped(let reason) = phase { return reason }
        return nil
    }
}

// MARK: - The request that was in flight

/// The request the service held when it ended. It may or may not have been saved, so the window never sends it again
/// blindly: it looks at the book the new service opened.
enum LostRequest<Value: Equatable>: Equatable {
    /// A parameter set from the Inspector: sent again only if the reopened book still holds the old value. `text` is what
    /// was typed, for the notice; `sent` is false for one the window held back (waiting behind the live editor's save,
    /// or typed into a field and not yet committed), which the service never saw.
    case parameter(spread: String, page: String?, key: String, scope: String, old: Value?, new: Value, text: String? = nil,
                   sent: Bool = true, label: String? = nil)
    /// Anything else the service may have carried out (an import, a structural edit, a repair, a save): what it was, for
    /// the notice.
    case other(String)
    /// An edit the window held back and never sent, so the book has none of it: what it was, for the notice.
    case notSent(String)
}

/// What the reopened book holds for the parameter the lost request set.
enum ReopenedValue<Value: Equatable>: Equatable {
    case value(Value)
    /// The spread or the field is gone.
    case missing
}

enum Reconciliation: Equatable {
    /// The reopened book holds the new value: the service saved it before it ended.
    case applied
    /// It still holds the old value: send the same set again.
    case resend
    /// Cannot tell, or cannot send again: say that the last change may not have been applied.
    case tell(String)
}

extension LostRequest {
    func reconcile(with reopened: ReopenedValue<Value>) -> Reconciliation {
        switch self {
        case .other, .notSent:
            return .tell(notice)
        case .parameter(_, _, let key, _, let old, let new, _, let sent, let label):
            let name = label ?? key
            guard case .value(let held) = reopened else {
                return .tell(sent ? notice : "Your change to “\(name)” was not saved, because that field is gone.")
            }
            if held == new { return .applied }
            if let old, held == old { return .resend }
            return .tell(sent ? notice : "Your change to “\(name)” was not saved, because the field holds something else now.")
        }
    }

    /// What the window tells the user when it cannot say whether the request was carried out, or knows it was not.
    var notice: String {
        switch self {
        case .other(let what): return Self.message(what)
        case .notSent(let what): return Self.unsentMessage(what)
        case .parameter(_, _, let key, _, _, _, let text, let sent, let label):
            let name = label ?? key
            return sent ? Self.message("the change to “\(name)”" + Self.quoted(text))
                : Self.unsentMessage("Your change to “\(name)”" + Self.quoted(text) + " was not applied")
        }
    }

    static func message(_ what: String) -> String {
        "The document service stopped during \(what), so it may not have been applied. Please check the book."
    }

    /// `what` says what did not happen ("Duplicate Spread was not applied").
    static func unsentMessage(_ what: String) -> String {
        "\(what), because the document service stopped first."
    }

    /// The typed text, as far as a notice shows it: `InlineDraft.shown`.
    private static func quoted(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        return " (" + InlineDraft.shown(text) + ")"
    }
}

// MARK: - Edits the window held back

extension DocumentCoordinator.Operation {
    /// An edit the window holds is out with the service only when the command that was out when it ended is the kind that
    /// carries that edit (`owners`: a sidebar edit is a `.sidebar` command, an Inspector parameter an `.inspector` one).
    /// Anything else that was out (the live editor's save, an open) held it back, so the service never saw it.
    static func heldBack(by owners: Set<Self>, whileSending sending: Self?) -> Bool {
        guard let sending else { return true }
        return !owners.contains(sending)
    }
}

// MARK: - Text typed in an inline editor

/// One backup of the text typed into a field, as the page keeps it (src/inline-draft.ts).
struct InlineDraft: Codable, Equatable {
    var session: String
    var text: String
    var before: String
    /// Milliseconds since 1970, as the page's `Date.now()`.
    var at: Double

    /// A text as a notice shows it, quoted and shortened; the whole of it stays in the store or goes to the pasteboard.
    static func shown(_ text: String, limit: Int = 160) -> String {
        "“" + (text.count > limit ? String(text.prefix(limit)) + "…" : text) + "”"
    }
}

/// The field a draft belongs to: the page's backup key, `JSON.stringify([book, spread, page, key])`, where the key is
/// the edit path of a parameter or `caption:<box>`.
struct DraftField: Equatable {
    let backup: String
    let book: String
    let spread: String
    let page: String?
    let key: String

    init?(backup: String) {
        guard let data = backup.data(using: .utf8), let parts = try? JSONDecoder().decode([String].self, from: data),
              parts.count == 4, !parts[1].isEmpty, !parts[3].isEmpty else { return nil }
        self.backup = backup
        book = parts[0]
        spread = parts[1]
        page = parts[2].isEmpty ? nil : parts[2]
        key = parts[3]
    }

    /// The page's backup key for a field, as `JSON.stringify([book, spread, page ?? '', key])` writes it.
    static func backup(book: String, spread: String, page: String?, key: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode([book, spread, page ?? "", key]) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    var isCaption: Bool { key.hasPrefix("caption:") }

    /// Where the Inspector keeps the field: `document.title` is the book's, any other path the spread's.
    var parameter: (scope: String, key: String)? {
        guard !isCaption else { return nil }
        if key.hasPrefix("document.") { return ("document", String(key.dropFirst("document.".count))) }
        // A path through a box or an element is not a parameter of the spread.
        return key.contains(".") ? nil : ("spread", key)
    }
}

/// The text of an inline editor that was open when the service ended.
struct RescuedText: Equatable {
    let field: DraftField
    let draft: InlineDraft
    /// The editor's label ("Heading"), for the notice.
    let label: String

    enum Outcome: Equatable {
        /// The field still holds what the draft started from: save the draft as a change of the field.
        case apply
        /// The save went through before the service ended: nothing to do but forget the backup.
        case alreadySaved
        /// The field is gone or changed, or is a caption: keep the draft and offer it through the page's own recovery.
        case offer
    }

    /// `saved` is what the reopened book holds in the field; nil when the field is not there or is not text.
    func outcome(saved: String?) -> Outcome {
        guard draft.text != draft.before else { return .alreadySaved }
        guard let saved else { return .offer }
        if saved == draft.text { return .alreadySaved }
        if field.parameter != nil, saved == draft.before { return .apply }
        return .offer
    }
}

/// The inline-text backups the app keeps for the page: the page's own copy (localStorage) belongs to one loopback origin
/// with a random port, in a browser cache that is new for each app run, so neither a restarted service nor a relaunch
/// ever finds it again. The app mirrors the page's copy out while a text editor is open, keeps it in a file, and puts it
/// into each new editor page before a field can be opened. The rules are those of src/inline-draft.ts.
struct InlineDraftStore: Equatable {
    static let storageKey = "imageflow.inline-text-drafts"
    static let perField = 3
    static let fields = 40
    static let maximumAge: Double = 30 * 24 * 60 * 60 * 1000

    private(set) var drafts: [String: [InlineDraft]] = [:]

    init() {}

    /// What the page's `localStorage.getItem(storageKey)` held; anything unreadable is nothing.
    init(pageJSON: String?, now: Double = Date().timeIntervalSince1970 * 1000) {
        guard let pageJSON, let data = pageJSON.data(using: .utf8),
              let parsed = try? JSONDecoder().decode([String: [LenientDraft]].self, from: data) else { return }
        for (field, list) in parsed {
            let valid = list.compactMap(\.draft).filter { now - $0.at < Self.maximumAge }
            if !valid.isEmpty { drafts[field] = Array(valid.prefix(Self.perField)) }
        }
        prune()
    }

    var isEmpty: Bool { drafts.isEmpty }

    /// The store as the page reads it. The keys are sorted so the same drafts always give the same text.
    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(drafts) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The page's copy replaces ours: it is the one that knows what it saved and what it forgot. Never called with a
    /// page that has not been given ours yet.
    mutating func mirror(pageJSON: String?, now: Double = Date().timeIntervalSince1970 * 1000) {
        self = InlineDraftStore(pageJSON: pageJSON, now: now)
    }

    /// Records one session's typing for the field, newest first; typing back to the saved text removes it.
    mutating func record(field: String, _ draft: InlineDraft) {
        let others = (drafts[field] ?? []).filter { $0.session != draft.session }
        drafts[field] = draft.text == draft.before ? others : Array(([draft] + others).prefix(Self.perField))
        prune()
    }

    /// Removes one session's draft of the field, or all of them (after the field is saved).
    mutating func forget(field: String, session: String? = nil) {
        guard let list = drafts[field] else { return }
        drafts[field] = session.map { session in list.filter { $0.session != session } } ?? []
        prune()
    }

    func draft(field: String, session: String) -> InlineDraft? {
        drafts[field]?.first { $0.session == session }
    }

    private mutating func prune() {
        drafts = drafts.filter { !$0.value.isEmpty }
        if drafts.count > Self.fields {
            let newest = drafts.sorted { ($0.value.first?.at ?? 0) > ($1.value.first?.at ?? 0) }.prefix(Self.fields)
            drafts = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
    }

    /// A draft the page wrote may have lost a field to an older script; one that cannot be read is dropped, not fatal.
    private struct LenientDraft: Decodable {
        let draft: InlineDraft?
        init(from decoder: Decoder) throws { draft = try? InlineDraft(from: decoder) }
    }

    // MARK: A file

    static func load(from url: URL) -> InlineDraftStore {
        InlineDraftStore(pageJSON: try? String(contentsOf: url, encoding: .utf8))
    }

    /// Written whole and moved into place, readable by the user alone: a reader never sees half a file.
    func save(to url: URL) {
        // The last draft gone: the file goes with it.
        if isEmpty { try? FileManager.default.removeItem(at: url); return }
        do {
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
            guard FileManager.default.createFile(atPath: temporary.path, contents: Data(json.utf8),
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            if rename(temporary.path, url.path) != 0 {
                try? FileManager.default.removeItem(at: temporary)
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            fputs("Could not keep the unsaved text: \(error.localizedDescription)\n", stderr)
        }
    }

    // MARK: Where a book's file is

    /// The folder that holds one file of backups per book, so two running apps never write the same file. A test run
    /// (`IMAGEFLOW_TEST_CONTROL`) keeps it under its own work folder, never in the account's Application Support.
    static func folder(environment: [String: String], work: URL, support: URL, bundleIdentifier: String?,
                       inPlace: Bool = true) -> URL {
        if let path = environment["IMAGEFLOW_DRAFT_STORE"], !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        // A temporary copy's backups die with its work folder: they would never be offered again.
        if environment["IMAGEFLOW_TEST_CONTROL"] == "1" || !inPlace {
            return work.appendingPathComponent("inline-drafts", isDirectory: true)
        }
        return support.appendingPathComponent(bundleIdentifier ?? "ImageFlow", isDirectory: true)
            .appendingPathComponent("inline-drafts", isDirectory: true)
    }

    /// Removes the files nothing was saved to for as long as a draft is kept.
    static func removeExpired(in folder: URL, now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "json" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, now.timeIntervalSince(modified) * 1000 > maximumAge { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// One book's file, named by the key the editor page files the book's drafts under (it stays with the book when the
    /// folder is renamed or moved, and no other book has it); `bookKey` is the book's place only until the book has said it.
    static func file(in folder: URL, bookKey: String) -> URL {
        let name = SHA256.hash(data: Data(bookKey.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32)
        return folder.appendingPathComponent(String(name) + ".json")
    }
}
