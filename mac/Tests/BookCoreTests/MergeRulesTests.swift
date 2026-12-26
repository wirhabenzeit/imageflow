import XCTest
@testable import ImageFlowBookCore

/// The parts of the merge on their own, and front matter as the `yaml` package reads and writes it.
final class MergeRulesTests: XCTestCase {
    /// `plainJson` of Generator/merge-rules/values.ts: a value with what JSON cannot hold spelled out.
    private func plain(_ value: JSON) -> JSON {
        switch value {
        case .number(let n) where !n.isFinite: return .string("§" + (n.isNaN ? "NaN" : n < 0 ? "-Infinity" : "Infinity"))
        case .number(let n) where n == 0 && n.sign == .minus: return .string("§-0")
        case .array(let a): return .list(a.items.map(plain))
        case .object(let o): return .record(o.entries.map { ($0.key, plain($0.value)) })
        default: return value
        }
    }
    private func rules(_ topic: String) throws -> Golden { try Golden.named("merge-rules/" + topic) }
    private func side(_ value: JSON?) throws -> MergeSide { try XCTUnwrap(value?.string.flatMap(MergeSide.init)) }
    private func mergeLines(_ item: JObject) throws -> (text: [UInt8], conflicted: Bool) {
        mergeTextLines(ArraySlice((item.string("base") ?? "").utf8), ArraySlice((item.string("local") ?? "").utf8), ArraySlice((item.string("remote") ?? "").utf8), prefer: try side(item["prefer"]))
    }

    /// What the reader leaves alone it has to say it does not support, and the merge then goes by lines. Those texts are counted here so that a change does not go unseen.
    func testYAMLAsTheYAMLPackage() throws {
        let golden = try rules("yaml"), writing = try rules("written")
        var unsupported: [String] = []
        golden.replay("YAML texts read", golden.items("cases")) { item in
            let item = try XCTUnwrap(item.object), text = item.string("text") ?? "", expected = item.string("result") ?? "", what = shown(.string(text))
            switch YAMLReader.read(text) {
            case .malformed: return expected == "errors" ? nil : "\(what): errors, not \(expected)"
            case .unreadable: return expected == "unreadable" ? nil : "\(what): unreadable, not \(expected)"
            case .unsupported:
                unsupported.append(what)
                return ["value", "circular"].contains(expected) ? nil : "\(what): readable, not \(expected)"
            case .value(let value, _):
                guard expected == "value" else { return "\(what): a value, not \(expected)" }
                let made = shown(plain(value))
                if !sameBytes(made, item.string("value") ?? "") { return "\(what): \(made), not \(item.string("value") ?? "")" }
                guard let written = item.string("written") else { return nil }
                return sameBytes(YAMLWriter.text(for: value), written) ? nil : "\(what): written as \(YAMLWriter.text(for: value))"
            }
        }
        print("GOLDEN \(golden.name) | YAML texts not supported: \(unsupported.count)")
        XCTAssertLessThanOrEqual(unsupported.count, 35, unsupported.joined(separator: "\n"))
        writing.replay("YAML texts written", writing.items("cases")) { item in
            let made = YAMLWriter.text(for: item.object?["value"] ?? .null), expected = item.object?.string("text") ?? ""
            return sameBytes(made, expected) ? nil : "\(shown(.string(made))), not \(shown(.string(expected)))"
        }
    }

