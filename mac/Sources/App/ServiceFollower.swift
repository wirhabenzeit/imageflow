import Foundation
import ImageFlowBook
import ImageFlowBookRules
import ImageFlowBookTemplate
import ImageFlowEditing
import ImageFlowPictures
import ImageFlowTemplateCompiler

/// Keeps the document service showing the book the app edits, and answers from it what the window has no Swift for yet. The only place that knows
/// that the service follows: `FollowOrder` decides what it is sent, this sends it.
@MainActor
final class ServiceFollower: BookPanels {
    var onBook: ((ShownBook) -> Void)?
    private(set) var shown: BookRevision?
    /// Why the service does not show the book as it is, for the user.
    var onProblem: ((String) -> Void)?
    /// The book is shown again after `onProblem` had this to say of it: a broken template that is mended.
    var onMended: ((String) -> Void)?
    private var refused: String?
    /// The folder of the book is at another place, which a service that is running cannot be told: it needs a new one.
    var onMoved: (() -> Void)?
    /// Returns when the page has been told of this book. The service tells the page of what it follows too, as a whole book: one that came before the
    /// change itself would load the page again, and take the open crop and the edits that wait in the page with it.
    var pageHas: ((_ number: Int) async -> Void)?

    private let session: BookSession
    private let queue: EditQueue
    private let rules: SwiftBookRules
    private let declarations: ServiceDeclarations
    private let pictures: DocumentPictures?
    private let template: BookTemplate
    /// Why the service bundles the template itself, once the log says so.
    private var noBundle: String?
    /// Why the types of the template are not checked, once the log says so.
    private var noTypes: String?
    /// The compiler gave no answer when the service was to be sent the template.
    private var compilerFailed = false

    private var service: DocumentService?
    private var order = FollowOrder(opened: 0)
    private var latest: FollowerBook?
    private var sheets: [String] = []
    private var approvals: Data?
    private var templateHash: String?
    private var following: [Task<Void, Never>] = []
    private var recording: Task<Void, Never>?
    /// How often the service has read again what is not in the app's book: pictures, linked files, the sites the template may reach.
    private var loads = 0
    private var isSending = false, isDue = false
    private var waiting: [(number: Int, answer: CheckedContinuation<Void, Never>)] = []
    /// The pictures that are others now than the service was told, and what tells it; nil for a service that has not opened the book.
    private var changedPictures: Set<String> = []
    private var isTellingPictures = false, hasPictures = false
    /// A linked text or parameter file changed while the service opened the book: it may have read the one before.
    private var isLinkedOutdated = false
    private var plugin: PictureWatch?
    /// Why the service does not show the newest book.
    var problem: String { order.problem ?? "The document service does not show the last changes. Try again in a moment." }

    init(session: BookSession, queue: EditQueue, rules: SwiftBookRules, declarations: ServiceDeclarations, template: BookTemplate, pictures: DocumentPictures?) {
        (self.session, self.queue, self.rules, self.declarations, self.template, self.pictures) = (session, queue, rules, declarations, template, pictures)
        pictures?.onChange = { [weak self] in self?.picturesChanged($0) }
        pictures?.onLinkedChange = { [weak self] _ in self?.linkedChanged() }
    }

    // MARK: Opening

