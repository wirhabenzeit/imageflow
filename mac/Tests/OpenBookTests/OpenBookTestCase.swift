import CoreGraphics
import Foundation
@testable import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowEditing
import ImageFlowOpenBook
@testable import ImageFlowTemplateCompiler
import XCTest

/// A book that is open without a window, a compiler or a browser, as on an iPad: it has the template as it was compiled elsewhere.
@MainActor
class OpenBookTestCase: XCTestCase {
    private(set) var work = URL(fileURLWithPath: "/"), sessions: [BookSession] = [], hosts: [BookEditing] = []
    var folder: URL { work.appendingPathComponent("Book.imageflow", isDirectory: true) }
    private var editor: URL { work.appendingPathComponent("editor", isDirectory: true) }
    var builtIn: URL { work.appendingPathComponent("built in", isDirectory: true) }

    /// The book `lists` of the edit goldens: `empty`, `full`, `pages` and `half` (each two pages), `old` and `dropped`, with the layouts `wide` and `page`, which have the photo box `hero`,
    /// the text box `body` and the photo set `strip`.
    override func setUp() async throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-placement-" + UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
        let golden = try Self.golden(), template = folder.appendingPathComponent("template", isDirectory: true)
        for place in [template, builtIn, editor, folder.appendingPathComponent("texts", isDirectory: true)] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        let book = try XCTUnwrap(LegacyConversion.files(project: Array(XCTUnwrap(golden.string("savedProject") ?? golden.string("project")).utf8), photos: Array(XCTUnwrap(golden.string("savedPhotos") ?? golden.string("photos")).utf8)))
        try Data(book.project).write(to: folder.appendingPathComponent("project.json"))
        try Data(book.photos).write(to: folder.appendingPathComponent("photos.json"))
        try Self.writePages(to: editor)
        try Data("export default {};\n".utf8).write(to: template.appendingPathComponent("index.tsx"))
        for text in ["arrival", "notebook", "return"] { try Data("A text.\n".utf8).write(to: folder.appendingPathComponent("texts/" + text + ".md")) }
        let hash = try XCTUnwrap(TemplateSnapshot(folder: template).templateHash), bundle = TemplateBundle(files: ["template.js": Data("compiled elsewhere".utf8)], urls: [:], pictureScopes: [:], warnings: [])
        try bundle.encoded(templateHash: hash, compiler: "a Mac’s").write(to: builtIn.appendingPathComponent(hash + ".templatebundle"))
    }
    /// As mac/web/build.mjs leaves them, without anything in them.
    static func writePages(to folder: URL) throws {
        let pages = BuiltPage.allCases.map(\.rawValue)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("assets"), withIntermediateDirectories: true)
        for page in pages { for file in [page + ".html", "assets/\(page)-1.js"] { try Data().write(to: folder.appendingPathComponent(file)) } }
        let list = ["pages": Dictionary(uniqueKeysWithValues: pages.map { ($0, ["document": $0 + ".html", "files": ["assets/\($0)-1.js"]] as [String: Any]) })]
        try JSONSerialization.data(withJSONObject: list).write(to: folder.appendingPathComponent("pages.json"))
    }
    override func tearDown() async throws {
        for host in hosts { host.end() }
        for session in sessions { await session.abandon(within: 5) }
        (hosts, sessions) = ([], [])
        try FileManager.default.removeItem(at: work)
    }

    private static func golden() throws -> Record {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BookCoreTests/Fixtures/edits/lists/book.json")
        return try XCTUnwrap(Value(parsing: Data(contentsOf: file)).record)
    }
    /// What the page of the template says that it declares.
    static func declarations() throws -> String {
        let template = try XCTUnwrap(golden()["template"]?.record)
        return String(decoding: JSONText.compact(.record(Record(["info": .record(template), "defaultFormatId": template["formatId"]]))), as: UTF8.self)
    }
    /// Before `open`: the book as ImageFlow 1.1 has it. Returns its two manifests.
    @discardableResult
    func makeLegacy() throws -> [Data] {
        let golden = try Self.golden(), files = try ["project", "photos"].map { name in Data(try XCTUnwrap(golden.string("saved" + name.capitalized) ?? golden.string(name)).utf8) }
        for (name, contents) in zip(["project.json", "photos.json"], files) { try contents.write(to: folder.appendingPathComponent(name)) }
        return files
    }
    /// `pages`: what draws the book for its jobs, where a test is about these.
    func open(pages: (any HiddenPageHost)? = nil) async throws -> BookEditing {
        let template = try XCTUnwrap(Self.golden()["template"]?.record)
        let declared = try DefaultFormatDeclarations(Template(json: JSONText.compact(.record(template))), defaultFormatID: XCTUnwrap(template.string("formatId")))
        let rules = SwiftBookRules(template: declared), pages = pages ?? NoPages()
        let session = try await BookSession.open(folder, locations: BookLocations(books: work.appendingPathComponent("state", isDirectory: true)), rules: rules, outsideChanges: .reportedByHost, saving: .onRequest)
        sessions.append(session)
        let compiled = BookTemplate(session, compiler: nil, cache: TemplateBundleCache(folder: work.appendingPathComponent("cache", isDirectory: true)), builtIn: builtIn)
        let editing = BookEditing(session, BookParts(rules: rules, declarations: TemplatePages(pages, editor: editor), pages: pages), template: compiled,
                                  syntheticPhotos: work.appendingPathComponent("synthetic", isDirectory: true), isCopy: false, pictures: nil, facts: nil)
        hosts.append(editing)
        return editing
    }

    func book(_ editing: BookEditing) async throws -> LiveBook { try await editing.queue.book().book }
    /// Another program, or sync, gives the book other spreads: the session takes them in without the queue.
    func changeOutside(_ editing: BookEditing, _ change: (inout [[String: Any]]) -> Void) async throws {
        let file = folder.appendingPathComponent("project.json"), before = await editing.session.current.snapshot.revision
        var project = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]), spreads = try XCTUnwrap(project["spreads"] as? [[String: Any]])
        change(&spreads)
        project["spreads"] = spreads
        try JSONSerialization.data(withJSONObject: project).write(to: file, options: .atomic)
        await editing.session.checkOutside()
        let after = await editing.session.current.snapshot.revision
        XCTAssertNotEqual(before, after, "the change from outside was taken in")
    }
}

extension BookEditing {
    /// A window of the book that has this open.
    func observe(settling settlePage: @escaping () async -> String?) -> ObservationToken {
        var window = BookParticipant()
        window.settlePage = settlePage
        return observe(as: window) { _ in }
    }
}

/// A host without a browser. Tests of compiled templates can supply the declarations that a working page would return.
@MainActor
final class NoPages: HiddenPageHost {
    private let declarations: String?
    init(declarations: String? = nil) { self.declarations = declarations }
    var printFolder: String?, sites: ReachableSites?
    private let none = HiddenPageReply(failure: "unavailable", message: "There is no browser.")
    func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply {
        guard let declarations, request.url.hasSuffix("?view=declarations") else { return none }
        return HiddenPageReply(value: declarations)
    }
    func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply { none }
    func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply { none }
    func close(_ page: String) {}
    func openView(_ page: String, url: String, network: [String], viewport: CGSize, scale: Double, load: @escaping HiddenPageLoad, answer: HiddenPageAnswer?) -> HiddenView? { nil }
    func closeAll() {}
    func record() async -> [String: Any] { [:] }
}
