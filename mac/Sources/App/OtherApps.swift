import AppKit
import ImageFlowAgentTools
import ImageFlowAgents
import ImageFlowBookCore
import ImageFlowOpenBook
import ImageFlowPictures

/// The other programs on this Mac that ImageFlow puts something into or asks something of.
@MainActor
struct OtherApps {
    let agents: AgentApps, lightroom: LightroomApp?
    /// Where Claude Desktop is, and what opens a file with a program.
    let claude: @MainActor () -> URL?, open: @MainActor (_ file: URL, _ program: URL) async throws -> Void

    /// The helper that agents start, and where it finds this app.
    static func agentLaunch(_ userData: URL) -> AgentLaunch {
        AgentLaunch(helper: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/imageflow-mcp"), connectionFile: userData.appendingPathComponent("mcp-connection.json"))
    }

    /// Claude Desktop installs the extension itself, after asking in a window of its own.
    func offerExtension(_ launch: AgentLaunch, in userData: URL, version: String, _ ports: AppPorts) async throws -> String {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("agents", isDirectory: true) else { throw EditorError("This copy of the app has no resources.") }
        let tools = (AgentContract().tools.list ?? []).compactMap(\.record).compactMap { tool in tool["name"]?.text.map { (name: $0.text, description: tool["description"]?.text?.text ?? "") } }
        let file = userData.appendingPathComponent("ImageFlow.mcpb")
        try ClaudeExtension.archive(launch, version: version, tools: tools, icon: Data(contentsOf: folder.appendingPathComponent("extension-icon.png"))).write(to: file, options: .atomic)
        guard let claude = claude() else {
            ports.show(file)
            throw EditorError("Claude Desktop was not found. Install it, then open ImageFlow.mcpb from the folder shown in Finder.")
        }
        try await open(file, claude)
        return "Choose Install in Claude Desktop."
    }
}
