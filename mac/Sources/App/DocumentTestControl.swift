#if !IMAGEFLOW_RELEASE
import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowAppSupport
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowSettings
import ImageFlowUI
import ImageFlowUpdates

/// Minimal stdin/stderr JSON control channel (`IMAGEFLOW_TEST_CONTROL=1`) for the external black-box checks
/// that launch the built `.app` bundle from outside (`release.mjs`, `upgrade.mjs`, `no-node.mjs`, `sandbox.mjs`).
/// All in-process UI/document/editor/sync/agent tests live in `ImageFlowAppTests` and do not use this channel.
///
///   {"cmd":"state"}                            open documents, sheets and page readiness
///   {"cmd":"edit","book":…,"append":…}         appends to the book's title (upgrade.mjs)
///   {"cmd":"editing","book":…}                 undo label, dirty sheets and currentness (no-node.mjs)
///   {"cmd":"save","book":…}                    saves the open document (no-node.mjs)
///   {"cmd":"press","title":…}                  clicks a button on a sheet or modal alert
///   {"cmd":"menus"}                            full menu tree with enabled state (release.mjs)
///   {"cmd":"menu","path":[…]}                  validates and fires a menu item (upgrade.mjs)
///   {"cmd":"updates",…}                        drives Sparkle update checks & channel (upgrade.mjs)
///   {"cmd":"window","book":…,"command":{…}}    window commands: sidebar, inspector, check, export, eval, refusals, hiddenPages, surface (click)
///   {"cmd":"quit"}                             requests normal application quit
@MainActor
final class DocumentTestControl {
    private let controller: BookDocumentController

    init(_ controller: BookDocumentController) {
        self.controller = controller
        let (lines, source) = AsyncStream<String>.makeStream()
        Thread.detachNewThread {
            // Not `readLine`, which keeps C's standard input locked while it waits: what reads the appcast of an update for Sparkle (Foundation's XQuery) takes that lock on the main thread.
            var rest = Data(), bytes = [UInt8](repeating: 0, count: 65536)
            while case let count = read(STDIN_FILENO, &bytes, bytes.count), count > 0 {
                rest.append(contentsOf: bytes[..<count])
                while let end = rest.firstIndex(of: 10) {
                    source.yield(String(decoding: rest[..<end], as: UTF8.self))
                    rest = Data(rest[(end + 1)...])
                }
            }
            source.finish()
        }
        Task { [weak self] in
            for await line in lines {
                guard let self, let command = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                var reply: [String: Any]
                do { reply = try await self.run(command) } catch { reply = ["error": error.localizedDescription] }
                reply["id"] = command["id"]
                Self.emit(try! JSONSerialization.data(withJSONObject: reply))
            }
        }
    }

    /// A process that the app starts may inherit stderr and make the pipe non-blocking; ensure replies are not truncated.
    private static func emit(_ reply: Data) {
        let flags = fcntl(STDERR_FILENO, F_GETFL)
        if flags & O_NONBLOCK != 0 { _ = fcntl(STDERR_FILENO, F_SETFL, flags & ~O_NONBLOCK) }
        fputs("TEST " + String(decoding: reply, as: UTF8.self) + "\n", stderr)
    }

    private func document(_ command: [String: Any]) throws -> BookDocument {
        let name = command["book"] as? String
        guard let document = controller.books.first(where: { $0.name == name }) else { throw EditorError("No document \(name ?? "")") }
        return document
    }

    private func app() throws -> DocumentAppDelegate {
        guard let app = NSApp.delegate as? DocumentAppDelegate else { throw EditorError("No app") }
        return app
    }

