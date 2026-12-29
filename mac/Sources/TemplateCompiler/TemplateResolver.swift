import Foundation

/// What each import of a template means: a file of the template, a package saved in `vendor/`, or a module the app gives.
/// Nothing else can be reached. The rules are those of `bundleTemplate` (desktop/project.ts), and for the files behind a
/// relative path those of esbuild, which looks them up on the disk there.
struct TemplateResolver: Sendable {
    /// Where the template is for the compiler. Not a folder that exists: every file is handed over.
    static let root = "/imageflow-book/template"

    enum Module: Equatable {
        /// A path in the template.
        case file(String)
        case host(String)
        case package(String)
        /// Stays in the bundle as written.
        case external(String)
        case refused(String)
    }
    /// The importing module, in the terms the compiler is told: a file's path under `root`, or another module's name.
    struct Importer { var path: String; var isFile: Bool; var folder: String }

    let dependencies: SavedDependencies?
    private let tree: Folder
    private let template: any TemplateFiles

    init(_ template: any TemplateFiles, dependencies: SavedDependencies?) {
        self.template = template
        self.dependencies = dependencies
        var tree = Folder("")
        for path in template.paths { tree.add(path, .file(path)) }
        for path in template.leftOut {
            path.hasSuffix("/") ? tree.add(String(path.dropLast()), .leftOut(folder: true)) : tree.add(path, .leftOut(folder: false))
        }
        for (path, target) in template.links { tree.add(path, target.map { .link($0) } ?? .outside) }
        self.tree = tree
    }

    static func path(_ file: String) -> String { root + "/" + file }
    static func file(_ path: String) -> String? { path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : nil }

    /// `index.tsx`, which may be a link.
    func entry() throws -> String {
        switch find(["index.tsx"]) {
        case .file(let file): return file
        case .outside: throw TemplateCompileError("template/index.tsx points outside template.")
        default: throw TemplateCompileError("Missing book file: template/index.tsx")
        }
    }

    func resolve(_ path: String, kind: String, from importer: Importer) -> Module {
        if path == "imageflow", importer.isFile, let file = Self.file(importer.path) { return .host(HostModules.scopedPrefix + file) }
        if ["imageflow", "react", "react/jsx-runtime"].contains(path) { return .host(path) }
        if Self.isBare(path) { return dependencies?.modules[path] == nil ? .refused(SavedDependencies.missing(path)) : .package(path) }
        // Inline images in stylesheets, such as icons in saved CSS, need no file.
        if kind == "url-token", path.hasPrefix("data:") { return .external(path) }
        guard path.utf8.starts(with: "./".utf8) || path.utf8.starts(with: "../".utf8) else { return .refused("Use a relative template import instead of " + path + ".") }
        let missing = Module.refused("Could not resolve " + javaScriptString(path))
        if path.contains("*") { return missing }
        var found = look(for: path, in: importer.folder, kind: kind)
        if found == nil, let end = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { found = look(for: String(path[..<end]), in: importer.folder, kind: kind) }
        switch found {
        case .file(let file): return .file(file)
        case .outside: return .refused(path + " points outside template/.")
        case .leftOut(let part):
            return .refused(path + (part == "node_modules"
                ? " is an installed package file. Import the package by name, which resolves through the saved dependency bundle (the template dependency rebuild script)."
                : " is inside " + part + ", which templates leave out of their hash and copies. Move it to a folder without a leading dot."))
        case .folder, nil: return missing
        }
    }

    static func isBare(_ path: String) -> Bool {
        let bytes = Array(path.utf8)
        if bytes.starts(with: "./".utf8) || bytes.starts(with: "../".utf8) || bytes.first == UInt8(ascii: "/") { return false }
        let scheme = bytes.prefix { ($0 | 0x20) >= UInt8(ascii: "a") && ($0 | 0x20) <= UInt8(ascii: "z") }
        return scheme.isEmpty || scheme.count == bytes.count || bytes[scheme.count] != UInt8(ascii: ":")
    }

    // MARK: Files

    private enum Entry: Sendable { case file(String), leftOut(folder: Bool), link(String), outside, folder(Folder) }
    private enum Found { case file(String), folder(Folder), outside, leftOut(String) }

    private struct Folder: Sendable {
        let path: String
        /// By name in lower case, as a Mac's volumes find it. Compared by its bytes: strings of one text in two Unicode forms
        /// are equal in Swift and are two names to the bundler.
        private var entries: [[UInt8]: Entry] = [:]
        init(_ path: String) { self.path = path }
        subscript(name: some StringProtocol) -> Entry? { entries[Array(name.lowercased().utf8)] }

