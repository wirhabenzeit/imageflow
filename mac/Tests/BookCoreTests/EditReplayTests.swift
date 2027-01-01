import XCTest
@testable import ImageFlowBookCore

/// Every batch, Undo and Redo of the edit goldens on an open book, with the answers and the bytes of the TypeScript rules.
final class EditReplayTests: XCTestCase {
    /// The first case of each kind: one that the generator makes in a way of its own, a step with an operation that is refused with
    /// another code or writes other files. The nightly run replays every case on every book.
    private func sample(_ book: BookGoldens, _ sample: inout CaseSample) -> [(file: Golden, cases: [JSON])] {
        book.files.map { file in
            (file, sample.of(file) { item in
                ["\(file.name) \(CaseSample.family(item))"] + (item.array("steps")?.items ?? []).compactMap(\.object).flatMap { step -> [String] in
                    let outcome = step.string("refused") ?? ["project", "photos", "cover", "reflow", "renumbered"].filter { step.has($0) }.joined(separator: "+")
                    let names = step.string("do").map { [$0] } ?? (step.array("do")?.items ?? []).map { $0.object?.string("op") ?? "none" }
                    return names.map { "\($0): \(outcome)" }
                }
            })
        }
    }

    func testEditsAsTypeScript() throws {
        let books = try Golden.books(.edits)
        XCTAssertGreaterThanOrEqual(books.count, 7)
        var sample = CaseSample()
        for book in books {
            let replay = try EditReplay(book.start, book.book)
            for (file, cases) in self.sample(book, &sample) where isFullRun || !cases.isEmpty { file.replay("cases", cases, of: book.book, run: replay.problem) }
            print("GOLDEN \(book.book) | steps: \(replay.applied) applied, \(replay.refused) refused, \(replay.undone) undone, \(replay.redone) redone, \(replay.recorded) recorded without a command; without effect: \(replay.idle) applied, \(replay.idleHistory) undone or redone")
        }
    }

}

final class EditReplay {
    private let start: LiveBook, bookID: String
    private let project: LineBase, photos: LineBase
    /// Steps by what they did. The last two wrote nothing: a batch that found the book as it wanted it, and Undo or Redo
    /// with nothing left to take back or repeat, which the others do not count.
    private(set) var applied = 0, refused = 0, undone = 0, redone = 0, recorded = 0, idle = 0, idleHistory = 0

    init(_ golden: Golden, _ book: String) throws {
        start = try LiveBook(project: Array(golden.text("project").utf8), photos: Array(golden.text("photos").utf8), template: golden.template())
        bookID = try golden.text("bookID")
        project = try golden.base(golden.content.string("savedProject") == nil ? "project" : "savedProject")
        photos = try golden.base(golden.content.string("savedPhotos") == nil ? "photos" : "savedPhotos")
        XCTAssertEqual(start.projectFile(), try converted(project: project.apply(nil)), "\(book): project.json saved as it was read")
        XCTAssertEqual(start.photosFile(), try converted(photos: photos.apply(nil)), "\(book): photos.json saved as it was read")
    }

    func problem(_ item: JSON) throws -> String? {
        let item = try XCTUnwrap(item.object), name = item.string("name") ?? ""
        var session = LiveSession(book: start)
        for (index, step) in (item.array("steps")?.items.compactMap(\.object) ?? []).enumerated() {
            if let problem = try self.problem(step, &session) { return "\(name), step \(index + 1): \(problem)\n\(shown(step["do"] ?? .null))" }
        }
        return nil
    }

