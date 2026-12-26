import CryptoKit
import Foundation
import ImageFlowBookCore

/// The type declarations that whoever edits a template needs, which a new book and an exported template have in `.imageflow-sdk` (desktop/authoring-sdk.ts). Nothing in them is part of the
/// template, and opening a book never writes them.
public struct AuthoringSDK: Sendable {
    /// The app's declarations: `Contents/Resources/authoring-sdk`.
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    static let name = ".imageflow-sdk"

    /// By path in the folder of the template with these files. The same bytes as the Electron app writes.
    public func files(for template: [String: Data]) throws -> [String: Data] {
        var entries: [(path: String, bytes: Data)] = []
        func walk(_ folder: URL, _ prefix: String) throws {
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(by: { $0.utf16.lexicographicallyPrecedes($1.utf16) }) where name != ".DS_Store" {
                let file = folder.appendingPathComponent(name)
                if try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { try walk(file, prefix + name + "/") } else { entries.append((prefix + name, try Data(contentsOf: file))) }
            }
        }
        try walk(folder, "")
        var hash = SHA256()
        for (path, bytes) in entries {
            hash.update(data: Data((path + "\0").utf8))
            hash.update(data: bytes)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        entries.append(("api.json", Data(JSONText.file(JObject([("contract", .number(1)), ("sdk", .string(digest)), ("generated", .bool(true))])))))
        entries.append(("tsconfig.json", Data(JSONText.file(Self.configuration(hasGlobals: template["vendor/types/globals.d.ts"] != nil)))))
        return Dictionary(uniqueKeysWithValues: entries.map { (Self.name + "/" + $0.path, $0.bytes) })
    }

    private static func configuration(hasGlobals: Bool) -> JObject {
        func list(_ items: String...) -> JSON { .list(items.map(JSON.string)) }
        return JObject([
            ("compilerOptions", .record([
                ("target", .string("ES2022")), ("lib", list("ES2022", "DOM", "DOM.Iterable")), ("module", .string("ESNext")), ("moduleResolution", .string("Bundler")), ("jsx", .string("react-jsx")),
                ("strict", .bool(true)), ("noEmit", .bool(true)), ("skipLibCheck", .bool(false)), ("types", .list()),
                ("paths", .record([("imageflow", list("./imageflow.d.ts")), ("react", list("./react.d.ts")), ("react/jsx-runtime", list("./jsx-runtime.d.ts")),
                                   ("*", list("./*", "../vendor/types/packages/*", "../vendor/types/packages/@types/*"))])),
            ])),
            ("files", .list([.string("./assets.d.ts")] + (hasGlobals ? [.string("../vendor/types/globals.d.ts")] : []))),
            ("include", list("../**/*.ts", "../**/*.tsx")), ("exclude", list("../node_modules", "../vendor", "./react-runtime", "./csstype")),
        ])
    }
}
