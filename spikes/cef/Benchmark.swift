import AppKit

/// Driven by benchmark.mjs. Keep normal browser startup and document handoffs intact.
@MainActor
final class CanvasBenchmark {
    private var targets: [Int]
    private var started: TimeInterval?
    private var initial = true

    init?() {
        guard let sequence = ProcessInfo.processInfo.environment["CANVAS_BENCH"] else { return nil }
        targets = sequence.split(separator: ",").compactMap { Int($0) }
        guard targets.count > 1 else { return nil }
    }

    func ready(_ app: CanvasApp) {
        let now = ProcessInfo.processInfo.systemUptime
        if let started {
            fputs("BENCH switch \((now - started) * 1000)\n", stderr)
        }
        if initial {
            initial = false
            app.select(targets.removeFirst())
        } else if targets.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.6) {
                fputs("BENCH last\n", stderr)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
            }
        } else if started == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                fputs("BENCH first\n", stderr)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.advance(app) }
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.advance(app) }
        }
    }

    private func advance(_ app: CanvasApp) {
        let next = targets.removeFirst()
        started = ProcessInfo.processInfo.systemUptime
        app.select(next)
    }
}

// Exercise AppKit hit testing as well as delivery to the newly mounted CEF editor.
extension CanvasApp {
    func rapidClickProbe(_ index: Int) {
        if probed {
            Task { @MainActor in
                let opened = try? await cefEvaluate(browser!, "document.querySelector('.crop-window') ? 'open' : 'closed'")
                success = opened == "open"
                report("Rapid click crop: " + (opened ?? "unknown"))
                NSApp.terminate(nil)
            }
            return
        }
        probed = true
        let next = index == 3 ? 2 : 3
        let document = canvas.document
        let frame = document.sheetFrames[next]
        document.scroll(frame.origin)
        let point = document.convert(CGPoint(x: frame.minX + frame.width * (next == 2 ? 0.6 : 0.24),
                                              y: frame.midY), to: nil)
        func click(_ count: Int) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: count, clickCount: count, pressure: 1)!
                window.sendEvent(event)
            }
        }
        click(1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            precondition(self.requested == next && self.pending != nil)
            click(2)
        }
    }
}
