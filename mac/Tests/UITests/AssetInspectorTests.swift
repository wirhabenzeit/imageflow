import XCTest
@testable import ImageFlowUI

/// What the Inspector says of an asset, and how the words of a photo are edited.
@MainActor
final class AssetInspectorTests: XCTestCase {
    private func item(_ kind: AssetKind = .photo, _ id: String = "a", _ provider: String = "lightroom", _ state: String = "available") -> AssetItem {
        var item = AssetItem(kind: kind, source: id, name: id, fileName: id, provider: provider)
        item.state = state
        return item
    }

    func testTheFactsOfAPhoto() {
        var photo = AssetInspectorModel.Photo()
        XCTAssertEqual(AssetInspectorModel.facts(photo), [])
        (photo.width, photo.height, photo.resolution, photo.captured) = (6000, 4000, 300, "2025-08-12T14:05:09")
        let facts = Dictionary(uniqueKeysWithValues: AssetInspectorModel.facts(photo).map { ($0.label, $0.value) })
        XCTAssertEqual(facts["Size"], "6000 × 4000 px · \(24.0.formatted(.number.precision(.fractionLength(1)))) MP")
        XCTAssertEqual(facts["Prints up to"], [50.8, 33.9].map { $0.formatted(.number.precision(.fractionLength(1))) }.joined(separator: " × ") + " cm at 300 ppi")
        // By the camera's clock, wherever this Mac is.
        XCTAssertTrue(facts["Captured"]?.contains("05") == true && facts["Captured"]?.contains("12") == true, facts["Captured"] ?? "")
        photo.isEstimated = true
        XCTAssertEqual(AssetInspectorModel.facts(photo).first?.label, "Modified")
        XCTAssertNil(AssetInspectorModel.captureText("someday", isEstimated: false))
    }

    func testTheFactsOfAText() {
        let text = AssetInspectorModel.Text("---\ntitle: Day\n---\n# One\n\nWe left.\n\n## Two\n", dialect: nil)
        XCTAssertEqual(AssetInspectorModel.facts(text).map(\.label), ["Length", "Headings"])
        XCTAssertEqual(AssetInspectorModel.facts(text).last?.value, "2")
        XCTAssertEqual(text.header.fields.map(\.name), ["title"])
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

    func testWhatIsOffered() {
        let model = AssetInspectorModel()
        func titles(_ item: AssetItem, _ details: AssetInspectorModel.Details) -> [String] {
            model.show(item, details)
            return model.actions.map(\.title)
        }
        let photo = AssetInspectorModel.Details.photo(.init())
        XCTAssertEqual(titles(item(), photo), ["Copy into Book…", "Show in Lightroom Classic"])
        XCTAssertEqual(titles(item(.photo, "a", "package"), photo), [])
        XCTAssertEqual(titles(item(.photo, "a", "photos", "denied"), photo), [])
        XCTAssertEqual(titles(item(.text, "t", "package"), .text(.init("x", dialect: nil), dialect: nil, program: nil)), ["Edit Text…"])
        XCTAssertEqual(titles(item(.text, "t", "linked"), .text(.init("x", dialect: nil), dialect: "obsidian", program: "Obsidian")), ["Edit Text…", "Open in Obsidian", "Copy into Book…"])
        var away = item(.text, "t", "linked", "missing"), copy = AssetInspectorModel.Text("x", dialect: nil)
        away.repairs = ["locate", "locate-folder"]
        XCTAssertEqual(titles(away, .text(nil, dialect: nil, program: nil)), ["Locate…"])
        copy.isCopy = true
        XCTAssertEqual(titles(away, .text(copy, dialect: nil, program: nil)), ["Edit Text…", "Locate…", "Copy into Book…"])
    }

    func testWhatNeedsAttention() {
        XCTAssertFalse(item().needsAttention)
        XCTAssertTrue(item(.photo, "a", "linked", "missing").needsAttention)
        var one = item()
        one.isOutOfDate = true
        XCTAssertTrue(one.needsAttention)
        (one.state, one.isPending) = ("unreadable", true)
        XCTAssertFalse(one.needsAttention)
    }
}
