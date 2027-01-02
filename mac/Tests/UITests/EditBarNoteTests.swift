import Foundation
import ImageFlowBookCore
import ImageFlowPageChannel
@testable import ImageFlowUI
import XCTest

/// What the app says and asks above the bar of an open text, and the menus and the caption field that the page leaves to it.
@MainActor
final class EditBarNoteTests: XCTestCase {
    private let recovered = RecoveredText(session: "old", text: "Earlier", typedAt: .distantPast, isOutdated: false)
    private func state(_ text: String = "New", asks: Bool? = nil, _ problem: EditBarProblem? = nil) -> EditBarState {
        EditBarState(EditBarReport(kind: "text", version: 1, label: "Title", draft: EditBarDraft(field: "f", session: "s", text: text, before: "Old"), asksToDiscard: asks, problem: problem, takesText: true))
    }

    func testTheNoteThatMattersMost() {
        XCTAssertNil(EditBarNote(state(), nil))
        XCTAssertNil(EditBarNote(.none, recovered), "no text is open")
        XCTAssertEqual(EditBarNote(state(), recovered), .recovered(recovered))
        let problem = EditBarProblem(kind: "not-saved")
        guard case .problem(_, let text)? = EditBarNote(state("New", asks: nil, problem), recovered) else { return XCTFail("no problem") }
        XCTAssertEqual(text, "New", "what is typed can be copied")
        XCTAssertEqual(EditBarNote(state(asks: true, problem), recovered), .discard(label: "Title"))
        guard case .problem(_, nil)? = EditBarNote(state("Old", asks: nil, problem), nil) else { return XCTFail("there is nothing to copy") }
    }

    func testEveryProblemHasWords() {
        for kind in ["invalid", "changed", "paused", "not-saved", "no-answer", "failed"] { XCTAssertGreaterThan(EditBarNote.words(EditBarProblem(kind: kind)).count, 20, kind) }
        XCTAssertTrue(EditBarNote.words(EditBarProblem(kind: "invalid", detail: "At most 20 characters.")).hasPrefix("At most 20 characters. "))
    }

    func testTheMarksAtTheCaretShow() {
        let button = EditBarButton(id: "bold", label: "Bold", symbol: "B", active: true)
        let bar = EditBarState(EditBarReport(kind: "text", version: 2, buttons: [button], elsewhere: "Also on p. 4"))
        XCTAssertEqual(bar.buttons.map(\.active), [true])
        XCTAssertEqual(bar.elsewhere, "Also on p. 4")
        XCTAssertFalse(bar.takesText)
    }

    // MARK: Menus

    private func titles(_ menu: BoxMenu, onlyEnabled: Bool = false) -> [String] { menu.groups.flatMap { $0 }.filter { $0.isEnabled || !onlyEnabled }.map(\.title) }

    func testTheMenuOfAPhoto() {
        var photo = AssetSubject(kind: .photo, id: "segla", provider: .lightroom, state: .available, hasFile: true)
        let menu = BoxMenu(isPhoto: true, content: photo, canCrop: true, context: .init(acceptsEdits: true))
        XCTAssertEqual(titles(menu, onlyEnabled: true), ["Choose Photo File…", "Adjust Crop", "Reset Crop", "Edit Caption…", "Rotate Left", "Rotate Right", "Flip Horizontally", "Flip Vertically",
                                                         "Quick Look", "Show in Assets", "Show in Lightroom Classic", "Remove Photo"])
        XCTAssertEqual(titles(BoxMenu(isPhoto: true, content: nil, canCrop: false, context: .init(acceptsEdits: true)), onlyEnabled: true), ["Choose Photo File…"])
        // Nothing that changes the book, in one that is only read.
        XCTAssertEqual(titles(BoxMenu(isPhoto: true, content: photo, canCrop: true, context: .init(acceptsEdits: false)), onlyEnabled: true), ["Quick Look", "Show in Assets", "Show in Lightroom Classic"])
        photo.provider = .photos
        XCTAssertTrue(titles(BoxMenu(isPhoto: true, content: photo, context: .init(acceptsEdits: true))).contains("Show in Photos"))
    }

    func testTheMenuOfAText() {
        let text = AssetSubject(kind: .text, id: "arrival", provider: .linked, state: .available, hasFile: true)
        XCTAssertEqual(titles(BoxMenu(isPhoto: false, content: text, program: "Obsidian", context: .init(acceptsEdits: true))),
                       ["Edit Text…", "Choose Markdown File…", "Quick Look", "Show in Assets", "Open in Obsidian", "Remove Text"])
        XCTAssertEqual(titles(BoxMenu(isPhoto: false, content: nil, context: .init(acceptsEdits: true))), ["Choose Markdown File…"])
        var chosen: [BoxMenu.Command] = []
        let entries = BoxMenu(isPhoto: false, content: text, context: .init(acceptsEdits: true)).entries { chosen.append($0) }
        XCTAssertEqual(entries.count, 7, "with two lines")
        if case .item(_, _, _, let run)? = entries.last { run() }
        XCTAssertEqual(chosen, [.remove])
    }

    // MARK: The caption

    func testACaptionThatIsRefusedStays() async {
        var saved: [String] = [], problem: String? = "The photo has another caption by now.", ended = 0
        let editor = CaptionEditor(photo: "Segla", text: "Old", isPrinted: true, elsewhere: nil) { text in saved.append(text); return problem }
        editor.onEnd = { ended += 1 }
        editor.text = "New"
        let first = await editor.finish()
        XCTAssertEqual([first, editor.problem], [problem, problem])
        XCTAssertTrue(editor.isChanged && ended == 0)
        problem = nil
        let second = await editor.finish(), third = await editor.finish()
        XCTAssertEqual([second, third], [nil, nil])
        XCTAssertEqual(saved, ["New", "New"])
        XCTAssertEqual(ended, 1)
    }

    /// Done, and a book that is saved at the same time, which ends what is typed.
    func testACaptionIsSavedOnce() async {
        var saved = 0
        let editor = CaptionEditor(photo: "Segla", text: "", isPrinted: false, elsewhere: nil) { _ in saved += 1; await Task.yield(); return nil }
        editor.text = "A peak"
        async let one = editor.finish()
        async let two = editor.finish()
        let both = await [one, two]
        XCTAssertEqual(both, [nil, nil])
        XCTAssertEqual(saved, 1)
        let unchanged = CaptionEditor(photo: "Segla", text: "", isPrinted: false, elsewhere: nil) { _ in saved += 1; return nil }
        await unchanged.finish()
        XCTAssertEqual(saved, 1)
    }

    func testWhereElseAPhotoIs() {
        XCTAssertNil(CaptionEditor.elsewhere([]))
        XCTAssertEqual(CaptionEditor.elsewhere(["p. 4"]), "Also on p. 4")
        XCTAssertEqual(CaptionEditor.elsewhere(["p. 4", "pp. 8–9", "the cover"]), "Also on p. 4, pp. 8–9 and the cover")
        XCTAssertEqual(CaptionEditor.elsewhere(["p. 1", "p. 2", "p. 3", "p. 4", "p. 5"]), "Also on p. 1, p. 2, p. 3 and 2 more places")
    }
}