    func testTextsAsTypeScript() throws {
        let golden = try rules("texts"), placeholders = try rules("placeholders"), lines = try rules("lines")
        lines.replay("line merges", lines.items("cases")) { item in
            let item = try XCTUnwrap(item.object), merged = try mergeLines(item), expected = item.object("result")
            return merged.text == Array((expected?.string("text") ?? "").utf8) && merged.conflicted == expected?["conflicted"]?.bool ? nil : shown(.object(item))
        }
        var byLine = 0, half = 0, asWritten = 0, byField = 0
        for (golden, name) in [(golden, "Markdown merges"), (placeholders, "merges with placeholders")] { golden.replay(name, golden.items("cases")) { item in
            let item = try XCTUnwrap(item.object), choose = item.object("choose"), expected = try XCTUnwrap(item.object("result"))
            if expected.has("halfCharacter") { half += 1; return nil }
            let versions = ["base", "local", "remote"].map { item.string($0) ?? "" }
            let merged = mergeMarkdown(versions[0], versions[1], versions[2], prefer: try side(item["prefer"])) { field, side in choose?.string(field ?? "").flatMap(MergeSide.init) ?? side }
            let conflicts = JSON.list(merged.conflicts.map { conflict in
                let winner = [("winner", JSON.string(conflict.winner.rawValue))]
                guard let field = conflict.field else { return .record(winner) }
                return .record([("field", .string(field)), ("local", conflict.local.map(plain) ?? .string("§undefined")), ("remote", conflict.remote.map(plain) ?? .string("§undefined"))] + winner)
            })
            if sameBytes(merged.text, expected.string("text") ?? "") && JSON.equal(conflicts, expected["conflicts"]) { return nil }
            if versions.contains(where: Self.hasUnsupportedHeader) { byLine += 1; return nil }
            // The lines are kept as they were written (KnownDifferenceTests).
            if JSON.equal(conflicts, expected["conflicts"]), sayTheSame(merged.text, expected.string("text") ?? "") { asWritten += 1; return nil }
            let sides = versions.map(Markdown.init)
            // A header with a placeholder is merged by field, where TypeScript has to do it by line; and one that was only respelled is an edit against its removal.
            if sides.contains(where: { !$0.collectionKeys.isEmpty }) || (sides[1].header == nil) != (sides[2].header == nil) { byField += 1; return nil }
            return "\(shown(.string(merged.text))) with \(shown(conflicts)) for \(shown(.object(item)))"
        } }
        print("GOLDEN \(golden.name) | Markdown texts merged by line, not by key: \(byLine); with the lines as they were: \(asWritten); by field where TypeScript does it by line, or conflicts it has not: \(byField); with half characters: \(half)")
        XCTAssertLessThanOrEqual(byLine, 6)
        XCTAssertLessThanOrEqual(half, 5)
        XCTAssertLessThanOrEqual(asWritten, 7)
        XCTAssertLessThanOrEqual(byField, 39)
    }
    private static func hasUnsupportedHeader(_ text: String) -> Bool {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let end = lines.indices.dropFirst().first(where: { trimmed(lines[$0]) == "---" || trimmed(lines[$0]) == "..." }) else { return false }
        if case .unsupported = YAMLReader.read(lines[1..<end].joined(separator: "\n")) { return true }
        return false
    }

    func testOrdersAndAncestorsAsTypeScript() throws {
        let sequences = try rules("sequences"), ancestors = try rules("ancestors")
        sequences.replay("orders", sequences.items("cases")) { item in
            let fields = item.array?.strings ?? [], ids = fields.map { $0.split(separator: " ").map(String.init) }
            let merged = mergeIDSequence(ids[0], ids[1], ids[2], prefer: try XCTUnwrap(MergeSide(rawValue: fields[4]))) { ids[3].contains($0) }
            return merged.ids == ids[5] && merged.movedConflicts == ids[6] && merged.conflicted == !ids[6].isEmpty ? nil : "\(merged.ids) for \(fields)"
        }
        ancestors.replay("histories", ancestors.items("cases")) { item in
            let item = try XCTUnwrap(item.object), a = ExactString(item.string("a") ?? ""), b = ExactString(item.string("b") ?? "")
            let commits = (item.array("commits")?.items ?? []).compactMap(\.array?.items).map { Commit(id: ExactString($0[0].string ?? ""), parents: texts($0[1]), createdAt: $0[2].string ?? "") }
            let history = CommitHistory(commits)
            return history.commonAncestor(of: a, and: b)?.id.text == item.string("common") && history.isAncestor(a, of: b) == item["isAncestor"]?.bool ? nil : shown(.object(item))
        }
    }

    /// Any text at all is read without a crash, and what the writer writes is read as the same value. (But for a byte order
    /// mark at the start, which the `yaml` package loses in the same way.)
    func testYAMLOfAnyText() throws {
        var state: UInt64 = 7
        func random(_ n: Int) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((state >> 33) % UInt64(n)) }
        let pieces = ["a", "b", ": ", ":", "- ", "-", "\n", "\n  ", "\n    ", " ", "\t", "\"", "'", "[", "]", "{", "}", ",", "&x ", "*x", "|", ">", "|-\n", ">+\n", "#", " # c", "? ", "!", "!!str ", "!!set ", "%", "---", "...", "é", "😀", "\\", "\\u12", "1", ".5", "~", "<<", "\r\n", "@", "`"]
        var values = 0
        for _ in 0..<(isFullRun ? 20_000 : 2000) {
            let text = (0..<1 + random(14)).map { _ in pieces[random(pieces.count)] }.joined()
            // A front matter is a mapping; the package itself loses a space of a lone text.
            guard case .value(let value, _) = YAMLReader.read(text), value.object != nil else { continue }
            values += 1
            guard case .value(let again, _) = YAMLReader.read(YAMLWriter.text(for: value)) else { return XCTFail("\(shown(.string(text))) is written as something else than YAML") }
            if !JSON.equal(value, again) { return XCTFail("\(shown(.string(text))) is \(shown(value)), and \(shown(again)) once written") }
        }
        XCTAssertGreaterThan(values, isFullRun ? 500 : 50)
        // The reader looks for the end of the line at each bracket: ten times as many take a hundred times as long.
        let count = isFullRun ? 50_000 : 5000
        for deep in [String(repeating: "[", count: count), String(repeating: "- ", count: count), String(repeating: "? ", count: count), (0..<(isFullRun ? 3000 : 1000)).map { String(repeating: " ", count: $0) + "a:\n" }.joined()] {
            if case .value = YAMLReader.read(deep) { XCTFail("nested too deeply") }
        }
    }
}

