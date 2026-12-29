import XCTest
@testable import ImageFlowPictures

final class PreviewStoreBackupTests: PicturesTestCase {
    /// Read anew: a URL remembers what it was asked.
    private func isExcluded(_ path: String) throws -> Bool? {
        try URL(fileURLWithPath: path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
    }

    func testThePreviewsAreNotBackedUp() throws {
        let userData = folder.appendingPathComponent("ImageFlow"), store = try PicturePreviewStore(folder: PicturePreviewStore.folder(userData: userData))
        XCTAssertEqual(try isExcluded(store.folder.path), true)
        // Only they: what is beside them in the app's folder is the user's.
        XCTAssertEqual(try isExcluded(userData.path), false)
        XCTAssertEqual(try isExcluded(userData.appendingPathComponent("Cache").path), false)
        XCTAssertEqual(names(store.folder), [])
    }

    /// The Electron app made the folder, without the mark: it gets it, and keeps its previews.
    func testAFolderThatIsThereIsMarkedWhenItIsOpened() throws {
        let place = folder.appendingPathComponent("proxies"), digest = String(repeating: "a", count: 64), preview = testPicture(20, 20)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try preview.write(to: place.appendingPathComponent(digest + "-preview-v1.jpg"))
        XCTAssertEqual(try isExcluded(place.path), false)
        for _ in 0..<2 {
            XCTAssertEqual(try store().bytes(digest), preview)
            XCTAssertEqual(try isExcluded(place.path), true)
        }
    }

    func testAFolderThatCannotBeMarkedIsUsedAllTheSame() throws {
        let place = folder.appendingPathComponent("proxies"), digest = String(repeating: "b", count: 64)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try testPicture(20, 20).write(to: place.appendingPathComponent(digest + "-preview-v1.jpg"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.path) }
        let store = try store()
        XCTAssertEqual(try isExcluded(place.path), false)
        XCTAssertNotNil(store.path(digest))
    }
}
