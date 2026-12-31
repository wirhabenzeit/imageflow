// An open book: the shared session, rules, edit queue, pictures and pages, put together as mac/Sources/App/BookEditing.swift does it.
import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowBookRules
import ImageFlowBookTemplate
import ImageFlowEditing
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowPictures
import ImageFlowTemplateCompiler
import Observation

private final class NoPhotos: PhotosSource {
    let status = "denied"
    func requestAccess() async -> String { status }
    func cloudIdentifiers(_ locals: [String]) async throws -> [String?] { locals.map { _ in nil } }
    func localIdentifiers(_ clouds: [String]) async throws -> [String?] { clouds.map { _ in nil } }
    func rows(_ locals: [String]) async throws -> [PhotosRow?] { locals.map { _ in nil } }
    func image(local: String, file: URL, full: Bool, progress: @escaping @Sendable () -> Void) async throws { throw PhotosSourceFailure(message: "none") }
    func track(_ locals: [String]) {}
    func subscribe(_ listener: @escaping @Sendable (PhotosSourceChange) -> Void) -> PictureWatch { PictureWatch {} }
}

@MainActor @Observable
final class SpikeBook {
    let name: String, session: BookSession, queue: EditQueue, pages: SwiftPages, drawings: LocalDrawings
    @ObservationIgnored private let template: BookTemplate
    @ObservationIgnored private let declarations: TemplatePages
    @ObservationIgnored private let sites: BookSites
    @ObservationIgnored private let pictures: DocumentPictures
    @ObservationIgnored private(set) var editor: EditorView!
    @ObservationIgnored private(set) var channel = PageChannel()
    private(set) var sheets: [String] = []
    private(set) var shown: String?
    private(set) var bar: EditBarReport?
    private(set) var editing: PageEditing?
    private(set) var history = BookHistoryState(undo: nil, redo: nil)
    private(set) var menu: AppAsksShowMenu?
    var aspect = 1.5
    /// What the page told and asked, for spike.mjs.
    @ObservationIgnored var events: [String] = []
    @ObservationIgnored var times: [String: Double] = [:]
    @ObservationIgnored private var latest: FollowerBook?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var observing: ObservationToken?
    @ObservationIgnored private var delivered = 0

    /// Where hidden pages are opened, and what shows the live page in place of `EditorView`: for the comparison with CEF (engines/).
    static var hiddenPages: @MainActor () -> any HiddenPageHost = { WebKitHiddenPages() }
    static var makeLive: (@MainActor (SpikeBook, ReachableSites) -> Void)?

    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("spike", isDirectory: true)
    static let bundled = Bundle.main.resourceURL!
    private static let libraries: PictureLibraries = {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        return try! PictureLibraries(.init(userData: support, staging: staging, version: "spike", looksUpPlaces: false), photos: NoPhotos())
    }()

    private init(_ name: String, _ session: BookSession, _ rules: SwiftBookRules, _ declarations: TemplatePages, _ host: any HiddenPageHost, facts: Data?) {
        (self.name, self.session, self.declarations) = (name, session, declarations)
        queue = EditQueue(session, rules: rules)
        pictures = DocumentPictures(session, queue, facts: facts, libraries: Self.libraries)
        // No compiler: as an iPad, it has only what a Mac compiled.
        template = BookTemplate(session, compiler: nil, cache: TemplateBundleCache(folder: Self.support.appendingPathComponent("templates")), builtIn: Self.bundled.appendingPathComponent("templates"))
        declarations.begin(session, template, rules)
        sites = BookSites(session, declarations)
        pages = SwiftPages(queue, pictures, template, declarations, sites.reachable, host, syntheticPhotos: Self.support.appendingPathComponent("synthetic"))
        drawings = LocalDrawings(session: session, queue: queue, declarations: declarations, sites: sites, template: template, pictures: pictures, pages: pages)
    }

