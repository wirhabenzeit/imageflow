import Foundation
import XCTest
@testable import ImageFlowAgentTools

/// As tests/mcp-setup.test.ts, in a home of their own: no program and no setting of the account is used.
final class AgentAppsTests: XCTestCase {
    private var home: URL!
    private let launch = AgentLaunch(helper: URL(fileURLWithPath: "/Applications/Image Flow.app/Contents/Helpers/imageflow-mcp"), connectionFile: URL(fileURLWithPath: "/Users/me/Library/Application Support/ImageFlow/mcp-connection.json"))
    private var apps: AgentApps { AgentApps(home: home, applications: [home.appendingPathComponent("Applications")], shell: nil) }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-agents-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func write(_ path: String, _ text: String, mode: Int = 0o644) throws {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }
    private func write(_ path: String, _ json: [String: Any]) throws { try write(path, String(decoding: JSONSerialization.data(withJSONObject: json), as: UTF8.self)) }
    private func entry(_ command: String? = nil, _ more: [String: Any] = [:]) -> [String: Any] { ["command": command ?? launch.command, "args": launch.args].merging(more) { $1 } }
    /// A stand-in that notes what it is told, one argument a line.
    private func program(_ path: String, version: String) throws {
        try write(path, "#!/bin/sh\nif [ \"$1\" = --version ]; then echo '\(version)'; exit; fi\nfor one in \"$@\"; do echo \"$one\" >> '\(home.path)/log'; done\necho . >> '\(home.path)/log'\n", mode: 0o755)
    }
    private func told() throws -> [[String]] {
        defer { try? FileManager.default.removeItem(at: home.appendingPathComponent("log")) }
        return try String(contentsOf: home.appendingPathComponent("log"), encoding: .utf8).components(separatedBy: ".\n").dropLast().map { $0.split(separator: "\n").map(String.init) }
    }

    func testWhatHasItIsReadFromTheAppsOwnFiles() throws {
        XCTAssertEqual(apps.installed(launch), [:])
        let manifest = "Library/Application Support/Claude/Claude Extensions/local.mcpb.imageflow.imageflow/manifest.json"
        try write(manifest, ["server": ["mcp_config": ["args": ["server/imageflow-mcp.sh", launch.command] + launch.args]]])
        func toml(_ command: String) -> String { "[mcp_servers.imageflow]\ncommand = \"\(command)\"\nargs = [\"--connection\", \"\(launch.args[1])\"]\n\n[mcp_servers.other]\ncommand = \"\(launch.command)\"\n" }
        try write(".codex/config.toml", toml(launch.command))
        try write(".claude/plugins/installed_plugins.json", ["plugins": ["imageflow@imageflow": [["scope": "user"]]]])
        // Comments and a comma at the end, and this file is asked before the other.
        try write(".config/opencode/opencode.json", ["mcp": ["servers": ["imageflow": ["command": ["/elsewhere"]]]]])
        try write(".config/opencode/opencode.jsonc", "{ // servers\n \"mcp\": { \"servers\": { \"imageflow\": { \"command\": [\"\(launch.command)\", \"--connection\", \"\(launch.args[1])\"], \"disabled\": true, /* off */ }, } } }")
        try write(".pi/agent/mcp.json", ["mcpServers": ["imageflow": entry()]])
        try write(".gemini/config/mcp_config.json", ["mcpServers": ["imageflow": entry(nil, ["disabled": true])]])
        XCTAssertEqual(apps.installed(launch), [.claude: .added, .codex: .added, .claudeCode: .plugin, .opencode: .off, .pi: .added, .antigravity: .off])

        // Another copy of ImageFlow, such as the Electron app, and one whose path has this one's in it.
        try write(".codex/config.toml", toml("/Users/me" + launch.command) + "# \"\(launch.command)\"\n")
        try write(".claude.json", ["mcpServers": ["imageflow": entry("/Applications/ImageFlow.app/Contents/MacOS/ImageFlow")]])
        try write("Library/Application Support/Claude/Claude Extensions Settings/local.mcpb.imageflow.imageflow.json", ["isEnabled": false])
        try write(".pi/agent/mcp.json", ["mcpServers": ["imageflow": entry(nil, ["enabled": false])]])
        let now = apps.installed(launch)
        XCTAssertEqual([now[.codex], now[.claudeCode], now[.claude], now[.pi]], [.outdated, .outdated, .off, .off])
        // One for a project leaves it out everywhere else.
        try write(".claude.json", [:])
        try write(".claude/plugins/installed_plugins.json", ["plugins": ["imageflow@imageflow": [["scope": "project"]]]])
        XCTAssertNil(apps.installed(launch)[.claudeCode])
    }

