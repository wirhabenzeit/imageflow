import XCTest
@testable import ImageFlowBookCore

/// Random layout changes of one spread, checked for what a change may never do to a book's content (ADR 0009, sections 3 and 4).
final class LayoutPlanTests: XCTestCase {
    func testChangingLayoutsLosesNoContentAndLeavesTheFacingPage() throws {
        let boxes = #""hero":{"type":"photo","label":"Hero"},"second":{"type":"photo","label":"Second"},"words":{"type":"markdown","label":"Words"}"#
        func layout(_ span: String, _ boxes: String) -> String { #"{"label":"L","span":"\#(span)","parameters":{},"elements":{},"boxes":{\#(boxes)}}"# }
        let layouts = [("all", layout("spread", boxes)), ("one", layout("spread", #""hero":{"type":"photo","label":"Hero"}"#)), ("none", layout("spread", "")),
                       ("page", layout("page", #""hero":{"type":"photo","label":"Hero"},"words":{"type":"markdown","label":"Words"}"#)),
                       ("photo", layout("page", #""second":{"type":"photo","label":"Second"}"#))]
        let template = try Template(JSONParser.parse(#"{"parameters":{},"format":{"structure":{"facingPages":true}},"spreads":{"#
            + layouts.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}}"))
        var seed: UInt64 = 1
        func pick(_ count: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(count))
        }
        func text(_ object: JObject) -> String { String(decoding: JSONText.compact(Value(.object(object))), as: UTF8.self) }
        /// Every photo and text the spread holds: shown, kept on a page or set aside.
        func contents(_ value: Any) -> [String] {
            if let list = value as? [Any] { return list.flatMap(contents) }
            guard let object = value as? [String: Any] else { return [] }
            return object.flatMap { key, value in (key == "photo" || key == "text") && value is String ? [value as! String] : contents(value) }
        }
        func held(_ spread: JObject) throws -> [String] { contents(try JSONSerialization.jsonObject(with: Data(text(spread).utf8))).sorted() }

        // So that the run cannot pass without having held anything.
        var withContent = 0, besideAPage = 0
        for book in 0..<100 {
            var spread = try XCTUnwrap(JSONParser.parse(#"{"id":"s","definition":"all","params":{},"boxes":{},"elements":{}}"#).object)
            for step in 0..<40 {
                let isSplit = spread["split"]?.bool == true
                if pick(3) == 0 {
                    // New content in a box of the spread, or of a page it is shown as.
                    let state = isSplit ? spread.object("pages")?.object(["left", "right"][pick(2)]) : spread
                    let box = ["hero", "second", "words"][pick(3)]
                    guard let state, state.object("boxes")?.object(box) == nil else { continue }
                    state.child("boxes")[box] = .object(JObject([(box == "words" ? "text" : "photo", .string("\(book)-\(step)")), ("params", .record())]))
                    continue
                }
                let page: PageSide? = pick(2) == 0 ? nil : [.left, .right][pick(2)]
                let names = page == nil ? ["all", "one", "none"] : ["page", "photo"]
                let target = LayoutTarget(definition: names[pick(names.count)], page: page, side: [.left, .right][pick(2)])
                let before = text(spread), had = try held(spread), where_ = "book \(book), step \(step)"
                let change = try LayoutPlanner.plan(spread, target, template.layouts, random: countedBytes(from: step))
                XCTAssertEqual(text(spread), before, "planning changes nothing, \(where_)")
                XCTAssertEqual(text(try LayoutPlanner.plan(spread, target, template.layouts, random: countedBytes(from: step)).spread), text(change.spread), where_)
                XCTAssertEqual(try held(change.spread), had, "no content is lost or doubled, \(where_)")
                if had.count > 1 { withContent += 1 }
                if isSplit, let page, let facing = spread.object("pages")?.object(page.opposite.rawValue) {
                    XCTAssertEqual(change.spread.object("pages")?.object(page.opposite.rawValue).map(text), text(facing), "the facing page stays, \(where_)")
                    besideAPage += 1
                }
                spread = change.spread
            }
        }
        XCTAssertGreaterThan(withContent, 1000)
        XCTAssertGreaterThan(besideAPage, 100)
    }
}
