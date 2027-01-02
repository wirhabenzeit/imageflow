#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowPictures
@testable import ImageFlowPhotosLibrary
import ImageFlowUI
import UniformTypeIdentifiers
import XCTest

/// Photos, texts and files that come into a book: from files, which are copied or linked, from Apple Photos and from Lightroom Classic; and originals that were moved
/// (mac/checks/import-files.mjs, mac/checks/import-library.mjs).
///
/// Photos is the stand-in of every check (FakePhotosLibrary), and Lightroom's plugin is played by `LightroomStandIn`. No panel is opened, nor the system's photo picker: the tests hand over
/// what these would.
@MainActor
final class ImportAssetsAppTests: AppTestCase {
    private var lightroom: LightroomStandIn?

    override func tearDown() async throws {
        defer { FakePhotosLibrary.leave() }
        await lightroom?.quit()
        lightroom = nil
        try await super.tearDown()
    }

    // MARK: Files

    func testFilesAreCopiedIntoTheBook() async throws {
        let (folder, _, book) = try await openBook(), before = try listed(folder), files = try originals()
        let words = try await outcome(book) { book.assetOperations.importFiles(paths: [files.cove, files.notes, files.summit, files.track, files.day, files.damaged, files.letter].map(\.path), mode: .copy) }
        XCTAssertTrue(words.hasPrefix("Imported 2 photos, 2 texts and 1 file"), words)
        try await settled(book)
        let added = try listed(folder).filter { before[$0.key] == nil }
        // The ID is in the name of each copy, and what no path of the book may have is not.
        XCTAssertEqual(added.values.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: "^(ph|tx|fl)-[a-f0-9-]{12}-", with: "", options: .regularExpression) }.sorted(),
                       ["a.gpx", "cove é-.jpg", "day.md", "field-notes.md", "summit.png"].sorted())
        try await states(book, added.keys, .available)
        let summit = try XCTUnwrap(added.first { $0.value.hasSuffix("summit.png") })
        XCTAssertTrue(summit.value.hasPrefix("photos/"), "A copy is named by its place in the book: " + summit.value)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(summit.value)), try Data(contentsOf: files.summit))
        XCTAssertEqual(book.editing.undoLabel, "Import assets")

        // What the book has, and what it cannot take, changes nothing.
        let number = await book.editing.session.current.number
        let again = try await outcome(book) { book.assetOperations.importFiles(paths: [files.cove.path, files.track.path], mode: .copy) }
        XCTAssertTrue(again.contains("already in this book"), again)
        _ = try await outcome(book) { book.assetOperations.importFiles(paths: [files.letter.path], mode: .copy) }
        let after = await book.editing.session.current.number
        XCTAssertEqual(after, number)
        XCTAssertEqual(try listed(folder).count, before.count + 5)
    }

    func testFilesDroppedWithOptionStayWhereTheyAre() async throws {
        let (folder, _, book) = try await openBook(), before = try listed(folder), files = try originals()
        XCTAssertEqual(book.assets?.importMode, .copy)
        let words = try await outcome(book) { book.assetStrip.performFileDrop([files.far, files.farther, files.day, files.other], optionHeld: true) }
        XCTAssertTrue(words.hasPrefix("Imported 2 photos, 1 text and 1 file"), words)
        try await settled(book)
        let added = try listed(folder).filter { before[$0.key] == nil }
        XCTAssertEqual(Set(added.values), Set([files.far, files.farther, files.day, files.other].map(\.lastPathComponent)), "A link has the name of the original")
        try await states(book, added.keys, .available)
        XCTAssertEqual(added.keys.compactMap { provider(book, $0) }, Array(repeating: .linked, count: 4))
        // The book keeps a copy of what is no photo, for where the original cannot be had.
        try await wait(for: "the copies in mirror/") { Self.files(in: folder.appendingPathComponent("mirror")).filter { $0.hasSuffix(".md") || $0.hasSuffix(".gpx") }.count == 2 }

        // The setting of the book, for what is imported without Option.
        let menu = menus(book.bookWindow)
        XCTAssertEqual(try menu.item("Assets", "Copy Imported Files into Book").state, .on)
        try menu.choose("Assets", "Copy Imported Files into Book")
        try await wait(for: "the book links what it gets") { book.assets?.importMode == .link }
        XCTAssertEqual(try menu.item("Assets", "Copy Imported Files into Book").state, .off)
        XCTAssertEqual(book.editing.undoLabel, "Import policy changed")
        _ = try await outcome(book) { book.assetStrip.performFileDrop([files.cove], optionHeld: false) }
        try await settled(book)
        XCTAssertTrue(try listed(folder).values.contains(files.cove.lastPathComponent))
    }

    func testUndoTakesAnImportAwayWithItsFactsAndLeavesTheCopies() async throws {
        let one = FakePhotosLibrary.Asset.made(1), photos = try FakePhotosLibrary.use([one])
        let (folder, _, book) = try await openBook(), start = try lists(folder), before = try listed(folder), files = try originals()
        _ = try await outcome(book) { book.assetOperations.importFiles(paths: [files.summit, files.notes].map(\.path), mode: .copy) }
        _ = try await outcome(book) { book.assetOperations.importFiles(paths: [files.far, files.other].map(\.path), mode: .link) }
        // A photo that was dragged out of Photos comes as a small file inside its library, and is linked there.
        let inside = self.folder.appendingPathComponent("Photos Library.photoslibrary/resources/derivatives/1.jpeg").path
        let words = try await outcome(book) { book.assetOperations.changeSources { try await $0.importFiles([inside], mode: .copy, dragged: [DraggedPhoto(local: one.local, file: inside, isImage: true)]).words } }
        XCTAssertEqual(words, "Imported 1 photo.")
        try await settled(book)
        let entries = try manifest(folder, "photos.json"), dragged = try XCTUnwrap(entries.first { ($0.value as? [String: Any])?["photos"] != nil })
        XCTAssertEqual(dragged.value as? NSDictionary, ["photos": ["cloud": one.cloud, "name": "ph1.HEIC"]])
        // A file from inside the library that no drag names is refused.
        let refusals = book.editing.refusals.count
        book.assetOperations.importFiles(paths: [inside], mode: .copy)
        await book.editing.whenDone()
        XCTAssertEqual(book.editing.refusals.count, refusals + 1)
        XCTAssertTrue(book.editing.refusals.words.contains("Drag it from the Photos app instead"), book.editing.refusals.words)

        let added = try listed(folder).filter { before[$0.key] == nil }.keys, pictures = added.filter { entries[$0] != nil }
        XCTAssertEqual([added.count, pictures.count], [5, 3])
        try await wait(for: "the facts") { pictures.allSatisfy(self.facts(folder).keys.contains) }
        let imported = try lists(folder), stored = Self.files(in: folder.appendingPathComponent("photos"))
        for _ in 0..<3 { try await step(book) { $0.undo() } }
        XCTAssertEqual(try manifest(folder, "photos.json") as NSDictionary, try JSONSerialization.jsonObject(with: Data(start[1].utf8)) as? NSDictionary)
        XCTAssertEqual(try listed(folder), before)
        try await wait(for: "no facts of what left") { !pictures.contains(where: self.facts(folder).keys.contains) }
        XCTAssertEqual(Self.files(in: folder.appendingPathComponent("photos")), stored, "The copies stay, for Redo")
        for _ in 0..<3 { try await step(book) { $0.redo() } }
        XCTAssertEqual(try lists(folder), imported)
        try await states(book, added, .available)
        try await wait(for: "the facts again") { pictures.allSatisfy(self.facts(folder).keys.contains) }
        XCTAssertEqual(photos.imageRequests.filter { $0 == one.local }.count, 1, "The picture was fetched once")
    }

    // MARK: Originals that were moved

    func testMovedOriginalsAreFoundAgain() async throws {
        let (folder, _, book) = try await openBook(), before = try listed(folder), files = try originals(), manager = FileManager.default
        _ = try await outcome(book) { book.assetOperations.importFiles(paths: [files.far, files.farther, files.day, files.other].map(\.path), mode: .link) }
        try await settled(book)
        let added = try listed(folder).filter { before[$0.key] == nil }
        func id(_ file: URL) throws -> String { try XCTUnwrap(added.first { $0.value == file.lastPathComponent }?.key) }
        let far = try id(files.far), farther = try id(files.farther), day = try id(files.day), track = try id(files.other)
        try await states(book, added.keys, .available)
        XCTAssertEqual(repairs(book), [false, false, false], "Nothing is missing")

        let moved = self.folder.appendingPathComponent("moved/deep")
        try manager.createDirectory(at: moved, withIntermediateDirectories: true)
        // A file that is moved on its disk is followed, and nothing is said.
        let start = try lists(folder), near = self.folder.appendingPathComponent("moved/near.jpg")
        try manager.moveItem(at: files.far, to: near)
        try await wait(for: "the moved photo") { book.showAssets(); return self.source(book, far)?.path == near.path && self.source(book, far)?.state == .available }
        XCTAssertEqual(try lists(folder), start, "Where it is is no matter of the book")
        try manager.moveItem(at: near, to: files.far)
        try await wait(for: "the photo in its old place") { book.showAssets(); return self.source(book, far)?.path == files.far.path }

        // As on another disk: the files there are other ones.
        for file in [files.far, files.farther, files.day, files.other] {
            try manager.copyItem(at: file, to: moved.appendingPathComponent(file.lastPathComponent))
            try manager.removeItem(at: file)
        }
        try await states(book, added.keys, .missing)
        book.assetStrip.model.setTab(.photo)
        book.assetStrip.select(ids: [far], chooses: true)
        let menu = book.assetStrip.contextMenu()?.items.map(\.title) ?? []
        XCTAssertTrue(menu.contains("Locate…") && menu.contains("Locate Folder…"), menu.joined(separator: ", "))
        XCTAssertEqual(repairs(book), [true, true, true])

        let undo = book.editing.undoLabel
        let located = try await outcome(book) { book.assetOperations.locateAsset("photo:" + far, at: moved.appendingPathComponent("far.jpg").path) }
        XCTAssertEqual(located, "Located far.jpg.")
        try await settled(book)
        try await states(book, [far], .available)
        XCTAssertEqual(source(book, far)?.path, moved.appendingPathComponent("far.jpg").path)
        let refusals = book.editing.refusals.count
        book.assetOperations.locateAsset("photo:" + farther, at: moved.appendingPathComponent("day.md").path)
        await book.editing.whenDone()
        XCTAssertEqual(book.editing.refusals.count, refusals + 1, "A text is no photo")

        // One name twice, with the same bytes: the user has to say which.
        let twin = self.folder.appendingPathComponent("moved/twin")
        try manager.createDirectory(at: twin, withIntermediateDirectories: true)
        try manager.copyItem(at: moved.appendingPathComponent("farther.jpg"), to: twin.appendingPathComponent("farther.jpg"))
        let two = try await outcome(book) { book.assetOperations.locateMissing(in: self.folder.appendingPathComponent("moved").path) }
        XCTAssertEqual(two, "2 assets located. Multiple matches need Locate… for: farther.jpg")
        try manager.removeItem(at: twin)
        let last = try await outcome(book) { book.assetOperations.locateMissing(in: self.folder.appendingPathComponent("moved").path) }
        XCTAssertEqual(last, "1 asset located.")
        try await settled(book)
        try await states(book, [farther, day, track], .available)
        XCTAssertEqual(book.editing.undoLabel, undo, "It is no step of Undo")
        // Undo takes back the import before, and not where the originals are.
        try await step(book) { $0.undo() }
        XCTAssertEqual(try listed(folder), before)
        try await step(book) { $0.redo() }
        try await states(book, added.keys, .available)
        XCTAssertEqual(source(book, far)?.path, moved.appendingPathComponent("far.jpg").path)

        // Only a parameter file is gone, while a photo is selected, and it comes back.
        let away = try trash().appendingPathComponent("b.gpx")
        try manager.moveItem(at: moved.appendingPathComponent("b.gpx"), to: away)
        try await states(book, [track], .missing)
        XCTAssertEqual(repairs(book), [true, true, false])
        try manager.moveItem(at: away, to: moved.appendingPathComponent("b.gpx"))
        book.assetOperations.retrySources()
        try await states(book, [track], .available)
    }

    // MARK: Lightroom Classic

    func testLightroomIsAskedForItsSelection() async throws {
        let (folder, _, book) = try await openBook(), start = try lists(folder), before = Set(try manifest(folder, "photos.json").keys)
        book.assetOperations.importSelectedFromLightroom()
        try await answer(book, "Lightroom Classic is not connected", with: "Cancel")
        let lightroom = try await connected(book, photos: 4)
        book.assetOperations.importSelectedFromLightroom()
        try await answer(book, "No photos are selected in Lightroom Classic", with: "Cancel")
        lightroom.selection = [lightroom.uuid(0), lightroom.uuid(1)]
        book.assetOperations.importSelectedFromLightroom()
        try await answer(book, "Import 2 photos selected in Lightroom Classic?", with: "Cancel")
        try await settled(book)
        XCTAssertEqual(try lists(folder), start)

        let heard = drawings(of: book).count
        book.assetOperations.importSelectedFromLightroom()
        try await answer(book, "Import 2 photos", with: "Import")
        XCTAssertEqual(book.statusText, "Imported 2 photos.")
        try await settled(book)
        let first = try await there(book, folder, 2, besides: before)
        XCTAssertEqual(Array(drawings(of: book)[heard...]), [], "No sheet shows the new pictures")
        let entries = try manifest(folder, "photos.json")
        XCTAssertEqual(Set(first.compactMap { entries[$0] as? NSDictionary }), Set([0, 1].map { ["lightroom": ["catalog": lightroom.catalog, "uuid": lightroom.uuid($0), "name": "DSC_000\($0).ARW"]] as NSDictionary }))
        for id in first { XCTAssertNotNil(id.range(of: "^ph-[0-9a-f]{8}-[0-9a-f]{3}$", options: .regularExpression), id) }
        XCTAssertEqual(book.editing.undoLabel, "Import assets")
        let sheets = try lists(folder)[0]
        XCTAssertFalse(first.contains(where: sheets.contains), "They are in no box")

        lightroom.selection = [lightroom.uuid(1), lightroom.uuid(2)]
        book.assetOperations.importSelectedFromLightroom()
        try await answer(book, "Import 2 photos", with: "Import")
        XCTAssertEqual(book.statusText, "Imported 1 photo; 1 file is already in this book.")
        try await settled(book)
        let all = try await there(book, folder, 3, besides: before)
        let number = await book.editing.session.current.number
        book.assetOperations.importSelectedFromLightroom()
        try await answer(book, "Import 2 photos", with: "Import")
        XCTAssertEqual(book.statusText, "2 files are already in this book; nothing new to import.")
        let after = await book.editing.session.current.number
        XCTAssertEqual(after, number, "And no step of Undo")

        for (count, isUndo) in [(2, true), (0, true), (2, false), (3, false)] {
            try await step(book) { isUndo ? $0.undo() : $0.redo() }
            XCTAssertEqual(Set(try manifest(folder, "photos.json").keys).subtracting(before).count, count)
            try await wait(for: "the strip with \(count) of them") {
                book.showAssets()
                return book.assets?.photos.filter { all.contains($0.source) }.count == count
            }
        }
        try await there(book, folder, 3, besides: before)
        XCTAssertEqual(lightroom.fetched.sorted(), [0, 1, 2].map(lightroom.uuid), "Each picture was fetched once")

        // Send to ImageFlow, in Lightroom, adds what is new. Refresh fetches its picture again.
        try await lightroom.send([lightroom.uuid(3), lightroom.uuid(0)])
        let sent = try await there(book, folder, 4, besides: before)
        book.assetStrip.model.setTab(.photo)
        book.assetStrip.select(ids: Array(sent.subtracting(all)), chooses: true)
        try fire("Refresh from Lightroom Classic", book)
        try await wait(for: "its picture once more") { lightroom.fetched.filter { $0 == lightroom.uuid(3) }.count == 2 }
        XCTAssertEqual(book.editing.refusals.count, 0)

        // Show in Lightroom Classic selects it there.
        try fire("Show in Lightroom Classic", book)
        try await wait(for: "the selection in Lightroom") { lightroom.selection == [lightroom.uuid(3)] }
    }

    // MARK: Apple Photos

    func testPhotosThatWerePickedAreLinked() async throws {
        let picked = [1, 2].map(FakePhotosLibrary.Asset.made), photos = try FakePhotosLibrary.use(picked)
        let (folder, _, book) = try await openBook(), before = Set(try manifest(folder, "photos.json").keys)
        book.assetOperations.importPicked(picked.map(\.local) + ["NO-SUCH-PHOTO/L0/001"])
        await book.editing.whenDone()
        XCTAssertEqual(book.statusText, "Imported 2 photos.")
        try await settled(book)
        let added = try await there(book, folder, 2, besides: before), entries = try manifest(folder, "photos.json")
        XCTAssertEqual(Set(added.compactMap { entries[$0] as? NSDictionary }), Set(picked.map { ["photos": ["cloud": $0.cloud, "name": $0.filename!]] as NSDictionary }))
        try await wait(for: "the facts") { added.allSatisfy { self.facts(folder)[$0]?["revisions"] != nil } }
        XCTAssertEqual(Set(added.compactMap { facts(folder)[$0]?["digest"] as? String }).count, 2)
        XCTAssertEqual(photos.imageRequests.filter(picked.map(\.local).contains).sorted(), picked.map(\.local), "Each picture is asked for once")

        book.assetOperations.importPicked(["NO-SUCH-PHOTO/L0/001"])
        try await answer(book, "Only still photos can be linked from Photos.", with: "Cancel")
        // Its app shows one photo at a time.
        book.assetStrip.model.setTab(.photo)
        book.assetStrip.select(ids: Array(added), chooses: true)
        try fire("Show in Photos", book)
        try await wait(for: "the address of one of them") { self.record.handed.last?.hasPrefix("photos") == true }
        XCTAssertEqual(try Set(manifest(folder, "photos.json").keys), before.union(added))
    }

    func testAccessToPhotosIsAskedForAndSaidWhereItIsRefused() async throws {
        let one = FakePhotosLibrary.Asset.made(1), photos = try FakePhotosLibrary.use([one])
        let (folder, _, book) = try await openBook(), before = Set(try manifest(folder, "photos.json").keys)
        book.assetOperations.importPicked([one.local])
        await book.editing.whenDone()
        try await settled(book)
        let id = try await XCTUnwrapFirst(there(book, folder, 1, besides: before))

        // Taken away in System Settings: the strip says so, the picture stays, and nothing can be imported.
        photos.setStatus("denied")
        try await states(book, [id], .denied)
        XCTAssertNotNil(book.assets?.photos.first { $0.source == id }?.thumbnailPath)
        XCTAssertEqual(book.assets?.photos.first { $0.source == id }?.repairs, [.allow])
        book.assetOperations.importFromPhotos()
        try await answer(book, "ImageFlow may not read the Photos library, so it cannot link photos from it.", with: "Cancel")
        book.assetOperations.importPicked([one.local])
        try await answer(book, "Photos", with: "Cancel")
        book.assetStrip.model.setTab(.photo)
        book.assetStrip.select(ids: [id], chooses: true)
        try fire("Allow Access to Photos…", book)
        try await answer(book, "Allow ImageFlow to read your Photos library", with: "Cancel")
        photos.setStatus("restricted")
        book.assetOperations.allowPhotosAccess()
        try await answer(book, "Access to the Photos library is restricted on this Mac.", with: "Cancel")
        photos.setStatus("unsupported-build")
        book.assetOperations.allowPhotosAccess()
        try await answer(book, "This build of ImageFlow cannot read the Photos library.", with: "Cancel")

        // Not asked yet: the system asks, and the book has its photo again.
        let asked = photos.requestAccessCalls, fetched = photos.imageRequests.count
        photos.setStatus("notDetermined")
        book.assetOperations.allowPhotosAccess()
        try await states(book, [id], .available)
        XCTAssertEqual(photos.status, "authorized")
        XCTAssertGreaterThan(photos.requestAccessCalls, asked)
        XCTAssertEqual(photos.imageRequests.count, fetched, "Nothing is fetched for it")
    }
}

