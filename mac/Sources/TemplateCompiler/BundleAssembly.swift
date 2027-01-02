import CryptoKit
import Foundation
import ImageFlowTemplateBundles

/// What esbuild says about a bundle (its `metafile`), as far as it is used.
struct Metafile: Decodable {
    struct Input: Decodable { struct Import: Decodable { var path: String }; var imports: [Import] }
    struct Output: Decodable { struct Part: Decodable {}; var inputs: [String: Part] }
    var inputs: [String: Input]
    var outputs: [String: Output]
}

/// The bundle a book is shown from: what the bundler wrote, and the rest of the template's `assets/`.
struct BundleAssembly {
    /// The files that become files of the bundle when something imports them.
    static let assetTypes = [".jpg", ".jpeg", ".png", ".svg", ".webp", ".woff2", ".woff", ".ttf", ".otf"]

    let template: any TemplateFiles
    let resolver: TemplateResolver

    func bundle(outputs: [String: Data], metafile: Metafile) -> TemplateBundle {
        var files = outputs, urls: [String: String] = [:]
        for (output, made) in metafile.outputs where made.inputs.count == 1 {
            let input = made.inputs.first!.key, name = baseName(output)
            if input.hasPrefix("assets/"), name.hasPrefix("asset-") { urls[input] = name }
        }
        for path in extraAssets() where urls[path] == nil {
            guard let bytes = template.contents(path) else { continue }
            let name = "asset-extra-\(urls.count)" + pathExtension(path)
            files[name] = bytes
            urls[path] = name
        }
        return TemplateBundle(files: files, urls: urls, pictureScopes: pictureScopes(metafile),
                              warnings: SavedDependencies.warning(template, resolver.dependencies).map { [$0] } ?? [])
    }

    /// What `assets/` holds besides, for templates that make its URLs themselves. The names count these files, so the order
    /// is that in which Node lists a folder tree: a folder's names in the order of their bytes, then its last folder first.
    private func extraAssets() -> [String] {
        let known = Set(Self.assetTypes + [".js", ".css"])
        var files: [String: [String]] = [:], folders: [String: Set<String>] = [:]
        for path in template.paths where path.hasPrefix("assets/") {
            var folder = parent(path)
            files[folder, default: []].append(path)
            while folder != "assets" { folders[parent(folder), default: []].insert(folder); folder = parent(folder) }
        }
        var found: [String] = [], open = ["assets"]
        while let folder = open.popLast() {
            found += (files[folder] ?? []).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.filter { known.contains(pathExtension($0).lowercased()) }
            open += (folders[folder] ?? []).sorted { baseName($0).utf8.lexicographicallyPrecedes(baseName($1).utf8) }
        }
        return found
    }

    /// A hash of each file that imports `imageflow` and of all it imports, styles left out.
    private func pictureScopes(_ metafile: Metafile) -> [String: String] {
        let inputs = metafile.inputs
        var hashes: [String: String] = [:]
        func hash(_ input: String) -> String {
            if let known = hashes[input] { return known }
            let package = "imageflow-vendor:"
            let bytes = input.hasPrefix(package) ? resolver.dependencies?.source(String(input.dropFirst(package.count))).map { Data($0.utf8) } : template.contents(input)
            let hash = hexadecimal(SHA256.hash(data: bytes ?? Data("\0missing".utf8)))
            hashes[input] = hash
            return hash
        }
        var scopes: [String: String] = [:]
        for (input, about) in inputs where about.imports.contains(where: { $0.path == "imageflow-host:" + HostModules.scopedPrefix + input }) {
            var reached: Set<String> = [], open = [input]
            while let path = open.popLast() {
                guard !path.hasSuffix(".css"), !path.hasPrefix("imageflow-host:"), let about = inputs[path], reached.insert(path).inserted else { continue }
                open += about.imports.map(\.path)
            }
            var scope = SHA256()
            scope.update(data: Data("imageflow-picture-scope-1\n".utf8))
            for path in reached.sorted(by: utf16Precedes) { scope.update(data: Data(("[" + javaScriptString(path) + "," + javaScriptString(hash(path)) + "]\n").utf8)) }
            scopes[input] = hexadecimal(scope.finalize())
        }
        return scopes
    }
}

func parent(_ path: String) -> String { path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }
func baseName(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }
/// With its dot, as written; empty for a name that only starts with one.
func pathExtension(_ path: String) -> String {
    let name = baseName(path)
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
    return String(name[dot...])
}
