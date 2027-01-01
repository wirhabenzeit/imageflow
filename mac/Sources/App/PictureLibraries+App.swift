import Foundation
import ImageFlowBookCore
import ImageFlowBookDocument
import ImageFlowConcurrency
import ImageFlowOpenBook
import ImageFlowPhotosLibrary
import ImageFlowPictures

extension PictureLibraries {
    /// The libraries of the app, for all its books. The previews and the plugin's bridge file are where 1.0 keeps them; checks name another folder for both.
    /// A check that names none gets one of its own, never the user's.
    @MainActor
    static func ofApp(_ launch: DocumentLaunch, work: URL) throws -> PictureLibraries {
        let isCheck = CheckMode.isOn, other = isCheck ? CheckMode.environment["IMAGEFLOW_USER_DATA"].flatMap { $0.isEmpty ? nil : $0 } : nil
        let userData = other.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? (isCheck ? work.appendingPathComponent("user", isDirectory: true) : nil) ?? launch.userData
        let staging = work.appendingPathComponent("pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "native"
        // What can be made again is the system's to clear and no part of a backup. An app that was given a folder keeps all of it there.
        let caches = isCheck || launch.hasOwnFolder ? nil : PreviewCache.folder("pictures", ofTests: "")
        if let caches { adopt(["renditions", "originals"], of: userData, in: caches) }
        return try PictureLibraries(Options(userData: userData, staging: staging, version: version, looksUpPlaces: !isCheck, caches: caches), photos: PhotosLibrarySource(PhotosLibraries.shared))
    }

    /// Until 1.2 these were in `<userData>/Cache`, where the Electron app has them. The release build, which replaces that app, takes them along once, so the
    /// thumbnails and what was fetched for print are there at once. A development build leaves them to the Electron app beside it.
    private static func adopt(_ names: [String], of userData: URL, in caches: URL) {
        guard CheckMode.isRelease else { return }
        let files = FileManager.default
        for name in names {
            let old = userData.appendingPathComponent("Cache/" + name, isDirectory: true), new = caches.appendingPathComponent(name, isDirectory: true)
            guard files.fileExists(atPath: old.path) else { continue }
            try? files.createDirectory(at: caches, withIntermediateDirectories: true)
            // On another volume this would copy gigabytes at launch: there they are made again.
            let volume = { (url: URL) in try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
            if !files.fileExists(atPath: new.path), let one = volume(old), one == volume(caches), (try? files.moveItem(at: old, to: new)) != nil { continue }
            // Some gigabytes, at worst: not while the app starts.
            Task(priority: .utility) { await offMain(priority: .utility) { try? FileManager.default.removeItem(at: old) } }
        }
    }
}
