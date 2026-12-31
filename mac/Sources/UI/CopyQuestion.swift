/// What the app asks before Copy into Book, and which assets it would take (`confirmCopy` of desktop/main.ts).
public struct CopyQuestion: Sendable {
    /// What is not in the book yet.
    public let keys: [String]
    /// nil only where there is nothing to copy. What cannot be copied now the copying says.
    public let words: (message: String, detail: String)?

    public init(_ assets: [AssetItem], on platform: PlatformCapabilities = .current) {
        let copied = assets.filter { !$0.isInBook }
        keys = copied.map(\.id.text)
        guard !copied.isEmpty else { words = nil; return }
        let isOne = copied.count == 1, lightroom = copied.filter { $0.provider == .lightroom }.count, photos = copied.filter { $0.provider == .photos }.count, files = copied.count - lightroom - photos
        let origins = [lightroom > 0 ? "Lightroom Classic" : nil, photos > 0 ? "Photos" : nil, files == 0 ? nil : isOne ? "its original file" : "their original files"].compactMap { $0 }
        let named = origins.count > 1 ? origins.dropLast().joined(separator: ", ") + " or " + origins[origins.count - 1] : origins[0]
        var detail = (isOne ? "It no longer follows " : "They no longer follow ") + named + ": later edits there won’t reach the book. The book grows by the size of the originals."
        if lightroom > 0 { detail += " Lightroom renders " + (lightroom == 1 ? "the photo" : "each photo") + " at full size first, which can take a while." }
        if photos > 0 { detail += " Photos hands over " + (photos == 1 ? "the photo" : "each photo") + " at full size first, downloading it from iCloud where needed." }
        // The book copies its own copy of these then, which it keeps of a linked text or file but not of a photo.
        let away = copied.filter { !$0.isAvailable && $0.provider == .linked && $0.kind != .photo }.map { "“" + Self.name(of: $0) + "”" }
        if away.count == 1 { detail += " The original of " + away[0] + " is not on " + platform.deviceName + ": the book’s own copy of it is used, which may be older." }
        if away.count > 1 { detail += " The originals of " + away.joined(separator: ", ") + " are not on " + platform.deviceName + ": the book’s own copies of them are used, which may be older." }
        words = ("Copy " + (isOne ? "“" + Self.name(of: copied[0]) + "”" : "\(copied.count) " + (files > 0 ? "assets" : "photos")) + " into the book?", detail + " Undo does not take this back.")
    }
    /// A text is meant by its file here, not by its heading.
    private static func name(of asset: AssetItem) -> String { asset.kind == .text ? asset.fileName : asset.name }
}
