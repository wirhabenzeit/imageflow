// The tests of this folder run in the app (AppLaunchTests.swift). `mac/Package.swift` compiles them too, without the app's own module: there only AppLaunchTests is left, which skips itself.
#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowAppSupport
import ImageFlowLiveEditor
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import XCTest

/// A test in the app. It has a folder of its own among the disposable copies (`--copies` of the test plan), and leaves the app as it was: without books, sheets and windows.
///
/// The app is a check here (QuietChecks.swift): its windows lie behind all others and it is never the active one. A test sends no keys and no clicks, and no command that is not offered, so nothing beeps.
///
/// What a test cannot go on without it throws (`wait`, `XCTUnwrap`). `continueAfterFailure` stays on: XCTest would wait for `tearDown` from within the failed test, which holds the main actor, for ever.
@MainActor
class AppTestCase: XCTestCase {
    private(set) var folder: URL!
    private final class Listener {
        var drawn: [[String]] = [], observation: ObservationToken?
    }
    private var listeners: [ObjectIdentifier: Listener] = [:]

    override func setUp() async throws {
        try XCTSkipUnless(Bundle.main.bundleURL.lastPathComponent == "ImageFlow.app", "Only in the app: the test plan ImageFlowApp of mac/ImageFlow.xcodeproj")
        try XCTSkipUnless(delegate.services.record != nil && QuietChecks.isOn, "Only as a check: IMAGEFLOW_TEST_CONTROL=1, which the test plan sets")
        folder = try Self.copies().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folder = BookPlace.canonical(folder)
    }

    override func tearDown() async throws {
        // Skipped before it began.
        guard let folder else { return }
        for document in controller.books { try await close(document) }
        listeners = [:]
        for window in [delegate.settings.window, delegate.newBooks.window, delegate.library.window, delegate.welcome.window] { window?.close() }
        delegate.settings.select(.general)
        // The next test finds neither an answer of this one nor what it chose.
        record.places = [:]
        record.trash.withLock { $0 = nil }
        preferences.forget()
        for book in delegate.recents.books where book.folder.path.hasPrefix(folder.path + "/") { delegate.recents.remove(book.id) }
        XCTAssertFalse(NSApp.isActive, "The app took the keyboard from somebody")
        XCTAssertEqual(NSApp.windows.filter { $0.isVisible && $0.attachedSheet != nil }.map(\.title), [], "A question is left")
        try FileManager.default.removeItem(at: folder)
    }

    /// In the folder of this copy of the app (TestFolder.swift).
    private static func copies() throws -> URL { try XCTUnwrap((NSApp.delegate as! DocumentAppDelegate).services.launch.copies, "The test plan names a folder for each copy of the app") }

    var delegate: DocumentAppDelegate { NSApp.delegate as! DocumentAppDelegate }
    /// What main.swift put together for this copy of the app, and what the check is told and answers in it.
    var services: AppServices { delegate.services }
    var record: CheckRecord { delegate.services.record! }
    var preferences: PanelPreferences { services.windows.preferences }
    var controller: BookDocumentController { NSDocumentController.shared as! BookDocumentController }

