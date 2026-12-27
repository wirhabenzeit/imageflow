import AppKit
import IOSurface
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowUI
#if IMAGEFLOW_WEBKIT
import ScreenCaptureKit
#endif

/// UI tests drive the app through this when `IMAGEFLOW_TEST_CONTROL=1`: JSON lines on stdin, each answered by a
/// `TEST {json}` line on stderr with the window's state.
///
///   {"cmd":"sidebar","op":"select"|"move"|"swap"|"undo"|"redo"|"toggle"|"divider"|"key"|"rect"|"state", ...}
///   {"cmd":"assets","op":"state"|"tab"|"filter"|"search"|"view"|"select"|"menu"|"toggle"|"drop", ...}   inspects and
///                                                                       drives the asset strip
///   {"cmd":"import","op":"files","paths":["/…"],"mode":"copy"|"link"}   imports through the real book-change
///                                                                       path, bypassing the Import… panel
///   {"cmd":"import","op":"drop","paths":["/…"],"option":false}   drives the strip's own file-drop handler, the
///                                                                       Option convention included
///   {"cmd":"source","op":"retry"|"offered"|"locate"|"locate-folder"|…}   drives a repair without its panel: retry
///                                                                       re-reads the sources, locate and
///                                                                       locate-folder take the chosen path directly
///   {"cmd":"layouts","op":"state"|"switch"|"toggle", ...}   inspects and drives the layout picker
///   {"cmd":"inspector","op":"state"|"set","key":…,"value":…,"scope":"spread"|"document"}   inspects and drives
///                                                                       the parameter inspector
///   {"cmd":"panels","op":"state"|"mode"|"drag"|"template","panel":"sidebar"|"inspector"|"assets",…}   switches
///                                                                       the panels' modes, or drags their edges
///   {"cmd":"surface",…}  drives the CEF surface in fractional coordinates and inspects its native state
///   {"cmd":"screenshot","path":…}  saves the window, title bar and toolbar included, as a PNG (optional
///                                  `rect`: [x, y, width, height] in window coordinates crops the capture)
///   {"cmd":"chrome"}  the toolbar's and status bar's state, with the rects a cropped capture wants
///   {"cmd":"refusals"}  the navigations, popups and downloads CEF has refused (mac/checks/sandbox.mjs)
///   {"cmd":"service","op":"state"|"retry"|"close"|"dismiss"|"drafts"}  the document service's pid and restarts, what the
///                                       window says about them, and presses the banner's buttons
///   {"cmd":"trust","op":"state"|"answer","trust":true|false}  the sheet that asks whether to trust the book's template
///                                       (its text, buttons and sites), and answers it as a click on one of its buttons
///   {"cmd":"photos","op":"state"|"status"|"change"|"delay","status":…,"ids":[…],"ms":…}  the Photos bridge's activity (requests
///                                       answered, the photos tracked, the statuses and changes reported to the service) and,
///                                       with the fake library (IMAGEFLOW_FAKE_PHOTOS), its status and requests; `status` sets
///                                       the fake's, `change` reports ids as changed, `delay` makes pictures take `ms`
///   {"cmd":"pointer",…}  drags and the motion of the canvas (PointerTestControl)
///   {"cmd":"close"}  requests normal application shutdown (the trust question, if it is up, is answered No first)
///   {"cmd":"eval","script":"..."}   evaluates a script in the embedded editor
///   {"cmd":"hiddenPages"}  what the latest hidden pages loaded, refused and replied, and the editor's cookie names
///   {"cmd":"hiddenPages","op":"brief"}  makes an editor browser and closes it while Chromium still creates it
///   {"cmd":"hiddenPages","op":"probe","files":{url: {headers, body}},"url":…,"script":…,"timeoutMs":…}  runs a
///                                                                       script in a hidden page served from `files`
///
/// Commands run one at a time in the order they arrived, each reply emitted before the next command starts,
/// so pipelined input still gets strictly ordered replies.
@MainActor
final class TestControl {
    private weak var book: BookWindowController?
    /// `{"cmd":"surface","backing":2}`: the editor paints as for a display with this many pixels per point. `window` gives the window a size,
    /// `scroll` moves the canvas by so much of the document.
    static var backingScale: CGFloat?

