import ImageFlowBookCore
import ImageFlowUI
import XCTest
@testable import ImageFlowUpdates

/// The answers of tests/native-update-feed.test.ts, from the same file: a change of the rules on one side alone fails the other's tests.
final class UpdateFeedTests: XCTestCase {
    private static let vectors = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/update-feed.json"))) as! [String: Any]
    private var vectors: [String: Any] { Self.vectors }

    func testVersionsAreOrderedAndNumberedAsThere() throws {
        for pair in vectors["builds"] as! [[String]] { XCTAssertEqual(SemVer(pair[0])?.buildNumber, pair[1]) }
        for text in vectors["withoutBuild"] as! [String] { XCTAssertNil(SemVer(text)?.buildNumber, text) }
        let texts = vectors["ascending"] as! [String], versions = try texts.map { try XCTUnwrap(SemVer($0), $0) }
        for (at, version) in versions.enumerated() {
            for (other, than) in versions.enumerated() { XCTAssertEqual([version < than, version == than, version > than], [at < other, at == other, at > other], texts[at] + " " + texts[other]) }
        }
        for text in vectors["invalidVersions"] as! [String] { XCTAssertNil(SemVer(text), text) }
        for pair in vectors["channels"] as! [[Any]] { XCTAssertEqual(UpdateChannel(ofVersion: pair[0] as! String)?.rawValue, pair[1] as? String, "\(pair)") }
        for row in vectors["systems"] as! [[Any]] { XCTAssertEqual(UpdateFeed.isAtLeast(row[0] as! String, row[1] as! String), row[2] as! Bool, "\(row)") }
        let paths = vectors["paths"] as! [String: String], base = URL(string: paths["base"]!)!
        XCTAssertEqual([UpdateFeed.feed(base, .beta), UpdateFeed.release(base, "1.2.0")].map(\.absoluteString), [paths["feed"]!, paths["release"]!])
    }

    func testTheSameReleaseIsChosenAsThere() throws {
        let release = vectors["release"] as! [String: Any], choices = vectors["choices"] as! [[String: Any]]
        XCTAssertGreaterThan(choices.count, 25)
        for one in choices {
            let what = one["what"] as! String, changed = one["release"]
            let head: Any = changed is NSNull ? NSNull() : release.merging(changed as? [String: Any] ?? [:]) { $1 }
            let feed = (["schemaVersion": 1, "channel": "stable", "platform": "darwin-arm64", "release": head] as [String: Any]).merging(one["feed"] as? [String: Any] ?? [:]) { $1 }
            // As it comes from the network: with its own kinds of numbers.
            let read = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: feed))
            let choice = try? UpdateFeed.select(read, channel: UpdateChannel(rawValue: one["channel"] as? String ?? "stable")!, installed: one["installed"] as? String ?? "1.1.0", system: one["system"] as? String ?? "15.6")
            switch choice {
            case nil: XCTAssertEqual(one["answer"] as? String, "error", what)
            case .current: XCTAssertEqual(one["answer"] as? String, "current", what)
            case .needsSystem(_, let minimum): XCTAssertEqual((one["answer"] as? [String: String])?["needsSystem"], minimum, what)
            case .update(let chosen):
                XCTAssertEqual(one["answer"] as? String, "update", what)
                XCTAssertEqual(chosen, try UpdateRelease(head), what)
            }
        }
    }

    /// The real feed is asked only by the app that users have, over TLS. This process is a test, so nothing is sent.
    func testNoTestOrDevelopmentBuildAsksTheRealFeed() async throws {
        for address in ["https://imageflow.uk/updates/native/stable/darwin-arm64/RELEASES.json", "https://IMAGEFLOW.uk/updates", "https://www.imageflow.uk/", "https://wirhabenzeit.github.io/imageflow/updates"] {
            let url = URL(string: address)!
            XCTAssertFalse(FeedReader.mayRequest(url), address)
            XCTAssertTrue(FeedReader.mayRequest(url, isUsersApp: true), address)
            do { _ = try await FeedReader.json(url); XCTFail(address) } catch let error as UpdateError { XCTAssertTrue(error.localizedDescription.hasPrefix("Only a release build"), error.localizedDescription) }
        }
        XCTAssertFalse(FeedReader.mayRequest(URL(string: "http://imageflow.uk/updates")!, isUsersApp: true))
        // A server on this Mac is for checks only.
        XCTAssertTrue(FeedReader.mayRequest(URL(string: "http://127.0.0.1:8000/updates")!))
        XCTAssertFalse(FeedReader.mayRequest(URL(string: "http://127.0.0.1:8000/updates")!, isUsersApp: true))
        XCTAssertFalse(FeedReader.mayRequest(URL(string: "http://example.com/updates")!))
    }

    func testTheFeedIsReadWithoutRedirectsWithinItsLimitsAndMustNotChangeMeanwhile() async throws {
        var release = vectors["release"] as! [String: Any]
        let feed = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "channel": "stable", "platform": "darwin-arm64", "release": release]), same = try JSONSerialization.data(withJSONObject: release)
        release["sha256"] = String(repeating: "b", count: 64)
        let other = try JSONSerialization.data(withJSONObject: release)
        func choose(_ answers: [String: LocalServer.Answer]) async throws -> UpdateFeed.Choice {
            let server = try await LocalServer.start(answers)
            defer { server.stop() }
            return try await FeedReader(base: server.base, installed: "1.1.0", system: "15.6").choose(.stable)
        }
        let head = "/stable/darwin-arm64/RELEASES.json", one = "/releases/1.2.0/darwin-arm64/update.json"
        guard case .update(let chosen) = try await choose([head: .init(feed), one: .init(same)]) else { return XCTFail("no update") }
        XCTAssertEqual(chosen.version, "1.2.0")
        for (what, answers) in [
            "changed": [head: .init(feed), one: .init(other)], "gone": [head: .init(feed)], "redirected": [head: .init(Data(), status: 302, location: "/else"), "/else": .init(feed), one: .init(same)],
            "too long": [head: .init(feed + Data(repeating: 0x20, count: FeedReader.limit)), one: .init(same)], "no JSON": [head: .init(Data("<html>".utf8))],
        ] as [String: [String: LocalServer.Answer]] {
            do { _ = try await choose(answers); XCTFail(what) } catch {}
        }
        // One that never ends.
        let server = try await LocalServer.start([head: .init(feed, isSlow: true)])
        defer { server.stop() }
        let began = Date()
        do { _ = try await FeedReader.json(server.base.appendingPathComponent(head), timeout: 1); XCTFail("slow") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
    }
}
