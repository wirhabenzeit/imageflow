import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookDocument
import ImageFlowBookPages
import ImageFlowBookRules
import ImageFlowBookTemplate
import ImageFlowEditing
import ImageFlowPageChannel
import ImageFlowPictures

/// What a host shows of an open book beside its pages, as panels and an asset strip. The book keeps it and passes on what it has to hear.
@MainActor
public protocol BookEditingViews: AnyObject {
    /// What the live page has marked.
    func take(_ marks: PageMarks)
    /// What the live page calls the sheets.
    func take(_ names: PageNames)
    /// The template, or what it declares, is another one.
    func templateChanged()
}

/// An open book that the app edits itself: every edit goes from here to the queue, and every change of the book, whoever made it, comes from here to
/// the page and the host. What a host shows of it besides is the affair of its `views`. It needs no window, and no compiler: the template is given to it.
@MainActor
public final class BookEditing: DocumentHistory {
    public let session: BookSession
    public let queue: EditQueue
    /// What the host shows of the book, if anything.
    public var views: (any BookEditingViews)?
    /// Its drawings, made anew after each change.
    public let drawings: LocalDrawings
    /// Those of Apple Photos and Lightroom Classic, and those that are files; nil where the app could not set up its libraries.
    public let pictures: DocumentPictures?
    /// The template, compiled.
    public let template: BookTemplate
    /// The pages that show the book, as the app answers them itself.
    public let pages: SwiftPages
    /// What it declares.
    public let declarations: TemplatePages
    /// Which sites it may reach.
    public let sites: BookSites
    /// The state of the book is that of a disposable copy.
    public let isCopy: Bool

    /// A book has changed: which sheets may look different (nil: all), and whether the photos, texts and files may be others or elsewhere.
    /// Before the page has it.
    public var onChange: ((_ number: Int, _ sheets: Set<String>?, _ concernsSources: Bool) -> Void)?
    /// An edit was refused, in words for the user.
    public var onRefusal: ((String) -> Void)?
    /// Ends what is open in the page, so that what was typed is in the book before the next step. If the page keeps it, says why, which the user has been told.
    public var settlePage: (() async -> String?)?
    /// Told of every edit by the app's own controls before it is made, and of Undo and Redo as nil. Not of those of the page and of agents.
    public var willEdit: (([EditOperation]?) -> Void)?
    /// Saves what is typed in the windows of these texts (nil: of all), and throws if one is not saved. `holds`: nothing more is typed in them until `releaseTexts`.
    public var settleTexts: ((_ ids: Set<String>?, _ holds: Bool) async throws -> Void)?
    public var releaseTexts: (() -> Void)?

    /// The live page is told of this book: so is what else shows it.
    public var onBook: ((AppBookChanged) -> Void)?

    private weak var page: PageChannel?
    private var latest: FollowerBook?
    private var following: Task<Void, Never>?
    private var delivered = 0
    private var waiting: [(number: Int, answer: CheckedContinuation<Void, Never>)] = []
    private var state = BookHistoryState(undo: nil, redo: nil)
    /// For checks: when the page last said that it shows a book.
    public private(set) var pageTook: (number: Int, at: TimeInterval)?

