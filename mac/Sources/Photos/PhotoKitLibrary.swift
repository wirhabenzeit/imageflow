#if canImport(AppKit)
import AppKit
import ImageFlowConcurrency
import Synchronization
#elseif canImport(UIKit)
import UIKit
#endif
import CoreImage
import CoreLocation
import Foundation
import ImageFlowBookCore
import ImageFlowPageChannel
import ImageIO
import Photos
import UniformTypeIdentifiers

// The Photos library on this Mac or iPad through PhotoKit, for the Apple Photos source provider (desktop/providers/photos.ts,
// ADR 0013). Read only: nothing here makes a change
// request. A port to Swift of desktop/native/photos.mm, which is written against Node's addon API and so could not be
// compiled into the app; its behaviour is kept, section by section (the comments name the parts).
//
// Pictures are written as 8-bit sRGB JPEGs: PhotoKit hands most of them over in Display P3, some at 16 bit.
//
// The provider needs macOS 15.2 or iOS 18.2 (archival cloud identifiers; `adjustmentTimestamp`, the revision of an edit, came in
// 15); captions and keywords need macOS 27. The newer properties are read by name at run time, so the app builds with
// an older SDK and still uses them wherever macOS has them. A process without `NSPhotoLibraryUsageDescription` in its
// Info.plist is killed by TCC when it asks for access, so `status` reports such a process as unsupported.

/// An image request from the call of `image` until its result: it may be cancelled exactly while it may still run.
/// `handle` is PhotoKit's once its request started; `cancelled` asks a request that has not started yet to stop when
/// it would. PhotoKit may answer a request before it returns its handle (a picture it has at hand), and PhotoKit is
/// never called under the lock: a cancel can answer at once, on the same thread.
private final class ImageRequest: Sendable {
    private struct State {
        var handle: PHImageRequestID = PHInvalidImageRequestID
        var cancelled = false, finished = false
    }
    private let state = Mutex(State())
    var cancelled: Bool { state.withLock { $0.cancelled } }

    func cancel() {
        let named = state.withLock { state in
            state.cancelled = true
            return state.finished ? PHInvalidImageRequestID : state.handle
        }
        if named != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(named) }
    }

    /// False when the request was cancelled before it started.
    var mayStart: Bool { !cancelled }

    func started(_ id: PHImageRequestID) {
        let cancel = state.withLock { state in
            // Answered already, before PhotoKit returned: nothing is left to cancel.
            if !state.finished { state.handle = id }
            return state.cancelled && !state.finished
        }
        if cancel { PHImageManager.default().cancelImageRequest(id) }
    }

    func finish() { state.withLock { $0.finished = true } }
}

final class PhotoKitLibrary: PhotosLibraryPort {
    private let subscribers: PhotosSubscribers
    private let offsets: CaptureOffsets
    /// PhotoKit does not declare its results as safe to hand to another thread, but they do not change: a new state of the library is a new result.
    private struct Tracked: @unchecked Sendable { let photos: PHFetchResult<PHAsset> }
    private let tracked = Mutex<Tracked?>(nil)
    /// `track` calls run one after another, in the order made: a later set of photos is never replaced by an earlier one.
    private let trackQueue = DispatchQueue(label: "imageflow.photos.track")
    private let observer = Mutex<ChangeObserver?>(nil)

    init() {
        let subscribers = PhotosSubscribers()
        self.subscribers = subscribers
        offsets = CaptureOffsets { subscribers.send(.changed($0)) }
    }

    // MARK: Access

    // macOS 15.2, iOS 18.2: archival cloud identifiers, which name a photo for good and on every Mac of the library.
    private var supportedSystem: Bool {
        if #available(macOS 15.2, iOS 18.2, *) { return true }
        return false
    }

