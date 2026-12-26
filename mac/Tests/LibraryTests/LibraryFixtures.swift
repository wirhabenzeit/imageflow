import Foundation
import ImageFlowTemplateCompiler
import XCTest
@testable import ImageFlowLibrary

let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

class LibraryTestCase: XCTestCase {
    private(set) var work: URL!
    /// What was moved to the Trash, and how often a template was loaded.
    let trashed = Box<[String]>([]), probes = Box(0)
    /// The Trash takes nothing. What happens while a template is loaded.
    let hasNoTrash = Box(false), whileLoading = Box<(@Sendable () -> Void)?>(nil)

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-library-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: work) }

    func write(_ files: [String: String], to folder: URL) throws {
        for (path, text) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }
    /// A template whose declarations are those that its first line names.
    @discardableResult
    func template(_ name: String, id: String = "travel", version: String = "1.0.0", more: String = "") throws -> URL {
        let folder = work.appendingPathComponent(name, isDirectory: true)
        try write(["index.tsx": "\(id) \(version)\n" + more, "fonts/a.woff2": "font", ".DS_Store": "x"], to: folder)
        return folder
    }

    static func answer(id: String, version: String, openings: String = "[]") -> Data {
        let mm = { (value: Int) in #"{"value":\#(value),"unit":"mm"}"# }, edges = { (value: Int, binding: Int) in #"{"top":\#(mm(value)),"bottom":\#(mm(value)),"outside":\#(mm(value)),"binding":\#(mm(binding))}"# }
        let format = #"{"label":"Square","trim":{"width":\#(mm(200)),"height":\#(mm(200))},"bleed":\#(edges(3, 0)),"safe":\#(edges(10, 10)),"structure":{"delivery":"pages","ends":"single-pages","# +
            #""pageCount":{"min":2,"max":20,"step":2}},"output":{"container":"pdf","colorSpace":"sRGB","transparency":"allow"}}"#
        let layout = { (label: String, span: String) in #"{"label":"\#(label)","span":"\#(span)","parameters":{},"boxes":{},"elements":{}}"# }
        return Data((#"{"defaultFormatId":"default","info":{"id":"\#(id)","version":"\#(version)","label":"Travel","network":["https://maps.example"],"parameters":{},"format":\#(format),"formatId":"default","# +
            #""formats":{},"spreads":{"story":\#(layout("Story", "spread")),"page":\#(layout("Page", "page"))},"openingSpreads":\#(openings)}}"#).utf8)
    }

    func library(builtIns: [TemplateLibrary.BuiltIn] = [], openings: String = "[]", patience: TimeInterval = 60) -> TemplateLibrary {
        let (trashed, probes, hasNoTrash, whileLoading) = (trashed, probes, hasNoTrash, whileLoading)
        return TemplateLibrary(root: work.appendingPathComponent("Templates"), builtIns: builtIns, caches: work.appendingPathComponent("caches"), version: "1", sdk: nil, patience: patience, trash: { folder in
            if hasNoTrash.value { throw CocoaError(.featureUnsupported) }
            trashed.value.append(folder.lastPathComponent)
            try FileManager.default.removeItem(at: folder)
        }) { files in
            probes.value += 1
            whileLoading.value?()
            let words = String(decoding: files.files["index.tsx"]!, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
            if words[0] == "broken" { throw TemplateProblem("It is broken.") }
            return Self.answer(id: words[0], version: words[1], openings: openings)
        }
    }
    func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
}
