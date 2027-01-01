import Foundation
import ImageFlowBookCore

/// A finding as a page says it (`Issue` of src/render-status.ts).
package struct Issue {
    package let fields: Record
    package init(_ fields: Record) { self.fields = fields }
    /// Those of a list, which is JSON.
    package static func all(_ list: Value?) -> [Issue] { (list?.list ?? []).compactMap(\.record).map(Issue.init) }

    subscript(key: ExactString) -> Value? { fields[key] }
    var message: String { fields.string("message") ?? "" }
    var code: String? { fields.string("code") }
    var source: ExactString? { fields["source"]?.text }
    var details: Record { fields.record("details") }
    var isOnCover: Bool { fields.truthy("cover") != nil }
    /// The original is elsewhere, which is normal while a book is edited.
    var isAway: Bool { fields.truthy("away") != nil }
    /// The sheet it is on: a spread's ID, or the cover's.
    var sheet: ExactString? { isOnCover ? coverID : fields["spread"]?.text }
    /// `issueText`: "Pages 2–3 · left page · Text overflows."
    var text: String {
        [fields.truthy("where").map(Value.written), fields.truthy("page").map { Value.written($0) + " page" }, message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// Where it is, as a finding that stands for several lists each of its places.
    var occurrence: Value { .record(Record(["spread": fields.truthy("spread"), "cover": fields.truthy("cover"), "page": fields.truthy("page"), "box": fields.truthy("box"),
                                            "source": fields.truthy("source"), "where": fields.truthy("where")])) }
}

/// Originals that are elsewhere (src/away-originals.ts says what a page says of each): a book that syncs is laid out from previews on a Mac without its originals. Each box that prints without its
/// original is a finding of the page; what is said of them is one sentence for each reason.
package struct AwayNote {
    /// In the order they are listed.
    enum Reason: String, CaseIterable {
        case otherMac = "other-mac", catalog, photos, notDownloaded = "not-downloaded", uploading, mirror

        var suggestion: String {
            switch self {
            case .otherMac: return "Nothing needs to be done to edit the book. Print it on the Mac that has the originals, or have the user choose Locate Folder… in Book check if they are here too."
            case .catalog: return "Nothing needs to be done to edit the book. To print it, have the user open the photos’ catalog in Lightroom Classic with the ImageFlow plugin connected."
            case .photos: return "Nothing needs to be done to edit the book. To print it, use a Mac whose Photos library has the photos (the same iCloud Photos library), with ImageFlow allowed to read it in Settings → Sources and iCloud reachable."
            case .notDownloaded: return "Nothing needs to be done to edit the book. To print it, have the user choose File → Sync → Download Originals."
            case .uploading: return "Nothing needs to be done to edit the book. Print it once the other Mac has uploaded the originals."
            case .mirror: return "Nothing needs to be done: the copy in the book is the whole text or file as it was last read. If the original may have changed since, have the user reconnect its location or choose Locate… for it, or Copy into Book to edit it here."
            }
        }
    }
    /// Of texts and files drawn from their copy in the book: how many of each, and when the oldest copy was read.
    struct Copies {
        let texts: Int, files: Int, oldest: String?
        init(_ issues: [Issue]) {
            var kinds: [ExactString: Bool] = [:]
            for issue in issues { if let source = issue.fields.truthy("source") { kinds[ExactString(Value.written(issue["sourceKind"]) + ":" + Value.written(source))] = issue.fields.string("sourceKind") == "file" } }
            files = kinds.values.filter { $0 }.count
            texts = kinds.count - files
            oldest = issues.compactMap { $0.details.string("mirrored") }.min { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        }
    }
    let reason: Reason
    /// The originals, and the findings of those that are on a page.
    let sources: [ExactString], placed: [Issue]
    let copies: Copies?
    init(_ reason: Reason, _ own: [Issue]) {
        self.reason = reason
        sources = own.compactMap(\.source).unique
        placed = own.filter { $0.fields.truthy("spread") != nil || $0.isOnCover }
        copies = reason == .mirror ? Copies(own) : nil
    }

    /// The findings without those of originals that are elsewhere, which become a note for each reason.
    static func take(from errors: [Issue], _ warnings: [Issue]) -> (errors: [Issue], warnings: [Issue], notes: [AwayNote]) {
        let away = (errors + warnings).filter(\.isAway)
        let notes = Reason.allCases.compactMap { reason -> AwayNote? in
            let own = away.filter { $0.fields.string("away") == reason.rawValue }
            return own.isEmpty ? nil : AwayNote(reason, own)
        }
        return (errors.filter { !$0.isAway }, warnings.filter { !$0.isAway }, notes)
    }

    /// "216 originals are on another Mac. Needed for printing."
    var text: String {
        let isOne = sources.count == 1, subject = "\(sources.count)" + (isOne ? " original is " : " originals are ")
        switch reason {
        case .otherMac: return subject + "on another Mac. Needed for printing."
        case .catalog:
            return subject + "in a Lightroom catalog. Open that catalog in Lightroom Classic, with the ImageFlow plugin connected, to reach " + (isOne ? "it" : "them") + ". Needed for printing."
        case .photos: return subject + "in Photos, but can’t be read on this Mac now. Needed for printing."
        case .notDownloaded: return subject + "not downloaded yet. Needed for printing."
        case .uploading: return subject + "still uploading from another Mac. Needed for printing."
        case .mirror: return copies.map(Self.text) ?? ""
        }
    }
    /// "2 texts and 1 file are shown and printed from their copies in this book, the oldest read on 2 December 2026. Their originals can’t be read on this Mac now."
    private static func text(of copies: Copies) -> String {
        let isOne = copies.texts + copies.files == 1, day = copies.oldest.flatMap { CopyDay.text(of: $0) }
        let counts = [(copies.texts, "text"), (copies.files, "file")].filter { $0.0 > 0 }.map { counted($0.0, $0.1) }.joined(separator: " and ")
        return counts + (isOne ? " is" : " are") + " shown and printed from " + (isOne ? "its copy" : "their copies") + " in this book" + (day.map { (isOne ? ", read on " : ", the oldest read on ") + $0 } ?? "")
            + ". " + (isOne ? "Its original" : "Their originals") + " can’t be read on this Mac now."
    }

    /// A warning, with every place. It is how a book is edited away from its originals.
    var diagnostic: Value {
        let occurrences = placed.isEmpty ? nil : Value.list(placed.map(\.occurrence))
        func finding(_ code: String, _ message: String, _ details: Record) -> Value {
            .record(Record(["code": .string(code), "stage": .text("render"), "severity": .text("warning"), "message": .string(message), "details": .record(details), "occurrences": occurrences,
                            "suggestion": .string(reason.suggestion)]))
        }
        if let copies {
            return finding("source-mirrored", text, Record(["reason": .string(reason.rawValue), "texts": .count(copies.texts), "files": .count(copies.files), "oldest": copies.oldest.map(Value.string)]))
        }
        let shown = Set(placed.map(\.source)).count
        let place = placed.isEmpty ? " None of them is in a photo box of the checked pages."
            : " Pages with " + (shown == 1 ? "1 of these photos" : "\(shown) of these photos") + " are drawn from previews and can only be exported as marked proofs."
        return finding(placed.isEmpty ? "project-input" : "source-unavailable", text + place,
                       Record(["reason": .string(reason.rawValue), "originals": .count(sources.count), "placed": .count(shown)]))
    }

    /// `withoutReported`: the warnings without those of sources that an error already names on a page.
    package static func withoutReported(_ warnings: [Issue], _ errors: [Issue]) -> [Issue] {
        func key(_ issue: Issue) -> ExactString? { issue.fields.truthy("source").map { ExactString(Value.written(issue["sourceKind"]) + ":" + Value.written($0)) } }
        let unavailable: Set<String> = ["source-unavailable", "photo-missing", "text-source-missing", "file-unreadable", "file-missing"]
        let reported = Set(errors.filter { unavailable.contains($0.code ?? "") && $0.fields.truthy("sourceKind") != nil }.compactMap(key))
        return warnings.filter { issue in issue.code != "project-input" || !(key(issue).map(reported.contains) ?? false) }
    }
}

/// The day a copy was read from its original, as a sentence names it (`mirrorDay` of src/mirror.ts): "2 December 2026", where this Mac is.
enum CopyDay {
    static func text(of instant: String, in zone: TimeZone = .current) -> String? {
        guard let date = date(instant, zone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = calendar.dateComponents([.day, .month, .year], from: date)
        guard let month = day.month, let number = day.day, let year = day.year else { return nil }
        return "\(number) \(months[month - 1]) \(year)"
    }
    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    /// An ISO instant, with or without seconds and parts of them; one that names no zone is where this Mac is, and a day alone is UTC's.
    private static func date(_ text: String, _ zone: TimeZone) -> Date? {
        let form = #/([0-9]{4})-([0-9]{2})-([0-9]{2})(?:T([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.[0-9]+)?)?(?:(Z)|([+-])([0-9]{2}):([0-9]{2}))?)?/#
        guard let found = try? form.wholeMatch(in: text)?.output, let year = Int(found.1), let month = Int(found.2), let day = Int(found.3) else { return nil }
        var calendar = Calendar(identifier: .gregorian), offset: Int?
        if found.4 == nil || found.7 != nil { offset = 0 } else if let sign = found.8, let hours = found.9.flatMap({ Int($0) }), let minutes = found.10.flatMap({ Int($0) }) {
            offset = (sign == "-" ? -60 : 60) * (hours * 60 + minutes)
        }
        guard let zone = offset.map({ TimeZone(secondsFromGMT: $0) }) ?? zone else { return nil }
        calendar.timeZone = zone
        let parts = DateComponents(year: year, month: month, day: day, hour: found.4.flatMap { Int($0) } ?? 0, minute: found.5.flatMap { Int($0) } ?? 0, second: found.6.flatMap { Int($0) } ?? 0)
        guard (1...12).contains(month), let days = calendar.range(of: .day, in: .month, for: calendar.date(from: DateComponents(year: year, month: month)) ?? .distantPast), days.contains(day),
              parts.hour! < 24 || (parts.hour == 24 && parts.minute == 0 && parts.second == 0), parts.minute! < 60, parts.second! < 60 else { return nil }
        return calendar.date(from: parts)
    }
}
