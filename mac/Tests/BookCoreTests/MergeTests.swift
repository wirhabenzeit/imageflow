import XCTest
@testable import ImageFlowBookCore

/// The merge of two versions of a book as src/sync-merge.ts of the Electron app did it: the files byte for byte, and every word it shows.
final class MergeTests: XCTestCase {
    /// The first case of each kind, each order of the two sides for each file, and the first with each kind of conflict that a side wins.
    private func sample(_ family: Golden, _ sample: inout CaseSample) -> [JSON] {
        sample.of(family) { item in
            let conflicts = (item.array("runs")?.items ?? []).flatMap { $0.object?.array("conflicts")?.items ?? [] }.compactMap(\.array?.items)
            return [CaseSample.family(item), "\(family.name), \(item.string("order") ?? "")"] + conflicts.map { "\($0[0].string ?? "") won by \($0[2].string ?? "")" }
        }
    }

    func testMergesAsTypeScript() throws {
        var sample = CaseSample()
        for book in try Golden.books(.merges) {
            let merges = try MergeReplay(book.start)
            var cases = 0
            for family in book.files {
                let some = self.sample(family, &sample)
                cases += some.count
                family.replay("merged books", some, of: "merge " + book.book, run: merges.problem)
            }
            print("GOLDEN merge \(book.book) | \(cases) merged books, \(merges.runs) merges, \(merges.conflicts) conflicts")
        }
    }

    /// The merge changes neither what it is given nor, by that, a second merge.
    func testTheVersionsStayAsTheyWere() throws {
        let goldens = try Golden.merges(of: "starter"), merges = try MergeReplay(goldens.start)
        for item in goldens.files.filter({ ["mixed", "photo"].contains($0.name) }).flatMap({ $0.cases.prefix(12) }) {
            let versions = try ["base", "local", "remote"].map { try merges.version(item, $0) }
            func bytes() -> [[UInt8]] { versions.flatMap { [JSONText.file($0.project), JSONText.file($0.photos), JSONText.file($0.content)] } }
            let before = bytes(), merged = try mergeBooks(base: versions[0], local: versions[1], remote: versions[2], texts: merges.texts(item))
            merged.project["title"] = .string("changed")
            for id in merged.photos.keys { merged.photos.object(id)?["title"] = .string("changed") }
            XCTAssertTrue(bytes() == before, item.string("name") ?? "")
        }
    }

}

/// Replays recorded merges. A run holds what the merge is to answer. Where Swift deliberately has something else than TypeScript had (docs/development/native/document-core.md, "Known differences from TypeScript"), the run
/// has `why`, and under `typeScript` the files, conflicts and summary of the old rules.
final class MergeReplay {
    private let bases: [String: LineBase], content: JObject
    private(set) var runs = 0, conflicts = 0

    init(_ golden: Golden) throws {
        bases = try Dictionary(uniqueKeysWithValues: ["projectLocal", "photosLocal", "projectStored", "photosStored", "projectMerged", "photosMerged"].map { ($0, try golden.base($0)) })
        content = try XCTUnwrap(golden.content.object("content"))
    }
    private func file(_ base: String, _ delta: JSON?) throws -> [UInt8] { try XCTUnwrap(bases[base]).apply(delta) }

    func version(_ item: JObject, _ name: String) throws -> BookVersion {
        let stored = try XCTUnwrap(item.object(name)), form = name == "local" ? "Local" : "Stored", files = content.clone()
        for (path, digest) in stored.object("content")?.entries ?? [] { files[path] = digest.isNull ? nil : digest }
        return BookVersion(project: try XCTUnwrap(JSONParser.parse(file("project" + form, stored["project"])).object),
                           photos: try XCTUnwrap(JSONParser.parse(file("photos" + form, stored["photos"])).object), content: files)
    }
    func texts(_ item: JObject) -> [ExactString: TextVersions] {
        Dictionary(uniqueKeysWithValues: (item.object("texts")?.entries ?? []).map { path, text in
            (ExactString(path), TextVersions(base: text.object?.string("base"), local: text.object?.string("local") ?? "", remote: text.object?.string("remote") ?? ""))
        })
    }
    private func choices(_ run: JObject) -> MergeChoices {
        let choices = run.object("choices")
        return MergeChoices(defaultSide: choices?.string("defaultSide").flatMap(MergeSide.init),
                            byID: Dictionary(uniqueKeysWithValues: (choices?.object("byId")?.entries ?? []).compactMap { id, side in side.string.flatMap(MergeSide.init).map { (ExactString(id), $0) } }))
    }

    func merge(_ item: JObject, _ choices: MergeChoices = MergeChoices()) throws -> MergedBook {
        try mergeBooks(base: version(item, "base"), local: version(item, "local"), remote: version(item, "remote"), texts: texts(item), choices: choices)
    }

