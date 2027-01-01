import Foundation
import ImageFlowConcurrency
import ImageFlowLocations

/// How a linked text or parameter file of an open book is now.
public struct LinkedDocument: Equatable, Sendable {
    /// nil while it can be read, else why not.
    public var problem: String?
    public var state: PictureReport.State
    /// Of one that can be read.
    public var contents: Data?
    /// Of what is in the file.
    public internal(set) var digest: String?
    /// Where it is, of one that can be read.
    public internal(set) var file: URL?
    var stamp: String?
}

/// A linked text or parameter file that is there, and of which nobody can say what it holds now.
public struct UnreadLinked: LocalizedError, Equatable, Sendable {
    /// What the book calls it.
    public let name: String
    /// Why it cannot be read; nil while it is being changed.
    public let problem: String?
    public var errorDescription: String? {
        "“\(name)” " + (problem.map { "cannot be read as it is now. " + $0 + ($0.hasSuffix(".") ? "" : ".") + " Try again when it can be read, or locate another file for it." } ?? "is being changed by another program. Try again when that is done.")
    }
}

/// What was just read of a linked text or parameter file, for the copy that the book keeps of it.
public struct LinkedReading: Equatable, Sendable {
    /// `markdown:<id>` or `file:<id>`.
    public let key: String
    /// Of the original.
    public let path: String
    public let contents: Data
}

