import CryptoKit
import Foundation
@testable import ImageFlowTemplateBundles
@testable import ImageFlowTemplateCompiler
import XCTest

final class AuthoringSDKTests: XCTestCase {
    /// The digests are those that `authoringSnapshot` of scripts/authoring-sdk.ts has for the same files, so that neither app takes the other's for old.
    func testTheFilesAreThoseOfTheElectronAppAndAreReplacedWhole() throws {
        let files = FileManager.default, work = files.temporaryDirectory.appendingPathComponent("authoring-sdk-" + UUID().uuidString)
        defer { try? files.removeItem(at: work) }
        func write(_ path: String, _ text: String) throws {
            let file = work.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        for name in ["imageflow.d.ts", "react.d.ts", "react-runtime-x.d.ts"] { try write("types/imageflow/" + name, "// \(name)\n") }
        for (path, name) in [("react/index.d.ts", "react-runtime/index.d.ts"), ("react/ts5.0/index.d.ts", "react-runtime/ts5.0/index.d.ts"), ("csstype/index.d.ts", "csstype/index.d.ts")] {
            try write("types/" + path, "// \(name)\n")
        }
        try write("skills/imageflow-templates/SKILL.md", "New")
        try write("Book/template/vendor/types/globals.d.ts", "")
        try write("Book/template/.imageflow-sdk/old.d.ts", "")
        try write("Book/.claude/skills/imageflow-templates/old.md", "")
        try write("Book/.claude/skills/own/SKILL.md", "Own")
        let sdk = AuthoringSDK(types: work.appendingPathComponent("types"), skills: work.appendingPathComponent("skills")), book = work.appendingPathComponent("Book"), template = book.appendingPathComponent("template")
        XCTAssertEqual(sdk.state(of: template), .absent)
        try write("Book/template/.imageflow-sdk/api.json", #"{"sdk":"older"}"#)
        XCTAssertEqual(sdk.state(of: template), .stale)

        XCTAssertEqual(sdk.write(into: book), [])
        XCTAssertEqual(sdk.state(of: template), .current)
        let made = template.appendingPathComponent(".imageflow-sdk")
        XCTAssertEqual(String(decoding: try Data(contentsOf: made.appendingPathComponent("api.json")), as: UTF8.self),
                       "{\n  \"contract\": 1,\n  \"sdk\": \"45fac52bfcfbaddc2355bafe1edd742287b6d12aca7da6a786ce777da0fab08f\",\n  \"generated\": true\n}\n")
        XCTAssertEqual(hexadecimal(SHA256.hash(data: try Data(contentsOf: made.appendingPathComponent("tsconfig.json")))), "ffe6a616c7b7f9f880e25995f9e9040bed1c0fea06d2e00558eac82d44ab6081")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: template.path).sorted(), [".imageflow-sdk", "vendor"])
        XCTAssertFalse(files.fileExists(atPath: made.path + "/old.d.ts"))
        XCTAssertTrue(files.fileExists(atPath: made.path + "/react-runtime/ts5.0/index.d.ts"))
        // The skills somebody else put there stay.
        XCTAssertEqual(try files.subpathsOfDirectory(atPath: book.path + "/.claude/skills").sorted(), ["imageflow-templates", "imageflow-templates/SKILL.md", "own", "own/SKILL.md"])
    }

    func testNothingIsWrittenThroughALink() throws {
        let files = FileManager.default, work = files.temporaryDirectory.appendingPathComponent("authoring-sdk-" + UUID().uuidString)
        defer { try? files.removeItem(at: work) }
        func write(_ path: String, _ text: String) throws {
            let file = work.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        for path in ["types/imageflow/imageflow.d.ts", "types/react/index.d.ts", "types/csstype/index.d.ts", "skills/imageflow-templates/SKILL.md"] { try write(path, "New") }
        let sdk = AuthoringSDK(types: work.appendingPathComponent("types"), skills: work.appendingPathComponent("skills")), skill = ".claude/skills/imageflow-templates"
        // What is a link in the book, and where in the shared folder that leads to.
        for (index, (link, shared)) in [(".claude", "skills/imageflow-templates"), (".claude/skills", "imageflow-templates"), (skill, "")].enumerated() {
            let book = work.appendingPathComponent("Book \(index)"), place = work.appendingPathComponent("shared \(index)"), own = place.appendingPathComponent(shared).appendingPathComponent("SKILL.md")
            try write("Book \(index)/template/index.tsx", "")
            try write("shared \(index)/" + shared + "/SKILL.md", "Shared")
            try files.createDirectory(at: book.appendingPathComponent(link).deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: book.appendingPathComponent(link), withDestinationURL: place)
            XCTAssertEqual(sdk.write(into: book), [skill + " was left as it is, because " + (link == skill ? "it" : link) + " is a link to another place."])
            XCTAssertEqual(try String(contentsOf: own, encoding: .utf8), "Shared")
            XCTAssertNotNil(try? files.destinationOfSymbolicLink(atPath: book.appendingPathComponent(link).path))
            XCTAssertEqual(sdk.state(of: book.appendingPathComponent("template")), .current, "the other one is written")
        }
        try write("Linked/project.json", "")
        try write("shared template/index.tsx", "")
        try files.createSymbolicLink(at: work.appendingPathComponent("Linked/template"), withDestinationURL: work.appendingPathComponent("shared template"))
        XCTAssertEqual(sdk.write(into: work.appendingPathComponent("Linked")), ["template/.imageflow-sdk was left as it is, because template is a link to another place."])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: work.path + "/shared template"), ["index.tsx"])
    }

    func testAnAppWithoutDeclarationsLeavesTheBookAsItIs() throws {
        let files = FileManager.default, work = files.temporaryDirectory.appendingPathComponent("authoring-sdk-" + UUID().uuidString), old = work.appendingPathComponent("template/.imageflow-sdk/api.json")
        defer { try? files.removeItem(at: work) }
        try files.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: old)
        let sdk = AuthoringSDK(types: work.appendingPathComponent("none"), skills: work.appendingPathComponent("none"))
        XCTAssertNil(sdk.state(of: work.appendingPathComponent("template")))
        XCTAssertEqual(sdk.write(into: work).map { $0.hasPrefix("template/.imageflow-sdk could not be written: ") }, [true])
        XCTAssertEqual(try files.subpathsOfDirectory(atPath: work.path).sorted(), ["template", "template/.imageflow-sdk", "template/.imageflow-sdk/api.json"])
    }
}