    static func open(_ name: String, viewport: Bool, wall: Bool) async throws -> SpikeBook {
        let begun = Date(), folder = support.appendingPathComponent("open/\(UUID().uuidString)/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: bundled.appendingPathComponent("books/" + name), to: folder)
        let declarations = TemplatePages(hiddenPages()), rules = SwiftBookRules(template: declarations)
        // The rules ask for the declarations while the session is made, and get them once `begin` names the session.
        // The book is a copy in the spike's own folder, which no other program changes: the spike has nothing to report. An app would listen, and call `checkOutside()`.
        let session = try await BookSession.open(folder, locations: BookLocations(books: support.appendingPathComponent("books")), rules: rules, outsideChanges: .reportedByHost)
        let book = SpikeBook(name, session, rules, declarations, hiddenPages(), facts: await DocumentPictures.facts(in: folder))
        func note(_ step: String) { book.times[step] = Date().timeIntervalSince(begun) * 1000 }
        note("session")
        var observer = DrawingObserver()
        observer.onProblem = { [weak book] in book?.events.append("problem " + $0) }
        book.observing = book.drawings.observe(observer)
        try await book.drawings.open()
        note("drawable")
        book.sheets = try await book.queue.sheets().list.rows.map(\.id.text)
        book.connect()
        if let makeLive { makeLive(book, book.sites.reachable); return book }
        book.editor = EditorView(channel: book.channel, wall: wall ? try await Wall.rules() : nil, viewport: viewport, answer: book.pages.editor)
        return book
    }
    func end() {
        for task in tasks { task.cancel() }
        channel.close(); drawings.stop(); pictures.close(); pages.end(); declarations.end(); sites.end()
        editor?.web.removeFromSuperview()
        Task { [template, session] in await template.end(); _ = try? await session.save(within: 5) }
    }

    func show(_ sheet: String) async throws -> Double {
        if let editor, editor.web.url == nil { editor.load() }
        let begun = Date()
        shown = sheet
        _ = try await channel.request(PageAsksOpenSheet(spread: sheet, page: nil), timeout: .seconds(30), mustGo: true)
        return Date().timeIntervalSince(begun) * 1000
    }
    func finish() async throws { _ = try await channel.request(PageAsksFinishEditing(), timeout: .seconds(10), mustGo: true) }
    func act(_ name: String, _ payload: [String: ParameterValue]? = nil) async throws { _ = try await channel.request(PageAsksEditBarAction(name: name, payload: payload), mustGo: true) }
    func undo() async { note("undo \(await queue.request(EditRequest(basedOn: latest?.revision ?? BookRevision(id: ""), edit: .undo, ifStale: .apply)))".prefix(60).description) }
    func note(_ text: String) { events.append(text) }

    private func connect() {
        channel.onChange = { [weak self] in self?.note("connected \($0)") }
        channel.observe(PageEventEditBar.self) { [weak self] in self?.bar = $0; if $0.kind == "text" { self?.editor?.focusText() }; self?.note("editBar \($0.kind) \($0.zoom.map { String($0) } ?? "")") }
        channel.observe(PageEventEditing.self) { [weak self] in if self?.editing?.label == "text editor", !$0.active { self?.editor?.endText() }; self?.editing = $0.active ? $0 : nil; self?.note("editing \($0.active) \($0.label ?? "")") }
        channel.observe(PageEventSelection.self) { [weak self] in self?.note("selection \($0.spread) \($0.page ?? "")") }
        channel.observe(PageEventCarrying.self) { [weak self] in self?.note("carrying \($0.active) \($0.box ?? "")") }
        channel.observe(PageEventTyping.self) { [weak self] in self?.note("typing \($0.active)") }
        channel.answer(AppAsksRequestEdit.self) { [weak self] in await self?.edit($0) ?? PageEditAnswer(outcome: "refused", message: "closed") }
        channel.answer(AppAsksShowMenu.self) { [weak self] in self?.note("menu \($0.items.count) \($0.items.prefix(6).map { String(describing: $0).prefix(80) })"); self?.menu = $0; return PageMenuChoice() }
        channel.answer(AppAsksShowNotice.self) { [weak self] in self?.note("notice " + $0.text); return PageActionResult(ok: true) }
        channel.answer(AppAsksArrowKey.self) { [weak self] ask in
            self?.note("arrow " + ask.key)
            guard let self, let at = sheets.firstIndex(of: shown ?? ""), let step = ["left": -1, "up": -1, "right": 1, "down": 1][ask.key], sheets.indices.contains(at + step) else { return PageActionResult(ok: false) }
            Task { _ = try? await self.show(self.sheets[at + step]) }
            return PageActionResult(ok: true)
        }
        channel.answer(AppAsksSpreadCommand.self) { [weak self] in self?.note("command " + $0.command); return PageActionResult(ok: false) }
        channel.answer(AppAsksCanvasInfo.self) { _ in PageActionResult(ok: true) }
        channel.answer(AppAsksPing.self) { PagePong(text: $0.length.map { String(repeating: "x", count: $0) } ?? $0.text) }
        drawings.pageHas = { [weak self] number in
            while let self, delivered < number { try? await Task.sleep(for: .milliseconds(5)) }
        }
        drawings.onBook = { [weak self] in self?.channel.post(AppEventBookChanged.self, $0) }
        tasks.append(Task { [weak self, books = queue.follow()] in for await book in books { await self?.follow(book) } })
    }
    private func edit(_ request: AppAsksRequestEdit) async -> PageEditAnswer {
        guard case .array(let list)? = try? JSONParser.parse(request.operations), let rule = EditRequest.StaleRule(request) else { return PageEditAnswer(outcome: "refused", message: "unreadable") }
        note("edit \(request.label ?? "") \(request.operations.prefix(300))")
        let operations = list.items.map { EditOperation(Record($0.object ?? JObject([]))) }
        switch await queue.request(EditRequest(operationID: OperationID(request.operationId), basedOn: BookRevision(id: request.basedOn), edit: .operations(operations), label: request.label, ifStale: rule)) {
        case .applied(let applied):
            while delivered < applied.follower.number { try? await Task.sleep(for: .milliseconds(2)) }
            return PageEditAnswer(outcome: "applied", label: applied.history.undo)
        case .unchanged: return PageEditAnswer(outcome: "unchanged")
        case .refused(let refusal):
            note("refused " + refusal.message)
            return PageEditAnswer(outcome: "refused", code: refusal.code, message: refusal.message)
        }
    }
    private func follow(_ book: FollowerBook) async {
        let before = latest
        latest = book
        history = book.history
        defer { delivered = book.number }
        guard let before, before.revision != book.revision, !book.needsReload, channel.isConnected, let difference = await queue.difference(from: before, to: book) else { return }
        let begun = Date()
        let answer = try? await channel.request(PageAsksApplyChange(from: before.revision.id, to: book.revision.id, order: book.number, change: difference.change, undo: book.history.undo, redo: book.history.redo),
                                                timeout: .seconds(3), mustGo: true)
        note("applied \(answer?.taken == true) \(Int(Date().timeIntervalSince(begun) * 1000)) ms")
    }
    var project: Data { get async { await session.current.snapshot.project } }
}
