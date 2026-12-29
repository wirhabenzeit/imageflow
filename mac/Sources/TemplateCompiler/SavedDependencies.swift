import CryptoKit
import Foundation

/// `template/vendor/manifest.json`: the packages a template imports, bundled when its dependencies were last rebuilt
/// (desktop/dependencies.ts). A package that is not in it cannot be imported.
struct SavedDependencies: Sendable {
    struct Module: Decodable { var js, css: String?; var exports: [String] }
    var lockfile: String
    var modules: [String: Module]
    var untyped: [String]

    /// Nil for a template without packages.
    init?(_ template: any TemplateFiles) throws {
        guard let source = template.contents("vendor/manifest.json") else { return nil }
        guard let read = try? JSONDecoder().decode(Manifest.self, from: source), read.version == 1 else {
            throw TemplateCompileError("template/vendor/manifest.json is invalid. Rebuild the template dependencies.")
        }
        (lockfile, modules, untyped) = (read.lockfile, read.modules, read.untyped)
    }

    private struct Manifest: Decodable {
        var version: Int
        var lockfile: String
        var packages: [String: String]
        var modules: [String: Module]
        var untyped: [String]
        var types: [String: String]?
        var licenses: [String: String]
        var licenseNames: [String: String]?
    }

    /// The module an import of a package resolves to: its saved script and styles.
    func source(_ specifier: String) -> String? {
        guard let module = modules[specifier] else { return nil }
        var lines: [String] = []
        if let css = module.css, !css.isEmpty { lines.append("import " + javaScriptString("./vendor/" + css) + ";") }
        if let js = module.js, !js.isEmpty {
            let from = javaScriptString("./vendor/" + js)
            lines.append("export * from " + from + ";")
            if module.exports.contains("default") { lines.append("export { default } from " + from + ";") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static let rebuild = "ebuild the dependencies with the rebuild_dependencies agent tool or Book → Template → Rebuild Template Dependencies."

    static func missing(_ specifier: String) -> String {
        "The template imports " + specifier + ", which is not in its saved dependency bundle (template/vendor/manifest.json). Add it to template/package.json, then r" + rebuild
    }

    /// A warning when the saved bundle no longer is what `package.json` and its lockfile say; the book keeps using it.
    static func warning(_ template: any TemplateFiles, _ saved: SavedDependencies?) -> String? {
        var parts: [String] = []
        if template.contents("package.json") != nil {
            let lock = template.contents("package-lock.json").map { hexadecimal(SHA256.hash(data: $0)) }
            if saved == nil {
                parts.append("The template has a package.json but no saved dependency bundle. R" + rebuild)
            } else if let saved, let lock, lock != saved.lockfile {
                parts.append("template/package-lock.json changed since the dependency bundle was saved; the book still uses the saved bundle. R" + rebuild)
            } else if let saved, !saved.untyped.isEmpty {
                parts.append("These template dependencies have no type declarations, so the type check treats them as any: " + saved.untyped.joined(separator: ", ")
                    + ". Add their @types packages to package.json and rebuild the dependencies.")
            }
        }
        if template.leftOut.contains("node_modules/") {
            parts.append("template/node_modules is not used: the book renders the saved bundle in template/vendor/, and ImageFlow installs packages outside the book when it rebuilds them. Delete the folder to make the book smaller.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
