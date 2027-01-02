#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowPageChannel
import QuickLookUI
import XCTest

/// The channel between the editor page and the app in a book's window (mac/checks/page-channel.mjs), and what the user does with the boxes of the live sheet besides
/// editing them (mac/checks/page-boxes.mjs).
@MainActor
final class PageChannelAndBoxesAppTests: AppTestCase {
    override class var sheets: Set<String>? { ["title", "coast", "arriving", "headlands", "turning"] }

    // MARK: The channel

    /// Everything arrives, whatever its size, and what is too long does not leave.
    func testRequestsGoBothWaysAndSayWhyTheyFail() async throws {
        let (document, book) = try await settled(starterBook()), page = try XCTUnwrap(book.page)
        XCTAssertNotNil(try XCTUnwrap(page.page).range(of: "^[0-9a-f]{32}$", options: .regularExpression))
        let small = try await page.request(PageAsksPing(text: "ping"))
        XCTAssertEqual(small.text, "ping")
        for length in [100_000, 1_000_000] {
            let answer = try await page.request(PageAsksPing(text: "x", length: length)), back = try await page.request(PageAsksPing(text: String(repeating: "x", count: length)))
            XCTAssertEqual([answer.text.count, back.text.count], [length, length])
        }
        await assertFailure(.tooLarge) { _ = try await page.request(PageAsksPing(text: String(repeating: "x", count: 3_000_000))) }
        await assertFailure(.tooLarge) { _ = try await page.request(PageAsksPing(text: "x", length: 3_000_000)) }
        await assertFailure(.timeout) { _ = try await page.request(PageAsksPing(text: "x", waitMs: 1000), timeout: .milliseconds(100)) }

        // One request of the page that the app answers, one of a kind that is only reserved, one with a payload that is none.
        let asked = try await book.evaluate("""
            Promise.all([window.__imageflowChannel.request('ping', { text: 'from the page “ü” 📷' }).then(r => r.text),
              window.__imageflowChannel.request('readBook', {}).catch(e => e.code), window.__imageflowChannel.request('ping', { text: 7 }).catch(e => e.code)])
            """, as: [String].self)
        XCTAssertEqual(asked, ["from the page “ü” 📷", "unknown-kind", "bad-payload"])

        // As many as one side may have in flight; the next one but what a person did fails at once.
        var ended: [String] = []
        for _ in 0..<PageProtocol.maxRequests { page.send(PageAsksPing(text: "x", waitMs: 300)) { if case .success = $0 { ended.append("done") } } }
        page.send(PageAsksPing(text: "x")) { if case .failure(let failure) = $0 { ended.append(failure.code.rawValue) } }
        XCTAssertEqual(ended, ["busy"])
        page.send(PageAsksPing(text: "x"), mustGo: true) { if case .success = $0 { ended.append("person") } }
        try await wait(for: "all answers") { ended.count == PageProtocol.maxRequests + 2 }
        XCTAssertEqual(Set(ended), ["busy", "person", "done"])
        XCTAssertEqual(page.inFlight, 0)

        var held: PageErrorCode?
        page.send(PageAsksPing(text: "hold", waitMs: 30_000), timeout: .seconds(60)) { if case .failure(let failure) = $0 { held = failure.code } }
        try await close(document)
        XCTAssertEqual(held, .closed, "The window goes with a request in flight")
        await assertFailure(.closed) { _ = try await page.request(PageAsksPing(text: "x")) }
    }

    /// Of a state only the last one counts, and what is asked after it finds it there.
    func testEventsAreMergedAndKeepTheirOrder() async throws {
        let book = try await settled(starterBook()).book, page = try XCTUnwrap(book.page)
        try await book.run("""
            const channel = window.__imageflowChannel, receive = channel.receive;
            window.__heard = [];
            channel.receive = (text) => {
              const [head, body] = text.split('\\n'), { type, kind, seq } = JSON.parse(head);
              if (type !== 'taken' && (kind === 'note' || kind === 'ping')) __heard.push({ kind, seq, text: JSON.parse(body)?.text ?? '' });
              return receive.call(channel, text);
            };
            """)
        for number in 0..<50 { page.post(AppEventNote.self, PageNote(text: "note \(number)")) }
        for number in 0..<5 { page.send(PageAsksPing(text: "ping \(number)")) { _ in } }
        try await wait(for: "the last note back") { book.pageNote == "note 49" && page.inFlight == 0 }
        struct Heard: Decodable { let kind: String, seq: Int, text: String }
        let heard = try await book.evaluate("window.__heard", as: [Heard].self)
        XCTAssertEqual(heard.map(\.text), ["note 0", "note 49"] + (0..<5).map { "ping \($0)" })
        XCTAssertEqual(heard.map(\.seq), heard.map(\.seq).sorted())
        page.post(AppEventNote.self, PageNote(text: "there and back"))
        try await wait(for: "another note") { book.pageNote == "there and back" }
    }

