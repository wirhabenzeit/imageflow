#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBookCore
import ImageFlowPageChannel
import ImageFlowUI
import Network
import XCTest

/// The template of an open book: what is drawn again when its files change, and what is said when it is broken (mac/checks/swift-template.mjs), and whether it may reach the sites it declares
/// (mac/checks/template-trust.mjs).
@MainActor
final class TemplateAndTrustAppTests: DrawnBookTestCase {
    private static let parameters = "const documentParameters = {", version = #"\n  version: '[^']*',"#
    private static let loaded = "Loaded the book as it changed on disk."

    /// How often a template was compiled, and how often one that had been compiled was taken.
    private func counts(_ book: BookWindowController) async -> [Int] { [await book.editing.template.compiled, await book.editing.template.reused] }
    /// The colour that most of the preview of a sheet of notes has.
    private func paper(_ book: BookWindowController) throws -> String {
        let index = try XCTUnwrap(ids(book).firstIndex(of: "notebook")), data = try Data(contentsOf: book.previewFile(index))
        let image = try XCTUnwrap(NSBitmapImageRep(data: data)?.cgImage), side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let space = try XCTUnwrap(image.colorSpace)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        let colours = Dictionary(grouping: stride(from: 0, to: pixels.count, by: 4)) { String(format: "#%02x%02x%02x", pixels[$0], pixels[$0 + 1], pixels[$0 + 2]) }
        return try XCTUnwrap(colours.max { $0.value.count < $1.value.count }?.key)
    }
    /// Runs the Book check of the book as it is now.
    private func check(_ book: BookWindowController) async throws -> CheckReport {
        book.jobs.runCheck()
        try await wait(for: "the Book check", within: 120) { book.jobs.report != nil && !book.jobs.checking }
        return try XCTUnwrap(book.jobs.report)
    }
    private func codes(_ report: CheckReport) -> [String] { report.found.compactMap(\.code) }
    /// Changes `template/index.tsx`, whatever it is now.
    private func write(_ code: String, to book: URL) throws { try Data(code.utf8).write(to: book.appendingPathComponent("template/index.tsx")) }
    private func code(of book: URL) throws -> String { try String(contentsOf: book.appendingPathComponent("template/index.tsx"), encoding: .utf8) }
    private func replacing(_ old: String, with new: String, in text: String) throws -> String {
        var text = text
        try replace(old, with: new, in: &text)
        return text
    }

    // MARK: The files of the template

    func testAChangeOfATemplateFileIsCompiledOnceAndDrawn() async throws {
        let folder = try bookWithoutSites(), (_, book) = try await open(folder), styles = folder.appendingPathComponent("template/styles.css")
        try await drawn(book)
        let style = try String(contentsOf: styles, encoding: .utf8), before = try paper(book), first = await counts(book)
        XCTAssertNotEqual(before, "#00ff00")
        XCTAssertEqual(first.reduce(0, +), 1, "One template, which an earlier run may have compiled")

        // An edit of the book compiles nothing.
        let form = book.inspector.sections.parameters
        let settings = book.sidebar.model.settings
        settings.onChangeParameter?(ParameterAddress(sheet: nil, key: "textSize"), .number(12), settings.basis)
        try await wait(for: "the edit") { form.state.book.values["textSize"] == .number(12) }
        try await drawn(book)
        var now = await counts(book)
        XCTAssertEqual(now, first)

        // No other book has this one.
        let paper = try XCTUnwrap(style.range(of: "--paper: #[0-9a-f]{6};", options: .regularExpression))
        try Data((style.replacingCharacters(in: paper, with: "--paper: #00ff00;") + "\n/* \(UUID()) */\n").utf8).write(to: styles)
        try await wait(for: "the sheets on green paper", within: 60) { try self.paper(book) == "#00ff00" }
        try await drawn(book)
        now = await counts(book)
        XCTAssertEqual(now, [first[0] + 1, first[1]])

        // The check uses the same bundle.
        let report = try await check(book)
        XCTAssertEqual(codes(report).filter { $0.hasPrefix("template-") }, [])
        now = await counts(book)
        XCTAssertEqual(now, [first[0] + 1, first[1]])

        // One that was compiled before is not compiled again.
        try Data(style.utf8).write(to: styles)
        try await wait(for: "the paper of before", within: 60) { try self.paper(book) == before }
        now = await counts(book)
        XCTAssertEqual(now, [first[0] + 1, first[1] + 1])
    }

