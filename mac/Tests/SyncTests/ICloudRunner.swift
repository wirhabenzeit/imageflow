import CloudKit
import XCTest
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit

/// What mac/checks/icloud.mjs has its signed program (mac/checks/icloud/main.swift) do: `run CLASS…`, `clean`, or `upload` for the process that is killed. Everything it makes in iCloud
/// has a name that begins with the namespace of the run, and nothing else is deleted.
@objc(ICloudRunner) final class ICloudRunner: NSObject, XCTestObservation {
    /// `check-<seconds since 1970>-<random>-`
    private static let form = #"^check-[0-9]{10}-[0-9a-f]{8}-"#

    @objc(runWithArguments:) static func run(_ arguments: [String]) {
        guard CloudKitEntitlements.ofThisProcess() == CloudKitEntitlements(container: "iCloud.ch.wirhabenzeit.imageflow", environment: "Development") else { end("This process is not signed for iCloud's Development environment.") }
        guard arguments.count >= 2, arguments[0].range(of: form + "$", options: .regularExpression) != nil else { end("No namespace of a check: \(arguments)") }
        let (namespace, command, rest) = (arguments[0], arguments[1], Array(arguments.dropFirst(2)))
        switch command {
        case "run": tests(rest, namespace)
        case "clean": inBackground { try await clean(namespace) }
        case "upload" where rest.count == 3 && rest[0].hasPrefix(namespace): inBackground { try await upload(rest[0], rest[1], URL(fileURLWithPath: rest[2])) }
        default: end("Unknown: \(command)")
        }
    }
    private static func end(_ message: String) -> Never { print(message); exit(3) }
    private static func inBackground(_ body: @escaping @Sendable () async throws -> Void) {
        Task { do { try await body(); exit(0) } catch { end("\(error)") } }
        RunLoop.main.run()
    }

    // MARK: The tests

    private static func tests(_ names: [String], _ namespace: String) {
        let database: SystemCloudKitDatabase
        do { database = try SystemCloudKitDatabase.open() } catch { end("\(error)") }
        let made = Locked(0)
        TestStorage.real = {
            let own = "\(namespace)\(getpid())-\(made.change { $0 += 1; return $0 })-"
            return TestStorage(connect: { store(database, own) }, database: database, namespace: own)
        }
        let observer = ICloudRunner()
        XCTestObservationCenter.shared.addTestObserver(observer)
        for name in names {
            // `Class`, or `Class:1/2`, every second test of it.
            let parts = name.split(whereSeparator: { ":/".contains($0) }).map(String.init)
            guard let tests = NSClassFromString("SyncTests." + parts[0]) as? XCTestCase.Type else { end("No such tests: \(name)") }
            let suite = XCTestSuite(name: name), (part, of) = parts.count == 3 ? (Int(parts[1]) ?? 1, Int(parts[2]) ?? 1) : (1, 1)
            for (number, test) in tests.defaultTestSuite.tests.enumerated() where number % of == part - 1 { suite.addTest(test) }
            suite.run()
        }
        exit(observer.failures == 0 ? 0 : 1)
    }
    private static func store(_ database: SystemCloudKitDatabase, _ namespace: String) -> CloudKitSyncStore {
        var options = CloudKitSyncStore.Options()
        options.namespace = namespace
        options.onRetry = { error, seconds in print("NOTE CloudKit asked to wait \(seconds) s: \(error)") }
        return CloudKitSyncStore(database, options: options)
    }

    private var failures = 0, said: [String] = [], began = Date()
    func testCaseWillStart(_ testCase: XCTestCase) { (said, began) = ([], Date()) }
    func testCase(_ testCase: XCTestCase, didRecord issue: XCTIssue) { said.append("line \(issue.sourceCodeContext.location?.lineNumber ?? 0): \(issue.compactDescription)") }
    func testCaseDidFinish(_ testCase: XCTestCase) {
        if !said.isEmpty { failures += 1 }
        let result: [String: Any] = ["name": testCase.name, "seconds": Date().timeIntervalSince(began), "failures": said]
        print("RESULT " + String(decoding: (try? JSONSerialization.data(withJSONObject: result)) ?? Data(), as: UTF8.self))
    }

    // MARK: An upload that is killed

