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

    private let source = """
        import one, { double } from 'one';
        import 'one/style.css';
        import type { Shape } from 'only-types';
        import { part } from './part';
        import { deep } from '@scope/two/deep';
        import { linked } from 'linked';
        import { defineTemplate } from 'imageflow';
        import './styles.css';
        export default defineTemplate({ one, double, part, deep, linked } as never as Shape);
        """
    private func fixture() throws {
        try write([
            "registry/one/package.json": #"{"name":"one","version":"1.2.3","license":"MIT","exports":{".":{"types":"./index.d.ts","default":"./index.js"},"./more":{"types":"./more.d.ts","default":"./more.js"},"./style.css":"./style.css"},"dependencies":{"@types/earth":"1","inner":"1"}}"#,
            "registry/one/index.js": "import { shared } from 'inner'; import React from 'react'; export const double = (n) => shared(n) * 2; export default React.version;",
            "registry/one/index.d.ts": "import type { Inner } from 'inner';\nexport { helper } from './lib/helper.js';\nexport declare const double: (n: Inner) => number;\ndeclare const one: string;\nexport default one;\n",
            "registry/one/lib/helper.d.ts": "export declare const helper: Earth.Place;\n",
            "registry/one/more.d.ts": "export declare const more: 1;\n", "registry/one/more.js": "export const more = 1;",
            "registry/one/style.css": ".one { color: #010203; background: url(icon.svg) }", "registry/one/icon.svg": "<svg xmlns='http://www.w3.org/2000/svg'/>",
            "registry/one/LICENSE": "One licence", "registry/one/NOTICE.md": "And a notice",
            // Its own copy of a package that is there in another version.
            "registry/one/node_modules/inner/package.json": #"{"name":"inner","version":"2.0.0","main":"index.js","types":"index.d.ts","license":"ISC"}"#,
            "registry/one/node_modules/inner/index.js": "exports.shared = (n) => n + 0.5;", "registry/one/node_modules/inner/index.d.ts": "export type Inner = number;\n",
            "registry/inner/package.json": #"{"name":"inner","version":"1.0.0","main":"index.js"}"#, "registry/inner/index.js": "exports.other = 1;",
            "registry/@types/earth/package.json": #"{"name":"@types/earth","version":"1.0.0","types":"index.d.ts"}"#, "registry/@types/earth/index.d.ts": "declare namespace Earth { interface Place { x: number } }\n",
            "registry/@scope/two/package.json": #"{"name":"@scope/two","version":"0.3.0","license":"Apache-2.0"}"#,
            "registry/@scope/two/deep.js": "export const deep = { ...{ a: 1 } };",
            "registry/@types/scope__two/package.json": #"{"name":"@types/scope__two","version":"0.3.0"}"#, "registry/@types/scope__two/deep.d.ts": "export declare const deep: unknown;\n",
            "registry/untyped/package.json": #"{"name":"untyped","version":"3.0.0","main":"index.js"}"#, "registry/untyped/index.js": "module.exports = { part: 7 };",
            "template/index.tsx": source, "template/part.ts": "import untyped from 'untyped'; export const part = untyped.part;", "template/styles.css": "@import 'nothing.css'; a { b: url(c.png) }",
            "template/packages/linked/package.json": #"{"name":"linked","version":"1.0.0","main":"src/index.ts","types":"src/index.ts"}"#,
            "template/packages/linked/src/index.ts": "import { double } from 'one'; export const linked: number = double(3);",
            "template/package.json": #"{"dependencies":{"one":"1.2.3","@scope/two":"0.3.0","untyped":"3.0.0","linked":"file:packages/linked"}}"#,
            // `mine` is the user's, and the order of the fields stays.
            "template/tsconfig.json": #"{"extends":"./.imageflow-sdk/tsconfig.json","include":["**/*"],"compilerOptions":{"paths":{"old":["./vendor/types/packages/old.d.ts"],"mine":["./mine.d.ts"]},"strict":true}}"#,
            "template/.imageflow-sdk/tsconfig.json": #"{"compilerOptions":{"paths":{"imageflow":["./imageflow.d.ts"],"*":["./*","../vendor/types/packages/*"]}},"files":["./assets.d.ts"]}"#,
            "template/vendor/manifest.json": "not JSON", "template/vendor/old.js": "",
        ], in: work)
        try FileManager.default.createSymbolicLink(atPath: work.path + "/registry/linked", withDestinationPath: work.path + "/template/packages/linked")
        try npm()
    }

    /// Every file of a folder.
    private func tree(_ folder: URL) throws -> [String: String] {
        var found: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            if let contents = FileManager.default.contents(atPath: folder.path + "/" + path) { found[path] = String(decoding: contents, as: UTF8.self) }
        }
        return found
    }

    /// Rebuilds a template here and a copy of it with the Electron app's code, and answers both folders.
    private func compare(_ template: URL, _ line: UInt = #line) async throws -> PackageBuild {
        let places = ["/opt/homebrew/bin", "/usr/local/bin"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        guard let node = places.map({ $0 + "/node" }).first(where: FileManager.default.isExecutableFile) else { throw XCTSkip("No node: bundles were not compared.") }
        let copy = work.appendingPathComponent("electron/template")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: template, to: copy)
        let build = try await packages().build(for: template)
        try build.stage(in: template).install(in: template)
        let process = Process(), output = Pipe()
        (process.executableURL, process.standardOutput) = (URL(fileURLWithPath: node), output)
        process.arguments = [repository.appendingPathComponent("mac/Tests/TemplateCompilerTests/service-packages.mjs").path, work.path + "/bin/npm", work.path + "/cache of electron", copy.path]
        try process.run()
        let answer = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertFalse(answer.isEmpty || answer.contains("\"error\""), answer, line: line)
        let (here, there) = (try tree(template), try tree(copy))
        XCTAssertEqual(Set(here.keys), Set(there.keys), line: line)
        for (path, text) in there.sorted(by: { $0.key < $1.key }) where here[path] != text { XCTFail("\(path)\n--- here\n\((here[path] ?? "-").prefix(3000))\n--- Electron\n\(text.prefix(3000))", line: line) }
        return build
    }

    func testABundleIsTheOneOfTheElectronApp() async throws {
        try fixture()
        let template = work.appendingPathComponent("template"), build = try await compare(template)
        XCTAssertEqual(build.imports, ["@scope/two/deep", "linked", "one", "one/style.css", "untyped"])
        XCTAssertEqual(build.untyped, ["untyped"])
        XCTAssertEqual(build.packages, ["one": "1.2.3", "inner": "2.0.0", "@scope/two": "0.3.0", "untyped": "3.0.0"])
        XCTAssertNil(build.lockfile, "a lockfile with linked folders does not come back")
        let files = try tree(template)
        XCTAssertNil(files["vendor/old.js"])
        XCTAssertNotNil(files["vendor/types/packages/one/node_modules/inner/index.d.ts"])
        XCTAssertEqual(files["vendor/types/globals.d.ts"], "/// <reference path=\"./packages/@types/earth/index.d.ts\" />\n")
        XCTAssertFalse(files.keys.contains { $0.contains(".tmp") })

        // The template compiles with it.
        let compiler = EsbuildTemplateCompiler(executable: try esbuild())
        try write(["template/styles.css": ""], in: work)
        let bundle = try await compiler.compile(TemplateSnapshot(folder: template))
        XCTAssertTrue(String(decoding: try XCTUnwrap(bundle.files["template.js"]), as: UTF8.self).contains(".5"))
        XCTAssertTrue(bundle.warnings.first?.contains("untyped") == true)

        // Other code under the same names is another template.
        let before = try TemplateSnapshot(folder: template).templateHash
        try write(["template/packages/linked/src/index.ts": "export const linked: number = 4;"], in: work)
        let next = try await packages().build(for: template)
        XCTAssertTrue(next.isReused, "npm did not run again")
        try next.stage(in: template).install(in: template)
        XCTAssertNotEqual(try TemplateSnapshot(folder: template).templateHash, before)
        XCTAssertEqual(asked.count, 2, "once here, once by the Electron app's code")
    }

    /// A package of this repository's node_modules, with hundreds of declaration files.
    func testABundleOfARealPackageIsTheOneOfTheElectronApp() async throws {
        let zod = repository.appendingPathComponent("node_modules/zod")
        guard FileManager.default.fileExists(atPath: zod.path) else { throw XCTSkip("No node_modules (run npm ci).") }
        try npm()
        try FileManager.default.copyItem(at: zod, to: work.appendingPathComponent("registry/zod"))
        try write(["template/index.tsx": "import { z } from 'zod'; import * as mini from 'zod/v4-mini'; export default [z.string(), mini];", "template/tsconfig.json": "{}",
                   "template/package.json": #"{"name":"t","dependencies":{"zod":"*"}}"#], in: work)
        let build = try await compare(work.appendingPathComponent("template"))
        XCTAssertNotNil(build.lockfile)
        XCTAssertEqual(text("template/package-lock.json"), #"{"lockfileVersion":3,"by":"npm"}"# + "\n")
    }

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
