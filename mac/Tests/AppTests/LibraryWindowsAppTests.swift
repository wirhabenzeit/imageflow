#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowUI
import XCTest

/// The Welcome and Templates windows, with a user who answers their panels and questions (mac/checks/library-windows.mjs).
@MainActor
final class LibraryWindowsAppTests: AppTestCase {
    private var welcome: WelcomeWindow { delegate.welcome }
    private var library: TemplatesWindow { delegate.library }

    /// The book in the list of the Welcome window.
    private func row(_ folder: URL) -> WelcomeBook? { welcome.state.books.first { $0.folder?.path == folder.path } }
    /// Opens the book and closes it: it is a recent one then.
    private func used(_ folder: URL) async throws {
        try await close(open(folder).document)
        try menus().choose("Window", "Welcome to ImageFlow")
        try await wait(for: "the book in Welcome") { row(folder) != nil }
    }

    func testWelcomeLeadsToTheOtherWindows() async throws {
        try menus().choose("Window", "Welcome to ImageFlow")
        XCTAssertEqual(welcome.window?.isVisible, true)
        XCTAssertEqual(WelcomeState.Command.allCases.map(welcome.state.title), ["New Book…", "Open…", "Templates", "Set Up Sync…"])
        welcome.state.onCommand?(.newBook)
        XCTAssertEqual(delegate.newBooks.window?.isVisible, true)
        welcome.state.onCommand?(.templates)
        XCTAssertEqual(library.window?.isVisible, true)
        welcome.state.onCommand?(.sync)
        XCTAssertEqual([delegate.settings.window?.isVisible, delegate.settings.pane == .sync], [true, true])
        delegate.settings.select(.general)
        welcome.window?.performClose(nil)
        XCTAssertEqual(welcome.window?.isVisible, false)
    }

    func testWelcomeRenamesShowsAndForgetsAClosedBook() async throws {
        let folder = try starterBook("Closed"), user = Answers()
        try await used(folder)
        let book = try XCTUnwrap(row(folder))
        XCTAssertEqual(book.title, "Along the coast")
        XCTAssertTrue(welcome.state.perform(.rename, on: book.id))
        welcome.state.newTitle = "  Winter "
        welcome.state.finishRenaming()
        try await wait(for: "the new title") { row(folder)?.title == "Winter" }
        XCTAssertEqual(try project(of: folder)["title"] as? String, "Winter")
        XCTAssertEqual(controller.books.count, 0, "It was not opened for that")

        await user.whileAsked { XCTAssertTrue(welcome.state.perform(.showInFinder, on: book.id)) }
        XCTAssertEqual(user.handed.map(\.words), [folder.path])
        XCTAssertTrue(try menus().items("File", "Open Recent").contains { $0.title == "Winter" })
        XCTAssertTrue(welcome.state.perform(.remove, on: book.id))
        try await wait(for: "it is off the list") { row(folder) == nil }
        XCTAssertFalse(try menus().items("File", "Open Recent").contains { $0.title == "Winter" })
    }

    func testABookThatIsGoneIsLocatedAndNoOtherIsTakenForIt() async throws {
        let files = FileManager.default, gone = try starterBook("Gone"), other = try starterBook("Other"), copy = folder.appendingPathComponent("Found.imageflow", isDirectory: true), user = Answers()
        try await used(gone)
        let id = try XCTUnwrap(row(gone)?.id)
        try files.copyItem(at: gone, to: copy)
        try files.removeItem(at: gone)
        welcome.showWindow(nil)
        try await wait(for: "the book is missing") { welcome.state.books.first { $0.id == id }?.actions.contains(.locate) == true }
        try await user.whileAsked {
            @MainActor func locate(_ place: URL?) {
                user.places = place.map { [$0] } ?? []
                XCTAssertTrue(welcome.state.perform(.locate, on: id))
            }
            locate(nil)
            try await wait(for: "the panel") { user.openings.count == 1 }
            locate(folder)
            try await wait(for: "the first refusal") { user.alerts.count == 1 }
            locate(other)
            try await wait(for: "the second refusal") { user.alerts.count == 2 }
            locate(copy)
            try await wait(for: "the book where it is now") { row(copy)?.actions.contains(.open) == true }
        }
        XCTAssertEqual(user.alerts, ["This is not an ImageFlow book.", "This is not “Along the coast” but another book."])
        XCTAssertEqual(user.openings.map(\.purpose), Array(repeating: .locateBook, count: 4))
        XCTAssertEqual(user.openings.first?.message, "Where is “Along the coast” now?")
    }

    func testATemplateIsImportedExportedMadeABookOfAndRemoved() async throws {
        let files = FileManager.default, source = folder.appendingPathComponent("Mapped", isDirectory: true), user = Answers()
        try files.copyItem(at: Self.repository.appendingPathComponent("sample/typography/template"), to: source)
        let index = source.appendingPathComponent("index.tsx"), code = try String(contentsOf: index, encoding: .utf8)
        try code.replacingOccurrences(of: "id: 'imageflow-typography',", with: "id: 'app-test-mapped',").replacingOccurrences(of: "label: 'Typography',", with: "label: 'Mapped',")
            .write(to: index, atomically: true, encoding: .utf8)
        try menus().choose("Window", "Templates")
        let state = library.state
        try await wait(for: "the templates", within: 90) { state.templates != nil }
        let before = state.shown.map(\.id)
        XCTAssertFalse(before.contains("app-test-mapped"))

        try await user.whileAsked {
            // Nobody is asked twice, and nothing is imported without a yes.
            user.places = [source]
            user.button = .alertSecondButtonReturn
            state.onImport?(nil)
            try await wait(for: "the import that was refused", within: 60) { !user.alerts.isEmpty && !state.isBusy }
            XCTAssertEqual(state.shown.map(\.id), before)

            user.button = .alertFirstButtonReturn
            state.onImport?(nil)
            try await wait(for: "the import", within: 60) { state.current?.id == "app-test-mapped" && !state.isBusy }
            XCTAssertEqual(user.openings.map(\.purpose), [.importTemplates, .importTemplates])
            XCTAssertEqual(user.openings.map(\.several), [true, true])

            let file = folder.appendingPathComponent("Mapped.imageflow-template")
            user.place = file
            XCTAssertTrue(state.perform(.export, on: "app-test-mapped"))
            try await wait(for: "the exported file") { files.fileExists(atPath: file.path) && !state.isBusy && state.results.first?.words.contains("was exported") == true }
            XCTAssertEqual(user.savings.first?.purpose, .exportTemplate)
            XCTAssertEqual(user.savings.first?.name.hasPrefix("Mapped "), true)

            XCTAssertTrue(state.perform(.newBook, on: "app-test-mapped"))
            XCTAssertEqual([delegate.newBooks.window?.isVisible, delegate.newBooks.state.selected == "app-test-mapped"], [true, true])
            delegate.newBooks.window?.performClose(nil)

            XCTAssertTrue(state.perform(.remove, on: "app-test-mapped"))
            try await wait(for: "it is gone") { !state.shown.contains { $0.id == "app-test-mapped" } }
        }
        XCTAssertEqual(state.shown.map(\.id), before)
        XCTAssertFalse(state.perform(.remove, on: try XCTUnwrap(before.first)), "Those of the app stay")
    }
}
#endif
