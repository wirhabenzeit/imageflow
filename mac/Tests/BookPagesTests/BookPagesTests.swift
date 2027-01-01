import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowBookPages
@testable import ImageFlowPictures
import ImageFlowTemplateCompiler

final class BookPagesTests: XCTestCase {
    private var folder: URL!
    private var golden: JObject!
    private var given: JObject { golden.object("given")! }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("book-pages-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/book.json")
        golden = try JSONParser.parse(Data(contentsOf: fixture)).object
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// A picture whose left half is red and whose right half is blue.
    private func jpeg(_ width: Int, _ height: Int, _ type: UTType = .jpeg) throws -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let data = NSMutableData(), destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
    private func size(_ file: URL) throws -> [Int] {
        let size = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil).flatMap(PicturePreview.pixelSize))
        return [size.width, size.height]
    }

    /// The book of the fixture, with the server that has it.
    private func open(originals: [String: PageContent.Original]? = nil, origins: PageOrigins = .current) throws -> (book: PageBook, server: BookPageServer, content: PageContent, key: String) {
        let store = try PicturePreviewStore(folder: folder.appendingPathComponent("proxies")), digest = String(repeating: "a", count: 64)
        try store.put(digest, jpeg(1000, 750))
        let drawn = PictureSource(try XCTUnwrap(PictureRenditions.Source(preview: digest, in: store)))
        var pictures: [String: PagePicture] = [:]
        for (id, value) in given.object("reports")!.entries {
            let own = value.object!, fact = try XCTUnwrap(PictureFact(json: PictureJSON(parsing: Data(JSONText.compact(Value(own["fact"]!))))))
            var report = PictureReport(recorded: fact, isStored: true)
            report.state = PictureReport.State(rawValue: own.string("state")!)!
            report.problem = own.string("problem")
            report.isOutOfDate = own["outOfDate"]?.bool == true
            report.modified = try own.string("modified").map { try Date($0, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) }
            let provider: PictureProviderKind = id == "ph-offline" ? .lightroom : .photos
            let marks = PictureFact.marks(fact.facts.extra, provider)
            pictures[id] = PagePicture(report: report, digest: report.state == .pending ? nil : digest, preview: own["drawn"]?.bool == true ? drawn : nil, original: nil,
                                       marks: marks.isEmpty ? nil : try PictureJSON.object(marks).data())
        }
        let package = folder.appendingPathComponent("Small.imageflow")
        for (path, text) in [("files/fl-0123456789ab-Track.GPX", "<gpx/>"), ("mirror/files/fl-away.csv", "a,b\n")] {
            let file = package.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        try Data(#"{"version":1,"sources":{"file:fl-away":{"digest":"\#(BookPageServer.digest(Data("a,b\n".utf8)))","ext":".csv","observed":"2026-12-02T08:00:00.000Z"}}}"#.utf8).write(to: package.appendingPathComponent("mirror.json"))
        var documents = ["project.json": Data(given.string("project")!.utf8), "photos.json": Data(given.string("photos")!.utf8)]
        for (path, text) in given.object("contents")!.entries { documents[path] = Data(text.string!.utf8) }
        let snapshot = BookSnapshot(revision: BookRevision(id: given.string("id")!), folder: package, documents: documents,
                                    resources: ["files/fl-0123456789ab-Track.GPX": FileStamp(inode: 1, size: 6, modified: 1, changed: 1)])

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL, font = given.string("font")!
        let bundle = TemplateBundle(files: ["template.js": Data("export {}".utf8), "template.css": Data(), font: try Data(contentsOf: root.appendingPathComponent("sample/calendar/template/fonts/" + font))],
                                    urls: ["assets/a b.png": "a-1.png"], pictureScopes: ["template/index.tsx": "x"], warnings: ["A warning"])
        var content = PageContent(book: snapshot, pictures: pictures, linked: ["file:fl-away": LinkedDocument(problem: "Original missing: /elsewhere/data.csv", state: .missing)],
                                  template: PageTemplate(bundle, hash: given.string("hash")), network: given.array("sites")!.strings, sheets: ["one"], number: 3)
        content.originals = originals

        let app = folder.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("<!doctype html>".utf8).write(to: app.appendingPathComponent("index.html"))
        try Data("1".utf8).write(to: app.appendingPathComponent("assets/index-1.js"))
        let server = BookPageServer(app: app, files: PagePictureFiles(renditions: try PictureRenditions(folder: folder.appendingPathComponent("renditions"))), store: PageStore(limit: 100, largest: 60, most: 4), origins: origins)
        let book = try PageBook(content, id: given.string("id")!, scope: given.string("scope")!, files: OwnFiles(), origins: server.origins)
        server.add(book)
        return (book, server, content, drawn.key)
    }

    /// Every address in what a page and the editor are told is one that the server of the same origins answers.
    func testABookNamesTheAddressesOfItsServer() async throws {
        func texts(_ value: JSON?) -> [String] {
            if let object = value?.object { return object.entries.flatMap { texts($0.value) } }
            if let items = value?.array?.items { return items.flatMap { texts($0) } }
            return value?.string.map { [$0] } ?? []
        }
        let same = try open().content
        XCTAssertEqual(try PageBook(same, id: "a", scope: "b", files: OwnFiles()).data, try PageBook(same, id: "a", scope: "b", files: OwnFiles(), origins: .current).data)
        var paths: [[String]] = []
        for origins in [PageOrigins.https, .app, try XCTUnwrap(PageOrigins(render: "imageflow-other://pages", editor: "imageflow-other://around"))] {
            let (book, server, content, key) = try open(origins: origins)
            let data = try XCTUnwrap(JSONParser.parse(book.data).object), summary = try XCTUnwrap(JSONParser.parse(book.summary).object), template = try XCTUnwrap(data.object("template"))
            let named = [data["photos"], template["script"], template["css"], template["assets"], summary["photos"]].flatMap(texts).filter { $0.contains("/render/") }
            XCTAssertGreaterThan(named.count, 4)
            for address in named { XCTAssertTrue(address.hasPrefix(origins.render + "/render/"), address) }
            for address in try [XCTUnwrap(template.string("script")), XCTUnwrap(template.string("css")), XCTUnwrap(data.object("photos")?.object("ph-file")?.string("src")), XCTUnwrap(summary.object("photos")?.string("ph-file"))] {
                let answer = await server.answer(address)
                XCTAssertEqual(answer?.status, 200, address)
            }
            for other in [PageOrigins.https, .app] where other != origins {
                XCTAssertFalse((texts(.object(data)) + texts(.object(summary))).contains { $0.hasPrefix(other.render + "/") || $0.hasPrefix(other.editor + "/") })
            }
            // Of a template without a hash, by the book.
            var own = content
            own.template = PageTemplate(content.template.bundle, hash: nil)
            let unnamed = try XCTUnwrap(JSONParser.parse(PageBook(own, id: "a", scope: "b", files: OwnFiles(), origins: origins).data).object)
            XCTAssertEqual(unnamed.object("template")?.string("script"), origins.render + "/render/a/template/template.js")
            paths.append(named.map { $0.dropFirst(origins.render.count).replacingOccurrences(of: key, with: "key") })
        }
        XCTAssertEqual(Set(paths).count, 1, "nothing else is different")
    }

    /// `awayOriginal` (src/away-originals.ts): a photo the sync record names and this Mac never had in that version.
    func testAPhotoNotDownloadedYetIsToldFromOneThatWentMissing() throws {
        var content = try open().content
        // `ph-gone` is one of the package's own, whose file is gone; it gets a preview.
        let id = "ph-gone", drawn = try XCTUnwrap(content.pictures.values.first { $0.preview != nil })
        var report = try XCTUnwrap(content.pictures[id]).report
        report.state = .missing
        content.pictures[id] = PagePicture(report: report, digest: nil, preview: drawn.preview, original: nil, marks: nil)
        func status(_ synced: PageContent.Synced?) throws -> [String?] {
            content.synced = synced
            let data = try XCTUnwrap(JSONParser.parse(PageBook(content, id: "a", scope: "b", files: OwnFiles()).data).object)
            let status = data.object("sources")?.object("photo:" + id)
            return [status?.string("away"), status?.string("problem")]
        }
        XCTAssertEqual(try status(PageContent.Synced(photos: [id: "other"], local: [:])), ["not-downloaded", "Original not downloaded yet"])
        XCTAssertNil(try status(PageContent.Synced(photos: [id: "other"], local: [id: "other"]))[0], "it was here: it went missing")
        XCTAssertNil(try status(PageContent.Synced(photos: [:], local: [:]))[0])
        XCTAssertNil(try status(nil)[0])
    }

    /// Where two values differ. Numbers and texts count, the order of keys does not.
    private func differences(_ a: JSON?, _ b: JSON?, _ path: String = "") -> [String] {
        if let x = a?.object, let y = b?.object { return Set(x.keys + y.keys).sorted().flatMap { differences(x[$0], y[$0], path + "/" + $0) } }
        if let x = a?.array?.items, let y = b?.array?.items, x.count == y.count { return zip(x, y).enumerated().flatMap { differences($1.0, $1.1, path + "/\($0)") } }
        let words = { (value: JSON?) in value.map { String(decoding: JSONText.compact(Value($0)), as: UTF8.self) } ?? "nothing" }
        return words(a) == words(b) ? [] : ["\(path): \(words(a)) instead of \(words(b))"]
    }

    private func digest(of content: PageContent, _ change: (inout PageContent) -> Void) throws -> String {
        var content = content
        change(&content)
        return try PageBook(content, id: UUID().uuidString, scope: UUID().uuidString, files: OwnFiles()).contentDigest
    }
    /// Previews are kept by it from one launch to the next.
    func testTheDigestOfTheContentIsOfWhatCanBeSeen() throws {
        let content = try open().content
        let digest = try self.digest(of: content) { _ in }
        XCTAssertEqual(try self.digest(of: content) { ($0.epoch, $0.number, $0.undo) = (4, 9, "Move") }, digest)
        XCTAssertEqual(try self.digest(of: content) { $0.network.reverse() }, digest)
        XCTAssertNotEqual(try self.digest(of: content) { $0.network.append("https://tiles.example") }, digest)
        XCTAssertNotEqual(try self.digest(of: content) { $0.pictures.removeAll() }, digest)
        XCTAssertNotEqual(try self.digest(of: content) { $0.sheets.removeLast() }, digest)
    }

    /// The pages read a linked source by `path` and `linked: true` (src/source-locations.ts), whichever format the book has: without a path, one linked text in a box kept the whole book from being drawn.
    func testThePagesAreToldOfLinkedSourcesAsTheyReadThem() throws {
        // The fixture is what the Electron app told them. Only where the originals are is not told any more.
        let whole = try open(), told = try XCTUnwrap(JSONParser.parse(whole.book.data).object), known = try XCTUnwrap(JSONParser.parse(whole.book.summary).object)
        let expected = ["/files/fl-away/path: \"data.csv\" instead of \"/elsewhere/data.csv\"", "/schemaVersion: 8 instead of 4"]
        XCTAssertEqual(differences(told["project"], golden.object("data")?["project"]), expected)
        XCTAssertEqual(differences(known["project"], golden.object("summary")?["project"]), expected)
        XCTAssertEqual(differences(known["photoIndex"], golden.object("summary")?["photoIndex"]), ["/ph-elsewhere/path: \"a.jpg\" instead of \"/imageflow-unlocated/ph-elsewhere/a.jpg\""])

        // The same book before and after the conversion, with a text in another dialect, and one whose name nobody knows.
        var content = whole.content
        let project = try XCTUnwrap(JSONParser.parse(Array(content.book.documents["project.json"]!)).object), texts = try XCTUnwrap(project.object("texts"))
        texts["tx-vault"] = .object(JObject([("path", .string("/vault/Day 1.md")), ("linked", .bool(true)), ("dialect", .string("obsidian"))]))
        let legacy = JSONText.file(project), photos = Array(content.book.documents["photos.json"]!), converted = try XCTUnwrap(LegacyConversion.files(project: legacy, photos: photos))
        let unnamed = try XCTUnwrap(JSONParser.parse(converted.project).object)
        unnamed.object("texts")!["tx-unnamed"] = .object(JObject([("linked", .object(JObject()))]))
        func shown(_ project: [UInt8], _ photos: [UInt8]) throws -> JObject {
            var documents = content.book.documents
            (documents["project.json"], documents["photos.json"]) = (Data(project), Data(photos))
            content.book = BookSnapshot(revision: content.book.revision, folder: content.book.folder, documents: documents, resources: content.book.resources)
            return try XCTUnwrap(JSONParser.parse(PageBook(content, id: "a", scope: "b", files: OwnFiles()).data).object?.object("project"))
        }
        let before = try shown(legacy, photos), after = try shown(converted.project, converted.photos)
        XCTAssertEqual(differences(.object(before), .object(after)), [])
        XCTAssertEqual(differences(after.object("texts")?["tx-vault"], .object(JObject([("path", .string("Day 1.md")), ("linked", .bool(true)), ("dialect", .string("obsidian"))]))), [])
        XCTAssertEqual(try shown(JSONText.file(unnamed), converted.photos).object("texts")?.object("tx-unnamed")?.string("path"), "tx-unnamed")
    }

    /// However a book is drawn: in the window, for a check or a proof, with fixtures, and for print.
    func testEveryPageIsToldOfLinkedSourcesAlike() throws {
        let live = try open().content
        var check = live, fixture = live, print = live
        check.isForCheck = true
        (fixture.isForCheck, fixture.fixture) = (true, Data("{}".utf8))
        print.originals = [:]
        for (what, content) in [("window", live), ("check", check), ("fixture", fixture), ("print", print)] {
            let book = try PageBook(content, id: "a", scope: "b", files: OwnFiles()), data = try XCTUnwrap(JSONParser.parse(book.data).object)
            let summary = book.summary.isEmpty ? nil : try JSONParser.parse(book.summary).object
            XCTAssertEqual(summary != nil, what == "window")
            let all = [data.object("project")?.object("files"), summary?.object("project")?.object("files"), summary?.object("photoIndex")].compactMap(\.self)
            let linked = all.flatMap(\.entries).filter { $0.value.object?.has("linked") == true }
            XCTAssertEqual(linked.count, all.count, what)
            for (id, entry) in linked { XCTAssertTrue(entry.object?["linked"]?.bool == true && entry.object?.string("path") != nil, "\(what): \(id)") }
        }
    }

    func testPrintTakesOriginalsAndMarksTheOthers() throws {
        let file = folder.appendingPathComponent("original.jpg")
        try jpeg(600, 400).write(to: file)
        let original = PageContent.Original(try XCTUnwrap(PictureSource(original: file)), width: 600, height: 400)
        let data = try XCTUnwrap(JSONParser.parse(try open(originals: ["ph-file": original]).book.data).object), photos = data.object("photos")!, sources = data.object("sources")!
        XCTAssertEqual(data.string("mode"), "export")
        XCTAssertEqual(photos.object("ph-file")?.number("width"), 600)
        XCTAssertEqual(photos.object("ph-file")?.string("src"), "https://render/render/" + given.string("id")! + "/photo/ph-file")
        XCTAssertNil(sources.object("photo:ph-file")?["previewOnly"])
        XCTAssertEqual(sources.object("photo:7")?["previewOnly"]?.bool, true)
        XCTAssertNil(sources.object("photo:7")?["outOfDate"])
    }

    func testAddresses() async throws { try await checkAddresses(.https) }
    /// WebKit's, on an iPad: the same answers and the same policy.
    func testAddressesOfTheAppsOwnSchemes() async throws { try await checkAddresses(.app) }
    private func checkAddresses(_ origins: PageOrigins) async throws {
        let render = origins.render
        let (book, server, content, key) = try open(origins: origins), own = render + "/render/" + book.id, keyed = "\(render)/render/photos/\(book.scope)/0-\(key)/"
        func ask(_ url: String, _ upload: BookPageServer.Upload? = nil) async throws -> BookPageServer.Answer { let answer = await server.answer(url, upload: upload); return try XCTUnwrap(answer) }
        func file(_ url: String) async throws -> URL { if case .file(let file) = try await ask(url).body { return file }; throw CocoaError(.fileNoSuchFile) }

        let page = try await ask(own + "?view=sheet&spread=one")
        XCTAssertEqual(page.headers["content-type"], "text/html; charset=utf-8")
        XCTAssertEqual(page.headers["content-security-policy"], "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self' https://tiles.example.org; connect-src 'self' https://tiles.example.org; "
            + "img-src 'self' data: blob: https://tiles.example.org; worker-src 'self' blob:; child-src blob:; frame-ancestors \(origins.editor); base-uri 'self'")
        for (url, type) in [(own + "/data", "application/json; charset=utf-8"), ("\(render)/assets/index-1.js", "text/javascript"), ("\(render)/render/\(given.string("hash")!)/template/template.js", "text/javascript"),
                            (own + "/template/template.css", "text/css"), (keyed + "photo/ph-file", "image/jpeg")] {
            let answer = try await ask(url)
            XCTAssertEqual([String(answer.status), answer.headers["content-type"], answer.headers["x-content-type-options"]], ["200", type, "nosniff"], url)
        }
        // Mirrored first, then turned: red, on the left before, is at the bottom.
        let turned = try await file(keyed + "turned/90m/photo/ph-file"), thumb = try await file(own + "/thumb/ph-file"), print = try await file(keyed + "proof-photo/ph-file/300"), whole = try await file(own + "/proof-photo/ph-file/5000")
        XCTAssertEqual(try [size(turned), size(thumb), size(print), size(whole)], [[750, 1000], [240, 180], [300, 225], [1000, 750]])
        for url in ["\(render)/", "\(render)/assets/..%2Findex.html", "\(render)/assets/none.js", "\(render)/render/none/data", own + "/template/..%2Fproject.json", own + "/photo/ph-gone", own + "/photo/ph-file/0",
                    own + "/turned/45/photo/ph-file", keyed.replacingOccurrences(of: key, with: String(repeating: "0", count: 64)) + "photo/ph-file", keyed + "photo/none"] {
            let answer = try await ask(url)
            XCTAssertEqual(answer.status, 404, url)
        }
        let other = origins == .https ? PageOrigins.app : .https, path = "/render/" + book.id
        for origin in ["https://example.org", "http://render", "file://render", render + ":8443", render.replacingOccurrences(of: "://", with: "://me@"), origins.editor, other.render] {
            let elsewhere = await server.answer(origin + path)
            XCTAssertNil(elsewhere, origin)
        }

        // Pictures that the pages keep: of any book of this window, as long as the template reaches the same sites.
        let picture = own + "/picture/" + String(repeating: "1", count: 64), png = BookPageServer.Upload(type: "image/png", body: Data(repeating: 1, count: 40))
        func status(_ url: String, _ upload: BookPageServer.Upload? = nil) async throws -> Int { try await ask(url, upload).status }
        var found = [try await status(picture), try await status(picture, png), try await status(picture), try await status(picture.replacingOccurrences(of: "/picture/", with: "/place/"))]
        XCTAssertEqual(found, [404, 204, 200, 404])
        found = [try await status(picture, .init(type: "text/html", body: Data([1]))), try await status(picture, .init(type: "image/png", body: Data())),
                 try await status(picture, .init(type: "image/png", body: Data(count: 61))), try await status(own + "/data", png)]
        XCTAssertEqual(found, [415, 400, 413, 405])
        let next = try PageBook(content, id: UUID().uuidString.lowercased(), scope: book.scope, files: OwnFiles())
        server.add(next)
        found = [try await status(picture.replacingOccurrences(of: book.id, with: next.id))]
        server.close(scope: book.scope)
        found += [try await status(picture), try await status(own + "/data")]
        XCTAssertEqual(found, [200, 404, 404])
    }

    /// A page is told of a change before its book is made, and asks for it at once.
    func testAPageWaitsForABookThatIsStillMade() async throws {
        let (book, _, content, _) = try open()
        let server = BookPageServer(app: folder, files: nil, store: PageStore(), patience: .seconds(20))
        let asked = Task { await server.answer(server.origins.render + "/render/" + book.id + "/data")?.status }
        // Another book does not end the wait.
        server.add(try PageBook(content, id: "other", scope: "other", files: OwnFiles(), origins: server.origins))
        try await Task.sleep(for: .milliseconds(50))
        server.add(book)
        let start = ContinuousClock.now, status = await asked.value
        XCTAssertEqual(status, 200)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10), "it is told of the book, and does not wait to the end")
        let none = BookPageServer(app: folder, files: nil, store: PageStore(), patience: .milliseconds(50))
        let missing = await none.answer(none.origins.render + "/render/" + book.id + "/data")?.status
        XCTAssertEqual(missing, 404)
    }

    /// The Mac app shows a book with one engine and checks it with the other, each at its own addresses, from one server.
    func testBooksApartHaveAddressesOfTheirOwn() async throws {
        let (book, whole, content, _) = try open(origins: .app), files = OwnFiles()
        let server = BookPageServer(app: whole.app, files: nil, store: PageStore(limit: 100, largest: 60, most: 4), origins: .app, apart: .https)
        server.add(book)
        let copy = try PageBook(content, id: UUID().uuidString.lowercased(), scope: book.scope, files: files, origins: server.apart)
        server.add(copy)
        for (one, origins) in [(book, PageOrigins.app), (copy, .https)] {
            let page = await server.answer(origins.render + "/render/" + one.id + "?view=sheet&spread=one"), data = await server.answer(origins.render + "/render/" + one.id + "/data")
            XCTAssertEqual(page?.headers["content-security-policy"]?.contains("frame-ancestors " + origins.editor), true)
            guard case .data(let body)? = data?.body else { return XCTFail("no data") }
            let text = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
            XCTAssertTrue(text.contains(origins.render + "/render/"))
            XCTAssertFalse(text.contains((origins == .app ? PageOrigins.https : .app).render + "/"))
        }
    }

    func testKeptPicturesTakeNoMoreThanTheirRoom() {
        let store = PageStore(limit: 100, largest: 100, most: 3)
        func bytes(_ value: UInt8, _ count: Int = 40) -> Data { Data(repeating: value, count: count) }
        for (name, data) in [("a", bytes(1)), ("b", bytes(2)), ("same as a", bytes(1))] { XCTAssertEqual(store.keep(data, type: "image/png", as: name, for: "one"), 204) }
        XCTAssertEqual(store.size, 80)
        _ = store.picture("a", for: "two")
        // `b` was used longest ago.
        XCTAssertEqual(store.keep(bytes(3), type: "image/png", as: "c", for: "one"), 204)
        XCTAssertEqual(["a", "b", "c", "same as a"].map { store.picture($0, for: "two") != nil }, [true, false, true, true])
        store.release("one")
        XCTAssertEqual(store.size, 80)
        store.release("two")
        XCTAssertEqual(store.size, 0)
    }

    func testThePictureThatATemplateShowsOfItself() throws {
        try jpeg(300, 200).write(to: folder.appendingPathComponent("preview.jpg"))
        try jpeg(300, 200).write(to: folder.appendingPathComponent("wrong.png"))
        try jpeg(300, 200).dropLast(200).write(to: folder.appendingPathComponent("half.jpg"))
        func report(_ path: String) throws -> String { String(decoding: TemplatePreview.report(path, in: folder), as: UTF8.self) }
        let bytes = try Data(contentsOf: folder.appendingPathComponent("preview.jpg")).count
        XCTAssertEqual(try report("./preview.jpg"), #"{"width":300,"height":200,"type":"image/jpeg","bytes":\#(bytes)}"#)
        XCTAssertTrue(try report("wrong.png").contains("contains a JPEG image"))
        XCTAssertTrue(try report("half.jpg").contains("is damaged"))
        XCTAssertTrue(try report("none.jpg").contains("does not exist"))
        XCTAssertTrue(try report("../project.json").contains("inside the template folder"))
    }
}
