import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import Observation

/// A text of the book that is being edited in a window of its own: what is typed, what is saved, and a version from outside that does not fit.
///
/// The model alone decides what is written: only what the user typed, over the text that they saw. If the file holds something else by then, nothing is written until the user has chosen a version.
@MainActor
@Observable
public final class MarkdownEditorModel {
    /// Where the text is kept. `write` puts `text` in the place of `expected`, and throws if that is not there any more.
    public struct Storage {
        let read: () async throws -> String
        let write: (_ expected: String, _ text: String) async throws -> Void
        public init(read: @escaping () async throws -> String, write: @escaping (_ expected: String, _ text: String) async throws -> Void) { (self.read, self.write) = (read, write) }
    }
    public enum Status: String { case saved = "Saved", edited = "Unsaved changes", saving = "Saving…", failed = "Not saved", unavailable = "Source unavailable", conflict = "Changed outside ImageFlow" }

    public var name: String
    /// The path of a linked original, outside the book. It may be renamed, or copied into the book, while it is edited.
    public var linkedPath: String?
    /// Why nothing is typed now: the book is closing, or an original is being copied into it.
    public enum Hold: Sendable { case closing, copying }
    public private(set) var holds: Set<Hold> = []
    public var isLocked: Bool { !holds.isEmpty }
    /// What it is written in besides Markdown.
    public var dialect: String? { didSet { if dialect != oldValue { readSoon() } } }

    public private(set) var text: String
    /// A text from outside has taken the place of one that the user typed here, which they have not acknowledged yet.
    public private(set) var isReplaced = false
    /// The version outside, while the user has to choose. It is no choice to take back what was typed: the two versions are others still.
    public private(set) var conflict: String?
    public private(set) var problem: String?
    public private(set) var isSaving = false
    public private(set) var isEdited = false
    /// The header, the words and the text for the preview, a moment behind the typing.
    public private(set) var header: TextHeader
    public private(set) var preview: MarkdownPreview
    public var showsPreview = true

    @ObservationIgnored private var saved: String
    @ObservationIgnored private let storage: Storage
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var last = OneByOne()
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Called when `status` may have changed.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// Called at once when `text` did not come from typing, or `isLocked` has changed: the text view follows before it takes another key.
    @ObservationIgnored public var onFollow: (() -> Void)?
    @ObservationIgnored private var hasTyped = false

    public init(name: String, linkedPath: String?, dialect: String?, text: String, storage: Storage, delay: Duration = .milliseconds(650)) {
        (self.name, self.linkedPath, self.dialect, self.text, saved, self.storage, self.delay) = (name, linkedPath, dialect, text, text, storage, delay)
        let read = TextHeader(text, dialect: dialect)
        (header, preview) = (read, MarkdownPreview(read.body))
    }

    public var status: Status {
        if conflict != nil { return .conflict }
        if isSaving { return .saving }
        if problem != nil { return isEdited ? .failed : .unavailable }
        return isEdited ? .edited : .saved
    }

    /// Two writings of one letter are equal strings, and different files.
    private static func isSame(_ one: String, _ other: String) -> Bool { one.utf8.elementsEqual(other.utf8) }
    private func compare() {
        isEdited = !Self.isSame(text, saved)
        onChange?()
    }

    /// The user has typed.
    public func type(_ new: String) {
        guard !Self.isSame(new, text) else { return }
        (text, hasTyped) = (new, true)
        compare()
        readSoon()
        timer?.cancel()
        // While there is a conflict only the user's choice saves anything.
        guard conflict == nil else { return }
        timer = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { await self?.save() }
        }
    }

    /// Looks whether the text is another one outside. It is taken over if nothing was typed since the last save.
    public func refresh() async {
        await inTurn { [self] in
            do { meet(try await storage.read()) } catch { problem = error.localizedDescription }
            onChange?()
        }
    }
    private func meet(_ outside: String) {
        if !Self.isSame(outside, saved) {
            if !isEdited && conflict == nil || Self.isSame(text, outside) { adopt(outside) } else { conflict = outside }
        } else if !isEdited { conflict = nil }
        // What could not be read is there again. A save that failed is tried again only when the user asks, or types.
        if !isEdited { problem = nil }
    }
    /// `isChosen`: the user asked for it.
    private func adopt(_ outside: String, isChosen: Bool = false) {
        saved = outside
        if !Self.isSame(text, outside) {
            (isReplaced, hasTyped) = (hasTyped && !isChosen, false)
            text = outside
            onFollow?()
            readSoon()
        }
        (conflict, problem) = (nil, nil)
        compare()
    }

    /// Saves what is typed, now. Returns when it is saved, or known why not.
    public func save() async {
        timer?.cancel()
        await inTurn { [self] in
            guard isEdited else { return }
            (isSaving, problem) = (true, nil)
            onChange?()
            defer {
                isSaving = false
                compare()
            }
            do {
                let outside = try await storage.read()
                if conflict != nil || !Self.isSame(outside, saved), !Self.isSame(outside, text) { return conflict = outside }
                let typed = text
                if !Self.isSame(outside, typed) { try await storage.write(outside, typed) }
                (saved, conflict) = (typed, nil)
            } catch {
                problem = error.localizedDescription
                // It may have changed between the look and the write.
                if let outside = try? await storage.read(), !Self.isSame(outside, saved) { conflict = outside }
            }
        }
    }

    /// Ends a conflict that the user saw as `seen`: with the version outside, or with what is typed here, which is then saved over it.
    public func resolve(keepingTyped: Bool, seen: String) async {
        await inTurn { [self] in
            do {
                let outside = try await storage.read()
                guard Self.isSame(outside, seen) else {
                    conflict = outside
                    problem = "The file changed again. Review the latest outside text."
                    return
                }
                if keepingTyped { (saved, conflict, problem) = (outside, nil, nil) } else { adopt(outside, isChosen: true) }
            } catch { problem = error.localizedDescription }
            compare()
        }
        if keepingTyped, conflict == nil, problem == nil { await save() }
    }

    /// Saves all that is typed, as before the window closes. False if something is not saved, or the user has to choose between two versions, which the window then says.
    public func settle() async -> Bool {
        // The file may hold what is typed here by now, or what it held before.
        if conflict != nil { await refresh() }
        for _ in 0..<5 where isEdited && conflict == nil && !Task.isCancelled {
            await save()
            if problem != nil { break }
        }
        await last.ended()
        return !isEdited && conflict == nil
    }
    public func acknowledge() { isReplaced = false }
    public func hold(_ reason: Hold) {
        holds.insert(reason)
        onFollow?()
    }
    public func release(_ reason: Hold) {
        guard holds.remove(reason) != nil else { return }
        onFollow?()
    }
    /// The window is gone.
    public func end() {
        for task in [timer, reading] { task?.cancel() }
    }

    /// Reads and writes come one after the other.
    private func inTurn(_ work: @escaping @MainActor () async -> Void) async {
        await last.add(work).value
    }

    private func readSoon() {
        reading?.cancel()
        reading = Task { [weak self, text, dialect] in
            // A long text is read when the typing pauses.
            try? await Task.sleep(for: .milliseconds(text.utf8.count > 50_000 ? 400 : 120))
            guard !Task.isCancelled else { return }
            let (header, preview) = await Task.detached(priority: .userInitiated) {
                let header = TextHeader(text, dialect: dialect)
                return (header, MarkdownPreview(header.body))
            }.value
            guard let self, !Task.isCancelled else { return }
            (self.header, self.preview) = (header, preview)
        }
    }
}
