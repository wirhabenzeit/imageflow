import CryptoKit
import Foundation

/// A bundle as one file, which is how the cache keeps it and how whoever runs the template takes it (`DeclarationsPage`, and `readTemplateBundle` in mac/service/follower.ts):
/// a line with the SHA-256 of all that follows, a line of JSON that says what is in it, and the bytes of the files one after the other.
extension TemplateBundle {
    private struct Contents: Codable {
        struct File: Codable { var name: String; var size: Int }
        /// Of the template it was made from; nil for one with links.
        var templateHash: String?
        var files: [File]
        var urls: [String: String]
        var pictureScopes: [String: String]
        var warnings: [String]
    }

    func encoded(templateHash: String?) throws -> Data {
        let files = self.files.sorted { utf16Precedes($0.key, $1.key) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var body = try encoder.encode(Contents(templateHash: templateHash, files: files.map { .init(name: $0.key, size: $0.value.count) }, urls: urls,
                                               pictureScopes: pictureScopes, warnings: warnings))
        body.append(newline)
        for (_, bytes) in files { body.append(bytes) }
        return Data((hexadecimal(SHA256.hash(data: body)) + "\n").utf8) + body
    }

    /// Nil for anything but a whole file.
    public init?(encoded data: Data) {
        guard Self.isWhole(data) else { return nil }
        let body = data.dropFirst(digestLength + 1)
        guard let end = body.firstIndex(of: newline), let contents = try? JSONDecoder().decode(Contents.self, from: Data(body[..<end])) else { return nil }
        self.init(files: [:], urls: contents.urls, pictureScopes: contents.pictureScopes, warnings: contents.warnings)
        var at = end + 1
        for file in contents.files {
            guard file.size >= 0, data.endIndex - at >= file.size else { return nil }
            files[file.name] = Data(data[at..<at + file.size])
            at += file.size
        }
    }

    /// The hash of the template that the bundle in this file was made from; nil for one with links.
    public static func templateHash(of file: URL) -> String? { (try? Data(contentsOf: file, options: .mappedIfSafe)).flatMap(templateHash(encoded:)) }
    /// Of the template that this file was made from; nil for one with links.
    public static func templateHash(encoded data: Data) -> String? {
        guard data.count > digestLength else { return nil }
        let body = data.dropFirst(digestLength + 1)
        guard let end = body.firstIndex(of: newline) else { return nil }
        return (try? JSONDecoder().decode(Contents.self, from: Data(body[..<end])))?.templateHash
    }

    static func isWhole(_ data: Data) -> Bool {
        guard data.count > digestLength, data[data.startIndex + digestLength] == newline else { return false }
        return data.prefix(digestLength).elementsEqual(hexadecimal(SHA256.hash(data: data.dropFirst(digestLength + 1))).utf8)
    }
}
private let digestLength = 64, newline = UInt8(ascii: "\n")

/// Bundles that were made before, in a folder that may be emptied at any time. Books with the same template share them, also between processes: a file has
/// its name only once it is whole, and is never written again.
public struct TemplateBundleCache: Sendable {
    public let folder: URL
    /// In bytes. What was used last stays, and always the newest.
    public let limit: Int

    public init(folder: URL, limit: Int = 256 << 20) { (self.folder, self.limit) = (folder, limit) }

    /// `maker` is `TemplateCompiler.fingerprint`, or `TemplateTypeChecker.fingerprint` for a report.
    private func file(_ templateHash: String, _ maker: String, _ kind: Kind = .bundle) -> URL {
        folder.appendingPathComponent(hexadecimal(SHA256.hash(data: Data((templateHash + "\n" + maker).utf8))) + "." + kind.rawValue)
    }
    private enum Kind: String, CaseIterable { case bundle = "templatebundle", types = "templatetypes" }

    /// The bundle of this template by this compiler. One that is not whole is removed.
    public func bundle(templateHash: String, compiler: String) -> URL? {
        let file = file(templateHash, compiler)
        return whole(file) == nil ? nil : file
    }

    private func whole(_ file: URL) -> Data? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard TemplateBundle.isWhole(data) else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    /// What this checker said of this template. The file is a line with the SHA-256 of the rest, and the report as JSON.
    public func types(templateHash: String, checker: String) -> TemplateTypeReport? {
        whole(file(templateHash, checker, .types)).flatMap { try? JSONDecoder().decode(TemplateTypeReport.self, from: $0.dropFirst(digestLength + 1)) }
    }
    public func store(_ report: TemplateTypeReport, templateHash: String, checker: String) throws {
        let body = try JSONEncoder().encode(report)
        try write(Data((hexadecimal(SHA256.hash(data: body)) + "\n").utf8) + body, to: file(templateHash, checker, .types))
    }

    /// Without a hash nothing can find the bundle again; it is only kept for whoever is handed the file.
    public func store(_ bundle: TemplateBundle, templateHash: String?, compiler: String) throws -> URL {
        let data = try bundle.encoded(templateHash: templateHash)
        let file = file(templateHash ?? "without a hash " + String(decoding: data.prefix(digestLength), as: UTF8.self), compiler)
        try write(data, to: file)
        return file
    }

    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = folder.appendingPathComponent(UUID().uuidString + ".tmp")
        do {
            try data.write(to: staged, options: .withoutOverwriting)
            guard rename(staged.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        trim(keeping: file)
    }

    private func trim(keeping newest: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).compactMap { file -> (url: URL, size: Int, used: Date)? in
            guard let about = try? file.resourceValues(forKeys: keys), let size = about.fileSize, let used = about.contentModificationDate else { return nil }
            return (file, size, used)
        }
        // What a process left that ended while it wrote.
        for one in files where one.url.pathExtension == "tmp" && one.used < Date(timeIntervalSinceNow: -3600) { try? FileManager.default.removeItem(at: one.url) }
        let isNewest = { (file: URL) in file.lastPathComponent == newest.lastPathComponent }
        var room = limit
        for one in files.filter({ Kind(rawValue: $0.url.pathExtension) != nil }).sorted(by: { isNewest($0.url) || !isNewest($1.url) && $0.used > $1.used }) {
            room -= one.size
            if room < 0, !isNewest(one.url) { try? FileManager.default.removeItem(at: one.url) }
        }
    }
}
