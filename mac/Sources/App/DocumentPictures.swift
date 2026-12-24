import Foundation
import ImageFlowBook
import ImageFlowBookDocument
import ImageFlowEditing
import ImageFlowPictures

extension PictureLibraries {
    /// The libraries of the app, for all its books. The previews and the plugin's bridge file are where 1.0 keeps them; checks name another folder for both,
    /// as they do for the document service (mac/service/worker.mjs).
    @MainActor
    static func ofApp(work: URL, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> PictureLibraries {
        let isCheck = environment["IMAGEFLOW_TEST_CONTROL"] == "1", other = isCheck ? environment["IMAGEFLOW_SERVICE_USER_DATA"].flatMap { $0.isEmpty ? nil : $0 } : nil
        let userData = try other.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? DocumentLaunch.applicationSupport().appendingPathComponent("ImageFlow", isDirectory: true)
        let staging = work.appendingPathComponent("pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "native"
        return try PictureLibraries(Options(userData: userData, staging: staging, version: version, looksUpPlaces: !isCheck), photos: PhotosLibrarySource(PhotosLibraries.shared))
    }
}

/// The pictures of an open book that are in a library. They follow the book as it is edited, and what is learned of them is written into it.
@MainActor
final class DocumentPictures {
    static let factsFile = "assets-meta.json"

    let libraries: PictureLibraries
    /// These are others than they were, or shown differently.
    var onChange: ((Set<String>) -> Void)?
    /// How many of the previews on their way are here; nil once there are none.
    var onProgress: ((PictureProgress?) -> Void)? { didSet { onProgress?(progress) } }
    private(set) var progress: PictureProgress?

    private let own: OpenBookPictures
    private var following: [Task<Void, Never>] = []
    private var haveAnswered = false

    /// `facts`: the book's `assets-meta.json` as it is now.
    init(_ session: BookSession, _ queue: EditQueue, facts: Data?, libraries: PictureLibraries) {
        self.libraries = libraries
        let own = libraries.open(facts: facts) { [weak session] in await session?.record(pictureFacts: $0) }
        self.own = own
        session.waitBeforeClosing { [weak own] in await own?.flush() }
        let books = queue.follow()
        following = [
            Task { [weak self] in
                for await book in books {
                    let changed = await own.follow(photos: book.photos)
                    guard let self, !Task.isCancelled else { return }
                    if !haveAnswered {
                        haveAnswered = true
                        // Its previews are known to be in use now.
                        Task.detached(priority: .background) { libraries.prune() }
                    }
                    if !changed.isEmpty { onChange?(changed) }
                }
            },
            Task { [weak self, events = own.events] in
                for await event in events {
                    guard let self, !Task.isCancelled else { return }
                    switch event {
                    case .changed(let changed): onChange?(changed)
                    case .progress(let next):
                        progress = next
                        onProgress?(next)
                    }
                }
            },
        ]
    }

    /// Returns when the libraries have answered for the first time, or after `limit`: until then the pictures are as the book has them.
    func firstAnswer(within limit: Duration = .seconds(2)) async {
        let end = ContinuousClock.now + limit
        while !haveAnswered, .now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }
    func reports(_ ids: Set<String>? = nil) async -> [String: PictureReport] { await own.reports(ids) }
    /// Looks again, and asks again for the previews that could not be had.
    func retry() { Task { [own] in await own.retry() } }
    private(set) var isEditing = false
    /// While the user edits in the page, no change is told.
    func setEditing(_ editing: Bool) {
        isEditing = editing
        let before = editingTold
        editingTold = Task { [own] in
            await before?.value
            await own.setEditing(editing)
        }
    }
    private var editingTold: Task<Void, Never>?

    /// The book is closed.
    func close() {
        for task in following { task.cancel() }
        (following, onChange, onProgress) = ([], nil, nil)
        Task { [own] in await own.close() }
    }
}
