import XCTest
import Foundation
@testable import ImageFlowBookCore

/// The files in Fixtures/, which Generator/generate.mjs writes from the TypeScript rules, and those of the folders named by
/// IMAGEFLOW_BOOK_GOLDENS (separated by colons), which stay outside the repository.
struct Golden {
    let name: String
    let content: JObject
    /// The cases of a book outside the repository are counted, never shown.
    let isPrivate: Bool

    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    static func named(_ name: String) throws -> Golden { try Golden(fixtures.appendingPathComponent(name + ".json"), isPrivate: false) }
    static func all(_ prefix: String) throws -> [Golden] {
        let extra = (ProcessInfo.processInfo.environment["IMAGEFLOW_BOOK_GOLDENS"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        var found: [Golden] = []
        for folder in [fixtures] + extra {
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
            for file in files where file.lastPathComponent.hasPrefix(prefix + "-") && file.pathExtension == "json" { found.append(try Golden(file, isPrivate: folder != fixtures)) }
        }
        return found
    }
    init(name: String, content: JObject, isPrivate: Bool) { self.name = name; self.content = content; self.isPrivate = isPrivate }
    private init(_ file: URL, isPrivate: Bool) throws {
        name = file.deletingPathExtension().lastPathComponent
        content = try XCTUnwrap(JSONParser.parse(Data(contentsOf: file)).object)
        self.isPrivate = isPrivate
    }

    func text(_ key: String) throws -> String { try XCTUnwrap(content.string(key), key) }
    func base(_ key: String) throws -> LineBase { LineBase(try text(key)) }
    var cases: [JObject] { items("cases").compactMap(\.object) }
    func items(_ key: String) -> [JSON] { content.array(key)?.items ?? [] }
    func template() throws -> Template { try Template(XCTUnwrap(content["template"])) }

    /// Runs the cases and fails with the first ones that differ; `run` answers what is wrong with one.
    func replay(_ what: String, _ cases: [JSON], file: StaticString = #filePath, line: UInt = #line, run: (JSON) throws -> String?) {
        var problems: [String] = []
        for item in cases {
            do { if let problem = try run(item) { problems.append(problem) } } catch { problems.append("threw \(isPrivate ? "\(type(of: error))" : "\(error)") for \(shown(item))") }
        }
        print("GOLDEN \(name) | \(what) | \(cases.count - problems.count) of \(cases.count) as TypeScript")
        XCTAssertFalse(cases.isEmpty, "\(name) has no \(what)", file: file, line: line)
        if problems.isEmpty { return }
        let first = isPrivate ? "" : ":\n" + problems.prefix(10).map { String($0.prefix(1200)) }.joined(separator: "\n")
        XCTFail("\(name): \(problems.count) of \(cases.count) \(what) differ\(first)", file: file, line: line)
    }
}

/// A file as changes of a base (`LineBase` of Generator/shared.ts).
struct LineBase {
    private let whole: [UInt8], lines: [ArraySlice<UInt8>]
    init(_ text: String) {
        whole = Array(text.utf8)
        lines = whole.split(separator: 0x0A, omittingEmptySubsequences: false)
    }
    /// `null` is the base itself.
    func apply(_ delta: JSON?) throws -> [UInt8] {
        guard let items = delta?.array?.items else { return whole }
        var out: [ArraySlice<UInt8>] = []
        for item in items {
            if let line = item.string { out.append(ArraySlice(line.utf8)); continue }
            let range = try XCTUnwrap(item.array).items.compactMap(\.number).map { Int($0) }
            out += lines[range[0]..<range[0] + range[1]]
        }
        return Array(out.joined(separator: [0x0A]))
    }
}

func shown(_ value: JSON) -> String { String(decoding: JSONText.compact(Value(value)), as: UTF8.self) }
func texts(_ value: JSON?) -> [ExactString] { (value?.array?.strings ?? []).map(ExactString.init) }
/// Where two files part, for the message of a failed test.
func difference(_ made: [UInt8], _ expected: [UInt8]) -> String {
    let at = zip(made, expected).prefix { $0 == $1 }.count
    func near(_ bytes: [UInt8]) -> String { String(decoding: bytes.dropFirst(max(0, at - 60)).prefix(140), as: UTF8.self) }
    return "byte \(at) of \(expected.count):\n--- made\n\(near(made))\n--- expected\n\(near(expected))"
}
/// The bytes the generator lets the TypeScript rules draw, from the `start`th on.
func countedBytes(from start: Int) -> RandomBytes {
    final class Counter: @unchecked Sendable { var next: Int; init(_ next: Int) { self.next = next } }
    let counter = Counter(start)
    return RandomBytes { count in
        (0..<count).map { _ in defer { counter.next += 1 }; return UInt8(truncatingIfNeeded: (UInt32(truncatingIfNeeded: counter.next) &* 0x9e37_79b1) >> 16) }
    }
}