    private func run(_ command: [String: Any]) async throws -> [String: Any] {
        func text(_ name: String) -> String { command[name] as? String ?? "" }
        switch command["cmd"] as? String {
        case "state": return await state()
        case "edit":
            guard let editing = try document(command).book?.editing else { throw EditorError("No window") }
            // The answer to the question before a book of ImageFlow 1.1 is edited, as the starter book is.
            try await editing.session.convert(.convert)
            let project = await editing.session.current.snapshot.documents["project.json"] ?? Data()
            let title = ((try JSONSerialization.jsonObject(with: project) as? [String: Any])?["title"] as? String ?? "") + " " + text("append")
            let edits = [EditOperation.setTitle(ExactString(title))]
            if case .refused(let refusal) = await editing.queue.request(EditRequest(basedOn: await editing.session.current.snapshot.revision, edit: .operations(edits), label: "Add Line", ifStale: .apply)) {
                throw EditorError(refusal.message)
            }
        case "save":
            let document = try document(command)
            let problem: Error? = await withCheckedContinuation { continuation in
                document.save(to: document.fileURL!, ofType: document.fileType!, for: .saveOperation) { continuation.resume(returning: $0) }
            }
            return ["answer": problem.map { SavingBook.isNews($0) ? $0.localizedDescription : "cancelled" } ?? "saved"]
        case "press":
            let sheets = NSApp.windows.flatMap(\.sheets)
            let alerts = NSApp.modalWindow.map { [$0] } ?? sheets
            let wanted = text("title")
            if alerts.contains(where: { $0.sheetState(ConflictSheetState.self)?.press(title: wanted) == true || $0.sheetState(BookTrustState.self)?.press(title: wanted) == true
                || $0.sheetState(ConversionQuestionState.self)?.press(title: wanted) == true || $0.sheetState(PackageInstallationState.self)?.press(title: wanted) == true }) {
                break
            }
            guard let button = alerts.flatMap({ Self.buttons($0.contentView) }).first(where: { $0.title == wanted }) else { throw EditorError("No button " + wanted) }
            button.performClick(nil)
        case "updates":
            let state = try app().updates.state
            if let channel = UpdateChannel(rawValue: text("channel")) { state.onSetChannel?(channel) }
            if let title = command["press"] as? String, !state.press(title) { throw EditorError("No button " + title) }
            return ["phase": "\(state.phase)", "text": state.text ?? NSNull(), "commands": state.commands.map(\.rawValue), "notice": state.hasNotice, "automatic": state.isAutomatic, "channel": state.channel.rawValue]
        case "editing":
            guard let book = try document(command).book else { throw EditorError("No window") }
            let editing = book.editing
            return ["isCurrent": !book.previews.hasChangesToDraw, "dirty": book.workspace.dirtyIDs.sorted(), "undo": editing.undoLabel ?? NSNull()]
        case "menus":
            return ["menus": Self.updated(NSApp.mainMenu).map { describe($0) }]
        case "menu":
            var items = Self.updated(NSApp.mainMenu), chosen: NSMenuItem?
            for title in command["path"] as? [String] ?? [] {
                for one in items where !one.isSeparatorItem && one.submenu == nil { _ = isOffered(one) }
                guard let next = items.first(where: { $0.title == title && !$0.isSeparatorItem }) else { throw EditorError("No menu item " + title) }
                (chosen, items) = (next, Self.updated(next.submenu))
            }
            guard let item = chosen, let action = item.action, let target = menuTarget(item), isOffered(item) else { return ["enabled": false] }
            return ["enabled": true, "done": NSApp.sendAction(action, to: target, from: item)]
        case "window":
            guard let book = try document(command).book, let inner = command["command"] as? [String: Any] else { throw EditorError("No window") }
            return await windowCommand(inner, book)
        case "quit": DocumentAppDelegate.requestQuit()
        default: throw EditorError("Unknown command")
        }
        return [:]
    }

    // MARK: - Window commands (release.mjs, no-node.mjs, sandbox.mjs)

