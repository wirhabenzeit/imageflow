import XCTest
import Foundation
import ImageFlowBookCore
@testable import ImageFlowAgents

/// The names of the tools, and the form of their results.
final class ContractTests: XCTestCase {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static let resources = folder.appendingPathComponent("../../Sources/Agents/Resources").standardizedFileURL
    private static let contract = Result { try AgentContract(resources: resources) }

    private func fixture(_ name: String) throws -> JObject {
        try XCTUnwrap(JSONParser.parse(Data(contentsOf: Self.folder.appendingPathComponent("Fixtures/" + name + ".json"))).object)
    }
    private func text(_ json: JSON?) -> String { json.map { AgentValue(Value($0)).text } ?? "undefined" }

    func testToolsAreFoundByTheirNames() throws {
        let contract = try Self.contract.get()
        for item in try XCTUnwrap(fixture("names").array("cases")).items {
            let item = try XCTUnwrap(item.object), called = try XCTUnwrap(item.string("called"))
            do { let tool = try contract.call(called, .record()).tool; XCTAssertEqual(tool.rawValue, item.string("name"), called) }
            catch let error as ArgumentError { XCTAssertEqual(error.message, item.string("error"), called); XCTAssertEqual(error.code, "INVALID_TOOL_ARGUMENTS") }
        }
    }

    /// What JavaScript can say and a Swift string or this check cannot. Nothing else is known to differ.
    func testKnownDifferences() throws {
        let contract = try Self.contract.get()
        func message(_ tool: String, _ arguments: JSON) -> String? { do { _ = try contract.check(tool, arguments); return nil } catch { return (error as? ArgumentError)?.message } }
        // A message or a key is cut after 300 or 80 UTF-16 units: half a character left at the cut is U+FFFD here, a lone surrogate there.
        let key = String(repeating: "a", count: 79) + "😀"
        XCTAssertEqual(message("resolve_sync_conflicts", .record([("project", .string("p")), ("choices", .record([(key, .null)]))])),
                       "choices." + String(repeating: "a", count: 79) + "\u{FFFD}: Invalid option: expected one of \"local\"|\"remote\"")
        // An object where a text or a list with a length limit belongs, which itself has a field `length`: TypeScript adds a second
        // line about that length ("Too small: expected unknown to be >=1").
        XCTAssertEqual(message("rebuild_dependencies", .record([("project", .record([("length", .number(0))]))])), "project: Invalid input: expected string, received object")
    }

    func testResultsAreWrittenAsTheSchemasOrderThem() throws {
        func written<T: AgentResult>(_ type: T.Type, _ value: AgentValue) throws -> String { try AgentValue(encoding: value.decoded(as: type)).text }
        var tools: Set<AgentTool> = []
        for item in try XCTUnwrap(fixture("results").array("cases")).items {
            let item = try XCTUnwrap(item.object), tool = try XCTUnwrap(item.string("tool").flatMap(AgentTool.init)), value = AgentValue(Value(try XCTUnwrap(item["result"])))
            tools.insert(tool)
            XCTAssertEqual(try written(tool.result, value), value.text, tool.rawValue)
        }
        XCTAssertEqual(tools, Set(AgentTool.allCases))
    }
    func testAResultIsMadeOfItsFields() throws {
        let result = ListBooksResult(projects: [.init(project: "b", title: "Book", folder: "/b", writable: true, revision: nil, history: .init(undo: "Add"), more: ["sync": AgentValue(.text("in-sync"))])])
        XCTAssertEqual(try AgentValue(encoding: result).text, #"{"projects":[{"project":"b","title":"Book","folder":"/b","writable":true,"revision":null,"history":{"undo":"Add"},"sync":"in-sync"}]}"#)
        XCTAssertThrowsError(try AgentValue(encoding: [Double.nan]))
    }
    /// Foundation's coders, whose order of keys is another.
    func testTheTypesReadAndWriteWithOtherCoders() throws {
        for item in try XCTUnwrap(fixture("results").array("cases")).items {
            let value = AgentValue(Value(try XCTUnwrap(item.object?["result"])))
            XCTAssertEqual(try sorted(JSONDecoder().decode(AgentValue.self, from: JSONEncoder().encode(value))), sorted(value))
        }
    }
    private func sorted(_ value: AgentValue) -> String {
        func sort(_ value: Value) -> Value {
            switch value {
            case .list(let items): return .list(items.map(sort))
            case .record(let record): return .record(Record(JObject(record.entries.sorted { $0.key.text < $1.key.text }.map { ($0.key.text, sort($0.value).json) })))
            default: return value
            }
        }
        return AgentValue(sort(value.value)).text
    }

    func testTheCatalogNamesEveryTool() throws {
        let contract = try Self.contract.get(), tools = try XCTUnwrap(contract.tools.value.list)
        XCTAssertEqual(tools.map { $0.record?["name"]?.text?.text }, AgentTool.allCases.map(\.rawValue))
        XCTAssertTrue(contract.instructions.contains("list_books"))
        for tool in tools { XCTAssertEqual(tool.record?.entries.map(\.key.text), ["name", "title", "description", "inputSchema", "annotations", "outputSchema"]) }
    }
    /// Nothing but Foundation and the core, so an iPad app can have it (docs/decisions/0018-native-app-swift-session.md).
    func testTheLibraryRunsWithoutTheMac() throws {
        let sources = Self.resources.deletingLastPathComponent()
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let imports = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { $0.contains("import ") && !$0.hasPrefix("/") && !$0.hasPrefix(" ") }
            XCTAssertTrue(imports.allSatisfy { ["import Foundation", "import ImageFlowBookCore"].contains($0) }, file.lastPathComponent)
        }
    }
}

private extension AgentTool {
    var result: any AgentResult.Type {
        switch self {
        case .listBooks: return ListBooksResult.self
        case .getAuthoringContext: return GetAuthoringContextResult.self
        case .inspectBook: return InspectBookResult.self
        case .checkBook: return CheckBookResult.self
        case .applyBookChanges: return ApplyBookChangesResult.self
        case .listBookCheckpoints: return ListBookCheckpointsResult.self
        case .rebuildDependencies: return RebuildDependenciesResult.self
        case .listLibraryTemplates: return ListLibraryTemplatesResult.self
        case .readLibraryTemplate: return ReadLibraryTemplateResult.self
        case .saveTemplateToLibrary: return SaveTemplateToLibraryResult.self
        case .importSources: return ImportSourcesResult.self
        case .renameSource: return RenameSourceResult.self
        case .resolveSyncConflicts: return ResolveSyncConflictsResult.self
        }
    }
}
private extension AgentCall {
    /// The arguments, whichever tool they are for.
    var arguments: any Encodable { Mirror(reflecting: self).children.first!.value as! any Encodable }
}
