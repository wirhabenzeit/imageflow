import Foundation
import ImageFlowBook
import ImageFlowTemplateCompiler

/// The compiled template of an open book: compiled when the book opens and whenever a file of `template/` changes, unless the cache has it. The session knows
/// nothing of it, and this knows no compiler but the protocol.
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
        /// This app cannot compile templates, or cannot keep what it compiled: whoever shows the book needs another way. The text is for the log.
        case unavailable(String)
    }

    private struct Run {
        let id: Int
        var number: Int
        let files: [String: FileStamp]
        /// Nil when a newer one replaced it.
        let task: Task<Outcome?, Never>
        var outcome: Outcome?
    }
    private let session: BookSession
    private let compiler: any TemplateCompiler
    private let cache: TemplateBundleCache
    private var run: Run?
    private var following: Task<Void, Never>?
    private var isEnded = false
    /// For checks: how often the compiler was asked, and how often the cache had the bundle.
    public private(set) var compiled = 0, reused = 0

    public init(_ session: BookSession, compiler: any TemplateCompiler, cache: TemplateBundleCache) {
        (self.session, self.compiler, self.cache) = (session, compiler, cache)
    }

    /// Begins at once, and with every change from then on, so that a bundle is there when somebody asks.
    public func follow() {
        guard following == nil, !isEnded else { return }
        following = Task { [weak self, updates = session.updates] in
            for await update in updates {
                guard update.steps?.contains(where: { $0.paths.contains(where: Self.isTemplate) }) ?? true else { continue }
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
    }
    deinit {
        following?.cancel()
        run?.task.cancel()
    }

    /// What the template is now. Waits for the compile, and if the template changes meanwhile, for the next one.
    public func current() async -> Outcome {
        while !isEnded {
            let begun = await look()
            guard let outcome = await begun.task.value else { continue }
            if run?.id == begun.id { run?.outcome = outcome }
            // Compiled a while ago, and the cache emptied since.
            if case .bundle(let file) = outcome, !FileManager.default.fileExists(atPath: file.path) { continue }
            return outcome
        }
        return .failure(.stopped)
    }

    private static func isTemplate(_ path: String) -> Bool { path.hasPrefix("template/") }

    /// The compile of the template as the session last saw it, begun if there is none.
    @discardableResult
    private func look() async -> Run {
        let state = await session.current
        // Of two that ask, the one with the older book may come last.
        if let run, run.number > state.number, isGood(run) { return run }
        let files = state.snapshot.resources.filter { Self.isTemplate($0.key) }
        if var run, run.files == files, isGood(run) {
            run.number = max(run.number, state.number)
            self.run = run
            return run
        }
        run?.task.cancel()
        let folder = state.snapshot.url(of: "template"), (compiler, cache) = (compiler, cache)
        let next = Run(id: (run?.id ?? 0) + 1, number: state.number, files: files, task: Task.detached(priority: .userInitiated) { [weak self] in
            await Self.outcome(of: folder, compiler, cache) { isReused in await self?.count(isReused) }
        })
        run = next
        return next
    }
    private func count(_ isReused: Bool) { if isReused { reused += 1 } else { compiled += 1 } }

    /// Whether what it came to still holds. The cache may have been emptied, and a compiler that failed may work now.
    private func isGood(_ run: Run) -> Bool {
        switch run.outcome {
        case nil: return !run.task.isCancelled
        case .bundle(let file): return FileManager.default.fileExists(atPath: file.path)
        case .fault: return true
        case .failure, .unavailable: return false
        }
    }

    private static func outcome(of folder: URL, _ compiler: any TemplateCompiler, _ cache: TemplateBundleCache, _ count: (Bool) async -> Void) async -> Outcome? {
        do {
            let template = try await snapshot(folder), hash = template.templateHash
            if let hash, let file = cache.bundle(templateHash: hash, compiler: compiler.fingerprint) {
                await count(true)
                return .bundle(file)
            }
            try Task.checkCancellation()
            await count(false)
            let bundle = try await compiler.compile(template)
            try Task.checkCancellation()
            do { return .bundle(try cache.store(bundle, templateHash: hash, compiler: compiler.fingerprint)) } catch {
                return .unavailable("The compiled template cannot be kept. " + error.localizedDescription)
            }
        } catch {
            if Task.isCancelled { return nil }
            switch error {
            case let error as TemplateCompileError: return .fault(error)
            case TemplateCompilerFailure.unavailable: return .unavailable(error.localizedDescription)
            case let error as TemplateCompilerFailure: return .failure(error)
            default:
                let message = "The template could not be read. " + error.localizedDescription
                return .fault(TemplateCompileError(message: message, problems: [.init(message: message)]))
            }
        }
    }

    /// A program that saves a file may have it away for a moment.
    private static func snapshot(_ folder: URL) async throws -> TemplateSnapshot {
        for _ in 0..<3 {
            if let template = try? TemplateSnapshot(folder: folder) { return template }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        // Without its folder it lacks its `index.tsx`, as the compiler says.
        guard FileManager.default.fileExists(atPath: folder.path) else { return TemplateSnapshot(files: [:]) }
        return try TemplateSnapshot(folder: folder)
    }
}
