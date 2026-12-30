import Darwin
import Foundation

/// Agents that were connected to the Electron app start its executable as Node, with the path of its bridge:
///   ELECTRON_RUN_AS_NODE=1 …/ImageFlow.app/Contents/MacOS/ImageFlow …/mcp-bridge.cjs --connection FILE
/// This app is no Node. Asked in exactly this way it becomes its own helper, and only that: the path of the bridge is not used, and nothing else can be started so.
///
/// **To be removed with 1.3.0** (ADR 0018, #803), and not before. No release rewrites the agents' configuration by itself. The 1.2.x are the first that write it to start the helper
/// (`Contents/Helpers/imageflow-mcp --connection FILE`), and only when the user presses Update in Settings → Agents, which shows an entry of the Electron app as outdated
/// (`AgentApps.installed`). Until then the entry names this executable as Node, and without this its agent gets no ImageFlow.
public enum HelperLaunch {
    public static let helper = "imageflow-mcp"

    /// The connection file, if the app was started as above.
    static func connectionFile(_ arguments: [String], _ environment: [String: String]) -> String? {
        guard environment["ELECTRON_RUN_AS_NODE"] == "1", arguments.count == 4, arguments[2] == "--connection", !arguments[3].isEmpty else { return nil }
        return (arguments[1] as NSString).lastPathComponent == "mcp-bridge.cjs" ? arguments[3] : nil
    }
    /// The helper of the app whose executable this is, whatever the process was told it is called.
    static func helper(besideExecutable executable: String) -> String {
        let contents = URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent()
        return contents.appendingPathComponent("Helpers/" + helper).path
    }
    /// The real path of this process's executable. Not `arguments[0]`, which the caller chooses.
    public static func executable() -> String? {
        var size = UInt32(0)
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0, let real = realpath(buffer, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// To be called first of all. Returns if the app was not started as a bridge; else the process is the helper from here on, or ends.
    public static func becomeHelperIfAsked() {
        guard let file = connectionFile(CommandLine.arguments, ProcessInfo.processInfo.environment) else { return }
        unsetenv("ELECTRON_RUN_AS_NODE")
        if let path = executable().map(helper(besideExecutable:)) {
            var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup("--connection"), strdup(file), nil]
            execv(path, &arguments)
        }
        fputs("ImageFlow could not start its agent helper: \(String(cString: strerror(errno)))\n", stderr)
        exit(1)
    }
}