@MainActor
private extension ImportAssetsAppTests {
    struct Originals { let cove, summit, far, farther, notes, day, track, other, damaged, letter: URL }

    /// Files outside the book, as the user has them.
    func originals() throws -> Originals {
        let place = folder.appendingPathComponent("originals")
        try FileManager.default.createDirectory(at: place.appendingPathComponent("vault/.obsidian"), withIntermediateDirectories: true)
        func put(_ name: String, _ contents: Data) throws -> URL {
            let file = place.appendingPathComponent(name)
            try contents.write(to: file)
            return file
        }
        func track(_ name: String) throws -> URL {
            try put(name, Data(#"<gpx version="1.1"><trk><name>\#(name)</name><trkseg><trkpt lat="1" lon="2"/><trkpt lat="1.1" lon="2.1"/></trkseg></trk></gpx>"#.utf8))
        }
        return Originals(cove: try put("cove é?.jpg", try TestPicture.data("#b3543a")), summit: try put("summit.png", try TestPicture.data("#3a62b3", as: .png)),
                         far: try put("far.jpg", try TestPicture.data("#208040")), farther: try put("farther.jpg", try TestPicture.data("#804020")),
                         notes: try put("field-notes.md", Data("# Field notes\n\nThe light went down at four.\n".utf8)), day: try put("vault/day.md", Data("# Day\n\n![[cove]]\n".utf8)),
                         track: try track("a.gpx"), other: try track("b.gpx"), damaged: try put("damaged.jpg", Data("no picture".utf8)), letter: try put("letter.pages", Data("x".utf8)))
    }

    func openBook() async throws -> (folder: URL, document: BookDocument, book: BookWindowController) {
        let folder = try starterBook(), (document, book) = try await open(folder)
        return (folder, document, book)
    }

    // MARK: What the app does

    /// What came of a change of the sources, in words. One that is refused fails the test.
    func outcome(_ book: BookWindowController, line: UInt = #line, _ change: () -> Void) async throws -> String {
        let refusals = book.editing.refusals.count
        change()
        await book.editing.whenDone()
        XCTAssertEqual(book.editing.refusals.count, refusals, book.editing.refusals.words, line: line)
        return book.editing.sourceWords
    }
    /// The window has the book as it is, and so has the disk.
    func settled(_ book: BookWindowController, line: UInt = #line) async throws {
        await book.editing.whenDone()
        try await wait(for: "the book saved and shown", line: line) {
            let isSaved = await !book.editing.session.current.hasUnsavedEdits
            return isSaved && !book.previews.hasChangesToDraw
        }
    }
    func step(_ book: BookWindowController, line: UInt = #line, _ go: (BookEditing) -> Void) async throws {
        go(book.editing)
        try await settled(book, line: line)
    }
    /// Waits for the question with these words on the window, and presses the button.
    func answer(_ book: BookWindowController, _ words: String, with title: String, line: UInt = #line) async throws {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        var views: [NSView] = []
        try await wait(for: "the question: " + words, line: line) {
            views = book.bookWindow.attachedSheet?.contentView.map(all) ?? []
            return views.contains { ($0 as? NSTextField)?.stringValue.contains(words) == true }
        }
        let sheet = book.bookWindow.attachedSheet
        try XCTUnwrap(views.lazy.compactMap { $0 as? NSButton }.first { $0.title == title }, "No button " + title, line: line).performClick(nil)
        try await wait(for: "the question is gone", line: line) { book.bookWindow.attachedSheet !== sheet }
        await book.editing.whenDone()
    }
    func fire(_ title: String, _ book: BookWindowController, line: UInt = #line) throws {
        let items = book.assetStrip.contextMenu()?.items ?? []
        let item = try XCTUnwrap(items.first { $0.title == title } as? AssetMenuItem, title + " is not among: " + items.map(\.title).joined(separator: ", "), line: line)
        XCTAssertTrue(item.isEnabled, title, line: line)
        item.fire()
    }
    /// Whether the Assets menu offers Retry, Locate Folder… and Locate….
    func repairs(_ book: BookWindowController) -> [Bool] {
        [#selector(AssetOperationsController.retrySources), #selector(AssetOperationsController.locateMissingAssets), #selector(AssetOperationsController.locateChosenAsset)]
            .map { book.assetOperations.validateMenuItem(NSMenuItem(title: "", action: $0, keyEquivalent: "")) }
    }

    func connected(_ book: BookWindowController, photos: Int) async throws -> LightroomStandIn {
        let one = try LightroomStandIn()
        lightroom = one
        for number in 0..<photos { one.add(number, "#" + String(0x204060 + number * 4099, radix: 16)) }
        try await wait(for: "the file by which the plugin finds the app") { one.isExpected }
        try await one.connect()
        try await wait(for: "the plugin") { book.editing.pictures?.libraries.plugin != nil }
        return one
    }

    // MARK: What the book and the strip have

    /// Where each photo, text and file of the book is, by its ID.
    func listed(_ folder: URL) throws -> [String: String] {
        let project = try project(of: folder)
        var all: [String: String] = [:]
        for list in [try manifest(folder, "photos.json"), project["texts"] as? [String: Any] ?? [:], project["files"] as? [String: Any] ?? [:]] {
            for (id, entry) in list {
                let fields = entry as? [String: Any]
                all[id] = place(entry) ?? (fields?["photos"] as? [String: Any])?["name"] as? String ?? (fields?["lightroom"] as? [String: Any])?["name"] as? String ?? ""
            }
        }
        return all
    }
    func manifest(_ folder: URL, _ name: String) throws -> [String: Any] {
        // Read first: a file that is not there yet would fail the test in `XCTUnwrap`, also where the caller waits for it.
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    /// To the letter.
    func lists(_ folder: URL) throws -> [String] { try ["project.json", "photos.json"].map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) } }
    func facts(_ folder: URL) -> [String: [String: Any]] { (try? manifest(folder, "assets-meta.json"))?["assets"] as? [String: [String: Any]] ?? [:] }
    static func files(in folder: URL) -> [String] { (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).sorted() }

    func source(_ book: BookWindowController, _ id: String) -> AssetItem? { book.assets?.items.first { $0.source == id } }
    func provider(_ book: BookWindowController, _ id: String) -> SourceProvider? { source(book, id)?.provider }
    func states(_ book: BookWindowController, _ ids: some Collection<String>, _ wanted: PictureReport.State, line: UInt = #line) async throws {
        try await wait(for: ids.joined(separator: ", ") + " " + wanted.rawValue, line: line) {
            book.showAssets()
            return ids.allSatisfy { self.source(book, $0)?.state == wanted }
        }
    }
    /// The photos that the book has gained, once there are so many and the strip has their pictures.
    @discardableResult
    func there(_ book: BookWindowController, _ folder: URL, _ count: Int, besides before: Set<String>, line: UInt = #line) async throws -> Set<String> {
        var ids: Set<String> = []
        try await wait(for: "\(count) pictures in the strip", line: line) {
            book.showAssets()
            ids = Set(try self.manifest(folder, "photos.json").keys).subtracting(before)
            return ids.count == count && ids.allSatisfy { self.source(book, $0)?.state == .available && self.source(book, $0)?.thumbnailPath != nil }
        }
        return ids
    }
    func XCTUnwrapFirst(_ ids: Set<String>) throws -> String { try XCTUnwrap(ids.first) }
}

// MARK: - Stand-ins, also for the other tests of assets and pictures

/// A picture of one colour, as a file.
enum TestPicture {
    static func data(_ color: String, width: Int = 320, height: Int = 240, as type: UTType = .jpeg) throws -> Data {
        let value = try XCTUnwrap(Int(color.dropFirst(), radix: 16)), parts = [value >> 16, value >> 8, value].map { CGFloat($0 & 255) / 255 }, data = NSMutableData()
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage()), target = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        return data as Data
    }
}

extension FakePhotosLibrary {
    /// The app's library, with these photos in it and with access. `leave` puts it back.
    @MainActor
    static func use(_ assets: [Asset], status: String = "authorized") throws -> FakePhotosLibrary {
        let library = try XCTUnwrap((NSApp.delegate as! DocumentAppDelegate).services.windows.photos as? FakePhotosLibrary, "The test plan names a stand-in for Photos")
        library.replaceAssets(assets)
        library.setStatus(status)
        return library
    }
    /// As the app has it at its start: without photos, in a build that cannot read any.
    @MainActor
    static func leave() {
        guard let library = (NSApp.delegate as! DocumentAppDelegate).services.windows.photos as? FakePhotosLibrary else { return }
        library.setStatus("unsupported-build")
        library.replaceAssets([])
        library.imageDelay = .zero
    }
}
extension FakePhotosLibrary.Asset {
    /// Its identifiers are new each time: the app keeps the pictures it has fetched, also those of an earlier run.
    static func made(_ number: Int) -> Self {
        let id = UUID().uuidString
        var asset = Self(local: "\(number)-\(id)/L0/001", cloud: "\(number)-\(id):001:Ab", width: 2000, height: 1500, color: "#" + String(0x204060 + number * 0x301803, radix: 16))
        (asset.created, asset.filename) = (1.7e12, "ph\(number).HEIC")
        return asset
    }
}

/// ImageFlow.lrplugin's end of the bridge, as tests/lightroom-fake.ts plays it: it reads the bridge file, says hello, asks for jobs and answers them from a catalog in memory, over HTTP
/// on this Mac. Lightroom is not touched.
@MainActor
final class LightroomStandIn {
    struct Photo {
        var color: String, width = 3000, height = 2000, edits = 1, develop = 0
        var title: String?, caption: String?, rating: Int?
    }
    // New each time, as for `FakePhotosLibrary.Asset.made`.
    let catalog = UUID().uuidString
    private let series = String(UUID().uuidString.dropLast(4))
    private(set) var photos: [String: Photo] = [:]
    var selection: [String] = []
    /// What the app has asked for: the jobs' types, and the photos whose pixels it got.
    private(set) var jobs: [String] = [], fetched: [String] = [], rendered: [(uuid: String, size: String)] = []

