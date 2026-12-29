import XCTest
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit

/// Whether a process may use CloudKit. No test may make a `CKContainer`: it ends a process without the entitlements.
final class CloudKitEntitlementsTests: XCTestCase {
    private let container = "iCloud.test.book"

    func testAMacAppHasThoseItIsSignedWith() {
        let services = "com.apple.developer.icloud-services", containers = "com.apple.developer.icloud-container-identifiers", environment = "com.apple.developer.icloud-container-environment"
        func read(_ values: [String: Any]) -> CloudKitEntitlements? { CloudKitEntitlements { values[$0] } }
        XCTAssertEqual(read([services: ["CloudKit"], containers: [container, "iCloud.other"], environment: "Development"]), CloudKitEntitlements(container: container, environment: "Development"))
        XCTAssertEqual(read([services: ["CloudKit"], containers: [container]]), CloudKitEntitlements(container: container))
        for values: [String: Any] in [[:], [containers: [container]], [services: ["CloudDocuments"], containers: [container]], [services: ["CloudKit"]], [services: ["CloudKit"], containers: [String]()],
                                      [services: ["CloudKit"], containers: [""]]] {
            XCTAssertNil(read(values), "\(values)")
        }
    }

    func testAnIPadAppSaysThemInItsInfoPlist() {
        let name = "ImageFlowCloudKitContainer", environment = "ImageFlowCloudKitEnvironment"
        XCTAssertEqual(CloudKitEntitlements(info: [name: container]), CloudKitEntitlements(container: container, environment: "Production"))
        XCTAssertEqual(CloudKitEntitlements(info: [name: container, environment: ""])?.environment, "Production")
        XCTAssertEqual(CloudKitEntitlements(info: [name: container, environment: "Production"])?.environment, "Production")
        XCTAssertEqual(CloudKitEntitlements(info: [name: container, environment: "Development"])?.environment, "Development")
        // Not said, or a build setting that was not filled in: the app must not touch CloudKit.
        for info: [String: Any] in [[:], [name: ""], [name: 1], [name: "$(CLOUDKIT_CONTAINER)"], [name: "iCloud.$(BUNDLE_ID)"], [environment: "Production"], [name: container, environment: "$(CLOUDKIT_ENVIRONMENT)"]] {
            XCTAssertNil(CloudKitEntitlements(info: info), "\(info)")
        }
    }

    /// On a Mac naming a container does not get around the look at the entitlements, which the tests do not have.
    func testNamedEntitlementsDoNotReachCloudKitInAProcessWithoutThem() throws {
        guard CloudKitEntitlements.ofThisProcess() == nil else { return XCTFail("The tests run with iCloud entitlements.") }
        for entitlements in [nil, CloudKitEntitlements(container: container), CloudKitEntitlements(container: "")] {
            XCTAssertThrowsError(try SystemCloudKitDatabase.open(entitlements: entitlements)) { XCTAssertEqual(($0 as? SyncStoreError)?.kind, .unavailable) }
        }
    }
}
