import Foundation
import Synchronization

/// Lets one at a time through for each name, in the order they came. An actor alone does not give that: it lets others in at every `await`.
///
/// Whoever got a turn ends it with `end`. Both ways to wait run on the caller's actor, so that a turn that is free is taken without
/// letting anybody else in, and those of one actor are in the order in which they asked.
public final class Turns: Sendable {
    /// The names that are taken, with who waits for each. They are told whether they have the turn, or gave up.
    private let waiting = Mutex<[String: [(id: UUID, told: CheckedContinuation<Bool, Never>)]]>([:])

    public init() {}

    /// Who is cancelled gives up at once, with a `CancellationError`, and has no turn to end. The others keep their places.
    public func wait(for name: String = "", isolation: isolated (any Actor)? = #isolation) async throws {
        let id = UUID()
        let hasTurn = await withTaskCancellationHandler {
            await turn(name, id, givesUp: true, isolation: isolation)
        } onCancel: {
            let told: CheckedContinuation<Bool, Never>? = waiting.withLock { waiting in
                guard let at = waiting[name]?.firstIndex(where: { $0.id == id }) else { return nil }
                return waiting[name]?.remove(at: at).told
            }
            told?.resume(returning: false)
        }
        guard hasTurn else { throw CancellationError() }
    }

    /// Waits also when the task is cancelled: for what has to be done all the same, such as a save.
    public func enter(_ name: String = "", isolation: isolated (any Actor)? = #isolation) async {
        _ = await turn(name, UUID(), givesUp: false, isolation: isolation)
    }

    private func turn(_ name: String, _ id: UUID, givesUp: Bool, isolation: isolated (any Actor)?) async -> Bool {
        await withCheckedContinuation { told in
            let answer: Bool? = waiting.withLock { waiting in
                // Looked at with the lock: one cancelled later finds itself among those who wait.
                if givesUp && Task.isCancelled { return false }
                guard waiting[name] != nil else { waiting[name] = []; return true }
                waiting[name]?.append((id, told))
                return nil
            }
            if let answer { told.resume(returning: answer) }
        }
    }

    /// Gives the turn to the next.
    public func end(_ name: String = "") {
        let next: CheckedContinuation<Bool, Never>? = waiting.withLock { waiting in
            guard waiting[name]?.isEmpty == false else { waiting[name] = nil; return nil }
            return waiting[name]?.removeFirst().told
        }
        next?.resume(returning: true)
    }

    /// How many wait.
    package func count(for name: String = "") -> Int { waiting.withLock { $0[name]?.count ?? 0 } }
}
