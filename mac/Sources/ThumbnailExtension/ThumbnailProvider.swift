import QuickLookThumbnailing

/// What the Finder, Spotlight and Quick Look ask for the thumbnail of a book. They start this extension on their own, without the app, in a sandbox in which it may read that book.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest, _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void) {
        guard let thumbnail = BookThumbnailRenderer(book: request.fileURL, fitting: request.maximumSize, minimum: request.minimumSize, scale: request.scale) else {
            // The Finder then shows the icon of the document.
            return handler(nil, CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: request.fileURL]))
        }
        // The context has the scale of the request already.
        handler(QLThumbnailReply(contextSize: thumbnail.size) { context in
            thumbnail.draw(in: context)
            return true
        }, nil)
    }
}
