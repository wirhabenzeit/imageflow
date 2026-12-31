import Foundation
import ImageFlowBookCore
import ImageFlowPageChannel

// Apple Photos (ADR 0013). Pictures travel as files on disk.
// `PhotosLibraryPort` is what the app needs of a library, so the real PhotoKit one (PhotoKitLibrary.swift, a port of
// desktop/native/photos.mm) and a fake for tests (Sources/PhotosFake) are interchangeable.

/// The access to the library, by the names of desktop/photos-library.ts.
public enum PhotosAccess {
    /// Whether photos can be read: all of them, or those the user chose (`limited`, on an iPad only). A photo that was not chosen is one that the library does not have.
    public static func canRead(_ status: String) -> Bool { status == "authorized" || status == "limited" }
}

/// What happened in the library, as a subscriber hears it, on any thread.
public enum PhotosEvent: Equatable, Sendable {
    /// The access to the library changed to this status (the names of desktop/photos-library.ts `PhotosAccess`).
    case status(String)
    /// Tracked photos (their local identifiers) changed; `*` stands for all of them.
    case changed([String])
}

/// A subscription to a library's events. Dropping it or `cancel()` ends it.
public final class PhotosSubscription: @unchecked Sendable {
    private let lock = NSLock()
    private var end: (() -> Void)?

    init(_ end: @escaping () -> Void) { self.end = end }

    public func cancel() {
        lock.lock()
        let end = end
        self.end = nil
        lock.unlock()
        end?()
    }

    deinit { cancel() }
}

/// The subscribers of a library, shared by the real library and the fake.
public final class PhotosSubscribers: @unchecked Sendable {
    private let lock = NSLock()
    private var listeners: [UUID: @Sendable (PhotosEvent) -> Void] = [:]

    public init() {}

    public func add(_ listener: @escaping @Sendable (PhotosEvent) -> Void) -> PhotosSubscription {
        let id = UUID()
        lock.lock()
        listeners[id] = listener
        lock.unlock()
        return PhotosSubscription { [weak self] in
            self?.lock.lock()
            self?.listeners[id] = nil
            self?.lock.unlock()
        }
    }

    public func send(_ event: PhotosEvent) {
        lock.lock()
        let current = Array(listeners.values)
        lock.unlock()
        for listener in current { listener(event) }
    }
}

public struct PhotosFact: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var created: Double? = nil
    public var latitude: Double? = nil
    public var longitude: Double? = nil
    public var offsetMinutes: Double? = nil
    public var offsetGuessed: Bool? = nil
    public var adjusted: Double? = nil
    public var base: String? = nil
    public var caption: String? = nil
    public var keywords: [String]? = nil
    public var filename: String? = nil
    public var type: String? = nil
    public var favorite: Bool? = nil

    public init(width: Int, height: Int) { (self.width, self.height) = (width, height) }
}

public struct PhotosImageResult: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) { (self.width, self.height) = (width, height) }
}

/// The Photos library as the app needs it (the methods of `PhotosLibrary` in
/// desktop/photos-library.ts that PhotoKit answers). Failures are `AppFailure`s whose `code` is `<domain>:<code>`
/// of the NSError: `PHPhotosErrorDomain:3169` for a network error,
/// `ImageFlowPhotos:3072` for a cancelled request, `ImageFlowPhotos:3311` without access; `underlying` is the network
/// error an iCloud download failed with.
public protocol PhotosLibraryPort: AnyObject, Sendable {
    /// 'authorized', 'notDetermined', 'denied', 'restricted', 'limited', 'unsupported-system' or 'unsupported-build'.
    var status: String { get }
    /// Asks the system (its prompt, once) while the status is `notDetermined`; answers the status after it.
    func requestAccess() async -> String
    func cloudIdentifiers(_ locals: [String]) async throws -> [String?]
    func localIdentifiers(_ clouds: [String]) async throws -> [String?]
    func facts(_ locals: [String]) async throws -> [PhotosFact?]
    /// Writes the photo as it is now to the JPEG `file`: 1400 px on its long edge, or full size. Cancelling the task
    /// stops it, and it then throws `ImageFlowPhotos:3072`.
    func image(local: String, file: String, full: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> PhotosImageResult
    /// The photos of the last drag on this Mac that came from Photos.
    func dragged() -> [DraggedPhoto]
    /// The photos whose changes are reported, replacing the ones before.
    func track(_ locals: [String])
    func subscribe(_ listener: @escaping @Sendable (PhotosEvent) -> Void) -> PhotosSubscription
}

extension AppFailure {
    /// A failure of the Photos library with its code.
    public static func photos(_ message: String, domain: String, code: Int, underlying: String? = nil) -> AppFailure {
        AppFailure(message: message, code: "\(domain):\(code)", underlying: underlying)
    }

    public static let photosCancelled = AppFailure.photos("Cancelled.", domain: "ImageFlowPhotos", code: 3072)
    public static let photosNoAccess = AppFailure.photos("ImageFlow may not read the Photos library.", domain: "ImageFlowPhotos", code: 3311)
    public static let photosGone = AppFailure.photos("The photo is no longer in the Photos library.", domain: "PHPhotosErrorDomain", code: 3201)
}

/// The library the app uses, one for the whole app: every window reads the same.
public enum PhotosLibraries {
    /// What a check has in place of the user's library: the app sets it before anything asks, and a release has none to set. With one, PhotoKit is not touched at all, not even for its status.
    @MainActor public static var standIn: (([String: String]) -> PhotosLibraryPort?)?
    @MainActor public static let shared: PhotosLibraryPort = standIn?(CheckMode.environment) ?? PhotoKitLibrary()
}
