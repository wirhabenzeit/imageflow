#if os(macOS)
import Foundation

/// The apps ImageFlow can add itself to, by their names in src/desktop.ts (`McpClientTarget`).
public enum AgentApp: String, CaseIterable, Sendable {
    case claude, codex, claudeCode = "claude-code", opencode, pi, antigravity

    public var name: String {
        switch self {
        case .claude: "Claude Desktop"
        case .codex: "ChatGPT & Codex"
        case .claudeCode: "Claude Code"
        case .opencode: "OpenCode"
        case .pi: "Pi"
        case .antigravity: "Antigravity"
        }
    }
    /// The last three have a row only when they are on this Mac.
    public var isShownAlways: Bool { self == .claude || self == .codex || self == .claudeCode }
}

public enum AgentAppState: String, Sendable {
    /// `outdated`: added for another copy of ImageFlow. `off`: turned off there. `plugin`: Claude Code has ImageFlow's plugin, which brings the connection itself.
    case added, outdated, off, plugin
}

/// How an agent starts ImageFlow's helper. The connection file is fixed per user, so this stays right for as long as the app is where it is.
public struct AgentLaunch: Codable, Equatable, Sendable {
    public var command: String, args: [String], env: [String: String]
    public init(command: String, args: [String], env: [String: String] = [:]) { (self.command, self.args, self.env) = (command, args, env) }
    public init(helper: URL, connectionFile: URL) { self.init(command: helper.path, args: ["--connection", connectionFile.path]) }

    /// To paste into the settings of any other app.
    public var configuration: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(["mcpServers": ["imageflow": self]])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    /// Whether an entry's command and arguments start this copy of ImageFlow.
    fileprivate func isStarted(by parts: [Any]) -> Bool {
        let words = Set(parts.compactMap { $0 as? String })
        return ([command] + args).allSatisfy(words.contains)
    }
}

public struct AgentAppFailure: LocalizedError, Equatable {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Adds ImageFlow to agent apps through their own programs, and reads from their own files whether they have it, as desktop/mcp-setup.ts does. It writes none of these files itself.
public struct AgentApps: Sendable {
    /// The user's folder, `~/Library/Application Support` and the folders of apps. Tests have others.
    let home: URL, appData: URL
    public let applications: [URL]
    /// The shell whose PATH says where programs are, which an app does not inherit; nil: only the usual folders are looked in.
    let shell: String?

    public init(home: URL, applications: [URL], shell: String?) {
        (self.home, self.applications, self.shell) = (home, applications, shell)
        appData = home.appendingPathComponent("Library/Application Support", isDirectory: true)
    }
    public static let ofUser: AgentApps = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return AgentApps(home: home, applications: [URL(fileURLWithPath: "/Applications", isDirectory: true), home.appendingPathComponent("Applications", isDirectory: true)],
                         shell: ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh")
    }()

    /// The app of a row, for its icon.
    public func application(of app: AgentApp) -> URL? {
        let name = app == .claude ? "Claude.app" : app == .codex ? "ChatGPT.app" : nil
        return name.flatMap { name in applications.map { $0.appendingPathComponent(name) }.first { FileManager.default.fileExists(atPath: $0.path) } }
    }

    // MARK: Programs

    private struct Output { let status: Int32, text: String }

