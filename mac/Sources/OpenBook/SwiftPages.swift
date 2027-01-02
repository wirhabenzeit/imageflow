import Foundation
import ImageFlowBook
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowPictures
import ImageFlowTemplateCompiler

extension Bundle {
    /// A file or folder that the build puts into the app: in `Contents/Resources` on a Mac, beside the program on an iPad.
    func appResource(_ path: String, isDirectory: Bool = false) -> URL {
        let resources = resourceURL ?? bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        return resources.appendingPathComponent(path, isDirectory: isDirectory).absoluteURL
    }
}

/// The pages of an open book as the app answers them: the book as it is now, made anew after each change.
@MainActor
public final class SwiftPages {
    /// What the pages of all books keep of their maps.
    private static let store = PageStore()
    public static let editor = Bundle.main.appResource("editor", isDirectory: true)

    /// Where the photos of a book that a check makes up are (`IMAGEFLOW_PREVIEW_CACHE` in a check).
    private let synthetic: URL

    public let server: BookPageServer
    /// The hidden pages in which the Book check, the print and what an agent asks for are drawn: `https` on a Mac, also where the book is shown by WebKit.
    public let host: HiddenPageHost
    /// Those of the previews.
    let previews: HiddenPageHost
    private let page: EditorPage
    let sites: ReachableSites
    let changing: PageAnswerFilter?
    /// Names the open book in the addresses of its photos.
    let scope = UUID().uuidString.lowercased()
    /// The sites the template may reach.
    public var network: [String] = [] { didSet { if network != oldValue { changes += 1 } } }
    /// The hidden pages that draw a whole book for a while: for a check, a PDF or an agent.
    public var jobs: Set<String> = []
    /// The user trusts the template no longer: these were made with its sites, and end (docs/decisions/0006).
    public func endJobs() { for page in jobs { host.close(page) } }
    /// Counts what the pages show besides the two files of the book: pictures, linked files, the template.
    public private(set) var changes = 0
    /// Those of them that brought other pictures or linked files only. An export, which fetches originals and so learns of them, has its own copies of the pictures; the files it compares.
    private var sourceChanges = 0

    private let queue: EditQueue, pictures: DocumentPictures?, template: BookTemplate
    /// What this Mac's sync record says of the book's photos.
    public var synced: (() async -> PageContent.Synced?)?
    private let own = OwnFiles()
    private var compiled: (file: URL, template: PageTemplate)?
    /// Of the last check with another template, while that goes on: it draws several books with it.
    private var drafted: URL?
    private weak var draftedTemplate: PageTemplate?
    /// The revisions the book has had since pages were made last, for whose pages an editor may ask.
    private var passed: [(number: Int, revision: String)] = []
    private var made: (number: Int, changes: Int, book: PageBook)?
    private var making = OneByOne()

    public init(_ queue: EditQueue, _ pictures: DocumentPictures?, _ template: BookTemplate, _ declarations: TemplatePages, _ sites: ReachableSites, _ host: HiddenPageHost, previews: HiddenPageHost? = nil, origins: PageOrigins = .current, changing: PageAnswerFilter? = nil, syntheticPhotos: URL) {
        self.changing = changing
        (self.queue, self.pictures, self.template, self.sites, self.host) = (queue, pictures, template, sites, host)
        self.previews = previews ?? host
        self.synthetic = syntheticPhotos
        host.sites = sites
        self.previews.sites = sites
        // The live page shows an edit, and asks for its pages, before they are made.
        server = BookPageServer(app: Self.editor, files: pictures?.libraries.pageFiles, store: Self.store, patience: .seconds(10), origins: origins, apart: .current)
        page = EditorPage(server, scope: scope) { [weak declarations] in
            guard let declarations else { throw BookError.closed }
            return try await declarations.answerForBook()
        }
    }
    public func end() {
        host.closeAll()
        previews.closeAll()
        server.close(scope: scope)
    }

    /// What the live page and its frames ask for.
    public var editor: @Sendable (String, HiddenPageUpload?) async -> HiddenPageResponse? {
        { [page, changing] url, upload in
            let answer = await page.answer(url, upload: upload.map { .init(type: $0.type, body: $0.data) }).map(HiddenPageResponse.init)
            return changing.map { $0(url, answer) } ?? answer
        }
    }
    /// The book is this one now.
    func passed(_ number: Int, _ revision: String) { passed.append((number, revision)) }

    /// Another picture, linked file or template is there.
    func changed(sourcesOnly: Bool = false) {
        changes += 1
        if sourcesOnly { sourceChanges += 1 }
    }
    private var otherChanges: Int { changes - sourceChanges }

