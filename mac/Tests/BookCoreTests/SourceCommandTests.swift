import XCTest
@testable import ImageFlowBookCore

/// What the replay cannot see of the commands about sources: how the change describes them, and what a caller leaves out.
final class SourceCommandTests: XCTestCase {
    private func operation(_ name: String, _ fields: [(String, JSON)]) -> JSON { .record([("op", .string(name))] + fields) }
    private func set(_ key: String, _ value: String) -> JSON { operation("set_parameter", [("scope", .string("document")), ("key", .string(key)), ("value", .string(value))]) }

    /// Without the originals a crop is reset, and the message says why.
    func testAReplacedPhotoKeepsItsCropOnlyIfBothOriginalsAreKnown() throws {
        let book = try Golden.edits(of: "everything").open()
        let replace = JSON.list([operation("replace_source", [("source", .string("segla")), ("with", .string("shore"))])])
        func hero(_ edit: LiveEdit) throws -> Record { try XCTUnwrap(edit.book.sheet("every")?.record.value(at: ["boxes", "hero"])?.record) }
        let unknown = try book.applying(replace), size = PhotoOriginal(width: 3, height: 2)
        XCTAssertNil(try hero(unknown)["crops"])
        XCTAssertTrue(unknown.messages[0].contains("as the shapes are not known"), unknown.messages[0])
        let known = try hero(book.applying(replace, originals: ["segla": size, "shore": size]))
        XCTAssertEqual(known["photo"], .text("shore"))
        XCTAssertNotNil(known["crops"])
        XCTAssertNotNil(known["rotation"])
    }

    /// A linked file has only a name in the book, which says its type as the path of one in the book does.
    func testALinkedFileIsTakenByAParameterThatAcceptsItsType() throws {
        let book = try Golden.edits(of: "lists").open()
        XCTAssertNotNil(book.files.value.record?["linked"]?.record?["linked"])
        func track(_ file: String) throws -> LiveEdit {
            let item = JSON.record([("id", .string("a")), ("name", .string("A")), ("km", .number(0)), ("track", .string(file))])
            return try book.applying(.list([operation("set_parameter", [("scope", .string("spread")), ("spread", .string("full")), ("key", .string("stops")), ("value", .list([item]))])]))
        }
        XCTAssertEqual(try track("linked").book.sheet("full")?.record.value(at: ["params", "stops"])?.list?.first?.record?["track"], .text("linked"))
        XCTAssertThrowsError(try track("table")) { XCTAssertEqual(($0 as? CommandError)?.code, "INVALID_PARAMETER_VALUE") }
    }

