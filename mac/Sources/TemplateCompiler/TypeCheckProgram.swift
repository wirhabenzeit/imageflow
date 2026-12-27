import CryptoKit
import Foundation

/// The declarations every template is checked against, all from the app: `imageflow` and the React it gives templates, and TypeScript's own libraries.
struct TypeDeclarations: Sendable {
    /// By path in the program.
    let files: [String: String]
    /// By file name, such as `lib.dom.d.ts`.
    let libraries: [String: String]
    /// Changes with any of the files.
    let digest: String

    /// `folder` holds `imageflow` (authoring/ of the repository), `react` (@types/react), `csstype` and `lib`.
    init(imageflow: URL, react: URL, csstype: URL, lib: URL) throws {
        var files: [String: String] = [:]
        for (folder, place) in [(imageflow, ""), (react, "react-runtime/"), (csstype, "node_modules/csstype/")] {
            for (path, text) in try Self.read(folder) { files[TypeCheckProgram.types + "/" + place + path] = text }
        }
        let libraries = try Self.read(lib)
        guard files[TypeCheckProgram.types + "/imageflow.d.ts"] != nil, libraries["lib.es2022.d.ts"] != nil else { throw CocoaError(.fileReadNoSuchFile) }
        var hash = SHA256()
        for (path, text) in (files.map { ($0, $1) } + libraries.map { ($0, $1) }).sorted(by: { utf16Precedes($0.0, $1.0) }) {
            hash.update(data: Data((path + "\0\(text.utf8.count)\0" + text).utf8))
        }
        (self.files, self.libraries, digest) = (files, libraries, hexadecimal(hash.finalize()))
    }

    private static func read(_ folder: URL) throws -> [String: String] {
        let files = try TemplateSnapshot(folder: folder).files
        return files.filter { $0.key.hasSuffix(".d.ts") || $0.key == "package.json" }.mapValues { String(decoding: $0, as: UTF8.self) }
    }
}

/// What the compiler is given of a template and how its findings are read: the rules of desktop/typecheck-worker.ts. The compiler sees a file system that
/// consists of `files` and `links` and nothing else.
struct TypeCheckProgram {
    /// Places that exist only in the program. The book's name is in none: the same template has the same report in every book.
    static let book = "/imageflow-book", types = "/imageflow-types"
    private static let root = book + "/template", vendored = root + "/vendor/types"
    private static let maxFiles = 512, maxBytes = 8 << 20, maxDepth = 32

    private(set) var files: [String: String]
    private(set) var links: [String: String]
    private(set) var roots: [String]

    /// The numbers are TypeScript's (`ScriptTarget.ES2022`, `ModuleKind.ESNext`, `ModuleResolutionKind.Bundler`, `JsxEmit.ReactJSX`).
    static var options: [String: Any] {
        ["target": 9, "module": 99, "moduleResolution": 100, "jsx": 4, "strict": true, "noEmit": true, "skipLibCheck": false, "types": [String](),
         "allowJs": true, "checkJs": false, "noUncheckedSideEffectImports": true, "resolveJsonModule": true, "allowImportingTsExtensions": true,
         "lib": ["lib.es2022.d.ts", "lib.dom.d.ts", "lib.dom.iterable.d.ts"],
         // The app gives these, whatever the template has of the same name.
         "paths": ["imageflow": [types + "/imageflow.d.ts"], "react": [types + "/react.d.ts"], "react/jsx-runtime": [types + "/jsx-runtime.d.ts"]]]
    }

