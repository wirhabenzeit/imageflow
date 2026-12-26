import CoreGraphics
import ImageIO
import PDFKit
import XCTest
@testable import ImageFlowBookPages
@testable import ImageFlowPictures

final class PrintedBookTests: XCTestCase {
    private var folder: URL!
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/print")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("printed-book-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// A PDF of these objects, the first of which is the catalog.
    private func pdf(_ objects: [Data]) throws -> URL {
        var bytes = Data("%PDF-1.4\n".utf8), places: [Int] = []
        for (index, object) in objects.enumerated() {
            places.append(bytes.count)
            bytes += Data("\(index + 1) 0 obj\n".utf8) + object + Data("\nendobj\n".utf8)
        }
        let table = bytes.count
        bytes += Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for place in places { bytes += Data((String(format: "%010d", place) + " 00000 n \n").utf8) }
        bytes += Data("trailer\n<</Size \(objects.count + 1)/Root 1 0 R>>\nstartxref\n\(table)\n%%EOF\n".utf8)
        let file = folder.appendingPathComponent("printed.pdf")
        try bytes.write(to: file)
        return file
    }
    private func text(_ text: String) -> Data { Data(text.utf8) }
    private func stream(_ head: String, _ body: Data) -> Data { text("<<\(head)/Length \(body.count)>>\nstream\n") + body + text("\nendstream") }