    func testTheEditBarFollowsASelectionMadeInThePage() async throws {
        let book = try await settled(starterBook()).book
        for spread in ["title", "headlands"] {
            try await show(spread, in: book)
            try await openHero(book)
            XCTAssertTrue(book.editorBridge.isEditingInPage, "The app is told that the user edits")
            let isDone = try await book.evaluate("window.__imageflowEditBar.action({ name: 'done' }).ok", as: Bool.self)
            XCTAssertTrue(isDone)
            try await wait(for: "no bar") { book.editBarState.kind == .none && !book.editorBridge.isEditingInPage }
        }
    }

    /// Every step of a zoom, and the Done behind them; or the next sheet, for which the editor is finished first.
    func testWhatIsDoneToAStuckPageIsDoneOnceItGoesOn() async throws {
        let book = try await settled(starterBook()).book
        try await show("headlands", in: book)
        var before = try await heroZoom(book)
        func zoom(by factor: Double, _ steps: Int) { for _ in 0..<steps { book.performEditBarAction(.zoomStep(factor: factor, x: 400, y: 300)) } }
        try await openHero(book)
        try await stick(book)
        zoom(by: 1.006, 100)
        book.performEditBarAction(.done)
        try await wait(for: "Done closes the crop") { book.editBarState.kind == .none }
        try await wait(for: "the zoom is saved") { try await self.heroZoom(book) > before }
        let after = try await heroZoom(book)
        XCTAssertEqual(after, before * pow(1.006, 100), accuracy: 0.01)

        for (factor, isStuck) in [(1.006, true), (1 / 1.006, false)] {
            try await show("headlands", in: book)
            before = try await heroZoom(book)
            try await openHero(book)
            if isStuck { try await stick(book) }
            zoom(by: factor, 40)
            try await show("title", in: book)
            let zoomed = try await heroZoom(book)
            XCTAssertEqual(zoomed, before * pow(factor, 40), accuracy: 0.01, "The zooms come before the next sheet")
        }
    }

    /// Every frame that runs template code has the sandbox of ADR 0006: here the sheet. What the code tries then does not come to the app.
    func testTheFramesOfTheTemplateAreSandboxed() async throws {
        let folder = try starterBook()
        try append("""
            {
              const page = globalThis as any;
              if (page.document && page.top !== page) page.addEventListener('message', (event: any) => {
                if (!event.data?.escape) return;
                const link = page.document.createElement('a');
                link.href = URL.createObjectURL(new Blob(['stolen']));
                link.download = 'imageflow-test-frame.txt';
                page.document.body.append(link);
                link.click();
                link.remove();
                const said: Record<string, string> = { origin: page.origin, popup: page.open('https://popup.invalid/') ? 'opened' : 'refused', question: String(page.confirm('?')) };
                try { page.top.location.href = 'https://away.invalid/'; said.top = 'asked'; } catch (error) { said.top = (error as Error).name; }
                // What the libraries that draw maps need, and an origin of its own would take away.
                try { page.localStorage.setItem('tiles', 'kept'); said.storage = page.localStorage.getItem('tiles'); } catch (error) { said.storage = (error as Error).name; }
                event.source.postMessage({ escaped: said }, '*');
              });
            }
            """, toTemplateOf: folder)
        let book = try await settled(folder).book, frames = "[...document.querySelectorAll('iframe')]"
        try await show("headlands", in: book)
        struct Said: Codable, Equatable { var origin = "https://render", popup = "refused", question = "false", top = "SecurityError", storage = "kept" }
        let said = try await book.evaluate("""
            new Promise((done) => {
              addEventListener('message', ({ data }) => { if (data?.escaped) done(data.escaped); });
              for (const frame of \(frames)) frame.contentWindow.postMessage({ escape: true }, '*');
            })
            """, as: Said.self)
        XCTAssertEqual(said, Said())
        let sheet = try await book.evaluate("\(frames).map((frame) => frame.getAttribute('sandbox'))", as: [String?].self)
        XCTAssertEqual(Set(sheet), ["allow-scripts allow-same-origin"])
        let still = try await XCTUnwrap(book.page).request(PageAsksPing(text: "ping"))
        XCTAssertEqual(still.text, "ping", "The page is where it was")
    }

