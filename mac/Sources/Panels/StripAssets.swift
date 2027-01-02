import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowOpenBook
import ImageFlowPictures
import ImageFlowUI

/// What the asset strip shows of a book that the app edits itself, from the book, its pictures and its files. No service is asked.
@MainActor
public final class StripAssets {
    /// `state` has changed for another reason than an edit: a picture came or went, a linked file, a thumbnail.
    public var onChange: (() -> Void)?
    /// How long to wait for more of what `onChange` tells of: while previews come, each brings a change.
    public var pause: TimeInterval { pictures?.progress == nil ? 0.3 : 1 }

    private let queue: EditQueue
    private let pictures: DocumentPictures?
    private var excerpts = Excerpts()

    public init(_ queue: EditQueue, _ pictures: DocumentPictures?) {
        (self.queue, self.pictures) = (queue, pictures)
        var observer = PicturesObserver()
        observer.onStripChange = { [weak self] in self?.onChange?() }
        observation = pictures?.observe(observer)
    }
    private var observation: ObservationToken?
    /// The window goes.
    public func end() {
        observation?.cancel()
        onChange = nil
    }
    /// The template's layouts or page numbers are others.
    public func templateChanged() { onChange?() }

    /// The book with all edits so far. nil when it cannot be read as one.
    public func state() async -> AssetState? {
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