    private func plan(_ more: String = #""forbidTransparency":true"#) throws -> PrintPlan {
        try JSONDecoder().decode(PrintPlan.self, from: text(#"{"outputWidth":100,"height":50,"pages":[{"where":"Page 1","trim":{"x":10,"y":11,"width":200,"height":100},"unavailable":false},"#
            + #"{"where":"Page 2","trim":{"x":1,"y":11,"width":200,"height":100},"unavailable":true}],"warnings":[{"message":"W","spread":"a"}],"errors":[{"message":"E","code":"c"}],\#(more)}"#))
    }
    /// Two pages of 100 × 50 mm as Chromium rounds them, the first with a photo and good fonts, the second with everything a printer may refuse.
    private func printed() throws -> URL {
        let photo = try Data(contentsOf: fixtures.appendingPathComponent("photo.jpg"))
        return try pdf([
            text("<</Type/Catalog/Pages 2 0 R>>"),
            text("<</Type/Pages/Count 2/Kids[3 0 R 4 0 R]>>"),
            text("<</Type/Page/Parent 2 0 R/MediaBox[0 0 283.2 141.6]/Contents 5 0 R/Resources<</XObject<</X 6 0 R>>/Font<</F 7 0 R>>/ExtGState<</G<</ca 1/BM/Normal/SMask/None>>>>>>>>"),
            text("<</Type/Page/Parent 2 0 R/MediaBox[0 0 283.2 141.6]/Contents 5 0 R/Resources<</Font<</A 10 0 R/B 11 0 R/C 12 0 R>>/ExtGState<</G<</ca .5>>>>>>>>"),
            stream("", text("q 283 0 0 141 0 0 cm /X Do Q")),
            stream("/Type/XObject/Subtype/Image/Width 900/Height 600/ColorSpace/DeviceRGB/BitsPerComponent 8/Filter/DCTDecode", photo),
            text("<</Type/Font/Subtype/Type0/BaseFont/ABCDEF+Inter-Regular/Encoding/Identity-H/DescendantFonts[8 0 R]>>"),
            text("<</Type/Font/Subtype/CIDFontType2/BaseFont/ABCDEF+Inter-Regular/CIDSystemInfo<</Registry(Adobe)/Ordering(Identity)/Supplement 0>>/FontDescriptor 9 0 R>>"),
            text("<</Type/FontDescriptor/FontName/ABCDEF+Inter-Regular/FontFile2 5 0 R>>"),
            text("<</Type/Font/Subtype/Type3/BaseFont/Drawn>>"),
            text("<</Type/Font/Subtype/TrueType/BaseFont/Helvetica/FontDescriptor 9 0 R>>"),
            text("<</Type/Font/Subtype/TrueType/BaseFont/Inter-Regular>>"),
        ])
    }

    func testThePagesGetTheirBoxesAndWhatAPrinterRefusesIsNamed() throws {
        let file = folder.appendingPathComponent("finished.pdf")
        let done = try PrintedBook.finish(printed(), plan(), fontNames: ["Inter-Regular"], to: file)
        XCTAssertEqual(done.warnings.map { [$0.message, $0.code, $0.spread] }, [["W", nil, "a"]])
        XCTAssertEqual(done.errors.first, .init(message: "E", code: "c"))
        XCTAssertEqual(Set(done.errors.dropFirst().map(\.message)), ["Page 2 · Type 3 font Drawn.", "Page 2 · Font outside the template bundle: Helvetica.", "Page 2 · Unembedded font Inter-Regular.",
                                                                     "Page 2 · Transparency is forbidden by the format."])
        let pdf = try XCTUnwrap(PDFDocument(url: file)), sheet = CGRect(x: 0, y: 0, width: 100 * 72 / 25.4, height: 50 * 72 / 25.4)
        for (index, trim) in [CGRect(x: 10, y: 11, width: 200, height: 100), CGRect(x: 1, y: 11, width: 200, height: 100)].enumerated() {
            let page = try XCTUnwrap(pdf.page(at: index))
            for (box, wanted) in [(PDFDisplayBox.mediaBox, sheet), (.cropBox, sheet), (.bleedBox, sheet), (.trimBox, trim)] {
                let is_ = page.bounds(for: box)
                for (a, b) in [(is_.minX, wanted.minX), (is_.minY, wanted.minY), (is_.width, wanted.width), (is_.height, wanted.height)] { XCTAssertEqual(a, b, accuracy: 0.01) }
            }
        }
        // The photo as it was printed, not encoded again.
        XCTAssertNotNil(try Data(contentsOf: file).range(of: Data(contentsOf: fixtures.appendingPathComponent("photo.jpg"))))

        let allowed = try PrintedBook.finish(printed(), plan(#""forbidTransparency":false,"maxFileSize":20000"#), fontNames: ["Inter-Regular"], to: file)
        XCTAssertFalse(allowed.errors.contains { $0.message.contains("ransparency") })
        XCTAssertEqual(allowed.errors.last?.code, "pdf-file-size")
    }

    func testAnotherNumberOrSizeOfPagesIsRefused() throws {
        let file = folder.appendingPathComponent("finished.pdf"), printed = try printed()
        let single = try JSONDecoder().decode(PrintPlan.self, from: text(#"{"outputWidth":100,"height":50,"pages":[],"forbidTransparency":false,"warnings":[],"errors":[]}"#))
        XCTAssertThrowsError(try PrintedBook.finish(printed, single, fontNames: [], to: file))
        let wide = try JSONDecoder().decode(PrintPlan.self, from: text(#"{"outputWidth":101,"height":50,"pages":[{"where":"1","trim":{"x":0,"y":0,"width":1,"height":1},"unavailable":false},{"where":"2","trim":{"x":0,"y":0,"width":1,"height":1},"unavailable":false}],"forbidTransparency":false,"warnings":[],"errors":[]}"#))
        XCTAssertThrowsError(try PrintedBook.finish(printed, wide, fontNames: [], to: file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAPDFTakesThePlaceOfTheOneBefore() throws {
        let made = folder.appendingPathComponent("made.pdf"), place = folder.appendingPathComponent("Book.pdf")
        try text("new").write(to: made)
        try text("old").write(to: place)
        try PrintedBook.save(made, at: place)
        XCTAssertEqual(try Data(contentsOf: place), text("new"))
        XCTAssertThrowsError(try PrintedBook.save(made, at: folder.appendingPathComponent("none/Book.pdf")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["Book.pdf", "made.pdf"])
    }

    // MARK: Photos

    private func pixels(_ file: URL) throws -> (size: [Int], bytes: [UInt8]) {
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { room in
            let context = CGContext(data: room.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return ([image.width, image.height], bytes)
    }
    /// A photo in Display P3, a third as wide, against what sharp makes of it for the Electron app.
    func testAPhotoIsScaledForPrintAsTheElectronAppDoes() async throws {
        let files = PagePictureFiles(renditions: try PictureRenditions(folder: folder.appendingPathComponent("renditions")))
        let original = try XCTUnwrap(PictureSource(original: fixtures.appendingPathComponent("photo.jpg")).flatMap(PrintOriginal.init))
        XCTAssertEqual([original.width, original.height], [900, 600])
        let own = try await pixels(files.file(original.source, .print(width: 300))), other = try pixels(fixtures.appendingPathComponent("by-sharp.png"))
        XCTAssertEqual(own.size, other.size)
        var sum = 0.0
        for index in own.bytes.indices where index % 4 != 3 { let off = Double(own.bytes[index]) - Double(other.bytes[index]); sum += off * off }
        let ratio = 10 * log10(255 * 255 / (sum / Double(own.bytes.count / 4 * 3)))
        XCTAssertGreaterThan(ratio, 34, "dB")
        print("Scaled for print: \(ratio) dB against sharp")
    }

    /// The words of the export are made from the findings, so nothing of one may be lost on the way.
    func testAFindingKeepsAllThatThePageSays() throws {
        let given = text(#"{"message":"M","code":"source-unavailable","spread":"a","where":"Page 1","cover":true,"box":"b","source":"p","page":"left","details":{"count":2,"size":"x"},"sourceKind":"photo","state":"offline","problem":"P","away":"lightroom"}"#)
        let again = try JSONEncoder().encode(JSONDecoder().decode(PrintPlan.Finding.self, from: given))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: again) as? NSDictionary, try JSONSerialization.jsonObject(with: given) as? NSDictionary)
    }

    func testTheCoverOfAProofIsItsFirstSheet() throws {
        let sheets = folder.appendingPathComponent("sheets.pdf"), cover = folder.appendingPathComponent("cover.pdf"), bound = folder.appendingPathComponent("bound.pdf")
        try FileManager.default.moveItem(at: printed(), to: sheets)
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = try XCTUnwrap(CGContext(cover as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        try PrintedBook.bind(cover: cover, before: sheets, to: bound)
        let pdf = try XCTUnwrap(PDFDocument(url: bound))
        XCTAssertEqual((0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.bounds(for: .mediaBox).width.rounded() }, [595, 283, 283])
        XCTAssertThrowsError(try PrintedBook.bind(cover: folder.appendingPathComponent("none.pdf"), before: sheets, to: bound))
    }
}
