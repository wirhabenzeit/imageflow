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

    /// How many cases each file has, so that none goes missing unseen.
    private func counts(_ names: [String]) throws -> [String: Int] {
        Dictionary(uniqueKeysWithValues: try names.map { (String($0.split(separator: "/").last ?? ""), try Golden.named($0).items("cases").count) })
    }

    /// Each batch on a book of its own, then Undo and Redo of it: the bytes, the messages, and for a refusal its code, its words and the operation, with the book untouched.
    func testEdits() throws {
        let names = try names("edits")
        XCTAssertEqual(try counts(names), ["inspector-model": 45, "kept-commands": 28, "list-parameters": 22, "page-rendering": 1, "panel-model": 44, "photo-set-commands": 51,
                                           "project-commands": 132, "single-pages": 6, "strict-ends": 9])
        XCTAssertEqual(try counts(names).values.reduce(0, +), 338)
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
        XCTAssertEqual(try counts(names), ["photo-set-sync": 17, "sync-merge": 26, "sync-revision-1": 20, "sync-revision-2": 20, "sync-revision-3": 20, "sync-revision-4": 20, "sync-revision-5": 20,
                                           "text-dialect": 1])
        XCTAssertEqual(try counts(names).values.reduce(0, +), 144)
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

    private var placeholderMerges: [JObject] {
        get throws { try Golden.named(Self.folder + "merges/sync-merge").cases.filter { ($0.string("name") ?? "").hasPrefix("the choice in a conflict over a placeholder is asked for once, and applied") } }
    }

    /// The merges over a placeholder have an answer of their own here, and the replay takes no other: not the other winner, not another text, and not what TypeScript answered.
    func testTheReplayTakesNoOtherAnswer() throws {
        let replay = try MergeReplay(Golden.named(Self.folder + "merges/sync-merge")), merges = try placeholderMerges
        XCTAssertEqual(merges.count, 3)
        var runs = 0
        for merge in merges {
            for index in try XCTUnwrap(merge.array("runs")).items.indices {
                /// What the replay says of this run alone, changed.
                func problem(_ change: (JObject) throws -> Void) throws -> String? {
                    let merge = merge.clone(), run = try XCTUnwrap(merge.array("runs")?.items[index].object)
                    try change(run)
                    merge["runs"] = .list([.object(run)])
                    return try replay.problem(.object(merge))
                }
                func conflict(_ run: JObject, _ at: Int) throws -> JArray { try XCTUnwrap(run.array("conflicts")?.items[at].array) }
                func assertRefused(_ words: String, line: UInt = #line, _ change: (JObject) throws -> Void) throws {
                    let said = try problem(change)
                    XCTAssertTrue(said?.contains(words) == true, "\(merge.string("name") ?? ""), run \(index + 1): \(said ?? "nothing")", line: line)
                }
                XCTAssertNil(try problem { _ in })
                for at in 0..<2 {
                    try assertRefused("the conflict") { run in
                        let conflict = try conflict(run, at)
                        conflict.items[2] = .string(conflict.items[2].string == "local" ? "remote" : "local")
                    }
                    // Its path, ID, place, label and the two values.
                    try assertRefused("the conflict") { try conflict($0, at).items[1] = .list([.string("content"), .string("texts/intro.md")]) }
                    for word in 3..<8 { try assertRefused("the conflict") { try conflict($0, at).items[word] = .string("something else") } }
                    try assertRefused("2 conflicts, not 1") { $0.array("conflicts")?.items.remove(at: at) }
                }
                let texts = try XCTUnwrap(merge.object("texts")?.object("texts/intro.md")), made = try XCTUnwrap(merge.array("runs")?.items[index].object?.array("content")?.items[0].array?.items[2].string)
                for text in [texts.string("local"), texts.string("remote"), texts.string("base"), made + " ", made.replacingOccurrences(of: "Body.", with: "body."),
                             made.replacingOccurrences(of: "{{date}}", with: "{{now}}")].compactMap(\.self) where text != made {
                    try assertRefused("the content") { try XCTUnwrap($0.array("content")?.items[0].array).items[2] = .string(text) }
                }
                try assertRefused("the summary") { $0["summary"] = .string("texts/intro.md (overlapping edits)") }
                if let old = try XCTUnwrap(merge.array("runs")?.items[index].object).object("typeScript") {
                    XCTAssertNotNil(try problem { run in for (key, value) in old.entries { run[key] = value } })
                    try assertRefused("no reason") { $0["why"] = nil }
                }
                runs += 1
            }
        }
        XCTAssertEqual(runs, 5)
    }

    /// What those three merges were about: a choice under the ID that the merge gave is applied, and brings up no other conflict. Here each field has an ID, so all four ways to choose are tried,
    /// against either default. The ID of the whole text is the one of a conflict in the lines of the body, and decides nothing about a field.
    func testAChoiceForEachFieldBesideAPlaceholderIsAppliedAndAskedForOnce() throws {
        let replay = try MergeReplay(Golden.named(Self.folder + "merges/sync-merge")), merge = try XCTUnwrap(placeholderMerges.first)
        func text(_ merged: MergedBook) throws -> String {
            guard case .merged(let text)? = merged.content["texts/intro.md"] else { throw MergeRefused("no merged text") }
            return text
        }
        let ids = try replay.merge(merge).conflicts.map(\.id), whole = "text-content:content/texts/intro.md"
        XCTAssertEqual(ids, [whole + "/created", whole + "/title"])
        for preferred in [MergeSide.local, .remote] {
            for created in [MergeSide.local, .remote] {
                for title in [MergeSide.local, .remote] {
                    let merged = try replay.merge(merge, MergeChoices(defaultSide: preferred, byID: [ExactString(ids[0]): created, ExactString(ids[1]): title]))
                    XCTAssertEqual(merged.conflicts.map(\.id), ids)
                    XCTAssertEqual(merged.conflicts.map(\.winner), [created, title])
                    XCTAssertEqual(try text(merged), "---\ncreated: \(created == .local ? "{{date}}" : "2026-01-01")\ntitle: \(title == .local ? "B" : "C")\n---\nBody.\n")
                }
            }
            let merged = try replay.merge(merge, MergeChoices(defaultSide: preferred, byID: [ExactString(whole): preferred == .local ? .remote : .local]))
            XCTAssertEqual(merged.conflicts.map(\.winner), [preferred, preferred])
        }
    }

    private func rules(_ topic: String, count: Int, _ check: (JObject) throws -> String?) throws {
        let golden = try Golden.named(Self.folder + topic)
        XCTAssertEqual(golden.items("cases").count, count, topic)
        golden.replay(topic, golden.items("cases")) { item in
            let item = try XCTUnwrap(item.object)
            return try check(item).map { "\(item.string("test") ?? ""): \($0)" }
        }
    }
    private func side(_ item: JObject, _ key: String = "prefer") throws -> MergeSide { try XCTUnwrap(item.string(key).flatMap(MergeSide.init)) }
    private func strings(_ item: JObject, _ key: String) -> [String] { item.array(key)?.strings ?? [] }

    /// Where Swift deliberately has something else (mac/README.md, "Known differences from TypeScript"), the case has `why`, and under `typeScript` what the old rules made of it.
    func testTexts() throws {
        try rules("texts", count: 76) { item in
            let choice = item.string("choose").flatMap(MergeSide.init)
            let merged = mergeMarkdown(item.string("base") ?? "", item.string("local") ?? "", item.string("remote") ?? "", prefer: try side(item), choose: { choice ?? $1 })
            if !sameBytes(merged.text, item.string("text") ?? "") { return "the text is \(shown(.string(merged.text))), not \(shown(item["text"] ?? .null))" }
            // The field, both values and the winner; what a conflict does not have is left out. `§Infinity` and `§NaN` are the values of `.inf` and `.nan`, for which JSON has no form.
            let made: JSON = .list(merged.conflicts.map { conflict in
                let parts: [(String, JSON?)] = [("field", conflict.field.map { .string($0) }), ("local", conflict.local.map(plain)), ("remote", conflict.remote.map(plain)), ("winner", .string(conflict.winner.rawValue))]
                return .record(parts.compactMap { key, value in value.map { (key, $0) } })
            })
            if !JSON.equal(made, item["conflicts"]) { return "the conflicts are \(shown(made)), not \(shown(item["conflicts"] ?? .null))" }
            guard let old = item.object("typeScript") else { return item.has("why") ? "a reason without the old answer" : nil }
            if (item.string("why") ?? "").isEmpty { return "no reason for another answer than TypeScript has" }
            return JSON.equal(item["text"], old["text"]) && JSON.equal(item["conflicts"], old["conflicts"]) ? "the answer is that of TypeScript again" : nil
        }
    }
    func testLines() throws {
        try rules("lines", count: 1) { item in
            func bytes(_ key: String) -> ArraySlice<UInt8> { Array((item.string(key) ?? "").utf8)[...] }
            let merged = mergeTextLines(bytes("base"), bytes("local"), bytes("remote"), prefer: try side(item))
            return merged.text[...] == bytes("text") && merged.conflicted == item["conflicted"]?.bool ? nil : "\(String(decoding: merged.text, as: UTF8.self)), \(merged.conflicted)"
        }
    }
    func testSequences() throws {
        try rules("sequences", count: 2) { item in
            let kept = strings(item, "kept")
            let merged = mergeIDSequence(strings(item, "base"), strings(item, "local"), strings(item, "remote"), prefer: try side(item), kept: kept.contains)
            return merged.ids == strings(item, "ids") && merged.movedConflicts == strings(item, "movedConflicts") && merged.conflicted == item["conflicted"]?.bool ? nil : "\(merged)"
        }
    }
    func testAncestors() throws {
        try rules("ancestors", count: 8) { item in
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
        try rules("summaries", count: 1) { item in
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
