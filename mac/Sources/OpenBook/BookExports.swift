import Foundation
import ImageFlowBookPages
import ImageFlowConcurrency
import ImageFlowPageChannel
import Observation

/// What is made of an open book as a PDF: its pages, its cover or a design proof. There is one export at a time for the book, and every window shows how far it is. Where the PDF goes, whether one with
/// problems is saved and what is said at the end is for the window that asked (`begin`).
@MainActor @Observable
public final class BookExports {
    public enum Kind: Equatable, Sendable {
        case content, cover
        /// `title`: stands on its sheets.
        case proof(title: String, spreadsPerSheet: Int, cover: Bool)

        public var isProof: Bool { if case .proof = self { true } else { false } }
        var firstStage: String {
            switch self {
            case .content: "Preparing export…"
            case .cover: "Rendering cover…"
            case .proof: "Laying out proof…"
            }
        }
    }
    public enum Phase { case idle, rendering, reviewing, saving }
    public enum Ending {
        /// `found`: what is wrong with the PDF all the same.
        case saved(at: URL, found: PrintedBook.Finished)
        case failed(String)
        /// `isWithdrawn`: as the template is not trusted any more, and not by the user.
        case cancelled(isWithdrawn: Bool)
    }

    public private(set) var phase: Phase = .idle { didSet { if (oldValue == .idle) != (phase == .idle) { onChange?() } } }
    public private(set) var progress: JobProgress?
    public var isRunning: Bool { phase != .idle }

    /// Before an export prepares: no version of another Mac comes into the book while it is printed.
    @ObservationIgnored public var willBegin: (() async -> Void)?
    /// One has begun or ended.
    @ObservationIgnored public var onChange: (() -> Void)?

    private let pages: SwiftPages, drawings: LocalDrawings, checks: BookChecks
    /// Has everything that is typed for the book put into it, or throws why not (`BookEditing.prepareForJob`).
    @ObservationIgnored private let prepare: @MainActor () async throws -> Void
    @ObservationIgnored private var work: Task<Void, Never>?
    private var isCancelled = false
    private var isWithdrawn = false
    private var hasEnded = false

    init(_ pages: SwiftPages, _ drawings: LocalDrawings, _ checks: BookChecks, prepare: @escaping @MainActor () async throws -> Void) {
        (self.pages, self.drawings, self.checks, self.prepare) = (pages, drawings, checks, prepare)
    }

    /// Exports the book as it is once all that is typed for it is in it. False if another export runs: then nothing is done, and `ended` is not called.
    /// `review`: whether a PDF with these errors is to be saved; nil to save it. A proof is saved whatever it finds.
    public func begin(_ kind: Kind, to place: URL, review: (([RenderFinding]) async -> Bool)? = nil, ended: @escaping (Ending) -> Void) -> Bool {
        guard phase == .idle, !hasEnded else { return false }
        (isCancelled, isWithdrawn) = (false, false)
        phase = .rendering
        progress = JobProgress(text: kind.firstStage, canCancel: true)
        work = Task {
            let ending = await make(kind, to: place, review)
            (work, progress) = (nil, nil)
            phase = .idle
            ended(ending)
        }
        return true
    }

    /// The user has enough of it, in any window. Not once it is drawn: then they are asked, or it is being saved.
    public func cancel() {
        guard phase == .rendering else { return }
        isCancelled = true
        progress = JobProgress(text: "Cancelling…")
        work?.cancel()
    }
    /// Whoever asked for it is gone, and nobody would answer. What is being saved is saved.
    public func stop() { work?.cancel() }

    /// The template may not reach its sites any more: the pages of an export that runs could go on doing so (docs/decisions/0006).
    func sitesWithdrawn() {
        guard phase == .rendering else { return }
        isWithdrawn = true
        cancel()
    }
    /// The book is closed.
    func end() {
        hasEnded = true
        stop()
    }

    private func show(_ text: String, done: Int? = nil, total: Int? = nil) {
        if phase == .rendering, !isCancelled { progress = JobProgress(text: text, done: done, total: total, canCancel: true) }
    }

    /// The whole export, up to the saved PDF.
    private func make(_ kind: Kind, to place: URL, _ review: (([RenderFinding]) async -> Bool)?) async -> Ending {
        do {
            await willBegin?()
            try Task.checkCancellation()
            try await prepare()
            try Task.checkCancellation()
            let copy = if kind.isProof { try await pages.forProof() } else {
                try await pages.forPrint { [weak self] done, total in Task { @MainActor in self?.show("Preparing originals", done: done, total: total) } }
            }
            defer { copy.end() }
            let state = await drawings.checkedState(), pdf: URL, found: PrintedBook.Finished
            switch kind {
            case .proof(let title, let perSheet, let cover): (pdf, found) = try await pages.proof(copy, title: title, perSheet: perSheet, cover: cover) { self.show($0) }
            case .content, .cover:
                show(kind == .cover ? "Rendering cover…" : "Rendering spreads…")
                (pdf, found) = try await pages.printed(copy, cover: kind == .cover)
            }
            try await copy.checkIsCurrent()
            try Task.checkCancellation()
            if !kind.isProof, !found.errors.isEmpty, let review {
                (phase, progress) = (.reviewing, nil)
                guard await review(found.errors) else { throw CancellationError() }
                // An agent or a sync may have changed it meanwhile.
                try await copy.checkIsCurrent()
            }
            // How often each kind of finding, which the notice only counts.
            let kinds = [("error", found.errors), ("warning", found.warnings)].flatMap { name, all in Dictionary(grouping: all) { $0.code ?? "PDF" }.map { "\($0.value.count) × \(name) \($0.key)" } }.sorted()
            if !kinds.isEmpty { fputs("Export: " + kinds.joined(separator: ", ") + "\n", stderr) }
            try Task.checkCancellation()
            (phase, progress) = (.saving, JobProgress(text: "Saving PDF…"))
            try await offMain { try PrintedBook.save(pdf, at: place) }
            if kind == .content { await checks.printed(found, of: state, copy.book.data) }
            return .saved(at: place, found: found)
        } catch {
            if isCancelled || error is CancellationError || Task.isCancelled { return .cancelled(isWithdrawn: isWithdrawn) }
            return .failed(error.localizedDescription)
        }
    }
}
