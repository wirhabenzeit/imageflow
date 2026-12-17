import AppKit

/// Driven by spikes/canvas-bench/bench.mjs when CANVAS_GESTURES=1: plays the same 60 Hz input schedule the benchmark
/// sends the Electron editor, and reports what the canvas showed.
///
/// Commands arrive as JSON lines on stdin and are answered as `GESTURES {json}` lines on stderr. Points are global
/// screen points with a top-left origin, as Electron and ScreenCaptureKit use them; times are mach_absolute_time in ns.
///
/// Synthesized events cannot carry a window location (and posting real ones needs Accessibility access), so pinch
/// steps call the scroll view's magnification handler directly with the pointer location, as AppKit's dispatch would
/// after hit testing, and scroll steps move the clip view as NSScrollView does for a precise scroll delta.
@MainActor
final class GestureBench {
    private weak var app: CanvasApp?
    private var timebase = mach_timebase_info()

    init?(_ app: CanvasApp) {
        guard ProcessInfo.processInfo.environment["CANVAS_GESTURES"] == "1" else { return nil }
        self.app = app
        mach_timebase_info(&timebase)
        Thread.detachNewThread { [weak self] in
            while let line = readLine() {
                Task { @MainActor in self?.handle(line) }
            }
        }
    }

    private var now: UInt64 { mach_absolute_time() * UInt64(timebase.numer) / UInt64(timebase.denom) }
    private var screenHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private func reply(_ value: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: value)
        fputs("GESTURES " + String(data: data, encoding: .utf8)! + "\n", stderr)
    }

    /// A rectangle in the document view, in global top-left points.
    private func global(_ rect: CGRect, from view: NSView) -> [Double] {
        guard let window = view.window else { return [] }
        let screen = window.convertToScreen(view.convert(rect, to: nil))
        return [screen.minX, screenHeight - screen.maxY, screen.width, screen.height].map(Double.init)
    }

    private func windowPoint(_ x: Double, _ y: Double) -> CGPoint {
        guard let window = app?.window else { return .zero }
        return window.convertPoint(fromScreen: CGPoint(x: x, y: screenHeight - y))
    }

    private func geometry() -> [String: Any] {
        guard let app else { return [:] }
        let canvas = app.canvas
        let document = canvas.document
        return [
            "window": global(app.window.contentView!.bounds, from: app.window.contentView!),
            "canvas": global(canvas.contentView.bounds, from: canvas.contentView),
            "sheets": document.sheetFrames.map { global($0, from: document) },
            "live": app.active ?? -1,
            "zoom": Double(canvas.magnification),
        ]
    }

    private func handle(_ line: String) {
        guard let data = line.data(using: .utf8),
              let command = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = command["cmd"] as? String else { return reply(["error": "bad command"]) }
        switch name {
        case "geometry": reply(geometry())
        case "sidebar":
            guard let app, let host = app.sidebar, let state = host.state else {
                return reply(["ready": false])
            }
            let source = command["sheet"] as? Int ?? app.requested
            switch command["op"] as? String {
            case "select": host.list.onSelect?(source)
            case "move": if let target = command["target"] as? Int { host.list.onMove?(source, target) }
            case "swap": host.list.onSwap?(source)
            case "undo", "redo": host.list.onHistory?(command["op"] as! String)
            case "rect": return reply(["rect": host.list.artworkScreenRect(row: source) ?? []])
            case "toggle": host.toggle()
            case "divider":
                if let width = command["width"] as? Double { host.split.setPosition(width, ofDividerAt: 0) }
            case "key":
                host.focus()
                if let code = command["code"] as? UInt16, let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: app.window.windowNumber, context: nil, characters: "\u{F701}",
                    charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: code) {
                    app.window.firstResponder?.keyDown(with: event)
                }
            default: break
            }
            app.window.contentView?.layoutSubtreeIfNeeded()
            let document = app.canvas.document
            let ready = !host.busy && app.pending == nil && app.active == app.requested && app.browser?.alphaValue == 1
            reply(["ready": ready, "ids": state.ids, "movable": state.movable, "swappable": state.swappable,
                   "undo": state.canUndo, "redo": state.canRedo, "selection": app.requested,
                   "revision": app.currentRevision ?? "", "canvasWidth": app.canvas.frame.width,
                   "width": host.list.frame.width, "hidden": host.list.isHidden, "focus": host.hasFocus,
                   "rendered": app.previewTask == nil && document.sheets.allSatisfy { $0.isReadable },
                   "aligned": document.sheetFrames.indices.contains(app.requested) &&
                       app.browser?.frame == document.sheetFrames[app.requested],
                   "items": document.sheets.map { $0.id.uuidString }, "status": app.status.stringValue,
                   "placeholderDraws": document.placeholderDraws, "blankedTiles": SidebarThumbnailStore.shared.blankedTiles])
        case "prepare": prepare(command)
        case "run": run(command["ticks"] as? [[String: Any]] ?? [])
        case "eval":
            // Runs a script in the embedded editor and replies with its result (probes of the editor's own frames).
            guard let app, let browser = app.browser else { return reply(["error": "no editor"]) }
            let script = command["script"] as? String ?? ""
            Task { @MainActor in
                do { self.reply(["result": try await app.cefEvaluate(browser, script) ?? NSNull()]) }
                catch { self.reply(["error": "\(error)"]) }
            }
        case "editor":
            // Experiments: hide or show the embedded editor's view.
            app?.browser?.isHidden = command["hidden"] as? Bool ?? false
            reply(["hidden": app?.browser?.isHidden ?? false])
        default: reply(["error": "unknown command " + name])
        }
    }

    /// The same starting state for every scenario: the window at its size, the canvas at fit, `sheet` live in the
    /// editor with its bottom edge at `bottom` of the viewport's height (or its centre at `center`), and every visible
    /// preview decoded.
    private func prepare(_ command: [String: Any]) {
        guard let app else { return }
        let sheet = command["sheet"] as? Int ?? 3
        let center = command["center"] as? Double ?? 0.35
        let size = command["size"] as? [Double] ?? [1100, 840]
        var frame = app.window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: size[0], height: size[1]))
        frame.origin = CGPoint(x: 120, y: screenHeight - 80 - frame.height)
        app.window.setFrame(frame, display: true)
        app.canvas.magnification = 1
        app.canvas.updateDocumentLayout(preservingViewport: false)
        if app.requested != sheet { app.select(sheet) }
        let started = now
        func settle() {
            guard let app = self.app else { return }
            let ready = app.active == sheet && app.pending == nil && app.browser?.alphaValue == 1
            if !ready {
                if self.now - started > 30_000_000_000 { return self.reply(["error": "editor not ready"]) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: settle)
                return
            }
            let document = app.canvas.document
            let clip = app.canvas.contentView
            let target = document.sheetFrames[sheet]
            let visible = clip.documentVisibleRect
            let top = (command["bottom"] as? Double).map { target.maxY - visible.height * $0 } ?? target.midY - visible.height * center
            let origin = clip.constrainBoundsRect(CGRect(x: 0, y: top, width: visible.width, height: visible.height)).origin
            clip.scroll(to: origin)
            app.canvas.reflectScrolledClipView(clip)
            // Experiment: the canvas without the embedded editor's view.
            if ProcessInfo.processInfo.environment["CANVAS_HIDE_EDITOR"] != nil { app.browser?.isHidden = true }
            // Let the previews of the new viewport decode and the editor settle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                document.display()
                self.reply(self.geometry())
            }
        }
        settle()
    }

    /// Where the document point that was at the viewport's centre when the run started is now, relative to the
    /// viewport's centre, in points: 0 when the reading position holds.
    private func anchorOffset(_ anchor: (index: Int, u: CGFloat, v: CGFloat)) -> [Double] {
        guard let app else { return [0, 0] }
        let document = app.canvas.document
        let frame = document.sheetFrames[anchor.index]
        let point = CGPoint(x: frame.minX + anchor.u * frame.width, y: frame.minY + anchor.v * frame.height)
        let visible = app.canvas.contentView.documentVisibleRect
        let magnification = app.canvas.magnification
        return [Double((point.x - visible.midX) * magnification), Double((point.y - visible.midY) * magnification)]
    }

    private func viewportAnchor() -> (index: Int, u: CGFloat, v: CGFloat) {
        guard let app else { return (0, 0, 0) }
        let document = app.canvas.document
        let visible = app.canvas.contentView.documentVisibleRect
        let center = CGPoint(x: visible.midX, y: visible.midY)
        let index = document.sheetFrames.lastIndex(where: { $0.minY <= center.y }) ?? 0
        let frame = document.sheetFrames[index]
        return (index, (center.x - frame.minX) / frame.width, (center.y - frame.minY) / frame.height)
    }

    private func visibleBlanks() -> Int {
        guard let app else { return 0 }
        let document = app.canvas.document
        let visible = app.canvas.contentView.documentVisibleRect
        return document.sheetFrames.indices.filter { index in
            index != app.active && document.placeholders.contains(index) && document.sheetFrames[index].intersects(visible)
        }.count
    }

    private func run(_ ticks: [[String: Any]]) {
        guard let app else { return }
        var events: [[String: Any]] = []
        var samples: [[String: Any]] = []
        let anchor = viewportAnchor()
        let interval: UInt64 = 16_666_667
        let start = now + interval
        var index = 0
        var finish: () -> Void = {}
        // Input is applied once per display refresh, as AppKit handles the events that arrived for a frame: a tick is
        // due when its time is before this frame's deadline. A free-running 60 Hz timer drifts against the display and
        // leaves some refreshes without input and others with two, which showed up as 33 ms gaps that a trackpad
        // (sending events faster than the display refreshes) would not cause. Chromium coalesces input per frame too.
        let step = { [weak self] in
            guard let self else { return finish() }
            while index < ticks.count, self.now + 8_000_000 >= start + UInt64(index) * interval {
                let tick = ticks[index]
                let at = self.now
                self.perform(tick)
                events.append(["i": index, "t": at])
                index += 1
            }
            samples.append(["t": self.now, "blank": self.visibleBlanks(), "anchor": self.anchorOffset(anchor),
                            "zoom": Double(app.canvas.magnification)])
            if index >= ticks.count {
                finish()
                self.reply(["events": events, "samples": samples])
            }
        }
        if #available(macOS 14.0, *) {
            let stepper = DisplayStepper { MainActor.assumeIsolated { step() } }
            let link = app.canvas.displayLink(target: stepper, selector: #selector(DisplayStepper.step(_:)))
            link.add(to: .main, forMode: .common)
            finish = { link.invalidate() }
            return
        }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + .nanoseconds(Int(interval)), repeating: .nanoseconds(Int(interval)), leeway: .nanoseconds(0))
        timer.setEventHandler { MainActor.assumeIsolated { step() } }
        finish = { timer.cancel() }
        timer.resume()
    }

    private func perform(_ tick: [String: Any]) {
        guard let app, let kind = tick["t"] as? String else { return }
        switch kind {
        case "pinch":
            let point = windowPoint(tick["x"] as! Double, tick["y"] as! Double)
            app.canvas.magnify(by: CGFloat(tick["d"] as! Double) - 1, atWindowPoint: point)
        case "scroll":
            // `dy` is how far the viewport moves down the book, in points. NSScrollView's handling of a phase-less
            // precise scroll event is to move the clip view by the delta and redraw what that exposes, which is what
            // this does. Synthesized scroll events don't do it reliably: given a phased one, NSScrollView takes the rest
            // of the gesture from the event queue, which they never enter, and a window that is not key (as under the
            // benchmark) may ignore them. AppKit's responsive scrolling is not used, as it would be for a trackpad.
            let clip = app.canvas.contentView
            var origin = clip.bounds.origin
            origin.y += CGFloat(tick["dy"] as! Double) / app.canvas.magnification
            clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin)
            app.canvas.reflectScrolledClipView(clip)
        case "resize":
            let size = tick["size"] as! [Double]
            var frame = app.window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: size[0], height: size[1]))
            frame.origin = CGPoint(x: app.window.frame.minX, y: app.window.frame.maxY - frame.height)
            app.window.setFrame(frame, display: true)
        case "stall":
            let ms = tick["ms"] as? Double ?? 500
            switch tick["target"] as? String {
            case "service":
                let pid = app.worker.processIdentifier
                kill(pid, SIGSTOP)
                DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000) { kill(pid, SIGCONT) }
            default:
                // The editor's renderer: the embedded React editor and the live sheet it shows.
                guard let browser = app.browser else { return }
                let script = "(() => { const end = performance.now() + \(ms); while (performance.now() < end) {} return 'stalled'; })()"
                Task { @MainActor in _ = try? await app.cefEvaluate(browser, script) }
            }
        default: break
        }
    }
}

/// The display link's target: it keeps a strong reference to this, not to the benchmark.
final class DisplayStepper: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @available(macOS 14.0, *) @objc func step(_ link: CADisplayLink) { action() }
}
