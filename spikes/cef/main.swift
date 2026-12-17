import AppKit

struct Reply: Decodable {
    let id: Int
    let url: String?
    let path: String?
    let error: String?
    /// Node service only: render URLs for native previews, at startup and after a finish.
    let previews: [String]?
    let preview: String?
}

@MainActor
final class CanvasApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 840),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
    let canvas = CanvasScrollView(frame: .zero)
    let status = NSTextField(labelWithString: "Starting Chromium…")
    let hint = NSTextField(labelWithString: "Temporary starter book")
    let worker = Process()
    let input = Pipe()
    var browser: NSView?
    var base: URL?
    var active: Int?
    var pending: Int?
    var serial = 0
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    #if WEBKIT
    let engine = "WebKit"
    #else
    let engine = "CEF"
    #endif
    var smoke: Bool { ProcessInfo.processInfo.environment[engine.uppercased() + "_SMOKE"] == "1" }
    var success = false
    var requested = 0
    var operation = ""
    var started = 0.0
    var settling: DispatchWorkItem?
    var lastSelection = 0.0
    var wheelMonitor: Any?
    var probed = false
    #if WEBKIT
    var snapshotter: SheetSnapshotter? = SheetSnapshotter()
    var previewURLs: [String] = []
    /// Latest book revision in the render/preview URLs, and the one when the current edit session opened.
    var currentRevision: String?
    var sessionRevision: String?
    #endif

    func applicationDidFinishLaunching(_ note: Notification) {
        if smoke {
            DispatchQueue.main.asyncAfter(deadline: .now() + 75) {
                self.report("Editor handoff timed out (window visible: \(self.window.occlusionState.contains(.visible)), app active: \(NSApp.isActive))")
                NSApp.terminate(nil)
            }
        }
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Canvas\(engine)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        let actions = NSMenu(title: "Edit")
        for (title, key) in [("Undo","z"),("Cut","x"),("Copy","c"),("Paste","v"),("Select All","a")] {
            actions.addItem(withTitle: title, action: NSSelectorFromString(title == "Select All" ? "selectAll:" : title.lowercased() + ":"), keyEquivalent: key)
        }
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = actions
        NSApp.mainMenu = menu
        window.isReleasedWhenClosed = false
        window.title = "ImageFlow · \(engine)"
        window.minSize = NSSize(width: 620, height: 440)
        window.delegate = self
        let content = window.contentView!
        hint.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [canvas, status, hint] {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            hint.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            hint.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            status.trailingAnchor.constraint(lessThanOrEqualTo: hint.leadingAnchor, constant: -8),
            status.centerYAnchor.constraint(equalTo: hint.centerYAnchor),
            canvas.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
        if ProcessInfo.processInfo.environment["CANVAS_FLOAT"] == "1" {
            // Test only: keep the window unoccluded without activating the app.
            window.level = .floating
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "png" }.sorted { $0.path < $1.path }
            // Without previews on disk, the Node service's render URLs provide them (WebKit build).
            if !files.isEmpty { show(files) } else { report("Rendering previews…") }
            canvas.document.onSelect = { [weak self] index in self?.select(index) }
            canvas.onViewportChange = { [weak self] in self?.viewportChanged() }
            // Keep ordinary trackpad scroll native over the embedded browser too.
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window, let browser = self.browser,
                      !event.modifierFlags.contains(.control),
                      browser.bounds.contains(browser.convert(event.locationInWindow, from: nil)) else { return event }
                self.canvas.scrollWheel(with: event)
                return nil
            }
            try startWorker()
        } catch { report(error.localizedDescription) }
    }

    func show(_ files: [URL]) {
        canvas.document.integralSheetFrames = true
        canvas.document.sheets = files.map(SheetItem.init)
        window.contentView!.layoutSubtreeIfNeeded()
        canvas.updateDocumentLayout(preservingViewport: false)
    }

    #if WEBKIT
    /// The book revision embedded in a render/preview URL (`/render/<revision>?…`).
    func revision(ofPreviewURL string: String) -> String? {
        guard let url = URL(string: string),
              let range = url.path.range(of: "/render/") else { return nil }
        return url.path[range.upperBound...].split(separator: "/").first.map(String.init)
    }

    /// The spread id in a preview URL's `spread` query item.
    func spread(ofPreviewURL string: String) -> String? {
        guard let components = URLComponents(string: string) else { return nil }
        return components.queryItems?.first(where: { $0.name == "spread" })?.value
    }

    /// Gives the snapshot web view the editor session the render origin requires.
    func authorizeSnapshots() async {
        guard let base, let snapshotter, let range = base.path.range(of: "/s/") else { return }
        let secret = base.path[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let cookie = HTTPCookie(properties: [.name: "if_session", .value: secret, .domain: "127.0.0.1", .path: "/"]) {
            await snapshotter.setCookie(cookie)
        }
    }

    /// Renders each sheet's preview with WebKit into the canvas directory, then shows them.
    func renderPreviews(_ urls: [String]) async throws {
        guard let snapshotter else { throw SheetSnapshotError.snapshotUnavailable }
        await authorizeSnapshots()
        let started = ProcessInfo.processInfo.systemUptime
        var files: [URL] = []
        let dump = ProcessInfo.processInfo.environment["CANVAS_SNAPSHOT_DUMP"]
        for (index, url) in urls.enumerated() {
            let file = directory.appendingPathComponent(String(format: "sheet-%03d.png", index + 1))
            let png = try await snapshotter.png(url: URL(string: url)!, pixelWidth: 2400)
            try png.write(to: file)
            if let dump {
                try? png.write(to: URL(fileURLWithPath: dump).appendingPathComponent(String(format: "snapshotter-%03d.png", index + 1)))
            }
            files.append(file)
            report("Rendering previews… \(index + 1) of \(urls.count)")
        }
        previewURLs = urls
        currentRevision = urls.lazy.compactMap { self.revision(ofPreviewURL: $0) }.first
        if ProcessInfo.processInfo.environment["CANVAS_KEEP_SNAPSHOTTER"] != "1" {
            await snapshotter.discard()
            self.snapshotter = nil
        }
        fputs("Rendered \(urls.count) previews in \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
        show(files)
    }
    #endif

    func startWorker() throws {
        let output = Pipe()
        worker.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
        worker.arguments = [CommandLine.arguments[3], "--cef", directory.appendingPathComponent("edits").path]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.standardError
        try worker.run()
        Task {
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    if let reply = try? JSONDecoder().decode(Reply.self, from: Data(line.utf8)) {
                        receive(reply)
                    } else { fputs(line + "\n", stderr) }
                }
                report("Document service stopped")
            } catch { report(error.localizedDescription) }
        }
    }

    func report(_ message: String) {
        status.stringValue = message
        fputs(message + "\n", stderr)
    }

    func placeBrowser() {
        guard let active, let browser else { return }
        let rect = canvas.document.sheetFrames[active]
        if browser.frame != rect { browser.frame = rect }
    }

    func viewportChanged() {
        placeBrowser()
        guard !smoke else { return }
        settling?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Only a scroll that moves the edited sheet fully out of view picks a new one,
            // and never right after a click (focus/zoom changes also move the viewport).
            guard ProcessInfo.processInfo.systemUptime - self.lastSelection > 0.4 else { return }
            let visible = self.canvas.documentVisibleRect
            let frames = self.canvas.document.sheetFrames
            if frames.indices.contains(self.requested), frames[self.requested].intersects(visible) { return }
            guard let index = frames.firstIndex(where: { $0.minY <= visible.midY && $0.maxY >= visible.midY }) else { return }
            if index != self.requested { self.select(index) }
        }
        settling = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: task)
    }

    func select(_ index: Int) {
        settling?.cancel()
        lastSelection = ProcessInfo.processInfo.systemUptime
        requested = index
        if canvas.document.selection != index { canvas.document.selection = index }
        advance()
    }

    func advance() {
        guard let base, pending == nil, active != requested else { return }
        if let active {
            send("finish", active)
            return
        }
        let index = requested
        active = index
        #if WEBKIT
        sessionRevision = currentRevision
        #endif
        if smoke { canvas.focusSheetForEditing(index) }
        let rect = canvas.document.sheetFrames[index]
        if let browser {
            browser.frame = rect
        } else {
            var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "sheet", value: String(index))]
            guard let view = IFCreateBrowser(rect, parts.url!.absoluteString) else {
                active = nil
                report("Cannot create embedded browser")
                return
            }
            browser = view
            view.alphaValue = 0.01
            canvas.document.addSubview(view)
        }
        report("Preparing spread \(index + 1)…")
        send("open", index)
    }

    func send(_ action: String, _ index: Int) {
        serial += 1
        pending = serial
        operation = action
        started = ProcessInfo.processInfo.systemUptime
        do {
            let command: [String: Any] = ["id": serial, "action": action, "sheet": index]
            var data = try JSONSerialization.data(withJSONObject: command)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch { pending = nil; report(error.localizedDescription) }
    }

    func receive(_ reply: Reply) {
        if reply.id == 0, let url = reply.url {
            base = URL(string: url)
            #if WEBKIT
            if canvas.document.sheets.isEmpty, let previews = reply.previews {
                Task { @MainActor in
                    do {
                        try await self.renderPreviews(previews)
                        self.select(self.smoke ? (Int(ProcessInfo.processInfo.environment["PROBE_SHEET"] ?? "") ?? 3) : self.requested)
                    } catch {
                        self.report("Previews failed: \(error.localizedDescription)")
                        if self.smoke { NSApp.terminate(nil) }
                    }
                }
                return
            }
            #endif
            select(smoke ? (Int(ProcessInfo.processInfo.environment["PROBE_SHEET"] ?? "") ?? 3) : requested)
            return
        }
        guard reply.id == pending, let index = active else { return }
        pending = nil
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        fputs("\(operation) spread \(index + 1): \(elapsed) ms\n", stderr)
        if let error = reply.error {
            report(error)
            if operation == "open" { active = nil }
            if smoke { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) } }
            return
        }
        if operation == "probe" {
            probed = true
            select(1)
            return
        }
        #if WEBKIT
        if operation == "finish", let preview = reply.preview, index < previewURLs.count {
            let previewRevision = revision(ofPreviewURL: preview)
            // A save always changes the global book revision, including for sheets that were not edited.
            // Only render this sheet's preview when a save happened during this edit session.
            // CANVAS_SNAPSHOT_FORCE is test-only: snapshot even when the sheet was not edited.
            let forced = ProcessInfo.processInfo.environment["CANVAS_SNAPSHOT_FORCE"] == "1"
            let edited = preview != previewURLs[index] && (forced || previewRevision == nil || previewRevision != sessionRevision)
            if let previewRevision { currentRevision = previewRevision }
            if edited {
                previewURLs[index] = preview
                pending = serial
                let browser = self.browser
                let revision = previewRevision
                let spread = spread(ofPreviewURL: preview)
                Task { @MainActor in
                    let started = ProcessInfo.processInfo.systemUptime
                    if let browser {
                        do {
                            // Snapshot the live editor's sheet rather than spinning up a second web view.
                            let data = try await webKitSnapshotSheet(browser, pixelWidth: 2400,
                                                                     expectedRevision: revision, expectedSpread: spread)
                            let file = self.directory.appendingPathComponent(String(format: "sheet-%03d.png", index + 1))
                            try? data.write(to: file)
                            if let dump = ProcessInfo.processInfo.environment["CANVAS_SNAPSHOT_DUMP"] {
                                try? data.write(to: URL(fileURLWithPath: dump).appendingPathComponent(String(format: "live-%03d.png", index + 1)))
                            }
                            self.canvas.document.sheets[index] = SheetItem(url: file)
                            self.canvas.document.displayIfNeeded()
                        } catch {
                            fputs("live preview spread \(index + 1) failed: \(error.localizedDescription)\n", stderr)
                        }
                    }
                    fputs("preview spread \(index + 1): \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
                    // Re-enter the ordinary finish path; `pending` still names this command.
                    self.receive(Reply(id: self.serial, url: nil, path: nil, error: nil, previews: nil, preview: nil))
                }
                return
            }
            // Revision-only URL change on an unedited sheet: keep the existing preview PNG.
            previewURLs[index] = preview
        }
        #endif
        if operation == "finish" {
            if let path = reply.path {
                let url = URL(fileURLWithPath: path)
                let item = SheetItem(url: url)
                guard item.image != nil else { report("Unreadable artwork"); return }
                canvas.document.sheets[index] = item
                try? FileManager.default.removeItem(at: url)
                canvas.document.displayIfNeeded()
            }
            browser?.alphaValue = 0.01
            window.makeFirstResponder(canvas)
            active = nil
            advance()
            return
        }
        if requested != index { advance(); return }
        placeBrowser()
        browser?.alphaValue = 1
        report("Spread \(index + 1) · Click a photo or text to edit")
        if smoke {
            precondition(browser?.window === window && browser?.superview === canvas.document)
            precondition(browser?.subviews.isEmpty == false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if !self.probed {
                    #if WEBKIT
                    Task { @MainActor in
                        do {
                            try await probeWebKit(self.browser!)
                            self.probed = true
                            self.select(1)
                        } catch {
                            self.report("WebKit probe failed \(error)")
                            NSApp.terminate(nil)
                        }
                    }
                    #else
                    self.send("probe", index)
                    #endif
                }
                else if index == 1 { self.select(3) }
                else {
                    self.success = true
                    let hold = Double(ProcessInfo.processInfo.environment["CANVAS_HOLD"] ?? "") ?? 0
                    if hold > 0 {
                        fputs("Holding \(hold) s before exit\n", stderr)
                        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { NSApp.terminate(nil) }
                    } else {
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        try? input.fileHandleForWriting.close()
        IFStopCEF()
        if smoke { exit(success ? 0 : 1) }
    }
}

guard MainActor.assumeIsolated({ IFPrepareApplication(); return IFStartCEF() }) else { fatalError("Editor startup failed") }
let application = NSApplication.shared
application.setActivationPolicy(.regular)
let delegate = MainActor.assumeIsolated { CanvasApp() }
application.delegate = delegate
application.run()