    /// Nothing is ever typed: a program that reads its input gets the end of it.
    private static func run(_ program: String, _ arguments: [String], timeout: TimeInterval = 10) async throws -> String {
        let output = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Output, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: program)
                process.arguments = arguments
                // One that came through npm finds `node` beside itself.
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = [(program as NSString).deletingLastPathComponent, environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
                process.environment = environment
                (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, pipe, pipe)
                do { try process.run() } catch { return continuation.resume(throwing: error) }
                let late = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: late)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                late.cancel()
                continuation.resume(returning: Output(status: process.terminationStatus, text: String(decoding: data.prefix(1 << 20), as: UTF8.self)))
            }
        }
        guard output.status == 0 else {
            let words = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgentAppFailure(words.isEmpty ? (program as NSString).lastPathComponent + " failed." : words)
        }
        return output.text
    }

    /// Where the login shell finds these programs. It is started once.
    private func onShellPath(_ names: [String]) async -> [String] {
        guard let shell else { return [] }
        // `true` keeps the paths of those that are there when the last one is not.
        let script = (names.map { "command -v " + $0 } + ["true"]).joined(separator: "; ")
        // A login file may print lines of its own.
        return ((try? await Self.run(shell, ["-lc", script], timeout: 5)) ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") && names.contains(($0 as NSString).lastPathComponent) }
    }

    /// The first that says its version, and at least `minimum`.
    private static func working(_ candidates: [String], minimum: String? = nil) async -> String? {
        var tried = Set<String>()
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            // The PATH often has one of the installer's folders, or a link into it.
            // The first start of a program can take many seconds on a busy Mac, and one that is given up counts as not there.
            guard tried.insert(URL(fileURLWithPath: path).resolvingSymlinksInPath().path).inserted, let version = try? await run(path, ["--version"], timeout: 15) else { continue }
            if let minimum, !isAtLeast(version, minimum) { continue }
            return path
        }
        return nil
    }
    static func isAtLeast(_ text: String, _ minimum: String) -> Bool {
        guard let match = text.firstMatch(of: #/(\d+\.\d+\.\d+)(-[\w.-]+)?/#) else { return false }
        let order = String(match.1).compare(minimum, options: .numeric)
        // A pre-release of the minimum itself comes before it.
        return order == .orderedDescending || order == .orderedSame && match.2 == nil
    }

    /// The program of an app, the folders its installer uses, which the PATH may lack, and the first version whose `mcp add` works.
    private static func program(of app: AgentApp) -> (command: String, folders: [String], minimum: String?) {
        switch app {
        case .claude: ("", [], nil)
        case .codex: ("codex", [], nil)
        case .claudeCode: ("claude", [".local/bin"], nil)
        // OpenCode 1 has another shape of settings.
        case .opencode: ("opencode", [".opencode/bin"], "2.0.0")
        // An earlier Pi takes `mcp add` for a prompt, and sends it to its model.
        case .pi: ("pi", [".local/bin", ".pi/agent/bin"], "1.0.0")
        // 1.5.22 reads a `--` before the server's command correctly.
        case .antigravity: ("agy", [".local/bin"], "1.5.22")
        }
    }
    private func candidates(_ app: AgentApp, _ onPath: [String]) -> [String] {
        let program = Self.program(of: app), found = onPath.filter { ($0 as NSString).lastPathComponent == program.command }
        // The ChatGPT app has the program with it.
        let bundled = app == .codex ? applications.map { $0.appendingPathComponent("ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path } : []
        return bundled + found + program.folders.map { home.appendingPathComponent($0).appendingPathComponent(program.command).path }
    }
    private func find(_ app: AgentApp) async -> String? {
        let program = Self.program(of: app)
        return await Self.working(candidates(app, await onShellPath([program.command])), minimum: program.minimum)
    }
    /// Those with a row only when they are on this Mac.
    public func found() async -> Set<AgentApp> {
        let apps = AgentApp.allCases.filter { !$0.isShownAlways }, onPath = await onShellPath(apps.map { Self.program(of: $0).command })
        return await withTaskGroup(of: AgentApp?.self) { group in
            for app in apps { group.addTask { await Self.working(candidates(app, onPath), minimum: Self.program(of: app).minimum) != nil ? app : nil } }
            var found = Set<AgentApp>()
            for await app in group { if let app { found.insert(app) } }
            return found
        }
    }

    // MARK: Adding

    /// Adds ImageFlow, in place of an earlier entry. Returns what the user does next. Not for Claude Desktop, which takes an extension (`ClaudeExtension`).
    public func add(_ launch: AgentLaunch, to app: AgentApp) async throws -> String {
        guard let program = await find(app) else {
            let words = switch app {
            case .claude: "Claude Desktop takes an extension."
            case .codex: "Neither the ChatGPT desktop app nor the Codex CLI was found. Install one, or use the configuration from Other apps."
            case .claudeCode: "Claude Code was not found. Install it, or use the configuration from Other apps."
            case .opencode: "OpenCode 2 or later was not found. Install or update it, then try again."
            case .pi: "Pi 1.0 or later was not found. Install it, or use the configuration from Other apps."
            case .antigravity: "Antigravity CLI 1.5.22 or later was not found. Install it, or use the configuration from Other apps."
            }
            throw AgentAppFailure(words)
        }
        func environment(_ flag: String) -> [String] { launch.env.sorted { $0.key < $1.key }.flatMap { [flag, $0.key + "=" + $0.value] } }
        let server = ["--", launch.command] + launch.args
        switch app {
        case .claude: break
        case .codex, .pi: _ = try await Self.run(program, ["mcp", "add", "imageflow"] + environment("--env") + server)
        case .claudeCode:
            // `mcp add` refuses a name that is there. The name comes before `-e`, which reads it as another variable otherwise.
            _ = try? await Self.run(program, ["mcp", "remove", "--scope", "user", "imageflow"])
            _ = try await Self.run(program, ["mcp", "add", "--scope", "user", "imageflow"] + environment("-e") + server)
        case .opencode:
            _ = try await Self.run(program, ["mcp", "add", "--global", "imageflow"] + environment("--env") + server)
            // It writes opencode.json, which an entry in opencode.jsonc overrides.
            if let entry = openCodeEntry("opencode.jsonc"), Self.state(ofOpenCode: entry, launch) != .added {
                throw AgentAppFailure("OpenCode still uses the ImageFlow entry in ~/.config/opencode/opencode.jsonc. Remove that entry, then add ImageFlow again.")
            }
        case .antigravity: _ = try await Self.run(program, ["mcp", "add"] + environment("--env") + ["imageflow"] + server)
        }
        return app == .codex ? "Start a new task to load ImageFlow." : "Start a new session to load ImageFlow."
    }

    // MARK: What has it already

    private func text(_ path: String, in folder: URL? = nil) -> String? { try? String(contentsOf: (folder ?? home).appendingPathComponent(path), encoding: .utf8) }
    /// OpenCode's may have comments and commas at the end.
    private func json(_ path: String, in folder: URL? = nil) -> [String: Any]? {
        guard let data = try? Data(contentsOf: (folder ?? home).appendingPathComponent(path)) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any]
    }
    private func openCodeEntry(_ file: String) -> [String: Any]? {
        ((json(".config/opencode/" + file)?["mcp"] as? [String: Any])?["servers"] as? [String: Any])?["imageflow"] as? [String: Any]
    }
    /// The entry's command has the program and its arguments.
    private static func state(ofOpenCode entry: [String: Any], _ launch: AgentLaunch) -> AgentAppState {
        !launch.isStarted(by: entry["command"] as? [Any] ?? []) ? .outdated : entry["disabled"] as? Bool == true ? .off : .added
    }
    /// The strings of a part of a TOML file, without its comments.
    static func tomlStrings(_ text: String) -> [String] {
        text.matches(of: #/"(?:[^"\\\n]|\\.)*"|'[^'\n]*'|\#.*/#).compactMap { match in
            let token = String(match.0)
            if token.hasPrefix("#") { return nil }
            if token.hasPrefix("'") { return String(token.dropFirst().dropLast()) }
            return try? JSONDecoder().decode(String.self, from: Data(token.utf8))
        }
    }

    /// Reads each app's own files.
    public func installed(_ launch: AgentLaunch) -> [AgentApp: AgentAppState] {
        var states: [AgentApp: AgentAppState] = [:]
        func parts(_ entry: [String: Any]) -> [Any] { [entry["command"] as Any] + (entry["args"] as? [Any] ?? []) }
        func servers(_ file: String) -> [String: Any]? { (json(file)?["mcpServers"] as? [String: Any])?["imageflow"] as? [String: Any] }

        let id = "local.mcpb.imageflow.imageflow", claude = appData.appendingPathComponent("Claude", isDirectory: true)
        if let manifest = json("Claude Extensions/\(id)/manifest.json", in: claude) {
            let server = (manifest["server"] as? [String: Any])?["mcp_config"] as? [String: Any]
            let isOff = json("Claude Extensions Settings/\(id).json", in: claude)?["isEnabled"] as? Bool == false
            states[.claude] = !launch.isStarted(by: server?["args"] as? [Any] ?? []) ? .outdated : isOff ? .off : .added
        }

        if let lines = text(".codex/config.toml")?.split(separator: "\n", omittingEmptySubsequences: false), let start = lines.firstIndex(where: { $0.hasPrefix("[mcp_servers.imageflow]") }) {
            let section = lines[(start + 1)...].prefix { !$0.hasPrefix("[") }.joined(separator: "\n")
            states[.codex] = launch.isStarted(by: Self.tomlStrings(section)) ? .added : .outdated
        }

        if let server = servers(".claude.json") { states[.claudeCode] = launch.isStarted(by: parts(server)) ? .added : .outdated } else {
            let plugins = json(".claude/plugins/installed_plugins.json")?["plugins"] as? [String: Any]
            // One that was installed for a project leaves Claude Code without ImageFlow everywhere else.
            let isEverywhere = (plugins?["imageflow@imageflow"] as? [[String: Any]] ?? []).contains { !["project", "local"].contains($0["scope"] as? String) }
            let isOn = (json(".claude/settings.json")?["enabledPlugins"] as? [String: Any])?["imageflow@imageflow"] as? Bool != false
            if isEverywhere, isOn { states[.claudeCode] = .plugin }
        }

        if let entry = openCodeEntry("opencode.jsonc") ?? openCodeEntry("opencode.json") { states[.opencode] = Self.state(ofOpenCode: entry, launch) }
        for (app, file, off) in [(AgentApp.pi, ".pi/agent/mcp.json", ("enabled", false)), (.antigravity, ".gemini/config/mcp_config.json", ("disabled", true))] {
            guard let entry = servers(file) else { continue }
            states[app] = !launch.isStarted(by: parts(entry)) ? .outdated : entry[off.0] as? Bool == off.1 ? .off : .added
        }
        return states
    }
}

/// The extension that Claude Desktop installs (.mcpb): an archive of its manifest, an icon and a script that starts the helper.
public enum ClaudeExtension {
    /// The shell starts it, whatever modes the files have after Claude has unpacked them, and it says when the app is somewhere else.
    private static let script = """
    #!/bin/sh
    if [ ! -x "$1" ]; then
      echo "ImageFlow is no longer at $1. Open ImageFlow, choose ImageFlow → Connect an Agent… and add it to Claude Desktop again." >&2
      exit 1
    fi
    exec "$@"

    """

    public static func archive(_ launch: AgentLaunch, version: String, tools: [(name: String, description: String)], icon: Data) throws -> Data {
        let repository = "https://github.com/wirhabenzeit/imageflow"
        let manifest: [String: Any] = [
            "manifest_version": "0.2", "name": "imageflow", "display_name": "ImageFlow", "version": version,
            "description": "Check, preview and edit the photo book open in ImageFlow.",
            "long_description": "Connects Claude to the ImageFlow app on this Mac. Keep ImageFlow open with agent access turned on. Edits go through ImageFlow with Undo.",
            "author": ["name": "ImageFlow", "url": repository], "homepage": repository, "documentation": "https://imageflow.uk/mcp", "support": repository + "/issues",
            "repository": ["type": "git", "url": repository + ".git"], "license": "MIT", "keywords": ["photo book", "layout", "design", "macOS"], "icon": "icon.png",
            "server": ["type": "binary", "entry_point": "server/imageflow-mcp.sh",
                       "mcp_config": ["command": "/bin/sh", "args": ["${__dirname}/server/imageflow-mcp.sh", launch.command] + launch.args, "env": launch.env] as [String: Any]] as [String: Any],
            "tools": tools.map { ["name": $0.name, "description": $0.description] }, "compatibility": ["platforms": ["darwin"]],
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return zip([("manifest.json", data, 0o644), ("icon.png", icon, 0o644), ("server/imageflow-mcp.sh", Data(script.utf8), 0o755)])
    }

    /// An archive without compression.
    static func zip(_ entries: [(name: String, data: Data, mode: UInt32)]) -> Data {
        var files = Data(), directory = Data()
        func number<T: FixedWidthInteger>(_ value: T, _ data: inout Data) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        for (name, data, mode) in entries {
            let offset = UInt32(files.count), size = UInt32(data.count), sum = crc32(data), path = Data(name.utf8)
            // Version 2.0, names in UTF-8, stored, 1 January 1980.
            var facts = Data()
            for value in [20, 0x0800, 0, 0, 1 << 5 | 1] as [UInt16] { number(value, &facts) }
            for value in [sum, size, size] { number(value, &facts) }
            for value in [UInt16(path.count), 0] { number(value, &facts) }
            number(0x04034b50 as UInt32, &files)
            files += facts + path + data
            number(0x02014b50 as UInt32, &directory)
            // Made by Unix, so the attributes have the mode.
            number(3 << 8 | 20 as UInt16, &directory)
            directory += facts
            for _ in 0..<3 { number(0 as UInt16, &directory) }
            number((0o100000 | mode) << 16, &directory)
            number(offset, &directory)
            directory += path
        }
        var end = Data()
        number(0x06054b50 as UInt32, &end)
        for value in [0, 0, UInt16(entries.count), UInt16(entries.count)] { number(value, &end) }
        number(UInt32(directory.count), &end)
        number(UInt32(files.count), &end)
        number(0 as UInt16, &end)
        return files + directory + end
    }
    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~0 as UInt32) { sum, byte in (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in value >> 1 ^ (value & 1 == 1 ? 0xEDB8_8320 : 0) } }
    }
}
#endif