    /// The pages know a linked source by `path` and `linked: true` (`BookManifests.forPages`). That never gets into a book: an operation leaves only the name, and a name is no place to locate it at.
    func testWhatThePagesAreToldOfALinkedSourceIsNotSaved() throws {
        let book = try Golden.edits(of: "lists").open()
        for kind in ["photo", "text", "file"] {
            let entry = JSON.record([("kind", .string(kind)), ("id", .string("told")), ("path", .string("Day 1.gpx")), ("linked", .bool(true))])
            let edited = try book.applying(.list([operation("add_sources", [("files", .list([entry]))])])).book
            let documents = kind == "text" ? edited.texts : edited.files
            let saved: Value? = kind == "photo" ? edited.photos["told"].map { Value.record($0) } : documents.value.record?["told"]
            XCTAssertEqual(saved.map { String(decoding: JSONText.compact($0), as: UTF8.self) }, #"{"linked":{"name":"Day 1.gpx"}}"#, kind)
            _ = try BookSchema.load(project: edited.projectFile(), photos: edited.photosFile())
        }
        let echoed = JSON.record([("kind", .string("file")), ("id", .string("linked")), ("path", .string("linked.gpx"))])
        XCTAssertThrowsError(try book.applying(.list([operation("relocate_sources", [("sources", .list([echoed]))])])))
        // A whole project as the pages have it is no book of this format.
        let project = try XCTUnwrap(JSONParser.parse(book.projectFile()).object), files = try XCTUnwrap(project.object("files"))
        files["linked"] = .record([("path", .string("linked.gpx")), ("linked", .bool(true))])
        XCTAssertThrowsError(try BookSchema.load(project: JSONText.file(project), photos: book.photosFile())) { XCTAssertTrue($0.localizedDescription.contains("A linked source has no path."), $0.localizedDescription) }
    }

    /// The photo table changes, takes out and restores entries without checking the others. That has to give what checking
    /// everything gives, for any two tables: photos that moved to another kind of source, came, went or have numbers as IDs.
    func testAPhotoTableChangesOnlyWhatDiffers() throws {
        var state: UInt64 = 625
        func random(_ below: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(below)) }
        let ids = ["10", "2", "b", "a", "7", "long-id", "z"]
        func entry(isWrittenByTheApp: Bool) -> JObject {
            let photo = JObject()
            if random(2) == 0 { photo["title"] = .string("Title \(random(2))") }
            switch random(isWrittenByTheApp ? 4 : 5) {
            case 0: photo["path"] = .string("photos/\(random(2)).jpg")
            case 1: photo["linked"] = .record([("name", .string("\(random(2)).jpg"))])
            case 2: photo["lightroom"] = .record([("catalog", .string("catalog-1")), ("uuid", .string("photo-uuid-\(random(2))"))])
            case 3: photo["photos"] = .record([("cloud", .string("cloud-id-\(random(2))")), ("name", .string("a.jpg"))])
            default: photo["lightroom"] = .record([("name", .string("a.jpg")), ("uuid", .string("photo-uuid-1")), ("catalog", .string("catalog-1"))])
            }
            if random(3) == 0 { photo["future"] = .number(1) }
            return photo
        }
        func checked(_ photos: JObject) throws -> PhotoTable { PhotoTable(try BookSchema.parsePhotos(.object(photos))) }
        func assertSame(_ a: PhotoTable, _ b: PhotoTable, _ what: String) {
            XCTAssertEqual(String(decoding: a.file, as: UTF8.self), String(decoding: b.file, as: UTF8.self), what)
            for id in ids { XCTAssertEqual(a[ExactString(id)], b[ExactString(id)], what) }
        }
        for round in 0..<3000 {
            let isWrittenByTheApp = round % 4 > 0
            func table() throws -> PhotoTable {
                let photos = JObject()
                for _ in 0..<random(9) { photos[ids[random(ids.count)]] = .object(entry(isWrittenByTheApp: isWrittenByTheApp)) }
                return try checked(photos)
            }
            let then = try table()
            var now = random(3) == 0 ? try table() : then
            for _ in 0..<random(4) {
                let id = ids[random(ids.count)], photos = now.record.object
                if random(3) == 0 {
                    photos[id] = nil
                    let next = now.removing([ExactString(id)])
                    assertSame(next, try checked(photos), "removing \(id), round \(round)")
                    now = next
                } else if photos.has(id) {
                    let photo = entry(isWrittenByTheApp: isWrittenByTheApp)
                    photos[id] = .object(photo)
                    let next = try now.setting(ExactString(id), to: Record(photo))
                    assertSame(next, try checked(photos), "setting \(id), round \(round)")
                    now = next
                }
            }
            let membership = ids.filter { _ in random(3) == 0 }.map(ExactString.init)
            assertSame(try then.restored(over: now, membership: membership), try then.restoredWhole(over: now, membership: membership), "undo, round \(round)")
            assertSame(try now.restored(over: then, membership: membership), try now.restoredWhole(over: then, membership: membership), "redo, round \(round)")
        }
    }

    // MARK: Drops

    private func plan(_ book: LiveBook, _ sources: [DroppedSource], on sheet: String = "every", page: PageSide? = nil, _ box: String?) -> DropPlan? {
        book.plan(dropping: sources, on: ExactString(sheet), page: page, box: box.map { ExactString($0) })
    }
    private func photo(_ id: String) -> DroppedSource { DroppedSource(ExactString(id), isPhoto: true) }
    private func placed(_ plan: DropPlan?) -> [String] { plan?.boxes.map { $0.box.text + "=" + $0.source.id.text } ?? [] }

    /// The first source goes into the box it was dropped on, whatever is there; the others only where nothing is, and photos that are left over to a set with room.
    func testWhereDroppedSourcesGo() throws {
        let book = try Golden.edits(of: "everything").open()
        let boxes = try XCTUnwrap(book.sheet("every")?.record["boxes"]?.record), sets = try XCTUnwrap(book.sheet("every")?.record["sets"]?.record)
        XCTAssertNotNil(boxes["hero"]?.record?["photo"])
        let text = DroppedSource("words", isPhoto: false)
        // On a filled box: replaced. The rest finds no empty box and joins the first set with room.
        let one = try XCTUnwrap(plan(book, [photo("a")], "hero"))
        XCTAssertEqual(placed(one), ["hero=a"])
        XCTAssertNil(one.set)
        XCTAssertEqual(one.boxes[0].label, "Photo")
        let three = try XCTUnwrap(plan(book, [photo("a"), photo("b"), photo("c")], "hero"))
        XCTAssertEqual(placed(three), ["hero=a"])
        XCTAssertEqual(three.photos.prefix(1), ["b"])
        XCTAssertNotNil(three.set)
        // A box of the other kind takes nothing, nor one that is not there, nor a sheet that is shown otherwise.
        XCTAssertNil(plan(book, [text], "hero"))
        XCTAssertNil(plan(book, [photo("a")], "body"))
        XCTAssertNil(plan(book, [photo("a")], "none"))
        XCTAssertNil(plan(book, [photo("a")], page: .left, "hero"))
        XCTAssertNil(plan(book, [photo("a")], on: "none", nil))
        // On a set, or an item of one: only as many as it takes, and never a text.
        let held = sets["strip"]?.list?.count ?? 0, room = 3 - held
        let full = try XCTUnwrap(plan(book, (0..<5).map { photo("p\($0)") }, "strip"))
        XCTAssertEqual(full.photos.count, max(0, room))
        XCTAssertEqual(full.full, .init(label: "Strip", max: 3))
        XCTAssertEqual(full.words(of: 5, onCover: false), room > 0 ? "Placed \(room) of 5 assets; photo set Strip is full" : "Photo set Strip is full: it holds at most 3 photos")
        XCTAssertEqual(three.words(of: 3, onCover: false), "Placed \(three.count) of 3 assets")
        XCTAssertEqual(DropPlan().words(of: 2, onCover: true), "There are no empty matching boxes on the cover")
        XCTAssertEqual(DropPlan().words(of: 2, onCover: false), "There are no empty matching boxes in the spread")
        XCTAssertNil(plan(book, [text], "strip"))
        if let item = sets["more"]?.list?.first?.text?.text { XCTAssertEqual(plan(book, [photo("a")], item)?.set, "more") }
    }

