import XCTest
import ImageFlowLocations
@testable import ImageFlowPhotosFake
@testable import ImageFlowPhotosLibrary
@testable import ImageFlowPictures

/// Files that are chosen for a book, and originals that are looked for, with real files in a temporary folder.
final class FileImportTests: PicturesTestCase {
    private var book: URL { folder.appendingPathComponent("Book.imageflow") }
    private var outside: URL { folder.appendingPathComponent("outside") }
    private let red = testPicture(60, 40, (0.8, 0.1, 0.1)), blue = testPicture(60, 40, (0.1, 0.1, 0.8))

    private func write(_ data: Data, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
    private func out(_ name: String, _ data: Data) throws -> String {
        try write(data, outside.appendingPathComponent(name))
        return outside.realPath!.path + "/" + name
    }
    private func look(_ paths: [String], links: Bool = false, isExplicit: Bool = false, _ sources: [FileSource] = []) async throws -> FileImport {
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        return await FileImport.looking(at: paths, links: links, isExplicit: isExplicit, accept: [".csv"], sources: sources, in: book.realPath!.path, try store())
    }
    private func counts(_ own: FileImport) -> [Int] { [own.files.count, own.existing, own.skipped, own.failed] }

    func testWhatIsTakenAndWhatItBecomes() async throws {
        let paths = [try out("b ü?.JPG", red), try out("notes.md", Data("Hi".utf8)), try out("t.csv", Data("1".utf8)), try out("x.pdf", Data()), try out("bad.jpg", Data("no".utf8)), outside.path + "/none.jpg"]
        let own = try await look(paths)
        XCTAssertEqual(counts(own), [3, 0, 1, 2])
        XCTAssertEqual(own.files.map(\.kind), [.photo, .markdown, .file])
        XCTAssertEqual(own.files.map(\.title), ["b ü?", "notes", "t"])
        let first = own.files[0]
        XCTAssertNotNil(first.id.range(of: "^ph-[0-9a-f]{8}-[0-9a-f]{3}$", options: .regularExpression))
        XCTAssertEqual(first.path, "photos/" + first.id + "-b ü-.JPG")
        XCTAssertFalse(first.isLinked)
        let linked = try await look(paths, links: true)
        XCTAssertEqual(linked.files.map(\.path), Array(paths.prefix(3)))
        XCTAssertTrue(linked.files.allSatisfy(\.isLinked))
    }

    func testFolders() async throws {
        let first = try out("in/2.jpg", red)
        _ = try out("in/10.jpg", blue)
        _ = try out("in/.hidden.jpg", red)
        _ = try out("in/L.photoslibrary/z.jpg", testPicture(20, 20))
        _ = try out("in/deep/n.md", Data("N".utf8))
        try FileManager.default.createSymbolicLink(atPath: outside.path + "/in/round", withDestinationPath: outside.path)
        XCTAssertEqual(FileImport.walk([first, outside.realPath!.path + "/in"]).map(FileName.last), ["2.jpg", "10.jpg", "n.md"])
        let own = try await look([outside.path + "/in"])
        XCTAssertEqual(counts(own), [3, 0, 0, 0])
    }

    /// The same photo has the same bytes; a text is the same only as the book's own copy of a file of that name.
    func testWhatTheBookHas() async throws {
        let photo = try out("a.jpg", red), again = try out("other name.jpg", red), text = try out("n.md", Data("N".utf8)), twin = try out("m.md", Data("N".utf8)), linked = try out("l.jpg", blue)
        try write(red, book.appendingPathComponent("photos/ph-0123abcd-012-a.jpg"))
        try write(Data("N".utf8), book.appendingPathComponent("texts/tx-0123abcd-012-n.md"))
        let sources = [FileSource(.photo, "p", path: "photos/ph-0123abcd-012-a.jpg", isLinked: false), FileSource(.photo, "l", path: linked, isLinked: true),
                       FileSource(.markdown, "t", path: "texts/tx-0123abcd-012-n.md", isLinked: false)]
        var own = try await look([photo, again, text, twin, linked], sources)
        XCTAssertEqual(counts(own), [1, 4, 0, 0])
        XCTAssertEqual(own.files.first?.title, "m")
        // Asked for by themselves, a link of what the book has as a copy, and a copy of what it links, are new.
        own = try await look([photo, linked], links: true, isExplicit: true, sources)
        XCTAssertEqual(own.files.map(\.title), ["a"])
        own = try await look([photo, linked], isExplicit: true, sources)
        XCTAssertEqual(own.files.map(\.title), ["l"])
        // Twice in one import.
        own = try await look([photo, again])
        XCTAssertEqual(counts(own), [1, 1, 0, 0])
    }

    private func search(_ approvals: String = "{}") throws -> SourceSearch {
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        return try SourceSearch(folder: book.realPath!.path, locations: SourceLocations(nil, approvals: Data(approvals.utf8)), store: try store())
    }

    func testOriginalsInAFolder() throws {
        let photo = try out("new/a.jpg", red), other = try out("new/b.jpg", blue), text = try out("new/n.md", Data("N".utf8)), here = try out("new/here.csv", Data("1".utf8))
        _ = try out("new/one/c.jpg", red)
        _ = try out("new/two/c.jpg", red)
        func source(_ kind: FileSource.Kind, _ id: String, _ path: String) -> FileSource { FileSource(kind, id, path: path, isLinked: true) }
        let known = PictureHash.sha256(red), note = PictureHash.sha256(Data("N".utf8))
        let missing = [source(.photo, "a", "/old/a.jpg"), source(.photo, "b", "/old/b.jpg"), source(.photo, "c", "/old/c.jpg"), source(.photo, "u", "/old/b.jpg"), source(.markdown, "n", "/old/n.md"), source(.file, "f", here)]
        let (found, ambiguous) = try search().look(for: missing, in: outside.path + "/new", digests: ["photo:a": [known], "photo:b": [known], "photo:c": [known], "markdown:n": [note]])
        // `b` has other bytes now, of `u` none are known, and `f` is where it was and only not approved.
        XCTAssertEqual(found.map { $0.key + " " + $0.path }, ["photo:a " + photo, "markdown:n " + text, "file:f " + here])
        XCTAssertEqual(found.last?.accept, [".csv"])
        XCTAssertEqual(ambiguous.map(\.id), ["c"])
        XCTAssertNotEqual(other, photo)
    }
    func testOriginalsInFoldersThatWereChosenEarlier() async throws {
        let photo = try out("new/a.jpg", red), here = try out("new/here.md", Data("H".utf8)), note = try out("vault/deep/n.md", Data("N".utf8)), root = outside.realPath!.path
        for name in ["new/two/t.md", "vault/t.md"] { _ = try out(name, Data("T".utf8)) }
        let search = try search(), folders = [root + "/new", root + "/vault", root + "/vault/deep"]
        func source(_ id: String, _ path: String) -> FileSource { FileSource(.markdown, id, path: path, isLinked: true) }
        func digest(_ text: String) -> Set<String> { [PictureHash.sha256(Data(text.utf8))] }
        let missing = [FileSource(.photo, "a", path: "/old/a.jpg", isLinked: true), source("n", "/old/n.md"), source("t", "/old/t.md"), source("here", here), source("other", "/old/n.md")]
        let (found, tooLarge) = search.look(for: missing, inChosen: folders, digests: ["photo:a": [PictureHash.sha256(red)], "markdown:n": digest("N"), "markdown:t": digest("T"), "markdown:other": digest("O")])
        // `t` is in two of them; `n`, in two folders one in the other, is one file. That the book names a file is no reason to read it.
        XCTAssertEqual(found.map(\.key), ["photo:a", "markdown:n"])
        XCTAssertEqual(found.map(\.path), [photo, note])
        XCTAssertEqual(found.map(\.from), ["/old/a.jpg", "/old/n.md"])
        XCTAssertEqual(tooLarge, [])
        XCTAssertTrue(found.allSatisfy(\.isGone))
        let limited = search.look(for: missing, inChosen: folders, digests: ["markdown:n": digest("N")], limit: 3)
        XCTAssertEqual(limited.found, [])
        XCTAssertEqual(limited.tooLarge, [root + "/new"])

        // One on a disk that is not connected is not missing.
        XCTAssertTrue(source("n", "/Volumes/ImageFlow Test Disk/n.md").isOnAbsentVolume())
        XCTAssertTrue(source("n", root + "/vault/n.md").isOnAbsentVolume(volumes: root), "a folder that a disk has left")
        XCTAssertFalse(source("n", "/old/n.md").isOnAbsentVolume())

        // An open book looks once, and again for another source or in another folder.
        let once = ChosenFolders()
        XCTAssertFalse(once.begin([], in: ["/a"]))
        XCTAssertTrue(once.begin(["x"], in: ["/a"]))
        XCTAssertFalse(once.begin(["x"], in: ["/a"]))
        XCTAssertTrue(once.begin(["x", "y"], in: ["/a"]))
        XCTAssertFalse(once.begin(["y"], in: ["/a"]))
        XCTAssertTrue(once.begin(["y"], in: ["/a", "/b"]))
    }

    func testWhatIsCopiedIntoTheBook() async throws {
        let library = FakePhotosLibrary(status: "authorized", assets: [.init(local: "LOCAL-1/L0/001", cloud: "CLOUD-0001:001:x", width: 1600, height: 1200, color: "#336699")])
        let libraries = try PictureLibraries(.init(userData: folder.appendingPathComponent("user"), staging: folder.appendingPathComponent("staging"), version: "test", looksUpPlaces: false), photos: PhotosLibrarySource(library))
        let photo = try XCTUnwrap(URL(fileURLWithPath: try out("a ü?.jpg", red)).realPath).path, text = try out("n.md", Data("N".utf8)), away = outside.realPath!.path + "/away.md", made = folder.appendingPathComponent("made")
        for own in [made, book.appendingPathComponent("photos")] { try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true) }
        try write(blue, book.appendingPathComponent("photos/own.jpg"))
        let photos = try JSONSerialization.data(withJSONObject: ["linked": ["path": photo, "linked": true], "own": ["path": "photos/own.jpg"], "p1": ["photos": ["cloud": "CLOUD-0001:001:x", "name": "IMG_1.HEIC"]]])
        let project = try JSONSerialization.data(withJSONObject: ["texts": ["n": ["path": text, "linked": true], "away": ["path": away, "linked": true], "own": "texts/own.md"]])
        let approvals = try JSONSerialization.data(withJSONObject: ["photo:linked": ["path": photo], "markdown:n": ["path": text], "markdown:away": ["path": away]])
        let place = PicturesPlace(folder: book, locations: try SourceLocations(nil, approvals: approvals), state: nil), pictures = libraries.open(facts: nil) { _ in }
        await pictures.follow(photos: photos, project: project, at: place)
        await eventually("the previews") { await pictures.reports().values.allSatisfy { $0.state == .available } }
        func copies(_ keys: Set<String>?, mirrored: Bool = true) async -> BookCopies {
            await pictures.copies(of: keys, project: project, photos: photos, place: place, mirrored: { mirrored && $0 == "markdown:away" ? Data("From the mirror".utf8) : nil }, into: made) { _, _ in }
        }
        // All of them, but for those in the folder.
        let all = await copies(nil)
        XCTAssertEqual(all.items.map(\.key).sorted(), ["markdown:away", "markdown:n", "photo:linked", "photo:p1"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: all.items.map { ($0.key, $0.name) }), ["markdown:away": "away.md", "markdown:n": "n.md", "photo:linked": "a ü-.jpg", "photo:p1": "IMG_1.jpg"])
        XCTAssertEqual(all.missing.map(\.name) + all.unproduced, [])
        XCTAssertEqual(all.items.filter(\.isOwnCopy).map(\.key), ["markdown:away"])
        let contents = try Dictionary(uniqueKeysWithValues: all.items.map { ($0.key, try Data(contentsOf: $0.file)) })
        XCTAssertEqual(contents["photo:linked"], red)
        XCTAssertEqual(contents["markdown:n"], Data("N".utf8))
        XCTAssertEqual(contents["markdown:away"], Data("From the mirror".utf8))
        XCTAssertTrue(PicturePreview.isWhole(try XCTUnwrap(contents["photo:p1"])))
        // One that is nowhere: nothing is made.
        let before = library.imageRequests.count, none = await copies(nil, mirrored: false)
        XCTAssertEqual(none.missing.map(\.name), ["away.md"])
        XCTAssertEqual(library.imageRequests.count, before)
        let one = await copies(["markdown:n"], mirrored: false)
        XCTAssertEqual(one.items.map(\.key), ["markdown:n"])
        XCTAssertEqual(one.items.map(\.folder), ["texts"])
        await pictures.close()
    }

}
