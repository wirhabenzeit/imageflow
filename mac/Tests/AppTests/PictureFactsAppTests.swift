#if canImport(ImageFlow)
import AppKit
import CryptoKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
@testable import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowUI
import XCTest

/// What the app knows of the pictures of a book, which is in its assets-meta.json: those of Lightroom Classic and Apple Photos and those that are files. What has not changed is not
/// fetched again, and what has draws its own sheet and no other (mac/checks/picture-facts.mjs).
@MainActor
final class PictureFactsAppTests: AppTestCase {
    private var lightroom: LightroomStandIn?

    override func tearDown() async throws {
        defer { FakePhotosLibrary.leave() }
        await lightroom?.quit()
        lightroom = nil
        try await super.tearDown()
    }

    func testTheFactsAreInTheBookAndNothingIsFetchedAgain() async throws {
        let place = try libraryBook(), photos = try FakePhotosLibrary.use([place.photo]), start = try Data(contentsOf: place.folder.appendingPathComponent("project.json"))
        let asked = photos.requestAccessCalls, (document, book) = try await open(place.folder)
        try await connect(place.lightroom, book)
        let files = ["shore", "aurora", "peaks"], library = place.ids + ["inPhotos"]
        try await wait(for: "the facts in the book", within: 60) {
            let facts = self.facts(place.folder)
            return library.allSatisfy { facts[$0]?["revisions"] != nil } && files.allSatisfy { facts[$0]?["digest"] != nil }
        }
        let facts = facts(place.folder)
        // The session takes its own write for no edit, and for no change from outside.
        let isUnsaved = await book.editing.session.current.hasUnsavedEdits
        XCTAssertEqual([isUnsaved, document.isDocumentEdited, book.editing.undoLabel != nil], [false, false, false])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: place.folder.appendingPathComponent("project.json"))) as? NSDictionary, try JSONSerialization.jsonObject(with: start) as? NSDictionary)
        XCTAssertEqual(place.lightroom.fetched.sorted(), place.ids.indices.map(place.lightroom.uuid), "Each picture was fetched once")
        XCTAssertEqual(photos.imageRequests.filter { $0 == place.photo.local }.count, 1)
        XCTAssertEqual(photos.trackedSets.last, [place.photo.local])
        XCTAssertEqual(photos.requestAccessCalls, asked, "The user is not asked again")

        // What a library says of a picture, and what a file does.
        let tall = try XCTUnwrap(facts["lr2"])
        XCTAssertEqual([tall["width"] as? Int, tall["height"] as? Int], [2000, 3000])
        XCTAssertEqual(tall["captured"] as? NSDictionary, ["dateTime": "2026-06-01T09:30:00", "offset": "+02:00"])
        XCTAssertEqual(tall["provided"] as? NSDictionary, ["title": "The tower", "caption": "Before the rain"])
        XCTAssertEqual((tall["extra"] as? [String: Any])?["rating"] as? Int, 4)
        for id in files {
            let digest = try digest(place.folder.appendingPathComponent("photos/\(id).jpg"))
            XCTAssertEqual(facts[id]?["digest"] as? String, digest, id)
            XCTAssertNil(facts[id]?["revisions"], id)
        }

        // The strip and the Inspector have it too.
        try await wait(for: "every picture in the strip") {
            book.showAssets()
            return book.assets?.photos.allSatisfy { $0.state == .available && $0.thumbnailPath != nil } == true
        }
        let shown = try XCTUnwrap(photo("lr2", book)), other = try XCTUnwrap(photo("inPhotos", book))
        XCTAssertEqual([shown.name, shown.photo?.caption, shown.photo?.captured], ["The tower", "Before the rain", "2026-06-01T09:30:00"])
        XCTAssertEqual([shown.photo?.rating, shown.photo?.aspectRatio.map { Int(($0 * 300).rounded()) }], [4, 200])
        XCTAssertEqual([other.photo.map { "\($0.isFavorite)" }, other.photo?.caption, other.photo?.keywords.joined(separator: " ")], ["true", "By the sea", "sea dusk"])
        XCTAssertEqual(photo("lr0", book)?.name, "lr0", "The book's own title goes before that of the library")
        let strip = book.assetStrip
        strip.model.setTab(.photo)
        var stars = AssetFilter.all
        // Those from elsewhere have no stars, and a filter for them hides none of these.
        (stars.minRating, stars.sources) = (4, [.lightroom])
        strip.model.setFilter(stars)
        XCTAssertEqual(strip.displayedIDs, ["lr2"])
        strip.model.setFilter(.all)
        strip.select(ids: ["lr2"], chooses: true)
        let inspector = try XCTUnwrap(book.inspector).sections.asset
        try await wait(for: "the Inspector of the photo") { inspector.item?.source == "lr2" && !inspector.fields.isEmpty }
        XCTAssertEqual(inspector.fields.first { $0.key == "caption" }?.placeholder, "Before the rain")
        XCTAssertTrue(inspector.facts.first { $0.label == "Size" }?.value.hasPrefix("2000 × 3000 px") ?? inspector.facts.contains { $0.value.contains("3000 px") }, "\(inspector.facts)")

        // Opened again, the libraries are asked how the pictures are, and for none of them.
        try await close(document)
        await place.lightroom.quit()
        let next = try await open(place.folder), jobs = place.lightroom.jobs.count, fetched = place.lightroom.fetched.count
        try await finished(next.book)
        try await connect(place.lightroom, next.book)
        try await wait(for: "the question how they are") { place.lightroom.jobs[jobs...].contains("metadata") }
        // Longer than the facts take to be written.
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(place.lightroom.fetched.count, fetched)
        XCTAssertEqual(photos.imageRequests.filter { $0 == place.photo.local }.count, 1)
        XCTAssertEqual(self.facts(place.folder) as NSDictionary, facts as NSDictionary)
        XCTAssertEqual(drawn(next.book), [], "Lightroom's connecting draws nothing again")
    }

    func testAPictureThatChangedDrawsItsSheetAlone() async throws {
        let place = try libraryBook()
        _ = try FakePhotosLibrary.use([place.photo])
        // A file outside the book in place of a photo, which the user allowed when it was imported.
        let outside = folder.appendingPathComponent("outside.jpg")
        try TestPicture.data("#305070", width: 1600, height: 1200).write(to: outside)
        let first = try await open(place.folder)
        first.book.importFiles(paths: [outside.path], mode: .link)
        await first.book.editing.whenDone()
        try await close(first.document)
        let linked = try XCTUnwrap(manifest(place.folder, "photos.json").first { self.place($0.value) == outside.lastPathComponent }?.key)
        try change(place.folder) { spreads in replace(photo: "light", by: linked, in: &spreads) }

        let (_, book) = try await open(place.folder)
        try await connect(place.lightroom, book)
        try await wait(for: "the facts in the book", within: 60) { (place.ids + ["inPhotos", linked]).allSatisfy(self.facts(place.folder).keys.contains) }
        try await finished(book)
        let facts = facts(place.folder), edited = try sheet(of: "lr0", place.folder), away = try sheet(of: linked, place.folder)
        XCTAssertLessThan(red(edited, book), 0.01)

        // One that was developed in another way.
        var heard = drawn(book).count
        let fetched = place.lightroom.fetched.count
        try await place.lightroom.edit(0, "#e02020")
        try await wait(for: "the picture in the preview of its sheet", within: 60) { self.red(edited, book) > 0.02 }
        XCTAssertEqual(Set(drawn(book).dropFirst(heard)), [[edited]], "Its sheet alone")
        XCTAssertNotEqual(self.facts(place.folder)["lr0"]?["digest"] as? String, facts["lr0"]?["digest"] as? String)
        XCTAssertEqual(place.lightroom.fetched.count, fetched + 1)

        // A linked file that another program saved again.
        try await finished(book)
        heard = drawn(book).count
        try TestPicture.data("#e02020", width: 1600, height: 1200).write(to: outside)
        try await wait(for: "the file in the preview of its sheet", within: 60) { self.red(away, book) > 0.02 }
        XCTAssertEqual(Set(drawn(book).dropFirst(heard)), [[away]], "Its sheet alone")
        let digest = try digest(outside)
        try await wait(for: "its facts") { self.facts(place.folder)[linked]?["digest"] as? String == digest }

        // A file of the book that is taken away, and put back.
        let file = place.folder.appendingPathComponent("photos/shore.jpg"), elsewhere = folder.appendingPathComponent("shore.jpg")
        try FileManager.default.moveItem(at: file, to: elsewhere)
        try await state("shore", .missing, book)
        XCTAssertNotNil(photo("shore", book)?.thumbnailPath, "Its thumbnail stays")
        try FileManager.default.moveItem(at: elsewhere, to: file)
        try await state("shore", .available, book)
        XCTAssertFalse(drawn(book).contains(["all"]), "The book was never loaded again")
    }

    func testAChangeWaitsWhileTheUserEditsInThePage() async throws {
        let place = try libraryBook()
        _ = try FakePhotosLibrary.use([place.photo])
        let (_, book) = try await open(place.folder)
        try await connect(place.lightroom, book)
        try await wait(for: "the facts in the book", within: 60) { place.ids.allSatisfy(self.facts(place.folder).keys.contains) }
        try await finished(book)
        let sheet = try XCTUnwrap(book.workspace.sheets?.ids.firstIndex(of: "weather")), contents = try XCTUnwrap(book.inspector).sections.contents
        book.select(sheet)
        try await wait(for: "the sheet in the editor", within: 60) { book.editorShowsSheet && book.active == sheet }
        try await wait(for: "the heading in the Inspector") { contents.items.contains { if case .marked = $0.kind { $0.label == "Heading" } else { false } } }
        let heading = try XCTUnwrap(contents.items.first { if case .marked = $0.kind { $0.label == "Heading" } else { false } })
        var asked = 0
        try await wait(for: "the editing in the page") {
            // A page that has just come may miss the first click.
            if asked % 50 == 0 { contents.onSelect?(heading) }
            asked += 1
            return book.isEditingInPage
        }
        let heard = drawn(book).count, fetched = place.lightroom.fetched.count
        try await place.lightroom.edit(1, "#20c040")
        try await wait(for: "the picture to be fetched") { place.lightroom.fetched.count == fetched + 1 }
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(drawn(book).count, heard, "Nothing is drawn while the user edits")
        XCTAssertTrue(book.isEditingInPage, "And nothing ends it")
        book.performEditBarAction(.discard)
        try await wait(for: "the end of the editing") { !book.isEditingInPage }
        let edited = try self.sheet(of: "lr1", place.folder)
        try await wait(for: "the change after it") { self.drawn(book).dropFirst(heard).contains([edited]) }
    }

    func testTheStripFollowsTheAccessToPhotosAndFetchesNothing() async throws {
        let place = try libraryBook(), photos = try FakePhotosLibrary.use([place.photo]), (_, book) = try await open(place.folder)
        try await state("inPhotos", .available, book)
        try await wait(for: "its facts") { self.facts(place.folder)["inPhotos"] != nil }
        let facts = facts(place.folder)["inPhotos"], fetched = photos.imageRequests.count
        photos.setStatus("denied")
        try await state("inPhotos", .denied, book)
        photos.setStatus("authorized")
        try await state("inPhotos", .available, book)
        XCTAssertEqual(photos.imageRequests.count, fetched)

        // Another caption is another fact, and no other picture.
        var next = place.photo
        next.caption = "After the storm"
        photos.replaceAssets([next])
        photos.emitChange([next.local])
        try await wait(for: "the caption in the strip") {
            book.showAssets()
            return self.photo("inPhotos", book)?.photo?.caption == "After the storm"
        }
        try await wait(for: "the caption in the book") { (self.facts(place.folder)["inPhotos"]?["provided"] as? [String: Any])?["caption"] as? String == "After the storm" }
        XCTAssertEqual(self.facts(place.folder)["inPhotos"]?["digest"] as? String, facts?["digest"] as? String)
        XCTAssertEqual(photos.imageRequests.count, fetched)
    }

    func testAnExportGetsTheOriginalsOnce() async throws {
        let place = try libraryBook()
        _ = try FakePhotosLibrary.use([place.photo])
        // Two sheets are enough to have both of the placed pictures.
        try change(place.folder) { spreads in spreads.removeAll { !["title", "coast"].contains($0["id"] as? String) } }
        let (_, book) = try await open(place.folder)
        try await connect(place.lightroom, book)
        try await wait(for: "the facts in the book", within: 60) { place.ids.allSatisfy(self.facts(place.folder).keys.contains) }
        try await finished(book)
        XCTAssertEqual(place.lightroom.rendered.map(\.size).filter { $0 != "preview" }, [])
        for name in ["Book.pdf", "Again.pdf"] {
            let pdf = folder.appendingPathComponent(name)
            book.jobs.export(cover: false, to: pdf)
            try await wait(for: "the end of the export of " + name, within: 120) { !book.jobs.exporting && !book.jobs.lastOutcome.isEmpty }
            XCTAssertEqual(book.jobs.lastOutcome, "saved:" + pdf.path)
            // The next one has them already.
            XCTAssertEqual(place.lightroom.rendered.filter { $0.size != "preview" }.map(\.uuid).sorted(), [0, 1].map(place.lightroom.uuid), name)
        }
    }
}