    func testABrokenTemplateIsSaidKeepsTheSheetsAndRecovers() async throws {
        let folder = try bookWithoutSites(), (document, book) = try await open(folder), mended = try code(of: folder)
        try await drawn(book)
        let sheets = ids(book), files = try previewFiles(book)
        try write(mended + "\nexport const broken = ; // \(UUID())\n", to: folder)
        try await wait(for: "the error") { book.statusText.contains("index.tsx") }
        XCTAssertEqual(ids(book), sheets)
        XCTAssertEqual(try previewFiles(book), files, "The sheets of before are still there")
        XCTAssertNil(book.bookWindow.attachedSheet, "Nothing is asked")
        let report = try await check(book)
        XCTAssertEqual(report.state, "error")
        XCTAssertFalse(report.found.isEmpty)
        XCTAssertTrue(report.found.allSatisfy { $0.code == "template-compile-error" && $0.severity == "error" }, "\(report.found)")

        try write(mended, to: folder)
        try await wait(for: "the message is gone", within: 60) { book.statusText == Self.loaded }
        try await drawn(book)
        let after = try await check(book)
        XCTAssertEqual(codes(after).filter { $0.hasPrefix("template-") }, [])

        // A window whose template is broken closes as any other.
        try write(mended + "\nexport const broken = ; // \(UUID())\n", to: folder)
        try await wait(for: "the error again") { book.statusText.contains("index.tsx") }
        try await close(document)
    }

