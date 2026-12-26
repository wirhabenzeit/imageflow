import ImageFlowBook
import ImageFlowTemplateCompiler
import XCTest
@testable import ImageFlowLibrary

final class TemplateLibraryTests: LibraryTestCase {
    private var root: URL { work.appendingPathComponent("Templates") }

    func testImportingReplacingAndRemoving() async throws {
        let builtIn = try template("app/template", version: "1.0.0"), library = library(builtIns: [.init(folder: builtIn, bookName: "Untitled Trip")])
        var all = await library.templates()
        XCTAssertEqual(all.map(\.id), ["travel"])
        XCTAssertEqual([all[0].bookName, all[0].formatSummary, all[0].version], ["Untitled Trip", "Square", "1.0.0"])
        XCTAssertEqual(all[0].layouts, ["Story", "Page"])

        // An imported one takes the place of the app's.
        let asked = Box<[TemplateImport.Kind]>([]), yes: @Sendable (TemplateImport) async -> Bool = { asked.value.append($0.kind); return true }
        var result = await library.add(try template("two", version: "1.1.0"), asks: yes)
        XCTAssertEqual(result.words, "Travel 1.1.0 was added to the library.")
        all = await library.templates()
        XCTAssertEqual(all.map(\.version), ["1.1.0"])
        XCTAssertTrue(all[0].replacesBuiltIn)
        XCTAssertEqual(names(all[0].folder), ["fonts", "index.tsx"], "no dotfiles")
        XCTAssertEqual(all[0].importedFrom, work.appendingPathComponent("two").path)

        result = await library.add(work.appendingPathComponent("two"), asks: yes)
        XCTAssertEqual(result.status, .unchanged)
        result = await library.add(try template("three", version: "1.10.0"), asks: yes)
        XCTAssertEqual(result.status, .replaced)
        result = await library.add(work.appendingPathComponent("two"), asks: { asked.value.append($0.kind); return false })
        XCTAssertEqual(result.words, "Travel 1.1.0 was not imported.")
        result = await library.add(try template("four", version: "1.10.0", more: "other"), asks: yes)
        XCTAssertEqual(asked.value, [.newer, .newer, .older, .changed])
        XCTAssertEqual(trashed.value.count, 2, "those that were replaced")
        XCTAssertEqual(names(root), ["travel"])

        try await library.remove("travel")
        all = await library.templates()
        XCTAssertEqual(all.map(\.version), ["1.0.0"], "the app's is there again")
        do { try await library.remove("travel"); XCTFail("removed") } catch { XCTAssertEqual(error.localizedDescription, "Built-in templates cannot be removed.") }
    }