    /// Has a new service open the folder of the book, and then show the book as it is. The answer is the service's, but for what the app says itself.
    func open(_ service: DocumentService) async throws -> OpenedBook {
        stop()
        self.service = service
        loads += 1
        let books = queue.follow()
        guard let first = await books.next() else { throw BookError.closed }
        // The service reads the folder. What cannot be saved, it is sent below.
        _ = try? await queue.saveNow(within: 5)
        let folder = await session.current.snapshot.folder
        approvals = await session.approvals
        let bundle: String?
        do { bundle = try await templateBundle() } catch {
            // As after a book that the service itself could not open.
            if self.service === service { service.finish() }
            throw error
        }
        guard self.service === service else { throw CancellationError() }
        // The app has the libraries: also without any picture to hand over, the service is to connect to none.
        let handed = await handOver(to: service)
        guard self.service === service else { throw CancellationError() }
        let opened = try await service.ask(OpenBookRequest(follow: .init(folder: folder.path, approvals: approvals.map { String(decoding: $0, as: UTF8.self) }, pictures: handed, templateBundle: bundle)))
        guard self.service === service else { throw CancellationError() }
        declarations.serve(from: service) { [weak self] in self?.templateHash = $0 }
        (order, latest) = (FollowOrder(opened: first.number), first)
        guard case .send(let send) = order.next() else { throw CancellationError() }
        let shown = try await self.send(send, first, to: service)
        hasPictures = true
        if isLinkedOutdated { order.readAgain() }
        listen(to: books)
        Task { await sendWhatIsDue() }
        Task { await tellPictures() }
        return OpenedBook(book: opened.book, url: opened.url, cookieName: opened.cookieName, previews: shown.previews, sidebar: shown.sheets,
                          revision: shown.drawing, history: opened.history, assets: opened.assets, info: opened.info)
    }

    /// The service has ended, or the window is closed.
    func stop() {
        for task in following { task.cancel() }
        following = []
        service = nil
        (isSending, isTellingPictures, hasPictures, tellings) = (false, false, false, 0)
        plugin = nil
        declarations.stop()
        settle(all: true)
    }

    private func listen(to books: FollowerBooks) {
        let session = session
        following = [
            Task { [weak self] in
                while !Task.isCancelled, let book = await books.next() {
                    guard let self, !Task.isCancelled else { return }
                    self.latest = book
                    self.order.heard(book.number, needsReload: book.needsReload)
                    await self.sendWhatIsDue()
                }
            },
            Task { [weak self] in
                for await _ in session.durability {
                    let now = await session.current
                    guard let self, !Task.isCancelled else { return }
                    if await session.approvals != self.approvals { self.order.approvalsChanged() }
                    if !now.hasUnsavedEdits, now.durability.problem == nil { self.order.saved(now.number) }
                    await self.sendWhatIsDue()
                }
            },
            Task { [weak self] in
                for await event in session.events {
                    guard !Task.isCancelled else { return }
                    switch event {
                    case .moved, .found: self?.onMoved?()
                    default: break
                    }
                }
            },
        ]
    }

    // MARK: Following

    private func sendWhatIsDue() async {
        isDue = true
        guard !isSending else { return }
        isSending = true
        let service = service
        defer { if self.service === service { isSending = false } }
        while isDue, let service, let book = latest {
            isDue = false
            switch order.next() {
            case .wait: settle()
            case .save:
                do {
                    try await queue.saveNow(within: 10)
                    guard self.service === service else { return }
                    order.saved(book.number)
                } catch {
                    guard self.service === service else { return }
                    order.couldNotSave()
                }
                isDue = true
            case .send(let send):
                isDue = true
                await pageHas?(book.number)
                guard self.service === service else { return }
                do {
                    let shown = try await self.send(send, book, to: service)
                    guard self.service === service else { return }
                    onBook?(shown)
                    if let words = refused { refused = nil; onMended?(words) }
                    settle()
                } catch {
                    guard self.service === service else { return }
                    order.refused(send, Self.words(error))
                    settle()
                    // One that ended says so itself.
                    if (error as? ServiceFailure)?.isServiceStop != true {
                        refused = Self.words(error)
                        onProblem?(Self.words(error))
                    }
                }
            }
        }
    }

    // MARK: The template

    /// The file with the compiled template, for the service to draw the book from. Nil when the service has to bundle the template itself, which the log says.
    private func templateBundle() async throws -> String? {
        let outcome = await template.current()
        if case .failure = outcome { compilerFailed = true } else { compilerFailed = false }
        switch outcome {
        case .bundle(let file):
            noBundle = nil
            return file.path
        case .fault(let error): throw ServiceFailure(message: error.message)
        case .failure(let failure): throw ServiceFailure(message: failure.localizedDescription)
        case .unavailable(let why):
            if noBundle != why { fputs("The document service bundles the template: \(why)\n", stderr) }
            noBundle = why
            return nil
        }
    }

