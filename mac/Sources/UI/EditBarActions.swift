import Foundation
import ImageFlowBookCore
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
    private weak var page: PageChannel?
    private let log: (String) -> Void
    private var zoomsInFlight = 0
    private(set) var waiting: [EditBarCommand] = []

    public init(page: PageChannel, log: @escaping (String) -> Void = { fputs("Edit bar: \($0)\n", stderr) }) {
        self.page = page
        self.log = log
        page.beforeRequest = { [weak self] in self?.flush() }
    }

    public func perform(_ command: EditBarCommand) {
        guard command.isZoom else { return send(command) { _ in } }
        guard zoomsInFlight > 0 else { return send(zoom: command) }
        if let last = waiting.last, let both = last.followed(by: command) { waiting[waiting.count - 1] = both } else { waiting.append(command) }
    }

    private func flush() {
        let zooms = waiting
        waiting = []
        for zoom in zooms { send(zoom: zoom) }
    }

    private func send(zoom: EditBarCommand) {
        zoomsInFlight += 1
        send(zoom) { [weak self] failure in
            guard let self else { return }
            self.zoomsInFlight -= 1
            // The editor they were meant for went with the page.
            if failure == .pageGone || failure == .closed { self.waiting = [] }
            if self.zoomsInFlight == 0 { self.flush() }
        }
    }

    private func send(_ command: EditBarCommand, then done: @escaping @MainActor (PageErrorCode?) -> Void) {
        let action = command.action
        page?.send(PageAsksEditBarAction(action: action), mustGo: true) { [log] result in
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

extension EditBarCommand {
    var isZoom: Bool {
        switch self {
        case .zoom, .zoomStep: true
        default: false
        }
    }

    /// The one zoom that does what this and then `next` do, if there is one.
    func followed(by next: EditBarCommand) -> EditBarCommand? {
        switch (self, next) {
        // A slider let go is one step to undo; the next drag of it is another.
        case (.zoom(_, final: true), .zoom): return nil
        case (.zoom, .zoom): return next
        case (.zoomStep(let first, let x1, let y1), .zoomStep(let second, let x2, let y2)):
            // In and out again is not one zoom: the page stops each at its limit. And it takes no factor that is not above 0.
            guard first > 0, second > 0, (first >= 1) == (second >= 1) else { return nil }
            let factor = first * second
            guard abs(1 - factor) > 1e-9 else { return .zoomStep(factor: factor, x: x2, y: y2) }
            // Two zooms about two points are one about a point between them.
            let share = second * (1 - first) / (1 - factor)
            return .zoomStep(factor: factor, x: x1 * share + x2 * (1 - share), y: y1 * share + y2 * (1 - share))
        default: return nil
        }
    }

    /// As the page takes it.
    var action: EditBarAction {
        switch self {
        case .zoom(let value, let final): .zoom(value: value, final: final)
        case .zoomStep(let factor, let x, let y): .zoomStep(factor: factor, x: x, y: y)
        case .reset: .reset
        case .turn(let turn): .turn(by: turn.rawValue)
        case .place(.centerX, let value): .place(centerX: value)
        case .place(.centerY, let value): .place(centerY: value)
        case .place(.zoom, let value): .place(zoom: value)
        case .remove: .remove
        case .format(let id): .format(mark: id)
        case .item(let id, let revision, let value): .item(item: id, revision: revision, value: value)
        case .replace(let text): .replace(text: text)
        case .keep: .keep
        case .done: .done
        case .cancel: .cancel
        case .discard: .discard
        }
    }
}
