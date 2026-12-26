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
    private func open(originals: [String: PageContent.Original]? = nil) throws -> (book: PageBook, server: BookPageServer, content: PageContent, key: String) {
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
        let server = BookPageServer(app: app, files: PagePictureFiles(renditions: try PictureRenditions(folder: folder.appendingPathComponent("renditions"))), store: PageStore(limit: 100, largest: 60, most: 4))
        let book = try PageBook(content, id: given.string("id")!, scope: given.string("scope")!, files: OwnFiles())
        server.add(book)
        return (book, server, content, drawn.key)
    }

    /// Where two values differ. Numbers and texts count, the order of keys does not.
    private func differences(_ a: JSON?, _ b: JSON?, _ path: String = "") -> [String] {
        if let x = a?.object, let y = b?.object { return Set(x.keys + y.keys).sorted().flatMap { differences(x[$0], y[$0], path + "/" + $0) } }
        if let x = a?.array?.items, let y = b?.array?.items, x.count == y.count { return zip(x, y).enumerated().flatMap { differences($1.0, $1.1, path + "/\($0)") } }
        let words = { (value: JSON?) in value.map { String(decoding: JSONText.compact(Value($0)), as: UTF8.self) } ?? "nothing" }
        return words(a) == words(b) ? [] : ["\(path): \(words(a)) instead of \(words(b))"]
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

    /// The page's menu then has Open in Obsidian.
    func testATextOfAFolderOfNotesSaysWhatOpensIt() throws {
        var content = try open().content
        let vault = folder.appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vault.appendingPathComponent("Trips"), withIntermediateDirectories: true)
        let project = try XCTUnwrap(JSONParser.parse(content.book.project).object), texts = JObject()
        for (id, path) in [("tx-note", vault.path + "/Trips/A.md"), ("tx-plain", folder.path + "/B.md")] {
            texts[id] = .record([("path", .string(path)), ("linked", .bool(true))])
            var linked = LinkedDocument(problem: nil, state: .available)
            linked.contents = Data("Text".utf8)
            content.linked["markdown:" + id] = linked
        }
        project["texts"] = .object(texts)
        var documents = content.book.documents
        documents["project.json"] = Data(JSONText.compact(Value(.object(project))))
        content.book = BookSnapshot(revision: content.book.revision, folder: content.book.folder, documents: documents, resources: content.book.resources)
        let data = try XCTUnwrap(JSONParser.parse(try PageBook(content, id: "x", scope: "y", files: OwnFiles()).data).object), sources = try XCTUnwrap(data.object("sources"))
        XCTAssertEqual(sources.object("markdown:tx-note")?.object("openIn")?.string("label"), "Obsidian")
        XCTAssertNil(sources.object("markdown:tx-plain")?["openIn"])
        XCTAssertEqual(sources.object("markdown:tx-plain")?.string("state"), "available")
    }

    func testAddresses() async throws {
        let (book, server, content, key) = try open(), own = "https://render/render/" + book.id, keyed = "https://render/render/photos/\(book.scope)/0-\(key)/"
        func ask(_ url: String, _ upload: BookPageServer.Upload? = nil) async throws -> BookPageServer.Answer { let answer = await server.answer(url, upload: upload); return try XCTUnwrap(answer) }
        func file(_ url: String) async throws -> URL { if case .file(let file) = try await ask(url).body { return file }; throw CocoaError(.fileNoSuchFile) }

        let page = try await ask(own + "?view=sheet&spread=one")
        XCTAssertEqual(page.headers["content-type"], "text/html; charset=utf-8")
        XCTAssertEqual(page.headers["content-security-policy"], "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self' https://tiles.example.org; connect-src 'self' https://tiles.example.org; "
            + "img-src 'self' data: blob: https://tiles.example.org; worker-src 'self' blob:; child-src blob:; frame-ancestors https://editor; base-uri 'self'")
        for (url, type) in [(own + "/data", "application/json; charset=utf-8"), ("https://render/assets/index-1.js", "text/javascript"), ("https://render/render/\(given.string("hash")!)/template/template.js", "text/javascript"),
                            (own + "/template/template.css", "text/css"), (keyed + "photo/ph-file", "image/jpeg")] {
            let answer = try await ask(url)
            XCTAssertEqual([String(answer.status), answer.headers["content-type"], answer.headers["x-content-type-options"]], ["200", type, "nosniff"], url)
        }
        // Mirrored first, then turned: red, on the left before, is at the bottom.
        let turned = try await file(keyed + "turned/90m/photo/ph-file"), thumb = try await file(own + "/thumb/ph-file"), print = try await file(keyed + "proof-photo/ph-file/300"), whole = try await file(own + "/proof-photo/ph-file/5000")
        XCTAssertEqual(try [size(turned), size(thumb), size(print), size(whole)], [[750, 1000], [240, 180], [300, 225], [1000, 750]])
        for url in ["https://render/", "https://render/assets/..%2Findex.html", "https://render/assets/none.js", "https://render/render/none/data", own + "/template/..%2Fproject.json", own + "/photo/ph-gone", own + "/photo/ph-file/0",
                    own + "/turned/45/photo/ph-file", keyed.replacingOccurrences(of: key, with: String(repeating: "0", count: 64)) + "photo/ph-file", keyed + "photo/none"] {
            let answer = try await ask(url)
            XCTAssertEqual(answer.status, 404, url)
        }
        let elsewhere = await server.answer("https://example.org/render/" + book.id)
        XCTAssertNil(elsewhere)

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