/// The tests that came with the corrections of issue 617, from tests/sync-merge.test.ts.
/// Whether two texts have the same front matter by value, whatever it is written like, and the same body.
func sayTheSame(_ a: String, _ b: String) -> Bool {
    let (a, b) = (Markdown(a), Markdown(b))
    return a.meta.record != nil && same(a.meta.record, b.meta.record) && a.body.elementsEqual(b.body)
}

final class FrontMatterMergeTests: XCTestCase {
    private func check(_ base: String, _ local: String, _ remote: String, _ prefer: MergeSide = .remote, text: String, conflicts: Int = 0, file: StaticString = #filePath, line: UInt = #line) {
        let merged = mergeMarkdown(base, local, remote, prefer: prefer)
        XCTAssertEqual(ExactString(merged.text), ExactString(text), file: file, line: line)
        XCTAssertEqual(merged.conflicts.count, conflicts, file: file, line: line)
    }
    private func crlf(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: "\r\n") }

    func testAFrontMatterThatEndsItsFileIsClosedBeforeABodyTheOtherSideAdds() {
        let base = "---\ntitle: Harbour\n---", titled = "---\ntitle: Harbour at dawn\n---", written = "---\ntitle: Harbour\n---\nBody.\n", expected = "---\ntitle: Harbour at dawn\n---\nBody.\n"
        for prefer in [MergeSide.local, .remote] {
            check(base, titled, written, prefer, text: expected)
            check(base, written, titled, prefer, text: expected)
        }
        check(crlf(base), crlf(written), crlf(titled), text: crlf(expected))
        check(base, written, "---\ntitle: Harbour # draft\n---", text: "---\ntitle: Harbour # draft\n---\nBody.\n")
        check(base, "---\ntitle: Harbour # draft\n---", titled, text: titled)
    }
    func testInfAndNaN() {
        let base = "---\ntitle: Harbour\nlow: -.inf\nodd: .nan\nlist: [.inf, 1]\n---\nOne.\nTwo.\n"
        func edit(_ from: String, _ to: String) -> String { base.replacingOccurrences(of: from, with: to) }
        check(base, edit("title: Harbour", "title: Dawn"), edit("Two", "Three"), text: edit("title: Harbour", "title: Dawn").replacingOccurrences(of: "Two", with: "Three"))
        check(base, edit("title: Harbour", "title: Dawn"), edit("-.inf", ".inf"), text: "---\ntitle: Dawn\nlow: .inf\nodd: .nan\nlist: [.inf, 1]\n---\nOne.\nTwo.\n")
        let conflicts = mergeMarkdown(base, edit("-.inf", ".inf"), edit("-.inf", ".nan")).conflicts
        XCTAssertEqual(conflicts.map(\.field), ["low"])
        XCTAssertEqual(conflicts.first?.local?.number, .infinity)
        XCTAssertEqual(conflicts.first?.remote?.number?.isNaN, true)
    }
    func testTaggedValuesAreMergedByLine() {
        let header = "---\ntitle: Harbour\nd: !!timestamp 2026-01-01\nb: !!binary aGk=\ns: !!set {x, y}\n---\n", base = header + "One.\nTwo.\nThree.\n"
        let third = header + "One.\nTwo.\nThird.\n"
        check(base, header + "First.\nTwo.\nThree.\n", third, text: header + "First.\nTwo.\nThird.\n")
        check(base, base.replacingOccurrences(of: "Harbour", with: "Dawn"), third, text: third.replacingOccurrences(of: "Harbour", with: "Dawn"))
        check("One.\nTwo.\n", header + "One.\nTwo.\n", "First.\nTwo.\n", text: header + "First.\nTwo.\n")
    }
    func testAFrontMatterThatRefersToItselfIsMergedByLine() {
        let header = "---\nd: &x\n  y: *x\n---\n", base = header + "One.\nTwo.\nThree.\n"
        check(base, header + "First.\nTwo.\nThree.\n", header + "One.\nTwo.\nThird.\n", text: header + "First.\nTwo.\nThird.\n")
        let shared = "---\na: &x {n: 1}\nb: *x\nt: 1\nu: 1\n---\n"
        XCTAssertTrue(mergeMarkdown(shared, shared.replacingOccurrences(of: "t: 1", with: "t: 2"), shared.replacingOccurrences(of: "u: 1", with: "u: 2")).conflicts.isEmpty)
    }
    func testABodyAfterAFrontMatterThatOneSideRemovedOrThatOnlyOneSideHas() {
        let base = "---\nt: 1\n---"
        check(base, "Body.\n", "---\nt: 2\n---", text: "---\nt: 2\n---\nBody.\n", conflicts: 1)
        // A comment is an edit, too.
        check(base, "Body.\n", "---\nt: 1 # one\n---", text: "---\nt: 1 # one\n---\nBody.\n", conflicts: 1)
        check("Body", "---\nt: 1\n---", "Body2\n", text: "---\nt: 1\n---\nBody2\n", conflicts: 1)
    }
    func testBlankLinesByteOrderMarksAndLineEndings() {
        let base = "---\nt: 1\n---", titled = "---\nt: 2\n---"
        check(base, "---\nt: 1\n---\n\nBody.\n", titled, text: "---\nt: 2\n---\n\nBody.\n")
        check("\u{feff}" + base, "\u{feff}---\nt: 1\n---\nBody.\n", "\u{feff}" + titled, text: "\u{feff}---\nt: 2\n---\nBody.\n")
        check(crlf(base), "---\nt: 1\n---\nBody.\n", crlf(titled), text: "---\r\nt: 2\r\n---\r\nBody.\n")
        check(base, crlf("---\nt: 1\n---\nBody.\n"), titled, text: "---\nt: 2\n---\nBody.\r\n")
    }
    /// #626: what was damaged by #624 and repaired by hand, or noted beside a value, is a change, though YAML reads the same.
    func testAHeaderThatOnlyReadsTheSameIsAChange() {
        let base = "---\ntitle: Harbour\ncreated:\n  \"{ date }\": null\nyear: 2026\n---\nOne.\n\nTwo.\n"
        let repaired = base.replacingOccurrences(of: "created:\n  \"{ date }\": null", with: "created: {{date}}"), noted = base.replacingOccurrences(of: "2026", with: "2026 # shot on film")
        for (mine, other) in [(repaired, "created: {{date}}\n"), (noted, "year: 2026 # shot on film\n")] {
            XCTAssertTrue(mine.contains(other))
            for (from, to) in [("Two", "Three"), ("title: Harbour", "title: Dawn")] {
                let expected = mine.replacingOccurrences(of: from, with: to), theirs = base.replacingOccurrences(of: from, with: to)
                for prefer in [MergeSide.local, .remote] {
                    check(base, mine, theirs, prefer, text: expected)
                    check(base, theirs, mine, prefer, text: expected)
                }
            }
        }
        for prefer in [MergeSide.local, .remote] { check(base, repaired, noted, prefer, text: repaired.replacingOccurrences(of: "2026", with: "2026 # shot on film")) }
        // Both have changed one line, and only one of them its value.
        let retitled = base.replacingOccurrences(of: "2026", with: "2027")
        for prefer in [MergeSide.local, .remote] { check(base, noted, retitled, prefer, text: retitled) }
        // Other ends of the lines are none.
        check(base, crlf(base), repaired, text: repaired.replacingOccurrences(of: "One.\n\nTwo.\n", with: "One.\r\n\r\nTwo.\r\n"))
    }

    /// #617, part 2: with other fields changed on each side, a line that nobody or only one side touched stays as it is written.
    func testAHeaderBothChangedKeepsItsLines() {
        let base = """
            ---
            # For the printer
            title: 'Harbour'   # working title
            film: 1.10
            frame: 12345678901234567890
            taken: 2026-01-01

            camera:   # borrowed
                body: "M6"
                # the lens
                iso: 0400
                stops: 1.10
            tags:
            - sea
            - 1.10
            note: |
              # no comment
              Two lines.

              And one.
            # The end
            ---
            Body.

            """
        func edit(_ pairs: (String, String)...) -> String { pairs.reduce(base) { text, pair in XCTAssertTrue(text.contains(pair.0)); return text.replacingOccurrences(of: pair.0, with: pair.1) } }
        for prefer in [MergeSide.local, .remote] {
            check(base, edit(("'Harbour'", "'Dawn'")), edit(("- sea", "- sky")), prefer, text: edit(("'Harbour'", "'Dawn'"), ("- sea", "- sky")))
            check(base, edit(("body: \"M6\"", "body: \"M7\"")), edit(("0400", "0800 # pushed")), prefer, text: edit(("body: \"M6\"", "body: \"M7\""), ("0400", "0800 # pushed")))
            // One line gone, one new.
            check(base, edit(("film: 1.10\n", "")), edit(("Body.", "Body!"), ("# The end\n", "place: Senja # the island\n# The end\n")), prefer,
                  text: edit(("Body.", "Body!"), ("film: 1.10\n", ""), ("# The end\n", "place: Senja # the island\n# The end\n")))
            check(crlf(base), crlf(edit(("'Harbour'", "'Dawn'"))), crlf(edit(("- sea", "- sky"))), prefer, text: crlf(edit(("'Harbour'", "'Dawn'"), ("- sea", "- sky"))))
        }
        // A conflict takes the line of one side and leaves the others.
        for (prefer, title) in [(MergeSide.local, "Dawn"), (.remote, "Dusk")] {
            check(base, edit(("'Harbour'", "Dawn"), ("0400", "0800")), edit(("'Harbour'", "Dusk")), prefer, text: edit(("'Harbour'", title), ("0400", "0800")), conflicts: 1)
        }
        // An entry in braces that both changed is written anew, and nothing else is.
        let braces = "---\nfilm: 1.10 # slide\ncamera: {iso: 400, stops: 1}\n---\n"
        check(braces, braces.replacingOccurrences(of: "400", with: "800"), braces.replacingOccurrences(of: "stops: 1", with: "stops: 2"), text: "---\nfilm: 1.10 # slide\ncamera:\n  iso: 800\n  stops: 2\n---\n")
        // What refers to another line is not to be put together by lines.
        let shared = "---\na: &x {n: 1} # one\nb: *x\nt: 1\nu: 1\n---\n"
        check(shared, shared.replacingOccurrences(of: "t: 1", with: "t: 2"), shared.replacingOccurrences(of: "u: 1", with: "u: 2"), text: "---\na: &a1\n  n: 1\nb: *a1\nt: 2\nu: 2\n---\n")
    }

    /// The last item left open in #617.
    func testAHeaderThatEndsWithALoneCarriageReturn() {
        let base = "---\r\nt: 1\r\n---\r"
        for prefer in [MergeSide.local, .remote] { check(base, base.replacingOccurrences(of: "1", with: "2"), base + "\nBody.\r\n", prefer, text: "---\r\nt: 2\r\n---\r\nBody.\r\n") }
    }

    func testAConflictOverALinkedSourceSaysSo() throws {
        func version(_ text: String, _ file: String, _ photo: String) throws -> BookVersion {
            func object(_ json: String) throws -> JObject { try XCTUnwrap(JSONParser.parse(json).object) }
            let project = try object(#"{"schemaVersion":1,"title":"T","bookId":"11111111-2222-4333-8444-555555555555","template":{"id":"t","version":"1.0.0"},"params":{},"spreads":[{"id":"a","definition":"photo","params":{},"boxes":{},"elements":{}}]}"#)
            project["texts"] = .record([("intro", try JSONParser.parse(text))])
            project["files"] = .record([("track", try JSONParser.parse(file))])
            return BookVersion(project: project, photos: JObject([("p1", try JSONParser.parse(photo))]), content: JObject())
        }
        let merged = try mergeBooks(base: version(#""texts/intro.md""#, #""files/route.gpx""#, #"{"path":"photos/a.jpg"}"#),
                                    local: version(#"{"path":"intro.md","linked":true}"#, #""files/other.gpx""#, #"{"lightroom":{"catalog":"11111111-2222","uuid":"AAAAAAAA-2222"}}"#),
                                    remote: version(#""texts/other.md""#, #"{"path":"route.gpx","linked":true}"#, #"{"path":"photos/other.jpg"}"#))
        let summaries = Dictionary(uniqueKeysWithValues: merged.conflicts.map { ($0.id, [$0.localSummary, $0.remoteSummary]) })
        XCTAssertEqual(summaries["text-ref:texts/intro"], ["Linked on this Mac", "“texts/other.md”"])
        XCTAssertEqual(summaries["file-ref:files/track"], ["“files/other.gpx”", "Linked on other Mac"])
        XCTAssertEqual(summaries["photo:photos/p1/locator"], ["This Mac’s source", "“photos/other.jpg”"])
    }
}
