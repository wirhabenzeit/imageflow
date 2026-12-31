// The fake of the Photos library. It is no module of the app: the tests of the package have it as ImageFlowPhotosFake, and the app compiles this file into itself, but not
// into a release (mac/Config/Release.xcconfig).
#if !IMAGEFLOW_RELEASE
import CoreGraphics
import Foundation
import ImageFlowPageChannel
import ImageFlowPhotosLibrary
import ImageIO
import UniformTypeIdentifiers

/// A Photos library made of a few generated pictures with facts, for tests and window checks: selected only under
/// `IMAGEFLOW_TEST_CONTROL=1` with `IMAGEFLOW_FAKE_PHOTOS` naming a fixture (`chosen(by:)`), and the only
/// library then: PhotoKit is not touched at all, not even for its status, so no system prompt can appear and no real
/// library is read.
///
/// The fixture is JSON:
///
///     { "status": "authorized",        // what `status` says to begin with
///       "onRequest": "authorized",     // what asking for access (`requestAccess`) makes it, while it is notDetermined
///       "imageDelayMs": 0,             // how long each picture takes, cancellable
///       "assets": [ { "local": "L1", "cloud": "C1", "width": 1600, "height": 1200, "color": "#c0562f",
///                     "created": 1.7e12, "offsetMinutes": 60, "caption": "…", "keywords": ["…"], "filename": "…",
///                     "favorite": true, "adjusted": 1.7e12, "missing": false } ],
///       "dragged": [ { "local": "L1", "file": "/…/Some.photoslibrary/…/x.jpeg", "isImage": true } ] }   // the last drag
///
/// A picture is the asset's colour with a lighter frame, 1400 px on its long edge or at full size.
public final class FakePhotosLibrary: PhotosLibraryPort, @unchecked Sendable {
    struct Asset: Codable, Equatable, Sendable {
        var local: String
        var cloud: String
        var width: Int
        var height: Int
        var color: String?
        var created: Double?
        var offsetMinutes: Double?
        var caption: String?
        var keywords: [String]?
        var filename: String?
        var favorite: Bool?
        var adjusted: Double?
        /// The library lost it: its facts are null and its picture fails as a vanished photo does.
        var missing: Bool?

        init(local: String, cloud: String, width: Int = 1600, height: Int = 1200, color: String? = nil) {
            self.local = local
            self.cloud = cloud
            self.width = width
            self.height = height
            self.color = color
        }
    }

    struct Fixture: Codable, Equatable, Sendable {
        var status: String?
        var onRequest: String?
        var imageDelayMs: Int?
        var assets: [Asset]
        var dragged: [DraggedPhoto]?
    }

    private let lock = NSLock()

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
    private var _status: String
    private var onRequest: String
    private var assets: [Asset]
    private let drag: [DraggedPhoto]
    private var _imageDelay: Duration
    private let subscribers = PhotosSubscribers()
    private var _requests = 0
    private var _images: [String] = []
    private var _cancelled = 0
    private var _tracked: [[String]] = []

    init(status: String = "authorized", onRequest: String = "authorized", imageDelayMs: Int = 0, assets: [Asset], dragged: [DraggedPhoto] = []) {
        _status = status
        self.onRequest = onRequest
        self.assets = assets
        drag = dragged
        _imageDelay = .milliseconds(imageDelayMs)
    }

    convenience init(fixture url: URL) throws {
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        self.init(status: fixture.status ?? "authorized", onRequest: fixture.onRequest ?? "authorized",
                  imageDelayMs: fixture.imageDelayMs ?? 0, assets: fixture.assets, dragged: fixture.dragged ?? [])
    }

    /// The fake that a test run (`IMAGEFLOW_TEST_CONTROL=1`) names with `IMAGEFLOW_FAKE_PHOTOS`: the app takes it in place of the library (`PhotosLibraries.standIn`, main.swift).
    /// Nil for every other run.
    public static func chosen(by environment: [String: String]) -> PhotosLibraryPort? {
        guard environment["IMAGEFLOW_TEST_CONTROL"] == "1", let path = environment["IMAGEFLOW_FAKE_PHOTOS"], !path.isEmpty else { return nil }
        do { return try FakePhotosLibrary(fixture: URL(fileURLWithPath: path)) }
        catch {
            fputs("ImageFlow could not read the fake Photos library \(path): \(error.localizedDescription)\n", stderr)
            // Never the user's in its place.
            return FakePhotosLibrary(status: "unsupported-build", assets: [])
        }
    }

    // MARK: What a test sees and sets