    private var describesUsage: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") as? String)?.isEmpty == false
    }

    static func name(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "notDetermined"
        // The photos the user chose: an iPad only.
        case .limited: return "limited"
        @unknown default: return "denied"
        }
    }

    var status: String {
        guard supportedSystem else { return "unsupported-system" }
        guard describesUsage else { return "unsupported-build" }
        return Self.name(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    private var canRead: Bool { PhotosAccess.canRead(status) }

    /// Asks once (the system prompt) and answers the status after it.
    func requestAccess() async -> String {
        // The system's question is the user's to answer, so a test run never brings it up.
        guard status == "notDetermined", !CheckMode.isOn else { return status }
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { continuation.resume(returning: Self.name($0)) }
        }
        subscribers.send(.status(result))
        return result
    }

    func subscribe(_ listener: @escaping @Sendable (PhotosEvent) -> Void) -> PhotosSubscription {
        subscribers.add(listener)
    }

    func dragged() -> [DraggedPhoto] { DraggedPhoto.last() }

    // MARK: Identifiers

    /// The archival cloud identifier of each, or nil.
    func cloudIdentifiers(_ locals: [String]) async throws -> [String?] {
        guard canRead else { throw AppFailure.photosNoAccess }
        guard #available(macOS 15.2, iOS 18.2, *) else { return locals.map { _ in nil } }
        return await Task.detached(priority: .userInitiated) {
            let mappings = PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: locals)
            return locals.map { local -> String? in
                if case .success(let cloud)? = mappings[local] { return cloud.archivalString }
                return nil
            }
        }.value
    }

    /// This library's local identifier of each archival cloud identifier, or nil.
    func localIdentifiers(_ clouds: [String]) async throws -> [String?] {
        guard canRead else { throw AppFailure.photosNoAccess }
        guard #available(macOS 15.2, iOS 18.2, *) else { return clouds.map { _ in nil } }
        return await Task.detached(priority: .userInitiated) {
            let identifiers = clouds.map { PHCloudIdentifier(archivalString: $0) }
            let mappings = PHPhotoLibrary.shared().localIdentifierMappings(for: identifiers.compactMap { $0 })
            return identifiers.map { identifier -> String? in
                guard let identifier, case .success(let local)? = mappings[identifier] else { return nil }
                return local
            }
        }.value
    }

    // MARK: Facts

    /// This Mac's UTC offset at an instant, in minutes: the guess for a photo whose own is not known.
    private static func macOffset(_ date: Date) -> Int { TimeZone.current.secondsFromGMT(for: date) / 60 }

    /// The value of a property by name, where this macOS has it (older SDKs lack the symbol, not the property).
    private static func property(_ object: NSObject?, _ name: String) -> Any? {
        guard let object, object.responds(to: Selector(name)) else { return nil }
        return object.value(forKey: name)
    }

    /// For each local identifier, nil when the library has no such still photo, else its facts: `offsetMinutes` is the
    /// original's own (EXIF OffsetTimeOriginal) once it has been read (`CaptureOffsets`), or where the original is not
    /// on this Mac or records none, that of the time zone of the place it was taken. Until then, and for a photo
    /// neither tells, it is this Mac's offset at that instant, and `offsetGuessed` is true.
    func facts(_ locals: [String]) async throws -> [PhotosFact?] {
        guard canRead else { throw AppFailure.photosNoAccess }
        if let unavailable = PHPhotoLibrary.shared().unavailabilityReason { throw Self.failure(unavailable) }
        return await Task.detached(priority: .userInitiated) { [offsets] in
            let options = PHFetchOptions()
            options.includeHiddenAssets = true
            if options.responds(to: Selector(("setPrefetchAssetExtendedMetadata:"))) { options.setValue(true, forKey: "prefetchAssetExtendedMetadata") }
            var byID: [String: PHAsset] = [:]
            PHAsset.fetchAssets(withLocalIdentifiers: locals, options: options).enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
            var rows: [PhotosFact?] = []
            var unread: [PHAsset] = []
            for local in locals {
                guard let asset = byID[local], asset.mediaType == .image, asset.pixelWidth > 0, asset.pixelHeight > 0 else { rows.append(nil); continue }
                var row = PhotosFact(width: asset.pixelWidth, height: asset.pixelHeight)
                if let created = asset.creationDate {
                    row.created = (created.timeIntervalSince1970 * 1000).rounded()
                    switch offsets.known(local) {
                    case .minutes(let own)?:
                        row.offsetMinutes = Double(own)
                    case let known:
                        row.offsetMinutes = Double(Self.macOffset(created))
                        row.offsetGuessed = true
                        if known == nil { unread.append(asset) }
                    }
                }
                if let location = asset.location, CLLocationCoordinate2DIsValid(location.coordinate) {
                    row.latitude = location.coordinate.latitude
                    row.longitude = location.coordinate.longitude
                }
                // The last edit or revert (macOS 15): null for a photo never edited, absent where the system does not say.
                if asset.responds(to: Selector(("adjustmentTimestamp"))) {
                    row.adjusted = (Self.property(asset, "adjustmentTimestamp") as? Date).map { ($0.timeIntervalSince1970 * 1000).rounded() }
                }
                // Whether it renders from RAW (macOS 27: PHOriginalResourceChoiceRaw is 1).
                row.base = (Self.property(asset, "originalResourceChoice") as? NSNumber)?.intValue == 1 ? "raw" : "compressed"
                // Caption, keywords and file name (macOS 27).
                let metadata = Self.property(asset, "extendedMetadata") as? NSObject
                if let caption = Self.property(metadata, "caption") as? String, !caption.isEmpty { row.caption = caption }
                if let keywords = Self.property(metadata, "keywords") as? [String], !keywords.isEmpty { row.keywords = keywords }
                if let filename = Self.property(metadata, "originalFilename") as? String, !filename.isEmpty { row.filename = filename }
                // Its type (macOS 26).
                if let type = Self.property(Self.property(asset, "contentType") as? NSObject, "identifier") as? String { row.type = type }
                // Whether it is a favourite, only when it is one.
                if asset.isFavorite { row.favorite = true }
                rows.append(row)
            }
            offsets.read(unread)
            return rows
        }.value
    }

    // MARK: Pictures

    /// An error as `PhotosProvider` reads it: `<domain>:<code>`, and the network error PhotoKit wrapped (a failed download:
    /// NSURLErrorDomain -1009) found in the errors of its own iCloud domains.
    static func failure(_ error: Error) -> AppFailure {
        let ns = error as NSError
        var underlying: String?
        var next = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        var depth = 0
        while let inner = next, depth < 4 {
            if inner.domain == NSURLErrorDomain { underlying = "\(inner.domain):\(inner.code)"; break }
            next = inner.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return AppFailure.photos(ns.localizedDescription.isEmpty ? "Photos could not answer." : ns.localizedDescription,
                                     domain: ns.domain, code: ns.code, underlying: underlying)
    }

    /// Writes the photo as it is now (with its edits) to `file`, 1400 px on its long edge or at full size, downloading
    /// it from iCloud where it is not on this Mac.
    func image(local: String, file: String, full: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> PhotosImageResult {
        let request = ImageRequest()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PhotosImageResult, Error>) in
                let once = Once(continuation)
                DispatchQueue.global(qos: .userInitiated).async {
                    autoreleasepool { self.start(request, local: local, file: file, full: full, progress: progress, once: once) }
                }
            }
        } onCancel: { request.cancel() }
    }

    private func start(_ request: ImageRequest, local: String, file: String, full: Bool, progress: @escaping @Sendable (Double) -> Void,
                       once: Once<PhotosImageResult>) {
        guard canRead else { request.finish(); return once.resume(with: .failure(AppFailure.photosNoAccess)) }
        // A library on a disk that went away answers no photo at all: that is no photo gone from it.
        if let unavailable = PHPhotoLibrary.shared().unavailabilityReason { request.finish(); return once.resume(with: .failure(Self.failure(unavailable))) }
        let fetch = PHFetchOptions()
        fetch.includeHiddenAssets = true
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [local], options: fetch).firstObject else {
            request.finish()
            return once.resume(with: .failure(AppFailure.photosGone))
        }
        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        options.progressHandler = { fraction, _, _, _ in progress(fraction) }
        let target = full ? PHImageManagerMaximumSize : CGSize(width: 1400, height: 1400)
        guard request.mayStart else { request.finish(); return once.resume(with: .failure(AppFailure.photosCancelled)) }
        let handle = PHImageManager.default().requestImage(for: asset, targetSize: target, contentMode: full ? .default : .aspectFit, options: options) { image, info in
            if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
            request.finish()
            if (info?[PHImageCancelledKey] as? Bool) == true { return once.resume(with: .failure(AppFailure.photosCancelled)) }
            guard let image, let (cg, orientation) = Self.pixels(image) else {
                let error = info?[PHImageErrorKey] as? Error
                return once.resume(with: .failure(error.map(Self.failure) ?? AppFailure.photos("Photos returned no picture.", domain: "ImageFlowPhotos", code: 2)))
            }
            // The handler runs on the main thread: the conversion, about 150 ms for a full-size photo, does not.
            DispatchQueue.global(qos: .userInitiated).async {
                autoreleasepool {
                    do {
                        once.resume(with: .success(try Self.writeJPEG(cg, orientation, to: file, quality: full ? 0.95 : 0.86)))
                    } catch { once.resume(with: .failure(error)) }
                }
            }
        }
        request.started(handle)
    }

    /// The picture PhotoKit handed over, and how it has to be turned: a `UIImage` says that beside its pixels, an `NSImage` has them upright.
    #if canImport(AppKit)
    private static func pixels(_ image: NSImage) -> (CGImage, CGImagePropertyOrientation)? {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil).map { ($0, .up) }
    }
    #elseif canImport(UIKit)
    private static func pixels(_ image: UIImage) -> (CGImage, CGImagePropertyOrientation)? {
        guard let cg = image.cgImage else { return nil }
        switch image.imageOrientation {
        case .up: return (cg, .up)
        case .upMirrored: return (cg, .upMirrored)
        case .down: return (cg, .down)
        case .downMirrored: return (cg, .downMirrored)
        case .left: return (cg, .left)
        case .leftMirrored: return (cg, .leftMirrored)
        case .right: return (cg, .right)
        case .rightMirrored: return (cg, .rightMirrored)
        @unknown default: return (cg, .up)
        }
    }
    #endif

    /// An 8-bit sRGB JPEG of `image`, turned upright, at `path`, on a white ground. Answers its size.
    static func writeJPEG(_ image: CGImage, _ orientation: CGImagePropertyOrientation = .up, to path: String, quality: Double) throws -> PhotosImageResult {
        let own = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let turn = orientation == .up ? CGAffineTransform.identity : CIImage(cgImage: image).orientationTransform(for: orientation)
        let turned = own.applying(turn), width = Int(turned.width.rounded()), height = Int(turned.height.rounded())
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AppFailure.photos("Not enough memory to convert the picture.", domain: "ImageFlowPhotos", code: 2)
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.translateBy(x: -turned.minX, y: -turned.minY)
        context.concatenate(turn)
        context.draw(image, in: own)
        guard let converted = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AppFailure.photos("The picture could not be written.", domain: "ImageFlowPhotos", code: 2)
        }
        CGImageDestinationAddImage(destination, converted, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw AppFailure.photos("The picture could not be written.", domain: "ImageFlowPhotos", code: 2)
        }
        return PhotosImageResult(width: width, height: height)
    }

    // MARK: Changes

    /// The photos whose changes are reported, replacing the ones before. Registers the observer once.
    func track(_ locals: [String]) {
        guard canRead else { return }
        trackQueue.async { [self] in
            autoreleasepool {
                let options = PHFetchOptions()
                options.includeHiddenAssets = true
                let result = locals.isEmpty ? nil : Tracked(photos: PHAsset.fetchAssets(withLocalIdentifiers: locals, options: options))
                tracked.withLock { $0 = result }
                let isRegistered = observer.withLock { $0 != nil }
                if !isRegistered {
                    let next = ChangeObserver(self)
                    observer.withLock { $0 = next }
                    PHPhotoLibrary.shared().register(next as PHPhotoLibraryChangeObserver)
                    PHPhotoLibrary.shared().register(next as PHPhotoLibraryAvailabilityObserver)
                }
            }
        }
    }

    fileprivate func libraryChanged(_ change: PHChange) {
        tracked.withLock { tracked in
            guard let current = tracked, let details = change.changeDetails(for: current.photos) else { return }
            let ids = (details.changedObjects + details.insertedObjects + details.removedObjects).map(\.localIdentifier)
            tracked = Tracked(photos: details.fetchResultAfterChanges)
            // Sent outside the lock's reach of PhotoKit: listeners only hop to their own queue.
            if !ids.isEmpty { subscribers.send(.changed(ids)) }
        }
    }

    fileprivate func libraryUnavailable() { subscribers.send(.changed(["*"])) }

    private final class ChangeObserver: NSObject, PHPhotoLibraryChangeObserver, PHPhotoLibraryAvailabilityObserver, Sendable {
        private weak let library: PhotoKitLibrary?
        init(_ library: PhotoKitLibrary) { self.library = library }
        func photoLibraryDidChange(_ changeInstance: PHChange) { library?.libraryChanged(changeInstance) }
        func photoLibraryDidBecomeUnavailable(_ photoLibrary: PHPhotoLibrary) { library?.libraryUnavailable() }
    }
}

