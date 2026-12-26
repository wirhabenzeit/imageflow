import Foundation
import ImageFlowBookCore
import ImageFlowTemplateCompiler

/// The imported templates of this Mac, for sync. What is missing here is removed on the other Macs, too, so it has to be told from what could only not be read.
struct LibraryStock: Sendable {
    /// The hashes of the files, by the IDs of the templates.
    var templates: [String: String] = [:]
    /// Those that nothing is known about just now, and why, for the user; nil for one that is only being replaced, or was when the app ended.
    var unclear: [String: String?] = [:]
    /// Whether a template that is in neither was removed: not if the whole library is gone, or an import was cut off that does not say of what.
    var tellsRemoved = true
}

extension TemplateLibrary {
    func stock() async throws -> LibraryStock {
        tidy()
        var stock = LibraryStock()
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: root.path) } catch CocoaError.fileReadNoSuchFile {
            stock.tellsRemoved = false
            return stock
        }
        for name in names.sorted() where name.hasPrefix(Self.replaced) {
            // Another app has left it while this one runs. It comes back with one of the next passes.
            isTidy = false
            guard let id = idBeforeItWasReplaced(root.appendingPathComponent(name, isDirectory: true)) else {
                stock.tellsRemoved = false
                continue
            }
            if !names.contains(id) { stock.unclear[id] = .some(nil) }
        }
        for name in names.sorted() where !name.hasPrefix(".") {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), !isFolder.boolValue { continue }
            do {
                let snapshot = try Self.snapshot(folder.appendingPathComponent("template", isDirectory: true))
                guard let hash = snapshot.templateHash else { throw TemplateProblem("Its files cannot be read.") }
                // One that this app cannot load goes to a Mac that can, if the app that imported it says what it is.
                let note = Note(of: folder), id: String
                if let noted = note?.info?.id, note?.hash == hash { id = noted } else { id = try await declared(by: snapshot, hash).template.id }
                guard id == name else {
                    let problem = "Its folder in the library is called “\(name)”, but the template says it is “\(id)”. Import it again to sync it."
                    stock.unclear[name] = problem
                    // A copy beside the template itself says nothing about that one.
                    if !names.contains(id) { stock.unclear[id] = problem }
                    continue
                }
                stock.templates[id] = hash
            } catch { stock.unclear[name] = Self.problem(error).message }
        }
        for id in stock.unclear.keys { stock.templates[id] = nil }
        return stock
    }

    /// The files of an imported template, or nil if it is another one by now, or gone.
    func files(of id: String, _ hash: String) throws -> [String: Data]? {
        guard try present(id) == hash, let snapshot = try? Self.snapshot(files(id)), snapshot.templateHash == hash else { return nil }
        return snapshot.files
    }

    /// Which version the user has here, or nil if this app cannot load it.
    func version(of id: String, _ hash: String) async -> String? {
        guard let files = try? files(of: id, hash) else { return nil }
        return try? await declared(by: TemplateSnapshot(files: files), hash).template.version
    }

    /// Whether two IDs are one for most volumes, and so in a library or a sync folder there.
    static func isSamePlace(_ one: String, _ other: String) -> Bool { one.lowercased() == other.lowercased() }

    /// What a template of another Mac declares. Throws a fault for one that is not what its record says. `id`: of the record, which may have another spelling than the template by now.
    @discardableResult
    func check(_ snapshot: TemplateSnapshot, _ id: String, _ hash: String) async throws -> DeclaredTemplate {
        guard snapshot.templateHash == hash else { throw TemplateProblem("The downloaded template does not match its sync record.") }
        let declared = try await declared(by: snapshot, hash)
        guard TemplateOperation.isTemplateID(id), TemplateOperation.isTemplateID(declared.template.id), Self.isSamePlace(declared.template.id, id) else { throw TemplateProblem("The downloaded template declares a different template. It was not imported.") }
        return declared
    }

    /// Puts a template of another Mac into the library, without any trust. `mine`: the ID that the one here has, if there is one. `expected`: what sync has seen here, nil for nothing; false if it is something else by now, and nothing was changed. What it replaces goes to the
    /// Trash, or stays if the Trash does not take it.
    func take(_ snapshot: TemplateSnapshot, id: String, hash: String, mine: String?, inPlaceOf expected: String?) async throws -> Bool {
        let declared = try await check(snapshot, id, hash), mine = mine ?? declared.template.id
        // Nothing waits from here on, so that no import of the user comes in between.
        let now = try present(mine)
        if now == hash { return true }
        guard now == expected else { return false }
        try put(snapshot, declared, hash, from: nil, over: now == nil ? nil : root.appendingPathComponent(mine, isDirectory: true))
        changed()
        return true
    }

    /// Moves an imported template to the Trash that was removed on another Mac; false if it is another one here by now.
    func removed(_ id: String, _ expected: String) throws -> Bool {
        guard let now = try present(id) else { return true }
        guard now == expected else { return false }
        try discard(root.appendingPathComponent(id, isDirectory: true))
        changed()
        return true
    }

    private func files(_ id: String) -> URL { root.appendingPathComponent(id + "/template", isDirectory: true) }
    /// The hash of the one there is with this ID. Throws where nobody can say, or another template has the place.
    private func present(_ id: String) throws -> String? {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: root.path) } catch CocoaError.fileReadNoSuchFile { return nil }
        guard names.contains(id) else {
            // Most volumes have one place for both. Taking it would remove the other one on every Mac.
            if let other = names.first(where: { $0.caseInsensitiveCompare(id) == .orderedSame }), (try? root.appendingPathComponent(id).checkResourceIsReachable()) == true {
                throw TemplateProblem("The library of this Mac has “\(other)” in its place, whose ID differs only in upper and lower case.")
            }
            return nil
        }
        guard let hash = try Self.snapshot(files(id)).templateHash else { throw TemplateProblem("Its files cannot be read.") }
        return hash
    }
}
