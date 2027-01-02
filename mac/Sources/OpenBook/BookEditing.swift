import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowPageChannel
import ImageFlowPhotosLibrary
import ImageFlowPictures

/// An open book that the app edits itself: every edit goes from here to the queue, and every change of the book, whoever made it, comes from here to
/// the page and the host. It needs no window, and no compiler: the template is given to it.
@MainActor
public final class BookEditing {
    public let session: BookSession
    public let queue: EditQueue
    /// Its drawings, made anew after each change.
    public let drawings: LocalDrawings
    /// Those of Apple Photos and Lightroom Classic, and those that are files; nil where the app could not set up its libraries.
    public let pictures: DocumentPictures?
    /// What photos are imported from that are in Apple Photos; nil where the host has no such library.
    let photosLibrary: (any PhotosLibraryPort)?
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

    /// Its Book check, and its export: one of each, for all windows.
    public private(set) lazy var checks = BookChecks(drawings, pages) { [weak self] in try await self?.prepareForCheck() } mayBegin: { [weak self] in
        guard let self, !observers.isEmpty else { return false }
        return !observers.contains { ($0.work?()).map { $0.isEditing || $0.isDrawing } == true }
    } isEditing: { [weak self] in self?.observers.contains { $0.work?().isEditing == true } == true }
    public private(set) lazy var exports = BookExports(pages, drawings, checks) { [weak self] in try await self?.prepareForJob() }
    /// Has the windows put into the book what is typed in them, and save the texts that are open in windows of their own. Throws what was not. From whoever has the windows.
    public var settleWindows: (() async throws -> Void)?
    var preparing = OneByOne()
    /// What is typed on its sheets and not in it yet, for all windows.
    public let drafts: BookDrafts
    /// The files that are being copied into the book.
    public let copyProgress = CopyProgress()

    let observers = Observers<BookObserver>()
    /// The question that is asked before a book of formats 1 to 7 is edited.
    var asking: Task<Bool, Error>?
    /// Attaches a window, or whatever else shows the book. Several can be attached at a time; each is told of every change, whoever made it, and stays until its token is cancelled or gone.
    public func observe(_ observer: BookObserver) -> ObservationToken { observers.add(observer) }
    /// The observer whose user asked for what is going on, for all that is done in its task (`begin`): what is said of it is for that one, and that one goes to the sheet it is about. Without
    /// one it is said to all.
    @TaskLocal public static var origin: ObservationToken?

    /// The live pages of the windows, with the observer whose window each is in.
    private struct LivePage { weak var page: PageChannel?; weak var owner: ObservationToken? }
    private var livePages: [LivePage] = []
    private var latest: FollowerBook?
    private var following: Task<Void, Never>?
    private var delivered = 0, hasEnded = false
    private(set) var hasClosed = false
    /// The page has been told of another book, or will be told of none any more.
    private let changes = StateChanges()
    /// What Undo and Redo would do now.
    public private(set) var history = BookHistoryState(undo: nil, redo: nil)
    /// For checks: when the page last said that it shows a book.
    public private(set) var pageTook: (number: Int, at: TimeInterval)?

