import Foundation

/// One step of Undo: what it changed, both ways. Only the files it touched, so that a text changed outside the app
/// does not come back with an older layout.
public struct BookStep: Sendable {
    public enum Direction: Sendable { case undo, redo }
    public let label: String
    /// What brings back the files as they were before the step.
    public let undo: [String: FileEdit]
    /// What puts them as the step left them.
    public let redo: [String: FileEdit]
    /// `BookChange.takesSourcesBack`
    public internal(set) var takesSourcesBack = false
    /// Sources that the state it leads to names in a place where they are no more, by `text:id`, `file:id` or `photo:id`, and where they are. For `BookRules.replay`, which has
    /// the book list them there.
    public internal(set) var moved: [String: String] = [:]
    /// The edits that the step took out of the book before they were saved (`BookSession.resolve`).
    var dropped: [BookCheckpoint] = []
    /// The rules' own states on both sides of the step, for the snapshot that Undo or Redo returns to.
    var before: RulesState?
    var after: RulesState?
    /// Edits with the same one that follow each other are one step (`EditTerms.run`).
    var run: String?

    public init(label: String, undo: [String: FileEdit], redo: [String: FileEdit]) { (self.label, self.undo, self.redo) = (label, undo, redo) }

    /// What taking the step in `direction` does to the files.
    public func edits(_ direction: Direction) -> [String: FileEdit] { direction == .undo ? undo : redo }
    func state(_ direction: Direction) -> RulesState? { direction == .undo ? before : after }
}

/// What the rules returned with a book, and the documents it stands for: it is no use with others.
struct RulesState: Sendable {
    let value: any Sendable
    let documents: [String: Data]

    init?(_ snapshot: BookSnapshot) {
        guard let value = snapshot.rulesState else { return nil }
        (self.value, documents) = (value, snapshot.documents)
    }
}

/// What Undo and Redo offer.
public struct BookHistoryState: Equatable, Sendable {
    public let undo: String?
    public let redo: String?
    /// Steps were given up because the files they changed were changed outside the app, and nothing was recorded since.
    public let shortened: Bool
    public var canUndo: Bool { undo != nil }
    public var canRedo: Bool { redo != nil }

    public init(undo: String?, redo: String?, shortened: Bool = false) { (self.undo, self.redo, self.shortened) = (undo, redo, shortened) }
}

struct BookHistory: Sendable {
    static let maximumSteps = 100
    private var past: [BookStep] = []
    private var future: [BookStep] = []
    private var shortened = false

    var state: BookHistoryState { BookHistoryState(undo: past.last?.label, redo: future.last?.label, shortened: shortened) }

    /// Of every state that Undo and Redo can bring back: the manifests, and the other files.
    var reachable: (manifests: [Data], paths: Set<String>) {
        var manifests: [Data] = [], paths: Set<String> = []
        for step in past + future {
            for (path, edit) in Array(step.undo) + Array(step.redo) {
                if !BookPath.manifests.contains(path) { paths.insert(path) } else if case .write(let bytes) = edit { manifests.append(bytes) }
            }
        }
        return (manifests, paths)
    }

    func next(_ direction: BookStep.Direction) -> BookStep? { direction == .undo ? past.last : future.last }

    mutating func record(_ step: BookStep) {
        // Typing goes on: the step before gets the new end.
        if let run = step.run, let last = past.last, last.run == run, future.isEmpty, Set(last.undo.keys) == Set(step.undo.keys) {
            var whole = BookStep(label: last.label, undo: last.undo, redo: step.redo)
            (whole.before, whole.after, whole.run, whole.dropped) = (last.before, step.after, run, last.dropped)
            past[past.count - 1] = whole
            shortened = false
            return
        }
        past.append(step)
        if past.count > Self.maximumSteps { past.removeFirst() }
        future = []
        shortened = false
    }

    /// The next step in `direction` was taken.
    mutating func move(_ direction: BookStep.Direction) {
        switch direction {
        case .undo: future.append(past.removeLast())
        case .redo: past.append(future.removeLast())
        }
    }

    /// The book was converted from one format to another: a step that leads to the manifests of `old`, as one that took the version on disk does, leads to `new`. No step leads back to the old format.
    mutating func convert(_ old: [String: Data], to new: [String: Data]) {
        func converted(_ edits: [String: FileEdit]) -> [String: FileEdit]? {
            var edits = edits
            for path in BookPath.manifests {
                guard case .write(let bytes)? = edits[path] else { continue }
                if bytes == old[path], let own = new[path] { edits[path] = .write(own) } else if path == BookPath.project, BookFormat.isLegacy([path: bytes]) { return nil }
            }
            return edits
        }
        func reachable(_ steps: [BookStep]) -> [BookStep] {
            var kept: [BookStep] = []
            for step in steps.reversed() {
                guard let undo = converted(step.undo), let redo = converted(step.redo) else { break }
                var own = BookStep(label: step.label, undo: undo, redo: redo)
                (own.takesSourcesBack, own.moved, own.dropped, own.run) = (step.takesSourcesBack, step.moved, step.dropped, step.run)
                own.before = undo == step.undo ? step.before : nil
                own.after = redo == step.redo ? step.after : nil
                kept.append(own)
            }
            return kept.reversed()
        }
        (past, future) = (reachable(past), reachable(future))
    }

    /// `paths` were changed outside. A step that touched one of them would take that change back, so it goes, and with
    /// it every step beyond, which is reached only through it. The two manifests refer to each other and count as one: a
    /// step of `project.json` alone could place a photo that `photos.json` no longer lists.
    mutating func forget(_ changed: Set<String>) {
        let paths = changed.isDisjoint(with: BookPath.manifests) ? changed : changed.union(BookPath.manifests)
        func reachable(_ steps: [BookStep]) -> [BookStep] {
            let kept = steps.reversed().prefix { step in step.undo.keys.allSatisfy { !paths.contains($0) } }
            return kept.reversed()
        }
        let count = past.count + future.count
        (past, future) = (reachable(past), reachable(future))
        if past.count + future.count < count { shortened = true }
    }
}
