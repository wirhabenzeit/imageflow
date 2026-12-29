#if canImport(ImageFlow)
import CoreGraphics
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers
import XCTest

/// The covers of books that the Finder shows (mac/Sources/ThumbnailExtension). The target compiles BookThumbnailRenderer.swift itself, as the app does not have it.
@MainActor
final class ThumbnailRendererAppTests: AppTestCase {
    private let red = Color(230, 20, 20), blue = Color(20, 20, 230), green = Color(20, 200, 20)

    func testTheStarterBookShowsThePhotoOfItsFirstSheet() throws {
        let book = try starterBook()
        for (maximum, scale) in [(CGSize(width: 256, height: 256), 2.0), (CGSize(width: 512, height: 300), 1), (CGSize(width: 32, height: 32), 2)] {
            let thumbnail = try XCTUnwrap(BookThumbnailRenderer(book: book, fitting: maximum, scale: scale)), image = try XCTUnwrap(thumbnail.image(scale: scale))
            XCTAssertLessThanOrEqual(thumbnail.size.width, maximum.width)
            XCTAssertLessThanOrEqual(thumbnail.size.height, maximum.height)
            XCTAssertTrue(thumbnail.size.width == maximum.width || thumbnail.size.height == maximum.height, "It fills what was asked for: \(thumbnail.size)")
            XCTAssertEqual([image.width, image.height], [Int((thumbnail.size.width * scale).rounded(.up)), Int((thumbnail.size.height * scale).rounded(.up))])
        }
        // The same picture as of a book that has this photo alone, and another than that of the next sheet.
        let shown = try pixels(of: book)
        for (photo, isShown) in [("sunset", true), ("peaks", false)] {
            let other = try makeBook("Only \(photo)", project: ["spreads": [sheet(["hero": ["photo": "one"]])]], photos: ["one": ["path": "photos/one.jpg"]])
            try FileManager.default.copyItem(at: book.appendingPathComponent("photos/\(photo).jpg"), to: other.appendingPathComponent("photos/one.jpg"))
            XCTAssertEqual(try pixels(of: other) == shown, isShown, photo)
        }
    }

    func testTheCoverComesBeforeTheSheets() throws {
        let photos = ["a": ["path": "photos/a.png"], "b": ["path": "photos/b.png"]]
        var project: [String: Any] = ["cover": ["definition": "cover", "boxes": ["hero": ["photo": "b"]]], "spreads": [sheet(["hero": ["photo": "a"]])]]
        let book = try makeBook(project: project, photos: photos)
        try write(red, to: "photos/a.png", in: book)
        try write(blue, to: "photos/b.png", in: book)
        XCTAssertEqual(try middle(of: book), blue)

        // Without a photo on the cover it is the first of the sheets. The main photo of a layout is before the others.
        project = ["cover": ["definition": "cover", "boxes": ["hero": ["text": "a"]]], "spreads": [sheet([:]), sheet(["another": ["photo": "b"], "hero": ["photo": "a"]])]]
        try write(project, to: "project.json", in: book)
        XCTAssertEqual(try middle(of: book), red)

        // A sheet that is split shows its pages.
        var split = sheet(["hero": ["photo": "a"]])
        split["split"] = true
        split["pages"] = ["right": ["boxes": ["hero": ["photo": "b"]]]]
        try write(["spreads": [split]], to: "project.json", in: book)
        XCTAssertEqual(try middle(of: book), blue)
    }

