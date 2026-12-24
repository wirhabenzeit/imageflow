#if os(macOS)
import Foundation
import ImageFlowBookCore

/// The type declarations of installed packages, as `vendor/types/` keeps them (`vendorTypes` in desktop/dependencies.ts). TypeScript itself says which file an import
/// means and which files that one reaches: its command line program, which here reads the installed packages and nothing else, and writes nothing.
struct PackageTypes: Sendable {
    let executable: URL
    var timeLimit = 60.0

    struct Declarations {
        /// By path in `vendor/`.
        var files: [String: Data] = [:]
        /// The declaration entry of each typed import, relative to `vendor/`; for `editorPaths` also of what the packages export besides.
        var types: [(String, String)] = []
        var editorPaths: [String: String] = [:]
        var untyped: [String] = []
    }

    static func description(_ package: String) -> JObject { (FileManager.default.contents(atPath: package + "/package.json").flatMap { try? JSONParser.parse($0) })?.object ?? JObject() }

    /// The package a file is of, by its path in `modules`, which ends in a slash. A nested `node_modules` belongs to the innermost package. Nil for a file elsewhere.
    static func owner(ofFile path: String, in modules: String) -> String? {
        guard path.hasPrefix(modules) else { return nil }
        let parts = path.dropFirst(modules.count).components(separatedBy: "/"), start = (parts.lastIndex(of: "node_modules") ?? -1) + 1
        guard start < parts.count else { return nil }
        return parts.prefix(start + (parts[start].hasPrefix("@") ? 2 : 1)).joined(separator: "/")
    }

    /// `base` is the folder with `node_modules`, by its real path. Blocks.
    func collect(_ imports: [String], base: String) throws -> Declarations {
        var found = Declarations()
        guard !imports.isEmpty else { return found }
        let modules = base + "/node_modules/", saved = { (path: String) in "types/packages/" + path.dropFirst(modules.count) }
        let besides = { (name: String) -> String in
            let package = NpmTemplatePackages.packageName(name)
            return "@types/" + (package.hasPrefix("@") ? package.dropFirst().replacingOccurrences(of: "/", with: "__") : package) + name.dropFirst(package.count)
        }
        let known = try resolve(imports + imports.map(besides), base)
        var roots: [String] = []
        for name in imports {
            guard let entry = known[name] ?? known[besides(name)] else { found.untyped.append(name); continue }
            roots.append(entry)
            found.types.append((name, saved(entry)))
        }
        var packages: Set<String> = [], ambient: Set<String> = [], globals: [String: String] = [:]
        // Packages of @types that the others depend on, such as @types/geojson, declare globals: nothing imports them.
        for _ in 0..<8 where !roots.isEmpty {
            for path in try files(roots + globals.values, base) {
                guard let owner = Self.owner(ofFile: path, in: modules) else { continue }
                found.files[saved(path)] = FileManager.default.contents(atPath: path)
                packages.insert(owner)
            }
            let new = Set(packages.flatMap { package in
                let info = Self.description(modules + package)
                return ["dependencies", "peerDependencies"].flatMap { info.object($0)?.keys ?? [] }.filter { $0.hasPrefix("@types/") && FileManager.default.fileExists(atPath: modules + $0) }
            }).subtracting(ambient)
            if new.isEmpty { break }
            ambient.formUnion(new)
            globals.merge(try resolve(new.sorted(), base)) { $1 }
        }
        // `types` and `exports` are to lead to the same files from the copy.
        for package in packages { found.files["types/packages/" + package + "/package.json"] = FileManager.default.contents(atPath: modules + package + "/package.json") }
        if !ambient.isEmpty {
            let lines = ambient.sorted(by: utf16Precedes).compactMap { globals[$0] }.map { "/// <reference path=\"./packages/" + $0.dropFirst(modules.count) + "\" />" }
            found.files["types/globals.d.ts"] = Data((lines.joined(separator: "\n") + "\n").utf8)
        }
        if !found.untyped.isEmpty { found.files["types/untyped.d.ts"] = Data((found.untyped.map { "declare module " + javaScriptString($0) + ";" }.joined(separator: "\n") + "\n").utf8) }

        // Code editors do not read `exports` behind the `paths` of a tsconfig.json: each thing a package exports has a line there.
        found.editorPaths = Dictionary(found.types) { $1 }
        let more = packages.filter { !$0.components(separatedBy: "/").contains("node_modules") }.flatMap { package -> [String] in
            let info = Self.description(modules + package), name = info.string("name") ?? package, exports = info.object("exports")?.keys ?? []
            guard exports.contains(where: { $0.hasPrefix(".") }) else { return [name] }
            return exports.filter { $0.hasPrefix(".") && !$0.contains("*") && !$0.hasSuffix(".json") && !$0.hasSuffix(".css") }.map { name + $0.dropFirst() }
        }.filter { found.editorPaths[$0] == nil }
        for (name, entry) in try resolve(Set(more).sorted(), base) where found.files[saved(entry)] != nil { found.editorPaths[name] = saved(entry) }
        return found
    }

