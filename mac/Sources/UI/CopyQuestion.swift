/// What the app asks before Copy into Book, and which assets it would take (`confirmCopy` of desktop/main.ts).
public struct CopyQuestion: Sendable {
    /// An asset, and where its original is: "package" for one in the book's folder.
    public struct Asset: Equatable, Sendable {
        public let key: String, name: String, provider: String?, isAvailable: Bool
        public init(key: String, name: String, provider: String?, isAvailable: Bool) { (self.key, self.name, self.provider, self.isAvailable) = (key, name, provider, isAvailable) }
        /// The book copies its own copy of it then, which it keeps of a linked text or file but not of a photo.
        var isOfBook: Bool { !isAvailable && provider == "linked" && !key.hasPrefix("photo:") }
        var isOutside: Bool { (provider ?? "package") != "package" }
    }
    /// What is not in the book yet.
    public let keys: [String]
    /// nil only where there is nothing to copy. What cannot be copied now the copying says.
    public let words: (message: String, detail: String)?

    public init(_ assets: [Asset], on platform: PlatformCapabilities = .current) {
        let copied = assets.filter(\.isOutside)
        keys = copied.map(\.key)
        guard !copied.isEmpty else { words = nil; return }
        let isOne = copied.count == 1, lightroom = copied.filter { $0.provider == "lightroom" }.count, photos = copied.filter { $0.provider == "photos" }.count, files = copied.count - lightroom - photos
        let origins = [lightroom > 0 ? "Lightroom Classic" : nil, photos > 0 ? "Photos" : nil, files == 0 ? nil : isOne ? "its original file" : "their original files"].compactMap { $0 }
        let named = origins.count > 1 ? origins.dropLast().joined(separator: ", ") + " or " + origins[origins.count - 1] : origins[0]
        var detail = (isOne ? "It no longer follows " : "They no longer follow ") + named + ": later edits there won’t reach the book. The book grows by the size of the originals."
        if lightroom > 0 { detail += " Lightroom renders " + (lightroom == 1 ? "the photo" : "each photo") + " at full size first, which can take a while." }
        if photos > 0 { detail += " Photos hands over " + (photos == 1 ? "the photo" : "each photo") + " at full size first, downloading it from iCloud where needed." }
        let away = copied.filter(\.isOfBook).map { "“" + $0.name + "”" }
        if away.count == 1 { detail += " The original of " + away[0] + " is not on " + platform.deviceName + ": the book’s own copy of it is used, which may be older." }
        if away.count > 1 { detail += " The originals of " + away.joined(separator: ", ") + " are not on " + platform.deviceName + ": the book’s own copies of them are used, which may be older." }
        words = ("Copy " + (isOne ? "“" + copied[0].name + "”" : "\(copied.count) " + (files > 0 ? "assets" : "photos")) + " into the book?", detail + " Undo does not take this back.")
    }
}