    /// `template`: with the compiler of a host that has one, else with the compiled templates it came with. `syntheticPhotos`: where the photos of a book that a check makes up are.
    public init(_ session: BookSession, _ parts: BookParts, template: BookTemplate, syntheticPhotos: URL, isCopy: Bool, pictures libraries: PictureLibraries?, photos: (any PhotosLibraryPort)? = nil, facts: Data?,
                drafts: BookDrafts = BookDrafts(folder: nil)) {
        self.session = session
        self.drafts = drafts
        photosLibrary = photos
        queue = EditQueue(session, rules: parts.rules)
        pictures = libraries.map { [queue] in DocumentPictures(session, queue, facts: facts, libraries: $0) }
        self.template = template
        declarations = parts.declarations
        // Before there is a window to show the book.
        Task { await template.follow() }
        declarations.begin(session, template, parts.rules)
        sites = BookSites(session, declarations)
        pages = SwiftPages(queue, pictures, template, declarations, sites.reachable, parts.pages, previews: parts.previews, origins: parts.origins, changing: parts.changing, syntheticPhotos: syntheticPhotos)
        pages.synced = { [session] in
            (try? await session.syncRecord())?.lastSynced.map { PageContent.Synced(photos: $0.photoDigests, local: $0.localDigests) }
        }
        drawings = LocalDrawings(session: session, queue: queue, declarations: parts.declarations, sites: sites, template: template, pictures: pictures, pages: pages)
        self.isCopy = isCopy
        observers.onChange = { [weak self] in self?.checks.windowsChanged() }
        declarations.onTemplate = { [weak self] in
            self?.drawings.templateChanged()
            self?.sites.lookSoon()
            self?.observers.each { $0.onTemplateChanged?() }
        }
        // The page waits for this, whatever came of it: it asks again what the template declares.
        declarations.onRead = { [weak self] in
            guard let self else { return }
            templateReads += 1
            for page in shownPages { page.post(AppEventTemplateChanged.self, AppTemplateChanged(count: templateReads)) }
        }
        queue.onConversion { [weak self] in try await self?.askConversion() ?? false }
        drawings.pageHas = { [weak self] in await self?.pageHas($0) }
        // A page that shows an edit already draws only what else is new (`isBehind` of mac/web/sheet/hostEdits.ts).
        drawings.onDrawn = { [weak self] drawing in
            guard let self else { return }
            // Also one that is still being loaded: it may have read the book before, and hears of this as soon as it can.
            for page in shownPages { page.post(AppEventBookChanged.self, AppBookChanged(drawing)) }
            observers.each { $0.onDrawn?(drawing) }
            checks.drawn(isEdit: drawing.followsEdit)
        }
        // Once for the book, however many windows it has, and not for a book that nobody looks at.
        pictures?.onRenamed = { [weak self] found in
            Task { if let self, !self.observers.isEmpty { await self.follow(found) } }
        }
        pictures?.onFollowed = { [weak self] in
            Task {
                guard let self, !self.observers.isEmpty, let words = await self.lookInChosenFolders() else { return }
                self.observers.each { $0.onNotice?(words) }
            }
        }
        following = Task { [weak self, books = queue.follow()] in
            for await book in books { await self?.follow(book) }
            self?.stopFollowing()
        }
    }

    /// The book is closed. Not for a window that goes while the book has another one: that cancels its own tokens.
    public func end() {
        hasClosed = true
        following?.cancel()
        exports.end()
        checks.end()
        drawings.stop()
        pictures?.close()
        pages.end()
        declarations.end()
        sites.end()
        Task { [template] in await template.end() }
        stopFollowing()
        observers.removeAll()
    }

    /// What was being written into an original outside the book when the app ended. Asked by every window as it opens, and answered to the first: by the time another one comes, a text that is
    /// just being written is none that was left.
    public func recoverLinkedTexts() async -> [LinkedText.Recovery] {
        guard !hasRecovered else { return [] }
        hasRecovered = true
        return await session.recoverLinkedTexts()
    }
    private var hasRecovered = false

    // MARK: What the windows have open

    /// Ends what is open in the pages of all windows, so that what was typed is in the book before the next step. The first that keeps it says why, which the user has been told; the others are
    /// not asked then.
    public func settlePages() async -> String? { await observers.first { await $0.settlePage?() } }
    /// Saves what is typed in the windows of these texts (nil: of all), and throws if one is not saved. `holds`: nothing more is typed in them until `releaseTexts`.
    func settleTexts(_ ids: Set<String>?, holds: Bool) async throws {
        let _: Never? = try await observers.first {
            try await $0.settleTexts?(ids, holds)
            return nil
        }
    }
    func releaseTexts() { observers.each { $0.releaseTexts?() } }

    // MARK: Edits