    /// What template code sends from its own frame is refused.
    func testAFrameOfTheTemplateCannotSpeakForThePage() async throws {
        let folder = try starterBook()
        try append("""
            {
              const page = globalThis as any;
              if (page.document && page.top !== page) page.addEventListener('message', (event: any) => {
                if (!event.data?.forge) return;
                const said: Record<string, unknown> = {};
                try { said.parent = typeof page.parent.__imageflowChannel; } catch (error) { said.parent = (error as Error).name; }
                said.binding = typeof page.__imageflowToApp;
                for (const text of event.data.forge) try { page.__imageflowToApp?.(text); } catch (error) { said.error = String(error); }
                event.source.postMessage({ forged: said }, '*');
              });
            }
            """, toTemplateOf: folder)
        let book = try await settled(folder).book, page = try XCTUnwrap(book.page), browser = try XCTUnwrap(book.browser), name = try XCTUnwrap(page.page)
        let (refused, version) = (page.refused, book.editBarState.version)
        // The strongest forgery there is: the page's own name and a number far ahead, neither of which a frame can learn.
        func message(_ header: String, _ body: String) -> String { "{\"page\":\"\(name)\",\"seq\":1000000000,\(header)}\n\(body)" }
        let forged = [message(#""type":"event","kind":"editBar""#, #"{"kind":"crop","version":1000000,"label":"forged"}"#), message(#""type":"request","kind":"ping","id":77"#, #"{"text":"forged"}"#),
                      message(#""type":"hello","nonce":"guessed","version":1"#, "null"), String(repeating: "x", count: 100_000)]
        let forge = String(decoding: try JSONEncoder().encode(forged), as: UTF8.self)
        struct Said: Decodable { let parent, binding: String }
        func ask() async throws -> [Said] {
            var said: [Said] = []
            try await wait(for: "the template answers") {
                said = try await book.evaluate("""
                    new Promise((done) => {
                      const said = [], hear = ({ data }) => { if (data?.forged) said.push(data.forged); };
                      addEventListener('message', hear);
                      for (const frame of document.querySelectorAll('iframe')) frame.contentWindow.postMessage({ forge: \(forge) }, '*');
                      setTimeout(() => { removeEventListener('message', hear); done(said); }, 300);
                    })
                    """, as: [Said].self)
                return !said.isEmpty
            }
            XCTAssertEqual(Set(said.map(\.parent)), ["SecurityError"], "A template frame reads the page's channel")
            return said
        }
        let said = try await ask()
        XCTAssertEqual(Set(said.map(\.binding)), ["undefined"], "A template frame can call the app")

        // That is one barrier. The other is that the app listens to the page's own context alone: with the function in every frame there is, a blank one of the
        // page's own origin included, each text is refused.
        try await book.run("document.body.append(Object.assign(document.createElement('iframe'), { id: 'forger' }))")
        book.engine.exposeChannelToFrames(browser)
        try await wait(for: "a frame of the page gets the function") {
            try await book.evaluate("""
                (() => { const inside = document.getElementById('forger').contentWindow, send = inside.__imageflowToApp && (text => inside.__imageflowToApp(text));
                  if (send) \(forge).forEach(send); return !!send; })()
                """, as: Bool.self)
        }
        let exposed = try await ask(), callers = 1 + (exposed[0].binding == "function" ? 1 : 0)
        try await wait(for: "the app refuses the frames") { page.refused >= refused + callers * forged.count }
        XCTAssertEqual([book.editBarState.kind == .none, page.page == name, page.isConnected], [true, true, true])
        XCTAssertTrue((version..<1_000_000).contains(book.editBarState.version))
        let still = try await page.request(PageAsksPing(text: "ping"))
        XCTAssertEqual(still.text, "ping", "The page itself is still heard")
    }

    /// A request in flight when the page reloads or its renderer ends gets its error, and there is a page again.
    func testAReloadAndACrashFailWhatIsInFlightAndThePageComesBack() async throws {
        let book = try await settled(starterBook()).book, page = try XCTUnwrap(book.page), old = page.page
        var held: PageErrorCode?
        func hold() {
            held = nil
            page.send(PageAsksPing(text: "hold", waitMs: 30_000), timeout: .seconds(60)) { if case .failure(let failure) = $0 { held = failure.code } }
        }
        hold()
        XCTAssertEqual(page.inFlight, 1)
        try await book.run("setTimeout(() => location.reload(), 0)")
        try await wait(for: "the request in flight fails", within: 15) { held != nil }
        XCTAssertEqual(held, .pageGone)
        try await wait(for: "the new page connects") { page.isConnected && page.page != old }
        XCTAssertEqual(book.editBarState.kind, .none)
        let again = try await page.request(PageAsksPing(text: "again"))
        XCTAssertEqual(again.text, "again")

        hold()
        let ended = try renderers()
        XCTAssertFalse(ended.isEmpty)
        for process in ended { kill(process, SIGKILL) }
        try await wait(for: "the request in flight fails", within: 15) { held != nil }
        XCTAssertEqual([held == .pageGone, page.isConnected, page.hasEnded], [true, false, true])
        // The next sheet gets another view with a page of its own.
        try await show("coast", in: book)
        let next = try XCTUnwrap(book.page)
        XCTAssertFalse(next === page)
        let answer = try await next.request(PageAsksPing(text: "anew"))
        XCTAssertEqual(answer.text, "anew")
    }

    // MARK: Boxes

    /// The cover of a book whose file names no layout the template has.
    func testACoverOfAnotherTemplateShowsTheFirstLayoutThereIs() async throws {
        let folder = try starterBook { $0["cover"] = Self.page("a-layout-of-another-template") }, book = try await settled(folder).book
        try await show(".cover", in: book)
        _ = try await places("photo", 1, in: book)
        let named = try await book.evaluate("\(Self.shown).project.cover.definition", as: String.self)
        XCTAssertEqual(named, "a-layout-of-another-template", "Opening the book changes nothing of it")
        XCTAssertNil(book.editing.undoLabel)
    }

    func testAPhotoDraggedOntoAPhotoSetJoinsItUntilItIsFull() async throws {
        // A set that is full with two photos, beside two photos.
        let folder = try starterBook { project in
            var spreads = project["spreads"] as? [[String: Any]] ?? []
            let at = spreads.firstIndex { $0["id"] as? String == "turning" }!
            spreads[at]["pages"] = [
                "left": Self.page("dayByDayPage", ["i0": Self.photo("segla")], ["sets": ["days": ["i0"]]]),
                "right": Self.page("gridPage", ["hero": Self.photo("hiker"), "second": Self.photo("segla")]),
            ]
            project["spreads"] = spreads
        }
        let template = folder.appendingPathComponent("template/index.tsx"), source = try String(contentsOf: template, encoding: .utf8)
        XCTAssertTrue(source.contains("dayPhotos(36)"))
        try source.replacingOccurrences(of: "dayPhotos(36)", with: "dayPhotos(2)").write(to: template, atomically: true, encoding: .utf8)
        let book = try await settled(folder).book, pages = "\(Self.shown).project.spreads.find(({ id }) => id === 'turning').pages"
        func inSet() async throws -> [String] { try await book.evaluate("\(pages).left.sets.days.map((item) => \(pages).left.boxes[item].photo)", as: [String].self) }
        func onRight() async throws -> [String] { try await book.evaluate("['hero', 'second'].map((box) => \(pages).right.boxes[box]?.photo ?? '')", as: [String].self) }

        try await show("turning", in: book)
        // On the left page the set with one photo, on the right the four places of the grid, the upper two with a photo.
        let set = try await places("set", 1, in: book)[0], hero = try await places("photo", 5, in: book).first { $0.id == "hero" }
        try await drag(XCTUnwrap(hero), to: set, in: book)
        try await wait(for: "the photo in the set") { try await inSet() == ["segla", "hiker"] }
        let left = try await onRight()
        XCTAssertEqual(left, ["", "segla"])
        try await wait(for: "the notice") { book.notices.notice?.text.hasSuffix(" moved to Photos") == true }
        XCTAssertEqual(book.notices.notice?.isError, false)

        try await settle(book)
        let full = try await places("set", 1, in: book)[0], second = try await places("photo", 6, in: book).first { $0.id == "second" }
        try await drag(XCTUnwrap(second), to: full, in: book)
        try await wait(for: "a full photo set says so") { book.notices.notice?.text == "Photo set Photos is full: it holds at most 2 photos." }
        let (stillInSet, stillOnRight) = (try await inSet(), try await onRight())
        XCTAssertEqual([stillInSet, stillOnRight], [["segla", "hiker"], ["", "segla"]], "The photo stays where it is")
    }

    func testATextIsShownInQuickLookAndChosenFromTheDisk() async throws {
        let book = try await settled(starterBook()).book
        try await show("arriving", in: book)
        let text = try await places("markdown", 1, in: book)[0]
        // The panel lies over all windows for as long as it is open. With an effect it comes and goes past `alphaValue`, which `QuietChecks` keeps low: everybody would see it.
        let panel = try XCTUnwrap(QLPreviewPanel.shared()), effect = NSSelectorFromString("setDefaultOpenCloseEffect:")
        if panel.responds(to: effect) { unsafeBitCast(panel.method(for: effect), to: (@convention(c) (AnyObject, Selector, Int) -> Void).self)(panel, effect, 0) }
        defer { panel.orderOut(nil) }
        for count in 1...2 { for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { try book.press(type, text.middle, count) } }
        try await wait(for: "Quick Look of the text", within: 10) { book.filesOpened.contains { $0.hasPrefix("quick-look ") && $0.hasSuffix(".md") } }
        XCTAssertTrue(book.assetStrip.isQuickLookOpen)
        panel.orderOut(nil)

        let chosen = folder.appendingPathComponent("chosen.md")
        try Data("Chosen from the disk.\n".utf8).write(to: chosen)
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] { try book.press(type, text.middle) }
        try await wait(for: "the menu of the page", within: 10) { book.pageMenu.menu != nil }
        let item = try XCTUnwrap(book.pageMenu.menu?.items.first { $0.title == "Choose Markdown File…" })
        XCTAssertTrue(item.isEnabled)
        _ = item.target?.perform(item.action, with: item)
        book.pageMenu.close()
        try await wait(for: "the app asks for a file", within: 10) { book.filesAsked?.kind == "text" }
        try book.importFile(chosen.path, for: XCTUnwrap(book.filesAsked))
        try await wait(for: "the text in its box") {
            try await book.evaluate("(({ project, texts }) => texts[project.spreads.find(({ id }) => id === 'arriving').pages.right.boxes.body.text] ?? '')(\(Self.shown))", as: String.self).contains("Chosen from the disk")
        }
    }

    // MARK: Books

    private static let shown = "window.__imageflowSheetTest.shown()"
    private static func photo(_ id: String) -> [String: Any] { ["photo": id, "params": [String: Any]()] }
    private static func page(_ definition: String, _ boxes: [String: Any] = [:], _ more: [String: Any] = [:]) -> [String: Any] {
        (["definition": definition, "params": [String: Any](), "elements": [String: Any](), "boxes": boxes] as [String: Any]).merging(more) { $1 }
    }
}

private extension PageChannelAndBoxesAppTests {
    func append(_ code: String, toTemplateOf folder: URL) throws {
        let template = folder.appendingPathComponent("template/index.tsx")
        try (String(contentsOf: template, encoding: .utf8) + "\n" + code + "\n").write(to: template, atomically: true, encoding: .utf8)
    }
    func settled(_ folder: URL) async throws -> (document: BookDocument, book: BookWindowController) {
        let opened = try await open(folder)
        try await settle(opened.book)
        return opened
    }
    /// The live sheet is the selected one, in a page that is connected, and all previews are drawn.
    func settle(_ book: BookWindowController) async throws {
        try await wait(for: "the live sheet and all previews", within: 120) {
            // A template that was changed is no longer the app's own, and asks for its sites.
            if book.trustQuestion.isAsking { book.trustQuestion.state?.decline() }
            guard book.bookWindow.attachedSheet == nil, book.pending == nil, book.active == book.requested, book.browser?.alphaValue == 1, book.browser?.layer?.contents != nil,
                  book.page?.isConnected == true, book.previewTask == nil, book.canvas.document.sheets.allSatisfy(\.isReadable) else { return false }
            return book.editorContainer?.frame == book.expectedEditorFrame(for: book.requested)
        }
    }
    func show(_ spread: String, in book: BookWindowController) async throws {
        let sheet = try XCTUnwrap(book.workspace.sheets?.ids.firstIndex(of: spread), "No spread " + spread)
        book.choose(sheet)
        try await settle(book)
        XCTAssertEqual(book.requested, sheet)
        try await wait(for: "the frame of " + spread) { try await book.evaluate("document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread ?? ''", as: String.self) == spread }
    }
    func openHero(_ book: BookWindowController) async throws {
        try await book.run("void window.__imageflowSheetTest.select({ type: 'photo', id: 'hero' })")
        try await wait(for: "the bar of the photo") { book.editBarState.kind == .crop }
    }
    /// The page answers nothing for a while, from the next moment on.
    func stick(_ book: BookWindowController) async throws { try await book.run("setTimeout(() => { for (const end = Date.now() + 1500; Date.now() < end;); }, 0)") }
    func heroZoom(_ book: BookWindowController) async throws -> Double {
        try await book.evaluate("window.__imageflowSheetTest.book().then(({ project }) => Math.max(1, ...Object.values(project.spreads.find(({ id }) => id === 'headlands').boxes.hero.crops ?? {}).map(({ zoom }) => zoom)))", as: Double.self)
    }
    func assertFailure(_ code: PageErrorCode, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("It did not fail", line: line) } catch { XCTAssertEqual((error as? PageFailure)?.code, code, line: line) }
    }
    /// Chromium's processes for pages, which are the app's own children.
    func renderers() throws -> [pid_t] {
        let list = Process(), output = Pipe()
        (list.executableURL, list.arguments, list.standardOutput) = (URL(fileURLWithPath: "/bin/ps"), ["-axww", "-o", "pid=,ppid=,command="], output)
        try list.run()
        let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        return lines.compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2)
            return parts.count == 3 && Int32(parts[1]) == getpid() && parts[2].contains("--type=renderer") ? Int32(parts[0]) : nil
        }
    }

    /// The places of a kind on the live sheet, once the page has drawn the book as it is and takes a press on them.
    func places(_ kind: String, _ count: Int, in book: BookWindowController) async throws -> [SheetPlace] {
        var found: [SheetPlace] = []
        try await wait(for: "\(count) of \(kind)") {
            guard book.editorShowsSheet, let spread = book.selectedSpread, try await book.evaluate("!!document.querySelector('.canvas-grid-stage[data-ready]')", as: Bool.self) else { return false }
            found = book.livePlaces[spread]?.places.filter { $0.kind == kind } ?? []
            return found.count == count
        }
        return found
    }
    /// A press on one place, moved to another and let go there once the page has drawn the photo under way, as any hand would.
    func drag(_ from: SheetPlace, to: SheetPlace, in book: BookWindowController) async throws {
        let (start, end) = (from.middle, to.middle)
        try book.press(.leftMouseDown, start)
        try book.press(.leftMouseDragged, ((start.0 + end.0) / 2, (start.1 + end.1) / 2))
        try book.press(.leftMouseDragged, end)
        try await wait(for: "the photo is under way", within: 5) { try await book.evaluate("!!document.querySelector('.photo-move-ghost')", as: Bool.self) }
        try book.press(.leftMouseUp, end)
    }
}

