import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowAppSupport
import ImageFlowConcurrency
import ImageFlowOpenBook
import ImageFlowPictures
import ImageFlowSync
import ImageFlowSyncCloudKit
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import ImageFlowTemplateCompiler
import ImageFlowUI
import Network
import Observation

/// The sync of the app: one scheduler for all books, which storage it has, and what it hears of the Mac (docs/development/native/sync.md, "What the app wires"). What syncs a book, and when, is the
/// scheduler's; how it looks in a window is `BookSyncModel`'s.
@MainActor @Observable
final class AppSync {
    let settings: NativeSettings, scheduler: SyncScheduler
    /// The template library syncs through the same storage, also without an open book.
    let templates: TemplateSync
    private let locations: @Sendable (URL) -> BookLocations
    private let signals: Signals
    /// What the user chose, and what came of it; nil while the storage is being asked.
    private(set) var setting: SyncSetting?
    private(set) var connection: SyncConnection?
    private(set) var overview = SyncOverview()
    let logger = SyncLogger()
    /// The setting, its storage or the state of any book is another one.
    private var listeners: [() -> Void] = []
    func onChange(_ body: @escaping () -> Void) { listeners.append(body) }
    private func changed() { for body in listeners { body() } }
    private let userData: URL, pictures: PictureLibraries?

    private var attempts = ConnectionAttempts()
    private var connecting = OneByOne()
    private var listening: [Task<Void, Never>] = []
    private var account: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let network = NWPathMonitor()
    private var isOnline = true
    /// Keeps the system from slowing the app down while something is sent or fetched.
    private var activity: NSObjectProtocol?
    private var front: OpenBookID?

    private final class Signals: SyncSignals {
        private let (stream, sender) = AsyncStream<SyncSignal>.makeStream()
        func signals() -> AsyncStream<SyncSignal> { stream }
        func send(_ signal: SyncSignal) { sender.yield(signal) }
    }

    /// Checks need not wait a minute each time.
    nonisolated static var usualTiming: SyncTiming {
        var timing = SyncTiming()
        if CheckMode.isOn, let poll = CheckMode.environment["IMAGEFLOW_SYNC_POLL"].flatMap(TimeInterval.init) { (timing.activePoll, timing.poll) = (poll, poll) }
        return timing
    }

    init(_ userData: URL, engine: any HiddenPageProviding, locations: @escaping @Sendable (URL) -> BookLocations, pictures: PictureLibraries?, timing: SyncTiming = usualTiming, templates library: @escaping () -> AppTemplates) {
        (settings, self.locations, signals) = (NativeSettings.ofApp(userData), locations, Signals())
        (self.userData, self.pictures) = (userData, pictures)
        setting = settings.sync
        templates = TemplateSync(userData, timing, library: { library().library }, templates: { library().templates })
        templates.onNote = { Logs.sync("templates", $0) }
        // Told of the storage by `connect`.
        scheduler = SyncScheduler(.none(reason: SyncConnection.notSetUp), locations: locations(userData), mac: Host.current().localizedName, signals: signals, timing: timing) { folder in
            try await ClosedBook.open(folder, engine, locations, pictures)
        }
        templates.onChange = { [weak self] in
            self?.keepAwake()
            self?.changed()
        }
    }

