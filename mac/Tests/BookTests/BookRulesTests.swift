import XCTest
// Without @testable: what rules in another module can see and do.
import ImageFlowBook

/// Rules that keep the book in memory, as the document core does: a title and a text, and how often they had to be read.
private final class LiveRules: BookRules, @unchecked Sendable {
    struct Live: Sendable, Equatable { var title: String, text: String }
    let read = Box(0)
    let replays = Box(0)
    /// Whether they write the id the book has.
    let writesID: Bool
    init(writesID: Bool = true) { self.writesID = writesID }

    func live(_ book: BookSnapshot) throws -> Live {
        if let live = book.rulesState as? Live { return live }
        read.value += 1
        let project = try JSONSerialization.jsonObject(with: book.project) as? [String: Any]
        return Live(title: project?["title"] as? String ?? "", text: String(decoding: book.documents["texts/intro.md"] ?? Data(), as: UTF8.self))
    }
    func validate(_ book: BookSnapshot) async throws { XCTAssertNotNil(book.bookID) }

    func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        var live = try live(book)
        live.title = String(decoding: commands, as: UTF8.self)
        let project = BookTestCase.project(live.title, id: writesID ? book.bookID : nil)
        return BookChange(edits: ["project.json": .write(Data(project.utf8))], label: "Rename", rulesState: live)
    }
    func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        replays.value += 1
        return BookChange(edits: step.edits(direction), label: step.label)
    }
    /// What the app tells the page after an edit, Undo or Redo.
    func describe(_ commit: BookCommit) throws -> String { "\(try live(commit.before).title) -> \(try live(commit.snapshot).title)" }
}

final class BookRulesTests: BookTestCase {
    func testUndoAndRedoGiveTheRulesBothBooksWithoutReadingThem() async throws {
        let folder = try makeBook(), rules = LiveRules()
        try write(Self.project("Before", id: nil), folder, "project.json")
        let session = try await open(folder, rules: rules)
        func rename(_ title: String) async throws -> BookCommit {
            try await session.apply(Data(title.utf8), basedOn: await session.current.snapshot.revision)
        }
        var said = [try rules.describe(try await rename("One")), try rules.describe(try await rename("Two"))]
        // Reading the opened book, for the edit and for its description.
        XCTAssertEqual(rules.read.value, 2)
        rules.read.value = 0
        said.append(try rules.describe(try await session.undo()!))
        XCTAssertEqual(rules.read.value, 0)
        said.append(try rules.describe(try await session.undo()!))
        said.append(try rules.describe(try await session.redo()!))
        XCTAssertEqual(rules.read.value, 2, "the opened book, which the rules never returned")
        rules.read.value = 0
        said.append(try rules.describe(try await session.redo()!))
        try await session.save()
        said.append(try rules.describe(try await rename("Three")))
        XCTAssertEqual(rules.read.value, 0)
        XCTAssertEqual(rules.replays.value, 0)
        XCTAssertEqual(said, ["Before -> One", "One -> Two", "Two -> One", "One -> Before", "Before -> One", "One -> Two", "Two -> Three"])
        await session.close()
    }

    /// A state is never handed back with documents it is not of.
    func testTheRulesStateIsOnlyOfItsOwnDocuments() async throws {
        // The session put the id in, which these rules do not know.
        let forgetful = LiveRules(writesID: false)
        let other = try await open(try makeBook("Other.imageflow"), rules: forgetful)
        var commit = try await other.apply(Data("One".utf8), basedOn: await other.current.snapshot.revision)
        XCTAssertNil(commit.snapshot.rulesState)
        await other.close()

        let folder = try makeBook(), rules = LiveRules()
        let session = try await open(folder, rules: rules)
        for title in ["One", "Two"] { commit = try await session.apply(Data(title.utf8), basedOn: await session.current.snapshot.revision) }
        XCTAssertEqual(commit.snapshot.rulesState as? LiveRules.Live, LiveRules.Live(title: "Two", text: "Hello\n"))
        try await session.save()
        // A picture changes no document, a text does; the steps of the title stay.
        try write("another photo", folder, "photos/one.jpg")
        await session.checkOutside()
        var now = await session.current.snapshot
        XCTAssertNotEqual(now.revision, commit.snapshot.revision)
        XCTAssertNotNil(now.rulesState)
        try write("Theirs", folder, "texts/intro.md")
        await session.checkOutside()
        now = await session.current.snapshot
        XCTAssertNil(now.rulesState)
        let undone = try await session.undo()
        XCTAssertNil(undone?.snapshot.rulesState, "a state with the old text")
        XCTAssertEqual(try rules.live(undone!.snapshot), LiveRules.Live(title: "One", text: "Theirs"))
        await session.close()
    }

    /// What tests of rules make by hand.
    func testTheTypesOfTheSeamCanBeMadeOutside() async throws {
        let rules = LiveRules()
        let book = BookSnapshot(revision: BookRevision(id: "one"), folder: URL(fileURLWithPath: "/"), bookID: Self.id, documents: ["project.json": Data(Self.project("A").utf8)])
        let change = try await rules.apply(Data("B".utf8), to: book, context: RulesContext())
        XCTAssertEqual((change.rulesState as? LiveRules.Live)?.title, "B")
        let step = BookStep(label: "Rename", undo: ["project.json": .write(book.project)], redo: change.edits)
        XCTAssertEqual(step.edits(.undo), step.undo)
        XCTAssertEqual(step.edits(.redo), step.redo)
        XCTAssertEqual(BookHistoryState(undo: "Rename", redo: nil), BookHistoryState(undo: "Rename", redo: nil, shortened: false))
    }
}