    /// An edit by one of the app's controls. `basedOn` is the book the control showed when the user began, never the one there is when the edit is sent; nil, where that
    /// is not known, is no book. What is open in the page is entered first, which makes a newer book.
    @discardableResult
    public func edit(_ operations: [EditOperation], label: String? = nil, basedOn: BookRevision?, ifStale: EditRequest.StaleRule = .applyBeside) async -> Bool {
        await making(operations, label: label, basedOn: basedOn, ifStale: ifStale) != nil
    }
    /// The same, and says which book has the edit in it; nil if it was refused.
    func making(_ operations: [EditOperation], label: String?, basedOn: BookRevision?, ifStale: EditRequest.StaleRule) async -> BookRevision? {
        observers.each { $0.willEdit?(operations) }
        if let problem = await settlePages() {
            refusals = (refusals.count + 1, problem)
            return nil
        }
        let outcome = await queue.request(EditRequest(basedOn: basedOn ?? BookRevision(id: ""), edit: .operations(operations), label: label, ifStale: ifStale))
        heard(outcome)
        switch outcome {
        case .applied(let applied): return applied.follower.revision
        case .unchanged(let revision, _, _): return revision
        case .refused: return nil
        }
    }
    /// Puts photos of a library on the book's list, whatever the book is by then. What came of it, in words; nil if it was refused, which the user has been told.
    public func add(_ photos: [LibraryPhoto]) async -> String? {
        if let problem = await settlePages() {
            refusals = (refusals.count + 1, problem)
            return nil
        }
        let outcome = await queue.request(EditRequest(basedOn: latest?.revision ?? BookRevision(id: ""), edit: .operations([.addSources(photos)]), label: "Import assets", ifStale: .apply))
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
        observers.each { $0.willEdit?(nil) }
        begin { [self] in
            guard await settlePages() == nil else { return }
            await selecting(SheetSelection.afterStep) { await queue.request(EditRequest(basedOn: seen ?? BookRevision(id: ""), edit: edit, ifStale: .apply)) }
        }
    }
    /// An edit that adds or takes away sheets. The window then goes to the one it is about.
    @discardableResult
    public func editSheets(_ operations: [EditOperation], label: String, basedOn: BookRevision?, ifStale: EditRequest.StaleRule) async -> Bool {
        observers.each { $0.willEdit?(operations) }
        if let problem = await settlePages() {
            refusals = (refusals.count + 1, problem)
            return false
        }
        return await selecting(SheetSelection.afterEdit) {
            await queue.request(EditRequest(basedOn: basedOn ?? BookRevision(id: ""), edit: .operations(operations), label: label, ifStale: ifStale))
        }
    }

