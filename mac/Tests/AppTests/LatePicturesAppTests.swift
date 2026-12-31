#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowUI
import XCTest

/// The previews of a sheet whose template draws a picture that comes late, as a map does with its tiles (`<RenderedImage>`, ADR 0006; mac/checks/late-pictures.mjs).
///
/// The check has a server with a certificate of its own for it, which the app takes only with a switch of Chromium's. Here the template asks the book's own pages for its picture, and
/// waits until a test puts it there (`Gate`): it comes exactly when the test says so. The sheets are 202 mm wide, which is no whole number of CSS pixels.
@MainActor
final class LatePicturesAppTests: AppTestCase {
    func testALatePictureHoldsNoOtherSheetUpAndIsKeptOnceItIsThere() async throws {
        let gate = Gate(), folder = try lateBook(gate), (document, book) = try await open(folder)
        try await previewed(book)
        let late = try sheet("late", book)
        try await wait(for: "a page that waits for the picture", within: 60) { book.previews.previewPass?.picturing == 1 }
        XCTAssertNotNil(book.previewTask, "The pass goes on")
        XCTAssertTrue(book.sidebar.isPreviewOwed(late), "The sidebar says that more is to come")
        XCTAssertFalse(shows(late, book), "The picture has not arrived")
        try await wait(for: "the previews of the others among those for the next launch") { try await self.kept(book) == ["first", "last"] }

        try await gate.open(book)
        try await wait(for: "the picture in the preview", within: 60) { self.shows(late, book) }
        try await finished(book)
        XCTAssertFalse(book.sidebar.isPreviewOwed(late))
        try await wait(for: "every preview kept") { try await self.kept(book).count == 3 }

        // Its next window shows the picture, although it does not come again.
        try await close(document)
        let next = try await open(folder)
        try await finished(next.book)
        XCTAssertTrue(shows(late, next.book))
        XCTAssertFalse(next.book.sidebar.isPreviewOwed(late))
    }

    func testAPictureThatCannotBeDrawnIsNotKept() async throws {
        let gate = Gate(), folder = try lateBook(gate), (document, book) = try await open(folder)
        try await previewed(book)
        let late = try sheet("late", book)
        try await gate.open(book, isBroken: true)
        try await finished(book)
        XCTAssertFalse(shows(late, book))
        try await wait(for: "the previews of the others") { try await self.kept(book).count == 2 }
        // What is kept at the end of a pass is written beside it.
        try await Task.sleep(for: .milliseconds(500))
        let kept = try await kept(book)
        XCTAssertEqual(kept, ["first", "last"])
        try await close(document)

        let next = try await open(folder)
        try await gate.open(next.book)
        try await wait(for: "the picture, now that it can be drawn", within: 60) { self.shows(late, next.book) }
        try await finished(next.book)
        try await wait(for: "every preview kept") { try await self.kept(next.book).count == 3 }
    }

    /// The preview of a sheet that leaves the editor is a picture of the live one (`LiveSheetSnapshot`), which asks its page whether the template still draws ("sheet-pictures").
    func testASheetThatIsLeftBeforeItsPictureIsThereGetsItLater() async throws {
        let gate = Gate(), folder = try lateBook(gate), (_, book) = try await open(folder)
        try await previewed(book)
        let late = try sheet("late", book), last = try sheet("last", book)
        try await select(late, book)
        // An edit, so that the picture of the live sheet becomes its preview.
        let before = book.canvas.document.sheets[late].id
        try await edit(shade: "deep", book)
        try await select(last, book)
        try await wait(for: "the sheet as it was left") { book.canvas.document.sheets[late].id != before }
        XCTAssertFalse(shows(late, book))
        XCTAssertTrue(book.sidebar.isPreviewOwed(late))
        try await Task.sleep(for: .milliseconds(500))
        let kept = try await kept(book)
        XCTAssertFalse(kept.contains("late"), "A picture of the live sheet that lacks one is not kept")

        try await gate.open(book)
        try await wait(for: "the picture in the preview of the sheet that was left", within: 60) { self.shows(late, book) }
        try await finished(book)
        XCTAssertFalse(book.sidebar.isPreviewOwed(late))
    }

    func testThePictureOfAVisibleSheetDoesNotWaitForThoseOutOfView() async throws {
        let far = (0..<60).map { "far-\($0)" }, gate = Gate(), folder = try lateBook(gate, more: far), (_, book) = try await open(folder)
        let late = try sheet("late", book)
        try await wait(for: "the sheet without its picture", within: 60) { book.canvas.document.sheets.indices.contains(late) && book.canvas.document.sheets[late].isReadable }
        try await gate.open(book)
        var without = 0
        try await wait(for: "the picture", within: 60) {
            without = book.canvas.document.sheets.filter { !$0.isReadable }.count
            return self.shows(late, book)
        }
        XCTAssertGreaterThan(without, 0, "It waited for every sheet out of view")
        try await finished(book)
        XCTAssertTrue(book.canvas.document.sheets.allSatisfy(\.isReadable))
    }
}