    func testABookWhoseTemplateThrowsOpensWithItsSheetsAndRecovers() async throws {
        let folder = try bookWithoutSites(), mended = try code(of: folder)
        let spreads = try XCTUnwrap(project(of: folder)["spreads"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        try write(try replacing(Self.parameters, with: "throw new Error('no such map');\n" + Self.parameters, in: mended), to: folder)
        // It cannot be edited, which `open` waits for.
        let document: NSDocument? = try await withCheckedThrowingContinuation { answer in
            controller.openDocument(withContentsOf: folder, display: true) { document, _, error in
                if let error { answer.resume(throwing: error) } else { answer.resume(returning: document) }
            }
        }
        let opened = try XCTUnwrap(document as? BookDocument), book = try XCTUnwrap(opened.book)
        try await wait(for: "the sheets", within: 60) { ids(book) == spreads }
        try await wait(for: "why") { book.statusText.contains("no such map") }
        XCTAssertFalse(book.allows(.newSpread))
        try write(mended, to: folder)
        try await wait(for: "the sheets with the cover", within: 60) { ids(book) == [".cover"] + spreads }
        try await ready(opened)
        try await drawn(book)
    }

    func testDeclarationsThatAreNotValidAreSaidAndEditsAreJudgedByThoseBefore() async throws {
        let folder = try bookWithoutSites(), (_, book) = try await open(folder), code = try code(of: folder), form = book.inspector.sections.parameters
        showsSettings(book)
        try await drawn(book)
        let settings = book.sidebar.model.settings
        func set(_ value: String) { settings.onChangeParameter?(ParameterAddress(sheet: nil, key: "probe"), .text(ExactString(value)), settings.basis) }
        func has(_ value: String) -> Bool { form.state.book.values["probe"] == .text(ExactString(value)) }

        // A parameter that the template file adds can be set, and the template is read once for it.
        let before = book.editing.declarations.opened, loads = book.editing.drawings.loads
        let probe = try replacing("controls: ['theme', 'headingFont']", with: "controls: ['theme', 'headingFont', 'probe']", in: replacing(Self.parameters, with: Self.parameters + "\n  probe: p.string({ label: 'Probe', default: '' }),", in: code))
        try write(probe, to: folder)
        try await wait(for: "the new parameter") { settings.visibleFields.contains { $0.target.key == "probe" } }
        try await wait(for: "the book drawn with the template") { book.editing.drawings.loads > loads }
        set("one")
        try await wait(for: "its value") { has("one") }
        try await drawn(book)
        XCTAssertEqual(book.editing.declarations.opened, before + 1)

        let version = try XCTUnwrap(probe.range(of: Self.version, options: .regularExpression))
        try write(probe.replacingCharacters(in: version, with: "\n  version: '',"), to: folder)
        try await wait(for: "the error") { book.statusText.contains("Template → version: ") }
        set("two")
        try await wait(for: "an edit under the template of before") { has("two") }
        var report = try await check(book)
        XCTAssertEqual(report.state, "error")
        XCTAssertEqual(codes(report).filter { $0.hasPrefix("template-") }, ["template-declaration-invalid"])

        try write(try replacing(Self.parameters, with: "throw new Error('no such map');\n" + Self.parameters, in: probe), to: folder)
        try await wait(for: "the other error") { book.statusText.contains("no such map") }
        report = try await check(book)
        XCTAssertEqual(codes(report), ["template-load-failed"])

        try write(probe, to: folder)
        try await wait(for: "the message is gone", within: 60) { book.statusText == Self.loaded }
        try await drawn(book)
        report = try await check(book)
        XCTAssertEqual(codes(report).filter { $0.hasPrefix("template-") }, [])
    }
    private func showsSettings(_ book: BookWindowController) {
        book.sidebar.setMode(.expanded)
        book.inspector.setMode(.expanded)
    }

    func testATypeErrorIsInTheBookCheckAndGoesWhenItIsMended() async throws {
        let folder = try bookWithoutSites(), (_, book) = try await open(folder), code = try code(of: folder)
        try await drawn(book)
        func isOfTypes(_ finding: CheckFinding) -> Bool { finding.code?.hasPrefix("typescript-") == true }
        let clean = try await check(book)
        XCTAssertEqual(clean.found.filter(isOfTypes), [])
        let before = await book.editing.template.typesChecked, compiled = await counts(book).reduce(0, +)
        try write(code + "\nexport const wrong: number = 'x'; // \(UUID())\n", to: folder)
        try await wait(for: "the template is compiled") { await counts(book).reduce(0, +) > compiled }
        try await drawn(book)
        for _ in 0..<2 {
            let report = try await check(book), found = report.found.filter(isOfTypes)
            XCTAssertEqual(report.state, "ready", "The book is drawn all the same")
            XCTAssertEqual(found.map(\.severity), ["error"])
            XCTAssertTrue(found.first?.message.contains("'string' is not assignable to type 'number'") == true, "\(found)")
            XCTAssertTrue(found.first?.fileText?.hasPrefix("template/index.tsx:\(code.components(separatedBy: "\n").count + 1)") == true, found.first?.fileText ?? "no place")
        }
        let after = await book.editing.template.typesChecked
        XCTAssertEqual(after, before + 1, "Checked once for this state of the template")
        try write(code, to: folder)
        try await wait(for: "the template of before") { await counts(book).reduce(0, +) > compiled + 1 }
        try await drawn(book)
        let mended = try await check(book)
        XCTAssertEqual(mended.found.filter(isOfTypes), [])
    }

    /// The Inspector shows the editors of a template, and has no place for a picker of its own (ADR 0016).
    func testATemplateThatRequiresAPickerOfItsOwnIsRefusedAndOneWithPanelEditorsIsNot() async throws {
        let folder = try starterBook()
        try edit("template/index.tsx", of: folder) { try replace(Self.sites, with: "requires: ['panel-editors'],", in: &$0) }
        let (_, book) = try await open(folder)
        try await drawn(book)
        let report = try await check(book)
        XCTAssertEqual(codes(report).filter { $0.hasPrefix("template-") }, [])

        let sheets = ids(book), compiled = await counts(book).reduce(0, +)
        try edit("template/index.tsx", of: folder) { try replace("requires: ['panel-editors'],", with: "requires: ['picker-components'],", in: &$0) }
        // The refusal is that of a page which draws it: the Book check has it, and the window keeps the pictures of before.
        try await wait(for: "the template is compiled") { await counts(book).reduce(0, +) > compiled }
        let refused = try await check(book)
        XCTAssertEqual(refused.state, "error")
        XCTAssertEqual(codes(refused).filter { $0.hasPrefix("template-") }, ["template-declaration-invalid"])
        XCTAssertTrue(refused.found.contains { $0.message.contains("This template requires controls this app does not draw: picker-components.") }, "\(refused.found)")
        XCTAssertTrue(book.canvas.document.sheets.allSatisfy(\.isReadable))
        XCTAssertEqual(ids(book), sheets)
        try edit("template/index.tsx", of: folder) { try replace("requires: ['picker-components'],", with: "", in: &$0) }
        try await wait(for: "the mended template") { await counts(book).reduce(0, +) > compiled + 1 }
        try await drawn(book)
        let mended = try await check(book)
        XCTAssertEqual(codes(mended).filter { $0.hasPrefix("template-") }, [])
    }

    // MARK: Trust

    /// A copy of the starter whose template declares `site`, and asks it and `other` for something wherever a sheet is drawn.
    private func book(_ name: String, asking site: String, and other: String) throws -> URL {
        let book = try starterBook(name)
        try edit("template/index.tsx", of: book) {
            try replace(Self.sites, with: "network: ['\(site)'],", in: &$0)
            $0 += """

            {
              const page = globalThis as any;
              if (page.document && page.location.pathname.startsWith('/render/')) setTimeout(() => {
                for (const site of ['\(site)', '\(other)']) page.fetch(site + '/').catch(() => {});
              }, 0);
            }

            """
        }
        return book
    }
    /// The question about this book, which names these sites.
    private func question(_ book: BookWindowController, _ sites: [String], file: StaticString = #filePath, line: UInt = #line) async throws -> BookTrustState {
        try await wait(for: "the question", within: 60, file: file, line: line) { book.trustQuestion.isAsking && book.bookWindow.attachedSheet != nil && book.trustQuestion.state?.origins == sites }
        return try XCTUnwrap(book.trustQuestion.state)
    }
    private func answer(_ book: BookWindowController, _ title: String) async throws {
        XCTAssertEqual(book.trustQuestion.state?.press(title: title), true)
        try await wait(for: "the sheet goes") { !book.trustQuestion.isAsking && book.bookWindow.attachedSheet == nil }
    }
    /// What this Mac keeps about the trust in the book.
    private func record(_ document: BookDocument) async throws -> [String: [String: String]] {
        let folder = await document.session.stateFolder
        guard let data = try? Data(contentsOf: XCTUnwrap(folder).appendingPathComponent("approvals.json")) else { return [:] }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: String]])
    }

    func testAnUntrustedBookReachesNoSiteUntilTheUserTrustsIt() async throws {
        let server = try await GreetedServer.start()
        defer { server.stop() }
        let site = server.origin("site"), other = server.origin("other"), folder = try book("Asked", asking: site, and: other)
        var (document, book) = try await open(folder)
        let asked = try await question(book, [site])
        XCTAssertEqual(asked.texts.first, "Trust this book’s template?")
        XCTAssertEqual(asked.buttonTitles, ["Trust This Book", "Not Now"])
        XCTAssertEqual(asked.texts.last, "Its template contains code that loads maps or data from:\n\(site)\n\nTrust only books you made or got from someone you trust. A trusted book does not ask again, even when its template changes.")
        // It is drawn under the question, by a template that has asked for both sites on every sheet.
        try await drawn(book)
        XCTAssertEqual(book.editing.sites.allowed, [])
        XCTAssertEqual(book.editing.sites.reachable.among([site, other]), [])
        XCTAssertEqual(server.greeted, [], "Nothing reached a site")
        let nothing = try await record(document)
        XCTAssertEqual(nothing, [:])

        // Trusted. Nothing else changes, so the sheets are drawn again for the answer alone.
        let files = try previewFiles(book)
        try await answer(book, BookTrustState.trustButton)
        try await wait(for: "the site is allowed") { book.editing.sites.allowed == [site] }
        XCTAssertEqual(book.editing.sites.reachable.among([site, other]), [site])
        try await wait(for: "the record") { try await record(document)["trust:book"] != nil }
        let kept = try await record(document)
        XCTAssertEqual(kept["trust:book"], ["path": "trusted"])
        XCTAssertEqual(kept["network:" + site]?["path"], site)
        XCTAssertNotNil(kept["network:" + site]?["hash"]?.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
        try await wait(for: "the site is reached", within: 60) { server.greeted.contains("site.localhost") }
        try await wait(for: "all sheets drawn with the site", within: 120) { try isDrawn(book) && previewFiles(book).allSatisfy { files[$0.key] != $0.value } }
        XCTAssertEqual(server.greeted, ["site.localhost"], "Only the declared site")

        // Opened again it asks nothing, and is allowed the same.
        try await close(document)
        (document, book) = try await open(folder)
        try await wait(for: "the site is allowed again") { book.editing.sites.allowed == [site] }
        try await drawn(book)
        XCTAssertFalse(book.trustQuestion.isAsking)

        // While nobody can read what it declares it reaches nothing.
        let code = try code(of: folder), version = try XCTUnwrap(code.range(of: Self.version, options: .regularExpression))
        try write(code.replacingCharacters(in: version, with: "\n  version: '',"), to: folder)
        try await wait(for: "no sites") { book.editing.sites.allowed.isEmpty }
        XCTAssertEqual(book.editing.sites.reachable.among([site, other]), [])
        try write(code, to: folder)
        try await wait(for: "the site again") { book.editing.sites.allowed == [site] }
        XCTAssertFalse(server.greeted.contains("other.localhost"))

        // A site that the trusted template declares newly is named, not asked about, and kept.
        try write(try replacing("network: ['\(site)'],", with: "network: ['\(site)', '\(other)'],", in: code), to: folder)
        try await wait(for: "the word about the new site") { book.statusText.contains("now also loads maps or data from " + other) }
        try await wait(for: "the new site is reached", within: 60) { server.greeted.contains("other.localhost") }
        XCTAssertFalse(book.trustQuestion.isAsking)
        try await wait(for: "both are kept") { try await record(document)["network:" + other] != nil }
    }

    func testNotNowIsNotKeptAndTheUserIsAskedAgain() async throws {
        let site = "https://site.localhost:9", folder = try book("Declined", asking: site, and: site)
        var (document, book) = try await open(folder)
        _ = try await question(book, [site])
        try await answer(book, BookTrustState.declineButton)
        try await drawn(book)
        XCTAssertFalse(book.trustQuestion.isAsking, "Not twice about the same template")
        XCTAssertEqual(book.editing.sites.allowed, [])
        var kept = try await record(document)
        XCTAssertEqual(kept, [:], "Not Now is not kept")

        // About another template, and when it is opened again.
        try edit("template/index.tsx", of: folder) { $0 += "\n// Changed.\n" }
        _ = try await question(book, [site])
        try await answer(book, BookTrustState.declineButton)
        try await close(document)
        (document, book) = try await open(folder)
        _ = try await question(book, [site])
        try await answer(book, BookTrustState.declineButton)
        kept = try await record(document)
        XCTAssertEqual(kept, [:])
    }

    func testATemplateOfImageFlowsOwnAsksNothingUntilItIsChanged() async throws {
        let folder = try starterBook("Own"), (document, book) = try await open(folder)
        try await wait(for: "the sites of its maps") { book.editing.sites.allowed.count == 2 }
        let maps = book.editing.sites.allowed
        try await drawn(book)
        XCTAssertFalse(book.trustQuestion.isAsking)

        try edit("template/index.tsx", of: folder) { $0 += "\n// Changed.\n" }
        try await wait(for: "the question", within: 60) { book.trustQuestion.isAsking && book.bookWindow.attachedSheet != nil }
        XCTAssertEqual(book.trustQuestion.state.map { Set($0.origins) }, Set(maps))
        XCTAssertEqual(book.editing.sites.allowed, [])
        XCTAssertEqual(book.editing.sites.reachable.among(maps), [])
        let kept = try await record(document)
        XCTAssertEqual(kept, [:], "Nobody trusted it")
        try await answer(book, BookTrustState.declineButton)
    }

    func testStopTrustingTakesTheSitesAwayAtOnceAndEndsAnExport() async throws {
        let server = try await GreetedServer.start()
        defer { server.stop() }
        let site = server.origin("site"), folder = try book("Trusted", asking: site, and: server.origin("other"))
        // Chromium goes on for a while with a PDF that was cancelled, and draws no previews meanwhile.
        try shorten(folder)
        let (document, book) = try await open(folder)
        _ = try await question(book, [site])
        try await answer(book, BookTrustState.trustButton)
        try await wait(for: "the record") { try await record(document)["trust:book"] != nil }
        try await drawn(book)
        try await wait(for: "the site is reached", within: 60) { server.greeted.contains("site.localhost") }

        // The question is an alert of AppKit's own on the window, as the command shows it.
        let bar = menus(book.bookWindow), title = "Stop Trusting This Book’s Template…"
        try bar.choose("Book", "Template", title)
        func button(_ title: String, in view: NSView?) -> NSButton? {
            guard let view else { return nil }
            return (view as? NSButton).flatMap { $0.title == title ? $0 : nil } ?? view.subviews.lazy.compactMap { button(title, in: $0) }.first
        }
        func stop() -> NSButton? { button("Stop Trusting", in: book.bookWindow.attachedSheet?.contentView) }
        try await wait(for: "the question whether to stop") { stop() != nil }
        XCTAssertEqual(book.editing.sites.allowed, [site], "Nothing is taken back before the answer")

        // A PDF is on its way meanwhile.
        let jobs = book.jobs, pdf = self.folder.appendingPathComponent("Trusted.pdf"), before = server.connections
        jobs.export(to: pdf)
        try await wait(for: "the export draws with its site", within: 60) { server.connections > before || !jobs.exporting }
        XCTAssertTrue(jobs.exporting, jobs.lastOutcome)
        let trusted = try previewFiles(book)
        stop()?.performClick(nil)
        try await wait(for: "no sites") { book.editing.sites.allowed.isEmpty }
        XCTAssertEqual(book.editing.sites.reachable.among([site]), [], "The gate closes with the answer")
        try await wait(for: "the export ends") { !jobs.exporting }
        XCTAssertEqual(jobs.lastOutcome, "cancelled")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pdf.path), "No PDF is saved")
        try await wait(for: "nothing is kept") { try await record(document).isEmpty }
        try await wait(for: "the sheet goes") { book.bookWindow.attachedSheet == nil }

        // The sheets are drawn again without the site. What was sent before may still have arrived until then.
        func isDrawnAgain(since files: [String: Int]) throws -> Bool { try isLive(book) && isDrawn(book) && previewFiles(book).allSatisfy { files[$0.key] != $0.value } }
        try await wait(for: "all sheets drawn without the site", within: 60) { try isDrawnAgain(since: trusted) }
        XCTAssertFalse(book.trustQuestion.isAsking, "The user is not asked about what they just answered")
        let last = server.connections, files = try previewFiles(book)

        // Nor does another template reach it, about which the user is asked.
        try edit("template/styles.css", of: folder) { $0 += "\n.field-book .paper { background: #00ff00; }\n" }
        _ = try await question(book, [site])
        try await wait(for: "all sheets drawn again", within: 60) { try isDrawnAgain(since: files) }
        XCTAssertEqual(server.connections, last, "Nothing is asked of the site any more")
        try await answer(book, BookTrustState.declineButton)
    }
}