    private func problem(_ step: JObject, _ session: inout LiveSession) throws -> String? {
        let before = session.book, change: LiveChange?
        switch step.string("do") {
        case "undo":
            change = try session.undo()
            if change?.isEmpty ?? true { idleHistory += 1 } else { undone += 1 }
        case "redo":
            change = try session.redo()
            if change?.isEmpty ?? true { idleHistory += 1 } else { redone += 1 }
        case "record":
            // The files the app hands over are those it wrote.
            let next = try LiveBook(project: step.has("project") ? converted(project: project.apply(step["project"])) : before.projectFile(), photos: step.has("photos") ? converted(photos: photos.apply(step["photos"])) : before.photosFile(), template: start.context.template)
            change = session.record(next, changesSources: step["changesSources"]?.bool ?? false, isUndoable: step["undoable"]?.bool ?? true)
            recorded += 1
        default:
            let known = (step.object("originals")?.entries ?? []).compactMap { id, value in
                value.object.map { (ExactString(id), PhotoOriginal(width: Int($0.number("width") ?? 0), height: Int($0.number("height") ?? 0), caption: $0.string("caption"))) }
            }
            let originals = Dictionary(known, uniquingKeysWith: { first, _ in first })
            let random = step.number("random").map { countedBytes(from: Int($0)) } ?? .system
            do {
                let edit = try session.apply(step["do"] ?? .null, random: random, originals: originals, makeID: { bookID })
                if let code = step.string("refused") { return "it is not refused with \(code)" }
                if edit.change.isEmpty { idle += 1 } else { applied += 1 }
                change = edit.change
                // The file has the name that the book knows it by, and where it is the book does not say.
                if edit.change.isEmpty, step["do"]?.array?.items.first?.object?.string("op") == "relocate_sources" { return wrongFiles(step, before, session.book, change) }
                if edit.messages.map(ExactString.init) != texts(step["changes"]) { return "the messages are \(edit.messages)" }
                if edit.unchanged.map(ExactString.init) != texts(step["unchanged"]) { return "unchanged: \(edit.unchanged)" }
                if shown(.object(edit.references.object)) != shown(step["references"] ?? .record()) { return "the references are \(shown(.object(edit.references.object)))" }
                if Set(edit.created) != Set(edit.book.spreads.map(\.id)).subtracting(before.spreads.map(\.id)) { return "created: \(edit.created)" }
                if edit.affectedSpreads != texts(step["spreads"]) { return "the affected spreads are \(edit.affectedSpreads)" }
                if edit.affectsCover != (step["cover"]?.bool ?? false) { return "the cover is\(edit.affectsCover ? "" : " not") affected" }
                if edit.reflow != (step["reflow"]?.bool ?? false) { return "the texts are\(edit.reflow ? "" : " not") laid out again" }
                if edit.renumbered != step.string("renumbered") { return "renumbered: \(edit.renumbered ?? "none")" }
                if edit.book.projectFile() != session.book.projectFile() { return "the edit and the session have different books" }
            } catch is NoRecords {
                return step.string("refused") == "INVALID_OPERATION" ? nil : "its operations are no records"
            } catch let error as CommandError {
                refused += 1
                guard let code = step.string("refused") else { return "it is refused: \(error)" }
                if error.code != code || step.string("message").map({ !sameBytes($0, error.message) }) ?? false { return "it is refused with \(error)" }
                if step.string("message") != nil, error.operationIndex != step.number("at").map({ Int($0) }) { return "operation \(error.operationIndex ?? -1) is named" }
                return isUntouched(before, session.book) ? nil : "a refused batch changed the book"
            } catch let error as DocumentError {
                // The commands were fine, but the book they lead to cannot be saved.
                refused += 1
                if step.string("refused") != "SAVE_REFUSED" || !sameBytes(step.string("message") ?? "", error.localizedDescription) { return "it cannot be saved: \(error.localizedDescription)" }
                return isUntouched(before, session.book) ? nil : "a refused batch changed the book"
            }
        }
        if let problem = wrongFiles(step, before, session.book, change) { return problem }
        // Reading the file it writes gives the book again, with its print format and the cover that one brings.
        let reread = try LiveBook(project: session.book.projectFile(), photos: session.book.photosFile(), template: start.context.template)
        if reread.projectFile() != session.book.projectFile() { return "the file does not give the same book when it is read" }
        if reread.context.template.formatID != session.book.context.template.formatID { return "the format is \(session.book.context.template.formatID), not \(reread.context.template.formatID)" }
        if reread.sheet(coverID)?.record != session.book.sheet(coverID)?.record { return "the cover is not that of the format" }
        return change.flatMap { ChangeCheck.problem($0, before, session.book) }
    }
    private func wrongFiles(_ step: JObject, _ before: LiveBook, _ now: LiveBook, _ change: LiveChange?) -> String? {
        wrongFile("project.json", before.projectFile(), now.projectFile(), project, step, "project", written: change?.project) { bytes in
            // A book gets its ID with the first change of project.json, which was often only that of the format it needs.
            let expected = try converted(project: bytes)
            return now.id != nil ? expected : LineBase(String(decoding: expected, as: UTF8.self)).without("  \"bookId\": \"\(bookID)\",")
        } ?? wrongFile("photos.json", before.photosFile(), now.photosFile(), photos, step, "photos", written: change?.photos, converted(photos:))
    }
    private func wrongFile(_ name: String, _ before: [UInt8], _ made: [UInt8], _ base: LineBase, _ step: JObject, _ key: String, written: Bool?, _ convert: ([UInt8]) throws -> [UInt8]) -> String? {
        guard step.has(key) else { return written ?? false ? "\(name) is written" : nil }
        guard let expected = try? convert(base.apply(step[key])) else { return "the case cannot be read" }
        if made != expected { return "\(name) differs at \(difference(made, expected))" }
        // Where a linked file is, what this Mac calls a photo, and the format that a book needs are not in the file any more: a step may have changed only that.
        return (written ?? false) == (before != expected) ? nil : "\(name) is\(written ?? false ? "" : " not") written"
    }
    private func isUntouched(_ a: LiveBook, _ b: LiveBook) -> Bool { a.spreads.elementsEqual(b.spreads, by: ===) && a.cover === b.cover && a.params === b.params && a.photos === b.photos && a.id == b.id && a.hasSameProject(as: b) }
}

