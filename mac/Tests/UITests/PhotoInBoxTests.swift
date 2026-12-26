import ImageFlowBookCore
import SwiftUI
import XCTest
@testable import ImageFlowUI

/// Choosing a photo for a box, and the bar of one.
@MainActor
final class PhotoInBoxTests: XCTestCase {
    private let photos = [("a", "The pier", true), ("b", "Évening light", true), ("c", "Away", false), ("d", "Light on the pier", true), ("e", "Last", true)].map { PhotoChoice(id: $0.0, title: $0.1, isEnabled: $0.2) }

    func testFindingAPhoto() {
        XCTAssertEqual(PhotoChoice.matching("", in: photos).count, 5)
        XCTAssertEqual(PhotoChoice.matching("LIGHT", in: photos).map(\.id), ["b", "d"])
        XCTAssertEqual(PhotoChoice.matching("pier light", in: photos).map(\.id), ["d"])
        XCTAssertEqual(PhotoChoice.matching("evening", in: photos).map(\.id), ["b"])
    }
    func testTheArrowKeysPassOverAPhotoThatIsMissing() {
        func next(_ key: KeyEquivalent, _ from: String?) -> String? { PhotoChoice.next(key, from: from, in: photos, columns: 2) }
        XCTAssertEqual(next(.downArrow, nil), "a")
        XCTAssertEqual(next(.rightArrow, "b"), "d")
        XCTAssertEqual(next(.leftArrow, "d"), "b")
        XCTAssertEqual(next(.downArrow, "a"), "e", "the one below is missing")
        XCTAssertEqual(next(.downArrow, "d"), "d")
        XCTAssertEqual(next(.upArrow, "a"), "a")
    }

    func testTheCropAsNumbers() throws {
        let bar = EditBarController()
        var commands: [EditBarCommand] = []
        bar.onCommand = { commands.append($0) }
        bar.apply(EditBarSnapshot(kind: .crop, label: "Main photo", zoom: 1.5, maxZoom: 20, center: CGPoint(x: 0.25, y: 0.5)))
        XCTAssertEqual(bar.cropValues.visibleFields.map(\.label), ["Horizontal", "Vertical", "Zoom"])
        XCTAssertEqual(bar.cropValues.visibleFields.map(\.value), [.number(0.25), .number(0.5), .number(1.5)])
        let vertical = try XCTUnwrap(bar.cropValues.states.first { $0.field.label == "Vertical" })
        XCTAssertTrue(vertical.commit(.number(0.75)))
        XCTAssertEqual(commands, [.place("centerY", 0.75)])
        bar.turn(.flipVertical)
        XCTAssertEqual(commands.last, .turn(.flipVertical))
        // Another photo starts with nothing open.
        bar.cropPanel = .values
        bar.apply(EditBarSnapshot(kind: .crop, label: "Main photo", zoom: 1.6, maxZoom: 20, center: CGPoint(x: 0.25, y: 0.5)))
        XCTAssertEqual(bar.cropPanel, .values)
        bar.apply(EditBarSnapshot(kind: .crop, label: "Second photo", maxZoom: 20))
        XCTAssertNil(bar.cropPanel)
    }
}