    /// Has another process upload this file, and kills it when a part has gone.
    static func killUpload(of file: URL, to key: String, in namespace: String) async throws {
        let child = Process(), output = Pipe(), run = CommandLine.arguments
        child.executableURL = Bundle.main.executableURL
        child.arguments = [run[1], run[2], "upload", namespace, key, file.path]
        child.standardOutput = output
        try child.run()
        var isBegun = false
        for try await line in output.fileHandleForReading.bytes.lines {
            guard line.hasPrefix("progress ") else { if line == "done" { throw Problem(text: "The upload ended before it was killed.") }; print(line); continue }
            isBegun = true
            kill(child.processIdentifier, SIGKILL)
            TestStorage.note("killed at \(line.dropFirst(9)) bytes")
            break
        }
        if !isBegun { child.terminate() }
        child.waitUntilExit()
        guard isBegun, child.terminationReason == .uncaughtSignal else { throw Problem(text: "The upload was not killed: \(child.terminationStatus)") }
    }
    private struct Problem: Error { let text: String }
    private static func upload(_ namespace: String, _ key: String, _ file: URL) async throws {
        // If the run is stopped first, this must not go on, as it would make a zone again that is deleted.
        let parent = getppid()
        Thread.detachNewThread { while getppid() == parent { usleep(100_000) }; _exit(3) }
        _ = try await store(.open(), namespace).putIfAbsent(key, .file(file), sha256: nil) { done, total in if done < total ?? 0 { print("progress \(done)") } }
        print("done")
    }

    // MARK: Cleaning up

    /// Deletes what this run made, and what runs left that began over an hour ago. Says what else there is, which it leaves.
    private static func clean(_ namespace: String) async throws {
        let database = try SystemCloudKitDatabase.open(), old = Int(Date().timeIntervalSince1970) - 3600
        func isOurs(_ name: String) -> Bool {
            guard name.range(of: form, options: .regularExpression) != nil else { return false }
            return name.hasPrefix(namespace) || Int(name.dropFirst(6).prefix(10)).map { $0 < old } == true
        }
        func subscriptions() async throws -> [String] { try await database.database.allSubscriptions().map(\.subscriptionID) }
        let zones = try await Patiently.ask { try await database.zones() }, subscribed = try await Patiently.ask(subscriptions)
        // One that fails keeps none of the others.
        var failures = await Patiently.each(zones.filter(isOurs)) { try await database.deleteZone($0) }
        failures += await Patiently.each(subscribed.filter(isOurs)) { _ = try await database.database.deleteSubscription(withID: $0) }
        var left = failures.map(\.name), others: ([String], [String]) = ([], []), isKnown = false
        do {
            let (zones, subscribed) = (try await Patiently.ask { try await database.zones() }, try await Patiently.ask(subscriptions))
            (left, others, isKnown) = ((zones + subscribed).filter(isOurs), (zones.filter { !isOurs($0) }.sorted(), subscribed.filter { !isOurs($0) }.sorted()), true)
        } catch { failures.append(("What is left could not be listed", CloudKitFailure(error))) }
        let answer: [String: Any] = ["zones": zones.filter(isOurs).count, "subscriptions": subscribed.filter(isOurs).count, "left": left, "isKnown": isKnown,
                                     "failures": failures.map { "\($0.name): \($0.failure.code) \($0.failure.message)" }, "otherZones": others.0, "otherSubscriptions": others.1]
        print("CLEAN " + String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self))
    }
}

/// Requests to clean up with, each sent again while CloudKit asks for that. Its own time to wait counts, up to a minute.
enum Patiently {
    static func ask<Answer>(attempts: Int = 6, wait: (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }, _ request: () async throws -> Answer) async throws -> Answer {
        var attempt = 1
        while true {
            do { return try await request() } catch {
                let failure = CloudKitFailure(error)
                guard failure.isRetryable, attempt < attempts else { throw failure }
                try await wait(min(60, failure.retryAfter ?? pow(2, Double(attempt))))
                attempt += 1
            }
        }
    }
    /// Does it with all of them, and says which failed.
    static func each(_ names: [String], wait: (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }, _ request: (String) async throws -> Void) async -> [(name: String, failure: CloudKitFailure)] {
        var failures: [(name: String, failure: CloudKitFailure)] = []
        for name in names { do { try await ask(wait: wait) { try await request(name) } } catch { failures.append((name, CloudKitFailure(error))) } }
        return failures
    }
}
