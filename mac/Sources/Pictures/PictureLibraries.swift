import Foundation
import ImageFlowConcurrency
import Synchronization

/// The libraries whose pictures are no files, one set for all books of the app: Apple Photos, the connection to Lightroom Classic, and the store of
/// previews. This is the module's front: `open` gives each open book its own pictures.
public final class PictureLibraries: Sendable {
    public struct Options: Sendable {
        /// The app's data folder (`~/Library/Application Support/ImageFlow`): the Electron app and the plugin find the previews and the bridge file there.
        public var userData: URL
        /// For what is being fetched; emptied by whoever made it.
        public var staging: URL
        /// This app's version, which the plugin may show.
        public var version: String
        /// Whether the time zone of a place may be asked of Apple (`PlaceZones`), which needs the network.
        public var looksUpPlaces: Bool
        /// Where what can be made again is kept (`~/Library/Caches/<bundle id>/pictures`): the renditions and the originals for print. nil keeps them in
        /// `userData`, as an app with a folder of its own and the tests have them. The previews are never here: one of a picture that is away cannot be made again.
        public var caches: URL?
        public init(userData: URL, staging: URL, version: String, looksUpPlaces: Bool, caches: URL? = nil) {
            (self.userData, self.staging, self.version, self.looksUpPlaces, self.caches) = (userData, staging, version, looksUpPlaces, caches)
        }
    }

    let store: PicturePreviewStore
    let renditions: PictureRenditions
    let originals: PictureOriginalStore
    let providers: [any PictureProvider]
    private let photos: PhotosProvider
    private let photosSource: PhotosSource
    private let lightroom: LightroomProvider
    private let staging: URL
    /// Tests do not wait as long.
    var filePace: BookFileSources.Pace {
        get { pace.withLock { $0 } }
        set { pace.withLock { $0 = newValue } }
    }
    private let pace = Mutex(BookFileSources.Pace())
    private let books = Mutex<[ObjectIdentifier: WeakBook]>([:])
    private struct WeakBook { weak var book: OpenBookPictures? }

    /// Fails only where the folder of the previews cannot be made.
    public convenience init(_ options: Options, photos: PhotosSource) throws {
        #if os(macOS)
        try self.init(options, photos: photos, listener: .init(file: Self.bridgeFile(in: options.userData), version: options.version))
        #else
        try self.init(options, photos: photos, lightroom: LightroomProvider())
        #endif
    }
    #if os(macOS)
    convenience init(_ options: Options, photos: PhotosSource, listener: LightroomListener.Options) throws {
        try self.init(options, photos: photos, lightroom: LightroomProvider(listener: LightroomListener(listener), places: options.looksUpPlaces ? PlaceZones(lookup: PlaceZones.geocoder) : nil))
    }
    private var listener: LightroomListener { lightroom.listener }
    #endif
    private init(_ options: Options, photos source: PhotosSource, lightroom: LightroomProvider) throws {
        store = try PicturePreviewStore(folder: PicturePreviewStore.folder(userData: options.userData))
        renditions = try PictureRenditions(folder: options.caches?.appendingPathComponent("renditions", isDirectory: true) ?? PictureRenditions.folder(userData: options.userData))
        originals = try PictureOriginalStore(folder: options.caches?.appendingPathComponent("originals", isDirectory: true) ?? PictureOriginalStore.folder(userData: options.userData))
        photosSource = source
        photos = PhotosProvider(library: source)
        self.lightroom = lightroom
        providers = [photos, lightroom]
        staging = options.staging
    }

    #if os(macOS)
    /// Where the plugin looks for the running app (resources/ImageFlow.lrplugin/Bridge.lua).
    static func bridgeFile(in userData: URL) -> URL { userData.appendingPathComponent("lightroom-bridge.json") }

    /// From now on the plugin finds this app. It is with the app that wrote the bridge file last, and stays there until that one ends.
    public func start() async throws { try await listener.start() }
    /// For an app that is ending: the bridge file is gone when this returns, unless another run has written its own.
    public func stop() { listener.stopNow() }
    #endif

    /// The app is in front again: PhotoKit does not tell of access given or taken in System Settings.
    public func checkAccess() { photos.checkStatus() }

    #if os(macOS)
    // MARK: Lightroom

