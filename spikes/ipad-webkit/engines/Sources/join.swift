// One file of the one-page PDFs that `createPDF` gives, each page at the paper's size, by copying their objects. Nothing is drawn, decoded or compressed again: a photo's bytes
// go from one file to the other as they are. For what CoreGraphics writes: a table of objects at the end (no object streams), and one stream of content for a page.
import Foundation

struct JoinProblem: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }

/// A value of an object, as far as the join looks into it. What it only copies stays the bytes it was.
indirect enum PDFValue {
    case raw(Range<Int>), made(String), ref(Int), array([PDFValue]), dict([(key: String, value: PDFValue)])
    subscript(_ key: String) -> PDFValue? { if case .dict(let entries) = self { entries.first { $0.key == key }?.value } else { nil } }
    var ref: Int? { if case .ref(let number) = self { number } else { nil } }
}

/// Reads the objects of one file.
struct PDFReader {
    let bytes: UnsafeBufferPointer<UInt8>
    private(set) var offsets: [Int: Int] = [:], root = 0

    init(_ bytes: UnsafeBufferPointer<UInt8>) throws {
        self.bytes = bytes
        // `startxref`, the place of the table, and `%%EOF` end the file.
        let tail = max(0, bytes.count - 64)
        guard let word = (tail..<max(tail, bytes.count - 9)).last(where: { text($0..<$0 + 9) == "startxref" }) else { throw JoinProblem("A page's PDF has no table of objects.") }
        var at = Scanner(bytes, word + 9)
        guard case .word(let place) = at.next(), let table = Int(text(place)) else { throw JoinProblem("A page's PDF has no table of objects.") }
        at = Scanner(bytes, table)
        guard case .word(let name) = at.next(), text(name) == "xref" else { throw JoinProblem("A page's PDF keeps its objects in a stream: not CoreGraphics' kind.") }
        while case .word(let first) = at.next(), text(first) != "trailer" {
            guard let start = Int(text(first)), case .word(let many) = at.next(), let count = Int(text(many)) else { throw JoinProblem("A page's table of objects is not read.") }
            for number in start..<start + count {
                guard case .word(let offset) = at.next(), case .word = at.next(), case .word(let kind) = at.next() else { throw JoinProblem("A page's table of objects is not read.") }
                if text(kind) == "n" { offsets[number] = Int(text(offset)) }
            }
        }
        guard let catalog = try at.value()["/Root"]?.ref else { throw JoinProblem("A page's PDF names no catalog.") }
        root = catalog
    }
    /// Byte for byte, so that what is copied as text is written as it was.
    func text(_ range: Range<Int>) -> String { String(String.UnicodeScalarView(bytes[range].map { UnicodeScalar($0) })) }
    func number(_ value: PDFValue?) -> Double? {
        switch value {
        case .raw(let range): Double(text(range))
        case .ref(let other): (try? object(other))?.value.flatMap { self.number($0) }
        default: nil
        }
    }
    /// An object's value, and where its stream is if it has one.
    func object(_ number: Int) throws -> (value: PDFValue?, stream: Range<Int>?) {
        guard let offset = offsets[number] else { throw JoinProblem("A page's PDF lacks an object it names.") }
        var at = Scanner(bytes, offset)
        guard case .word = at.next(), case .word = at.next(), case .word(let word) = at.next(), text(word) == "obj" else { throw JoinProblem("An object of a page is not read.") }
        let value = try at.value()
        guard case .word(let next) = at.next(), text(next) == "stream" else { return (value, nil) }
        var from = next.upperBound
        if bytes[from] == 13 { from += 1 }
        if bytes[from] == 10 { from += 1 }
        guard let length = self.number(value["/Length"]).map({ Int($0) }), from + length <= bytes.count else { throw JoinProblem("A stream of a page has no length.") }
        return (value, from..<from + length)
    }
    /// The one page: its object, and what it inherits.
    func page() throws -> (number: Int, box: [Double], resources: PDFValue, contents: Int, group: PDFValue?, above: [Int]) {
        var above = [root], node = try object(root).value?["/Pages"]?.ref, box: PDFValue?, resources: PDFValue?
        while let number = node, let value = try object(number).value {
            box = value["/MediaBox"] ?? box
            resources = value["/Resources"] ?? resources
            if case .raw(let type)? = value["/Type"], text(type) == "/Page" {
                guard case .array(let sides)? = box, sides.count == 4, let resources else { throw JoinProblem("A page has no size.") }
                let contents: Int? = switch value["/Contents"] { case .ref(let one): one; case .array(let list) where list.count == 1: list[0].ref; default: nil }
                guard let contents else { throw JoinProblem("A page's content is in several streams.") }
                return (number, sides.map { self.number($0) ?? 0 }, resources, contents, value["/Group"], above)
            }
            above.append(number)
            guard case .array(let kids)? = value["/Kids"], kids.count == 1 else { throw JoinProblem("A page's PDF has not one page.") }
            node = kids[0].ref
        }
        throw JoinProblem("A page's PDF has no page.")
    }

