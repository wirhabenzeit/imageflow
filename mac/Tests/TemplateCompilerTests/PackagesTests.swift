import Foundation
import XCTest
@testable import ImageFlowTemplateCompiler

/// Rebuilding a template's packages. The npm is always a script that copies a folder: nothing here reaches a registry.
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
    private func program(_ path: String, _ script: String) throws -> URL {
        try write([path: "#!/bin/sh\n" + script], in: work)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: work.appendingPathComponent(path).path)
        return work.appendingPathComponent(path)
    }
    /// In `bin/`. It installs what is in `registry/`.
    @discardableResult
    private func npm(_ script: String = "") throws -> URL {
        try FileManager.default.createDirectory(at: work.appendingPathComponent("registry"), withIntermediateDirectories: true)
        return try program("bin/npm", """
            cd "$PWD" && echo "$@" >> '\(work.path)/asked' && env > '\(work.path)/environment' && pwd > '\(work.path)/place'
            \(script)
            cp -RP '\(work.path)/registry' node_modules && echo '{"lockfileVersion":3,"by":"npm"}' > package-lock.json
            """)
    }
    private var asked: [String] { text("asked").split(separator: "\n").map(String.init) }
    private func search(_ environment: [String: String]? = nil) -> Npm.Search {
        Npm.Search(environment: environment ?? ["PATH": work.path + "/bin:/usr/bin:/bin", "KEPT": "yes"], common: [], shellTimeLimit: 1)
    }
    private func packages(_ installer: NpmInstaller? = nil) throws -> NpmTemplatePackages {
        NpmTemplatePackages(cache: work.appendingPathComponent("cache"), esbuild: try esbuild(), typeScript: repository.appendingPathComponent("node_modules/@typescript/typescript-darwin-arm64/lib/tsc"),
                            installer: installer ?? NpmInstaller(search: search()))
    }
    private var cache: URL { work.appendingPathComponent("cache") }
    private func failure(_ body: () async throws -> Any) async -> TemplatePackagesFailure? {
        do { XCTFail("\(try await body())"); return nil } catch { return error as? TemplatePackagesFailure ?? { XCTFail("\(error)"); return nil }() }
    }

    // MARK: npm

    func testNpmIsFoundOnThePathThenByTheShellThenWhereItUsuallyIs() throws {
        let npm = try npm(), bin = work.path + "/bin"
        XCTAssertEqual(search().find()?.command, npm)
        // An app opened from the Finder: only the user's shell has it, and its startup files print something.
        let shell = try program("shell", "echo Welcome\nPATH=\"\(bin):/bin\"\nexec /bin/sh -c \"$2\"")
        XCTAssertEqual(search(["PATH": "/nowhere", "SHELL": shell.path]).find(), Npm(command: npm, path: bin + ":/bin"))
        // A shell that hangs.
        let hanging = try program("hanging", "exec /bin/sleep 60"), started = Date()
        var usual = search(["PATH": "/nowhere", "SHELL": hanging.path])
        usual.common = ["/nowhere", bin]
        XCTAssertEqual(usual.find()?.command, npm)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
        usual.common = []
        XCTAssertNil(usual.find())
    }

    func testAnInstallationRunsNoScriptsAndIsReused() async throws {
        try npm()
        try write(["registry/one/index.js": "", "template/package.json": #"{"dependencies":{"one":"1.0.0"}}"#], in: work)
        let installer = NpmInstaller(search: search()), template = work.appendingPathComponent("template")
        // Two that ask at once share one.
        async let first = installer.install(template, cache: cache), second = installer.install(template, cache: cache)
        let both = try await [first, second]
        XCTAssertEqual(both[0], both[1])
        XCTAssertEqual(asked, ["install --ignore-scripts --no-audit --no-fund --loglevel=error"])
        let environment = text("environment")
        for line in ["KEPT=yes", "PATH=\(work.path)/bin:/usr/bin:/bin", "npm_config_audit=false", "npm_config_fund=false", "npm_config_update_notifier=false"] { XCTAssertTrue(environment.contains(line + "\n"), line) }
        XCTAssertTrue(text("place").hasPrefix(cache.path + "/"), "not in the book")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: template.path), ["package.json"])

        // With the lockfile npm wrote in the template it is the same installation.
        let lockfile = try XCTUnwrap(both[0].lockfile)
        try lockfile.write(to: template.appendingPathComponent("package-lock.json"))
        let again = try await installer.install(template, cache: cache)
        XCTAssertEqual(again, .init(folder: both[0].folder, isReused: true))
        // Other packages are another one, and only the last four stay.
        for version in 2...6 {
            try write(["template/package.json": #"{"dependencies":{"one":"\#(version).0.0"}}"#], in: work)
            let next = try await installer.install(template, cache: cache)
            XCTAssertFalse(next.isReused)
        }
        XCTAssertEqual(asked.count, 6)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.path).count, 4)
    }

    func testWhatGoesWrongIsSaidAndLeavesNothing() async throws {
        let template = work.appendingPathComponent("template")
        try write(["template/package.json": "{"], in: work)
        guard case .invalid(let invalid)? = await failure({ try await NpmInstaller(search: search()).install(template, cache: cache) }) else { return XCTFail("installed") }
        XCTAssertTrue(invalid.hasPrefix("template/package.json could not be read: "), invalid)
        try write(["template/package.json": "{}"], in: work)
        let none = await failure { try await NpmInstaller(search: search(["PATH": "/nowhere", "SHELL": "/nowhere/sh"])).install(template, cache: cache) }
        XCTAssertEqual(none, .unavailable("ImageFlow uses npm to install template packages, and none was found on this Mac. Install Node.js (which includes npm), for example from nodejs.org or with Homebrew, then try again."))
        try npm("echo starting >&2; echo 'npm error code E404' >&2; echo 'npm error 404 Not Found' >&2; exit 1")
        let installer = NpmInstaller(search: search())
        let failed = await failure { try await installer.install(template, cache: cache) }
        XCTAssertEqual(failed, .failed("npm install failed (exit 1):\nnpm error code E404\nnpm error 404 Not Found"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.path), [])
        // The next attempt starts afresh, and one that hangs is ended.
        try npm("echo waiting >&2; exec /bin/sleep 60")
        let slow = await failure { try await NpmInstaller(search: search(), timeLimit: 0.5).install(template, cache: cache) }
        XCTAssertEqual(slow, .failed("npm install failed (SIGTERM):\nwaiting"))
        try npm()
        let after = try await installer.install(template, cache: cache)
        XCTAssertFalse(after.isReused)
    }

    // MARK: The bundle

    func testATemplateThatCannotBeRebuiltSaysWhyBeforeAnythingIsInstalled() async throws {
        try npm()
        let template = work.appendingPathComponent("template"), packages = try packages()
        try write(["template/index.tsx": "import 'one';"], in: work)
        let without = await failure { try await packages.build(for: template) }
        XCTAssertEqual(without, .invalid(#"The template imports one but has no package.json. Add template/package.json with these packages under "dependencies", then rebuild."#))
        try write(["template/index.tsx": "import 'react-dom/client';", "template/package.json": "{}"], in: work)
        let own = await failure { try await packages.build(for: template) }
        XCTAssertEqual(own, .invalid("ImageFlow provides React and imageflow; import them directly, not react-dom/client."))
        try write(["template/index.tsx": "import 'linked';", "template/package.json": #"{"dependencies":{"linked":"file:./packages/linked"}}"#, "template/packages/linked/package.json": #"{"main":"dist/index.js"}"#], in: work)
        guard case .invalid(let linked)? = await failure({ try await packages.build(for: template) }) else { return XCTFail("built") }
        XCTAssertTrue(linked.hasPrefix("linked (packages/linked) names dist/index.js, which does not exist."), linked)
        XCTAssertEqual(asked, [])
        // An import that npm did not bring.
        try write(["template/index.tsx": "import 'one';", "template/package.json": "{}"], in: work)
        guard case .failed(let missing)? = await failure({ try await packages.build(for: template) }) else { return XCTFail("built") }
        XCTAssertTrue(missing.contains(#"Could not resolve "one""#), missing)
    }

    func testATemplateWithoutPackagesLosesItsBundle() async throws {
        try npm()
        let template = work.appendingPathComponent("template")
        try write(["template/index.tsx": "import React from 'react'; import type { A } from 'one'; export default React as A;", "template/package.json": "{}", "template/vendor/manifest.json": "{}"], in: work)
        let build = try await packages().build(for: template)
        XCTAssertEqual(build, PackageBuild())
        try build.stage(in: template).install(in: template)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: template.path).sorted(), ["index.tsx", "package.json"])
        XCTAssertEqual(asked, [])
    }
}