// MARK: - Capture offsets

/// The UTC offset each photo was taken at, as its original records it (EXIF OffsetTimeOriginal, else
/// OffsetTimeDigitized; OffsetTime is the modification time's; PhotoKit has no public time zone, and a zone set in
/// Photos' Adjust Date & Time is not read), by local identifier: minutes, or `recordsNone` for an original that records none.
/// An original never changes, so what was read holds for the process.
///
/// They are read in the background, one photo after another, and only where the original is on this Mac (else its place
/// says, see `offsetByPlace`): nothing is downloaded from iCloud for them. Reading stops once ImageIO finds an offset,
/// mostly in the first chunk of the file; that the original records none is concluded from the whole file only. A photo
/// whose offset turns out to differ from the guess `facts` gave is reported as changed, so a book that shows it
/// observes it again and records the right capture time: a few seconds after the first of them, so that many read at
/// once reload a book once. A photo whose original is not on this Mac is tried again after a while, as it may have
/// been downloaded meanwhile.
final class CaptureOffsets: Sendable {
    enum Offset: Equatable, Sendable { case minutes(Int), recordsNone }

    private struct State {
        var offsets: [String: Offset] = [:]
        var tried: [String: Date] = [:]
        var queued: Set<String> = []
        var changed: [String] = []
        var zones: [String: ZoneResult] = [:]
    }
    private let state = Mutex(State())
    /// Called with the corrections read so far.
    private let report: @Sendable ([String]) -> Void