    /// What the Book check says of a template that cannot be compiled, which the service never gets to see. Nil when it can be.
    func templateReport() async -> CheckReport? {
        switch await template.current() {
        case .fault(let error):
            return CheckReport(state: "error", issues: error.problems.map {
                CheckFinding(code: "template-compile-error", stage: "template", severity: "error", message: $0.message, suggestion: $0.suggestion)
            })
        case .failure(let failure):
            return CheckReport(state: "error", issues: [CheckFinding(code: "template-compiler-failed", stage: "template", severity: "error",
                message: failure.localizedDescription, suggestion: "This says nothing about the template. Check the book again.")])
        case .bundle, .unavailable:
            if compilerFailed {
                // The service was not sent the book for it.
                compilerFailed = false
                order.tryAgain()
                await sendWhatIsDue()
            }
            return nil
        }
    }

    /// What the Book check has to say of the template's types, for the service to put into its report. Nil when this app cannot check them, which the log says.
    func templateTypes() async -> CheckBookRequest.Types? {
        switch await template.types() {
        case .report(let report):
            noTypes = nil
            return .init(findings: report.problems.map { .init(code: "typescript-error", message: $0.message, typescriptCode: $0.code, path: $0.path, line: $0.line, column: $0.column) },
                         total: report.total)
        case .failure(let failure):
            return .init(findings: [.init(code: failure.code, message: failure.localizedDescription)], total: 1)
        case .unavailable(let why):
            if noTypes != why { fputs("The Book check leaves out the template's types: \(why)\n", stderr) }
            noTypes = why
            return nil
        }
    }

    private func send(_ send: FollowOrder.Send, _ book: FollowerBook, to service: DocumentService) async throws -> ShownBook {
        let bundle = send.reload ? try await templateBundle() : nil
        guard self.service === service else { throw CancellationError() }
        if send.approvals { approvals = await session.approvals }
        let text = { (data: Data) in String(decoding: data, as: UTF8.self) }
        let answer = try await service.ask(FollowBookRequest(revision: book.revision.id, order: book.number, project: text(book.project), photos: text(book.photos),
                                                             approvals: send.approvals ? approvals.map(text) : nil, reload: send.reload ? true : nil, templateBundle: bundle))
        let state = try await service.ask(GetSidebarRequest(sheet: 0, assets: false))
        guard self.service === service else { throw CancellationError() }
        order.took(send, drawing: answer.revision)
        order.drew(state.revision, send.number)
        if answer.reloaded { loads += 1 }
        shown = book.revision
        sheets = state.sidebar.ids
        lookAtTemplate(answer.templateHash)
        return ShownBook(number: send.number, drawing: state.revision, previews: state.previews, sheets: state.sidebar)
    }

    /// The service tells of a change by itself: a picture it has now, a template it read again. False when that is of an older book.
    func isNews(_ change: BookChanged) -> Bool {
        guard let drawing = change.revision else { return true }
        loads += 1
        if let followed = change.followed, let number = order.number(of: followed) { order.drew(drawing, number) }
        guard order.isCurrent(drawing) else { return false }
        if let ids = change.sidebar?.ids { sheets = ids }
        lookAtTemplate(change.templateHash)
        return true
    }
    /// Whether an answer of the service about this drawing is not older than what the window shows.
    func isCurrent(_ drawing: String?) -> Bool { drawing.map(order.isCurrent) ?? true }

    /// Whether the service shows this book or a later one, once that is known. If not, `problem` says why.
    func shows(_ number: Int) async -> Bool {
        guard service != nil else { return false }
        if order.shows(number) == nil { await withCheckedContinuation { waiting.append((number, $0)) } }
        return service != nil && order.shows(number) == true
    }
    private func settle(all: Bool = false) {
        let ready = waiting.filter { all || order.shows($0.number) != nil }
        waiting.removeAll { all || order.shows($0.number) != nil }
        for one in ready { one.answer.resume() }
    }