    init(_ template: any TemplateFiles, _ declarations: TypeDeclarations) throws {
        (files, links, roots) = (declarations.files, [:], [])
        for (path, target) in template.links where !Self.isVendored(path) {
            guard let target else { throw TemplateTypeCheckFailure.refused("A template source points outside template/.") }
            links[Self.root + "/" + path] = Self.root + "/" + target
        }
        var count = 0, bytes = 0
        for path in template.paths.sorted(by: utf16Precedes) {
            let isVendored = Self.isVendored(path)
            // Saved packages are checked through their declarations, not as template source.
            guard isVendored ? path.hasPrefix("vendor/types/") && Self.isDeclaration(path) : Self.isSource(path), let contents = template.contents(path) else { continue }
            let place = Self.root + "/" + path
            if !isVendored {
                guard path.split(separator: "/").count - 1 <= Self.maxDepth else { throw TemplateTypeCheckFailure.refused("Template source directories exceed 32 levels.") }
                (count, bytes) = (count + 1, bytes + contents.count)
                guard count <= Self.maxFiles, bytes <= Self.maxBytes else {
                    throw TemplateTypeCheckFailure.refused("Type checking supports at most 512 source files and 8 MiB of template code.")
                }
                // JSON takes part only when it is imported; tsconfig.json is for editors and never read.
                if !path.hasSuffix(".json") { roots.append(place) }
            }
            files[place] = String(decoding: contents, as: UTF8.self)
        }
        roots.append(Self.types + "/assets.d.ts")
        for name in ["untyped.d.ts", "globals.d.ts"] where files[Self.vendored + "/" + name] != nil { roots.append(Self.vendored + "/" + name) }
        // Every import of a package, also from another package's declarations, finds it among the saved ones.
        links[Self.root + "/node_modules"] = Self.vendored + "/packages"
    }

    private static func isVendored(_ path: String) -> Bool { path == "vendor" || path.hasPrefix("vendor/") }
    private static let sources = [".ts", ".mts", ".cts", ".tsx", ".js", ".mjs", ".cjs", ".jsx", ".json"]
    /// The copies of the app's declarations that a template carries for editors are none.
    private static func isSource(_ path: String) -> Bool {
        sources.contains(where: path.hasSuffix) && !["types/imageflow.d.ts", "types/jsx-runtime.d.ts", "types/files.d.ts"].contains(path)
    }
    /// No scripts: a package without declarations is not found, as in the Electron app.
    private static func isDeclaration(_ path: String) -> Bool { [".ts", ".mts", ".cts", ".tsx", ".json"].contains(where: path.hasSuffix) }

    // MARK: Findings

    /// `DiagnosticResponse` of the compiler's API.
    struct Diagnostic: Decodable {
        struct Position: Decodable { var line, character: Int }
        var fileName: String?
        var pos, end, code: Int
        var startPosition: Position?
        var text: String
        var messageChain: [Diagnostic]?

        /// As `flattenDiagnosticMessageText` writes it.
        func message(_ indent: Int = 0) -> String {
            (indent == 0 ? "" : "\n" + String(repeating: "  ", count: indent)) + text + (messageChain ?? []).map { $0.message(indent + 1) }.joined()
        }
    }

    static func report(_ found: [Diagnostic]) -> TemplateTypeReport {
        // The packages' declarations are not the template's to mend; what is wrong with them shows where the template uses them.
        var problems: [(Diagnostic, String)] = found.filter { $0.fileName?.hasPrefix(vendored + "/") != true }.map { ($0, $0.message()) }
        problems.sort { a, b in
            let (one, other) = (a.0.fileName ?? "", b.0.fileName ?? "")
            if one != other { return utf16Precedes(one, other) }
            let (p, q) = ([a.0.pos, a.0.end, a.0.code], [b.0.pos, b.0.end, b.0.code])
            return p != q ? p.lexicographicallyPrecedes(q) : utf16Precedes(a.1, b.1)
        }
        // More than one of the compiler's lists may have the same.
        var kept: [(Diagnostic, String)] = []
        for one in problems {
            if let last = kept.last, (last.0.fileName, last.0.pos, last.0.end, last.0.code) == (one.0.fileName, one.0.pos, one.0.end, one.0.code), last.1 == one.1 { continue }
            kept.append(one)
        }
        return TemplateTypeReport(problems: kept.prefix(TemplateTypeReport.limit).map { found, message in
            .init(code: found.code, message: readable(message), path: found.fileName.map(readable), line: found.startPosition.map { $0.line + 1 },
                  column: found.startPosition.map { $0.character + 1 })
        }, total: kept.count)
    }

    private static func readable(_ text: String) -> String {
        text.replacingOccurrences(of: book + "/", with: "").replacingOccurrences(of: types + "/", with: "installed-types/")
    }
}
