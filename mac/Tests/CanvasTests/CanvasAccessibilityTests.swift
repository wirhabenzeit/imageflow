import AppKit
import XCTest
@testable import ImageFlowMacViews
import ImageFlowUI

/// What VoiceOver and Switch Control have of the canvas: a button for each sheet. The windows here are never shown.
@MainActor
final class CanvasAccessibilityTests: XCTestCase {
    private func makeCanvas(sheets count: Int) -> (window: NSWindow, view: CanvasScrollView) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let rect = NSRect(x: 100, y: 200, width: 700, height: 900)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = CanvasScrollView(frame: rect)
        window.contentView = view
        view.document.sheets = items(count)
        view.updateDocumentLayout(preservingViewport: false)
        return (window, view)
    }
    private func items(_ count: Int) -> [SheetItem] {
        (0..<count).map { _ in SheetItem(url: URL(fileURLWithPath: "/missing.png"), placeholderSize: CGSize(width: 1500, height: 1000)) }
    }
    private func elements(_ view: CanvasScrollView) throws -> [SheetAccessibilityElement] {
        try XCTUnwrap(view.document.accessibilityChildren() as? [SheetAccessibilityElement])
    }

    func testEverySheetIsAButtonOfTheCanvas() throws {
        let (window, view) = makeCanvas(sheets: 4)
        XCTAssertFalse(view.document.isAccessibilityElement())
        XCTAssertEqual(view.document.accessibilityRole(), .list)
        XCTAssertEqual(view.document.accessibilityLabel(), "Book Canvas")
        XCTAssertEqual(view.accessibilityLabel(), "Book Canvas", "the element that the sheets are in says what they are of")

        let sheets = try elements(view)
        XCTAssertEqual(sheets.count, 4)
        for sheet in sheets {
            XCTAssertTrue(sheet.isAccessibilityElement())
            XCTAssertEqual(sheet.accessibilityRole(), .button)
            XCTAssertTrue(sheet.accessibilityParent() as? NSView === view)
        }
        // The way AppKit goes down to them from the window.
        let found = try XCTUnwrap(view.accessibilityChildren()).compactMap { $0 as? SheetAccessibilityElement }
        XCTAssertEqual(found.map(ObjectIdentifier.init), sheets.map(ObjectIdentifier.init))
        XCTAssertFalse(window.isVisible)
    }

    func testASheetIsCalledAsItsCaptionOrByItsPlace() throws {
        let (_, view) = makeCanvas(sheets: 3)
        view.document.coverIndex = 0
        XCTAssertEqual(try elements(view).map { $0.accessibilityLabel() }, ["Cover", "Sheet 2 of 3", "Sheet 3 of 3"])

        view.document.captions = [SheetCaption(title: "Cover · Linen"),
                                  SheetCaption(title: "Pages 2–3 · Harbour", mark: .error, symbol: "rectangle.split.2x1", symbolName: "Two page layouts"),
                                  SheetCaption(title: "")]
        let sheets = try elements(view)
        XCTAssertEqual(sheets.map { $0.accessibilityLabel() }, ["Cover · Linen", "Pages 2–3 · Harbour", "Sheet 3 of 3"])
        XCTAssertEqual(sheets.map { $0.accessibilityValue() as? String }, [nil, "Has errors, Two page layouts", nil])
    }

    func testTheElementsFollowTheSheets() throws {
        let (_, view) = makeCanvas(sheets: 3)
        let before = try elements(view)
        // A preview that is replaced leaves VoiceOver where it is.
        view.document.sheets[1] = items(1)[0]
        XCTAssertEqual(try elements(view).map(ObjectIdentifier.init), before.map(ObjectIdentifier.init))

        view.document.sheets = items(5)
        view.updateDocumentLayout(preservingViewport: false)
        XCTAssertEqual(try elements(view).count, 5)

        view.document.sheets = items(2)
        view.updateDocumentLayout(preservingViewport: false)
        XCTAssertEqual(try elements(view).count, 2)
        // Somebody still has the third one.
        view.document.onSelect = { _, _ in XCTFail("a sheet that is gone was selected") }
        XCTAssertNil(before[2].accessibilityLabel())
        XCTAssertEqual(before[2].accessibilityFrame(), .zero)
        XCTAssertFalse(before[2].accessibilityPerformPress())
    }

    func testAHiddenCoverIsNoElement() throws {
        let (_, view) = makeCanvas(sheets: 3)
        view.document.coverIndex = 0
        view.document.hiddenSheets = [0]
        view.updateDocumentLayout(preservingViewport: false)
        XCTAssertEqual(try elements(view).map { $0.accessibilityLabel() }, ["Sheet 2 of 3", "Sheet 3 of 3"])
    }

    func testTheSelectedSheetSaysSo() throws {
        let (_, view) = makeCanvas(sheets: 3)
        let sheets = try elements(view)
        XCTAssertEqual(sheets.map { $0.isAccessibilitySelected() }, [true, false, false])
        view.document.selection = 2
        XCTAssertEqual(sheets.map { $0.isAccessibilitySelected() }, [false, false, true])
        XCTAssertTrue(view.document.accessibilitySelectedChildren()?.first as? SheetAccessibilityElement === sheets[2])
        XCTAssertEqual(view.document.accessibilitySelectedChildren()?.count, 1)
    }

    func testTheFramesAreOnTheScreenAndFollowScrollAndZoom() throws {
        let (window, view) = makeCanvas(sheets: 4)
        let sheet = try elements(view)[1]
        func expected() -> NSRect { window.convertToScreen(view.document.convert(view.document.sheetFrames[1], to: nil)) }
        func assertFrame(_ words: String) {
            let frame = sheet.accessibilityFrame(), wanted = expected()
            XCTAssertEqual(frame.minX, wanted.minX, accuracy: 0.5, words)
            XCTAssertEqual(frame.minY, wanted.minY, accuracy: 0.5, words)
            XCTAssertEqual(frame.width, wanted.width, accuracy: 0.5, words)
            XCTAssertEqual(frame.height, wanted.height, accuracy: 0.5, words)
        }
        assertFrame("at first")
        let first = sheet.accessibilityFrame()
        view.contentView.scroll(to: CGPoint(x: 0, y: 150))
        assertFrame("scrolled")
        XCTAssertEqual(sheet.accessibilityFrame().minY, first.minY + 150, accuracy: 0.5, "the screen's y grows upwards")
        view.setMagnification(0.5, centeredAt: .zero)
        assertFrame("zoomed")
        XCTAssertEqual(sheet.accessibilityFrame().width, first.width / 2, accuracy: 0.5)
    }

    func testAPointOnTheScreenFindsItsSheet() throws {
        let (window, view) = makeCanvas(sheets: 4)
        let sheets = try elements(view)
        for index in 0...1 {
            let frame = sheets[index].accessibilityFrame(), point = NSPoint(x: frame.midX, y: frame.midY)
            XCTAssertTrue(view.document.accessibilityHitTest(point) as? SheetAccessibilityElement === sheets[index])
            XCTAssertTrue(window.accessibilityHitTest(point) as? SheetAccessibilityElement === sheets[index], "asked of the window, as assistive apps do")
        }
        let first = sheets[0].accessibilityFrame()
        XCTAssertNil(view.document.accessibilityHitTest(NSPoint(x: first.midX, y: first.minY - 3)) as? SheetAccessibilityElement, "between two sheets")
    }

    /// The live editor covers its sheet, and has nothing to say itself.
    func testAPointOnTheLiveEditorFindsItsSheet() throws {
        final class Container: NSView {
            override func accessibilityParent() -> Any? { (superview as? SheetDocumentView)?.accessibilitySheet(under: self) }
        }
        let (window, view) = makeCanvas(sheets: 4)
        let sheets = try elements(view)
        let container = Container(frame: view.document.sheetFrames[1]), editor = NSView(frame: container.bounds)
        container.addSubview(editor)
        view.document.addSubview(container)
        let frame = sheets[1].accessibilityFrame()
        XCTAssertTrue(window.accessibilityHitTest(NSPoint(x: frame.midX, y: frame.midY)) as? SheetAccessibilityElement === sheets[1])
        XCTAssertEqual(try elements(view).count, 4)
    }

    func testAPressSelectsTheSheetAndBringsItIntoView() throws {
        let (window, view) = makeCanvas(sheets: 6)
        var selected: [(index: Int, point: CGPoint)] = []
        view.document.onSelect = { [weak view] index, point in
            selected.append((index, point))
            view?.document.selection = index
        }
        let sheets = try elements(view)
        XCTAssertTrue(sheets[4].isAccessibilityEnabled())
        XCTAssertFalse(view.uncoveredRect.intersects(view.document.sheetFrames[4]))
        XCTAssertTrue(sheets[4].accessibilityPerformPress())
        XCTAssertEqual(selected.map(\.index), [4])
        XCTAssertLessThan(try XCTUnwrap(selected.first).point.x, 0.5, "of two pages the first")
        XCTAssertTrue(sheets[4].isAccessibilitySelected())
        XCTAssertTrue(view.uncoveredRect.contains(view.document.sheetFrames[4]))
        XCTAssertTrue(window.firstResponder === view.document, "the arrow keys go on from there")

        // The selected one, scrolled away since: it comes back, and its page stays the selected one.
        view.contentView.scroll(to: .zero)
        XCTAssertTrue(sheets[4].accessibilityPerformPress())
        XCTAssertEqual(selected.map(\.index), [4])
        XCTAssertTrue(view.uncoveredRect.contains(view.document.sheetFrames[4]))
    }

    func testNothingIsPressedWhereNobodySelects() throws {
        let (_, view) = makeCanvas(sheets: 2)
        let sheets = try elements(view)
        XCTAssertFalse(sheets[1].isAccessibilityEnabled())
        XCTAssertFalse(sheets[1].accessibilityPerformPress())
    }
}
