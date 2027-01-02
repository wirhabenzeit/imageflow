import Foundation

/// The pages that the build puts into the app (mac/web/build.mjs): a document for each, what they load in `assets`, and `pages.json`, which says for each page what that is.
public enum BuiltPage: String, CaseIterable, Sendable {
    /// The sheet that is edited (mac/web/editor.tsx).
    case editor
    /// The one that presents a book (mac/web/presentation.tsx).
    case presentation
    /// The one that draws sheets, and the only one that runs the code of a template (mac/web/render.ts).
    case render

    var document: String { rawValue + ".html" }

    private struct Manifest: Decodable {
        struct Page: Decodable { let document: String, files: [String] }
        let pages: [String: Page]
    }
    /// What `folder` lacks of what the build made, for whoever built the app; nil if every page is whole. Not for the main thread.
    public static func problem(in folder: URL) -> String? {
        let missing: String
        if let data = try? Data(contentsOf: folder.appendingPathComponent("pages.json")), let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
            let gap = allCases.lazy.compactMap { page -> String? in
                guard let built = manifest.pages[page.rawValue], built.document == page.document, !built.files.isEmpty else { return "the page “\(page.rawValue)”" }
                return ([built.document] + built.files).first { PageAnswer.file(folder.appendingPathComponent($0)) == nil }
            }.first
            guard let gap else { return nil }
            missing = gap
        } else { missing = "its pages" }
        return "ImageFlow is not built completely: it lacks \(missing). Run `npm ci` and then `bash mac/build.sh`."
    }
}