private extension SheetPlace {
    var middle: (Double, Double) { (x + width / 2, y + height / 2) }
}

private extension BookWindowController {
    /// The value of an expression in the editor page.
    func evaluate<Value: Decodable>(_ expression: String, as type: Value.Type) async throws -> Value {
        let answer = try await engine.evaluate(XCTUnwrap(browser), "(async () => JSON.stringify(await (\(expression)) ?? null))()")
        return try JSONDecoder().decode(type, from: Data(XCTUnwrap(answer).utf8))
    }
    func run(_ statements: String) async throws { _ = try await evaluate("(async () => { \(statements)\n return true; })()", as: Bool.self) }

    /// The mouse in the live sheet, at parts of its size, as its view gets it.
    func press(_ type: NSEvent.EventType, _ at: (Double, Double), _ count: Int = 1) throws {
        let view = try XCTUnwrap(browser), place = view.convert(NSPoint(x: at.0 * view.bounds.width, y: at.1 * view.bounds.height), to: nil)
        if type == .leftMouseDown || type == .rightMouseDown { XCTAssertTrue(bookWindow.contentView?.hitTest(place) === view, "The press would miss the live sheet") }
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bookWindow.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: count, pressure: 1))
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        case .rightMouseDown: view.rightMouseDown(with: event)
        case .rightMouseUp: view.rightMouseUp(with: event)
        default: XCTFail("No such press")
        }
    }
}
#endif
