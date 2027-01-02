import Foundation
import Observation

/// Does something now, and again whenever something observable that it read is another one: once, after everything that changes with it. SwiftUI's views do so by themselves; this is for
/// what AppKit shows, and for what is worked out of several owners' state. What is not observable is told by `again`.
@MainActor
public final class Follower {
    private let body: () -> Void
    private var isDue = false, hasEnded = false

    public init(_ body: @escaping () -> Void) {
        self.body = body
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
        withObservationTracking(body) { [weak self] in
            // On the thread of whoever changes it, which for what belongs to no actor may be any.
            if Thread.isMainThread { MainActor.assumeIsolated { self?.again() } } else { DispatchQueue.main.async { self?.again() } }
        }
    }
}