    func testAPhotoThatIsNotInTheBookIsPassedOver() throws {
        let ids = ["lightroom", "linked", "missing", "unknown", "broken"], spreads = (ids + ["file"]).map { sheet(["hero": ["photo": $0]]) }
        let outside = folder.appendingPathComponent("linked.png")
        try write(red, to: outside)
        let book = try makeBook(project: ["spreads": spreads], photos: [
            "lightroom": ["lightroom": ["catalog": "0123456789", "uuid": "0123456789"]], "linked": ["path": outside.path, "linked": true], "missing": ["path": "photos/missing.png"],
            "broken": ["path": "photos/broken.png"], "file": ["path": "photos/file.png"]])
        try Data("no picture".utf8).write(to: book.appendingPathComponent("photos/broken.png"))
        try write(green, to: "photos/file.png", in: book)
        XCTAssertEqual(try middle(of: book), green)

        // One that is still in the book (photos.json) on no sheet is better than none.
        try write(["spreads": [sheet(["hero": ["photo": "lightroom"]])]], to: "project.json", in: book)
        XCTAssertEqual(try middle(of: book), green)
    }

    func testAPhotoRemovedFromTheBookIsNeverShown() throws {
        // Removing a photo from a book drops its entry from photos.json while leaving its file in photos/ for Undo.
        let book = try makeBook("Removed", project: ["title": "Clean cover", "spreads": []], photos: [:])
        let expectedTitleCard = try pixels(of: book)
        try write(red, to: "photos/removed.png", in: book)
        XCTAssertEqual(try pixels(of: book), expectedTitleCard, "Orphaned files in photos/ must not appear")

        // Also when photos.json is missing altogether.
        try FileManager.default.removeItem(at: book.appendingPathComponent("photos.json"))
        XCTAssertEqual(try pixels(of: book), expectedTitleCard)
    }

    func testABookWithoutPhotosShowsItsTitle() throws {
        let book = try makeBook("Empty", project: ["title": "A week on Senja", "spreads": []]), bare = try makeBook("Bare", project: ["title": "   ", "spreads": []])
        try FileManager.default.removeItem(at: bare.appendingPathComponent("photos.json"))
        let image = try XCTUnwrap(BookThumbnailRenderer(book: book, fitting: CGSize(width: 256, height: 256), scale: 2)?.image(scale: 2))
        XCTAssertEqual([image.width, image.height], [384, 512])
        XCTAssertGreaterThan(try lightPixels(image), 500, "The title is there")
        XCTAssertNotEqual(try pixels(of: book), try pixels(of: bare), "Without a title it is the name of the folder")
        // As small as in a list, only the cover is drawn.
        let small = try XCTUnwrap(BookThumbnailRenderer(book: book, fitting: CGSize(width: 32, height: 32), scale: 1)?.image(scale: 1))
        XCTAssertEqual(try lightPixels(small), 0)
        // Any title, and any shape.
        for title in ["", String(repeating: "Donaudampfschifffahrtsgesellschaft", count: 40), String(repeating: "one two three ", count: 100), "山と海 🏔️"] {
            try write(["title": title, "spreads": []], to: "project.json", in: book)
            XCTAssertNotNil(BookThumbnailRenderer(book: book, fitting: CGSize(width: 300, height: 60), scale: 2)?.image(scale: 2))
            XCTAssertGreaterThan(try lightPixels(try XCTUnwrap(BookThumbnailRenderer(book: book, fitting: CGSize(width: 256, height: 256), scale: 1)?.image(scale: 1))), 50, title)
        }
    }

