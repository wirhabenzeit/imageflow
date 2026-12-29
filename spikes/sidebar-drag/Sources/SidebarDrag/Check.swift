import AppKit

/// Drags in the SwiftUI list with events of its own, which only this window gets: the user's pointer stays where it is. SwiftUI gives no drag to an app that is not active. Then the model is
/// told what the gesture would tell it, and nothing is found out of the gesture or of how smooth it is.
@MainActor
final class Check {
    let book: Book, window: NSWindow
    private var list: SheetListModel { book.list }
    private var hasEvents = true, start = CGPoint.zero

    init(book: Book, window: NSWindow) { (self.book, self.window) = (book, window) }

    func run() async {
        setlinebuf(stdout)
        try? await Task.sleep(for: .seconds(2))
        var failed = false
        func expect(_ holds: Bool, _ words: String) { print((holds ? "ok      " : "FAILED  ") + words); if !holds { failed = true } }
        let before = book.sheets.map(\.id)
        send(.leftMouseDown, grip(1))
        for step in 1...5 { send(.leftMouseDragged, CGPoint(x: 60 + 4 * step, y: Int(grip(1).y))); await pause(0.03) }
        hasEvents = list.drag != nil
        key(53, "\u{1b}")
        send(.leftMouseUp, grip(1))
        await pause(0.6)
        print(hasEvents ? "With mouse events" : "WITHOUT MOUSE EVENTS (the app is \(NSApp.isActive ? "active" : "not active")): the gesture is not tested, only what it leads to")

        // A sheet between others.
        await drag(from: grip(1), to: [CGPoint(x: 60, y: top(3) + 4)]) { picture("move") }
        expect(book.sheets.map(\.id) == [before[0], before[2], before[1]] + before[3...], "sheet 2 went below sheet 3")

        // Its left page onto its right one.
        let art = list.layout.rows[1].art, now = book.log.count
        await drag(from: CGPoint(x: art.minX + 10, y: art.midY - list.offset), to: [CGPoint(x: art.maxX - 10, y: art.midY - list.offset)]) { picture("swap") }
        expect(book.log.count == now + 1 && book.log.last?.contains("swapped") == true, "the pages of sheet 2 were swapped")

        // Nothing goes above the cover, and the cover stays.
        let order = book.sheets
        await drag(from: grip(1), to: [CGPoint(x: 60, y: 2)])
        await drag(from: grip(0), to: [CGPoint(x: 60, y: top(2))])
        expect(book.sheets == order, "the cover stays first")

        await drag(from: grip(1), to: [CGPoint(x: 60, y: top(3) + 4)]) {
            let isMoving = list.target != nil
            // Only a click gives the list the keys.
            if hasEvents { key(53, "\u{1b}") } else { _ = list.cancel() }
            await pause(0.1)
            expect(isMoving && list.target == nil, "Escape ends a drag that would have moved a sheet")
        }
        expect(book.sheets == order && list.drag == nil, "and nothing is moved when the button comes up")

        // Out of the list: the picture goes over what is beside it.
        await drag(from: grip(1), to: [CGPoint(x: 330, y: top(3) + 4)]) { picture("outside"); if hasEvents { key(53, "\u{1b}") } else { _ = list.cancel() } }
        expect(book.sheets == order, "Escape also ends a drag outside the list")

        // Down at the edge until the end, far past where the tile that was grabbed is drawn.
        for times in [1, 10] {
            if times > 1 { book.open(times: times); await pause(3) }
            let first = book.sheets[1].id
            list.frames = []
            await drag(from: grip(1), to: [CGPoint(x: 60, y: list.viewport.height - 3)]) { await rest(4); picture("edge-\(times)") }
            let to = book.sheets.firstIndex { $0.id == first } ?? 0, frames = list.frames.map { $0 * 1000 }.sorted()
            expect(to > 8, "\(book.sheets.count) sheets: resting at the edge took sheet 2 to \(to + 1)")
            if hasEvents, !frames.isEmpty { print(String(format: "        %d frames, median %.1f ms, 99%% %.1f ms, longest %.1f ms", frames.count, frames[frames.count / 2], frames[frames.count * 99 / 100], frames.last!)) }
            await pause(0.5)
            list.position.scrollTo(y: 0)
            await pause(0.5)
        }
        print(failed ? "FAILED" : "All passed")
        exit(failed ? 1 : 0)
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    /// The list draws no frames where nobody can see it.
    private func rest(_ seconds: Double) async {
        if hasEvents { return await pause(seconds) }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { list.tick(Date()); await pause(0.008) }
        list.frames = []
    }
    private func top(_ row: Int) -> CGFloat { list.layout.rows[row].y - list.offset }
    /// On the words below the picture, where a sheet is moved and no page is grabbed.
    private func grip(_ row: Int) -> CGPoint { CGPoint(x: 60, y: list.layout.rows[row].art.maxY + 12 - list.offset) }

    /// Points are those of the list, which is at the left and at the bottom of the window.
    private func inWindow(_ point: CGPoint) -> NSPoint { NSPoint(x: point.x, y: list.viewport.height - point.y) }
    private func send(_ type: NSEvent.EventType, _ point: CGPoint) {
        if !hasEvents {
            switch type {
            case .leftMouseDown: start = point
            case .leftMouseDragged: list.dragged(from: start, to: point)
            default: list.dropped(); list.pointerLetGo()
            }
            return
        }
        NSEvent.mouseEvent(with: type, location: inWindow(point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                           clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1).map(NSApp.sendEvent)
    }
    private func drag(from start: CGPoint, to points: [CGPoint], _ during: () async -> Void = {}) async {
        send(.leftMouseDown, start)
        var at = start
        for point in points {
            for step in 1...12 {
                send(.leftMouseDragged, CGPoint(x: at.x + (point.x - at.x) * CGFloat(step) / 12, y: at.y + (point.y - at.y) * CGFloat(step) / 12))
                await pause(0.016)
            }
            at = point
        }
        await during()
        send(.leftMouseUp, at)
        await pause(0.6)
    }
    private func key(_ code: UInt16, _ characters: String) {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code).map(window.sendEvent)
    }
    /// Of the window alone, into the folder that SIDEBAR_DRAG_PICTURES names.
    private func picture(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SIDEBAR_DRAG_PICTURES"], let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}
