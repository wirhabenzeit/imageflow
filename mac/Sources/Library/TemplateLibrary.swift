import Foundation
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowConcurrency
import ImageFlowTemplateCompiler

/// The templates a book can be made from (desktop/template-library.ts): those of the app, and those that the user has imported, in the folder that the Electron app has them in. A book copies its
/// template when it is made, so nothing here is read while a book is shown, and removing or replacing one never changes a book.
///
/// `<root>/<id>/template/` has the files as they were imported, `<root>/<id>/library.json` what the app that imported them knew of them, and `<root>/<id>/preview-<hash>.jpg` a picture of the first
/// spread. What a template declares is not taken from `library.json`, which another version may have written, but read by this app, once for each state of the files. That file is written only
/// with an import; the Electron app then completes it as it needs.
public actor TemplateLibrary {
    /// One that the app ships. `bookName`: “Untitled Photobook”.
    public struct BuiltIn: Sendable {
        public let folder: URL, bookName: String?
        public init(folder: URL, bookName: String?) { (self.folder, self.bookName) = (folder, bookName) }
    }
    /// Loads a template and returns what its page answers (`DeclarationsPage`). Throws a `TemplateProblem`, a `TemplateDeclarationFault` or a `TemplateCompileError` for one that is at fault,
    /// and anything else when the page itself failed.
    public typealias Probe = @Sendable (TemplateSnapshot) async throws -> Data

    public nonisolated let root: URL
    private let builtIns: [BuiltIn], pictures: URL, declarations: URL, version: String, sdk: AuthoringSDK?
    private let probe: Probe
    let trash: @Sendable (URL) throws -> Void
    /// What was read of the templates with these hashes, or is being read.
    private var known: [String: Task<DeclaredTemplate, Error>] = [:]
    var isTidy = false
    private var listeners: [@Sendable () -> Void] = []
    /// How old something that an import has left must be: another app may be at work.
    private let patience: TimeInterval

    /// `caches`: a folder that may be emptied, for what the templates declare and the pictures of the app's own. `version`: of what reads the declarations; those of another are read anew.
    /// `trash` moves a folder to the Trash.
    public init(root: URL, builtIns: [BuiltIn], caches: URL, version: String, sdk: AuthoringSDK?, patience: TimeInterval = 60, trash: @escaping @Sendable (URL) throws -> Void, probe: @escaping Probe) {
        (self.root, self.builtIns, self.version, self.sdk, self.patience, self.trash, self.probe) = (root, builtIns, version, sdk, patience, trash, probe)
        (pictures, declarations) = (caches.appendingPathComponent("pictures", isDirectory: true), caches.appendingPathComponent("declarations", isDirectory: true))
    }

    /// The library has other templates, or other pictures of them. Called on any thread.
    public func onChange(_ listener: @escaping @Sendable () -> Void) { listeners.append(listener) }
    func changed() { for listener in listeners { listener() } }

    // MARK: Reading

    /// `library.json`: what the files do not say themselves, and what the app that imported them read in them then.
    struct Note: Decodable {
        struct Info: Decodable {
            let id: String?, label: String?, version: String?
            private enum Key: CodingKey { case id, label, version }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: Key.self)
                (id, label, version) = (try? fields.decode(String.self, forKey: .id), try? fields.decode(String.self, forKey: .label), try? fields.decode(String.self, forKey: .version))
            }
        }
        let importedAt: String?, importedFrom: String?, hash: String?, info: Info?
        init?(of folder: URL) {
            guard let note = (try? Data(contentsOf: folder.appendingPathComponent("library.json"))).flatMap({ try? JSONDecoder().decode(Note.self, from: $0) }) else { return nil }
            self = note
        }
    }

    /// Every template: the app's own, except for one whose ID an imported one has, then those, by their names.
    public func templates() async -> [LibraryTemplate] {
        tidy()
        var own: [LibraryTemplate] = [], imported: [LibraryTemplate] = []
        for one in builtIns { own.append(await entry(one.folder, id: one.folder.deletingLastPathComponent().lastPathComponent, builtIn: one)) }
        for name in entryNames() { imported.append(await entry(root.appendingPathComponent(name + "/template", isDirectory: true), id: name, builtIn: nil)) }
        let ids = Set(imported.map(\.id)), shipped = Set(own.map(\.id))
        for index in imported.indices { imported[index].replacesBuiltIn = shipped.contains(imported[index].id) }
        return own.filter { !ids.contains($0.id) } + imported.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
    public func template(_ id: String) async -> LibraryTemplate? { await templates().first { $0.id == id } }
    /// The one that an import with this ID would replace: that in the folder of this name, as the volume reads names (most take `travel` for `Travel`), or else a built-in one.
    private func replaced(by id: String) async -> LibraryTemplate? {
        func file(_ folder: URL) -> NSObject? { (try? folder.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject }
        let all = await templates(), place = file(root.appendingPathComponent(id, isDirectory: true))
        return all.first { !$0.isBuiltIn && place != nil && file($0.folder.deletingLastPathComponent()) == place } ?? all.first { $0.id == id }
    }

    private func entryNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return names.filter { !$0.lastPathComponent.hasPrefix(".") && (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }.map(\.lastPathComponent).sorted()
    }
    private func entry(_ folder: URL, id: String, builtIn: BuiltIn?) async -> LibraryTemplate {
        let note = builtIn == nil ? Note(of: folder.deletingLastPathComponent()) : nil
        var files: [String: Data] = [:], hash = "", declared: DeclaredTemplate?, problem: String?
        do {
            let snapshot = try Self.snapshot(folder)
            (files, hash) = (snapshot.files, snapshot.templateHash ?? "")
            declared = try await self.declared(by: snapshot, hash)
        } catch { problem = Self.problem(error).message }
        var entry = LibraryTemplate(declared, id: id, hash: hash, folder: folder, files: files, isBuiltIn: builtIn != nil, bookName: builtIn?.bookName, importedAt: LibraryTime.date(note?.importedAt),
                                    importedFrom: note?.importedFrom, unavailable: problem)
        if entry.picture == nil, !hash.isEmpty {
            let drawn = drawing(of: entry)
            if FileManager.default.fileExists(atPath: drawn.path) { entry.picture = drawn }
        }
        return entry
    }

    /// The files of a folder that is a template. Links are refused: what a template consists of has to be in it.
    static func snapshot(_ folder: URL) throws -> TemplateSnapshot {
        let snapshot = try TemplateSnapshot(folder: folder)
        guard snapshot.files["index.tsx"] != nil else { throw TemplateProblem("This folder is not an ImageFlow template: it has no index.tsx.") }
        if let link = snapshot.links.keys.min() { throw TemplateProblem(link + " is a symbolic link. Templates must contain their files.") }
        return snapshot
    }

    /// What the template declares: from the cache, or by loading it. One that is at fault is not loaded again while the app runs; a page that failed is.
    func declared(by snapshot: TemplateSnapshot, _ hash: String) async throws -> DeclaredTemplate {
        if let task = known[hash] { return try await task.value }
        let file = declarations.appendingPathComponent(hash + "-" + version + ".json"), probe = probe
        let task = Task.detached(priority: .userInitiated) {
            if let declared = await offMain({ (try? Data(contentsOf: file)).flatMap { try? DeclaredTemplate(answer: $0) } }) { return declared }
            let answer = try await probe(snapshot), declared = try DeclaredTemplate(answer: answer)
            // Without it the template is loaded again at the next launch.
            await offMain {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? answer.write(to: file, options: .atomic)
            }
            return declared
        }
        known[hash] = task
        do { return try await task.value } catch {
            if !Self.isFault(error) { known[hash] = nil }
            throw error
        }
    }
    static func isFault(_ error: Error) -> Bool { error is TemplateProblem || error is TemplateDeclarationFault || error is TemplateCompileError }
    /// In words for the user.
    static func problem(_ error: Error) -> TemplateProblem {
        switch error {
        case let problem as TemplateProblem: return problem
        case let fault as TemplateDeclarationFault: return TemplateProblem(fault.message, details: fault.issues.prefix(20).map { ($0.path.isEmpty ? "" : $0.path + ": ") + $0.message })
        case let error as TemplateCompileError:
            return TemplateProblem("The template could not be compiled.", details: error.problems.prefix(20).map { problem in
                (problem.location.map { "\($0.path):\($0.line): " } ?? "") + problem.message
            })
        default: return TemplateProblem(error.localizedDescription)
        }
    }

    // MARK: Pictures

    private func drawing(of entry: LibraryTemplate) -> URL {
        entry.isBuiltIn ? pictures.appendingPathComponent(entry.hash + ".jpg") : entry.folder.deletingLastPathComponent().appendingPathComponent("preview-\(entry.hash).jpg")
    }
    /// Keeps a picture of the first spread of a template that brings none. Nothing is written when the library has another version of it by now.
    public func keep(_ jpeg: Data, of template: LibraryTemplate) {
        guard (try? Self.snapshot(template.folder))?.templateHash == template.hash else { return }
        let file = drawing(of: template)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: file, options: .atomic)
        } catch { return }
        changed()
    }

    /// A template with its files, all of one version.
    public func files(of id: String) async throws -> (template: LibraryTemplate, files: [String: Data])? {
        // The library may get another version between the two readings.
        for _ in 0..<3 {
            guard let entry = await template(id) else { return nil }
            if let problem = entry.unavailable { throw TemplateProblem(problem) }
            if let snapshot = try? Self.snapshot(entry.folder), snapshot.templateHash == entry.hash { return (entry, snapshot.files) }
        }
        throw TemplateProblem("The template changed in the library just now. Try again.")
    }

    // MARK: Making a book

    /// What a new book of this template begins with. Read at once, so that all of it is of one version, also when the library gets another meanwhile. `hash`: only of this version, as for one
    /// whose sites were looked up before. `template` and `source` are of the version that was read.
    public func book(from id: String, hash wanted: String? = nil, title: String, withOpeningSpreads: Bool) async throws
        -> (template: LibraryTemplate, source: TemplateSnapshot, documents: [String: Data], files: [String: Data]) {
        guard let entry = await template(id) else { throw TemplateProblem("This template is no longer in the library.") }
        if let problem = entry.unavailable { throw TemplateProblem(problem) }
        let snapshot = try Self.snapshot(entry.folder)
        guard let hash = snapshot.templateHash, hash == entry.hash, wanted == nil || wanted == hash else { throw TemplateProblem("The template changed in the library just now. Try again.") }
        let declared = try await declared(by: snapshot, hash)
        var files = snapshot.files
        // The book works without it.
        if let sdk = try? sdk?.files(for: snapshot.files) { files.merge(sdk) { own, _ in own } }
        return (entry, snapshot, NewBookDocuments.of(declared, hash: hash, title: title, withOpeningSpreads: withOpeningSpreads), Dictionary(uniqueKeysWithValues: files.map { ("template/" + $0.key, $0.value) }))
    }

    // MARK: Importing

    /// Takes a template from a folder or a file into the library, in place of the one with its ID. `asks` hears what that would do, unless it would do nothing, and says whether it is to be done:
    /// the user sees there what the template brings along, and that it would replace a later one. The one it replaces goes to the Trash.
    public func add(_ source: URL, asks: @Sendable (TemplateImport) async -> Bool) async -> ImportResult {
        var name: String?, id: String?
        func result(_ status: ImportResult.Status) -> ImportResult { ImportResult(source: source, status: status, id: id, name: name) }
        do {
            let snapshot: TemplateSnapshot
            if TemplateArchive.isArchive(source) {
                guard let data = try? Data(contentsOf: source) else { throw TemplateProblem("The template file could not be read.") }
                snapshot = TemplateSnapshot(files: try TemplateArchive.files(in: data))
            } else { snapshot = try Self.snapshot(source) }
            guard let hash = snapshot.templateHash else { throw TemplateProblem("The template cannot be read.") }
            let declared = try await declared(by: snapshot, hash)
            guard !declared.template.id.isEmpty else { throw TemplateProblem("The template did not report its ID.") }
            let template = LibraryTemplate(declared, id: declared.template.id, hash: hash, folder: source, files: snapshot.files, isBuiltIn: false, importedFrom: source.path)
            (id, name) = (template.id, template.label + (template.version.isEmpty ? "" : " " + template.version))
            // Asked again when the library has changed while the user was asked.
            while true {
                let current = await replaced(by: template.id), kind: TemplateImport.Kind
                if let current {
                    if current.hash == hash { return result(.unchanged) }
                    // Nobody can say which version that is: it may be a later one.
                    if current.unavailable != nil { kind = .changed } else { switch compareVersions(template.version, current.version) {
                    case .orderedDescending: kind = .newer
                    case .orderedSame: kind = .changed
                    case .orderedAscending: kind = .older
                    } }
                } else { kind = .new }
                guard await asks(TemplateImport(kind: kind, template: template, current: current)) else { return result(.cancelled) }
                let now = await replaced(by: template.id)
                guard now?.hash == current?.hash, now?.isBuiltIn == current?.isBuiltIn else { continue }
                try put(snapshot, declared, hash, from: source, over: now.flatMap { $0.isBuiltIn ? nil : $0.folder.deletingLastPathComponent() })
                changed()
                return result(now?.isBuiltIn == false ? .replaced : .imported)
            }
        } catch { return result(.failed(Self.problem(error))) }
    }

    static let staging = ".staging-", replaced = ".replaced-", discarded = ".trash-"
    /// `current`: the folder of the one with this ID, if there is one. Whether an import has been cut off here is for `tidy` to see.
    func put(_ snapshot: TemplateSnapshot, _ declared: DeclaredTemplate, _ hash: String, from source: URL?, over current: URL?) throws {
        let files = FileManager.default, staged = root.appendingPathComponent(Self.staging + UUID().uuidString.lowercased(), isDirectory: true)
        defer { try? files.removeItem(at: staged) }
        for (path, bytes) in snapshot.files {
            let file = staged.appendingPathComponent("template/" + path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file, options: .withoutOverwriting)
        }
        var note = Record(["schema": .number(1), "capabilities": .text(ExactString("native@" + version)), "hash": .text(ExactString(hash)), "importedAt": .text(ExactString(LibraryTime.text(Date()))),
                           "importedFrom": source.map { .text(ExactString($0.path)) }, "info": .record(declared.info)])
        if let picture = TemplatePicture.path(declared.template.preview, in: snapshot.files) { note.set("image", .text(ExactString(picture))) }
        try Data(JSONText.file(note)).write(to: staged.appendingPathComponent("library.json"))
        let target = root.appendingPathComponent(declared.template.id, isDirectory: true), place = current ?? target
        guard (try? place.checkResourceIsReachable()) == true else { return try files.moveItem(at: staged, to: target) }
        // Aside first, so that nothing of the two is ever mixed.
        let old = root.appendingPathComponent(Self.replaced + UUID().uuidString.lowercased(), isDirectory: true)
        try files.moveItem(at: place, to: old)
        do { try files.moveItem(at: staged, to: target) } catch {
            try? files.moveItem(at: old, to: place)
            throw error
        }
        do { try discard(old) } catch {
            // The user was told that they would find it there. If this fails too, `tidy` sees to it.
            try files.moveItem(at: target, to: staged)
            try files.moveItem(at: old, to: place)
            throw TemplateProblem("The version in the library could not be moved to the Trash, so it was kept. " + error.localizedDescription)
        }
    }

    /// Moves a folder of the library to the Trash under a name that the user finds there: the Finder hides one that begins with a dot, and an ID says no version. If the Trash does not take it, it is where it was.
    func discard(_ folder: URL) throws {
        let info = Note(of: folder)?.info, id = folder.lastPathComponent
        let words = [info?.label ?? info?.id, info?.version].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        let plain = words.prefix(80).map { (one: Character) -> Character in "/:\\".contains(one) || one.isNewline ? "-" : one }
        var name = String(plain.drop { $0 == "." || $0 == " " })
        if name.isEmpty { name = id.hasPrefix(".") ? "Template" : id }
        // In a folder of its own: beside the others it would be one of them if the app ends now.
        let files = FileManager.default, outer = root.appendingPathComponent(Self.discarded + UUID().uuidString.lowercased(), isDirectory: true), named = outer.appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: outer, withIntermediateDirectories: false)
        // Only if it is empty.
        defer { rmdir(outer.path) }
        try files.moveItem(at: folder, to: named)
        do { try trash(named) } catch {
            try files.moveItem(at: named, to: folder)
            throw error
        }
    }

    /// What an import that was cut off has left: one that was moved aside comes back unless its successor is there, and then goes to the Trash; a copy that never got its name is removed.
    func tidy() {
        guard !isTidy else { return }
        isTidy = true
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(Self.staging) || name.hasPrefix(Self.replaced) || name.hasPrefix(Self.discarded) || name.hasPrefix(".unpack-") {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            guard lstat(folder.path, &info) == 0 else { continue }
            // When it got this name, which its own date does not say.
            guard Date().timeIntervalSince1970 - Double(info.st_ctimespec.tv_sec) >= patience else {
                isTidy = false
                continue
            }
            if name.hasPrefix(Self.discarded) {
                // It was on its way.
                for one in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] { try? trash(folder.appendingPathComponent(one, isDirectory: true)) }
                rmdir(folder.path)
                continue
            }
            guard name.hasPrefix(Self.replaced) else {
                try? files.removeItem(at: folder)
                continue
            }
            guard let id = idBeforeItWasReplaced(folder) else { continue }
            let place = root.appendingPathComponent(id, isDirectory: true)
            if (try? place.checkResourceIsReachable()) == true { try? discard(folder) } else if (try? files.moveItem(at: folder, to: place)) != nil { changed() }
        }
    }
    func idBeforeItWasReplaced(_ folder: URL) -> String? {
        guard let id = Note(of: folder)?.info?.id, !id.isEmpty, !id.contains("/"), !id.hasPrefix(".") else { return nil }
        return id
    }

    // MARK: Exporting and removing

    /// Writes a template to a file that can be imported on another Mac.
    public func export(_ id: String, to file: URL) async throws {
        guard let entry = await template(id) else { throw TemplateProblem("This template is no longer in the library.") }
        var files = try Self.snapshot(entry.folder).files
        if let sdk { files.merge(try sdk.files(for: files)) { own, _ in own } }
        try TemplateArchive.data(of: files).write(to: file, options: .atomic)
    }

    /// Moves an imported template to the Trash; one of the app that it had replaced is there again.
    public func remove(_ id: String) async throws {
        guard let entry = await template(id) else { throw TemplateProblem("This template is no longer in the library.") }
        guard !entry.isBuiltIn else { throw TemplateProblem("Built-in templates cannot be removed.") }
        try discard(entry.folder.deletingLastPathComponent())
        changed()
    }
}
