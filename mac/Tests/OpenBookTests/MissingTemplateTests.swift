import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
@testable import ImageFlowOpenBook
@testable import ImageFlowTemplateCompiler
import XCTest

/// A book whose compiled template is missing, or is of the template before, where nothing can compile one (#588, #816). `PrecompiledTemplateTests` has which bundles count.
@MainActor
final class MissingTemplateTests: OpenBookTestCase {
    private var template: URL { folder.appendingPathComponent("template", isDirectory: true) }
    /// As it comes from a Mac: of the template as it is now.
    private func compileElsewhere() throws {
        let hash = try XCTUnwrap(TemplateSnapshot(folder: template).templateHash), bundle = TemplateBundle(files: ["template.js": Data("compiled elsewhere".utf8)], urls: [:], pictureScopes: [:], warnings: [])
        try bundle.encoded(templateHash: hash, compiler: "a Mac’s").write(to: builtIn.appendingPathComponent(hash + ".templatebundle"))
    }
    private func remove(_ sheet: String, _ editing: BookEditing, _ line: UInt = #line) async throws {
        let isRemoved = await editing.editSheets([.removeSpread(ExactString(sheet))], label: "Spread deleted", basedOn: nil, ifStale: .apply)
        XCTAssertTrue(isRemoved, line: line)
    }
    private func expectMissing(_ editing: BookEditing, _ line: UInt = #line) async {
        let report = await editing.drawings.templateReport()
        XCTAssertEqual(report?.state, "error", line: line)
        XCTAssertEqual(report?.issues?.map(\.code), ["template-compiler-failed"], line: line)
        XCTAssertTrue(report?.issues?.first?.message.contains("on a Mac first") == true, "\(report?.issues?.first?.message ?? "nothing")", line: line)
        do { _ = try await editing.declarations.current(); XCTFail("declarations", line: line) } catch { XCTAssertTrue(error.localizedDescription.contains("on a Mac first"), error.localizedDescription, line: line) }
    }

    func testABookWithoutItsCompiledTemplateSaysSoUntilItArrives() async throws {
        for file in try FileManager.default.contentsOfDirectory(at: builtIn, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: file) }
        let editing = try await open()
        do { try await editing.drawings.open(); XCTFail("drawn") } catch { XCTAssertTrue(error.localizedDescription.contains("on a Mac first"), error.localizedDescription) }
        XCTAssertNil(editing.drawings.drawing)
        await expectMissing(editing)
        // The book itself is whole.
        try await remove("half", editing)
        try compileElsewhere()
        try await editing.drawings.open()
        XCTAssertNotNil(editing.drawings.drawing)
        XCTAssertNil(editing.drawings.drawing?.previews["half"])
    }

    func testAChangedTemplateIsNotDrawnWithTheOneBefore() async throws {
        let editing = try await open(pages: NoPages(declarations: Self.declarations()))
        _ = try await editing.declarations.current()
        try await editing.drawings.open()
        let drawn = try XCTUnwrap(editing.drawings.drawing)
        let reported = StateChanges()
        var problems: [String] = []
        var window = DrawingObserver()
        window.onProblem = { problems.append($0); reported.note() }
        let token = editing.drawings.observe(window)
        defer { token.cancel() }

        try Data("export default { name: 'another' };\n".utf8).write(to: template.appendingPathComponent("index.tsx"))
        await editing.session.checkOutside()
        await expectMissing(editing)
        editing.drawings.templateChanged()
        try await remove("half", editing)
        let number = await editing.session.current.number, isShown = await editing.drawings.shows(number)
        XCTAssertFalse(isShown)
        XCTAssertTrue(editing.drawings.problem.contains("on a Mac first"), editing.drawings.problem)
        // What was drawn last stays, and the user is told once.
        XCTAssertEqual(editing.drawings.drawing?.id, drawn.id)
        // shows() can see the failed draw before the final queued redraw notifies the window.
        if problems.isEmpty { try await reported.next(within: .seconds(5)) }
        XCTAssertEqual(problems, [editing.drawings.problem])

        try compileElsewhere()
        let report = await editing.drawings.templateReport(), isMended = await editing.drawings.showsTemplate()
        XCTAssertFalse(report?.issues?.contains { $0.code == "template-compiler-failed" } == true)
        XCTAssertTrue(isMended)
        XCTAssertEqual(problems.count, 1, "\(problems)")
        XCTAssertNotEqual(editing.drawings.drawing?.id, drawn.id)
        XCTAssertNil(editing.drawings.drawing?.previews["half"])
    }
}
