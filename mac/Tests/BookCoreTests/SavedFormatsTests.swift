import XCTest
@testable import ImageFlowBookCore

final class SavedFormatsTests: XCTestCase {
    /// What the app saves and syncs, as its schemas say it. It is a file, so that a change of a schema shows what it changes for the books there are: `npm run compat:report` compares it with what was
    /// released. `npm run generate:saved-formats` writes it.
    func testTheFileIsWhatTheSchemasSay() throws {
        let file = Golden.fixtures.appendingPathComponent("saved-formats.json"), text = String(decoding: JSONText.file(try XCTUnwrap(SavedFormats.described.record)), as: UTF8.self)
        if ProcessInfo.processInfo.environment["IMAGEFLOW_WRITE_SAVED_FORMATS"] != nil { try Data(text.utf8).write(to: file) }
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8) == text, "saved-formats.json is not what the schemas say. Run `npm run generate:saved-formats`, and look at what it changes.")
    }
}