    /// The Trash of a test that has its own user data: a folder in it.
    func trash(in userData: URL) -> @Sendable (URL) throws -> Void {
        let bin = userData.appendingPathComponent("Trash", isDirectory: true)
        return { folder in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: folder, to: bin.appendingPathComponent(folder.lastPathComponent + "-" + UUID().uuidString))
        }
    }

    /// Waits while the app goes on.
    func wait(for what: String, within seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line, until isSo: () async throws -> Bool) async throws {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while try await !isSo() {
            guard ProcessInfo.processInfo.systemUptime < end else {
                XCTFail("Not within \(Int(seconds)) s: " + what, file: file, line: line)
                throw NotInTime(what: what)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    struct NotInTime: Error { let what: String }

    // MARK: Books

    static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL

    /// The starter book with the photos it lists (desktop/sample-book.mjs), made once for all tests of this copy of the app. Its photos are 1500 pixels wide, still more than a preview,
    /// and not 6000: each book that is opened reads and decodes all of them.
    private static let leanStarter = Result {
        let files = FileManager.default, sample = repository.appendingPathComponent("sample"), book = try copies().appendingPathComponent("starter", isDirectory: true)
        try files.createDirectory(at: book.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: sample.appendingPathComponent("starter"), to: book)
        let photos = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: book.appendingPathComponent("photos.json"))) as? [String: [String: Any]])
        for path in photos.values.compactMap({ $0["path"] as? String }) where !files.fileExists(atPath: book.appendingPathComponent(path).path) {
            let target = book.appendingPathComponent(path)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try shrink(sample.appendingPathComponent("shared").appendingPathComponent(path), to: target)
        }
        return book
    }
    private static func shrink(_ photo: URL, to target: URL) throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(photo as CFURL, nil))
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1500] as [CFString: Any]
        let image = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)), made = try XCTUnwrap(CGImageDestinationCreateWithURL(target as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(made, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(made) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// The sheets that a test finds in the starter book, or nil for all 17. Every window draws a preview of each, which is most of what these tests wait for:
    /// a class names those it is about, and asks for all of them only where their number matters.
    class var sheets: Set<String>? { ["title", "contents", "coast", "notebook", "weather", "closing"] }

    /// A copy of the starter book with `sheets`. `change`: of its project.json. `isLegacy`: as ImageFlow 1.1 has it, so that the first edit asks.
    func starterBook(_ name: String = "Book", isLegacy: Bool = false, change: (inout [String: Any]) -> Void = { _ in }) throws -> URL {
        let book = folder.appendingPathComponent(name + ".imageflow", isDirectory: true)
        try FileManager.default.copyItem(at: Self.leanStarter.get(), to: book)
        var project = try self.project(of: book)
        if let sheets = Self.sheets {
            let spreads = try XCTUnwrap(project["spreads"] as? [[String: Any]]).filter { sheets.contains($0["id"] as? String ?? "") }
            XCTAssertEqual(spreads.count, sheets.count, "The starter book has other sheets than the tests are about")
            project["spreads"] = spreads
        }
        change(&project)
        // As every book has it that ImageFlow has written.
        project["bookId"] = UUID().uuidString.lowercased()
        try JSONSerialization.data(withJSONObject: project, options: .prettyPrinted).write(to: book.appendingPathComponent("project.json"))
        if !isLegacy { try convert(book) }
        return book
    }
    /// A book of formats 1 to 7 in format 8, before it is opened: its first edit asks nothing.
    func convert(_ book: URL) throws {
        let converted = try XCTUnwrap(LegacyConversion.files(project: Array(Data(contentsOf: book.appendingPathComponent("project.json"))), photos: Array(Data(contentsOf: book.appendingPathComponent("photos.json")))))
        try Data(converted.project).write(to: book.appendingPathComponent("project.json"))
        try Data(converted.photos).write(to: book.appendingPathComponent("photos.json"))
    }
    func project(of book: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: book.appendingPathComponent("project.json"))) as? [String: Any])
    }

    /// Where a photo, text or file is by its entry: its path in the book, or the name of a linked one.
    func place(_ entry: Any?) -> String? {
        let fields = entry as? [String: Any]
        return entry as? String ?? fields?["path"] as? String ?? (fields?["linked"] as? [String: Any])?["name"] as? String
    }

    /// Where a linked file is missing from when it is put there, and back when it is put back: one that is only moved is followed.
    func trash() throws -> URL {
        let place = folder.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return place
    }

    /// Opens a book as the Finder does, and waits until it can be edited.
    @discardableResult
    func open(_ folder: URL) async throws -> (document: BookDocument, book: BookWindowController) {
        let document: NSDocument? = try await withCheckedThrowingContinuation { answer in
            controller.openDocument(withContentsOf: folder, display: true) { document, _, error in
                if let error { answer.resume(throwing: error) } else { answer.resume(returning: document) }
            }
        }
        return try await ready(XCTUnwrap(document as? BookDocument))
    }
    @discardableResult
    func ready(_ document: BookDocument) async throws -> (document: BookDocument, book: BookWindowController) {
        let book = try XCTUnwrap(document.book)
        listen(to: book)
        // Its photos and texts come after its sheets, and the strip has them a moment after they were read.
        try await wait(for: "the book can be edited", within: 60) { book.allows(.newSpread) && book.assets == book.assetStrip.model.state }
        return (document, book)
    }
    /// Which sheets looked different each time the book was drawn since it was opened here, or `all`; not where none did.
    func drawings(of book: BookWindowController) -> [[String]] { listeners[ObjectIdentifier(book)]?.drawn ?? [] }
    private func listen(to book: BookWindowController) {
        guard listeners[ObjectIdentifier(book)] == nil else { return }
        let listener = Listener()
        listener.observation = book.editing.observe { [weak listener, weak book] event in
            // What the window opens with is no drawing anew.
            guard case .drawn(let drawing) = event, book?.workspace.sheets != nil else { return }
            let sheets = drawing.redraw?.sorted() ?? ["all"]
            if !sheets.isEmpty { listener?.drawn.append(sheets) }
        }
        listeners[ObjectIdentifier(book)] = listener
    }
    /// As ⌘W does.
    func close(_ document: BookDocument) async throws {
        document.book?.bookWindow.performClose(nil)
        try await wait(for: "the book is closed") { !controller.books.contains { $0 === document } }
    }
    func save(_ document: BookDocument) async throws {
        let problem: (any Error)? = await withCheckedContinuation { answer in
            document.save(to: document.fileURL!, ofType: document.fileType!, for: .saveOperation) { answer.resume(returning: $0) }
        }
        if let problem { throw problem }
    }

    /// The page answers nothing for two seconds.
    func holdPage(_ book: BookWindowController) async throws {
        _ = try await book.engine.evaluate(XCTUnwrap(book.browser), "(setTimeout(() => { for (const end = Date.now() + 2000; Date.now() < end;); }, 0), 'true')")
    }

    /// The menu bar as `window` has it, or the app without one.
    func menus(_ window: NSWindow? = nil) -> MenuBar { MenuBar(window: window) }
}