    /// `template`: with the compiler of a host that has one, else with the compiled templates it came with. `syntheticPhotos`: where the photos of a book that a check makes up are.
    public init(_ session: BookSession, _ parts: BookParts, template: BookTemplate, syntheticPhotos: URL, isCopy: Bool, pictures libraries: PictureLibraries?, facts: Data?) {
        self.session = session
        queue = EditQueue(session, rules: parts.rules)
        pictures = libraries.map { [queue] in DocumentPictures(session, queue, facts: facts, libraries: $0) }
        self.template = template
        declarations = parts.declarations
        // Before there is a window to show the book.
        Task { await template.follow() }
        declarations.begin(session, template, parts.rules)
        sites = BookSites(session, declarations)
        pages = SwiftPages(queue, pictures, template, declarations, sites.reachable, parts.pages, syntheticPhotos: syntheticPhotos)
        pages.synced = { [session] in
            (try? await session.syncRecord())?.lastSynced.map { PageContent.Synced(photos: $0.photoDigests, local: $0.localDigests) }
        }
        drawings = LocalDrawings(session: session, queue: queue, declarations: parts.declarations, sites: sites, template: template, pictures: pictures, pages: pages)
        self.isCopy = isCopy
        declarations.onTemplate = { [weak self] in
            self?.drawings.templateChanged()
            self?.sites.lookSoon()
            self?.views?.templateChanged()
        }
        drawings.pageHas = { [weak self] in await self?.pageHas($0) }
        // A page that shows an edit already draws only what else is new (`isBehind` of mac/web/sheet/hostEdits.ts).
        drawings.onBook = { [weak self] in
            self?.page?.post(AppEventBookChanged.self, $0)
            self?.onBook?($0)
        }
        following = Task { [weak self, books = queue.follow()] in
            for await book in books { await self?.follow(book) }
            self?.settle(all: true)
        }
    }

    /// The window is closed.
    public func end() {
        following?.cancel()
        drawings.stop()
        pictures?.close()
        pages.end()
        declarations.end()
        sites.end()
        Task { [template] in await template.end() }
        settle(all: true)
    }

    // MARK: Edits

    /// An edit by one of the app's controls. `basedOn` is the book the control showed when the user began, never the one there is when the edit is sent; nil, where that
    /// is not known, is no book. What is open in the page is entered first, which makes a newer book.
    @discardableResult
    public func edit(_ operations: [EditOperation], label: String? = nil, basedOn: BookRevision?, ifStale: EditRequest.StaleRule = .applyBeside) async -> Bool {
        willEdit?(operations)
        if let problem = await settlePage?() {
            refusals = (refusals.count + 1, problem)
            return false
        }
        return heard(await queue.request(EditRequest(basedOn: basedOn ?? BookRevision(id: ""), edit: .operations(operations), label: label, ifStale: ifStale)))
    }
    /// Puts photos of a library on the book's list, whatever the book is by then. What came of it, in words; nil if it was refused, which the user has been told.
    public func add(_ photos: [LibraryPhoto]) async -> String? {
        if let problem = await settlePage?() {
            refusals = (refusals.count + 1, problem)
            return nil
        }
        let outcome = await queue.request(EditRequest(basedOn: latest?.revision ?? BookRevision(id: ""), edit: .operations([.addPhotos(photos)]), label: "Import assets", ifStale: .apply))
        switch outcome {
        case .applied(let applied): return applied.messages.joined(separator: " ")
        case .unchanged(_, _, let messages): return messages.joined(separator: " ")
        case .refused:
            heard(outcome)
            return nil
        }
    }
    /// New contents for a text in the book's folder, chosen against the book with `basedOn`. One in which the text is another refuses it: it would lose what the text became there.
    @discardableResult
    public func write(_ contents: String, to text: String, basedOn: BookRevision) async -> Bool {
        heard(await queue.request(EditRequest(basedOn: basedOn, edit: .text(ExactString(text), contents: ExactString(contents)), ifStale: .applyBeside)))
    }
    /// Whatever came last is meant, also what the page enters just before.
    private func step(_ edit: EditRequest.Edit) {
        let seen = latest?.revision
        willEdit?(nil)
        begin { [self] in
            guard await settlePage?() == nil else { return }
            await selecting(SheetSelection.afterStep) { await queue.request(EditRequest(basedOn: seen ?? BookRevision(id: ""), edit: edit, ifStale: .apply)) }
        }
    }
    /// An edit that adds or takes away sheets. The window then goes to the one it is about.
    @discardableResult
    public func editSheets(_ operations: [EditOperation], label: String, basedOn: BookRevision?, ifStale: EditRequest.StaleRule) async -> Bool {
        willEdit?(operations)
        if let problem = await settlePage?() {
            refusals = (refusals.count + 1, problem)
            return false
        }
        return await selecting(SheetSelection.afterEdit) {
            await queue.request(EditRequest(basedOn: basedOn ?? BookRevision(id: ""), edit: .operations(operations), label: label, ifStale: ifStale))
        }
    }

