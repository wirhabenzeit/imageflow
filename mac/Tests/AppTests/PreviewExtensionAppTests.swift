#if canImport(ImageFlow)
import CoreGraphics
@testable import ImageFlow
import ImageFlowOpenBook
import ImageIO
import PDFKit
import QuickLookUI
import UniformTypeIdentifiers
import XCTest

/// The pages of a book in Quick Look (mac/Sources/PreviewExtension), whose files the test target compiles itself, as the app does not have them. Whether macOS starts the extension and lets it read the folder of the
/// previews is seen only in the Finder.
@MainActor
final class PreviewExtensionAppTests: DrawnBookTestCase {
    private func write(_ project: [String: Any], photos: [String: Any] = [:], to name: String = "Book") throws -> URL {
        let book = folder.appendingPathComponent(name + ".imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: project).write(to: book.appendingPathComponent("project.json"))
        try JSONSerialization.data(withJSONObject: photos).write(to: book.appendingPathComponent("photos.json"))
        return book
    }
    private func read(_ pages: BookPages) throws -> PDFDocument { try XCTUnwrap(PDFDocument(data: pages.pdf())) }
    /// The colour in the middle of a page.
    private func middle(_ page: PDFPage?) throws -> [Int] {
        let image = try XCTUnwrap(page?.thumbnail(of: CGSize(width: 90, height: 60), for: .mediaBox).cgImage(forProposedRect: nil, context: nil, hints: nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        return pixel.prefix(3).map { Int($0) }
    }
    private func png(_ color: [CGFloat], width: Int = 600, height: Int = 400) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: color[0], green: color[1], blue: color[2], alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData(), target = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        return data as Data
    }

    /// What the app has drawn of a book and kept is what the extension finds: both name it alike.
    func testQuickLookShowsThePagesThatTheAppDrew() async throws {
        let place = try starterBook(), (document, book) = try await open(place), cache = services.windows.previews.folder
        try await drawn(book)
        let sheets = ids(book)
        try await wait(for: "the previews are kept", within: 60) { BookPages(book: place, previews: cache)?.sheets.compactMap(\.self).count == sheets.count }
        let pages = try XCTUnwrap(BookPages(book: place, previews: cache)), pdf = try read(pages)
        XCTAssertEqual(pdf.pageCount, sheets.count)
        XCTAssertEqual(pages.title, book.workspace.shownSheets?.info.title)
        for (index, url) in pages.sheets.enumerated() {
            let size = try XCTUnwrap(url.flatMap { (try? Data(contentsOf: $0)).flatMap(PreviewImage.pngDimensions) }), box = try XCTUnwrap(pdf.page(at: index)).bounds(for: .mediaBox)
            XCTAssertEqual(box.width / box.height, size.width / size.height, accuracy: 0.01, sheets[index])
        }
        XCTAssertEqual(try PreviewProvider.reply(for: place, previews: cache).title, pages.title)
        try await close(document)
    }

    func testASheetIsShownAsItWasDrawnLastAndAMissingOneSaysSo() throws {
        let previews = folder.appendingPathComponent("previews"), template = ["id": "photobook", "version": "3.0.0"]
        let project: [String: Any] = ["title": "Senja", "template": template, "cover": [:] as [String: Any], "spreads": [["id": "a"], ["id": "b"], ["id": "c"]]], book = try write(project)
        let cache = PreviewCache(previews, engine: "test", width: 600)
        let key = PreviewCache.bookKey(title: "Senja", templateID: "photobook", templateVersion: "3.0.0", folder: book, bookID: nil)
        func identity(_ content: String) -> PreviewCache.Identity { .init(bookKey: key, contentKey: content, templateHash: nil) }
        XCTAssertTrue(cache.store(try png([1, 0, 0]), places: nil, index: 0, spread: "a", identity: identity("before")))
        XCTAssertTrue(cache.store(try png([0, 0, 1]), places: nil, index: 2, spread: "c", identity: identity("before")))
        XCTAssertTrue(cache.store(try png([0, 1, 0]), places: nil, index: 0, spread: "a", identity: identity("after")))
        // A Finder copy elsewhere can have the same name, title, template and sheet IDs, but different pictures.
        let copy = try write(project, to: "Elsewhere/Book")
        XCTAssertTrue(try XCTUnwrap(BookPages(book: copy, previews: previews)).sheets.isEmpty, "A copy without previews must not show the original's pages")
        let replacementID = UUID().uuidString
        _ = try write(project.merging(["bookId": replacementID]) { $1 })
        XCTAssertTrue(try XCTUnwrap(BookPages(book: book, previews: previews)).sheets.isEmpty, "A different book at the same path must start without previews")
        _ = try write(project)
        // One of before that is still there, as of a sheet that is being drawn.
        let older = cache.url(index: 0, spread: "a", identity: identity("before"))
        try png([1, 0, 0]).write(to: older)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: older.path)
        // Of another book, and of a sheet that is gone.
        XCTAssertTrue(cache.store(try png([1, 1, 0]), places: nil, index: 0, spread: "b", identity: .init(bookKey: "other", contentKey: "", templateHash: nil)))
        XCTAssertTrue(cache.store(try png([1, 1, 0]), places: nil, index: 7, spread: "gone", identity: identity("before")))

        let pdf = try read(XCTUnwrap(BookPages(book: book, previews: previews)))
        XCTAssertEqual(pdf.pageCount, 3, "A cover without a picture is left out, as the format may have none")
        let first = try middle(pdf.page(at: 0)), last = try middle(pdf.page(at: 2))
        XCTAssertTrue(first[1] > 200 && first[0] < 60, "\(first)")
        XCTAssertTrue(last[2] > 200 && last[0] < 60, "\(last)")
        XCTAssertEqual(pdf.page(at: 1)?.string?.contains("has not been drawn on this Mac yet"), true)
        XCTAssertTrue(cache.store(try png([1, 0, 1]), places: nil, index: 0, spread: ".cover", identity: identity("after")))
        XCTAssertEqual(try read(XCTUnwrap(BookPages(book: book, previews: previews))).pageCount, 4)
    }

    func testABookThatWasNeverOpenHereShowsItsCoverAndWhatItIs() throws {
        let book = try write(["title": "Senja", "spreads": [["id": "a"]]], photos: ["one": [:] as [String: Any], "two": [:] as [String: Any]]), nowhere = folder.appendingPathComponent("nowhere")
        for previews in [nil, nowhere] {
            let pdf = try read(XCTUnwrap(BookPages(book: book, previews: previews))), words = pdf.string ?? ""
            XCTAssertEqual(pdf.pageCount, 1)
            for part in ["Senja", "1 spread · 2 photos", "Open the book in ImageFlow once"] { XCTAssertTrue(words.contains(part), "\(part): \(words)") }
        }
        // Any title, and a book that cannot be read.
        for project in [["title": String(repeating: "Donaudampfschifffahrtsgesellschaft ", count: 40)], ["title": 7], ["spreads": [1, ["id": 2]]], [:]] as [[String: Any]] {
            XCTAssertEqual(try read(XCTUnwrap(BookPages(book: try write(project, to: "Odd"), previews: nowhere))).pageCount, 1)
        }
        XCTAssertNil(BookPages(book: folder.appendingPathComponent("None.imageflow"), previews: nil))
        XCTAssertThrowsError(try PreviewProvider.reply(for: nowhere, previews: nil))
    }

    /// As many as are looked at in a glance, and not so long that Quick Look gives up.
    func testALongBookIsCutAndMadeInTime() throws {
        let previews = folder.appendingPathComponent("previews"), ids = (0..<300).map { "s\($0)" }, book = try write(["title": "Long", "spreads": ids.map { ["id": $0] }])
        let cache = PreviewCache(previews, engine: "test", width: 2400), key = PreviewCache.bookKey(title: "Long", templateID: "", templateVersion: "", folder: book, bookID: nil), picture = try png([0.2, 0.5, 0.7], width: 2400, height: 1600)
        for (index, id) in ids.enumerated() { XCTAssertTrue(cache.store(picture, places: nil, index: index, spread: id, identity: .init(bookKey: key, contentKey: "", templateHash: nil))) }
        let pages = try XCTUnwrap(BookPages(book: book, previews: previews)), start = Date(), data = pages.pdf(), took = -start.timeIntervalSinceNow
        print("Quick Look: \(BookPages.most) pages in \(took) s, \(data.count >> 10) KB")
        XCTAssertLessThan(took, 15)
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(pdf.pageCount, BookPages.most + 1)
        XCTAssertEqual(pdf.page(at: BookPages.most)?.string?.contains("180 more spreads"), true)
    }

    func testTheExtensionIsInTheApp() throws {
        let appex = try XCTUnwrap(Bundle.main.builtInPlugInsURL.flatMap { Bundle(url: $0.appendingPathComponent("ImageFlowPreview.appex", isDirectory: true)) })
        XCTAssertEqual(appex.bundleIdentifier, try XCTUnwrap(Bundle.main.bundleIdentifier) + ".preview")
        let about = try XCTUnwrap(appex.infoDictionary?["NSExtension"] as? [String: Any]), attributes = try XCTUnwrap(about["NSExtensionAttributes"] as? [String: Any])
        XCTAssertEqual([about["NSExtensionPointIdentifier"] as? String, about["NSExtensionPrincipalClass"] as? String], ["com.apple.quicklook.preview", "ImageFlowPreview.PreviewProvider"])
        XCTAssertEqual(attributes["QLSupportedContentTypes"] as? [String], ["ch.wirhabenzeit.imageflow.book"])
        XCTAssertEqual(attributes["QLIsDataBasedPreview"] as? Bool, true)
    }
}
#endif
