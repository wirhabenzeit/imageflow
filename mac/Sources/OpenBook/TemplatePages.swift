import Foundation
import ImageFlowBook
import ImageFlowBookPages
import ImageFlowBookCheck
import ImageFlowConcurrency
import ImageFlowPageChannel
import ImageFlowTemplateCompiler

/// What the template of an open book declares, read in a hidden page of the app from the bundle that Swift compiled (`DeclarationsPage`). It is read once for each
/// state of the template: an edit of the book reads nothing. The rules are made before the book is open, so whoever asks before `begin` waits for it.
@MainActor
public final class TemplatePages: TemplateDeclarationsSource {
    /// The rules have the declarations of the template as it is now.
    public var onTemplate: (() -> Void)?
    /// The template changed, and what it declares was read, or could not be: whoever shows the book looks again.
    public var onRead: (() -> Void)?
    /// For checks: how many pages were opened.
    public private(set) var opened = 0

    /// The compiled template whose declarations the rules have. Its name says what is in it.
    public var bundle: URL? { given }

    private static let limitSeconds = 30, maximumLength = 8 * 1024 * 1024

    /// The page itself failed: this says nothing about the template, and the next question opens another one.
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// This app cannot compile templates.
    private struct NoCompiler: LocalizedError {
        let why: String
        var errorDescription: String? { why }
    }

    private struct Reading {
        /// Also the name of the page.
        let id: String
        let bundle: URL
        /// The template that the book names, which the page compares.
        let templateID: String
        let task: Task<(declarations: DefaultFormatDeclarations, answer: Data), Error>
        var isToRepeat = false
    }
    private let host: HiddenPageHost, origins: PageOrigins, editor: URL
    private var book: (session: BookSession, template: BookTemplate, rules: SwiftBookRules)?
    private var isEnded = false
    /// There is a book, or there will be none any more.
    private let changes = StateChanges()
    private var following: Task<Void, Never>?
    private var looking: Task<Void, Never>?
    private var reading: Reading?
    /// The bundle whose declarations the rules have, or are about to have, and the one that `onTemplate` was told of.
    private var given: URL?, told: URL?

    /// `origins`: where the host's pages are. `editor`: the folder of the built pages, which `bundle.sh` puts into the app.
    public init(_ host: HiddenPageHost, origins: PageOrigins = .current, editor: URL = SwiftPages.editor) { (self.host, self.origins, self.editor) = (host, origins, editor) }

    // MARK: The book

    /// The book is open: from here on the rules get the declarations with every change of its template.
    public func begin(_ session: BookSession, _ template: BookTemplate, _ rules: SwiftBookRules) {
        following?.cancel()
        (book, isEnded) = ((session, template, rules), false)
        changes.note()
        following = Task { [weak self, updates = session.updates] in
            for await update in updates where BookTemplate.isConcerned(by: update) { self?.look() }
        }
    }
    /// Nobody shows the book any more. A page that is still loading is closed at once.
    public func end() {
        (book, isEnded) = (nil, true)
        following?.cancel()
        looking?.cancel()
        readsAgain?.cancel()
        stopReading()
        changes.note()
    }

    /// The template has changed. Until the new declarations are there an edit is judged by those before, as one a moment earlier was; so it is if there never are any.
    private func look() {
        looking?.cancel()
        looking = Task { [weak self] in
            for pause in Self.pauses {
                guard let self else { return }
                do {
                    let (bundle, declarations) = try await read()
                    guard !Task.isCancelled else { return }
                    await give(declarations, of: bundle)
                    onRead?()
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    onRead?()
                    // The page failed, and not the template: nobody else may ask for it again.
                    guard error is Failure, (try? await Task.sleep(for: pause)) != nil else { return }
                }
            }
        }
    }
    /// How long after a page that failed there is another one.
    private static let pauses: [Duration] = [.seconds(1), .seconds(3), .seconds(10)]
    private func give(_ declarations: DefaultFormatDeclarations, of bundle: URL) async {
        if given != bundle, let rules = book?.rules {
            given = bundle
            await rules.use(template: declarations)
        }
        // The rules may have asked themselves, which the strip does not hear of.
        guard told != bundle else { return }
        told = bundle
        onTemplate?()
    }

    nonisolated public func defaultFormatDeclarations(for book: BookSnapshot) async throws -> DefaultFormatDeclarations { try await first() }
    private func first() async throws -> DefaultFormatDeclarations {
        let (bundle, declarations) = try await read()
        given = bundle
        return declarations
    }

    /// The declarations of the template as it is now, which the rules have then too. Throws why there are none.
    public func current() async throws -> DefaultFormatDeclarations {
        let (bundle, declarations) = try await read()
        await give(declarations, of: bundle)
        return declarations
    }

    /// The sites that the template as it is now declares, and its bundle. Throws as `current` does.
    func sites() async throws -> (bundle: URL, declared: [String]) {
        let (bundle, declarations) = try await read()
        await give(declarations, of: bundle)
        return (bundle, declarations.template.network)
    }

    // MARK: Reading