    public typealias Choice = (_ old: [String], _ new: [String]) -> String?
    /// The edits that may have changed which sheets there are, until the window shows the books they made; `number` once that is known.
    private var choices: [(id: UUID, choose: Choice, number: Int?)] = []
    private var shownNumber = 0
    @discardableResult
    private func selecting(_ choose: @escaping Choice, _ request: () async -> EditOutcome) async -> Bool {
        let id = UUID()
        choices.append((id, choose, nil))
        let outcome = await request()
        if let at = choices.firstIndex(where: { $0.id == id }) {
            // The window may have shown it before the answer came.
            if case .applied(let applied) = outcome, applied.follower.number > shownNumber { choices[at].number = applied.follower.number } else { choices.remove(at: at) }
        }
        return heard(outcome)
    }
    /// The sheet the window goes to with the book it is about to show; nil to stay. Changes from outside choose none.
    public func sheetToSelect(from old: [String], to new: [String], number: Int) -> String? {
        shownNumber = number
        let chosen = choices.last.flatMap { $0.choose(old, new) }
        choices.removeAll { $0.number.map { $0 <= number } ?? (chosen != nil) }
        return chosen
    }
    /// An edit that the window could not take.
    public func refuse(_ message: String) {
        refusals = (refusals.count + 1, message)
        onRefusal?(message)
    }
    /// Runs what a control asked for. It counts from now on, not from when the book hears of it (`whenDone`).
    public func begin(_ work: @escaping @MainActor () async -> Void) {
        running += 1
        Task {
            await work()
            running -= 1
            guard running == 0 else { return }
            let ready = idle
            idle = []
            for one in ready { one.resume() }
        }
    }
    /// How many of them the book has not answered.
    public private(set) var running = 0
    private var idle: [CheckedContinuation<Void, Never>] = []
    /// Returns when every edit of the app's own controls has been answered. Not for use in one of them.
    public func whenDone() async {
        if running > 0 { await withCheckedContinuation { idle.append($0) } }
    }
    /// The last edit of the app's controls that is not in the book, and how many there were.
    public private(set) var refusals: (count: Int, words: String) = (0, "")
    /// What the last import or relinking came to, for the checks: the status line may say something else by then.
    public var sourceWords = ""
    public enum CopyStage { case importing, preparing, copying }
    /// Told how many of the files of an import, or of Copy into Book, are in the book so far, and nil at its end. `preparing`: of the originals that the libraries make first.
    public var onCopied: (((done: Int, total: Int, stage: CopyStage)?) -> Void)?
    var isCopying = false
    /// The copying of originals into the book that is going on (`copyIntoBook`).
    public var copying: CopyTurn?

    /// The book with the last edit of the app's controls in it.
    public private(set) var lastApplied: BookRevision?

    @discardableResult
    private func heard(_ outcome: EditOutcome) -> Bool {
        if case .applied(let applied) = outcome { lastApplied = applied.follower.revision }
        guard case .refused(let refusal) = outcome else { return true }
        refuse(Self.words(refusal))
        return false
    }
    public static func words(_ refusal: EditRefusal) -> String {
        if let detail = refusal.detail { fputs("Edit refused (\(refusal.code)): \(detail)\n", stderr) }
        return [refusal.message, refusal.suggestion].compactMap { $0 }.joined(separator: " ")
    }

    /// What a control of the window that has no command yet says.
    public static let unsupported = "This change cannot be made in this version of the app yet. The book was not changed."

    // MARK: Undo and Redo

    /// What the session has after each change, from a document that passes it on. Without one it is that of the book as it is heard of here.
    public func update(_ state: BookHistoryState) { (self.state, isToldOfHistory) = (state, true) }
    private var isToldOfHistory = false
    public var canUndo: Bool { state.undo != nil }
    public var canRedo: Bool { state.redo != nil }
    public var undoLabel: String? { state.undo }
    public var redoLabel: String? { state.redo }
    public func undo() { step(.undo) }
    public func redo() { step(.redo) }

