import Foundation

/// Keeps an observer of an open book attached: a window, or whatever else shows it. Once this is cancelled or gone, nothing is told to the observer any more; the others go on.
@MainActor
public final class ObservationToken {
    public private(set) var isActive = true
    private let remove: (ObservationToken) -> Void
    /// The sheets that edits of this observer are about (`BookEditing.sheetToSelect`).
    var choices = SheetChoices()

    init(_ remove: @escaping (ObservationToken) -> Void) { self.remove = remove }

    /// Safe to call again.
    public func cancel() {
        guard isActive else { return }
        isActive = false
        remove(self)
    }
}

/// Those who are told of something, in the order in which they came. Each is there as long as its token is.
@MainActor
final class Observers<Handlers> {
    private struct Entry {
        weak var token: ObservationToken?
        let handlers: Handlers
        @MainActor var isActive: Bool { token?.isActive == true }
    }
    private var entries: [Entry] = []
    /// One has come, or was taken away.
    var onChange: (() -> Void)?

    func add(_ handlers: Handlers) -> ObservationToken {
        let token = ObservationToken { [weak self] token in
            self?.entries.removeAll { $0.token === token || $0.token == nil }
            self?.onChange?()
        }
        entries.append(Entry(token: token, handlers: handlers))
        onChange?()
        return token
    }
    func removeAll() { entries = [] }

    /// Without those whose token is gone.
    private var current: [Entry] {
        entries.removeAll { !$0.isActive }
        return entries
    }
    var isEmpty: Bool { current.isEmpty }
    var first: ObservationToken? { current.first?.token }
    func contains(where isSo: (Handlers) -> Bool) -> Bool { current.contains { isSo($0.handlers) } }

    /// One who is taken away by an earlier one's answer is not told.
    func each(_ tell: (Handlers) -> Void) { for entry in current where entry.isActive { tell(entry.handlers) } }
    /// Only this one, or all if it is none of them.
    func each(of token: ObservationToken?, _ tell: (Handlers) -> Void) {
        if let token, let entry = current.first(where: { $0.token === token }) { tell(entry.handlers) } else { each(tell) }
    }
    /// Asks this one, or the first if it is none of them.
    func first<Answer>(of token: ObservationToken?, _ ask: @MainActor (Handlers) async -> Answer?) async -> Answer? {
        let known = current
        guard let entry = known.first(where: { token != nil && $0.token === token }) ?? known.first else { return nil }
        return await ask(entry.handlers)
    }
    /// Asks one after another, until one has an answer.
    func first<Answer>(_ ask: @MainActor (Handlers) async throws -> Answer?) async rethrows -> Answer? {
        for entry in current where entry.isActive { if let answer = try await ask(entry.handlers) { return answer } }
        return nil
    }
}

/// Which sheet a window goes to once it shows the books that its own edits made.
struct SheetChoices {
    /// The edits that may have changed which sheets there are; `number` once it is known which book they made.
    private var edits: [(id: UUID, choose: BookEditing.Choice, number: Int?)] = []
    private var shownNumber = 0

    mutating func begin(_ choose: @escaping BookEditing.Choice) -> UUID {
        let id = UUID()
        edits.append((id, choose, nil))
        return id
    }
    /// `number`: of the book it made; nil if it made none.
    mutating func end(_ id: UUID, number: Int?) {
        guard let at = edits.firstIndex(where: { $0.id == id }) else { return }
        // The window may have shown it before the answer came.
        if let number, number > shownNumber { edits[at].number = number } else { edits.remove(at: at) }
    }
    mutating func sheet(from old: [String], to new: [String], number: Int) -> String? {
        shownNumber = number
        let chosen = edits.last.flatMap { $0.choose(old, new) }
        edits.removeAll { $0.number.map { $0 <= number } ?? (chosen != nil) }
        return chosen
    }
}
