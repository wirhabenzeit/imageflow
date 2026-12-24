import AgentHelper
import Foundation
import ImageFlowAgentLink
import MCP

// Contents/Helpers/imageflow-mcp --connection FILE
let arguments = CommandLine.arguments
func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}
guard arguments.count == 3, arguments[1] == "--connection", !arguments[2].isEmpty else { fail("Usage: imageflow-mcp --connection <ImageFlow connection file>") }
guard let executable = HelperLaunch.executable() else { fail("imageflow-mcp does not find the app it belongs to.") }
let contents = URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent()
let resources = contents.appendingPathComponent("Resources")
let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))
do {
    let helper = try await AgentHelper(
        connectionFile: URL(fileURLWithPath: arguments[2]).path, version: info?["CFBundleShortVersionString"] as? String ?? "0.0.0",
        contract: resources.appendingPathComponent("agents"), skills: resources.appendingPathComponent("skills"), transport: StdioTransport())
    try await helper.run()
} catch { fail("ImageFlow's agent helper stopped: " + error.localizedDescription) }