@MainActor
private extension PictureFactsAppTests {
    struct Place { let folder: URL, lightroom: LightroomStandIn, ids: [String], photo: FakePhotosLibrary.Asset }

    /// The starter with three photos of Lightroom, two of them in place of others, and one of Photos, which is in no box.
    func libraryBook() throws -> Place {
        let folder = try starterBook("Pictures"), ids = ["lr0", "lr1", "lr2"], lightroom = try LightroomStandIn()
        self.lightroom = lightroom
        lightroom.add(0, "#204060")
        lightroom.add(1, "#205063")
        lightroom.add(2, "#206066") { ($0.width, $0.height, $0.title, $0.caption, $0.rating) = (2000, 3000, "The tower", "Before the rain", 4) }
        var photo = FakePhotosLibrary.Asset.made(1), photos = try manifest(folder, "photos.json")
        (photo.caption, photo.keywords, photo.favorite) = ("By the sea", ["sea", "dusk"], true)
        for (number, id) in ids.enumerated() {
            photos[id] = ["lightroom": ["catalog": lightroom.catalog, "uuid": lightroom.uuid(number), "name": "DSC_000\(number).ARW"]].merging(id == "lr2" ? [:] : ["title": id] as [String: Any]) { $1 }
        }
        photos["inPhotos"] = ["photos": ["cloud": photo.cloud, "name": photo.filename]]
        try JSONSerialization.data(withJSONObject: photos).write(to: folder.appendingPathComponent("photos.json"))
        // The covers of the book and of its second sheet.
        try change(folder) { spreads in
            for (at, id) in [("title", "lr0"), ("coast", "lr1")] {
                let index = try XCTUnwrap(spreads.firstIndex { $0["id"] as? String == at })
                spreads[index]["boxes"] = ["hero": ["photo": id]]
            }
        }
        return Place(folder: folder, lightroom: lightroom, ids: ids, photo: photo)
    }
    /// Of a book that is not open.
    func change(_ folder: URL, _ change: (inout [[String: Any]]) throws -> Void) throws {
        var project = try project(of: folder), spreads = try XCTUnwrap(project["spreads"] as? [[String: Any]])
        try change(&spreads)
        project["spreads"] = spreads
        try JSONSerialization.data(withJSONObject: project, options: .prettyPrinted).write(to: folder.appendingPathComponent("project.json"))
    }
    func replace(photo: String, by other: String, in spreads: inout [[String: Any]]) {
        let index = spreads.firstIndex { (($0["boxes"] as? [String: Any])?["hero"] as? [String: Any])?["photo"] as? String == photo }
        XCTAssertNotNil(index, "No sheet has " + photo)
        if let index { spreads[index]["boxes"] = ["hero": ["photo": other]] }
    }
    func sheet(of photo: String, _ folder: URL) throws -> String {
        let spreads = try XCTUnwrap(project(of: folder)["spreads"] as? [[String: Any]])
        return try XCTUnwrap(spreads.first { (($0["boxes"] as? [String: Any])?["hero"] as? [String: Any])?["photo"] as? String == photo }?["id"] as? String, "No sheet has " + photo)
    }

