import XCTest
@testable import ImageFlowBookDocument

final class DocumentLaunchTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-launch-" + UUID().uuidString, isDirectory: true)
    private var support: URL { home.appendingPathComponent("Library/Application Support", isDirectory: true) }

    func testACheckIsRefusedTheFoldersOfTheUser() throws {
        func refused(_ arguments: String...) throws -> Bool {
            let launch = try DocumentLaunch(["ImageFlow"] + arguments) { self.support }
            do { try launch.refuseFoldersOfUser(home: home.path) } catch { return true }
            return false
        }
        XCTAssertTrue(try refused(), "without a folder of its own it would be the user’s")
        XCTAssertTrue(try refused("--user-data", support.path + "/imageflow/"))
        XCTAssertTrue(try refused("--user-data", home.path + "/other", "--settings", support.path + "/ImageFlow/x"))
        XCTAssertFalse(try refused("--user-data", home.path + "/other", "--copies", home.path + "/copies"))
    }

    /// It has the ID of the installed app, so it can be started by a double click on a book.
    func testABuildForTestingICloudNeedsAFolderOfItsOwn() throws {
        func refused(_ iCloud: String?, _ arguments: String...) throws -> Bool {
            let launch = try DocumentLaunch(["ImageFlow"] + arguments, isRelease: true) { self.support }
            do { try launch.refuseFoldersOfUser(inICloud: iCloud, home: home.path) } catch { return true }
            return false
        }
        XCTAssertTrue(try refused("Development"))
        XCTAssertTrue(try refused("Development", "--book", "/a.imageflow"))
        for folder in ["ImageFlow", "imageflow/", "ImageFlow/test", "x/../ImageFlow"] { XCTAssertTrue(try refused("Development", "--user-data", support.path + "/" + folder), folder) }
        XCTAssertFalse(try refused("Development", "--user-data", home.path + "/test"))
        // The app of users, and a build without iCloud.
        for iCloud in ["Production", nil] { XCTAssertFalse(try refused(iCloud)) }
    }

    func testAReleaseBuildTakesOnlyTheFolderAndTheBooks() throws {
        let launch = try DocumentLaunch(["ImageFlow", "--user-data", "/data", "--settings", "/settings", "--state", "/state", "--copies", "/copies", "--book", "/a.imageflow"], isRelease: true) { self.support }
        XCTAssertEqual([launch.userData.path, launch.settings.path], ["/data", "/data"])
        XCTAssertNil(launch.state)
        XCTAssertNil(launch.copies)
        XCTAssertEqual(launch.books.map(\.path), ["/a.imageflow"])
    }
}
