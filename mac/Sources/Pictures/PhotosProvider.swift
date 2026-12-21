import Foundation
#if SWIFT_PACKAGE
// The library protocol, PhotoKit's implementation and the fake one. In the app everything is one module; the package
// exists for the tests, which build with testing enabled.
@testable import ImageFlowCanvas
#endif

/// Pictures in the Photos library of this Mac (ADR 0013), read through a `PhotosLibraryPort`: PhotoKit in the app, a fake
/// in tests. What it writes into a book is what desktop/providers/photos.ts writes, to the letter: a revision that came
/// out differently would fetch every preview of every book again.
///
/// - The content revision is the last edit with the size and whether the photo renders from RAW; the revision adds the
///   caption. A favourite is in neither, so a heart tapped in Photos asks for no picture.
/// - A photo is found by its cloud identifier where the local one names nothing here, and one this library does not have
///   is looked for again now and then, as iCloud Photos may still bring it.
final class PhotosProvider: PictureProvider, @unchecked Sendable {
    let kind = PictureProviderKind.photos

    static let previewsAtOnce = 4
    static let originalsAtOnce = 2
    /// Photos reported lately are told to a book that starts to watch them within this time.
    private static let recentFor: TimeInterval = 10 * 60
    private static let recentLimit = 10_000

    private struct Watcher { var ids: [String: Set<String>]; let all: [PictureReference]; let report: @Sendable (PictureProviderEvent) -> Void; var search: Task<Void, Never>? }

    private let library: PhotosLibraryPort
    private let recheck: Duration
    private let stall: Duration
    private let lock = NSLock()
    // This Mac's local identifier of each cloud identifier, once looked up: the lookup is costly.
    private var locals: [String: String] = [:]
    private var watchers: [UUID: Watcher] = [:]
    private var recent: [String: Date] = [:]
    private var lastStatus: String
    private var subscription: PhotosSubscription?

    /// `stall`: how long a picture may take without any progress. A download from iCloud can hang for good, and a few of
    /// them would keep every other picture waiting.
    init(library: PhotosLibraryPort, recheck: Duration = .seconds(300), stall: Duration = .seconds(60)) {
        self.stall = stall
        self.library = library
        self.recheck = recheck
        lastStatus = library.status
        subscription = library.subscribe { [weak self] event in
            switch event {
            case .status: self?.checkStatus()
            case .changed(let locals): self?.changed(locals)
            }
        }
    }

    // MARK: Status

    var status: PictureProviderStatus { Self.status(library.status) }

    private static func status(_ name: String) -> PictureProviderStatus {
        switch name {
        case "authorized": return .ready
        case "notDetermined": return .needsPermission(canAsk: true)
        case "unsupported-system": return .unsupported("Photos from Apple Photos need macOS 15.2 or later.")
        case "unsupported-build": return .unsupported("This build of ImageFlow cannot read the Photos library.")
        default: return .needsPermission(canAsk: false)
        }
    }

    /// Asks the user, through the system's prompt, where it was not asked before.
    func requestAccess() async -> PictureProviderStatus {
        let answer = await library.requestAccess()
        checkStatus()
        return Self.status(answer)
    }

    /// Compares the access with what it was. PhotoKit does not report a change made in System Settings, so the app calls
    /// this when it becomes active.
    func checkStatus() {
        let now = library.status
        let told: [(UUID, Watcher)] = lock.withLock {
            guard now != lastStatus else { return [] }
            lastStatus = now
            return watchers.map { ($0.key, $0.value) }
        }
        for (id, watcher) in told {
            watcher.report(.status(Self.status(now)))
            watcher.report(.changed(Set(watcher.all.map(\.id))))
            // Nothing could be found or tracked without access.
            if now == "authorized" { find(id) }
        }
    }

    // MARK: Problems