    func problem(_ item: JSON) throws -> String? {
        let item = try XCTUnwrap(item.object)
        for (index, run) in (item.array("runs")?.items.compactMap(\.object) ?? []).enumerated() {
            runs += 1
            if let problem = try self.problem(item, run) { return "\(item.string("name") ?? ""), \(item.string("order") ?? ""), run \(index + 1): \(problem)" }
        }
        return nil
    }
    private func problem(_ item: JObject, _ run: JObject) throws -> String? {
        let base = try version(item, "base"), local = try version(item, "local"), remote = try version(item, "remote")
        if conflictingTextPaths(base: base.content, local: local.content, remote: remote.content).map(ExactString.init) != texts(item["conflictingTexts"]) { return "other texts are in conflict" }
        let merged: MergedBook
        do { merged = try mergeBooks(base: base, local: local, remote: remote, texts: texts(item), choices: choices(run)) } catch let refused as MergeRefused {
            // What follows the colon is the message of the schema.
            func head(_ s: String?) -> Substring { s?.prefix { $0 != ":" } ?? "" }
            return run["ok"]?.bool == false && head(run.string("reason")) == head(refused.reason) ? nil : "refused: \(refused.reason)"
        }
        guard run["ok"]?.bool == true else { return "merged, not refused with \(run.string("reason") ?? run.string("throws") ?? "")" }
        let project = JSONText.file(merged.project), photos = JSONText.file(merged.photos)
        let (expectedProject, expectedPhotos) = (try file("projectMerged", run["project"]), try file("photosMerged", run["photos"]))
        if project != expectedProject, try withoutOrder(project) != withoutOrder(expectedProject) { return "project.json differs at \(difference(project, expectedProject))" }
        if photos != expectedPhotos { return "photos.json differs at \(difference(photos, expectedPhotos))" }

        // The content files, but for those that nobody changed.
        var files: [[ExactString]] = []
        for (path, entry) in merged.content.entries {
            func add(_ source: ExactString, _ value: String) { files.append([ExactString(path), source, ExactString(value)]) }
            switch entry {
            case .local(let digest): if local.content.string(path) != digest || base.content.string(path) != digest { add("local", digest) }
            case .remote(let digest): add("remote", digest)
            case .base(let digest): add("base", digest)
            case .merged(let text): add("merged", text)
            }
        }
        let expectedFiles = (run.array("content")?.items ?? []).map { texts($0) }
        // A front matter that both changed keeps its lines (KnownDifferenceTests), so where the answer is still that of TypeScript, it has to say the same. One with a collection as a key is
        // compared as it is written: what such a key holds is not seen in what the header says.
        let isWritten = run.has("typeScript") || texts(item).values.contains { text in [text.base ?? "", text.local, text.remote].contains { !Markdown($0).collectionKeys.isEmpty } }
        let isSame = files.count == expectedFiles.count && zip(files, expectedFiles).allSatisfy { $0 == $1 || !isWritten && $0.count == 3 && $0.dropLast() == $1.dropLast() && $0[1] == "merged" && sayTheSame($0[2].text, $1[2].text) }
        if !isSame { return "the content is \(files)" }

        let expected = run.array("conflicts")?.items.compactMap(\.array?.items) ?? [], found = merged.conflicts
        if found.count != expected.count { return "\(found.count) conflicts, not \(expected.count)" }
        conflicts += expected.count
        for (conflict, expected) in zip(found, expected) {
            let made: JSON = .list([.string(conflict.kind.rawValue), .list(conflict.path.map { .string($0) }), .string(conflict.winner.rawValue), .string(conflict.id),
                                    .string(conflict.location), .string(conflict.label), .string(conflict.localSummary), .string(conflict.remoteSummary)])
            if !JSON.equal(made, .list(expected)) { return "the conflict \(shown(made)), not \(shown(.list(expected)))" }
        }
        let line = summary(of: merged.conflicts)
        if !sameBytes(line, run.string("summary") ?? "") { return "the summary is \(line)" }
        // The old answer stays beside a deliberately different one, with the reason, and only for as long as they differ.
        guard let old = run.object("typeScript") else { return run.has("why") ? "a reason without the old answer" : nil }
        if (run.string("why") ?? "").isEmpty { return "no reason for another answer than TypeScript has" }
        return ["content", "conflicts", "summary"].allSatisfy({ JSON.equal(run[$0], old[$0]) }) ? "the answer is that of TypeScript again" : nil
    }
    /// The file with what the spreads have set aside in one order: when both sides added to it, TypeScript has the other side's first (KnownDifferenceTests).
    private func withoutOrder(_ project: [UInt8]) throws -> [UInt8] {
        let project = try XCTUnwrap(JSONParser.parse(project).object)
        for spread in (project.array("spreads")?.items ?? []).compactMap(\.object) {
            guard let displaced = spread.array("displaced") else { continue }
            func text(_ item: JSON) -> String { String(decoding: JSONText.compact(Value(item)), as: UTF8.self) }
            displaced.items.sort { text($0) < text($1) }
        }
        return JSONText.file(project)
    }
    private func texts(_ value: JSON?) -> [ExactString] { (value?.array?.strings ?? []).map(ExactString.init) }
}