/// Whether a description of a change, applied to the old state, names everything that is new in the new one.
enum ChangeCheck {
    static func problem(_ change: LiveChange, _ old: LiveBook, _ new: LiveBook) -> String? {
        var ids = old.spreads.map(\.id)
        switch change.order {
        case .same: break
        case .moved(let id, let from, let to):
            if ids.remove(at: from) != id { return "the change says another spread moved" }
            ids.insert(id, at: to)
        case .replaced(let start, let count, let with): ids.replaceSubrange(start..<start + count, with: with)
        }
        if ids != new.spreads.map(\.id) { return "the change does not give the new order" }
        let named = Dictionary(uniqueKeysWithValues: change.spreads.map { ($0.id, $0.index) })
        for (index, sheet) in new.spreads.enumerated() {
            let isNew = old.position(of: sheet.id).map { old.spreads[$0].record != sheet.record } ?? true
            if (named[sheet.id] != nil) != isNew { return "the change and the content of spread \(index) disagree" }
            if let place = named[sheet.id], place != index { return "the change gives a wrong place" }
        }
        if change.isDocumentWide != (old.parameters != new.parameters) { return "the parameters of the document" }
        if let problem = self.problem(change.fields, old, new) ?? self.problem(change.sources, old, new) { return problem }
        if change.cover != (old.cover?.record != new.cover?.record) { return "the cover" }
        for parameter in change.parameters {
            if let id = parameter.address.sheet, new.sheet(id) == nil { return "the change names a parameter of a spread that is gone" }
            let value = parameter.address.sheet.map { new.sheet($0)?.record.value(at: parameter.address.path) } ?? new.parameters[parameter.address.key]
            if parameter.value != value { return "the value of a parameter" }
        }
        return nil
    }
    /// The fields, put into the old file, give those of the new one.
    private static func problem(_ fields: [LiveChange.Field], _ old: LiveBook, _ new: LiveBook) -> String? {
        func members(_ book: LiveBook) -> [ExactString: Value] { Dictionary(uniqueKeysWithValues: book.fields.map { ($0.key, $0.value) }) }
        var made = members(old)
        for field in fields {
            if made[field.key] == field.value { return "the change names a field that is the same" }
            made[field.key] = field.value
        }
        return made == members(new) ? nil : "the title or the settings"
    }
    private static func problem(_ sources: [LiveChange.Source], _ old: LiveBook, _ new: LiveBook) -> String? {
        func lists(_ book: LiveBook) -> [LiveChange.SourceKind: [ExactString: Value]] {
            let records: [(LiveChange.SourceKind, Record)] = [(.photos, book.photos.record), (.texts, book.texts.value.record ?? Record()), (.files, book.files.value.record ?? Record())]
            return Dictionary(uniqueKeysWithValues: records.map { kind, record in (kind, Dictionary(uniqueKeysWithValues: record.entries.map { ($0.key, $0.value) })) })
        }
        var made = lists(old)
        for source in sources {
            if made[source.kind]?[source.id] == source.entry { return "the change names a source that is the same" }
            made[source.kind]?[source.id] = source.entry
        }
        return made == lists(new) ? nil : "the photos, texts or files"
    }
}