    static let gone = PictureProblem(state: .missing, text: "No longer in the Photos library.")
    /// src/away-originals.ts compares this text.
    static let notHere = PictureProblem(state: .missing, text: "Not in this Mac’s Photos library.")
    static let denied = PictureProblem(state: .denied, text: "ImageFlow may not read the Photos library. Allow it in System Settings → Privacy & Security → Photos.")

    private var accessProblem: PictureProblem? {
        switch status {
        case .ready: return nil
        case .unsupported(let text), .offline(let text): return PictureProblem(state: .unreadable, text: text)
        case .needsPermission: return Self.denied
        }
    }

    static func problem(_ error: Error) -> PictureProblem {
        // As a place that cannot be reached: asked again with the next look.
        if error is PictureTimeout { return PictureProblem(state: .offline, text: "Photos did not deliver this picture in time.") }
        let failure = error as? ServiceFailure
        let message = failure?.message ?? error.localizedDescription
        let cloud = PictureProblem(state: .offline, text: "Not downloaded from iCloud, and iCloud cannot be reached now.")
        if failure?.underlying != nil { return cloud }
        switch failure?.code {
        case "PHPhotosErrorDomain:3164", "PHPhotosErrorDomain:3169": return cloud
        case "PHPhotosErrorDomain:3114": return PictureProblem(state: .offline, text: "The Photos library is on a disk that is not connected.")
        case "PHPhotosErrorDomain:3142", "PHPhotosErrorDomain:3143": return PictureProblem(state: .offline, text: "The Photos library was moved or another one was chosen in Photos.")
        case "PHPhotosErrorDomain:3201", "PHPhotosErrorDomain:3303": return gone
        case "PHPhotosErrorDomain:3310", "PHPhotosErrorDomain:3311", "ImageFlowPhotos:3311": return denied
        case "NSCocoaErrorDomain:-1":
            return PictureProblem(state: .unreadable, text: "Photos did not answer (\(message)). Its photos are shown from their previews; quitting and opening ImageFlow again may help.")
        default: return PictureProblem(state: .unreadable, text: "Original unavailable: " + message)
        }
    }

    func repairs(for state: PictureUnavailable) -> [PictureRepair] { state == .denied ? [.allowAccess] : [] }

    // MARK: Facts

    /// A number as JavaScript writes it into a string: the revisions in books hold times this way.
    private static func text(_ number: Double) -> String { number == number.rounded() && abs(number) < 1e21 ? String(format: "%.0f", number) : "\(number)" }

    static func revisions(_ row: PhotosFact) -> PictureRevisions {
        let content = [row.adjusted.map(text) ?? "none", "\(row.width)x\(row.height)", row.base ?? "compressed"].joined(separator: ":")
        let caption = row.caption.flatMap { $0.isEmpty ? nil : ":" + PictureHash.sha256($0).prefix(16) } ?? ""
        return PictureRevisions(revision: content + caption, contentRevision: content)
    }

    /// A creation date in ms as the wall clock at the photo's offset.
    static func captured(_ created: Double?, offsetMinutes: Double?) -> PictureCapture? {
        guard let created, created.isFinite else { return nil }
        let offset = offsetMinutes.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let seconds = ((created + offset * 60_000).rounded(.towardZero) / 1000).rounded(.down)
        guard abs(seconds) <= 8.64e12 else { return nil }
        var time = time_t(seconds), parts = tm()
        gmtime_r(&time, &parts)
        let zone = Int(abs(offset))
        return PictureCapture(dateTime: String(format: "%04d-%02d-%02dT%02d:%02d:%02d", parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday, parts.tm_hour, parts.tm_min, parts.tm_sec),
                              offset: String(format: "%@%02d:%02d", offset < 0 ? "-" : "+", zone / 60, zone % 60))
    }