    func testNothingOutsideTheBookIsRead() throws {
        let files = FileManager.default, secret = folder.appendingPathComponent("secret.png")
        try write(red, to: secret)
        let away = folder.appendingPathComponent("away", isDirectory: true)
        try files.createDirectory(at: away, withIntermediateDirectories: true)
        try write(red, to: away.appendingPathComponent("secret.png"))
        let book = try makeBook(project: ["spreads": [sheet(["hero": ["photo": "secret"]])]])
        try files.createSymbolicLink(at: book.appendingPathComponent("file-link.png"), withDestinationURL: secret)
        try files.createSymbolicLink(at: book.appendingPathComponent("folder-link"), withDestinationURL: away)
        let empty = try pixels(of: book)
        for path in ["../secret.png", "photos/../../secret.png", "./../secret.png", secret.path, "/" + secret.path, "file-link.png", "folder-link/secret.png", "../\(book.lastPathComponent)/../secret.png", "", ".", "photos"] {
            try write(["secret": ["path": path]], to: "photos.json", in: book)
            XCTAssertEqual(try pixels(of: book), empty, "Read by “\(path)”")
        }
        // Not among unplaced photos.json entries either, and not by a photos folder that is elsewhere.
        try files.createSymbolicLink(at: book.appendingPathComponent("photos/link.png"), withDestinationURL: secret)
        try write(["unplaced": ["path": "photos/link.png"]], to: "photos.json", in: book)
        XCTAssertEqual(try pixels(of: book), empty)
        try files.removeItem(at: book.appendingPathComponent("photos"))
        try files.createSymbolicLink(at: book.appendingPathComponent("photos"), withDestinationURL: away)
        try write(["unplaced": ["path": "photos/secret.png"]], to: "photos.json", in: book)
        XCTAssertEqual(try pixels(of: book), empty)
        // The same file in the book is read, so the paths above were refused and not the picture.
        try files.removeItem(at: book.appendingPathComponent("file-link.png"))
        try files.copyItem(at: secret, to: book.appendingPathComponent("file-link.png"))
        try write(["secret": ["path": "file-link.png"]], to: "photos.json", in: book)
        XCTAssertEqual(try middle(of: book), red)
    }

    func testAPhotoIsUpright() throws {
        // Wide as it is stored, blue at the left and red at the right. Turned clockwise it is tall, with blue at the top.
        let book = try makeBook(project: ["spreads": [sheet(["hero": ["photo": "a"]])]], photos: ["a": ["path": "photos/a.jpg"]]), file = book.appendingPathComponent("photos/a.jpg")
        try write(blue, red, to: file, orientation: 6)
        var ends = try ends(of: book)
        XCTAssertTrue(ends.isTall)
        XCTAssertEqual([ends.top, ends.bottom], [blue, red])

        // As its box turns and mirrors it, which is not in the file.
        try write(blue, red, to: file)
        ends = try self.ends(of: book)
        XCTAssertFalse(ends.isTall)
        XCTAssertEqual([ends.left, ends.right], [blue, red])
        for (rotation, isMirrored, expected) in [(90, false, [blue, red]), (270, false, [red, blue]), (90, true, [red, blue])] {
            try write(["spreads": [sheet(["hero": ["photo": "a", "rotation": rotation].merging(isMirrored ? ["mirror": true] : [:]) { $1 }])]], to: "project.json", in: book)
            ends = try self.ends(of: book)
            XCTAssertTrue(ends.isTall)
            XCTAssertEqual([ends.top, ends.bottom], expected, "\(rotation)° \(isMirrored)")
        }
        try write(["spreads": [sheet(["hero": ["photo": "a", "mirror": true]])]], to: "project.json", in: book)
        ends = try self.ends(of: book)
        XCTAssertEqual([ends.left, ends.right], [red, blue])
    }

