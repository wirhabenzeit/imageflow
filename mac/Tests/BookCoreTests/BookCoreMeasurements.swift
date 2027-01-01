import XCTest
import Foundation
@testable import ImageFlowBookCore

/// How long the core takes on a book of 400 spreads and 10,000 photos. Not a check: it runs only when asked for, and in a
/// release build says something about the app (docs/development/native/document-core.md has the command).
final class BookCoreMeasurements: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IMAGEFLOW_BOOK_CORE_MEASURE"] == "1", "Set IMAGEFLOW_BOOK_CORE_MEASURE=1 to measure.")
    }

    func testALargeBook() throws {
        let golden = try Golden.edits(of: "everything").start, template = try golden.template()
        let (project, photos) = try Self.largeBook(golden)
        let ids = try LiveBook(project: project, photos: photos, template: template).spreads.map(\.id.text)
        print("MEASURE \(ids.count) spreads, 10,000 photos; project.json \(project.count / 1024) KB, photos.json \(photos.count / 1024) KB")

        measure("open", 20) { _ in _ = try LiveBook(project: project, photos: photos, template: template) }
        var session = LiveSession(book: try LiveBook(project: project, photos: photos, template: template))
        _ = session.book.projectFile()
        func operation(_ fields: [(String, JSON)]) -> JSON { .list([.record(fields)]) }
        let page = "every-9"
        let edits: [(String, (Int) -> JSON)] = [
            ("set_parameter", { n in operation([("op", .string("set_parameter")), ("scope", .string("box")), ("spread", .string(page)), ("owner", .string("hero")), ("key", .string("ratio")), ("value", .number(Double(n % 100) / 100 + 0.001))]) }),
            ("set_parameter of the document", { n in operation([("op", .string("set_parameter")), ("scope", .string("document")), ("key", .string("free")), ("value", .number(Double(n + 1)))]) }),
            ("move_spread", { n in operation([("op", .string("move_spread")), ("spread", .string(page)), ("after", .string(n % 2 == 0 ? "days-1" : ids[ids.count - 5]))]) }),
            ("switch_layout", { n in operation([("op", .string("switch_layout")), ("spread", .string("pages-9")), ("page", .string("left")), ("definition", .string(n % 2 == 0 ? "gridPage" : "photo"))]) }),
            ("swap_content", { n in operation([("op", .string("swap_content")), ("from", .record([("spread", .string(page)), ("box", .string("hero"))])), ("to", .record([("spread", .string("aside-\(n % 9 + 1)")), ("box", .string("hero"))]))]) }),
            ("drag_content", { n in operation([("op", .string("drag_content")), ("from", .record([("spread", .string(page)), ("box", .string("hero"))])), ("to", .record([("spread", .string("aside-\(n % 9 + 1)")), ("box", .string("hero"))]))]) }),
            ("set_photo_metadata", { n in operation([("op", .string("set_photo_metadata")), ("photo", .string("p\(n + 1)")), ("values", .record([("title", .string("Title \(n)"))]))]) }),
            ("replace_source", { n in operation([("op", .string("replace_source")), ("source", .string("p\(n + 1)")), ("with", .string("p\(n + 2)"))]) }),
            ("remove_sources", { n in operation([("op", .string("remove_sources")), ("kind", .string("photo")), ("sources", .list([.string("p\(n + 1)")]))]) }),
        ]
        for (name, edit) in edits {
            measure(name, 200) { n in
                let done = try session.apply(edit(n))
                XCTAssertFalse(done.change.isEmpty, name)
            }
            measure("  its undo", 90) { _ in _ = try session.undo() }
        }
        measure("project.json after an edit", 100) { n in
            try session.apply(edits[0].1(n))
            _ = session.book.projectFile()
        }

        let content = JObject()
        func version(_ change: (inout LiveSession) throws -> Void) throws -> BookVersion {
            var side = LiveSession(book: try LiveBook(project: project, photos: photos, template: template))
            try change(&side)
            return BookVersion(project: try XCTUnwrap(JSONParser.parse(side.book.projectFile()).object), photos: try XCTUnwrap(JSONParser.parse(side.book.photosFile()).object), content: content)
        }
        let base = try version { _ in }, local = try version { try $0.apply(edits[0].1(1)) }, remote = try version { try $0.apply(edits[2].1(0)) }
        measure("merge of two edits", 20) { _ in XCTAssertTrue(try mergeBooks(base: base, local: local, remote: remote).conflicts.isEmpty) }

        let manifests = try LegacySchema.load(project: project, photos: photos), digest = FileReading.digest(String(repeating: "a", count: 64))
        let files = Dictionary(uniqueKeysWithValues: SyncState.ownedFiles(of: manifests.project).map { (ExactString($0), digest) })
        measure("the revision for sync", 20) { _ in _ = try SyncState(manifests, files: files, template: [:]) }
        let state = try SyncState(manifests, files: files, template: [:]), snapshot = try state.snapshot(following: [])
        measure("a snapshot of \(snapshot.bytes.count / 1024) KB, read back", 20) { _ in _ = try state.snapshot(following: []) }
        measure("a snapshot read", 20) { _ in _ = try StateBlob.read(snapshot.bytes, digest: snapshot.digest) }
    }

    private func measure(_ name: String, _ count: Int, _ body: (Int) throws -> Void) {
        var times: [Double] = []
        for n in 0..<count {
            let start = DispatchTime.now().uptimeNanoseconds
            do { try body(n) } catch { return XCTFail("\(name): \(error)") }
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        times.sort()
        print(String(format: "MEASURE %@: median %.3f ms, 95%% %.3f ms, most %.3f ms (%d times)", name, times[count / 2], times[min(count - 1, count * 95 / 100)], times[count - 1], count))
    }

    /// The spreads of the `everything` book again and again, with IDs of their own, and photos up to 10,000.
    static func largeBook(_ golden: Golden, spreadCount: Int = 400, photoCount: Int = 10_000) throws -> (project: [UInt8], photos: [UInt8]) {
        let project = try XCTUnwrap(JSONParser.parse(golden.text("project")).object), sample = try XCTUnwrap(JSONParser.parse(golden.text("photos")).object)
        let photos = JObject(), entries = sample.entries
        var taken = 0
        func addPhoto() -> String {
            taken += 1
            let id = "p\(taken)", entry = entries[taken % entries.count].value.clone()
            entry.object?["path"] = .string("photos/\(id).jpg")
            photos[id] = entry
            return id
        }
        func givePhotos(_ value: JSON) {
            if let object = value.object {
                if object.string("photo") != nil { object["photo"] = .string(addPhoto()) }
                for item in object.allValues { givePhotos(item) }
            }
            for item in value.array?.items ?? [] { givePhotos(item) }
        }
        let spreads = try XCTUnwrap(project.array("spreads")), all = spreads.items, middle = all.dropFirst().dropLast()
        var made = [all[0]]
        for n in 0..<spreadCount - 2 {
            let spread = middle[middle.startIndex + n % middle.count].clone()
            spread.object?["id"] = .string((spread.object?.string("id") ?? "") + "-\(n / middle.count + 1)")
            made.append(spread)
        }
        made.append(all[all.count - 1])
        for spread in made { givePhotos(spread) }
        while taken < photoCount { _ = addPhoto() }
        spreads.items = made
        return (JSONText.file(project), JSONText.file(photos))
    }
}
