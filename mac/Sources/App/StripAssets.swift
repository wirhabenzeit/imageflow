import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPictures
import ImageFlowUI

/// What the asset strip shows of a book that the app edits itself, from the book, its pictures and its files. No service is asked.
@MainActor
final class StripAssets {
    /// `state` has changed for another reason than an edit: a picture came or went, a linked file, a thumbnail.
    var onChange: (() -> Void)?
    /// How long to wait for more of what `onChange` tells of: while previews come, each brings a change.
    var pause: TimeInterval { pictures?.progress == nil ? 0.3 : 1 }

    private let queue: EditQueue
    private let pictures: DocumentPictures?
    private var excerpts = Excerpts()

    init(_ queue: EditQueue, _ pictures: DocumentPictures?) {
        (self.queue, self.pictures) = (queue, pictures)
        var observer = PicturesObserver()
        observer.onStripChange = { [weak self] in self?.onChange?() }
        observation = pictures?.observe(observer)
    }
    private var observation: ObservationToken?
    /// The window goes.
    func end() {
        observation?.cancel()
        onChange = nil
    }
    /// The template's layouts or page numbers are others.
    func templateChanged() { onChange?() }

    /// The book with all edits so far. nil when it cannot be read as one.
    func state() async -> AssetState? {
        guard let (sources, book) = try? await queue.sources() else { return nil }
        let details = await pictures?.details() ?? [:], linked = await pictures?.linked() ?? [:]
        let before = excerpts
        let (state, read) = await Self.state(sources, book, details, linked, before)
        excerpts = read
        known = (sources, details, state)
        return state
    }
    /// What `state` had to read for its last answer.
    private var known: (sources: BookSources, details: [String: PictureDetails], state: AssetState)?

    /// An asset of the last `state`, as the Inspector shows it; nil if it is gone.
    func inspected(_ kind: AssetKind, _ id: String) async -> (item: AssetItem, details: AssetInspectorModel.Details)? {
        guard let known, var item = known.state.items.first(where: { $0.kind == kind && $0.source == id }) else { return nil }
        switch kind {
        case .photo:
            guard let photo = known.sources.photos.first(where: { $0.id == id }) else { return nil }
            item.take(photo.use)
            return (item, .photo(.init(known.details[id], own: photo.own, resolution: known.sources.resolution)))
        case .text:
            guard let text = known.sources.texts.first(where: { $0.id == id }) else { return nil }
            item.take(text.use)
            let contents = excerpts.texts[item.id]?.contents, isCopy = text.isLinked && !item.isAvailable
            let shown = await Task.detached { [dialect = text.dialect] in
                contents.map { contents in
                    var shown = AssetInspectorModel.Text(String(decoding: contents, as: UTF8.self), dialect: dialect)
                    shown.isCopy = isCopy
                    return shown
                }
            }.value
            return (item, .text(shown, dialect: text.dialect, program: item.isAvailable && text.isLinked && Obsidian.address(of: text.path) != nil ? "Obsidian" : nil))
        case .file:
            guard let file = known.sources.files.first(where: { $0.id == id }) else { return nil }
            item.take(file.use)
            return (item, .file)
        }
    }

    /// The texts as they were read last: a strip is made anew after many an edit, and they are seldom what changed.
    private struct Excerpts {
        struct Text { let contents: Data, dialect: String?, excerpt: TextExcerpt }
        var texts: [String: Text] = [:]
    }
    /// Off the main thread.
    nonisolated private static func state(_ sources: BookSources, _ book: BookSnapshot, _ details: [String: PictureDetails], _ linked: [String: LinkedDocument],
                                          _ before: Excerpts) async -> (AssetState, Excerpts) {
        var read = Excerpts(), documents: [String: AssetDocument] = [:]
        func excerpt(_ key: String, _ contents: Data?, _ dialect: String?) -> TextExcerpt? {
            guard let contents else { return nil }
            let known = before.texts[key].flatMap { $0.contents == contents && $0.dialect == dialect ? $0 : nil }
            let text = known ?? .init(contents: contents, dialect: dialect, excerpt: TextExcerpt(String(decoding: contents, as: UTF8.self), dialect: dialect))
            read.texts[key] = text
            return text.excerpt
        }
        for (kind, all) in [("markdown:", sources.texts), ("file:", sources.files)] {
            for source in all {
                let key = kind + source.id, isText = kind == "markdown:"
                if source.isLinked {
                    guard let own = linked[key] else { continue }
                    // What cannot be read here is shown from the book's copy.
                    let contents = isText ? own.contents ?? (own.state == .available ? nil : BookMirror.copy(of: key, in: book.folder)?.contents) : nil
                    documents[key] = AssetDocument(state: own.state.rawValue, problem: own.problem, file: own.state == .available ? URL(fileURLWithPath: source.path) : nil,
                                                   excerpt: excerpt(key, contents, source.dialect))
                } else {
                    let contents = book.documents[source.path], isThere = contents != nil || book.resources[source.path] != nil
                    documents[key] = AssetDocument(state: isThere ? "available" : "missing", problem: isThere ? nil : "Missing book file: " + source.path,
                                                   file: isThere ? book.url(of: source.path) : nil, excerpt: excerpt(key, isText ? contents : nil, source.dialect))
                }
            }
        }
        return (AssetState(sources, pictures: details, documents: documents), read)
    }
}
