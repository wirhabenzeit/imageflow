import QuickLookThumbnailing

/// What the Finder, Spotlight and Quick Look ask for the thumbnail of a book. They start this extension on their own, without the app, in a sandbox in which it may read that book.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest, _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void) {
        let (reply, error) = Self.reply(for: request.fileURL, maximumSize: request.maximumSize, minimumSize: request.minimumSize, scale: request.scale)
        handler(reply, error)
    }

    static func reply(for fileURL: URL, maximumSize: CGSize, minimumSize: CGSize, scale: CGFloat) -> (QLThumbnailReply?, (any Error)?) {
        guard let thumbnail = BookThumbnailRenderer(book: fileURL, fitting: maximumSize, minimum: minimumSize, scale: scale) else {
            // The Finder then shows the icon of the document.
            return (nil, CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: fileURL]))
        }
        // The context has the scale of the request already.
        return (QLThumbnailReply(contextSize: thumbnail.size) { context in
            thumbnail.draw(in: context)
            return true
        }, nil)
    }
}