    struct Scanner {
        enum Token { case open, close, arrayOpen, arrayClose, name(Range<Int>), string(Range<Int>), word(Range<Int>), end }
        let bytes: UnsafeBufferPointer<UInt8>
        var at: Int
        init(_ bytes: UnsafeBufferPointer<UInt8>, _ at: Int) { (self.bytes, self.at) = (bytes, at) }
        private static let spaces: Set<UInt8> = [0, 9, 10, 12, 13, 32], delimiters = Set("()<>[]{}/%".utf8)
        mutating func next() -> Token {
            while at < bytes.count {
                if Self.spaces.contains(bytes[at]) { at += 1 } else if bytes[at] == UInt8(ascii: "%") { while at < bytes.count, bytes[at] != 10, bytes[at] != 13 { at += 1 } } else { break }
            }
            guard at < bytes.count else { return .end }
            let start = at, double = at + 1 < bytes.count && bytes[at + 1] == bytes[at]
            switch bytes[at] {
            case UInt8(ascii: "<") where double: at += 2; return .open
            case UInt8(ascii: ">") where double: at += 2; return .close
            case UInt8(ascii: "<"):
                while at < bytes.count, bytes[at] != UInt8(ascii: ">") { at += 1 }
                at += 1
                return .string(start..<min(at, bytes.count))
            case UInt8(ascii: "["): at += 1; return .arrayOpen
            case UInt8(ascii: "]"): at += 1; return .arrayClose
            case UInt8(ascii: "("):
                var depth = 0
                repeat {
                    if bytes[at] == UInt8(ascii: "\\") { at += 2; continue }
                    if bytes[at] == UInt8(ascii: "(") { depth += 1 } else if bytes[at] == UInt8(ascii: ")") { depth -= 1 }
                    at += 1
                } while depth > 0 && at < bytes.count
                return .string(start..<min(at, bytes.count))
            case UInt8(ascii: "/"):
                at += 1
                while at < bytes.count, !Self.spaces.contains(bytes[at]), !Self.delimiters.contains(bytes[at]) { at += 1 }
                return .name(start..<at)
            default:
                while at < bytes.count, !Self.spaces.contains(bytes[at]), !Self.delimiters.contains(bytes[at]) { at += 1 }
                if at == start { at += 1 }
                return .word(start..<at)
            }
        }
        private func text(_ range: Range<Int>) -> String { String(String.UnicodeScalarView(bytes[range].map { UnicodeScalar($0) })) }
        mutating func value(_ first: Token? = nil) throws -> PDFValue {
            switch first ?? next() {
            case .open:
                var entries: [(key: String, value: PDFValue)] = []
                while true {
                    let token = next()
                    if case .close = token { return .dict(entries) }
                    guard case .name(let key) = token else { throw JoinProblem("A dictionary of a page is not read.") }
                    entries.append((text(key), try value()))
                }
            case .arrayOpen:
                var items: [PDFValue] = []
                while true {
                    let token = next()
                    if case .arrayClose = token { return .array(items) }
                    if case .end = token { throw JoinProblem("An array of a page does not end.") }
                    items.append(try value(token))
                }
            case .word(let range):
                // `12 0 R` names another object.
                if let number = Int(text(range)) {
                    let back = at
                    if case .word(let generation) = next(), Int(text(generation)) != nil, case .word(let letter) = next(), text(letter) == "R" { return .ref(number) }
                    at = back
                }
                return .raw(range)
            case .name(let range), .string(let range): return .raw(range)
            default: throw JoinProblem("A value of a page is not read.")
            }
        }
    }
}

/// The file that is written.
final class PDFJoin {
    private let out: FileHandle, paper: CGSize
    /// Where each object begins; the pages' node is 1 and the catalog 2.
    private var offsets = [0, 0, 0], written = 0, pages: [Int] = [], pending = Data()
    /// A photo that the page was given small, by its bytes, and what is printed in its place: `swap`.
    var originals: [Data: (data: Data, width: Int, height: Int)] = [:]
    private(set) var swapped = 0, photos = 0, lossless = 0, shared = 0

