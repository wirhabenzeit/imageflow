import Darwin
import Foundation

/// Agents that were connected to the Electron app start its executable as Node, with the path of its bridge:
///   ELECTRON_RUN_AS_NODE=1 …/ImageFlow.app/Contents/MacOS/ImageFlow …/mcp-bridge.cjs --connection FILE
/// This app is no Node. Asked in exactly this way it becomes its own helper, and only that: the path of the bridge is not used, and nothing else can be started so.
///
/// Kept by #803, which removes the rest of what was there for the Electron app. It goes with the release after the one that rewrites the agents' configuration to start the helper
/// itself (`Contents/Helpers/imageflow-mcp --connection FILE`): until every agent that was connected then has been started once by such a release, its configuration still names this
/// executable as Node.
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
