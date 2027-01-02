import Foundation
import XCTest
@testable import ImageFlowTemplateBundles
@testable import ImageFlowTemplateCompiler

/// Rebuilding a template's packages from where they are installed. npm never runs here: the tests put down what it would have.
final class PackagesTests: XCTestCase {
    private var work = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("packages " + UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        work = URL(fileURLWithPath: try XCTUnwrap(TemplateSnapshot.realPath(work.path)))
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: work) }

    private func write(_ files: [String: String], in folder: URL) throws {
        for (path, text) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }
    private func text(_ path: String) -> String { (try? String(contentsOf: work.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    private var template: URL { work.appendingPathComponent("template") }
    private var cache: URL { work.appendingPathComponent("cache") }
    private func packages() throws -> InstalledTemplatePackages {
        InstalledTemplatePackages(cache: cache, esbuild: try esbuild(), typeScript: repository.appendingPathComponent("node_modules/@typescript/typescript-darwin-arm64/lib/tsc"))
    }
    private func failure(_ body: () async throws -> Any) async -> TemplatePackagesFailure? {
        do { XCTFail("\(try await body())"); return nil } catch { return error as? TemplatePackagesFailure ?? { XCTFail("\(error)"); return nil }() }
    }
    /// What the app asks for before the packages are there.
    private func asked(_ body: () async throws -> Any) async throws -> PackageInstallation {
        let failure = await failure(body)
        guard case .notInstalled(let installation)? = failure else { return try XCTUnwrap(nil, "instead: \(String(describing: failure))") }
        return installation
    }
    /// As npm leaves a folder: the packages, its list of them, and the lockfile.
    private func install(_ files: [String: String], in folder: URL, lockfile: String? = #"{"lockfileVersion":3,"by":"npm"}"#) throws {
        try write(Dictionary(uniqueKeysWithValues: files.map { ("node_modules/" + $0.key, $0.value) }), in: folder)
        try write(["node_modules/.package-lock.json": "{}"].merging(lockfile.map { ["package-lock.json": $0] } ?? [:]) { $1 }, in: folder)
    }
    private let one = ["one/package.json": #"{"name":"one","version":"1.2.0","license":"MIT","main":"index.js"}"#, "one/index.js": "export const one = 'number one'", "one/LICENSE": "Free."]

    // MARK: Where they are installed

    func testTheAppSaysWhatToRunAndBundlesWhatIsThereAfterwards() async throws {
        let packages = try packages(), files = FileManager.default
        try write(["template/index.tsx": "import { one } from 'one'; one", "template/package.json": #"{"dependencies":{"one":"^1.0.0"}}"#], in: work)
        let wanted = try await asked { try await packages.build(for: template, installedIn: nil) }
        XCTAssertTrue(wanted.folder.path.hasPrefix(cache.path + "/"), "not in the book")
        XCTAssertEqual(wanted.command, "cd '\(wanted.folder.path)' && npm install --ignore-scripts --no-audit --no-fund")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: wanted.folder.path), ["package.json"])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: template.path).sorted(), ["index.tsx", "package.json"])
        // npm is still at work: its own list of the packages comes last.
        try write(["node_modules/one/index.js": "half"], in: wanted.folder)
        let early = try await asked { try await packages.build(for: template, installedIn: nil) }
        XCTAssertEqual(early, wanted)
        XCTAssertEqual(text("cache/" + wanted.folder.path.dropFirst(cache.path.count + 1) + "/node_modules/one/index.js"), "half", "what npm is writing stays")

        try install(one, in: wanted.folder)
        let build = try await packages.build(for: template, installedIn: nil)
        XCTAssertEqual([build.packages, ["": build.imports.joined()]], [["one": "1.2.0"], ["": "one"]])
        XCTAssertEqual(build.vendor["LICENSES/one.txt"], Data("Free.".utf8))
        XCTAssertTrue(build.vendor["modules/m0.js"].map { String(decoding: $0, as: UTF8.self).contains("number one") } ?? false)
        // With the lockfile npm wrote in the template they are found again, and nothing is asked.
        try XCTUnwrap(build.lockfile).write(to: template.appendingPathComponent("package-lock.json"))
        let again = try await packages.build(for: template, installedIn: nil)
        XCTAssertEqual(again.vendor, build.vendor)
        XCTAssertNil(again.lockfile)
        // With another lockfile, as from a colleague, or other packages, they are not the ones.
        try write(["template/package-lock.json": "{}"], in: work)
        let locked = try await asked { try await packages.build(for: template, installedIn: nil) }
        XCTAssertNotEqual(locked.folder, wanted.folder)
        XCTAssertEqual(try Data(contentsOf: locked.folder.appendingPathComponent("package-lock.json")), Data("{}".utf8))
    }

    func testChangingBranchesWithoutInstallingAgainDoesNotSaveOldCodeUnderTheNewLockfile() async throws {
        let packages = try packages(), checkout = work.appendingPathComponent("checkout")
        let package = #"{"dependencies":{"one":"^1.0.0"}}"#
        let lock = #"{"lockfileVersion":3,"packages":{"":{"dependencies":{"one":"^1.0.0"}},"node_modules/one":{"version":"1.3.0"}}}"#
        try write(["index.tsx": "import 'one';", "package.json": package, "package-lock.json": lock], in: template)
        try write(["package.json": package], in: checkout)
        let cached = try await asked { try await packages.build(for: template, installedIn: nil) }
        for chosen in [checkout, nil] {
            let folder = chosen ?? cached.folder
            try install(one, in: folder, lockfile: lock)
            let again = try await asked { try await packages.build(for: template, installedIn: chosen) }
            XCTAssertEqual(again.folder, folder)
            try write(["node_modules/one/package.json": #"{"name":"one","version":"1.3.0","main":"index.js"}"#], in: folder)
            let build = try await packages.build(for: template, installedIn: chosen)
            XCTAssertEqual(build.packages, ["one": "1.3.0"])
            XCTAssertNil(build.lockfile)
        }
    }

    func testPackagesThatSomebodyAddedInTheFolderAreNotBundled() async throws {
        let packages = try packages()
        try write(["template/index.tsx": "import 'one';", "template/package.json": #"{"dependencies":{"one":"1.2.0"}}"#], in: work)
        let wanted = try await asked { try await packages.build(for: template, installedIn: nil) }
        try install(one, in: wanted.folder)
        try write(["package.json": #"{"dependencies":{"one":"1.2.0","two":"2.0.0"}}"#], in: wanted.folder)
        let again = try await asked { try await packages.build(for: template, installedIn: nil) }
        XCTAssertEqual(again, wanted)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: wanted.folder.path), ["package.json"], "it is made anew")
    }

    func testOnlyTheLastFourInstallationsStay() async throws {
        let packages = try packages()
        try write(["template/index.tsx": "import 'one';"], in: work)
        for version in 1...6 {
            try write(["template/package.json": #"{"dependencies":{"one":"\#(version).0.0"}}"#], in: work)
            let wanted = try await asked { try await packages.build(for: template, installedIn: nil) }
            try install(one, in: wanted.folder)
            _ = try await packages.build(for: template, installedIn: nil)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.path).count, PackageCheckout.keep)
    }

    func testAFolderOfTheUsersOwnIsTakenIfItHasThePackagesOfTheTemplate() async throws {
        let packages = try packages(), checkout = work.appendingPathComponent("It's mine")
        try write(["template/index.tsx": "import 'one'; import 'linked';", "template/package.json": #"{"dependencies":{"one":"1.2.0","linked":"file:./packages/linked"}}"#,
                   "template/packages/linked/package.json": #"{"name":"linked","main":"index.ts"}"#, "template/packages/linked/index.ts": "export {}"], in: work)
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        guard case .invalid(let none)? = await failure({ try await packages.build(for: template, installedIn: checkout) }) else { return XCTFail("built") }
        XCTAssertTrue(none.contains("has no package.json"), none)
        try write(["package.json": #"{"dependencies":{"one":"2.0.0"}}"#], in: checkout)
        guard case .invalid(let others)? = await failure({ try await packages.build(for: template, installedIn: checkout) }) else { return XCTFail("built") }
        XCTAssertTrue(others.contains("other packages"), others)
        // A link is the same from either folder when it is written the same.
        try write(["package.json": #"{"name":"mine","dependencies":{"linked":"file:./packages/linked","one":"1.2.0"}}"#], in: checkout)
        let wanted = try await asked { try await packages.build(for: template, installedIn: checkout) }
        XCTAssertEqual(wanted, PackageInstallation(folder: checkout, command: #"cd '\#(work.path)/It'\''s mine' && "# + PackageCheckout.command))
        try install(one.merging(["linked/package.json": #"{"name":"linked","main":"index.ts"}"#, "linked/index.ts": "export const linked = 'a link'"]) { $1 }, in: checkout)
        let before = try FileManager.default.subpathsOfDirectory(atPath: checkout.path).sorted()
        let build = try await packages.build(for: template, installedIn: checkout)
        XCTAssertEqual(build.imports, ["linked", "one"])
        XCTAssertNil(build.lockfile, "one with links names places of that folder")
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: checkout.path).sorted(), before, "the folder is as it was")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    // MARK: No code of a package

    /// Installing runs no script, as the command says, and bundling runs none either. Nor does anything of it need Node.
    func testNoScriptOfAPackageRuns() async throws {
        let packages = try packages(), ran = work.appendingPathComponent("ran").path
        let scripts = ["preinstall", "install", "postinstall", "prepare", "prepack"].map { #""\#($0)":"touch '\#(ran)'""# }.joined(separator: ",")
        try write(["template/index.tsx": "import 'one';", "template/package.json": #"{"scripts":{\#(scripts)},"dependencies":{"one":"1.2.0"}}"#], in: work)
        let wanted = try await asked { try await packages.build(for: template, installedIn: nil) }
        XCTAssertTrue(wanted.command.contains(" --ignore-scripts"))
        try install(one.merging(["one/package.json": #"{"name":"one","version":"1.2.0","main":"index.js","scripts":{\#(scripts)}}"#,
                                 "one/index.js": "require('fs').writeFileSync('\(ran)', ''); module.exports = 1"]) { $1 }, in: wanted.folder)
        // What is bundled for the browser names a module of Node, which stops it: it is read, and not run.
        guard case .failed(let words)? = await failure({ try await packages.build(for: template, installedIn: nil) }) else { return XCTFail("built") }
        XCTAssertTrue(words.contains(#"Could not resolve "fs""#), words)
        try write(["node_modules/one/index.js": "module.exports = 1"], in: wanted.folder)
        _ = try await packages.build(for: template, installedIn: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran))
    }

    // MARK: The bundle

    func testATemplateThatCannotBeRebuiltSaysWhyBeforeAnythingIsAskedFor() async throws {
        let packages = try packages()
        try write(["template/index.tsx": "import 'one';"], in: work)
        let without = await failure { try await packages.build(for: template, installedIn: nil) }
        XCTAssertEqual(without, .invalid(#"The template imports one but has no package.json. Add template/package.json with these packages under "dependencies", then rebuild."#))
        try write(["template/package.json": "{"], in: work)
        guard case .invalid(let broken)? = await failure({ try await packages.build(for: template, installedIn: nil) }) else { return XCTFail("built") }
        XCTAssertTrue(broken.hasPrefix("template/package.json could not be read: "), broken)
        try write(["template/index.tsx": "import 'react-dom/client';", "template/package.json": "{}"], in: work)
        let own = await failure { try await packages.build(for: template, installedIn: nil) }
        XCTAssertEqual(own, .invalid("ImageFlow provides React and imageflow; import them directly, not react-dom/client."))
        try write(["template/index.tsx": "import 'linked';", "template/package.json": #"{"dependencies":{"linked":"file:./packages/linked"}}"#, "template/packages/linked/package.json": #"{"main":"dist/index.js"}"#], in: work)
        guard case .invalid(let linked)? = await failure({ try await packages.build(for: template, installedIn: nil) }) else { return XCTFail("built") }
        XCTAssertTrue(linked.hasPrefix("linked (packages/linked) names dist/index.js, which does not exist."), linked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        // An import that package.json does not list.
        try write(["template/index.tsx": "import 'one';", "template/package.json": #"{"dependencies":{"two":"1.0.0"}}"#], in: work)
        let wanted = try await asked { try await packages.build(for: template, installedIn: nil) }
        try install([:], in: wanted.folder)
        guard case .failed(let missing)? = await failure({ try await packages.build(for: template, installedIn: nil) }) else { return XCTFail("built") }
        XCTAssertTrue(missing.contains(#"Could not resolve "one""#), missing)
    }
}