    /// The first caption of a photo switches on that its box prints it; a switch that is on, another photo, another layout or a box without one leave it be.
    func testTheSwitchAFirstCaptionTurnsOn() throws {
        let book = try Golden.edits(of: "everything").open()
        // "aside" has the switch at its default, the left page of "water" has it off, that of "arriving" on.
        let address = ParameterAddress(sheet: "aside", owner: .box("hero"), key: "caption")
        XCTAssertEqual(book.captionSwitch(of: "hero", holding: "peaks", on: "aside", page: nil, layout: "photo"), address)
        XCTAssertEqual(book.captionSwitch(of: "hero", holding: "shore", on: "water", page: .left, layout: "photo"), ParameterAddress(sheet: "water", page: .left, owner: .box("hero"), key: "caption"))
        XCTAssertNil(book.captionSwitch(of: "hero", holding: "segla", on: "arriving", page: .left, layout: "photo"), "it is on")
        XCTAssertNil(book.captionSwitch(of: "hero", holding: "shore", on: "aside", page: nil, layout: "photo"), "another photo is there")
        XCTAssertNil(book.captionSwitch(of: "hero", holding: "peaks", on: "aside", page: nil, layout: "panorama"), "the sheet has another layout")
        XCTAssertNil(book.captionSwitch(of: "hero", holding: "peaks", on: "aside", page: .left, layout: "photo"), "the sheet is not shown as two pages")
        XCTAssertNil(book.captionSwitch(of: "hero", holding: "shore", on: "water", page: nil, layout: "photo"), "the sheet is shown as two pages")
        XCTAssertNil(book.captionSwitch(of: "hero", holding: "segla", on: "every", page: nil, layout: "everything"), "the box declares no switch")
        XCTAssertNil(book.captionSwitch(of: "strip-kkkkkkk0", holding: "segla", on: "every", page: nil, layout: "everything"), "nor does the set")
        XCTAssertNil(book.captionSwitch(of: "none", holding: "peaks", on: "aside", page: nil, layout: "photo"))
        XCTAssertNil(book.captionSwitch(of: "hero", holding: "peaks", on: "gone", page: nil, layout: "photo"))
    }

    /// An import that goes on to place its photos of a library says what they are to be called; one that the book has keeps its ID.
    func testLibraryPhotosGetTheIDsTheirImportNames() throws {
        let book = try Golden.edits(of: "everything").open()
        func photo(_ cloud: String) -> JSON { .record([("photos", .record([("cloud", .string(cloud)), ("local", .string("local-id")), ("name", .string("a.jpg"))]))]) }
        func add(_ book: LiveBook, _ clouds: [String], _ ids: [String]) throws -> LiveBook {
            try book.applying(.list([operation("add_sources", [("sources", .list(clouds.map(photo))), ("ids", .list(ids.map(JSON.string))), ("files", .list([]))])])).book
        }
        let once = try add(book, ["cloud-id-one"], ["ph-chosen"])
        XCTAssertEqual(once.photo(cloud: "cloud-id-one"), "ph-chosen")
        XCTAssertNil(once.photo(cloud: "cloud-id-two"))
        let twice = try add(once, ["cloud-id-one", "cloud-id-two"], ["ph-chosen", "ph-other"])
        XCTAssertEqual(twice.photo(cloud: "cloud-id-one"), "ph-chosen")
        XCTAssertEqual(twice.photo(cloud: "cloud-id-two"), "ph-other")
        XCTAssertThrowsError(try add(once, ["cloud-id-three"], ["ph-chosen"]))
    }
}
