import Foundation
import Observation

/// Does something now, and again whenever something observable that it read is another one: once, after everything that changes with it. SwiftUI's views do so by themselves; this is for
/// what AppKit shows, and for what is worked out of several owners' state. What is not observable is told by `again`.
///
/// It is for state, of which only the newest counts. What is to be heard each time and in order, as a refusal is, is an event and told by a call.
@MainActor
public final class Follower {
    /// Reads what is followed, and returns what is done about it.
    private let body: () -> () -> Void
    private var isDue = false, hasEnded = false

    public init(_ body: @escaping () -> Void) {
        self.body = {
            body()
            return {}
        }
        run()
    }
    /// Follows only what `state` reads, and not what `show` does, which has a state or a model of its own.
    public init<State>(of state: @escaping () -> State, _ show: @escaping (State) -> Void) {
        body = {
            let state = state()
            return { show(state) }
        }
        run()
    }

    /// Something that it reads and that cannot be observed has changed.
    public func again() {
        guard !isDue, !hasEnded else { return }
        isDue = true
        DispatchQueue.main.async { [weak self] in self?.run() }
    }
    public func end() { hasEnded = true }

    private func run() {
        isDue = false
        guard !hasEnded else { return }
        let act = withObservationTracking(body) { [weak self] in
            // On the thread of whoever changes it, which for what belongs to no actor may be any.
            if Thread.isMainThread { MainActor.assumeIsolated { self?.again() } } else { DispatchQueue.main.async { self?.again() } }
        }
        act()
    }
}
