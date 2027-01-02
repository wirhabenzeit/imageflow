import AppKit
import ImageFlowAppSupport
import ImageFlowSettings
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import ImageFlowUI
import os

/// `app.log`: how the app starts and quits, step by step, and what went wrong; `sync.log`: how each sync ended and how long it took. Both in ~/Library/Logs/ImageFlow. A check has them in its own home, or none.
/// The same lines are in the system's log, by category, for Console.app and `log stream --predicate 'subsystem == "<bundle ID>"'`. What may name a file of the user is private there.
@MainActor
enum Logs {
    private static var files: (folder: URL, app: LogFile, sync: LogFile)?

    /// main.swift says where they are. Until then, and in a run that is to leave none, nothing is written.
    static func begin(in home: URL) {
        let folder = home.appendingPathComponent("Library/Logs/ImageFlow", isDirectory: true)
        files = (folder, LogFile(folder: folder, name: "app", maximumBytes: 500_000), LogFile(folder: folder, name: "sync", maximumBytes: 2_000_000))
    }

    private static let subsystem = Bundle.main.bundleIdentifier ?? "ch.wirhabenzeit.imageflow"
    private static let appSystem = Logger(subsystem: subsystem, category: "app")
    private static let launchSystem = Logger(subsystem: subsystem, category: "launch")
    private static let syncSystem = Logger(subsystem: subsystem, category: "sync")

    static func app(_ text: String) {
        guard let files else { return }
        files.app.note(text)
        appSystem.notice("\(text, privacy: .private)")
    }
    /// A step of starting or quitting, in `app.log`. It names nothing of the user.
    static func launch(_ text: String) {
        guard let files else { return }
        files.app.note(text)
        launchSystem.notice("\(text, privacy: .public)")
    }
    /// `book`: the start of its ID.
    static func sync(_ kind: String, _ detail: String, book: String? = nil) {
        guard let files else { return }
        let line = kind + " " + (book.map { String($0.prefix(8)) } ?? "-") + " " + detail
        files.sync.note(line)
        syncSystem.notice("\(line, privacy: .public)")
    }
    static func failed(_ what: String, _ error: any Error) {
        tell(what + ": " + error.localizedDescription)
        guard let files else { return }
        let known = error as NSError
        files.app.note(what + ": " + LogFile.words(of: error))
        appSystem.error("\(what, privacy: .public): \(known.domain, privacy: .public) \(known.code) \(known.localizedDescription, privacy: .private)")
    }
    /// For whoever started a development build in a terminal, or as a check, which shows it when it fails. Nobody reads that of a release.
    nonisolated static func tell(_ text: String) {
        #if !IMAGEFLOW_RELEASE
        fputs(text + "\n", stderr)
        #endif
    }
    static func finish() { if let files { for log in [files.app, files.sync] { log.finish() } } }

    /// A step that never ends is the last line of the log.
    static func step<Value>(_ name: String, _ run: () async -> Value) async -> Value {
        let start = ContinuousClock.now
        launch(name + " …")
        let value = await run()
        launch(name + " done in " + seconds(since: start))
        return value
    }
    static func seconds(since start: ContinuousClock.Instant) -> String { (Double((ContinuousClock.now - start) / .milliseconds(1)) / 1000).formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "en_US_POSIX"))) + "s" }

    static func showSync(_ ports: AppPorts) {
        guard let files else { return ports.beep() }
        files.sync.finish()
        if FileManager.default.fileExists(atPath: files.sync.file.path) { return ports.show(files.sync.file) }
        try? FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
        ports.open(files.folder)
    }
}

/// Tells the sync log how the syncs of all books end.
@MainActor
final class SyncLogger {
    private struct Seen { var syncs = 0, began: ContinuousClock.Instant?, state = "" }
    private var seen: [AnyHashable: Seen] = [:]
    /// The IDs of the open books.
    var names: [OpenBookID: String] = [:]

    func note(_ overview: SyncOverview) {
        for (id, status) in overview.open { note(id, status) { self.names[id] } }
        for (folder, status) in overview.closed { note(folder, status) { Self.bookID(in: folder) } }
        for id in seen.keys where !(id.base is OpenBookID) && !(id.base is URL) || (id.base as? OpenBookID).map({ overview.open[$0] == nil }) ?? false || (id.base as? URL).map({ overview.closed[$0] == nil }) ?? false { seen[id] = nil }
    }
    private func note(_ id: AnyHashable, _ status: BookSyncStatus, _ name: () -> String?) {
        var now = seen[id] ?? Seen()
        defer { seen[id] = now }
        if status.isSyncing, now.began == nil { now.began = .now }
        let state = Self.words(of: status)
        guard status.syncs != now.syncs || !status.isSyncing && now.began == nil && state != now.state && status.syncs > 0 else { return }
        let took = now.began.map { " in " + Logs.seconds(since: $0) } ?? ""
        (now.syncs, now.state, now.began) = (status.syncs, state, status.isSyncing ? .now : nil)
        Logs.sync("sync", state + took, book: name())
    }

    private static func words(of status: BookSyncStatus) -> String {
        let left = (status.originalsLeft > 0 ? ", \(status.originalsLeft) originals to send" : "") + (status.previewsLeft > 0 ? ", \(status.previewsLeft) previews missing" : "")
        switch status.state {
        case .unavailable(let reason): return "unavailable (\(reason))"
        case .off(let why): return "off (\(why))"
        case .notYetKnown: return "not known yet"
        case .inSync: return "in sync" + left
        case .waitingForNetwork: return "offline"
        case .signInNeeded: return "sign-in needed"
        case .storageFull: return "storage full"
        case .needsUpdate: return "needs a newer ImageFlow"
        case .question: return "asks which book this is"
        case .convertedElsewhere: return "converted on another Mac"
        case .diverged: return "changed on two Macs"
        case .deleted: return "deleted from sync"
        case .waitingForUser: return "waits for an open edit"
        case .remoteBehind: return "the storage is behind"
        case .stuck: return "partly in place"
        case .templateMissing: return "template missing"
        // What the storage said, which names no book.
        case .failed(let why): return "failed (\(LogFile.oneLine(why).prefix(160)))"
        }
    }
    static func bookID(in folder: URL) -> String? {
        let project = (try? Data(contentsOf: folder.appendingPathComponent("project.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return project?["bookId"] as? String
    }
}

extension NativeSettings {
    /// Those of a launch. In the user's own folder the preferences are in the defaults of this app, by its bundle ID, so a development build has its own. An app that was given a folder
    /// keeps all of it there.
    static func ofApp(_ launch: DocumentLaunch) -> NativeSettings { ofApp(launch.settings, defaults: launch.hasOwnFolder || launch.settings != launch.userData ? nil : .standard) }
    /// What is wrong with the file is in `app.log`.
    static func ofApp(_ folder: URL, defaults: UserDefaults? = nil) -> NativeSettings {
        NativeSettings(userData: folder, defaults: defaults) { problem in
            Logs.tell(problem)
            Task { @MainActor in Logs.app(problem) }
        }
    }
}