    // MARK: The page

    /// A page of the window asks for its edits here, and gets every change of the book.
    public func connect(_ page: PageChannel) {
        self.page = page
        page.observe(PageEventMarks.self) { [weak self] in self?.views?.take($0) }
        page.observe(PageEventNames.self) { [weak self] in self?.views?.take($0) }
        page.answer(AppAsksRequestEdit.self) { [weak self] in await self?.edit(from: $0) ?? PageEditAnswer(outcome: "refused", code: EditRefusal.closed, message: "The book is closed.") }
        page.answer(AppAsksSaveCaption.self) { [weak self] in await self?.caption(from: $0) ?? PageEditAnswer(outcome: "refused", code: EditRefusal.closed, message: "The book is closed.") }
    }

    private func edit(from request: AppAsksRequestEdit) async -> PageEditAnswer {
        if request.answerOnly == true { return await answer(await queue.answer(to: OperationID(request.operationId)).value) }
        guard case .array(let list)? = try? JSONParser.parse(request.operations) else { return refuse("INVALID_OPERATION", Self.unsupported) }
        let operations = list.items.map { EditOperation(Record($0.object ?? JObject([]))) }
        // An edit says what the page showed, and may mean another box than there is now, unless what changed since is elsewhere, or the page says what it means.
        guard let rule = EditRequest.StaleRule(request) else { return refuse("INVALID_OPERATION", Self.unsupported) }
        let outcome = await queue.request(EditRequest(operationID: OperationID(request.operationId), basedOn: BookRevision(id: request.basedOn), edit: .operations(operations),
                                                      label: request.label, ifStale: rule))
        return await answer(outcome)
    }
    /// The captions that the page asked for, the last ones, with their answers. What a caption changes is worked out from the book as it is when it comes, so one that is
    /// sent again would be another edit to the queue, which refuses that under the same id.
    private var captions: [(request: AppAsksSaveCaption, answer: Task<PageEditAnswer, Never>)] = []
    private func caption(from request: AppAsksSaveCaption) async -> PageEditAnswer {
        let isQuestion = request.answerOnly == true
        if let known = captions.last(where: { $0.request.operationId == request.operationId && (isQuestion || $0.request == request) }) { return await known.answer.value }
        if isQuestion { return await answer(await queue.answer(to: OperationID(request.operationId)).value) }
        let made = Task { await make(request) }
        captions.append((request, made))
        // As many as the queue keeps.
        if captions.count > 100 { captions.removeFirst() }
        return await made.value
    }
    /// A caption typed on the page (`saveCaption` of src/page-protocol.ts): the caption of the photo, and with the first one the switch of the box it was typed at.
    private func make(_ request: AppAsksSaveCaption) async -> PageEditAnswer {
        let photo = ExactString(request.photo), sheet = ExactString(request.spread), page = request.page.flatMap(PageSide.init), box = ExactString(request.box), layout = ExactString(request.layout)
        let caption = EditOperation.setPhotoMetadata(request.photo, [(key: "caption", value: request.caption)]), label = request.label ?? "Caption updated"
        do {
            let (book, snapshot) = try await queue.book()
            let isFirst = request.before.allSatisfy(\.isWhitespace) && !request.caption.allSatisfy(\.isWhitespace)
            let turnedOn = isFirst ? book.captionSwitch(of: box, holding: photo, on: sheet, page: page, layout: layout).map { EditOperation.setParameter($0, to: .bool(true)) } : nil
            // A caption of the book is the one that was typed over; where it has none, the photo's own was shown.
            let stored = book.photos[photo]?["caption"]
            let meant = EditRequest.Expectation(sheet: sheet, page: page, layout: layout, box: .init(box, photo: photo), values: [.photo(photo, field: "caption", stored == nil ? nil : .text(ExactString(request.before)))])
            let outcome = await queue.request(EditRequest(operationID: OperationID(request.operationId), basedOn: snapshot.revision, edit: .operations([caption] + (turnedOn.map { [$0] } ?? [])),
                                                          label: label, ifStale: .applyIf(meant)))
            // Typed for the photo: what its box has become is no reason to lose the caption. It is an edit of its own, as the first one was refused.
            // A caption that changed meanwhile is one: the newer one stays.
            if request.ofPhoto == true, case .refused(let refusal) = outcome, refusal.code == EditRefusal.changed {
                if let now = try await queue.book().0.photos[photo]?["caption"], now != .text(ExactString(request.before)) { return await answer(outcome) }
                return await answer(await queue.request(EditRequest(operationID: OperationID(request.operationId + "-photo"), basedOn: snapshot.revision, edit: .operations([caption]), label: label, ifStale: .apply)))
            }
            return await answer(outcome)
        } catch { return refuse(EditRefusal.closed, error.localizedDescription) }
    }
    private func answer(_ outcome: EditOutcome) async -> PageEditAnswer {
        switch outcome {
        case .applied(let applied):
            await pageHas(applied.follower.number)
            return PageEditAnswer(outcome: "applied", label: applied.history.undo)
        case .unchanged: return PageEditAnswer(outcome: "unchanged")
        // The page shows the words itself, but only while its sheet is on show.
        case .refused(let refusal): return refuse(refusal.code, Self.words(refusal))
        }
    }
    private func refuse(_ code: String, _ message: String) -> PageEditAnswer {
        // A full photo set is said by the page, which knows its name.
        if code != "SET_FULL" { onRefusal?(message) }
        return PageEditAnswer(outcome: "refused", code: code, message: message)
    }

