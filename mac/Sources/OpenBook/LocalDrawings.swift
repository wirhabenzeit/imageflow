import Foundation
import ImageFlowBook
import ImageFlowBookPages
import ImageFlowBookTemplate
import ImageFlowEditing
import ImageFlowPageChannel
import ImageFlowPictures
import ImageFlowTemplateCompiler

/// What a window is told of the drawings of its book (`LocalDrawings.observe`).
@MainActor
public struct DrawingObserver {
    public var onDrawing: ((ShownDrawing) -> Void)?
    /// The tiles of the layout picker can be drawn from the book as it is.
    public var onTiles: (() -> Void)?
    /// Why the book is not drawn as it is, for the user.
    public var onProblem: ((String) -> Void)?
    /// The book is drawn again after `onProblem` had this to say of it: a broken template that is mended.
    public var onMended: ((String) -> Void)?

    public init() {}
}

/// The drawings of the book the app edits: after each change of it, or of what else its pages show, it has new pages made (`SwiftPages`) and tells the window where
/// each sheet is drawn, and the live page that there is another book. The page hears of an edit before that, by itself (`BookEditing`).
@MainActor
public final class LocalDrawings {
    private let observers = Observers<DrawingObserver>()
    /// Attaches a window. Each is told of every drawing, until its token is cancelled or gone.
    public func observe(_ observer: DrawingObserver) -> ObservationToken {
        // What the others were told before this one came still holds.
        if let refused { observer.onProblem?(refused) }
        return observers.add(observer)
    }
    /// The newest drawing.
    public private(set) var drawing: ShownDrawing?
    /// The live page is to have this book, unless it has it already.
    public var onBook: ((AppBookChanged) -> Void)?
    /// Returns when the page has been told of this book. A whole book that came before the change itself would load the page again, and take the open crop and
    /// the edits that wait in the page with it.
    public var pageHas: ((_ number: Int) async -> Void)?

    private let session: BookSession, queue: EditQueue, declarations: TemplatePages, sites: BookSites, template: BookTemplate, pictures: DocumentPictures?, pages: SwiftPages
    private var following: [Task<Void, Never>] = []
    private var isOpen = false, isEnded = false
    /// The last book that was heard of, and the one that is drawn.
    private var heard = 0, book: PageBook?
    private var isMaking = false, isDue = false, isTold = false
    private var refused: String?, failure: String?
    private var waiting: [(number: Int, answer: CheckedContinuation<Void, Never>)] = []
    /// How often the pages were given something that is not in the book: pictures, linked files, a template, the sites it may reach.
    public private(set) var loads: Int = 0
    /// Why the types of the template are not checked, once the log says so.
    private var noTypes: String?

    public init(session: BookSession, queue: EditQueue, declarations: TemplatePages, sites: BookSites, template: BookTemplate, pictures: DocumentPictures?, pages: SwiftPages) {
        (self.session, self.queue, self.declarations, self.sites, self.template, self.pictures, self.pages) = (session, queue, declarations, sites, template, pictures, pages)
        sites.onChange = { [weak self] in
            guard let self else { return }
            // What it may reach no longer holds for the next page already, before the book is drawn again.
            self.pages.network.removeAll { !self.sites.allowed.contains($0) }
            look()
        }
        pictures?.onChange = { [weak self] in self?.picturesChanged($0) }
        pictures?.onLinkedChange = { [weak self] keys in
            let ids = Set(keys.map { String($0.split(separator: ":", maxSplits: 1).last ?? "") })
            self?.changedPictures.linked.formUnion(ids)
            self?.picturesChanged(ids)
        }
    }

    // MARK: Opening