/// The sources of an open book that are files: its photos in the folder and linked from elsewhere, and its linked texts and parameter files. It finds
/// them, reads what is new, stores the previews, and follows each file where it is.
///
/// A photo is shown at once by what the book has recorded of it. Whether its file is the one that was recorded is told by its stamp, which the book's state on
/// this Mac keeps (`FileMemory`): only another one is read, in the background.
actor BookFileSources {
    struct Pace: Sendable {
        /// How long the folders are heard before their files are looked at.
        var quiet: TimeInterval = 0.3
        /// For what the system tells nothing of: files that are away, and those on a server.
        var poll: Duration = .seconds(10)
        /// Before a file that may still be being written is read again.
        var half: Duration = .milliseconds(700)
        /// Before a missing text or file is looked for under another name once more; then twice as long each time, up to `renameLongest`.
        var rename: TimeInterval = 30, renameLongest: TimeInterval = 600
    }
    static let readAtOnce = 4

    private let store: PicturePreviewStore
    private let facts: PictureFactStore
    private let mailbox: PictureMailbox
    private let mirror: @Sendable ([LinkedReading], Set<String>) async -> Void
    private let pace: Pace
    private let work = PictureWorkQueue(atOnce: readAtOnce)

    private var place: PicturesPlace?
    private var folder = ""
    private var locations = SourceLocations()
    private var sources: [String: FileSource] = [:]
    private(set) var states: [String: PictureState] = [:]
    private(set) var documents: [String: LinkedDocument] = [:]
    /// Of which place `documents` says it. None while a file is changing.
    private var lookedFor: [String: FileSource] = [:]
    private var modified: [String: Date] = [:]
    /// Where the photos are that were found, by ID.
    private(set) var originals: [String: URL] = [:]
    private var memory = FileMemory(nil)
    /// Why nobody can say what a linked text or file holds that is there (`PictureProblem.isUnverified`).
    private var unreadable: [String: String] = [:]
    /// What could not be read, by the stamp it had: it is not read again before it changes or the user retries.
    private var failed: [String: (stamp: String, problem: PictureProblem)] = [:]
    private var isAway: Set<String> = []
    /// What was said of files that have moved.
    private var followed: Set<String> = []
    /// When a missing one may be looked for under another name again, by its key, path and stamp.
    private var renames: [String: (until: Date, wait: TimeInterval)] = [:]

    private var queued: [String: FileSource.Found] = [:]
    private var reading: [String: String] = [:]
    private var worker: Task<Void, Never>?
    private var progress = PictureProgress(done: 0, total: 0)

    private var watch: (folders: Set<String>, task: Task<Void, Never>)?
    private var hearsAll = true
    private var poll: Task<Void, Never>?
    private var lookAgain: Task<Void, Never>?
    private var isLookDue = false
    private var turn = OneByOne(), mirroring = OneByOne()
    private var mirrored: Set<String>?

    private var changes: Set<String> = [], linkedChanges: Set<String> = []
    private var isEditing = false, isClosed = false, wasAsked = false
    /// How many files were read for a photo, and how many of them needed a preview; for tests.
    private(set) var reads = 0
    /// Whether it looks for files again now and then; for tests.
    var polls: Bool { poll.map { !$0.isCancelled } ?? false }

    init(store: PicturePreviewStore, facts: PictureFactStore, mailbox: PictureMailbox, pace: Pace = Pace(), mirror: @escaping @Sendable ([LinkedReading], Set<String>) async -> Void) {
        (self.store, self.facts, self.mailbox, self.pace, self.mirror) = (store, facts, mailbox, pace, mirror)
    }

    deinit { watch?.task.cancel() }

    /// The linked texts and parameter files as they are known now. From here on every change of them is told, also one that `open` finds: whoever asked may have drawn a
    /// text that was not looked for yet.
    func linked() -> [String: LinkedDocument] {
        wasAsked = true
        return documents
    }
    /// Looks at them now, if the book has any. Afterwards `linked` has each as it is, but for those returned. One that is not there, or not allowed here, is known to be away: the book has its own copy of it.
    func readLinked() async -> [UnreadLinked] {
        guard sources.values.contains(where: { $0.kind != .photo }) else { return [] }
        let known = await look(tell: true)
        return sources.values.filter { $0.kind != .photo && !known.contains($0) }.map { UnreadLinked(name: $0.name, problem: unreadable[$0.key]) }.sorted { $0.name < $1.name }
    }
    /// Those of these, by key with their path, that were looked for at just that place and cannot be read. What a sync has just brought is looked for within a moment, which is waited
    /// for; one that was not looked for by then is not among them.
    func unreadable(_ linked: [String: String], within limit: Duration = .seconds(1)) async -> Set<String> {
        let end = ContinuousClock.now + limit
        // A book of the newest format does not say where: that is what this Mac knows, or nothing.
        func place(_ key: String) -> String? { lookedFor[key].map { $0.written ?? $0.path } }
        while linked.contains(where: { place($0.key) != $0.value }), !isClosed, .now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
        return Set(linked.filter { key, path in place(key) == path && documents[key].map { $0.state != .available } ?? false }.keys)
    }
    func report(_ id: String) -> PictureReport? {
        states[id].map { state in
            var report = PictureReport(state)
            report.modified = modified[id]
            return report
        }
    }

    func reports(_ ids: [String]) -> [String: PictureReport] {
        var result: [String: PictureReport] = [:]
        result.reserveCapacity(ids.count)
        for id in ids {
            if let state = states[id] {
                var report = PictureReport(state)
                report.modified = modified[id]
                result[id] = report
            }
        }
        return result
    }

    /// The photos that are there, each with the digest of what is in its file. One that has changed since it was read is left out, until it has been read again.
    func digests() async -> [String: PicturesForSync.File] {
        let (originals, memory) = (originals, memory)
        return await offMain {
            var found: [String: PicturesForSync.File] = [:]
            for (id, file) in originals {
                guard let known = memory[id], known.path == file.path, FileStamp(file)?.text == known.stamp else { continue }
                found[id] = .init(digest: known.digest, url: file)
            }
            return found
        }
    }

    // MARK: The book

    /// The files of the book and where it is, on opening and whenever they may be others. Returns when each was looked for; what has to be read comes in the background.
    func open(_ all: [FileSource], at place: PicturesPlace) async {
        guard !isClosed else { return }
        if place.state != self.place?.state { memory = FileMemory(place.state) }
        (self.place, folder, locations) = (place, place.folder.realPath?.path ?? place.folder.path, place.locations)
        // A text or a parameter file in the folder is the session's.
        sources = Dictionary(uniqueKeysWithValues: all.filter { $0.kind == .photo || $0.isLinked }.map { ($0.key, $0) })
        let photos = Set(sources.values.filter { $0.kind == .photo }.map(\.id))
        states = states.filter { photos.contains($0.key) }
        modified = modified.filter { photos.contains($0.key) }
        originals = originals.filter { photos.contains($0.key) }
        documents = documents.filter { sources[$0.key] != nil }
        lookedFor = lookedFor.filter { sources[$0.key] == $0.value }
        failed = failed.filter { sources[$0.key] != nil }
        unreadable = unreadable.filter { sources[$0.key] != nil }
        queued = queued.filter { sources[$0.key] != nil }
        isAway = isAway.filter { sources[$0] != nil }
        memory.keep(photos, linked: Set(sources.values.filter { $0.kind != .photo }.map(\.key)))
        // Watched before it is looked at: a change in between is heard.
        await turn.add { await self.follow() }.value
        await look(tell: false)
        startPolling()
    }

    /// Tries again what could not be read.
    func retry() async {
        failed = [:]
        await look(tell: true)
    }
    func setEditing(_ editing: Bool) {
        isEditing = editing
        tellChanges()
    }
    /// Returns when all that was read is stored and with the book.
    func flush() async {
        memory.save()
        await mirroring.ended()
    }
    func close() async {
        isClosed = true
        watch?.task.cancel()
        watch = nil
        let running = [worker, poll, lookAgain].compactMap { $0 }
        for task in running { task.cancel() }
        for task in running { await task.value }
        // Also a look that `open` or `retry` asked for: what it has found may still go to the mirror, which `flush` waits for.
        await turn.ended()
        await flush()
    }

    // MARK: Following the files

    private func follow() async {
        let places = sources.values.compactMap { $0.isLinked ? locations.allowed($0.key, at: $0.written)?.place : nil }
        let own = sources.values.contains { !$0.isLinked } ? [folder + "/" + FileSource.Kind.photo.folder] : []
        let (folders, areHeard) = await offMain {
            let folders = Set(places.map { (($0.resolve()?.url.path ?? $0.path) as NSString).deletingLastPathComponent }).union(own)
            return (folders, folders.allSatisfy(FolderChanges.tells))
        }
        guard !isClosed, folders != watch?.folders ?? [] else { return }
        hearsAll = areHeard
        watch?.task.cancel()
        watch = folders.isEmpty ? nil : (folders, Task { [weak self, changes = FolderChanges.stream(in: folders, latency: pace.quiet)] in
            for await _ in changes { await self?.heard() }
        })
    }
    private func startPolling() {
        // It may have been closed while it was opened.
        guard poll == nil, !sources.isEmpty, !isClosed else { return }
        poll = Task { [weak self, pace] in
            while !Task.isCancelled {
                try? await Task.sleep(for: pace.poll)
                guard !Task.isCancelled else { return }
                await self?.pollNow()
            }
        }
    }
    private func pollNow() async { if !hearsAll || !isAway.isEmpty { await look(tell: true) } }

    private func heard() {
        isLookDue = true
        guard lookAgain == nil, !isClosed else { return }
        lookAgain = Task {
            while self.takeDue() { await self.look(tell: true) }
        }
    }
    private func takeDue() -> Bool {
        defer { isLookDue = false }
        if !isLookDue || isClosed { lookAgain = nil; return false }
        return true
    }

    // MARK: Looking

    /// One look after the other: what a later one finds is newer.
    /// Returns the linked texts and files of which `documents` says now how they are.
    @discardableResult
    private func look(tell: Bool) async -> Set<FileSource> {
        await turn.add { await self.lookNow(tell: tell) }.value
    }

    private struct Seen: Sendable { let source: FileSource; let found: Result<FileSource.Found, PictureProblem>; let head: PictureFacts? }

    private func lookNow(tell: Bool) async -> Set<FileSource> {
        guard !isClosed, place != nil else { return [] }
        let (folder, locations, all) = (folder, locations, sources.values.sorted { $0.key < $1.key })
        let known = Set(all.filter { $0.kind == .photo && facts.fact($0.id) != nil }.map(\.id))
        let seen = await offMain { () -> [Seen]? in
            // A book that is being moved: the session says where it is, or that it is gone.
            guard FileManager.default.fileExists(atPath: folder) else { return nil }
            return all.map { source -> Seen in
                let found = source.find(in: folder, locations)
                guard source.kind == .photo, !known.contains(source.id), case .success(let file) = found else { return Seen(source: source, found: found, head: nil) }
                return Seen(source: source, found: found, head: PhotoFile.facts(of: file.file))
            }
        }
        guard let seen, !isClosed, self.folder == folder, self.locations == locations else { return [] }
        var texts: [Seen] = []
        for own in seen where sources[own.source.key] == own.source {
            if case .success = own.found { isAway.remove(own.source.key) } else { isAway.insert(own.source.key) }
            if own.source.kind == .photo { take(own, tell: tell) } else { texts.append(own) }
        }
        follow(moved: seen)
        let linked = await read(documents: texts, tell: tell)
        startWorker()
        tellChanges()
        return linked
    }

    private func take(_ own: Seen, tell: Bool) {
        let key = own.source.key, id = own.source.id, fact = facts.fact(id)
        originals[id] = try? own.found.get().file
        switch own.found {
        case .failure(let problem):
            queued[key] = nil
            set(id, .unavailable(problem, fact: fact), modified: nil, tell: tell)
        case .success(let found):
            let isStored = fact.map { store.path($0.digest) != nil } ?? false
            if isStored, let fact, fact.revisions == nil, let known = memory[id], known.path == found.file.path, known.stamp == found.stamp, known.digest == fact.digest {
                queued[key] = nil
                return set(id, .shown(.init(fact: fact, previous: fact, change: .none)), modified: found.modified, tell: tell)
            }
            if let failure = failed[key], failure.stamp == found.stamp {
                queued[key] = nil
                return set(id, .unavailable(failure.problem, fact: fact), modified: found.modified, tell: tell)
            }
            if reading[key] != found.stamp { queued[key] = found }
            // Until it is read, it is the picture that the book knows.
            if isStored, let fact { return set(id, .shown(.init(fact: fact, previous: fact, change: .none)), modified: found.modified, tell: tell) }
            // Its size lays it out meanwhile.
            let head = own.head.map { PictureFact(digest: String(repeating: "0", count: 64), facts: $0, revisions: nil, verified: "1970-01-01T00:00:00.000Z") }
            guard let laidOut = fact ?? head else {
                (queued[key], failed[key]) = (nil, (found.stamp, PhotoFile.unsupported))
                return set(id, .unavailable(PhotoFile.unsupported, fact: nil), modified: found.modified, tell: tell)
            }
            set(id, .pending(laidOut), modified: found.modified, tell: tell)
        }
    }

    private func set(_ id: String, _ state: PictureState, modified date: Date?, tell: Bool) {
        let before = report(id)
        (states[id], modified[id]) = (state, date)
        if tell, report(id) != before { changes.insert(id) }
    }
    private func tellChanges() {
        guard !isEditing, !isClosed else { return }
        if !changes.isEmpty { mailbox.put(.changed(PictureChanges(pictures: changes))); changes = [] }
        if !linkedChanges.isEmpty { mailbox.put(.linked(linkedChanges)); linkedChanges = [] }
    }

    // MARK: Reading photos

    private func startWorker() {
        guard worker == nil, !queued.isEmpty, !isClosed else { return }
        worker = Task(priority: .utility) {
            while let batch = self.nextBatch() {
                await forEachPicture(batch, atOnce: Self.readAtOnce) { source, found in await self.read(source, found) }
            }
        }
    }
    private func nextBatch() -> [(FileSource, FileSource.Found)]? {
        guard !isClosed, !queued.isEmpty else {
            worker = nil
            progress = PictureProgress(done: 0, total: 0)
            mailbox.put(.progress(nil), from: .files)
            memory.save()
            return nil
        }
        let batch = queued.compactMap { key, found in sources[key].map { ($0, found) } }.sorted { $0.0.key < $1.0.key }
        for (source, found) in batch { reading[source.key] = found.stamp }
        queued = [:]
        progress.total += batch.count
        mailbox.put(.progress(progress), from: .files)
        return batch
    }

    private func read(_ source: FileSource, _ found: FileSource.Found) async {
        let key = source.key, store = store, pace = pace, folder = folder, locations = locations
        reads += 1
        func find() async -> Result<FileSource.Found, PictureProblem> { await offMain(priority: .utility) { source.find(in: folder, locations) } }
        func read() async -> Result<PhotoFile.Contents, PictureProblem> {
            do { return .success(try await work.run(priority: 2) { try PhotoFile.read(found.file, into: store) }) } catch {
                return .failure(error as? PictureProblem ?? PictureProblem(state: .unreadable, text: "Original unavailable: " + error.localizedDescription))
            }
        }
        var result = await read()
        if (try? result.get().isWhole) != true, !Task.isCancelled {
            // It may be that its app still writes it.
            try? await Task.sleep(for: pace.half)
            if case .success(let now) = await find(), now.stamp == found.stamp, case .failure = result { result = await read() }
        }
        let now = await find()
        reading[key] = nil
        progress.done += 1
        guard !isClosed, sources[key] == source, self.folder == folder, self.locations == locations else {
            // The book was opened anew meanwhile, and that look left this one out as it was being read.
            if sources[key] != nil { heard() }
            return
        }
        mailbox.put(.progress(progress), from: .files)
        guard case .success(let same) = now, same.stamp == found.stamp else {
            // Another one by now.
            take(Seen(source: source, found: now, head: nil), tell: true)
            return tellChanges()
        }
        switch result {
        case .failure(let problem):
            failed[key] = (found.stamp, problem)
            set(source.id, .unavailable(problem, fact: facts.fact(source.id)), modified: found.modified, tell: true)
        case .success(let contents):
            failed[key] = nil
            let fact = record(contents, for: source.id)
            memory[source.id] = .init(path: found.file.path, stamp: found.stamp, digest: contents.digest)
            set(source.id, .shown(.init(fact: fact, previous: nil, change: .none)), modified: found.modified, tell: true)
        }
        tellChanges()
    }

    private func record(_ contents: PhotoFile.Contents, for id: String) -> PictureFact {
        let previous = facts.fact(id)
        var fact = PictureFact(digest: contents.digest, facts: contents.facts, revisions: nil, verified: PictureFact.now())
        if let previous, previous.digest == fact.digest {
            fact.unknown = previous.unknown
            var same = fact
            same.verified = previous.verified
            if same == previous { return previous }
        }
        facts.record(fact, for: id)
        return fact
    }

    // MARK: Linked texts and parameter files

    private func read(documents seen: [Seen], tell: Bool) async -> Set<FileSource> {
        var readings: [LinkedReading] = [], known: Set<FileSource> = []
        for own in seen {
            let key = own.source.key, before = documents[key]
            unreadable[key] = nil
            var next: LinkedDocument
            switch own.found {
            case .failure(let problem):
                next = LinkedDocument(problem: problem.text, state: .init(rawValue: problem.state.rawValue)!)
                if problem.isUnverified { unreadable[key] = problem.text.replacing("Original unavailable: ", with: "", maxReplacements: 1) }
                await follow(renamed: own.source, problem)
            case .success(let found):
                if before?.state == .available, before?.stamp == found.stamp, before?.file == found.file {
                    if sources[key] == own.source {
                        lookedFor[key] = own.source
                        known.insert(own.source)
                    }
                    continue
                }
                let contents: Data, stamp: String, created: Int64
                switch await self.contents(of: own.source, found) {
                case .changing:
                    // The next look finds it.
                    isAway.insert(key)
                    lookedFor[key] = nil
                    continue
                case .unreadable(let why):
                    isAway.insert(key)
                    guard sources[key] == own.source else { continue }
                    unreadable[key] = why
                    next = LinkedDocument(problem: "Original unavailable: " + why, state: .unreadable)
                    (documents[key], lookedFor[key]) = (next, own.source)
                    if tell || wasAsked, before != next { linkedChanges.insert(key) }
                    continue
                case .read(let all, let its, let date): (contents, stamp, created) = (all, its, date)
                }
                next = LinkedDocument(state: .available, contents: contents, digest: PictureHash.sha256(contents), file: found.file, stamp: stamp)
                memory[linked: key] = .init(path: found.file.path, stamp: stamp, created: created)
                if before?.digest != next.digest { readings.append(LinkedReading(key: key, path: found.file.path, contents: contents)) }
            }
            guard sources[key] == own.source else { continue }
            (documents[key], lookedFor[key]) = (next, own.source)
            if unreadable[key] == nil { known.insert(own.source) }
            if tell || wasAsked, before?.state != next.state || before?.digest != next.digest || before?.problem != next.problem { linkedChanges.insert(key) }
        }
        if !readings.isEmpty { memory.save() }
        let linked = Set(sources.values.filter { $0.kind != .photo }.map(\.key))
        guard !readings.isEmpty || linked != mirrored else { return known }
        mirrored = linked
        mirroring.add { [mirror] in await mirror(readings, linked) }
        return known
    }

    /// Says of the linked files whose bookmark is out of date where they are now, once for each place: they have another name or folder, or a program has put a new file in their place, which the
    /// bookmark would not follow.
    private func follow(moved seen: [Seen]) {
        let found = seen.compactMap { own -> FoundOriginal? in
            guard own.source.isLinked, case .success(let found) = own.found, found.access?.isStale == true, sources[own.source.key] == own.source,
                  followed.insert([own.source.key, found.file.path, found.stamp].joined(separator: "\n")).inserted else { return nil }
            return FoundOriginal(kind: own.source.kind, id: own.source.id, path: found.file.path, accept: locations.accept(own.source.key), from: own.source.path)
        }
        if !found.isEmpty { mailbox.put(.renamed(found)) }
    }
    /// Says where a file is now that has another name in its folder. The book says so when it is told. For one whose place has no bookmark.
    private func follow(renamed source: FileSource, _ problem: PictureProblem) async {
        // One that was never allowed at its path is not looked for anywhere.
        guard [.missing, .unapproved].contains(problem.state), locations.allowed(source.key, at: source.written) != nil, let known = memory[linked: source.key], known.path == source.path else { return }
        let looked = [source.key, source.path, known.stamp].joined(separator: "\n"), last = renames[looked]
        guard last.map({ $0.until <= Date() }) ?? true else { return }
        let wait = last.map { min($0.wait * 2, pace.renameLongest) } ?? pace.rename
        renames[looked] = (Date() + wait, wait)
        guard let path = await offMain({ source.renamed(known.stamp, created: known.created) }), sources[source.key] == source else { return }
        mailbox.put(.renamed([FoundOriginal(kind: source.kind, id: source.id, path: path, accept: locations.accept(source.key), from: source.path)]))
    }

    private enum Contents: Sendable { case read(Data, stamp: String, created: Int64), changing, unreadable(String) }
    private func contents(of source: FileSource, _ found: FileSource.Found) async -> Contents {
        let (folder, locations) = (folder, locations)
        return await offMain {
            var found = found, problem: String?
            for attempt in 0..<5 {
                if attempt > 0 { usleep(useconds_t(40_000 * attempt)) }
                let contents = Result { try Data(contentsOf: found.file) }
                guard case .success(let now) = source.find(in: folder, locations) else { return .changing }
                if now == found {
                    switch contents {
                    case .success(let contents): return .read(contents, stamp: now.stamp, created: now.created)
                    // Once more: its program may just be putting it there.
                    case .failure(let error): if problem != nil { return .unreadable(error.localizedDescription) } else { problem = error.localizedDescription }
                    }
                }
                found = now
            }
            return .changing
        }
    }
}

