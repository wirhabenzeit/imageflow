import Foundation
import ImageFlowTemplateCompiler

/// The compiled template of a book as its pages load it. Books that follow one another have the same one.
public final class PageTemplate: Sendable {
    public let bundle: TemplateBundle
    /// Of the template it was made from; nil for one with links.
    public let hash: String?
    /// What each font can set, by its file: sorted, merged ranges of code points.
    let fonts: [(file: String, ranges: [ClosedRange<UInt32>])]
    /// The PostScript names of the fonts, which a printed book may have.
    public let fontNames: Set<String>

    public init(_ bundle: TemplateBundle, hash: String?) {
        (self.bundle, self.hash) = (bundle, hash)
        let files = bundle.files.filter { FontFile.isFont($0.key) }.sorted { $0.key < $1.key }.map { ($0.key, FontFile($0.value)) }
        fonts = files.compactMap { name, font in font.coverage().map { (name, $0) } }
        fontNames = files.reduce(into: []) { $0.formUnion($1.1.postScriptNames()) }
    }
    /// `file`: the compiled template (`BookTemplate.Outcome.bundle`). Not for the main thread. Nil when it is no whole bundle.
    public convenience init?(file: URL) {
        guard let data = try? Data(contentsOf: file), let bundle = TemplateBundle(encoded: data) else { return nil }
        self.init(bundle, hash: TemplateBundle.templateHash(encoded: data))
    }
}
