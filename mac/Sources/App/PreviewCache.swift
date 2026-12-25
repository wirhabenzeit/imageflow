import AppKit
import CryptoKit

/// Sheet previews kept between launches in ~/Library/Caches, so a reopened book shows its artwork at once.
/// Each file is keyed by everything that can change its pixels: the book's content (from the document service's
/// summary, without per-launch IDs, ports and history), the template hash, the engine, the build, the spread and
/// its index. `IMAGEFLOW_PREVIEW_CACHE` moves the cache, and that of the compiled templates into it (tests use a temporary folder).
struct PreviewCache {
    static let width = 2400

    struct Identity {
        let bookKey: String
        let contentKey: String
        let templateHash: String?
    }

    let engine: String

    var root: URL { Self.folder("previews", ofTests: "") }
    /// One of the app's folders in ~/Library/Caches, or where a test wants it.
    static func folder(_ name: String, ofTests testName: String) -> URL {
        if let override = ProcessInfo.processInfo.environment["IMAGEFLOW_PREVIEW_CACHE"], !override.isEmpty {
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
        // v2: the CEF build's pictures are sRGB; v1's held the display's colour values.
        let parts: [String: Any] = [
            "format": "imageflow-preview-v2", "engine": engine, "build": build,
            "template": identity.templateHash ?? "none", "content": identity.contentKey,
            "index": index, "spread": spread ?? "", "width": Self.width,
        ]
        let key = Self.hash((try? JSONSerialization.data(withJSONObject: parts, options: [.sortedKeys])) ?? Data())
        return directory(identity).appendingPathComponent(String(format: "sheet-%03d-", index + 1) + key + ".png")
    }

    func isValid(_ url: URL) -> Bool {
        let item = SheetItem(url: url)
        return item.isReadable && abs(item.pixelSize.width - CGFloat(Self.width)) <= 1
    }

    /// Stores a preview and removes older ones of the same sheet.
    @discardableResult
    func store(_ png: Data, index: Int, spread: String?, identity: Identity) -> Bool {
        let folder = directory(identity)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = url(index: index, spread: spread, identity: identity)
            try png.write(to: file, options: .atomic)
            let prefix = String(format: "sheet-%03d-", index + 1)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.hasPrefix(prefix) && name.hasSuffix(".png") && name != file.lastPathComponent {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
            return true
        } catch {
            fputs("Preview cache write failed for sheet \(index + 1): \(error.localizedDescription)\n", stderr)
            return false
        }
    }

    /// Removes the book's cached previews that none of `expected` names.
    func prune(_ identity: Identity, keeping expected: [URL]) {
        let folder = directory(identity)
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

    /// The book summary, from the document service.
    static func summary(base: URL) async throws -> [String: Any] {
        guard let secret = ServiceURL.secret(base),
              let url = URL(string: base.absoluteString + "__imageflow/bridge/currentProject") else {
            throw EditorError("The document service URL has no session.")
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue(secret, forHTTPHeaderField: "x-imageflow-secret")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = Data("{\"args\":[]}".utf8)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = (root["result"] as? [String: Any])?["value"] as? [String: Any] else {
            throw EditorError("Could not read the book summary.")
        }
        return value
    }
}
