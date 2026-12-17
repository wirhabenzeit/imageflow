import XCTest
@testable import NativeCanvas

@MainActor
final class EditingTests: XCTestCase {
    struct WorkerTimeout: Error {}

    func waitFor(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw WorkerTimeout()
    }

    func testMovesCoalesceAndSwitchWaitsForFinish() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("fixture.sh")
        let source = #"""
        echo '{"id":0}'
        while read -r command; do
          id=$(echo "$command" | /usr/bin/plutil -extract id raw -o - -)
          echo "$command" >> "$1/commands"
          echo "{\"id\":$id}"
        done
        """#
        try source.write(to: script, atomically: true, encoding: .utf8)
        let session = EditingSession()
        session.start(directory: directory, env: ["CANVAS_NODE": "/bin/sh", "CANVAS_WORKER": script.path])
        defer {
            session.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        try await waitFor { session.ready }
        let rect = CGRect(x: 100, y: 100, width: 800, height: 404)
        session.open(1, rect)
        session.move(rect.offsetBy(dx: 10, dy: 0))
        session.move(rect.offsetBy(dx: 20, dy: 0))
        try await waitFor { session.status == "Editing in ImageFlow" }
        session.open(2, rect)
        try await waitFor { session.liveSheet == 2 && session.status == "Editing in ImageFlow" }
        session.move(nil)
        try await waitFor { session.liveSheet == nil }
        let lines = try String(contentsOf: directory.appendingPathComponent("edits/commands")).split(separator: "\n")
        let commands = try lines.map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        XCTAssertEqual(commands.compactMap { $0["action"] as? String }, ["open", "move", "finish", "open", "finish"])
        XCTAssertEqual((commands[1]["bounds"] as? [String: Int])?["x"], 120)
    }

    func testLiveSpreadHandoff() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["CANVAS_WORKER"] != nil, env["CANVAS_NODE"] != nil else {
            throw XCTSkip("Set CANVAS_WORKER and CANVAS_NODE to open the React editor")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = EditingSession()
        session.start(directory: directory)
        defer {
            session.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        try await waitFor { session.ready }
        for index in [1, 0] {
            session.open(index, CGRect(x: 240, y: 200, width: 800, height: 404))
            try await waitFor { session.status == "Editing in ImageFlow" || session.liveSheet == nil }
            XCTAssertEqual(session.liveSheet, index, session.status)
            session.move(CGRect(x: 250, y: 200, width: 820, height: 414))
            session.finish()
            try await waitFor { session.liveSheet == nil }
            XCTAssertNotNil(session.artwork[index]?.image, session.status)
        }
    }
}
