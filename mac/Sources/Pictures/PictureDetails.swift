import Foundation

/// What a list of the book's photos shows of one, besides what the book itself says of it.
public struct PictureDetails: Equatable, Sendable {
    public var state: PictureReport.State
    public var problem: String?
    /// There is a preview to draw it from, whatever its state.
    public var isDrawn = false
    /// Its library has a newer version, which did not come yet.
    public var isOutOfDate = false
    /// A small picture on this Mac; nil until it is made, or where there is no preview.
    public var thumbnail: URL?
    /// The file, or the preview that stands in for it.
    public var original: URL?
    public var width: Int?, height: Int?
    /// Changes with the picture.
    public var revision: String?
    /// As its library has them.
    public var title: String?, caption: String?, keywords: [String] = []
    /// All of the words its library or its file has: "title", "caption", "credit" and "altText".
    public var provided: [String: String] = [:]
    public var rating: Int?, flag: String?, color: String?, isFavorite = false
    /// When it was taken by the camera's clock, `YYYY-MM-DDTHH:MM:SS`. `isEstimated`: when the file was last changed, by this Mac's clock.
    public var captured: String?, isEstimated = false

    public init(_ state: PictureReport.State, problem: String? = nil) { (self.state, self.problem) = (state, problem) }

    init(_ report: PictureReport, _ fact: PictureFact?) {
        self.init(report.state, problem: report.state == .available ? nil : report.problem)
        isOutOfDate = report.isOutOfDate
        guard let fact else {
            estimate(report.modified)
            return
        }
        (width, height) = (fact.facts.width, fact.facts.height)
        revision = fact.digest + (fact.revisions.map { " " + $0.revision } ?? "") + (report.isOutOfDate ? " outdated" : "")
        provided = fact.facts.provided
        (title, caption) = (provided["title"], provided["caption"])
        let extra = fact.facts.extra ?? [:]
        // As many as anyone gives a picture; more is no list of keywords.
        if let words = extra["keywords"]?.array, words.count <= 100 { keywords = words.compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
        rating = extra["rating"]?.integer
        flag = extra["flag"]?.string.flatMap { ["pick", "reject"].contains($0) ? $0 : nil }
        color = extra["color"]?.string.flatMap { LightroomProvider.colors.contains($0) ? $0 : nil }
        isFavorite = extra["favorite"] == .bool(true)
        if let time = fact.facts.captured?.dateTime { captured = String(time.prefix(19)) } else { estimate(report.modified) }
    }
    private mutating func estimate(_ modified: Date?) {
        guard let modified else { return }
        let time = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: modified)
        captured = String(format: "%04d-%02d-%02dT%02d:%02d:%02d", time.year!, time.month!, time.day!, time.hour!, time.minute!, time.second!)
        isEstimated = true
    }
}

/// The small pictures of an open book. Those on disk are there at once; the others are made in the background, and told of as they come.
actor BookThumbnails {
    private let renditions: PictureRenditions
    private let tell: @Sendable () -> Void
    private let pace: Duration
    /// Being made, and those that cannot be: by the key of their preview, so another preview is tried again.
    private var making: Set<String> = [], failed: Set<String> = []
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var isTelling = false, isClosed = false

    /// `pace`: many come one after the other, and whoever hears of them asks for all.
    init(_ renditions: PictureRenditions, pace: Duration = .milliseconds(500), tell: @escaping @Sendable () -> Void) {
        (self.renditions, self.pace, self.tell) = (renditions, pace, tell)
    }

    func files(_ sources: [(id: String, source: PictureRenditions.Source)]) -> [String: URL] {
        var files: [String: URL] = [:], missing: [(id: String, source: PictureRenditions.Source)] = []
        for item in sources {
            if let file = renditions.stored(item.source, .thumb) { files[item.id] = file }
            else if !failed.contains(item.source.key), making.insert(item.source.key).inserted { missing.append(item) }
        }
        if !missing.isEmpty, !isClosed { make(missing) }
        return files
    }
    private func make(_ missing: [(id: String, source: PictureRenditions.Source)]) {
        let id = UUID(), keys = Dictionary(missing.map { ($0.id, $0.source.key) }, uniquingKeysWith: { first, _ in first })
        tasks[id] = Task { [renditions] in
            for await made in renditions.thumbnails(missing) {
                if Task.isCancelled { return }
                self.took(keys[made.id]!, made.file)
            }
            self.tasks[id] = nil
        }
    }
    private func took(_ key: String, _ file: Result<URL, Error>) {
        making.remove(key)
        if case .failure = file { failed.insert(key); return }
        guard !isTelling else { return }
        isTelling = true
        Task {
            try? await Task.sleep(for: pace)
            self.isTelling = false
            if !self.isClosed { tell() }
        }
    }
    func retry() { failed = [] }
    func close() {
        isClosed = true
        for task in tasks.values { task.cancel() }
        tasks = [:]
    }
}
