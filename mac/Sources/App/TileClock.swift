import Foundation

/// How long the tiles of the layout picker took, from the choice of a sheet to its tiles on screen, and what the time went into. For the log and the checks.
struct TileClock {
    let sheet: Int
    private let started = ProcessInfo.processInfo.systemUptime
    /// The end of each step, in milliseconds since the start.
    private(set) var steps: [(name: String, at: Int)] = []
    private(set) var isDone = false, isCached = false

    init(sheet: Int) { self.sheet = sheet }

    var milliseconds: Int { Int((ProcessInfo.processInfo.systemUptime - started) * 1000) }
    mutating func mark(_ step: String) { if !isDone { steps.append((step, milliseconds)) } }
    /// The tiles are on screen.
    mutating func finish(cached: Bool, page: String = "") {
        guard !isDone else { return }
        mark("shown")
        (isDone, isCached) = (true, cached)
        fputs("Layout tiles: sheet \(sheet + 1) \(cached ? "cached" : "drawn") in \(steps.last?.at ?? 0) ms ("
            + steps.map { "\($0.name) \($0.at)" }.joined(separator: ", ") + (page.isEmpty ? "" : "; page: " + page) + ")\n", stderr)
    }
}
