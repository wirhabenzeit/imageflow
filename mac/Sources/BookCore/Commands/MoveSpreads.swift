/// Where `move_spreads` moves the spreads to.
public enum SpreadDirection: String, CaseIterable, Sendable { case up, down, start, end }

/// `move_spreads`: moves several spreads together one place up or down, or to the start or the end, keeping their order. It is
/// no operation of the TypeScript rules: the editor does it with `spreadSelectionOrder` of src/spread-order.ts, which this
/// follows. The whole order is checked at once, as single moves can pass through one that the format does not allow.
struct MoveSpreads: BookCommand {
    typealias Direction = SpreadDirection

    static let name = "move_spreads"
    static let shape = OperationShape([
        OperationShape.required("spreads", Check { value in
            guard let items = value?.array?.items else { return Check.expected("array", value) }
            if items.isEmpty { return "Too small: expected array to have >=1 items" }
            return items.compactMap { Check.spread.problem($0) }.first
        }),
        OperationShape.required("to", .oneOf("up", "down", "start", "end")),
    ])

    private let spreads: [String], direction: Direction
    init(_ fields: OperationFields) throws {
        spreads = try fields.value("spreads").array?.items.compactMap(\.string) ?? []
        direction = Direction(rawValue: try fields.text("to")) ?? .up
    }

    func run(in run: inout CommandRun) throws {
        let selected = Set(try spreads.map(run.position))
        guard let order = Self.order(run.book.spreads.map(\.footprint), selected: selected, direction, run.format.positionRule) else { return }
        let ids = selected.sorted().map { run.book.spreads[$0].id }
        let moved = order.enumerated().compactMap { $0.offset != $0.element && selected.contains($0.element) ? run.book.spreads[$0.element].id : nil }
        run.reorderSpreads(order)
        run.changed("Moved " + (ids.count == 1 ? "spread " + ids[0].text : "\(ids.count) spreads"), moved, reflow: true)
    }

    /// The former positions of the spreads in their new order; nil where the move would change nothing, or put a spread
    /// where the format does not allow it that was not misplaced already.
    static func order(_ spreads: [Sheet.Footprint], selected: Set<Int>, _ direction: Direction, _ rule: PositionRule) -> [Int]? {
        let count = spreads.count
        func isAllowed(_ spread: Int, at position: Int) -> Bool { rule.allows(spreads[spread].span, sides: spreads[spread].sides, at: position, of: count) }
        let misplaced = Set((0..<count).filter { !isAllowed($0, at: $0) })
        func isValid(_ order: [Int]) -> Bool { order.enumerated().allSatisfy { isAllowed($0.element, at: $0.offset) || misplaced.contains($0.element) } }
        var order = Array(0..<count)
        switch direction {
        case .up:
            for at in order.indices.dropFirst() where selected.contains(order[at]) && !selected.contains(order[at - 1]) { order.swapAt(at - 1, at) }
        case .down:
            for at in order.indices.dropLast().reversed() where selected.contains(order[at]) && !selected.contains(order[at + 1]) { order.swapAt(at + 1, at) }
        case .start, .end:
            let moving = order.filter(selected.contains), remaining = order.filter { !selected.contains($0) }
            // Position rules tell apart only the opening, the interior and the closing, so the nearest interior place stands for all.
            let last = remaining.count
            var positions = [direction == .start ? 0 : last]
            if last > 1 { positions.append(direction == .start ? 1 : last - 1) }
            for position in positions {
                order = Array(remaining[..<position]) + moving + Array(remaining[position...])
                if isValid(order) { break }
            }
        }
        return isValid(order) && order != Array(0..<count) ? order : nil
    }
}
