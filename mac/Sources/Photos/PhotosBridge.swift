import AppKit
import Foundation

/// The Photos library for one document service: answers the service's requests for its facts, identifiers and pictures
/// (the `photos…` operations of src/service-protocol.ts the app answers), and tells it what the app learns unasked,
/// namely the access status when it changes and the tracked photos that changed. The service asks for no photo before
/// its `hello` was answered with the status (`HelloRequest.photos`), and a service that replaces a dead one is greeted
/// with the status as it is then, by a bridge of its own over the same app-wide library.
@MainActor
final class PhotosBridge {
    /// What the bridge did, for tests and the window checks (`{"cmd":"photos"}`).
    struct Activity: Equatable {
        /// Requests answered, by operation (a request that failed counts too).
        var answered: [String: Int] = [:]
        var cancelled = 0
        /// The last set of photos tracked, and the generation of the request that set it.
        var tracked: [String] = []
        var generation = 0
        /// The statuses reported unasked, in order, and the changes.
        var statusesSent: [String] = []
        var changesSent: [[String]] = []
    }

    let library: PhotosLibraryPort
    private weak var channel: ServiceChannel?
    private(set) var activity = Activity()
    private var subscription: PhotosSubscription?
    private var activation: NSObjectProtocol?
    private var stopped = false
    private let isWatched: Bool
    /// The status the service was last told of: at its `hello`, or by `photosStatus`.
    private var announced: String?
    private var appliedGeneration = -1

    /// `isWatched`: the service watches the photos of its book. Without, the app does (`PictureLibraries`), and the bridge leaves the library's tracking alone.
    init(library: PhotosLibraryPort, channel: ServiceChannel, isWatched: Bool = true) {
        self.isWatched = isWatched
        self.library = library
        self.channel = channel
        register(on: channel)
    }

    var status: String { library.status }

    /// The greeting of a service that is to have its Photos read by the app: with the status as it is now.
    func hello(protocolVersion: Int, hiddenPages: Bool?) -> HelloRequest {
        let now = library.status
        announced = now
        return HelloRequest(protocolVersion: protocolVersion, hiddenPages: hiddenPages, photos: now)
    }

    /// The service accepted the greeting: from now on it hears of changes. A status that moved between the greeting
    /// and this is reported at once.
    func helloAnswered() {
        guard !stopped, subscription == nil else { return }
        subscription = library.subscribe { [weak self] event in
            // In the order the library reports them.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(event) } }
        }
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportStatusIfChanged() }
        }
        reportStatusIfChanged()
    }

    /// The service is gone or replaced: nothing is said to it, and it tracks nothing any more.
    func stop() {
        guard !stopped else { return }
        stopped = true
        subscription?.cancel()
        subscription = nil
        if let activation { NotificationCenter.default.removeObserver(activation) }
        activation = nil
        if isWatched { library.track([]) }
    }

    // MARK: What the library tells the service

    private func heard(_ event: PhotosEvent) {
        guard !stopped else { return }
        switch event {
        case .status(let status): report(status: status)
        case .changed(let locals):
            guard isWatched, !locals.isEmpty else { return }
            activity.changesSent.append(locals)
            channel?.send(PhotosChangedRequest(locals: locals)) { _ in }
        }
    }

    private func reportStatusIfChanged() { report(status: library.status) }

    private func report(status: String) {
        guard !stopped, status != announced else { return }
        announced = status
        activity.statusesSent.append(status)
        channel?.send(PhotosStatusRequest(status: status)) { _ in }
    }

    // MARK: What the service asks

    private func note(_ operation: String) { activity.answered[operation, default: 0] += 1 }

    private func register(on channel: ServiceChannel) {
        let library = library
        channel.answer(PhotosRequestAccessRequest.self) { [weak self] _ in
            self?.note("photosRequestAccess")
            return PhotosAccessResult(status: await library.requestAccess())
        }
        channel.answer(PhotosCloudIdentifiersRequest.self) { [weak self] request in
            self?.note("photosCloudIdentifiers")
            return PhotosIdentifiers(identifiers: try await library.cloudIdentifiers(request.locals))
        }
        channel.answer(PhotosLocalIdentifiersRequest.self) { [weak self] request in
            self?.note("photosLocalIdentifiers")
            return PhotosIdentifiers(identifiers: try await library.localIdentifiers(request.clouds))
        }
        channel.answer(PhotosFactsRequest.self) { [weak self] request in
            self?.note("photosFacts")
            return PhotosFactsResult(facts: try await library.facts(request.locals))
        }
        channel.answer(PhotosImageRequest.self) { [weak self] request in
            self?.note("photosImage")
            let progress = ProgressReports(channel: channel)
            do {
                return try await library.image(local: request.local, file: request.file, full: request.full) { fraction in
                    progress.report(id: request.id, fraction: fraction)
                }
            } catch {
                // A cancelled request, however PhotoKit reported it, ends as the addon's did.
                if error is CancellationError || (error as? ServiceFailure)?.code == ServiceFailure.photosCancelled.code {
                    self?.activity.cancelled += 1
                    throw ServiceFailure.photosCancelled
                }
                throw error
            }
        }
        channel.answer(PhotosTrackRequest.self) { [weak self] request in
            guard let self else { return PhotosDone() }
            self.note("photosTrack")
            // Requests answered out of order: a later set is never replaced by an earlier one.
            guard self.isWatched, request.generation >= self.appliedGeneration, !self.stopped else { return PhotosDone() }
            self.appliedGeneration = request.generation
            self.activity.generation = request.generation
            self.activity.tracked = request.locals
            library.track(request.locals)
            return PhotosDone()
        }
    }

    /// Progress of one picture, a hundredth at a time: each report is a message to the service.
    private final class ProgressReports: @unchecked Sendable {
        private let lock = NSLock()
        private var last = -1.0
        private weak var channel: ServiceChannel?

        init(channel: ServiceChannel) { self.channel = channel }

        func report(id: Int, fraction: Double) {
            lock.lock()
            let send = fraction >= 1 || fraction - last >= 0.01
            if send { last = fraction }
            lock.unlock()
            guard send else { return }
            channel?.send(PhotosProgressRequest(id: id, fraction: min(1, max(0, fraction)))) { _ in }
        }
    }
}
