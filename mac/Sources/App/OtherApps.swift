import AppKit
import ImageFlowAgentTools
import ImageFlowBookCore
import ImageFlowOpenBook
import ImageFlowPictures

/// The other programs on this Mac that ImageFlow puts something into or asks something of. A check has a home of its own for them (`IMAGEFLOW_TEST_HOME`), starts none of them, and never sees the user's.
@MainActor
enum OtherApps {
    static let home: URL = {
        guard BookJobs.automated else { return FileManager.default.homeDirectoryForCurrentUser }
        let given = CheckMode.environment["IMAGEFLOW_TEST_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        return given.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-no-home-" + UUID().uuidString, isDirectory: true)
    }()

    static let agents = BookJobs.automated ? AgentApps(home: home, applications: [home.appendingPathComponent("Applications", isDirectory: true)], shell: nil) : .ofUser
    static let lightroom: LightroomApp? = Bundle.main.resourceURL.map { resources in
        guard BookJobs.automated else { return LightroomApp(resources: resources) }
        return LightroomApp(resources: resources, home: home) { program, arguments in
            // It never runs in a check, and opening it is only noted.
            guard program.hasSuffix("/open") else { return false }
            await Outside.note(arguments.joined(separator: " "))
            return true
        }
    }

    /// The helper that agents start, and where it finds this app.
    static func agentLaunch(_ userData: URL) -> AgentLaunch {
        AgentLaunch(helper: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/imageflow-mcp"), connectionFile: userData.appendingPathComponent("mcp-connection.json"))
    }

    /// Claude Desktop installs the extension itself, after asking in a window of its own.
    static func offerExtension(_ launch: AgentLaunch, in userData: URL, version: String) async throws -> String {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("agents", isDirectory: true) else { throw EditorError("This copy of the app has no resources.") }
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("mcp-catalog.json"))) as? [String: Any]
        let tools = (catalog?["tools"] as? [[String: Any]] ?? []).compactMap { tool in (tool["name"] as? String).map { (name: $0, description: tool["description"] as? String ?? "") } }
        let file = userData.appendingPathComponent("ImageFlow.mcpb")
        try ClaudeExtension.archive(launch, version: version, tools: tools, icon: Data(contentsOf: folder.appendingPathComponent("extension-icon.png"))).write(to: file, options: .atomic)
        let claude = BookJobs.automated ? agents.application(of: .claude) : NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")
        guard let claude else {
            Outside.show(file)
            throw EditorError("Claude Desktop was not found. Install it, then open ImageFlow.mcpb from the folder shown in Finder.")
        }
        Outside.note(file.path)
        if !BookJobs.automated { _ = try await NSWorkspace.shared.open([file], withApplicationAt: claude, configuration: NSWorkspace.OpenConfiguration()) }
        return "Choose Install in Claude Desktop."
    }
}
