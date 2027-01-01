import CryptoKit
import Foundation
import Security

/// Looks into a downloaded update before it may be installed, for what Sparkle 2.11.1 does not ask (`validateWithUpdateDirectory` in its SUUpdateValidator.m):
///
/// - **Who signed the app.** With the EdDSA signature right, Sparkle asks of the code signature only that it is valid: any team's is, and an ad-hoc one too. So whoever has the key of the
///   updates alone could replace every installed app. This demands the Developer ID of the running app's team as well, whose certificate is another secret.
/// - **That it is this app**, by its bundle ID, and **the version that the feed names**, with that build number and oldest macOS. An archive with an older app in it would be offered for ever.
///
/// The signatures of the feed and of the archive are Sparkle's to check. That of the archive is used here only to find the right file (`copies`).
public struct ArchiveCheck: Sendable {
    /// What the signed feed says of the release.
    public struct Release: Sendable {
        let version: String, build: String, minimumSystemVersion: String, size: UInt64, edSignature: String
        public init(version: String, build: String, minimumSystemVersion: String, size: UInt64, edSignature: String) {
            (self.version, self.build, self.minimumSystemVersion, self.size, self.edSignature) = (version, build, minimumSystemVersion, size, edSignature)
        }
    }
    public let release: Release, bundleID: String
    /// SUPublicEDKey of the running app.
    let publicKey: String
    /// nil only for the ad-hoc signed apps of a check.
    public let team: String?
    public init(_ release: Release, publicKey: String, bundleID: String, team: String?) { (self.release, self.publicKey, self.bundleID, self.team) = (release, publicKey, bundleID, team) }

    static let developerID = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    static func requirement(_ text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess ? requirement : nil
    }
    private static func isPlain(_ text: String) -> Bool { !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 } }

    /// Copies of the downloaded archive in `folder`, which cost nothing where the disk can clone. Sparkle has the file in a folder with a name of chance, removes it when it likes and does not say where it
    /// is, so this is made while Sparkle waits, and looked at afterwards.
    ///
    /// Sparkle 2.11.1 has no public way to do without it. `SPUUpdaterDelegate` is told of the download, of the unpacking and of the installing (`didDownloadUpdate`, `willExtractUpdate`, `didExtractUpdate`,
    /// `willInstallUpdate`) with the item of the feed alone, without the file or the unpacked app, and none of them can refuse: they return nothing. What can (`shouldProceedWithUpdate`) comes before the
    /// download. So the archive is unpacked twice, here and by Sparkle's helper, which has the signature it checked itself.
    public func copies(from folder: URL, to work: URL) -> [URL] {
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])?.compactMap { $0 as? URL } ?? []
        return files.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])).map { $0.isRegularFile == true && $0.fileSize.map(UInt64.init) == release.size } ?? false }.enumerated().compactMap { index, file in
            let copy = work.appendingPathComponent("\(index).zip")
            return (try? FileManager.default.copyItem(at: file, to: copy)).map { copy }
        }
    }

    /// Throws `UpdateError.refused` unless one of these is the release. Reads and unpacks all of it: not on the main thread.
    public func verify(_ copies: [URL], in work: URL) throws {
        guard let archive = copies.first(where: isSigned) else { throw UpdateError.refused("The download is not the archive that the feed names.") }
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
        guard info["CFBundleShortVersionString"] as? String == release.version, info["CFBundleVersion"] as? String == release.build, info["LSMinimumSystemVersion"] as? String == release.minimumSystemVersion else { throw UpdateError.refused("The update is not the version that the feed names.") }
    }

    private func isSigned(_ file: URL) -> Bool {
        guard let key = Data(base64Encoded: publicKey), let signature = Data(base64Encoded: release.edSignature), let archive = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return (try? Curve25519.Signing.PublicKey(rawRepresentation: key))?.isValidSignature(signature, for: archive) ?? false
    }
}