    init(report: @escaping @Sendable ([String]) -> Void) { self.report = report }

    private static let retry: TimeInterval = 600
    /// Enough for the metadata of any original: one read this far without finding it is taken to record no offset.
    private static let readLimit = 64 * 1024 * 1024
    /// How long one original may take to read before it is left for later, so that one stalled file holds up little.
    private static let readTimeout: DispatchTimeInterval = .seconds(10)
    /// Corrections are reported this long after the first of them, together.
    private static let reportDelay: DispatchTimeInterval = .seconds(3)
    /// A place's time zone lookup may take this long.
    private static let zoneTimeout: DispatchTimeInterval = .seconds(15)

    private let queue = DispatchQueue(label: "imageflow.photos.offsets", qos: .utility)
    private let zonesQueue = DispatchQueue(label: "imageflow.photos.zones", qos: .userInitiated)

    enum ZoneResult: Sendable { case zone(TimeZone), noZone }

    /// The original's own offset, `.recordsNone` for one known to record none, or nil when it is not known yet.
    func known(_ local: String) -> Offset? { state.withLock { $0.offsets[local] } }

    /// Minutes of an EXIF offset such as `+06:00`, or nil for anything else.
    static func exifOffsetMinutes(_ text: Any?) -> Int? {
        guard let text = text as? String else { return nil }
        let value = Array(text.trimmingCharacters(in: .whitespacesAndNewlines).utf16)
        guard value.count == 6, value[3] == 58 else { return nil }
        let sign = value[0]
        guard sign == 43 || sign == 45 else { return nil }
        // ASCII digits only.
        for at in [1, 2, 4, 5] where value[at] < 48 || value[at] > 57 { return nil }
        func digits(_ a: Int, _ b: Int) -> Int { Int(value[a] - 48) * 10 + Int(value[b] - 48) }
        let hours = digits(1, 2), minutes = digits(4, 5)
        let total = (sign == 45 ? -1 : 1) * (hours * 60 + minutes)
        if minutes > 59 || total < -12 * 60 || total > 14 * 60 { return nil }
        return total
    }

