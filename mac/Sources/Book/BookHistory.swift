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

    func edits(_ direction: Direction) -> [String: FileEdit] { direction == .undo ? undo : redo }
}

/// What Undo and Redo offer.
public struct BookHistoryState: Equatable, Sendable {
    public let undo: String?
    public let redo: String?
    /// Steps were given up because the files they changed were changed outside the app, and nothing was recorded since.
    public let shortened: Bool
}

struct BookHistory: Sendable {
    static let maximumSteps = 100
    private var past: [BookStep] = []
    private var future: [BookStep] = []
    private var shortened = false

    var state: BookHistoryState { BookHistoryState(undo: past.last?.label, redo: future.last?.label, shortened: shortened) }

    func next(_ direction: BookStep.Direction) -> BookStep? { direction == .undo ? past.last : future.last }

    mutating func record(_ step: BookStep) {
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
