import ImageIO
import Photos
import XCTest
@testable import ImageFlowPhotosFake
@testable import ImageFlowPhotosLibrary

/// What the user allowed, and what may be read then.
final class PhotosAccessTests: XCTestCase {
    func testTheNamesOfTheSystemsAnswers() {
        let names: [(PHAuthorizationStatus, String, Bool)] = [(.authorized, "authorized", true), (.limited, "limited", true), (.denied, "denied", false), (.restricted, "restricted", false),
                                                              (.notDetermined, "notDetermined", false)]
        for (status, name, canRead) in names {
            XCTAssertEqual(PhotoKitLibrary.name(status), name)
            XCTAssertEqual(PhotosAccess.canRead(name), canRead, name)
        }
        for name in ["unsupported-system", "unsupported-build", ""] { XCTAssertFalse(PhotosAccess.canRead(name), name) }
    }

    /// The user chose some photos: those are read, and the others are not in the library.
    func testAPartOfTheLibraryIsReadLikeAllOfIt() async throws {
        let library = FakePhotosLibrary(status: "notDetermined", onRequest: "limited", assets: [.init(local: "L1", cloud: "C1", width: 20, height: 10, color: "#ffffff")])
        do { _ = try await library.facts(["L1"]); XCTFail("read before it was allowed") } catch {}
        let answer = await library.requestAccess()
        XCTAssertEqual(answer, "limited")
        let facts = try await library.facts(["L1", "L2"]), clouds = try await library.cloudIdentifiers(["L1", "L2"])
        XCTAssertEqual(facts.map { $0?.width }, [20, nil])
        XCTAssertEqual(clouds, ["C1", nil])
    }

    /// A `UIImage` has its turn beside its pixels, so it is made upright when it is written.
    func testAPictureIsWrittenUpright() throws {
        // 40 × 20, the left half black and the right half white.
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 20, y: 0, width: 20, height: 20))
        let picture = try XCTUnwrap(context.makeImage()), file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        // Where the black half is then, as a point from the top left, and the size.
        let cases: [(CGImagePropertyOrientation, Int, Int, Int, Int)] = [(.up, 5, 10, 40, 20), (.upMirrored, 35, 10, 40, 20), (.down, 35, 10, 40, 20), (.downMirrored, 5, 10, 40, 20),
                                                                         (.right, 10, 5, 20, 40), (.left, 10, 35, 20, 40), (.leftMirrored, 10, 5, 20, 40), (.rightMirrored, 10, 35, 20, 40)]
        for (orientation, x, y, width, height) in cases {
            let size = try PhotoKitLibrary.writeJPEG(picture, orientation, to: file.path, quality: 1)
            XCTAssertEqual(size, PhotosImageResult(width: width, height: height), "\(orientation.rawValue)")
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil)), written = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual([written.width, written.height], [width, height])
            XCTAssertLessThan(try brightness(written, x, y), 40, "\(orientation.rawValue): black")
            XCTAssertGreaterThan(try brightness(written, width - 1 - x, height - 1 - y), 215, "\(orientation.rawValue): white")
        }
    }
    private func brightness(_ image: CGImage, _ x: Int, _ y: Int) throws -> UInt8 {
        var pixel: [UInt8] = [0, 0, 0, 0]
        let one = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        try pixel.withUnsafeMutableBytes { bytes in
            try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                .draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel[0]
    }
}
