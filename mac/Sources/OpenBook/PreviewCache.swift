import CryptoKit
import Foundation
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowPageChannel

/// Sheet previews kept between launches in the app's folder for caches, so a reopened book shows its artwork at once.
/// Each file is keyed by everything that can change its pixels: the book's content
/// (`PageBook.contentDigest`), the template hash, the engine, the build, the spread and
/// its index. One that no longer fits is shown until the sheet is drawn again. `IMAGEFLOW_PREVIEW_CACHE` moves the cache, and that of the compiled templates into it (tests use a temporary folder).
public struct PreviewCache: Sendable {
    /// The tests in the app draw smaller ones (ImageFlowApp.xctestplan): most of their time goes into the previews.
    public static let width = CheckMode.isOn ? CheckMode.environment["IMAGEFLOW_PREVIEW_WIDTH"].flatMap(Int.init) ?? fullWidth : fullWidth
    public static let fullWidth = 2400

    public struct Identity: Sendable {
        public let bookKey: String
        public let contentKey: String
        public let templateHash: String?
    }

    let engine: String

    /// `engine`: the name of what draws the previews, with its version.
    public init(engine: String) { self.engine = engine }

    var root: URL { Self.folder("previews", ofTests: "") }
    /// One of the app's folders for caches, or where a test wants it.
    public static func folder(_ name: String, ofTests testName: String) -> URL {
        if let override = CheckMode.environment["IMAGEFLOW_PREVIEW_CACHE"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true).appendingPathComponent(testName, isDirectory: true)
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "ImageFlow", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    func directory(_ identity: Identity) -> URL {
        root.appendingPathComponent(identity.bookKey, isDirectory: true)
    }

    /// The cache identity of a book. Not for the main thread.
    public func identity(of book: PageBook) -> Identity {
        let names: [String: Any] = ["title": book.title, "templateId": book.templateID, "templateVersion": book.templateVersion, "folder": book.folderName]
        return Identity(bookKey: Self.hash((try? JSONSerialization.data(withJSONObject: names, options: [.sortedKeys])) ?? Data()), contentKey: book.contentDigest, templateHash: book.template.hash)
    }

    public func url(index: Int, spread: String?, identity: Identity) -> URL {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        // v2: the CEF build's pictures are sRGB; v1's held the display's colour values. v3: a preview has with it where a drop can land (`SheetPlaces`).
        let parts: [String: Any] = [
            "format": "imageflow-preview-v3", "engine": engine, "build": build,
            "template": identity.templateHash ?? "none", "content": identity.contentKey,
            "index": index, "spread": spread ?? "", "width": Self.width,
        ]
        let key = Self.hash((try? JSONSerialization.data(withJSONObject: parts, options: [.sortedKeys])) ?? Data())
        return directory(identity).appendingPathComponent(Self.prefix(index, spread) + key + ".png")
    }
    /// What the names of all previews of one spread begin with, wherever in the book it was and however it looked.
    private static func prefix(_ index: Int, _ spread: String?) -> String {
        "sheet-" + hash(Data((spread ?? "\(index + 1)").utf8)).prefix(16) + "-"
    }
    /// The newest previews there are of these spreads, by their index, of the book as it was before.
    public func older(_ spreads: [(index: Int, spread: String?)], identity: Identity) -> [Int: URL] {
        let folder = directory(identity)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let found = files.filter { $0.pathExtension == "png" }.map { (url: $0, date: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
        return spreads.reduce(into: [:]) { older, sheet in
            let prefix = Self.prefix(sheet.index, sheet.spread)
            older[sheet.index] = found.filter { $0.url.lastPathComponent.hasPrefix(prefix) }.max { $0.date < $1.date }?.url
        }
    }

    public func isValid(_ url: URL) -> Bool {
        guard let size = PreviewImage.pngDimensions(at: url) else { return false }
        return abs(size.width - CGFloat(Self.width)) <= 1
    }

    /// Stores a preview and removes older ones of the same sheet.
    @discardableResult
    public func store(_ png: Data, places: SheetPlaces?, index: Int, spread: String?, identity: Identity) -> Bool {
        let folder = directory(identity)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = url(index: index, spread: spread, identity: identity)
            try png.write(to: file, options: .atomic)
            places?.keep(with: file)
            removeOthers(of: [file], in: folder)
            return true
        } catch {
            fputs("Preview cache write failed for sheet \(index + 1): \(error.localizedDescription)\n", stderr)
            return false
        }
    }

    /// Hard-links an already-written preview file into the cache (falling back to writing `png` across volumes),
    /// avoiding a second multi-megabyte atomic disk write and `fsync` per sheet. Safe because future preview writes
    /// replace `source` atomically with a new inode.
    @discardableResult
    public func linkOrStore(from source: URL, png: Data, places: SheetPlaces?, index: Int, spread: String?, identity: Identity) -> Bool {
        let folder = directory(identity)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = url(index: index, spread: spread, identity: identity)
            let manager = FileManager.default
            if manager.fileExists(atPath: file.path) { try? manager.removeItem(at: file) }
            do {
                try manager.linkItem(at: source, to: file)
            } catch {
                try png.write(to: file, options: .atomic)
            }
            places?.keep(with: file)
            removeOthers(of: [file], in: folder)
            return true
        } catch {
            fputs("Preview cache write failed for sheet \(index + 1): \(error.localizedDescription)\n", stderr)
            return false
        }
    }

    /// Removes the previews of the same spreads that show them as they were before.
    private func removeOthers(of files: [URL], in folder: URL) {
        // What a name begins with is as long for every spread.
        let length = Self.prefix(0, nil).count, names = Set(files.map(\.lastPathComponent)), prefixes = Set(names.map { $0.prefix(length) })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where prefixes.contains(name.prefix(length)) && name.hasSuffix(".png") && !names.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// The previews in these files, held so that they stay what they are when the window writes others in their place. Costs no more than a link for each.
    public struct Held: Sendable {
        fileprivate let files: [(index: Int, spread: String?, file: URL)], folder: URL
    }
    public func hold(_ files: [(index: Int, spread: String?, file: URL)]) -> Held {
        let folder = root.appendingPathComponent("held-" + UUID().uuidString, isDirectory: true)
        return Held(files: files.enumerated().compactMap { place, sheet in
            let held = folder.appendingPathComponent("\(place)")
            return (try? Self.materialize(sheet.file, at: held)) == nil ? nil : (sheet.index, sheet.spread, held)
        }, folder: folder)
    }
    /// Keeps them as previews of this book, those of them it lacks. Not for the main thread.
    public func keep(_ held: Held, identity: Identity?) {
        defer { try? FileManager.default.removeItem(at: held.folder) }
        guard let identity else { return }
        let folder = directory(identity)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var kept: [URL] = []
        for sheet in held.files {
            let place = url(index: sheet.index, spread: sheet.spread, identity: identity)
            if !isValid(place) {
                if isValid(sheet.file) { try? Self.materialize(sheet.file, at: place) }
                // The picture of a sheet that left the editor is as wide as it was on the display.
                else if let png = try? Data(contentsOf: sheet.file), let canonical = try? PreviewImage.png(png, pixelWidth: Self.width) {
                    try? canonical.write(to: place, options: .atomic)
                    SheetPlaces.kept(with: sheet.file)?.keep(with: place)
                }
            }
            if FileManager.default.fileExists(atPath: place.path) { kept.append(place) }
        }
        removeOthers(of: kept, in: folder)
    }

    /// Removes the book's cached previews that none of `expected` names.
    public func prune(_ identity: Identity, keeping expected: [URL]) {
        let folder = directory(identity), manager = FileManager.default
        // What an app that ended too early held.
        for name in (try? manager.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix("held-") {
            let held = root.appendingPathComponent(name), made = (try? manager.attributesOfItem(atPath: held.path))?[.modificationDate] as? Date
            if let made, made.timeIntervalSinceNow < -3600 { try? manager.removeItem(at: held) }
        }
        let keep = Set(expected.map(\.lastPathComponent))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix("sheet-") && name.hasSuffix(".png") && !keep.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Hard-links (or copies) a cached preview to where the canvas reads it.
    public static func materialize(_ source: URL, at destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
        do { try manager.linkItem(at: source, to: destination) } catch {
            try Data(contentsOf: source).write(to: destination, options: .atomic)
            SheetPlaces.kept(with: source)?.keep(with: destination)
        }
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