    /// Why there are no pages: the template cannot be compiled, in words for the user.
    struct NoTemplate: LocalizedError { let errorDescription: String? }

    /// The book as it is now, whose pages are answered when this returns. One after the other: of two that ask at once the second gets the book of the first.
    func current() async throws -> PageBook {
        try await making.attempt { [weak self] in
            guard let self else { throw BookError.closed }
            return try await self.make()
        }.value
    }

    private func make() async throws -> PageBook {
        let changes = changes, content = try await content()
        if let made, made.number == content.number, made.changes == changes, content.template === compiled?.template { return made.book }
        let id = made?.number == content.number ? UUID().uuidString.lowercased() : content.book.revision.id, scope = scope, own = own, origins = server.origins
        let book = try await offMain { try PageBook(content, id: id, scope: scope, files: own, origins: origins) }
        let number = content.number
        server.add(book, alsoFor: passed.filter { $0.number <= number }.map(\.revision))
        passed.removeAll { $0.number <= number }
        made = (content.number, changes, book)
        return book
    }

    /// All that the pages of the book are made from.
    func content(template other: PageTemplate? = nil) async throws -> PageContent {
        let template: PageTemplate
        if let other { template = other } else { template = try await compiledTemplate() }
        let follower = await queue.current()
        let pictures = await pictures?.forPages() ?? [:], linked = await self.pictures?.linked() ?? [:]
        // Of the same book or a later one: an edit in between has everything made again.
        let sheets = try await queue.sheets().list.rows.map(\.id.text)
        var content = PageContent(book: follower.snapshot, pictures: pictures, linked: linked, template: template, network: network, sheets: sheets, number: follower.number)
        // Asked only where a photo is not here: the record names every photo of the book.
        if pictures.values.contains(where: { $0.report.state == .missing }) { content.synced = await synced?() }
        return content
    }
    /// All that one Book check says something of, which belongs together: nothing of it became another while the rest was read.
    struct CheckInputs { var content: PageContent, types: [CheckFinding], hasCover: Bool }
    /// `types`: what is wrong with the template's types, which can take a while. What was read before an edit, or before the template or a file became another, is read again.
    func checkInputs(_ types: () async -> [CheckFinding]) async throws -> CheckInputs {
        for _ in 0..<5 {
            await pictures?.keepUp()
            let changes = changes, content = try await content(), types = await types(), facts = try await queue.sheets().facts
            try Task.checkCancellation()
            if try await compiledTemplate() === content.template, await pictures?.linked() ?? [:] == content.linked, changes == self.changes, network == content.network,
               await queue.current().number == content.number { return CheckInputs(content: content, types: types, hasCover: facts.hasCover) }
        }
        throw Changed(errorDescription: "The book kept changing while it was prepared for the check. Check it again when that is done.")
    }
    /// The book that these are of, for one Book check. `end` it when that is done.
    func forCheck(_ inputs: CheckInputs) async throws -> (book: PageBook, end: () -> Void) {
        var content = inputs.content
        content.isForCheck = true
        return try await apart(content)
    }
    /// The book as it is now, for a check of an agent. `end` it when that is done.
    /// `other`: this book instead, with the pictures and the template of the open one. `fixture` marks a synthetic one, which has photos of its own.
    /// `template`: the file of a compiled one to draw it with. It may reach no other sites than that of the book.
    public func forCheck(_ other: BookSnapshot? = nil, fixture: Data? = nil, template: URL? = nil) async throws -> (book: PageBook, end: () -> Void) {
        var drawnWith: PageTemplate?
        if let template { drawnWith = try await drafted(template) }
        var content = try await content(template: drawnWith)
        content.isForCheck = true
        if let other { content.book = other }
        if let fixture {
            content.fixture = fixture
            content.pictures = try await SyntheticPhotos.all(in: synthetic)
        }
        return try await apart(content)
    }
    private func apart(_ all: PageContent) async throws -> (book: PageBook, end: () -> Void) {
        let scope = scope, own = own, origins = server.apart
        let book = try await offMain { try PageBook(all, id: UUID().uuidString.lowercased(), scope: scope, files: own, origins: origins) }
        server.add(book)
        return (book, { [server] in server.remove(book.id) })
    }
    /// The book as it is now, for one print: with the originals of its photos that can be had. `end` it when the PDF is made.
    public func forPrint(progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void) async throws -> PrintCopy {
        let folder = try Self.printFolder()
        do {
            let changes = otherChanges
            var content = try await content()
            let linked = await Self.held(content.linked, in: content.book.folder)
            let named = Self.photos(named: content.book.project, of: Set(content.pictures.keys))
            content.originals = await pictures?.printOriginals(of: named, into: folder, progress: progress)
                .mapValues { PageContent.Original($0.source, width: $0.width, height: $0.height) } ?? [:]
            try Task.checkCancellation()
            return try await copy(content, in: folder, changes, linked, Changed())
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
    /// Every photo whose ID is in the text of the book: those that are placed, with the few that only a caption or a parameter names.
    private static func photos(named project: Data, of ids: Set<String>) -> Set<String> {
        let words = project.split { byte in !(byte == 45 || byte == 95 || (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)) }
        return ids.intersection(words.lazy.map { String(decoding: $0, as: UTF8.self) })
    }

    /// The book as it is now, for one proof: with the pictures that the editor shows. `end` it when the PDF is made.
    public func forProof() async throws -> PrintCopy {
        let folder = try Self.printFolder()
        do {
            let changes = otherChanges
            var content = try await content()
            let linked = await Self.held(content.linked, in: content.book.folder)
            content.isForCheck = true
            return try await copy(content, in: folder, changes, linked, Changed(errorDescription: "The book changed while the proof was made. No proof was saved; export it again."))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
    private static func printFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-print-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    private func copy(_ content: PageContent, in folder: URL, _ changes: Int, _ linked: [String: String], _ changed: Changed) async throws -> PrintCopy {
        let scope = scope, own = own, origins = server.apart
        let book = try await offMain { try PageBook(content, id: UUID().uuidString.lowercased(), scope: scope, files: own, origins: origins) }
        server.add(book)
        return PrintCopy(pages: self, book: book, folder: folder, content, changes, linked, changed)
    }

    /// What a page shows of each of these linked texts and parameter files: what is in it, or in the copy that the book has of one that is away.
    private static func held(_ linked: [String: LinkedDocument], in folder: URL) async -> [String: String] {
        let copies = linked.values.contains { $0.digest == nil } ? await offMain { BookMirror.digests(in: folder) } : [:]
        return Dictionary(uniqueKeysWithValues: linked.map { key, file in (key, file.digest ?? "copy " + (copies[key] ?? "")) })
    }
    struct Changed: LocalizedError { var errorDescription: String? = "The book changed during export. No PDF was saved; export it again." }

    @MainActor
    public final class PrintCopy {
        public let book: PageBook
        /// The PostScript names of the template's fonts (`PrintedBook.finish`).
        public let fontNames: Set<String>
        /// How many photos are printed from their originals.
        public let originals: Int
        /// Goes with the copy.
        public let folder: URL
        private let pages: SwiftPages, number: Int, changes: Int, linked: [String: String], changed: Changed
        fileprivate init(pages: SwiftPages, book: PageBook, folder: URL, _ content: PageContent, _ changes: Int, _ linked: [String: String], _ changed: Changed) {
            (self.pages, self.book, self.folder, self.changes, self.linked, self.changed) = (pages, book, folder, changes, linked, changed)
            (number, fontNames, originals) = (content.number, content.template.fontNames, content.originals?.count ?? 0)
        }
        /// Throws when the book was changed since: the PDF would show another one than the window.
        public func checkIsCurrent() async throws {
            // What was written just before the print is often told of only after it has begun, and what is written during it after its end: what counts is whether the PDF has what the files hold.
            let unread = await pages.pictures?.readLinked() ?? [], now = await SwiftPages.held(pages.pictures?.linked() ?? [:], in: pages.queue.current().snapshot.folder)
            guard await pages.queue.current().number == number, pages.otherChanges == changes, unread.isEmpty, now == linked else { throw changed }
        }
        public func end() {
            pages.server.remove(book.id)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// The book is drawn with the template in this bundle.
    func isMade(_ book: PageBook, with file: URL) -> Bool { compiled?.file == file && compiled?.template === book.template }
    private func drafted(_ file: URL) async throws -> PageTemplate {
        if drafted == file, let draftedTemplate { return draftedTemplate }
        let read = try await Self.template(file)
        (drafted, draftedTemplate) = (file, read)
        return read
    }
    private static func template(_ file: URL) async throws -> PageTemplate {
        guard let read = await offMain({ PageTemplate(file: file) }) else { throw NoTemplate(errorDescription: "The compiled template cannot be read.") }
        return read
    }
    private func compiledTemplate() async throws -> PageTemplate {
        switch await template.current() {
        case .bundle(let file):
            if let compiled, compiled.file == file { return compiled.template }
            let read = try await Self.template(file)
            compiled = (file, read)
            LaunchClock.note("template read")
            return read
        case .fault(let error): throw NoTemplate(errorDescription: error.message)
        case .failure(let failure): throw NoTemplate(errorDescription: failure.localizedDescription)
        case .unavailable(let why): throw NoTemplate(errorDescription: why)
        }
    }
}