    static func facts(_ row: PhotosFact) -> PictureFacts {
        var facts = PictureFacts(width: row.width, height: row.height)
        facts.captured = captured(row.created, offsetMinutes: row.offsetMinutes)
        if let latitude = row.latitude, let longitude = row.longitude, latitude.isFinite, longitude.isFinite { (facts.latitude, facts.longitude) = (latitude, longitude) }
        if let caption = row.caption, !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { facts.provided["caption"] = caption }
        var extra: [String: PictureJSON] = [:]
        if let type = row.type, !type.isEmpty { extra["type"] = .string(type) }
        if let name = row.filename, !name.isEmpty { extra["fileName"] = .string(name) }
        if row.favorite == true { extra["favorite"] = .bool(true) }
        let keywords = (row.keywords ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !keywords.isEmpty { extra["keywords"] = .array(keywords.map(PictureJSON.string)) }
        if facts.captured != nil, row.offsetGuessed == true { extra["offsetGuessed"] = .bool(true) }
        facts.extra = extra
        return facts
    }

    /// The local identifier and facts of each picture, both nil for one this library does not have.
    private func resolve(_ pictures: [PictureReference]) async throws -> [(local: String?, row: PhotosFact?)] {
        let known: [(cloud: String, local: String?)] = lock.withLock {
            pictures.map { picture in
                guard case .photos(let cloud, let local, _) = picture.locator else { return ("", nil) }
                return (cloud, locals[cloud] ?? local)
            }
        }
        guard !known.isEmpty else { return [] }
        let rows = try await library.facts(known.map { $0.local ?? "" })
        var found = zip(known, rows).map { (local: $1 == nil ? nil : $0.local, row: $1) }
        let missing = found.indices.filter { found[$0].row == nil && !known[$0].cloud.isEmpty }
        guard !missing.isEmpty else { return found }
        let looked = try await library.localIdentifiers(missing.map { known[$0].cloud })
        let again = looked.contains { $0 != nil } ? try await library.facts(looked.map { $0 ?? "" }) : looked.map { _ in nil }
        for (at, index) in missing.enumerated() {
            guard let local = looked[at], let row = again[at] else { continue }
            found[index] = (local, row)
            lock.withLock { locals[known[index].cloud] = local }
        }
        return found
    }

    private func observed(_ pictures: [PictureReference]) async -> [(local: String?, observation: PictureObservation)] {
        if let problem = accessProblem { return pictures.map { _ in (nil, .failure(problem)) } }
        do {
            return zip(pictures, try await resolve(pictures)).map { picture, found in
                if let row = found.row { return (found.local, .success(PictureObserved(revisions: Self.revisions(row), facts: Self.facts(row)))) }
                // A sync leaves the local identifier out: a photo without one was added on another Mac.
                if case .photos(_, let local?, _) = picture.locator, !local.isEmpty { return (nil, .failure(Self.gone)) }
                return (nil, .failure(Self.notHere))
            }
        } catch {
            let problem = Self.problem(error)
            return pictures.map { _ in (nil, .failure(problem)) }
        }
    }

    func observe(_ pictures: [PictureReference]) async -> [PictureObservation] { await observed(pictures).map(\.observation) }

    // MARK: Pictures

    func previews(of pictures: [PictureReference], rendering: PreviewRendering, staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {
        await make(pictures, full: false, staging: staging, deliver: deliver)
    }
    func originals(of pictures: [PictureReference], staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {
        await make(pictures, full: true, staging: staging, deliver: deliver)
    }

    private func make(_ pictures: [PictureReference], full: Bool, staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {
        let before = await observed(pictures)
        let folder = staging.appendingPathComponent("photos-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch {
            for picture in pictures { await deliver(picture.id, .unavailable(Self.problem(error))) }
            return
        }
        let library = library, stall = stall
        await forEachPicture(Array(zip(pictures.indices, zip(pictures, before))), atOnce: full ? Self.originalsAtOnce : Self.previewsAtOnce) { [self] index, item in
            let (picture, found) = item
            let start: PictureObserved
            switch found.observation {
            case .failure(let problem): return await deliver(picture.id, .unavailable(problem))
            case .success(let observed): start = observed
            }
            guard let local = found.local else { return await deliver(picture.id, .unavailable(Self.gone)) }
            // Named by place, not by ID: an ID is the book's text.
            let file = folder.appendingPathComponent("\(index).jpg")
            do { _ = try await withPictureDeadline(stall) { alive in try await library.image(local: local, file: file.path, full: full, progress: { _ in alive() }) } }
            catch { return Task.isCancelled ? () : await deliver(picture.id, .unavailable(Self.problem(error))) }
            switch await observe([picture])[0] {
            case .failure(let problem): await deliver(picture.id, .unavailable(problem))
            case .success(let after): await deliver(picture.id, .file(PictureFile(file: file, before: start.revisions, after: after.revisions)))
            }
        }
    }

    // MARK: Changes

    private func changed(_ changedLocals: [String]) {
        let everything = changedLocals.contains("*")
        let told: [(@Sendable (PictureProviderEvent) -> Void, Set<String>)] = lock.withLock {
            if !everything {
                let now = Date()
                for local in changedLocals { recent[local] = now }
                if recent.count > Self.recentLimit {
                    recent = recent.filter { now.timeIntervalSince($0.value) < Self.recentFor }
                    if recent.count > Self.recentLimit { recent = Dictionary(uniqueKeysWithValues: recent.sorted { $0.value > $1.value }.prefix(Self.recentLimit).map { ($0.key, $0.value) }) }
                }
            }
            return watchers.values.map { watcher in
                (watcher.report, everything ? Set(watcher.all.map(\.id)) : changedLocals.reduce(into: []) { $0.formUnion(watcher.ids[$1] ?? []) })
            }
        }
        for (report, ids) in told where !ids.isEmpty { report(.changed(ids)) }
    }

    func watch(_ pictures: [PictureReference], report: @escaping @Sendable (PictureProviderEvent) -> Void) -> PictureWatch {
        let id = UUID()
        lock.withLock { watchers[id] = Watcher(ids: [:], all: pictures, report: report, search: nil) }
        find(id)
        return PictureWatch { [weak self] in
            guard let self else { return }
            lock.withLock { self.watchers.removeValue(forKey: id) }?.search?.cancel()
            track()
        }
    }

    /// Finds a watcher's pictures in the library and tracks them, then looks now and then for those that are not there.
    private func find(_ id: UUID) {
        let search = Task { [weak self, recheck] in
            guard var absent = self?.lock.withLock({ self?.watchers[id]?.all }) else { return }
            var first = true
            while !Task.isCancelled {
                guard let self else { return }
                // A lookup that fails (no access yet, Photos busy) leaves every picture to be looked for again.
                let found = status == .ready ? (try? await resolve(absent)) ?? [] : []
                let here = zip(absent, found).compactMap { picture, found in found.local.map { (picture.id, $0) } }
                if Task.isCancelled { return }
                let told: Set<String> = lock.withLock {
                    guard self.watchers[id] != nil else { return [] }
                    var told: Set<String> = []
                    for (picture, local) in here {
                        self.watchers[id]!.ids[local, default: []].insert(picture)
                        // Found only now, or changed before this book watched it.
                        if !first || self.recent[local].map({ Date().timeIntervalSince($0) < Self.recentFor }) == true { told.insert(picture) }
                    }
                    return told
                }
                if !here.isEmpty { track() }
                if !told.isEmpty { self.lock.withLock { self.watchers[id]?.report }?(.changed(told)) }
                let ids = Set(here.map(\.0))
                absent.removeAll { ids.contains($0.id) }
                if absent.isEmpty { return }
                first = false
                try? await Task.sleep(for: recheck)
            }
        }
        lock.withLock { () -> Task<Void, Never>? in
            guard watchers[id] != nil else { return search }
            defer { watchers[id]!.search = search }
            return watchers[id]!.search
        }?.cancel()
    }

    /// PhotoKit reports changes of one set of photos for the whole app.
    private func track() {
        // Under the lock, so that a later set is never replaced by an earlier one; `track` only queues.
        lock.withLock { library.track(Set(watchers.values.flatMap(\.ids.keys)).sorted()) }
    }
}
