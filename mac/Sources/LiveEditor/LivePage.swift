import Foundation
import ImageFlowConcurrency
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import Observation

/// What an editor's page leaves to the window around it.
@MainActor
public protocol LivePageHost: AnyObject {
    /// The page has told of something, which `page` has by now.
    func page(_ page: LivePage, hasTold news: LivePage.News)
    /// The page was asked to finish and could not.
    func page(_ page: LivePage, couldNotFinish failure: PageFailure)
    /// The page is gone, with whatever was open in it. `edits`: whether it had some that the book had not confirmed, and what the first of them is called.
    func page(_ page: LivePage, hasEndedWith edits: LivePage.Edits)

    func page(_ page: LivePage, asksFor menu: AppAsksContextMenu)
    /// False if the key does nothing now.
    func page(_ page: LivePage, pressed key: AppAsksCanvasKey) -> Bool
    func page(_ page: LivePage, asksFor caption: AppAsksEditCaption) -> Bool
    func page(_ page: LivePage, asksFor files: AppAsksChooseFiles) -> Bool
    func page(_ page: LivePage, hasGuides info: AppAsksCanvasInfo)
    func page(_ page: LivePage, says notice: AppAsksShowNotice)
    /// Why it could not be done, for the page to tell.
    func page(_ page: LivePage, asksFor action: AppAsksSourceAction) -> String?
}

/// The app's side of one editor page: what the page last said of itself, the backups of what is typed in it, and how what is open in it is brought to an end. The page tells what it does as it does
/// it; nothing that is typed waits for the app.
@MainActor @Observable
public final class LivePage {
    public enum News: Equatable, Sendable { case bar, editing, edits, typing, edited, places, carrying, selection, shown, recovered
        /// A key, or what an input method makes of some, is on its way to the page.
        case input
    }
    /// The edits that the app has not answered, or has not even been asked for.
    public struct Edits: Equatable, Sendable {
        public var arePending = false
        /// What the first of them is called whose answer did not reach the page: it does not know whether the book has it.
        public var unconfirmed: String?
        public init(arePending: Bool = false, unconfirmed: String? = nil) { (self.arePending, self.unconfirmed) = (arePending, unconfirmed) }
    }

    public let channel: PageChannel
    @ObservationIgnored public var view: (any EditorPageView)?
    @ObservationIgnored private weak var host: (any LivePageHost)?
    @ObservationIgnored private let drafts: BookDrafts
    @ObservationIgnored private let actions: EditBarActions

    /// What the edit bar shows, once the page has said so.
    public private(set) var bar: EditBarState?
    /// What the user is in the middle of.
    public private(set) var editing: PageEditing?
    /// Text is being typed: ⌘Z is about that.
    public private(set) var isTyping = false
    public private(set) var edits = Edits()
    /// Where on its sheet the box, element or text is that the open editor edits.
    public private(set) var edited: PageEdited?
    /// Where a drop can land, by spread, on the sheets that were shown last.
    public private(set) var places: [String: SheetPlaces] = [:]
    /// What the user drags out of a box.
    public private(set) var carrying: PageCarrying?
    public private(set) var selection: PageSelected?
    /// The sheet and the revision of the book that can be seen.
    public private(set) var shown: PageShown?

    /// The text field that is open, by the session its page has for it, and a backup of an earlier time that it is offered.
    @ObservationIgnored private var session: String?
    @ObservationIgnored private var offer: (field: String, draft: InlineDraft)?
    public private(set) var recovered: RecoveredText?

    @ObservationIgnored private let changes = StateChanges()
    /// What is waited for besides an answer of the page, and ends with it (`whileHere`).
    @ObservationIgnored private var waits: [UUID: @MainActor () -> Void] = [:]

    public init(channel: PageChannel = PageChannel(), drafts: BookDrafts, host: any LivePageHost) {
        (self.channel, self.drafts, self.host) = (channel, drafts, host)
        actions = EditBarActions(page: channel)
        observe()
        answer()
    }

    /// Something is open in it.
    public var hasEditor: Bool { editing != nil || (bar?.kind ?? .none) != .none }
    /// Something in it could be lost.
    public var hasWork: Bool { hasEditor || edits.arePending }

    // MARK: What the page says

