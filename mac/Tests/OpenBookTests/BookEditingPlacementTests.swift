import CoreGraphics
import Foundation
@testable import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowBookRules
import ImageFlowBookTemplate
import ImageFlowEditing
import ImageFlowOpenBook
import ImageFlowPageChannel
@testable import ImageFlowTemplateCompiler
import XCTest

/// Photos and texts are placed, and that is undone and repeated, by a host without a window, a compiler or a browser, as an iPad would be: it has the template as it was compiled elsewhere.
@MainActor
final class BookEditingPlacementTests: XCTestCase {
    private var work = URL(fileURLWithPath: "/"), sessions: [BookSession] = [], hosts: [BookEditing] = []
    private var folder: URL { work.appendingPathComponent("Book.imageflow", isDirectory: true) }
    private var builtIn: URL { work.appendingPathComponent("built in", isDirectory: true) }

    /// The book `lists` of the edit goldens: `empty`, `full`, `pages` and `half` (each two pages), `old` and `dropped`, with the layouts `wide` and `page`, which have the photo box `hero`,
    /// the text box `body` and the photo set `strip`.
    override func setUp() async throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-placement-" + UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
        let golden = try Self.golden(), template = folder.appendingPathComponent("template", isDirectory: true)
        for place in [template, builtIn, folder.appendingPathComponent("texts", isDirectory: true)] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        try Data(XCTUnwrap(golden.string("savedProject") ?? golden.string("project")).utf8).write(to: folder.appendingPathComponent("project.json"))
        try Data(XCTUnwrap(golden.string("savedPhotos") ?? golden.string("photos")).utf8).write(to: folder.appendingPathComponent("photos.json"))
        try Data("export default {};\n".utf8).write(to: template.appendingPathComponent("index.tsx"))
        for text in ["arrival", "notebook", "return"] { try Data("A text.\n".utf8).write(to: folder.appendingPathComponent("texts/" + text + ".md")) }
        let hash = try XCTUnwrap(TemplateSnapshot(folder: template).templateHash), bundle = TemplateBundle(files: ["template.js": Data("compiled elsewhere".utf8)], urls: [:], pictureScopes: [:], warnings: [])
        try bundle.encoded(templateHash: hash, compiler: "a Mac’s").write(to: builtIn.appendingPathComponent(hash + ".templatebundle"))
    }
    override func tearDown() async throws {
        for host in hosts { host.end() }
        for session in sessions { await session.abandon(within: 5) }
        (hosts, sessions) = ([], [])
        try FileManager.default.removeItem(at: work)
    }

    private static func golden() throws -> JObject {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BookCoreTests/Fixtures/edits/lists/book.json")
        return try XCTUnwrap(JSONParser.parse(Data(contentsOf: file)).object)
    }
    private func open() async throws -> BookEditing {
        let template = try XCTUnwrap(Self.golden().object("template"))
        let declared = try DefaultFormatDeclarations(Template(json: JSONText.compact(.record(Record(template)))), defaultFormatID: XCTUnwrap(template.string("formatId")))
        let rules = SwiftBookRules(template: declared), pages = NoPages()
        var saving = BookSaving.onRequest
        saving.watches = false
        let session = try await BookSession.open(folder, locations: BookLocations(books: work.appendingPathComponent("state", isDirectory: true)), rules: rules, saving: saving)
        sessions.append(session)
        let compiled = BookTemplate(session, compiler: nil, cache: TemplateBundleCache(folder: work.appendingPathComponent("cache", isDirectory: true)), builtIn: builtIn)
        let editing = BookEditing(session, BookParts(rules: rules, declarations: TemplatePages(pages), pages: pages), template: compiled,
                                  syntheticPhotos: work.appendingPathComponent("synthetic", isDirectory: true), isCopy: false, pictures: nil, facts: nil)
        hosts.append(editing)
        return editing
    }

    // MARK: What the book has

    private func book(_ editing: BookEditing) async throws -> LiveBook { try await editing.queue.book().book }
    private func source(_ box: String, on spread: String, _ editing: BookEditing, _ page: PageSide? = nil) async throws -> String? {
        try await book(editing).content(of: ExactString(box), on: ExactString(spread), page: page).source?.text
    }
    private func order(_ editing: BookEditing) async throws -> [String] { try await book(editing).spreads.map(\.id.text) }
    private func project(_ editing: BookEditing) async -> Data { await editing.session.current.snapshot.project }
    private func history(_ editing: BookEditing) async -> BookHistoryState { await editing.session.current.history }
    private func photo(_ id: String) -> DroppedSource { DroppedSource(ExactString(id), isPhoto: true) }
    private func hero(_ spread: String, _ page: PageSide? = nil) -> PlacementDestination { PlacementDestination(spread: spread, box: .init("hero", .photo, page: page)) }
    private func plan(_ sources: [DroppedSource], _ place: PlacementDestination, _ editing: BookEditing) async throws -> PlannedPlacement {
        let planned = try await editing.planPlacement(of: sources, at: place)
        return try XCTUnwrap(planned)
    }
    /// Undo and Redo as a menu has them.
    private func step(_ editing: BookEditing, _ go: (BookEditing) -> Void) async {
        go(editing)
        await editing.whenDone()
    }
    /// An edit by somebody else through the queue, as an agent's.
    private func edit(_ operation: EditOperation, _ editing: BookEditing) async throws {
        let outcome = await editing.queue.request(EditRequest(basedOn: BookRevision(id: ""), edit: .operations([operation]), ifStale: .apply))
        guard case .applied = outcome else { return XCTFail("\(outcome)") }
    }
    /// Another program, or sync, gives the book other spreads: the session takes them in without the queue.
    private func changeOutside(_ editing: BookEditing, _ change: (inout [[String: Any]]) -> Void) async throws {
        let file = folder.appendingPathComponent("project.json"), before = await editing.session.current.snapshot.revision
        var project = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]), spreads = try XCTUnwrap(project["spreads"] as? [[String: Any]])
        change(&spreads)
        project["spreads"] = spreads
        try JSONSerialization.data(withJSONObject: project).write(to: file, options: .atomic)
        await editing.session.checkOutside()
        let after = await editing.session.current.snapshot.revision
        XCTAssertNotEqual(before, after, "the change from outside was taken in")
    }
    private func expectRefused(_ planned: PlannedPlacement, _ editing: BookEditing, _ what: String, _ line: UInt = #line) async {
        let before = await project(editing), count = editing.refusals.count, steps = await history(editing)
        let isPlaced = await editing.commit(planned)
        XCTAssertFalse(isPlaced, what, line: line)
        XCTAssertEqual(editing.refusals.count, count + 1, what, line: line)
        XCTAssertFalse(editing.refusals.words.isEmpty, what, line: line)
        let after = await project(editing), now = await history(editing)
        XCTAssertEqual(before, after, "\(what): nothing lands on another spread", line: line)
        XCTAssertEqual(now, steps, "\(what): no step of Undo", line: line)
    }

    // MARK: Placing

    func testAPhotoIsPlacedUndoneRepeatedSavedAndReadAgain() async throws {
        let editing = try await open()
        guard case .bundle = await editing.template.current() else { return XCTFail("the template that was compiled elsewhere") }
        let compiled = await editing.template.compiled
        XCTAssertEqual(compiled, 0)

        let planned = try await editing.planPlacement(of: [photo("light")], at: hero("full")) { "Photo " + $0.id.text }, plan = try XCTUnwrap(planned), revision = await editing.session.current.snapshot.revision
        XCTAssertEqual(plan.revision, revision)
        XCTAssertTrue(plan.label.hasPrefix("Photo light placed in "), plan.label)
        var there = try await source("hero", on: "full", editing)
        XCTAssertEqual(there, "segla", "planning changes nothing")

        let isPlaced = await editing.commit(plan)
        XCTAssertTrue(isPlaced, editing.refusals.words)
        there = try await source("hero", on: "full", editing)
        XCTAssertEqual(there, "light")
        var steps = await history(editing)
        XCTAssertEqual(steps, BookHistoryState(undo: plan.label, redo: nil))

        await step(editing) { $0.undo() }
        there = try await source("hero", on: "full", editing)
        steps = await history(editing)
        XCTAssertEqual(there, "segla")
        XCTAssertEqual(steps, BookHistoryState(undo: nil, redo: plan.label), "it was one step")

        await step(editing) { $0.redo() }
        there = try await source("hero", on: "full", editing)
        steps = await history(editing)
        XCTAssertEqual(there, "light")
        XCTAssertEqual(steps, BookHistoryState(undo: plan.label, redo: nil))

        _ = try await editing.session.save(within: 10)
        editing.end()
        guard case .closed = await editing.session.close(within: 10) else { return XCTFail("not closed") }
        let again = try await open()
        there = try await source("hero", on: "full", again)
        XCTAssertEqual(there, "light", "read from the disk")
        let others = try await source("hero", on: "empty", again)
        XCTAssertNil(others)
    }

    /// A menu of a host without a document asks the book itself.
    func testTheBookSaysWhatUndoAndRedoOffer() async throws {
        let editing = try await open(), planned = try await plan([photo("light")], hero("empty"), editing)
        XCTAssertFalse(editing.canUndo)
        let isPlaced = await editing.commit(planned)
        XCTAssertTrue(isPlaced)
        try await until("Undo is offered") { editing.canUndo && editing.undoLabel == planned.label && !editing.canRedo }
        await step(editing) { $0.undo() }
        try await until("Redo is offered") { !editing.canUndo && editing.canRedo && editing.redoLabel == planned.label }
    }
    private func until(_ what: String, _ line: UInt = #line, _ isSo: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !isSo() {
            guard .now < end else { return XCTFail(what, line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Place on Current Spread, and a drop beside the boxes: each into a box of its kind, what is left over into the set.
    func testSeveralAssetsArePlacedInOneStep() async throws {
        let editing = try await open(), before = await project(editing)
        let planned = try await plan([photo("segla"), photo("shore"), DroppedSource("arrival", isPhoto: false)], PlacementDestination(spread: "empty"), editing)
        XCTAssertEqual(planned.label, "Placed 3 of 3 assets")
        let isPlaced = await editing.commit(planned)
        XCTAssertTrue(isPlaced, editing.refusals.words)
        let hero = try await source("hero", on: "empty", editing), body = try await source("body", on: "empty", editing)
        let sheet = try await book(editing).sheet("empty"), set = try XCTUnwrap(sheet?.state(nil)?["sets"]?.record?["strip"]?.list)
        XCTAssertEqual([hero, body], ["segla", "arrival"])
        XCTAssertEqual(set.count, 1)
        await step(editing) { $0.undo() }
        let after = await project(editing), steps = await history(editing)
        XCTAssertEqual(before, after)
        XCTAssertNil(steps.undo)
    }

    func testAPageOfASpreadIsMeant() async throws {
        let editing = try await open()
        for place in [PlacementDestination(spread: "pages", half: .right), hero("pages", .right)] {
            let planned = try await plan([photo("light")], place, editing), isPlaced = await editing.commit(planned)
            XCTAssertTrue(isPlaced, editing.refusals.words)
            let right = try await source("hero", on: "pages", editing, .right), left = try await source("hero", on: "pages", editing, .left)
            XCTAssertEqual([left, right], ["segla", "light"])
            await step(editing) { $0.undo() }
        }
    }

    func testWhatABoxHasIsMovedInOneStep() async throws {
        let editing = try await open()
        func move() async throws -> PlannedPlacement? { try await editing.planMove(of: photo("segla"), from: "hero", on: "full", page: nil, to: hero("empty")) { $0.id.text } }
        let planned = try await move(), plan = try XCTUnwrap(planned), isMoved = await editing.commit(plan)
        XCTAssertTrue(isMoved, editing.refusals.words)
        XCTAssertTrue(plan.label.hasPrefix("segla moved to "), plan.label)
        let from = try await source("hero", on: "full", editing), to = try await source("hero", on: "empty", editing), steps = await history(editing)
        XCTAssertNil(from)
        XCTAssertEqual(to, "segla")
        XCTAssertEqual(steps.undo, plan.label)
        do { _ = try await move(); XCTFail("it is elsewhere") } catch { XCTAssertEqual(error as? PlacementProblem, .sourcesGone) }
    }

    func testWhatHasNoPlaceIsNotPlanned() async throws {
        let editing = try await open()
        func problem(_ sources: [DroppedSource], _ place: PlacementDestination) async -> PlacementProblem? {
            do { _ = try await editing.planPlacement(of: sources, at: place); return nil } catch { return error as? PlacementProblem }
        }
        let gone = await problem([photo("nobody")], hero("empty")), nowhere = await problem([photo("light")], hero("nowhere")), wrong = await problem([DroppedSource("arrival", isPhoto: false)], hero("empty"))
        XCTAssertEqual([gone, nowhere, wrong], [.sourcesGone, .noPlace, .noPlace])
        let full = await problem([DroppedSource("return", isPhoto: false)], PlacementDestination(spread: "full"))
        XCTAssertEqual(full, .noRoom("There are no empty matching boxes in the spread"))
        // What the page keeps open is entered first, or nothing is placed.
        editing.settlePage = { "The text is too long." }
        let kept = try await editing.planPlacement(of: [photo("light")], at: hero("empty"))
        XCTAssertNil(kept)
    }

    // MARK: The book changes between the plan and the edit

    func testASpreadThatWasRemovedGetsNothingAndNoOtherDoes() async throws {
        for isOutside in [false, true] {
            let editing = try await open(), before = try await order(editing), at = try XCTUnwrap(before.firstIndex(of: "empty"))
            let one = try await plan([photo("light")], hero("empty"), editing), several = try await plan([photo("light"), photo("shore")], PlacementDestination(spread: "empty"), editing)
            if isOutside { try await changeOutside(editing) { $0.removeAll { $0["id"] as? String == "empty" } } } else { try await edit(.removeSpread("empty"), editing) }
            let after = try await order(editing)
            XCTAssertEqual(after, before.filter { $0 != "empty" })
            XCTAssertEqual(after[at], "full", "another spread is where it was")
            for planned in [one, several] {
                await expectRefused(planned, editing, isOutside ? "removed outside" : "removed here")
                XCTAssertEqual(editing.refusals.words, PlacementProblem.noPlace.localizedDescription)
            }
            await editing.session.abandon(within: 5)
            editing.end()
        }
    }

    func testASpreadThatWasMovedIsStillTheOneThatIsMeant() async throws {
        let editing = try await open(), before = try await order(editing), planned = try await plan([photo("light")], hero("full"), editing)
        try await edit(.moveSpread("full", after: "old"), editing)
        let isPlaced = await editing.commit(planned), after = try await order(editing), at = try XCTUnwrap(before.firstIndex(of: "full"))
        XCTAssertTrue(isPlaced, editing.refusals.words)
        XCTAssertNotEqual(after[at], "full", "another spread is where it was")
        let moved = try await source("hero", on: "full", editing), next = try await source("hero", on: "pages", editing, .left), last = try await source("hero", on: "old", editing)
        XCTAssertEqual([moved, next, last], ["light", "segla", "segla"])
    }

    /// The queue has not seen the book from before a change from outside, so it cannot tell what changed, and takes nothing. The same drop, planned again, goes to the same spread.
    func testAfterAnOrderFromOutsideItIsRefusedAndCanBePlannedAgain() async throws {
        let editing = try await open(), planned = try await plan([photo("light")], hero("empty"), editing)
        try await changeOutside(editing) { $0.swapAt(0, 1) }
        await expectRefused(planned, editing, "moved outside")
        let again = try await plan([photo("light")], planned.destination, editing), isPlaced = await editing.commit(again)
        XCTAssertTrue(isPlaced, editing.refusals.words)
        let moved = try await source("hero", on: "empty", editing), first = try await source("hero", on: "full", editing)
        XCTAssertEqual([first, moved], ["segla", "light"])
    }

    func testAPlaceThatHoldsSomethingElseByNowIsLeftAlone() async throws {
        for isOutside in [false, true] {
            let editing = try await open(), planned = try await plan([photo("light")], hero("full"), editing)
            if isOutside {
                try await changeOutside(editing) { spreads in
                    let at = spreads.firstIndex { $0["id"] as? String == "full" }!
                    (spreads[at]["definition"], spreads[at]["boxes"], spreads[at]["sets"]) = ("bare", [String: Any](), nil)
                }
                await expectRefused(planned, editing, "another layout from outside")
            } else {
                try await edit(.placePhoto("shore", in: "hero", of: "full", page: nil), editing)
                await expectRefused(planned, editing, "another photo in the box")
            }
            await editing.session.abandon(within: 5)
            editing.end()
        }
    }

    func testAChangeElsewhereIsNoReason() async throws {
        let editing = try await open(), planned = try await plan([photo("light")], hero("empty"), editing)
        try await edit(.placePhoto("shore", in: "hero", of: "full", page: nil), editing)
        let isPlaced = await editing.commit(planned), here = try await source("hero", on: "empty", editing), there = try await source("hero", on: "full", editing)
        XCTAssertTrue(isPlaced, editing.refusals.words)
        XCTAssertEqual([here, there], ["light", "shore"])
        // The other one's step stays.
        await step(editing) { $0.undo() }
        let undone = try await source("hero", on: "empty", editing), kept = try await source("hero", on: "full", editing)
        XCTAssertEqual([undone, kept], [nil, "shore"])
    }

    /// A concurrent edit landing while `settlePage` is awaiting must not be silently overwritten.
    func testPlacementDuringSettlementDoesNotOverwriteConcurrentEdit() async throws {
        let editing = try await open()
        var ran = false
        editing.settlePage = { [editing] in
            guard !ran else { return nil }
            ran = true
            // Intervening edit enters `EditQueue` directly (as an agent or page edit does) while the drop awaits settlement.
            let rev = await editing.session.current.snapshot.revision
            _ = await editing.queue.request(EditRequest(basedOn: rev, edit: .operations([.placePhoto("shore", in: "hero", of: "empty", page: nil)]), label: "Intervening"))
            return nil
        }
        do {
            _ = try await editing.planPlacement(of: [photo("light")], at: hero("empty"))
            XCTFail("Expected PlacementProblem.noPlace when destination changed during settlement")
        } catch let problem as PlacementProblem {
            XCTAssertEqual(problem, .noPlace)
        }
        let held = try await source("hero", on: "empty", editing)
        XCTAssertEqual(held, "shore", "Intervening edit must remain intact")
        await editing.session.abandon(within: 5)
        editing.end()
    }

    /// A multi-photo drop must fail cleanly when one of the photos is missing, never silently substituting the next photo.
    func testMultiPhotoDropDoesNotSilentlySubstituteMissingPhoto() async throws {
        let editing = try await open()
        for destination in [hero("empty"), PlacementDestination(spread: "empty")] {
            do {
                _ = try await editing.planPlacement(of: [photo("removed-photo"), photo("light")], at: destination)
                XCTFail("Expected PlacementProblem.sourcesGone when a dropped photo is missing")
            } catch let problem as PlacementProblem {
                XCTAssertEqual(problem, .sourcesGone)
            }
        }
        let held = try await source("hero", on: "empty", editing)
        XCTAssertNil(held, "No fallback photo may be substituted into the target box")
        await editing.session.abandon(within: 5)
        editing.end()
    }

    /// A concurrent 90-degree rotation, mirror, or crop edit landing during settlement must not be silently discarded by replacement.
    func testPlacementDuringSettlementDoesNotDiscardConcurrentPhotoRotationOrCrop() async throws {
        for (name, op) in [
            ("rotation", EditOperation(Record(JObject([("op", .string("turn_photo")), ("spread", .string("full")), ("box", .string("hero")), ("by", .string("right"))])))),
            ("mirror", EditOperation(Record(JObject([("op", .string("turn_photo")), ("spread", .string("full")), ("box", .string("hero")), ("by", .string("flip-horizontal"))])))),
            ("crop", EditOperation(Record(JObject([("op", .string("set_crop")), ("spread", .string("full")), ("box", .string("hero")), ("centerX", .number(0.35)), ("centerY", .number(0.65)), ("zoom", .number(1.5))])))),
        ] {
            let editing = try await open()
            let before = try await book(editing).boxContent(of: "hero", on: "full", page: nil)
            var ran = false
            editing.settlePage = { [editing] in
                guard !ran else { return nil }
                ran = true
                let rev = await editing.session.current.snapshot.revision
                let outcome = await editing.queue.request(EditRequest(basedOn: rev, edit: .operations([op]), label: "Intervening " + name))
                guard case .applied = outcome else { XCTFail("Expected \(name) edit to apply: \(outcome)"); return nil }
                return nil
            }
            do {
                _ = try await editing.planPlacement(of: [photo("light")], at: hero("full"))
                XCTFail("Expected PlacementProblem.noPlace when concurrent \(name) landed during settlement")
            } catch let problem as PlacementProblem {
                XCTAssertEqual(problem, .noPlace, name)
            }
            let after = try await book(editing).boxContent(of: "hero", on: "full", page: nil)
            XCTAssertEqual(after?.content.source, "segla", "\(name): original photo must stay")
            XCTAssertNotEqual(after?.content, before?.content, "\(name): concurrent framing/orientation edit must remain intact")
            await editing.session.abandon(within: 5)
            editing.end()
        }
    }

    /// A concurrent insertion into a two-place photo set must reject a pending two-photo drop instead of committing into the remaining slot.
    func testTwoPhotoDropIntoPhotoSetRejectsConcurrentInsertion() async throws {
        let strip = PlacementDestination(spread: "empty", box: .init("strip", .set))
        let concurrentInsert = EditOperation(Record(JObject([("op", .string("add_set_items")), ("spread", .string("empty")), ("box", .string("strip")), ("sources", .list([.string("segla")]))])))

        // Case 1: Concurrent insertion lands during settlement.
        do {
            let editing = try await open()
            var ran = false
            editing.settlePage = { [editing] in
                guard !ran else { return nil }
                ran = true
                let rev = await editing.session.current.snapshot.revision
                let outcome = await editing.queue.request(EditRequest(basedOn: rev, edit: .operations([concurrentInsert]), label: "Concurrent set insert"))
                guard case .applied = outcome else { XCTFail("Expected concurrent insert to apply: \(outcome)"); return nil }
                return nil
            }
            do {
                _ = try await editing.planPlacement(of: [photo("light"), photo("shore")], at: strip)
                XCTFail("Expected PlacementProblem.noPlace when photo set changed during settlement")
            } catch let problem as PlacementProblem {
                XCTAssertEqual(problem, .noPlace)
            }
            let items = try await book(editing).photoSetItems(of: "strip", on: "empty", page: nil)?.items
            XCTAssertEqual(items?.map(\.content.source), ["segla"])
            await editing.session.abandon(within: 5)
            editing.end()
        }

        // Case 2: Concurrent insertion lands between planning and commit.
        do {
            let editing = try await open()
            let planned = try await plan([photo("light"), photo("shore")], strip, editing)
            try await edit(concurrentInsert, editing)
            await expectRefused(planned, editing, "photo set changed before commit")
            let items = try await book(editing).photoSetItems(of: "strip", on: "empty", page: nil)?.items
            XCTAssertEqual(items?.map(\.content.source), ["segla"])
            await editing.session.abandon(within: 5)
            editing.end()
        }
    }
}

/// A host without a browser: what a page would say of the template is never asked for, as the rules have it already.
@MainActor
private final class NoPages: HiddenPageHost {
    var printFolder: String?, sites: ReachableSites?
    private let none = HiddenPageReply(failure: "unavailable", message: "There is no browser.")
    func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply { none }
    func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply { none }
    func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply { none }
    func close(_ page: String) {}
    func openView(_ page: String, url: String, network: [String], viewport: CGSize, scale: Double, load: @escaping HiddenPageLoad, answer: HiddenPageAnswer?) -> HiddenView? { nil }
    func closeAll() {}
    func record() async -> [String: Any] { [:] }
}
