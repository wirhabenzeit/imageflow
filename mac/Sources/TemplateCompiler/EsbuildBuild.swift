import Foundation

/// One build as esbuild is asked for it, and the answers to what it asks on the way. Knows nothing of how the two are
/// connected.
struct EsbuildBuild {
    let template: any TemplateFiles
    let resolver: TemplateResolver
    private let entry: String

    init(_ template: any TemplateFiles) throws {
        self.template = template
        // First, as the service does: a template without its entry says so, whatever else is wrong.
        entry = try TemplateResolver(template, dependencies: nil).entry()
        resolver = TemplateResolver(template, dependencies: try SavedDependencies(template))
    }

    private static let plugin = "project-template"

    /// The options of `bundleTemplate` (desktop/project.ts), as esbuild's own Node module writes them.
    static let flags: [String] = {
        let root = TemplateResolver.root
        return ["--log-level=silent", "--log-limit=0", "--sources-content=false", "--format=esm", "--tsconfig-raw={}", "--jsx=automatic",
                     "--sourcemap=external", "--bundle", "--metafile", "--outfile=" + root + "/template.js", "--asset-names=asset-[name]-[hash]"]
            + BundleAssembly.assetTypes.map { "--loader:" + $0 + "=file" }
    }()

    var request: EsbuildValue {
        let root = TemplateResolver.root
        let every = { (id: Int) in EsbuildValue.array([.object(["id": .int(id), "filter": .string(".*"), "namespace": .string("")])]) }
        return .object([
            "command": .string("build"), "key": .int(0), "write": .bool(false), "context": .bool(false),
            "entries": .array([.array([.string(""), .string(TemplateResolver.path(entry))])]),
            "flags": .array(Self.flags.map { .string($0) }),
            "stdinContents": .null, "stdinResolveDir": .null, "absWorkingDir": .string(root), "nodePaths": .array([]),
            "plugins": .array([.object(["name": .string(Self.plugin), "onStart": .bool(false), "onEnd": .bool(false), "onResolve": every(0), "onLoad": every(1)])]),
        ])
    }

    /// Nil for a request this version does not make.
    func answer(_ request: EsbuildValue) -> EsbuildValue? {
        switch request["command"].string {
        case "ping": return .object([:])
        case "on-start": return .object(["errors": .array([]), "warnings": .array([])])
        case "on-resolve": return resolve(request)
        case "on-load": return load(request)
        default: return nil
        }
    }

    private func resolve(_ request: EsbuildValue) -> EsbuildValue {
        let at = { (path: String, namespace: String) in EsbuildValue.object(["id": .int(0), "path": .string(path), "namespace": .string(namespace)]) }
        let kind = request["kind"].string
        if kind == "entry-point" { return at(TemplateResolver.path(entry), "file") }
        let namespace = request["namespace"].string
        let importer = TemplateResolver.Importer(path: request["importer"].string, isFile: namespace == "file", folder: request["resolveDir"].string)
        switch resolver.resolve(request["path"].string, kind: kind, from: importer) {
        case .file(let file): return at(TemplateResolver.path(file), "file")
        case .host(let name): return at(name, "imageflow-host")
        case .package(let name): return at(name, "imageflow-vendor")
        case .external(let path): return .object(["id": .int(0), "path": .string(path), "external": .bool(true)])
        case .refused(let why): return refusal(why, id: 0)
        }
    }

    private func load(_ request: EsbuildValue) -> EsbuildValue {
        let path = request["path"].string
        func contents(_ data: Data?, _ loader: String, folder: String? = nil) -> EsbuildValue {
            guard let data else { return refusal("Cannot read file: " + path, id: 1) }
            var fields: [String: EsbuildValue] = ["id": .int(1), "contents": .bytes(data), "loader": .string(loader)]
            if let folder { fields["resolveDir"] = .string(folder) }
            return .object(fields)
        }
        switch request["namespace"].string {
        case "imageflow-host": return contents(HostModules.source(path).map { Data($0.utf8) }, "js")
        case "imageflow-vendor": return contents(resolver.dependencies?.source(path).map { Data($0.utf8) }, "js", folder: TemplateResolver.root)
        case "file":
            // A pattern in an `import()` is looked up on the disk, past `resolve` (see `pattern`); nothing found that way is handed over.
            guard let file = TemplateResolver.file(path) else { return refusal(path + " points outside template/.", id: 1) }
            // esbuild itself minds these only for files it reads itself.
            var loader = "default"
            for (key, value) in request["with"].object.sorted(by: { $0.key < $1.key }) {
                guard key == "type" else { return refusal("Importing with the " + javaScriptString(key) + " attribute is not supported", id: 1) }
                switch value.string {
                case "json", "text": loader = value.string
                case "bytes": loader = "binary"
                default: return refusal("Importing with a type attribute of " + javaScriptString(value.string) + " is not supported", id: 1)
                }
            }
            return contents(template.contents(file), loader, folder: parent(path))
        default: return refusal("Cannot read file: " + path, id: 1)
        }
    }

