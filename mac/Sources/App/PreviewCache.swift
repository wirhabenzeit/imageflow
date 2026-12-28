import AppKit
import CryptoKit
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowPageChannel

/// Sheet previews kept between launches in ~/Library/Caches, so a reopened book shows its artwork at once.
/// Each file is keyed by everything that can change its pixels: the book's content (from its
/// summary, without IDs and history), the template hash, the engine, the build, the spread and
/// its index. One that no longer fits is shown until the sheet is drawn again. `IMAGEFLOW_PREVIEW_CACHE` moves the cache, and that of the compiled templates into it (tests use a temporary folder).
struct PreviewCache: Sendable {
    static let width = 2400

    struct Identity: Sendable {
        let bookKey: String
        let contentKey: String
        let templateHash: String?
    }

    let engine: String

    var root: URL { Self.folder("previews", ofTests: "") }
    /// One of the app's folders in ~/Library/Caches, or where a test wants it.
    static func folder(_ name: String, ofTests testName: String) -> URL {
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

    /// Derives the cache identity from the summary of the book, or nil if there is none. Not for the main thread.
    func identity(_ read: () async throws -> [String: Any]) async -> Identity? {
        do {
            let summary = try await read()
            let project = summary["project"] as? [String: Any] ?? [:]
            let template = project["template"] as? [String: Any] ?? [:]
            let book: [String: Any] = [
                "title": project["title"] as? String ?? "",
                "templateId": template["id"] as? String ?? "",
                "templateVersion": template["version"] as? String ?? "",
                "folder": summary["folder"] as? String ?? "",
            ]
            return Identity(bookKey: Self.hash(try JSONSerialization.data(withJSONObject: book, options: [.sortedKeys])),
                            contentKey: Self.hash(try Self.stableContent(summary)),
                            templateHash: summary["templateHash"] as? String)
        } catch {
            fputs("Preview cache unavailable: \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    func url(index: Int, spread: String?, identity: Identity) -> URL {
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
    func older(_ spreads: [(index: Int, spread: String?)], identity: Identity) -> [Int: URL] {
        let folder = directory(identity)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let found = files.filter { $0.pathExtension == "png" }.map { (url: $0, date: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
        return spreads.reduce(into: [:]) { older, sheet in
            let prefix = Self.prefix(sheet.index, sheet.spread)
            older[sheet.index] = found.filter { $0.url.lastPathComponent.hasPrefix(prefix) }.max { $0.date < $1.date }?.url
        }
    }

    func isValid(_ url: URL) -> Bool {
        let item = SheetItem(url: url)
        return item.isReadable && abs(item.pixelSize.width - CGFloat(Self.width)) <= 1
    }

    /// Stores a preview and removes older ones of the same sheet.
    @discardableResult
    func store(_ png: Data, places: SheetPlaces?, index: Int, spread: String?, identity: Identity) -> Bool {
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
    func linkOrStore(from source: URL, png: Data, places: SheetPlaces?, index: Int, spread: String?, identity: Identity) -> Bool {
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
    struct Held {
        fileprivate let files: [(index: Int, spread: String?, file: URL)], folder: URL
    }
    func hold(_ files: [(index: Int, spread: String?, file: URL)]) -> Held {
        let folder = root.appendingPathComponent("held-" + UUID().uuidString, isDirectory: true)
        return Held(files: files.enumerated().compactMap { place, sheet in
            let held = folder.appendingPathComponent("\(place)")
            return (try? Self.materialize(sheet.file, at: held)) == nil ? nil : (sheet.index, sheet.spread, held)
        }, folder: folder)
    }
    /// Keeps them as previews of this book, those of them it lacks. Not for the main thread.
    func keep(_ held: Held, identity: Identity?) {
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
    func prune(_ identity: Identity, keeping expected: [URL]) {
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
    static func materialize(_ source: URL, at destination: URL) throws {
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

    /// Everything in the summary that can change rendered pixels.
    private static func stableContent(_ summary: [String: Any]) throws -> Data {
        var stable = summary
        for key in ["id", "handle", "history", "viewKey", "photos", "folder", "photoRevisions", "followed", "looks"] {
            stable.removeValue(forKey: key)
        }
        // The sites the template may reach change its pictures (a map draws its tiles or not), so previews drawn before the
        // user trusted the book are not the ones to show after.
        stable["network"] = ((summary["network"] as? [String]) ?? []).sorted()
        if let sources = stable["sources"] as? [String: Any] {
            var normalized: [String: Any] = [:]
            for (key, raw) in sources {
                guard let status = raw as? [String: Any] else { continue }
                normalized[key] = status.filter {
                    ["key", "kind", "id", "name", "path", "linked", "state", "digest", "problem"].contains($0.key)
                }
            }
            stable["sources"] = normalized
        }
        return try JSONSerialization.data(withJSONObject: stable, options: [.sortedKeys])
    }
}

/// The addresses at which a sheet is drawn.
enum RenderURL {
    /// The drawing that a sheet's address names.
    static func revision(_ string: String) -> String? {
        guard let url = URL(string: string), let range = url.path.range(of: "/render/") else { return nil }
        return url.path[range.upperBound...].split(separator: "/").first.map(String.init)
    }
    static func spread(_ string: String) -> String? {
        URLComponents(string: string)?.queryItems?.first { $0.name == "spread" }?.value
    }
}