    init(to url: URL, paper: CGSize) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        (out, self.paper) = (try FileHandle(forWritingTo: url), paper)
        put("%PDF-1.4\n%\u{00E2}\u{00E3}\u{00CF}\u{00D3}\n")
    }
    private func put(_ text: String) { put(Data(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })) }
    private func put(_ data: Data) {
        pending.append(data)
        written += data.count
        if pending.count > 8 << 20 { flush() }
    }
    private func flush() { out.write(pending); pending.removeAll(keepingCapacity: true) }
    private func begin(_ number: Int) { offsets[number] = written; put("\(number) 0 obj\n") }
    private func reserve() -> Int { offsets.append(0); return offsets.count - 1 }
    /// A number as a PDF writes one: no exponent.
    private static func plain(_ number: Double) -> String { String(format: "%.5f", number) }

    /// What is written already, by what it is: the photo, profile or font that another page has too is written once.
    private struct Kind: Hashable { let head: String, length: Int, stream: Data? }
    private var known: [Kind: Int] = [:]

    /// `width`: of the page in the units of its PDF, which becomes the paper's width.
    func add(_ page: Data, width: Double) throws {
        try page.withUnsafeBytes { raw in
            let file = try PDFReader(raw.bindMemory(to: UInt8.self)), found = try file.page()
            // The catalog, the nodes above the page and the page itself are made anew; what nothing of the page's content names is left out.
            let left = Set(found.above + [found.number])
            var numbers: [Int: Int] = [:], open: Set<Int> = []
            func text(_ value: PDFValue) throws -> String {
                switch value {
                case .raw(let range): file.text(range)
                case .made(let text): text
                case .ref(let number): try copied(number).map { "\($0) 0 R" } ?? "null"
                case .array(let items): "[" + (try items.map(text)).joined(separator: " ") + "]"
                case .dict(let entries): "<<" + (try entries.map { $0.key + " " + (try text($0.value)) }).joined(separator: " ") + ">>"
                }
            }
            /// Writes an object, after those it names, and says which number it has in the file.
            func copied(_ number: Int) throws -> Int? {
                if let done = numbers[number] { return done }
                guard file.offsets[number] != nil, !left.contains(number) else { return nil }
                // One that names itself by way of others has its number before it is written.
                if open.contains(number) { numbers[number] = reserve(); return numbers[number] }
                open.insert(number)
                let object = try file.object(number)
                guard var value = object.value else { return nil }
                var stream = object.stream.map { Data(bytes: raw.baseAddress! + $0.lowerBound, count: $0.count) }
                if case .dict(var entries) = value {
                    // The page's content becomes a form, which the new page draws at the paper's size: what a pattern or a shading is placed by is then scaled as well.
                    if number == found.contents {
                        entries += [(key: "/Type", value: .made("/XObject")), (key: "/Subtype", value: .made("/Form")), (key: "/FormType", value: .made("1")),
                                    (key: "/BBox", value: .made("[" + found.box.map(Self.plain).joined(separator: " ") + "]")), (key: "/Resources", value: found.resources)]
                    }
                    if case .raw(let kind)? = value["/Subtype"], file.text(kind) == "/Image", let data = stream {
                        if case .raw(let filter)? = value["/Filter"], file.text(filter) == "/DCTDecode" {
                            photos += 1
                            if let original = originals[data] {
                                swapped += 1
                                stream = original.data
                                entries = entries.map { entry in
                                    switch entry.key {
                                    case "/Width": (key: "/Width", value: PDFValue.made("\(original.width)"))
                                    case "/Height": (key: "/Height", value: PDFValue.made("\(original.height)"))
                                    default: entry
                                    }
                                }
                            }
                        } else if data.count > 1 << 20 { lossless += 1 }
                    }
                    if let stream { entries = entries.map { $0.key == "/Length" ? (key: "/Length", value: PDFValue.made("\(stream.count)")) : $0 } }
                    value = .dict(entries)
                }
                let head = try text(value)
                open.remove(number)
                var to = numbers[number]
                if to == nil {
                    let kind = Kind(head: head, length: stream?.count ?? 0, stream: stream)
                    if let same = known[kind] { numbers[number] = same; shared += 1; return same }
                    to = reserve()
                    (numbers[number], known[kind]) = (to, to)
                }
                begin(to!)
                put(head)
                if let stream { put("\nstream\n"); put(stream); put("\nendstream") }
                put("\nendobj\n")
                return to
            }
            guard let form = try copied(found.contents) else { throw JoinProblem("A page has no content.") }
            // By its upper left corner, as the pages are cut out of the document.
            let scale = paper.width / width, own = found.box
            let drawn = "q \(Self.plain(scale)) 0 0 \(Self.plain(scale)) \(Self.plain(-own[0] * scale)) \(Self.plain(paper.height - own[3] * scale)) cm /P Do Q"
            let content = reserve(), made = reserve()
            begin(content)
            put("<</Length \(drawn.utf8.count)>>\nstream\n\(drawn)\nendstream\nendobj\n")
            begin(made)
            put("<</Type /Page /Parent 1 0 R /MediaBox [0 0 \(Self.plain(paper.width)) \(Self.plain(paper.height))] /Resources <</XObject <</P \(form) 0 R>>>> /Contents \(content) 0 R"
                + (try found.group.map { " /Group " + (try text($0)) } ?? "") + ">>\nendobj\n")
            pages.append(made)
        }
    }

    func end() throws {
        begin(1)
        put("<</Type /Pages /Count \(pages.count) /Kids [\(pages.map { "\($0) 0 R" }.joined(separator: " "))]>>\nendobj\n")
        begin(2)
        put("<</Type /Catalog /Pages 1 0 R>>\nendobj\n")
        let table = written
        put("xref\n0 \(offsets.count)\n0000000000 65535 f \n")
        for offset in offsets.dropFirst() { put(String(format: "%010d 00000 n \n", offset)) }
        put("trailer\n<</Size \(offsets.count) /Root 2 0 R>>\nstartxref\n\(table)\n%%EOF\n")
        flush()
        try out.close()
    }
}
