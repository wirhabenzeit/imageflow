import Foundation

// What `PhotosProvider` needs of a Photos library, in types of its own: nothing here knows PhotoKit, AppKit or the document
// service, so the module also builds for iOS. Whoever has a library hands it over as a `PhotosSource`; in the tests that is
// the app’s adapter (Sources/Photos/PhotosLibrarySource.swift) over its fake library.

/// A Photos library. Failures are `PhotosSourceFailure`s.
public protocol PhotosSource: AnyObject, Sendable {
    /// 'authorized', 'notDetermined', 'denied', 'restricted', 'limited', 'unsupported-system' or 'unsupported-build'.
    var status: String { get }
    /// Asks the system (its prompt, once) while the status is `notDetermined`; answers the status after it.
    func requestAccess() async -> String
    /// What names each photo on every Mac of the library, or nil.
    func cloudIdentifiers(_ locals: [String]) async throws -> [String?]
    func localIdentifiers(_ clouds: [String]) async throws -> [String?]
    func rows(_ locals: [String]) async throws -> [PhotosRow?]
    /// Writes the photo as it is now to the JPEG `file`: 1400 px on its long edge, or full size. Cancelling the task stops it.
    func image(local: String, file: URL, full: Bool, progress: @escaping @Sendable () -> Void) async throws
    /// The photos whose changes are reported, replacing the ones before.
    func track(_ locals: [String])
    func subscribe(_ listener: @escaping @Sendable (PhotosSourceChange) -> Void) -> PictureWatch
}

/// What happened in the library, told on any thread.
public enum PhotosSourceChange: Equatable, Sendable {
    case status
    /// Tracked photos (their local identifiers) changed; `*` stands for all of them.
    case changed([String])
}

public struct PhotosSourceFailure: Error, Equatable {
    public let message: String
    /// `<domain>:<code>` of the NSError: `PHPhotosErrorDomain:3169` for a network error, `ImageFlowPhotos:3311` without access.
    var code: String? = nil
    /// The network error a download from iCloud failed with.
    var underlying: String? = nil
    public init(message: String, code: String? = nil, underlying: String? = nil) { (self.message, self.code, self.underlying) = (message, code, underlying) }
}

/// A photo chosen in the system's picker, as a book names it.
public struct PickedPhoto: Equatable, Sendable {
    public let cloud: String
    public let local: String
    /// Its original file name.
    public let name: String?
    public init(cloud: String, local: String, name: String?) { (self.cloud, self.local, self.name) = (cloud, local, name) }
}

/// What the library says of a photo. Times are in ms since 1970.
public struct PhotosRow: Codable, Equatable, Sendable {
    let width: Int
    let height: Int
    var created: Double? = nil
    var latitude: Double? = nil
    var longitude: Double? = nil
    var offsetMinutes: Double? = nil
    var offsetGuessed: Bool? = nil
    var adjusted: Double? = nil
    var base: String? = nil
    var caption: String? = nil
    var keywords: [String]? = nil
    var filename: String? = nil
    var type: String? = nil
    var favorite: Bool? = nil

    public init(width: Int, height: Int, created: Double? = nil, latitude: Double? = nil, longitude: Double? = nil, offsetMinutes: Double? = nil, offsetGuessed: Bool? = nil,
                adjusted: Double? = nil, base: String? = nil, caption: String? = nil, keywords: [String]? = nil, filename: String? = nil, type: String? = nil, favorite: Bool? = nil) {
        (self.width, self.height, self.created, self.latitude, self.longitude) = (width, height, created, latitude, longitude)
        (self.offsetMinutes, self.offsetGuessed, self.adjusted, self.base) = (offsetMinutes, offsetGuessed, adjusted, base)
        (self.caption, self.keywords, self.filename, self.type, self.favorite) = (caption, keywords, filename, type, favorite)
    }
}