    /// What the metadata in `data` says of the offset: minutes, or `.recordsNone` when it records none. Of the start of a file
    /// only (`whole` false), only an offset found counts, and nil means it is not known yet: the EXIF block may hold the
    /// capture time in the part read and its offset in the part not read yet, and ImageIO reports an EXIF dictionary of
    /// its own making for files without one.
    static func offset(in data: Data, whole: Bool) -> Offset? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let properties = CGImageSourceGetCount(source) > 0 ? CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] : nil
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        if let own = exifOffsetMinutes(exif?[kCGImagePropertyExifOffsetTimeOriginal]) ?? exifOffsetMinutes(exif?[kCGImagePropertyExifOffsetTimeDigitized]) {
            return .minutes(own)
        }
        return whole ? Offset.recordsNone : nil
    }

    /// The offset the original of `asset` records (see `offset(in:whole:)`), or nil where it is not on this Mac or unreadable.
    private func readOffset(_ asset: PHAsset) -> Offset? {
        var original: PHAssetResource?
        for resource in PHAssetResource.assetResources(for: asset) {
            if resource.type == .photo { original = resource; break }
            if original == nil, resource.type == .alternatePhoto { original = resource }
        }
        guard let original else { return nil }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let read = OffsetRead()
        let manager = PHAssetResourceManager.default()
        let finished = DispatchSemaphore(value: 0)
        let named = manager.requestData(for: original, options: options, dataReceivedHandler: { chunk in
            if read.receive(chunk, limit: Self.readLimit, manager: manager) { finished.signal() }
        }, completionHandler: { error in
            read.complete(failed: error != nil)
            finished.signal()
        })
        read.named(named, manager: manager)
        if finished.wait(timeout: .now() + Self.readTimeout) == .timedOut {
            read.abandon()
            manager.cancelDataRequest(named)
            return nil
        }
        return read.found
    }

    /// The state of one original's read, shared by PhotoKit's two handlers.
    private final class OffsetRead: Sendable {
        private struct State {
            var data = Data()
            var done = false
            var parseAt = 0
            var request: PHAssetResourceDataRequestID = PHInvalidAssetResourceDataRequestID
            var cancelWanted = false
            var found: Offset?
        }
        private let state = Mutex(State())
        var found: Offset? { state.withLock { $0.found } }

        /// True when the read is over.
        func receive(_ chunk: Data, limit: Int, manager: PHAssetResourceManager) -> Bool {
            let enough = state.withLock { state in
                if state.done { return false }
                state.data.append(chunk)
                // Parsed again each time the data doubled: an original without EXIF is read to its end, and parsed a few times only.
                if state.data.count >= state.parseAt { state.found = CaptureOffsets.offset(in: state.data, whole: false); state.parseAt = state.data.count * 2 }
                // One this large records no offset where ImageIO could find it.
                if state.found == nil, state.data.count > limit { state.found = Offset.recordsNone }
                if state.found != nil { state.done = true }
                return state.done
            }
            if enough { stop(manager) }
            return enough
        }

        func complete(failed: Bool) {
            state.withLock { state in
                if state.done { return }
                state.done = true
                // The whole file came without an offset: it records none. A failure (not on this Mac) tells nothing.
                if !failed { state.found = CaptureOffsets.offset(in: state.data, whole: true) }
            }
        }

        func abandon() { state.withLock { $0.done = true } }

        /// The request is named only once `requestData` returns, and its handler may be called before: a stop asked
        /// for then is made as soon as it is named.
        func named(_ id: PHAssetResourceDataRequestID, manager: PHAssetResourceManager) {
            let cancel = state.withLock { state in
                state.request = id
                return state.cancelWanted
            }
            if cancel { manager.cancelDataRequest(id) }
        }

        private func stop(_ manager: PHAssetResourceManager) {
            let id = state.withLock { state in
                if state.request == PHInvalidAssetResourceDataRequestID { state.cancelWanted = true }
                return state.request
            }
            if id != PHInvalidAssetResourceDataRequestID { manager.cancelDataRequest(id) }
        }
    }

    /// The time zone at `location`, or nil where it could not be looked up now. Asked of Apple's geocoder, which needs
    /// the network but no download of the original and no location permission, once per cell of about 10 km, so a
    /// trip's photos ask a handful of times. A failed lookup (offline, throttled) tells nothing and is not kept; a
    /// place with no time zone (open sea) is kept as such.
    private func zone(at location: CLLocation) -> ZoneResult? {
        let at = location.coordinate
        let cell = String(format: "%.1f,%.1f", (at.latitude * 10).rounded() / 10, (at.longitude * 10).rounded() / 10)
        if let known = state.withLock({ $0.zones[cell] }) { return known }
        let answer = Mutex<ZoneResult?>(nil)
        let done = DispatchSemaphore(value: 0)
        let geocoder = CLGeocoder()
        geocoder.reverseGeocodeLocation(location) { placemarks, error in
            if error == nil {
                let found = placemarks?.first?.timeZone.map { ZoneResult.zone($0) } ?? .noZone
                answer.withLock { $0 = found }
            } else if let error = error as? CLError, error.code == .geocodeFoundNoResult { answer.withLock { $0 = .noZone } }
            done.signal()
        }
        if done.wait(timeout: .now() + Self.zoneTimeout) == .timedOut { geocoder.cancelGeocode(); return nil }
        guard let found = answer.withLock({ $0 }) else { return nil }
        state.withLock { $0.zones[cell] = found }
        return found
    }

    /// What the place of `asset` says of its offset where its original said `own`: `own` when it is an offset; else
    /// the offset of the place's time zone at that instant, or what `own` was where the place tells nothing. Where the
    /// lookup failed, nil (try again later) rather than `.recordsNone`, so the place is asked again.
    private func offsetByPlace(_ asset: PHAsset, _ own: Offset?) -> Offset? {
        if case .minutes? = own { return own }
        guard let created = asset.creationDate, let location = asset.location, CLLocationCoordinate2DIsValid(location.coordinate) else { return own }
        switch zonesQueue.sync(execute: { zone(at: location) }) {
        case .zone(let zone)?: return .minutes(zone.secondsFromGMT(for: created) / 60)
        case .noZone?: return own
        case nil: return nil
        }
    }

    /// Reads the offsets of `assets` in the background (see above); those read or queued already are skipped.
    func read(_ assets: [PHAsset]) {
        let todo = state.withLock { state in
            assets.filter { asset in
                let local = asset.localIdentifier
                if state.offsets[local] != nil || state.queued.contains(local) || (state.tried[local].map { -$0.timeIntervalSinceNow < Self.retry } ?? false) { return false }
                state.queued.insert(local)
                return true
            }
        }
        guard !todo.isEmpty else { return }
        queue.async { [self, todo] in
            for asset in todo {
                autoreleasepool {
                    // The original's own offset, else its place's (API-020).
                    let own = offsetByPlace(asset, readOffset(asset))
                    let local = asset.localIdentifier, hasDate = asset.creationDate != nil
                    let first = state.withLock { state in
                        state.queued.remove(local)
                        guard let own else {
                            state.tried[local] = Date()
                            return false
                        }
                        state.offsets[local] = own
                        state.tried[local] = nil
                        // Reported also when it equals this Mac's offset: the book then records it without `offsetGuessed`, so
                        // another Mac in another zone keeps it rather than guessing anew. Not a visible change, so it reloads nothing.
                        guard case .minutes = own, hasDate else { return false }
                        // The first correction since the last report schedules the next one, off this queue: a slow original
                        // after it does not hold it up.
                        defer { state.changed.append(local) }
                        return state.changed.isEmpty
                    }
                    if first { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.reportDelay) { [weak self] in self?.reportChanges() } }
                }
            }
        }
    }

    private func reportChanges() {
        let ids = state.withLock { state in
            defer { state.changed = [] }
            return state.changed
        }
        if !ids.isEmpty { report(ids) }
    }
}

/// A cloud identifier as a string that can be stored and read back on another Mac.
///
/// The macOS 27 SDK names this `archivalStringValue`; older SDKs, such as the one on the hosted Macs that run the
/// checks, declare only `stringValue`. The two hold the same string and read each other's, so this uses the name both
/// SDKs have and the package builds with either.
public extension PHCloudIdentifier {
    var archivalString: String { stringValue }

    /// Nil for a string that is no cloud identifier, as `init(archivalStringValue:)` answers.
    convenience init?(archivalString: String) {
        self.init(stringValue: archivalString)
        if stringValue != archivalString { return nil }
    }
}