    /// Before the first book is opened.
    func start() {
        listening = [Task { [weak self, scheduler] in
            for await overview in await scheduler.overviews() { self?.show(overview) }
        }]
        func observe(_ center: NotificationCenter, _ names: [Notification.Name], _ heard: @escaping @MainActor (AppSync) -> Void) {
            for name in names {
                observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { heard(self) } }
                }))
            }
        }
        observe(.default, [NSApplication.didBecomeActiveNotification]) {
            $0.templates.focused()
            // iCloud may have refused for a while on a Mac that was awake and online throughout.
            $0.connectAgain()
        }
        observe(.default, [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification]) { $0.lookAtFront() }
        observe(NSWorkspace.shared.notificationCenter, [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification]) { $0.woke() }
        observe(DistributedNotificationCenter.default(), [Notification.Name("com.apple.screenIsUnlocked")]) { $0.woke() }
        network.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status == .satisfied
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.networkIs(isOnline) } }
        }
        network.start(queue: DispatchQueue(label: "ImageFlow network"))
        connect()
        // What was saved and not sent when the app last ran. Books that are launched with are open by their turn, or are taken from it.
        Task { [scheduler, here = locations(userData)] in
            await scheduler.syncClosed(await BookSession.syncing(locations: here).filter(\.isFound).prefix(Self.mostClosedBooks).map(\.folder))
        }
    }

    /// After the windows have closed, before the app ends.
    func stop() async {
        connecting.cancelNewest()
        async let library: Void = templates.shutDown()
        await scheduler.shutDown()
        await library
        network.cancel()
        account?.cancel()
        for task in listening { task.cancel() }
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        end(activity)
    }

    // MARK: The storage

    /// What the user calls the storage; nil while there is none.
    var place: String? { connection == nil ? nil : setting?.name }
    /// The storage there is, for a question about it and for what is then done: taken once, before the user is asked. Throws why there is none.
    func asked() throws -> (place: String, storage: SyncStorageID) {
        guard let place, let storage = connection?.storage.id else { throw SyncScheduleError.unavailable(reason: problem ?? SyncConnection.notSetUp) }
        return (place, storage)
    }
    /// Why nothing syncs though the user chose a storage.
    var problem: String? {
        guard setting != nil, case .none(let reason)? = connection?.storage else { return nil }
        return reason
    }

    /// Throws when the choice cannot be kept: then all stays as it was.
    func choose(_ next: SyncSetting?) throws {
        guard next != setting else { return }
        try settings.set(sync: next)
        (setting, connection) = (next, nil)
        templates.chosen()
        connect()
        changed()
    }

    /// One after the other. The books go on with what there is by then.
    private func connect() {
        let setting = setting
        attempts.began()
        connecting.add { [weak self] in
            defer { if self?.attempts.ended() == true, !Task.isCancelled { self?.connectAgain() } }
            guard let self, self.setting == setting, !Task.isCancelled else { return }
            let next = await SyncConnection.to(setting, before: connection, keeping: userData.appendingPathComponent("sync-index", isDirectory: true))
            guard self.setting == setting, !Task.isCancelled else { return }
            let isNew = next.cloud != nil && next.cloud !== connection?.cloud
            connection = next
            Logs.sync("storage", (setting == nil ? "off" : setting == .iCloud ? SyncConnection.iCloudName : "folder") + (problem.map { " (" + $0 + ")" } ?? ""))
            if isNew, let cloud = next.cloud { listen(to: cloud) } else if next.cloud == nil { account?.cancel() }
            tellNetwork()
            await tellOptions()
            await scheduler.use(next.storage)
            await templates.use(next.storage)
            if case .ready = next.storage, let cloud = next.cloud { await subscribe(cloud) }
            changed()
        }
    }
    /// Sync automatically, and Keep originals on this Mac.
    func set(automatically: Bool? = nil, originals: Bool? = nil) throws {
        if let automatically { try settings.set(syncAutomatically: automatically) }
        if let originals { try settings.set(keepOriginals: originals) }
        Task { await tellOptions() }
    }
    private func tellOptions() async {
        await scheduler.syncsAutomatically(settings.syncAutomatically)
        await scheduler.keepsOriginals(settings.keepOriginals)
        await templates.set(automatic: settings.syncAutomatically)
    }
    private func listen(to cloud: CloudKitSyncStore) {
        account?.cancel()
        account = Task { [weak self] in for await _ in cloud.accountChanges() { self?.connect() } }
    }
    private func subscribe(_ cloud: CloudKitSyncStore) async {
        // Without it the books are looked at now and then all the same.
        do {
            try await cloud.subscribe()
            Logs.sync("push-subscribe", "ok")
            // macOS answers later: `registeredForPush`.
            NSApp.registerForRemoteNotifications()
        } catch {
            Logs.sync("push-subscribe", LogFile.words(of: error))
            fputs("ImageFlow does not hear of changes in iCloud: \(error.localizedDescription)\n", stderr)
        }
    }
    /// What macOS said of the registration: without it iCloud tells this Mac nothing. nil: it is registered.
    func registeredForPush(_ problem: (any Error)?) { Logs.sync("push-register", problem.map(LogFile.words(of:)) ?? "ok") }
    private func connectAgain() { if attempts.mayBegin(), connection?.isToRetry == true { connect() } }

    // MARK: Signals

    func remoteNotification(_ userInfo: [AnyHashable: Any]) { 
        guard CloudKitSyncStore.isNotification(userInfo) else { return }
        Logs.sync("push-received", "\(overview.open.count) open book(s)")
        signals.send(.remoteChanged)
        templates.remoteChanged()
    }
    func agentFinished(_ id: OpenBookID) { signals.send(.agentFinished(id)) }
    func userFinished(_ id: OpenBookID) { signals.send(.userFinished(id)) }
    private func woke() {
        signals.send(.woke)
        templates.woke()
        connectAgain()
    }
    private func networkIs(_ online: Bool) {
        guard online != isOnline else { return }
        isOnline = online
        tellNetwork()
        if online { connectAgain() }
    }
    /// A folder needs no network.
    private func tellNetwork() {
        let isOnline = setting == .iCloud ? isOnline : true
        signals.send(.networkChanged(isOnline: isOnline))
        templates.networkIs(isOnline)
    }
    private func lookAtFront() {
        let id = NSApp.isActive ? (NSApp.mainWindow?.windowController?.document as? BookDocument)?.sync?.id : nil
        guard id != front else { return }
        front = id
        signals.send(id.map(SyncSignal.becameActive) ?? .resignedActive)
    }

    private func show(_ next: SyncOverview) {
        overview = next
        logger.note(next)
        keepAwake()
        changed()
    }
    /// A book or the library is being synced.
    var isWorking: Bool { overview.isWorking || templates.status.isSyncing }
    private func keepAwake() {
        if isWorking, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Syncing")
        } else if !isWorking { end(activity) }
    }
    private func end(_ old: NSObjectProtocol?) {
        if let old { ProcessInfo.processInfo.endActivity(old) }
        activity = nil
    }
    var keepsAwake: Bool { activity != nil }

    // MARK: Compiled templates

    /// The compiled templates of this Mac, for syncing a book: it sends what it has compiled, so that a device without a compiler can show the book. What another Mac has
    /// compiled goes into the cache of `BookTemplate`, which takes it where the compiler is the same.
    static func compiledTemplates() -> PrecompiledTemplateBundles {
        PrecompiledTemplateBundles(cache: TemplateBundleCache(folder: PreviewCache.folder("templates", ofTests: "templates")),
                                   compiler: EsbuildTemplateCompiler.inApp().fingerprint)
    }

    // MARK: Books that are not open

    /// The most that are looked at after a launch.
    private static let mostClosedBooks = 100
    /// The books that sync on this Mac, wherever they are now.
    func syncing() async -> [BookSession.Syncing] { await BookSession.syncing(locations: locations(userData)) }
    func unlist(_ bookID: String) async throws { try await BookSession.unlist(bookID, locations: locations(userData)) }
    /// Where this Mac has a book, and how it syncs here.
    func known(_ bookID: String) async -> (folder: URL, record: SyncRecord)? { try? await BookSession.known(bookID, locations: locations(userData)) }
    /// Makes a book of one that only the storage has, which syncs from then on. What a download has brought that was cut off, the next one uses.
    func download(_ bookID: String, to folder: URL, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws {
        try await scheduler.download(bookID, to: folder, staging: userData.appendingPathComponent("sync-downloads", isDirectory: true),
                                     previews: pictures.map { AppPreviews($0.previews) }, templates: Self.compiledTemplates(), progress: progress)
    }

    // MARK: Opening

    /// Opens a book for its window, with `open`: nothing here has it open meanwhile. A pull that was cut off and lost its files gets them again first.
    func opening<Opened>(_ folder: URL, _ open: () async throws -> Opened) async throws -> (Opened, SyncScheduler.Opening) {
        let opening = await scheduler.willOpen(folder)
        do { return (try await open(), opening) } catch {
            if SyncRepair.after(error).contains(.fetchLostFiles), (try? await scheduler.fetchLostFiles(of: folder, locations: locations(folder))) == true, let opened = try? await open() {
                return (opened, opening)
            }
            await scheduler.failedToOpen(opening, error)
            throw error
        }
    }
}

/// A book that syncs without a window, as `BookDocumentController` opens one with it: the same rules and pictures, and nothing that shows it. All of it ends with the session.
@MainActor
private enum ClosedBook {
    static func open(_ folder: URL, _ engine: any HiddenPageProviding, _ locations: (URL) -> BookLocations, _ libraries: PictureLibraries?) async throws -> SyncableBook {
        // What the template declares is only asked for by edits, of which there are none here.
        let parts = BookParts(engine), place = BookPlace.canonical(folder)
        let session = try await BookSession.open(place, locations: locations(place), rules: parts.rules, outsideChanges: .watched)
        // The template's pages go when the session has ended, not before: a version that is taken in is checked with them.
        Task {
            for await _ in session.events {}
            parts.declarations.end()
        }
        guard let libraries else { return SyncableBook(session: session, pictures: nil, templates: AppSync.compiledTemplates()) }
        let pictures = await AppPictures.following(session, in: libraries, facts: { await DocumentPictures.facts(in: place) }) { await DocumentPictures.place(of: $0) }
        return SyncableBook(session: session, pictures: pictures, templates: AppSync.compiledTemplates())
    }
}