    /// What the service learned of the book's pictures, for the session to keep: the service writes nothing into the book.
    func learned(_ news: PhotoFacts) {
        let (session, before) = (session, recording)
        // One after the other: of two facts about one picture the later one counts.
        recording = Task {
            await before?.value
            await session.record(pictureFacts: news.facts.mapValues { Data($0.utf8) })
        }
    }

    // MARK: Pictures

    /// How the pictures are now, for a service that is about to open the book. From here on it can ask the plugin of Lightroom Classic for what it still does itself.
    private func handOver(to service: DocumentService) async -> OpenBookRequest.Follow.Pictures {
        guard let pictures else { return .init(reports: [:], lightroom: .init()) }
        let libraries = pictures.libraries
        service.answer(LightroomJobRequest.self) { request in
            do {
                let answer = try await libraries.askPlugin(request.job, Data(request.payload.utf8), timeout: Double(request.timeoutMs) / 1000)
                return LightroomAnswer(result: String(decoding: answer, as: UTF8.self))
            } catch let error as LightroomError {
                if case .offline = error { throw ServiceFailure(message: error.localizedDescription, code: "LIGHTROOM_OFFLINE") }
                throw ServiceFailure(message: error.localizedDescription)
            }
        }
        plugin = libraries.watchPlugin { [weak self, weak service, weak libraries] in
            Task { @MainActor in
                guard let self, let service, let libraries, self.service === service, self.hasPictures else { return }
                _ = service.send(LightroomChangedRequest(lightroom: Self.state(libraries.plugin))) { _ in }
            }
        }
        await pictures.firstAnswer()
        (changedPictures, isLinkedOutdated) = ([], false)
        return .init(reports: await pictures.reports().mapValues(Self.report), lightroom: Self.state(libraries.plugin))
    }

    /// The service reads the linked texts and parameter files itself, but does not watch them.
    private func linkedChanged() {
        isLinkedOutdated = true
        guard service != nil, hasPictures else { return }
        order.readAgain()
        Task { await sendWhatIsDue() }
    }
    private func picturesChanged(_ ids: Set<String>) {
        changedPictures.formUnion(ids)
        Task { await tellPictures() }
    }
    /// One telling at a time. While previews come, soon for the first ones, then less often: each telling draws the sheets again that show them. The last
    /// ones do not wait.
    private var tellings = 0
    private static let pauses: [Duration] = [.milliseconds(1500), .seconds(5), .seconds(10)]
    private func tellPictures() async {
        guard let service, let pictures, hasPictures, !isTellingPictures else { return }
        isTellingPictures = true
        defer { if self.service === service { isTellingPictures = false } }
        while !changedPictures.isEmpty {
            let next = ContinuousClock.now + Self.pauses[min(tellings, Self.pauses.count - 1)]
            // A moment more: what belongs together comes as several changes. Nothing while the user edits: a sheet drawn again throws a crop away.
            repeat { try? await Task.sleep(for: .milliseconds(300)) } while self.service === service && (pictures.isEditing || pictures.progress != nil && .now < next)
            guard self.service === service else { return }
            tellings = pictures.progress == nil ? 0 : tellings + 1
            let ids = changedPictures
            changedPictures = []
            let reports = await pictures.reports(ids)
            guard self.service === service else { return }
            if !reports.isEmpty {
                do { _ = try await service.ask(ShowPicturesRequest(reports: reports.mapValues(Self.report))) } catch {
                    // A new service is told everything.
                    if self.service === service, (error as? ServiceFailure)?.isServiceStop != true { onProblem?(Self.words(error)) }
                }
            }
            guard self.service === service else { return }
        }
    }

    private static func report(_ picture: PictureReport) -> HandedPicture {
        HandedPicture(state: picture.state.rawValue, fact: picture.fact.map { String(decoding: $0, as: UTF8.self) }, problem: picture.problem, outOfDate: picture.isOutOfDate ? true : nil,
                       modified: picture.modified.map { $0.formatted(.iso8601.time(includingFractionalSeconds: true)) })
    }
    private static func state(_ plugin: LightroomPlugin?) -> LightroomPluginState {
        plugin.map { .init(catalog: .init(id: $0.catalog, name: $0.catalogName), version: $0.version) } ?? .init()
    }