    init?(_ book: BookWindowController) {
        guard ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] == "1" else { return nil }
        self.book = book
        // stdin is blocking, so a plain thread feeds an ordered stream that the main actor drains.
        let (lines, source) = AsyncStream<String>.makeStream()
        Thread.detachNewThread {
            while let line = readLine() { source.yield(line) }
            source.finish()
        }
        Task { @MainActor [weak self] in
            for await line in lines {
                await self?.handle(line)
            }
        }
    }

    /// For a check of the app with books as documents, which names the window (DocumentTestControl).
    init() {}
    /// One for all windows: a recording outlasts the command that began it.
    private static let pointer = PointerTestControl()
    private var answered: [String: Any]?
    private var isAsked = false
    func answer(_ command: [String: Any], _ book: BookWindowController) async -> [String: Any] {
        isAsked = true
        await run(command, book)
        return answered ?? [:]
    }

    private func reply(_ value: [String: Any]) {
        if isAsked { answered = value; return }
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return }
        Self.emit(data)
    }

    /// The document service has the same stderr, and Node makes a pipe non-blocking for all who have it: a long reply would then be cut where the pipe is full.
    static func emit(_ reply: Data) {
        let flags = fcntl(STDERR_FILENO, F_GETFL)
        if flags & O_NONBLOCK != 0 { _ = fcntl(STDERR_FILENO, F_SETFL, flags & ~O_NONBLOCK) }
        fputs("TEST " + String(decoding: reply, as: UTF8.self) + "\n", stderr)
    }

    private func handle(_ line: String) async {
        guard let book, let command = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        else { return reply(["error": "bad command"]) }
        await run(command, book)
    }

    private func run(_ command: [String: Any], _ book: BookWindowController) async {
        guard let name = command["cmd"] as? String else { return reply(["error": "bad command"]) }
        switch name {
        case "sidebar": sidebar(command, book)
        case "canvas": canvasShows(command, book)
        case "emptyBook":
            if let choice = command["press"] as? String, !book.emptyBook.press(choice) { return reply(["error": "no choice " + choice]) }
            reply(["text": book.emptyBook.text, "choices": book.emptyBook.choices])
        case "assets": await assets(command, book)
        case "import": await imports(command, book)
        case "source": await source(command, book)
        case "layouts": layouts(command, book)
        case "inspector": inspector(command, book)
        case "panels": panels(command, book)
        case "close":
            // A window with a sheet on it cannot be closed with its close button, as for a user. The question about trusting
            // the book's template appears by itself when a check edits the template, so a close takes it down first.
            book.trustQuestion.dismiss()
            for _ in 0..<50 where book.window.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(20)) }
            reply(["closing": true])
            book.window.performClose(nil)
        case "refusals":
            #if IMAGEFLOW_CEF
            reply(["refusals": (try? JSONSerialization.jsonObject(with: Data(IFCEFRefusals().utf8))) ?? []])
            #else
            reply(["error": "only the CEF build records refusals"])
            #endif
        case "surface":
            surface(command, book)
        case "screenshot":
            await screenshot(command, book)
        case "service": serviceState(command, book)
        case "trust": await trust(command, book)
        case "photos": photos(command, book)
        case "export": exportJob(command, book)
        case "check": checkJob(command, book)
        case "zoom": zoom(command, book)
        case "toolbarMenu":
            if command["op"] as? String == "close" { book.windowToolbar.dismissMenu(); return reply(["closed": true]) }
            let id = command["id"] as? String ?? ""
            if command["op"] as? String == "titles" {
                guard let titles = book.windowToolbar.menuTitles(id) else { return reply(["error": "no such toolbar menu"]) }
                return reply(["titles": titles])
            }
            guard let rect = book.windowToolbar.popUpMenu(id) else { return reply(["error": "no such toolbar menu"]) }
            reply(["anchor": [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]])
        case "appearance":
            // For checks and screenshots: the app's own appearance, without touching the system's.
            switch command["mode"] as? String {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            default: NSApp.appearance = nil
            }
            reply(["appearance": NSApp.effectiveAppearance.name.rawValue])
        case "focus": book.toggleFocusMode(); reply(["focus": book.isFocusMode])
        case "chrome":
            chrome(command, book)
        case "wheel":
            // A turn of the wheel at a place of the window (from its lower left), by the way of a real one: past the app's monitors to the view there.
            if command["op"] as? String == "places" {
                func rect(_ view: NSView) -> [Double] { let place = view.convert(view.bounds, to: nil); return [place.minX, place.minY, place.width, place.height] }
                return reply(["panel": rect(book.assetStrip), "canvas": rect(book.canvas), "turns": book.canvas.wheelTurns])
            }
            guard let x = command["x"] as? Double, let y = command["y"] as? Double,
                  let turn = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(command["dy"] as? Double ?? 0),
                                     wheel2: Int32(command["dx"] as? Double ?? 0), wheel3: 0) else { return reply(["error": "wheel needs x and y"]) }
            guard let event = NSEvent(cgEvent: turn) else { return reply(["error": "no event"]) }
            NSApp.sendEvent(TestWheel(event, at: NSPoint(x: x, y: y), in: book.window))
            reply([:])
        case "editBar":
            let bar = book.editBar
            switch command["op"] as? String {
            case "done": bar.pressDone()
            // The crop bar: "turn" as `EditBarTurn` has it, "panel" as `CropPanel`, a value of the crop by its key, the caption.
            case "turn": EditBarTurn(rawValue: command["by"] as? String ?? "").map(bar.settings.turn)
            case "panel": bar.settings.cropPanel = (command["panel"] as? String).flatMap(EditBarController.CropPanel.init)
            case "crop":
                guard let value = command["value"] as? Double, let control = bar.settings.cropValues.states.first(where: { $0.field.target.key.text == command["key"] as? String }) else { return reply(["error": "no such value"]) }
                return reply(["set": control.commit(.number(value))])
            case "picture":
                do { try DocumentTestControl.draw(bar, to: command["path"] as? String ?? "") } catch { return reply(["error": error.localizedDescription]) }
            // A picture of the popover that is open, drawn by its views.
            case "popover":
                guard let view = NSApp.windows.first(where: { $0.isVisible && $0.className.contains("Popover") })?.contentView, let path = command["path"] as? String else { return reply(["error": "no popover"]) }
                do { try DocumentTestControl.draw(view, to: path) } catch { return reply(["error": error.localizedDescription]) }
            case "more": return reply(["shown": bar.settings.openMore()])
            case "set":
                guard let raw = command["value"], let value = Self.value(raw), let control = bar.settings.states.first(where: { $0.field.label == command["label"] as? String }) else { return reply(["error": "no such control"]) }
                return reply(["set": control.commit(value)])
            case "type":
                guard let control = bar.settings.states.first(where: { $0.field.label == command["label"] as? String }) else { return reply(["error": "no such control"]) }
                return reply(["typed": control.beginTyping(command["text"] as? String ?? "")])
            default: break
            }
            book.window.contentView?.layoutSubtreeIfNeeded()
            let frame = bar.convert(bar.bounds, to: nil), canvas = book.canvas.convert(book.canvas.bounds, to: nil)
            reply(["kind": book.editBarState.kind.rawValue, "zoom": book.editBarState.zoom, "center": book.editBarState.center.map { [$0.x, $0.y] } ?? NSNull(), "panel": bar.settings.cropPanel?.rawValue ?? NSNull(),
                   "choices": bar.settings.photo?.choices.map(\.id) ?? [], "showsSettings": bar.settings.showsPhotoSettings, "hidden": bar.isHidden, "frame": [frame.minX, frame.minY, frame.width, frame.height],
                   "canvas": [canvas.minX, canvas.minY, canvas.width, canvas.height], "titles": bar.settings.titles,
                   "values": Dictionary(bar.settings.states.map { ($0.field.label, Self.plain($0.field.value)) }, uniquingKeysWith: { first, _ in first })])
        case "descriptions":
            // What the window says of itself in tooltips and to VoiceOver.
            var said: [String] = []
            func look(at view: NSView) {
                said += [view.toolTip, view.accessibilityLabel(), view.accessibilityHelp(), (view as? NSImageView)?.image?.accessibilityDescription].compactMap { $0 }.filter { !$0.isEmpty }
                view.subviews.forEach(look)
            }
            book.window.contentView.map(look)
            reply(["descriptions": said])
        case "page": await page(command, book)
        case "presentation": await presentation(command, book)
        case "pageMenu": pageMenu(command, book)
        case "pointer": reply(await Self.pointer.run(command, book))
        case "writeText":
            // Nothing in the window writes a text yet. `stale`: against a book before the last edit.
            guard let editing = book.editing, let id = command["id"] as? String, let text = command["text"] as? String else { return reply(["error": "no text to write"]) }
            let revision = await editing.session.current.snapshot.revision
            reply(["written": await editing.write(text, to: id, basedOn: command["stale"] as? Bool == true ? BookRevision(id: "") : revision)])
        case "place":
            if let path = command["import"] as? String, let box = command["box"] as? String, let spread = book.selectedSpread {
                book.importFile(path, isPhoto: command["photo"] as? Bool == true, spread: spread, sheet: book.requested, box: box, page: (command["page"] as? String).flatMap(PageSide.init))
            }
            reply(book.placeForChecks)
        case "hiddenPages":
            await hiddenPages(command, book)
        case "eval":
            guard let browser = book.browser else { return reply(["error": "no editor"]) }
            do { reply(["result": try await book.engine.evaluate(browser, command["script"] as? String ?? "") ?? NSNull()]) }
            catch { reply(["error": error.localizedDescription]) }
        default: reply(["error": "unknown command " + name])
        }
    }

    /// `{"cmd":"presentation"}`: whether the book is presented, and how. `choose` takes that item of the menu bar, as a click does; `key` with its `code`, or a click at
    /// `click` (parts of the width and height), goes to the presentation's window, or with `"in": "book"` to the book's; `script` is evaluated in its page, and a picture of that saved to `path`.
    private func presentation(_ command: [String: Any], _ book: BookWindowController) async {
        let menus = (book.window as? BookDocumentWindow)?.menuBar?.items.compactMap(\.submenu) ?? []
        for menu in menus where menu.title == "View" { menu.update() }
        if let title = command["choose"] as? String {
            guard let menu = menus.first(where: { $0.indexOfItem(withTitle: title) >= 0 }), menu.item(withTitle: title)!.isEnabled else { return reply(["error": "no enabled menu item " + title]) }
            menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
        }
        if let key = command["key"] as? String, let code = command["code"] as? Int {
            guard let window = command["in"] as? String == "book" ? book.window : book.bookPresentation?.window else { return reply(["error": "no presentation"]) }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                // The first may have closed it.
                guard window.isVisible, let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: command["shift"] as? Bool == true ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                     windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: UInt16(code)) else { continue }
                window.sendEvent(event)
            }
        }
        if let at = command["click"] as? [Double], at.count == 2, let window = book.bookPresentation?.window {
            // To the view itself: AppKit takes the first click in a window without the keyboard for itself, and under a locked screen no window has it.
            let place = NSPoint(x: at[0] * window.frame.width, y: (1 - at[1]) * window.frame.height), view = window.contentView?.hitTest(place)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { view?.mouseDown(with: event) } else { view?.mouseUp(with: event) }
            }
        }
        for menu in menus where menu.title == "View" { menu.update() }
        let item = menus.flatMap(\.items).first { $0.action == #selector(BookWindowController.togglePresentation) }
        var state: [String: Any] = ["open": book.bookPresentation != nil, "title": item?.title ?? "", "enabled": item?.isEnabled ?? false, "windows": NSApp.windows.filter { $0 is PresentationWindow }.count]
        if let shown = book.bookPresentation {
            state["sheet"] = shown.sheet
            state["connected"] = shown.page.isConnected
            state["fills"] = shown.window.frame == shown.window.screen?.frame && shown.view.frame.size == shown.window.frame.size
            #if IMAGEFLOW_CEF
            state["surface"] = IFSurfaceDebugState(shown.view) ?? "{}"
            if let path = command["path"] as? String, let engine = book.engine as? CEFEngine {
                do { try await engine.capture(shown.view, .zero, scale: 1).write(to: URL(fileURLWithPath: path)) } catch { state["error"] = error.localizedDescription }
            }
            #endif
            if let script = command["script"] as? String {
                do { state["result"] = try await book.engine.evaluate(shown.view, script) ?? NSNull() } catch { state["error"] = error.localizedDescription }
            }
        }
        reply(state)
    }

    /// `{"cmd":"pageMenu"}`: the menu the page asked for, which waits unseen; `choose` answers it with the entry of that title, `dismiss` with none.
    /// `show` opens it on the screen, where it stays until one of these.
    private func pageMenu(_ command: [String: Any], _ book: BookWindowController) {
        guard let menu = book.pageMenu.menu else { return reply(["open": false]) }
        let titles = Self.menuTitles(menu.items)
        if let title = command["choose"] as? String {
            guard let item = Self.menuItem(titled: title, in: menu.items), item.isEnabled else { return reply(["error": "no enabled menu item " + title]) }
            _ = item.target?.perform(item.action, with: item)
            book.pageMenu.close()
        } else if command["dismiss"] as? Bool == true { book.pageMenu.close()
        } else if command["show"] as? Bool == true { book.pageMenu.track() }
        reply(["open": true, "menu": titles, "place": book.pageMenu.place.map { [Double($0.x), Double($0.y)] } ?? []])
    }

    /// How the `hold` request of a check ended: a failure's code, `answered`, or `waiting`.
    /// For all commands: each one that `DocumentTestControl` passes on has a control of its own.
    private static var heldPing = ""

    /// `{"cmd":"page","op":"state"|"ping"|"hold"|"note"|"expose"|"actions"}`: the channel to the editor page. `ping` asks the page and answers with how
    /// long that took; `length` is how long the page's answer is, `send` how long the request, `waitMs` how long the page
    /// thinks about it. `hold` sends such a request without waiting for it: `state` says how it ended. `note` sends an event that the page sends back, which `state` then shows.
    /// `expose` lets every frame of the page call the app, to see it refuse them.
    private func page(_ command: [String: Any], _ book: BookWindowController) async {
        guard let page = book.page else { return reply(["connected": false]) }
        switch command["op"] as? String {
        case "ping":
            let text = String(repeating: "x", count: command["send"] as? Int ?? 4)
            let ping = PageAsksPing(text: text, waitMs: command["waitMs"] as? Int, length: command["length"] as? Int)
            let started = ProcessInfo.processInfo.systemUptime
            do {
                let pong = try await page.request(ping)
                let took = (ProcessInfo.processInfo.systemUptime - started) * 1000
                reply(["ms": took, "length": pong.text.count, "page": page.page ?? ""])
            } catch let failure as PageFailure {
                reply(["failed": failure.code.rawValue, "message": failure.message, "page": page.page ?? ""])
            } catch { reply(["error": error.localizedDescription]) }
        case "hold":
            Self.heldPing = "waiting"
            page.send(PageAsksPing(text: "hold", waitMs: command["waitMs"] as? Int), timeout: .seconds(60)) { result in
                switch result {
                case .success: Self.heldPing = "answered"
                case .failure(let failure): Self.heldPing = failure.code.rawValue
                }
            }
            reply(["held": true])
        case "actions":
            // What the edit bar and a pinch send, in one turn of the app: each `{name, payload, count}`.
            for action in command["actions"] as? [[String: Any]] ?? [] {
                let payload = (action["payload"] as? [String: Any])?.compactMapValues { ParameterValue(jsonObject: $0) }
                for _ in 0..<(action["count"] as? Int ?? 1) { book.performEditBarAction(action["name"] as? String ?? "", payload) }
            }
            reply(["sent": true])
        case "expose":
            if let view = book.browser { book.engine.exposeChannelToFrames(view) }
            reply(["exposed": true])
        case "note":
            page.post(AppEventNote.self, PageNote(text: command["text"] as? String ?? ""))
            reply(["posted": true])
        default:
            reply(["connected": page.isConnected, "page": page.page ?? "", "refused": page.refused, "inFlight": page.inFlight,
                   "note": book.pageNote, "held": Self.heldPing, "bar": book.editBarState.kind.rawValue, "barVersion": book.editBarState.version,
                   "barAt": book.editBarAppliedAt.timeIntervalSince1970 * 1000,
                   "editing": book.reportedEditing?.active ?? false])
        }
    }

    /// `{"cmd":"trust","op":"state"|"answer","trust":Bool}`: whether the question about trusting the book's template is on
    /// show, what it says and which sites it names. `answer` clicks Trust This Book or Not Now, and waits for the sheet to go.
    private func trust(_ command: [String: Any], _ book: BookWindowController) async {
        if command["op"] as? String == "answer" {
            guard book.trustQuestion.isAsking else { return reply(["error": "no trust question is on show"]) }
            book.trustQuestion.choose(trust: command["trust"] as? Bool ?? false)
            for _ in 0..<50 where book.trustQuestion.isAsking || book.window.attachedSheet != nil {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        let state = book.trustQuestion.state
        reply(["asking": state != nil, "sheet": book.window.attachedSheet != nil,
               "message": state?.message ?? "", "detail": state?.detail ?? "",
               "buttons": state?.buttonTitles ?? [], "origins": state?.origins ?? []])
    }

    /// `{"cmd":"service", …}`: the state of the window's document service and its restart, for the restart check.
    private func serviceState(_ command: [String: Any], _ book: BookWindowController) {
        var pressed: Bool?
        switch command["op"] as? String {
        case "retry": pressed = book.banner.press("Try Again")
        case "close": pressed = book.banner.press("Close Book")
        case "dismiss": pressed = book.banner.press("OK")
        case "copy": pressed = book.banner.press("Copy Text")
        case "drafts":
            return reply(["drafts": book.drafts.json, "file": book.draftsURL.path])
        case "kill", "setAndKill", "duplicateAndKill", "importAndKill":
            // Ends this window's own service by the pid the window holds. The other ops first start an edit, which waits
            // behind the live editor's save (the request that is out when the service ends), so what the window does with
            // an edit it holds back is reached in the same turn, whatever the machine's speed.
            let pid = book.service?.processID ?? 0
            guard pid > 0 else { return reply(["error": "no service process"]) }
            switch command["op"] as? String {
            case "setAndKill":
                guard let key = command["key"] as? String, let raw = command["value"], let value = ParameterValue(jsonObject: raw) else {
                    return reply(["error": "setAndKill needs a key and a scalar value"])
                }
                let form = book.inspector.sections.parameters
                form.onChangeParameter?(Self.address(key, command["scope"], in: form.state), value.value, form.basis)
            case "duplicateAndKill":
                book.sidebar.list.onAction?("duplicate", command["sheet"] as? Int ?? book.requested)
            case "importAndKill":
                book.importFiles(paths: command["paths"] as? [String] ?? [], mode: command["mode"] as? String ?? "copy")
            default: break
            }
            kill(pid, SIGKILL)
            return reply(["killed": Int(pid)])
        default: break
        }
        let phase: String
        switch book.supervisor.phase {
        case .running: phase = "running"
        case .reconnecting: phase = "reconnecting"
        case .stopped: phase = "stopped"
        }
        var value: [String: Any] = [
            "phase": phase, "restarts": book.supervisor.restarts, "pid": Int(book.service?.processID ?? 0),
            "acceptsEdits": book.acceptsEdits, "ready": book.coordinator.ready, "failed": book.coordinator.isFailed,
            "reconnecting": book.coordinator.reconnecting, "banner": book.banner.text,
            "buttons": book.banner.buttonTitles, "editor": book.browser != nil,
            "inspectorBusy": book.inspector.busy, "sidebarBusy": book.sidebar.busy,
            "status": book.statusText, "undo": book.sidebar.state?.canUndo ?? false,
            "redo": book.sidebar.state?.canRedo ?? false,
        ]
        if let reason = book.supervisor.stoppedReason { value["reason"] = reason }
        if let pressed { value["pressed"] = pressed }
        reply(value)
    }

    /// `{"cmd":"photos", …}`: see the list above.
    private func photos(_ command: [String: Any], _ book: BookWindowController) {
        let bridge = book.service?.photos
        guard let library = book.photosLibrary else { return reply(["error": "the app reads no Photos library"]) }
        let fake = library as? FakePhotosLibrary
        switch command["op"] as? String {
        case "status":
            guard let fake, let status = command["status"] as? String else { return reply(["error": "status needs the fake library and a status"]) }
            fake.setStatus(status)
        case "change":
            guard let fake else { return reply(["error": "change needs the fake library"]) }
            fake.emitChange(command["ids"] as? [String] ?? [])
        case "delay":
            guard let fake else { return reply(["error": "delay needs the fake library"]) }
            fake.imageDelay = .milliseconds(command["ms"] as? Int ?? 0)
        default: break
        }
        var value: [String: Any] = ["status": bridge?.status ?? library.status, "fake": fake != nil, "editingReported": book.reportedEditing?.active ?? false]
        if let activity = bridge?.activity {
            value.merge(["answered": activity.answered, "cancelled": activity.cancelled, "tracked": activity.tracked, "generation": activity.generation,
                         "statusesSent": activity.statusesSent, "changesSent": activity.changesSent]) { $1 }
        }
        if let fake {
            value["requestAccessCalls"] = fake.requestAccessCalls
            value["imageRequests"] = fake.imageRequests
            value["cancelledImages"] = fake.cancelledImages
            value["trackedSets"] = fake.trackedSets
        }
        reply(value)
    }

    private func hiddenPages(_ command: [String: Any], _ book: BookWindowController) async {
        if command["op"] as? String == "brief" {
            // Closed in the turn that made it, so before Chromium was asked for its browser, or `after` some milliseconds: while Chromium creates it.
            guard let view = book.engine.makeEditorView(frame: NSRect(x: 0, y: 0, width: 200, height: 200), url: "about:blank", renderURL: nil, sites: nil,
                                                        channel: PageChannel(), server: nil) else { return reply(["error": "no browser was made"]) }
            if let after = command["after"] as? Int { try? await Task.sleep(for: .milliseconds(after)) }
            book.engine.closeEditorView(view)
            return reply(["closed": true])
        }
        guard let pages = book.editing?.pages.host ?? book.service?.pages else { return reply(["error": "this engine has no hidden pages"]) }
        guard command["op"] as? String == "probe" else { return reply(await pages.record()) }
        let files = command["files"] as? [String: [String: Any]] ?? [:]
        let request = OpenHiddenPageRequest(page: "probe-" + UUID().uuidString, script: command["script"] as? String ?? "",
            timeoutMs: command["timeoutMs"] as? Int ?? 30_000, maxLength: command["maxLength"] as? Int ?? 100_000,
            url: command["url"] as? String ?? "", network: command["network"] as? [String],
            print: command["print"] == nil ? nil : true, maxRequests: command["maxRequests"] as? Int)
        let result = await pages.open(request) { url, _ in
            guard let file = files[url] else { throw ServiceFailure(message: "Not served.") }
            return HiddenPageResponse(status: 200, headers: file["headers"] as? [String: String] ?? [:],
                                      body: Data((file["body"] as? String ?? "").utf8))
        }
        var printed: HiddenPageReply?
        if let path = command["print"] as? String, result.failure == nil {
            printed = await pages.print(PrintHiddenPageRequest(page: request.page, path: path, timeoutMs: 30_000,
                paperWidthInches: 4, paperHeightInches: 4, scale: 1, preferCSSPageSize: true, printBackground: true))
        }
        var record = await pages.record()
        record["printFailure"] = printed?.failure
        record["printMessage"] = printed?.message
        // What the app shows: a page must not be able to add to it, say with a print dialog.
        record["windows"] = NSApp.windows.filter(\.isVisible).count
        record["modal"] = NSApp.modalWindow != nil || book.window.attachedSheet != nil
        record["page"] = request.page
        record["value"] = result.value
        record["failure"] = result.failure
        record["message"] = result.message
        pages.close(request.page)
        reply(record)
    }

    private func surface(_ command: [String: Any], _ book: BookWindowController) {
        guard book.presentation.usesDocumentSurface, let view = book.browser else {
            return reply(["error": "no document surface"])
        }
        if let size = command["window"] as? [Double], size.count == 2 {
            book.window.setFrame(NSRect(x: 0, y: 0, width: size[0], height: size[1]), display: true)
            book.window.contentView?.layoutSubtreeIfNeeded()
        }
        let x = (command["x"] as? Double ?? 0.5) * view.bounds.width
        let y = (command["y"] as? Double ?? 0.5) * view.bounds.height
        let center = view.convert(NSPoint(x: x, y: y), to: nil)
        if let backing = command["backing"] as? Double { Self.backingScale = backing > 0 ? backing : nil }
        if let zoom = command["zoom"] as? Double {
            book.canvas.magnify(by: zoom / book.canvas.magnification - 1, atWindowPoint: center)
        }
        if let by = command["scroll"] as? [Double], by.count == 2 {
            let clip = book.canvas.contentView
            clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: by[0], dy: by[1])).origin)
            book.canvas.reflectScrolledClipView(clip)
        }
        #if IMAGEFLOW_CEF
        if let watch = command["watch"] as? [Double], watch.count == 2 { IFSurfaceWatch(view, watch[0], watch[1]) }
        if command["popups"] as? Bool == true { return reply(["popups": IFSurfaceDebugState(view) ?? "{}"]) }
        if let menu = command["menu"] as? Int32 {
            return reply(["chosen": IFSurfaceChooseMenuItem(view, menu)])
        }
        if let wheel = command["wheel"] as? [String: Double] {
            let handled = IFSurfaceWheelAt(view, NSPoint(x: x, y: y), wheel["dx"] ?? 0, wheel["dy"] ?? 0, true, 0)
            return reply(["consumed": handled])
        }
        if command["dismiss"] as? Bool == true { IFDismissPopup(view) }
        if command["outsideClick"] as? Bool == true {
            let point = book.statusBar.convert(.zero as NSPoint, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: book.window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.sendEvent(event) }
            }
        }
        #endif
        var flags: NSEvent.ModifierFlags = []
        for modifier in command["modifiers"] as? [String] ?? [] {
            switch modifier {
            case "command": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "option": flags.insert(.option)
            case "control": flags.insert(.control)
            default: return reply(["error": "unknown modifier " + modifier])
            }
        }
        if let mouse = command["mouse"] as? String ?? (command["click"] as? Bool == true ? "click" : nil) {
            let hit = book.window.contentView?.hitTest(center)
            guard hit === view || mouse == "drag" || mouse == "up" else {
                return reply(["error": "Surface point \(center) hit \(String(describing: hit)), visible \(view.visibleRect)"])
            }
            let types: [NSEvent.EventType]
            switch mouse {
            case "click": types = [.leftMouseDown, .leftMouseUp]
            case "move": types = [.mouseMoved]
            case "down": types = [.leftMouseDown]
            case "drag": types = [.leftMouseDragged]
            case "up": types = [.leftMouseUp]
            case "right": types = [.rightMouseDown, .rightMouseUp]
            default: return reply(["error": "unknown mouse action"])
            }
            for type in types {
                guard let event = NSEvent.mouseEvent(with: type, location: center, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: book.window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: command["count"] as? Int ?? 1, pressure: 1) else { continue }
                switch type {
                case .leftMouseDown: view.mouseDown(with: event)
                case .leftMouseUp: view.mouseUp(with: event)
                case .leftMouseDragged: view.mouseDragged(with: event)
                case .mouseMoved: view.mouseMoved(with: event)
                case .rightMouseDown: view.rightMouseDown(with: event)
                case .rightMouseUp: view.rightMouseUp(with: event)
                default: break
                }
            }
        }
        if let key = command["key"] as? String, let code = command["code"] as? UInt16 {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: book.window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: command["unmodified"] as? String ?? key, isARepeat: false,
                    keyCode: code) else { continue }
                if type == .keyDown {
                    if flags.contains(.command) {
                        if view.performKeyEquivalent(with: event) { continue }
                        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { continue }
                    }
                    book.window.firstResponder?.keyDown(with: event)
                } else { book.window.firstResponder?.keyUp(with: event) }
            }
        }
        if command["inputState"] as? Bool == true {
            guard let client = book.window.firstResponder as? NSTextInputClient else {
                return reply(["error": "no active text input client"])
            }
            let selected = client.selectedRange()
            let marked = client.markedRange()
            let caret = client.firstRect(forCharacterRange: selected, actualRange: nil)
            let screen = book.window.convertToScreen(view.convert(view.bounds, to: nil))
            let selectedText = client.attributedSubstring(forProposedRange: selected, actualRange: nil)?.string ?? ""
            let length = min(512, max(0, command["before"] as? Int ?? 0), selected.location)
            let range = NSRange(location: selected.location - length, length: length)
            let before = length > 0 ? client.attributedSubstring(forProposedRange: range, actualRange: nil)?.string : nil
            return reply(["selection": [selected.location, selected.length], "before": before ?? "",
                          "selectedText": selectedText, "caretInView": screen.intersects(caret.insetBy(dx: -1, dy: -1)),
                          "marked": client.hasMarkedText(), "markedLength": marked.length,
                          "caret": [caret.minX, caret.minY, caret.width, caret.height]])
        }
        if let marked = command["marked"] as? String {
            (book.window.firstResponder as? NSTextInputClient)?.setMarkedText(marked,
                selectedRange: NSRange(location: marked.utf16.count, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        if let text = command["text"] as? String {
            // `replace` is what an accent menu or a correction gives: the range of the text that goes.
            if let replace = command["replace"] as? [Int], replace.count == 2 {
                (book.window.firstResponder as? NSTextInputClient)?.insertText(text,
                    replacementRange: NSRange(location: replace[0], length: replace[1]))
            } else {
                book.window.firstResponder?.insertText(text)
            }
        }
        let contents = view.layer?.contents
        let surface = contents as? IOSurface
        let raster = surface?.width ?? (contents as! CGImage?)?.width ?? 0
        if command["pixel"] as? Bool == true {
            guard let surface, surface.lock(options: .readOnly, seed: nil) == 0 else {
                return reply(["pixel": []])
            }
            defer { surface.unlock(options: .readOnly, seed: nil) }
            let offset = (surface.height / 4) * surface.bytesPerRow + (surface.width / 4) * 4
            let bgra = surface.baseAddress.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
            return reply(["pixel": [bgra[2], bgra[1], bgra[0], bgra[3]]])
        }
        let rect = view.convert(view.bounds, to: book.canvas.document)
        reply(["raster": raster, "zoom": book.canvas.magnification, "layoutWidth": Double(view.bounds.width),
               "aligned": Self.matches(rect, book.expectedEditorFrame(for: book.requested))])
    }

    /// `{"cmd":"screenshot","path":…}`: saves the whole window — title bar and toolbar included — as a PNG,
    /// for the visual comparisons in mac/checks. An optional `rect`, `[x, y, width, height]` in window
    /// coordinates (origin at the window's bottom left), captures only that part: a toolbar band, a status
    /// bar, one pane. The window server's view of the app's own window needs no screen-recording
    /// permission; if that is unavailable, the view tree is drawn instead, which may not carry the frame.
    private func screenshot(_ command: [String: Any], _ book: BookWindowController) async {
        guard let path = command["path"] as? String, !path.isEmpty else {
            return reply(["error": "screenshot needs a path"])
        }
        var rect: NSRect?
        if let values = command["rect"] as? [Double], values.count == 4 {
            rect = NSRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
        let png = (command["cache"] as? Bool == true ? nil : await Self.windowServerCapture(book.window, rect: rect))
            ?? Self.cacheCapture(book.window)
        guard let png else { return reply(["error": "could not capture the window"]) }
        do {
            try png.write(to: URL(fileURLWithPath: path), options: .atomic)
            reply(["saved": path])
        } catch {
            reply(["error": error.localizedDescription])
        }
    }

    #if IMAGEFLOW_WEBKIT
    /// The WebKit build runs on macOS 14, where the window server's image list gave way to ScreenCaptureKit.
    /// Capturing the app's own window needs no screen-recording permission; the content filter's own
    /// coordinates grow from the window's top-left, so a window rectangle flips before it crops.
    private static func windowServerCapture(_ window: NSWindow, rect: NSRect?) async -> Data? {
        guard let content = try? await SCShareableContent.current,
              let scWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            return nil
        }
        let configuration = SCStreamConfiguration()
        configuration.captureResolution = .best
        configuration.showsCursor = false
        if let rect {
            configuration.sourceRect = CGRect(x: rect.minX, y: window.frame.height - rect.maxY,
                                              width: rect.width, height: rect.height)
        }
        guard let image = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: scWindow), configuration: configuration) else {
            return nil
        }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
    #else
    /// The window as the window server shows it, frame included, whole or cropped to `rect`. Capturing the
    /// app's own window is allowed without the screen-recording permission other apps' windows need.
    private static func windowServerCapture(_ window: NSWindow, rect: NSRect?) async -> Data? {
        // A rect arrives in window coordinates; the window server wants global ones, whose origin is the
        // primary display's top-left rather than AppKit's bottom-left, so the flipped rect lands on screen.
        let bounds: CGRect
        if let rect {
            let screen = window.convertToScreen(rect)
            let top = (NSScreen.screens.first ?? NSScreen.main)?.frame.maxY ?? screen.maxY
            bounds = CGRect(x: screen.minX, y: top - screen.maxY, width: screen.width, height: screen.height)
        } else {
            bounds = .null
        }
        guard let image = WindowPicture.of(window, bounds: bounds, [.bestResolution, .boundsIgnoreFraming]) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
    #endif

    /// The window's own view tree, drawn into a bitmap — the capture that needs no permission at all. The
    /// frame view above the content view carries the title bar and toolbar with it.
    private static func cacheCapture(_ window: NSWindow) -> Data? {
        guard let frameView = window.contentView?.superview else { return nil }
        let size = frameView.bounds.size
        guard size.width > 0, size.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width),
                                         pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        frameView.cacheDisplay(in: NSRect(origin: .zero, size: size), to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// `{"cmd":"chrome"}`: the window's toolbar and status bar for checks and comparisons — the items with
    /// their state and tooltips, the status bar's fields, and the window rects (in window coordinates) a
    /// cropped `screenshot` wants: the toolbar band between the content area and the window frame's top, the
    /// status bar at the bottom, and the zoom group within the toolbar.
    private func chrome(_ command: [String: Any], _ book: BookWindowController) {
        let content = book.window.contentView!.bounds
        let below = book.window.contentLayoutRect
        let toolbar = NSRect(x: 0, y: below.maxY, width: content.width, height: book.window.frame.height - below.maxY)
        let bar = book.statusBar.convert(book.statusBar.bounds, to: nil)
        let zoom = book.windowToolbar.zoomRect
        func rect(_ value: NSRect) -> [Double] { [Double(value.minX), Double(value.minY), Double(value.width), Double(value.height)] }
        reply(["status": book.statusText,
               "position": book.statusBar.positionText,
               "busy": StatusBarView.workInProgress(book),
               "items": book.windowToolbar.testState, "assetsToggle": book.statusBar.assetsToggleState,
               "window": [Double(book.window.frame.width), Double(book.window.frame.height)],
               "toolbarRect": rect(toolbar), "statusBarRect": rect(bar), "zoomRect": rect(zoom),
               "statusFieldRect": rect(book.statusBar.fieldRect), "spinnerRect": rect(book.statusBar.spinnerRect),
               "badge": book.statusBar.badgeText, "badgeRect": rect(book.statusBar.badgeRect),
               "task": book.statusBar.taskVisible, "cancelVisible": book.statusBar.cancelVisible,
               "focus": book.isFocusMode,
               "screenFrame": [Double(book.window.frame.minX), Double((NSScreen.screens.first?.frame.maxY ?? 0) - book.window.frame.maxY),
                               Double(book.window.frame.width), Double(book.window.frame.height)],
               "sidebarMode": book.sidebar.mode.rawValue,
               "inspectorMode": book.inspector.mode.rawValue,
               "assetsMode": book.assetsMode.rawValue])
    }

    /// `{"cmd":"export","op":"state"|"run"|"cancel","surface":"content"|"cover"|"proof","path":"/…/Book.pdf"}`: the
    /// exports without their save panel; `run` exports to `path`. With `"asks":true` an export with problems asks as it does for the user, and
    /// `"op":"answer","exports":true|false` answers. `"perSheet"` and `"cover"` are the choices of a proof, which are otherwise those made last.
    private func exportJob(_ command: [String: Any], _ book: BookWindowController) {
        let jobs = book.jobs
        switch command["op"] as? String {
        case "run":
            guard let path = command["path"] as? String else { return reply(["error": "export needs a path"]) }
            jobs.asksInChecks = command["asks"] as? Bool == true
            guard command["surface"] as? String == "proof" else {
                jobs.export(cover: command["surface"] as? String == "cover", to: URL(fileURLWithPath: path))
                break
            }
            if let density = command["perSheet"] as? Int { jobs.proofChoices.choose(spreadsPerSheet: density) }
            if let cover = command["cover"] as? Bool { jobs.proofChoices.includesCover = cover }
            jobs.exportProof(to: URL(fileURLWithPath: path))
        case "answer": jobs.question.state?.answer(command["exports"] as? Bool == true)
        case "cancel": jobs.cancelExport()
        default: break
        }
        let asked = jobs.question.state
        reply(["question": asked.map { [$0.title, $0.problems, $0.consequence] } ?? [], "perSheet": jobs.proofChoices.spreadsPerSheet, "withCover": jobs.proofChoices.includesCover, "canProof": jobs.canExportProof,
               "exporting": jobs.exporting, "outcome": jobs.lastOutcome, "progress": jobs.progress?.text ?? "",
               "done": jobs.progress?.done ?? -1, "total": jobs.progress?.total ?? -1,
               "hasCover": jobs.info?.hasCover ?? false, "title": jobs.info?.title ?? "", "status": book.statusText])
    }

    /// `{"cmd":"check","op":"state"|"run"|"open"|"close"|"go"|"next"|"previous"|"toggle"|"snapshot"}`: the
    /// book check's report, badge and panel. `run` checks again, `open` shows the panel of the book (or of the sheet
    /// `"sheet"`), `go` clicks the first place in it, `next`/`previous` click its ‹ ›, `toggle` opens or closes the row
    /// `"row"`.
    private func checkJob(_ command: [String: Any], _ book: BookWindowController) {
        let jobs = book.jobs, check = book.check, state = check.state
        switch command["op"] as? String {
        case "run": jobs.runCheck()
        case "open": check.show(scope: command["sheet"] as? String)
        case "close": check.close()
        case "go":
            if let item = state.visibleRows.flatMap(\.items).first(where: { $0.target != nil }) { state.visit(item) }
        case "next": state.step(forward: true)
        case "previous": state.step(forward: false)
        case "toggle": if let row = command["row"] as? String { state.toggle(row) }
        case "snapshot":
            guard let path = command["path"] as? String, let view = check.panel?.contentView?.superview, check.isShown,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                return reply(["error": "could not capture the Book check panel"])
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]), (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil else {
                return reply(["error": "could not write the picture of the panel"])
            }
            return reply(["saved": path, "window": check.panel?.windowNumber ?? 0])
        default: break
        }
        let ids = book.sidebar.state?.ids ?? []
        let stops: [[String: Any]] = state.stops.map { item in
            ["spread": item.target ?? NSNull(), "sheet": item.target.flatMap { ids.firstIndex(of: $0) }.map { $0 as Any } ?? NSNull()]
        }
        let rows: [[String: Any]] = state.visibleRows.map { row in
            ["key": row.key, "level": row.level.rawValue, "title": row.title, "sentence": row.sentence, "count": row.items.count,
             "places": row.items.map { item in [state.name(of: item), state.pageText(of: item) ?? "", state.note(of: item) ?? ""] }]
        }
        reply(["ready": jobs.report != nil, "checking": jobs.checking, "state": jobs.report?.state ?? "",
               "errors": jobs.errorCount, "warnings": jobs.warningCount, "badge": jobs.badgeText,
               "findings": jobs.findings.map { ["code": $0.code ?? "", "message": $0.message, "severity": $0.severity, "places": $0.places.map(\.text), "file": $0.fileText ?? ""] },
               "stops": stops, "rows": rows, "heading": state.heading, "scope": state.scope ?? "",
               "panel": check.isShown, "position": state.positionText,
               "stepCount": state.stops.count, "selected": book.requested,
               "canvasSelection": book.canvas.document.selection,
               "ids": ids])
    }

    /// `{"cmd":"zoom","op":"state"|"actual"|"fit"|"in"|"out"}`: the canvas's print-size zoom.
    private func zoom(_ command: [String: Any], _ book: BookWindowController) {
        switch command["op"] as? String {
        case "actual": book.windowToolbar.zoomActualSize()
        case "fit": book.resetZoomToFit()
        case "in": book.windowToolbar.zoomIn()
        case "out": book.windowToolbar.zoomOut()
        default: break
        }
        let canvas = book.canvas
        let sheet = canvas.document.sheetFrames.first
        let visible = canvas.contentView.bounds
        reply(["magnification": canvas.magnification, "percent": canvas.printZoom * 100, "fitted": canvas.isFitted,
               "visible": [visible.minX, visible.minY, visible.width, visible.height],
               "approximate": canvas.displayScale.approximate, "pointsPerMM": canvas.displayScale.pointsPerMillimeter,
               "sheetWidthMM": canvas.sheetWidthMM.map { Double($0) } ?? 0,
               "sheetWidthPoints": Double((sheet?.width ?? 0) * canvas.magnification),
               "actualMagnification": canvas.actualSizeMagnification.map { Double($0) } ?? 0,
               "label": book.windowToolbar.testState.first { $0["id"] as? String == "zoom" }?["value"] as? String ?? ""])
    }

    /// `{"cmd":"canvas","op":"state"|"hover"|"menu"|"click"|"pan"}`: what the canvas shows over and around its sheets.
    private func canvasShows(_ command: [String: Any], _ book: BookWindowController) {
        let canvas = book.canvas, document = canvas.document, shows = book.canvasShows
        func numbers(_ rect: CGRect) -> [Double] { [rect.minX, rect.minY, rect.width, rect.height] }
        let sheet = command["sheet"] as? Int ?? book.requested
        func point() -> CGPoint? {
            guard document.sheetFrames.indices.contains(sheet) else { return nil }
            let frame = document.sheetFrames[sheet]
            return CGPoint(x: frame.minX + frame.width * (command["x"] as? Double ?? 0.5), y: frame.minY + frame.height * (command["y"] as? Double ?? 0.5))
        }
        switch command["op"] as? String {
        case "hover": document.hover(at: point())
        case "key": _ = book.step(command["key"] as? String ?? "")
        case "menu":
            guard let menu = document.onMenu?(sheet) else { return reply(["titles": [String]()]) }
            if let title = command["press"] as? String {
                guard let item = menu.items.first(where: { $0.title == title }), let action = item.action else { return reply(["error": "no item " + title]) }
                return reply(["done": NSApp.sendAction(action, to: item.target, from: item)])
            }
            return reply(["titles": menu.items.filter { !$0.isSeparatorItem }.map(\.title)])
        case "click":
            // By the way of real events, on a sheet's preview or in its live editor.
            guard let point = point() else { return reply(["error": "no sheet"]) }
            document.ensureRectVisible(NSRect(origin: point, size: CGSize(width: 1, height: 1)), padding: 5)
            let location = document.convert(point, to: nil)
            guard book.window.contentView?.hitTest(location)?.isDescendant(of: document) == true else { return reply(["error": "the click would miss the canvas"]) }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: book.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map(NSApp.sendEvent)
            }
        case "pan":
            // Space, a drag of `by` points over the canvas, and the key up, by the way of real events.
            guard let by = command["by"] as? [Double], by.count == 2 else { return reply(["error": "pan needs by"]) }
            book.window.makeFirstResponder(document)
            let before = canvas.contentView.bounds.origin
            let start = canvas.convert(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
            func key(_ type: NSEvent.EventType) {
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: book.window.windowNumber,
                                 context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49).map(NSApp.sendEvent)
            }
            func mouse(_ type: NSEvent.EventType, _ at: NSPoint) {
                NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: book.window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map(NSApp.sendEvent)
            }
            let end = NSPoint(x: start.x + by[0], y: start.y + by[1])
            key(.keyDown); mouse(.leftMouseDown, start); mouse(.leftMouseDragged, end); mouse(.leftMouseUp, end); key(.keyUp)
            let after = canvas.contentView.bounds.origin
            return reply(["moved": [after.x - before.x, after.y - before.y], "magnification": canvas.magnification])
        default: break
        }
        let hover = document.hoverView?.hover.map { hover in ["sheet": numbers(hover.sheet), "box": hover.box.map(numbers) ?? []] }
        let overlays = document.guideViews.sorted { $0.key < $1.key }.map { index, view in
            ["sheet": index, "frame": numbers(view.frame), "kinds": view.guides.map(\.kind.rawValue)] as [String: Any]
        }
        let topmost = document.subviews.last
        reply(["columns": document.columns, "grid": shows.isGrid, "cover": shows.showsCover, "guides": document.showsGuides,
               "frames": document.sheetFrames.map(numbers), "selected": book.requested, "ids": book.sidebar.state?.ids ?? [],
               "captions": document.captions.map { ["title": $0.title, "mark": $0.mark?.rawValue ?? "", "symbol": $0.symbolName ?? ""] },
               "shown": overlays, "hover": hover ?? NSNull(), "width": document.bounds.width,
               "guidesOnTop": document.guideViews.values.contains { $0 === topmost }])
    }

    private func sidebar(_ command: [String: Any], _ book: BookWindowController) {
        let sidebar = book.sidebar!
        guard let state = sidebar.state else { return reply(["ready": false]) }
        let list = sidebar.list
        let sheet = command["sheet"] as? Int ?? book.requested
        switch command["op"] as? String {
        case "select": list.onSelect?(sheet)
        case "press", "click":
            // A key to the list, or a click on a row with ⌘ or ⇧, by the way of real events.
            var flags: NSEvent.ModifierFlags = []
            if command["command"] as? Bool == true { flags.insert(.command) }
            if command["shift"] as? Bool == true { flags.insert(.shift) }
            if command["op"] as? String == "click" {
                guard list.click(row: sheet, modifiers: flags) else { return reply(["error": "no row"]) }
            } else {
                guard let code = command["code"] as? Int, let characters = command["characters"] as? String else { return reply(["error": "key needs code and characters"]) }
                list.press(code: UInt16(code), characters: characters, modifiers: flags)
            }
            return reply(["selected": list.selectedIDs, "requested": book.requested, "ids": state.ids, "undo": book.editing?.undoLabel ?? NSNull()])
        case "selection":
            let can = list.groupActions?(Set(list.selectedIDs))
            return reply(["selected": list.selectedIDs, "requested": book.requested, "ids": state.ids, "undo": book.editing?.undoLabel ?? NSNull(),
                          "can": can.map { ["duplicate": $0.duplicate, "delete": $0.delete, "up": $0.up, "down": $0.down, "start": $0.start, "end": $0.end] } ?? NSNull(),
                          "menu": list.contextMenu(forRow: sheet)?.items.filter { !$0.isSeparatorItem }.map { ["title": $0.title, "enabled": $0.isEnabled] as [String: Any] } ?? []])
        case "previewClick":
            let document = book.canvas.document
            guard document.sheetFrames.indices.contains(sheet) else { return reply(["error": "no sheet"]) }
            let frame = document.sheetFrames[sheet]
            let point = NSPoint(x: frame.minX + frame.width * (command["x"] as? Double ?? 0.5),
                                y: frame.minY + frame.height * (command["y"] as? Double ?? 0.5))
            document.ensureRectVisible(NSRect(origin: point, size: CGSize(width: 1, height: 1)), padding: 5)
            let location = document.convert(point, to: nil)
            guard book.window.contentView?.hitTest(location) === document else {
                return reply(["error": "click did not hit a preview"])
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: book.window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { document.mouseDown(with: event) }
                else { document.mouseUp(with: event) }
            }
        case "move": if let target = command["target"] as? Int { list.onMove?(sheet, target) }
        case "swap":
            list.onSwap?(sheet)
            // The window as it is at once.
            if let path = command["path"] as? String { try? Self.cacheCapture(book.window)?.write(to: URL(fileURLWithPath: path)) }
        case let op? where op == "undo" || op == "redo": list.onHistory?(op)
        case let op? where op == "add" || op == "duplicate" || op == "delete" || op == "start" || op == "end":
            list.onAction?(op, sheet)
        case "changeLayout":
            // The Change Layout submenu's own path, for the sheet the menu belongs to.
            if let definition = command["definition"] as? String { list.onChangeLayout?(sheet, definition) }
        case "up": list.moveSelection(by: -1)
        case "down": list.moveSelection(by: 1)
        case "menu":
            // The sheet's context menu: its titles in order, or `choose` fires the item with that title.
            guard let menu = list.contextMenu(forRow: sheet) else { return reply(["error": "no menu for sheet \(sheet)"]) }
            if let title = command["choose"] as? String {
                guard let item = Self.menuItem(titled: title, in: menu.items), item.isEnabled else {
                    return reply(["error": "no enabled menu item " + title])
                }
                item.target?.perform(item.action, with: item)
            }
            if command["show"] as? Bool == true, let rect = list.artworkScreenRect(row: sheet) {
                // Opens the real menu on screen for a screenshot; the reply comes at once.
                let point = NSPoint(x: rect[0] + rect[2] * 0.5, y: (NSScreen.screens.first?.frame.height ?? 0) - rect[1] - rect[3] * 0.5)
                // Tracking the menu blocks this queue's commands, so the menu closes itself after `seconds`.
                let seconds = command["seconds"] as? Double ?? 3
                DispatchQueue.main.async {
                    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { menu.cancelTracking() }
                    menu.popUp(positioning: nil, at: point, in: nil)
                }
            }
            return reply(["menu": Self.menuTitles(menu.items)])
        case "settings":
            // The sidebar's Book settings section: fold or unfold it, read its fields, or set one.
            let section = list.bookSettings
            if let collapsed = command["collapsed"] as? Bool { section.isOpen = !collapsed }
            if let key = command["set"] as? String, let raw = command["value"],
               let value = Self.value(raw) {
                section.onChangeParameter?(ParameterAddress(sheet: nil, key: ExactString(key)), value, section.basis)
            }
            if let format = command["format"] as? String { section.onChangeFormat?(format) }
        case "rect": return reply(["rect": list.artworkScreenRect(row: sheet) ?? []])
        case "toggle": sidebar.toggle()
        case "divider":
            if let width = command["width"] as? Double, let split = sidebar.split.sidebarSplit {
                split.setPosition(width, ofDividerAt: 0)
                sidebar.split.sidebar.noteWidth()
            }
        case "key":
            sidebar.focus()
            if let code = command["code"] as? UInt16, let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: book.window.windowNumber, context: nil, characters: "\u{F701}",
                charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: code) {
                book.window.firstResponder?.keyDown(with: event)
            }
        default: break
        }
        book.window.contentView?.layoutSubtreeIfNeeded()
        let document = book.canvas.document
        let ready = !sidebar.busy && book.pending == nil && book.active == book.requested && book.browser?.alphaValue == 1
        let hasFrame = book.browser?.layer?.contents != nil
        var labels: [[String: Any]] = []
        if let known = state.labels {
            labels = known.map { ["pages": $0.pages, "name": $0.name] }
        }
        var actions: [[String: Any]] = []
        if let known = state.actions {
            actions = known.map { ["add": $0.add, "duplicate": $0.duplicate, "delete": $0.delete, "up": $0.up, "down": $0.down,
                                   "start": $0.start, "end": $0.end] }
        }
        let layouts: [[String: Any]] = (state.layouts ?? []).map {
            ["current": $0.current.map { $0 as Any } ?? NSNull(), "choices": $0.choices.map { ["id": $0.id, "label": $0.label] }]
        }
        let formats = list.bookSettings.formatChoices
        let format: Any = formats.isEmpty ? NSNull() : ["ids": formats.map(\.id), "labels": formats.map(\.label),
            "selected": list.bookSettings.format.map { $0 as Any } ?? NSNull()] as [String: Any]
        var bookInfo: [String: Any] = [:]
        if let known = state.book {
            bookInfo = ["title": known.title, "pages": known.pages, "spreads": known.spreads,
                        "cover": known.cover, "coverLabel": known.coverLabel.map { $0 as Any } ?? NSNull()]
        }
        reply(["editorFocus": book.window.firstResponder === book.browser,
               "ready": ready && (!book.presentation.usesDocumentSurface || hasFrame),
               "opening": book.coordinator.pending?.action == .open, "hasFrame": hasFrame, "ids": state.ids, "movable": state.movable, "swappable": state.swappable,
               "labels": labels, "actions": actions, "layouts": layouts, "book": bookInfo,
               "settingsFormat": format,
               "undo": state.canUndo, "redo": state.canRedo, "selection": book.requested,
               "canvasSelection": document.selection,
               "revision": book.currentRevision ?? "", "canvasWidth": book.canvas.frame.width,
               "width": sidebar.occupiedWidth, "hidden": sidebar.mode == .hidden, "focus": sidebar.hasFocus,
               "settingsOpen": list.bookSettings.isOpen, "panelLabels": PanelLabel.heights ?? [:],
               "settingsVisible": sidebar.mode == .expanded,
               "settingsFields": list.bookSettings.visibleFields.map(\.target.key.text),
               "rendered": book.previewTask == nil && document.sheets.allSatisfy(\.isReadable),
               "aligned": document.sheetFrames.indices.contains(book.requested)
                   && Self.matches(book.editorContainer?.frame, book.expectedEditorFrame(for: book.requested)),
               "swapped": zip(state.ids, document.sheets).filter { $1.isExchanged }.map(\.0), "coversLiveSheet": book.swappedLiveSheet != nil,
               "items": document.sheets.map(\.id.uuidString), "placeholders": zip(state.ids, document.sheets).filter { !$1.isReadable }.map(\.0), "status": book.statusText,
               "placeholderDraws": document.placeholderDraws,
               "blankedTiles": SidebarThumbnailStore.shared.blankedTiles])
    }

    /// `{"cmd":"assets", …}`: the strip's state for checks, plus the actions that drive it. A drop goes to the page as one
    /// on the live editor does, with x and y as fractions of the editor view; `pointer` has the drag before it.
    /// Whether a frame sits within a point of the expected one.
    private static func matches(_ frame: NSRect?, _ expected: NSRect) -> Bool {
        guard let frame else { return false }
        return abs(frame.minX - expected.minX) <= 1 && abs(frame.minY - expected.minY) <= 1
            && abs(frame.width - expected.width) <= 1 && abs(frame.height - expected.height) <= 1
    }

    private func assets(_ command: [String: Any], _ book: BookWindowController) async {
        let strip = book.assetStrip
        var dropped: Bool?
        var menuTitles: [String]?
        switch command["op"] as? String {
        case "tab":
            if let raw = command["tab"] as? String, let kind = AssetKind(rawValue: raw) { strip.setTab(kind) }
        case "filter":
            // A placement name, or the filter's fields.
            var filter = AssetFilter.all
            if let raw = command["filter"] as? String, let placement = AssetFilter.Placement(rawValue: raw) { filter.placement = placement }
            if let raw = command["placement"] as? String, let placement = AssetFilter.Placement(rawValue: raw) { filter.placement = placement }
            if let stars = command["minRating"] as? Int { filter.minRating = stars }
            if let raw = command["flag"] as? String, let flag = AssetFilter.Flag(rawValue: raw) { filter.flag = flag }
            if let colors = command["colors"] as? [String] { filter.colors = Set(colors.compactMap(AssetColorLabel.init(rawValue:))) }
            if let sources = command["sources"] as? [String] { filter.sources = Set(sources) }
            strip.setFilter(filter)
        case "search":
            strip.setSearch(command["text"] as? String ?? "")
        case "view":
            var options = strip.viewOptions
            if let raw = command["sort"] as? String, let sort = AssetViewOptions.PhotoSort(rawValue: raw) { options.photoSort = sort }
            if let raw = command["textSort"] as? String, let sort = AssetViewOptions.TextSort(rawValue: raw) { options.textSort = sort }
            if let raw = command["grouping"] as? String, let grouping = AssetViewOptions.Grouping(rawValue: raw) { options.grouping = grouping }
            if let show = command["showCaptureTime"] as? Bool { options.showCaptureTime = show }
            if let show = command["showSourceIndicators"] as? Bool { options.showSourceIndicators = show }
            if let marks = command["hiddenMarks"] as? [String] { options.hiddenMarks = Set(marks.compactMap(AssetViewOptions.Mark.init)) }
            if let minutes = command["gapMinutes"] as? Int { options.gapMinutes = minutes }
            strip.setViewOptions(options)
        case "select":
            strip.select(ids: command["ids"] as? [String] ?? [], chooses: true)
        case "shot":
            // The strip as drawn, for the visual comparisons.
            guard let path = command["path"] as? String else { return reply(["error": "shot needs a path"]) }
            let shot = (command["menu"] as? String).map { Self.menuShot(strip, menu: $0, path: path) } ?? Self.shot(strip, path: path)
            guard shot else {
                return reply(["error": "could not capture the strip"])
            }
        case "menu":
            // The context menu of the selection, or a pull-down's items; `choose` runs the item with that title.
            let items: [NSMenuItem]
            switch command["menu"] as? String {
            case "view": items = strip.viewMenuItems()
            default: items = strip.contextMenu()?.items ?? []
            }
            if let title = command["choose"] as? String {
                guard let item = Self.menuItem(titled: title, in: items) as? AssetMenuItem, item.isEnabled else {
                    return reply(["error": "no enabled menu item " + title])
                }
                item.fire()
                // Navigation and placement run on the main actor after the item returns.
                try? await Task.sleep(for: .milliseconds(100))
            }
            menuTitles = Self.menuTitles(items)
        case "popover":
            // The Filter popover (C-8): `open`, `close`, or `choose` the control with that title; it stays open.
            switch command["do"] as? String {
            case "open": strip.openFilterPopover()
            case "close": strip.closeFilterPopover()
            case "shot":
                guard let path = command["path"] as? String, let content = strip.filterPopoverContent, Self.shot(content, path: path) else {
                    return reply(["error": "could not capture the popover"])
                }
            case "choose":
                guard let title = command["title"] as? String, strip.chooseInFilterPopover(titled: title) else {
                    return reply(["error": "no popover control " + (command["title"] as? String ?? "")])
                }
            default: break
            }
            menuTitles = strip.filterPopoverTitles()
        case "chip":
            guard let label = command["label"] as? String, strip.removeChip(labeled: label) else {
                return reply(["error": "no chip " + (command["label"] as? String ?? "")])
            }
        case "toggle":
            book.statusBar.clickAssetsToggle()
        case "drop":
            guard let browser = book.browser, browser.alphaValue >= 0.5, let id = command["id"] as? String else {
                return reply(["error": "drop needs a live editor and an asset id"])
            }
            let kind = AssetKind(rawValue: command["kind"] as? String ?? "") ?? .photo
            let size = browser.bounds.size
            let fx = min(max(command["x"] as? Double ?? 0.5, 0), 1)
            let fy = min(max(command["y"] as? Double ?? 0.5, 0), 1)
            let inView = NSPoint(x: fx * size.width, y: browser.isFlipped ? fy * size.height : (1 - fy) * size.height)
            let place = book.pointInEditor(browser.convert(inView, to: nil)) ?? .zero
            dropped = await withCheckedContinuation { answer in book.dragBridge.drop(kind: kind, id: id, at: place) { answer.resume(returning: $0) } }
        case "peek":
            // The strip as the app keeps it: nothing is read anew.
            break
        case "state", nil:
            // Inspection stays cheap but fresh: a fire-and-forget query lands before the next read.
            book.refreshAssets()
        default:
            return reply(["error": "unknown assets op"])
        }
        book.window.contentView?.layoutSubtreeIfNeeded()
        let state = book.assets
        // What an import or repair changed, for the import check: each source's provider and state, and the
        // book's own copy-or-link policy a drop follows. Built apart from the big literal, so the dictionary
        // stays type-checkable.
        var providers: [String: Any] = [:]
        var sourceStates: [String: Any] = [:]
        var sourceProblems: [String: Any] = [:]
        var sourcePending: [String: Bool] = [:]
        var thumbnails: [String: Any] = [:]
        if let state {
            for photo in state.photos {
                providers[photo.id] = photo.provider ?? NSNull()
                sourceStates[photo.id] = photo.sourceState ?? NSNull()
                sourceProblems[photo.id] = photo.sourceProblem ?? NSNull()
                sourcePending[photo.id] = photo.sourcePending == true
                thumbnails[photo.id] = photo.thumbnailPath ?? NSNull()
            }
            for text in state.texts {
                providers[text.id] = text.provider ?? NSNull()
                sourceStates[text.id] = text.sourceState ?? NSNull()
            }
            for file in state.fileList {
                providers[file.id] = file.provider ?? NSNull()
                sourceStates[file.id] = file.sourceState ?? NSNull()
            }
        }
        let tiles = strip.tileFrames
        var value: [String: Any] = [
            "visible": book.assetsVisible,
            "chips": strip.chipTitles,
            "tabs": strip.tabTitles,
            "popoverShown": strip.filterPopoverVisible,
            "files": state?.fileList.map(\.id) ?? [],
            "fileNames": state.map { Dictionary(uniqueKeysWithValues: $0.fileList.map { ($0.id, $0.fileName) }) } ?? [:],
            "offersFiles": state?.offersFiles ?? false,
            "tiles": tiles.map { ["x": $0.minX, "y": $0.minY, "width": $0.width, "height": $0.height] },
            "stripHeight": strip.frame.height,
            "scrolledBy": strip.scrolledBy,
            "preferredHeight": strip.preferredHeight,
            "bar": ["width": strip.barFrame.width, "height": strip.barFrame.height, "buttons": strip.barButtonTitles, "searchWidth": strip.searchWidth, "controls": Self.barControls(strip)],
            "badges": strip.tileBadgeTexts,
            "cards": strip.cardParts.mapValues { $0.map { ["name": $0.name, "text": $0.text, "frame": [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height]] as [String: Any] } },
            "gapMinutes": strip.viewOptions.gapMinutes,
            "showSourceIndicators": strip.viewOptions.showSourceIndicators,
            "tab": strip.activeTab.rawValue,
            "filter": strip.activeFilter.placement.rawValue,
            "filterActive": strip.activeFilter.isActive,
            "search": strip.searchText,
            "sort": strip.viewOptions.photoSort.rawValue,
            "grouping": strip.viewOptions.grouping.rawValue,
            "displayedIDs": strip.displayedIDs,
            "selectedIDs": strip.selectedIDs,
            "sections": strip.sectionLabels,
            "captured": state.map { Dictionary(uniqueKeysWithValues: $0.photos.map { ($0.id, $0.captured ?? "") }) } ?? [:],
            "titles": state.map { Dictionary($0.photos.map { ($0.id, $0.title) } + $0.texts.map { ($0.id, $0.title) }) { first, _ in first } } ?? [:],
            "sheet": book.requested,
            "photoPlaces": state.map { Dictionary(uniqueKeysWithValues: $0.photos.map { ($0.id, ($0.places ?? []).map(\.sheet)) }) } ?? [:],
            "photos": state?.photos.count ?? 0,
            "texts": state?.texts.count ?? 0,
            "visibleCount": strip.visibleCount,
            "photoUsage": state.map { Dictionary(uniqueKeysWithValues: $0.photos.map { ($0.id, $0.usage) }) } ?? [:],
            "textUsage": state.map { Dictionary(uniqueKeysWithValues: $0.texts.map { ($0.id, $0.usage) }) } ?? [:],
            "unusedPhotos": state?.photos.filter(\.unused).count ?? 0,
            "unusedTexts": state?.texts.filter(\.unused).count ?? 0,
            "providers": providers,
            "sourceStates": sourceStates,
            "sourceProblems": sourceProblems,
            "sourcePending": sourcePending,
            "thumbnails": thumbnails,
            "tileThumbnails": strip.tileThumbnailStates,
            "importMode": state?.importMode ?? "copy",
            "height": book.canvas.frame.height,
            "status": book.statusText,
        ]
        if let selected = strip.selectedID { value["selectedID"] = selected } else { value["selectedID"] = NSNull() }
        if let dropped { value["dropped"] = dropped }
        if let menuTitles { value["menu"] = menuTitles }
        reply(value)
    }

    /// A book-changing command's outcome, once its reply arrived: the service's notice or its error, with the
    /// strip's fresh state already applied by the window's reply path.
    private static func changeOutcome<R: ServiceRequest>(
        _ book: BookWindowController, _ operation: DocumentCoordinator.Operation,
        _ request: @escaping (_ sheet: Int) -> R) async -> [String: Any] where R.Reply == BookEdit {
        await withCheckedContinuation { (continuation: CheckedContinuation<[String: Any], Never>) in
            book.runBookChange(operation, completion: { result in
                var outcome: [String: Any] = [
                    "photos": book.assets?.photos.count ?? 0,
                    "texts": book.assets?.texts.count ?? 0,
                    "files": book.assets?.fileList.count ?? 0,
                    "status": book.statusText,
                    "error": NSNull(),
                    "message": NSNull(),
                ]
                switch result {
                case .failure(let failure): outcome["error"] = failure.message
                case .success(let reply): if let message = reply.message { outcome["message"] = message }
                }
                continuation.resume(returning: outcome)
            }, request: request)
        }
    }

    /// The same for a book that the app edits.
    private static func sourceOutcome(_ book: BookWindowController, _ editing: BookEditing, _ change: () -> Void) async -> [String: Any] {
        let before = editing.refusals.count
        change()
        await editing.whenDone()
        let state = await editing.assets.state(), isRefused = editing.refusals.count > before
        return ["photos": state?.photos.count ?? 0, "texts": state?.texts.count ?? 0, "files": state?.fileList.count ?? 0, "status": book.statusText,
                "error": isRefused ? editing.refusals.words : NSNull(), "message": isRefused ? NSNull() : editing.sourceWords]
    }

    /// `{"cmd":"import",…}`: the real import path without the panel — `files` queues the command itself, `drop`
    /// runs the strip's own file-drop handler with the Option convention.
    private func imports(_ command: [String: Any], _ book: BookWindowController) async {
        switch command["op"] as? String {
        case "files":
            let paths = command["paths"] as? [String] ?? []
            guard !paths.isEmpty else { return reply(["error": "import needs paths"]) }
            let mode = command["mode"] as? String ?? "copy"
            if let editing = book.editing { return reply(await Self.sourceOutcome(book, editing) { book.importFiles(paths: paths, mode: mode) }) }
            book.report("Importing files…")
            reply(await Self.changeOutcome(book, .importCommand) { ImportFilesRequest(sheet: $0, paths: paths, mode: mode) })
        case "lightroom":
            book.importSelectedFromLightroom()
            reply(["asked": true])
        case "picked":
            // What the system's picker hands over; no check can choose in it.
            book.importPicked(command["ids"] as? [String] ?? [])
            await book.editing?.whenDone()
            reply(["status": book.statusText])
        case "sheet":
            // The question on the window, and with `press` the answer.
            guard let sheet = book.window.attachedSheet, let content = sheet.contentView else { return reply(["buttons": [String](), "texts": [String]()]) }
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            let views = all(content), buttons = views.compactMap { $0 as? NSButton }.filter { !$0.title.isEmpty }
            if let title = command["press"] as? String {
                guard let button = buttons.first(where: { $0.title == title }) else { return reply(["error": "the sheet has no button " + title]) }
                button.performClick(nil)
                for _ in 0..<100 where book.window.attachedSheet === sheet { try? await Task.sleep(for: .milliseconds(20)) }
                await book.editing?.whenDone()
            }
            reply(["buttons": buttons.map(\.title), "texts": views.compactMap { ($0 as? NSTextField)?.stringValue }, "status": book.statusText])
        case "drop":
            let files = (command["paths"] as? [String] ?? []).map { URL(fileURLWithPath: $0) }
            guard !files.isEmpty else { return reply(["error": "drop needs paths"]) }
            book.assetStrip.performFileDrop(files, optionHeld: command["option"] as? Bool ?? false)
            if let editing = book.editing { return reply(await Self.sourceOutcome(book, editing) {}) }
            reply(["dropped": true])
        default:
            reply(["error": "unknown import op"])
        }
    }

    /// `{"cmd":"source",…}`: a repair without its panel — the path or folder the panel would have chosen — or
    /// the Lightroom connection query alone.
    private func source(_ command: [String: Any], _ book: BookWindowController) async {
        switch command["op"] as? String {
        case "retry":
            if book.editing != nil { book.retrySources(); return reply(["status": book.statusText]) }
            book.report("Reading the sources again…")
            reply(await Self.changeOutcome(book, .source) { RetrySourcesRequest(sheet: $0) })
        case "offered":
            // Which repairs the Assets menu offers now.
            func isOffered(_ action: Selector) -> Bool { book.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: "")) }
            reply(["retry": isOffered(#selector(BookWindowController.retrySources)), "folder": isOffered(#selector(BookWindowController.locateMissingAssets)),
                   "locate": isOffered(#selector(BookWindowController.locateChosenAsset))])
        case "locate":
            guard let key = command["key"] as? String, let path = command["path"] as? String, !key.isEmpty, !path.isEmpty else {
                return reply(["error": "locate needs a key and a path"])
            }
            if let editing = book.editing { return reply(await Self.sourceOutcome(book, editing) { book.locateAsset(key, at: path) }) }
            book.report("Looking for the original…")
            reply(await Self.changeOutcome(book, .source) { LocateSourceRequest(sheet: $0, key: key, path: path) })
        case "remove":
            // Remove from Book, Rename… and New Text without their prompts (their keys and names as the panels chose).
            let keys = command["keys"] as? [String] ?? []
            if let editing = book.editing { return reply(await Self.sourceOutcome(book, editing) { book.removeSources(keys) }) }
            reply(await Self.changeOutcome(book, .source) { RemoveSourcesRequest(sheet: $0, keys: keys) })
        case "rename":
            let key = command["key"] as? String ?? "", name = command["name"] as? String ?? ""
            if let editing = book.editing { return reply(await Self.sourceOutcome(book, editing) { book.renameSource(key, to: name) }) }
            reply(await Self.changeOutcome(book, .source) { RenameSourceRequest(sheet: $0, key: key, name: name) })
        case "new-text":
            let name = command["name"] as? String ?? ""
            if let editing = book.editing { return reply(await Self.sourceOutcome(book, editing) { book.addText(name + ".md") }) }
            reply(await Self.changeOutcome(book, .source) { CreateTextRequest(sheet: $0, name: name) })
        case "locate-folder":
            guard let folder = command["folder"] as? String, !folder.isEmpty else {
                return reply(["error": "locate-folder needs a folder"])
            }
            if let editing = book.editing { return reply(await Self.sourceOutcome(book, editing) { book.locateMissing(in: folder) }) }
            book.report("Looking for the originals…")
            reply(await Self.changeOutcome(book, .source) { LocateSourcesInFolderRequest(sheet: $0, folder: folder) })
        case "lightroom-state":
            let outcome: [String: Any] = await withCheckedContinuation { (continuation: CheckedContinuation<[String: Any], Never>) in
                book.callService(GetLightroomConnectionRequest()) { result in
                    var value: [String: Any] = ["error": NSNull(), "lightroom": NSNull()]
                    switch result {
                    case .failure(let failure): value["error"] = failure.message
                    case .success(let status):
                        if let lightroom = status.lightroom {
                            value["lightroom"] = ["catalog": lightroom.catalog.map { $0 as Any } ?? NSNull(), "plugin": lightroom.plugin]
                        }
                    }
                    continuation.resume(returning: value)
                }
            }
            reply(outcome)
        default:
            reply(["error": "unknown source op"])
        }
    }

    /// The strip's own view tree drawn into a bitmap, at the screen's scale: the window server's picture of
    /// the window comes back blank without the screen-recording permission. The behind-window material
    /// draws as its fallback fill.
    /// The strip with one of its menus open, photographed by `screencapture` from a timer in the menu's
    /// tracking run-loop mode, which then closes the menu. The region holds the strip and the menu's window.
    private static func menuShot(_ strip: AssetStripView, menu which: String, path: String) -> Bool {
        guard let window = strip.window, let screenHeight = NSScreen.screens.first?.frame.height else { return false }
        let items: [NSMenuItem]
        switch which {
        case "view": items = strip.viewMenuItems()
        default: items = strip.contextMenu()?.items ?? []
        }
        guard !items.isEmpty, let anchor = strip.menuAnchor(which) else { return false }
        nonisolated(unsafe) let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items { item.menu?.removeItem(item); menu.addItem(item) }
        let stripRect = window.convertToScreen(strip.convert(strip.bounds, to: nil))
        var saved = false
        let timer = Timer(timeInterval: 0.6, repeats: false) { _ in
            MainActor.assumeIsolated {
                // Screen points from the top-left, as CGWindowList and screencapture both count them.
                var region = CGRect(x: stripRect.minX, y: screenHeight - stripRect.maxY, width: stripRect.width, height: stripRect.height)
                let pid = ProcessInfo.processInfo.processIdentifier
                let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                for entry in info where (entry[kCGWindowOwnerPID as String] as? Int32) == pid
                    && (entry[kCGWindowLayer as String] as? Int ?? 0) > 0 {
                    if let frame = (entry[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) {
                        region = region.union(frame)
                    }
                }
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-R", "\(Int(region.minX)),\(Int(region.minY)),\(Int(region.width)),\(Int(region.height))", path]
                if (try? capture.run()) != nil {
                    capture.waitUntilExit()
                    saved = capture.terminationStatus == 0
                }
                menu.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        let point = which == "context" ? NSPoint(x: anchor.midX, y: anchor.midY) : NSPoint(x: anchor.minX, y: anchor.minY - 2)
        menu.popUp(positioning: nil, at: point, in: strip)
        return saved
    }

    private static func shot(_ view: NSView, path: String) -> Bool {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1, let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return false }
        view.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }

    private static func barControls(_ strip: AssetStripView) -> [[String: Any]] {
        strip.barControls.map { ["name": $0.name, "title": $0.title, "toolTip": $0.toolTip ?? "", "isCut": $0.isCut, "frame": [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height]] }
    }

    /// A menu's titles in order, a submenu's as "Parent > Child", a checked item's with a leading "✓ " and a
    /// disabled one's in brackets; separators and headers left out.
    private static func menuTitles(_ items: [NSMenuItem], prefix: String = "") -> [String] {
        items.flatMap { item -> [String] in
            if let submenu = item.submenu { return menuTitles(submenu.items, prefix: prefix + item.title + " > ") }
            guard !item.isSeparatorItem, item.action != nil else { return [] }
            let title = prefix + (item.state == .on ? "✓ " : "") + item.title
            return [item.isEnabled ? title : "[" + title + "]"]
        }
    }

    private static func menuItem(titled title: String, in items: [NSMenuItem]) -> NSMenuItem? {
        for item in items {
            if item.title == title, item.submenu == nil { return item }
            if let found = item.submenu.flatMap({ menuItem(titled: title, in: $0.items) }) { return found }
        }
        return nil
    }

    /// `{"cmd":"layouts", …}`: the picker's state for checks, plus the actions that drive it. A switch runs the
    /// real tile-click path — the picker's own `onChooseLayout`, which routes through the coordinator like a
    /// sidebar edit — with the definition named, or the first allowed choice that is not the current one.
    private func layouts(_ command: [String: Any], _ book: BookWindowController) {
        let inspector = book.inspector!
        let picker = inspector.layoutPicker
        switch command["op"] as? String {
        case "switch":
            let state = picker.state
            let definition = (command["definition"] as? String)
                ?? state.choices.first { $0.allowed && $0.id != state.current }?.id
            guard let definition, !state.spreadId.isEmpty else {
                return reply(["error": "switch needs a layout choice"])
            }
            picker.onChooseLayout?(definition)
        case "toggle":
            inspector.toggle()
        case "state", nil:
            // Inspection stays cheap but fresh: a fire-and-forget query lands before the next read.
            book.refreshLayouts()
        // As it is on show, without asking for it.
        case "read": break
        default:
            return reply(["error": "unknown layouts op"])
        }
        book.window.contentView?.layoutSubtreeIfNeeded()
        let state = picker.state
        var value: [String: Any] = [
            "visible": inspector.isShown,
            "spreadId": state.spreadId,
            "current": state.current ?? NSNull(),
            "previewKey": state.previewKey,
            "drawable": !state.batchRenderURL.isEmpty,
            "choiceCount": state.choices.count,
            "renderedTileCount": picker.renderedTileCount,
            "choices": state.choices.map(\.id),
            "allowedChoices": state.choices.filter(\.allowed).map(\.id),
            "spans": state.choices.map(\.span),
            "busy": inspector.busy,
            "width": inspector.pane.frame.width,
            "canvasWidth": book.canvas.frame.width,
            "revision": book.currentRevision ?? "",
            "status": book.statusText,
        ]
        // Whether they still lack a map, say.
        value["looks"] = picker.looks.mapValues(\.rawValue)
        value["owed"] = LayoutPreviewCache.shared.isOwed(state.previewKey)
        value["clock"] = book.tileClock.map { ["sheet": $0.sheet, "done": $0.isDone, "cached": $0.isCached, "milliseconds": $0.steps.last?.at ?? 0] as [String: Any] } ?? NSNull()
        // Every tile's place as the span grid lays it out (id, span, row and frame), for the span checks.
        value["tiles"] = picker.tileFrames()
        value["aspectRatios"] = state.choices.map(\.aspectRatio)
        if command["tileStats"] as? Bool == true {
            var stats: [String: Any] = [:]
            for choice in state.choices { stats[choice.id] = picker.tileColorStatistics(for: choice.id) ?? NSNull() }
            value["tileStats"] = stats
        }
        if let sheet = inspector.stateSheet { value["sheet"] = sheet } else { value["sheet"] = NSNull() }
        reply(value)
    }

    private static func address(_ key: String, _ scope: Any?, in form: InspectorForm) -> ParameterAddress {
        scope as? String == "document" ? ParameterAddress(sheet: nil, key: ExactString(key)) : ParameterAddress(sheet: ExactString(form.spreadId), page: form.page.flatMap(PageSide.init), key: ExactString(key))
    }
    private static func value(_ raw: Any) -> Value? {
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: .fragmentsAllowed) else { return nil }
        return (try? JSONParser.parse(data)).map(Value.init)
    }
    private static func object(_ values: Record) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: values.entries.map { ($0.key.text, plain($0.value)) })
    }
    private static func plain(_ value: Value) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let flag): return flag
        case .number(let number): return number
        case .text(let text): return text.text
        case .list(let items): return items.map(plain)
        case .record(let record): return object(record)
        }
    }
    /// The settings that show, with what is said about each.
    private static func fields(_ fields: [InspectorModel.Field]) -> [[String: Any]] {
        fields.map { field in
            var shown: [String: Any] = ["path": field.target.editPath, "key": field.target.key.text, "label": field.label, "value": plain(field.value),
                                        "caption": field.description ?? NSNull(), "about": field.parameter.description ?? NSNull()]
            switch field.parameter.kind {
            case .boolean: shown["options"] = [true, false]
            case .options(let options): shown["options"] = options
            case .string: shown["isText"] = true
            default: break
            }
            return shown
        }
    }

    /// Operations that reach the book before the control's own edit. Says what is wrong with them.
    private func submitMeanwhile(_ command: [String: Any], _ book: BookWindowController) -> String? {
        guard let editing = book.editing, let others = command["meanwhile"] as? [[String: Any]] else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: others), let list = try? JSONParser.parse(data).array else { return "meanwhile needs operations" }
        editing.queue.submit(EditRequest(basedOn: book.shownSheets?.revision ?? BookRevision(id: ""), edit: .operations(list.items.map { EditOperation(Record($0.object ?? JObject([]))) })))
        return nil
    }

    /// `{"cmd":"inspector", …}`: the parameter inspector's state for checks, plus the actions that drive it. A
    /// `set` runs the real commit path — the form's own `onChangeParameter`, which routes through the
    /// coordinator like a sidebar edit — for the key, value and scope named. `foldContents` and
    /// `foldParameters` drive the sections' own disclosure paths; `selectContent` drives an On-this-spread
    /// row's real click path, which asks the live editor to select that element on the canvas.
    private func inspector(_ command: [String: Any], _ book: BookWindowController) {
        let inspector = book.inspector!
        let form = inspector.sections.parameters
        let contents = inspector.sections.contents
        let selected = inspector.sections.photo
        switch command["op"] as? String {
        case "type":
            // Types into the field of that key, or picks a colour (#rrggbb), without committing it, as a user in the middle of an edit.
            guard let key = command["key"] as? String, let text = command["text"] as? String,
                  form.beginTyping(key: key, text: text) || book.sidebar.list.bookSettings.beginTyping(key: key, text: text) else { return reply(["error": "no such field to type into"]) }
        case "set":
            guard let key = command["key"] as? String, let raw = command["value"],
                  let value = Self.value(raw), !form.state.spreadId.isEmpty else {
                return reply(["error": "set needs a key and a value"])
            }
            form.onChangeParameter?(Self.address(key, command["scope"], in: form.state), value, form.basis)
        case "assetField":
            // Types into a field of the selected asset; `commit` leaves the field, `revert` presses its button.
            guard let field = inspector.sections.asset.fields.first(where: { $0.key == command["key"] as? String }) else { return reply(["error": "no such field of an asset"]) }
            if let text = command["text"] as? String { field.text = text }
            if command["commit"] as? Bool == true { field.commit() }
            if command["revert"] as? Bool == true { field.revert() }
        case "assetAct":
            guard let title = command["title"] as? String, let action = inspector.sections.asset.actions.first(where: { $0.title == title }) else { return reply(["error": "no such button"]) }
            inspector.sections.asset.act(action.action)
        case "assetGoTo": inspector.sections.asset.onGoTo?(command["sheet"] as? Int ?? 0)
        case "assetSyntax":
            guard let id = inspector.sections.asset.item?.source else { return reply(["error": "no asset"]) }
            inspector.sections.asset.onDialect?(id, command["value"] as? String)
        case "setSelected":
            // The selected-photo section's own commit path for a box or attached field, named by its key (or path).
            guard let raw = command["value"], let value = Self.value(raw) else {
                return reply(["error": "setSelected needs a value"])
            }
            let path = command["path"] as? String
            let key = command["key"] as? String
            guard let field = (path.flatMap { wanted in selected.visibleFields.first { $0.target.editPath == wanted } })
                ?? key.flatMap({ wanted in selected.visibleFields.first { $0.target.key.text == wanted } }) else {
                return reply(["error": "setSelected: no such selected-photo field"])
            }
            // Another writer whose edits come just before: the section still shows the book without them.
            if let problem = submitMeanwhile(command, book) { return reply(["error": problem]) }
            selected.onChangeParameter?(field.target, value, selected.basis)
        case "replacePhoto":
            guard let photo = command["photo"] as? String else { return reply(["error": "replacePhoto needs a photo id"]) }
            selected.onReplacePhoto?(photo)
        case "caption":
            selected.onOpenCaption?()
        case "placeKept", "discardKept":
            // A choice in the sections with what is set aside, by its row and the title in the menu. `meanwhile`: as for `setSelected`.
            let view = command["replaced"] as? Bool == true ? inspector.kept.replaced : inspector.kept.aside
            guard let row = command["row"] as? Int, view.rows.indices.contains(row), view.isEnabled else { return reply(["error": "no such content set aside"]) }
            let target = view.rows[row].targets.first { $0.title == command["target"] as? String }
            if command["op"] as? String == "placeKept", target == nil { return reply(["error": "no such box: " + view.rows[row].targets.map(\.title).joined(separator: ", ")]) }
            if let problem = submitMeanwhile(command, book) { return reply(["error": problem]) }
            if let target { view.onPlace?(row, target.index) } else { view.onDiscard?(row) }
        case "foldContents":
            contents.fold.isOpen = !(command["collapsed"] as? Bool ?? contents.fold.isOpen)
        case "foldParameters":
            form.fold.isOpen = !(command["collapsed"] as? Bool ?? form.fold.isOpen)
        case "removeContent":
            // Remove beside a photo that its set does not show.
            guard let id = command["id"] as? String, let set = contents.items.first(where: { $0.items?.contains { $0.id == id } == true }), let photo = set.items?.first(where: { $0.id == id }), photo.overLimit == true,
                  let remove = contents.onRemove else { return reply(["error": "no such photo beyond the limit"]) }
            remove(photo, set)
        case "resetSettings":
            guard !form.resettable.isEmpty, let reset = form.onReset else { return reply(["error": "nothing to reset"]) }
            reset(form.resettable)
        case "selectContent":
            // The row's own click path: the id names a top-level item or a photo set's member.
            guard let id = command["id"] as? String else { return reply(["error": "selectContent needs an id"]) }
            var found: InspectorContentItem?
            for item in contents.items where found == nil {
                if item.id == id { found = item }
                for member in item.items ?? [] where found == nil {
                    if member.id == id { found = member }
                }
            }
            guard let item = found else {
                return reply(["error": "no content item " + id])
            }
            contents.onSelect?(item)
        case "state", nil:
            // Inspection stays cheap but fresh: a fire-and-forget query lands before the next read.
            book.refreshInspector()
        case "read": break
        case "family":
            // The option of a family axis, by the layout it leads to: the form's own path.
            form.onChooseLayout?(command["definition"] as? String ?? "")
        default:
            return reply(["error": "unknown inspector op"])
        }
        book.window.contentView?.layoutSubtreeIfNeeded()
        let state = form.state
        var value: [String: Any] = [
            "visible": inspector.isShown,
            "spreadId": state.spreadId,
            "title": state.title,
            "readOnly": state.readOnly,
            "familyChoiceCount": state.axes.count,
            "visibleFieldKeys": form.visibleFieldKeys,
            "values": Self.object(state.sheet.values),
            "documentValues": Self.object(state.book.values),
            "held": state.isHeld,
            "notice": state.notice ?? NSNull(),
            "axes": state.axes.map { ["tag": $0.tag, "current": $0.current ?? NSNull(), "layouts": $0.options.map(\.layout)] as [String: Any] },
            "fields": Self.fields(form.visibleFields),
            "bookFields": Self.fields(book.sidebar.list.bookSettings.visibleFields),
            "busy": inspector.busy,
            "pickerHeight": inspector.layoutPicker.window == nil ? 0 : inspector.layoutPicker.frame.height,
            "inspectorHeight": inspector.sections.showsParameters ? form.fold.height : 0,
            "contentsTitle": contents.title,
            "contentsCount": contents.items.count,
            "contents": contents.items.map { item -> [String: Any] in
                ["id": item.id, "kind": item.kind, "label": item.label, "value": item.value,
                 "page": item.page ?? NSNull(), "edits": item.edits ?? []]
            },
            "contentsHeight": inspector.sections.showsContents ? contents.fold.height : 0,
            "contentsFolded": !contents.fold.isOpen,
            "contentsHidden": !inspector.sections.showsContents,
            "parametersFolded": !form.fold.isOpen,
            "kept": [inspector.kept.aside, inspector.kept.replaced].map { view -> [String: Any] in
                ["title": view.title, "hidden": !inspector.sections.shows(view), "enabled": view.isEnabled, "height": inspector.sections.shows(view) ? view.fold.height : 0, "rows": view.rows.map { row -> [String: Any] in
                    ["name": row.name, "place": row.place, "targets": row.targets.map(\.title), "photo": row.photo ?? NSNull()]
                }]
            },
            "revision": book.currentRevision ?? "",
            "status": book.statusText,
            "paneHeight": inspector.pane.bounds.height,
            "scrollHeight": inspector.pane.documentHeight,
            "scrollViewport": inspector.pane.viewportHeight,
            "contentHeight": inspector.pane.contentHeight,
            "pickerContentHeight": inspector.layoutPicker.contentHeight(width: inspector.layoutPicker.frame.width),
        ]
        let picked = selected.state?.selectedPhoto
        var selectedPhoto: [String: Any] = [
            "visible": inspector.sections.showsPhoto && inspector.isShown,
            "active": inspector.selectionActive,
            "loaded": picked != nil,
            "label": picked?.label ?? NSNull(),
            "spreadId": selected.state?.spreadId ?? NSNull(),
            "page": selected.state?.page ?? NSNull(),
            "box": picked?.box ?? NSNull(),
            "photo": picked?.photo?.name ?? NSNull(),
            "photoId": picked?.photo?.id ?? NSNull(),
            "caption": picked?.caption?.text ?? NSNull(),
            "captionPrinted": picked?.caption?.printed ?? NSNull(),
            "replaceTitle": selected.replaceTitle,
            "photoChoices": selected.choices.count,
            "visibleFieldKeys": selected.visibleFields.map(\.target.key.text),
            "boxFieldKeys": selected.settings.first?.visibleFields.map(\.target.key.text) ?? [],
            "attachedFieldKeys": selected.settings.dropFirst().flatMap(\.visibleFields).map(\.target.key.text),
            "values": picked.map { Self.object($0.own.values) } ?? [:],
            "height": inspector.sections.showsPhoto ? selected.height : 0,
            "normalSectionsHidden": inspector.sections.showsPhoto,
        ]
        selectedPhoto["captionButton"] = selected.captionTitle ?? NSNull()
        value["selectedPhoto"] = selectedPhoto
        let asset = inspector.sections.asset
        var isCopy = false, dialect: String?
        if case .text(let text, let own, _) = asset.details { (isCopy, dialect) = (text?.isCopy == true, own) }
        value["asset"] = [
            "visible": inspector.sections.showsAsset, "height": inspector.sections.showsAsset ? asset.height : 0, "id": asset.item?.id ?? NSNull(), "name": asset.item?.name ?? NSNull(), "problem": asset.item?.problem ?? NSNull(),
            "facts": Dictionary(asset.facts.map { ($0.label, $0.value) }, uniquingKeysWith: { first, _ in first }), "actions": asset.actions.map(\.title), "isCopy": isCopy, "syntax": TextDialect.label(dialect),
            "places": asset.item?.places.map { [$0.label, $0.layout ?? "", $0.isAside ? "aside" : ""] } ?? [],
            "fields": Dictionary(uniqueKeysWithValues: asset.fields.map { ($0.key, ["text": $0.text, "placeholder": $0.placeholder, "changed": $0.isChanged] as [String: Any]) }),
        ] as [String: Any]
        if let sheet = inspector.inspectorSheet { value["sheet"] = sheet } else { value["sheet"] = NSNull() }
        reply(value)
    }

    /// `{"cmd":"panels", …}`: every panel's mode and size. `mode` switches one through the menu's path; `drag`
    /// drags its edge to `extent` (points from the window edge) with real mouse events through the split view's
    /// own tracking loop, or through the strip edge's handlers; `template` folds the Page Template section.
    private func panels(_ command: [String: Any], _ book: BookWindowController) {
        let sidebar = book.sidebar!
        let inspector = book.inspector!
        let panel = command["panel"] as? String ?? ""
        switch command["op"] as? String {
        case "mode":
            guard let mode = PanelMode(rawValue: command["mode"] as? String ?? "") else {
                return reply(["error": "mode needs expanded, compact or hidden"])
            }
            switch panel {
            case "sidebar": sidebar.setMode(mode)
            case "inspector": inspector.setMode(mode)
            case "assets": book.setAssetsMode(mode)
            default: return reply(["error": "unknown panel " + panel])
            }
        case "drag":
            guard let extent = command["extent"] as? Double else { return reply(["error": "drag needs an extent"]) }
            if panel == "assets" {
                let edge = book.canvasColumn.convert(NSPoint(x: book.canvasColumn.bounds.midX, y: 0), to: nil)
                let location = NSPoint(x: edge.x, y: edge.y + extent)
                for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
                    guard let event = Self.mouse(type, at: location, in: book.window) else { continue }
                    let view = book.canvasColumn.subviews.compactMap { $0 as? PanelEdgeView }.first
                    if type == .leftMouseUp { view?.mouseUp(with: event) } else { view?.mouseDragged(with: event) }
                }
                break
            }
            let index = panel == "inspector" ? 1 : 0
            guard let split = index == 0 ? sidebar.split.sidebarSplit : sidebar.split.inspectorSplit else { break }
            let thickness = split.dividerThickness
            let from = index == 0 ? sidebar.occupiedWidth + thickness / 2
                : split.bounds.width - inspector.occupiedWidth - thickness / 2
            let to = index == 0 ? extent + thickness / 2 : split.bounds.width - extent - thickness / 2
            let y = split.bounds.midY
            let start = split.convert(NSPoint(x: from, y: y), to: nil)
            // The split view tracks the drag in a loop inside mouseDown, taking the events from there as they come.
            var events = (1 ... 6).compactMap { step in
                Self.mouse(.leftMouseDragged, at: split.convert(NSPoint(x: from + (to - from) * Double(step) / 6, y: y), to: nil), in: book.window)
            } + [Self.mouse(.leftMouseUp, at: split.convert(NSPoint(x: to, y: y), to: nil), in: book.window)].compactMap { $0 }
            let hand = Timer(timeInterval: 0.02, repeats: true) { timer in
                MainActor.assumeIsolated {
                    if events.isEmpty { timer.invalidate() } else { NSApp.postEvent(events.removeFirst(), atStart: false) }
                }
            }
            RunLoop.main.add(hand, forMode: .common)
            guard let down = Self.mouse(.leftMouseDown, at: start, in: book.window) else { break }
            split.mouseDown(with: down)
        case "snapshot":
            // A PNG of one panel (or the window's content) as AppKit draws it, for visual comparisons; it
            // needs no screen recording permission. Layer-hosted content such as the CEF surface may draw blank.
            guard let path = command["path"] as? String else { return reply(["error": "snapshot needs a path"]) }
            let view: NSView
            switch panel {
            case "sidebar": view = sidebar.list
            case "inspector": view = inspector.pane
            case "assets": view = book.assetStrip
            default: view = book.window.contentView!
            }
            book.window.contentView?.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                return reply(["error": "no bitmap for " + panel])
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            // The window draws its background behind the content view, so areas no subview paints come out
            // transparent (black in most viewers): composite over the window's background, as on screen.
            if let context = NSGraphicsContext(bitmapImageRep: bitmap), let image = bitmap.cgImage {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                let rect = NSRect(origin: .zero, size: bitmap.size)
                view.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    rect.fill()
                }
                context.cgContext.draw(image, in: rect)
                NSGraphicsContext.restoreGraphicsState()
            }
            do { try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
            catch { return reply(["error": error.localizedDescription]) }
        case "template":
            inspector.sections.layouts.isOpen = !(command["collapsed"] as? Bool ?? inspector.sections.layouts.isOpen)
        case "scroll":
            if let y = command["y"] as? Double { inspector.pane.scroll(to: CGFloat(y)) }
        case "state", nil:
            break
        default:
            return reply(["error": "unknown panels op"])
        }
        book.window.contentView?.layoutSubtreeIfNeeded()
        let picker = inspector.layoutPicker, showsPicker = picker.window != nil
        reply([
            "sidebar": ["mode": sidebar.mode.rawValue, "width": sidebar.occupiedWidth, "hidden": sidebar.mode == .hidden,
                        "compact": sidebar.list.compact, "savedWidth": sidebar.savedWidth],
            "inspector": ["mode": inspector.mode.rawValue, "width": inspector.occupiedWidth,
                          "hidden": !inspector.isShown, "savedWidth": inspector.savedWidth,
                          "pickerCompact": picker.compact, "pickerLabels": picker.showsLabels,
                          "columns": picker.columnCount, "templateCollapsed": !inspector.sections.layouts.isOpen,
                          "pickerHeight": showsPicker ? picker.frame.height : 0, "parametersHidden": !inspector.sections.showsParameters,
                          "parametersHeight": inspector.sections.showsParameters ? inspector.sections.parameters.fold.height : 0,
                          "pickerContentHeight": picker.contentHeight(width: picker.frame.width),
                          "scrollHeight": inspector.pane.documentHeight, "scrollViewport": inspector.pane.viewportHeight,
                          "scrollY": inspector.pane.scrollOffset, "contentHeight": inspector.pane.contentHeight],
            "assets": ["mode": book.assetsMode.rawValue, "height": book.assetStrip.isHidden ? 0 : book.assetStrip.frame.height,
                       "compact": book.assetStrip.compact],
            "canvasWidth": book.canvas.frame.width, "canvasHeight": book.canvas.frame.height,
            "assetsWidth": book.assetStrip.frame.width, "inspectorHeight": inspector.pane.frame.height, "sidebarHeight": sidebar.split.sidebarColumnHeight,
            "windowNumber": book.window.windowNumber,
            "aligned": book.canvas.document.sheetFrames.indices.contains(book.requested)
                && Self.matches(book.editorContainer?.frame, book.expectedEditorFrame(for: book.requested)),
        ])
    }

    private static func mouse(_ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }
}

/// A turn of the wheel in a window. Only the window server says where one is that it did not deliver itself.
private final class TestWheel: NSEvent {
    private var turn: NSEvent!, place = NSPoint.zero, inside: NSWindow!

    convenience init(_ turn: NSEvent, at place: NSPoint, in window: NSWindow) {
        self.init()
        (self.turn, self.place, inside) = (turn, place, window)
    }
    override var type: NSEvent.EventType { .scrollWheel }
    override var window: NSWindow? { inside }
    override var windowNumber: Int { inside.windowNumber }
    override var locationInWindow: NSPoint { place }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var phase: NSEvent.Phase { [] }
    override var momentumPhase: NSEvent.Phase { [] }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var scrollingDeltaX: CGFloat { turn.scrollingDeltaX }
    override var scrollingDeltaY: CGFloat { turn.scrollingDeltaY }
    override var deltaX: CGFloat { turn.deltaX }
    override var deltaY: CGFloat { turn.deltaY }
    override var cgEvent: CGEvent? { turn.cgEvent }
}