    func testWhatIsNoBookHasNoThumbnail() throws {
        let files = FileManager.default, size = CGSize(width: 128, height: 128)
        let empty = folder.appendingPathComponent("Empty.imageflow", isDirectory: true), file = folder.appendingPathComponent("File.imageflow")
        try files.createDirectory(at: empty.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try write(red, to: "photos/a.png", in: empty)
        try Data("{}".utf8).write(to: file)
        for place in [empty, file, folder.appendingPathComponent("Missing.imageflow"), URL(string: "https://example.invalid/Book.imageflow")!] {
            XCTAssertNil(BookThumbnailRenderer(book: place, fitting: size, scale: 2), place.lastPathComponent)
        }
        try files.createDirectory(at: empty.appendingPathComponent("project.json"), withIntermediateDirectories: true)
        XCTAssertNil(BookThumbnailRenderer(book: empty, fitting: size, scale: 2))
        let book = try makeBook(project: ["spreads": []])
        for size in [CGSize.zero, CGSize(width: -1, height: 5), CGSize(width: CGFloat.infinity, height: 5)] { XCTAssertNil(BookThumbnailRenderer(book: book, fitting: size, scale: 2)) }
    }

    func testABookThatCannotBeReadIsStillOne() throws {
        let book = try makeBook("Broken", project: [:]), size = CGSize(width: 128, height: 128), json = book.appendingPathComponent("project.json")
        for text in ["", "{\"title\": ", "[1, 2]", "{\"title\": 7, \"cover\": [], \"spreads\": {\"a\": 1}}", "{\"spreads\": [null, 1, {\"boxes\": [1]}, {\"boxes\": {\"a\": {\"photo\": 1}}}]}", String(repeating: "[", count: 100_000)] {
            try Data(text.utf8).write(to: json)
            XCTAssertNotNil(BookThumbnailRenderer(book: book, fitting: size, scale: 2)?.image(scale: 2), String(text.prefix(40)))
        }
        // Larger than any book's, of which no more than the start is read.
        try write(["title": "A title", "spreads": []], to: "project.json", in: book)
        let small = try pixels(of: book)
        let handle = try FileHandle(forWritingTo: json)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: UInt8(ascii: " "), count: 9 << 20))
        try handle.close()
        XCTAssertNotEqual(try pixels(of: book), small, "It has the name of the folder in place of the title")
    }

    func testTheSizeIsWithinWhatIsAskedFor() throws {
        let book = try makeBook(project: ["spreads": [sheet(["hero": ["photo": "a"]])]], photos: ["a": ["path": "photos/a.png"]])
        try write(red, to: "photos/a.png", in: book, width: 900, height: 100)
        // No book is as wide as a panorama.
        let wide = try XCTUnwrap(BookThumbnailRenderer(book: book, fitting: CGSize(width: 300, height: 300), scale: 1))
        XCTAssertEqual(wide.size, CGSize(width: 300, height: 200))
        XCTAssertEqual(try middle(of: book), red)
        XCTAssertEqual(BookThumbnailRenderer(book: book, fitting: CGSize(width: 300, height: 300), minimum: CGSize(width: 250, height: 250), scale: 1)?.size, CGSize(width: 300, height: 250))
    }

    func testTheThumbnailProviderAndEmbeddedExtension() throws {
        // Exercise the QLThumbnailProvider subclass directly on a real book and on a non-book.
        let book = try starterBook()
        let (reply, error) = ThumbnailProvider.reply(for: book, maximumSize: CGSize(width: 256, height: 256), minimumSize: CGSize(width: 32, height: 32), scale: 2)
        XCTAssertNotNil(reply)
        XCTAssertNil(error)
        let missing = folder.appendingPathComponent("NotABook.imageflow", isDirectory: true)
        let (noReply, missingError) = ThumbnailProvider.reply(for: missing, maximumSize: CGSize(width: 256, height: 256), minimumSize: .zero, scale: 2)
        XCTAssertNil(noReply)
        XCTAssertEqual((missingError as? CocoaError)?.code, .fileReadCorruptFile)

        // Verify the embedded ImageFlowThumbnail.appex inside the running host app bundle.
        let plugIns = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let appex = try XCTUnwrap(Bundle(url: plugIns.appendingPathComponent("ImageFlowThumbnail.appex", isDirectory: true)))
        let info = try XCTUnwrap(appex.infoDictionary)
        let appId = try XCTUnwrap(Bundle.main.bundleIdentifier)
        XCTAssertEqual(appex.bundleIdentifier, appId + ".thumbnail")
        let ext = try XCTUnwrap(info["NSExtension"] as? [String: Any])
        XCTAssertEqual(ext["NSExtensionPointIdentifier"] as? String, "com.apple.quicklook.thumbnail")
        XCTAssertEqual(ext["NSExtensionPrincipalClass"] as? String, "ImageFlowThumbnail.ThumbnailProvider")
        let attrs = try XCTUnwrap(ext["NSExtensionAttributes"] as? [String: Any])
        XCTAssertTrue((attrs["QLSupportedContentTypes"] as? [String] ?? []).contains("ch.wirhabenzeit.imageflow.book"))
        XCTAssertNotNil(appex.executableURL.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil })
    }

    // MARK: Books

    private func sheet(_ boxes: [String: Any]) -> [String: Any] { ["id": UUID().uuidString, "definition": "photo", "params": [:] as [String: Any], "boxes": boxes] }
    private func makeBook(_ name: String = "Book", project: [String: Any], photos: [String: Any] = [:]) throws -> URL {
        let book = folder.appendingPathComponent(name + ".imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: book.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try write(["title": "A book"].merging(project) { $1 }, to: "project.json", in: book)
        try write(photos, to: "photos.json", in: book)
        return book
    }
    private func write(_ object: [String: Any], to path: String, in book: URL) throws { try JSONSerialization.data(withJSONObject: object).write(to: book.appendingPathComponent(path)) }
    private func write(_ color: Color, to path: String, in book: URL, width: Int = 120, height: Int = 90) throws { try write(color, to: book.appendingPathComponent(path), width: width, height: height) }
    /// A picture of one color, or with another one in its right half.
    private func write(_ left: Color, _ right: Color? = nil, to file: URL, width: Int = 120, height: Int = 90, orientation: Int = 1) throws {
        let context = try canvas(width, height)
        for (color, x) in [(left, 0), (right ?? left, width / 2)] {
            context.setFillColor(CGColor(srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: width, height: height))
        }
        let type = file.pathExtension == "png" ? UTType.png : .jpeg
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(target))
    }

    // MARK: Pictures

    /// Equal to one that is nearly the same: a JPEG and the colors of a display change a little.
    private struct Color: Equatable, CustomStringConvertible {
        let red: Int, green: Int, blue: Int
        init(_ red: Int, _ green: Int, _ blue: Int) { (self.red, self.green, self.blue) = (red, green, blue) }
        static func == (a: Color, b: Color) -> Bool { abs(a.red - b.red) < 16 && abs(a.green - b.green) < 16 && abs(a.blue - b.blue) < 16 }
        var description: String { "(\(red), \(green), \(blue))" }
    }
    private func canvas(_ width: Int, _ height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }
    /// RGBA, from the top row down.
    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try canvas(image.width, image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return [UInt8](UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: image.width * image.height * 4))
    }
    private func picture(of book: URL) throws -> CGImage { try XCTUnwrap(BookThumbnailRenderer(book: book, fitting: CGSize(width: 128, height: 128), scale: 2)?.image(scale: 2)) }
    private func pixels(of book: URL) throws -> [UInt8] { try bytes(picture(of: book)) }
    private func color(_ image: CGImage, _ x: Double, _ y: Double) throws -> Color {
        let bytes = try bytes(image), at = (Int(Double(image.height) * y) * image.width + Int(Double(image.width) * x)) * 4
        return Color(Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
    }
    private func middle(of book: URL) throws -> Color { try color(picture(of: book), 0.5, 0.5) }
    private func ends(of book: URL) throws -> (isTall: Bool, top: Color, bottom: Color, left: Color, right: Color) {
        let image = try picture(of: book)
        return (image.height > image.width, try color(image, 0.5, 0.1), try color(image, 0.5, 0.9), try color(image, 0.15, 0.5), try color(image, 0.9, 0.5))
    }
    private func lightPixels(_ image: CGImage) throws -> Int {
        let bytes = try bytes(image)
        return stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0] > 190 && bytes[$0 + 1] > 180 && bytes[$0 + 2] > 170 }.count
    }
}
#endif
