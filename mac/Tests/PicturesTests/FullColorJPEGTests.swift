import CoreGraphics
import Foundation
@testable import ImageFlowPictures
import ImageIO
import XCTest

final class FullColorJPEGTests: XCTestCase {
    /// Thin saturated lines, whose colours a JPEG with halved colours blurs.
    private func lines(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1))
        for x in stride(from: 0, to: width, by: 7) { context.fill(CGRect(x: x, y: 0, width: 2, height: height)) }
        for y in stride(from: 0, to: height, by: 11) { context.fill(CGRect(x: 0, y: y, width: width, height: 1)) }
        return try XCTUnwrap(context.makeImage())
    }
    private func pixels(_ image: CGImage) throws -> [UInt8] {
        var all = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &all, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return all
    }
    /// The segments of the file up to its picture, by marker.
    static func segments(_ file: Data) -> [(marker: UInt8, contents: [UInt8])] {
        let bytes = [UInt8](file)
        var at = 2, all: [(UInt8, [UInt8])] = []
        while at + 4 < bytes.count, bytes[at] == 0xff {
            let length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            all.append((bytes[at + 1], Array(bytes[(at + 4)..<(at + 2 + length)])))
            if bytes[at + 1] == 0xda { break }
            at += 2 + length
        }
        return all
    }

    func testTheColoursAreWholeAndTheTablesAreThoseOfQuality95() throws {
        // Sizes that are no multiple of a block, and more rows than there are restart markers.
        for (width, height) in [(203, 157), (1, 1), (8, 200), (64, 3)] {
            let image = try lines(width, height), file = try FullColorJPEG.encode(image, quality: 95), segments = Self.segments(file)
            let frame = try XCTUnwrap(segments.first { $0.marker == 0xc0 }).contents
            XCTAssertEqual([frame[7], frame[10], frame[13]], [0x11, 0x11, 0x11], "4:4:4")
            let tables = segments.filter { $0.marker == 0xdb }.map(\.contents)
            // As sharp writes them at quality 95.
            XCTAssertEqual(tables.map { Array($0.prefix(9)) }, [[0, 2, 1, 1, 1, 1, 1, 2, 1], [1, 2, 2, 2, 2, 2, 2, 5, 3]])
            XCTAssertTrue(segments.contains { $0.marker == 0xe2 && $0.contents.starts(with: Array("ICC_PROFILE".utf8)) })
            let read = try XCTUnwrap(CGImageSourceCreateWithData(file as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            XCTAssertEqual([read.width, read.height], [width, height])
            XCTAssertEqual(read.colorSpace?.name, CGColorSpace.sRGB)
            let most = zip(try pixels(image), try pixels(read)).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThan(most, 24, "\(width) × \(height)")
        }
        XCTAssertThrowsError(try FullColorJPEG.encode(lines(65536, 1), quality: 95))
    }

    /// The pictures of a printed page are written so (`PictureRenditions.print`).
    func testAPictureForPrintHasThem() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("print-jpeg-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let file = work.appendingPathComponent("photo.jpg")
        try testPicture(900, 600).write(to: file)
        let original = try XCTUnwrap(PictureSource(original: file).flatMap(PrintOriginal.init)), renditions = try PictureRenditions(folder: work.appendingPathComponent("cache"))
        let made = try await renditions.print(original.source.source, width: 300)
        let frame = try XCTUnwrap(Self.segments(Data(contentsOf: made)).first { $0.marker == 0xc0 }).contents
        XCTAssertEqual([frame[7], frame[10], frame[13]], [0x11, 0x11, 0x11])
        XCTAssertTrue(made.lastPathComponent.contains("-print"))
    }
}