    /// The declarations of the template as it is now, or what is wrong with it. Whoever asks for a state that was read before, or is being read, gets the result of that.
    /// A page that failed is tried once more.
    private func read() async throws -> (bundle: URL, declarations: DefaultFormatDeclarations) {
        var isAgain = false
        while true {
            guard let book else {
                if isEnded { throw BookError.closed }
                try await changes.next()
                continue
            }
            let templateID = await Self.templateID(of: book.session.current.snapshot), outcome = await book.template.current()
            guard self.book?.template === book.template else { continue }
            let bundle: URL
            switch outcome {
            case .bundle(let file):
                bundle = file
                LaunchClock.note("template compiled")
            case .fault(let error): throw error
            case .failure(let failure): throw failure
            case .unavailable(let why): throw NoCompiler(why: why)
            }
            let reading = reading(bundle, templateID)
            do {
                let declarations = try await reading.task.value.declarations
                LaunchClock.note("declarations")
                return (bundle, declarations)
            } catch {
                // The template changed meanwhile, or the window was closed.
                guard self.reading?.id == reading.id else { continue }
                if !(error is TemplateDeclarationFault) { self.reading?.isToRepeat = true }
                if error is Failure, !isAgain {
                    isAgain = true
                    continue
                }
                throw error
            }
        }
    }
    private func reading(_ bundle: URL, _ templateID: String) -> Reading {
        if let reading, reading.bundle == bundle, reading.templateID == templateID, !reading.isToRepeat { return reading }
        stopReading()
        opened += 1
        let page = UUID().uuidString.lowercased(), next = Reading(id: page, bundle: bundle, templateID: templateID, task: Task { [host, origins, editor] in
            defer { host.close(page) }
            let answer = try await Self.answer(of: bundle, templateID, nil, host, origins, editor, page)
            // Not on the main thread: it can be large.
            return (try await Task.detached(priority: .userInitiated) { try DefaultFormatDeclarations(reported: Array(answer)) }.value, answer)
        })
        reading = next
        return next
    }
    private func stopReading() {
        guard let reading else { return }
        self.reading = nil
        reading.task.cancel()
        host.close(reading.id)
    }

    /// What the page of this template says it declares, in this format or its default one.
    private static func answer(of bundle: URL, _ templateID: String, _ format: String?, _ host: HiddenPageHost, _ origins: PageOrigins, _ editor: URL, _ page: String) async throws -> Data {
        let (problem, served) = await offMain { (BuiltPage.problem(in: editor), DeclarationsPage(bundle: bundle, app: editor, templateID: templateID, format: format, origin: origins.render)) }
        if let problem { throw Failure(message: problem) }
        guard let served else { throw Failure(message: "The compiled template cannot be read.") }
        // Its answer is read as it is: template code can have written it (`DefaultFormatDeclarations`).
        let script = try RenderAsksDeclarations().script(programMs: limitSeconds * 1000)
        let reply = await host.open(OpenHiddenPageRequest(page: page, script: script, timeoutMs: limitSeconds * 1000, maxLength: maximumLength, url: served.url)) { url, _ in
            guard let answer = served.answer(url) else { throw Failure(message: "The page has no such resource.") }
            return HiddenPageResponse(answer)
        }
        // The template's own faults, in the words that the user reads.
        switch reply.failure {
        case nil: break
        case "timeout": throw TemplateDeclarationFault(message: "Timed out loading the template: it did not finish within \(limitSeconds) s.")
        case "too-large": throw TemplateDeclarationFault(message: "The template reported more than the app reads.")
        default: throw Failure(message: reply.message ?? "The template’s page gave no answer.")
        }
        guard let value = reply.value else { throw Failure(message: "The template’s page gave no answer.") }
        return Data(value.utf8)
    }

    // MARK: Without a book

    /// The bundle of a template of the library. It is compiled unless there is one, and kept as that of a book is, which has it at once then. `bundles`: the app's (`PreviewCache`).
    /// `compiler`: nil where there is none, as on an iPad. Only what was compiled elsewhere can be had then, and for any other template this throws a `TemplateBundleUnavailable`.
    nonisolated public static func compiled(_ template: TemplateSnapshot, compiler: (any TemplateCompiler)?, bundles: PrecompiledTemplateBundles) async throws -> URL {
        let hash = template.templateHash
        if let hash, let file = bundles.bundle(templateHash: hash) { return file }
        guard let compiler else { throw hash.map { TemplateBundleUnavailable.notCompiled(templateHash: $0) } ?? .hasNoHash }
        return try bundles.cache.store(try await compiler.compile(template), templateHash: hash, compiler: compiler.fingerprint)
    }
    /// What the page of a template answers that no book names yet. The page wants to know by which ID a book would name it, and says which it is. `origins`: where the pages of `host` are.
    public static func probe(_ template: TemplateSnapshot, in host: HiddenPageHost, origins: PageOrigins = .current, compiler: (any TemplateCompiler)?, bundles: PrecompiledTemplateBundles) async throws -> Data {
        let bundle = try await compiled(template, compiler: compiler, bundles: bundles)
        func ask(_ id: String) async throws -> Data {
            let page = UUID().uuidString.lowercased()
            defer { host.close(page) }
            let answer = try await answer(of: bundle, id, nil, host, origins, SwiftPages.editor, page)
            _ = try await Task.detached(priority: .userInitiated) { try DefaultFormatDeclarations(reported: Array(answer)) }.value
            return answer
        }
        do { return try await ask("template-check") } catch let fault as TemplateDeclarationFault {
            let words = "The template declares ID ", end = ", but project.json uses template-check."
            guard let issue = fault.issues.first(where: { $0.path == "id" && $0.message.hasPrefix(words) && $0.message.hasSuffix(end) }) else { throw fault }
            return try await ask(String(issue.message.dropFirst(words.count).dropLast(end.count)))
        }
    }

