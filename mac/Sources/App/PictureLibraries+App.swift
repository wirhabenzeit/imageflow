import Foundation
import ImageFlowBookCore
import ImageFlowAppSupport
import ImageFlowConcurrency
import ImageFlowOpenBook
import ImageFlowPhotosLibrary
import ImageFlowPictures

extension PictureLibraries {
    /// The libraries of the app, for all its books.
    static func ofApp(_ places: PicturePlaces, photos: any PhotosLibraryPort, work: URL) throws -> PictureLibraries {
        let staging = work.appendingPathComponent("pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "native"
        if let caches = places.caches, places.adoptsOlder { adopt(["renditions", "originals"], of: places.userData, in: caches) }
        return try PictureLibraries(Options(userData: places.userData, staging: staging, version: version, looksUpPlaces: places.looksUpPlaces, caches: places.caches), photos: PhotosLibrarySource(photos))
    }

    /// Until 1.2 these were in `<userData>/Cache`, where the Electron app has them. The release build, which replaces that app, takes them along once, so the
    /// thumbnails and what was fetched for print are there at once. A development build leaves them to the Electron app beside it.
    private static func adopt(_ names: [String], of userData: URL, in caches: URL) {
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
