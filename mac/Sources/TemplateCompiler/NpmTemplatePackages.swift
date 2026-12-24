#if os(macOS)
import CryptoKit
import Foundation
import ImageFlowBookCore

/// Rebuilds a template's saved packages with the user's npm (`NpmInstaller`), the app's esbuild and its TypeScript: `rebuildTemplateDependencies` of the Electron
/// app (desktop/dependency-install.ts and desktop/dependencies.ts), file for file. No code of a package runs.
public struct NpmTemplatePackages: TemplatePackages {
    private let cache: URL
    private let compiler: EsbuildTemplateCompiler
    private let types: PackageTypes
    private let installer: NpmInstaller

    /// `cache` is where packages are installed; `typeScript` is the program of `NativeTypeChecker`.
    public init(cache: URL, esbuild: URL, typeScript: URL) { self.init(cache: cache, esbuild: esbuild, typeScript: typeScript, installer: .shared) }
    init(cache: URL, esbuild: URL, typeScript: URL, installer: NpmInstaller) {
        // Far more than a template: maplibre-gl takes half a second.
        (self.cache, compiler, types, self.installer) = (cache, EsbuildTemplateCompiler(executable: esbuild, timeLimit: 120), PackageTypes(executable: typeScript), installer)
    }

    /// With what mac/build.sh puts into the app.
    public static func inApp(cache: URL, _ bundle: Bundle = .main) -> NpmTemplatePackages {
        let helpers = bundle.bundleURL.appendingPathComponent("Contents/Helpers")
        return NpmTemplatePackages(cache: cache, esbuild: helpers.appendingPathComponent("esbuild"), typeScript: helpers.appendingPathComponent("tsc"))
    }

