#if !IMAGEFLOW_RELEASE
import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookDocument
import ImageFlowBookPages
import ImageFlowEditing
import ImageFlowLibrary
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowSyncSetup
import ImageFlowUI
import ImageFlowUpdates

/// Checks drive the app through this when `IMAGEFLOW_TEST_CONTROL=1`: JSON lines on stdin, each
/// answered by a `TEST {json}` line on stderr (mac/checks/swift-document.mjs). `book` is the name of a folder without its extension.
///
///   {"cmd":"state"}                              every document, and what AppKit was refused
///   {"cmd":"open","paths":[…]}                   asks for all of them at once, and answers when all are answered, or at once with "wait": false
///   {"cmd":"edit","book":…,"append":…}           an edit of the book: adds to its title, or makes these "operations"
///   {"cmd":"window","book":…,"command":{…}}      a command of `TestControl` for the window of the book
///   {"cmd":"editing","book":…}                   what the window shows, and when the page last took a change
///   {"cmd":"save","book":…}                      ⌘S, answered with what the document tells AppKit: "saved", "cancelled" or the error
///   {"cmd":"close","book":…}                     the close button
///   {"cmd":"press","title":…}                    a button of a sheet, or of an alert before all windows
///   {"cmd":"sheet","book":…}                     the sheet on the window of the book: its texts, its buttons, and those that are on. "path" saves a picture
///   {"cmd":"syncedBooks"}                        opens Synced Books and says what it lists. "look", "cleanUp", "action" on a "row"; "place" is where a download goes; "path" saves a picture
///   {"cmd":"copyPlace","path":…}                 what the panel of Save a Copy… answers
///   {"cmd":"action","book":…,"action":"undo:"}   sends a menu command to the window, if its menu item would be enabled
///   {"cmd":"front","book":…}                    makes the window the key one, if the app is active, as a click on it does; "was" is the title of the one before
///   {"cmd":"validate","book":…,"actions":[…]}    whether the menu commands are enabled, and their titles
///   {"cmd":"move","book":…,"path":…}             what Rename and Move To come down to
///   {"cmd":"coordinate","book":…,"for":"read"|"write"|"delete"}  does as another program that coordinates its access
///   {"cmd":"text","book":…,"text":<id>}         the window that edits this text, after "do": "open", "type" ("words" at the end), "replace" (all with "words"), "undo", "find", "keep", "take", "save" or "close"; "path" saves a picture
///   {"cmd":"manage","book":…,"open":true}        Manage Assets: "kind", "attention", "placement", "search" and "select" are its filters and selection, "press" one of its buttons or menu items, "trash" moves the files that the book does not use and that "choose" names
///   {"cmd":"picture","book":…,"path":…}          saves a picture of the window, or of the sheet on it with "sheet": true
///   {"cmd":"type","book":…,"text":…}             types into a text field; "typed" returns its text, "endTyping" leaves it
///   {"cmd":"agents","on":true}                   the switch for agents in Settings, if "on" is there; answers what the window says, and saves a picture of it to "path"
///   {"cmd":"agentStatus","book":…,"click":true}  the agents in the status bar of the book, null while they are off; a click opens their settings
///   {"cmd":"settings","pane":"sources","press":"Install Plugin"}  a pane of Settings, and one of its buttons; answers what the pane says, and saves a picture of the window to "path"; "close" closes it
///   {"cmd":"syncSettings","choose":"Folder","folder":…}  a choice of Settings → Sync, if there is one; answers what the window says, and saves a picture of it to "path"
///   {"cmd":"sync","book":…,"click":true}         what the window shows of the book's sync, and whether a synced version would wait for the user; clicks on it first, and saves a picture of the status bar to "path"
///   {"cmd":"newBook","template":…,"start":"empty","place":…}  New Book: chooses a template and how it starts, if they are there, and with a "place" makes the book there; answers what the window says
///   {"cmd":"welcome","action":"Rename…","row":…,"title":…}  the Welcome window, and one of the actions of a book in it; "place" is where Locate… finds it; "close" closes it
///   {"cmd":"templates","action":"Export…","template":…,"place":…}  the Templates window, and one of the actions of a template in it; "import" takes these files in; "allow" is its switch for its sites; "search" looks for one
///   {"cmd":"duplicate","book":…,"path":…,"all":true}  Duplicate…, to this place, with all files or not
///     All three windows save a picture of themselves to "path".
///   {"cmd":"print","path":…}                     the Finder's Print
///   {"cmd":"quit"}                               Quit in the app menu
@MainActor
final class DocumentTestControl {
    private let controller: BookDocumentController

