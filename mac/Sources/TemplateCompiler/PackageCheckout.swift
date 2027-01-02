import CryptoKit
import Foundation
import ImageFlowBookCore
import ImageFlowTemplateBundles

/// Where the packages of a template are installed, outside its book: a folder with the template's `package.json` and lockfile. The app makes the folder and says which command
/// to run in it. It never runs npm, nor a script of a package: whoever works on the template does, in a terminal.
struct PackageCheckout: Sendable {
    /// The folder that is to have `node_modules`.
    let folder: URL
    /// The lockfile npm wrote, if it differs from the template's and belongs back in it.
    let lockfile: Data?
    /// npm's lockfile describes the installation even when it has links relative to this folder and cannot go back into the book.
    private let lockedPackages: Record?
    /// In the app's cache; nil for a folder that somebody chose, which stays as it is.
    private let place: (request: Request, cache: URL)?

    /// How many are kept, those used last.
    static let keep = 4
    /// Packages need no scripts to be bundled, and nobody should run those of strangers for this.
    static let command = "npm install --ignore-scripts --no-audit --no-fund"

    /// What to type for it in a terminal.
    static func command(in folder: URL) -> String { "cd '" + folder.path.replacingOccurrences(of: "'", with: #"'\''"#) + "' && " + command }

    /// The folder in `cache` for these packages. Throws `.notInstalled` when nothing is installed there: then it is ready for the command.
    init(of template: URL, cache: URL) throws {
        let request = try Request(template), folder = cache.appendingPathComponent(request.key + "/" + request.name, isDirectory: true)
        guard request.isInstalled(in: folder) else {
            do { try request.prepare(folder) } catch { throw TemplatePackagesFailure.failed("The folder for the template's packages could not be made. " + error.localizedDescription) }
            throw TemplatePackagesFailure.notInstalled(PackageInstallation(folder: folder, command: Self.command(in: folder)))
        }
        self.init(folder, request, cache: cache)
    }

    /// A folder where the packages of this template were installed, such as a checkout of it, or the template itself.
    init(at chosen: URL, of template: URL) throws {
        let request = try Request(template), name = chosen.lastPathComponent
        guard let there = try? Request(chosen) else { throw TemplatePackagesFailure.invalid("The folder “\(name)” has no package.json that can be read. Choose the one that npm install was run in.") }
        guard request.asks(forThoseOf: there) else {
            throw TemplatePackagesFailure.invalid("The package.json in “\(name)” lists other packages than the template's. Make the two the same, install again, and then rebuild.")
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: chosen.appendingPathComponent("node_modules").path, isDirectory: &isFolder), isFolder.boolValue else {
            throw TemplatePackagesFailure.notInstalled(PackageInstallation(folder: chosen, command: Self.command(in: chosen)))
        }
        self.init(chosen, request, cache: nil)
    }

    private init(_ folder: URL, _ request: Request, cache: URL?) {
        self.folder = folder
        place = cache.map { (request, $0) }
        let written = try? Data(contentsOf: folder.appendingPathComponent("package-lock.json"))
        lockfile = request.isLinked || written == request.lockfile ? nil : written
        lockedPackages = (written ?? request.lockfile).flatMap { Record(parsing: $0)?["packages"]?.record }
    }

    /// Changing branches can update both manifests and leave the old node_modules. Check each input at its own path, including nested versions of the same package.
    func checkVersion(_ version: String?, of path: String) throws {
        guard let wanted = lockedPackages?["node_modules/" + path]?.record?.string("version"), wanted != version else { return }
        throw TemplatePackagesFailure.notInstalled(PackageInstallation(folder: folder, command: Self.command(in: folder)))
    }

    /// The bundle is made. Once the template has the lockfile of npm its packages have another key: they are found under that one the next time.
    func keep() {
        guard let (request, cache) = place else { return }
        let files = FileManager.default, old = cache.appendingPathComponent(request.key), new = cache.appendingPathComponent(request.key(lockfile ?? request.lockfile))
        if new != old, rename(old.path, new.path) != 0, request.isInstalled(in: new.appendingPathComponent(request.name)) { try? files.removeItem(at: old) }
        try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: new.path)
        Self.prune(cache, current: new.lastPathComponent)
    }

    /// Leaves the folders used last, and what an app before this one left behind for a day.
    private static func prune(_ cache: URL, current: String) {
        let files = FileManager.default
        var others: [(folder: URL, used: Date)] = []
        for folder in (try? files.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey])) ?? [] {
            guard let info = try? folder.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]), info.isDirectory == true, let used = info.contentModificationDate else { continue }
            if folder.pathExtension == "tmp" { if used.timeIntervalSinceNow < -86_400 { try? files.removeItem(at: folder) } } else if folder.lastPathComponent != current { others.append((folder, used)) }
        }
        for one in others.sorted(by: { $0.used > $1.used }).dropFirst(keep - 1) { try? files.removeItem(at: one.folder) }
    }

    /// The template's packages as they are installed from elsewhere.
    private struct Request: Sendable {
        let package: Data
        let lockfile: Data?
        /// What it asks for: by field and name, as it is written and as it holds from elsewhere.
        private var asked: [String: [String]] = [:]
        /// It has `file:` packages. A lockfile records those relative to the template, which does not hold elsewhere.
        private(set) var isLinked = false
        /// The folder to install in: npm calls the lockfile after it when `package.json` has no name, so it is the name the template's lockfile has.
        let name: String
        var key: String { key(lockfile) }

        init(_ template: URL) throws {
            var info: Record
            do {
                guard let object = try Value(parsing: Data(contentsOf: template.appendingPathComponent("package.json"))).record else { throw CocoaError(.fileReadCorruptFile) }
                info = object
            } catch { throw TemplatePackagesFailure.invalid("template/package.json could not be read: " + error.localizedDescription) }
            for field in ["dependencies", "devDependencies", "optionalDependencies"] {
                guard var entries = info[field]?.record else { continue }
                for (name, spec) in entries.fields {
                    guard let spec = spec.string else { continue }
                    asked[field + " " + name] = [spec]
                    guard spec.hasPrefix("file:") else { continue }
                    let place = "file:" + FilePath.resolve(String(spec.dropFirst(5)), from: template.path)
                    asked[field + " " + name]?.append(place)
                    entries[name] = .string(place)
                    isLinked = true
                }
                info[field] = .record(entries)
            }
            lockfile = try? Data(contentsOf: template.appendingPathComponent("package-lock.json"))
            let locked = lockfile.flatMap { try? Value(parsing: $0).record?.string("name") }
            if info.string("name") != nil { name = "package" } else if let locked, locked.wholeMatch(of: #/(?!\.)[A-Za-z0-9_.\-]{1,100}/#) != nil { name = locked } else { name = template.lastPathComponent }
            package = Data(JSONText.file(info))
        }

        func key(_ lockfile: Data?) -> String {
            var hash = SHA256()
            for part in [package, lockfile ?? Data(), Data(name.utf8)] { hash.update(data: part); hash.update(data: Data([0])) }
            return String(hexadecimal(hash.finalize()).prefix(32))
        }

        /// A linked package may be named from either folder.
        func asks(forThoseOf other: Request) -> Bool {
            asked.count == other.asked.count && asked.allSatisfy { name, specs in other.asked[name].map { !Set(specs).isDisjoint(with: $0) } ?? false }
        }

        /// npm writes this list last, so packages that are still being installed are not there yet. Somebody may have installed others into the folder since.
        func isInstalled(in folder: URL) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent("node_modules/.package-lock.json").path) && (try? Request(folder)).map(asks) ?? false
        }

        /// npm may be at work in it: what is there and right stays.
        func prepare(_ folder: URL) throws {
            let files = FileManager.default
            if let there = try? Request(folder) { if asks(forThoseOf: there) { return } else { try files.removeItem(at: folder) } }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            if let lockfile, !isLinked { try lockfile.write(to: folder.appendingPathComponent("package-lock.json")) }
            try package.write(to: folder.appendingPathComponent("package.json"), options: .atomic)
        }
    }
}

/// `resolve` and `relative` of Node's `path`: by name, without a look at the disk.
enum FilePath {
    private static func parts(_ path: String) -> [String] {
        var parts: [String] = []
        for part in path.split(separator: "/") where part != "." { if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) } }
        return parts
    }
    static func resolve(_ path: String, from folder: String) -> String { "/" + parts(path.hasPrefix("/") ? path : folder + "/" + path).joined(separator: "/") }
    static func relative(_ path: String, to folder: String) -> String {
        let (path, folder) = (parts(path), parts(folder)), common = zip(path, folder).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: folder.count - common) + path[common...]).joined(separator: "/")
    }
}
