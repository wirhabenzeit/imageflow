import XCTest
@testable import ImageFlowBookCore

/// What `CommandRun` offers to commands that are still to come. That these compile here also shows that such a command can
/// be written without a change to that file.
final class CommandRunTests: XCTestCase {
    /// A command that is only a function.
    private struct Test: BookCommand {
        static let name = "test", shape = OperationShape([])
        let body: (inout CommandRun) throws -> Void
        init(_ body: @escaping (inout CommandRun) throws -> Void) { self.body = body }
        init(_ fields: OperationFields) throws { body = { _ in } }
        func run(in run: inout CommandRun) throws { try body(&run) }
    }
    private func open() throws -> LiveBook { try Golden.edits(of: "everything").open(id: "00000000-0000-4000-8000-000000000001") }
    private func edit(_ book: LiveBook, originals: [ExactString: PhotoOriginal] = [:], _ body: @escaping (inout CommandRun) throws -> Void) throws -> LiveEdit {
        try book.applying([Test(body)], random: .system, originals: originals, makeID: { "id" })
    }
    private func put(_ value: Value?, _ address: ParameterAddress, in state: StateAddress? = nil) -> (inout CommandRun) throws -> Void {
        { run in run.setParameter(address, in: try state.map(run.locate), to: value) }
    }

    func testAParameterGoesBackToItsDefault() throws {
        let book = try open()
        // Of the document.
        let plain = ParameterAddress(sheet: nil, key: "plain")
        let set = try edit(book, put(.text("x"), plain)), reset = try edit(set.book, put(nil, plain))
        XCTAssertNil(reset.book.parameters["plain"])
        XCTAssertTrue(reset.change.isDocumentWide)
        XCTAssertEqual(reset.change.parameters, [LiveChange.WrittenParameter(address: plain, value: nil)])
        // Of a box, whose entry stays.
        let ratio = ParameterAddress(sheet: "every", owner: .box("hero"), key: "ratio"), every = StateAddress.spread("every", page: nil)
        let box = try edit(book, put(nil, ratio, in: every))
        XCTAssertNotNil(book.sheet("every")?.record.value(at: ratio.path))
        XCTAssertNil(box.book.sheet("every")?.record.value(at: ratio.path))
        XCTAssertNotNil(box.book.sheet("every")?.record.value(at: ["boxes", "hero", "params"]))
        // Of an element, whose entry goes with its last value.
        let first = ParameterAddress(sheet: "every", owner: .element("added"), key: "a"), second = ParameterAddress(sheet: "every", owner: .element("added"), key: "b")
        let both = try edit(try edit(book, put(.number(1), first, in: every)).book, put(.number(2), second, in: every)).book
        let one = try edit(both, put(nil, first, in: every)).book
        XCTAssertEqual(one.sheet("every")?.record.value(at: second.path), .number(2))
        let none = try edit(one, put(nil, second, in: every)).book
        XCTAssertNil(none.sheet("every")?.record.value(at: ["elements", "added"]))
        XCTAssertEqual(none.sheet("every")?.record, book.sheet("every")?.record)
        XCTAssertEqual(none.projectFile(), book.projectFile())
    }

    /// The settings a command replaced as a whole are named beside those another one of the batch wrote.
    func testAllParametersOfTheDocument() throws {
        let start = try edit(try open(), put(.text("kvaenan"), ParameterAddress(sheet: nil, key: "track"))).book
        let commands: [Test] = [Test(put(.text("x"), ParameterAddress(sheet: nil, key: "plain"))), Test { run in
            let parameters = run.book.parameters.object
            parameters["track"] = nil
            run.save(parameters: parameters)
        }]
        let edit = try start.applying(commands, random: .system, makeID: { "id" })
        XCTAssertEqual(edit.change.parameters.map(\.address.key), ["plain", "track"])
        XCTAssertEqual(edit.change.parameters.map(\.value), [.text("x"), nil])
        XCTAssertNil(edit.book.parameters["track"])
    }

    func testTheImportMode() throws {
        let book = try open(), chosen = try edit(book) { $0.set(importMode: "link") }
        XCTAssertEqual(chosen.change.fields, [LiveChange.Field(key: "importMode", value: .text("link"))])
        XCTAssertTrue(String(decoding: chosen.book.projectFile(), as: UTF8.self).contains(#""importMode": "link""#))
        let back = try edit(chosen.book) { $0.set(importMode: nil) }
        XCTAssertEqual(back.change.fields, [LiveChange.Field(key: "importMode", value: nil)])
        XCTAssertEqual(back.book.projectFile(), book.projectFile())
    }

    func testTheOriginalsReachTheCommand() throws {
        let size = PhotoOriginal(width: 3, height: 2, caption: "Of its own"), found = expectation(description: "the command has run")
        _ = try edit(open(), originals: ["segla": size]) { run in
            XCTAssertEqual(run.originals, ["segla": size])
            found.fulfill()
        }
        wait(for: [found], timeout: 1)
    }

    /// Any order of the spreads, made of single moves, and a sheet put in the place of another.
    func testOrderAndSheets() throws {
        let book = try open(), wanted = Array(book.spreads.map(\.id).reversed())
        let turned = try edit(book) { run in
            for (position, id) in wanted.enumerated() { run.moveSpread(from: try run.position(of: id.text), to: position) }
        }
        XCTAssertEqual(turned.book.spreads.map(\.id), wanted)
        let copied = try edit(book) { run in
            let place = try run.locate(.spread("every", page: nil))
            XCTAssertEqual(place.position, try run.position(of: "every"))
            run.replace(place, with: place.sheet)
        }
        XCTAssertTrue(copied.change.isEmpty)
    }
}