    private func textEditor(_ command: [String: Any]) async throws -> [String: Any] {
        guard let book = try document(command).book, let id = command["text"] as? String else { throw EditorError("No window") }
        let editors = book.textEditors, action = command["do"] as? String ?? "", words = command["words"] as? String ?? ""
        if action == "open" { editors.edit(id) }
        guard let editor = editors.windows[id] else { return ["open": false] }
        let view = editor.textView
        switch action {
        case "type":
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
            view.insertText(words, replacementRange: view.selectedRange())
            // A key would be an event.
            view.endUndoStep()
        case "replace": view.insertText(words, replacementRange: NSRange(location: 0, length: (view.string as NSString).length))
        case "undo": editor.window?.undoManager?.undo()
        case "find":
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            view.performTextFinderAction(item)
        case "keep", "take": if let seen = editor.model.conflict { await editor.model.resolve(keepingTyped: action == "keep", seen: seen) }
        case "save": editor.saveDocument(nil)
        case "close": editor.window?.performClose(nil)
        default: break
        }
        if let path = command["path"] as? String, let view = editor.window?.contentView?.superview { try Self.draw(view, to: path) }
        let model = editor.model
        return ["open": editors.windows[id] != nil, "contents": view.string, "name": model.name, "original": model.linkedPath ?? NSNull(), "status": model.status.rawValue, "problem": model.problem ?? NSNull(),
                "conflict": model.conflict ?? NSNull(), "isEdited": editor.window?.isDocumentEdited ?? false, "words": model.header.words, "fields": model.header.fields.map { [$0.name, $0.value] },
                "headerProblem": model.header.problem?.text ?? NSNull(), "blocks": model.preview.blocks.count, "findBar": view.enclosingScrollView?.isFindBarVisible ?? false, "title": editor.window?.title ?? "",
                "canUndo": editor.window?.undoManager?.canUndo ?? false, "sheet": editor.window?.attachedSheet?.contentView.map { Self.texts($0) } ?? NSNull()]
    }

    private func manageAssets(_ command: [String: Any]) async throws -> [String: Any] {
        guard let book = try document(command).book else { throw EditorError("No window") }
        if command["open"] as? Bool == true { book.manageAssets() }
        guard let window = book.assetManager, window.window?.isVisible == true else { return ["open": false] }
        let model = window.model
        if let kind = command["kind"] as? String { model.kind = AssetKind(rawValue: kind) }
        if let isOn = command["attention"] as? Bool { model.needsAttentionOnly = isOn }
        if let placement = (command["placement"] as? String).flatMap(AssetFilter.Placement.init) { model.placement = placement }
        if let search = command["search"] as? String { model.search = search }
        if let ids = command["select"] as? [String] { model.selection = Set(ids) }
        if let review = command["review"] as? Bool { model.showsUnusedFiles = review }
        if let chosen = command["choose"] as? [String] { model.chosenFiles = Set(chosen) }
        let menu = Array(model.menu(for: model.selection).joined())
        // A button of the footer, or an item of the selection's menu.
        if let title = command["press"] as? String {
            guard let choice = (model.buttons + menu).first(where: { $0.title == title }) else { throw EditorError("Nothing is called \(title)") }
            model.run(choice)
        }
        if command["trash"] as? Bool == true { model.trash() }
        if command["close"] as? Bool == true { window.window?.performClose(nil) }
        if let path = command["path"] as? String, let shown = window.window.flatMap({ $0.attachedSheet ?? $0 }), let view = shown.contentView?.superview ?? shown.contentView { try Self.draw(view, to: path) }
        return ["open": true, "shown": model.shown.map(\.id), "summary": model.summary, "buttons": model.buttons.filter(\.isEnabled).map(\.title), "menu": menu.filter(\.isEnabled).map(\.title),
                "states": Dictionary(uniqueKeysWithValues: model.items.map { ($0.id, $0.stateLabel ?? "") }), "sources": Dictionary(uniqueKeysWithValues: model.items.map { ($0.id, $0.provider ?? "") }),
                "unused": model.unusedFiles.map(\.id), "unusedTitle": model.unusedTitle, "progress": model.progress ?? NSNull(), "notice": model.notice ?? NSNull(), "isEnabled": model.isEnabled,
                "sheet": window.window?.attachedSheet.map { UnreachableCopiesSheet.of($0)?.state.texts ?? Self.texts($0.contentView) } ?? NSNull(), "canBeMain": window.window?.canBecomeMain ?? false, "place": window.window.map { [$0.frame.minX, $0.frame.maxY] } ?? []]
    }