/// The menu bar. An app in the background has no key window, by which AppKit finds whom a command is for: here the window is named, and asked in the order in which AppKit does.
@MainActor
struct MenuBar {
    let window: NSWindow?

    var titles: [String] { NSApp.mainMenu?.items.compactMap { $0.submenu?.title } ?? [] }
    func items(_ path: String...) throws -> [NSMenuItem] { try items(path) }
    private func items(_ path: [String]) throws -> [NSMenuItem] {
        var menu = NSApp.mainMenu
        for title in path { menu = try XCTUnwrap(menu?.items.first { ($0.submenu?.title ?? $0.title) == title }?.submenu, "No menu " + path.joined(separator: " › ")) }
        guard let menu else { return [] }
        menu.delegate?.menuNeedsUpdate?(menu)
        // The validation gives some of them their titles.
        for item in menu.items where item.submenu == nil { _ = isOffered(item) }
        return menu.items
    }
    /// By its titles, from the menu bar down.
    func item(_ path: String...) throws -> NSMenuItem { try item(path) }
    private func item(_ path: [String]) throws -> NSMenuItem {
        let items = try items(Array(path.dropLast()))
        return try XCTUnwrap(items.first { $0.title == path.last && !$0.isSeparatorItem }, path.joined(separator: " › ") + " is not among: " + items.map(\.title).joined(separator: ", "))
    }
    func offers(_ path: String...) throws -> Bool { isOffered(try item(path)) }
    /// As a click does.
    func choose(_ path: String...) throws { try choose(item(path)) }
    func choose(_ item: NSMenuItem) throws {
        let action = try XCTUnwrap(item.action), target = try XCTUnwrap(target(of: item), "Nobody takes " + item.title)
        guard isOffered(item) else { throw IsOff(title: item.title) }
        XCTAssertTrue(NSApp.sendAction(action, to: target, from: item), item.title)
    }
    struct IsOff: Error { let title: String }
    /// Undo and Redo have the titles of what they are about.
    func undo() throws -> NSMenuItem { try XCTUnwrap(items("Edit").first { $0.action == #selector(BookDocumentWindow.undoBook(_:)) }) }

    func isOffered(_ item: NSMenuItem) -> Bool {
        guard let target = target(of: item) else { return false }
        if let target = target as? NSMenuItemValidation { return target.validateMenuItem(item) }
        return (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
    }
    func target(of item: NSMenuItem) -> AnyObject? {
        guard let action = item.action else { return nil }
        if let target = item.target { return target }
        var next: NSResponder? = window.map { $0.firstResponder ?? $0 }
        while let one = next {
            if one.responds(to: action) { return one }
            if let other = one.supplementalTarget(forAction: action, sender: item) { return other as AnyObject }
            next = one.nextResponder
        }
        let others: [AnyObject?] = [window?.windowController, window?.windowController?.document as AnyObject?, NSDocumentController.shared, NSApp, NSApp.delegate]
        return others.compactMap(\.self).first { $0.responds(to: action) }
    }

    /// "⇧⌘S"; "" for none.
    func shortcut(_ path: String) throws -> String {
        let item = try item(path.components(separatedBy: " › "))
        guard !item.keyEquivalent.isEmpty else { return "" }
        let names = ["\u{F700}": "↑", "\u{F701}": "↓"], isShifted = item.keyEquivalent != item.keyEquivalent.lowercased()
        let keys: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return keys.filter { item.keyEquivalentModifierMask.contains($0.0) || $0.0 == .shift && isShifted }.map(\.1).joined() + (names[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
    }
}

/// Answers for the user, and keeps what was asked: for the ports of the app (`AppPorts.withOverrides`).
@MainActor
final class Answers {
    var places: [URL] = [], place: URL?, button = NSApplication.ModalResponse.alertFirstButtonReturn
    private(set) var openings: [AppPorts.Opening] = [], savings: [AppPorts.Saving] = [], handed: [AppPorts.Handing] = [], alerts: [String] = [], printed: [AppPorts.Printing] = []
    /// How a print ends: nothing is ever printed.
    var printing = AppPorts.Printed.printed
    /// Whether macOS would show notifications, whether it was asked to ask, and those that it was given.
    var allowsNotices = false
    private(set) var askedForNotices: [Bool] = [], notices: [WorkNotice] = [], noticeIDs: [String] = []

    /// Runs `body` with these answers. It waits for what it starts.
    func whileAsked<Result>(_ body: @MainActor () async throws -> Result) async rethrows -> Result {
        try await (NSApp.delegate as! DocumentAppDelegate).services.ports.withOverrides({ ports in
            ports.chooseFolder = { [self] asked, _, answer in
                openings.append(asked)
                answer(places.isEmpty ? nil : places)
            }
            ports.chooseSavePlace = { [self] asked, _, answer in
                savings.append(asked)
                answer(place)
            }
            ports.openOutside = { [self] in
                handed.append($0)
                return true
            }
            ports.presentAlert = { [self] alert, _, answer in
                alerts.append(alert.messageText)
                answer(button)
            }
            ports.showNews = { [self] alert, _ in alerts.append(alert.messageText) }
            ports.print = { [self] asked, _, ended in
                printed.append(asked)
                ended(printing)
            }
            ports.mayNotify = { [self] asks, answer in
                askedForNotices.append(asks)
                answer(allowsNotices)
            }
            ports.notify = { [self] in
                noticeIDs.append($0)
                notices.append($1)
            }
        }, body)
    }
}

extension AppTestCase {
    /// Runs `body` for a user who wants notifications and is in another app, with every job a long one.
    func away(_ answers: Answers, _ body: @MainActor (WorkNotices) async throws -> Void) async throws {
        let services = (NSApp.delegate as! DocumentAppDelegate).services, notices = services.windows.notices, before = (notices.now, notices.isInFront, notices.settles)
        var clock = Date()
        (notices.now, notices.isInFront, notices.settles) = ({ clock += 90; return clock }, { false }, .milliseconds(50))
        try services.settings.set(notifiesOfLongWork: true)
        defer {
            (notices.now, notices.isInFront, notices.settles) = before
            try? services.settings.set(notifiesOfLongWork: false)
        }
        try await answers.whileAsked { try await body(notices) }
    }
    /// Answers the question before a print, once it is there.
    func answer(_ prints: Bool, toPrintIn book: BookWindowController, _ choose: (ProofOptionsState) -> Void = { _ in }) async throws {
        func question() -> ProofOptionsState? { book.bookWindow.attachedSheet?.sheetState(ProofOptionsState.self) }
        try await wait(for: "the question before the print") { question() != nil }
        let state = try XCTUnwrap(question())
        choose(state)
        state.answer(prints)
    }
}

/// What the sidebar tells the window, for the sheet at this place of the book.
extension BookWindowController {
    fileprivate func sheet(at index: Int) -> String { workspace.sheet(at: index) ?? "none" }
    func choose(_ index: Int) { sidebar.model.onSelect?(sheet(at: index)) }
    func ask(_ command: SpreadCommand, _ index: Int) { sidebar.model.onCommand?(command, workspace.sheets?.ids.isEmpty == true ? [] : [sheet(at: index)]) }
}

/// What the tests ask of the live editor and of the previews, whose owners the window has.
extension BookWindowController {
    var active: Int? { editorBridge.activeIndex }
    var pending: Int? { editorBridge.pending }
    var requested: Int { workspace.requestedIndex ?? 0 }
    var browser: NSView? { editorBridge.browser }
    var editorContainer: EditorContainerView? { editorBridge.editorContainer }
    var editorShowsSheet: Bool { editorBridge.editorShowsSheet }
    var page: PageChannel? { editorBridge.page }
    var pageMenu: PageMenu { editorBridge.pageMenu }
    var pageEditing: PageEditing? { editorBridge.pageEditing }
    var pageTyping: Bool { editorBridge.pageTyping }
    var pageHasEdits: Bool { editorBridge.pageHasEdits }
    var pageUnconfirmed: String? { editorBridge.pageUnconfirmed }
    var pageHasEditor: Bool { editorBridge.pageHasEditor }
    var pageNote: String { editorBridge.pageNote }
    var editBarState: EditBarState { editorBridge.editBarState }
    var livePlaces: [String: SheetPlaces] { editorBridge.livePlaces }
    var selectedPage: PageSide? { workspace.requestedPage }
    var selectedSpread: String? { workspace.requestedSheetID }
    var previewTask: Task<Void, Never>? { previews.previewTask }
    var previewPass: PreviewPass? { previews.previewPass }
    var renderingLayoutKey: String? { previews.renderingLayoutKey }

    func goToSheet(_ index: Int) { goToSheet(sheet(at: index)) }
    func select(_ index: Int) { editorBridge.select(sheet(at: index)) }
    func select(_ index: Int, side: PageSide?) { editorBridge.select(sheet(at: index), side: side) }
    func select(_ index: Int, at point: CGPoint) { editorBridge.select(sheet(at: index), at: point) }
    func choosePage(_ side: PageSide) { editorBridge.choosePage(side) }
    func setEditorVisible(_ view: NSView, _ visible: Bool) { editorBridge.setEditorVisible(view, visible) }
    func expectedEditorFrame(for index: Int) -> NSRect { editorBridge.expectedEditorFrame(for: index) }
    func performEditBarAction(_ command: EditBarCommand) { editorBridge.performEditBarAction(command) }
    func previewFile(_ index: Int) -> URL { previews.previewFile(index) }
    func beginPreviewPass(_ urls: [String], first: Int, refreshing: Set<Int>? = nil) { previews.beginPreviewPass(urls, first: first, refreshing: refreshing) }
}
#endif