    public func build(for template: URL) async throws -> PackageBuild {
        do {
            let imports = try await imports(of: TemplateSnapshot(folder: template))
            guard !imports.isEmpty else { return PackageBuild() }
            guard FileManager.default.fileExists(atPath: template.appendingPathComponent("package.json").path) else {
                throw TemplatePackagesFailure.invalid("The template imports " + imports.joined(separator: ", ") + " but has no package.json. "
                    + #"Add template/package.json with these packages under "dependencies", then rebuild."#)
            }
            let own = imports.filter { ["react", "react-dom", "imageflow"].contains(Self.packageName($0)) }
            guard own.isEmpty else { throw TemplatePackagesFailure.invalid("ImageFlow provides React and imageflow; import them directly, not " + own.joined(separator: ", ") + ".") }
            try Self.checkLinkedEntries(template)
            let installation = try await installer.install(template, cache: cache)
            return try await bundle(imports, of: installation, for: template)
        } catch let failure as TemplateCompilerFailure {
            guard case .unavailable = failure else { throw TemplatePackagesFailure.failed(failure.localizedDescription) }
            throw TemplatePackagesFailure.unavailable(failure.localizedDescription)
        }
    }

    /// `@scope/name/sub` is of `@scope/name`, `name/sub` of `name`.
    static func packageName(_ specifier: String) -> String { specifier.split(separator: "/", omittingEmptySubsequences: false).prefix(specifier.hasPrefix("@") ? 2 : 1).joined(separator: "/") }

    // MARK: What the template imports

    private final class Found: @unchecked Sendable { var names: Set<String> = [] }

    /// The packages that the template's own source imports, through its relative imports.
    func imports(of template: TemplateSnapshot) async throws -> [String] {
        var template = template
        // The bundle of before says nothing here, also when it is broken.
        template.files["vendor/manifest.json"] = nil
        let build = try EsbuildBuild(template), found = Found()
        let response = try await compiler.build(build.request) { request in
            let path = request["path"].string
            switch request["command"].string {
            case "on-resolve" where request["kind"].string != "entry-point" && TemplateResolver.isBare(path):
                if !["imageflow", "react", "react/jsx-runtime"].contains(path) { found.names.insert(path) }
                return .object(["id": .int(0), "path": .string(path), "external": .bool(true)])
            case "on-load" where path.hasSuffix(".css"): return .object(["id": .int(1), "contents": .bytes(Data()), "loader": .string("css")])
            default: return build.answer(request)
            }
        }
        try EsbuildBuild.check(response)
        return found.names.sorted(by: utf16Precedes)
    }

    /// Fails clearly when a linked `file:` package names a file that does not exist, such as a `dist/` that was never built: no script runs that would build it.
    private static func checkLinkedEntries(_ template: URL) throws {
        func object(_ path: String) -> JObject { (try? JSONParser.parse(Data(contentsOf: URL(fileURLWithPath: path))))?.object ?? JObject() }
        func strings(_ value: JSON?) -> [String] { value?.string.map { [$0] } ?? (value?.object?.allValues ?? value?.array?.items ?? []).flatMap(strings) }
        let info = object(template.path + "/package.json")
        for (name, spec) in ["dependencies", "optionalDependencies"].flatMap({ info.object($0)?.entries ?? [] }) {
            guard let spec = spec.string, spec.hasPrefix("file:") else { continue }
            let folder = FilePath.resolve(String(spec.dropFirst(5)), from: template.path), linked = object(folder + "/package.json")
            for entry in ["main", "module", "types", "typings"].compactMap({ linked.string($0) }) + strings(linked["exports"])
            where !entry.contains("*") && !FileManager.default.fileExists(atPath: FilePath.resolve(entry, from: folder)) {
                throw TemplatePackagesFailure.invalid(name + " (" + FilePath.relative(folder, to: template.path) + ") names " + entry + ", which does not exist. Rebuilds do not run "
                    + "package scripts, so build the package and keep its output, or point its main and types at its TypeScript source.")
            }
        }
    }

    // MARK: The bundle

    private struct Outputs: Decodable {
        struct Input: Decodable {}
        /// Styles have no exports.
        struct Output: Decodable { var exports: [String]? }
        var inputs: [String: Input]
        var outputs: [String: Output]
    }

    static func request(_ imports: [String], base: String, output: String) -> EsbuildValue {
        let flags = ["--log-level=silent", "--log-limit=0", "--platform=browser", "--format=esm", "--target=es2022", "--minify", "--legal-comments=none",
                     #"--define:process.env.NODE_ENV="production""#, "--bundle", "--splitting", "--metafile", "--outdir=" + output, "--chunk-names=chunk-[hash]",
                     "--external:imageflow", "--external:react", "--external:react/jsx-runtime"] + BundleAssembly.assetTypes.map { "--loader:" + $0 + "=dataurl" }
        return .object([
            "command": .string("build"), "key": .int(0), "write": .bool(false), "context": .bool(false),
            "entries": .array(imports.enumerated().map { .array([.string("m\($0)"), .string($1)]) }), "flags": .array(flags.map { .string($0) }),
            "stdinContents": .null, "stdinResolveDir": .null, "absWorkingDir": .string(base), "nodePaths": .array([.string(base + "/node_modules")]),
        ])
    }

    private func bundle(_ imports: [String], of installation: NpmInstaller.Installation, for template: URL) async throws -> PackageBuild {
        // As esbuild and TypeScript name what they find.
        guard let base = TemplateSnapshot.realPath(installation.folder.path) else { throw TemplatePackagesFailure.failed("The installed packages are gone. Rebuild again.") }
        let modules = base + "/node_modules/", output = base + "/.vendor/modules"
        let response = try await compiler.build(Self.request(imports, base: base, output: output))
        do { try EsbuildBuild.check(response, "The template's packages could not be bundled. ") } catch let error as TemplateCompileError { throw TemplatePackagesFailure.failed(error.message) }
        guard let made = try? JSONDecoder().decode(Outputs.self, from: response["metafile"].bytes) else { throw TemplateCompilerFailure.stopped }

        var vendor: [String: Data] = [:]
        for file in response["outputFiles"].array { vendor["modules/" + FilePath.relative(file["path"].string, to: output)] = file["contents"].bytes }
        let exports = Dictionary(made.outputs.map { (baseName($0.key), $0.value.exports ?? []) }) { first, _ in first }
        let entries = JObject(imports.enumerated().map { i, name in
            var entry: [(String, JSON)] = []
            for type in ["js", "css"] where exports["m\(i)." + type] != nil { entry.append((type, .string("modules/m\(i)." + type))) }
            return (name, .record(entry + [("exports", .list((exports["m\(i).js"] ?? []).sorted(by: utf16Precedes).map { .string($0) }))]))
        })

        // Every package that contributed code, with its version and licence.
        let folders = Set(made.inputs.keys.compactMap { PackageTypes.owner(ofFile: FilePath.resolve($0, from: base), in: modules) })
        let (packages, licenses, licenseNames) = (JObject(), JObject(), JObject())
        for folder in folders.sorted(by: utf16Precedes) {
            let info = PackageTypes.description(modules + folder), name = info.string("name") ?? folder, declared = info.string("license") ?? ""
            packages[name] = .string(info.string("version") ?? "")
            let texts = ((try? FileManager.default.contentsOfDirectory(atPath: modules + folder)) ?? []).filter { $0.firstMatch(of: #/^(?i)(licen[cs]e|copying|notice)(\.|$)/#) != nil }
                .sorted(by: utf16Precedes).compactMap { FileManager.default.contents(atPath: modules + folder + "/" + $0) }.map { String(decoding: $0, as: UTF8.self) }
            if !texts.isEmpty { vendor["LICENSES/" + name.replacingOccurrences(of: "/", with: "__") + ".txt"] = Data(texts.joined(separator: "\n\n").utf8) }
            licenses[name] = .string(texts.isEmpty ? declared : "LICENSES/" + name.replacingOccurrences(of: "/", with: "__") + ".txt")
            licenseNames[name] = .string(declared)
        }

        let declared = try await inBackground { [types] in try types.collect(imports.filter { !$0.hasSuffix(".css") }, base: base) }
        vendor.merge(declared.files) { $1 }
        // The template may have changed while npm was at work.
        let lockfile = installation.lockfile ?? (try? Data(contentsOf: template.appendingPathComponent("package-lock.json")))
        let manifest = JObject([
            ("version", .number(1)), ("lockfile", .string(lockfile.map { hexadecimal(SHA256.hash(data: $0)) } ?? "")), ("packages", .object(packages)), ("modules", .object(entries)),
            ("untyped", .list(declared.untyped.map { .string($0) })), ("licenses", .object(licenses)), ("licenseNames", .object(licenseNames)),
            ("types", .record(declared.types.map { ($0, .string($1)) })),
        ])
        vendor["manifest.json"] = Data(JSONText.file(manifest))
        // Packages keep declarations in folders such as dist/ that ignore rules commonly drop; the saved bundle must be kept whole.
        vendor[".gitignore"] = Data("# The saved dependency bundle of this template (ImageFlow ADR 0006). Keep every file.\n!*\n".utf8)
        return PackageBuild(vendor: vendor, lockfile: installation.lockfile,
                            editorConfiguration: EditorConfiguration.updated(template, declared.editorPaths, hasGlobals: vendor["types/globals.d.ts"] != nil),
                            packages: Dictionary(packages.entries.map { ($0.key, $0.value.string ?? "") }) { $1 }, imports: imports, untyped: declared.untyped, isReused: installation.isReused)
    }
}
#endif