    private func windowCommand(_ command: [String: Any], _ book: BookWindowController) async -> [String: Any] {
        guard let name = command["cmd"] as? String else { return ["error": "bad command"] }
        switch name {
        case "sidebar":
            guard let sidebar = book.sidebar, let state = book.workspace.sheets else { return ["ready": false] }
            if command["op"] as? String == "select", let sheet = command["sheet"] as? Int, let id = book.workspace.sheet(at: sheet) { sidebar.model.onSelect?(id) }
            book.bookWindow.contentView?.layoutSubtreeIfNeeded()
            let document = book.canvas.document
            let selection = book.workspace.requestedIndex ?? 0
            let ready = book.editorBridge.pending == nil && book.editorBridge.holdsRequestedSheet && book.editorBridge.browser?.alphaValue == 1
            let hasFrame = book.editorBridge.browser?.layer?.contents != nil
            return ["ready": ready && hasFrame, "ids": state.ids, "selection": selection,
                    "revision": book.workspace.currentRevision ?? "",
                    "rendered": book.previews.previewTask == nil && document.sheets.allSatisfy(\.isReadable),
                    "aligned": document.sheetFrames.indices.contains(selection)
                        && Self.matches(book.editorBridge.editorContainer?.frame, book.editorBridge.expectedEditorFrame(for: selection))]
        case "inspector":
            let form = book.inspector.sections.parameters
            switch command["op"] as? String {
            case "set":
                guard let key = command["key"] as? String, let raw = command["value"],
                      let value = Self.value(raw), !form.state.spreadId.isEmpty else {
                    return ["error": "set needs a key and a value"]
                }
                let address = command["scope"] as? String == "document"
                    ? ParameterAddress(sheet: nil, key: ExactString(key))
                    : ParameterAddress(sheet: ExactString(form.state.spreadId), page: form.state.page, key: ExactString(key))
                form.onChangeParameter?(address, value, form.basis)
            case "state", nil:
                book.workspace.outdate([.inspector])
            default:
                return ["error": "unknown inspector op"]
            }
            book.bookWindow.contentView?.layoutSubtreeIfNeeded()
            return ["spreadId": form.state.spreadId, "fields": Self.fields(form.visibleFields)]
        case "check":
            let checks = book.editing.checks
            if command["op"] as? String == "run" { book.jobs.runCheck() }
            return ["ready": checks.report != nil, "checking": checks.checking, "state": checks.report?.state ?? "",
                    "findings": checks.findings.map { ["code": $0.code ?? "", "message": $0.message, "severity": $0.severity] }]
        case "export":
            let jobs = book.jobs
            if command["op"] as? String == "run" {
                guard let path = command["path"] as? String else { return ["error": "export needs a path"] }
                jobs.asksAboutProblems = false
                if command["surface"] as? String == "proof" {
                    jobs.exportProof(to: URL(fileURLWithPath: path))
                } else {
                    jobs.export(cover: command["surface"] as? String == "cover", to: URL(fileURLWithPath: path))
                }
            }
            return ["canProof": jobs.canExport(cover: false), "exporting": jobs.exporting,
                    "outcome": jobs.lastOutcome, "status": book.statusText]
        case "refusals":
            return ["refusals": (try? JSONSerialization.jsonObject(with: Data(IFCEFRefusals().utf8))) ?? []]
        case "hiddenPages":
            return await book.editing.pages.host.record()
        case "eval":
            guard let browser = book.editorBridge.browser else { return ["error": "no editor"] }
            do { return ["result": try await book.engine.evaluate(browser, command["script"] as? String ?? "") ?? NSNull()] }
            catch { return ["error": error.localizedDescription] }
        case "surface":
            guard let view = book.editorBridge.browser else { return ["error": "no editor"] }
            let x = (command["x"] as? Double ?? 0.5) * view.bounds.width
            let y = (command["y"] as? Double ?? 0.5) * view.bounds.height
            let center = view.convert(NSPoint(x: x, y: y), to: nil)
            if command["click"] as? Bool == true {
                let hit = book.bookWindow.contentView?.hitTest(center)
                guard hit === view else { return ["error": "Surface point \(center) hit \(String(describing: hit)), visible \(view.visibleRect)"] }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with: type, location: center, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: book.bookWindow.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                    if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
                }
            }
            return [:]
        default:
            return ["error": "unknown command " + name]
        }
    }

    // MARK: - Helpers

    private func target(_ item: NSMenuItem, _ window: NSWindow) -> AnyObject? {
        guard let action = item.action else { return nil }
        var next: NSResponder? = window.firstResponder ?? window
        while let one = next, !one.responds(to: action) {
            if let other = one.supplementalTarget(forAction: action, sender: item) { return other as AnyObject }
            next = one.nextResponder
        }
        if let next { return next }
        if let controller = window.windowController, controller.responds(to: action) { return controller }
        if let document = window.windowController?.document as AnyObject?, document.responds(to: action) { return document }
        return nil
    }
    private static func updated(_ menu: NSMenu?) -> [NSMenuItem] {
        if let menu { menu.delegate?.menuNeedsUpdate?(menu) }
        menu?.update()
        return menu?.items ?? []
    }
    private var menuWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeMain } ?? controller.frontBook?.book?.bookWindow
    }
    private func menuTarget(_ item: NSMenuItem) -> AnyObject? {
        if let target = item.target { return target }
        guard let action = item.action else { return nil }
        let candidates: [AnyObject?] = [menuWindow.flatMap { target(item, $0) }, controller, NSApp, NSApp.delegate]
        return candidates.compactMap(\.self).first { $0.responds(to: action) }
    }
    private func isOffered(_ item: NSMenuItem) -> Bool {
        guard item.submenu == nil else { return true }
        guard let target = menuTarget(item) else { return false }
        if item.target == nil, target === controller || target === NSApp { return item.isEnabled }
        if let target = target as? NSMenuItemValidation { return target.validateMenuItem(item) }
        return (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
    }
    private func describe(_ item: NSMenuItem) -> [String: Any] {
        if item.isSeparatorItem { return ["title": "-"] }
        let isEnabled = isOffered(item)
        var words: [String: Any] = ["title": item.title, "enabled": isEnabled]
        if item.submenu != nil { words["items"] = Self.updated(item.submenu).map { describe($0) } }
        return words
    }

    private func state() async -> [String: Any] {
        var documents: [[String: Any]] = []
        for document in controller.books {
            let window = document.book?.bookWindow
            documents.append([
                "book": document.name, "page": document.book?.editorBridge.browser != nil,
                "sheets": (window?.sheets ?? []).map { sheet -> [String: Any] in
                    if let trust = sheet.sheetState(BookTrustState.self) {
                        return ["texts": trust.texts, "buttons": trust.buttonTitles]
                    }
                    if let question = sheet.sheetState(ConversionQuestionState.self) { return ["texts": question.texts, "buttons": question.buttonTitles] }
                    if let question = sheet.sheetState(PackageInstallationState.self) { return ["texts": question.texts, "buttons": question.buttonTitles] }
                    return ["texts": Self.texts(sheet.contentView), "buttons": Self.buttons(sheet.contentView).map(\.title)]
                },
            ])
        }
        return ["documents": documents]
    }

    private static func matches(_ frame: NSRect?, _ expected: NSRect) -> Bool {
        guard let frame else { return false }
        return abs(frame.minX - expected.minX) <= 1 && abs(frame.minY - expected.minY) <= 1
            && abs(frame.width - expected.width) <= 1 && abs(frame.height - expected.height) <= 1
    }
    private static func value(_ raw: Any) -> Value? {
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: .fragmentsAllowed) else { return nil }
        return (try? Value(parsing: data))
    }
    private static func fields(_ fields: [InspectorModel.Field]) -> [[String: Any]] {
        fields.map { field in
            var shown: [String: Any] = ["key": field.target.key.text]
            if case .string = field.parameter.kind { shown["isText"] = true }
            return shown
        }
    }
    private static func buttons(_ view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons($0) }
    }
    private static func texts(_ view: NSView?) -> [String] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { texts($0) }
    }
}

private extension BookDocument {
    var name: String { fileURL?.deletingPathExtension().lastPathComponent ?? "" }
}
#endif