    private var opening: Task<Void, Error>?
    /// Draws the book for the first time, for all of its windows. Throws why that cannot be; another change of the book may mend it, so it can be asked for again. One that comes when the book is drawn
    /// has `drawing` at once.
    public func open() async throws {
        guard !isOpen else { return }
        let task = opening ?? Task { try await openFirst() }
        opening = task
        defer { if opening == task { opening = nil } }
        try await task.value
    }
    private func openFirst() async throws {
        let books = queue.follow()
        guard let first = await books.next() else { throw BookError.closed }
        heard = first.number
        LaunchClock.note("book asked for")
        await pictures?.firstAnswer()
        LaunchClock.note("pictures known")
        // A page that asks for a site before the app knows that it may would show that it cannot.
        await sites.look()
        LaunchClock.note("sites decided")
        guard !isEnded else { throw CancellationError() }
        pages.network = sites.allowed
        let book = try await pages.current()
        LaunchClock.note("pages made")
        guard !isEnded else { throw CancellationError() }
        isOpen = true
        loads += 1
        take(book)
        listen(to: books)
        lookAtTemplate()
        look()
    }
    /// The book is closed.
    public func stop() {
        (isOpen, isEnded) = (false, true)
        for task in following { task.cancel() }
        following = []
        observers.removeAll()
        settle()
    }

    private func listen(to books: FollowerBooks) {
        let session = session
        following = [
            Task { [weak self] in
                while !Task.isCancelled, let book = await books.next() {
                    guard let self, !Task.isCancelled else { return }
                    heard = book.number
                    pages.passed(book.number, book.revision.id)
                    look()
                }
            },
            Task { [weak self] in
                for await event in session.events {
                    guard let self, !Task.isCancelled else { return }
                    switch event {
                    case .moved, .found:
                        pages.changed()
                        look()
                    default: break
                    }
                }
            },
        ]
    }

    // MARK: Drawing

    /// The template that the declarations are of is another one: what it is drawn with has changed too.
    public func templateChanged() {
        pages.changed()
        look()
    }
    private func look() {
        isDue = true
        guard isOpen, !isMaking else { return }
        isMaking = true
        Task {
            while isDue, isOpen {
                isDue = false
                await draw()
            }
            isMaking = false
            settle()
            observers.each { $0.onTiles?() }
        }
    }
    private func draw() async {
        await sites.look()
        pages.network = sites.allowed
        let next: PageBook
        do { next = try await pages.current() } catch {
            guard isOpen else { return }
            failure = error.localizedDescription
            // The one that waits is drawn first.
            if !isDue { refuse(error.localizedDescription) }
            return settle()
        }
        failure = nil
        await pageHas?(next.number)
        guard isOpen, let before = book, next !== before else { return }
        let isOther = !next.hasTemplate(of: before) || next.network != before.network
        var redraw: Set<String>? = isOther ? nil : []
        // A source that is reached again, or cannot be reached now, mostly looks as before.
        let shown = changedPictures.shown.filter { isOther || !next.draws(photo: $0, as: before) || changedPictures.linked.contains($0) }
        if !isOther, !shown.isEmpty { redraw = await Self.sheets(of: next, naming: shown) }
        (changedPictures.shown, changedPictures.linked) = ([], [])
        if isOther { loads += 1 }
        guard isOpen else { return }
        take(next, isEdit: next.number > before.number && shown.isEmpty, redraw: redraw)
        if isOther || refused != nil { lookAtTemplate() }
        onBook?(AppBookChanged(id: next.id, order: next.number))
        if let drawing { observers.each { $0.onDrawing?(drawing) } }
        settle()
    }
    private func take(_ book: PageBook, isEdit: Bool = false, redraw: Set<String>? = nil) {
        self.book = book
        drawing = ShownDrawing(number: book.number, id: book.id, previews: Dictionary(book.sheets.map { ($0, Self.url(pages.server.origins, book.id, [("view", "sheet"), ("spread", $0)])) }) { first, _ in first },
                               followsEdit: isEdit, redraw: redraw)
    }
    private static func url(_ origins: PageOrigins, _ id: String, _ query: [(String, String?)]) -> String {
        var url = URLComponents(string: origins.render + "/render/" + id)!
        url.queryItems = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        return url.string!
    }
    /// The sheets whose own settings name one of these photos, texts or files; nil, which is all of them, if the book names one elsewhere. Not on the main thread.
    nonisolated private static func sheets(of book: PageBook, naming ids: Set<String>) async -> Set<String>? {
        guard var project = (try? JSONSerialization.jsonObject(with: book.project)) as? [String: Any] else { return nil }
        func names(_ value: Any) -> Bool {
            switch value {
            case let text as String: return ids.contains { text == $0 || text.hasSuffix(":" + $0) }
            case let list as [Any]: return list.contains(where: names)
            case let fields as [String: Any]: return fields.contains { ids.contains($0.key) || names($0.value) }
            default: return false
            }
        }
        var found: Set<String> = []
        for case let spread as [String: Any] in project["spreads"] as? [Any] ?? [] { if let id = spread["id"] as? String, names(spread) { found.insert(id) } }
        if let cover = project["cover"], names(cover) { found.insert(".cover") }
        (project["spreads"], project["cover"]) = (nil, nil)
        return names(project) ? nil : found
    }

