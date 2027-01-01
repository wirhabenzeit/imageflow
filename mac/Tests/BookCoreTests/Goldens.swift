import XCTest
import Foundation
@testable import ImageFlowBookCore

/// The nightly run (`npm run test:mac:headless`) sets it: the tests then leave nothing out (mac/README.md).
let isFullRun = ProcessInfo.processInfo.environment["IMAGEFLOW_FULL_TESTS"] == "1"

/// The files in Fixtures/, which a generator wrote from the TypeScript rules until the Electron app went (#794), and those of the folders named by
/// IMAGEFLOW_BOOK_GOLDENS (separated by colons), which stay outside the repository.
struct Golden {
    let name: String
    let content: JObject
    /// The cases of a book outside the repository are counted, never shown.
    let isPrivate: Bool

    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    static func named(_ name: String) throws -> Golden { try Golden(fixtures.appendingPathComponent(name + ".json"), isPrivate: false) }
    static func all(_ prefix: String) throws -> [Golden] {
        try folders.flatMap { folder in
            try contents(folder).filter { $0.lastPathComponent.hasPrefix(prefix + "-") && $0.pathExtension == "json" }.map { try Golden($0, isPrivate: folder != fixtures) }
        }
    }
    private static var folders: [URL] {
        [fixtures] + (ProcessInfo.processInfo.environment["IMAGEFLOW_BOOK_GOLDENS"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }
    }
    private static func contents(_ folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.path < $1.path }
    }

    /// The edits or the merges of every book.
    static func books(_ kind: BookGoldens.Kind) throws -> [BookGoldens] {
        try folders.flatMap { folder in
            let books = folder.appendingPathComponent(kind.rawValue)
            return FileManager.default.fileExists(atPath: books.path) ? try contents(books).map { try book($0, isPrivate: folder != fixtures) } : []
        }
    }
    static func edits(of book: String) throws -> BookGoldens { try self.book(fixtures.appendingPathComponent("edits").appendingPathComponent(book), isPrivate: false) }
    static func merges(of book: String) throws -> BookGoldens { try self.book(fixtures.appendingPathComponent("merge").appendingPathComponent(book), isPrivate: false) }
    private static func book(_ folder: URL, isPrivate: Bool) throws -> BookGoldens {
        let files = try contents(folder).filter { $0.pathExtension == "json" }.map { try Golden($0, isPrivate: isPrivate) }
        let start = try XCTUnwrap(files.first { $0.name == "book" }, folder.lastPathComponent)
        return BookGoldens(book: folder.lastPathComponent, start: start, files: files.filter { $0.name != "book" })
    }
    init(name: String, content: JObject, isPrivate: Bool) { self.name = name; self.content = content; self.isPrivate = isPrivate }
    private init(_ file: URL, isPrivate: Bool) throws {
        name = file.deletingPathExtension().lastPathComponent
        content = try XCTUnwrap(JSONParser.parse(Data(contentsOf: file)).object)
        self.isPrivate = isPrivate
    }

    func text(_ key: String) throws -> String { try XCTUnwrap(content.string(key), key) }
    func base(_ key: String) throws -> LineBase { LineBase(try text(key)) }
    var cases: [JObject] { items("cases").compactMap(\.object) }
    func items(_ key: String) -> [JSON] { content.array(key)?.items ?? [] }
    func template() throws -> Template { try Template(XCTUnwrap(content["template"])) }

    /// Runs the cases and fails with the first ones that differ; `run` answers what is wrong with one.
    func replay(_ what: String, _ cases: [JSON], of book: String = "", file: StaticString = #filePath, line: UInt = #line, run: (JSON) throws -> String?) {
        var problems: [String] = []
        let name = book.isEmpty ? self.name : book + "/" + self.name
        for item in cases {
            do { if let problem = try run(item) { problems.append(problem) } } catch { problems.append("threw \(isPrivate ? "\(type(of: error))" : "\(error)") for \(shown(item))") }
        }
        print("GOLDEN \(name) | \(what) | \(cases.count - problems.count) of \(cases.count) as TypeScript")
        XCTAssertFalse(cases.isEmpty, "\(name) has no \(what)", file: file, line: line)
        if problems.isEmpty { return }
        let first = isPrivate ? "" : ":\n" + problems.prefix(10).map { String($0.prefix(1200)) }.joined(separator: "\n")
        XCTFail("\(name): \(problems.count) of \(cases.count) \(what) differ\(first)", file: file, line: line)
    }
}

/// Leaves out, but for the full run, the cases that show nothing new: a case stays if it is the first of one of its kinds, the
/// cases of a file with the fewest steps looked at first. So what is left follows from the fixtures alone and has every kind in it.
/// The cases of a book outside the repository all stay.
struct CaseSample {
    private var seen: Set<String> = []
    mutating func of(_ golden: Golden, _ list: String = "cases", kinds: (JObject) -> [String]) -> [JSON] {
        if isFullRun || golden.isPrivate { return golden.items(list) }
        func steps(_ item: JSON) -> Int { item.object?.array("steps")?.items.count ?? 0 }
        let cases = golden.items(list), order = cases.indices.sorted { (steps(cases[$0]), $0) < (steps(cases[$1]), $1) }
        return order.map { cases[$0] }.filter { item in
            let new = Set(item.object.map(kinds) ?? []).subtracting(seen)
            seen.formUnion(new)
            return !new.isEmpty
        }
    }
    /// The generator numbers the cases it makes in one way: "page 1", "page 2".
    static func family(_ item: JObject) -> String {
        let name = item.string("name") ?? "", words = name.split(separator: " ")
        return words.last.flatMap { Int($0) } == nil ? name : words.dropLast().joined(separator: " ")
    }
}