/// Which file each photo of a book was when it was last read on this Mac: `pictures.json` in the book's state folder. What it says is checked against the
/// facts of the book and the store, so one that is missing or wrong only costs that the files are read again.
struct FileMemory {
    struct Entry: Equatable { var path: String; var stamp: String; var digest: String }
    static let name = "pictures.json"
    private let file: URL?
    private var entries: [String: Entry]
    /// Of the linked texts and parameter files, by key: where each was when it was read, its stamp, and when it was created, or 0.
    struct Linked: Equatable { var path: String; var stamp: String; var created: Int64 }
    private var linked: [String: Linked]
    private var isChanged = false

    init(_ folder: URL?) {
        file = folder?.appendingPathComponent(Self.name)
        let json = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? PictureJSON(parsing: $0) }
        entries = json?["version"]?.integer == 1 ? (json?["photos"]?.object ?? [:]).compactMapValues { entry in
            guard let path = entry["path"]?.string, let stamp = entry["stamp"]?.string, let digest = entry["digest"]?.string else { return nil }
            return Entry(path: path, stamp: stamp, digest: digest)
        } : [:]
        linked = json?["version"]?.integer == 1 ? (json?["linked"]?.object ?? [:]).compactMapValues { entry in
            guard let path = entry["path"]?.string, let stamp = entry["stamp"]?.string else { return nil }
            return Linked(path: path, stamp: stamp, created: entry["created"]?.string.flatMap { Int64($0) } ?? 0)
        } : [:]
    }
    subscript(linked key: String) -> Linked? {
        get { linked[key] }
        set { if linked[key] != newValue { (linked[key], isChanged) = (newValue, true) } }
    }
    subscript(id: String) -> Entry? {
        get { entries[id] }
        set { if entries[id] != newValue { (entries[id], isChanged) = (newValue, true) } }
    }
    mutating func keep(_ ids: Set<String>, linked keys: Set<String>) {
        let left = entries.filter { ids.contains($0.key) }, others = linked.filter { keys.contains($0.key) }
        if left.count != entries.count || others.count != linked.count { (entries, linked, isChanged) = (left, others, true) }
    }
    mutating func save() {
        guard isChanged, let file else { return }
        isChanged = false
        let photos = entries.mapValues { PictureJSON.object(["path": .string($0.path), "stamp": .string($0.stamp), "digest": .string($0.digest)]) }
        var all: [String: PictureJSON] = ["version": .number(1), "photos": .object(photos)]
        if !linked.isEmpty { all["linked"] = .object(linked.mapValues { .object(["path": .string($0.path), "stamp": .string($0.stamp), "created": .string(String($0.created))]) }) }
        try? PictureJSON.object(all).data().write(to: file, options: .atomic)
    }
}
