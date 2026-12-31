import XCTest
@testable import ImageFlowBookCore

/// What the unit tests of the TypeScript rules asked of them, with the answers they checked. The rules went from `src/` with #873, these cases were recorded from their
/// last run: every batch and merge of those tests, in Fixtures/unit-tests under the name of the test file. docs/development/rule-coverage.md says what became of each file.
final class UnitTestReplayTests: XCTestCase {
    private static let folder = "unit-tests/"
    private func names(_ kind: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: Golden.fixtures.appendingPathComponent(Self.folder + kind).path).filter { $0.hasSuffix(".json") }.sorted()
            .map { Self.folder + kind + "/" + $0.dropLast(5) }
    }

    /// Each batch on a book of its own, then Undo and Redo of it: the bytes, the messages, and for a refusal its code, its words and the operation, with the book untouched.
    func testEdits() throws {
        let names = try names("edits")
        XCTAssertEqual(names.count, 9)
        for name in names {
            let golden = try Golden.named(name)
            let replays = try golden.items("books").enumerated().map { index, book in
                try EditReplay(Golden(name: name, content: XCTUnwrap(book.object), isPrivate: false), "\(name), book \(index)")
            }
            golden.replay("batches", golden.items("cases")) { item in try replays[Int(XCTUnwrap(item.object?.number("book")))].problem(item) }
        }
    }

    /// Each merge with the choices of its test: the files, the conflicts in every word, and which side has won.
    func testMerges() throws {
        let names = try names("merges")
        XCTAssertGreaterThanOrEqual(names.count, 4)
        for name in names {
            let golden = try Golden.named(name)
            golden.replay("merged books", golden.items("cases"), run: try MergeReplay(golden).problem)
        }
    }

    /// A merged book goes to the other Macs under the revision that they work out when they read it, for each kind of source, in both versions of the sync format. (tests/sync-revision.test.ts)
    func testAMergedBookIsReadBackAtItsRevision() throws {
        var checked = 0
        for name in try names("merges") where name.contains("sync-revision") {
            let golden = try Golden.named(name), merges = try MergeReplay(golden)
            for item in golden.cases {
                let versions = try ["base", "local", "remote"].map { try merges.version(item, $0) }
                let merged = try BookVersion(merged: mergeBooks(base: versions[0], local: versions[1], remote: versions[2]), content: versions[0].content)
                for version in [merged, merged.converted()] {
                    let state = try SyncState(version), sent = try state.snapshot(following: [])
                    XCTAssertTrue(SyncState.givesBack(sent.bytes, sent.digest, state.revision), item.string("name") ?? "")
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 200)
    }

    private func rules(_ topic: String, _ check: (JObject) throws -> String?) throws {
        let golden = try Golden.named(Self.folder + topic)
        golden.replay(topic, golden.items("cases")) { item in
            let item = try XCTUnwrap(item.object)
            return try check(item).map { "\(item.string("test") ?? ""): \($0)" }
        }
    }
    private func side(_ item: JObject, _ key: String = "prefer") throws -> MergeSide { try XCTUnwrap(item.string(key).flatMap(MergeSide.init)) }
    private func strings(_ item: JObject, _ key: String) -> [String] { item.array(key)?.strings ?? [] }

    /// Where Swift deliberately has something else (mac/README.md, "Known differences from TypeScript"), the case has `why`, and under `typeScript` what the old rules made of it.
    func testTexts() throws {
        try rules("texts") { item in
            let choice = item.string("choose").flatMap(MergeSide.init)
            let merged = mergeMarkdown(item.string("base") ?? "", item.string("local") ?? "", item.string("remote") ?? "", prefer: try side(item), choose: { choice ?? $1 })
            if !sameBytes(merged.text, item.string("text") ?? "") { return "the text is \(shown(.string(merged.text))), not \(shown(item["text"] ?? .null))" }
            let expected = (item.array("conflicts")?.items ?? []).compactMap(\.object).map { [$0.string("field") ?? "", $0.string("winner") ?? ""] }
            let made = merged.conflicts.map { [$0.field ?? "", $0.winner.rawValue] }
            return made == expected ? nil : "the conflicts are \(made), not \(expected)"
        }
    }
    func testLines() throws {
        try rules("lines") { item in
            func bytes(_ key: String) -> ArraySlice<UInt8> { Array((item.string(key) ?? "").utf8)[...] }
            let merged = mergeTextLines(bytes("base"), bytes("local"), bytes("remote"), prefer: try side(item))
            return merged.text[...] == bytes("text") && merged.conflicted == item["conflicted"]?.bool ? nil : "\(String(decoding: merged.text, as: UTF8.self)), \(merged.conflicted)"
        }
    }
    func testSequences() throws {
        try rules("sequences") { item in
            let kept = strings(item, "kept")
            let merged = mergeIDSequence(strings(item, "base"), strings(item, "local"), strings(item, "remote"), prefer: try side(item), kept: kept.contains)
            return merged.ids == strings(item, "ids") && merged.movedConflicts == strings(item, "movedConflicts") && merged.conflicted == item["conflicted"]?.bool ? nil : "\(merged)"
        }
    }
    func testAncestors() throws {
        try rules("ancestors") { item in
            func id(_ key: String) -> ExactString { ExactString(item.string(key) ?? "") }
            let history = CommitHistory((item.array("commits")?.items ?? []).compactMap(\.object).map { commit in
                Commit(id: ExactString(commit.string("commitId") ?? ""), parents: strings(commit, "parents").map(ExactString.init), createdAt: commit.string("createdAt") ?? "")
            })
            if let expected = item["isAncestor"]?.bool { return history.isAncestor(id("ancestor"), of: id("of")) == expected ? nil : "it is\(expected ? " not" : "") an ancestor" }
            let common = history.commonAncestor(of: id("a"), and: id("b"))?.id
            return common == item.string("common").map(ExactString.init) ? nil : "the common one is \(common?.text ?? "none")"
        }
    }
    func testSummaries() throws {
        try rules("summaries") { item in
            let conflicts = try (item.array("conflicts")?.items ?? []).map { conflict -> MergeConflict in
                let parts = try XCTUnwrap(conflict.array).items
                func text(_ index: Int) -> String { parts[index].string ?? "" }
                return MergeConflict(id: text(3), kind: try XCTUnwrap(MergeConflict.Kind(rawValue: text(0))), path: parts[1].array?.strings ?? [], location: text(4), label: text(5),
                                     localSummary: text(6), remoteSummary: text(7), winner: try XCTUnwrap(MergeSide(rawValue: text(2))))
            }
            let line = summary(of: conflicts, maxShown: Int(item.number("maxShown") ?? 3))
            return sameBytes(line, item.string("summary") ?? "") ? nil : line
        }
    }

    /// A photo that a merge takes out takes the items of photo sets that held it, also on a page, and empties the other boxes. (tests/photo-sets.test.ts)
    func testAPhotoThatAMergeRemovesTakesTheItemsThatHeldIt() throws {
        let project = try XCTUnwrap(JSONParser.parse(#"""
            {"cover":{"definition":"c","params":{},"elements":{},"boxes":{"hero":{"photo":"a","params":{}}}},"spreads":[{"id":"one","definition":"days","params":{},"elements":{},
             "boxes":{"hero":{"photo":"h","params":{}},"phones-a":{"photo":"a","params":{}},"phones-b":{"photo":"b","params":{}}},"sets":{"phones":["phones-a","phones-b"]},
             "pages":{"right":{"definition":"days","boxes":{"phones-x":{"photo":"a","params":{}}},"sets":{"phones":["phones-x"]}}}}]}
            """#).object)
        let merger = Merger(prefer: .remote, byID: [:])
        merger.removedPhotos = ["a", "h"]
        merger.stripDeletedReferences(project)
        XCTAssertEqual(shown(.object(project)), shown(try JSONParser.parse(#"""
            {"cover":{"definition":"c","params":{},"elements":{},"boxes":{"hero":{"params":{}}}},"spreads":[{"id":"one","definition":"days","params":{},"elements":{},
             "boxes":{"hero":{"params":{}},"phones-b":{"photo":"b","params":{}}},"sets":{"phones":["phones-b"]},"pages":{"right":{"definition":"days","boxes":{}}}}]}
            """#)))
    }
}
