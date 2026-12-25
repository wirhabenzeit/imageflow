import Foundation

/// What the user allowed the template of a book (ADR 0006), read from `approvals.json`. Its form is that of desktop/source-access.ts: the member `trust:book` says that the user
/// trusts the book, `network:<site>` that its template has been allowed this site. Trust is the book's, not that of one version of its template.
public struct TemplateTrust: Equatable, Sendable {
    private static let mark = "trust:book", network = "network:"

    /// The sites that were allowed so far, in the order of the file.
    public let sites: [String]
    /// The template reaches every site it declares, now and later. A book that has sites from before there was a mark is trusted too, as in 1.0.
    public let isTrusted: Bool

    /// A record that cannot be read allows nothing.
    public init(_ record: Data?) {
        let entries = record.flatMap(JSONObject.init)?.ordered.filter { JSONObject($0.value)?.string("path") != nil } ?? []
        sites = entries.compactMap { $0.key.hasPrefix(Self.network) ? String($0.key.dropFirst(Self.network.count)) : nil }
        isTrusted = !sites.isEmpty || entries.contains { $0.key == Self.mark }
    }

    private init(sites: [String], isTrusted: Bool) { (self.sites, self.isTrusted) = (sites, isTrusted) }
    /// The same of a book that the user trusts, with these sites too.
    public func trusting(_ more: [String]) -> TemplateTrust { TemplateTrust(sites: sites + more.filter { !sites.contains($0) }, isTrusted: true) }

    /// The record of a book that the user trusts, whose template (with this hash) declares these sites. Whatever else is in it stays.
    static func adding(_ sites: [String], hash: String?, to record: Data?) -> Data {
        var entries = record.flatMap(JSONObject.init)?.ordered ?? []
        let known = TemplateTrust(record).sites
        func set(_ key: String, _ path: String, _ hash: String? = nil) {
            let value = Data("{\"path\":".utf8) + JSONObject.quoted(path) + (hash.map { Data(",\"hash\":".utf8) + JSONObject.quoted($0) } ?? Data()) + Data("}".utf8)
            if let at = entries.firstIndex(where: { $0.key == key }) { entries[at].value = value } else { entries.append((key, value)) }
        }
        for site in sites where !known.contains(site) { set(network + site, site, hash) }
        set(mark, "trusted")
        return joined(entries)
    }

    /// The record without all this: which files outside the book it may read. As it is where nothing is to be left out.
    public static func withoutTrust(_ record: Data) -> Data {
        guard let entries = JSONObject(record)?.ordered else { return record }
        let others = entries.filter { $0.key != mark && !$0.key.hasPrefix(network) }
        return others.count == entries.count ? record : joined(others)
    }
    private static func joined(_ entries: [(key: String, value: Data)]) -> Data {
        Data("{".utf8) + Data(entries.map { JSONObject.quoted($0.key) + Data(":".utf8) + $0.value }.joined(separator: Data(",".utf8))) + Data("}".utf8)
    }
}

/// A template as far as trust is concerned.
public struct TemplateSites: Equatable, Sendable {
    /// nil for a template with symbolic links, which has none.
    public let hash: String?
    /// The sites it declares, each once.
    public let declared: [String]
    /// It is one that ImageFlow ships or has shipped.
    public let isOwn: Bool
    public init(hash: String?, declared: [String], isOwn: Bool) {
        var seen: Set<String> = []
        (self.hash, self.declared, self.isOwn) = (hash, declared.filter { seen.insert($0).inserted }, isOwn)
    }
}

/// Which sites the template of an open book may reach, and when the user is asked, as `editorNetwork` and `updateNetwork` of desktop/document-session.ts have it. It asks and
/// writes nothing itself.
public struct TemplateGate: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        /// What the template may reach from now on.
        public var allowed: [String] = []
        /// What the user is to be asked about.
        public var question: [String] = []
        /// What is to be recorded, with the hash of the template that it is of.
        public var record: [String] = []
        public var recordHash: String?
        /// For the user, who is not asked: a book of theirs loads from other sites than before.
        public var notice: String?
    }

    /// The template before, and what it was allowed.
    private var last: (template: TemplateSites, allowed: [String])?
    /// What the user said Not Now to since the book was opened.
    private var declined: [TemplateSites] = []
    public init() {}

    public static func == (a: Self, b: Self) -> Bool { a.last?.template == b.last?.template && a.last?.allowed == b.last?.allowed && a.declined == b.declined }

    /// The template is this one now, or the record is another one.
    public mutating func look(at template: TemplateSites, _ trust: TemplateTrust) -> Step {
        var step = Step()
        defer { last = (template, step.allowed) }
        // As in Electron, one that cannot be told from another reaches nothing.
        guard template.hash != nil else { return step }
        var (isTrusted, known) = (trust.isTrusted, trust.sites)
        if !isTrusted, let last, !last.allowed.isEmpty, last.template.hash != template.hash {
            // One of ImageFlow's own templates was edited: the book keeps what it could reach, and is the user's from here on.
            (step.record, step.recordHash) = (last.allowed, last.template.hash)
            (isTrusted, known) = (true, last.allowed)
        }
        if isTrusted {
            step.allowed = template.declared
            let added = template.declared.filter { !known.contains($0) }
            if !added.isEmpty {
                step.record += added
                if step.recordHash == nil { step.recordHash = template.hash }
                if !known.isEmpty { step.notice = "This book’s template now also loads maps or data from " + added.joined(separator: ", ") + "." }
            }
        } else if template.isOwn {
            step.allowed = template.declared
        } else if !declined.contains(template) {
            step.question = template.declared
        }
        return step
    }
    /// The user said Not Now to a question about this template. It is asked again for another one, and when the book is opened again.
    public mutating func decline(_ template: TemplateSites) { declined.append(template) }
}