    /// `library.json` as the Electron app wrote it is left as it is, and what is in it is only believed of the import.
    func testALibraryOfTheElectronAppIsRead() async throws {
        let note = #"{"schema":1,"capabilities":"a,b@1.0.0","hash":"old","importedAt":"2026-05-06T07:08:09.123Z","importedFrom":"/Users/a/Travel","info":{"id":"travel","version":"0.1"},"imageProblem":"none"}"#
        try template("Templates/travel/template", version: "3.0")
        try write(["library.json": note, "preview-" + String(repeating: "0", count: 64) + ".jpg": "of an older one"], to: root.appendingPathComponent("travel"))
        try template("Templates/odd/template", id: "broken")
        let library = library(), all = await library.templates()
        XCTAssertEqual(all.map(\.id), ["odd", "travel"])
        XCTAssertEqual(all[0].unavailable, "It is broken.")
        XCTAssertEqual(all[1].version, "3.0")
        XCTAssertEqual(all[1].importedAt.map(LibraryTime.text), "2026-05-06T07:08:09.123Z")
        XCTAssertNil(all[1].picture)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("travel/library.json"), encoding: .utf8), note)

        await library.keep(Data("picture".utf8), of: all[1])
        let picture = await library.template("travel")?.picture
        XCTAssertEqual(picture, root.appendingPathComponent("travel/preview-\(all[1].hash).jpg"))
        // Each is loaded once, and by another launch not again.
        XCTAssertEqual(probes.value, 2)
        _ = await self.library().templates()
        XCTAssertEqual(probes.value, 3, "only the broken one")
    }

    /// Most volumes have one folder for both names: the user is asked, as for any that is replaced, and gets it under its new name.
    func testAnIDThatDiffersOnlyInCaseIsTheSamePlace() async throws {
        let library = library(), asked = Box<[(TemplateImport.Kind, String?)]>([])
        _ = await library.add(try template("one", id: "Travel", version: "2.0")) { _ in true }
        try XCTSkipUnless(FileManager.default.fileExists(atPath: root.appendingPathComponent("travel").path), "a volume that tells them apart")
        let other = try template("two", id: "travel", version: "1.0")
        var result = await library.add(other) { asked.value.append(($0.kind, $0.current?.id)); return false }
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(asked.value.map(\.0), [.older])
        XCTAssertEqual(asked.value.map(\.1), ["Travel"])
        XCTAssertEqual(trashed.value, [])
        result = await library.add(other) { _ in true }
        XCTAssertEqual(result.status, .replaced)
        let all = await library.templates()
        XCTAssertEqual(all.map(\.id), ["travel"])
        XCTAssertEqual(names(root), ["travel"])
        XCTAssertEqual(trashed.value.count, 1)
    }

    /// The user was told that the earlier version goes to the Trash.
    func testWithoutATrashNothingIsReplaced() async throws {
        let library = library()
        _ = await library.add(try template("one")) { _ in true }
        hasNoTrash.value = true
        let result = await library.add(try template("two", version: "2.0.0")) { _ in true }
        guard case .failed(let problem) = result.status else { return XCTFail("\(result.status)") }
        XCTAssertTrue(problem.message.hasPrefix("The version in the library could not be moved to the Trash, so it was kept."), problem.message)
        let all = await library.templates()
        XCTAssertEqual(all.map(\.version), ["1.0.0"])
        XCTAssertEqual(names(root), ["travel"])
    }

    /// The Electron app, or another import, replaces a template between two looks at it.
    func testNothingIsMadeOfTwoVersions() async throws {
        let library = library(openings: openings), first = try template("one"), folder = root.appendingPathComponent("travel/template/index.tsx")
        _ = await library.add(first) { _ in true }
        let found = await library.template("travel"), old = try XCTUnwrap(found)
        let read = try await library.book(from: "travel", hash: old.hash, title: "", withOpeningSpreads: true)
        XCTAssertEqual(read.source.templateHash, old.hash)
        _ = await library.add(try template("two", version: "2.0.0")) { _ in true }
        // What was looked up of the version before, such as its sites, says nothing about this one.
        do { _ = try await library.book(from: "travel", hash: old.hash, title: "", withOpeningSpreads: true); XCTFail("made") } catch { XCTAssertEqual(error.localizedDescription, "The template changed in the library just now. Try again.") }
        await library.keep(Data("picture".utf8), of: old)
        XCTAssertEqual(names(root.appendingPathComponent("travel")), ["library.json", "template"], "no picture of a version that is gone")

        try Data("travel 3.0.0\n".utf8).write(to: folder)
        whileLoading.value = { try? Data("travel 4.0.0\n".utf8).write(to: folder) }
        do { _ = try await library.book(from: "travel", title: "", withOpeningSpreads: true); XCTFail("made") } catch { XCTAssertEqual(error.localizedDescription, "The template changed in the library just now. Try again.") }
        whileLoading.value = nil
        let now = try await library.book(from: "travel", title: "", withOpeningSpreads: true)
        XCTAssertEqual(now.template.version, "4.0.0")
    }

    func testAFileIsWhatTheTemplateWas() async throws {
        let library = library(), folder = try template("source")
        _ = await library.add(folder) { _ in true }
        let file = work.appendingPathComponent("Travel.imageflow-template"), hash = await library.template("travel")?.hash
        try await library.export("travel", to: file)
        try await library.remove("travel")
        let result = await library.add(file) { _ in true }, back = await library.template("travel")
        XCTAssertEqual(result.status, .imported)
        XCTAssertEqual(back?.hash, hash)
        XCTAssertEqual(names(root), ["travel"])
    }

    func testWhatIsNoTemplateIsRefused() async throws {
        let library = library(), folder = work.appendingPathComponent("folder")
        try write(["readme.md": "x"], to: folder)
        var result = await library.add(folder) { _ in true }
        XCTAssertEqual(result.words, "folder could not be imported. This folder is not an ImageFlow template: it has no index.tsx.")
        try FileManager.default.createSymbolicLink(at: try template("linked").appendingPathComponent("b.ts"), withDestinationURL: folder.appendingPathComponent("readme.md"))
        result = await library.add(work.appendingPathComponent("linked")) { _ in true }
        XCTAssertEqual(result.words, "linked could not be imported. b.ts is a symbolic link. Templates must contain their files.")
        XCTAssertEqual(names(root), [])
    }

    /// The app was ended between the steps of an import: before the new one had its name, or when it had it.
    func testAnImportThatWasCutOffLosesNothing() async throws {
        try template("Templates/.replaced-1/template", version: "1.0.0")
        try write(["library.json": #"{"info":{"id":"travel"}}"#], to: root.appendingPathComponent(".replaced-1"))
        try template("Templates/.staging-1/template", version: "2.0.0")
        // One that may be under way is left alone.
        var all = await library().templates()
        XCTAssertEqual(all.count, 0)
        all = await library(patience: 0).templates()
        XCTAssertEqual(all.map(\.version), ["1.0.0"])
        XCTAssertEqual(names(root), ["travel"])

        try template("Templates/.replaced-2/template", version: "0.9.0")
        try write(["library.json": #"{"info":{"id":"travel"}}"#], to: root.appendingPathComponent(".replaced-2"))
        all = await library(patience: 0).templates()
        XCTAssertEqual(all.map(\.version), ["1.0.0"])
        XCTAssertEqual(trashed.value, [".replaced-2"])
    }

    func testVersions() {
        XCTAssertEqual(compareVersions("1.10.0", "1.9.2"), .orderedDescending)
        XCTAssertEqual(compareVersions("1.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(compareVersions("1.0.0-beta", "1.0.0-rc"), .orderedAscending)
    }

    func testTrustIsOfOneVersion() throws {
        let file = work.appendingPathComponent("template-trust.json"), hash = String(repeating: "a", count: 64), old = String(repeating: "b", count: 64)
        try Data(#"{"schema":1,"templates":{"\#(old)":{"origins":["https://old.example"],"id":"a","version":"1","allowedAt":"2026-01-01T00:00:00.000Z"}}}"#.utf8).write(to: file)
        let trust = LibraryTrust(file: file)
        XCTAssertTrue(trust.allows(["https://old.example"], hash: old))
        XCTAssertFalse(trust.allows(["https://maps.example"], hash: hash))
        try trust.allow(["https://maps.example"], hash: hash, id: "travel", version: "1")
        XCTAssertTrue(trust.allows(["https://maps.example"], hash: hash))
        XCTAssertFalse(trust.allows(["https://maps.example", "https://more.example"], hash: hash))
        try trust.revoke(hash)
        XCTAssertEqual(trust.allowed(hash), [])
        XCTAssertEqual(trust.allowed(old), ["https://old.example"])
    }

    /// Its ID says nothing: anyone can give a template that of one of the app's.
    func testAnImportIsNotTrustedForTheIDOfABuiltInOne() async throws {
        let trust = LibraryTrust(file: work.appendingPathComponent("template-trust.json")), sites = ["https://maps.example"]
        let library = library(builtIns: [.init(folder: try template("app/template"), bookName: nil)], openings: openings)
        var found = await library.template("travel"), one = try XCTUnwrap(found)
        XCTAssertEqual(trust.sites(of: one, isOwn: false), sites, "the app's")
        XCTAssertEqual(trust.sitesToDraw(one, isOwn: false), sites)
        _ = await library.add(try template("mine", more: "other")) { _ in true }
        found = await library.template("travel")
        one = try XCTUnwrap(found)
        XCTAssertTrue(one.replacesBuiltIn)
        XCTAssertNil(trust.sites(of: one, isOwn: false))
        XCTAssertNil(trust.sitesToDraw(one, isOwn: false), "its picture would lack its maps, or load them unasked")
        XCTAssertEqual(trust.sites(of: one, isOwn: true), sites, "a copy of one that ImageFlow ships")
        try trust.allow(sites, hash: one.hash, id: one.id, version: one.version)
        XCTAssertEqual(trust.sitesToDraw(one, isOwn: false), sites)
        await library.keep(Data("picture".utf8), of: one)
        found = await library.template("travel")
        XCTAssertNil(trust.sitesToDraw(try XCTUnwrap(found), isOwn: false), "it has one")
    }

    // MARK: A new book

    private let openings = #"[{"layout":"story","params":{"heading":"A \"trip\""}},{"pages":{"right":{"layout":"page"}}},{"pages":{"left":{},"right":{}}}]"#

    func testANewBookStartsAsTheTemplateSays() async throws {
        let library = library(openings: openings)
        _ = await library.add(try template("source")) { _ in true }
        for withOpenings in [true, false] {
            let (entry, _, documents, files) = try await library.book(from: "travel", title: "My trip", withOpeningSpreads: withOpenings)
            XCTAssertEqual(entry.openingSpreads, 3)
            XCTAssertEqual(files.keys.sorted(), ["template/fonts/a.woff2", "template/index.tsx"])
            let project = try XCTUnwrap(JSONSerialization.jsonObject(with: documents["project.json"]!) as? [String: Any]), spreads = project["spreads"] as! [[String: Any]]
            XCTAssertEqual(project["title"] as? String, "My trip")
            XCTAssertEqual(project["template"] as? [String: String], ["id": "travel", "version": "1.0.0", "hash": entry.hash])
            XCTAssertEqual(project["schemaVersion"] as? Int, withOpenings ? 2 : 1)
            guard withOpenings else { XCTAssertEqual(spreads.count, 0); continue }
            XCTAssertEqual(spreads.map { $0["definition"] as? String }, ["story", "page", "story"])
            XCTAssertEqual(spreads[0]["params"] as? [String: String], ["heading": "A \"trip\""])
            XCTAssertEqual((spreads[1]["pages"] as? [String: [String: Any]])?.mapValues { $0["definition"] as? String }, ["right": "page"])
            XCTAssertEqual(Set(spreads.compactMap { $0["id"] as? String }).count, 3)
        }
        do { _ = try await library.book(from: "gone", title: "", withOpeningSpreads: true); XCTFail("made") } catch { XCTAssertEqual(error.localizedDescription, "This template is no longer in the library.") }
    }

    func testTheDeclarationsForAuthorsAreThoseOfTheElectronApp() throws {
        // `npm ci` writes them there.
        let written = repository.appendingPathComponent("sample/starter/template/.imageflow-sdk"), folder = work.appendingPathComponent("sdk")
        guard FileManager.default.fileExists(atPath: written.path) else { throw XCTSkip("no node_modules") }
        // As mac/bundle.sh puts them into the app.
        let own = folder.appendingPathComponent("imageflow"), others = [("react-runtime", "react"), ("csstype", "csstype")]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: written, to: own)
        for name in ["api.json", "tsconfig.json"] { try FileManager.default.removeItem(at: own.appendingPathComponent(name)) }
        for (name, place) in others { try FileManager.default.moveItem(at: own.appendingPathComponent(name), to: folder.appendingPathComponent(place)) }
        let files = try AuthoringSDK(types: folder, skills: work).files(for: TemplateSnapshot(folder: written.deletingLastPathComponent()).files)
        for name in ["api.json", "tsconfig.json"] { XCTAssertEqual(files[".imageflow-sdk/" + name].map { String(decoding: $0, as: UTF8.self) }, try String(contentsOf: written.appendingPathComponent(name), encoding: .utf8)) }
        XCTAssertNotNil(files[".imageflow-sdk/csstype/index.d.ts"])
    }

    /// The ID is the name of a folder in the library, and no way out of it.
    func testATemplateWhoseIDIsNoNameIsNotTaken() async throws {
        let library = library()
        for id in ["../evil", "a/b", "..", ".hidden", "-x", "ä"] {
            let result = await library.add(try template("source-" + UUID().uuidString, id: id)) { _ in true }
            guard case .failed = result.status else { XCTFail("\(id): \(result.status)"); continue }
        }
        XCTAssertEqual(names(work.appendingPathComponent("Templates")), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.appendingPathComponent("evil").path))
    }
}
