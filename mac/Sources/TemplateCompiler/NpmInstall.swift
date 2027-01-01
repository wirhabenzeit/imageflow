#if os(macOS)
import CryptoKit
import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency

/// The npm on this Mac, which the app does not ship, and a PATH under which it finds its node.
struct Npm: Equatable, Sendable {
    var command: URL
    var path: String

    /// Where it is looked for: as `findNpm` in desktop/dependency-install.ts does, but without an interactive shell. What the user's `.zshrc` does would be done in the
    /// name of this app, whose permissions macOS then asks for, and may wait for an answer. nvm and fnm are mostly set up there, so their folders are looked in directly.
    struct Search: Sendable {
        var environment = ProcessInfo.processInfo.environment
        var common = Search.usual(home: NSHomeDirectory(), environment: ProcessInfo.processInfo.environment)
        var shellTimeLimit = 8.0

        /// Blocks: the user's shell, which is asked last, may take seconds to start.
        func find() -> Npm? {
            look(in: environment["PATH"] ?? "") ?? look(in: common.joined(separator: ":")) ?? look(in: shellPath())
        }

        /// Version managers come first, as they do in a terminal: whoever has one uses it.
        static func usual(home: String, environment: [String: String]) -> [String] {
            func folder(_ variable: String) -> [String] { environment[variable].flatMap { $0.hasPrefix("/") ? [$0] : nil } ?? [] }
            let nvm = (folder("NVM_DIR") + [home + "/.nvm"]).compactMap(nvmDefault)
            let fnm = (folder("FNM_DIR") + [home + "/.local/share/fnm", home + "/Library/Application Support/fnm", home + "/.fnm"]).map { $0 + "/aliases/default/bin" }
            return nvm + fnm + [home + "/.volta/bin", home + "/.local/share/mise/shims", home + "/.asdf/shims", "/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", "/usr/bin"]
        }
        /// The Node that nvm gives a new terminal, or else its newest.
        private static func nvmDefault(_ nvm: String) -> String? {
            let versions = ((try? FileManager.default.contentsOfDirectory(atPath: nvm + "/versions/node")) ?? [])
                .filter { FileManager.default.isExecutableFile(atPath: nvm + "/versions/node/" + $0 + "/bin/npm") }.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
            // An alias may name another one: default → lts/* → lts/krypton → v24.13.1.
            var name = "default"
            for _ in 0..<8 {
                guard let next = try? String(contentsOfFile: nvm + "/alias/" + name, encoding: .utf8) else { break }
                name = next.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let wanted = name.hasPrefix("v") ? name : "v" + name
            return (versions.last { $0 == wanted || $0.hasPrefix(wanted + ".") } ?? versions.last).map { nvm + "/versions/node/" + $0 + "/bin" }
        }
        private func look(in path: String) -> Npm? {
            path.split(separator: ":").map { $0 + "/npm" }.first { FileManager.default.isExecutableFile(atPath: $0) }.map { Npm(command: URL(fileURLWithPath: $0), path: path) }
        }
        /// Apps opened from the Finder get a minimal PATH; the user's login shell may know of a place that is not a usual one.
        private func shellPath() -> String {
            let shell = environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh", mark = "__IMAGEFLOW_PATH__"
            let program = ExternalProgram(executable: URL(fileURLWithPath: shell), arguments: ["-lc", #"printf "\n\#(mark)%s\#(mark)" "$PATH""#],
                                          environment: environment, timeLimit: shellTimeLimit)
            // What the user's own startup files print comes before.
            let parts = ((try? program.run())?.printed).map { String(decoding: $0, as: UTF8.self).components(separatedBy: mark) } ?? []
            return parts.count > 2 ? parts[1] : ""
        }
    }
}

/// Installs the packages of templates outside their books, as `installTemplateDependencies` in desktop/dependency-install.ts does: into a folder of the app's
/// cache for each `package.json` and lockfile. Install scripts do not run. One installation of the same packages at a time; it goes on when whoever asked
/// has closed the book.
actor NpmInstaller {
    struct Installation: Equatable, Sendable {
        /// The folder with `node_modules`.
        var folder: URL
        var isReused: Bool
        /// The lockfile npm wrote, if it differs from the template's and belongs back in it.
        var lockfile: Data?
    }
    static let shared = NpmInstaller()

    private let search: Npm.Search
    private let timeLimit: Double
    /// How many installations are kept, those used last.
    private let keep: Int
    private var npm: Npm?
    private var running: [String: Task<Installation, any Error>] = [:]

    init(search: Npm.Search = .init(), timeLimit: Double = 15 * 60, keep: Int = 4) { (self.search, self.timeLimit, self.keep) = (search, timeLimit, keep) }

    static let arguments = ["install", "--ignore-scripts", "--no-audit", "--no-fund", "--loglevel=error"]
    private static let settings = ["npm_config_update_notifier": "false", "npm_config_fund": "false", "npm_config_audit": "false"]
    fileprivate static let mark = "node_modules/.imageflow-installed"

    func install(_ template: URL, cache: URL) async throws -> Installation {
        let request = try Request(template), folder = cache.appendingPathComponent(request.key), files = FileManager.default
        if files.fileExists(atPath: folder.appendingPathComponent(request.name + "/" + Self.mark).path) {
            try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
            return Installation(folder: folder.appendingPathComponent(request.name), isReused: true)
        }
        if let task = running[request.key] { return try await task.value }
        let task = Task { try await run(request, cache) }
        running[request.key] = task
        defer { running[request.key] = nil }
        return try await task.value
    }

    /// Looked for until it is found, then remembered.
    private func found() async -> Npm? {
        if npm == nil { npm = await offMain { [search] in search.find() } }
        return npm
    }

    private func run(_ request: Request, _ cache: URL) async throws -> Installation {
        guard let npm = await found() else {
            throw TemplatePackagesFailure.unavailable("ImageFlow uses npm to install template packages, and none was found on this Mac. "
                + "Install Node.js (which includes npm), for example from nodejs.org or with Homebrew, then try again.")
        }
        let program = ExternalProgram(executable: npm.command, arguments: Self.arguments,
                                      environment: search.environment.merging(Self.settings) { $1 }.merging(["PATH": npm.path]) { $1 }, reading: .errors, keep: 4000,
                                      timeLimit: timeLimit, signal: SIGTERM)
        return try await offMain { [keep] in try request.install(program, cache, keep: keep) }
    }

    /// The template's packages as they are installed from elsewhere.
    private struct Request: Sendable {
        let package: Data
        let lockfile: Data?
        /// It has `file:` packages. A lockfile records those relative to the template, which does not hold elsewhere.
        let isLinked: Bool
        /// The folder to install in: npm calls the lockfile after it when `package.json` has no name, so it is the name the template's lockfile has.
        let name: String
        var key: String { key(lockfile) }

        init(_ template: URL) throws {
            var info: Record
            do {
                guard let object = try Value(parsing: Data(contentsOf: template.appendingPathComponent("package.json"))).record else { throw CocoaError(.fileReadCorruptFile) }
                info = object
            } catch { throw TemplatePackagesFailure.invalid("template/package.json could not be read: " + error.localizedDescription) }
            var isLinked = false
            for field in ["dependencies", "devDependencies", "optionalDependencies"] {
                guard var entries = info[field]?.record else { continue }
                for (name, spec) in entries.fields {
                    guard let spec = spec.string, spec.hasPrefix("file:") else { continue }
                    entries[name] = .string("file:" + FilePath.resolve(String(spec.dropFirst(5)), from: template.path))
                    isLinked = true
                }
                info[field] = .record(entries)
            }
            lockfile = try? Data(contentsOf: template.appendingPathComponent("package-lock.json"))
            let locked = lockfile.flatMap { try? Value(parsing: $0).record?.string("name") }
            if info.string("name") != nil { name = "package" } else if let locked, locked.wholeMatch(of: #/(?!\.)[A-Za-z0-9_.\-]{1,100}/#) != nil { name = locked } else { name = template.lastPathComponent }
            (package, self.isLinked) = (Data(JSONText.file(info)), isLinked)
        }

        private func key(_ lockfile: Data?) -> String {
            var hash = SHA256()
            for part in [package, lockfile ?? Data(), Data(name.utf8)] { hash.update(data: part); hash.update(data: Data([0])) }
            return String(hexadecimal(hash.finalize()).prefix(32))
        }

        func install(_ npm: ExternalProgram, _ cache: URL, keep: Int) throws -> Installation {
            let files = FileManager.default, staging = cache.appendingPathComponent(key + "." + UUID().uuidString.prefix(8).lowercased() + ".tmp"), work = staging.appendingPathComponent(name)
            defer { try? files.removeItem(at: staging) }
            do {
                try files.createDirectory(at: work, withIntermediateDirectories: true)
                try package.write(to: work.appendingPathComponent("package.json"))
                if let lockfile, !isLinked { try lockfile.write(to: work.appendingPathComponent("package-lock.json")) }
            } catch { throw TemplatePackagesFailure.failed("The template's packages could not be installed. " + error.localizedDescription) }
            var npm = npm
            npm.folder = work
            let ending: ExternalProgram.Ending
            do { ending = try npm.run() } catch { throw TemplatePackagesFailure.failed("npm could not start: " + error.localizedDescription) }
            guard ending.status == 0, !ending.isSignal, !ending.isTimedOut else { throw TemplatePackagesFailure.failed(Self.words(ending)) }
            do {
                try files.createDirectory(at: work.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
                try Data((Date().formatted(.iso8601) + "\n").utf8).write(to: work.appendingPathComponent(NpmInstaller.mark))
                let written = isLinked ? nil : try? Data(contentsOf: work.appendingPathComponent("package-lock.json"))
                let new = written == lockfile ? nil : written
                // Under the key the template has once its lockfile is the new one, so the next rebuild finds it.
                let target = cache.appendingPathComponent(new.map(key) ?? key)
                // Another process of the app may have been first.
                if rename(staging.path, target.path) != 0, !files.fileExists(atPath: target.appendingPathComponent(name + "/" + NpmInstaller.mark).path) { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                Self.prune(cache, keep: keep, current: target.lastPathComponent)
                return Installation(folder: target.appendingPathComponent(name), isReused: false, lockfile: new)
            } catch { throw TemplatePackagesFailure.failed("The installed packages could not be kept. " + error.localizedDescription) }
        }

        private static func words(_ ending: ExternalProgram.Ending) -> String {
            let lines = String(decoding: ending.printed, as: UTF8.self).components(separatedBy: "\n")
            let errors = lines.filter { $0.firstMatch(of: #/(?i)\berr(or)?!?\b/#) != nil }.suffix(6)
            let detail = errors.isEmpty ? lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").suffix(6) : errors
            let how = ending.isSignal ? [SIGTERM: "SIGTERM", SIGKILL: "SIGKILL"][ending.status] ?? "signal \(ending.status)" : "exit \(ending.status)"
            return "npm install failed (" + how + ")" + (detail.joined().isEmpty ? "." : ":\n" + detail.joined(separator: "\n"))
        }

        /// Leaves the installations used last, and what an app that was ended left behind for a day.
        private static func prune(_ cache: URL, keep: Int, current: String) {
            let files = FileManager.default
            var others: [(folder: URL, used: Date)] = []
            for folder in (try? files.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey])) ?? [] {
                guard let info = try? folder.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]), info.isDirectory == true, let used = info.contentModificationDate else { continue }
                if folder.pathExtension == "tmp" { if used.timeIntervalSinceNow < -86_400 { try? files.removeItem(at: folder) } } else if folder.lastPathComponent != current { others.append((folder, used)) }
            }
            for one in others.sorted(by: { $0.used > $1.used }).dropFirst(max(0, keep - 1)) { try? files.removeItem(at: one.folder) }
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
#endif
