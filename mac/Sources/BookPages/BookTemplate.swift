import Foundation
import ImageFlowBook
import ImageFlowConcurrency
import ImageFlowTemplateBundles
import Synchronization

/// The compiled template of an open book: compiled when the book opens and whenever a file of `template/` changes, unless the cache has it, or a bundle that was compiled elsewhere
/// (`PrecompiledTemplateBundles`). The session knows nothing of it, and this knows no compiler but the protocol. An iPad has none: there is only what was compiled elsewhere then.
///
/// Whoever shows the book asks with `current()` when the session told it of a change.
public actor BookTemplate {
    public enum Outcome: Sendable {
        /// The file the bundle is in (`TemplateBundleCache`).
        case bundle(URL)
        /// The template is at fault.
        case fault(TemplateCompileError)
        /// The compiler gave no answer. It is asked again the next time.
        case failure(TemplateCompilerFailure)
        /// This app cannot compile templates and has no compiled one, or cannot keep what it compiled. It is looked for again the next time. The text is for the user; `bundle()` throws it as
        /// a `TemplateBundleUnavailable`.
        case unavailable(String)
    }

    /// What the type check says of the template.
    public enum Types: Sendable {
        case report(TemplateTypeReport)
        /// No report. The check is made again the next time.
        case failure(TemplateTypeCheckFailure)
        /// This app cannot check types. The text is for the log.
        case unavailable(String)
    }

    private struct TypeRun {
        let id: Int
        var number: Int
        let files: [String: FileStamp]
        /// Nil when the template changed meanwhile.
        let task: Task<Types?, Never>
        var isToRepeat = false
    }
    private struct Run {
        let id: Int
        var number: Int
        let files: [String: FileStamp]
        /// Nil when a newer one replaced it.
        let task: Task<Answer?, Never>
        var outcome: Outcome?
    }
    private struct Answer {
        let outcome: Outcome
        /// For `unavailable`.
        var why: TemplateBundleUnavailable?
        init(_ outcome: Outcome) { self.outcome = outcome }
        init(_ why: TemplateBundleUnavailable) { (outcome, self.why) = (.unavailable(why.localizedDescription), why) }
    }
    private let session: BookSession
    private let compiler: (any TemplateCompiler)?
    private let checker: (any TemplateTypeChecker)?
    private let packages: (any TemplatePackages)?
    private let sdk: AuthoringSDK?
    private let cache: TemplateBundleCache
    private let precompiled: PrecompiledTemplateBundles
    private var rebuild: Task<PackageBuild, any Error>?
    private var run: Run?
    private var typeRun: TypeRun?
    private var following: Task<Void, Never>?
    private var isEnded = false
    /// For checks: how often the compiler was asked, and how often there was a bundle already.
    public private(set) var compiled = 0, reused = 0
    /// The same of the type check.
    public private(set) var typesChecked = 0, typesReused = 0

    /// `compiler`: nil where there is none. `builtIn`: the folder of the app with the compiled templates that came with it (`PrecompiledTemplateBundles.builtIn`).
    public init(_ session: BookSession, compiler: (any TemplateCompiler)?, checker: (any TemplateTypeChecker)? = nil, packages: (any TemplatePackages)? = nil, sdk: AuthoringSDK? = nil,
                cache: TemplateBundleCache, builtIn: URL? = nil) {
        precompiled = PrecompiledTemplateBundles(cache: cache, builtIn: builtIn, compiler: compiler?.fingerprint)
        (self.session, self.compiler, self.checker, self.packages, self.sdk, self.cache) = (session, compiler, checker, packages, sdk, cache)
    }

    /// Begins at once, and with every change from then on, so that a bundle is there when somebody asks.
    public func follow() {
        guard following == nil, !isEnded else { return }
        following = Task { [weak self, updates = session.updates] in
            for await update in updates {
                guard Self.isConcerned(by: update) else { continue }
                guard let self else { return }
                await self.look()
            }
        }
    }
    /// Nobody shows the book any more.
    public func end() {
        isEnded = true
        following?.cancel()
        run?.task.cancel()
        typeRun?.task.cancel()
    }
    deinit {
        following?.cancel()
        run?.task.cancel()
        typeRun?.task.cancel()
    }

    /// What the template is now. Waits for the compile, and if the template changes meanwhile, for the next one.
    public func current() async -> Outcome { await answer().outcome }
    /// The same, for whoever wants the file or an error to show: `TemplateCompileError`, `TemplateCompilerFailure` or `TemplateBundleUnavailable`.
    public func bundle() async throws -> URL {
        let answer = await answer()
        switch answer.outcome {
        case .bundle(let file): return file
        case .fault(let error): throw error
        case .failure(let failure): throw failure
        case .unavailable(let text): throw answer.why ?? .other(text)
        }
    }
    private func answer() async -> Answer {
        while !isEnded {
            let begun = await look()
            guard let answer = await begun.task.value else { continue }
            let outcome = answer.outcome
            if run?.id == begun.id { run?.outcome = outcome }
            // Compiled a while ago, and the cache emptied since.
            if case .bundle(let file) = outcome, await !offMain({ FileManager.default.fileExists(atPath: file.path) }) { continue }
            return answer
        }
        return Answer(.failure(.stopped))
    }

    /// Whether the template may be another one than before this update.
    public static func isConcerned(by update: BookUpdate) -> Bool { update.steps?.contains { $0.paths.contains(where: isTemplate) } ?? true }
    private static func isTemplate(_ path: String) -> Bool { path.hasPrefix("template/") }

    /// The compile of the template as the session last saw it, begun if there is none.
    @discardableResult
    private func look() async -> Run {
        let state = await session.current
        // Of two that ask, the one with the older book may come last.
        if let run, run.number > state.number, isGood(run) { return run }
        let files = state.snapshot.resources.filter { Self.isTemplate($0.key) }
        if let typeRun, typeRun.number < state.number, typeRun.files != files { typeRun.task.cancel() }
        if var run, run.files == files, isGood(run) {
            run.number = max(run.number, state.number)
            self.run = run
            return run
        }
        run?.task.cancel()
        let folder = state.snapshot.url(of: "template"), (compiler, precompiled) = (compiler, precompiled)
        let next = Run(id: (run?.id ?? 0) + 1, number: state.number, files: files, task: Task.detached(priority: .userInitiated) { [weak self] in
            await Self.answer(of: folder, compiler, precompiled) { isReused in await self?.count(isReused) }
        })
        run = next
        return next
    }
    private func count(_ isReused: Bool) { if isReused { reused += 1 } else { compiled += 1 } }

    /// Whether what it came to still holds. The cache may have been emptied, and a compiler that failed may work now. Asks the disk here: it is this app's own folder, and during an `await` in `look` another
    /// compile would be begun.
    private func isGood(_ run: Run) -> Bool {
        switch run.outcome {
        case nil: return !run.task.isCancelled
        case .bundle(let file): return FileManager.default.fileExists(atPath: file.path)
        case .fault: return true
        case .failure, .unavailable: return false
        }
    }

    // MARK: With other files

    /// What the template would be with these files in place of its own or beside them, by their path in it. The book keeps its own. What is compiled is kept like any other, so the book has
    /// it at once when the files become its own.
    public func outcome(with files: [String: Data]) async -> Outcome {
        let folder = await session.current.snapshot.url(of: "template")
        return await Self.answer(of: folder, with: files, compiler, precompiled) { [weak self] isReused in await self?.count(isReused) }?.outcome ?? .failure(.stopped)
    }
    /// The same for its types.
    public func types(with files: [String: Data]) async -> Types {
        guard let checker else { return .unavailable("It has no type checker.") }
        let folder = await session.current.snapshot.url(of: "template")
        return await Self.types(of: folder, with: files, checker, cache) { [weak self] isReused in await self?.countTypes(isReused) } ?? .failure(.stopped)
    }

    private static func answer(of folder: URL, with files: [String: Data] = [:], _ compiler: (any TemplateCompiler)?, _ precompiled: PrecompiledTemplateBundles, _ count: (Bool) async -> Void) async -> Answer? {
        do {
            let template = try await snapshot(folder, with: files), hash = template.templateHash
            if let hash, let file = precompiled.bundle(templateHash: hash) {
                await count(true)
                return Answer(.bundle(file))
            }
            try Task.checkCancellation()
            guard let compiler else { return Answer(hash.map { .notCompiled(templateHash: $0) } ?? .hasNoHash) }
            await count(false)
            let bundle = try await compiler.compile(template)
            try Task.checkCancellation()
            do { return Answer(.bundle(try precompiled.cache.store(bundle, templateHash: hash, compiler: compiler.fingerprint))) } catch {
                return Answer(.other("The compiled template cannot be kept. " + error.localizedDescription))
            }
        } catch {
            if Task.isCancelled { return nil }
            switch error {
            case let error as TemplateCompileError: return Answer(.fault(error))
            case TemplateCompilerFailure.unavailable: return Answer(.other(error.localizedDescription))
            case let error as TemplateCompilerFailure: return Answer(.failure(error))
            default:
                let message = "The template could not be read. " + error.localizedDescription
                return Answer(.fault(TemplateCompileError(message: message, problems: [.init(message: message)])))
            }
        }
    }

    // MARK: Types

    /// What is wrong with the types of the template as it is now. Checked only when somebody asks, and once for each state of the template.
    public func types() async -> Types {
        guard let checker else { return .unavailable("It has no type checker.") }
        while !isEnded {
            let state = await session.current
            // As in `look`.
            if typeRun.map({ $0.number <= state.number || $0.isToRepeat || $0.task.isCancelled }) ?? true {
                let files = state.snapshot.resources.filter { Self.isTemplate($0.key) }
                if var known = typeRun, known.files == files, !known.isToRepeat, !known.task.isCancelled {
                    known.number = state.number
                    typeRun = known
                } else {
                    typeRun?.task.cancel()
                    let folder = state.snapshot.url(of: "template"), cache = cache
                    typeRun = TypeRun(id: (typeRun?.id ?? 0) + 1, number: state.number, files: files, task: Task.detached(priority: .userInitiated) { [weak self] in
                        await Self.types(of: folder, checker, cache) { isReused in await self?.countTypes(isReused) }
                    })
                }
            }
            guard let begun = typeRun else { continue }
            guard let answer = await begun.task.value else {
                if typeRun?.id == begun.id { typeRun?.isToRepeat = true }
                continue
            }
            if case .report = answer {} else if typeRun?.id == begun.id { typeRun?.isToRepeat = true }
            return answer
        }
        return .failure(.stopped)
    }
    private func countTypes(_ isReused: Bool) { if isReused { typesReused += 1 } else { typesChecked += 1 } }

    private static func types(of folder: URL, with files: [String: Data] = [:], _ checker: any TemplateTypeChecker, _ cache: TemplateBundleCache, _ count: (Bool) async -> Void) async -> Types? {
        do {
            let template = try await snapshot(folder, with: files), hash = template.templateHash, fingerprint = checker.fingerprint
            if let hash, let report = cache.types(templateHash: hash, checker: fingerprint) {
                await count(true)
                return .report(report)
            }
            try Task.checkCancellation()
            await count(false)
            let report = try await checker.check(template)
            // One that cannot be kept is made again for the next book.
            if let hash { try? cache.store(report, templateHash: hash, checker: fingerprint) }
            return .report(report)
        } catch {
            if Task.isCancelled { return nil }
            switch error {
            case TemplateTypeCheckFailure.unavailable: return .unavailable(error.localizedDescription)
            case let error as TemplateTypeCheckFailure: return .failure(error)
            default: return .failure(.refused("The template could not be read. " + error.localizedDescription))
            }
        }
    }

    // MARK: Packages

    /// Whether this app can rebuild the packages of this template, and is not doing so. Those of a book that is open for reading only stay as they are.
    public var canRebuildPackages: Bool { packages != nil && rebuild == nil && !isEnded && !session.isReadOnly }

    /// Makes the saved bundle of the template's packages anew and puts it into the book, which is one change of the template: it is compiled again once, if anything
    /// in it is different. Whoever asks while a rebuild is under way gets the result of that one. The book can be edited meanwhile. `chosen`: where the packages are installed, if not where the app
    /// says they are to be (`TemplatePackages`).
    public func rebuildPackages(installedIn chosen: URL? = nil) async throws -> PackageBuild {
        // Before anything is written for editors.
        guard !session.isReadOnly else { throw BookError.readOnly }
        if let rebuild { return try await rebuild.value }
        guard let packages, !isEnded else { throw TemplatePackagesFailure.unavailable("This app cannot bundle template packages.") }
        let task = Task { [session, sdk] in
            // An editor's configuration that extends the one there is made from it. What cannot be written is said when the packages are there.
            if let sdk, await session.takesEdits() { _ = await sdk.write(into: session.current.snapshot.folder) }
            var build = try await packages.build(for: session.current.snapshot.url(of: "template"), installedIn: chosen)
            // The book may have been moved meanwhile, or closed: then nothing is written.
            guard await session.takesEdits() else { throw BookError.closed }
            let template = await session.current.snapshot.url(of: "template"), staged = try build.stage(in: template), unwritten = Mutex<[String]>([])
            do {
                try await session.replaceResources { book in
                    try staged.install(in: book.appendingPathComponent("template"))
                    // After the bundle, whose types it may name. The bundle is in place by now, whatever becomes of these.
                    let sentences = sdk?.write(into: book) ?? []
                    unwritten.withLock { $0 = sentences }
                }
            } catch {
                staged.discard(in: template)
                throw error
            }
            build.unwritten = unwritten.withLock { $0 }
            return build
        }
        rebuild = task
        defer { rebuild = nil }
        return try await task.value
    }

    /// Whether the declarations that editors read in the template are this app's (`AuthoringSDK`). nil when that cannot be said.
    public func sdkState() async -> AuthoringSDK.State? {
        guard let sdk, !isEnded else { return nil }
        let template = await session.current.snapshot.url(of: "template")
        return await offMain { sdk.state(of: template) }
    }

    private static func snapshot(_ folder: URL, with files: [String: Data]) async throws -> TemplateSnapshot {
        var template = try await snapshot(folder)
        // An import finds a file whatever the case of its name, so one that differs only in that would compete with the one that stands in for it.
        let names = Set(files.keys.map { $0.lowercased() })
        template.files = template.files.filter { !names.contains($0.key.lowercased()) }.merging(files) { $1 }
        template.links = template.links.filter { !names.contains($0.key.lowercased()) }
        return template
    }
    /// A program that saves a file may have it away for a moment.
    private static func snapshot(_ folder: URL) async throws -> TemplateSnapshot {
        for _ in 0..<3 {
            if let template = try? await offMain({ try TemplateSnapshot(folder: folder) }) { return template }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        // Without its folder it lacks its `index.tsx`, as the compiler says.
        return try await offMain { FileManager.default.fileExists(atPath: folder.path) ? try TemplateSnapshot(folder: folder) : TemplateSnapshot(files: [:]) }
    }
}