    private func follow(_ book: FollowerBook) async {
        let before = latest
        latest = book
        if !isToldOfHistory { state = book.history }
        defer {
            delivered = book.number
            settle()
        }
        // The first one is what the page loads.
        guard let before else { return }
        let isSame = before.revision == book.revision
        let difference = isSame ? BookDifference(change: "{}", sheets: [], concernsSources: false) : await queue.difference(from: before, to: book)
        onChange?(book.number, difference?.sheets, book.needsReload || difference?.concernsSources != false)
        // A new picture, text or template comes with the whole book, from whoever reads those (mac/web/sheet/hostEdits.ts).
        guard !book.needsReload, let difference, let page, page.isConnected else { return }
        let change = PageAsksApplyChange(from: before.revision.id, to: book.revision.id, order: book.number, change: difference.change, undo: book.history.undo, redo: book.history.redo)
        // A page that hangs is not to hold up the others for long; it gets the whole book.
        if let answer = try? await page.request(change, timeout: .seconds(3), mustGo: true), answer.taken, !isSame {
            pageTook = (book.number, ProcessInfo.processInfo.systemUptime)
        }
    }

    /// Returns when the page has been told of this book.
    private func pageHas(_ number: Int) async {
        guard delivered < number, following?.isCancelled == false else { return }
        await withCheckedContinuation { waiting.append((number, $0)) }
    }
    private func settle(all: Bool = false) {
        let ready = waiting.filter { all || $0.number <= delivered }
        waiting.removeAll { all || $0.number <= delivered }
        for one in ready { one.answer.resume() }
    }
}

/// What a session is opened with, and its window needs too.
public struct BookParts {
    public let rules: SwiftBookRules
    public let declarations: TemplatePages
    /// For all that shows the book, and not only its template.
    public let pages: HiddenPageHost

    /// For a host that knows what the template declares: `rules` need not ask `declarations`.
    public init(rules: SwiftBookRules, declarations: TemplatePages, pages: HiddenPageHost) { (self.rules, self.declarations, self.pages) = (rules, declarations, pages) }
    @MainActor
    public init(_ engine: HiddenPageProviding) {
        declarations = TemplatePages(engine.makeHiddenPages())
        rules = SwiftBookRules(template: declarations)
        pages = engine.makeHiddenPages()
    }
}
