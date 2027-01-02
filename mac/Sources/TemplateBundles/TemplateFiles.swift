import CryptoKit
import Foundation

/// The files of a template as a compiler sees them, all from the same moment. Paths are relative to `template/`, with `/`.
/// A compile asks from one thread at a time.
public protocol TemplateFiles: Sendable {
    /// Every file a template consists of: neither dotfiles nor `node_modules`.
    var paths: [String] { get }
    func contents(_ path: String) -> Data?
    /// Dotfiles, folders with a leading dot (ending in `/`) and `node_modules/` that are there as well. A template cannot
    /// import them; they are named so the error can say why.
    var leftOut: [String] { get }
    /// Symbolic links by path, and the path in the template of what each is a link to: nil for one that leads out of it.
    var links: [String: String?] { get }
}

extension TemplateFiles {
    public var leftOut: [String] { [] }
    public var links: [String: String?] { [:] }

    /// The hash of the files and their paths, as `hashTemplateFiles` in scripts/template-hash.mjs makes it. Nil for a
    /// template with links or without `index.tsx`, which has none there either.
    public var templateHash: String? {
        let paths = self.paths.sorted(by: utf16Precedes)
        guard links.isEmpty, paths.contains("index.tsx") else { return nil }
        var hash = SHA256()
        for path in paths {
            guard let bytes = contents(path) else { return nil }
            hash.update(data: Data((path + "\0" + String(bytes.count) + "\0").utf8))
            hash.update(data: bytes)
        }
        return hexadecimal(hash.finalize())
    }
}

/// A template held in memory.
public struct TemplateSnapshot: TemplateFiles {
    public var files: [String: Data]
    public var leftOut: [String]
    public var links: [String: String?]
    public var paths: [String] { Array(files.keys) }
    public func contents(_ path: String) -> Data? { files[path] }

    public init(files: [String: Data], leftOut: [String] = [], links: [String: String?] = [:]) {
        self.files = files
        self.leftOut = leftOut
        self.links = links
    }

    /// What a folder may hold at most, of the files that are read.
    public struct Limit: Sendable {
        let files: Int, bytes: Int
        public init(files: Int, bytes: Int) { (self.files, self.bytes) = (files, bytes) }
    }
    /// The folder holds more than its limit. The file that would exceed it is not read.
    public struct TooLarge: Error {}

    /// Reads a `template/` folder. What is left out is noted and not read.
    public init(folder: URL, limit: Limit? = nil) throws {
        self.init(files: [:])
        guard let root = Self.realPath(folder.path) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: folder.path]) }
        var size = 0
        try read(root: root, folder: "", limit, &size)
    }

    private mutating func read(root: String, folder: String, _ limit: Limit?, _ size: inout Int) throws {
        for (name, type) in try Self.entries(root + "/" + folder) {
            let path = folder + name, full = root + "/" + path
            var kind = Int32(type)
            if kind == DT_UNKNOWN {
                // Some file systems do not say it with the name.
                var info = stat()
                guard lstat(full, &info) == 0 else { continue }
                kind = info.st_mode & S_IFMT == S_IFDIR ? DT_DIR : info.st_mode & S_IFMT == S_IFLNK ? DT_LNK : info.st_mode & S_IFMT == S_IFREG ? DT_REG : DT_UNKNOWN
            }
            if isLeftOut(name) {
                if kind == DT_DIR || kind == DT_REG { leftOut.append(path + (kind == DT_DIR ? "/" : "")) }
                continue
            }
            switch kind {
            case DT_DIR: try read(root: root, folder: path + "/", limit, &size)
            case DT_REG:
                if let limit {
                    var info = stat()
                    guard lstat(full, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    size += Int(info.st_size)
                    if files.count >= limit.files || size > limit.bytes { throw TooLarge() }
                }
                files[path] = try Data(contentsOf: URL(fileURLWithPath: full))
            case DT_LNK:
                // One that leads nowhere is as good as absent.
                guard let target = Self.realPath(full) else { continue }
                links[path] = .some(target.hasPrefix(root + "/") ? String(target.dropFirst(root.count + 1)) : nil)
            default: break
            }
        }
    }

    /// Names as the disk has them, which Foundation's own listing may write in another Unicode form.
    private static func entries(_ folder: String) throws -> [(String, UInt8)] {
        guard let directory = opendir(folder) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { closedir(directory) }
        var found: [(String, UInt8)] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            if name != ".", name != ".." { found.append((name, entry.pointee.d_type)) }
        }
        return found
    }

    package static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}

package func isLeftOut(_ name: some StringProtocol) -> Bool { name == "node_modules" || name.utf8.first == UInt8(ascii: ".") }
/// The order of JavaScript's `sort()`.
package func utf16Precedes(_ a: String, _ b: String) -> Bool { a.utf16.lexicographicallyPrecedes(b.utf16) }
package func hexadecimal(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