/// The picture of the template: pages wait for it until it is put among those that the pages of the app keep for one another.
@MainActor
private struct Gate {
    static let color = "#d01c8b"
    let name = String((UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased().prefix(64))

    /// `isBroken`: the pages get something that is no picture.
    func open(_ book: BookWindowController, isBroken: Bool = false) async throws {
        let url = try XCTUnwrap(book.previews.previewURLs.first), revision = try XCTUnwrap(RenderURL.revision(url))
        let upload = BookPageServer.Upload(type: isBroken ? "image/broken" : "image/png", body: try isBroken ? Data("x".utf8) : TestPicture.data(Self.color, width: 1600, height: 1600, as: .png))
        let answer = await book.editing.pages.server.answer(BookPageServer.origin + "/render/\(revision)/picture/\(name)", upload: upload)
        XCTAssertEqual(answer?.status, 204)
    }
}

@MainActor
private extension LatePicturesAppTests {
    /// A book of three sheets, the second of which has the picture; and `more` like the others.
    func lateBook(_ gate: Gate, more: [String] = []) throws -> URL {
        let folder = try starterBook("Late") { project in
            for key in ["texts", "files", "params"] { project[key] = nil }
            // By its title and place a book finds the previews of an earlier launch, which stand in for its sheets: here those of another run would.
            project["title"] = "Late " + gate.name
            project["template"] = ["id": "late-pictures", "version": "1"]
            project["spreads"] = (["first", "late", "last"] + more).map { ["id": $0, "definition": $0 == "late" ? "late" : "plain", "params": [String: Any](), "boxes": [String: Any](), "elements": [String: Any]()] }
        }
        // The previews that are kept are not looked for while photos of the book are still being read.
        try Data("{}\n".utf8).write(to: folder.appendingPathComponent("photos.json"))
        try Data("""
        import { defineTemplate, mm, p, RenderedImage, Spread, printFormat } from 'imageflow';
        export default defineTemplate({ id: 'late-pictures', version: '1', contract: 1,
          format: printFormat({ label: 'Late', trim: { width: mm(101), height: mm(101) }, bleed: mm(3), safe: mm(8), ends: 'inside-covers', pageCount: { min: 2, max: 140, step: 2 } }),
          spreads: ({ spread }) => ({
            plain: spread({ label: 'Plain', parameters: { heading: p.string({ label: 'Heading', default: 'Plain' }) },
              render: ctx => <Spread><ctx.Text parameter="heading" rect={ctx.geometry.page('left', 'safe')} /></Spread> }),
            late: spread({ label: 'Late', parameters: { shade: p.string({ label: 'Shade', default: 'plain' }) },
              render: ctx => <Spread><RenderedImage label="Late picture" output="raster" inputs={ctx.params.shade} style={{ position: 'absolute', inset: 0 }}
                draw={async ({ signal }) => {
                  const place = (globalThis as any).location.pathname.split('/').slice(0, 3).join('/') + '/picture/\(gate.name)';
                  for (;;) {
                    const answer = await fetch(place, { signal, cache: 'no-store' });
                    if (answer.ok) {
                      const picture = await answer.blob();
                      if (picture.type !== 'image/png') throw new Error('no picture');
                      return picture;
                    }
                    await new Promise(done => setTimeout(done, 100));
                  }
                }} /></Spread> }) }) });
        """.utf8).write(to: folder.appendingPathComponent("template/index.tsx"))
        return folder
    }

    func sheet(_ id: String, _ book: BookWindowController) throws -> Int { try XCTUnwrap(book.sidebar.state?.ids.firstIndex(of: id)) }
    func select(_ index: Int, _ book: BookWindowController, line: UInt = #line) async throws {
        book.select(index)
        try await wait(for: "sheet \(index) in the editor", within: 60, line: line) { book.active == index && book.pending == nil && book.browser?.alphaValue == 1 }
    }
    /// As the Inspector does.
    func edit(shade: String, _ book: BookWindowController) async throws {
        let form = try XCTUnwrap(book.inspector).sections.parameters
        try await wait(for: "the settings of the sheet") { form.visibleFieldKeys.contains("shade") }
        let field = try XCTUnwrap(form.visibleFields.first { $0.target.key.text == "shade" })
        form.onChangeParameter?(field.target, .text(.init(shade)), form.basis)
        try await wait(for: "the edit in the book") {
            let isSaved = await !book.editing.session.current.hasUnsavedEdits
            return isSaved && book.editing.undoLabel != nil && book.changesToShow.isEmpty
        }
    }

    func previewed(_ book: BookWindowController, line: UInt = #line) async throws {
        try await wait(for: "a preview of every sheet", within: 60, line: line) { !book.canvas.document.sheets.isEmpty && book.canvas.document.sheets.allSatisfy(\.isReadable) }
    }
    func finished(_ book: BookWindowController, line: UInt = #line) async throws {
        try await previewed(book, line: line)
        try await wait(for: "the end of the pass", within: 90, line: line) { book.previewTask == nil }
    }

    /// Whether the preview, in the file that the sidebar and the canvas draw, has the picture in the middle of its left page.
    func shows(_ index: Int, _ book: BookWindowController) -> Bool {
        // Missing, or replaced while it is read. The values are those of the file, which is sRGB: `colorAt` gives them another name, and a conversion would change them.
        guard let picture = (try? Data(contentsOf: book.previewFile(index))).flatMap(NSBitmapImageRep.init(data:)), let color = picture.colorAt(x: picture.pixelsWide / 4, y: picture.pixelsHigh / 2) else { return false }
        return zip([color.redComponent, color.greenComponent, color.blueComponent], [208, 28, 139]).allSatisfy { abs($0 * 255 - $1) < 14 }
    }
    /// The sheets whose previews are there for the next launch, as they are in the book now.
    func kept(_ book: BookWindowController) async throws -> [String] {
        let cache = PreviewCache(engine: book.engine.name), urls = book.previews.previewURLs
        guard let revision = urls.first.flatMap(RenderURL.revision), let drawn = book.editing.pages.server.book(revision) else { return [] }
        let found = await cache.identity { @Sendable [summary = drawn.summary] in try JSONSerialization.jsonObject(with: summary) as? [String: Any] ?? [:] }, identity = try XCTUnwrap(found)
        return urls.indices.compactMap { index in RenderURL.spread(urls[index]).flatMap { cache.isValid(cache.url(index: index, spread: $0, identity: identity)) ? $0 : nil } }
    }
}
#endif