    init?(_ controller: BookDocumentController) {
        guard CheckMode.isOn else { return nil }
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
                TestControl.emit(try! JSONSerialization.data(withJSONObject: reply))
            }
        }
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
    /// With its title bar, as the window server has it; of the sheet on it, if there is one.
    private static func picture(_ window: NSWindow?, _ path: String, ofSheet: Bool = true) throws {
        guard !path.isEmpty, let window = (ofSheet ? window?.attachedSheet : nil) ?? window else { return }
        // A sheet has no picture of its own there.
        if window.sheetParent != nil, let frame = window.contentView { return try draw(frame, to: path) }
        guard let image = WindowPicture.of(window, .boundsIgnoreFraming), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw EditorError("No picture") }
        try png.write(to: URL(fileURLWithPath: path))
    }

    private func run(_ command: [String: Any]) async throws -> [String: Any] {
        func text(_ name: String) -> String { command[name] as? String ?? "" }
        switch command["cmd"] as? String {
        case "state": return await state()
        case "open":
            let paths = command["paths"] as? [String] ?? []
            // One that asks something before it opens: the next command answers.
            if command["wait"] as? Bool == false {
                for path in paths { controller.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { [controller] _, _, error in if let error { controller.presentError(error) } } }
                return [:]
            }
            var answers: [[String: Any]] = Array(repeating: [:], count: paths.count), left = paths.count
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                for (index, path) in paths.enumerated() {
                    controller.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { document, wasOpen, error in
                        answers[index] = ["opened": document != nil, "wasOpen": wasOpen, "error": error?.localizedDescription ?? NSNull()]
                        left -= 1
                        if left == 0 { continuation.resume() }
                    }
                }
            }
            return ["answers": answers]
        case "edit":
            guard let editing = try document(command).book?.editing else { throw EditorError("No window") }
            let project = await editing.session.current.snapshot.documents["project.json"] ?? Data()
            let title = ((try JSONSerialization.jsonObject(with: project) as? [String: Any])?["title"] as? String ?? "") + " " + text("append")
            var edits = [EditOperation(Record(JObject([("op", .string("set_title")), ("title", .string(title))])))]
            if let operations = command["operations"] as? [Any] {
                edits = try operations.map { EditOperation(Record(try JSONParser.parse(JSONSerialization.data(withJSONObject: $0)).object ?? JObject())) }
            }
            // Not through the window: a check makes edits the user could not at that moment. One of the window may still be on its way (`.apply`).
            if case .refused(let refusal) = await editing.queue.request(EditRequest(basedOn: await editing.session.current.snapshot.revision, edit: .operations(edits), label: "Add Line", ifStale: .apply)) {
                throw EditorError(refusal.message)
            }
        case "save":
            let document = try document(command)
            let problem: Error? = await withCheckedContinuation { continuation in
                document.save(to: document.fileURL!, ofType: document.fileType!, for: .saveOperation) { continuation.resume(returning: $0) }
            }
            return ["answer": problem.map { SavingBook.isNews($0) ? $0.localizedDescription : "cancelled" } ?? "saved"]
        case "close": try document(command).book?.bookWindow.performClose(nil)
        case "press":
            let sheets = NSApp.windows.flatMap(\.sheets)
            // An alert that belongs to no window stands before all of them.
            let alerts = NSApp.modalWindow.map { [$0] } ?? sheets
            let wanted = text("title")
            if let sheet = alerts.compactMap(ConflictSheet.of).first(where: { $0.state.press(title: wanted) }) {
                _ = sheet
            } else if let trust = alerts.compactMap(BookTrustQuestion.of).first(where: { $0.state?.press(title: wanted) == true }) {
                _ = trust
            } else if alerts.compactMap(UnreachableCopiesSheet.of).contains(where: { $0.state.press(title: wanted) }) {
                return ["list": UnreachableCopiesSheet.copiedList ?? NSNull()]
            } else {
                guard let button = alerts.flatMap({ Self.buttons($0.contentView) }).first(where: { $0.title == wanted }) else { throw EditorError("No button " + wanted) }
                button.performClick(nil)
            }
        case "sheet":
            // The one on the book's window, drawn.
            guard let attached = try document(command).book?.bookWindow.attachedSheet, let content = attached.contentView else { throw EditorError("No sheet") }
            if !text("path").isEmpty { try Self.draw(content, to: text("path")) }
            if let conflict = ConflictSheet.of(attached) {
                return ["texts": conflict.state.texts, "buttons": conflict.state.buttonTitles, "chosen": conflict.state.chosenTitles]
            }
            if let trust = BookTrustQuestion.of(attached)?.state {
                return ["texts": trust.texts, "buttons": trust.buttonTitles, "chosen": []]
            }
            return ["texts": Self.texts(content), "buttons": Self.buttons(content).map(\.title), "chosen": Self.buttons(content).filter { $0.state == .on }.map(\.title)]
        case "syncedBooks":
            guard let app = NSApp.delegate as? DocumentAppDelegate else { throw EditorError("No app") }
            let window = app.syncedBooks
            if window.window?.isVisible != true { app.showSyncedBooks(nil) }
            if command["look"] as? Bool == true { window.books.look() }
            if !text("place").isEmpty { SyncedBooks.place = URL(fileURLWithPath: text("place"), isDirectory: true) }
            if command["cleanUp"] as? Bool == true { window.clickCleanUp() }
            if let action = SyncedBookRow.Action(rawValue: text("action")), !window.perform(action, text("row")) { throw EditorError("Not offered: " + action.rawValue) }
            if !text("path").isEmpty, let content = window.window?.contentView { try Self.draw(content, to: text("path")) }
            return window.words.merging(["sheets": (window.window?.sheets ?? []).map { Self.texts($0.contentView) }]) { $1 }
        case "copyPlace": UnsavedSheet.place = URL(fileURLWithPath: text("path"))
        case "front":
            let window = try document(command).book!.bookWindow, before = NSApp.keyWindow?.title
            window.makeKeyAndOrderFront(nil)
            return ["was": before ?? NSNull()]
        case "action":
            let book = try document(command).book!, window = (command["text"] as? String).flatMap { book.textEditors.windows[$0]?.window } ?? book.bookWindow
            let item = NSMenuItem(title: "", action: Selector((text("action"))), keyEquivalent: "")
            guard offer(item, window) else { return ["enabled": false] }
            return ["enabled": true, "done": NSApp.sendAction(item.action!, to: target(item, window), from: item)]
        case "type":
            // As keys in a text field of the window do.
            let window = try document(command).book!.bookWindow
            if window.firstResponder as? NSTextView == nil {
                let field = NSTextField(string: "")
                window.contentView!.addSubview(field)
                window.makeFirstResponder(field)
            }
            guard let editor = window.firstResponder as? NSTextView else { throw EditorError("No text field") }
            if !text("text").isEmpty { editor.insertText(text("text"), replacementRange: editor.selectedRange()) }
        case "typed": return ["text": (try document(command).book!.bookWindow.firstResponder as? NSTextView)?.string ?? NSNull()]
        case "endTyping":
            let window = try document(command).book!.bookWindow, field = (window.firstResponder as? NSTextView)?.delegate as? NSTextField
            window.makeFirstResponder(nil)
            field?.removeFromSuperview()
        case "agents":
            guard let app = NSApp.delegate as? DocumentAppDelegate else { throw EditorError("No app") }
            app.connectAgent(nil)
            guard let content = app.settings.window?.contentView else { throw EditorError("No settings") }
            if let on = command["on"] as? Bool, on != app.settings.state.agentsEnabled { app.settings.setAgents(on) }
            if !text("path").isEmpty { try Self.draw(content, to: text("path")) }
            return ["on": app.agents.isOn, "sheets": (app.settings.window?.sheets ?? []).map { Self.texts($0.contentView) }, "switch": app.settings.state.agentsEnabled, "texts": app.settings.state.texts, "clients": app.agents.clients.map(\.name)]
        case "settings":
            guard let app = NSApp.delegate as? DocumentAppDelegate, let window = app.settings.window else { throw EditorError("No app") }
            if let pane = SettingsPane(rawValue: text("pane")) { app.settings.select(pane) }
            if command["close"] as? Bool == true { window.performClose(nil) }
            let pane = app.settings.pane, state = app.settings.state
            if let title = command["press"] as? String, !state.press(title, in: pane) { throw EditorError("No button " + title) }
            if !text("path").isEmpty, let frame = window.contentView?.superview { try Self.draw(frame, to: text("path")) }
            return ["pane": pane.rawValue, "title": window.title, "isVisible": window.isVisible, "isKey": window.isKeyWindow, "size": [window.frame.width, window.frame.height], "texts": state.texts(of: pane),
                    "buttons": state.buttonTitles(of: pane), "tabs": window.toolbar?.items.map(\.label) ?? [], "isDark": NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, "outside": Outside.opened]
        case "updates":
            let state = try app().updates.state
            // How it looks: nothing is downloaded for it.
            switch text("show") {
            case "checking": state.phase = .checking
            case "downloading": state.phase = .downloading(0.4)
            case "ready": state.phase = .ready(version: "9.9.9")
            case "current": state.phase = .current(later: nil)
            case "needsSystem": state.phase = .current(later: "ImageFlow 9.9.9 needs macOS 99.0. You have the last version for this Mac.")
            case "failed": state.phase = .failed(AppUpdater.failure)
            case "idle": state.phase = .idle
            default: break
            }
            if command["later"] as? Bool == true { state.isDismissed = true }
            if let channel = UpdateChannel(rawValue: text("channel")) { state.onSetChannel?(channel) }
            if let title = command["press"] as? String, !state.press(title) { throw EditorError("No button " + title) }
            return ["phase": "\(state.phase)", "text": state.text ?? NSNull(), "commands": state.commands.map(\.rawValue), "notice": state.hasNotice, "automatic": state.isAutomatic, "channel": state.channel.rawValue]
        case "syncSettings":
            guard let app = NSApp.delegate as? DocumentAppDelegate else { throw EditorError("No app") }
            app.showSyncSettings(nil)
            guard let content = app.settings.window?.contentView else { throw EditorError("No settings") }
            if let title = command["choose"] as? String {
                SettingsWindow.folder = (command["folder"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
                guard app.settings.state.choose(buttonTitle: title) else { throw EditorError("No choice " + title) }
            }
            if !text("path").isEmpty { try Self.draw(content, to: text("path")) }
            return ["texts": app.settings.state.texts, "chosen": app.settings.state.chosenButtonTitles, "place": app.sync.place ?? NSNull(), "keepsAwake": app.sync.keepsAwake,
                    "enabled": app.settings.state.enabledButtonTitles, "sheets": (app.settings.window?.sheets ?? []).map { Self.texts($0.contentView) }]
        case "sync":
            guard let book = try document(command).book, let sync = book.sync else { throw EditorError("No window") }
            if command["click"] as? Bool == true { book.statusBar.clickSync() }
            if !text("path").isEmpty { try Self.draw(book.statusBar, to: text("path")) }
            let words = sync.words
            return ["label": words?.label ?? NSNull(), "detail": words?.detail ?? NSNull(), "shown": book.statusBar.syncTitle, "isBusy": words?.isBusy ?? false, "holds": sync.isHoldingBack,
                    "transfer": words?.transfer?.text ?? NSNull(), "lastSynced": sync.status?.lastSynced?.timeIntervalSince1970 ?? 0, "cover": await book.syncCover()?.count ?? 0]
        case "newBook":
            let window = try app().newBooks, state = window.state
            if window.window?.isVisible != true { try app().newBook(nil) }
            if !text("template").isEmpty { state.selected = text("template") }
            if let start = NewBookState.Start(rawValue: text("start")) { state.start = start }
            if !text("place").isEmpty {
                NewBookWindow.place = URL(fileURLWithPath: text("place"))
                guard state.canCreate else { throw EditorError("No template to make a book of") }
                state.create()
            }
            try Self.picture(window.window, text("path"))
            return ["isVisible": window.window?.isVisible ?? false, "selected": state.selected ?? "", "isBusy": state.isBusy, "failure": state.failure ?? NSNull(),
                    "groups": state.groups.map { group in ["title": group.title, "templates": group.templates.map { ["id": $0.id, "label": $0.label, "detail": $0.formatSummary, "spreads": $0.openingSpreads, "hasPicture": $0.picture != nil, "unavailable": $0.unavailable ?? NSNull()] as [String: Any] }] as [String: Any] }]
        case "welcome":
            let window = try app().welcome, state = window.state
            if command["look"] as? Bool != true, window.window?.isVisible != true { try app().showWelcome(nil) }
            if !text("place").isEmpty { WelcomeWindow.place = URL(fileURLWithPath: text("place"), isDirectory: true) }
            if let action = WelcomeBook.Action(rawValue: text("action")) {
                guard state.perform(action, on: text("row")) else { throw EditorError("Not offered: " + action.rawValue) }
                if action == .rename, let title = command["title"] as? String {
                    state.newTitle = title
                    state.finishRenaming()
                }
            }
            if let title = WelcomeState.Command.allCases.first(where: { state.title(of: $0) == text("press") }) { state.onCommand?(title) }
            try Self.picture(window.window, text("path"))
            if command["close"] as? Bool == true { window.window?.performClose(nil) }
            return ["isVisible": window.window?.isVisible ?? false, "commands": WelcomeState.Command.allCases.map(state.title), "sheets": (window.window?.sheets ?? []).map { Self.texts($0.contentView) },
                    "books": state.books.map { ["id": $0.id, "title": $0.title, "place": $0.place, "detail": $0.detail, "path": $0.folder?.path ?? NSNull(), "isRemote": $0.isRemote, "hasCover": state.covers[$0.id].map { $0.image != nil || $0.file != nil } ?? false, "actions": $0.actions.map(\.rawValue)] as [String: Any] }]
        case "templates":
            let window = try app().library, state = window.state
            if window.window?.isVisible != true { try app().showTemplates(nil) }
            if !text("place").isEmpty { TemplatesWindow.place = URL(fileURLWithPath: text("place")) }
            if let search = command["search"] as? String { state.search = search }
            if !text("template").isEmpty { state.selected = text("template") }
            if let files = command["import"] as? [String] { window.importTemplates(files.map { URL(fileURLWithPath: $0) }) }
            if let action = TemplatesState.Action(rawValue: text("action")), !state.perform(action, on: text("template")) { throw EditorError("Not offered: " + action.rawValue) }
            if let answer = LibrarySyncNotice.Answer(rawValue: text("answer")) {
                guard let notice = state.syncNotices.first(where: { $0.answers.contains(answer) }) else { throw EditorError("Not offered: " + answer.rawValue) }
                state.onAnswer?(answer, notice)
            }
            if let allow = command["allow"] as? Bool, let template = state.current { state.onAllow?(allow, template) }
            try Self.picture(window.window, text("path"))
            return ["isVisible": window.window?.isVisible ?? false, "isBusy": state.isBusy, "sheets": window.window?.sheets.count ?? 0, "selected": state.selected ?? "", "results": state.results.map { [$0.words] + $0.details }, "sync": state.syncNotices.map(\.words), "trusted": state.trusted.sorted(), "isKnown": state.templates != nil,
                    "templates": state.shown.map { ["id": $0.id, "label": $0.label, "version": $0.version, "isBuiltIn": $0.isBuiltIn, "network": $0.network, "folder": $0.folder.path, "hasPicture": $0.picture != nil, "unavailable": $0.unavailable ?? NSNull()] as [String: Any] }]
        case "duplicate":
            BookDocument.placeOfDuplicate = (URL(fileURLWithPath: text("path")), command["all"] as? Bool ?? true)
            try document(command).duplicateBook(nil)
        case "print":
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.isForPrinting = true
            configuration.activates = !QuietChecks.isOn
            _ = try? await NSWorkspace.shared.open([URL(fileURLWithPath: text("path"))], withApplicationAt: Bundle.main.bundleURL, configuration: configuration)
        case "validate":
            // `text`: in the window of this text.
            let book = try document(command).book!, window = (command["text"] as? String).flatMap { book.textEditors.windows[$0]?.window } ?? book.bookWindow
            var offers: [String: Any] = [:]
            for action in command["actions"] as? [String] ?? [] {
                let item = NSMenuItem(title: "", action: Selector((action)), keyEquivalent: "")
                offers[action] = ["enabled": offer(item, window), "title": item.title]
            }
            return ["offers": offers]
        case "move":
            let document = try document(command)
            let problem: Error? = await withCheckedContinuation { continuation in
                document.move(to: URL(fileURLWithPath: text("path"))) { continuation.resume(returning: $0) }
            }
            if let problem { throw problem }
        case "coordinate":
            let url = try document(command).fileURL!, kind = text("for")
            // Off the main thread: the document is asked first, and may need it.
            return try await Task.detached {
                var problem: NSError?, texts: [String: String] = [:]
                let coordinator = NSFileCoordinator()
                if kind == "read" {
                    coordinator.coordinate(readingItemAt: url, options: [], error: &problem) { place in
                        let folder = place.appendingPathComponent("texts")
                        texts["project.json"] = try? String(contentsOf: place.appendingPathComponent("project.json"), encoding: .utf8)
                        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                            texts[name] = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
                        }
                    }
                } else {
                    coordinator.coordinate(writingItemAt: url, options: kind == "delete" ? .forDeleting : [], error: &problem) { place in
                        if kind == "delete" { try? FileManager.default.removeItem(at: place) } else {
                            try? Data("Written by another program.\n".utf8).write(to: place.appendingPathComponent("texts/notebook.md"))
                        }
                    }
                }
                if let problem { throw problem }
                return ["texts": texts]
            }.value
        case "window":
            guard let book = try document(command).book, let inner = command["command"] as? [String: Any] else { throw EditorError("No window") }
            return await TestControl().answer(inner, book)
        case "editing":
            guard let book = try document(command).book else { throw EditorError("No window") }
            let editing = book.editing
            let current = await editing.session.current
            return ["compiled": await editing.template.compiled, "reused": await editing.template.reused, "types": [await editing.template.typesChecked, await editing.template.typesReused], "declared": editing.declarations.opened, "loads": editing.drawings.loads, "number": current.number, "revision": current.snapshot.revision.id, "pageTook": editing.pageTook.map { [$0.number, $0.at] } ?? NSNull(),
                    "now": ProcessInfo.processInfo.systemUptime, "status": book.statusText, "isCurrent": book.changesToShow.isEmpty,
                    "dirty": book.sidebar.dirtyIDs.sorted(), "ids": book.sidebar.state?.ids ?? [], "requested": book.requested, "typing": book.pageTyping,
                    "refused": ["count": editing.refusals.count, "words": editing.refusals.words], "sites": editing.sites.allowed, "undo": editing.undoLabel ?? NSNull(), "redo": editing.redoLabel ?? NSNull(), "copy": editing.isCopy, "changes": book.changesHeard]
        case "text": return try await textEditor(command)
        case "manage": return try await manageAssets(command)
        case "picture":
            let window = try document(command).book!.bookWindow
            // `drawn`: as AppKit draws it, title bar and all. The window server has no picture of a window while the screen is locked.
            if command["drawn"] as? Bool == true, let frame = window.contentView?.superview { try Self.draw(frame, to: text("path")) } else {
                try Self.picture(command["sheet"] as? Bool == true ? window.attachedSheet : window, text("path"), ofSheet: false)
            }
        case "menus": return ["menus": Self.updated(NSApp.mainMenu).map { describe($0) }, "outside": Outside.opened, "dock": DockProgress.shown]
        case "agentStatus":
            guard let bar = try document(command).book?.statusBar else { throw EditorError("No window") }
            if command["click"] as? Bool == true { bar.chrome.onShowAgents() }
            return ["shown": bar.chrome.agents ?? NSNull(), "tooltip": bar.chrome.agentsTooltip]
        case "menu":
            // As a click does: `path` is the titles from the menu bar down.
            var items = Self.updated(NSApp.mainMenu), chosen: NSMenuItem?
            for title in command["path"] as? [String] ?? [] {
                for one in items where !one.isSeparatorItem && one.submenu == nil { _ = isOffered(one) }
                guard let next = items.first(where: { $0.title == title && !$0.isSeparatorItem }) else { throw EditorError("No menu item " + title) }
                (chosen, items) = (next, Self.updated(next.submenu))
            }
            guard let item = chosen, let action = item.action, let target = menuTarget(item), isOffered(item) else { return ["enabled": false] }
            return ["enabled": true, "done": NSApp.sendAction(action, to: target, from: item)]
        case "quit": DocumentAppDelegate.requestQuit()
        default: throw EditorError("Unknown command")
        }
        return [:]
    }

    /// As `NSApp.target(forAction:)` finds it for the key window, which there is none of while the screen is locked: the first in the window's responder chain
    /// that has the command, then the window controller, then the document.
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
    /// The active window for menu dispatch, or the frontmost visible main-capable window when running in the background.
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
        // AppKit has asked them itself, whatever window has the keys.
        if item.target == nil, target === controller || target === NSApp { return item.isEnabled }
        if let target = target as? NSMenuItemValidation { return target.validateMenuItem(item) }
        return (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
    }
    private func describe(_ item: NSMenuItem) -> [String: Any] {
        if item.isSeparatorItem { return ["title": "-"] }
        let keys: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let names = ["\u{F700}": "↑", "\u{F701}": "↓"]
        // The validation sets the title.
        let isEnabled = isOffered(item)
        var words: [String: Any] = ["title": item.title, "enabled": isEnabled]
        if !item.keyEquivalent.isEmpty {
            let isShifted = item.keyEquivalent != item.keyEquivalent.lowercased()
            words["key"] = keys.filter { item.keyEquivalentModifierMask.contains($0.0) || $0.0 == .shift && isShifted }.map(\.1).joined() + (names[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
        }
        if item.state == .on { words["on"] = true }
        if item.isHidden { words["hidden"] = true }
        if item.submenu != nil { words["items"] = Self.updated(item.submenu).map { describe($0) } }
        return words
    }
    /// As a menu asks.
    private func offer(_ item: NSMenuItem, _ window: NSWindow) -> Bool {
        guard let target = target(item, window) else { return false }
        if let target = target as? NSMenuItemValidation { return target.validateMenuItem(item) }
        return (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
    }

    private func state() async -> [String: Any] {
        var documents: [[String: Any]] = []
        for document in controller.books {
            let window = document.book?.bookWindow, current = await document.session.current
            documents.append([
                "book": document.name, "path": document.fileURL?.path ?? "", "session": current.snapshot.folder.path, "title": window?.title ?? "",
                "unsaved": current.hasUnsavedEdits, "problem": current.durability.problem.map { "\($0)" } ?? NSNull(),
                "dot": window?.isDocumentEdited ?? false, "edited": document.isDocumentEdited || document.hasUnautosavedChanges,
                "modified": document.fileModificationDate.map { $0.timeIntervalSince1970 * 1000 } ?? 0,
                "restorable": window?.isRestorable ?? false, "visible": window?.isVisible ?? false, "page": document.book?.browser != nil,
                "sheets": (window?.sheets ?? []).map { sheet -> [String: Any] in
                    if let conflict = ConflictSheet.of(sheet) {
                        return ["texts": conflict.state.texts, "buttons": conflict.state.buttonTitles]
                    }
                    if let trust = BookTrustQuestion.of(sheet)?.state {
                        return ["texts": trust.texts, "buttons": trust.buttonTitles]
                    }
                    if let away = UnreachableCopiesSheet.of(sheet)?.state {
                        return ["texts": away.texts, "buttons": away.buttonTitles]
                    }
                    return ["texts": Self.texts(sheet.contentView), "buttons": Self.buttons(sheet.contentView).map(\.title)]
                },
            ])
        }
        let alert = NSApp.modalWindow.map { ["texts": Self.texts($0.contentView), "buttons": Self.buttons($0.contentView).map(\.title)] }
        return ["alert": alert ?? NSNull(), "documents": documents, "refusals": AppKitRefusals.all, "sessions": BookSession.live.count, "quitting": controller.isQuitting, "prints": DocumentAppDelegate.printRequests,
                "recents": controller.recentDocumentURLs.count, "windows": NSApp.windows.filter { $0 is BookDocumentWindow && $0.isVisible }.count, "active": NSApp.isActive,
                "menus": NSApp.mainMenu?.items.compactMap(\.submenu?.title) ?? []]
    }

    private static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) } }
    private static func buttons(_ view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons($0) }
    }
    /// Drawn here: the window server draws nothing new while the screen is locked.
    static func draw(_ view: NSView, to path: String) throws {
        guard let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds), let context = NSGraphicsContext(bitmapImageRep: picture) else { throw EditorError("No picture") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: picture)
        try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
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