    // MARK: TypeScript

    /// The declarations, or TypeScript source, that each import means for a file beside `node_modules`.
    private func resolve(_ names: [String], _ base: String) throws -> [String: String] {
        guard !names.isEmpty else { return [:] }
        let source = base + "/.imageflow-imports-" + UUID().uuidString + ".ts"
        try write(names.map { "import " + javaScriptString($0) + ";\n" }.joined(), to: source)
        defer { unlink(source) }
        var entries: [String: String] = [:], asked: String?
        let (frame, from) = ("======== ", "' from '" + source + "'. ========")
        for line in try run([source], ["--traceResolution"], base) where line.hasPrefix(frame) {
            if line.hasPrefix(frame + "Resolving module '") {
                asked = line.hasSuffix(from) ? String(line.dropFirst((frame + "Resolving module '").count).dropLast(from.count)) : nil
            } else if let name = asked {
                asked = nil
                let start = frame + "Module name '" + name + "' was successfully resolved to '"
                guard line.hasPrefix(start) else { continue }
                let rest = line.dropFirst(start.count)
                guard let end = rest.range(of: "' with Package ID '", options: .backwards) ?? rest.range(of: "'. ========", options: .backwards) else { continue }
                let path = String(rest[..<end.lowerBound])
                // A script is no declaration. A linked package may name its TypeScript source.
                if path.hasPrefix(base + "/node_modules/"), [".ts", ".tsx", ".mts", ".cts"].contains(where: path.hasSuffix) { entries[name] = path }
            }
        }
        return entries
    }

    /// All files that these reach, themselves among them.
    private func files(_ roots: [String], _ base: String) throws -> [String] { try run(roots, ["--listFilesOnly"], base).filter { $0.hasPrefix(base + "/") } }

    private func write(_ text: String, to path: String) throws {
        do { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) } catch { throw TemplatePackagesFailure.failed("The installed packages could not be read. " + error.localizedDescription) }
    }

    /// The lines it prints. It may find faults, such as an import that leads nowhere; what it was asked for it says all the same.
    private func run(_ roots: [String], _ arguments: [String], _ base: String) throws -> [String] {
        let configuration = base + "/.imageflow-types-" + UUID().uuidString + ".json"
        let options = JObject([("target", .string("es2022")), ("module", .string("esnext")), ("moduleResolution", .string("bundler")), ("types", .list()), ("noEmit", .bool(true)),
                               ("noLib", .bool(true)), ("skipLibCheck", .bool(true)), ("preserveSymlinks", .bool(true))])
        try write(String(decoding: JSONText.file(JObject([("compilerOptions", .object(options)), ("files", .list(roots.map { .string($0) }))])), as: UTF8.self), to: configuration)
        defer { unlink(configuration) }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw TemplatePackagesFailure.unavailable("The app lacks TypeScript, which reads the packages' type declarations.") }
        let ending: ExternalProgram.Ending
        do { ending = try ExternalProgram(executable: executable, arguments: ["--project", configuration] + arguments, folder: URL(fileURLWithPath: base), timeLimit: timeLimit).run() } catch {
            throw TemplatePackagesFailure.unavailable("TypeScript could not start, which reads the packages' type declarations. " + error.localizedDescription)
        }
        guard !ending.isSignal, !ending.isTimedOut, ending.status <= 2 else { throw TemplatePackagesFailure.failed("TypeScript stopped while it read the packages' type declarations.") }
        return String(decoding: ending.printed, as: UTF8.self).components(separatedBy: "\n")
    }
}

