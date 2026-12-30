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

    func conversion(of book: BookSnapshot) async throws -> BookConversion? { nil }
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
}
