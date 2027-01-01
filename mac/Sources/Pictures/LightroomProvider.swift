import Foundation
import Synchronization

/// Lightroom Classic where it cannot run, as on an iPad. The photos that a book has from it are out of reach, as they are on a Mac without it: their previews are
/// shown, and nothing is asked of anybody.
final class AbsentLightroom: PictureProvider {
    static let colors: Set<String> = ["red", "yellow", "green", "blue", "purple"]
    static let words = "Lightroom Classic runs only on a Mac."

    let kind = PictureProviderKind.lightroom
    var status: PictureProviderStatus { .unsupported(Self.words) }
    private static var away: PictureProblem { PictureProblem(state: .offline, text: words) }

    func observe(_ pictures: [PictureReference]) async -> [PictureObservation] { pictures.map { _ in .failure(Self.away) } }
    func previews(of pictures: [PictureReference], rendering: PreviewRendering, staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {
        for picture in pictures { await deliver(picture.id, .unavailable(Self.away)) }
    }
    func originals(of pictures: [PictureReference], staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {
        for picture in pictures { await deliver(picture.id, .unavailable(Self.away)) }
    }
    func watch(_ pictures: [PictureReference], report: @escaping @Sendable (PictureProviderEvent) -> Void) -> PictureWatch { PictureWatch {} }
    func repairs(for state: PictureUnavailable) -> [PictureRepair] { [] }
}

#if os(macOS)
/// Pictures in a Lightroom Classic catalog (ADR 0011), read through the plugin over the `LightroomListener`: the jobs and
/// rules of desktop/providers/lightroom.ts and desktop/lightroom/protocol.ts.
///
/// - The revision is the plugin's; the content revision is the hash of the develop settings, which the plugin reads only
///   for a photo whose revision is not the one named with it (`known`).
/// - Previews are the thumbnails Lightroom keeps, and rendered where it keeps none. A photo being edited in Develop has
///   none: with an older picture it is `deferred`, and the plugin reports it once the user is in Library.
/// - Everything the plugin sends is checked before it is used: it is another process.
final class LightroomProvider: PictureProvider {
    let kind = PictureProviderKind.lightroom

    static let colors = AbsentLightroom.colors
    // An export session cannot be cancelled, so an abort takes effect between them: small ones at full size, larger ones
    // for previews, where each photo costs less the more there are.
    static let originalsPerJob = 5
    static let rendersPerJob = 20
    static let thumbnailsPerJob = 24
    static let rowsPerJob = 500
    static let thumbnailsSince = "1.1.0", showSince = "1.2.0", marksSince = "1.3.0", sizedThumbnailsSince = "1.3.1"

    static let gone = PictureProblem(state: .missing, text: "No longer in the Lightroom catalog.")

    private struct Watcher { let ids: [String: Set<String>]; let all: Set<String>; let report: @Sendable (PictureProviderEvent) -> Void }

    let listener: LightroomListener
    private let places: PlaceZones?
    private struct State {
        /// The develop hash last read of each photo, by catalog and UUID: a photo whose preview the book lacks is observed with
        /// every load, and the plugin reads a hash once per revision.
        var hashes: [String: PictureRevisions] = [:]
        var watchers: [UUID: Watcher] = [:]
        var subscription: PictureWatch?
    }
    private let state = Mutex(State())

    init(listener: LightroomListener, places: PlaceZones? = nil) {
        self.listener = listener
        self.places = places
        let subscription = listener.subscribe { [weak self] event in
            switch event {
            case .connection: self?.connectionChanged()
            case .changed(let uuids): self?.changed(uuids)
            case .sent: break
            }
        }
        state.withLock { $0.subscription = subscription }
    }

    // MARK: Status

    var status: PictureProviderStatus {
        listener.plugin == nil ? .offline("Lightroom Classic is not running, or its ImageFlow plugin is not connected.") : .ready
    }
    /// Whether the connected plugin sends no curation marks yet, so the app says to update it.
    var predatesMarks: Bool {
        guard let plugin = listener.plugin, plugin.isAtLeast("0.0.0") else { return false }
        return !plugin.isAtLeast(Self.marksSince)
    }

    private static func offline(_ text: String) -> PictureProblem { PictureProblem(state: .offline, text: text) }
    /// Why a photo is out of reach, or nil when its catalog is the open one: a UUID means nothing in another.
    private static func unreachable(_ catalog: String, _ plugin: LightroomPlugin?) -> PictureProblem? {
        guard let plugin else { return offline("Lightroom Classic is not running, or its ImageFlow plugin is not connected.") }
        return plugin.catalog == catalog ? nil : offline("Another Lightroom catalog is open" + (plugin.catalogName.map { " (\($0))" } ?? "") + ".")
    }
    private static func problem(_ error: Error) -> PictureProblem {
        if case LightroomError.offline(let text) = error { return offline(text) }
        return PictureProblem(state: .unreadable, text: "Original unavailable: " + error.localizedDescription)
    }
    private static func place(_ picture: PictureReference) -> (catalog: String, uuid: String) {
        if case .lightroom(let catalog, let uuid, _) = picture.locator { return (catalog, uuid.lowercased()) }
        return ("", "")
    }
    private static func uuid(_ picture: PictureReference) -> String { if case .lightroom(_, let uuid, _) = picture.locator { return uuid }; return "" }

    func repairs(for state: PictureUnavailable) -> [PictureRepair] { state == .offline ? [.launch] : [] }

    // MARK: Facts

    func observe(_ pictures: [PictureReference]) async -> [PictureObservation] {
        let plugin = listener.plugin
        var unplaced: [(id: String, facts: PictureFacts)] = []
        var results: [PictureObservation?] = pictures.map { Self.unreachable(Self.place($0).catalog, plugin).map { .failure($0) } }
        let open = results.indices.filter { results[$0] == nil }
        for start in stride(from: 0, to: open.count, by: Self.rowsPerJob) {
            let chunk = open[start..<min(open.count, start + Self.rowsPerJob)]
            let known: [Int: PictureRevisions] = state.withLock { state in
                chunk.reduce(into: [:]) { known, index in
                    let place = Self.place(pictures[index])
                    // Without a stored hash there is nothing to compare: the plugin then reads it.
                    known[index] = pictures[index].known.flatMap { $0.contentRevision == nil ? nil : $0 } ?? state.hashes[place.catalog + ":" + place.uuid]
                }
            }
            do {
                let answer = try await listener.request("metadata", ["photos": .array(chunk.map { index in
                    var photo: [String: PictureJSON] = ["uuid": .string(Self.uuid(pictures[index]))]
                    photo["known"] = known[index].map { .string($0.revision) }
                    return .object(photo)
                })])
                let rows = try Self.rows(answer)
                for index in chunk {
                    let place = Self.place(pictures[index])
                    guard let row = rows[place.uuid] else { results[index] = .failure(Self.gone); continue }
                    let revisions = PictureRevisions(revision: row.revision, contentRevision: row.develop ?? (known[index]?.revision == row.revision ? known[index]?.contentRevision : nil))
                    if revisions.contentRevision != nil { state.withLock { $0.hashes[place.catalog + ":" + place.uuid] = revisions } }
                    let placed = places?.placed(row.facts) ?? (facts: row.facts, isUnknown: false)
                    if placed.isUnknown { unplaced.append((pictures[index].id, row.facts)) }
                    results[index] = .success(PictureObserved(revisions: revisions, facts: placed.facts))
                }
            } catch { for index in chunk { results[index] = .failure(Self.problem(error)) } }
        }
        // Nothing waits for a geocoder: a place found later is a change.
        if let places, !unplaced.isEmpty {
            Task(priority: .utility) { [weak self, unplaced] in
                let found = await places.look(unplaced)
                if !found.isEmpty { self?.placed(found) }
            }
        }
        return results.map { $0! }
    }

    private func placed(_ ids: Set<String>) {
        for watcher in state.withLock({ Array($0.watchers.values) }) {
            let own = ids.intersection(watcher.all)
            if !own.isEmpty { watcher.report(.changed(own)) }
        }
    }

    private struct Unreadable: LocalizedError {
        let job: String
        var errorDescription: String? { "The Lightroom plugin answered the \(job) job with something ImageFlow cannot read." }
    }

    private static func token(_ value: PictureJSON?) -> String? { value?.string.flatMap { (1...300).contains($0.utf16.count) ? $0 : nil } }

    /// The rows of a `metadata` answer by lower-case UUID. One row that breaks the protocol fails the job; a mark that
    /// cannot be read is left out, as it only decorates.
    private static func rows(_ answer: PictureJSON) throws -> [String: (revision: String, develop: String?, facts: PictureFacts)] {
        guard let photos = answer["photos"]?.array, photos.count <= 10_000 else { throw Unreadable(job: "metadata") }
        var rows: [String: (revision: String, develop: String?, facts: PictureFacts)] = [:]
        for row in photos {
            func text(_ key: String, _ limit: Int = 10_000) throws -> String? {
                guard let value = row[key] else { return nil }
                guard let text = value.string, text.utf16.count <= limit else { throw Unreadable(job: "metadata") }
                return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
            }
            guard let uuid = row["uuid"]?.string, PictureLocator.isLightroomIdentifier(uuid), let revision = token(row["revision"]),
                  row["developHash"] == nil || token(row["developHash"]) != nil,
                  let width = row["width"]?.integer, let height = row["height"]?.integer, (1...1_000_000).contains(width), (1...1_000_000).contains(height) else { throw Unreadable(job: "metadata") }
            var facts = PictureFacts(width: width, height: height)
            facts.captured = captured(try text("captured", 40))
            if let gps = row["gps"] {
                guard let latitude = gps["latitude"]?.number, let longitude = gps["longitude"]?.number, abs(latitude) <= 90, abs(longitude) <= 180 else { throw Unreadable(job: "metadata") }
                (facts.latitude, facts.longitude) = (latitude, longitude)
            }
            (facts.cameraMake, facts.cameraModel) = (try text("cameraMake", 200), try text("cameraModel", 200))
            facts.provided["title"] = try text("title")
            facts.provided["caption"] = try text("caption")
            facts.provided["credit"] = try text("copyright") ?? text("creator")
            facts.provided["altText"] = try text("altText")
            var extra: [String: PictureJSON] = [:]
            extra["orientation"] = try text("orientation", 4).map(PictureJSON.string)
            extra["fileName"] = try text("fileName", 255).map(PictureJSON.string)
            if let rating = row["rating"]?.integer, (1...5).contains(rating) { extra["rating"] = .number(Double(rating)) }
            if let pick = row["pickStatus"]?.integer, abs(pick) == 1 { extra["flag"] = .string(pick == 1 ? "pick" : "reject") }
            if let color = row["colorNameForLabel"]?.string, colors.contains(color) {
                extra["color"] = .string(color)
                if let label = row["label"]?.string, label.utf16.count <= 200, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { extra["colorLabel"] = .string(label) }
            }
            facts.extra = extra
            rows[uuid.lowercased()] = (revision, token(row["developHash"]), facts)
        }
        return rows
    }

    private static let captureForm = try! NSRegularExpression(pattern: #"^(\d{4}-\d\d-\d\d)T(\d\d:\d\d)(?::(\d\d))?(?:\.\d+)?(Z|[+-]\d\d:?\d\d)?$"#)
    /// Lightroom's ISO 8601 capture time as a wall clock, with its offset where it has one.
    static func captured(_ text: String?) -> PictureCapture? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              let match = captureForm.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ at: Int) -> String? { Range(match.range(at: at), in: text).map { String(text[$0]) } }
        let offset = group(4).map { $0 == "Z" ? "+00:00" : $0.prefix(3) + ":" + $0.suffix(2) }
        return PictureCapture(dateTime: group(1)! + "T" + group(2)! + ":" + (group(3) ?? "00"), offset: offset)
    }

    // MARK: Pictures

    private struct Answer {
        var made: [String: PictureFile] = [:]
        var missing: Set<String> = []
        var failed: [String: String] = [:]
    }

    /// The parts of a `render` or `thumbnails` answer.
    private static func answer(_ answer: PictureJSON, job: String, list: String, failures: String, limit: Int, known: [String: PictureRevisions] = [:]) throws -> Answer {
        guard let files = answer[list]?.array, files.count <= limit else { throw Unreadable(job: job) }
        var parsed = Answer()
        for entry in files {
            guard let uuid = entry["uuid"]?.string, PictureLocator.isLightroomIdentifier(uuid), let file = entry["file"]?.string, (1...4096).contains(file.utf16.count),
                  let before = token(entry["before"]?["revision"]), let after = token(entry["after"]?["revision"]) else { throw Unreadable(job: job) }
            // The hash comes with a revision other than the one named with the photo; for that one it is the one known.
            let named = known[uuid.lowercased()]
            func revisions(_ revision: String, _ hash: String?) -> PictureRevisions {
                PictureRevisions(revision: revision, contentRevision: hash ?? (named?.revision == revision ? named?.contentRevision : nil))
            }
            let now = revisions(after, token(entry["after"]?["developHash"]))
            parsed.made[uuid.lowercased()] = PictureFile(file: URL(fileURLWithPath: file), before: before == after && job == "thumbnails" ? now : revisions(before, token(entry["before"]?["developHash"])), after: now)
        }
        parsed.missing = Set((answer["missing"]?.array ?? []).compactMap { $0.string?.lowercased() })
        for entry in answer[failures]?.array ?? [] { if let uuid = entry["uuid"]?.string { parsed.failed[uuid.lowercased()] = entry["error"]?.string ?? "It failed." } }
        return parsed
    }

    private struct Batch {
        let pictures: [PictureReference]
        var down: [String: PictureProblem] = [:]
        var folder: URL?
        var result: Result<Answer, PictureProblem> = .success(Answer())
    }

    /// One job for a few photos, in a folder of its own that what the plugin names must be in. A failed job is each photo's.
    private func batch(_ pictures: [PictureReference], staging: URL, _ job: ([PictureReference], URL) async throws -> Answer) async -> Batch {
        let plugin = listener.plugin
        var batch = Batch(pictures: pictures)
        for picture in pictures { batch.down[picture.id] = Self.unreachable(Self.place(picture).catalog, plugin) }
        let reachable = pictures.filter { batch.down[$0.id] == nil }
        guard !reachable.isEmpty else { return batch }
        do {
            let folder = staging.appendingPathComponent("lightroom-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            batch.folder = folder
            batch.result = .success(try await job(reachable, folder))
        } catch { batch.result = .failure(Self.problem(error)) }
        return batch
    }

    /// The batches in turn, up to the caller's cancel. With `ahead` Lightroom makes the next one while the caller takes this one's files.
    private func batches(_ pictures: [PictureReference], size: Int, ahead: Bool, make: @escaping @Sendable ([PictureReference]) async -> Batch,
                         take: (Batch) async -> Void) async {
        let parts = stride(from: 0, to: pictures.count, by: size).map { Array(pictures[$0..<min(pictures.count, $0 + size)]) }
        var next: Task<Batch, Never>?
        for (at, part) in parts.enumerated() {
            if Task.isCancelled { break }
            let current = next ?? Task { await make(part) }
            next = ahead && at + 1 < parts.count ? Task { [following = parts[at + 1]] in
                _ = await current.value
                return Task.isCancelled ? Batch(pictures: []) : await make(following)
            } : nil
            // A cancelled caller waits for no job, though Lightroom finishes the one it has: its answer is ignored.
            await take(await withTaskCancellationHandler { await current.value } onCancel: { [next] in current.cancel(); next?.cancel() })
        }
        next?.cancel()
    }

    private func deliver(_ batch: Batch, absent: String, kept: Bool = false, sized: Bool = false, _ deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {
        // One photo of the catalog may be in a book twice: each gets a file of its own.
        let uses = Dictionary(batch.pictures.map { (Self.place($0).uuid, 1) }, uniquingKeysWith: +)
        await forEachPicture(batch.pictures, atOnce: 8) { picture in
            if let problem = batch.down[picture.id] { return await deliver(picture.id, .unavailable(problem)) }
            let answer: Answer
            switch batch.result {
            case .failure(let problem): return await deliver(picture.id, .unavailable(problem))
            case .success(let own): answer = own
            }
            let uuid = Self.place(picture).uuid
            guard var made = answer.made[uuid] else {
                return await deliver(picture.id, .unavailable(answer.missing.contains(uuid) ? Self.gone
                    : PictureProblem(state: .unreadable, text: "Original unavailable: " + (answer.failed[uuid] ?? absent))))
            }
            guard let folder = batch.folder, let file = Self.written(made.file, in: folder) else {
                return await deliver(picture.id, .unavailable(PictureProblem(state: .unreadable, text: "Original unavailable: The Lightroom plugin wrote its picture outside the folder ImageFlow named.")))
            }
            made.file = file
            if uses[uuid] ?? 1 > 1 {
                let copy = folder.appendingPathComponent(UUID().uuidString)
                if (try? FileManager.default.copyItem(at: file, to: copy)) != nil { made.file = copy }
            }
            made.kept = kept; made.sized = sized
            await deliver(picture.id, .file(made))
        }
    }

    /// The regular file the plugin says it wrote, if it is really inside the folder it was given.
    private static func written(_ file: URL, in folder: URL) -> URL? {
        guard let actual = file.realPath, let root = folder.realPath else { return nil }
        return actual.path.hasPrefix(root.path + "/") && FileStamp(actual)?.isFile == true ? actual : nil
    }

    private func render(_ pictures: [PictureReference], full: Bool, staging: URL, _ report: @escaping @Sendable (String, PictureMade) async -> Void) async {
        await batches(pictures, size: full ? Self.originalsPerJob : Self.rendersPerJob, ahead: !full, make: { [self] part in
            await batch(part, staging: staging) { reachable, folder in
                try Self.answer(await listener.request("render", ["uuids": .array(reachable.map { .string(Self.uuid($0)) }), "size": .string(full ? "full" : "preview"), "folder": .string(folder.path)],
                    // Lightroom may be busy with the user's own export.
                    timeout: 60 + Double(reachable.count) * (full ? 30 : 10)), job: "render", list: "renders", failures: "failed", limit: 100)
            }
        }, take: { await deliver($0, absent: "Lightroom Classic rendered nothing for this photo.", report) })
    }

    func originals(of pictures: [PictureReference], staging: URL, deliver report: @escaping @Sendable (String, PictureMade) async -> Void) async {
        await render(pictures, full: true, staging: staging, report)
    }

    func previews(of pictures: [PictureReference], rendering: PreviewRendering, staging: URL, deliver report: @escaping @Sendable (String, PictureMade) async -> Void) async {
        // An older plugin keeps no thumbnails, nor does it answer a job it does not know.
        guard rendering != .always, let plugin = listener.plugin, plugin.isAtLeast(Self.thumbnailsSince) else { return await render(pictures, full: false, staging: staging, report) }
        let sized = plugin.isAtLeast(Self.sizedThumbnailsSince)
        var refused: [PictureReference] = []
        await batches(pictures, size: Self.thumbnailsPerJob, ahead: true, make: { [self] part in
            await batch(part, staging: staging) { reachable, folder in
                let known = Dictionary(reachable.compactMap { picture in picture.known.map { (Self.place(picture).uuid, $0) } }, uniquingKeysWith: { $1 })
                return try Self.answer(await listener.request("thumbnails", ["photos": .array(reachable.map { picture in
                    var photo: [String: PictureJSON] = ["uuid": .string(Self.uuid(picture))]
                    if let known = picture.known, known.contentRevision != nil { photo["known"] = .string(known.revision) }
                    return .object(photo)
                }), "folder": .string(folder.path)], timeout: 180), job: "thumbnails", list: "thumbnails", failures: "refused", limit: 1000, known: known)
            }
        }, take: { batch in
            // Refused by Lightroom, or the job failed while Lightroom is there: a render may still work.
            let turned = Set(batch.pictures.filter { picture in
                guard batch.down[picture.id] == nil else { return false }
                switch batch.result {
                case .success(let answer): return answer.failed[Self.place(picture).uuid] != nil
                case .failure(let problem): return problem.state == .unreadable
                }
            }.map(\.id))
            for picture in batch.pictures where turned.contains(picture.id) {
                if rendering == .never { await report(picture.id, .deferred) } else { refused.append(picture) }
            }
            let rest = Batch(pictures: batch.pictures.filter { !turned.contains($0.id) }, down: batch.down, folder: batch.folder, result: batch.result)
            await deliver(rest, absent: "Lightroom Classic has no preview of this photo.", kept: true, sized: sized, report)
        })
        if !refused.isEmpty, !Task.isCancelled { await render(refused, full: false, staging: staging, report) }
    }

    // MARK: Changes

    private func changed(_ uuids: [String]) {
        for watcher in state.withLock({ Array($0.watchers.values) }) {
            let ids = uuids.reduce(into: Set<String>()) { $0.formUnion(watcher.ids[$1.lowercased()] ?? []) }
            if !ids.isEmpty { watcher.report(.changed(ids)) }
        }
    }

    // A connection that comes, goes or opens another catalog changes every photo's state. Every one is told, also where the
    // plugin is there again by now: what was asked in between has failed.
    private func connectionChanged() {
        let now = status
        for watcher in state.withLock({ Array($0.watchers.values) }) { watcher.report(.status(now)); watcher.report(.changed(watcher.all)) }
    }

    func watch(_ pictures: [PictureReference], report: @escaping @Sendable (PictureProviderEvent) -> Void) -> PictureWatch {
        let id = UUID()
        let ids = pictures.reduce(into: [String: Set<String>]()) { $0[Self.place($1).uuid, default: []].insert($1.id) }
        state.withLock { $0.watchers[id] = Watcher(ids: ids, all: Set(pictures.map(\.id)), report: report) }
        listener.track(Array(Set(pictures.map(Self.uuid))), for: id)
        return PictureWatch { [weak self] in
            guard let self else { return }
            state.withLock { _ = $0.watchers.removeValue(forKey: id) }
            listener.track([], for: id)
        }
    }

    // MARK: Import and Show in Lightroom

    /// The photos selected in Lightroom now, for Import from Lightroom Classic….
    func selection() async throws -> LightroomSent {
        let answer = try await listener.request("selection", timeout: 30)
        guard let catalog = answer["catalog"]?.string, PictureLocator.isLightroomIdentifier(catalog), let photos = answer["photos"]?.array, photos.count <= 5000 else { throw Unreadable(job: "selection") }
        return LightroomSent(catalog: catalog, photos: try photos.map { photo in
            guard let uuid = photo["uuid"]?.string, PictureLocator.isLightroomIdentifier(uuid) else { throw Unreadable(job: "selection") }
            return .init(uuid: uuid, name: photo["name"]?.string)
        })
    }

    /// Selects photos of the open catalog in Lightroom. How many are selected, and the UUIDs the catalog does not hold.
    func show(_ uuids: [String]) async throws -> (shown: Int, missing: [String]) {
        guard let plugin = listener.plugin else { throw LightroomError.notConnected }
        guard plugin.isAtLeast(Self.showSince) else {
            throw LightroomError.failed("The ImageFlow plugin in Lightroom Classic is too old to show photos (\(plugin.version)). Update it, then quit and reopen Lightroom Classic.")
        }
        let answer = try await listener.request("show", ["uuids": .array(uuids.map(PictureJSON.string))], timeout: 30)
        guard let shown = answer["shown"]?.integer, (0...1000).contains(shown) else { throw Unreadable(job: "show") }
        return (shown, (answer["missing"]?.array ?? []).compactMap(\.string))
    }
}
#else
typealias LightroomProvider = AbsentLightroom
#endif
