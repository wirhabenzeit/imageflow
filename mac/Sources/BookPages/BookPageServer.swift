import CryptoKit
import Foundation
import ImageFlowPictures

/// Answers every request of the pages that show books: the built app, a book's data, its photos and its template, and the drawn pictures they keep. Nothing listens
/// on a port: Chromium asks the app for `https://render/…`, and the app asks here. The addresses are those of the render server in desktop/project.ts.
public final class BookPageServer: @unchecked Sendable {
    public struct Answer: Sendable {
        /// The bytes, or the file that holds them.
        public enum Body: Equatable, Sendable { case data(Data), file(URL) }
        public let status: Int, headers: [String: String], body: Body
    }
    public struct Upload: Sendable {
        public let type: String, body: Data
        public init(type: String, body: Data) { (self.type, self.body) = (type, body) }
    }

    /// src/main.tsx starts the render app on this host name. Nothing resolves it.
    public static let origin = "https://render"
    /// Around the live page.
    public static let editorOrigin = "https://editor"

    /// How many books are answered for: a page may still load the one before, and Undo returns to one.
    private static let most = 24
    let app: URL
    private let files: PagePictureFiles?, store: PageStore, patience: Duration
    private let lock = NSLock()
    /// The newest last.
    private var books: [PageBook] = []
    /// The ids of books that were passed over, with that of the one made instead.
    private var passed: [String: String] = [:]

    /// `app`: the folder of the built editor app. `files`: nil where the app could not set up its libraries.
    /// `patience`: how long a page waits for a book that is still being made: the editor shows a change before that.
    public init(app: URL, files: PagePictureFiles?, store: PageStore, patience: Duration = .zero) {
        (self.app, self.files, self.store, self.patience) = (app, files, store, patience)
    }

    /// From now on there are pages of this book. Called before anybody is told of its id.
    /// `passed`: the ids of older ones that came so quickly after one another that nobody made them. Their pages show this one.
    public func add(_ book: PageBook, alsoFor older: [String] = []) {
        lock.withLock {
            books.append(book)
            for id in older where id != book.id { passed[id] = book.id }
            // Those for one page stay until it is done.
            let others = books.filter { !$0.isApart && $0.scope == book.scope }
            if others.count > Self.most {
                let old = others[0].id
                books.removeAll { $0.id == old }
                passed = passed.filter { $0.value != old }
            }
        }
    }
    /// An export or a check is done.
    public func remove(_ id: String) { lock.withLock { books.removeAll { $0.id == id } } }
    /// The book is closed.
    public func close(scope: String) {
        lock.withLock {
            books.removeAll { $0.scope == scope }
            let left = Set(books.map(\.id))
            passed = passed.filter { left.contains($0.value) }
        }
        store.release(scope)
    }
    public func book(_ id: String) -> PageBook? {
        lock.withLock {
            let made = books.last { $0.id == id }
            return made ?? passed[id].flatMap { other in books.last { $0.id == other } }
        }
    }
    /// The one the editor shows.
    func newest(of scope: String) -> PageBook? { lock.withLock { books.last { $0.scope == scope && !$0.isApart } } }
    /// What `find` finds, now or in a moment.
    func waiting(for find: () -> PageBook?) async -> PageBook? {
        let end = ContinuousClock.now + patience
        while true {
            if let book = find() { return book }
            guard .now < end, (try? await Task.sleep(for: .milliseconds(20))) != nil else { return nil }
        }
    }

    // MARK: Answers

    /// Nil for an address of another host. `upload`: what the page sends with it (PUT).
    public func answer(_ address: String, upload: Upload? = nil) async -> Answer? {
        guard let parts = URLComponents(string: address), parts.scheme == "https", parts.host == "render", parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        let path = parts.percentEncodedPath, steps = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        if steps.count == 2, steps[0] == "assets" { return upload == nil ? asset(steps[1]) : Self.nothing(405) }
        guard steps.count >= 2, steps[0] == "render" else { return Self.nothing(404) }
        if steps[1] == "photos" { return upload == nil ? await keyedPhoto(path) : Self.nothing(405) }
        if steps.count >= 4, steps[2] == "template" { return upload == nil ? template(steps[1], steps[3...].joined(separator: "/")) : Self.nothing(405) }
        guard let book = await waiting(for: { book(steps[1]) }) else { return Self.nothing(404) }
        let rest = Array(steps[2...])
        if rest.count == 2, ["picture", "place"].contains(rest[0]) { return picture(rest[0], rest[1], of: book, upload) }
        guard upload == nil else { return Self.nothing(405) }
        switch rest {
        case [], [""]: return page(book)
        case ["data"]: return Self.answer(book.data, "application/json; charset=utf-8", ["cache-control": "no-store"])
        case ["template-preview"]:
            let named = parts.queryItems?.first { $0.name == "path" }?.value ?? "", folder = book.folder.appendingPathComponent("template")
            return Self.answer(TemplatePreview.report(named, in: folder), "application/json; charset=utf-8", ["cache-control": "no-store"])
        default: return await photo(rest, of: book)
        }
    }

    private func page(_ book: PageBook) -> Answer {
        file(app.appendingPathComponent("index.html"), "text/html; charset=utf-8", ["cache-control": "no-store", "content-security-policy": Self.policy(book.network)])
    }
    /// `renderPolicy` of desktop/csp.ts.
    static func policy(_ network: [String]) -> String {
        let sites = network.isEmpty ? "" : " " + network.joined(separator: " ")
        return "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'\(sites); connect-src 'self'\(sites); img-src 'self' data: blob:\(sites)"
            + (network.isEmpty ? "" : "; worker-src 'self' blob:; child-src blob:") + "; frame-ancestors \(editorOrigin); base-uri 'self'"
    }

