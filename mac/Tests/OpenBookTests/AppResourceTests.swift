import XCTest
@testable import ImageFlowOpenBook

/// Where the app has what the build puts into it.
final class AppResourceTests: XCTestCase {
    private func app(_ info: String, _ resources: String) throws -> (Bundle, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true), app = folder.appendingPathComponent("Some.app", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let editor = app.appendingPathComponent(resources + "editor", isDirectory: true)
        try FileManager.default.createDirectory(at: editor, withIntermediateDirectories: true)
        try Data("page".utf8).write(to: editor.appendingPathComponent("editor.html"))
        try Data("[]".utf8).write(to: app.appendingPathComponent(resources + "own-templates.json"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "test." + UUID().uuidString, "CFBundlePackageType": "APPL"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent(info))
        return (try XCTUnwrap(Bundle(url: app)), app)
    }

    func testAMacAppHasThemInContentsAndAnIPadAppBesideTheProgram() throws {
        for (info, resources) in [("Contents/Info.plist", "Contents/Resources/"), ("Info.plist", "")] {
            let (bundle, app) = try app(info, resources), editor = bundle.appResource("editor", isDirectory: true), templates = bundle.appResource("own-templates.json")
            XCTAssertEqual(editor.resolvingSymlinksInPath().path, app.appendingPathComponent(resources + "editor").resolvingSymlinksInPath().path)
            XCTAssertNil(editor.baseURL)
            XCTAssertTrue(editor.hasDirectoryPath)
            XCTAssertEqual(try String(contentsOf: editor.appendingPathComponent("editor.html"), encoding: .utf8), "page")
            XCTAssertEqual(try String(contentsOf: templates, encoding: .utf8), "[]")
        }
    }
}
