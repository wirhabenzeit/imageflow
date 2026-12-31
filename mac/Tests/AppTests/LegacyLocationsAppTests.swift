#if canImport(ImageFlow)
import Foundation
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookDocument
import XCTest

/// The app gives the store what the Electron app left of a book (`DocumentLaunch+Legacy.swift`): no module below the app does. What is taken over, and how, is tested in the package.
@MainActor
final class LegacyLocationsAppTests: AppTestCase {
    func testABookOpenedInPlaceTakesOverWhatElectronLeft() async throws {
        let approvals = Data(#"{"photo:a":{"path":"/a"}}"#.utf8)
        for isCopy in [false, true] {
            let folder = try starterBook("Taken \(isCopy)"), data = self.folder.appendingPathComponent("data \(isCopy)", isDirectory: true)
            var info = stat()
            XCTAssertEqual(stat(folder.path, &info), 0)
            // As desktop/source-identity.ts named it.
            let volume = try XCTUnwrap(folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString).lowercased(), birth = info.st_birthtimespec
            let key = "volume-\(volume)-\(info.st_ino)-\(birth.tv_sec * 1_000_000_000 + birth.tv_nsec)", access = data.appendingPathComponent("source-access", isDirectory: true)
            try FileManager.default.createDirectory(at: access, withIntermediateDirectories: true)
            try approvals.write(to: access.appendingPathComponent(key + ".json"))

            let launch = try DocumentLaunch(["ImageFlow", "--user-data", data.path] + (isCopy ? ["--copies", self.folder.path] : []))
            let place = BookPlace.canonical(folder), session = try await BookSession.open(place, locations: launch.locations(for: place), rules: BookParts(engine).rules, outsideChanges: .reportedByHost)
            let taken = await session.approvals
            await session.close()
            XCTAssertEqual(taken, isCopy ? nil : approvals)
        }
    }
}
#endif
