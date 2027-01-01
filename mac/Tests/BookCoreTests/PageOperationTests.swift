import XCTest
import Foundation
import ImageFlowBookCore

/// The operations of a page. The same file is read with the page's schema (tests/page-operations.test.ts), so the two cannot come apart: one that Swift does not know would be refused as the
/// user edits.
final class PageOperationTests: XCTestCase {
    func testEveryOperationOfThePageIsRead() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/page-operations.json")
        let operations = try JSONDecoder().decode([EditOperation].self, from: Data(contentsOf: file))
        XCTAssertGreaterThan(operations.count, 10)
        for operation in operations { if case .unread(let record) = operation { XCTFail("not read: \(record)") } }
        XCTAssertEqual(operations[2], .setParameter(ParameterAddress(sheet: "one", page: .left, key: "title"), to: .text("Arrival")))
        XCTAssertEqual(operations[5], .setCrop(BoxPlace("hero", of: "one", page: .right), Crop(centerX: 0.25, centerY: 0.5, zoom: 1.5)))
        XCTAssertEqual(operations.last, .swapContent(BoxPlace("hero", of: "one"), BoxPlace("hero", of: coverID)))
    }

    /// The rules refuse it with words of their own, which is no failure of the message.
    func testWhatIsNoOperationIsKeptAsItCame() throws {
        let sent = #"[{"op":"set_crop","spread":"one","box":"hero","centerX":"middle","centerY":0.5,"zoom":1}]"#
        guard case .unread(let record)? = try JSONDecoder().decode([EditOperation].self, from: Data(sent.utf8)).first else { return XCTFail("read") }
        XCTAssertEqual(record["centerX"]?.text, "middle")
    }
}