    /// The connected plugin with its catalog, or nil.
    public var plugin: LightroomPlugin? { listener.plugin }
    /// `report` is called on any thread whenever `plugin` is another one.
    public func watchPlugin(_ report: @escaping @Sendable () -> Void) -> PictureWatch {
        listener.subscribe { event in if case .connection = event { report() } }
    }
    /// `take` is called on any thread with the photos that the user sends from Lightroom: File › Plug-in Extras › Send to ImageFlow.
    public func watchSent(_ take: @escaping @Sendable (LightroomSent) -> Void) -> PictureWatch {
        listener.subscribe { event in if case .sent(let sent) = event { take(sent) } }
    }
    /// Has the plugin do a job, for a part of the app that has no Swift of its own yet. `payload` and the answer are JSON objects. Fails with `LightroomError`.
    public func askPlugin(_ job: String, _ payload: Data, timeout: TimeInterval) async throws -> Data {
        guard let fields = (try? PictureJSON(parsing: payload))?.object else { throw LightroomError.failed("The job for Lightroom Classic is no JSON object.") }
        return try await listener.request(job, fields, timeout: timeout).data()
    }

    /// The photos selected in Lightroom now. Fails with `LightroomError`.
    public func selectedInLightroom() async throws -> LightroomSent { try await lightroom.selection() }
    /// Selects photos in Lightroom, which name their catalog. Says how many are shown, what to tell the user when that is not all, and throws why none is.
    public func showInLightroom(_ photos: [(catalog: String, uuid: String)]) async throws -> String? {
        guard !photos.isEmpty else { throw LightroomError.failed("Choose photos from Lightroom Classic.") }
        guard let plugin else { throw LightroomError.notConnected }
        let uuids = photos.filter { $0.catalog == plugin.catalog }.map(\.uuid)
        guard !uuids.isEmpty else { throw LightroomError.failed("Another Lightroom catalog is open" + (plugin.catalogName.map { " (\($0))" } ?? "") + ".") }
        let (shown, missing) = try await lightroom.show(uuids)
        if missing.count >= uuids.count { throw LightroomError.failed(uuids.count == 1 ? "The photo is no longer in the Lightroom catalog." : "The photos are no longer in the Lightroom catalog.") }
        if shown == 0 { throw LightroomError.failed("Lightroom Classic could not select the photos. A filter or a collapsed stack in Lightroom may hide them.") }
        return shown == photos.count ? nil : "Showing \(shown) of \(photos.count) photos in Lightroom Classic. The others are hidden by a filter or a stack, no longer in the catalog, or in another one."
    }
    #endif

    // MARK: Apple Photos

    /// The photos picked, by their identifiers on this Mac, as a book names them. Those that the library cannot name are left out.
    public func named(picked locals: [String]) async throws -> [PickedPhoto] {
        let clouds = try await photosSource.cloudIdentifiers(locals)
        // The name is only shown until the library has been read: without it a photo is as good.
        let rows = (try? await photosSource.rows(locals)) ?? []
        return zip(locals, clouds).enumerated().compactMap { at, photo in
            guard let cloud = photo.1, !cloud.isEmpty else { return nil }
            return PickedPhoto(cloud: cloud, local: photo.0, name: rows.indices.contains(at) ? rows[at]?.filename : nil)
        }
    }

    /// The address at which Photos shows the first of these photos (desktop/photos-show.ts); it shows one at a time, which the words say. Throws why it cannot be shown. The identifier on this Mac is looked up
    /// where the book has none, or one from before.
    public func showInPhotos(_ photos: [(cloud: String, local: String?)]) async throws -> (url: URL, words: String?) {
        func failure(_ text: String) -> SourceProblem { SourceProblem(text) }
        guard let first = photos.first else { throw failure("Choose photos from Photos.") }
        guard photosSource.status == "authorized" || photosSource.status == "limited" else { throw failure("ImageFlow may not read the Photos library. Allow it in Settings › Sources.") }
        var local = first.local
        if let known = local, try await photosSource.rows([known]).first.flatMap({ $0 }) == nil { local = nil }
        if local == nil { local = try await photosSource.localIdentifiers([first.cloud]).first.flatMap { $0 } }
        guard let id = local?.split(separator: "/").first, let escaped = String(id).addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_.!~*'()"))),
              let url = URL(string: "photos://asset?identifier=" + escaped) else { throw failure("The photo is not in the Photos library on this Mac.") }
        return (url, photos.count > 1 ? "Photos shows one photo at a time: showing the first of \(photos.count)." : nil)
    }

    // MARK: Books

    /// The pictures of a book that is being opened. `facts` is its `assets-meta.json`; what is learned goes to `record`, some at a time, by picture, each as
    /// its entry in that file, and nil for one that has left the book. `mirror` hears what was read of the linked texts and parameter files, and which there are, by key.
    public func open(facts: Data?, mirror: @escaping @Sendable ([LinkedReading], Set<String>) async -> Void = { _, _ in }, record: @escaping @Sendable ([String: Data?]) async -> Void) -> OpenBookPictures {
        let own = PictureFactJournal(PictureFactJournal.read(facts), record: record)
        let pictures = BookPictures(providers: providers, store: store, facts: own, staging: staging)
        let book = OpenBookPictures(pictures, BookFileSources(store: store, facts: own, mailbox: pictures.mailbox, pace: filePace, mirror: mirror), own, store, renditions, originals)
        books.withLock { books in
            books = books.filter { $0.value.book != nil }
            books[ObjectIdentifier(book)] = WeakBook(book: book)
        }
        return book
    }

