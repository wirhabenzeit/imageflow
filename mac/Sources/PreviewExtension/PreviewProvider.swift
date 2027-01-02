import QuickLookUI

/// What Quick Look asks for the pages of a book: the Finder's space bar and its preview column, Spotlight, Mail. It starts this extension on its own, without the app, in a sandbox in which it may read that book
/// and the previews that the app keeps (mac/entitlements/preview-extension.plist).
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply { try Self.reply(for: request.fileURL, previews: Self.previews) }

    static func reply(for book: URL, previews: URL?) throws -> QLPreviewReply {
        // Quick Look then shows the icon of the document with what the Finder knows of it.
        guard let pages = BookPages(book: book, previews: previews) else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: book]) }
        let reply = QLPreviewReply(dataOfContentType: .pdf, contentSize: pages.size) { _ in pages.pdf() }
        reply.title = pages.title
        return reply
    }

    /// Where the app that this extension is part of keeps its previews. The home folder that Foundation names is the one of the sandbox.
    static var previews: URL? {
        guard let id = Bundle.main.bundleIdentifier, id.hasSuffix(".preview"), let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: home), isDirectory: true).appendingPathComponent("Library/Caches/\(id.dropLast(".preview".count))/previews", isDirectory: true)
    }
}
