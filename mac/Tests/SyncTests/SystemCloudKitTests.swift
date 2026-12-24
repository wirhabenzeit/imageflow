import CloudKit
import XCTest
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit

/// What of the real CloudKit can be tested without its entitlements: records and errors are plain values. No test may make a `CKContainer`.
final class SystemCloudKitTests: XCTestCase {
    func testAProcessWithoutTheEntitlementsNeverReachesCloudKit() throws {
        guard CloudKitEntitlements.ofThisProcess() == nil else { return XCTFail("The tests run with iCloud entitlements.") }
        for open in [{ _ = try SystemCloudKitDatabase.open() }, { _ = try CloudKitSyncStore.iCloud() }] {
            XCTAssertThrowsError(try open()) { error in
                XCTAssertEqual((error as? SyncStoreError)?.kind, .unavailable)
                XCTAssertEqual(error.localizedDescription, "iCloud sync is not available in this build of ImageFlow.")
            }
        }
    }
    func testTheEntitlementsThatAreNeeded() {
        let services = "com.apple.developer.icloud-services", containers = "com.apple.developer.icloud-container-identifiers", environment = "com.apple.developer.icloud-container-environment"
        func read(_ values: [String: Any]) -> CloudKitEntitlements? { CloudKitEntitlements { values[$0] } }
        let whole = read([services: ["CloudKit"], containers: ["iCloud.test"], environment: "Development"])
        XCTAssertEqual(whole?.container, "iCloud.test")
        XCTAssertEqual(whole?.environment, "Development")
        XCTAssertEqual(read([services: ["CloudKit"], containers: ["iCloud.test"]])?.environment, "Production")
        XCTAssertNil(read([:]))
        XCTAssertNil(read([services: ["CloudDocuments"], containers: ["iCloud.test"]]))
        XCTAssertNil(read([services: ["CloudKit"]]))
        XCTAssertNil(read([services: ["CloudKit"], containers: [String]()]))
        XCTAssertNil(read([services: "CloudKit", containers: "iCloud.test"]))
    }

    /// The fields of desktop/native/cloudkit.mm.
    func testARecordHasTheFieldsOfTheAddon() throws {
        let file = try scratch().appendingPathComponent("asset"), digest = SyncDigest.of(Data("x".utf8))
        try Data("x".utf8).write(to: file)
        let small = SystemCloudKitDatabase.record(CloudKitNewRecord(name: "content/a", value: .data(Data("x".utf8)), size: 1, sha256: digest), in: "zone")
        XCTAssertEqual(small.recordType, "Blob")
        XCTAssertEqual(small.recordID.recordName, "content/a")
        XCTAssertEqual(small.recordID.zoneID.zoneName, "zone")
        XCTAssertEqual(small.recordID.zoneID.ownerName, CKCurrentUserDefaultName)
        XCTAssertEqual(small.allKeys().sorted(), ["data", "sha256", "size"])
        XCTAssertEqual(small["size"] as? Int64, 1)
        XCTAssertEqual(small["sha256"] as? String, digest)
        XCTAssertEqual(small["data"] as? Data, Data("x".utf8))
        let large = SystemCloudKitDatabase.record(CloudKitNewRecord(name: "originals/a.jpg", value: .asset(file), size: 1, sha256: digest), in: "zone")
        XCTAssertEqual(large.allKeys().sorted(), ["asset", "sha256", "size"])
        XCTAssertEqual((large["asset"] as? CKAsset)?.fileURL, file)
    }

