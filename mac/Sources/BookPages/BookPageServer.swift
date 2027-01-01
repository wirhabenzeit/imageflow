import CryptoKit
import Foundation
import ImageFlowConcurrency
import ImageFlowPictures
import Synchronization

/// Where the pages of the app are. Nothing listens at these addresses and nothing resolves them: the browser asks the app for them.
public struct PageOrigins: Equatable, Sendable {
    /// Of the pages that draw a book. src/main.tsx starts the render app on the host name `render`.
    public let render: String
    /// Of the page around them. Another origin, so that the code of a template reaches nothing of it.
    public let editor: String

    /// For Chromium, which hands the app requests of any scheme.
    public static let https = PageOrigins(render: "https://render", editor: "https://editor")!
    /// For WebKit, which raises an exception for a `WKURLSchemeHandler` of `https`.
    public static let app = PageOrigins(render: "imageflow-render://render", editor: "imageflow-editor://editor")!
    #if os(macOS)
    public static let current = https
    #else
    public static let current = app
    #endif

    /// Nil for anything but `https` or a scheme of the app's own (`imageflow…`) with a plain host name, and where both are the same origin.
    public init?(render: String, editor: String) {
        func isOrigin(_ text: String) -> Bool { text.range(of: #"^(https|imageflow(-[a-z0-9]+)*)://[a-z0-9-]+\z"#, options: .regularExpression) != nil }
        guard isOrigin(render), isOrigin(editor), render != editor else { return nil }
        (self.render, self.editor) = (render, editor)
    }

    /// Whether an address is one of this origin, and names no port and no user.
    static func has(_ origin: String, _ address: URLComponents) -> Bool {
        guard let scheme = address.scheme, let host = address.host, address.port == nil, address.user == nil, address.password == nil else { return false }
        return scheme + "://" + host == origin
    }
}

/// Answers every request of the pages that show books: the built app, a book's data, its photos and its template, and the drawn pictures they keep. Nothing listens
/// on a port: the browser asks the app for `https://render/…` (`PageOrigins`), and the app asks here. The addresses are those of the render server in desktop/project.ts.
public final class BookPageServer: Sendable {
    public struct Upload: Sendable {
        public let type: String, body: Data
        public init(type: String, body: Data) { (self.type, self.body) = (type, body) }
    }

    /// Of this platform. A `PageBook` names its photos and its template there.
    public static let origin = PageOrigins.current.render
    /// Around the live page.
    public static let editorOrigin = PageOrigins.current.editor

    /// How many books are answered for: a page may still load the one before, and Undo returns to one.
    private static let most = 16
    let app: URL
    public let origins: PageOrigins
    /// Of the books that are drawn apart (`PageBook.isApart`), which another engine may load than the one that shows the book.
    public let apart: PageOrigins
    private let files: PagePictureFiles?, store: PageStore, patience: Duration
    private struct State {
        /// The newest last.
        var books: [PageBook] = []
        /// The ids of books that were passed over, with that of the one made instead.
        var passed: [String: String] = [:]
        /// How many have been added, and who waits for the next.
        var added = 0, waiting: [FirstAnswer<Void>] = []
    }
    private let state = Mutex(State())

    /// `app`: the folder of the built editor app. `files`: nil where the app could not set up its libraries.
    /// `patience`: how long a page waits for a book that is still being made: the editor shows a change before that.
    public init(app: URL, files: PagePictureFiles?, store: PageStore, patience: Duration = .zero, origins: PageOrigins = .current, apart: PageOrigins? = nil) {
        (self.app, self.files, self.store, self.patience, self.origins, self.apart) = (app, files, store, patience, origins, apart ?? origins)
    }

    /// From now on there are pages of this book. Called before anybody is told of its id.
    /// `passed`: the ids of older ones that came so quickly after one another that nobody made them. Their pages show this one.
    public func add(_ book: PageBook, alsoFor older: [String] = []) {
        let waiting = state.withLock { state in
            state.books.append(book)
            for id in older where id != book.id { state.passed[id] = book.id }
            // Those for one page stay until it is done.
            let others = state.books.filter { !$0.isApart && $0.scope == book.scope }
            if others.count > Self.most {
                let old = others[0].id
                state.books.removeAll { $0.id == old }
                state.passed = state.passed.filter { $0.value != old }
            }
            state.added += 1
            defer { state.waiting = [] }
            return state.waiting
        }
        for one in waiting { one.end(.success(())) }
    }
    /// An export or a check is done.
    public func remove(_ id: String) { state.withLock { state in state.books.removeAll { $0.id == id } } }
    /// The book is closed.
    public func close(scope: String) {
        state.withLock { state in
            state.books.removeAll { $0.scope == scope }
            let left = Set(state.books.map(\.id))
            state.passed = state.passed.filter { left.contains($0.value) }
        }
        store.release(scope)
    }
    public func book(_ id: String) -> PageBook? {
        state.withLock { state in
            let made = state.books.last { $0.id == id }
            return made ?? state.passed[id].flatMap { other in state.books.last { $0.id == other } }
        }
    }
    /// The one the editor shows.
    func newest(of scope: String) -> PageBook? { state.withLock { state in state.books.last { $0.scope == scope && !$0.isApart } } }
    /// What `find` finds, now or in a moment.
    func waiting(for find: () -> PageBook?) async -> PageBook? {
        let end = ContinuousClock.now + patience
        while true {
            // Before it looks: one that is added from then on is not missed.
            let added = state.withLock { $0.added }
            if let book = find() { return book }
            guard .now < end, await isAnother(after: added, by: end) else { return nil }
        }
    }
    /// Whether there are more books than `added`, now or by `end`. False also where whoever asks has given up.
    private func isAnother(after added: Int, by end: ContinuousClock.Instant) async -> Bool {
        let next = FirstAnswer<Void>()
        let isHere = state.withLock { state in
            if state.added == added { state.waiting.append(next) }
            return state.added != added
        }
        if isHere { return true }
        defer { state.withLock { state in state.waiting.removeAll { $0 === next } } }
        return (try? await FirstAnswer.answer(by: end) { try await next.answer() }) != nil
    }

    // MARK: Answers

    /// Nil for an address of another host. `upload`: what the page sends with it (PUT).
    public func answer(_ address: String, upload: Upload? = nil) async -> PageAnswer? {
        guard let parts = URLComponents(string: address), let asked = [origins, apart].first(where: { PageOrigins.has($0.render, parts) }) else { return nil }
        let path = parts.percentEncodedPath, steps = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        if steps.count == 2, steps[0] == "assets" { return upload == nil ? asset(steps[1]) : .nothing(405) }
        guard steps.count >= 2, steps[0] == "render" else { return .nothing(404) }
        if steps[1] == "photos" { return upload == nil ? await keyedPhoto(path) : .nothing(405) }
        if steps.count >= 4, steps[2] == "template" { return upload == nil ? template(steps[1], steps[3...].joined(separator: "/")) : .nothing(405) }
        guard let book = await waiting(for: { book(steps[1]) }) else { return .nothing(404) }
        let rest = Array(steps[2...])
        if rest.count == 2, ["picture", "place"].contains(rest[0]) { return picture(rest[0], rest[1], of: book, upload) }
        guard upload == nil else { return .nothing(405) }
        switch rest {
        case [], [""]: return page(book, editor: asked.editor)
        case ["data"]: return PageAnswer(book.data, "application/json; charset=utf-8", ["cache-control": "no-store"])
        case ["template-preview"]:
            let named = parts.queryItems?.first { $0.name == "path" }?.value ?? "", folder = book.folder.appendingPathComponent("template")
            return PageAnswer(TemplatePreview.report(named, in: folder), "application/json; charset=utf-8", ["cache-control": "no-store"])
        default: return await photo(rest, of: book)
        }
    }

    private func page(_ book: PageBook, editor: String) -> PageAnswer {
        PageAnswer.document(in: app, policy: PageAnswer.policy(book.network, editor: editor), ["cache-control": "no-store"]) ?? .nothing(404)
    }
    func asset(_ name: String) -> PageAnswer { PageAnswer.asset(name, in: app) ?? .nothing(404) }
    /// `owner`: the hash of a template, or the id of a book whose template has none.
    private func template(_ owner: String, _ encoded: String) -> PageAnswer {
        let template: PageTemplate? = state.withLock { state in state.books.last { $0.template.hash == owner || $0.id == owner }?.template }
        // A name in the bundle, never a path on the disk.
        guard let name = encoded.removingPercentEncoding, let bytes = template?.bundle.files[name] else { return .nothing(404) }
        return PageAnswer(bytes, PageAnswer.type(of: name), template?.hash == owner ? ["cache-control": "max-age=31536000, immutable"] : [:])
    }

    private func picture(_ kind: String, _ name: String, of book: PageBook, _ upload: Upload?) -> PageAnswer {
        guard book.template.hash != nil, name.count == 64, Self.isLowerHex(name[...]) else { return .nothing(404) }
        // What a template may reach shows in what it draws.
        let own = ([kind] + book.network + [name]).joined(separator: "\n")
        if let upload { return .nothing(store.keep(upload.body, type: upload.type, as: own, for: book.scope)) }
        guard let kept = store.picture(own, for: book.scope) else { return .nothing(404) }
        return PageAnswer(kept.bytes, kept.type, ["cache-control": "no-store"])
    }

    // MARK: Photos

    /// `/render/photos/<scope>/<epoch>-<key>/…`: the address stays the same for as long as the picture does, whatever else of the book changes.
    private func keyedPhoto(_ path: String) async -> PageAnswer {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        // ["", "render", "photos", scope, "<epoch>-<key>", ...]
        guard parts.count >= 6, parts[0].isEmpty, parts[1] == "render", parts[2] == "photos" else { return .nothing(404) }
        let scope = parts[3], epochKey = parts[4]
        guard scope.count == 36, Self.isLowerHexOrDash(scope),
              let dash = epochKey.firstIndex(of: "-"), dash > epochKey.startIndex,
              epochKey[..<dash].allSatisfy(\.isASCII) && epochKey[..<dash].allSatisfy(\.isNumber) else { return .nothing(404) }
        let key = epochKey[epochKey.index(after: dash)...]
        guard key.count == 64, Self.isLowerHex(key),
              let asked = Asked(parts[5...]) else { return .nothing(404) }
        let scopeString = String(scope), keyString = String(key)
        let source: PictureSource? = state.withLock { state in
            for book in state.books.reversed() where book.scope == scopeString { if let source = book.pictures[asked.id], source.key == keyString { return source } }
            return nil
        }
        guard let source else { return .nothing(404) }
        return await photo(source, asked.kind == "thumb" ? .thumb : asked.kind == "proof-photo" ? .print(width: asked.width) : .preview, asked.turn)
    }
    private func photo(_ steps: [String], of book: PageBook) async -> PageAnswer {
        guard let asked = Asked(steps.map { $0[...] }), let source = book.pictures[asked.id] else { return .nothing(404) }
        let isPrint = asked.kind == "proof-photo" || (asked.kind == "photo" && book.isForPrint)
        return await photo(source, asked.kind == "thumb" ? .thumb : isPrint ? .print(width: asked.width) : .preview, asked.turn)
    }
    private func photo(_ source: PictureSource, _ size: PagePictureFiles.Size, _ turn: PagePictureFiles.Turn) async -> PageAnswer {
        guard let files else { return .nothing(404) }
        do {
            let file = try await files.file(source, size, turn: turn)
            return PageAnswer.file(file) ?? .nothing(404)
        } catch { return PageAnswer(Data(error.localizedDescription.utf8), "text/plain; charset=utf-8", status: 500) }
    }
    private static func isLowerHex(_ s: Substring) -> Bool {
        s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }
    private static func isLowerHexOrDash(_ s: Substring) -> Bool {
        s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) || $0 == 45 }
    }
    /// `(turned/<degrees>m?/)?(photo|thumb|proof-photo)/<id>(/<width>)?`
    private struct Asked {
        let kind: String, id: String, width: Int?, turn: PagePictureFiles.Turn
        init?<S: Collection>(_ parts: S) where S.Element == Substring {
            var idx = parts.startIndex
            let end = parts.endIndex
            var rotation = 0, mirror = false
            if idx < end, parts[idx] == "turned" {
                idx = parts.index(after: idx)
                guard idx < end else { return nil }
                var deg = parts[idx]
                if deg.hasSuffix("m") { mirror = true; deg = deg.dropLast() }
                guard deg == "0" || deg == "90" || deg == "180" || deg == "270", let value = Int(deg) else { return nil }
                rotation = value
                idx = parts.index(after: idx)
            }
            guard idx < end else { return nil }
            let kindSub = parts[idx]
            guard kindSub == "photo" || kindSub == "thumb" || kindSub == "proof-photo" else { return nil }
            idx = parts.index(after: idx)
            guard idx < end else { return nil }
            let idSub = parts[idx]
            guard !idSub.isEmpty, idSub.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 || $0 == 45 }) else { return nil }
            idx = parts.index(after: idx)
            var parsedWidth: Int? = nil
            if idx < end {
                let wSub = parts[idx]
                guard !wSub.isEmpty, wSub.count <= 6, wSub.utf8.first != 48, wSub.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                      let w = Int(wSub) else { return nil }
                parsedWidth = w
                idx = parts.index(after: idx)
            }
            guard idx == end else { return nil }
            (kind, id, width, turn) = (String(kindSub), String(idSub), parsedWidth, .init(rotation: rotation, mirror: mirror))
        }
    }

    /// A file that the page names by its type.
    func file(_ name: String, _ type: String) -> PageAnswer { PageAnswer.file(app.appendingPathComponent(name), type) ?? .nothing(404) }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