        mutating func add(_ rest: String, _ entry: Entry) {
            guard let slash = rest.firstIndex(of: "/") else { return entries[Array(rest.lowercased().utf8)] = entry }
            let name = rest[..<slash], key = Array(name.lowercased().utf8)
            var below: Folder
            // Taken out while it is changed, so that it is not copied for each file.
            if case .folder(let known)? = entries.removeValue(forKey: key) { below = known } else { below = Folder(path.isEmpty ? String(name) : path + "/" + name) }
            below.add(String(rest[rest.index(after: slash)...]), entry)
            entries[key] = .folder(below)
        }
    }

    private func find(_ parts: [String]) -> Found? {
        var folder = tree
        for (i, part) in parts.enumerated() {
            let last = i == parts.count - 1
            guard var entry = folder[part] else { return nil }
            // What a link leads to is a real path: there is no link on the way to it.
            if case .link(let target) = entry {
                let names = target.split(separator: "/").map(String.init)
                if let part = names.first(where: { isLeftOut($0) }) { return .leftOut(part) }
                switch find(names) {
                case .file(let file)?: entry = .file(file)
                case .folder(let below)?: entry = .folder(below)
                default: return nil
                }
            }
            switch entry {
            case .file(let file): return last ? .file(file) : nil
            case .leftOut(let isFolder): return last || isFolder ? .leftOut(part) : nil
            case .outside: return .outside
            case .folder(let below): folder = below
            case .link: return nil
            }
        }
        return .folder(folder)
    }

    /// The names from the template's folder to a path as an import writes it; nil when it leads out of that folder.
    private static func parts(_ path: String) -> [String]? {
        var parts: [String] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { parts.removeLast(parts.isEmpty ? 0 : 1) } else { parts.append(String(part)) }
        }
        let above = root.split(separator: "/").map(String.init)
        guard parts.starts(with: above) else { return nil }
        return Array(parts.dropFirst(above.count))
    }

    private static let extensions = [".tsx", ".ts", ".jsx", ".js", ".css", ".json"]
    private static let rewritten = [".js": [".ts", ".tsx"], ".jsx": [".ts", ".tsx"], ".mjs": [".mts"], ".cjs": [".cts"]]

    private func look(for path: String, in folder: String, kind: String) -> Found? {
        guard let parts = Self.parts(folder + "/" + path) else { return .outside }
        let extensions = kind == "import-rule" || kind == "composes-from" ? [".css"] : Self.extensions
        let namesFolder = path.hasSuffix("/") || path.hasSuffix("/.") || path.hasSuffix("/..")
        if !namesFolder, let file = file(parts, extensions) { return file }
        guard case .folder(let below)? = find(parts) else { return nil }
        return main(of: below, parts, extensions, kind) ?? index(parts, extensions)
    }

    /// The path itself, then with an extension, then TypeScript behind a name that ends in `.js`.
    private func file(_ parts: [String], _ extensions: [String]) -> Found? {
        guard let name = parts.last else { return nil }
        func attempt(_ name: String) -> Found? {
            let found = find(parts.dropLast() + [name])
            if case .folder? = found { return nil }
            return found
        }
        for candidate in [name] + extensions.map({ name + $0 }) { if let found = attempt(candidate) { return found } }
        for (old, new) in Self.rewritten where name.hasSuffix(old) {
            for ending in new { if let found = attempt(name.dropLast(old.count) + ending) { return found } }
        }
        return nil
    }

    private func index(_ parts: [String], _ extensions: [String]) -> Found? {
        for ending in extensions { if case .file(let file)? = find(parts + ["index" + ending]) { return .file(file) } }
        return nil
    }

    /// What the `package.json` of a folder names, for a template that keeps the source of a package of its own.
    private func main(of folder: Folder, _ parts: [String], _ extensions: [String], _ kind: String) -> Found? {
        guard case .file(let file)? = folder["package.json"], let source = template.contents(file),
              let fields = try? JSONSerialization.jsonObject(with: source) as? [String: Any] else { return nil }
        func load(_ field: String) -> Found? {
            guard let value = fields[field] as? String, let named = Self.parts(Self.root + "/" + (parts + [value]).joined(separator: "/")) else { return nil }
            return self.file(named, extensions) ?? index(named, extensions)
        }
        if let browser = load("browser") { return browser }
        if let module = load("module") {
            guard kind == "require-call" else { return module }
            return (fields["main"] is String ? load("main") : index(parts, extensions)) ?? module
        }
        return load("main")
    }
}