    // MARK: The template

    /// What the app itself found wrong with the template's declarations. The user is told once, and once more when it is mended.
    private func lookAtTemplate() {
        Task {
            let words = await declarations.problem()
            guard isOpen, failure == nil else { return }
            if let words { return refuse(words) }
            if let refused {
                self.refused = nil
                observers.each { $0.onMended?(refused) }
            }
        }
    }
    private func refuse(_ words: String) {
        guard refused != words else { return }
        refused = words
        observers.each { $0.onProblem?(words) }
    }

    /// What the Book check says of a template that cannot be compiled or whose declarations cannot be read. Nil when they can be.
    public func templateReport() async -> CheckReport? {
        switch await template.current() {
        case .fault(let error):
            return CheckReport(state: "error", issues: error.problems.map {
                CheckFinding(code: "template-compile-error", stage: "template", severity: "error", message: $0.message, suggestion: $0.suggestion,
                             location: $0.location.map { FindingPlace(path: $0.path, line: $0.line, column: $0.column) })
            })
        case .failure(let failure):
            return CheckReport(state: "error", issues: [CheckFinding(code: "template-compiler-failed", stage: "template", severity: "error",
                message: failure.localizedDescription, suggestion: "This says nothing about the template. Check the book again.")])
        case .unavailable(let why):
            return CheckReport(state: "error", issues: [CheckFinding(code: "template-compiler-failed", stage: "template", severity: "error", message: why)])
        case .bundle:
            if let report = await declarations.report() { return report }
            // It may not have been there when the book was to be drawn.
            if failure != nil { look() }
            return nil
        }
    }

    /// What the Book check has to say of the template's types. None when this app cannot check them, which the log says.
    public func templateTypes() async -> [CheckFinding] {
        func finding(_ code: String, _ message: String, _ location: FindingPlace? = nil) -> CheckFinding { CheckFinding(code: code, stage: "template", severity: "error", message: message, location: location) }
        switch await template.types() {
        case .report(let report):
            noTypes = nil
            let more = report.total - report.problems.count
            return report.problems.map { finding("typescript-error", $0.message, FindingPlace(path: $0.path, line: $0.line, column: $0.column)) }
                + (more > 0 ? [finding("typescript-error", "\(more) more TypeScript error\(more == 1 ? "" : "s").")] : [])
        case .failure(let failure): return [finding(failure.code, failure.localizedDescription)]
        case .unavailable(let why):
            if noTypes != why { fputs("The Book check leaves out the template's types: \(why)\n", stderr) }
            noTypes = why
            return []
        }
    }

    // MARK: Who waits for a drawing

