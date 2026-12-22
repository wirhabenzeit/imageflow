/// What a command may have to know of a photo's original that the book does not say, for `replace_source`. The core reads no
/// pictures: whoever has opened the original passes it in (`photo` in the options of `applyProjectCommands`).
public struct PhotoOriginal: Equatable, Sendable {
    /// In pixels, upright, the way the page shows it.
    public let width: Int, height: Int
    /// The caption the photo has by itself, in Apple Photos for example, which shows while the book saves none.
    public let caption: String?
    public init(width: Int, height: Int, caption: String? = nil) { self.width = width; self.height = height; self.caption = caption }
}
