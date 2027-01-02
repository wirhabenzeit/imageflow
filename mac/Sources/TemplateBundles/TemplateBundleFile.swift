import CryptoKit
import Foundation

/// A bundle as one file, which is how the cache keeps it and how whoever runs the template takes it (`DeclarationsPage`):
/// a line with the SHA-256 of all that follows, a line of JSON that says what is in it, and the bytes of the files one after the other.
extension TemplateBundle {
    private struct Contents: Codable {
        struct File: Codable { var name: String; var size: Int }
        /// Of the template it was made from; nil for one with links.
        var templateHash: String?
        /// The SHA-256 of `TemplateCompiler.fingerprint` of who made it; nil in files of earlier apps.
        var compiler: String?
        var files: [File]
        var urls: [String: String]
        var pictureScopes: [String: String]
        var warnings: [String]
    }

    func encoded(templateHash: String?, compiler: String? = nil) throws -> Data {
        let files = self.files.sorted { utf16Precedes($0.key, $1.key) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var body = try encoder.encode(Contents(templateHash: templateHash, compiler: compiler.map(Self.mark(of:)), files: files.map { .init(name: $0.key, size: $0.value.count) }, urls: urls,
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
    public static func templateHash(encoded data: Data) -> String? { contents(of: data)?.templateHash }
    private static func contents(of data: Data) -> Contents? {
        guard data.count > digestLength else { return nil }
        let body = data.dropFirst(digestLength + 1)
        guard let end = body.firstIndex(of: newline) else { return nil }
        return try? JSONDecoder().decode(Contents.self, from: Data(body[..<end]))
    }
    private static func mark(of fingerprint: String) -> String { hexadecimal(SHA256.hash(data: Data(fingerprint.utf8))) }

    /// Whether this is a whole bundle of just this template, and made by this compiler, if one is named.
    static func isBundle(_ data: Data, of templateHash: String, compiler: String?) -> Bool {
        guard isWhole(data), let contents = contents(of: data), contents.templateHash == templateHash else { return false }
        return compiler.map { contents.compiler == mark(of: $0) } ?? true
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

    /// Instead of a fingerprint, for the bundle that came from elsewhere, whoever made it.
    private static let elsewhere = "from elsewhere"
    /// The bundle of this template that was made on another device. `compiler`: only one by this compiler; nil for any.
    fileprivate func received(templateHash: String, compiler: String?) -> URL? {
        let file = file(templateHash, Self.elsewhere)
        return whole(file).map { TemplateBundle.isBundle($0, of: templateHash, compiler: compiler) } == true ? file : nil
    }
    fileprivate func holds(templateHash: String, compiler: String?) -> Bool {
        [compiler, Self.elsewhere].contains { maker in maker.map { FileManager.default.fileExists(atPath: file(templateHash, $0).path) } ?? false }
    }
    fileprivate func receive(_ encoded: Data, templateHash: String) throws { try write(encoded, to: file(templateHash, Self.elsewhere)) }

    /// Without a hash nothing can find the bundle again; it is only kept for whoever is handed the file.
    public func store(_ bundle: TemplateBundle, templateHash: String?, compiler: String) throws -> URL {
        let data = try bundle.encoded(templateHash: templateHash, compiler: compiler)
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

/// Compiled templates that need no compiler here: those that came with the app, and those that sync brought into the cache. With them an iPad shows a book, and a Mac need not compile what
/// another one has.
///
/// Each is taken only when it is whole and says that it was made of the template that is asked for.
public struct PrecompiledTemplateBundles: Sendable {
    public let cache: TemplateBundleCache
    /// A folder of the app, which is only read, with a `<template hash>.templatebundle` for each of its templates.
    public let builtIn: URL?
    /// `TemplateCompiler.fingerprint` of the compiler that there is here. Then a bundle that another one made is not taken, as this one may make a better one of the same template. Without a
    /// compiler any is.
    public let compiler: String?

    public init(cache: TemplateBundleCache, builtIn: URL? = nil, compiler: String? = nil) { (self.cache, self.builtIn, self.compiler) = (cache, builtIn, compiler) }

    /// The file of a bundle that can be shown here. This device's own comes first, then the app's, which is made for this version of it.
    public func bundle(templateHash: String) -> URL? { find(templateHash, by: compiler) }
    private func find(_ templateHash: String, by maker: String?) -> URL? {
        if let compiler, let own = cache.bundle(templateHash: templateHash, compiler: compiler) { return own }
        if let file = builtInFile(templateHash), let data = try? Data(contentsOf: file), TemplateBundle.isBundle(data, of: templateHash, compiler: maker) { return file }
        return cache.received(templateHash: templateHash, compiler: maker)
    }
    private func builtInFile(_ templateHash: String) -> URL? { builtIn?.appendingPathComponent(templateHash + ".templatebundle") }

    // MARK: For sync (`SyncTemplateBundles` of `ImageFlowSync`)

    /// Of the files that a book has in `template/`, by their path in it. What a template does not consist of is left out, as `TemplateSnapshot(folder:)` does.
    public func templateHash(of files: [String: Data]) -> String? {
        TemplateSnapshot(files: files.filter { !$0.key.split(separator: "/").contains(where: isLeftOut) }).templateHash
    }
    /// Whether there is a file for it, whoever made it. It is not read.
    public func hasBundle(of templateHash: String) -> Bool {
        cache.holds(templateHash: templateHash, compiler: compiler) || builtInFile(templateHash).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }
    /// The file of the bundle, whoever made it: another device may have no other.
    public func encodedBundle(of templateHash: String) -> Data? { find(templateHash, by: nil).flatMap { try? Data(contentsOf: $0) } }
    /// Keeps a file that another device made. False when it is no whole bundle of this template: then nothing is kept. Throws when it cannot be written.
    public func keep(encoded: Data, templateHash: String) throws -> Bool {
        guard TemplateBundle.isBundle(encoded, of: templateHash, compiler: nil), TemplateBundle(encoded: encoded) != nil else { return false }
        try cache.receive(encoded, templateHash: templateHash)
        return true
    }
}

/// This device can neither find nor make the compiled template of a book.
public enum TemplateBundleUnavailable: Error, Equatable, Sendable, LocalizedError {
    /// No Mac has sent it yet.
    case notCompiled(templateHash: String)
    /// The template has links or no `index.tsx`, so it has no hash by which a compiled one could be found.
    case hasNoHash
    /// It is there, or could be made, and cannot be used here.
    case other(String)

    public var errorDescription: String? {
        switch self {
        case .notCompiled: return "This book’s template has to be compiled on a Mac first. Open the book in ImageFlow on a Mac, let it sync, and then sync it here."
        case .hasNoHash: return "This book’s template can only be used on a Mac, as it has links to other files or no index.tsx."
        case .other(let why): return why
        }
    }
}
