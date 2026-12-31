import ImageFlowBookCore
import ImageFlowLocations
import XCTest
@testable import ImageFlowBook

/// A book of ImageFlow 1.1 that is edited: asked about once, and then saved in the newest format before the edit.
final class ConversionTests: BookTestCase {
    /// The rules of the test, with the conversion of the core.
    private struct Rules: BookRules {
        let rules = TestRules()
        /// Refuses what the core cannot read.
        var isStrict = false
        func validate(_ book: BookSnapshot) async throws {
            if isStrict { _ = try BookSchema.load(project: Array(book.project), photos: Array(book.photos)) }
            try await rules.validate(book)
        }
        func conversion(of book: BookSnapshot) async throws -> BookConversion? {
            try LegacyConversion.files(project: Array(book.project), photos: Array(book.photos)).map {
                BookConversion(project: Data($0.project), photos: Data($0.photos), paths: $0.locations.paths, locals: $0.locations.locals)
            }
        }
        func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange { try await rules.apply(commands, to: book, context: context) }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange { try await rules.replay(step, direction, on: book, context: context) }
    }

    private var original: URL { work.appendingPathComponent("originals/two.jpg") }
    private func legacy(version: Int = 5) -> (project: String, photos: String) {
        (#"{"schemaVersion":\#(version),"bookId":"\#(Self.id)","title":"Before","template":{"id":"test","version":"1"},"params":{},"unknown":[1.50,"é"],"texts":{"intro":"texts/intro.md"},"spreads":[]}"#,
         #"{"one":{"path":"photos/one.jpg"},"two":{"path":"\#(original.path)","linked":true,"title":"Two"},"no":{"path":"/nowhere/three.jpg","linked":true},"ph":{"photos":{"cloud":"CLOUD-0001:001:x","local":"LOCAL-1/L0/001"}}}"#)
    }
    /// With a linked photo that was approved and one that was not, and what an early release kept inside the book.
    private func makeLegacy(_ name: String = "Summer.imageflow") async throws -> (folder: URL, before: [String: String]) {
        let folder = try makeBook(name), book = legacy()
        try write(book.project, folder, "project.json")
        try write(book.photos, folder, "photos.json")
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("photo two".utf8).write(to: original)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".imageflow/history"), withIntermediateDirectories: true)
        try write("{\"checkpoint\":\"old\"}\n", folder, ".imageflow/history/ledger.jsonl")
        try await visit(folder)
        let grants = ["photo:two": ["path": original.path], "folder:" + work.path: ["path": work.path], "trust:book": ["path": "trusted"]]
        try JSONSerialization.data(withJSONObject: grants, options: .sortedKeys).write(to: try stateFolder().appendingPathComponent("approvals.json"))
        return (folder, try contents(folder))
    }
    private func converted(_ old: (project: String, photos: String)) throws -> (project: Data, photos: Data) {
        let new = try XCTUnwrap(try LegacyConversion.files(project: Array(old.project.utf8), photos: Array(old.photos.utf8)))
        return (Data(new.project), Data(new.photos))
    }
    private func editIntro(_ session: BookSession, _ words: String = "Edited") async throws -> BookCommit { try await edit(session, ["texts/intro.md": words]) }
    private func format(_ folder: URL) throws -> Int? { BookFormat.version(["project.json": try Data(contentsOf: folder.appendingPathComponent("project.json"))]) }
    private func ledger(_ id: String = BookTestCase.id, _ places: BookLocations? = nil) throws -> [JSONObject] {
        let bytes = try StateFolder(existing: BookClaim.url(id, places ?? locations))?.bytes("history/ledger.jsonl") ?? Data()
        return bytes.split(separator: 0x0a).compactMap { JSONObject(Data($0)) }
    }
    private func assertRefused(_ expected: BookError, _ line: UInt = #line, _ work: () async throws -> Void) async {
        do { try await work(); XCTFail("not refused", line: line) } catch { XCTAssertEqual(error as? BookError, expected, line: line) }
    }

    func testNothingIsWrittenBeforeTheUserHasAnswered() async throws {
        let (folder, before) = try await makeLegacy()
        var session = try await open(folder, rules: Rules())
        await assertRefused(.conversionUndecided) { _ = try await self.editIntro(session) }
        await assertRefused(.conversionUndecided) { _ = try await session.revert(to: .opened) }
        try await session.save()
        let question = try await session.bookToConvert()
        XCTAssertEqual([question?.format, question?.writes], [5, 8])
        XCTAssertEqual(question?.copy.lastPathComponent, "Summer (ImageFlow 1.1).imageflow")
        XCTAssertEqual(question?.isDeclined, false)
        XCTAssertEqual(try contents(folder), before)
        XCTAssertNil(text(try stateFolder(), "locations.json"))

        // Don't Edit is kept, and can be taken back.
        try await session.convert(.decline)
        await assertRefused(.conversionDeclined) { _ = try await self.editIntro(session) }
        await session.close()
        session = try await open(folder, rules: Rules())
        await assertRefused(.conversionDeclined) { _ = try await self.editIntro(session) }
        let (isDeclined, again) = (await session.isDeclined, try await session.bookToConvert())
        XCTAssertTrue(isDeclined && again?.isDeclined == true)
        // It can still be looked at and copied.
        try await session.copy(to: work.appendingPathComponent("Copy.imageflow"))
        XCTAssertEqual(try format(work.appendingPathComponent("Copy.imageflow")), 5)
        XCTAssertEqual(try contents(folder), before)
        try await session.convert(.convert)
        _ = try await editIntro(session)
        await session.close()
        XCTAssertEqual(try format(folder), 8)
    }

    func testTheConversionIsASaveOfItsOwn() async throws {
        let (folder, before) = try await makeLegacy(), session = try await open(folder, rules: Rules()), start = await session.current.snapshot
        let copy = try await session.convert(.convert), converted = await session.current
        XCTAssertNil(copy)
        // It is on the disk, and nothing but the two manifests and the old folder is another.
        XCTAssertEqual(try format(folder), 8)
        let after = try contents(folder)
        XCTAssertEqual(Set(before.keys).symmetricDifference(after.keys), [".imageflow/history/ledger.jsonl"])
        XCTAssertEqual(before.filter { after[$0.key] != nil && after[$0.key] != $0.value }.keys.sorted(), ["photos.json", "project.json"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".imageflow").path))
        XCTAssertFalse(converted.history.canUndo)
        XCTAssertFalse(converted.hasUnsavedEdits)
        for name in ["project.json", "photos.json"] {
            let words = try XCTUnwrap(text(folder, name))
            for part in [work.path, "/nowhere", "LOCAL-1", "\"linked\": true"] { XCTAssertFalse(words.contains(part), "\(part) in \(name)") }
        }
        XCTAssertTrue(text(folder, "project.json")?.contains("\"unknown\"") == true)
        // Where things are is in the state, and only what the user had approved.
        let known = await session.sourceLocations
        XCTAssertEqual(known.entries.keys.sorted(), ["photo:two"])
        XCTAssertEqual(known.entries["photo:two"]?.place.resolve()?.url, original)
        XCTAssertEqual(known.folders.map(\.path), [work.path])
        XCTAssertEqual(known.photos, ["ph": "LOCAL-1/L0/001"])
        let approvals = await session.approvals
        XCTAssertTrue(TemplateTrust(approvals).isTrusted)
        // The history of saves goes on from the one inside the book.
        let lines = try ledger()
        XCTAssertEqual(lines.map { $0.string("checkpoint") == "old" ? "old" : $0.string("label") }, ["old", "Convert to format 8"])
        XCTAssertEqual(lines.last?.object("manifests")?.object("photos.json")?.string("before"), before["photos.json"])
        XCTAssertEqual(lines.last?.object("manifests")?.object("photos.json")?.string("after"), after["photos.json"])

        // An edit that was chosen against the book before counts, and Undo of it leads to the converted book.
        _ = try await session.apply(command(["texts/intro.md": "Edited"]), basedOn: start.revision)
        await assertRefused(.staleRevision) { _ = try await session.apply(self.command(["texts/intro.md": "Again"]), basedOn: start.revision) }
        _ = try await session.undo()
        try await session.save()
        XCTAssertEqual(try contents(folder), after)
        _ = try await session.redo()
        _ = try await session.revert(to: .opened)
        try await session.save()
        XCTAssertEqual(try contents(folder), after)
        let nothing = try await session.bookToConvert()
        XCTAssertNil(nothing)
        await session.close()
    }

    func testTheCopyIsTheBookAsItWas() async throws {
        let (folder, before) = try await makeLegacy(), session = try await open(folder, rules: Rules())
        // Something has the name already.
        let taken = work.appendingPathComponent("Summer (ImageFlow 1.1).imageflow")
        try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
        let place = try await session.convert(.keepCopy), copy = try XCTUnwrap(place)
        XCTAssertEqual(copy.lastPathComponent, "Summer (ImageFlow 1.1) 2.imageflow")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: taken.path), [])
        var kept = try contents(copy)
        XCTAssertEqual(kept.removeValue(forKey: "project.json") == before["project.json"], false)
        XCTAssertEqual(kept, before.filter { !["project.json", ".imageflow/history/ledger.jsonl"].contains($0.key) })
        let id = try XCTUnwrap(try id(copy))
        XCTAssertNotEqual(id, Self.id)
        XCTAssertEqual(text(copy, "project.json")?.replacingOccurrences(of: id, with: Self.id), legacy().project, "all but the ID, byte for byte")
        XCTAssertEqual(try format(folder), 8)
        await session.close()
    }

    /// The disk is full, or the copy cannot be made: the book is as it was, on the disk and in memory.
    func testAConversionThatFailsLeavesTheBook() async throws {
        let (folder, before) = try await makeLegacy(), session = try await open(folder, rules: Rules())
        let failed = await BookFiles.$fault.withValue({ call, path in call == .write && path.contains("/" + BookCopy.prefix) ? ENOSPC : nil }) {
            do { try await session.convert(.keepCopy); return false } catch { return true }
        }
        // The files of a copy are clones, so it can be that nothing is written but `project.json`.
        XCTAssertTrue(failed)
        XCTAssertEqual(try contents(folder), before)
        await assertRefused(.conversionUndecided) { _ = try await self.editIntro(session) }

        struct Stop: Error {}
        var stops: [SaveStep] = []
        while true {
            let (seen, count) = (Box<[SaveStep]>([]), stops.count)
            await session.setProbe { step in
                seen.value.append(step)
                // What comes after a failure undoes it.
                if seen.value.count == count + 1 { throw Stop() }
            }
            var error: Error?
            do { try await session.convert(.convert) } catch let caught { error = caught }
            await session.setProbe { _ in }
            guard let stop = seen.value.dropFirst(count).first else { break }
            stops.append(stop)
            let now = await session.current.snapshot
            if error != nil, case .saveInterrupted? = error as? BookError {} else if error != nil {
                XCTAssertEqual(try contents(folder), before, "\(stop)")
                XCTAssertEqual(now.documents.mapValues(BookFiles.digest), before.filter { now.documents[$0.key] != nil }, "\(stop)")
                let state = await session.current
                XCTAssertFalse(state.hasUnsavedEdits, "\(stop)")
                XCTAssertFalse(state.history.canUndo)
            }
            if try format(folder) == 8 {
                // It has gone through; once more with a book of 1.1, as another program brings it.
                let old = legacy()
                try write(old.project, folder, "project.json")
                try write(old.photos, folder, "photos.json")
                await session.checkOutside()
            }
            if stops.count > 60 { return XCTFail("\(stops)") }
        }
        XCTAssertTrue(stops.contains(.staged("locations")), "\(stops)")
        XCTAssertTrue(stops.contains(.recorded), "\(stops)")
        _ = try await editIntro(session)
        try await session.save()
        XCTAssertEqual(try format(folder), 8)
        XCTAssertEqual(text(folder, "texts/intro.md"), "Edited")
        await session.close()
    }

    /// The process ends at any step: the next opening finds the book of before or the converted one, whole, and where the linked files are in either.
    func testTheConversionCanBeCutOffAnywhere() async throws {
        let (folder, before) = try await makeLegacy(), session = try await open(folder, rules: Rules()), id = Self.id
        let crashes = Box<[(step: SaveStep, folder: URL, places: BookLocations)]>([])
        await session.setProbe { [afterACrash] step in
            let (copy, places) = try afterACrash(of: folder, id: id, number: crashes.value.count)
            crashes.value.append((step, copy, places))
        }
        try await session.convert(.convert)
        await session.setProbe { _ in }
        let after = try contents(folder)
        await session.close()
        XCTAssertGreaterThan(crashes.value.count, 6)
        var formats: Set<Int> = []
        for (step, copy, places) in crashes.value {
            let again = try await BookSession.open(copy, locations: places, rules: Rules(), outsideChanges: .watched, saving: .onRequest), book = await again.current.snapshot, known = await again.sourceLocations
            let format = try XCTUnwrap(BookFormat.version(book.documents)), expected = format == 8 ? after : before
            formats.insert(format)
            XCTAssertEqual(book.documents.mapValues(BookFiles.digest), expected.filter { book.documents[$0.key] != nil }, "\(step)")
            XCTAssertNotNil(known.allowed("photo:two", at: format == 8 ? nil : original.path), "\(step)")
            XCTAssertTrue(try format == 5 || ledger(id, places).first?.string("checkpoint") == "old", "\(step): the history is not lost")
            XCTAssertNil(known.allowed("photo:no", at: format == 8 ? nil : "/nowhere/three.jpg"), "\(step)")
            // The user has answered already.
            _ = try await editIntro(again)
            try await again.save()
            XCTAssertEqual(try self.format(copy), 8, "\(step)")
            XCTAssertEqual(try ledger(id, places).compactMap { $0.string("label") }.filter { $0 == "Convert to format 8" }.count <= 1, true, "\(step)")
            await again.close()
        }
        XCTAssertEqual(formats, [5, 8])
    }

    /// Git, or a backup, brings the book of before into the folder. The user has decided for this book.
    func testAnOlderBookThatComesBackIsConvertedWithoutAQuestion() async throws {
        let (folder, _) = try await makeLegacy(), old = legacy()
        var session = try await open(folder, rules: Rules())
        try await session.convert(.convert)
        let after = try contents(folder)
        for isOpen in [true, false] {
            if !isOpen { await session.close() }
            try write(old.project, folder, "project.json")
            try write(old.photos.replacingOccurrences(of: original.path, with: "/another/mac/two.jpg"), folder, "photos.json")
            if isOpen { await session.checkOutside() } else { session = try await open(folder, rules: Rules()) }
            let known = await session.sourceLocations
            XCTAssertNotNil(known.allowed("photo:two", at: "/another/mac/two.jpg"), "it was located here")
            XCTAssertEqual(try format(folder), 5, "opening it does not convert it")
            _ = try await editIntro(session, "Edited \(isOpen)")
            try await session.save()
            XCTAssertEqual(try contents(folder).filter { $0.key != "texts/intro.md" }, after.filter { $0.key != "texts/intro.md" })
        }
        await session.close()
    }

    /// The other way round: another program puts the converted book into the folder. Where its files are only the book of before says.
    func testTheConvertedBookThatComesFromElsewhereKeepsItsFiles() async throws {
        let (folder, _) = try await makeLegacy(), session = try await open(folder, rules: Rules()), old = legacy()
        let new = try XCTUnwrap(try LegacyConversion.files(project: Array(old.project.utf8), photos: Array(old.photos.utf8)))
        try Data(new.project).write(to: folder.appendingPathComponent("project.json"))
        try Data(new.photos).write(to: folder.appendingPathComponent("photos.json"))
        await session.checkOutside()
        let (known, format) = (await session.sourceLocations, await session.bookFormat)
        XCTAssertEqual(format, 8)
        XCTAssertNotNil(known.allowed("photo:two", at: nil))
        _ = try await editIntro(session)
        await session.close()
    }

    /// The same while the book was closed: its state has only `approvals.json`, by which a file is allowed at a path that the book no longer has.
    func testTheConvertedBookThatComesWhileItIsClosedKeepsItsFiles() async throws {
        let (folder, _) = try await makeLegacy(), new = try converted(legacy())
        try new.project.write(to: folder.appendingPathComponent("project.json"))
        try new.photos.write(to: folder.appendingPathComponent("photos.json"))
        for _ in 0..<2 {
            let session = try await open(folder, rules: Rules()), known = await session.sourceLocations
            XCTAssertEqual(known.entries.mapValues(\.place.path), ["photo:two": original.path])
            XCTAssertEqual(known.folders.map(\.path), [work.path])
            // The next file that is located writes the others down with it.
            try await session.note(photos: ["ph": "LOCAL-2/L0/001"])
            await session.close()
        }
        let written = try SourceLocations(Data(contentsOf: stateFolder().appendingPathComponent("locations.json")))
        XCTAssertNotNil(written.entries["photo:two"]?.place.data)
    }

    /// The two files come one after the other, and the first alone is no book.
    func testTheConvertedBookThatComesInTwoHalvesKeepsItsFiles() async throws {
        for round in 0...1 {
            if round > 0 { try FileManager.default.removeItem(at: locations.books) }
            let (folder, _) = try await makeLegacy("Halves \(round).imageflow"), session = try await open(folder, rules: Rules(isStrict: true))
            // Of this book: the legacy files have the ID of the one made last.
            let new = try converted(legacy()), files = [("project.json", new.project), ("photos.json", new.photos)]
            for (at, file) in (round == 0 ? files : files.reversed()).enumerated() {
                try file.1.write(to: folder.appendingPathComponent(file.0))
                await session.checkOutside()
                let format = await session.bookFormat
                XCTAssertEqual(format, at == 0 ? 5 : 8)
            }
            let known = await session.sourceLocations
            XCTAssertEqual(known.entries.keys.sorted(), ["photo:two"])
            await session.close()
        }
    }

    /// A book that was moved, or restored, opens with a state of its own. The user converts it, and then says that it is the book this Mac knows.
    func testTheAnswerAfterTheConversionBringsTheFilesBack() async throws {
        let (folder, _) = try await makeLegacy(), moved = try copy(folder, "Moved.imageflow")
        try disconnect(Self.id)
        let session = try await open(moved, rules: Rules()), question = await session.question
        XCTAssertNotNil(question)
        try await session.convert(.convert)
        var known = await session.sourceLocations
        XCTAssertEqual(known.entries, [:])
        XCTAssertEqual(known.unapproved, ["photo:two": original.path, "photo:no": "/nowhere/three.jpg"], "where they were is kept, and is no approval")
        try await session.answer(.same)
        known = await session.sourceLocations
        XCTAssertEqual(known.entries.mapValues(\.place.path), ["photo:two": original.path])
        await session.close()
        let again = try await open(moved, rules: Rules())
        known = await again.sourceLocations
        XCTAssertEqual(known.entries.keys.sorted(), ["photo:two"])
        await again.close()
    }

    /// One that cannot be read, wholly or in part, is kept beside the new one.
    func testADamagedStoreIsSetAside() async throws {
        let (folder, _) = try await makeLegacy(), session = try await open(folder, rules: Rules())
        try await session.convert(.convert)
        await session.close()
        let state = try stateFolder(), place = state.appendingPathComponent("locations.json"), whole = try String(contentsOf: place, encoding: .utf8)
        try FileManager.default.removeItem(at: state.appendingPathComponent("approvals.json"))
        for (round, damaged) in [String(whole.dropLast(3)), whole.replacingOccurrences(of: "\"photo:two\" : {", with: "\"photo:x\" : 1,\n    \"photo:two\" : {")].enumerated() {
            XCTAssertNotEqual(damaged, whole)
            try Data(damaged.utf8).write(to: place)
            let session = try await open(folder, rules: Rules())
            XCTAssertEqual(try String(contentsOf: place, encoding: .utf8), damaged, "it is not written by opening the book")
            try await session.approve([SourceGrant(key: "photo:no", path: original.path, accept: nil)])
            let known = await session.sourceLocations
            XCTAssertEqual(known.entries.keys.sorted(), round == 0 ? ["photo:no"] : ["photo:no", "photo:two"])
            await session.close()
            let kept = try FileManager.default.contentsOfDirectory(atPath: state.path).filter { $0.hasPrefix("locations-damaged-") }
            XCTAssertEqual(kept.count, round + 1)
            XCTAssertTrue(try kept.contains { try String(contentsOf: state.appendingPathComponent($0), encoding: .utf8) == damaged })
        }
    }

    /// What is in the folder of an early release means nothing in a book that no such release opens.
    func testALegacyFolderInAConvertedBookIsIgnored() async throws {
        let (folder, _) = try await makeLegacy(), session = try await open(folder, rules: Rules())
        try await session.convert(.convert)
        await session.close()
        let place = folder.appendingPathComponent(".imageflow")
        try FileManager.default.createDirectory(at: place.appendingPathComponent("history"), withIntermediateDirectories: true)
        try write(#"{"pid":\#(getpid()),"host":"\#(ProcessInfo.processInfo.hostName)"}"#, folder, ".imageflow/writer.lock")
        try write("{\"checkpoint\":\"planted\"}\n", folder, ".imageflow/history/ledger.jsonl")
        try write("{", folder, ".imageflow/journal.json")
        try FileManager.default.removeItem(at: locations.books)
        let again = try await open(folder, rules: Rules())
        _ = try await editIntro(again)
        try await edit(again, ["photos.json": try XCTUnwrap(text(folder, "photos.json")) + "\n"])
        try await again.save()
        XCTAssertEqual(try ledger().compactMap { $0.string("checkpoint") }.contains("planted"), false)
        await again.close()
    }
}
