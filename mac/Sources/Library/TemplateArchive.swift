import Foundation
import zlib

/// Why a folder or a file is no template that can be taken into the library, in words for the user. `details`: what else was found.
public struct TemplateProblem: Error, Equatable, Sendable, LocalizedError {
    public let message: String, details: [String]
    public init(_ message: String, details: [String] = []) { (self.message, self.details) = (message, details) }
    public var errorDescription: String? { message }
}

/// `.imageflow-template` files as desktop/template-archive.ts writes and reads them: a zip of the files of a template, and of the declarations its author's editor needs. The same template
/// gives the same bytes each time.
public enum TemplateArchive {
    public static let fileExtension = "imageflow-template"
    public static func isArchive(_ file: URL) -> Bool { file.pathExtension.lowercased() == fileExtension }

    // Templates are source and fonts: these only keep a damaged or hostile file from filling the disk.
    static let mostEntries = 10_000, mostBytes = 512 << 20
    /// 1 January 1980, the earliest a zip can hold.
    private static let date: UInt16 = 1 << 5 | 1
    private static let utf8Names: UInt16 = 0x0800

    /// Why a path cannot be unpacked in a template's folder.
    private static func problem(_ name: String) -> String? {
        let hasDrive = name.utf8.count > 1 && name.utf8.first.map { ($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A } == true && name.utf8.dropFirst().first == UInt8(ascii: ":")
        guard name.contains("\\") || name.contains("\0") || hasDrive || name.split(separator: "/", omittingEmptySubsequences: false).contains(where: { ["", ".", ".."].contains($0) }) else { return nil }
        return name + " has a path outside the template."
    }

    // MARK: Writing

    /// Throws what keeps the file from being one that can be imported again.
    public static func data(of files: [String: Data]) throws -> Data {
        guard files.count <= mostEntries else { throw TemplateProblem("The template has \(files.count) files; a template file holds at most \(mostEntries).") }
        let tooLarge = TemplateProblem("The template is too large to export: a template file holds at most 512 MB.")
        guard files.values.reduce(0, { $0 + $1.count }) <= mostBytes else { throw tooLarge }
        var archive = Data(), directory = Data()
        for (path, bytes) in files.sorted(by: { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }) {
            if let problem = problem(path) { throw TemplateProblem(problem + " Rename it before exporting.") }
            let name = Data(path.utf8), deflated = try deflate(bytes), isSmaller = deflated.count < bytes.count, body = isSmaller ? deflated : bytes
            // The part that both headers have.
            var common = Data()
            common.add(UInt16(20)); common.add(utf8Names); common.add(UInt16(isSmaller ? 8 : 0)); common.add(UInt16(0)); common.add(date)
            common.add(checksum(bytes)); common.add(UInt32(body.count)); common.add(UInt32(bytes.count)); common.add(UInt16(name.count)); common.add(UInt16(0))
            directory.add(UInt32(0x0201_4b50))
            // Made on Unix, so that the mode at the end is read as one.
            directory.add(UInt16(3 << 8 | 20))
            directory.append(common)
            directory.add(UInt16(0)); directory.add(UInt16(0)); directory.add(UInt16(0))
            directory.add(UInt32(0o100644) << 16); directory.add(UInt32(archive.count))
            directory.append(name)
            archive.add(UInt32(0x0403_4b50))
            archive.append(common)
            archive.append(name)
            archive.append(body)
        }
        let start = archive.count
        archive.append(directory)
        archive.add(UInt32(0x0605_4b50)); archive.add(UInt32(0)); archive.add(UInt16(files.count)); archive.add(UInt16(files.count))
        archive.add(UInt32(directory.count)); archive.add(UInt32(start)); archive.add(UInt16(0))
        guard archive.count <= mostBytes else { throw tooLarge }
        return archive
    }

    // MARK: Reading

    private static func unusable(_ detail: String) -> TemplateProblem { TemplateProblem("This file is not a usable ImageFlow template: " + detail) }

    /// The files of the template in an archive, by path. Dotfiles, `node_modules` and what macOS adds are left out, as from a folder, and the one folder that the Finder's Compress puts around
    /// everything is taken off. Paths that lead out of it, links, encrypted entries and damaged data are refused, before anything is written.
    public static func files(in archive: Data) throws -> [String: Data] {
        let bytes = [UInt8](archive)
        func word(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func long(_ at: Int) -> Int { word(at) | word(at + 2) << 16 }
        guard bytes.count <= mostBytes else { throw unusable("it is too large.") }
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 0xffff), by: -1).first(where: { long($0) == 0x0605_4b50 }) else {
            throw unusable("it is not a zip archive.")
        }
        let count = word(end + 10)
        var at = long(end + 16), total = 0, entries: [String: Data] = [:]
        if count == 0xffff || at == 0xffff_ffff { throw unusable("it uses a zip format this app does not read (ZIP64).") }
        guard count <= mostEntries else { throw unusable("it has too many files.") }
        for _ in 0..<count {
            guard at + 46 <= bytes.count, long(at) == 0x0201_4b50 else { throw unusable("its file list is damaged.") }
            let entry = at, flags = word(at + 8), method = word(at + 10), size = long(at + 20), length = long(at + 24), named = at + 46 + word(at + 28)
            guard named <= bytes.count else { throw unusable("its file list is damaged.") }
            let name = Self.name(bytes[(at + 46)..<named], flags: flags)
            at = named + word(at + 30) + word(at + 32)
            if name.hasSuffix("/") { continue }
            if let problem = problem(name) { throw unusable(problem) }
            if name.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "node_modules" || $0 == "__MACOSX" }) { continue }
            if bytes[entry + 5] == 3, long(entry + 38) >> 16 & 0o170000 == 0o120000 { throw unusable(name + " is a symbolic link. Templates must contain their files.") }
            if flags & 1 != 0 { throw unusable(name + " is encrypted.") }
            guard method == 0 || method == 8 else { throw unusable(name + " is compressed in a way this app does not read.") }
            guard entries[name] == nil else { throw unusable(name + " appears twice.") }
            total += length
            guard total <= mostBytes else { throw unusable("it is too large.") }
            let local = long(entry + 42), damaged = unusable(name + " is damaged.")
            guard local + 30 <= bytes.count, long(local) == 0x0403_4b50 else { throw damaged }
            let start = local + 30 + word(local + 26) + word(local + 28)
            guard start + size <= bytes.count, let data = method == 8 ? inflate(bytes[start..<(start + size)], length: length) : Data(bytes[start..<(start + size)]),
                  data.count == length, Int(checksum(data)) == long(entry + 16) else { throw damaged }
            entries[name] = data
        }
        guard entries["index.tsx"] == nil else { return entries }
        let tops = Set(entries.keys.map { $0.prefix { $0 != "/" } })
        guard tops.count == 1, let top = tops.first, entries[top + "/index.tsx"] != nil else { throw TemplateProblem("This file is not an ImageFlow template: it has no index.tsx.") }
        return Dictionary(uniqueKeysWithValues: entries.map { (String($0.key.dropFirst(top.count + 1)), $0.value) })
    }

    /// Without the flag names are in CP437 by the format, but macOS writes UTF-8 without setting it.
    private static func name(_ bytes: ArraySlice<UInt8>, flags: Int) -> String {
        if flags & Int(utf8Names) != 0 { return String(decoding: bytes, as: UTF8.self) }
        if let name = String(validating: bytes, as: UTF8.self) { return name }
        return String(bytes.map { $0 < 0x80 ? Character(Unicode.Scalar($0)) : cp437[Int($0) - 0x80] })
    }
    private static let cp437 = Array("ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{a0}")

    // MARK: Compression

    static func checksum(_ data: Data) -> UInt32 { data.withUnsafeBytes { UInt32(zlib.crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count))) } }

    /// Raw, as zip has it: without the header of zlib.
    private static func deflate(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, 9, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw TemplateProblem("The template could not be compressed.") }
        defer { deflateEnd(&stream) }
        var out = Data(count: Int(deflateBound(&stream, UInt(data.count))))
        let isDone = run(&stream, data, &out) { zlib.deflate($0, Z_FINISH) }
        guard isDone else { throw TemplateProblem("The template could not be compressed.") }
        return out.prefix(Int(stream.total_out))
    }
    /// nil unless it is `length` bytes exactly.
    private static func inflate(_ bytes: ArraySlice<UInt8>, length: Int) -> Data? {
        var stream = z_stream()
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var out = Data(count: max(length, 1))
        guard run(&stream, Data(bytes), &out, { zlib.inflate($0, Z_FINISH) }), Int(stream.total_out) == length else { return nil }
        return out.prefix(length)
    }
    private static func run(_ stream: inout z_stream, _ data: Data, _ out: inout Data, _ work: (UnsafeMutablePointer<z_stream>) -> Int32) -> Bool {
        var source = data.isEmpty ? Data([0]) : data
        let count = data.count, room = out.count
        return source.withUnsafeMutableBytes { from in
            out.withUnsafeMutableBytes { to in
                (stream.next_in, stream.avail_in) = (from.bindMemory(to: UInt8.self).baseAddress, UInt32(count))
                (stream.next_out, stream.avail_out) = (to.bindMemory(to: UInt8.self).baseAddress, UInt32(room))
                return work(&stream) == Z_STREAM_END
            }
        }
    }
}

private extension Data {
    mutating func add(_ value: some FixedWidthInteger) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