/// `tsconfig.json` of a template, which only code editors read, with the saved declarations in it (`updateTsconfig` in desktop/dependencies.ts).
enum EditorConfiguration {
    /// Nil for a template without one, or with one that is not plain JSON.
    static func updated(_ template: URL, _ entries: [String: String], hasGlobals: Bool) -> Data? {
        func read(_ path: String) -> JObject? { FileManager.default.contents(atPath: path).flatMap { try? JSONParser.parse($0) }?.object }
        let root = template.path
        guard let configuration = read(root + "/tsconfig.json") else { return nil }
        // What it extends has `paths` and `files` of its own, which those written here would replace: they are carried over.
        var inherited: [(String, [String])] = [], files: [String] = []
        if let extended = configuration.string("extends"), extended.hasPrefix(".") {
            let path = FilePath.resolve(extended.hasSuffix(".json") ? extended : extended + ".json", from: root)
            let rebase = { (target: String) -> String in
                let new = FilePath.relative(FilePath.resolve(target, from: FilePath.resolve("..", from: path)), to: root)
                return new.hasPrefix("./") || new.hasPrefix("../") ? new : "./" + new
            }
            if let base = read(path) {
                inherited = base.object("compilerOptions")?.object("paths")?.entries.map { ($0.key, $0.value.array?.strings.map(rebase) ?? []) } ?? []
                files = base.array("files")?.strings.map(rebase) ?? []
            }
        }
        if configuration.object("compilerOptions") == nil { configuration["compilerOptions"] = .record() }
        let options = configuration.object("compilerOptions")!, isOwn = { (target: String) in target.hasPrefix("./vendor/types/") }
        // Entries the user wrote stay; those of an earlier rebuild are replaced.
        let previous = (options.object("paths")?.entries.map { ($0.key, $0.value.array?.strings ?? []) } ?? []).filter { !$0.1.allSatisfy(isOwn) }
        let any = { (list: [(String, [String])]) in list.last { $0.0 == "*" }?.1 ?? [] }
        let paths = JObject()
        func set(_ key: String, _ targets: [String]) { paths[key] = .list(targets.map { .string($0) }) }
        for (key, targets) in inherited + previous { set(key, targets) }
        for (key, entry) in entries.sorted(by: { $0.key.compare($1.key, locale: Locale(identifier: "en")) == .orderedAscending }) { set(key, ["./vendor/" + entry]) }
        set("*", unique(any(inherited) + any(previous).filter { !isOwn($0) } + ["./vendor/types/packages/*", "./vendor/types/packages/@types/*"]))
        options["paths"] = .object(paths)
        configuration["exclude"] = .list(unique((configuration.array("exclude")?.strings ?? []) + ["node_modules", "vendor"]).map { .string($0) })
        let globals = "vendor/types/globals.d.ts", kept = unique(files + (configuration.array("files")?.strings ?? [])).filter { $0 != globals && $0 != "./" + globals }
        if hasGlobals || !kept.isEmpty || configuration.has("files") { configuration["files"] = .list((kept + (hasGlobals ? ["./" + globals] : [])).map { .string($0) }) }
        return Data(JSONText.file(configuration))
    }

    private static func unique(_ list: [String]) -> [String] {
        var seen: Set<String> = []
        return list.filter { seen.insert($0).inserted }
    }
}
#endif
