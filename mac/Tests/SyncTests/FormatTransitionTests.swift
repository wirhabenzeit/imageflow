import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowLocations
@testable import ImageFlowSync

/// The way of a synced book from version 2 of the format to version 3, row by row as the table in docs/decisions/0020-sync-format-3.md (section 6) has it. Each Mac has a store of its own over one storage.
/// Both have this app, unless a test says that one edits as ImageFlow 1.1 does: without converting anything.
final class FormatTransitionTests: EngineTestCase {
    private let far = "markdown:far", place = "/Users/one/Notes/far.md"

    /// With a linked text, whose place only the Mac knows that has it.
    private func legacyPair() async throws -> (Mac, Mac) {
        let pair = try await pair(converts: true) { [place] project, _ in project = project.setting(["texts", "far"], .record([("path", .string(place)), ("linked", .bool(true))])) }
        // The user has allowed the book to read it, on both.
        let grant = Data(#"{"\#(far)": {"path": "\#(place)"}}"#.utf8)
        for mac in [pair.0, pair.1] { try await mac.session.withState { try BookFiles.replace($0.path + "/" + BookClaim.approvals, with: grant) } }
        return pair
    }
    /// As the user does it who has said Convert before the edit.
    private func convert(_ mac: Mac, title: String? = nil) async throws {
        try await mac.session.convert(.convert)
        if let title { try await mac.title(title) }
        try await mac.session.save()
    }
    /// A change of another program in the folder, as ImageFlow 1.1 on this Mac makes it.
    private func changeOutside(_ mac: Mac, _ change: (inout Record) -> Void) async throws {
        let file = mac.folder.appendingPathComponent("project.json")
        var project = try XCTUnwrap(Value(parsing: Data(contentsOf: file)).record)
        change(&project)
        try Data(JSONText.file(project)).write(to: file)
        await mac.session.checkOutside()
    }
    private func manifests(_ folder: URL) throws -> [Data] { try ["project.json", "photos.json"].map { try Data(contentsOf: folder.appendingPathComponent($0)) } }
    private func format(_ mac: Mac) throws -> Int? { try mac.json("project.json")["schemaVersion"] as? Int }
    private func versions() async throws -> [Int] { try await commits().map { $0.bookFormat == nil ? 2 : 3 } }
    private func convertedElsewhere(_ outcome: SyncOutcome, line: UInt = #line) {
        guard case .convertedElsewhere = outcome.result else { return XCTFail("\(outcome.result)", line: line) }
        XCTAssertEqual(outcome.pushed + outcome.pulled + outcome.changed, [], line: line)
    }
    /// All that is on the remote.
    private func remote() async throws -> Set<String> { Set(try await store.list("books/").map(\.key)) }

    // MARK: A book that nobody converts

    /// "A legacy book is opened and not changed", and its background sync, too.
    func testABookThatIsOnlyOpenedStaysAsItIs() async throws {
        let (one, other) = try await legacyPair(), before = try [manifests(one.folder), manifests(other.folder)], there = try await remote()
        for mac in [one, other] {
            try await mac.open()
            let outcome = try await inSync(mac.engine.sync()), hasEdits = try await mac.engine.hasEdits()
            XCTAssertEqual(outcome.pushed + outcome.pulled, [])
            XCTAssertFalse(hasEdits)
        }
        let after = try await remote()
        XCTAssertEqual(after, there)
        XCTAssertEqual(try [manifests(one.folder), manifests(other.folder)], before)
    }

    /// What is learned of a photo, and what another program changed, goes up in version 2, which ImageFlow 1.1 reads.
    func testABookThatNobodyConvertedSyncsInVersion2() async throws {
        let (one, other) = try await legacyPair()
        _ = try await add("segla", "original", to: one)
        try await inSync(one.engine.sync())
        clock.wait(60)
        try await inSync(other.engine.sync())
        try await changeOutside(other) { $0["title"] = .string("Outside") }
        try await inSync(other.engine.sync())
        try await inSync(one.engine.sync())
        XCTAssertEqual(try one.title(), "Outside")
        let commits = try await commits()
        XCTAssertEqual(commits.count, 3)
        for commit in commits {
            let blob = try await XCTUnwrapped(store.get("books/\(Self.bookID)/content/" + commit.stateDigest))
            XCTAssertNoThrow(try FrozenReader.read(commit.stored(), blob))
        }
        for mac in [one, other] { XCTAssertEqual(try format(mac), 3) }
        try await assertSame(one, other)
    }

    // MARK: Converted here

    /// "The book is converted here, by an edit", and "the content is T's again".
    func testAConversionAloneIsNoEdit() async throws {
        let (one, _) = try await legacyPair(), title = try XCTUnwrap(one.title())
        try await convert(one, title: "Mine")
        try await one.title(title)
        let quiet = try await inSync(one.engine.sync()), hasEdits = try await one.engine.hasEdits()
        XCTAssertEqual(quiet.pushed + quiet.pulled, [])
        XCTAssertFalse(hasEdits)
        XCTAssertEqual(try format(one), 8)
        try await one.title("Mine")
        let sent = try await inSync(one.engine.sync()), commits = try await commits()
        XCTAssertEqual(sent.pushed.count, 1)
        XCTAssertEqual(commits.map(\.bookFormat), [nil, 8])
        XCTAssertEqual(commits[1].parents, [commits[0].commitID])
    }

    /// "A version 2 commit arrives for a book converted here": the other Mac has ImageFlow 1.1.
    func testAVersion2CommitGoesIntoAConvertedBook() async throws {
        for isChanged in [false, true] {
            try await begin()
            let one = try await first(converts: true)
            try await inSync(one.engine.start())
            let old = try await second("Old", of: one, converts: false)
            clock.wait(60)
            try await convert(one, title: isChanged ? "Mine" : nil)
            try await old.caption("segla", "Theirs")
            try await inSync(old.engine.sync())
            clock.wait(60)
            let outcome = try await inSync(one.engine.sync())
            XCTAssertEqual(outcome.pushed.count, isChanged ? 1 : 0)
            XCTAssertEqual(try format(one), 8)
            XCTAssertEqual(try one.caption("segla"), "Theirs")
            let versions = try await versions(), quiet = try await inSync(one.engine.sync())
            XCTAssertEqual(versions, isChanged ? [2, 2, 3] : [2, 2])
            XCTAssertEqual(quiet.pushed + quiet.pulled, [])
            try await assertSame(one)
        }
    }

    // MARK: Converted on another Mac

    /// "A version 3 commit arrives for a book that is legacy here, unchanged since T": it is converted without a question, and still knows where its linked files are.
    func testABookThatHasNothingOfItsOwnIsConvertedByTheVersion() async throws {
        let (one, other) = try await legacyPair()
        try await convert(one, title: "Converted")
        try await inSync(one.engine.sync())
        let look = try await other.engine.look()
        guard case .takes = look else { return XCTFail("\(look)") }
        XCTAssertEqual(try format(other), 3)
        let outcome = try await inSync(other.engine.sync()), quiet = try await inSync(other.engine.sync())
        XCTAssertEqual([outcome.pulled.count, outcome.pushed.count], [1, 0])
        XCTAssertEqual(quiet.pulled + quiet.pushed, [])
        XCTAssertEqual(try format(other), 8)
        XCTAssertFalse(String(decoding: try manifests(other.folder)[0], as: UTF8.self).contains("/Users/"))
        let known = await other.session.sourceLocations.path(of: far), isTold = await other.session.wasConvertedBySync, question = try await other.session.bookToConvert()
        XCTAssertEqual(known, place)
        XCTAssertTrue(isTold)
        XCTAssertNil(question)
        XCTAssertEqual(try copies(other), [])
        try await assertSame(one, other)

        // Told once, also after the app was closed.
        try await other.open()
        let isStillToBeTold = await other.session.wasConvertedBySync
        XCTAssertTrue(isStillToBeTold)
        try await other.session.toldOfConversion()
        try await other.open()
        let isToldAgain = await other.session.wasConvertedBySync, stillKnown = await other.session.sourceLocations.path(of: far), hadIt = await one.session.wasConvertedBySync
        XCTAssertFalse(isToldAgain || hadIt)
        XCTAssertEqual(stillKnown, place)
        // It can be edited at once.
        try await other.title("Edited")
        try await inSync(other.engine.sync())
        try await inSync(one.engine.sync())
        try await assertSame(one, other)
    }

    /// The book here is just what the other Mac has converted and edited: it never synced, or the edit was made on both.
    func testABookThatIsTheVersionAlreadyIsConvertedByIt() async throws {
        let (one, other) = try await legacyPair()
        try await convert(one, title: "Same")
        try await inSync(one.engine.sync())
        try await changeOutside(other) { $0["title"] = .string("Same") }
        try await inSync(other.engine.sync())
        XCTAssertEqual(try format(other), 8)
        let versions = try await versions()
        XCTAssertEqual(versions, [2, 3])
        try await assertSame(one, other)
    }

    /// What is only known of the photos does not count as an edit: it goes up after the version, in version 3.
    func testWhatIsKnownOfThePhotosGoesUpAfterTheVersion() async throws {
        let (one, other) = try await legacyPair()
        try await convert(one, title: "Converted")
        try await inSync(one.engine.sync())
        clock.wait(60)
        let digest = try await add("segla", "original", to: other)
        let outcome = try await inSync(other.engine.sync()), versions = try await versions()
        XCTAssertEqual([outcome.pulled.count, outcome.pushed.count], [1, 1])
        XCTAssertEqual(versions, [2, 3, 3])
        try await inSync(one.engine.sync())
        XCTAssertEqual((((try one.json("assets-meta.json")["assets"] as? NSDictionary)?["segla"]) as? NSDictionary)?["digest"] as? String, digest)
        try await assertSame(one, other)
    }

    /// "… with unsaved or unsynced changes": nothing is written until the user has answered. Not Now leaves everything as it was, and Convert merges.
    func testABookWithChangesOfItsOwnAsksFirst() async throws {
        for answer in [ConversionAnswer.convert, .keepCopy] {
            try await begin()
            let (one, other) = try await legacyPair()
            try await convert(one, title: "Converted")
            try await inSync(one.engine.sync())
            clock.wait(60)
            try await changeOutside(other) { $0 = $0.setting(["params", "mine"], .bool(true)) }
            let before = try manifests(other.folder), there = try await remote(), record = try await other.record.lastSynced
            // Asked again each time, and after the app was closed, it is the same, and never an error.
            for round in 0..<3 {
                if round == 2 { try await other.open() }
                convertedElsewhere(try await other.engine.sync())
                let look = try await other.engine.look()
                guard case .ends(.convertedElsewhere) = look else { return XCTFail("\(look)") }
            }
            let (now, still) = (try await remote(), try await other.record.lastSynced)
            XCTAssertEqual(try manifests(other.folder), before)
            XCTAssertEqual(now, there)
            XCTAssertEqual(still, record)
            let isTold = await other.session.wasConvertedBySync, isBoundToConvert = await other.session.mayConvert
            XCTAssertFalse(isTold || isBoundToConvert)
            // Another change to the book as it is.
            try await changeOutside(other) { $0 = $0.setting(["params", "mine"], .string("later")) }
            convertedElsewhere(try await other.engine.sync())

            let last = try manifests(other.folder), copy = try await other.session.convert(answer)
            XCTAssertEqual(copy != nil, answer == .keepCopy)
            if let copy { XCTAssertEqual(try manifests(copy)[1], last[1]); XCTAssertEqual(try object(manifests(copy)[0])["schemaVersion"] as? Int, 3) }
            let merged = try await inSync(other.engine.sync())
            XCTAssertEqual([merged.pulled.count, merged.pushed.count], [1, 1])
            try await inSync(one.engine.sync())
            XCTAssertEqual(try one.title(), "Converted")
            XCTAssertEqual((try one.json("project.json")["params"] as? NSDictionary)?["mine"] as? String, "later")
            let known = await other.session.sourceLocations.path(of: far), versions = try await versions()
            XCTAssertEqual(known, place)
            XCTAssertEqual(versions, [2, 3, 3])
            try await assertSame(one, other)
        }
    }
    /// The user has said Don't Edit. Without changes that says nothing about what another Mac has converted.
    func testADeclinedBookIsConvertedByTheVersionToo() async throws {
        let (one, other) = try await legacyPair()
        try await other.session.convert(.decline)
        try await convert(one, title: "Converted")
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        let isDeclined = await other.session.isDeclined, isTold = await other.session.wasConvertedBySync
        XCTAssertFalse(isDeclined)
        XCTAssertTrue(isTold)
        try await assertSame(one, other)
    }
    /// Older manifests come back, as from a backup, into a book that is converted. Nobody asks again, and no version 2 follows one of version 3.
    func testOlderManifestsThatComeBack() async throws {
        for isChanged in [false, true] {
            try await begin()
            let (one, other) = try await legacyPair(), old = try manifests(one.folder)
            try await convert(one, title: "Converted")
            try await inSync(one.engine.sync())
            for (name, bytes) in zip(["project.json", "photos.json"], old) { try bytes.write(to: one.folder.appendingPathComponent(name)) }
            await one.session.checkOutside()
            if isChanged { try await changeOutside(one) { $0["title"] = .string("Back") } }
            clock.wait(60)
            try await inSync(one.engine.sync())
            try await inSync(other.engine.sync())
            let versions = try await versions()
            XCTAssertEqual(versions, [2, 3, 3])
            XCTAssertEqual([try format(one), try format(other)], [8, 8])
            try await assertSame(one, other)
        }
    }

    // MARK: Merges

    /// "A native Mac converts while another native Mac has edits made offline", in both orders.
    func testTwoMacsThatConvertOffline() async throws {
        for isTurned in [false, true] {
            try await begin()
            let (one, other) = try await legacyPair()
            try await convert(one, title: "Mine")
            try await convert(other)
            try await other.caption("segla", "Theirs")
            try await other.write("texts/arrival.md", "Theirs.\n")
            let order = isTurned ? [other, one] : [one, other]
            for mac in order + order {
                try await inSync(mac.engine.sync())
                clock.wait(60)
            }
            XCTAssertEqual(try one.title(), "Mine")
            XCTAssertEqual(try one.caption("segla"), "Theirs")
            XCTAssertEqual(try one.text("texts/arrival.md"), "Theirs.\n")
            let versions = try await versions()
            XCTAssertEqual(versions, [2, 3, 3])
            try await assertSame(one, other)
        }
    }
    /// The same field on both: a conflict, or both kept.
    func testTwoMacsThatConvertOfflineAndEditTheSame() async throws {
        for keepsBoth in [false, true] {
            try await begin()
            let (one, other) = try await legacyPair()
            try await convert(one, title: "Mine")
            try await convert(other, title: "Theirs")
            try await inSync(one.engine.sync())
            clock.wait(60)
            let divergence = try diverged(await other.engine.sync())
            guard case .conflicts(let conflicts) = divergence.reason, conflicts.count == 1 else { return XCTFail("\(divergence.reason)") }
            if keepsBoth { try await inSync(other.engine.keepBoth(divergence.id)) } else { try await inSync(other.engine.resolve(divergence.id, choices: MergeChoices(defaultSide: .local))) }
            try await inSync(one.engine.sync())
            XCTAssertEqual(try one.title(), keepsBoth ? "Mine" : "Theirs")
            let kept = try copies(other)
            XCTAssertEqual(kept.count, keepsBoth ? 1 : 0)
            for copy in kept {
                XCTAssertEqual(try other.title(in: copy), "Theirs")
                XCTAssertEqual(try other.json("project.json", in: copy)["schemaVersion"] as? Int, 8)
            }
            try await assertSame(one, other)
        }
    }

    /// "If its version 2 commit D reached the remote first": tips of both versions after T, and two Macs that join them at once make one commit.
    func testTipsOfBothVersionsAreJoinedAlikeOnEveryMac() async throws {
        let one = try await first(converts: true)
        try await inSync(one.engine.start())
        let old = try await second("Old", of: one, converts: false), other = try await second("Laptop", of: one, converts: true), third = try await second("Third", of: one, converts: true)
        clock.wait(60)
        try await convert(one, title: "Converted")
        try await old.caption("segla", "Of ImageFlow 1.1")
        try await fork(one, old)
        let forked = try await tips()
        XCTAssertEqual(Set(forked.map(\.bookFormat)), [nil, 8])

        // Neither has seen the other's commit when it sends its own. One of them has converted its book, and the other has not.
        try await convert(third)
        let otherEngine = other.engine!
        let (mine, theirs) = try await together(third, { try await third.engine.sync() }, { try await otherEngine.sync() })
        try inSync(mine)
        try inSync(theirs)
        let sent = try await commits(), tips = try await tips()
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(tips.count, 1)
        XCTAssertEqual(tips[0].bookFormat, 8)
        XCTAssertEqual(tips[0].parents, CommitHeader.tips(of: forked).map(\.commitID))
        try await inSync(one.engine.sync())
        XCTAssertEqual(try one.title(), "Converted")
        XCTAssertEqual(try one.caption("segla"), "Of ImageFlow 1.1")
        XCTAssertEqual([try format(one), try format(other), try format(third)], [8, 8, 8])
        try await assertSame(one, other, third)
    }
    /// Two merges of one fork, decided alike or each its own way, are joined again: their base is made of versions of both kinds.
    func testAMergeOfMergesAcrossTheConversion() async throws {
        for isAlike in [true, false] {
            try await begin()
            let (one, other) = try await legacyPair()
            try await convert(one, title: "Mine")
            try await one.caption("segla", "Of one")
            try await convert(other, title: "Theirs")
            try await other.write("texts/arrival.md", "Of the other.\n")
            try await fork(one, other)
            let first = try diverged(await one.engine.sync()), second = try diverged(await other.engine.sync()), otherEngine = other.engine!
            let (mine, theirs) = try await together(one, { try await one.engine.resolve(first.id, choices: MergeChoices(defaultSide: .local)) }, { try await otherEngine.resolve(second.id, choices: MergeChoices(defaultSide: isAlike ? .remote : .local)) })
            try inSync(theirs)
            // Of two decisions the user is asked for the one that counts. Both merges have the time of the fork's last version, so their order is that of their IDs, which are others in each run. It is the same
            // for every Mac, and where the user takes what the remote has, the last of its versions counts.
            var title = "Mine"
            if isAlike { try inSync(mine) } else {
                let divergence = try diverged(mine), tips = try await tips()
                XCTAssertEqual(Set(tips.map(\.title.text)), ["Mine", "Theirs"])
                XCTAssertEqual(Set(tips.map(\.createdAt)).count, 1)
                title = try XCTUnwrap(tips.last).title.text
                try await inSync(one.engine.resolve(divergence.id, choices: MergeChoices(defaultSide: .remote)))
            }
            for mac in [other, one] { try await inSync(mac.engine.sync()) }
            for mac in [one, other] {
                XCTAssertEqual([try mac.title(), try mac.caption("segla"), try mac.text("texts/arrival.md")], [title, "Of one", "Of the other.\n"], "\(mac.name), \(isAlike)")
                XCTAssertEqual(try copies(mac), [])
            }
            try await assertSame(one, other)
            let formats = try await Set(commits().dropFirst().map(\.bookFormat))
            XCTAssertEqual(formats, [8])
        }
    }

    // MARK: Older versions, the library, and a crash

    /// "An old version is restored after conversion". The app has no command for that: whoever does it puts the manifests of the version into the folder, and the app takes them as any change on the disk, by
    /// itself or with Use Version on Disk. The places stay, and it goes up in version 3.
    func testTheManifestsOfAVersion2SnapshotArePutBackIntoAConvertedBook() async throws {
        for isAsked in [false, true] {
            try await begin()
            let (one, other) = try await legacyPair(), old = try await commits()[0], title = try one.title()
            try await convert(one, title: "Converted")
            try await inSync(one.engine.sync())
            clock.wait(60)
            let bytes = try await XCTUnwrapped(store.get("books/\(Self.bookID)/content/" + old.stateDigest)), blob = try StateBlob.read(Array(bytes), digest: old.stateDigest), saved = try await one.session.savedBook(ownedFiles: LocalBook.ownedFiles)
            let made = try SyncedSnapshot(blob.book).manifests(project: saved.project, photos: saved.photos)
            for (name, bytes) in [("project.json", made.project), ("photos.json", made.photos)] { try bytes.write(to: one.folder.appendingPathComponent(name)) }
            if isAsked { try await one.title("Not saved yet") }
            await one.session.checkOutside()
            let change = await one.session.current.outsideChange
            XCTAssertEqual(change != nil, isAsked)
            if let change {
                _ = try await one.session.resolve(change.id, keeping: .outside)
                try await one.session.save()
            }
            let sent = try await inSync(one.engine.sync()), commits = try await commits(), known = await one.session.sourceLocations.path(of: far)
            XCTAssertEqual(sent.pushed.count, 1)
            XCTAssertEqual(commits.map(\.bookFormat), [nil, 8, 8])
            XCTAssertEqual(try format(one), 8)
            XCTAssertEqual(try one.title(), title)
            XCTAssertEqual(known, place)
            try await inSync(other.engine.sync())
            try await assertSame(one, other)
        }
    }

    /// A book of the library comes in the format of its latest version: getting it converts nothing.
    func testADownloadHasTheFormatOfTheVersion() async throws {
        let (one, _) = try await legacyPair()
        for isConverted in [false, true] {
            if isConverted {
                try await convert(one, title: "Converted")
                try await inSync(one.engine.sync())
            }
            let name = isConverted ? "New" : "Same", folder = work.appendingPathComponent(name + "/Coast.imageflow"), locations = BookLocations(books: work.appendingPathComponent(name + "/state"))
            try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await BookDownload(from: one.remote, locations: locations, staging: work.appendingPathComponent(name + "/staging")).download(Self.bookID, to: folder)
            let got = try await mac(name, folder, converts: true), quiet = try await inSync(got.engine.sync()), known = await got.session.sourceLocations.path(of: far)
            XCTAssertEqual(try format(got), isConverted ? 8 : 3)
            XCTAssertEqual(quiet.pushed + quiet.pulled, [])
            XCTAssertNil(known)
            XCTAssertEqual(String(decoding: try manifests(folder)[0], as: UTF8.self).contains(PortableManifests.unlocatedRoot), !isConverted)
        }
    }

    /// "Crash at each step of the converting pull": the book and its places are as they were, or wholly new, and the next opening finishes or begins it anew.
    func testCutOffAtEachStepOfTheConvertingPull() async throws {
        // Those that a pull of this version goes through.
        let steps = Locked<[SaveStep]>([])
        func made(_ probe: @escaping @Sendable (SaveStep) throws -> Void) async throws -> (Mac, Mac) {
            try await begin()
            let (one, other) = try await legacyPair()
            try await convert(one, title: "Converted")
            try await one.write("texts/arrival.md", "Converted.\n")
            try await one.session.replaceResources { try Data("theirs\n".utf8).write(to: $0.appendingPathComponent("template/Style.css")) }
            try await inSync(one.engine.sync())
            await other.session.setProbe(probe)
            return (one, other)
        }
        let whole = try await made { step in steps.change { $0.append(step) } }
        try await inSync(whole.1.engine.sync())
        let all = steps.value.reduce(into: [SaveStep]()) { if !$0.contains($1) { $0.append($1) } }
        XCTAssertTrue(all.contains(.pullPrepared) && all.contains(.pullMarked) && all.contains(.pullRecorded), "\(all)")
        for step in all {
            let isCut = Locked(false), (one, other) = try await made { if $0 == step { isCut.change { $0 = true } }; if isCut.value { throw Cut() } }
            let before = try manifests(other.folder)
            _ = try? await other.engine.sync()
            XCTAssertTrue(isCut.value, "\(step)")
            // As the crash leaves it: each manifest is the old one or the new one.
            try await other.open()
            let after = try manifests(other.folder), isNew = try format(other) == 8, known = await other.session.sourceLocations.path(of: far), isTold = await other.session.wasConvertedBySync
            if isNew {
                XCTAssertEqual(known, place, "\(step)")
                XCTAssertTrue(isTold, "\(step)")
                XCTAssertEqual(try manifests(one.folder)[1], after[1], "\(step)")
            } else {
                XCTAssertEqual(after, before, "\(step)")
                XCTAssertFalse(isTold, "\(step)")
            }
            try await inSync(other.engine.sync())
            let told = await other.session.wasConvertedBySync, place = await other.session.sourceLocations.path(of: far)
            XCTAssertTrue(told, "\(step)")
            XCTAssertEqual(place, self.place, "\(step)")
            XCTAssertEqual(try other.text("template/Style.css"), "theirs\n")
            let count = try await commits().count
            XCTAssertEqual(count, 2, "\(step)")
            try await assertSame(one, other)
        }
    }

    // MARK: Versions of both kinds that no merge joins

    /// How a book of formats 1 to 7 may say something that its conversion says otherwise. All but the first were made by hand, or by a program: the state of such a book has another revision by the rule of
    /// version 2 once it is converted.
    private enum Form: CaseIterable {
        case plain, absolute, saysNotLinked, requires
        func change(_ project: inout Record, _ photos: inout Record) {
            switch self {
            case .plain: break
            case .absolute: photos["byHand"] = .record([("path", .string("/Users/one/Pictures/by-hand.jpg")), ("caption", .string(""))])
            case .saysNotLinked: photos["byHand"] = .record([("path", .string("photos/by-hand.jpg")), ("linked", .bool(false)), ("caption", .string(""))])
            case .requires: project["requires"] = .list([.string("something")])
            }
        }
    }
    /// A Mac that has converted the book and given it another template, one with ImageFlow 1.1 that has changed it at the same time, and one that has the book as both began. The remote has both versions.
    /// `relinked`: the file to which the one with ImageFlow 1.1 has linked the text.
    private func unjoinable(_ form: Form, relinked: String? = nil) async throws -> (one: Mac, old: Mac, other: Mac) {
        let one = try await first(converts: true) { [place] project, photos in
            project = project.setting(["texts", "far"], .record([("path", .string(place)), ("linked", .bool(true))]))
            form.change(&project, &photos)
        }
        try await inSync(one.engine.start())
        let old = try await second("Old", of: one, converts: false), other = try await second("Laptop", of: one, converts: true)
        clock.wait(60)
        let grant = Data(#"{"\#(far)": {"path": "\#(place)"}}"#.utf8)
        for mac in [one, other] { try await mac.session.withState { try BookFiles.replace($0.path + "/" + BookClaim.approvals, with: grant) } }
        try await convert(one)
        try await one.edit(#"{"project": {"template.id": "another"}}"#)
        if let relinked { try await changeOutside(old) { $0 = $0.setting(["texts", "far"], .record([("path", .string(relinked)), ("linked", .bool(true))])) } }
        try await old.title("Of ImageFlow 1.1")
        try await old.write("texts/arrival.md", "Of ImageFlow 1.1.\n")
        try await fork(one, old)
        clock.wait(60)
        return (one, old, other)
    }
    /// The version of the divergence that has this format.
    private func version(_ format: Int?, _ divergence: SyncDivergence, line: UInt = #line) async throws -> String {
        guard case .notMergeable = divergence.reason else { throw XCTestError(.failureWhileWaiting, userInfo: [NSLocalizedDescriptionKey: "line \(line): \(divergence.reason)"]) }
        let tip = try await tips().first { $0.bookFormat == format }
        return try XCTUnwrap(tip, line: line).commitID
    }
    /// What this Mac knows of the places of a book beside the one it syncs.
    private func places(_ folder: URL, on mac: Mac) async throws -> SourceLocations {
        let session = try await BookSession.open(folder, locations: mac.locations, rules: mac.rules, outsideChanges: .watched, saving: .onRequest), known = await session.sourceLocations
        await session.abandon()
        return known
    }

    /// The version of ImageFlow 1.1 is kept beside a book in the newest format, as a book in that format, also where the conversion changes what the version says.
    func testAVersion2TipIsKeptBesideAConvertedBook() async throws {
        for form in Form.allCases {
            try await begin()
            let (one, _, other) = try await unjoinable(form), divergence = try diverged(await one.engine.sync()), own = try await version(8, divergence)
            let kept = try await inSync(one.engine.keepBoth(divergence.id, goingOnWith: own)), copy = try XCTUnwrap(kept.conflictCopies.first)
            XCTAssertEqual(try copies(one).map(\.lastPathComponent), [copy.lastPathComponent], "\(form)")
            XCTAssertEqual(try one.title(in: copy), "Of ImageFlow 1.1")
            XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("texts/arrival.md"), encoding: .utf8), "Of ImageFlow 1.1.\n")
            XCTAssertEqual(try one.json("project.json", in: copy)["schemaVersion"] as? Int, 8)
            XCTAssertEqual((try one.json("project.json")["template"] as? NSDictionary)?["id"] as? String, "another")
            let versions = try await versions()
            XCTAssertEqual(versions.sorted(), [2, 2, 3, 3], "\(form)")
            try await inSync(other.engine.sync())
            try await assertSame(one, other)
        }
    }
    /// The user goes on with the version of ImageFlow 1.1: it becomes one of version 3, as the line has one, and what was given up is beside the book.
    func testKeepBothGoesOnWithAVersion2Tip() async throws {
        for form in Form.allCases {
            for isLegacy in [false, true] {
                try await begin()
                let (one, _, other) = try await unjoinable(form), mac = isLegacy ? other : one, divergence = try diverged(await mac.engine.sync()), theirs = try await version(nil, divergence)
                let kept = try await inSync(mac.engine.keepBoth(divergence.id, goingOnWith: theirs)), copy = try XCTUnwrap(kept.conflictCopies.first)
                XCTAssertEqual(try copies(mac).count, 1, "\(form), \(isLegacy)")
                XCTAssertEqual((try mac.json("project.json", in: copy)["template"] as? NSDictionary)?["id"] as? String, "another")
                XCTAssertEqual([try mac.title(), try mac.text("texts/arrival.md")], ["Of ImageFlow 1.1", "Of ImageFlow 1.1.\n"])
                XCTAssertEqual(try format(mac), 8)
                let known = try await [mac.session.sourceLocations.path(of: far), places(copy, on: mac).path(of: far)]
                XCTAssertEqual(known, [place, place], "\(form), \(isLegacy)")
                let versions = try await versions(), tips = try await tips()
                XCTAssertEqual(versions.sorted(), [2, 2, 3, 3], "\(form), \(isLegacy)")
                XCTAssertEqual(tips.map(\.parents.count), [2])
                for mac in [one, other] { try await inSync(mac.engine.sync()) }
                try await assertSame(one, other)
            }
        }
    }
    /// A copy that does not hold what it is to hold does not stay, whichever version it is of, and nothing is given up for it.
    func testACopyThatIsNotTheVersionIsTakenAway() async throws {
        for isOwn in [false, true] {
            try await begin()
            let (one, _, _) = try await unjoinable(.absolute), divergence = try diverged(await one.engine.sync()), chosen = try await version(isOwn ? nil : 8, divergence)
            let before = try manifests(one.folder), there = try await remote(), states = try FileManager.default.contentsOfDirectory(atPath: one.locations.books.path).sorted()
            // Something else writes into it as it is made.
            let isSpoiled = Locked(false)
            try await BookFiles.$flushed.withValue({ path in
                let parts = path.components(separatedBy: "/")
                guard let made = parts.firstIndex(where: { $0.hasPrefix(BookCopy.prefix) }), !isSpoiled.value else { return }
                let text = URL(fileURLWithPath: parts[...made].joined(separator: "/") + "/texts/arrival.md")
                guard FileManager.default.fileExists(atPath: text.path), (try? Data("Something else.\n".utf8).write(to: text)) != nil else { return }
                isSpoiled.change { $0 = true }
            }) {
                do {
                    let outcome = try await one.engine.keepBoth(divergence.id, goingOnWith: chosen)
                    XCTFail("\(outcome.result)")
                } catch SyncEngineError.copyDiffers {}
            }
            XCTAssertTrue(isSpoiled.value)
            let now = try await remote()
            XCTAssertEqual(try copies(one), [])
            XCTAssertEqual(try manifests(one.folder), before)
            XCTAssertEqual(now, there)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: one.locations.books.path).sorted(), states)
            // The next attempt is a good one.
            let kept = try await inSync(one.engine.keepBoth(divergence.id, goingOnWith: chosen))
            XCTAssertEqual(try copies(one).map(\.lastPathComponent), kept.conflictCopies.map(\.lastPathComponent))
            XCTAssertEqual(kept.conflictCopies.count, 1)
        }
    }
    /// A copy of a version of another Mac knows where the linked files are that this Mac knows of, and that the version still has: those of the same key and name. Nothing else is approved.
    func testAKeptVersionKnowsThePlacesOfThisMac() async throws {
        for isRelinked in [false, true] {
            try await begin()
            let (one, _, _) = try await unjoinable(.plain, relinked: isRelinked ? "/Users/old/Notes/another.md" : nil), divergence = try diverged(await one.engine.sync()), own = try await version(8, divergence)
            let kept = try await inSync(one.engine.keepBoth(divergence.id, goingOnWith: own)), known = try await places(XCTUnwrap(kept.conflictCopies.first), on: one)
            XCTAssertEqual(known.entries.mapValues(\.place.path), isRelinked ? [:] : [far: place])
            XCTAssertEqual(known.folders, [])
        }
    }

    /// A pull that takes a version 2 commit into a legacy book on a line that was converted, cut off at each step, with and without the staged files: it goes on with them, or gets them again.
    func testCutOffAtEachStepAsAVersion2CommitIsConverted() async throws {
        let steps = Locked<[SaveStep]>([])
        func made(_ form: Form, _ probe: @escaping @Sendable (SaveStep) throws -> Void) async throws -> (Mac, Mac, SyncDivergence, String) {
            try await begin()
            let (one, _, other) = try await unjoinable(form), divergence = try diverged(await other.engine.sync()), theirs = try await version(nil, divergence)
            await other.session.setProbe(probe)
            return (one, other, divergence, theirs)
        }
        let whole = try await made(.plain) { step in steps.change { $0.append(step) } }
        try await inSync(whole.1.engine.keepBoth(whole.2.id, goingOnWith: whole.3))
        let all = steps.value.reduce(into: [SaveStep]()) { if !$0.contains($1) { $0.append($1) } }
        XCTAssertTrue(all.contains(.pullPrepared) && all.contains(.pullMarked) && all.contains(.pullRecorded), "\(all)")
        for (formIndex, form) in [Form.plain, .absolute].enumerated() {
            for (stepIndex, step) in all.enumerated() {
                for isLost in [false, true] {
                    // Each step once, and the four ways in turn. The nightly run has each step in every way.
                    guard isFullRun || stepIndex % 4 == formIndex * 2 + (isLost ? 1 : 0) else { continue }
                    let name = "\(form), \(step), \(isLost)", isCut = Locked(false)
                    let (one, other, divergence, theirs) = try await made(form) { if $0 == step { isCut.change { $0 = true } }; if isCut.value { throw Cut() } }
                    let before = try manifests(other.folder)
                    _ = try? await other.engine.keepBoth(divergence.id, goingOnWith: theirs)
                    XCTAssertTrue(isCut.value, name)
                    let staging = try await other.session.withState { $0.url.appendingPathComponent(PullPlan.stagedName, isDirectory: true) }
                    await other.session.abandon()
                    if isLost { for file in (try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? [] { try FileManager.default.removeItem(at: file) } }
                    do { try await other.open() } catch {
                        XCTAssertTrue(isLost, name)
                        XCTAssertEqual(SyncRepair.after(error).first, .fetchLostFiles, "\(name): \(error)")
                        let isWhole = try await SyncEngine.fetchLostFiles(of: other.folder, locations: other.locations, from: SyncRemote(store))
                        XCTAssertTrue(isWhole, name)
                        guard isWhole else { continue }
                        try await other.open()
                    }
                    if try format(other) != 8 { XCTAssertEqual(try manifests(other.folder), before, name) } else { XCTAssertEqual(try other.title(), "Of ImageFlow 1.1", name) }
                    // What was decided goes on, or is asked for again.
                    if case .diverged(let again) = try await other.engine.sync().result { try await inSync(other.engine.keepBoth(again.id, goingOnWith: theirs)) }
                    XCTAssertEqual([try other.title(), try other.text("texts/arrival.md")], ["Of ImageFlow 1.1", "Of ImageFlow 1.1.\n"], name)
                    let known = await other.session.sourceLocations.path(of: far)
                    XCTAssertEqual(known, place, name)
                    try await inSync(one.engine.sync())
                    try await assertSame(one, other)
                }
            }
        }
    }

    // MARK: Places that were taken before a conversion that did not happen

    private func relink(_ mac: Mac, _ path: String, isApproved: Bool = true) async throws {
        try await changeOutside(mac) { $0 = $0.setting(["texts", "far"], .record([("path", .string(path)), ("linked", .bool(true))])) }
        guard isApproved else { return }
        let grant = Data(#"{"markdown:far": {"path": "\#(path)"}}"#.utf8)
        try await mac.session.withState { try BookFiles.replace($0.path + "/" + BookClaim.approvals, with: grant) }
    }
    /// The conversion, by a version of another Mac or by the user, ends after the places were written and before the book is touched. Then the source is linked to another file in ImageFlow 1.1, which knows
    /// nothing of `locations.json`: the conversion that does happen takes that one.
    func testASourceThatWasLinkedAnewSinceAConversionThatDidNotHappen() async throws {
        let moved = "/Users/one/Notes/new/other.md"
        for isPull in [true, false] {
            for isApproved in [true, false] {
                try await begin()
                let name = "\(isPull), \(isApproved)", (one, other) = try await legacyPair()
                try await convert(one, title: "Converted")
                try await inSync(one.engine.sync())
                clock.wait(60)
                let isCut = Locked(false)
                await other.session.setProbe { if $0 == (isPull ? .pullSigned : .staged("locations")) { isCut.change { $0 = true } }; if isCut.value { throw Cut() } }
                if isPull { _ = try? await other.engine.sync() } else { _ = try? await other.session.convert(.convert) }
                XCTAssertTrue(isCut.value, name)
                try await other.open()
                XCTAssertEqual(try format(other), 3, name)
                let early = await other.session.sourceLocations.path(of: far)
                XCTAssertEqual(early, place, name)

                try await relink(other, moved, isApproved: isApproved)
                try await other.open()
                // Until then, too, the book reads the file that it says.
                let read = await other.session.sourceLocations.allowed(far, at: moved)?.place.path
                XCTAssertEqual(read, isApproved ? moved : nil, name)
                try await other.session.convert(.convert)
                let known = await other.session.sourceLocations
                XCTAssertEqual(known.path(of: far), isApproved ? moved : nil, name)
                XCTAssertEqual(known.unapproved, isApproved ? [:] : [far: moved], name)
                try await other.open()
                let still = await other.session.sourceLocations.path(of: far)
                XCTAssertEqual(still, isApproved ? moved : nil, name)
            }
        }
    }
    /// What the user chose with Locate in this app counts for more than what the book said before.
    func testALocatedSourceKeepsItsPlaceThroughTheConversion() async throws {
        let (_, other) = try await legacyPair(), file = work.appendingPathComponent("far.md")
        try Data("a text".utf8).write(to: file)
        await other.session.setProbe { if $0 == .staged("locations") { throw Cut() } }
        _ = try? await other.session.convert(.convert)
        try await other.open()
        try await other.session.approve([SourceGrant(key: far, path: file.path)])
        try await relink(other, "/Users/one/Notes/new/other.md")
        try await other.session.convert(.convert)
        let known = await other.session.sourceLocations.path(of: far)
        XCTAssertEqual(known, file.path)
    }

    /// "The bridge meets a version 3 remote", as far as this repository has its reader: the schemas of version 2 refuse the commit and its snapshot as those of a newer version, by the rule of ImageFlow 1.1.
    func testTheReaderOfVersion2RefusesVersion3() async throws {
        let (one, _) = try await legacyPair()
        try await convert(one, title: "Converted")
        try await inSync(one.engine.sync())
        let commits = try await commits(), isNewer: [Bool] = try await {
            var all: [Bool] = []
            for commit in commits {
                let blob = try await XCTUnwrapped(store.get("books/\(Self.bookID)/content/" + commit.stateDigest))
                for read in [{ try FrozenReader.header(commit.stored()) }, { try FrozenReader.blob(blob) }] { do { try read(); all.append(false) } catch SyncFormatError.newer { all.append(true) } }
            }
            return all
        }()
        XCTAssertEqual(isNewer, [false, false, true, true])
    }
}

/// The reader of version 2 alone, without what this app knows of version 3.
private enum FrozenReader {
    static func header(_ bytes: Data) throws { if try SyncSchema.read(Value(parsing: Array(bytes)), SyncSchema.commitHeader(.two), version: 2) == nil { throw SyncFormatError.unreadable } }
    static func blob(_ bytes: Data) throws { if try SyncSchema.read(Value(parsing: Array(bytes)), SyncSchema.stateBlob(.two), version: 1) == nil { throw SyncFormatError.unreadable } }
    static func read(_ commit: Data, _ snapshot: Data) throws {
        try header(commit)
        try blob(snapshot)
    }
}
