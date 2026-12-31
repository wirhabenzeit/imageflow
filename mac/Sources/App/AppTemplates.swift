import AppKit
import CryptoKit
import ImageFlowBook
import ImageFlowBookPages
import ImageFlowBookRules
import ImageFlowLibrary
import ImageFlowOpenBook
import ImageFlowSyncSetup
import ImageFlowTemplateCompiler

/// The templates that new books are made from: the library beside the app's settings, where the Electron app has it too, with what only the app can do for it: load a template to hear what it
/// declares, and draw a picture of one that brings none.
@MainActor
final class AppTemplates {
    let library: TemplateLibrary, trust: LibraryTrust
    /// nil until they have been read for the first time.
    private(set) var templates: [LibraryTemplate]?
    private var listeners: [() -> Void] = []
    private let engine: any EditorEngine
    private var reading: Task<Void, Never>?, drawing: Task<Void, Never>?
    /// The templates, by their hashes and the sites they could reach, that a picture was tried of.
    private var tried: Set<[String]> = []

    private static let resources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)

    init(_ settings: URL, engine: any EditorEngine) {
        self.engine = engine
        trust = LibraryTrust(file: settings.appendingPathComponent("template-trust.json"))
        let host = engine.makeHiddenPages(), isCheck = BookJobs.automated, trash = settings.appendingPathComponent("Trash", isDirectory: true)
        library = TemplateLibrary(root: settings.appendingPathComponent("Templates", isDirectory: true), builtIns: Self.builtIns(), caches: PreviewCache.folder("template-library", ofTests: "template-library"),
                                  version: Self.reader, sdk: .inApp(), trash: { folder in
            guard isCheck else { return try FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
            // Not the user's.
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: folder, to: trash.appendingPathComponent(folder.lastPathComponent + "-" + UUID().uuidString))
        }, probe: { template in
            try await TemplatePages.probe(template, in: host, compiler: EsbuildTemplateCompiler.inApp(),
                                          cache: TemplateBundleCache(folder: PreviewCache.folder("templates", ofTests: "templates")))
        })
        Task { [weak self, library] in await library.onChange { Task { @MainActor in self?.look() } } }
    }

    /// `bundle.sh` puts them into the app.
    private static func builtIns() -> [TemplateLibrary.BuiltIn] {
        struct Starter: Decodable { let folder: String, defaultName: String }
        let folder = resources.appendingPathComponent("starters", isDirectory: true)
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("starters.json")), let starters = try? JSONDecoder().decode([Starter].self, from: data) else { return [] }
        return starters.map { .init(folder: folder.appendingPathComponent($0.folder + "/template", isDirectory: true), bookName: $0.defaultName) }
    }
    /// Names what loads a template: the page of the editor, whose file names the scripts with their hashes, and the compiler.
    private static var reader: String {
        let page = (try? Data(contentsOf: resources.appendingPathComponent("editor/index.html"))) ?? Data()
        return SHA256.hash(data: page + Data(EsbuildTemplateCompiler.inApp().fingerprint.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func onChange(_ listener: @escaping () -> Void) { listeners.append(listener) }

    /// Reads the library, which another app may have changed. The first time takes as long as the templates take to load.
    func look() {
        let before = reading
        reading = Task {
            await before?.value
            await read()
        }
    }
    /// The templates as they are now.
    func current() async -> [LibraryTemplate] {
        look()
        await reading?.value
        return templates ?? []
    }
    private func read() async {
        let now = await library.templates()
        guard now != templates else { return }
        templates = now
        for listener in listeners { listener() }
        draw()
    }

    // MARK: Trust

    /// The sites that a book made from this template may reach without the user being asked again: all that it declares, or nil where the user is to be asked.
    func trusted(_ template: LibraryTemplate) -> [String]? {
        trust.sites(of: template, isOwn: BookSites.isOwn(template.hash))
    }
    /// Allow network access, or no longer. It is about the books that are made from now on.
    func allow(_ isAllowed: Bool, _ template: LibraryTemplate) throws {
        if isAllowed { try trust.allow(template.network, hash: template.hash, id: template.id, version: template.version) } else { try trust.revoke(template.hash) }
        for listener in listeners { listener() }
        draw()
    }

    // MARK: Pictures

    /// Draws those that have none, one after the other. One that may not reach its sites is drawn when it may: without them its picture would lack something.
    private func draw() {
        let before = drawing
        drawing = Task {
            await before?.value
            for template in templates ?? [] {
                guard let sites = trust.sitesToDraw(template, isOwn: BookSites.isOwn(template.hash)), tried.insert([template.hash] + sites).inserted else { continue }
                do { if let picture = try await picture(of: template, reaching: sites) { await library.keep(picture, of: template) } } catch {
                    Logs.failed("A picture of the template \(template.id) could not be drawn", error)
                }
            }
        }
    }

    /// The first spread that a new book of it has, as a JPEG. Of this very version, whose sites these are: the library may have another by now, whose were not allowed.
    private func picture(of template: LibraryTemplate, reaching sites: [String]) async throws -> Data? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-template-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let place = folder.appendingPathComponent("Template.imageflow", isDirectory: true), locations = BookLocations(books: folder.appendingPathComponent("state", isDirectory: true))
        let start = try await library.book(from: template.id, hash: template.hash, title: template.label, withOpeningSpreads: true)
        try await NewBook(documents: start.documents, files: start.files).write(to: place, locations: locations)
        let compiled = try await TemplatePages.compiled(start.source, compiler: EsbuildTemplateCompiler.inApp(),
                                                        cache: TemplateBundleCache(folder: PreviewCache.folder("templates", ofTests: "templates")))
        guard let drawn = await Task.detached(operation: { PageTemplate(file: compiled) }).value else { return nil }
        let parts = BookParts(engine), session = try await BookSession.open(place, locations: locations, rules: parts.rules, outsideChanges: .watched, access: .readOnly)
        let book = await session.current.snapshot
        struct Project: Decodable { struct Spread: Decodable { let id: String }; let spreads: [Spread] }
        let sheets = try JSONDecoder().decode(Project.self, from: book.project).spreads.map(\.id)
        guard let first = sheets.first else { return nil }
        let content = PageContent(book: book, pictures: [:], linked: [:], template: drawn, network: sites, sheets: sheets, number: 0)
        let page = try await Task.detached { try PageBook(content, id: UUID().uuidString.lowercased(), scope: UUID().uuidString.lowercased(), files: OwnFiles()) }.value
        let source = TemplatePictures(parts.pages, page), window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let renderer = try await engine.makePreviewRenderer(window: window, source: source)
        let result: Result<SheetPreview, Error>
        do { result = .success(try await renderer.sheet(url: BookPageServer.origin + "/render/\(page.id)?view=sheet&spread=\(first)", pixelWidth: 1200, waitForPictures: true)) } catch { result = .failure(error) }
        await renderer.close()
        parts.pages.closeAll()
        await session.close(within: 1)
        let preview = try result.get()
        // It would lack what is still being drawn, and be kept.
        guard preview.pictures == .drawn else { return nil }
        let file = folder.appendingPathComponent("picture.png")
        try preview.png.write(to: file)
        return await Task.detached { CoverPicture.jpeg(of: file, rightHalf: false) }.value
    }
}

/// Answers the page that draws the picture of a template.
@MainActor
private final class TemplatePictures: PreviewSource {
    let pages: HiddenPageHost
    private let book: PageBook, server = BookPageServer(app: SwiftPages.editor, files: nil, store: PageStore(limit: 64 << 20))
    init(_ pages: HiddenPageHost, _ book: PageBook) {
        (self.pages, self.book) = (pages, book)
        server.add(book)
    }
    var session: (base: URL, cookieName: String, secret: String)? { nil }
    func prepare(_ page: String, _ url: String) async throws -> (url: String, network: [String]) { (url, book.network) }
    func load(_ page: String, _ url: String, _ upload: HiddenPageUpload?) async throws -> HiddenPageResponse {
        guard let response = await server.answer(url, upload: upload.map { .init(type: $0.type, body: $0.data) }) else { throw EditorError("The page has no such resource.") }
        return HiddenPageResponse(response)
    }
    var answer: HiddenPageAnswer? { nil }
    func release(_ page: String) {}
}

/// What `TemplateSync` needs of it: the library, and the templates as they have been read.
extension AppTemplates: TemplateLibrarySource {}
