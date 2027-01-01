import XCTest
import Foundation
import ImageFlowBookCore
@testable import ImageFlowAgents

/// What agents are told of the arguments, and when these are wrong.
final class RefusalTests: XCTestCase {
    private let contract = AgentContract()
    private static let repository = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../..").standardizedFileURL

    /// What is said of a call, or nil if it is taken.
    private func refusal(_ tool: String, _ arguments: String) throws -> String? {
        do { _ = try contract.call(tool, try JSONParser.parse(Data(arguments.utf8))); return nil } catch let error as ArgumentError { return error.message }
    }

    func testARefusalSaysWhatToChange() throws {
        let hash = String(repeating: "a", count: 64), edit = #""project":"p","expectedRevision":"\#(hash)","idempotencyKey":"k""#
        let draft = #""draft":{"operations":[{"op":"insert_spread","definition":"chapter","ref":"chapter"}]}"#
        for (tool, arguments, wanted) in [
            // The shape of a preview that was meant.
            ("check_book", #"{"project":"p","preview":{"target":{"spread":"bad id!"}}}"#, "preview.target.spread: Use a spread ID"),
            ("check_book", #"{"project":"p","preview":{"target":{"spread":"one","box":"b","page":"top"}}}"#, "preview.target.page: Invalid option: expected one of \"left\"|\"right\""),
            ("check_book", #"{"project":"p","preview":{"target":{"foo":1}}}"#, "preview.target: Use {spread} for a spread"),
            ("check_book", #"{"project":"p","preview":{"target":{"spread":"one","box":"b","element":"c"}}}"#, "preview.target: Use {spread} for a spread"),
            ("check_book", #"{"project":"p","preview":{"target":{"spreads":["s1","s2"]},"columns":2}}"#, "preview: \"columns\" belongs inside preview.target"),
            ("check_book", #"{"project":"p","preview":{"target":{"spreads":["one"]},"maxEdge":127}}"#, "preview: Contact sheets require maxEdge"),
            ("check_book", #"{"project":"p","preview":{"target":{"spread":"one","side":"left","page":"left"}}}"#, "preview.target: "),
            ("check_book", #"{"project":"p","expectedRevision":"\#(hash)","draft":{}}"#, "draft: Give operations, template or both."),
            ("check_book", #"{"project":"p","expectedRevision":"\#(hash)","draft":{"template":"template/maps"}}"#, "draft.template: Use a path relative"),
            ("check_book", #"{"project":"p","expectedRevision":"\#(hash)",\#(draft),"fixtures":{}}"#, "fixtures: Fixture checks cannot be combined"),
            ("check_book", #"{"project":"p","inspect":{"spread":"one","side":"left"}}"#, "inspect: Unrecognized key: \"side\". Name the page of a split sheet with page"),
            // What an argument needs of another.
            ("check_book", #"{"project":"p","preview":{"target":{"page":2}}}"#, "expectedRevision: Page-number previews require"),
            ("check_book", #"{"project":"p",\#(draft)}"#, "expectedRevision: Draft checks require"),
            ("check_book", #"{"project":"p","preview":{"target":{"spread":"$chapter"}}}"#, "preview.target.spread: Batch references such as $chapter"),
            ("check_book", #"{"project":"p","inspect":{"spread":"$chapter"}}"#, "preview.target.spread: Batch references such as $chapter"),
            ("check_book", #"{"project":"p","fixtures":{},"preview":{"target":{"spread":"one"}}}"#, "fixtures: Fixture checks cannot be combined"),
            ("check_book", #"{"project":"p","fixtures":{"cases":["huge"]}}"#, "fixtures.cases[0]: Invalid option"),
            ("inspect_book", #"{"project":"p","view":"elements"}"#, "Element inspection requires one spread or cover: true."),
            ("inspect_book", #"{"project":"p","view":"sources","box":"hero"}"#, "Box and element filters require the elements view."),
            ("inspect_book", #"{"project":"p","view":"sources","sheet":{},"limit":49}"#, "limit: A sheet shows at most 48 photos."),
            ("import_sources", #"{\#(edit),"kind":"file","paths":["inbox/a.gpx"]}"#, "accept: Name the extensions the file parameter accepts."),
            ("import_sources", #"{\#(edit),"kind":"photo","paths":["inbox/a.jpg"],"accept":[".jpg"]}"#, "accept: accept is only for kind file."),
            ("import_sources", #"{\#(edit),"kind":"photo","paths":["photos/a.jpg"]}"#, "paths[0]: Use a path relative to the book folder, inside inbox."),
            ("get_authoring_context", #"{"project":"p","includeSource":["project.json"]}"#, "includeSource[0]: Use a path relative to the book folder, inside template or texts."),
        ] {
            let said = try XCTUnwrap(refusal(tool, arguments), arguments)
            XCTAssertTrue(said.hasPrefix(wanted), arguments + "\n" + said)
        }
        for (tool, arguments) in [
            ("check_book", #"{"project":"p","expectedRevision":"\#(hash)","preview":{"target":{"page":2}}}"#),
            ("check_book", #"{"project":"p","expectedRevision":"\#(hash)",\#(draft),"preview":{"target":{"spread":"$chapter"}},"inspect":{"spread":"$chapter"}}"#),
            ("check_book", #"{"project":"p","preview":{"target":{"spread":"one","page":"left","box":"hero"}},"inspect":{"spread":"one","page":"left","box":"hero"}}"#),
            ("check_book", #"{"project":"p","preview":{"target":{"spread":"one","page":"left"}}}"#),
            ("check_book", #"{"project":"p","expectedRevision":"\#(hash)","draft":{"template":"inbox/draft"},"fixtures":{}}"#),
            ("check_book", #"{"project":"p","fixtures":{"formats":"all","preview":{}}}"#),
            ("inspect_book", #"{"project":"p","view":"elements","spread":"one","page":"right","element":"map"}"#),
            ("import_sources", #"{\#(edit),"kind":"file","paths":["inbox/a.gpx"],"accept":[".gpx"]}"#),
        ] { XCTAssertNil(try refusal(tool, arguments), arguments) }
    }

    func testCommandsAreCheckedBeforeTheyAreCarriedOut() throws {
        func refusal(_ commands: String) throws -> String? {
            try self.refusal("apply_book_changes", #"{"project":"p","expectedRevision":"\#(String(repeating: "a", count: 64))","idempotencyKey":"k","label":"Change","operations":\#(commands)}"#)
        }
        for command in [
            #"{"op":"set_title","title":"Book","unexpected":true}"#, #"{"op":"paint"}"#,
            #"{"op":"set_parameter","scope":"document","spread":"one","key":"paper","value":"white"}"#, #"{"op":"set_parameter","scope":"box","spread":"one","key":"caption","value":true}"#,
            #"{"op":"move_spread","spread":"two"}"#, #"{"op":"move_spread","spread":"constructor","after":null}"#, #"{"op":"move_spread","spread":"$__proto__","after":null}"#,
            #"{"op":"insert_spread","definition":"main","boxes":{"hero":{"photo":"p1","unexpected":true}}}"#, #"{"op":"insert_page_pair","pages":{}}"#,
            #"{"op":"set_crop","spread":"one","box":"hero","centerX":-0.1,"centerY":0.5,"zoom":1}"#, #"{"op":"set_crop","spread":"one","box":"hero","centerX":0.5,"centerY":0.5,"zoom":1,"rotation":45}"#,
            #"{"op":"set_photo_metadata","photo":"p1","values":{"path":"/outside.jpg"}}"#,
        ] { XCTAssertNotNil(try refusal("[" + command + "]"), command) }
        let title = #"{"op":"set_title","title":"Book"}"#
        XCTAssertNotNil(try refusal("[]"))
        XCTAssertNotNil(try refusal("[" + Array(repeating: title, count: 101).joined(separator: ",") + "]"))
        XCTAssertNil(try refusal("[" + Array(repeating: title, count: 100).joined(separator: ",") + "]"))

        // The reference has an example of every command, and each is one.
        let page = try String(contentsOf: Self.repository.appendingPathComponent("docs/template-api/project-commands.md"), encoding: .utf8)
        let examples = page.matches(of: /`(\{"op":.*?\})`/).map { String($0.1) }
        XCTAssertNil(try refusal("[" + examples.joined(separator: ",") + "]"))
        let named = try examples.map { try XCTUnwrap(JSONParser.parse(Data($0.utf8)).object?.string("op")) }
        XCTAssertEqual(named.sorted(), AgentSchema.commandNames.sorted())
    }

    /// A program puts the whole list into the context of its agent before the first call.
    func testEveryArgumentIsDescribedAndTheListStaysSmall() throws {
        var told = 0, answers = 0
        for tool in ToolSchema.all {
            XCTAssertTrue((1...40).contains(tool.title.count), tool.name)
            XCTAssertTrue((1...400).contains(tool.description.count), tool.name)
            XCTAssertEqual(undescribed(tool.arguments, tool.name), [])
            guard case .object(let fields, true) = tool.result.kind else { XCTFail(tool.name); continue }
            XCTAssertFalse(fields.list.isEmpty, tool.name)
            let listed = try XCTUnwrap(tool.listed.record)
            told += tool.title.utf16.count + tool.description.utf16.count + AgentValue(try XCTUnwrap(listed["inputSchema"])).text.utf16.count
            answers += AgentValue(try XCTUnwrap(listed["outputSchema"])).text.utf16.count
        }
        XCTAssertLessThanOrEqual(told, 63_000)
        XCTAssertLessThanOrEqual(answers, 35_500)
        let topics = try JSONParser.parse(Data(contentsOf: Self.repository.appendingPathComponent("docs/template-api/topics.json"))).array?.items.compactMap { $0.object?.string("id") }
        XCTAssertEqual(AgentSchema.topics, topics)
    }
    /// The fields, at any depth, of which an agent is not told what they mean.
    private func undescribed(_ schema: AgentSchema, _ path: String, isNamed: Bool = false) -> [String] {
        func isDescribed(_ schema: AgentSchema) -> Bool {
            switch schema.kind {
            case .described: true
            case .optional(let inner), .nullable(let inner), .defaulted(let inner, _): isDescribed(inner)
            default: false
            }
        }
        let isNamed = isNamed || isDescribed(schema), bare = schema.bare
        switch bare.kind {
        case .object(let fields, _):
            return fields.list.flatMap { field -> [String] in
                // What tells the shapes of a union apart is described with the shape.
                let isConstant = if case .constant = field.schema.bare.kind { true } else { false }
                return (isDescribed(field.schema) || isConstant && isNamed ? [] : [path + "." + field.name]) + undescribed(field.schema, path + "." + field.name)
            }
        case .array(let item), .record(_, let item): return undescribed(item, path + "[]", isNamed: isNamed)
        case .union(let options): return options.flatMap { undescribed($0.schema, path, isNamed: isNamed) }
        case .command(let options): return options.flatMap { undescribed($0.schema, path) }
        default: return []
        }
    }
}
