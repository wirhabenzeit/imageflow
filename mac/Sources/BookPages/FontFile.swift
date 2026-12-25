import Compression
import Foundation

/// The little that is read of a font file of a template: what it can set, and what it is called (desktop/fonts.ts). CoreText is not asked: it would have to
/// activate the font, and takes no WOFF2 on some systems.
struct FontFile {
    private let bytes: [UInt8]
    init(_ data: Data) { bytes = [UInt8](data) }

    static func isFont(_ name: String) -> Bool { ["woff2", "woff", "otf", "ttf"].contains((name as NSString).pathExtension.lowercased()) }

    /// Nil when it cannot be read.
    func coverage() -> [ClosedRange<UInt32>]? { table("cmap").flatMap(Self.coverage) }

    func postScriptNames() -> Set<String> {
        guard let table = table("name"), let base = table.u16(4), let count = table.u16(2) else { return [] }
        var names: Set<String> = []
        for entry in (0..<count).map({ 6 + $0 * 12 }) {
            guard table.u16(entry + 6) == 6, let platform = table.u16(entry), let size = table.u16(entry + 8), let offset = table.u16(entry + 10),
                  let name = table.slice(base + offset, size) else { continue }
            let text = String(bytes: name, encoding: platform == 0 || platform == 3 ? .utf16BigEndian : .isoLatin1)
            if let text, !text.isEmpty, text.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) { names.insert(text) }
        }
        return names
    }

    private static let largest = 32 << 20

    private func table(_ wanted: String) -> [UInt8]? {
        let signature = bytes.tag(0)
        if signature == "wOF2" { return woff2Table(wanted) }
        let isWoff = signature == "wOFF"
        guard let count = bytes.u16(isWoff ? 12 : 4) else { return nil }
        for record in (0..<count).map({ isWoff ? 44 + $0 * 20 : 12 + $0 * 16 }) where bytes.tag(record) == wanted {
            guard let offset = bytes.u32(record + (isWoff ? 4 : 8)), let length = bytes.u32(record + (isWoff ? 8 : 12)), let own = bytes.slice(offset, length) else { return nil }
            guard isWoff, let full = bytes.u32(record + 12), length < full else { return own }
            // zlib with its two bytes of header and its checksum, which `Compression` does not take.
            return full <= Self.largest && own.count > 6 ? Self.unpack(Array(own[2...]), COMPRESSION_ZLIB, full) : nil
        }
        return nil
    }

    private func woff2Table(_ wanted: String) -> [UInt8]? {
        // The place of the tables that are read here in the format's list of known ones.
        let number = ["cmap": 0, "name": 5][wanted]
        guard bytes.tag(4) != "ttcf", let count = bytes.u16(12), let packed = bytes.u32(20) else { return nil }
        var at = 48, offset = 0, found: (offset: Int, length: Int)?
        func length() -> Int? {
            var value = 0
            for _ in 0..<5 {
                guard at < bytes.count else { return nil }
                let byte = Int(bytes[at])
                at += 1
                value = value * 128 + (byte & 127)
                if byte & 128 == 0 { return value }
            }
            return nil
        }
        for _ in 0..<count {
            guard at < bytes.count else { return nil }
            let flags = Int(bytes[at]), tag = flags & 63, version = flags >> 6
            at += 1
            var custom: String?
            if tag == 63 { custom = bytes.tag(at); at += 4 }
            guard var size = length() else { return nil }
            if tag == 10 || tag == 11 ? version != 3 : version != 0 {
                guard let transformed = length() else { return nil }
                size = transformed
            }
            if tag == number || custom == wanted { found = (offset, size) }
            offset += size
        }
        guard let found, offset <= Self.largest, let data = bytes.slice(at, packed), let all = Self.unpack(data, COMPRESSION_BROTLI, offset) else { return nil }
        return all.slice(found.offset, found.length)
    }

    private static func unpack(_ data: [UInt8], _ algorithm: compression_algorithm, _ size: Int) -> [UInt8]? {
        guard size > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: size)
        let written = compression_decode_buffer(&out, size, data, data.count, nil, algorithm)
        return written == size ? out : nil
    }

    private static func coverage(_ cmap: [UInt8]) -> [ClosedRange<UInt32>]? {
        guard let count = cmap.u16(2) else { return nil }
        var formats: [Int: Int] = [:]
        for record in (0..<count).map({ 4 + $0 * 8 }) {
            guard let platform = cmap.u16(record), let encoding = cmap.u16(record + 2), let offset = cmap.u32(record + 4), let format = cmap.u16(offset) else { return nil }
            if platform == 0 || (platform == 3 && (encoding == 1 || encoding == 10)), formats[format] == nil { formats[format] = offset }
        }
        var ranges: [(first: Int, last: Int)] = []
        func add(_ first: Int, _ last: Int) {
            if let previous = ranges.last, first <= previous.last + 1 { ranges[ranges.count - 1].last = max(previous.last, last) } else { ranges.append((first, last)) }
        }
        // All of Unicode, else its first plane.
        if let at = formats[12] {
            guard let groups = cmap.u32(at + 12), groups < 1 << 20 else { return nil }
            for group in (0..<groups).map({ at + 16 + $0 * 12 }) {
                guard let first = cmap.u32(group), let last = cmap.u32(group + 4), first <= last else { return nil }
                add(first, last)
            }
        } else if let at = formats[4] {
            guard let segments = cmap.u16(at + 6).map({ $0 / 2 }) else { return nil }
            let ends = at + 14, starts = ends + segments * 2 + 2, deltas = starts + segments * 2, offsets = deltas + segments * 2
            for i in 0..<segments {
                guard let end = cmap.u16(ends + i * 2), let start = cmap.u16(starts + i * 2), let delta = cmap.u16(deltas + i * 2), let offset = cmap.u16(offsets + i * 2) else { return nil }
                guard start <= end else { continue }
                for code in start...end where code != 0xffff {
                    let glyph: Int?
                    if offset == 0 { glyph = (code + delta) & 0xffff } else { glyph = cmap.u16(offsets + i * 2 + offset + (code - start) * 2) }
                    guard let glyph else { return nil }
                    if glyph != 0 { add(code, code) }
                }
            }
        } else { return nil }
        return ranges.sorted { $0.first < $1.first }.map { UInt32($0.first)...UInt32($0.last) }
    }
}

private extension Array where Element == UInt8 {
    func u16(_ at: Int) -> Int? { at >= 0 && at + 2 <= count ? Int(self[at]) << 8 | Int(self[at + 1]) : nil }
    func u32(_ at: Int) -> Int? { u16(at).flatMap { high in u16(at + 2).map { high << 16 | $0 } } }
    func tag(_ at: Int) -> String? { slice(at, 4).map { String(decoding: $0, as: UTF8.self) } }
    func slice(_ at: Int, _ length: Int) -> [UInt8]? { at >= 0 && length >= 0 && at + length <= count ? [UInt8](self[at..<at + length]) : nil }
}
