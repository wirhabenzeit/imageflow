import Foundation
import PDFKit

/// What a page that drew the book for print says of its PDF (`PrintPlan` of src/print-plan.ts, from `window.imageflowPreparePrint`).
public struct PrintPlan: Decodable, Sendable {
    /// In points, from the lower left corner.
    public struct Box: Decodable, Sendable { let x: Double, y: Double, width: Double, height: Double }
    public struct Page: Decodable, Sendable { let `where`: String, trim: Box, unavailable: Bool }
    /// A finding of the book, with all that the page says of it (`Issue` of src/desktop.ts): the words of the export are made from it (`ExportReport`).
    public struct Finding: Codable, Equatable, Sendable {
        public enum Detail: Codable, Equatable, Sendable {
            case text(String), number(Double)
            public init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let number = try? value.decode(Double.self) { self = .number(number) } else { self = .text(try value.decode(String.self)) }
            }
            public func encode(to encoder: Encoder) throws {
                var value = encoder.singleValueContainer()
                switch self {
                case .text(let text): try value.encode(text)
                case .number(let number): try value.encode(number)
                }
            }
        }
        public let message: String, code: String?
        public var spread: String?, `where`: String?, cover: Bool?, box: String?, element: String?, source: String?, parameter: String?, page: String?
        public var details: [String: Detail]?, suggestion: String?, sourceKind: String?, state: String?, problem: String?, away: String?
        public init(message: String, code: String?) { (self.message, self.code) = (message, code) }
    }
    /// The output sheet in mm.
    public let outputWidth: Double, height: Double
    let pages: [Page], forbidTransparency: Bool, maxFileSize: Int?
    let warnings: [Finding], errors: [Finding]
}

/// Checks a PDF Chromium printed, gives its pages the boxes a printer needs, and saves it (`finishBookPdf` and `savePdf` of desktop/export-pdf.ts). Chromium's streams are
/// kept as they are. Pages with unavailable originals were marked before they were printed.
public enum PrintedBook {
    public struct Failure: LocalizedError { public let errorDescription: String? }
    public struct Finished: Sendable {
        public let warnings: [PrintPlan.Finding], errors: [PrintPlan.Finding]
        public init(warnings: [PrintPlan.Finding], errors: [PrintPlan.Finding]) { (self.warnings, self.errors) = (warnings, errors) }
    }

    /// Reads `printed` and writes the finished PDF to `file`. `fontNames`: the PostScript names of the template's fonts. Not for the main thread.
    public static func finish(_ printed: URL, _ plan: PrintPlan, fontNames: Set<String>, to file: URL) throws -> Finished {
        guard let pdf = PDFDocument(url: printed), pdf.pageCount == plan.pages.count else { throw Failure(errorDescription: "Chromium did not produce the expected number of PDF pages.") }
        let sheet = CGRect(x: 0, y: 0, width: plan.outputWidth * 72 / 25.4, height: plan.height * 72 / 25.4)
        var found: [String] = []
        for (index, own) in plan.pages.enumerated() {
            guard let page = pdf.page(at: index), let node = page.pageRef?.dictionary else { throw Failure(errorDescription: "PDF page \(index + 1) cannot be read.") }
            let actual = page.bounds(for: .mediaBox)
            guard abs(actual.width - sheet.width) <= 0.5, abs(actual.height - sheet.height) <= 0.5 else { throw Failure(errorDescription: "Chromium produced an unexpected size on PDF page \(index + 1).") }
            var preflight = Preflight(fontNames: fontNames, forbidTransparency: plan.forbidTransparency)
            for problem in preflight.problems(of: node) {
                let line = own.where + " · " + problem.prefix(1).uppercased() + problem.dropFirst() + "."
                if !found.contains(line) { found.append(line) }
            }
            for box in [PDFDisplayBox.mediaBox, .cropBox, .bleedBox] { page.setBounds(sheet, for: box) }
            page.setBounds(CGRect(x: own.trim.x, y: own.trim.y, width: own.trim.width, height: own.trim.height), for: .trimBox)
        }
        guard pdf.write(to: file) else { throw Failure(errorDescription: "The PDF could not be written.") }
        var errors = plan.errors + found.map { PrintPlan.Finding(message: $0, code: "pdf-resource") }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if let limit = plan.maxFileSize, size > limit {
            errors.append(.init(message: "The PDF is \(Int((Double(size) / 1e6).rounded(.up))) MB; the format allows \(limit / 1_000_000) MB.", code: "pdf-file-size"))
        }
        return Finished(warnings: plan.warnings, errors: errors)
    }

    /// The sheets of a proof with that of its cover before them (`printProof` of desktop/export.ts).
    public static func bind(cover: URL, before sheets: URL, to file: URL) throws {
        guard let pdf = PDFDocument(url: sheets), let first = PDFDocument(url: cover)?.page(at: 0) else { throw Failure(errorDescription: "Chromium did not produce the pages of the proof.") }
        pdf.insert(first, at: 0)
        guard pdf.write(to: file) else { throw Failure(errorDescription: "The PDF could not be written.") }
    }

