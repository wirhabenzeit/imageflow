import ImageFlowBookCore
import ImageFlowPictures
import XCTest
@testable import ImageFlowUI

/// What the Inspector says of an asset, and how the words of a photo are edited.
@MainActor
final class AssetInspectorTests: XCTestCase {
    private func item(_ kind: AssetKind = .photo, _ id: String = "a", _ provider: SourceProvider = .lightroom, _ state: PictureReport.State = .available) -> AssetItem {
        var item = AssetItem(kind == .photo ? .photo(.init()) : kind == .text ? .text(.init()) : .file, source: id, name: id, fileName: id, provider: provider)
        item.state = state
        return item
    }

    func testAFieldIsEnteredForThePhotoItWasTypedFor() {
        let model = AssetInspectorModel()
        var entered: [String] = []
        model.onField = { photo, field, value in entered.append("\(photo).\(field.key)=\(value ?? "nil")") }
        var photo = AssetInspectorModel.Photo()
        photo.provided = ["title": "Of Lightroom"]
        model.show(item(), .photo(photo))
        let title = model.fields[0]
        XCTAssertEqual([title.text, title.placeholder], ["", "Of Lightroom"])
        XCTAssertFalse(title.isChanged)
        // Entered and left again, there is nothing to enter.
        title.text = ""
        title.commit()
        XCTAssertEqual(entered, [])

        title.text = "Mine"
        XCTAssertEqual(model.uncommitted?.value, "Mine")
        // The book says something of the photo again meanwhile: what is typed stays.
        model.show(item(), .photo(photo))
        XCTAssertEqual(title.text, "Mine")
        // Another photo is selected with the words still in the field.
        model.show(item(.photo, "b"), .photo(.init()))
        XCTAssertEqual(entered, ["a.title=Mine"])
        XCTAssertEqual(model.fields[0].text, "")

        photo.own = ["title": "Mine"]
        model.show(item(), .photo(photo))
        XCTAssertTrue(model.fields[0].isChanged)
        model.fields[0].revert()
        XCTAssertEqual(entered.last, "a.title=nil")
        // The book did not take it: the field has what the book has.
        model.fields[0].text = "Refused"
        model.fields[0].commit()
        model.fields[0].discard()
        XCTAssertEqual(model.fields[0].text, "Mine")
        XCTAssertNil(model.uncommitted)
    }
}