    private func observe() {
        channel.observe(PageEventEditBar.self) { [weak self] in self?.take($0) }
        channel.observe(PageEventEditing.self) { [weak self] editing in self?.tell(.editing) { $0.editing = editing.active ? editing : nil } }
        channel.observe(PageEventPending.self) { [weak self] pending in self?.tell(.edits) { $0.edits = Edits(arePending: pending.active, unconfirmed: pending.unconfirmed) } }
        channel.observe(PageEventTyping.self) { [weak self] typing in self?.tell(.typing) { $0.isTyping = typing.active } }
        channel.observe(PageEventEdited.self) { [weak self] edited in self?.tell(.edited) { $0.edited = edited.place == nil ? nil : edited } }
        channel.observe(PageEventPlaces.self) { [weak self] places in self?.tell(.places) { $0.places[places.spread] = places } }
        channel.observe(PageEventCarrying.self) { [weak self] carrying in self?.tell(.carrying) { $0.carrying = carrying.active ? carrying : nil } }
        channel.observe(PageEventSelection.self) { [weak self] selection in self?.tell(.selection) { $0.selection = selection } }
        channel.observe(PageEventShown.self) { [weak self] shown in self?.tell(.shown) { $0.shown = shown } }
        channel.onInput = { [weak self] in self?.tell(.input) { _ in } }
        channel.onFailure = { [weak self] kind, failure in
            guard let self, kind == PageAsksFinishEditing.operation else { return }
            host?.page(self, couldNotFinish: failure)
        }
        channel.onChange = { [weak self] connected in if !connected { self?.ended() } }
    }
    private func tell(_ news: News, _ change: (LivePage) -> Void) {
        change(self)
        changes.note()
        host?.page(self, hasTold: news)
    }

    private func take(_ report: EditBarReport) {
        let next = EditBarState(report)
        // First, so that whoever shows the bar has the field's text of an earlier time with it.
        let isOther = next.draft?.session != session
        if let draft = next.draft {
            if isOther {
                // Before the field counts as open: its own backup is no text of an earlier time.
                offer = drafts.recoverable(draft.field, current: draft.before).map { (draft.field, $0) }
                session = draft.session
            }
            drafts.typed(draft, in: self)
            // It is in the field: put there by Restore, or typed once more.
            if let offer, !isOther, offer.draft.text == draft.text { drop(offer) }
        } else if isOther {
            session = nil
            offer = nil
            drafts.closed(in: self)
        }
        showOffer(before: next.draft?.before)
        tell(.bar) { $0.bar = next }
    }

    // MARK: A text of an earlier time

    private func showOffer(before: String?) {
        let next = offer.map { RecoveredText(session: $0.draft.session, text: $0.draft.text, typedAt: Date(timeIntervalSince1970: $0.draft.at / 1000), isOutdated: $0.draft.before != before) }
        if next != recovered { recovered = next }
    }
    private func drop(_ offer: (field: String, draft: InlineDraft)) {
        drafts.forget(offer.draft, of: offer.field)
        self.offer = nil
    }
    /// The user takes the text that is offered, or wants none of it. One that is taken is kept until the field has it.
    public func answer(_ text: RecoveredText, isTaken: Bool) {
        guard let offer, recovered == text else { return }
        if isTaken { return perform(.replace(text: text.text)) }
        drop(offer)
        recovered = nil
        perform(.keep)
        tell(.recovered) { _ in }
    }

    // MARK: What the page asks

    private func answer() {
        func done(_ isDone: Bool?) -> PageActionResult { PageActionResult(ok: isDone ?? false) }
        channel.answer(AppAsksContextMenu.self) { [weak self] ask in done(self.map { $0.host?.page($0, asksFor: ask) } != nil) }
        channel.answer(AppAsksCanvasKey.self) { [weak self] ask in done(self.flatMap { $0.host?.page($0, pressed: ask) }) }
        channel.answer(AppAsksEditCaption.self) { [weak self] ask in done(self.flatMap { $0.host?.page($0, asksFor: ask) }) }
        channel.answer(AppAsksChooseFiles.self) { [weak self] ask in done(self.flatMap { $0.host?.page($0, asksFor: ask) }) }
        channel.answer(AppAsksCanvasInfo.self) { [weak self] info in done(self.map { $0.host?.page($0, hasGuides: info) } != nil) }
        channel.answer(AppAsksShowNotice.self) { [weak self] notice in done(self.map { $0.host?.page($0, says: notice) } != nil) }
        channel.answer(AppAsksSourceAction.self) { [weak self] ask in PageSourceAnswer(error: self.flatMap { $0.host?.page($0, asksFor: ask) }) }
    }

    // MARK: What the page is asked

    /// One of the actions of the open editor. What it changes comes back as the bar's next state.
    public func perform(_ command: EditBarCommand) { actions.perform(command) }

    /// How long the page may take to save what is open in it, and to say that nothing is: a page that hangs, or never gets its book, is not to keep a window open that has nothing to lose.
    public nonisolated static let patience = (work: Duration.seconds(30), none: Duration.seconds(3))