    func testReadingARecord() throws {
        let folder = try scratch(), asset = folder.appendingPathComponent("asset"), content = Data("content".utf8), digest = SyncDigest.of(content)
        try content.write(to: asset)
        let mark = "0083;0;cloudd;"
        XCTAssertEqual(setxattr(asset.path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0), 0)
        let values: [(name: String, value: CloudKitNewRecord.Value)] = [("data", .data(content)), ("asset", .asset(asset))]
        for (name, value) in values {
            let record = SystemCloudKitDatabase.record(CloudKitNewRecord(name: name, value: value, size: content.count, sha256: digest), in: "zone"), file = folder.appendingPathComponent("read-" + name)
            let header = try SystemCloudKitDatabase.read(record, .header)
            XCTAssertNil(header.bytes)
            XCTAssertEqual(header.size, content.count)
            XCTAssertEqual(header.sha256, digest)
            XCTAssertEqual(try SystemCloudKitDatabase.read(record, .bytes).bytes, content)
            _ = try SystemCloudKitDatabase.read(record, .file(file))
            XCTAssertEqual(try Data(contentsOf: file), content)
            XCTAssertLessThan(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0), 0, "not quarantined")
            XCTAssertThrowsError(try SystemCloudKitDatabase.read(record, .file(file)), "a file that is there is not written over")
        }
        let record = CKRecord(recordType: "Blob", recordID: CKRecord.ID(recordName: "empty", zoneID: SystemCloudKitDatabase.id("zone")))
        record["size"] = 0
        XCTAssertEqual(try SystemCloudKitDatabase.read(record, .bytes).bytes, Data(), "an empty object")
        record["size"] = 5
        XCTAssertThrowsError(try SystemCloudKitDatabase.read(record, .bytes)) { XCTAssertEqual(($0 as? CloudKitFailure)?.code, "assetFileNotFound") }
    }

    private func error(_ code: CKError.Code, _ info: [String: Any] = [:]) -> any Error { NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: info) }
    private func id(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: SystemCloudKitDatabase.id("zone")) }

    func testErrorsKeepTheirNameAndTheTimeToWait() {
        let limited = CloudKitFailure(error(.requestRateLimited, [CKErrorRetryAfterKey: 12.5]))
        XCTAssertEqual(limited.code, "requestRateLimited")
        XCTAssertEqual(limited.retryAfter, 12.5)
        XCTAssertNil(CloudKitFailure(error(.zoneBusy)).retryAfter)
        let partial = error(.partialFailure, [CKPartialErrorsByItemIDKey: [SystemCloudKitDatabase.id("zone"): error(.userDeletedZone)]])
        XCTAssertEqual(CloudKitFailure(partial).code, "userDeletedZone")
        XCTAssertEqual(CloudKitFailure(URLError(.timedOut)).code, "NSURLErrorDomain:-1001")
        XCTAssertEqual(CloudKitFailure(CloudKitFailure("unknownItem")).code, "unknownItem")
    }
    func testWhichRecordsOfARequestFailed() throws {
        let partial = error(.partialFailure, [CKPartialErrorsByItemIDKey: [id("a"): error(.serverRecordChanged), id("b"): error(.batchRequestFailed)]])
        XCTAssertEqual(try SystemCloudKitDatabase.failures([:], of: .success(())), [:])
        let named = try SystemCloudKitDatabase.failures([:], of: .failure(partial))
        XCTAssertEqual(named.mapValues(\.code), ["a": "serverRecordChanged", "b": "batchRequestFailed"])
        XCTAssertEqual(CloudKitFailure.cause(of: named)?.code, "serverRecordChanged")
        // As CloudKit says it of each record, with or without an error at the end.
        let one = ["a": CloudKitFailure("quotaExceeded")]
        XCTAssertEqual(try SystemCloudKitDatabase.failures(one, of: .success(())), one)
        XCTAssertEqual(try SystemCloudKitDatabase.failures(one, of: .failure(error(.networkFailure))), one)
        XCTAssertThrowsError(try SystemCloudKitDatabase.failures([:], of: .failure(error(.networkFailure)))) { XCTAssertEqual(($0 as? CloudKitFailure)?.code, "networkFailure") }
        XCTAssertThrowsError(try SystemCloudKitDatabase.failures([:], of: .failure(error(.partialFailure)))) { XCTAssertEqual(($0 as? CloudKitFailure)?.code, "partialFailure") }
    }
}