    /// What the template declares in the format of the book, as `{ info, defaultFormatId }` for the page of the editor. Throws what is wrong with the template.
    func answerForBook() async throws -> Data {
        do { return try await readForBook() } catch let failure as Failure {
            // The template is as it was, so nothing else would have the page ask again.
            if readsAgain == nil {
                readsAgain = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled else { return }
                    readsAgain = nil
                    onRead?()
                }
            }
            throw failure
        }
    }
    private var readsAgain: Task<Void, Never>?
    private func readForBook() async throws -> Data {
        let (bundle, _) = try await read()
        guard let book, let reading else { throw BookError.closed }
        let answer = try await reading.task.value.answer, choice = await Self.choice(of: book.session.current.snapshot)
        struct Default: Decodable { let defaultFormatId: String? }
        guard let format = choice?.format, format != (try? JSONDecoder().decode(Default.self, from: answer))?.defaultFormatId else { return answer }
        if let inFormat, inFormat.bundle == bundle, inFormat.format == format { return inFormat.answer }
        let page = UUID().uuidString.lowercased()
        defer { host.close(page) }
        opened += 1
        let other = try await Self.answer(of: bundle, choice?.templateID ?? "", format, host, origins, editor, page)
        inFormat = (bundle, format, other)
        return other
    }
    /// The last one that was not the default.
    private var inFormat: (bundle: URL, format: String, answer: Data)?

    /// What a template declares that is compiled into `bundle` and that the book does not have, as a book that names it by the same ID would read it.
    public func declarations(of bundle: URL) async throws -> DefaultFormatDeclarations {
        guard let book else { throw BookError.closed }
        let page = UUID().uuidString.lowercased(), templateID = await Self.templateID(of: book.session.current.snapshot)
        opened += 1
        defer { host.close(page) }
        let answer = try await Self.answer(of: bundle, templateID, nil, host, origins, editor, page)
        return try await Task.detached(priority: .userInitiated) { try DefaultFormatDeclarations(reported: Array(answer)) }.value
    }

    /// Not on the main thread: the manifest may have to be read for it.
    @concurrent nonisolated private static func choice(of book: BookSnapshot) async -> HeldBook.Choice? { book.held.choice }
    nonisolated private static func templateID(of book: BookSnapshot) async -> String { await choice(of: book)?.templateID ?? "" }

    // MARK: What is wrong

    /// Why there are no declarations of a template that compiles, for the user; nil when there are. What the compiler says is the affair of whoever asks that.
    public func problem() async -> String? { await failure()?.localizedDescription }

    /// The same for the Book check.
    public func report() async -> CheckReport? { Self.report(of: await failure()) }
    /// The same of an error of `declarations(of:)`.
    public static func report(of failure: Error?) -> CheckReport? {
        let issues: [CheckFinding]
        switch failure {
        case nil: return nil
        case let fault as TemplateDeclarationFault where fault.issues.isEmpty:
            issues = [.init(code: "template-load-failed", stage: "template", severity: "error", message: fault.message,
                            suggestion: "Fix the code of template/index.tsx that runs when the template is loaded.")]
        case let fault as TemplateDeclarationFault:
            // As the authoring check words them.
            issues = fault.issues.map { issue in
                CheckFinding(code: issue.path == "id" ? "template-id-mismatch" : "template-declaration-invalid", stage: "template", severity: "error",
                             message: (issue.path.isEmpty ? "" : issue.path + ": ") + issue.message,
                             suggestion: issue.path == "id" ? "Use the template ID that project.json names, or, for a fork with an ID of its own, name that template as basedOn: { id, version }."
                                : "Change the declaration at \(issue.path.isEmpty ? "the template root" : issue.path) in the default export of template/index.tsx so it satisfies the template API.",
                             location: .init(path: "template/index.tsx"))
            }
        case let error?:
            issues = [.init(code: "template-page-failed", stage: "template", severity: "error", message: error.localizedDescription,
                            suggestion: "This says nothing about the template. Check the book again.")]
        }
        return CheckReport(state: "error", issues: issues)
    }
    private func failure() async -> Error? {
        do {
            let (bundle, declarations) = try await read()
            // After a page that failed this may be the first answer.
            await give(declarations, of: bundle)
        } catch {
            if error is TemplateDeclarationFault || error is TemplateDeclarationsError || error is Failure { return error }
        }
        return nil
    }
}