    public typealias Choice = (_ old: [String], _ new: [String]) -> String?
    @discardableResult
    private func selecting(_ choose: @escaping Choice, _ request: () async -> EditOutcome) async -> Bool {
        // One that nobody in particular asked for is taken as the first window's.
        let window = Self.origin.flatMap { $0.isActive ? $0 : nil } ?? observers.first, id = window?.choices.begin(choose)
        let outcome = await request()
        if let id {
            var number: Int?
            if case .applied(let applied) = outcome { number = applied.follower.number }
            window?.choices.end(id, number: number)
        }
        return heard(outcome)
    }
    /// The sheet that this window goes to with the book it is about to show; nil to stay. Changes from outside choose none, nor do those of another window.
    public func sheetToSelect(from old: [String], to new: [String], number: Int, for window: ObservationToken) -> String? { window.choices.sheet(from: old, to: new, number: number) }
    /// An edit that the window could not take.
    public func refuse(_ message: String) {
        refusals = (refusals.count + 1, message)
        observers.each(of: Self.origin) { $0.onRefusal?(message) }
    }
    /// The same for what a control of this window asked for.
    public func refuse(_ message: String, for window: ObservationToken) { Self.$origin.withValue(window) { refuse(message) } }
    /// Undo and Redo as this window asks for them, which goes to the sheet they are about.
    public func undo(for window: ObservationToken) { Self.$origin.withValue(window) { undo() } }
    public func redo(for window: ObservationToken) { Self.$origin.withValue(window) { redo() } }
    /// Runs what a control asked for. It counts from now on, not from when the book hears of it (`whenDone`). `window`: whose control it is (`origin`).
    public func begin(for window: ObservationToken, _ work: @escaping @MainActor () async -> Void) { Self.$origin.withValue(window) { begin(work) } }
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
    /// No `StateChanges`, which a task that is cancelled does not wait for: what was typed is to be in the book before the next step all the same.
    private var idle: [CheckedContinuation<Void, Never>] = []
    /// Returns when every edit of the app's own controls has been answered, also when the task is cancelled. Not for use in one of them.
    public func whenDone() async {
        if running > 0 { await withCheckedContinuation { idle.append($0) } }
    }
    /// The last edit of the app's controls that is not in the book, and how many there were.
    public private(set) var refusals: (count: Int, words: String) = (0, "")
    /// What the last import or relinking came to, for the checks: the status line may say something else by then.
    public var sourceWords = ""
    public enum CopyStage { case importing, preparing, copying }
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
    public func update(_ state: BookHistoryState) { (history, isToldOfHistory) = (state, true) }
    private var isToldOfHistory = false
    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }
    public var undoLabel: String? { history.undo }
    public var redoLabel: String? { history.redo }
    public func undo() { step(.undo) }
    public func redo() { step(.redo) }

    // MARK: The page

    private var shownPages: [PageChannel] {
        livePages.removeAll { $0.page == nil || $0.page?.hasEnded == true || $0.owner?.isActive != true }
        return livePages.compactMap(\.page)
    }
    private var connectedPages: [PageChannel] { shownPages.filter(\.isConnected) }
    /// How often the template's declarations were read, or could not be.
    private var templateReads = 0
    /// The live page of this window asks for its edits here, and gets every change of the book. It takes the place of the page that the window had before.
    public func connect(_ page: PageChannel, for window: ObservationToken) {
        livePages.removeAll { $0.owner === window }
        livePages.append(LivePage(page: page, owner: window))
        // What is marked is said of the sheet on this page, and each window has another one. What the sheets are called is the same for all.
        page.observe(PageEventMarks.self) { [weak self, weak window] marks in if let window, window.isActive { self?.observers.each(of: window) { $0.onMarks?(marks) } } }
        page.observe(PageEventNames.self) { [weak self] names in self?.observers.each { $0.onNames?(names) } }
        let log = PageEditLog()
        let answer = { @MainActor [weak self, weak window] (edit: PageEdit) in
            await Self.$origin.withValue(window) { await self?.answer(edit, log) } ?? PageEditAnswer(outcome: "refused", code: EditRefusal.closed, message: "The book is closed.")
        }
        page.answer(AppAsksRequestEdit.self) { await answer(.operations($0)) }
        page.answer(AppAsksSaveCaption.self) { await answer(.caption($0)) }
    }
    /// `log`: that of the page that asks.
    func answer(_ edit: PageEdit, _ log: PageEditLog) async -> PageEditAnswer {
        let reply = log.reply(to: edit) {
            switch edit {
            case .operations(let request): await self.make(request)
            case .caption(let request): await self.make(request)
            }
        }
        switch reply {
        case .answer(let answer): return await answer.value
        case .refused(let code, let message): return refuse(code, message)
        }
    }

    private func make(_ request: AppAsksRequestEdit) async -> PageEditAnswer {
        // An edit says what the page showed, and may mean another box than there is now, unless what changed since is elsewhere, or the page says what it means.
        guard let rule = EditRequest.StaleRule(request) else { return refuse("INVALID_OPERATION", Self.unsupported) }
        let saved: (@MainActor () -> Void)?
        if let draft = request.draft, case .setParameter(_, let value)? = request.operations.first, let text = value.text {
            saved = drafts.onSave(draft, text: text.text)
        } else { saved = nil }
        let outcome = await queue.request(EditRequest(basedOn: BookRevision(id: request.basedOn), edit: .operations(request.operations), label: request.label, ifStale: rule))
        let answer = await answer(outcome)
        if answer.outcome != "refused" { saved?() }
        return answer
    }
    /// A caption typed on the page (`saveCaption` of src/page-protocol.ts).
    private func make(_ request: AppAsksSaveCaption) async -> PageEditAnswer {
        let caption = TypedCaption(photo: request.photo, text: request.caption, before: request.before, sheet: request.spread, page: request.page.flatMap(PageSide.init), layout: request.layout, box: request.box)
        do {
            let saved = request.draft.map { drafts.onSave($0, text: request.caption) }
            let answer = await answer(try await save(caption, label: request.label, staysWithPhoto: false))
            if answer.outcome != "refused" { saved?() }
            return answer
        } catch { return refuse(EditRefusal.closed, error.localizedDescription) }
    }
    /// A caption typed beside the sheet, for the photo itself. Says why if the book did not take it, which `window` has told the user then, too.
    public func save(_ caption: TypedCaption, for window: ObservationToken) async -> String? {
        await Self.$origin.withValue(window) {
            do {
                let outcome = try await save(caption, label: nil, staysWithPhoto: true)
                guard case .refused(let refusal) = outcome else { _ = heard(outcome); return nil }
                return Self.words(refusal)
            } catch { return error.localizedDescription }
        }
    }
    /// The caption of the photo, and with the first one the switch of the box it was typed at.
    /// `staysWithPhoto`: what the box has become is no reason to lose the caption.
    private func save(_ typed: TypedCaption, label: String?, staysWithPhoto: Bool) async throws -> EditOutcome {
        let photo = ExactString(typed.photo), sheet = ExactString(typed.sheet), page = typed.page, box = ExactString(typed.box), layout = ExactString(typed.layout)
        let caption = EditOperation.setPhotoMetadata(photo, [PhotoText(.caption, ExactString(typed.text))]), label = label ?? "Caption updated"
        let (book, snapshot) = try await queue.book()
        let isFirst = typed.before.allSatisfy(\.isWhitespace) && !typed.text.allSatisfy(\.isWhitespace)
        let turnedOn = isFirst ? book.captionSwitch(of: box, holding: photo, on: sheet, page: page, layout: layout).map { EditOperation.setParameter($0, to: .bool(true)) } : nil
        // A caption of the book is the one that was typed over; where it has none, the photo's own was shown.
        let stored = book.photos[photo]?["caption"]
        let meant = EditRequest.Expectation(sheet: sheet, page: page, layout: layout, box: .init(box, photo: photo), values: [.photo(photo, field: "caption", stored == nil ? nil : .string(typed.before))])
        let outcome = await queue.request(EditRequest(basedOn: snapshot.revision, edit: .operations([caption] + (turnedOn.map { [$0] } ?? [])), label: label, ifStale: .applyIf(meant)))
        // It is an edit of its own, as the first one was refused. A caption that changed meanwhile is one: the newer one stays.
        guard staysWithPhoto, case .refused(let refusal) = outcome, refusal.code == EditRefusal.changed else { return outcome }
        if let now = try await queue.book().0.photos[photo]?["caption"], now != .string(typed.before) { return outcome }
        return await queue.request(EditRequest(basedOn: snapshot.revision, edit: .operations([caption]), label: label, ifStale: .apply))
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
        if code != "SET_FULL" { observers.each(of: Self.origin) { $0.onRefusal?(message) } }
        return PageEditAnswer(outcome: "refused", code: code, message: message)
    }

    private func follow(_ book: FollowerBook) async {
        let before = latest
        latest = book
        if !isToldOfHistory { history = book.history }
        defer {
            delivered = book.number
            changes.note()
        }
        // The first one is what the page loads.
        guard let before else { return }
        let isSame = before.revision == book.revision
        let difference = isSame ? nil : await queue.difference(from: before, to: book)
        let concernsSources = book.needsReload || !isSame && difference?.concernsSources != false
        checks.outdated()
        observers.each { $0.onChange?(book.number, isSame ? [] : difference?.sheets, concernsSources) }
        // A new picture, text or template comes with the whole book, from whoever reads those (mac/web/sheet/hostEdits.ts).
        guard !book.needsReload, isSame || difference != nil else { return }
        let change = PageAsksApplyChange(from: before.revision.id, to: book.revision.id, order: book.number, change: difference.map { PageBookChange($0.change, to: $0.book) } ?? PageBookChange())
        // A page that hangs is not to hold up the others for long; it gets the whole book. All at once: that of one window does not wait for that of another.
        let asked = connectedPages.map { page in Task { (try? await page.request(change, timeout: .seconds(3), mustGo: true))?.taken == true } }
        for page in asked where await page.value && !isSame { pageTook = (book.number, ProcessInfo.processInfo.systemUptime) }
    }

    /// Returns when the page has been told of this book, nobody tells it of one (any more), or the task is cancelled.
    private func pageHas(_ number: Int) async { while delivered < number, following != nil, !hasEnded { do { try await changes.next() } catch { return } } }
    private func stopFollowing() {
        hasEnded = true
        changes.note()
    }
}

