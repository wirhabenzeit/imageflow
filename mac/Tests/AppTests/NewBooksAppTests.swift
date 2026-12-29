#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowUI
import XCTest

/// New Book: the picker, the place that is asked for, and the book that is made there and opened (mac/checks/new-books.mjs).
@MainActor
final class NewBooksAppTests: AppTestCase {
    private var picker: NewBookWindow { delegate.newBooks }

    private func openPicker() async throws {
        try menus().choose("File", "New Book…")
        // The first time the templates are loaded.
        try await wait(for: "the templates", within: 90) { picker.state.canCreate }
    }

    func testThePickerListsEveryTemplateThatTheAppShips() async throws {
        try await openPicker()
        let shipped = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/starters/starters.json"))) as? [Any])
        let listed = picker.state.groups.flatMap(\.templates).filter(\.isBuiltIn)
        XCTAssertEqual(listed.count, shipped.count)
        XCTAssertEqual(listed.compactMap(\.unavailable), [])
        picker.state.onCancel?()
        XCTAssertEqual(picker.window?.isVisible, false)
    }

    func testNothingIsMadeWithoutAPlaceOrOverSomethingThatIsThere() async throws {
        try await openPicker()
        let user = Answers(), taken = folder.appendingPathComponent("Taken.imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
        try await user.whileAsked {
            picker.state.create()
            XCTAssertTrue(picker.state.isBusy)
            XCTAssertFalse(picker.windowShouldClose(picker.window!), "The window stays while a book is made")
            try await wait(for: "the cancelled panel") { !picker.state.isBusy }
            XCTAssertEqual([picker.window?.isVisible, picker.state.failure == nil], [true, true])
            user.place = taken
            picker.state.create()
            try await wait(for: "the refusal") { !picker.state.isBusy && picker.state.failure != nil }
        }
        XCTAssertEqual(picker.state.failure, "“Taken.imageflow” already exists there. Choose another name.")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: taken.path), [])
        XCTAssertEqual([controller.books.count, user.savings.count], [0, 2])
        let asked = try XCTUnwrap(user.savings.first)
        XCTAssertEqual([asked.purpose == .newBook, asked.needsFreePlace, asked.name == picker.state.chosen?.bookName], [true, true, true])
    }

    func testABookIsMadeOpenedAndListed() async throws {
        for start in [NewBookState.Start.opening, .empty] {
            try await openPicker()
            // Without its ending, as somebody types it.
            let user = Answers(), name = start == .opening ? "Made" : "Made empty", template = try XCTUnwrap(picker.state.chosen)
            user.place = folder.appendingPathComponent(name)
            picker.state.start = start
            try await user.whileAsked {
                picker.state.create()
                try await wait(for: "the new book", within: 60) { controller.books.first?.book != nil }
            }
            let (document, book) = try await ready(XCTUnwrap(controller.books.first)), made = try XCTUnwrap(document.fileURL)
            XCTAssertEqual(made.path, folder.appendingPathComponent(name + ".imageflow").path)
            XCTAssertEqual([picker.window?.isVisible, delegate.welcome.window?.isVisible], [false, false])
            XCTAssertEqual(book.bookWindow.title, name)
            XCTAssertNil(book.bookWindow.attachedSheet, "Nothing is asked about a template of ImageFlow")
            let project = try project(of: made)
            XCTAssertEqual(project["title"] as? String, name)
            XCTAssertEqual((project["spreads"] as? [Any])?.count, start == .opening ? template.openingSpreads : 0)
            XCTAssertTrue(FileManager.default.fileExists(atPath: made.appendingPathComponent("template/index.tsx").path))
            XCTAssertTrue(delegate.recents.books.contains { $0.folder.path == made.path })
            try await close(document)
        }
    }
}
#endif