    private func refusal(_ text: String, id: Int) -> EsbuildValue {
        .object(["id": .int(id), "errors": .array([.object(["id": .string(""), "pluginName": .string(Self.plugin), "text": .string(text), "location": .null, "notes": .array([]), "detail": .int(-1)])])])
    }

    // MARK: The result

    func bundle(_ response: EsbuildValue) throws -> TemplateBundle {
        try Self.check(response)
        let outputs = response["outputFiles"].array.map { (baseName($0["path"].string), $0["contents"].bytes) }
        guard let metafile = try? JSONDecoder().decode(Metafile.self, from: response["metafile"].bytes), outputs.contains(where: { $0.0 == "template.js" }) else { throw TemplateCompilerFailure.stopped }
        return BundleAssembly(template: template, resolver: resolver).bundle(outputs: Dictionary(outputs) { _, last in last }, metafile: metafile)
    }

    /// Throws what the build ended with, if that is no bundle.
    static func check(_ response: EsbuildValue, _ failed: String = "Template could not be bundled. ") throws {
        // A mistake in the request itself, which has no messages.
        if case .string(let error) = response["error"] { throw TemplateCompileError(failed + error) }
        let errors = response["errors"].array
        if !errors.isEmpty { throw error(errors, failed) }
    }

    /// The message is esbuild's own (`failureErrorWithLog` in its lib/main.js).
    private static func error(_ errors: [EsbuildValue], _ failed: String) -> TemplateCompileError {
        let lines = errors.prefix(6).enumerated().map { i, error in
            if i == 5 { return "\n..." }
            let at = error["location"], plugin = error["pluginName"].string
            guard case .object = at else { return "\nerror: " + error["text"].string }
            return "\n\(at["file"].string):\(at["line"].int):\(at["column"].int): ERROR: " + (plugin.isEmpty ? "" : "[plugin: " + plugin + "] ") + error["text"].string
        }
        return TemplateCompileError(
            message: failed + "Build failed with \(errors.count) error" + (errors.count < 2 ? "" : "s") + ":" + lines.joined(),
            problems: errors.prefix(50).map { error in
                let text = error["text"].string, at = error["location"]
                var location: TemplateCompileError.Problem.Location?
                if case .object = at { location = .init(path: bookPath(at["file"].string), line: at["line"].int, column: at["column"].int + 1) }
                return .init(message: text, suggestion: missingHelper(text) ?? pattern(text), location: location)
            })
    }

    /// From the book's folder instead of `template/`.
    private static func bookPath(_ file: String) -> String {
        var parts = ["template"]
        for part in file.split(separator: "/") where part != "." { if part == "..", parts.last.map({ $0 != ".." }) ?? false { parts.removeLast() } else { parts.append(String(part)) } }
        return parts.joined(separator: "/")
    }

    /// An `import()` with a pattern, such as `./maps/${name}.ts`: esbuild looks for its files on the disk, where there are none.
    private static func pattern(_ text: String) -> String? {
        text.hasPrefix("Could not resolve import(\"") || text.hasPrefix("Could not resolve require(\"")
            ? "A path that is put together while the template runs cannot be bundled. Import each file by its name." : nil
    }

    /// An import of a helper this app's `imageflow` lacks usually means that the template needs a newer app.
    private static func missingHelper(_ text: String) -> String? {
        guard let match = text.firstMatch(of: #/No matching export in "imageflow-host:imageflow(?:\?[^"]*)?" for import "([^"]+)"/#) else { return nil }
        return "This version of ImageFlow does not provide " + match.1 + ". Update ImageFlow, or use only the exports it lists: " + HostModules.runtimeExports.joined(separator: ", ") + "."
    }
}