    func testAddingGoesThroughTheAppsOwnPrograms() async throws {
        do {
            _ = try await apps.add(launch, to: .claudeCode)
            XCTFail("There is no Claude Code")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Claude Code was not found")) }
        try program(".local/bin/claude", version: "2.4.0 (Claude Code)")
        try program(".opencode/bin/opencode", version: "opencode v2.5.1")
        try program(".local/bin/pi", version: "0.98.0")
        try program(".pi/agent/bin/pi", version: "1.10.0")
        try program(".local/bin/agy", version: "1.5.9")
        try program("Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", version: "codex 1.0.0")
        let found = await apps.found(), server = ["--", launch.command] + launch.args
        XCTAssertEqual(found, [.opencode, .pi], "Antigravity is too old")
        _ = try await apps.add(launch, to: .claudeCode)
        XCTAssertEqual(try told(), [["mcp", "remove", "--scope", "user", "imageflow"], ["mcp", "add", "--scope", "user", "imageflow"] + server])
        _ = try await apps.add(launch, to: .codex)
        _ = try await apps.add(launch, to: .pi)
        XCTAssertEqual(try told(), Array(repeating: ["mcp", "add", "imageflow"] + server, count: 2))
        _ = try await apps.add(AgentLaunch(command: "/x", args: [], env: ["A": "1"]), to: .opencode)
        XCTAssertEqual(try told(), [["mcp", "add", "--global", "imageflow", "--env", "A=1", "--", "/x"]])
        try write(".config/opencode/opencode.jsonc", ["mcp": ["servers": ["imageflow": ["command": ["/elsewhere"]]]]])
        do {
            _ = try await apps.add(launch, to: .opencode)
            XCTFail("The other file overrides it")
        } catch { XCTAssertTrue(error.localizedDescription.contains("opencode.jsonc")) }
        XCTAssertTrue(AgentApps.isAtLeast("v2.0.0", "2.0.0"))
        XCTAssertFalse(AgentApps.isAtLeast("2.0.0-alpha.1", "2.0.0"))
    }

    // MARK: Programs that do not end

    private func shell(_ script: String, timeout: TimeInterval = 20) async throws -> String { try await AgentApps.run("/bin/sh", ["-c", script], timeout: timeout) }
    private func text(_ name: String) -> String { ((try? String(contentsOf: home.appendingPathComponent(name), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private func isRunning(_ name: String) throws -> Bool { kill(try XCTUnwrap(pid_t(text(name))), 0) == 0 }

    func testARunEndsWithItsProgramAlsoWhenAnotherKeepsItsOutput() async throws {
        let begun = ContinuousClock.now
        let said = try await shell("sleep 60 & echo $! > '\(home.path)/left'; echo done")
        XCTAssertEqual(said, "done\n")
        XCTAssertLessThan(ContinuousClock.now - begun, .seconds(15))
        // It is not the program's end that ends it, nor ours.
        XCTAssertTrue(try isRunning("left"))
        kill(try XCTUnwrap(pid_t(text("left"))), SIGKILL)
        // What is left may go on printing.
        _ = try await shell("(sleep 0.3; echo more; echo alive > '\(home.path)/after') & echo done")
        for _ in 0..<500 where text("after").isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(text("after"), "alive")
        do { _ = try await shell("sleep 60 & echo $! > '\(home.path)/left'; echo no; exit 3"); XCTFail("failed") } catch { XCTAssertEqual(error.localizedDescription, "no") }
        kill(try XCTUnwrap(pid_t(text("left"))), SIGKILL)
        let much = try await shell("head -c 3000000 /dev/zero | tr '\\0' a")
        XCTAssertEqual(much.utf8.count, 1 << 20)
    }

    func testAProgramThatHeedsNothingIsEndedWhenItsTimeIsUp() async throws {
        let begun = ContinuousClock.now
        do {
            _ = try await shell("trap '' TERM; echo $$ > '\(home.path)/pid'; echo begun; while :; do sleep 1; done", timeout: 1)
            XCTFail("It never ends")
        } catch { XCTAssertEqual(error.localizedDescription, "begun") }
        XCTAssertLessThan(ContinuousClock.now - begun, .seconds(15))
        XCTAssertFalse(try isRunning("pid"))
    }

    func testAProgramWhoseTimeIsUpHasFailedWhateverItSaysOfItself() async throws {
        do {
            _ = try await shell("trap 'exit 0' TERM; echo begun; while :; do sleep 0.05; done", timeout: 0.5)
            XCTFail("Its time was up")
        } catch {
            // The shell may add that its `sleep` was stopped.
            XCTAssertTrue(error.localizedDescription.hasPrefix("begun"), "\(error.localizedDescription)")
        }
    }

    func testRunsLeaveNoPipeBehindWhileWhatTheyStartedGoesOn() async throws {
        func pipes() -> Int {
            let open = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd"))?.compactMap { Int32($0) } ?? []
            return open.count { var file = stat(); return fstat($0, &file) == 0 && file.st_mode & S_IFMT == S_IFIFO }
        }
        let before = pipes()
        var left: [pid_t] = []
        defer { for one in left { kill(one, SIGKILL) } }
        for _ in 0..<15 {
            let output = try await ProgramRun(lingering: 0.3).output(of: "/bin/sh", ["-c", "sleep 60 & echo $!"], [:], within: 20)
            XCTAssertTrue(output.succeeded)
            left.append(try XCTUnwrap(pid_t(output.text.trimmingCharacters(in: .whitespacesAndNewlines))))
        }
        for _ in 0..<1000 where pipes() > before { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertLessThanOrEqual(pipes(), before)
        XCTAssertTrue(left.allSatisfy { kill($0, 0) == 0 }, "they still run")
    }

    func testWhoGivesUpDoesNotWaitForTheProgram() async throws {
        let script = "echo $$ > '\(home.path)/pid'; exec sleep 60"
        let run = Task { try await AgentApps.run("/bin/sh", ["-c", script], timeout: 60) }
        for _ in 0..<1000 where text("pid").isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let begun = ContinuousClock.now
        run.cancel()
        do { _ = try await run.value; XCTFail("given up") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(ContinuousClock.now - begun, .seconds(10))
        for _ in 0..<1000 where try isRunning("pid") { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(try isRunning("pid"))
        // One that was given up before starts nothing.
        let other = "echo > '\(home.path)/started'"
        let late = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await AgentApps.run("/bin/sh", ["-c", other]) }
        do { _ = try await late.value; XCTFail("given up") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("started").path))
    }

    /// A second end would stop the test: the continuation is a checked one. A lost one would hang it.
    func testTheEndTheLimitAndGivingUpMeet() async throws {
        await withTaskGroup(of: Void.self) { group in
            for number in 0..<60 {
                group.addTask {
                    let run = Task { try await AgentApps.run("/bin/sh", ["-c", "sleep 0.05; echo done"], timeout: number % 3 == 0 ? 0.05 : 20) }
                    if number % 3 == 1 { try? await Task.sleep(for: .milliseconds(40 + number)); run.cancel() }
                    switch await run.result {
                    case .success(let said): XCTAssertEqual(said, "done\n")
                    case .failure(let error): XCTAssertTrue(number % 3 == 0 ? error is AgentAppFailure : number % 3 == 1 && error is CancellationError, "\(number): \(error)")
                    }
                }
            }
        }
    }

    func testTheExtensionOfClaudeDesktopIsAnArchiveThatStartsTheHelper() throws {
        let file = home.appendingPathComponent("ImageFlow.mcpb"), icon = Data([1, 2, 3])
        try ClaudeExtension.archive(launch, version: "1.2.3", tools: [("list_books", "Lists them")], icon: icon).write(to: file)
        func run(_ program: String, _ arguments: [String]) throws -> (Int32, String) {
            let process = Process(), pipe = Pipe()
            (process.executableURL, process.arguments, process.standardOutput, process.standardError) = (URL(fileURLWithPath: program), arguments, pipe, pipe)
            try process.run()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return (process.terminationStatus, text)
        }
        XCTAssertEqual(try run("/usr/bin/unzip", ["-q", file.path, "-d", home.appendingPathComponent("out").path]).0, 0)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: home.appendingPathComponent("out/manifest.json"))) as! [String: Any], server = manifest["server"] as! [String: Any]
        XCTAssertEqual((server["mcp_config"] as! [String: Any])["args"] as! [String], ["${__dirname}/server/imageflow-mcp.sh", launch.command] + launch.args)
        XCTAssertEqual(manifest["version"] as? String, "1.2.3")
        let script = home.appendingPathComponent("out/server/imageflow-mcp.sh").path
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: script))
        XCTAssertEqual(try run("/bin/sh", [script, "/bin/echo", "started"]).1, "started\n")
        XCTAssertTrue(try run("/bin/sh", [script, "/missing/ImageFlow"]).1.contains("no longer at /missing/ImageFlow"))
    }
}
