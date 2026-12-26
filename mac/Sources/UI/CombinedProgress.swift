/// Everything that takes a while, as one share for the icon in the Dock (desktop/dock-progress.ts): what runs at the same time counts together, and a stage that cannot be counted keeps the last share.
public struct CombinedProgress: Equatable, Sendable {
    private var tasks: [String: (done: Int, total: Int)] = [:]
    public init() {}
    public static func == (a: Self, b: Self) -> Bool { a.tasks.count == b.tasks.count && a.tasks.allSatisfy { key, task in b.tasks[key].map { $0 == task } ?? false } }

    /// `total` nil or 0: under way, and not counted now.
    public mutating func update(_ task: String, done: Int?, total: Int?) {
        guard let done, let total, total > 0 else { return }
        tasks[task] = (min(max(done, 0), total), total)
    }
    public mutating func finish(_ task: String) { tasks[task] = nil }
    /// nil: nothing that is counted is under way.
    public var share: Double? {
        guard !tasks.isEmpty else { return nil }
        return Double(tasks.values.reduce(0) { $0 + $1.done }) / Double(tasks.values.reduce(0) { $0 + $1.total })
    }
}