    public var status: String { lock.lock(); defer { lock.unlock() }; return _status }
    /// How many times access was asked for.
    public var requestAccessCalls: Int { lock.lock(); defer { lock.unlock() }; return _requests }
    /// The local identifiers whose pictures were asked for, in order.
    public var imageRequests: [String] { lock.lock(); defer { lock.unlock() }; return _images }
    /// How many picture requests were cancelled.
    public var cancelledImages: Int { lock.lock(); defer { lock.unlock() }; return _cancelled }
    /// Every set of photos `track` was given.
    public var trackedSets: [[String]] { lock.lock(); defer { lock.unlock() }; return _tracked }
    public var imageDelay: Duration {
        get { lock.lock(); defer { lock.unlock() }; return _imageDelay }
        set { lock.lock(); _imageDelay = newValue; lock.unlock() }
    }

    /// Makes the status what it is: as the user's answer in System Settings would, and tells the subscribers.
    public func setStatus(_ next: String) {
        lock.lock()
        let changed = _status != next
        _status = next
        lock.unlock()
        if changed { subscribers.send(.status(next)) }
    }

    /// Reports `locals` as changed, as the library does for tracked photos.
    public func emitChange(_ locals: [String]) { subscribers.send(.changed(locals)) }

    func replaceAssets(_ next: [Asset]) { lock.lock(); assets = next; lock.unlock() }

    // MARK: The library

    public func requestAccess() async -> String {
        let (ask, answer): (Bool, String) = locked { _requests += 1; return (_status == "notDetermined", onRequest) }
        guard ask else { return status }
        setStatus(answer)
        return answer
    }

    public func dragged() -> [DraggedPhoto] { drag }

    public func subscribe(_ listener: @escaping @Sendable (PhotosEvent) -> Void) -> PhotosSubscription { subscribers.add(listener) }

    private func asset(_ local: String) -> Asset? {
        lock.lock()
        defer { lock.unlock() }
        return assets.first { $0.local == local && $0.missing != true }
    }

    private func requireAccess() throws {
        if !PhotosAccess.canRead(status) { throw AppFailure.photosNoAccess }
    }

    public func cloudIdentifiers(_ locals: [String]) async throws -> [String?] {
        try requireAccess()
        return locals.map { asset($0)?.cloud }
    }

    public func localIdentifiers(_ clouds: [String]) async throws -> [String?] {
        try requireAccess()
        return locked { clouds.map { cloud in assets.first { $0.cloud == cloud && $0.missing != true }?.local } }
    }

    public func facts(_ locals: [String]) async throws -> [PhotosFact?] {
        try requireAccess()
        return locals.map { local in
            guard let asset = asset(local) else { return nil }
            var row = PhotosFact(width: asset.width, height: asset.height)
            row.created = asset.created
            row.offsetMinutes = asset.offsetMinutes ?? (asset.created == nil ? nil : 0)
            row.adjusted = asset.adjusted
            row.base = "compressed"
            row.caption = asset.caption
            row.keywords = asset.keywords
            row.filename = asset.filename
            row.type = "public.jpeg"
            if asset.favorite == true { row.favorite = true }
            return row
        }
    }

    public func image(local: String, file: String, full: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> PhotosImageResult {
        try requireAccess()
        let delay = locked { _images.append(local); return _imageDelay }
        do {
            if delay > .zero {
                // In quarters, so a progress report is seen before the end.
                for step in 1...4 {
                    try await Task.sleep(for: delay / 4)
                    progress(Double(step) / 4)
                }
            }
            try Task.checkCancellation()
        } catch is CancellationError {
            locked { _cancelled += 1 }
            throw AppFailure.photosCancelled
        }
        guard let asset = asset(local) else { throw AppFailure.photosGone }
        let scale = full ? 1 : min(1, 1400 / Double(max(asset.width, asset.height)))
        let width = max(1, Int((Double(asset.width) * scale).rounded())), height = max(1, Int((Double(asset.height) * scale).rounded()))
        try Self.writeJPEG(width: width, height: height, color: Self.color(asset.color), to: file)
        return PhotosImageResult(width: width, height: height)
    }

    public func track(_ locals: [String]) {
        lock.lock()
        _tracked.append(locals)
        lock.unlock()
    }

    // MARK: Pictures

    private static func color(_ hex: String?) -> (Double, Double, Double) {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return (0.5, 0.5, 0.5) }
        return (Double((value >> 16) & 255) / 255, Double((value >> 8) & 255) / 255, Double(value & 255) / 255)
    }

    private static func writeJPEG(width: Int, height: Int, color: (Double, Double, Double), to path: String) throws {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AppFailure.photos("The fake picture could not be made.", domain: "ImageFlowPhotos", code: 2)
        }
        context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // A lighter frame, so a picture is more than a flat colour.
        context.setFillColor(CGColor(srgbRed: min(1, color.0 + 0.25), green: min(1, color.1 + 0.25), blue: min(1, color.2 + 0.25), alpha: 1))
        context.fill(CGRect(x: width / 8, y: height / 8, width: width * 3 / 4, height: height * 3 / 4))
        context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AppFailure.photos("The fake picture could not be written.", domain: "ImageFlowPhotos", code: 2)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw AppFailure.photos("The fake picture could not be written.", domain: "ImageFlowPhotos", code: 2)
        }
    }
}
#endif
