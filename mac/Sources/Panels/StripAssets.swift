import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowOpenBook
import ImageFlowPictures
import ImageFlowUI
import Observation

/// What the asset strip shows of a book that the app edits itself, from the book, its pictures and its files. No service is asked.
///
/// It is read again a moment after something of it has changed (`outdate`), one reading at a time, and whoever shows assets follows `latest`: the strip, Manage Assets and the Inspector.
@MainActor @Observable
public final class StripAssets {
    /// The assets as they were read last; nil until they were, or where the book cannot be read as one.
    public internal(set) var latest: AssetState?

    @ObservationIgnored private let queue: EditQueue
    @ObservationIgnored private let pictures: DocumentPictures?
    @ObservationIgnored private var excerpts = Excerpts()
    /// A reading that waits for more changes, the one that is under way, and whether something changed since it began.
    @ObservationIgnored private var due: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var isOutdated = false
    @ObservationIgnored private var hasEnded = false

    public init(_ queue: EditQueue, _ pictures: DocumentPictures?) {
        (self.queue, self.pictures) = (queue, pictures)
        var observer = PicturesObserver()
        observer.onStripChange = { [weak self] in self?.outdate() }
        observation = pictures?.observe(observer)
    }
    @ObservationIgnored private var observation: ObservationToken?
    /// The window goes.
    public func end() {
        hasEnded = true
        observation?.cancel()
        due?.cancel()
        reading?.cancel()
    }

    /// The book, its template, a picture, a linked file or a thumbnail is another one. It is read again once no more has come for a moment: while previews come, each brings a change.
    public func outdate() {
        // One that waits already takes this in. Put off each time, it would never come while pictures arrive.
        guard due == nil, !hasEnded else { return }
        let pause = Duration.milliseconds(pictures?.progress == nil ? 300 : 1000)
        due = Task { [weak self] in
            guard (try? await Task.sleep(for: pause)) != nil, let self else { return }
            due = nil
            read()
        }
    }
    /// Reads it now. One at a time: if one is under way another one follows, which knows more.
    public func read() {
        guard !hasEnded else { return }
        guard reading == nil else { return isOutdated = true }
        isOutdated = false
        reading = Task { [weak self] in
            let state = await self?.state()
            guard let self, !Task.isCancelled else { return }
            reading = nil
            if let state, state != latest { latest = state }
            if isOutdated { outdate() }
        }
    }

    /// The book with all edits so far. nil when it cannot be read as one.
    private func state() async -> AssetState? {
        guard let (sources, book) = try? await queue.sources() else { return nil }
        let details = await pictures?.details() ?? [:], linked = await pictures?.linked() ?? [:]
        let before = excerpts
        let (state, read) = await Self.state(sources, book, details, linked, before)
        excerpts = read
        known = (sources, details, state)
        return state
    }
    /// What `state` had to read for its last answer.
    @ObservationIgnored private var known: (sources: BookSources, details: [String: PictureDetails], state: AssetState)?

    /// An asset of the last `state`, as the Inspector shows it; nil if it is gone.
    public func inspected(_ key: AssetKey) async -> (item: AssetItem, details: AssetInspectorModel.Details)? {
        guard let known, let item = known.state[key] else { return nil }
        switch key.kind {
        case .photo:
            guard let photo = known.sources.photos.first(where: { $0.id == key.id }) else { return nil }
            return (item, .photo(.init(known.details[key.id], own: photo.own, resolution: known.sources.resolution)))
        case .text:
            guard let text = known.sources.texts.first(where: { $0.id == key.id }) else { return nil }
            let contents = excerpts.texts[key]?.contents, isCopy = text.isLinked && !item.isAvailable
            let shown = await Task.detached { [dialect = text.dialect] in
                contents.map { contents in
                    var shown = AssetInspectorModel.Text(String(decoding: contents, as: UTF8.self), dialect: dialect)
                    shown.isCopy = isCopy
                    return shown
                }
            }.value
            return (item, .text(shown, dialect: text.dialect, program: item.isAvailable && text.isLinked && item.path.map { Obsidian.address(of: $0) != nil } == true ? "Obsidian" : nil))
        case .file:
            return (item, .file)
        }
    }

    /// The texts as they were read last: a strip is made anew after many an edit, and they are seldom what changed.
    private struct Excerpts {
        struct Text { let contents: Data, dialect: String?, excerpt: TextExcerpt }
        var texts: [AssetKey: Text] = [:]
    }
    /// Off the main thread.
    nonisolated private static func state(_ sources: BookSources, _ book: BookSnapshot, _ details: [String: PictureDetails], _ linked: [String: LinkedDocument],
                                          _ before: Excerpts) async -> (AssetState, Excerpts) {
        var read = Excerpts(), documents: [AssetKey: AssetDocument] = [:]
        func excerpt(_ key: AssetKey, _ contents: Data?, _ dialect: String?) -> TextExcerpt? {
            guard let contents else { return nil }
            let known = before.texts[key].flatMap { $0.contents == contents && $0.dialect == dialect ? $0 : nil }
            let text = known ?? .init(contents: contents, dialect: dialect, excerpt: TextExcerpt(String(decoding: contents, as: UTF8.self), dialect: dialect))
            read.texts[key] = text
            return text.excerpt
        }
        for (kind, all) in [(AssetKind.text, sources.texts), (.file, sources.files)] {
            for source in all {
                let key = AssetKey(kind, source.id), isText = kind == .text
                guard let path = source.path else {
                    guard let own = linked[key.text] else { continue }
                    // What cannot be read here is shown from the book's copy.
                    let contents = isText ? own.contents ?? (own.state == .available ? nil : BookMirror.copy(of: key.text, in: book.folder)?.contents) : nil
                    documents[key] = AssetDocument(state: own.state, problem: own.problem, file: own.file,
                                                   excerpt: excerpt(key, contents, source.dialect))
                    continue
                }
                let contents = book.documents[path], isThere = contents != nil || book.resources[path] != nil
                documents[key] = AssetDocument(state: isThere ? .available : .missing, problem: isThere ? nil : "Missing book file: " + path,
                                               file: isThere ? book.url(of: path) : nil, excerpt: excerpt(key, isText ? contents : nil, source.dialect))
            }
        }
        return (AssetState(sources, pictures: details, documents: documents), read)
    }
}