    func connect(_ lightroom: LightroomStandIn, _ book: BookWindowController) async throws {
        try await wait(for: "the end of an earlier plugin") { book.editing.pictures?.libraries.plugin == nil }
        try await wait(for: "the file by which the plugin finds the app") { lightroom.isExpected }
        try await lightroom.connect()
        try await wait(for: "the plugin") { book.editing.pictures?.libraries.plugin != nil }
    }

    func manifest(_ folder: URL, _ name: String) throws -> [String: Any] {
        // Read first: a file that is not there yet would fail the test in `XCTUnwrap`, also where the caller waits for it.
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    func facts(_ folder: URL) -> [String: [String: Any]] { (try? manifest(folder, "assets-meta.json"))?["assets"] as? [String: [String: Any]] ?? [:] }
    func digest(_ file: URL) throws -> String { SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined() }
    func photo(_ id: String, _ book: BookWindowController) -> AssetItem? { book.assets?[AssetKey(.photo, id)] }
    func state(_ id: String, _ wanted: PictureReport.State, _ book: BookWindowController, line: UInt = #line) async throws {
        try await wait(for: id + " " + wanted.rawValue, line: line) {
            book.showAssets()
            return self.photo(id, book)?.state == wanted
        }
    }

    /// The sheets of each drawing of the book that drew any again; "all" for a book that was loaded anew.
    func drawn(_ book: BookWindowController) -> [[String]] { book.changesHeard.map { $0 as? [String] ?? ["all"] }.filter { !$0.isEmpty } }
    func finished(_ book: BookWindowController, line: UInt = #line) async throws {
        try await wait(for: "the previews", within: 90, line: line) { book.previewTask == nil && !book.canvas.document.sheets.isEmpty && book.canvas.document.sheets.allSatisfy(\.isReadable) }
    }
    /// The share of a sheet's preview, in the file that the window draws, that is as red as an edited picture.
    func red(_ id: String, _ book: BookWindowController) -> Double {
        let width = 120, height = 80
        // Missing, or replaced while it is read.
        guard let index = book.workspace.sheets?.ids.firstIndex(of: id), let picture = (try? Data(contentsOf: book.previewFile(index))).flatMap(NSBitmapImageRep.init(data:))?.cgImage,
              let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                                                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return 0 }
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        let near = (0..<width * height).count { at in zip(0..<3, [224, 32, 32]).reduce(0) { $0 + abs(Int(bytes[at * 4 + $1.0]) - $1.1) } < 60 }
        return Double(near) / Double(width * height)
    }
}
#endif
