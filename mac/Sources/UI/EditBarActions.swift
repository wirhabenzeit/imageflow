import Foundation
import ImageFlowPageChannel

/// The edit bar's actions on their way to the page. All of them reach it, however slow it is: a finished, discarded or
/// turned photo is something the user did. One the page does not take (its editor is closing) is logged.
///
/// Zooming is the only action that comes faster than a slow page takes it (every step of a pinch or a drag of the slider
/// is one). So one zoom is on its way at a time, and those behind it are drawn together into what they come to. Any other
/// request sends them first, so nothing overtakes them (`PageChannel.beforeRequest`), and what finishes the
/// editor waits until they are done (`PageChannel.afterActions`).
@MainActor
public final class EditBarActions {
    enum Zoom: Equatable {
        /// To a zoom, about the middle of the frame: the slider. `final` when it was let go.
        case to(Double, final: Bool)
        /// By a factor, about a point of the page: a pinch.
        case by(Double, x: Double, y: Double)

        init?(_ name: String, _ payload: [String: ParameterValue]?) {
            func number(_ key: String) -> Double? {
                guard case .number(let value)? = payload?[key] else { return nil }
                return value
            }
            switch name {
            case "zoom":
                guard let value = number("value") else { return nil }
                self = .to(value, final: payload?["final"] == .bool(true))
            case "zoomStep":
                guard let factor = number("factor"), factor > 0, let x = number("x"), let y = number("y") else { return nil }
                self = .by(factor, x: x, y: y)
            default: return nil
            }
        }

        var action: PageAsksEditBarAction {
            switch self {
            case .to(let value, let final):
                return PageAsksEditBarAction(name: "zoom", payload: ["value": .number(value), "final": .bool(final)])
            case .by(let factor, let x, let y):
                return PageAsksEditBarAction(name: "zoomStep", payload: ["factor": .number(factor), "x": .number(x), "y": .number(y)])
            }
        }

        /// The one zoom that does what this and then `next` do, if there is one.
        func followed(by next: Zoom) -> Zoom? {
            switch (self, next) {
            // A slider let go is one step to undo; the next drag of it is another.
            case (.to(_, final: true), .to): return nil
            case (.to, .to): return next
            case (.by(let first, let x1, let y1), .by(let second, let x2, let y2)):
                // In and out again is not one zoom: the page stops each at its limit.
                guard (first >= 1) == (second >= 1) else { return nil }
                let factor = first * second
                guard abs(1 - factor) > 1e-9 else { return .by(factor, x: x2, y: y2) }
                // Two zooms about two points are one about a point between them.
                let share = second * (1 - first) / (1 - factor)
                return .by(factor, x: x1 * share + x2 * (1 - share), y: y1 * share + y2 * (1 - share))
            default: return nil
            }
        }
    }

    private weak var page: PageChannel?
    private let log: (String) -> Void
    private var zoomsInFlight = 0
    private(set) var waiting: [Zoom] = []

    public init(page: PageChannel, log: @escaping (String) -> Void = { fputs("Edit bar: \($0)\n", stderr) }) {
        self.page = page
        self.log = log
        page.beforeRequest = { [weak self] in self?.flush() }
    }

    public func perform(_ name: String, _ payload: [String: ParameterValue]?) {
        guard let zoom = Zoom(name, payload) else { return send(PageAsksEditBarAction(name: name, payload: payload)) { _ in } }
        guard zoomsInFlight > 0 else { return send(zoom) }
        if let last = waiting.last, let both = last.followed(by: zoom) { waiting[waiting.count - 1] = both } else { waiting.append(zoom) }
    }

    private func flush() {
        let zooms = waiting
        waiting = []
        for zoom in zooms { send(zoom) }
    }

    private func send(_ zoom: Zoom) {
        zoomsInFlight += 1
        send(zoom.action) { [weak self] failure in
            guard let self else { return }
            self.zoomsInFlight -= 1
            // The editor they were meant for went with the page.
            if failure == .pageGone || failure == .closed { self.waiting = [] }
            if self.zoomsInFlight == 0 { self.flush() }
        }
    }

    private func send(_ action: PageAsksEditBarAction, then done: @escaping @MainActor (PageErrorCode?) -> Void) {
        page?.send(action, mustGo: true) { [log] result in
            let failure: PageFailure
            switch result {
            case .success(let reply):
                // Not tried again: an editor that says no has been finished, and only closes.
                if !reply.ok { log("the page did not take \(action.name)") }
                return done(nil)
            case .failure(let reason): failure = reason
            }
            // After a timeout the page still has it, and does it when it comes to it.
            if failure.code != .pageGone, failure.code != .closed { log("\(action.name) was not answered: \(failure.message)") }
            done(failure.code)
        }
    }
}