private extension CheckReport {
    var found: [CheckFinding] { issues ?? [] }
}

/// Listens on 127.0.0.1 for browsers that want to speak TLS, and notes for which host: a site of a template has to be `https:`, and Chromium says its name in the first message, before any certificate is
/// asked for. It answers nothing, so no page gets anything from it.
private final class GreetedServer: @unchecked Sendable {
    private let listener: NWListener, queue = DispatchQueue(label: "GreetedServer"), lock = NSLock()
    private var names: Set<String> = [], count = 0

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    static func start() async throws -> GreetedServer {
        let server = try GreetedServer()
        server.listener.newConnectionHandler = { server.greet($0) }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            server.listener.stateUpdateHandler = { state in
                switch state {
                case .ready: server.listener.stateUpdateHandler = nil; done.resume()
                case .failed(let error): server.listener.stateUpdateHandler = nil; done.resume(throwing: error)
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }
    func stop() { listener.cancel() }

    /// `https://site.localhost:1234`. Chromium takes every name below `localhost` for this Mac, without asking anybody.
    func origin(_ name: String) -> String { "https://\(name).localhost:\(listener.port!.rawValue)" }
    /// The hosts that somebody wanted to talk to, and how often.
    var greeted: Set<String> { lock.withLock { names } }
    var connections: Int { lock.withLock { count } }

    private func greet(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }
    /// The first record: 22, two bytes of version, two of length, and the message.
    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            let all = before + (data ?? Data()), isWhole = all.count >= 5 && all.count >= 5 + Int(all[3]) << 8 + Int(all[4])
            guard isWhole || isComplete || error != nil else { return read(connection, all) }
            defer { connection.cancel() }
            guard !all.isEmpty else { return }
            let name = ["site.localhost", "other.localhost"].first { all.range(of: Data($0.utf8)) != nil }
            lock.withLock {
                count += 1
                names.insert(name ?? "somebody")
            }
        }
    }
}
#endif