/// A folder with `book.json`, the book all its cases start from, and a file of cases for each command or kind of merge.
struct BookGoldens {
    enum Kind: String { case edits, merges = "merge" }
    let book: String, start: Golden, files: [Golden]
    var cases: [JObject] { files.flatMap(\.cases) }
    func open(id: String? = nil) throws -> LiveBook {
        try LiveBook(project: Array(start.text("project").utf8), photos: Array(start.text("photos").utf8), template: start.template(), id: id)
    }
}

/// A file as changes of a base (`LineBase` of the generator).
struct LineBase {
    private let whole: [UInt8], lines: [ArraySlice<UInt8>]
    init(_ text: String) {
        whole = Array(text.utf8)
        lines = whole.split(separator: 0x0A, omittingEmptySubsequences: false)
    }
    func without(_ line: String) -> [UInt8] { Array(lines.filter { !$0.elementsEqual(line.utf8) }.joined(separator: [0x0A])) }
    /// `null` is the base itself.
    func apply(_ delta: JSON?) throws -> [UInt8] {
        guard let items = delta?.array?.items else { return whole }
        var out: [ArraySlice<UInt8>] = []
        for item in items {
            if let line = item.string { out.append(ArraySlice(line.utf8)); continue }
            let range = try XCTUnwrap(item.array).items.compactMap(\.number).map { Int($0) }
            out += lines[range[0]..<range[0] + range[1]]
        }
        return Array(out.joined(separator: [0x0A]))
    }
}

/// What the TypeScript rules wrote, which is in one of the formats 1 to 7, as it is after the conversion: the rules of an edit are the same, and what a file looks like is not.
func converted(project: [UInt8]) throws -> [UInt8] { JSONText.file(LegacyConversion.converted(project: try XCTUnwrap(Record(parsing: project)), photos: Record()).project) }
func converted(photos: [UInt8]) throws -> [UInt8] { JSONText.file(LegacyConversion.converted(project: Record(), photos: try XCTUnwrap(Record(parsing: photos))).photos) }

func shown(_ value: JSON) -> String { String(decoding: JSONText.compact(Value(value)), as: UTF8.self) }
func texts(_ value: JSON?) -> [ExactString] { (value?.array?.strings ?? []).map(ExactString.init) }
/// Where two files part, for the message of a failed test.
func difference(_ made: [UInt8], _ expected: [UInt8]) -> String {
    let at = zip(made, expected).prefix { $0 == $1 }.count
    func near(_ bytes: [UInt8]) -> String { String(decoding: bytes.dropFirst(max(0, at - 60)).prefix(140), as: UTF8.self) }
    return "byte \(at) of \(expected.count):\n--- made\n\(near(made))\n--- expected\n\(near(expected))"
}
/// The bytes the generator lets the TypeScript rules draw, from the `start`th on.
func countedBytes(from start: Int) -> RandomBytes {
    final class Counter: @unchecked Sendable { var next: Int; init(_ next: Int) { self.next = next } }
    let counter = Counter(start)
    return RandomBytes { count in
        (0..<count).map { _ in defer { counter.next += 1 }; return UInt8(truncatingIfNeeded: (UInt32(truncatingIfNeeded: counter.next) &* 0x9e37_79b1) >> 16) }
    }
}

/// The operations of a batch as a page or an agent sends it.
func operations(_ batch: JSON) throws -> [EditOperation] {
    guard let items = batch.array?.items, case let records = items.compactMap(\.object), records.count == items.count else { throw NoRecords() }
    return records.map { EditOperation(Record($0)) }
}
/// It is no list of records, and nothing the rules can be given: who decodes a message refuses it.
struct NoRecords: Error {}
extension LiveBook {
    func applying(_ batch: JSON, limit: Int? = agentBatchLimit, random: RandomBytes = .system, originals: [ExactString: PhotoOriginal] = [:], makeID: () -> String = { UUID().uuidString.lowercased() }) throws -> LiveEdit {
        try applying(operations(batch), limit: limit, random: random, originals: originals, makeID: makeID)
    }
}
extension LiveSession {
    @discardableResult
    mutating func apply(_ batch: JSON, label: String = "Book edit", limit: Int? = LiveBook.agentBatchLimit, random: RandomBytes = .system, originals: [ExactString: PhotoOriginal] = [:],
                        makeID: () -> String = { UUID().uuidString.lowercased() }) throws -> LiveEdit {
        try apply(operations(batch), label: label, limit: limit, random: random, originals: originals, makeID: makeID)
    }
}
