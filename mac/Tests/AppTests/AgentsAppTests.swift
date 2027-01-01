#if canImport(ImageFlow)
import AppKit
import Darwin
@testable import ImageFlow
import ImageFlowAgentLink
import ImageFlowAgents
import ImageFlowBookCore
import ImageFlowAppSupport
import ImageFlowEditing
import ImageFlowSyncSetup
import ImageFlowUI
import XCTest

/// Agents in the app (mac/checks/agents.mjs): the switch, what an agent does to an open book and what the window shows of it, how it and the user stay out of each other's way, and what it sees and has drawn.
///
/// They come over the socket of the app, as its helper does, to an `AgentAccess` over settings of the test's own. The status bars show the app's own access, which is off again after the test.
@MainActor
final class AgentsAppTests: AppTestCase {
    // `details` has an empty box.
    override class var sheets: Set<String>? { ["title", "contents", "coast", "details", "notebook", "weather"] }

    private var agents: AgentAccess!, templates: AppTemplates!, link: AgentLink?, settings: SettingsWindow?, sync: AppSync?
    private var keys = 0

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        let made = AppTemplates(userData, engine: try XCTUnwrap(controller.setup).engine)
        templates = made
        agents = AgentAccess(userData, controller) { made }
    }
    override func tearDown() async throws {
        if let agents {
            await link?.close()
            agents.stop()
            settings?.close()
            await sync?.stop()
            if delegate.agents.isOn { try delegate.agents.set(false) }
            for book in controller.books.compactMap(\.book) { await dismissTrust(of: book) }
        }
        (agents, templates, link, settings, sync) = (nil, nil, nil, nil, nil)
        try await super.tearDown()
    }

    // MARK: The switch

    func testAccessIsAPrivateFileAndSocketForAsLongAsItIsOn() async throws {
        let folder = try starterBook()
        try await open(folder)
        let settings = try settingsWindow()
        settings.select(.agents)
        link = try agent()
        XCTAssertEqual(settings.state.agents.status, "Off")
        XCTAssertFalse(exists(connection))
        await assertRefused("CONNECTION_UNAVAILABLE", "list_books")

        settings.setAgents(true)
        XCTAssertTrue(agents.isOn)
        let before = try ConnectionFile.read(connection.path), socket = URL(fileURLWithPath: before.socket)
        XCTAssertEqual(try [connection, socket, socket.deletingLastPathComponent()].map(mode), [0o600, 0o600, 0o700])
        let answer = try await call("list_books").fields, books = try XCTUnwrap(answer["projects"] as? [[String: Any]]), book = try XCTUnwrap(books.first)
        XCTAssertEqual(books.count, 1)
        XCTAssertNotNil(answer["scope"])
        XCTAssertEqual(book.keys.sorted(), ["bookFormat", "folder", "history", "project", "revision", "title", "writable"])
        XCTAssertEqual([book["title"] as? String, book["folder"] as? String], ["Along the coast", folder.path])
        XCTAssertEqual(book["writable"] as? Bool, true)
        XCTAssertEqual((book["revision"] as? String)?.wholeMatch(of: #/[0-9a-f]{64}/#) != nil, true)
        XCTAssertEqual((book["history"] as? [String: Any])?.count, 0)
        try await wait(for: "Settings names the agent") { settings.state.agents.status.contains("Check agent") }

        settings.setAgents(false)
        XCTAssertFalse(agents.isOn)
        XCTAssertEqual([exists(connection), exists(socket.deletingLastPathComponent())], [false, false], "Nothing is left")
        await assertRefused("CONNECTION_UNAVAILABLE", "list_books")
        XCTAssertEqual(try json(userData.appendingPathComponent("preferences.json")) as NSDictionary, ["agentAccess": false])

        try agents.set(true)
        XCTAssertNotEqual(try ConnectionFile.read(connection.path).token, before.token)
        let again = try await now()
        XCTAssertEqual(again["project"] as? String, book["project"] as? String, "The book was open all the time")
    }

    func testAccessGoesOffThoughThatCannotBeSaved() async throws {
        let user = Answers(), settings = try settingsWindow(), file = userData.appendingPathComponent("preferences.json")
        settings.setAgents(true)
        link = try agent()
        try await assertAnswers("list_books")
        // No file can be written in the place of a folder.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        await user.whileAsked { settings.setAgents(false) }
        XCTAssertEqual(user.alerts.count, 1)
        XCTAssertEqual(user.alerts.first?.hasPrefix("Agent access is off, but"), true, "\(user.alerts)")
        XCTAssertEqual([agents.isOn, settings.state.agents.isOn, exists(connection)], [false, false, false])
        await assertRefused("CONNECTION_UNAVAILABLE", "list_books")

        try FileManager.default.removeItem(at: file)
        settings.setAgents(true)
        XCTAssertTrue(agents.isOn)
        try await assertAnswers("list_books")
    }

    func testTheStatusBarNamesTheAgentsThatAreConnected() async throws {
        let (_, book) = try await open(starterBook()), chrome = book.statusBar.chrome
        XCTAssertNil(chrome.agents, "Nothing is shown while it is off")
        try delegate.agents.set(true)
        try await wait(for: "it is on in the status bar") { chrome.agents == [] }
        XCTAssertEqual(chrome.agentsTooltip, "No agent connected")
        let launch = OtherApps.agentLaunch(try XCTUnwrap(settingsFolder())), one = try agent(launch.args[1]), another = try agent(launch.args[1])
        defer { Task { await one.close(); await another.close() } }
        _ = try await one.call("list_books", .record(Record()), as: "Check agent")
        try await wait(for: "the agent") { chrome.agents == ["Check agent"] }
        _ = try await another.call("list_books", .record(Record()), as: "Another agent")
        try await wait(for: "both") { chrome.agentsTooltip == "Connected: Another agent, Check agent" }
        await another.close()
        try await wait(for: "the one that is left") { chrome.agents == ["Check agent"] }
        chrome.onShowAgents()
        XCTAssertEqual([delegate.settings.window?.isVisible, delegate.settings.pane == .agents], [true, true])
        try delegate.agents.set(false)
        try await wait(for: "nothing is shown") { chrome.agents == nil }
    }

    // MARK: Changes

    func testADryRunSaysWhatWouldChangeAndChangesNothing() async throws {
        let (document, book) = try await connected(), before = await book.editing.session.current.number, files = try data(document, "project")
        let plan = try await apply([heading("coast", "Only planned")], ["dryRun": true]).fields
        XCTAssertEqual([plan["state"] as? String, "\(plan["committed"] ?? "")", "\(plan["dryRun"] ?? "")"], ["ready", "0", "1"])
        XCTAssertEqual(plan["affectedSpreads"] as? [String], ["coast"])
        let after = await book.editing.session.current.number
        XCTAssertEqual(after, before)
        XCTAssertNil(book.editing.undoLabel)
        XCTAssertEqual(try data(document, "project"), files)
    }

    func testAChangeShowsEverywhereAndIsTakenBackAsAWhole() async throws {
        let (document, book) = try await connected(), old = try XCTUnwrap(headings(document)["coast"]), ids = try XCTUnwrap(book.workspace.sheets?.ids), settings = book.sidebar.model.settings
        try await go(book, to: "notebook")
        settings.isOpen = true
        func font() -> String? { settings.visibleFields.first { $0.target.key.text == "headingFont" }?.value.text?.text }
        try await wait(for: "the settings of the book") { font() == "serif" }
        let answer = try await apply([heading("coast", "Written by an agent"), heading("notebook", "Beside the notebook", page: "left"), ["op": "set_parameter", "scope": "document", "key": "headingFont", "value": "sans"], ["op": "duplicate_spread", "spread": "coast"]]).fields
        XCTAssertEqual([answer["state"] as? String, "\(answer["committed"] ?? "")", (answer["history"] as? [String: Any])?["undo"] as? String], ["ready", "1", "Agent change 1"], "\(answer)")
        XCTAssertEqual(try headings(document)["coast"], "Written by an agent", "It is on the disk when it is answered")
        let revision = try await now()["revision"] as? String
        XCTAssertEqual(revision, answer["revision"] as? String)
        try await isShown(book)
        try await draws(book, "coast", "Written by an agent")
        try await wait(for: "the settings and the sidebar") { font() == "sans" && book.workspace.sheets?.ids.count == ids.count + 1 }
        try await wait(for: "the Inspector") { book.inspector.sections.parameters.fieldText("heading") == "Beside the notebook" }

        let undo = try menus(book.bookWindow).undo()
        XCTAssertTrue(undo.title.contains("Agent change 1"), undo.title)
        try menus(book.bookWindow).choose(undo)
        try await wait(for: "all is as before") { font() == "serif" && book.workspace.sheets?.ids == ids }
        // The window went to where the sheet was that is gone.
        try await go(book, to: "notebook")
        try await wait(for: "the Inspector as before") { book.inspector.sections.parameters.fieldText("heading") == "From the notebook" }
        try await isShown(book)
        try await draws(book, "coast", old)
        try await save(document)
        XCTAssertEqual(try headings(document)["coast"], old)
        XCTAssertEqual(book.editing.redoLabel, "Agent change 1")
    }

    func testARequestCountsOnceAndNotForAnOlderBook() async throws {
        let (document, book) = try await connected()
        let first = try await request([heading("coast", "Once")]), done = try await call("apply_book_changes", first).fields
        XCTAssertEqual(done["committed"] as? Bool, true, "\(done)")
        let number = await book.editing.session.current.number, again = try await call("apply_book_changes", first).fields
        XCTAssertEqual(again["replayed"] as? Bool, true)
        XCTAssertEqual(again["checkpointId"] as? String, done["checkpointId"] as? String)

        // The user goes on, with an edit that has a name for Undo.
        let isTaken = await book.editing.edit([EditOperation.setTitle("Edited by the user")], label: "Title", basedOn: nil, ifStale: .apply)
        XCTAssertTrue(isTaken)
        let listed = try await now()
        XCTAssertEqual([listed["title"] as? String, (listed["history"] as? [String: Any])?["undo"] as? String], ["Edited by the user", "Title"])
        XCTAssertNotEqual(listed["revision"] as? String, done["revision"] as? String)
        try await save(document)
        var stale = first
        (stale["idempotencyKey"], stale["expectedRevision"]) = ("stale", done["revision"])
        let refused = try await call("apply_book_changes", stale)
        XCTAssertEqual(refused.code, "REVISION_CONFLICT")
        XCTAssertEqual(refused.error["changed"] as? [String], ["project.json"])
        XCTAssertEqual(refused.error["currentRevision"] as? String, listed["revision"] as? String)

        let wrong = try await apply([heading("coast", "Not made"), ["op": "remove_spread", "spread": "nowhere"]])
        XCTAssertEqual(wrong.code, "SPREAD_NOT_FOUND")
        XCTAssertEqual(wrong.error["operationIndex"] as? Int, 1)
        let after = await book.editing.session.current.number
        XCTAssertEqual(after, number + 1, "Only the edit of the user came to it")
        XCTAssertEqual(try headings(document)["coast"], "Once")
    }

    func testTheHistoryHasEverySaveAndByWhom() async throws {
        let (document, book) = try await connected(), first = try await request([heading("coast", "From an agent"), heading("weather", "This, too")]), done = try await call("apply_book_changes", first).fields
        try menus(book.bookWindow).choose(menus(book.bookWindow).undo())
        try await wait(for: "it is taken back") { book.editing.redoLabel == "Agent change 1" }
        try await save(document)
        func list(_ more: [String: Any]) async throws -> [String: Any] { try await call("list_book_checkpoints", ["project": document.agentHandle].merging(more) { $1 }).fields }
        let all = try await list(["limit": 50]), checkpoints = try XCTUnwrap(all["checkpoints"] as? [[String: Any]]), labels = checkpoints.compactMap { $0["label"] as? String }
        XCTAssertTrue(all["nextCursor"] is NSNull)
        XCTAssertEqual((all["changedOutsideSinceLatest"] as? [Any])?.count, 0)
        XCTAssertEqual(checkpoints.filter { $0["origin"] as? String == "mcp" }.count, 1, "\(labels)")
        XCTAssertTrue(labels.contains("Undo Agent change 1"), "\(labels)")
        let named = try await list(["idempotencyKey": first["idempotencyKey"]!]), one = try XCTUnwrap((named["checkpoints"] as? [[String: Any]])?.first), who = try XCTUnwrap(one["mcp"] as? [String: Any])
        XCTAssertEqual(one["checkpointId"] as? String, done["checkpointId"] as? String)
        XCTAssertEqual(who["client"] as? String, "Check agent")
        XCTAssertEqual((who["changes"] as? [Any])?.count, 2)
    }

    // MARK: The user and an agent at once

    func testAValueThatIsNotEnteredYetKeepsAnAgentOut() async throws {
        let (document, book) = try await connected()
        try await go(book, to: "notebook")
        func entered() throws -> String? { try (((spread(document, "notebook")["pages"] as? [String: Any])?["left"] as? [String: Any])?["params"] as? [String: Any])?["heading"] as? String }
        // A changed book is checked after some seconds, which first enters what a field has.
        try await wait(for: "the book is checked", within: 60) { book.jobs.report != nil && !book.jobs.checking }
        XCTAssertTrue(book.inspector.sections.parameters.beginTyping(key: "heading", text: " typed"))
        XCTAssertNotNil(book.inspector.uncommittedNotice)
        let refused = try await apply([heading("coast", "Not now")])
        XCTAssertEqual(refused.code, "EDIT_IN_PROGRESS")
        XCTAssertEqual((refused.error["message"] as? String)?.hasSuffix("Nothing can be saved while it is open."), true, "\(refused.error)")
        XCTAssertEqual((refused.error["activeEditor"] as? [String: Any])?["label"] as? String, "Inspector")
        book.inspector.commitPending()
        try await wait(for: "it is entered") { try entered()?.contains("typed") == true && book.inspector.uncommittedNotice == nil }
        XCTAssertNotEqual(try headings(document)["coast"], "Not now")
        let next = try await apply([heading("coast", "Now")]).fields
        XCTAssertEqual(next["committed"] as? Bool, true, "\(next)")
    }

    func testWhereTheUserIsTypingAnAgentIsRefusedAndMayChangeAnotherSpread() async throws {
        let (document, book) = try await connected()
        try await go(book, to: "title")
        try await click(book, 0.73, 0.83)
        try await wait(for: "the heading is open") { book.editBarState.kind == .text && book.pageTyping }
        func draft() async throws -> String { try await evaluate(book, "JSON.stringify(window.__imageflowEditBar.getState().draft?.text ?? '')") }
        // To the view that has the focus, and not through the keyboard.
        (book.bookWindow.firstResponder as? NSTextInputClient)?.insertText("typed ", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait(for: "it is typed") { try await draft().contains("typed ") }
        let number = await book.editing.session.current.number, refusals = book.editing.refusals.count
        for operations: [[String: Any]] in [[heading("title", "Over the typing")], [["op": "set_title", "title": "The whole book"]]] {
            let refused = try await apply(operations)
            XCTAssertEqual(refused.code, "EDIT_IN_PROGRESS", "\(refused.fields)")
            let editor = try XCTUnwrap(refused.error["activeEditor"] as? [String: Any])
            XCTAssertEqual(editor["spread"] as? String, "title")
            XCTAssertEqual((editor["field"] as? String)?.contains("heading"), true, "\(editor)")
        }
        let same = await book.editing.session.current.number
        XCTAssertEqual(same, number)
        let beside = try await apply([heading("weather", "Beside the typing")]).fields
        XCTAssertEqual(beside["committed"] as? Bool, true, "\(beside)")
        try await wait(for: "the page has it") { (book.editing.pageTook?.number ?? 0) > number }
        let still = try await draft()
        XCTAssertTrue(still.contains("typed "), still)

        book.performEditBarAction(.done)
        try await wait(for: "the typing is saved") { try headings(document)["title"]?.contains("typed ") == true && !book.pageTyping }
        XCTAssertEqual(try headings(document)["weather"], "Beside the typing")
        XCTAssertEqual(book.editing.refusals.count, refusals)
        try await wait(for: "nobody types") { !book.pageHasEditor && !book.pageHasEdits }
        let after = try await apply([heading("title", "After the typing")]).fields
        XCTAssertEqual(after["committed"] as? Bool, true, "\(after)")
    }

    func testWhereAnEditorIsOpenAnAgentIsRefusedAndBesideItNothingIsLost() async throws {
        let (document, book) = try await connected(dial: true)
        func turns() throws -> Int { try (((spread(document, "dial")["elements"] as? [String: Any])?["dial"] as? [String: Any])?["params"] as? [String: Any])?["turns"] as? Int ?? 0 }
        func editing() async throws -> String { try await evaluate(book, "JSON.stringify(window.__imageflowSheetTest?.editing() ?? '')") }
        try await go(book, to: "dial")
        let opened = try await evaluate(book, "window.__imageflowSheetTest.openEditor({ element: 'dial' }).then(one => String(one.opened))")
        XCTAssertTrue(opened.contains("true"), opened)
        try await wait(for: "the editor is open") { try await editing().contains("element editor") && book.pageEditing != nil }
        let unasked = await book.settleForJob(isAskedFor: false), stays = try await editing()
        XCTAssertNil(unasked)
        XCTAssertTrue(stays.contains("element editor"), "The check of a changed book closes no editor")
        func click() async throws {
            try await self.click(book, 0.5, 0.5)
        }
        // It takes none before it has been drawn.
        try await wait(for: "it takes clicks") {
            try await click()
            for _ in 0..<50 where try turns() == 0 { try await Task.sleep(for: .milliseconds(20)) }
            return try turns() > 0
        }
        try await wait(for: "nothing is on its way") { !book.pageHasEdits }
        let first = try turns()

        let number = await book.editing.session.current.number, refusals = book.editing.refusals.count
        for operations: [[String: Any]] in [[["op": "set_parameter", "scope": "element", "spread": "dial", "owner": "dial", "key": "turns", "value": 9]], [["op": "set_title", "title": "The whole book"]]] {
            let refused = try await apply(operations)
            XCTAssertEqual(refused.code, "EDIT_IN_PROGRESS", "\(refused.fields)")
            XCTAssertEqual((refused.error["activeEditor"] as? [String: Any])?["spread"] as? String, "dial")
        }
        let same = await book.editing.session.current.number
        XCTAssertEqual(same, number)
        let beside = try await apply([heading("coast", "Beside the editor")]).fields
        XCTAssertEqual(beside["committed"] as? Bool, true, "\(beside)")

        // The page sends its edit late: the agent is first with the book it knows, and the page's comes after it.
        _ = try await evaluate(book, """
        (() => { const channel = window.__imageflowChannel, request = window.__heldRequest = channel.request, event = window.__heldEvent = channel.event;
          channel.request = (type, ...rest) => type === 'requestEdit' ? new Promise(done => setTimeout(done, 1500)).then(() => request.call(channel, type, ...rest)) : request.call(channel, type, ...rest);
          channel.event = (type, ...rest) => type === 'pending' ? undefined : event.call(channel, type, ...rest); return 'true'; })()
        """)
        try await click()
        let faster = try await apply([heading("coast", "Faster than the page")]).fields
        XCTAssertEqual(faster["committed"] as? Bool, true, "\(faster)")
        XCTAssertEqual(try turns(), first, "The agent was first")
        try await wait(for: "the turn of the user is saved, too") { try turns() == first + 1 }
        _ = try await evaluate(book, "(() => { const channel = window.__imageflowChannel; channel.request = window.__heldRequest; channel.event = window.__heldEvent; return 'true'; })()")
        let open = try await editing()
        XCTAssertTrue(open.contains("element editor"), "It stays open")
        XCTAssertEqual(try headings(document)["coast"], "Faster than the page")
        XCTAssertEqual(book.editing.refusals.count, refusals)
        try await click()
        try await wait(for: "it goes on") { try turns() == first + 2 }
        try await go(book, to: "coast")
    }

    func testACallThatIsGivenUpWhileItWaitsChangesNothing() async throws {
        let (document, book) = try await connected(), before = await book.editing.session.current.number, asked = try await request([heading("coast", "Given up")])
        try await pagePending(true, book)
        try await wait(for: "the page has an edit under way") { book.pageHasEdits }
        let link = try XCTUnwrap(link), arguments = try value(asked)
        let waiting = Task { try await link.call("apply_book_changes", arguments, as: "Check agent") }
        try await Task.sleep(for: .milliseconds(500))
        waiting.cancel()
        do { XCTFail("answered: \(try await waiting.value)") } catch { XCTAssertEqual((error as? LinkError)?.code, "CANCELLED") }
        // The app hears of it by the socket, and of the page by the page.
        try await Task.sleep(for: .milliseconds(500))
        try await pagePending(false, book)
        try await Task.sleep(for: .milliseconds(700))
        let after = await book.editing.session.current.number
        XCTAssertEqual(after, before)
        let again = try await call("apply_book_changes", asked).fields
        XCTAssertEqual(again["committed"] as? Bool, true, "\(again)")
        XCTAssertNil(again["replayed"])
        XCTAssertEqual(try headings(document)["coast"], "Given up")
    }

    // MARK: What an agent sees

    func testAnAgentSeesTheBookAsItIs() async throws {
        let (document, book) = try await connected(dial: true), folder = document.fileURL!, file = try project(of: folder), ids = try XCTUnwrap(file["spreads"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        let photos = try json(folder.appendingPathComponent("photos.json")).keys.sorted(), listed = try await now()
        func inspect(_ view: String, _ more: [String: Any] = [:]) async throws -> [String: Any] { try await ask("inspect_book", ["view": view].merging(more) { $1 }).fields }
        let summary = try await inspect("summary")
        XCTAssertEqual([summary["revision"] as? String, summary["title"] as? String], [listed["revision"] as? String, "Along the coast"])
        XCTAssertEqual(summary["total"] as? Int, ids.count)
        XCTAssertEqual(try checks(summary), ["passed", "passed", "completed"])
        // The book was drawn for it: a box of the starter is empty, and the text of the dial is close to the edge.
        // The photos of a test are small and its sheets are few (AppTestHelpers.swift).
        XCTAssertEqual(Set(try diagnostics(summary)).subtracting(["photo-resolution-low"]), ["page-sequence", "photo-box-empty", "text-outside-safe-area"])
        XCTAssertGreaterThan(summary["pages"] as? Int ?? 0, ids.count)

        let spreads = try await inspect("spreads", ["limit": 100])
        XCTAssertEqual((spreads["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ids)
        let cover = try await inspect("cover")
        XCTAssertNotNil((cover["cover"] as? [String: Any])?["artwork"])
        let parameters = try await inspect("parameters", ["spread": "dial"])
        XCTAssertTrue("\((parameters["items"] as? [Any])?.first ?? "")".contains("turns"), "The declarations are of this book’s template")
        let sources = try await inspect("sources", ["limit": 100])
        XCTAssertEqual((sources["counts"] as? [String: Any])?["photo"] as? Int, photos.count)
        XCTAssertTrue(try XCTUnwrap(sources["items"] as? [[String: Any]]).filter { $0["kind"] as? String == "photo" }.allSatisfy { ($0["width"] as? Int ?? 0) > 0 && ($0["height"] as? Int ?? 0) > 0 })
        let sheet = try await ask("inspect_book", ["view": "sources", "photos": photos, "sheet": ["columns": 4, "maxEdge": 900]])
        XCTAssertEqual(((sheet.fields["image"] as? [String: Any])?["cells"] as? [[String: Any]])?.compactMap { $0["photo"] as? String }, photos)
        XCTAssertEqual(sheet.reply.image?.mimeType, "image/jpeg")
        XCTAssertNotNil(sheet.picture)

        let context = try await ask("get_authoring_context").fields
        XCTAssertEqual([context["revision"] as? String, context["root"] as? String], [listed["revision"] as? String, folder.path])
        XCTAssertEqual((context["templateFiles"] as? [String])?.contains("template/index.tsx"), true)
        XCTAssertGreaterThan((context["topics"] as? [Any])?.count ?? 0, 20)
        let code = try String(contentsOf: template(document), encoding: .utf8), source = try await ask("get_authoring_context", ["includeSource": ["template/index.tsx"]]).fields
        XCTAssertEqual(((source["sources"] as? [String: Any])?["template/index.tsx"] as? [String: Any])?["text"] as? String, String(code.utf16.prefix(32_000)))
        let shipped = try await ask("get_authoring_context", ["docs": ["geometry"], "includeExamples": ["minimal"]]).fields
        XCTAssertEqual((shipped["docs"] as? [String: Any])?["geometry"] as? String, try repositoryText("docs/template-api/geometry.md"))
        XCTAssertEqual((shipped["examples"] as? [[String: Any]])?.first?["source"] as? String, try repositoryText("docs/examples/minimal.tsx"))

        // After an edit, at once, and after a change of the template, which nobody has told the app of.
        let edit = try await apply([heading("coast", "Seen by an agent")]).fields, after = try await inspect("spreads", ["spread": "coast"])
        XCTAssertEqual(after["revision"] as? String, edit["revision"] as? String)
        XCTAssertEqual((((after["items"] as? [[String: Any]])?.first?["params"]) as? [String: Any])?["heading"] as? String, "Seen by an agent")
        try code.replacingOccurrences(of: "label: 'Dial',", with: "label: 'Another dial',").write(to: template(document), atomically: true, encoding: .utf8)
        let changed = try await ask("get_authoring_context").fields
        XCTAssertEqual((((changed["template"] as? [String: Any])?["spreads"] as? [String: Any])?["dial"] as? [String: Any])?["label"] as? String, "Another dial")
        XCTAssertNotEqual(changed["revision"] as? String, after["revision"] as? String)
        try (code + "\n}").write(to: template(document), atomically: true, encoding: .utf8)
        let broken = try await inspect("summary"), problem = try XCTUnwrap((broken["diagnostics"] as? [[String: Any]])?.first)
        XCTAssertEqual([(broken["checks"] as? [String: Any])?["bundle"] as? String, problem["code"] as? String, (problem["location"] as? [String: Any])?["path"] as? String], ["failed", "template-compile-error", "template/index.tsx"])
        XCTAssertEqual(broken["total"] as? Int, ids.count)
        try code.write(to: template(document), atomically: true, encoding: .utf8)
        let mended = try await inspect("summary")
        XCTAssertEqual(try checks(mended), ["passed", "passed", "completed"])
        XCTAssertEqual(try hash(mended), try hash(summary))
        await dismissTrust(of: book)
    }

    func testABookIsCheckedInPagesOfItsOwn() async throws {
        let (document, _) = try await connected(dial: true), before = try data(document, "project"), ids = try XCTUnwrap(project(of: document.fileURL!)["spreads"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        func check(_ more: [String: Any], line: UInt = #line) async throws -> Answer {
            let answer = try await ask("check_book", more)
            XCTAssertEqual(answer.fields["state"] as? String, "ready", "\(answer.fields)".prefix(500).description, line: line)
            return answer
        }
        func image(_ answer: Answer) -> [String: Any] { answer.fields["image"] as? [String: Any] ?? [:] }
        let plain = try await check(["include": ["occurrences"]])
        XCTAssertEqual(plain.fields["checks"] as? [String: String], ["bundle": "passed", "declarations": "passed", "layout": "completed", "typescript": "not-run", "fixtures": "not-run", "print": "not-run"])
        XCTAssertTrue(try diagnostics(plain.fields).contains("photo-box-empty"))
        XCTAssertNil(plain.reply.image)

        // Its left page is a photo, its right one paper with text.
        let spread = try await check(["preview": ["target": ["spread": "contents"]]]), drawn = try XCTUnwrap(spread.picture)
        XCTAssertEqual([drawn.pixelsWide, drawn.pixelsHigh], [1000, 500])
        XCTAssertEqual([spread.reply.image?.mimeType, image(spread)["side"] as? String], ["image/png", "spread"])
        XCTAssertEqual(image(spread)["page"] as? [String: Int], ["left": 2, "right": 3])
        let colours = Set((0..<400).map { colour(drawn, (Double($0 % 20) + 0.5) / 20, (Double($0 / 20) + 0.5) / 20) })
        XCTAssertGreaterThan(colours.count, 100, "The photo is in the picture")
        XCTAssertTrue(colour(drawn, 0.98, 0.5).allSatisfy { $0 > 200 }, "The paper is in the picture")

        let revision = try XCTUnwrap(spread.fields["revision"] as? String), page = try await check(["expectedRevision": revision, "preview": ["target": ["page": 3], "format": "jpeg", "maxEdge": 600]])
        XCTAssertEqual([page.picture?.pixelsWide, page.picture?.pixelsHigh], [600, 600])
        XCTAssertEqual([page.reply.image?.mimeType, image(page)["spread"] as? String], ["image/jpeg", "contents"])
        let unnamed = try await call("check_book", ["project": document.agentHandle, "preview": ["target": ["page": 3]]])
        XCTAssertEqual(unnamed.code, "INVALID_TOOL_ARGUMENTS", "A page number means nothing without the book it is of")
        let cover = try await check(["preview": ["target": ["cover": true]]])
        XCTAssertEqual(image(cover)["cover"] as? Bool, true)
        let sheet = try await check(["preview": ["target": ["spreads": Array(ids.prefix(3)), "columns": 3]]])
        XCTAssertEqual((image(sheet)["cells"] as? [[String: Any]])?.compactMap { $0["spread"] as? String }, Array(ids.prefix(3)))
        let nowhere = try await call("check_book", ["project": document.agentHandle, "preview": ["target": ["spread": "nowhere-at-all"]]])
        XCTAssertEqual(nowhere.code, "SPREAD_NOT_FOUND")

        let inspected = try await check(["inspect": ["spread": "contents"]]), elements = try await ask("inspect_book", ["view": "elements", "spread": "contents"]).fields, items = try XCTUnwrap(elements["items"] as? [[String: Any]])
        XCTAssertEqual(items as NSArray, ((inspected.fields["render"] as? [String: Any])?["inspection"] as? [String: Any])?["items"] as? NSArray)
        XCTAssertEqual(items.first?["kind"] as? String, "photo")
        XCTAssertEqual(items.first?["editPaths"] as? [String], ["boxes.hero.caption"])

        let draft = try await check(["expectedRevision": revision, "draft": ["operations": [["op": "duplicate_spread", "spread": "contents", "ref": "copy"]]], "preview": ["target": ["spread": "$copy"]]]), made = try XCTUnwrap(draft.fields["draft"] as? [String: Any])
        XCTAssertEqual([made["applied"] as? Bool, image(draft)["draft"] as? Bool], [true, true])
        XCTAssertEqual(image(draft)["spread"] as? String, (made["references"] as? [String: Any])?["copy"] as? String)
        XCTAssertEqual(try data(document, "project"), before, "A draft is not in the book")
        let last = try await now()
        XCTAssertEqual(last["revision"] as? String, revision)
    }

    /// The Inspector never runs a picker component (`PageBook.without`), and the picture is of what the Inspector shows.
    func testThePictureOfAPickerIsWhatTheInspectorShows() async throws {
        let (document, _) = try await connected(dial: true), live = try String(contentsOf: template(document), encoding: .utf8)
        let draft = document.fileURL!.appendingPathComponent("inbox/draft"), revision = try await handle().revision
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        let declared = "choice: { tag: 'style', options: { bleed: 'Full bleed', framed: 'Framed', shaped: 'Shaped' } }", component = "component: () => <button>Of the template</button>"
        XCTAssertTrue(live.contains(declared))
        func picker(_ picker: String, choose: String) async throws -> (reply: Answer, image: [String: Any]) {
            try live.replacingOccurrences(of: declared, with: picker).write(to: draft.appendingPathComponent("index.tsx"), atomically: true, encoding: .utf8)
            let answer = try await call("check_book", ["project": document.agentHandle, "expectedRevision": revision, "draft": ["template": "inbox/draft"],
                                                       "preview": ["target": ["spread": "contents", "picker": true, "family": "pagePhoto", "choose": choose]]])
            return (answer, answer.fields["image"] as? [String: Any] ?? [:])
        }
        let both = component + ", choices: [{ label: 'Style', " + declared.dropFirst("choice: { ".count) + "]"
        let drawn = try await picker(both, choose: "Framed")
        XCTAssertEqual(drawn.image["picker"] as? String, "choices", "\(drawn.reply.fields)".prefix(900).description)
        let chosen = (drawn.image["variants"] as? [[String: Any]])?.first { $0["id"] as? String == drawn.image["chosen"] as? String }
        XCTAssertEqual((chosen?["variant"] as? [String: Any])?["style"] as? String, "framed")
        let absent = try await picker(both, choose: "Of the template")
        XCTAssertEqual(absent.reply.code, "PREVIEW_TARGET_NOT_FOUND")
        let alone = try await picker(component, choose: "Of the template")
        XCTAssertEqual(alone.reply.code, "PREVIEW_TARGET_NOT_FOUND")
        XCTAssertNil(alone.reply.picture)

        // Labels too wide for a row make the choice a menu, whose options are chosen in the same way.
        let wide = "Framed, with a wide margin of white paper on all four sides of the photo", menu = try await picker(declared.replacingOccurrences(of: "'Framed'", with: "'\(wide)'"), choose: wide)
        XCTAssertEqual(menu.image["chosen"] as? String, drawn.image["chosen"] as? String, "\(menu.reply.fields)".prefix(900).description)

        // A single choice is drawn as the same one among `choices`: with its label, and its options in the order of the picker rather than of the layouts.
        let turned = "{ tag: 'style', options: { shaped: 'Shaped', framed: 'Framed', bleed: 'Full bleed' } }"
        let single = try await picker("choice: " + turned, choose: "Framed"), several = try await picker(component + ", choices: [{ label: 'Photo style', " + turned.dropFirst(2) + "]", choose: "Framed")
        XCTAssertEqual([single.image["picker"] as? String, several.image["picker"] as? String], ["choice", "choices"])
        XCTAssertEqual(try XCTUnwrap(single.reply.picture?.tiffRepresentation), try XCTUnwrap(several.reply.picture?.tiffRepresentation))
        let names = try await picker("choice: " + turned, choose: "Round")
        XCTAssertTrue("\(names.reply.error)".contains("Shaped, Framed, Full bleed"), "\(names.reply.error)")
    }

    /// The draft's files are compiled and drawn in a page of their own: the live template, its book and the open window keep what they have.
    func testAnEditOfTheTemplateIsTriedAsADraft() async throws {
        let (document, _) = try await connected(dial: true), before = try data(document, "project"), live = try String(contentsOf: template(document), encoding: .utf8)
        let draft = document.fileURL!.appendingPathComponent("inbox/draft"), revision = try await handle().revision
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        func write(_ code: String) throws { try code.write(to: draft.appendingPathComponent("index.tsx"), atomically: true, encoding: .utf8) }
        func check(_ more: [String: Any] = [:]) async throws -> Answer {
            try await ask("check_book", ["expectedRevision": revision, "draft": ["template": "inbox/draft"].merging(more) { $1 }, "preview": ["target": ["spread": more.isEmpty ? "dial" : "$new"]]])
        }
        XCTAssertTrue(live.contains("  dial: "), "The layout that the draft has twice")
        try write(live.replacingOccurrences(of: "  dial: ", with: "  tried: spread({ label: 'Tried', render: (ctx) => <Paper context={ctx}><div style={{ position: 'absolute', inset: 0, background: 'rgb(200, 0, 0)' }} /></Paper> }),\n  dial: "))
        let tried = try await check(["operations": [["op": "insert_spread", "definition": "tried", "ref": "new"]]])
        XCTAssertEqual(tried.fields["state"] as? String, "ready", "\(tried.fields)".prefix(900).description)
        let made = try XCTUnwrap(tried.fields["draft"] as? [String: Any]), files = try XCTUnwrap(made["template"] as? [String: Any])
        XCTAssertEqual(made["applied"] as? Bool, true)
        XCTAssertEqual([files["folder"] as? String, (files["replaced"] as? [String])?.joined()], ["inbox/draft", "index.tsx"])
        let red = colour(try XCTUnwrap(tried.picture), 0.25, 0.5)
        XCTAssertTrue(red[0] > 150 && red[1] < 80 && red[2] < 80, "The new layout is in the picture: \(red)")

        try write(live + "\n}")
        let broken = try await check(), problem = try XCTUnwrap((broken.fields["diagnostics"] as? [[String: Any]])?.first)
        XCTAssertEqual([broken.fields["state"] as? String, problem["code"] as? String, (problem["location"] as? [String: Any])?["path"] as? String], ["error", "template-compile-error", "inbox/draft/index.tsx"])

        XCTAssertEqual(try String(contentsOf: template(document), encoding: .utf8), live)
        XCTAssertEqual(try data(document, "project"), before)
        let context = try await ask("get_authoring_context").fields, spreads = (context["template"] as? [String: Any])?["spreads"] as? [String: Any]
        XCTAssertNotNil(spreads?["dial"])
        XCTAssertNil(spreads?["tried"], "The live template does not have the draft's layout")
        let last = try await handle()
        XCTAssertEqual(last.revision, revision)
    }

    /// A text, a file and a photo that are elsewhere, each in its place: `check_book` draws them as saved, as a draft and as pictures (docs/decisions/0019-book-format-8-source-locations.md).
    func testABookWithLinkedSourcesIsCheckedSavedAndAsADraft() async throws {
        let (document, _) = try await connected(dial: true, track: true)
        try await linkSources(of: document)
        let placed = try await apply([["op": "set_parameter", "scope": "spread", "spread": "track", "key": "gpx", "value": "kvaenan"]])
        XCTAssertNil(placed.code, "\(placed.error)")
        let before = try data(document, "project"), revision = try await handle().revision
        let duplicate: [String: Any] = ["operations": [["op": "duplicate_spread", "spread": "notebook", "ref": "copy"]]]
        let calls: [(String, [String: Any])] = [
            ("saved", [:]), ("cover", ["cover": true]), ("text", ["preview": ["target": ["spread": "notebook"]]]), ("photo", ["preview": ["target": ["spread": "weather"]]]),
            ("file", ["preview": ["target": ["spread": "track"]]]), ("inspect", ["inspect": ["spread": "notebook"]]),
            ("draft", ["expectedRevision": revision, "draft": duplicate, "preview": ["target": ["spread": "$copy"]]]), ("fixtures", ["fixtures": ["layouts": ["textPage"], "cases": ["typical"]]]),
        ]
        for (what, more) in calls {
            let answer = try await ask("check_book", more.merging(["include": ["occurrences"]]) { $1 })
            XCTAssertEqual([answer.fields["state"] as? String, (answer.fields["checks"] as? [String: String])?["layout"]], ["ready", "completed"], "\(what): \(answer.fields)".prefix(800).description)
            XCTAssertEqual(try diagnostics(answer.fields).filter { $0.contains("failed") || $0.hasPrefix("text-source") || $0 == "source-unavailable" }, [], what)
            XCTAssertEqual(answer.picture != nil, more["preview"] != nil, what)
        }
        XCTAssertEqual(try data(document, "project"), before)
    }

    func testTypesAndFixturesOfTheTemplateAreChecked() async throws {
        let (document, _) = try await connected(dial: true), before = try data(document, "project")
        let typed = try await ask("check_book", ["typescript": true]).fields, problem = try XCTUnwrap((typed["diagnostics"] as? [[String: Any]])?.first)
        // The dial counts with a parameter whose type it does not look at.
        XCTAssertEqual([(typed["checks"] as? [String: Any])?["typescript"] as? String, problem["code"] as? String, (problem["location"] as? [String: Any])?["path"] as? String], ["failed", "typescript-error", "template/index.tsx"])
        let drawn = try await ask("check_book", ["fixtures": ["layouts": ["dial", "photo"], "cases": ["typical"], "preview": [String: Any]()]]), fixtures = try XCTUnwrap(drawn.fields["fixtures"] as? [String: Any]), coverage = try XCTUnwrap(fixtures["coverage"] as? [String: Any])
        XCTAssertEqual(fixtures["committed"] as? Bool, false)
        XCTAssertEqual(coverage["failed"] as? Int, 0, "\(coverage)")
        XCTAssertGreaterThan(coverage["rendered"] as? Int ?? 0, 0)
        XCTAssertNotNil(drawn.picture)
        XCTAssertEqual(try data(document, "project"), before)
    }

    // MARK: Files of the book

    func testAnAgentImportsATextAndRenamesIt() async throws {
        let (document, book) = try await connected(), folder = document.fileURL!, files = FileManager.default
        func send(_ tool: String, _ more: [String: Any]) async throws -> [String: Any] {
            let (project, revision) = try await handle()
            keys += 1
            let answer = try await call(tool, ["project": project, "expectedRevision": revision, "idempotencyKey": "check-\(keys)"].merging(more) { $1 }).fields
            XCTAssertEqual(answer["committed"] as? Bool, true, "\(answer)")
            return answer
        }
        func listed(_ answer: [String: Any], _ id: String) async throws -> String? {
            let view = try await ask("inspect_book", ["view": "sources", "limit": 100]).fields
            XCTAssertEqual(view["revision"] as? String, answer["revision"] as? String)
            return (view["items"] as? [[String: Any]])?.first { $0["id"] as? String == id }?["path"] as? String
        }
        try files.createDirectory(at: folder.appendingPathComponent("inbox"), withIntermediateDirectories: true)
        try Data("Hello\n".utf8).write(to: folder.appendingPathComponent("inbox/From an agent.md"))
        let imported = try await send("import_sources", ["kind": "markdown", "paths": ["inbox/From an agent.md"]]), id = try XCTUnwrap((imported["sources"] as? [[String: Any]])?.first?["id"] as? String)
        let first = try await listed(imported, id), named = try await now()
        XCTAssertEqual(first, "texts/\(id)-From an agent.md")
        XCTAssertEqual((named["history"] as? [String: Any])?["undo"] as? String, "Import assets")
        let renamed = try await send("rename_source", ["source": id, "name": "Greeting"]), path = "texts/\(id)-Greeting.md", second = try await listed(renamed, id), same = try await now()
        XCTAssertEqual([(renamed["source"] as? [String: Any])?["path"] as? String, second], [path, path])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8), "Hello\n")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.appendingPathComponent("texts").path).filter { $0.hasPrefix(id) }.count, 1)
        XCTAssertEqual((same["history"] as? [String: Any])?["undo"] as? String, "Import assets", "A new name is no step of Undo")
        try await wait(for: "the asset strip has it") { book.assets?.texts.contains { $0.source == id } == true }

        // The page has the whole book again, as after any change of its files, and follows the next edit.
        let next = try await apply([heading("coast", "After the import")]).fields
        XCTAssertEqual(next["committed"] as? Bool, true, "\(next)")
        try await draws(book, "coast", "After the import")
        try await isShown(book)
    }

    func testDependenciesOfATemplateWithoutPackagesAreMadeAnew() async throws {
        let (document, _) = try await connected(), folder = document.fileURL!, files = FileManager.default
        try files.createDirectory(at: folder.appendingPathComponent("template/.imageflow-sdk"), withIntermediateDirectories: true)
        try Data(#"{"contract":1,"sdk":"older","generated":true}"#.utf8).write(to: folder.appendingPathComponent("template/.imageflow-sdk/api.json"))
        let old = try await ask("get_authoring_context").fields["sdk"] as? [String: Any]
        XCTAssertEqual(old?["snapshot"] as? String, "stale")
        XCTAssertEqual((old?["notice"] as? String)?.contains("rebuild_dependencies"), true)
        // One without packages: npm would go to the internet for the starter's.
        try repositoryText("docs/examples/minimal.tsx").write(to: template(document), atomically: true, encoding: .utf8)
        let rebuilt = try await ask("rebuild_dependencies").fields
        XCTAssertEqual(rebuilt["state"] as? String, "ready", "\(rebuilt)")
        XCTAssertEqual([(rebuilt["imports"] as? [Any])?.count, (rebuilt["packages"] as? [String: Any])?.count], [0, 0])
        XCTAssertFalse(exists(folder.appendingPathComponent("template/vendor")))
        let sdk = try await ask("get_authoring_context").fields["sdk"] as? NSDictionary
        XCTAssertEqual(sdk, ["snapshot": "current"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(".claude/skills/imageflow-templates/SKILL.md"), encoding: .utf8), try repositoryText("skills/imageflow-templates/SKILL.md"))
    }

    func testAnAgentSavesTheTemplateIntoTheLibraryButOverNothingAndWithNoSiteAllowed() async throws {
        let (document, _) = try await connected(dial: true), code = try String(contentsOf: template(document), encoding: .utf8), id = try XCTUnwrap(code.firstMatch(of: #/(?m)^  id: '([^']+)',/#)?.1).description
        func list() async throws -> [[String: Any]] {
            let answer = try await call("list_library_templates")
            return try XCTUnwrap(answer.fields["templates"] as? [[String: Any]])
        }
        let before = try await list(), shipped = try XCTUnwrap(before.first { $0["id"] as? String == id })
        XCTAssertTrue(before.allSatisfy { $0["source"] as? String == "built-in" && ($0["layouts"] as? [Any])?.isEmpty == false })
        XCTAssertFalse("\(before)".contains(folder.path))
        // The book's template has the ID of the one it was made from, and other files.
        let refused = try await ask("save_template_to_library").fields
        XCTAssertEqual([refused["status"] as? String, refused["reason"] as? String, (refused["current"] as? [String: Any])?["hash"] as? String], ["conflict", "built-in", shipped["hash"] as? String], "\(refused)")
        XCTAssertFalse(exists(userData.appendingPathComponent("Templates/" + id)))
        let read = try await ask("read_library_template", ["template": id]).fields
        XCTAssertEqual(read["compared"] as? String, "template/ of the book")
        XCTAssertEqual((read["files"] as? [[String: Any]])?.first { $0["path"] as? String == "index.tsx" }?["status"] as? String, "changed")

        try code.replacing(#/(?m)^  id: '[^']+',/#, with: "  id: 'from-an-agent',", maxReplacements: 1).replacing(#/(?m)^  network: \[[^\]]*\],/#, with: "  network: ['https://tiles.example'],", maxReplacements: 1)
            .write(to: template(document), atomically: true, encoding: .utf8)
        let saved = try await ask("save_template_to_library").fields
        XCTAssertEqual(saved["status"] as? String, "saved", "\(saved)")
        XCTAssertEqual((saved["notice"] as? String)?.contains("does not allow the sites"), true)
        let again = try await ask("save_template_to_library").fields
        XCTAssertEqual(again["status"] as? String, "unchanged")
        let mine = try await list().first { $0["id"] as? String == "from-an-agent" }
        XCTAssertEqual([mine?["source"] as? String, mine?["hash"] as? String], ["imported", (saved["template"] as? [String: Any])?["hash"] as? String])
        XCTAssertEqual(mine?["network"] as? [String], ["https://tiles.example"])
        XCTAssertNil(mine?["networkTrust"])
        let text = try await call("read_library_template", ["template": "from-an-agent", "path": "index.tsx"]).fields["text"] as? String
        XCTAssertEqual(text?.contains("id: 'from-an-agent',"), true)
        let outside = try await call("read_library_template", ["template": "from-an-agent", "path": "../library.json"])
        XCTAssertEqual(outside.code, "PATH_NOT_ALLOWED")
        XCTAssertFalse(exists(userData.appendingPathComponent("template-trust.json")))
    }

    // MARK: Wrong calls

    func testCallsThatAreWrongOrTooLargeAreRefusedAndTheNextOneWorks() async throws {
        try agents.set(true)
        link = try agent()
        await assertRefused("INVALID_TOOL_ARGUMENTS", "check_book")
        await assertRefused("PAYLOAD_TOO_LARGE", "check_book", ["project": String(repeating: "x", count: 2 << 20)])
        try await assertAnswers("list_books")
    }

    func testTheSocketTakesNobodyWithoutTheToken() async throws {
        try agents.set(true)
        let file = try ConnectionFile.read(connection.path), list = #"{"type":"call","id":"1","name":"list_books","args":{}}"#
        func hello(_ token: String) -> String { #"{"type":"hello","token":"\#(token)","name":"Other"}"# }
        func answers(_ lines: String...) async throws -> [String] {
            let path = file.socket
            return try await Task.detached { try Self.raw(path, lines) }.value.map { answer in
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
                return (object["error"] as? [String: Any])?["code"] as? String ?? object["type"] as? String ?? ""
            }
        }
        let wrong = try await answers(hello(String(repeating: "0", count: 64)), list), none = try await answers(list), long = try await answers(String(repeating: "x", count: 8000))
        XCTAssertEqual([wrong, none, long], [["CONNECTION_UNAUTHORIZED"], ["CONNECTION_UNAUTHORIZED"], ["PAYLOAD_TOO_LARGE"]])
        let large = try await answers(hello(file.token), String(repeating: "x", count: 2 << 20))
        XCTAssertEqual(large, ["ready", "PAYLOAD_TOO_LARGE"])
        try await wait(for: "none of them is connected") { agents.clients.isEmpty }
    }

    func testABookThatWasClosedHasAnotherHandleAndKnowsWhatWasDone() async throws {
        let (document, _) = try await connected(), folder = document.fileURL!, asked = try await request([heading("coast", "Before it was closed")]), done = try await call("apply_book_changes", asked).fields
        try await close(document)
        let books = try await call("list_books").fields["projects"] as? [Any]
        XCTAssertEqual(books?.count, 0)
        try await open(folder)
        let next = try await now()["project"] as? String
        XCTAssertNotEqual(next, asked["project"] as? String)
        let closed = try await call("apply_book_changes", asked)
        XCTAssertEqual(closed.code, "PROJECT_CLOSED")
        var again = asked
        again["project"] = next
        let replayed = try await call("apply_book_changes", again).fields
        XCTAssertEqual(replayed["replayed"] as? Bool, true, "\(replayed)")
        XCTAssertEqual(replayed["checkpointId"] as? String, done["checkpointId"] as? String)
    }

    // MARK: Agents on this Mac

    /// The programs of agents are looked for in the home of the test plan, never in the user's.
    func testImageFlowIsAddedToTheAppsOfAgents() async throws {
        let files = FileManager.default, home = OtherApps.home, program = home.appendingPathComponent(".local/bin/claude"), known = home.appendingPathComponent(".claude.json"), log = home.appendingPathComponent("claude.log")
        try XCTSkipUnless(home.path.contains("/.build/xcode/app-tests/"), "Only in the home of the test plan")
        try? files.removeItem(at: home)
        defer { try? files.removeItem(at: home) }
        try files.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        // It writes down what it is asked, and has the entry from then on.
        try """
        #!/bin/sh
        [ "$1" = --version ] && { echo "2.0.0"; exit 0; }
        echo "$*" >> '\(log.path)'
        [ "$2" = add ] && printf '{"mcpServers":{"imageflow":{"command":"%s","args":["%s","%s"]}}}' "$7" "$8" "$9" > '\(known.path)'
        exit 0

        """.write(to: program, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try Data(#"{"mcpServers":{"imageflow":{"command":"/Applications/Old.app/helper","args":[]}}}"#.utf8).write(to: known)

        let settings = try settingsWindow(), state = settings.state, user = Answers(), launch = OtherApps.agentLaunch(userData)
        settings.select(.agents)
        settings.showWindow(nil)
        try await wait(for: "the apps") { state.buttonTitles(of: .agents).contains("Update: Claude Code") }
        XCTAssertEqual(state.buttonTitles(of: .agents), ["Add: Claude Desktop", "Add: ChatGPT & Codex", "Update: Claude Code", "Copy MCP Configuration"])
        XCTAssertTrue(state.press("Update: Claude Code", in: .agents))
        try await wait(for: "it is added") { state.agentNotice == "Start a new session to load ImageFlow." && state.buttonTitles(of: .agents).contains("Add Again: Claude Code") }
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "mcp remove --scope user imageflow\nmcp add --scope user imageflow -- \(launch.command) --connection \(connection.path)\n")
        XCTAssertTrue(files.isExecutableFile(atPath: launch.command), "The helper is in the app")

        state.press("Add: ChatGPT & Codex", in: .agents)
        try await wait(for: "what went wrong") { state.agentError?.hasPrefix("Neither the ChatGPT desktop app nor the Codex CLI was found.") == true }
        try await user.whileAsked {
            state.press("Add: Claude Desktop", in: .agents)
            try await wait(for: "what went wrong") { state.agentError?.hasPrefix("Claude Desktop was not found.") == true }
        }
        XCTAssertEqual(user.handed, [.show(userData.appendingPathComponent("ImageFlow.mcpb"))])
        let handed = Outside.opened.count
        state.press("Copy MCP Configuration", in: .agents)
        XCTAssertTrue(state.buttonTitles(of: .agents).contains("Copied"))
        XCTAssertEqual(Outside.opened.count, handed + 1)
        let copied = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(Outside.opened.last).utf8)) as? NSDictionary)
        XCTAssertEqual(copied, ["mcpServers": ["imageflow": ["command": launch.command, "args": launch.args, "env": [String: String]()]]])
    }

    /// The helper of this app as agents start it, with the messages of an MCP client; and the executable itself, as those start it that were connected to the Electron app.
    func testTheHelperOfTheAppServesTheOpenBook() async throws {
        let (document, _) = try await connected(), launch = OtherApps.agentLaunch(userData), executable = try XCTUnwrap(Bundle.main.executablePath)
        let bridge = "/Applications/ImageFlow.app/Contents/Resources/app.asar.unpacked/mcp-bridge.cjs"
        for (program, arguments, environment) in [(launch.command, launch.args, [:]), (executable, [bridge, "--connection", connection.path], ["ELECTRON_RUN_AS_NODE": "1"])] {
            let answers = try await talk(program, arguments, environment, [
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Helper check","version":"1.0.0"}}}"#,
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
                #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_books","arguments":{}}}"#,
            ], until: [1, 2, 3])
            XCTAssertEqual((answers[1]?["serverInfo"] as? [String: Any])?["name"] as? String, "imageflow")
            XCTAssertEqual((answers[2]?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, AgentTool.allCases.map(\.rawValue))
            let books = (answers[3]?["structuredContent"] as? [String: Any])?["projects"] as? [[String: Any]]
            XCTAssertEqual(books?.compactMap { $0["project"] as? String }, [document.agentHandle])
        }
    }
}

// MARK: - Doing

private extension AgentsAppTests {
    var userData: URL { folder.appendingPathComponent("user data", isDirectory: true) }
    var connection: URL { userData.appendingPathComponent("mcp-connection.json") }

    /// What a tool answered: its fields, its picture and its code if it failed.
    struct Answer {
        let reply: ToolReply, fields: [String: Any]
        init(_ reply: ToolReply) throws { (self.reply, fields) = (reply, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? [String: Any])) }
        var error: [String: Any] { fields["error"] as? [String: Any] ?? [:] }
        var code: String? { error["code"] as? String }
        var picture: NSBitmapImageRep? { reply.image.flatMap { Data(base64Encoded: $0.base64) }.flatMap(NSBitmapImageRep.init(data:)) }
    }

    /// A client of the app's socket, as the helper has one.
    func agent(_ file: String? = nil) throws -> AgentLink {
        AgentLink(connectionFile: file ?? connection.path, version: "test", tools: ServedTools(AgentContract()))
    }
    /// An open book, and an agent that may use it. `dial`: with a spread that has an editor of its own, which needs no internet; its template is no longer the starter's, so the app asks whether to trust it.
    func connected(dial: Bool = false, track: Bool = false) async throws -> (BookDocument, BookWindowController) {
        let folder = try starterBook { project in
            guard dial, var spreads = project["spreads"] as? [[String: Any]] else { return }
            spreads.insert(["id": "dial", "definition": "dial", "params": [String: Any](), "boxes": [String: Any](), "elements": ["dial": ["params": [String: Any]()]]], at: spreads.count - 1)
            if track { spreads.insert(["id": "track", "definition": "track", "params": [String: Any](), "boxes": [String: Any]()], at: spreads.count - 1) }
            project["spreads"] = spreads
        }
        if dial {
            let index = folder.appendingPathComponent("template/index.tsx"), code = try String(contentsOf: index, encoding: .utf8), made = code.replacingOccurrences(of: "    panorama: spread({", with: Self.dial + (track ? Self.track : "") + "    panorama: spread({")
            XCTAssertNotEqual(made, code)
            try made.replacingOccurrences(of: "import { box,", with: track ? "import { box, file," : "import { box,").write(to: index, atomically: true, encoding: .utf8)
        }
        let (document, book) = try await open(folder)
        if dial {
            try await wait(for: "whether to trust the template") { book.bookWindow.attachedSheet?.sheetState(BookTrustState.self) != nil }
            await dismissTrust(of: book)
        }
        try agents.set(true)
        XCTAssertNil(agents.problem)
        link = try agent()
        return (document, book)
    }
    /// It cannot be drawn without the name of its file.
    static let track = """
        track: spread({
          label: 'Track', parameters: { gpx: p.file({ label: 'GPX track', accept: ['.gpx'] }) },
          render: (ctx) => <Paper context={ctx}><span>{ctx.spread.gpx ? file(ctx.spread.gpx)!.name.toUpperCase() : ''}</span></Paper>,
        }),

    """
    /// As in mac/checks/agents.mjs: it saves a turn with each click.
    static let dial = """
        dial: spread({
          label: 'Dial',
          elements: { dial: {
            label: 'Dial', parameters: { turns: p.number({ label: 'Turns', default: 0 }) },
            editor: { label: 'Edit dial', parameters: ['turns'], presentation: 'inline',
              component: ({ values, set }) => <button style={{ width: '100%', height: '100%' }} onClick={() => set({ turns: values.turns + 1 })}>{values.turns}</button> },
          } },
          render: (ctx) => <Paper context={ctx}><ctx.Element id="dial" rect={ctx.geometry.spread('bleed')}><span>{ctx.elements.dial.params.turns}</span></ctx.Element></Paper>,
        }),

    """
    func dismissTrust(of book: BookWindowController) async {
        guard let sheet = book.bookWindow.attachedSheet else { return }
        if sheet.sheetState(BookTrustState.self)?.press(title: BookTrustState.declineButton) != true { book.trustQuestion.dismiss() }
        for _ in 0..<100 where book.bookWindow.attachedSheet === sheet { try? await Task.sleep(for: .milliseconds(20)) }
    }
    /// Settings over the test's own access.
    func settingsWindow() throws -> SettingsWindow {
        let setup = try XCTUnwrap(controller.setup), sync = AppSync(userData, engine: setup.engine, locations: setup.locations, pictures: nil) { [templates] in templates! }
        let made = SettingsWindow(agents, sync, AppUpdates(NativeSettings.ofApp(userData)).state, userData: userData, pictures: nil)
        (self.sync, settings) = (sync, made)
        return made
    }
    /// The app's own.
    func settingsFolder() -> URL? { launchArguments.firstIndex(of: "--settings").map { URL(fileURLWithPath: launchArguments[$0 + 1], isDirectory: true).standardizedFileURL } }

    // MARK: Calling

    func value(_ arguments: [String: Any]) throws -> Value { try Value(parsing: JSONSerialization.data(withJSONObject: arguments)) }
    /// Also what was refused, as an MCP client gets it.
    func call(_ tool: String, _ arguments: [String: Any] = [:]) async throws -> Answer {
        let link = try XCTUnwrap(link), asked = try value(arguments)
        do { return try await Answer(ToolReply(link.call(tool, asked, as: "Check agent"))) } catch let error as LinkError { return try Answer(ToolReply(error)) }
    }
    /// About the open book, and it has to work.
    func ask(_ tool: String, _ more: [String: Any] = [:], line: UInt = #line) async throws -> Answer {
        let answer = try await call(tool, ["project": handle().project].merging(more) { $1 })
        XCTAssertNil(answer.code, "\(answer.error)", line: line)
        return answer
    }
    func assertRefused(_ code: String, _ tool: String, _ arguments: [String: Any] = [:], line: UInt = #line) async {
        do {
            let answer = try await call(tool, arguments)
            XCTAssertEqual(answer.code, code, line: line)
        } catch { XCTFail("\(error)", line: line) }
    }
    func assertAnswers(_ tool: String, line: UInt = #line) async throws {
        let answer = try await call(tool)
        XCTAssertNil(answer.code, "\(answer.error)", line: line)
    }
    /// The open book as `list_books` has it now.
    func now() async throws -> [String: Any] {
        let answer = try await call("list_books")
        return try XCTUnwrap((answer.fields["projects"] as? [[String: Any]])?.first, "\(answer.fields)")
    }
    func handle() async throws -> (project: String, revision: String) {
        let book = try await now()
        return (try XCTUnwrap(book["project"] as? String), try XCTUnwrap(book["revision"] as? String))
    }
    func request(_ operations: [[String: Any]]) async throws -> [String: Any] {
        let (project, revision) = try await handle()
        keys += 1
        return ["project": project, "expectedRevision": revision, "idempotencyKey": "check-\(keys)", "label": "Agent change \(keys)", "operations": operations]
    }
    func apply(_ operations: [[String: Any]], _ more: [String: Any] = [:]) async throws -> Answer { try await call("apply_book_changes", request(operations).merging(more) { $1 }) }
    func heading(_ spread: String, _ text: String, page: String? = nil) -> [String: Any] {
        ["op": "set_parameter", "scope": "spread", "spread": spread, "key": "heading", "value": text].merging(page.map { ["page": $0] } ?? [:]) { $1 }
    }

    // MARK: The window

    func go(_ book: BookWindowController, to spread: String) async throws {
        let ids = try XCTUnwrap(book.workspace.sheets?.ids)
        try await wait(for: "the places of the sheets") { book.canvas.document.sheetFrames.count == ids.count }
        book.goToSheet(try XCTUnwrap(ids.firstIndex(of: spread)))
        try await wait(for: spread + " in the panels and the page", within: 60) {
            // With previews of an earlier test the page is the last to have the sheet: a click before that is for the one before.
            guard book.inspector.sections.parameters.state.spreadId == spread, !book.isDrawing, book.pending == nil, book.active == book.requested,
                  let page = book.browser, page.alphaValue == 1, page.layer?.contents != nil, book.previewTask == nil, book.canvas.document.sheets.allSatisfy(\.isReadable) else { return false }
            return try await evaluate(book, "document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread ?? ''") == spread
        }
    }
    func evaluate(_ book: BookWindowController, _ script: String) async throws -> String { try await book.engine.evaluate(XCTUnwrap(book.browser), script) ?? "" }
    /// A click on the page, at a fraction of its width and height from below. The page's view gets it, and not the app: no window comes to the front.
    func click(_ book: BookWindowController, _ x: Double, _ y: Double) async throws {
        let page = try XCTUnwrap(book.browser), window = book.bookWindow
        func place() -> NSPoint { page.convert(NSPoint(x: x * page.bounds.width, y: y * page.bounds.height), to: nil) }
        try await wait(for: "the page is there to be clicked") { window.contentView?.hitTest(place()) === page }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: place(), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                         eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { page.mouseDown(with: event) } else { page.mouseUp(with: event) }
        }
    }
    /// As the page says that it has an edit which is not sent yet.
    func pagePending(_ isPending: Bool, _ book: BookWindowController) async throws {
        try await wait(for: "the page") { try await evaluate(book, "String(Boolean(window.__imageflowChannel))").contains("true") }
        _ = try await evaluate(book, "(window.__imageflowChannel.event('pending', { active: \(isPending) }), 'true')")
    }
    /// Until the page and the previews are of the book as it is.
    func isShown(_ book: BookWindowController) async throws {
        try await wait(for: "the window shows the book as it is", within: 60) {
            let number = await book.editing.session.current.number
            return !book.previews.hasChangesToDraw && book.editing.pageTook?.number == number
        }
    }
    func draws(_ book: BookWindowController, _ spread: String, _ heading: String, line: UInt = #line) async throws {
        let script = "Promise.resolve(window.__imageflowSheetTest?.book()).then(one => one ? one.project.spreads.find(one => one.id === '\(spread)').params.heading : null)"
        try await wait(for: "“\(heading)” in the page", within: 60, line: line) { (try? await evaluate(book, script))?.contains(heading) == true }
    }

    // MARK: Files

    func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }
    func mode(_ file: URL) throws -> Int { try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) }
    func json(_ file: URL) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]) }
    func data(_ document: BookDocument, _ name: String) throws -> Data { try Data(contentsOf: document.fileURL!.appendingPathComponent(name + ".json")) }
    func template(_ document: BookDocument) -> URL { document.fileURL!.appendingPathComponent("template/index.tsx") }
    func repositoryText(_ path: String) throws -> String { try String(contentsOf: Self.repository.appendingPathComponent(path), encoding: .utf8) }
    func spread(_ document: BookDocument, _ id: String) throws -> [String: Any] { try XCTUnwrap((project(of: document.fileURL!)["spreads"] as? [[String: Any]])?.first { $0["id"] as? String == id }) }
    func headings(_ document: BookDocument) throws -> [String: String] {
        let spreads = try XCTUnwrap(project(of: document.fileURL!)["spreads"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: spreads.compactMap { one in ((one["params"] as? [String: Any])?["heading"] as? String).map { (one["id"] as! String, $0) } })
    }
    func checks(_ answer: [String: Any]) throws -> [String?] {
        let checks = try XCTUnwrap(answer["checks"] as? [String: Any])
        return ["bundle", "declarations", "layout"].map { checks[$0] as? String }
    }
    func diagnostics(_ answer: [String: Any]) throws -> [String] { try XCTUnwrap(answer["diagnostics"] as? [[String: Any]]).compactMap { $0["code"] as? String } }
    func hash(_ answer: [String: Any]) throws -> String { try XCTUnwrap(((answer["templateIdentity"] as? [String: Any])?["current"] as? [String: Any])?["hash"] as? String) }
    func colour(_ picture: NSBitmapImageRep, _ x: Double, _ y: Double) -> [Int] {
        let colour = picture.colorAt(x: Int(x * Double(picture.pixelsWide)), y: Int(y * Double(picture.pixelsHigh)))?.usingColorSpace(.sRGB)
        return [colour?.redComponent, colour?.greenComponent, colour?.blueComponent].map { Int((($0 ?? 0) * 255).rounded()) }
    }

    // MARK: Other processes

    struct Failure: Error { let words: String }
    /// Sends lines to the socket and returns all it answers until it closes the connection.
    nonisolated static func raw(_ path: String, _ lines: [String]) throws -> [String] {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        defer { Darwin.close(socket) }
        var address = sockaddr_un(), on: Int32 = 1, limit = timeval(tv_sec: 10, tv_usec: 0)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        // The app closes the connection while a long line is still being sent.
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard connected == 0 else { throw Failure(words: String(cString: strerror(errno))) }
        for line in lines {
            let bytes = Array((line + "\n").utf8)
            var at = 0
            while at < bytes.count {
                let count = bytes.withUnsafeBytes { Darwin.write(socket, $0.baseAddress! + at, $0.count - at) }
                if count <= 0 { break }
                at += count
            }
        }
        var answer: [UInt8] = [], chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = Darwin.read(socket, &chunk, chunk.count)
            if count == 0 { break }
            // It may be gone with a reset, as not all that was sent was read.
            if count < 0 { if errno == ECONNRESET { break } else { throw Failure(words: "The app kept the connection") } }
            answer += chunk[..<count]
        }
        return String(decoding: answer, as: UTF8.self).split(separator: "\n").map(String.init)
    }
    /// Runs a program that speaks MCP, and returns the results by their IDs once it has answered all of `ids`.
    func talk(_ program: String, _ arguments: [String], _ environment: [String: String], _ messages: [String], until ids: Set<Int>) async throws -> [Int: [String: Any]] {
        let process = Process(), input = Pipe(), output = Pipe()
        (process.executableURL, process.arguments) = (URL(fileURLWithPath: program), arguments)
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": folder.path].merging(environment) { $1 }
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, FileHandle.nullDevice)
        try process.run()
        defer { process.terminate() }
        try input.fileHandleForWriting.write(contentsOf: Data((messages.joined(separator: "\n") + "\n").utf8))
        let late = Task.detached {
            try await Task.sleep(for: .seconds(20))
            process.terminate()
        }
        defer { late.cancel() }
        var results: [Int: [String: Any]] = [:]
        for try await line in output.fileHandleForReading.bytes.lines {
            guard let message = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let id = message["id"] as? Int else { continue }
            results[id] = message["result"] as? [String: Any]
            if ids.isSubset(of: results.keys) { break }
        }
        return results
    }
}

private extension ParameterInspector {
    func fieldText(_ key: String) -> String? { visibleFields.first { $0.target.key.text == key }?.value.text?.text }
}
#endif