    /// Saves and closes what is open in the page, and waits for every edit made there. `ended` is called once: with the revision that has them all, or with why not. It is the answer to this
    /// question and to no other; one that comes too late is dropped (`PageChannel`).
    ///
    /// This is the only way to end an edit, whatever the reason: another sheet, a save, a close. So each of them first has the input method put its word into the text (`EditorPageView.finishComposing`).
    /// `isWanted`: asked right before the page is, which comes after all that the user did there.
    public func finish(within time: Duration? = nil, isWanted: @escaping @MainActor () -> Bool = { true }, ended: @escaping @MainActor (Result<PageFinished, PageFailure>) -> Void) {
        channel.afterActions { [weak self] in
            guard let self, isWanted() else { return }
            view?.finishComposing()
            channel.send(PageAsksFinishEditing(), timeout: time ?? (hasWork ? Self.patience.work : Self.patience.none), mustGo: true, then: ended)
        }
    }

    /// Ends the edits before the book is saved, closed or printed. Returns why the page keeps one. `always`: also asks a page that has told of nothing: it may have a moment ago.
    /// `step` comes before each question, and ends it all by throwing.
    public func settle(always: Bool) async -> PageFailure? { await settle(always: always) {} }
    public func settle(always: Bool, before step: () throws -> Void) async rethrows -> PageFailure? {
        var isAsked = false
        while channel.isConnected, hasWork || always && !isAsked {
            isAsked = true
            await withCheckedContinuation { continuation in channel.afterActions { continuation.resume() } }
            try step()
            let hadWork = hasWork
            let result = await withCheckedContinuation { continuation in finish(within: hadWork ? Self.patience.work : Self.patience.none) { continuation.resume(returning: $0) } }
            guard case .failure(let failure) = result else { return nil }
            switch failure.code {
            case .failed: return failure
            case .timeout where hadWork: return failure
            // It may have begun something meanwhile.
            case .timeout: continue
            default: return nil
            }
        }
        return nil
    }

    /// Whether the user has to be asked what becomes of the edits: an edit that is refused is the user's to correct on the page, but one that the book does not confirm, or a page that does not
    /// answer, would hold up every attempt.
    public func isStuck(after failure: PageFailure) -> Bool { failure.code == .timeout && hasWork || failure.code == .failed && edits.unconfirmed != nil }

    /// The user goes on without what the page cannot finish. False if the page does not even answer that: another one is to take its place, and offers what was typed from its backup.
    public func discard() async -> Bool {
        (try? await channel.request(PageAsksDiscardEdits(), timeout: .seconds(3), mustGo: true))?.ok == true
    }

    /// Returns once this revision of the sheet can be seen, or after some seconds: a later one may have taken its place, or the page does not come to it.
    public func waitUntilShown(_ spread: String, _ revision: String, other: Duration = .seconds(1), within limit: Duration = .seconds(5)) async {
        let first = shown, began = ContinuousClock.now
        while channel.isConnected, shown != PageShown(spread: spread, revision: revision) {
            let passed = ContinuousClock.now - began
            guard passed < limit, passed < other || shown == first || shown?.spread != spread else { return }
            guard (try? await changes.next(within: passed < other ? other - passed : limit - passed)) != nil else { return }
        }
    }

    // MARK: The end

    /// Runs `work`, whose answer `call` waits for, and gives it up when the page goes or the asking task is cancelled.
    func whileHere<Answer: Sendable>(_ call: FirstAnswer<Answer>, _ work: () -> Void) async throws -> Answer {
        guard channel.isConnected else { throw PageFailure(code: .pageGone, message: "The editor page is gone.") }
        let id = UUID()
        waits[id] = { call.end(.failure(PageFailure(code: .pageGone, message: "The editor page is gone."))) }
        defer { waits[id] = nil }
        work()
        return try await call.answer()
    }

    /// The page is gone, and the next one counts its states from the start. What it was typed is offered there.
    private func ended() {
        let before = edits
        for end in waits.values { end() }
        waits = [:]
        drafts.closed(in: self)
        (session, offer, recovered) = (nil, nil, nil)
        (bar, editing, edited, carrying, selection, shown) = (nil, nil, nil, nil, nil, nil)
        (isTyping, edits) = (false, Edits())
        changes.note()
        host?.page(self, hasEndedWith: before)
    }
    /// The view goes: what the page was asked and has not answered fails.
    public func close() {
        // No news for a window that lets go of it itself.
        host = nil
        channel.close()
    }
}
