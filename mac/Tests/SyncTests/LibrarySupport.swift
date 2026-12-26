import XCTest
import ImageFlowBookCore
@testable import ImageFlowLibrary
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule
import ImageFlowTemplateCompiler

/// The template library of one Mac, and what syncs it.
final class LibraryMac: @unchecked Sendable {
    let folder: URL, library: TemplateLibrary, store: WatchedStore
    /// The first lines of the templates that went to the Trash.
    let trashed = Locked<[String]>([]), hasNoTrash = Locked(false)
    var remote: SyncRemote, memory = LibrarySyncMemory()
    var record: URL { folder.appendingPathComponent("template-library-sync.json") }
    var root: URL { library.root }

    /// `builtIn`: the first line of a template that the app has.
    init(_ folder: URL, _ store: any SyncStore, builtIn: String? = nil) throws {
        self.folder = folder
        self.store = WatchedStore(store)
        remote = SyncRemote(self.store)
        var own: [TemplateLibrary.BuiltIn] = []
        if let builtIn {
            let place = folder.appendingPathComponent("app/\(builtIn.split(separator: " ")[0])/template")
            try Self.write(builtIn, to: place)
            own = [.init(folder: place, bookName: nil)]
        }
        library = TemplateLibrary(root: folder.appendingPathComponent("Templates"), builtIns: own, caches: folder.appendingPathComponent("caches"), version: "1", sdk: nil, patience: 0, trash: { [trashed, hasNoTrash] folder in
            if hasNoTrash.value { throw CocoaError(.featureUnsupported) }
            let line = Self.line(of: folder.appendingPathComponent("template"))
            trashed.change { $0.append(line) }
            try FileManager.default.removeItem(at: folder)
        }) { snapshot in
            let words = String(decoding: snapshot.files["index.tsx"] ?? Data(), as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
            if words[0] == "broken" { throw TemplateProblem("It is broken.") }
            return Self.answer(id: words[0], version: words[1])
        }
    }
    private static func answer(id: String, version: String) -> Data {
        let mm = { (value: Int) in #"{"value":\#(value),"unit":"mm"}"# }, edges = { (value: Int) in #"{"top":\#(mm(value)),"bottom":\#(mm(value)),"outside":\#(mm(value)),"binding":\#(mm(value))}"# }
        let format = #"{"label":"Square","trim":{"width":\#(mm(200)),"height":\#(mm(200))},"bleed":\#(edges(0)),"safe":\#(edges(10)),"structure":{"delivery":"pages","ends":"single-pages","# +
            #""pageCount":{"min":2,"max":20,"step":2}},"output":{"container":"pdf","colorSpace":"sRGB","transparency":"allow"}}"#
        return Data((#"{"defaultFormatId":"default","info":{"id":"\#(id)","version":"\#(version)","label":"\#(id)","network":["https://maps.example"],"parameters":{},"format":\#(format),"formatId":"default","# +
            #""formats":{},"spreads":{"story":{"label":"Story","span":"spread","parameters":{},"boxes":{},"elements":{}}},"openingSpreads":[]}}"#).utf8)
    }
    private static func write(_ text: String, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("fonts"), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent("index.tsx"))
        try Data("font".utf8).write(to: folder.appendingPathComponent("fonts/a.woff2"))
    }
    static func line(of folder: URL) -> String { String(decoding: (try? Data(contentsOf: folder.appendingPathComponent("index.tsx"))) ?? Data(), as: UTF8.self) }

    /// The user imports it: `travel 1.0.0 more`.
    func add(_ text: String) async throws {
        let source = folder.appendingPathComponent("source-" + UUID().uuidString)
        try Self.write(text, to: source)
        let result = await library.add(source) { _ in true }
        guard result.status == .imported || result.status == .replaced else { throw TemplateProblem("\(result.status)") }
        // Two changes are never stored in the same millisecond.
        try await Task.sleep(for: .milliseconds(3))
    }
    /// What the library has, by the names of the folders.
    var templates: [String: String] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") }
        return Dictionary(uniqueKeysWithValues: names.map { ($0, Self.line(of: root.appendingPathComponent($0 + "/template"))) })
    }
    var leftovers: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix(".") } }

    @discardableResult
    func sync(adopts: Bool = false) async throws -> LibrarySyncOutcome {
        var outcome = LibrarySyncOutcome()
        try await LibraryPass(library: library, remote: remote, record: record, adopts: adopts).run(&memory, &outcome)
        return outcome
    }
    /// The app ended, and starts again: all that is left is on the disk.
    func restart() {
        memory = LibrarySyncMemory()
        remote = SyncRemote(store)
        store.step = { _, _ in }
    }
}

func outcome(sent: [String] = [], taken: [String] = [], removed: [String] = [], lost: [String] = []) -> LibrarySyncOutcome {
    var outcome = LibrarySyncOutcome()
    (outcome.sent, outcome.taken, outcome.removed, outcome.lost) = (sent, taken, removed, lost)
    return outcome
}
extension SyncStore {
    func revisions() async throws -> [Int] { try await list(TemplateOperation.operations).compactMap { TemplateOperation.place(of: $0.key)?.revision }.sorted() }
}
