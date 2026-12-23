import Foundation

// What `PhotosProvider` needs of a Photos library, in types of its own: nothing here knows PhotoKit, AppKit or the document
// service, so the module also builds for iOS. Whoever has a library hands it over as a `PhotosSource`; in the tests that is
// the app's fake library (Tests/PicturesTests/PhotosLibrarySource.swift).

/// A Photos library. Failures are `PhotosSourceFailure`s.
protocol PhotosSource: AnyObject, Sendable {
    /// 'authorized', 'notDetermined', 'denied', 'restricted', 'limited', 'unsupported-system' or 'unsupported-build'.
    var status: String { get }
    /// Asks the system (its prompt, once) while the status is `notDetermined`; answers the status after it.
    func requestAccess() async -> String
    func localIdentifiers(_ clouds: [String]) async throws -> [String?]
    func rows(_ locals: [String]) async throws -> [PhotosRow?]
    /// Writes the photo as it is now to the JPEG `file`: 1400 px on its long edge, or full size. Cancelling the task stops it.
    func image(local: String, file: URL, full: Bool, progress: @escaping @Sendable () -> Void) async throws
    /// The photos whose changes are reported, replacing the ones before.
    func track(_ locals: [String])
    func subscribe(_ listener: @escaping @Sendable (PhotosSourceChange) -> Void) -> PictureWatch
}

/// What happened in the library, told on any thread.
enum PhotosSourceChange: Equatable, Sendable {
    case status
    /// Tracked photos (their local identifiers) changed; `*` stands for all of them.
    case changed([String])
}

struct PhotosSourceFailure: Error, Equatable {
    let message: String
    /// `<domain>:<code>` of the NSError: `PHPhotosErrorDomain:3169` for a network error, `ImageFlowPhotos:3311` without access.
    var code: String? = nil
    /// The network error a download from iCloud failed with.
    var underlying: String? = nil
}

/// What the library says of a photo. Times are in ms since 1970.
struct PhotosRow: Codable, Equatable, Sendable {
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
}