    private func lookAtTemplate(_ hash: String?) {
        guard let hash, let known = templateHash, hash != known else { return }
        templateHash = hash
        // An edit that comes before the answer is judged by the template before, as one a moment earlier was.
        Task {
            do { await rules.use(template: try await declarations.read()) } catch { onProblem?(Self.words(error)) }
        }
    }

    private static func words(_ error: Error) -> String { (error as? ServiceFailure)?.message ?? error.localizedDescription }

    /// Everything a Book check depends on: the book, and what the service has read besides. Not of a later book than the check, if asked for before it.
    func checkedState() async -> String {
        let loads = loads
        return await "\(loads) " + Self.contents(session.current.snapshot)
    }
    /// Not on the main thread: it reads the whole book.
    nonisolated private static func contents(_ book: BookSnapshot) async -> String { book.contents }

    // MARK: What the panels show

    private func ask<R: ServiceRequest>(_ sheet: String, _ request: (Int) -> R) async throws -> R.Reply? {
        guard let service, let index = sheets.firstIndex(of: sheet) else { return nil }
        return try await service.ask(request(index))
    }
    func layouts(of sheet: String) async throws -> PanelAnswer<LayoutsState>? {
        guard let reply = try await ask(sheet, { GetLayoutsRequest(sheet: $0) }), isCurrent(reply.revision), reply.layouts.spreadId == sheet,
              let book = reply.followed else { return nil }
        return PanelAnswer(state: reply.layouts, revision: BookRevision(id: book))
    }
    func inspector(of sheet: String, photo: PhotoPlace?) async throws -> PanelAnswer<InspectorState>? {
        let reply = try await ask(sheet) { index in
            photo.map { GetInspectorRequest(sheet: index, page: $0.page, spread: sheet, box: $0.box, attached: $0.attached) } ?? GetInspectorRequest(sheet: index)
        }
        guard let reply, isCurrent(reply.revision), reply.inspector.spreadId == sheet, let book = reply.followed else { return nil }
        return PanelAnswer(state: reply.inspector, revision: BookRevision(id: book))
    }
    func assets() async throws -> AssetState? {
        guard let service else { return nil }
        let reply = try await service.ask(GetAssetsRequest())
        return isCurrent(reply.revision) ? reply.assets : nil
    }
}

/// The template's declarations for the rules, which are made before there is a service: whoever asks waits for one.
@MainActor
final class ServiceDeclarations: TemplateDeclarationsSource {
    private var service: DocumentService?
    private var read: ((String?) -> Void)?
    private var waiting: [CheckedContinuation<DocumentService?, Never>] = []
    private var isClosed = false

    nonisolated init() {}

    func serve(from service: DocumentService, read: @escaping (String?) -> Void) {
        (self.service, self.read, isClosed) = (service, read, false)
        for one in waiting { one.resume(returning: service) }
        waiting = []
    }
    func stop() { service = nil }
    /// Nobody will open the book any more.
    func close() {
        (service, isClosed) = (nil, true)
        for one in waiting { one.resume(returning: nil) }
        waiting = []
    }

    func read() async throws -> DefaultFormatDeclarations {
        while !isClosed {
            guard let service = service != nil ? service : await withCheckedContinuation({ waiting.append($0) }) else { break }
            do {
                let answer = try await service.ask(GetDefaultDeclarationsRequest())
                read?(answer.templateHash)
                return try DefaultFormatDeclarations(readFor: answer.readFor, defaultFormatID: answer.defaultFormatId, declarations: answer.declarations)
            } catch let failure as ServiceFailure {
                // The next service is asked.
                if failure.isServiceStop {
                    if self.service === service { self.service = nil }
                    continue
                }
                throw TemplateDeclarationsError.unreadable(reason: failure.message, detail: failure.message)
            }
        }
        throw BookError.closed
    }
    nonisolated func defaultFormatDeclarations(for book: BookSnapshot) async throws -> DefaultFormatDeclarations { try await read() }
}
