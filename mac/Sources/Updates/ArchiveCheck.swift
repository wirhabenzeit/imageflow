import CryptoKit
import Foundation
import Security

/// Looks into a downloaded update before it may be installed. Sparkle unpacks one only with the EdDSA signature of the key in the app, and then asks no more of its code signature than
/// that it is valid. This asks for the rest: that it is the app of this ID and team, signed with a Developer ID, and the version that was chosen.
public struct ArchiveCheck: Sendable {
    public let release: UpdateRelease, bundleID: String
    /// nil only for the ad-hoc signed apps of a check.
    public let team: String?
    public init(_ release: UpdateRelease, bundleID: String, team: String?) { (self.release, self.bundleID, self.team) = (release, bundleID, team) }

    static let developerID = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    static func requirement(_ text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess ? requirement : nil
    }
    private static func isPlain(_ text: String) -> Bool { !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 } }

    /// Copies of the downloaded archive in `folder`, which cost nothing where the disk can clone. Sparkle has the file in a folder with a name of chance, removes it when it likes and does not say where it
    /// is, so this is made while Sparkle waits, and looked at afterwards.
    public func copies(from folder: URL, to work: URL) -> [URL] {
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])?.compactMap { $0 as? URL } ?? []
        return files.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])).map { $0.isRegularFile == true && $0.fileSize == release.size } ?? false }.enumerated().compactMap { index, file in
            let copy = work.appendingPathComponent("\(index).zip")
            return (try? FileManager.default.copyItem(at: file, to: copy)).map { copy }
        }
    }

    /// Throws `UpdateError.refused` unless one of these is the chosen release. Reads and unpacks all of it: not on the main thread.
    public func verify(_ copies: [URL], in work: URL) throws {
        guard let archive = copies.first(where: { Self.sha256($0) == release.sha256 }) else { throw UpdateError.refused("The download is not the archive that the feed names.") }
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true), ditto = Process()
        (ditto.executableURL, ditto.arguments, ditto.standardError) = (URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", archive.path, unpacked.path], FileHandle.nullDevice)
        try ditto.run()
        ditto.waitUntilExit()
        let found = (try? FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)) ?? []
        guard ditto.terminationStatus == 0, found.count == 1, found[0].pathExtension == "app" else { throw UpdateError.refused("The update is not one app.") }
        try verify(app: found[0])
    }

    func verify(app: URL) throws {
        guard Self.isPlain(bundleID), team.map(Self.isPlain) ?? true else { throw UpdateError.refused("The app has no ID or team to compare with.") }
        let wanted = "identifier \"\(bundleID)\"" + (team.map { " and \(Self.developerID) and certificate leaf[subject.OU] = \"\($0)\"" } ?? "")
        var code: SecStaticCode?
        guard let requirement = Self.requirement(wanted), SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { throw UpdateError.refused("The update has no code signature.") }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures), requirement)
        guard status == errSecSuccess else { throw UpdateError.refused("The update is not signed by the developer of this app (\(SecCopyErrorMessageString(status, nil) as String? ?? String(status))).") }
        let info = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil)) as? [String: Any] ?? [:]
        guard info["CFBundleShortVersionString"] as? String == release.version, info["CFBundleVersion"] as? String == release.build, info["LSMinimumSystemVersion"] as? String == release.minimumSystemVersion,
              release.build == SemVer(release.version)?.buildNumber else { throw UpdateError.refused("The update is not the version that the feed names.") }
    }

    static func sha256(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