    /// Why the newest book is not drawn.
    public var problem: String { failure ?? "The last changes of the book are not drawn yet. Try again in a moment." }
    /// Whether this book or a later one is drawn, once that is known. If not, `problem` says why.
    public func shows(_ number: Int) async -> Bool {
        while isOpen, failure == nil, (book?.number ?? 0) < number { await withCheckedContinuation { waiting.append((number, $0)) } }
        return isOpen && (book?.number ?? 0) >= number
    }
    /// Returns once the book is drawn with the template as it is now. False if it cannot be, which `onProblem` says.
    public func showsTemplate() async -> Bool {
        var hasWaited = false
        while isOpen {
            guard case .bundle(let file) = await template.current(), isOpen else { return false }
            if let book, pages.isMade(book, with: file) { return true }
            if hasWaited, failure != nil, !isMaking, !isDue { return false }
            await withCheckedContinuation { waiting.append((0, $0)) }
            hasWaited = true
        }
        return false
    }
    private func settle() {
        let ready = waiting
        waiting = []
        for one in ready { one.answer.resume() }
    }

    // MARK: Pictures

    /// The pictures and linked files that are others now: those that the pages made next show, and those that wait.
    /// `linked`: those among them that are no photos.
    private var changedPictures: (waiting: Set<String>, shown: Set<String>, linked: Set<String>) = ([], [], [])
    /// One telling at a time. While previews come, soon for the first ones, then less often: each telling draws the sheets again that show them. The last
    /// ones do not wait.
    private var tellings = 0
    private static let pauses: [Duration] = [.milliseconds(1500), .seconds(5), .seconds(10)]
    private func picturesChanged(_ ids: Set<String>) {
        changedPictures.waiting.formUnion(ids)
        guard !isTold else { return }
        isTold = true
        Task {
            while !changedPictures.waiting.isEmpty, !isEnded {
                let next = ContinuousClock.now + Self.pauses[min(tellings, Self.pauses.count - 1)]
                // A moment more: what belongs together comes as several changes. Nothing while the user edits: a sheet drawn again throws a crop away.
                repeat { try? await Task.sleep(for: .milliseconds(300)) } while !isEnded && (!isOpen || pictures?.isEditing == true || pictures?.progress != nil && .now < next)
                tellings = pictures?.progress == nil ? 0 : tellings + 1
                changedPictures.shown.formUnion(changedPictures.waiting)
                changedPictures.waiting = []
                loads += 1
                pages.changed(picturesOnly: changedPictures.linked.isEmpty)
                look()
            }
            isTold = false
        }
    }

    // MARK: What others ask

    /// Everything a Book check depends on: the book, and what else its pages show. Not of a later book than the check, if asked for before it.
    public func checkedState() async -> String {
        let loads = loads
        return await "\(loads) " + Self.contents(session.current.snapshot)
    }
    /// Not on the main thread: it reads the whole book.
    nonisolated private static func contents(_ book: BookSnapshot) async -> String { book.contents }

    /// Where the layouts of a sheet are drawn, all on one page (`view=layouts` of src/render.tsx); nil unless this very book is drawn, with its pictures.
    public func tiles(of sheet: String, page: String?, in revision: BookRevision) -> String? {
        guard isOpen, let book, book.revision == revision, !isMaking, !isDue, changedPictures.waiting.isEmpty else { return nil }
        return Self.url(pages.server.origins, book.id, [("view", "layouts"), ("spread", sheet), ("sentinel", Self.sentinel()), ("page", page)])
    }
    /// The colours that tell the page's picture from an older one (`makeSentinel` of src/capture-sentinel.ts).
    private static func sentinel() -> String {
        let first = (0..<3).map { _ in Bool.random() ? Int.random(in: 40...99) : 255 - Int.random(in: 40...99) }
        let hex = { (color: [Int]) in color.map { String(format: "%02x", $0) }.joined() }
        return hex(first) + "-" + hex(first.map { 255 - $0 })
    }
}
