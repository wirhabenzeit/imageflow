import XCTest
import Foundation
import ImageFlowBookCore
@testable import ImageFlowAgents

/// The names of the tools, and the form of their results.
final class ContractTests: XCTestCase {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static let sources = folder.appendingPathComponent("../../Sources/Agents").standardizedFileURL
    private let contract = AgentContract()

    private func fixture(_ name: String) throws -> Record {
        try XCTUnwrap(Value(parsing: Data(contentsOf: Self.folder.appendingPathComponent("Fixtures/" + name + ".json"))).record)
    }
    private func text(_ json: Value?) -> String { json?.jsonText ?? "undefined" }

    func testToolsAreFoundByTheirNames() throws {
        for item in try XCTUnwrap(fixture("names")["cases"]?.list) {
            let item = try XCTUnwrap(item.record), called = try XCTUnwrap(item.string("called"))
            do { let tool = try contract.call(called, .record(Record())).tool; XCTAssertEqual(tool.rawValue, item.string("name"), called) }
            catch let error as ArgumentError { XCTAssertEqual(error.message, item.string("error"), called); XCTAssertEqual(error.code, "INVALID_TOOL_ARGUMENTS") }
        }
    }

    func testResultsAreWrittenAsTheSchemasOrderThem() throws {
        func written<T: AgentResult>(_ type: T.Type, _ value: Value) throws -> String { try Value(encoding: value.decoded(as: type)).jsonText }
        var tools: Set<AgentTool> = []
        for item in try XCTUnwrap(fixture("results")["cases"]?.list) {
            let item = try XCTUnwrap(item.record), tool = try XCTUnwrap(item.string("tool").flatMap(AgentTool.init)), value = try XCTUnwrap(item["result"])
            tools.insert(tool)
            XCTAssertEqual(try written(tool.result, value), value.jsonText, tool.rawValue)
        }
        XCTAssertEqual(tools, Set(AgentTool.allCases))
    }
    private func sorted(_ value: Value) -> String {
        func sort(_ value: Value) -> Value {
            switch value {
            case .list(let items): return .list(items.map(sort))
            case .record(let record): return .record(Record(record.entries.sorted { $0.key.text < $1.key.text }.map { ($0.key, sort($0.value)) }))
            default: return value
            }
        }
        return sort(value).jsonText
    }

    /// What agents are told and the Swift types follow from the schemas. Both are files, so that a change of a schema shows what it changes: the first for agents
    /// (`scripts/compat-api.mjs` compares it with what 1.0 had), the second for the app. `npm run generate:agent-contract` writes them.
    func testTheFilesAreWhatTheSchemasSay() throws {
        let catalog = Value.record(Record([("instructions", .string(contract.instructions)), ("tools", contract.tools)]))
        for (file, text) in [(Self.folder.appendingPathComponent("Fixtures/mcp-catalog.json"), Self.indentedByOne(catalog)),
                             (Self.sources.appendingPathComponent("ContractTypes.generated.swift"), ContractTypes.text(of: ToolSchema.all))] {
            if ProcessInfo.processInfo.environment["IMAGEFLOW_WRITE_AGENT_CONTRACT"] != nil { try Data(text.utf8).write(to: file) }
            let written = try String(contentsOf: file, encoding: .utf8)
            guard written != text else { continue }
            let lines = zip(written.split(separator: "\n", omittingEmptySubsequences: false), text.split(separator: "\n", omittingEmptySubsequences: false)).enumerated().first { $1.0 != $1.1 }
            XCTFail("\(file.lastPathComponent) is not what the schemas say. Run `npm run generate:agent-contract`, and look at what it changes. Line \((lines?.offset ?? 0) + 1): \(lines.map { "\($1.0)\n\($1.1)" } ?? "its length")")
        }
    }

    /// `JSON.stringify(value, null, 1)`
    private static func indentedByOne(_ value: Value) -> String {
        String(decoding: JSONText.file(value.record!), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map { $0.dropFirst($0.prefix { $0 == " " }.count / 2) }.joined(separator: "\n")
    }

    func testTheCatalogNamesEveryTool() throws {
        let tools = try XCTUnwrap(contract.tools.list)
        XCTAssertEqual(tools.map { $0.record?["name"]?.text?.text }, AgentTool.allCases.map(\.rawValue))
        XCTAssertTrue(contract.instructions.contains("list_books"))
        for tool in tools { XCTAssertEqual(tool.record?.entries.map(\.key.text), ["name", "title", "description", "inputSchema", "annotations", "outputSchema"]) }
    }
    /// One list of what there is to ask for: an operation that is new to the book is offered here, or said not to be.
    func testAgentsAreOfferedEveryOperationThatIsForThem() {
        XCTAssertEqual(AgentSchema.commandNames.sorted(), OperationName.offered.map(\.rawValue).sorted())
    }
    /// Nothing but Foundation and the core, so an iPad app can have it (docs/decisions/0018-native-app-swift-session.md).
    func testTheLibraryRunsWithoutTheMac() throws {
        for file in try FileManager.default.contentsOfDirectory(at: Self.sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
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
