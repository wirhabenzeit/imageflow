import XCTest
@testable import ImageFlowPhotosFake
@testable import ImageFlowPhotosLibrary

/// Photos dragged out of Photos, which come as files inside its library.
final class PhotosDropTests: XCTestCase {
    private let inside = "/Users/x/Pictures/Photos Library.photoslibrary/resources/derivatives/1.jpeg", video = "/Users/x/Pictures/Photos Library.photoslibrary/resources/derivatives/2.jpeg"
    private func library(_ status: String = "authorized", cloud: String = "C1") -> FakePhotosLibrary {
        FakePhotosLibrary(status: status, assets: [.init(local: "L1", cloud: cloud, width: 20, height: 10, color: "#ffffff")])
    }
    private var dragged: [DraggedPhoto] { [DraggedPhoto(local: "L1", file: inside, isImage: true), DraggedPhoto(local: "V1", file: video, isImage: false)] }
    private func refusal(_ paths: [String], _ dragged: [DraggedPhoto], _ library: FakePhotosLibrary) async -> String {
        do { _ = try await PhotosDrop.split(paths, dragged, library); return "" } catch { return error.localizedDescription }
    }

    func testPhotosAreLinkedAndOtherFilesAreLeft() async throws {
        let (photos, files) = try await PhotosDrop.split(["/a.jpg", inside, video, inside], dragged, library())
        XCTAssertEqual(photos.map { $0.cloud + " " + $0.local }, ["C1 L1"])
        XCTAssertEqual(files, ["/a.jpg"])
        // The user allowed some photos only, this one among them.
        let (chosen, _) = try await PhotosDrop.split([inside], dragged, library("limited"))
        XCTAssertEqual(chosen.map(\.cloud), ["C1"])
        // Nothing of Photos: it is not asked.
        let (none, all) = try await PhotosDrop.split(["/a.jpg", "/my.photoslibrary-notes/b.jpg"], [], library("denied"))
        XCTAssertEqual([none.count, all.count], [0, 2])
    }

    func testWhatIsRefused() async {
        let cases: [(String, [String], [DraggedPhoto], FakePhotosLibrary)] = [
            ("Drag it from the Photos app instead.", [inside], [], library()),
            ("Drag them from the Photos app instead.", [inside, video], [dragged[0]], library()),
            ("may not read the Photos library, so it cannot link this photo.", [inside], dragged, library("denied")),
            ("may not read the Photos library, so it cannot link this photo.", [inside], dragged, library("restricted")),
            ("needs macOS 15.2 or later", [inside], dragged, library("unsupported-system")),
            ("only still photos can", [video], dragged, library()),
            ("other than the System Photo Library", [inside], [DraggedPhoto(local: "L9", file: inside, isImage: true)], library()),
        ]
        for (words, paths, dragged, library) in cases {
            let said = await refusal(paths, dragged, library)
            XCTAssertTrue(said.contains(words), said)
        }
    }
}