    /// Puts the finished PDF at `place` in one step: nobody sees half of one, and one that was there is replaced only by a whole one.
    public static func save(_ finished: URL, at place: URL) throws {
        let manager = FileManager.default
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: place, create: true)
        defer { try? manager.removeItem(at: staging) }
        let own = staging.appendingPathComponent("book.pdf")
        try manager.copyItem(at: finished, to: own)
        guard rename(own.path, place.path) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: place.path, NSUnderlyingErrorKey: POSIXError(.init(rawValue: errno) ?? .EIO)]) }
    }

    /// `preflightPage`: the fonts and, where the format forbids it, the transparency that a page's resources bring.
    private struct Preflight {
        let fontNames: Set<String>, forbidTransparency: Bool
        private var seen: Set<UInt> = []
        private var errors: [String] = []

        init(fontNames: Set<String>, forbidTransparency: Bool) { (self.fontNames, self.forbidTransparency) = (fontNames, forbidTransparency) }

        mutating func problems(of page: CGPDFDictionaryRef) -> [String] {
            var node: CGPDFDictionaryRef? = page, resources: CGPDFDictionaryRef?
            // Inherited from the page tree where the page has none.
            for _ in 0..<64 where resources == nil {
                guard let own = node else { break }
                resources = own.dictionary("Resources")
                node = own.dictionary("Parent")
            }
            if let resources { walk(resources) }
            if let group = page.dictionary("Group") { walk(group) }
            return errors
        }

        private mutating func add(_ error: String) { if !errors.contains(error) { errors.append(error) } }

        private mutating func walk(_ dictionary: CGPDFDictionaryRef) {
            guard seen.insert(unsafeBitCast(dictionary, to: UInt.self)).inserted else { return }
            if dictionary.name("Type") == "Font" {
                let subtype = dictionary.name("Subtype"), full = dictionary.name("BaseFont") ?? "unnamed"
                let font = full.replacing(#/^[A-Z]{6}\+/#, with: "")
                if subtype == "Type3" { add("Type 3 font " + font) } else if !fontNames.contains(font) { add("font outside the template bundle: " + font) }
                let descriptor = dictionary.dictionary("FontDescriptor")
                let isEmbedded = ["FontFile", "FontFile2", "FontFile3"].contains { key in descriptor?.object(key) != nil }
                if subtype != "Type0", subtype != "Type3", !isEmbedded { add("unembedded font " + font) }
            }
            if forbidTransparency, Self.isTransparent(dictionary) { add("transparency is forbidden by the format") }
            for object in dictionary.values { walk(object) }
        }
        private static func isTransparent(_ dictionary: CGPDFDictionaryRef) -> Bool {
            if dictionary.name("S") == "Transparency" { return true }
            if dictionary.object("SMask") != nil, dictionary.name("SMask") != "None" { return true }
            if dictionary.object("BM") != nil, !["Normal", "Compatible"].contains(dictionary.name("BM")) { return true }
            return ["CA", "ca"].contains { key in
                var alpha: CGPDFReal = 1
                return CGPDFDictionaryGetNumber(dictionary, key, &alpha) && alpha < 1
            }
        }
        private mutating func walk(_ object: CGPDFObjectRef) {
            switch CGPDFObjectGetType(object) {
            case .dictionary:
                var own: CGPDFDictionaryRef?
                if CGPDFObjectGetValue(object, .dictionary, &own), let own { walk(own) }
            case .stream:
                var own: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &own), let own, let head = CGPDFStreamGetDictionary(own) { walk(head) }
            case .array:
                var own: CGPDFArrayRef?
                guard CGPDFObjectGetValue(object, .array, &own), let own, seen.insert(unsafeBitCast(own, to: UInt.self)).inserted else { return }
                for index in 0..<CGPDFArrayGetCount(own) {
                    var item: CGPDFObjectRef?
                    if CGPDFArrayGetObject(own, index, &item), let item { walk(item) }
                }
            default: return
            }
        }
    }
}

private extension CGPDFDictionaryRef {
    func dictionary(_ key: String) -> CGPDFDictionaryRef? {
        var found: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(self, key, &found) ? found : nil
    }
    func name(_ key: String) -> String? {
        var found: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(self, key, &found) ? found.map { String(cString: $0) } : nil
    }
    func object(_ key: String) -> CGPDFObjectRef? {
        var found: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(self, key, &found) ? found : nil
    }
    /// Without the way back up: a form or a font may name its page.
    var values: [CGPDFObjectRef] {
        var all: [CGPDFObjectRef] = []
        CGPDFDictionaryApplyBlock(self, { key, value, _ in
            if String(cString: key) != "Parent" { all.append(value) }
            return true
        }, nil)
        return all
    }
}
