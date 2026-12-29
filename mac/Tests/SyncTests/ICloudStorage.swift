import Foundation
import XCTest
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit

/// A storage that is empty at first, to which each Mac of a test has a connection of its own.
struct TestStorage {
    let connect: @Sendable () -> any SyncStore
    /// Of iCloud.
    var database: (any CloudKitDatabase)?, namespace = ""

    static func inMemory() -> TestStorage {
        let store = MemoryStore()
        return TestStorage { store }
    }
    /// The stand-in for iCloud. In the runner of mac/checks/icloud.mjs it is the real one, so that both are held to the same.
    static func iCloud() -> TestStorage {
        if let real { return real() }
        let fake = FakeCloudKit()
        return TestStorage(connect: { CloudKitSyncStore(fake) }, database: fake)
    }

    /// Set by `ICloudRunner` alone, which has made sure of the entitlements.
    nonisolated(unsafe) static var real: (() -> TestStorage)?
    static var isReal: Bool { real != nil }
    /// Prints something measured or seen in the real iCloud.
    static func note(_ text: String) { if isReal { print("NOTE " + text) } }
    @discardableResult static func timed<Answer>(_ what: String, _ body: () async throws -> Answer) async rethrows -> Answer {
        let began = ContinuousClock.now, answer = try await body()
        note("\(what): \(began.duration(to: .now).formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow)))")
        return answer
    }
}

extension XCTestSuite {
    /// These tests of a class, each of which has to be there.
    func only(_ names: [String]) -> XCTestSuite {
        let suite = XCTestSuite(name: name)
        for name in names {
            guard let test = tests.first(where: { $0.name.hasSuffix(" \(name)]") }) else { fatalError("No such test: \(name) of \(self.name)") }
            suite.addTest(test)
        }
        return suite
    }
}
