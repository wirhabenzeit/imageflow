import Foundation
import Security

/// Whether this copy of the app can be updated (desktop/update-environment.ts). Says why not, or nil.
public enum UpdateLocation {
    public static let moveToApplications = "Move ImageFlow to Applications, eject its disk image, and reopen it to receive updates."
    public static let unwritable = "ImageFlow cannot update in this read-only or restricted location. Move it to Applications or ~/Applications and reopen it, or ask an administrator for help."
    public static let unsigned = "Updates are available in the Developer ID signed release of ImageFlow."
    public static let development = "Updates are available in the signed macOS release of ImageFlow."

    /// macOS runs an app from a folder of its own (`AppTranslocation`) as long as it is where a browser put it.
    public static func problem(of bundle: URL, downloads: URL?) -> String? {
        let bundle = bundle.standardizedFileURL, path = bundle.path
        if path.contains("/AppTranslocation/") || downloads.map({ path.hasPrefix($0.standardizedFileURL.path + "/") }) ?? false { return moveToApplications }
        if (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true { return moveToApplications }
        // With its type: an older compiler takes this for an array of C strings.
        let places: [String] = [path, bundle.deletingLastPathComponent().path]
        return places.allSatisfy { access($0, W_OK) == 0 } ? nil : unwritable
    }

    /// The team whose Developer ID signed the running app; nil for any other signature. An app without one would take an update of any team.
    public static func team() -> String? {
        var code: SecCode?, fixed: SecStaticCode?, information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, let requirement = ArchiveCheck.requirement(ArchiveCheck.developerID), SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed,
              SecCodeCopySigningInformation(fixed, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
