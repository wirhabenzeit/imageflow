import XCTest
import ImageFlowBook
import ImageFlowBookTemplate
@testable import ImageFlowTemplateCompiler

/// An open book whose template changes, with a compiler that answers as told.
final class BookTemplateTests: XCTestCase {
    private struct Rules: BookRules {
        func validate(_ book: BookSnapshot) async throws {}
        func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            BookChange(edits: ["project.json": .write(commands)], label: "Edit")
        }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            BookChange(edits: direction == .undo ? step.undo : step.redo, label: step.label)
        }
    }

    /// The script is the text of `index.tsx`. One that says `hang` is compiled until it is cancelled.
    private final class Compiler: TemplateCompiler, @unchecked Sendable {
        let fingerprint = "test"
        private let lock = NSLock()
        private var _asked: [String] = [], _cancelled: [String] = [], _failures: [any Error] = []
        var asked: [String] { lock.withLock { _asked } }
        var cancelled: [String] { lock.withLock { _cancelled } }
        /// What the next compiles end with.
        func fail(_ errors: any Error...) { lock.withLock { _failures = errors } }

        func compile(_ template: any TemplateFiles) async throws -> TemplateBundle {
            let text = String(decoding: template.contents("index.tsx") ?? Data(), as: UTF8.self)
            let failure = lock.withLock { () -> (any Error)? in
                _asked.append(text)
                return _failures.isEmpty ? nil : _failures.removeFirst()
            }
            if let failure { throw failure }
            if text.contains("hang") {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch {
                    lock.withLock { _cancelled.append(text) }
                    throw error
                }
            }
            if text.contains("fault") { throw TemplateCompileError(message: "At fault: " + text, problems: []) }
            return TemplateBundle(files: ["template.js": Data(text.utf8)], urls: [:], pictureScopes: [:], warnings: [])
        }
    }

    /// Finds the text of `index.tsx`. One that says `hang` is checked until it is cancelled.
    private final class Checker: TemplateTypeChecker, @unchecked Sendable {
        let fingerprint = "types"
        private let lock = NSLock()
        private var _asked: [String] = [], _failures: [any Error] = []
        var asked: [String] { lock.withLock { _asked } }
        func fail(_ errors: any Error...) { lock.withLock { _failures = errors } }
        func check(_ template: any TemplateFiles) async throws -> TemplateTypeReport {
            let text = String(decoding: template.contents("index.tsx") ?? Data(), as: UTF8.self)
            let failure = lock.withLock { () -> (any Error)? in
                _asked.append(text)
                return _failures.isEmpty ? nil : _failures.removeFirst()
            }
            if let failure { throw failure }
            if text.contains("hang") { try await Task.sleep(nanoseconds: 60_000_000_000) }
            return TemplateTypeReport(problems: [.init(code: 1, message: text)])
        }
    }
    private func expectTypes(_ text: String, _ template: BookTemplate, _ line: UInt = #line) async {
        guard case .report(let report) = await template.types() else { return XCTFail("no report", line: line) }
        XCTAssertEqual(report.problems.map(\.message), [text], line: line)
    }

    func testTypesAreCheckedWhenAskedAndOncePerTemplate() async throws {
        let checker = Checker(), (session, _, index) = try await open("one"), template = BookTemplate(session, compiler: compiler, checker: checker, cache: cache)
        _ = await template.current()
        XCTAssertEqual(checker.asked, [])
        await expectTypes("one", template)
        _ = try await session.apply(Data(project.replacingOccurrences(of: "\"T\"", with: "\"New\"").utf8), basedOn: session.current.snapshot.revision)
        async let first: Void = expectTypes("one", template), second: Void = expectTypes("one", template)
        _ = await (first, second)
        XCTAssertEqual(checker.asked, ["one"])
        try Data("two".utf8).write(to: index)
        await session.checkOutside()
        await expectTypes("two", template)
        try Data("one".utf8).write(to: index)
        await session.checkOutside()
        await expectTypes("one", template)
        // Another window, or the next launch.
        await expectTypes("one", BookTemplate(session, compiler: compiler, checker: checker, cache: cache))
        XCTAssertEqual(checker.asked, ["one", "two"])
        let counts = await [template.typesChecked, template.typesReused]
        XCTAssertEqual(counts, [2, 1])
    }

    func testAChangeEndsTheTypeCheckAndAFailureIsNotKept() async throws {
        let checker = Checker(), (session, plain, index) = try await open("hang types"), template = BookTemplate(session, compiler: compiler, checker: checker, cache: cache)
        // As in a window.
        await template.follow()
        let waiting = Task { await self.expectTypes("two", template) }
        try await until("it is being checked") { checker.asked == ["hang types"] }
        try Data("two".utf8).write(to: index)
        await session.checkOutside()
        await waiting.value
        XCTAssertEqual(checker.asked, ["hang types", "two"])

        checker.fail(TemplateTypeCheckFailure.outOfMemory, TemplateTypeCheckFailure.unavailable("Not there."))
        try Data("three".utf8).write(to: index)
        await session.checkOutside()
        guard case .failure(.outOfMemory) = await template.types() else { return XCTFail("no failure") }
        guard case .unavailable(let why) = await template.types() else { return XCTFail("available") }
        XCTAssertTrue(why.contains("Not there."))
        await expectTypes("three", template)
        await template.end()
        guard case .unavailable = await plain.types() else { return XCTFail("a window without a checker") }
    }

    private var work = URL(fileURLWithPath: "/")
    private var sessions: [BookSession] = []
    private let compiler = Compiler()
    private let project = #"{"schemaVersion":7,"title":"T","template":{"id":"t","version":"1"},"spreads":[]}"#

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("book-template-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        for session in sessions { await session.abandon(within: 5) }
        try FileManager.default.removeItem(at: work)
    }

    private var cache: TemplateBundleCache { TemplateBundleCache(folder: work.appendingPathComponent("cache")) }
    private func open(_ template: String, in name: String = "Book") async throws -> (BookSession, BookTemplate, URL) {
        let folder = work.appendingPathComponent(name + ".imageflow"), index = folder.appendingPathComponent("template/index.tsx")
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(project.utf8).write(to: folder.appendingPathComponent("project.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("photos.json"))
        try Data(template.utf8).write(to: index)
        let session = try await BookSession.open(folder, locations: BookLocations(books: work.appendingPathComponent("state of " + name)), rules: Rules())
        sessions.append(session)
        return (session, BookTemplate(session, compiler: compiler, cache: cache), index)
    }
    private func script(_ outcome: BookTemplate.Outcome, _ line: UInt = #line) throws -> String {
        guard case .bundle(let file) = outcome else { XCTFail("\(outcome)", line: line); return "" }
        return String(decoding: try XCTUnwrap(TemplateBundle(encoded: Data(contentsOf: file))?.files["template.js"], line: line), as: UTF8.self)
    }
    private func expect(_ text: String, _ template: BookTemplate, _ line: UInt = #line) async throws {
        let outcome = await template.current()
        XCTAssertEqual(try script(outcome, line), text, line: line)
    }
    private func until(_ what: String, _ line: UInt = #line, _ test: () async -> Bool) async throws {
        for _ in 0..<1000 { if await test() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTFail("not in time: " + what, line: line)
    }

    func testAChangeOfTheTemplateIsCompiledOnceAndAnEditNotAtAll() async throws {
        let (session, template, index) = try await open("one")
        await template.follow()
        try await until("the first is compiled unasked") { self.compiler.asked == ["one"] }
        async let first = template.current(), second = template.current()
        let both = try await [script(first), script(second)]
        XCTAssertEqual(both, ["one", "one"])

        _ = try await session.apply(Data(project.replacingOccurrences(of: "\"T\"", with: "\"New\"").utf8), basedOn: session.current.snapshot.revision)
        try await session.save()
        _ = await template.current()
        XCTAssertEqual(compiler.asked, ["one"])

        // The session sees it by itself.
        try Data("two".utf8).write(to: index)
        try await until("the second is compiled unasked") { self.compiler.asked == ["one", "two"] }
        try await expect("two", template)
        // Back to a template that was compiled before.
        try Data("one".utf8).write(to: index)
        await session.checkOutside()
        try await expect("one", template)
        XCTAssertEqual(compiler.asked, ["one", "two"])
        let counts = await [template.compiled, template.reused]
        XCTAssertEqual(counts, [2, 1])
    }

    func testBooksWithTheSameTemplateShareItsBundle() async throws {
        let (_, one, _) = try await open("same", in: "One"), (_, two, _) = try await open("same", in: "Two")
        let first = try script(await one.current()), second = try script(await two.current())
        XCTAssertEqual([first, second], ["same", "same"])
        XCTAssertEqual(compiler.asked, ["same"])
    }

    func testANewerChangeEndsTheCompileBefore() async throws {
        let (session, template, index) = try await open("hang")
        let waiting = Task { await template.current() }
        try await until("the first is being compiled") { self.compiler.asked == ["hang"] }
        try Data("two".utf8).write(to: index)
        await session.checkOutside()
        let second = try script(await template.current()), first = try script(await waiting.value)
        XCTAssertEqual([first, second], ["two", "two"], "whoever waited for the first gets the second")
        try await until("the first was ended") { self.compiler.cancelled == ["hang"] }
        XCTAssertEqual(compiler.asked, ["hang", "two"])
    }

    func testEndingEndsTheCompile() async throws {
        let (_, template, _) = try await open("hang")
        let waiting = Task { await template.current() }
        try await until("it is being compiled") { self.compiler.asked == ["hang"] }
        await template.end()
        guard case .failure(.stopped) = await waiting.value else { return XCTFail("an answer") }
        try await until("it was ended") { self.compiler.cancelled == ["hang"] }
    }

    func testAFaultStaysUntilTheTemplateChangesAndAFailureUntilTheNextQuestion() async throws {
        let (session, template, index) = try await open("fault")
        for _ in 0..<2 {
            guard case .fault(let error) = await template.current() else { return XCTFail("no fault") }
            XCTAssertEqual(error.message, "At fault: fault")
        }
        XCTAssertEqual(compiler.asked, ["fault"])
        compiler.fail(TemplateCompilerFailure.stopped, TemplateCompilerFailure.unavailable("Not there."))
        try Data("good".utf8).write(to: index)
        await session.checkOutside()
        guard case .failure(.stopped) = await template.current() else { return XCTFail("no failure") }
        guard case .unavailable(let why) = await template.current() else { return XCTFail("available") }
        XCTAssertTrue(why.contains("Not there."))
        try await expect("good", template)
        XCTAssertEqual(compiler.asked, ["fault", "good", "good", "good"])
    }

    func testAnEmptiedCacheIsFilledAgainAndOneThatCannotBeWrittenIsSaid() async throws {
        let (_, template, _) = try await open("one")
        try await expect("one", template)
        try FileManager.default.removeItem(at: cache.folder)
        try await expect("one", template)
        XCTAssertEqual(compiler.asked, ["one", "one"])
        try FileManager.default.removeItem(at: cache.folder)
        try Data().write(to: cache.folder)
        guard case .unavailable = await template.current() else { return XCTFail("a file in the place of the folder") }
    }

    func testATemplateWithLinksIsCompiledEveryTime() async throws {
        let (session, template, index) = try await open("one"), link = index.deletingLastPathComponent().appendingPathComponent("link.ts")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: index)
        await session.checkOutside()
        try await expect("one", template)
        // The same template in another window.
        try await expect("one", BookTemplate(session, compiler: compiler, cache: cache))
        XCTAssertEqual(compiler.asked, ["one", "one"])
    }

    // MARK: Packages

    /// Saves what it is told, and waits while it is told to.
    private final class Packages: TemplatePackages, @unchecked Sendable {
        private let lock = NSLock()
        private var _asked = 0, _build = PackageBuild(), _waits = false
        var asked: Int { lock.withLock { _asked } }
        var build: PackageBuild { get { lock.withLock { _build } } set { lock.withLock { _build = newValue } } }
        var waits: Bool { get { lock.withLock { _waits } } set { lock.withLock { _waits = newValue } } }
        func build(for template: URL) async throws -> PackageBuild {
            lock.withLock { _asked += 1 }
            while waits { try await Task.sleep(nanoseconds: 5_000_000) }
            return build
        }
    }

    func testARebuildOfThePackagesIsOneChangeOfTheTemplate() async throws {
        let packages = Packages(), (session, _, index) = try await open("one"), folder = index.deletingLastPathComponent()
        let template = BookTemplate(session, compiler: compiler, packages: packages, cache: cache)
        await template.follow()
        try await expect("one", template)
        let updates = session.updates
        _ = await updates.next()
        (packages.waits, packages.build) = (true, PackageBuild(vendor: ["manifest.json": Data("1".utf8), "modules/m0.js": Data("1".utf8)], lockfile: Data("lock".utf8), editorConfiguration: Data("{}".utf8)))
        async let first = template.rebuildPackages(), second = template.rebuildPackages()
        try await until("the rebuild is under way") { packages.asked == 1 }
        let isOffered = await template.canRebuildPackages
        XCTAssertFalse(isOffered)
        // The book can be edited meanwhile.
        _ = try await session.apply(Data(project.replacingOccurrences(of: "\"T\"", with: "\"New\"").utf8), basedOn: session.current.snapshot.revision)
        packages.waits = false
        _ = try await (first, second)
        XCTAssertEqual(packages.asked, 1)
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted(),
                       ["index.tsx", "package-lock.json", "tsconfig.json", "vendor", "vendor/manifest.json", "vendor/modules", "vendor/modules/m0.js"])
        // The session has it already when the rebuild is done: one change, compiled once.
        try await expect("one", template)
        XCTAssertEqual(compiler.asked, ["one", "one"])

        // The same version of a package with other code.
        packages.build = PackageBuild(vendor: ["manifest.json": Data("1".utf8), "modules/m0.js": Data("2".utf8)])
        _ = try await template.rebuildPackages()
        try await expect("one", template)
        XCTAssertEqual(compiler.asked.count, 3)
        // Nothing is different: the bundle of before is good.
        _ = try await template.rebuildPackages()
        try await expect("one", template)
        XCTAssertEqual(compiler.asked.count, 3)
        packages.build = PackageBuild()
        _ = try await template.rebuildPackages()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path + "/vendor"))
        try await expect("one", template)
        XCTAssertEqual(compiler.asked.count, 4)

        // The first is the book as it was when `updates` was asked, or later.
        let last = await updates.next(), changes = (last?.steps ?? []).map { $0.paths.filter { $0.hasPrefix("template/") }.count }.filter { $0 > 0 }
        XCTAssertEqual(changes.count, 3, "each rebuild that brought something was one change")
    }

    func testARebuildSaysWhatItDidNotWriteBesideTheBundle() async throws {
        let packages = Packages(), (session, _, index) = try await open("one"), folder = index.deletingLastPathComponent(), files = FileManager.default
        let none = AuthoringSDK(types: work.appendingPathComponent("no types"), skills: work.appendingPathComponent("skills")), shared = work.appendingPathComponent("shared/skills/imageflow-templates/SKILL.md")
        try files.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: work.appendingPathComponent("skills/imageflow-templates"), withIntermediateDirectories: true)
        try Data("Shared".utf8).write(to: shared)
        try files.createSymbolicLink(at: folder.deletingLastPathComponent().appendingPathComponent(".claude"), withDestinationURL: work.appendingPathComponent("shared"))
        let template = BookTemplate(session, compiler: compiler, packages: packages, sdk: none, cache: cache)
        packages.build = PackageBuild(vendor: ["manifest.json": Data("1".utf8)])
        let build = try await template.rebuildPackages()
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("vendor/manifest.json")), Data("1".utf8))
        XCTAssertEqual(build.unwritten.count, 2)
        XCTAssertTrue(build.unwritten.first?.hasPrefix("template/.imageflow-sdk could not be written: ") ?? false)
        XCTAssertEqual(build.unwritten.last, ".claude/skills/imageflow-templates was left as it is, because .claude is a link to another place.")
        XCTAssertEqual(try String(contentsOf: shared, encoding: .utf8), "Shared")
    }

    func testAnAppWithoutPackagesSaysSoAndAClosedBookGetsNone() async throws {
        let (session, plain, index) = try await open("one"), packages = Packages()
        do { _ = try await plain.rebuildPackages(); XCTFail("rebuilt") } catch { XCTAssertEqual(error as? TemplatePackagesFailure, .unavailable("This app cannot install template packages.")) }
        let isOffered = await plain.canRebuildPackages
        XCTAssertFalse(isOffered)
        let template = BookTemplate(session, compiler: compiler, packages: packages, cache: cache)
        (packages.waits, packages.build) = (true, PackageBuild(vendor: ["manifest.json": Data()]))
        let waiting = Task { try await template.rebuildPackages() }
        try await until("the rebuild is under way") { packages.asked == 1 }
        await session.abandon(within: 5)
        packages.waits = false
        do { _ = try await waiting.value; XCTFail("rebuilt") } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: index.deletingLastPathComponent().path), ["index.tsx"])
    }
}