/// What a window, or whatever else shows an open book, is told of it and asked for (`BookEditing.observe`).
@MainActor
public struct BookObserver {
    /// A book has changed: which sheets may look different (nil: all), and whether the photos, texts and files may be others or elsewhere.
    /// Before the page has it.
    public var onChange: ((_ number: Int, _ sheets: Set<String>?, _ concernsSources: Bool) -> Void)?
    /// An edit was refused, in words for the user. Only the observer that asked for it is told, if it is known (`BookEditing.origin`).
    public var onRefusal: ((String) -> Void)?
    /// A word for the user about something that nobody asked for just now.
    public var onNotice: ((String) -> Void)?
    /// Ends what is open in its page, so that what was typed is in the book before the next step. If the page keeps it, says why, which the user has been told.
    public var settlePage: (() async -> String?)?
    /// Told of every edit by the app's own controls before it is made, and of Undo and Redo as nil. Not of those of the page and of agents.
    public var willEdit: (([EditOperation]?) -> Void)?
    /// Saves what is typed in its windows of these texts (nil: of all), and throws if one is not saved. `holds`: nothing more is typed in them until `releaseTexts`.
    public var settleTexts: ((_ ids: Set<String>?, _ holds: Bool) async throws -> Void)?
    public var releaseTexts: (() -> Void)?
    /// The book is drawn anew, and the live page is told: so is what else shows it.
    public var onDrawn: ((ShownDrawing) -> Void)?
    /// What the user is in the middle of there. What it reads is observable: a check waits for it to change.
    public var work: (() -> WindowWork)?
    /// Whether something is typed or entered there that is not in the book, and can be put there.
    public var hasInput: (() -> Bool)?
    /// What its live page has marked on its sheet.
    public var onMarks: ((PageMarks) -> Void)?
    /// What a live page calls the sheets.
    public var onNames: ((PageNames) -> Void)?
    /// The template, or what it declares, is another one.
    public var onTemplateChanged: (() -> Void)?
    /// Asks the user whether the book, which is in a format of ImageFlow 1.1, may be converted to be edited. nil if they were not asked, or have not answered.
    public var askConversion: ((BookToConvert) async -> ConversionAnswer?)?