    private let file: URL
    private var address = "", token = "", session = ""
    private var polling: Task<Void, Never>?

    init() throws {
        let arguments = launchArguments, at = try XCTUnwrap(arguments.firstIndex(of: "--work"), "A copy of the app has a folder for work")
        file = URL(fileURLWithPath: arguments[at + 1], isDirectory: true).appendingPathComponent("user/lightroom-bridge.json")
    }

    func uuid(_ number: Int) -> String { series + String(format: "%04d", number) }
    func add(_ number: Int, _ color: String, change: (inout Photo) -> Void = { _ in }) {
        var photo = Photo(color: color)
        change(&photo)
        photos[uuid(number)] = photo
    }

    private var bridge: [String: Any]? { (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    /// This app waits for the plugin, and not one that was stopped before it.
    var isExpected: Bool { bridge?["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier) }

    func connect() async throws {
        let bridge = try XCTUnwrap(bridge), port = try XCTUnwrap(bridge["port"] as? Int)
        (address, token) = ("http://127.0.0.1:\(port)/lightroom/", try XCTUnwrap(bridge["token"] as? String))
        let hello = try await call("hello", ["catalog": ["id": catalog, "name": "Photos.lrcat"], "plugin": ["version": "1.3.1"], "lightroom": "15.0"])
        session = try XCTUnwrap(hello["session"] as? String, "\(hello)")
        polling = Task { [weak self] in
            while !Task.isCancelled, let self, let found = try? await call("jobs?session=" + session, nil), let jobs = found["jobs"] as? [[String: Any]] {
                for job in jobs { _ = try? await post("results", answer(job).merging(["job": job["id"] ?? ""]) { $1 }) }
            }
        }
    }
    /// As when Lightroom quits.
    func quit() async {
        guard let polling else { return }
        _ = try? await post("bye", [:])
        polling.cancel()
        await polling.value
        self.polling = nil
    }
    /// Send to ImageFlow.
    func send(_ uuids: [String]) async throws { _ = try await post("send", ["catalog": catalog, "photos": named(uuids)]) }
    /// Develops a photo in another way, and says so.
    func edit(_ number: Int, _ color: String) async throws {
        photos[uuid(number)]?.edits += 1
        photos[uuid(number)]?.develop += 1
        photos[uuid(number)]?.color = color
        _ = try await post("changes", ["uuids": [uuid(number)]])
    }

    private func named(_ uuids: [String]) -> [[String: Any]] { uuids.map { ["uuid": $0, "name": "DSC_" + $0.suffix(4) + ".ARW"] } }
    private func post(_ route: String, _ fields: [String: Any]) async throws -> [String: Any] { try await call(route, fields.merging(["session": session]) { $1 }) }
    private func call(_ route: String, _ body: [String: Any]?) async throws -> [String: Any] {
        var request = URLRequest(url: try XCTUnwrap(URL(string: address + route)))
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body { (request.httpMethod, request.httpBody) = ("POST", try JSONSerialization.data(withJSONObject: body)) }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else { throw URLError(.badServerResponse) }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private func answer(_ job: [String: Any]) -> [String: Any] {
        let type = job["type"] as? String ?? "", uuids = job["uuids"] as? [String] ?? [], asked = job["photos"] as? [[String: Any]] ?? []
        jobs.append(type)
        let result: [String: Any]
        switch type {
        case "watch": result = [:]
        case "selection": result = ["catalog": catalog, "photos": named(selection)]
        case "show":
            selection = uuids.filter { photos[$0] != nil }
            result = ["shown": selection.count, "missing": uuids.filter { photos[$0] == nil }]
        case "metadata": result = ["photos": asked.compactMap(facts), "missing": asked.compactMap { $0["uuid"] as? String }.filter { photos[$0] == nil }]
        case "thumbnails": result = pictures(job, asked.compactMap { $0["uuid"] as? String }, "thumbnails", failures: "refused")
        case "render": result = pictures(job, uuids, "renders", failures: "failed")
        default: return ["ok": false, "error": "It failed."]
        }
        return ["ok": true, "result": result]
    }
    private func revision(_ photo: Photo) -> String { "\(photo.edits):\(photo.width)x\(photo.height)" }
    private func facts(_ asked: [String: Any]) -> [String: Any]? {
        guard let uuid = asked["uuid"] as? String, let photo = photos[uuid] else { return nil }
        var row: [String: Any] = ["uuid": uuid, "revision": revision(photo), "width": photo.width, "height": photo.height, "captured": "2026-06-01T09:30:00+02:00"]
        if asked["known"] as? String != revision(photo) { row["developHash"] = "develop-\(photo.develop)" }
        (row["title"], row["caption"], row["rating"]) = (photo.title, photo.caption, photo.rating)
        return row
    }
    private func pictures(_ job: [String: Any], _ uuids: [String], _ list: String, failures: String) -> [String: Any] {
        let size = job["size"] as? String ?? "preview", folder = URL(fileURLWithPath: job["folder"] as? String ?? "/", isDirectory: true)
        let made = uuids.compactMap { uuid -> [String: Any]? in
            guard let photo = photos[uuid] else { return nil }
            fetched.append(uuid)
            if list == "renders" { rendered.append((uuid, size)) }
            let scale = size == "full" ? 1 : min(1, 1440 / Double(max(photo.width, photo.height))), file = folder.appendingPathComponent(uuid + ".jpg")
            try? TestPicture.data(photo.color, width: Int(Double(photo.width) * scale), height: Int(Double(photo.height) * scale)).write(to: file)
            let state = ["revision": revision(photo), "developHash": "develop-\(photo.develop)"]
            return ["uuid": uuid, "file": file.path, "before": state, "after": state]
        }
        return [list: made, "missing": uuids.filter { photos[$0] == nil }, failures: [[String: Any]]()]
    }
}
#endif