    func asset(_ name: String) -> Answer {
        guard name.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else { return Self.nothing(404) }
        return file(app.appendingPathComponent("assets/" + name), Self.type(of: name))
    }
    /// `owner`: the hash of a template, or the id of a book whose template has none.
    private func template(_ owner: String, _ encoded: String) -> Answer {
        let template: PageTemplate? = lock.withLock { books.last { $0.template.hash == owner || $0.id == owner }?.template }
        // A name in the bundle, never a path on the disk.
        guard let name = encoded.removingPercentEncoding, let bytes = template?.bundle.files[name] else { return Self.nothing(404) }
        return Self.answer(bytes, Self.type(of: name), template?.hash == owner ? ["cache-control": "max-age=31536000, immutable"] : [:])
    }

    private func picture(_ kind: String, _ name: String, of book: PageBook, _ upload: Upload?) -> Answer {
        guard book.template.hash != nil, name.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { return Self.nothing(404) }
        // What a template may reach shows in what it draws.
        let own = ([kind] + book.network + [name]).joined(separator: "\n")
        if let upload { return Self.nothing(store.keep(upload.body, type: upload.type, as: own, for: book.scope)) }
        guard let kept = store.picture(own, for: book.scope) else { return Self.nothing(404) }
        return Self.answer(kept.bytes, kept.type, ["cache-control": "no-store"])
    }

    // MARK: Photos

    /// `/render/photos/<scope>/<epoch>-<key>/…`: the address stays the same for as long as the picture does, whatever else of the book changes.
    private func keyedPhoto(_ path: String) async -> Answer {
        guard let match = path.wholeMatch(of: #//render/photos/([a-f0-9-]{36})/\d+-([a-f0-9]{64})/(.+)/#), let asked = Asked(String(match.3)) else { return Self.nothing(404) }
        let source: PictureSource? = lock.withLock {
            for book in books.reversed() where book.scope == match.1 { if let source = book.pictures[asked.id], source.key == match.2 { return source } }
            return nil
        }
        guard let source else { return Self.nothing(404) }
        return await photo(source, asked.kind == "thumb" ? .thumb : asked.kind == "proof-photo" ? .print(width: asked.width) : .preview, asked.turn)
    }
    private func photo(_ steps: [String], of book: PageBook) async -> Answer {
        guard let asked = Asked(steps.joined(separator: "/")), let source = book.pictures[asked.id] else { return Self.nothing(404) }
        let isPrint = asked.kind == "proof-photo" || (asked.kind == "photo" && book.isForPrint)
        return await photo(source, asked.kind == "thumb" ? .thumb : isPrint ? .print(width: asked.width) : .preview, asked.turn)
    }
    private func photo(_ source: PictureSource, _ size: PagePictureFiles.Size, _ turn: PagePictureFiles.Turn) async -> Answer {
        guard let files else { return Self.nothing(404) }
        do {
            let file = try await files.file(source, size, turn: turn)
            return self.file(file, Self.type(of: file.lastPathComponent))
        } catch { return Self.answer(Data(error.localizedDescription.utf8), "text/plain; charset=utf-8", status: 500) }
    }
    /// `(turned/<degrees>m?/)?(photo|thumb|proof-photo)/<id>(/<width>)?`
    private struct Asked {
        let kind: String, id: String, width: Int?, turn: PagePictureFiles.Turn
        init?(_ path: String) {
            guard let match = path.wholeMatch(of: #/(?:turned/(0|90|180|270)(m?)/)?(photo|thumb|proof-photo)/([\w-]+)(?:/([1-9]\d{0,5}))?/#) else { return nil }
            (kind, id, width) = (String(match.3), String(match.4), match.5.flatMap { Int($0) })
            turn = .init(rotation: match.1.flatMap { Int($0) } ?? 0, mirror: match.2 == "m")
        }
    }

    // MARK: Parts of answers

    func file(_ file: URL, _ type: String, _ more: [String: String] = [:]) -> Answer {
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return Self.nothing(404) }
        return Answer(status: 200, headers: Self.headers(type).merging(more) { $1 }, body: .file(file))
    }
    static func answer(_ data: Data, _ type: String, _ more: [String: String] = [:], status: Int = 200) -> Answer {
        Answer(status: status, headers: headers(type).merging(more) { $1 }, body: .data(data))
    }
    static func nothing(_ status: Int) -> Answer { Answer(status: status, headers: ["x-content-type-options": "nosniff", "cache-control": "no-store"], body: .data(Data())) }
    private static func headers(_ type: String) -> [String: String] { ["content-type": type, "x-content-type-options": "nosniff"] }
    /// `assetTypes` of desktop/project.ts
    private static let types = ["js": "text/javascript", "css": "text/css", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "svg": "image/svg+xml", "webp": "image/webp",
                                "avif": "image/avif", "heic": "image/heic", "woff2": "font/woff2", "woff": "font/woff", "ttf": "font/ttf", "otf": "font/otf"]
    private static func type(of name: String) -> String { types[(name as NSString).pathExtension.lowercased()] ?? "application/octet-stream" }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