    public init() {}
}

/// A caption as it was typed: for a photo in a box, over the one that was shown.
public struct TypedCaption: Equatable, Sendable {
    public let photo: String, text: String, before: String, sheet: String, page: PageSide?, layout: String, box: String
    public init(photo: String, text: String, before: String, sheet: String, page: PageSide?, layout: String, box: String) {
        (self.photo, self.text, self.before, self.sheet, self.page, self.layout, self.box) = (photo, text, before, sheet, page, layout, box)
    }
}

/// What a session is opened with, and its window needs too.
public struct BookParts {
    public let rules: SwiftBookRules
    public let declarations: TemplatePages
    /// For all that draws the whole book, and not only its template.
    public let pages: HiddenPageHost
    /// For its previews, where another engine shows the book (`HiddenPageProviding`).
    public let previews: HiddenPageHost?
    public let origins: PageOrigins
    /// Nil where the pages are shown as they are answered.
    public let changing: PageAnswerFilter?

    /// For a host that knows what the template declares: `rules` need not ask `declarations`.
    public init(rules: SwiftBookRules, declarations: TemplatePages, pages: HiddenPageHost, previews: HiddenPageHost? = nil, origins: PageOrigins = .current, changing: PageAnswerFilter? = nil) {
        (self.rules, self.declarations, self.pages, self.previews, self.origins, self.changing) = (rules, declarations, pages, previews, origins, changing)
    }
    @MainActor
    public init(_ engine: HiddenPageProviding, changing: PageAnswerFilter? = nil) {
        self.changing = changing
        declarations = TemplatePages(engine.makeDeclarationPages(), origins: engine.origins)
        rules = SwiftBookRules(template: declarations)
        pages = engine.makeHiddenPages()
        previews = engine.makePreviewPages()
        origins = engine.origins
    }
}

extension AppBookChanged {
    /// As a page is told of it.
    public init(_ drawing: ShownDrawing) { self.init(id: drawing.id, order: drawing.number) }
}