    /// Evicts the previews used longest ago, down to the store's limit. Those of the open books stay, and do not count. The thumbnails, which are made
    /// again in a moment, go by their last use alone.
    public func prune(maximumBytes: Int? = nil) {
        store.prune(maximumBytes: maximumBytes ?? PicturePreviewStore.maximumStoreBytes) { digest in
            let open: [OpenBookPictures] = books.withLock { $0.values.compactMap(\.book) }
            return open.contains { $0.shows(digest) }
        }
        renditions.prune()
        originals.prune()
    }
}

/// The facts of an open book: read at its opening, and handed on as they come.
final class PictureFactJournal: PictureFactStore {
    private struct State {
        var facts: [String: PictureFact]
        var digests: [String: Int] = [:]
        var due: [String: PictureFact?] = [:]
        /// Those of pictures that have left the book, as Undo may bring them back.
        var gone: [String: PictureFact] = [:]
        var writing: Task<Void, Never>?
        /// One batch after the other: of two facts about a picture the later one counts.
        var handing = OneByOne()

        mutating func keep(_ fact: PictureFact?, _ id: String) {
            if let old = facts[id]?.digest { digests[old] = digests[old].flatMap { $0 > 1 ? $0 - 1 : nil } }
            if let new = fact?.digest { digests[new, default: 0] += 1 }
            facts[id] = fact
        }
    }
    private let state: Mutex<State>
    private let hand: @Sendable ([String: Data?]) async -> Void
    private let pause: Duration

    /// `pause`: many come one after the other, and each time a whole file is written.
    init(_ facts: [String: PictureFact], pause: Duration = .milliseconds(500), record: @escaping @Sendable ([String: Data?]) async -> Void) {
        (self.pause, hand) = (pause, record)
        var digests: [String: Int] = [:]
        for fact in facts.values { digests[fact.digest, default: 0] += 1 }
        state = Mutex(State(facts: facts, digests: digests))
    }

    /// The entries of an `assets-meta.json`; none of a file that is damaged or a newer version's.
    static func read(_ file: Data?) -> [String: PictureFact] {
        guard let json = file.flatMap({ try? PictureJSON(parsing: $0) }), json["version"]?.integer == 1 else { return [:] }
        return (json["assets"]?.object ?? [:]).compactMapValues(PictureFact.init(json:))
    }

    func fact(_ id: String) -> PictureFact? { state.withLock { $0.facts[id] } }
    func has(_ digest: String) -> Bool { state.withLock { $0.digests[digest] != nil } }

    func record(_ fact: PictureFact, for id: String) {
        state.withLock { state in
            state.keep(fact, id)
            note(fact, id, in: &state)
        }
    }
    /// The book has these pictures now. What was known of the others leaves its file (`prune` in desktop/asset-facts.ts), and is back there with the picture.
    func keep(only ids: Set<String>) {
        state.withLock { state in
            for (id, fact) in state.facts where !ids.contains(id) {
                state.gone[id] = fact
                state.keep(nil, id)
                note(nil, id, in: &state)
            }
            for (id, fact) in state.gone where ids.contains(id) {
                state.gone[id] = nil
                state.keep(fact, id)
                note(fact, id, in: &state)
            }
        }
    }
    /// The book's file has these now, which came from elsewhere, and they count from here on. What was learned here and is not in the file yet stays. Says which are others.
    func take(_ recorded: [String: PictureFact]) -> Set<String> {
        state.withLock { state in
            let others = recorded.filter { state.due[$0.key] == nil && state.facts[$0.key] != $0.value }
            for (id, fact) in others {
                state.gone[id] = nil
                state.keep(fact, id)
            }
            return Set(others.keys)
        }
    }
    private func note(_ fact: PictureFact?, _ id: String, in state: inout State) {
        state.due[id] = .some(fact)
        guard state.writing == nil else { return }
        state.writing = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            await self?.handOver()
        }
    }
    /// Its picture is another one now.
    func forget(_ id: String) { state.withLock { $0.keep(nil, id); $0.due[id] = nil; $0.gone[id] = nil } }

    private func handOver() async {
        await state.withLock { [hand] state in
            var batch: [String: Data?] = [:]
            for (id, fact) in state.due { if let fact { if let json = try? fact.json.data() { batch[id] = .some(json) } } else { batch[id] = .some(nil) } }
            (state.due, state.writing) = ([:], nil)
            return state.handing.add(isolation: nil) { [batch] in if !batch.isEmpty { await hand(batch) } }
        }.value
    }
    /// Returns when everything recorded so far has been handed on.
    func flush() async { await handOver() }
}
