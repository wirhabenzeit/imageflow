import CryptoKit
import Foundation
import ImageFlowBookCore

/// What the app writes into a book for the people and agents who edit its template: the declarations of `imageflow` for their editors in `template/.imageflow-sdk/`, and the
/// skill that explains the template API in `.claude/skills/`. The files are those of the Electron app (desktop/authoring-sdk.ts), so each app sees whether the other's are its own.
///
/// Neither is part of the book. They are written when somebody rebuilds the template's packages, and never when a book opens. A new book and an exported template have the declarations from the start.
public struct AuthoringSDK: Sendable {
    public enum State: String, Sendable { case current, stale, absent }

    static let folder = ".imageflow-sdk"
    private let skills: URL
    /// Without `api.json` and `tsconfig.json`. Read once.
    private let declarations: Loaded<[(path: String, contents: Data)]>

    /// `types` holds `imageflow` (authoring/ of the repository), `react` (@types/react) and `csstype`; `skills` the folder `imageflow-templates`.
    public init(types: URL, skills: URL) {
        self.skills = skills
        declarations = Loaded { try Self.declarations(in: types) }
    }
    /// With what mac/bundle.sh puts into the app.
    public static func inApp(_ bundle: Bundle = .main) -> AuthoringSDK {
        let resources = bundle.bundleURL.appendingPathComponent("Contents/Resources")
        return AuthoringSDK(types: resources.appendingPathComponent("template-types"), skills: resources.appendingPathComponent("skills"))
    }

    private static func declarations(in types: URL) throws -> [(path: String, contents: Data)] {
        var found: [(path: String, contents: Data)] = []
        for (folder, place) in [("imageflow", ""), ("react", "react-runtime/"), ("csstype", "csstype/")] {
            let root = types.appendingPathComponent(folder)
            for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) where !path.hasSuffix(".DS_Store") {
                let file = root.appendingPathComponent(path), values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isSymbolicLink == true { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "The installed authoring SDK contains a symbolic link."]) }
                if values.isRegularFile == true { found.append((place + path, try Data(contentsOf: file))) }
            }
        }
        guard found.contains(where: { $0.path == "imageflow.d.ts" }) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "This copy of the app has no declarations of imageflow."]) }
        // Folder by folder, each by the names in it.
        return found.sorted { $0.path.split(separator: "/").lexicographicallyPrecedes($1.path.split(separator: "/")) { $0.utf16.lexicographicallyPrecedes($1.utf16) } }
    }
    private func digest() throws -> String {
        var hash = SHA256()
        for (path, contents) in try declarations.get() {
            hash.update(data: Data((path + "\0").utf8))
            hash.update(data: contents)
        }
        return hexadecimal(hash.finalize())
    }

    /// The declarations for the template with these files, by their paths in its folder.
    public func files(for template: [String: Data]) throws -> [String: Data] {
        Dictionary(uniqueKeysWithValues: try snapshot(hasGlobals: template["vendor/types/globals.d.ts"] != nil).map { (Self.folder + "/" + $0.key, $0.value) })
    }
    /// The files of `.imageflow-sdk/` for the template in this folder: `authoringSnapshot`.
    func snapshot(for template: URL) throws -> [String: Data] {
        try snapshot(hasGlobals: FileManager.default.fileExists(atPath: template.appendingPathComponent("vendor/types/globals.d.ts").path))
    }
    private func snapshot(hasGlobals: Bool) throws -> [String: Data] {
        var files = Dictionary(try declarations.get().map { ($0.path, $0.contents) }) { $1 }
        files["api.json"] = Data(JSONText.file(JObject([("contract", .number(1)), ("sdk", .string(try digest())), ("generated", .bool(true))])))
        func texts(_ list: [String]) -> JSON { .list(list.map { .string($0) }) }
        files["tsconfig.json"] = Data(JSONText.file(JObject([
            ("compilerOptions", .record([
                ("target", .string("ES2022")), ("lib", texts(["ES2022", "DOM", "DOM.Iterable"])), ("module", .string("ESNext")), ("moduleResolution", .string("Bundler")), ("jsx", .string("react-jsx")),
                ("strict", .bool(true)), ("noEmit", .bool(true)), ("skipLibCheck", .bool(false)), ("types", texts([])),
                ("paths", .record([("imageflow", texts(["./imageflow.d.ts"])), ("react", texts(["./react.d.ts"])), ("react/jsx-runtime", texts(["./jsx-runtime.d.ts"])),
                                   ("*", texts(["./*", "../vendor/types/packages/*", "../vendor/types/packages/@types/*"]))])),
            ])),
            ("files", texts(["./assets.d.ts"] + (hasGlobals ? ["../vendor/types/globals.d.ts"] : []))),
            ("include", texts(["../**/*.ts", "../**/*.tsx"])), ("exclude", texts(["../node_modules", "../vendor", "./react-runtime", "./csstype"])),
        ])))
        return files
    }

    /// Whether the declarations in this `template/` are those of this app. Older ones lack what is new, so an editor that reads them finds fault with a template that is fine.
    public func state(of template: URL) -> State? {
        guard let saved = (try? Data(contentsOf: template.appendingPathComponent(Self.folder + "/api.json"))).flatMap({ try? JSONParser.parse($0) }) else { return .absent }
        guard let installed = try? digest() else { return nil }
        return saved.object?.string("sdk") == installed ? .current : .stale
    }

    /// Replaces both in this book folder. The answer has a sentence for each that was not written, and why. One that lies behind a link stays: the folder a link leads to is not the book's,
    /// and others may use it.
    public func write(into book: URL) -> [String] {
        [(["template", Self.folder], writeDeclarations), ([".claude", "skills", "imageflow-templates"], writeSkill)].compactMap { (path: [String], write: (URL) throws -> Void) in
            let name = path.joined(separator: "/")
            if let link = Self.link(on: path, in: book) { return name + " was left as it is, because " + (link == name ? "it" : link) + " is a link to another place." }
            do { try write(book) } catch { return name + " could not be written: " + error.localizedDescription }
            return nil
        }
    }
    /// The first part of this path in the book that is a symbolic link.
    private static func link(on path: [String], in book: URL) -> String? {
        path.indices.map { path[...$0].joined(separator: "/") }.first {
            var info = stat()
            return lstat(book.appendingPathComponent($0).path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
        }
    }
    private func writeDeclarations(into book: URL) throws {
        let template = book.appendingPathComponent("template")
        try Self.replace(template.appendingPathComponent(Self.folder)) { folder in
            for (path, contents) in try snapshot(for: template) {
                let file = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try contents.write(to: file)
            }
        }
    }
    private func writeSkill(into book: URL) throws {
        let skill = skills.appendingPathComponent("imageflow-templates")
        guard FileManager.default.fileExists(atPath: skill.path) else { return }
        let place = book.appendingPathComponent(".claude/skills", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Self.replace(place.appendingPathComponent(skill.lastPathComponent)) { try FileManager.default.copyItem(at: skill, to: $0) }
    }
    /// Made under a name that is no part of a book, so that the old folder is there until the new one is whole.
    private static func replace(_ folder: URL, _ make: (URL) throws -> Void) throws {
        let files = FileManager.default, new = folder.deletingLastPathComponent().appendingPathComponent(".sdk-" + UUID().uuidString.lowercased() + ".tmp", isDirectory: true)
        do {
            try make(new)
            if (try? files.attributesOfItem(atPath: folder.path)) != nil { try files.removeItem(at: folder) }
            try files.moveItem(at: new, to: folder)
        } catch {
            try? files.removeItem(at: new)
            throw error
        }
    }
}
