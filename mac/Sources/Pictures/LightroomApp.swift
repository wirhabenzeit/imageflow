#if os(macOS)
import Foundation

/// Lightroom Classic as a program on this Mac: opening it, and putting the ImageFlow plugin where it loads it from (ADR 0011, section 5), as
/// desktop/lightroom/launch.ts and plugin-install.ts do.
public struct LightroomApp: Sendable {
    static let name = "Adobe Lightroom Classic"
    /// Where its installer puts it, in a folder of applications.
    public static func application(in applications: [URL]) -> URL? {
        applications.map { $0.appendingPathComponent("\(name)/\(name).app", isDirectory: true) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    static let pluginFolder = "ImageFlow.lrplugin"

    /// The plugin this app brings, and Lightroom's folder of plugins, which it loads without asking.
    let bundled: URL, modules: URL
    /// Runs a program with arguments, never through a shell; whether it succeeded.
    let run: @Sendable (_ program: String, _ arguments: [String]) async -> Bool

    /// `resources`: the folder that has the plugin.
    public init(resources: URL) {
        self.init(bundled: resources.appendingPathComponent(Self.pluginFolder, isDirectory: true),
                  modules: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Adobe/Lightroom/Modules", isDirectory: true), run: Self.execute)
    }
    /// For checks: another home, and `run` in place of real programs.
    public init(resources: URL, home: URL, run: @escaping @Sendable (_ program: String, _ arguments: [String]) async -> Bool) {
        self.init(bundled: resources.appendingPathComponent(Self.pluginFolder, isDirectory: true), modules: home.appendingPathComponent("Library/Application Support/Adobe/Lightroom/Modules", isDirectory: true), run: run)
    }
    init(bundled: URL, modules: URL, run: @escaping @Sendable (String, [String]) async -> Bool) { (self.bundled, self.modules, self.run) = (bundled, modules, run) }

    public struct Failure: LocalizedError, Equatable { public let errorDescription: String?; init(_ text: String) { errorDescription = text } }

    /// Opens it, or brings it to the front. The plugin starts with it and connects by itself.
    public func launch() async throws {
        guard await run("/usr/bin/open", ["-a", Self.name]) else {
            throw Failure("Lightroom Classic was not found on this Mac. Open it yourself, with the ImageFlow plugin installed.")
        }
    }
    public func isRunning() async -> Bool { await run("/usr/bin/pgrep", ["-x", Self.name]) }

    @Sendable private static func execute(_ program: String, _ arguments: [String]) async -> Bool {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = arguments
            (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                return continuation.resume(returning: false)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if process.isRunning { process.terminate() } }
        }
    }

    // MARK: The plugin

    public struct PluginStatus: Equatable, Sendable {
        /// `linked`: a development copy, which is left alone. `unknown`: one of the versions cannot be read.
        public enum State: Sendable { case missing, linked, unknown, outdated, newer, current }
        public var state: State
        public var installed: String?
        public var available: String?
        /// Whether installing helps.
        public var canInstall: Bool { available != nil && (state == .missing || state == .outdated || state == .unknown) }
    }

    /// The version that a plugin's Info.lua declares (`VERSION = { major, minor, revision }`).
    static func version(of folder: URL) -> String? {
        guard let info = try? String(contentsOf: folder.appendingPathComponent("Info.lua"), encoding: .utf8),
              let table = info.range(of: #"VERSION\s*=\s*\{[^}]*\}"#, options: .regularExpression).map({ String(info[$0]) }) else { return nil }
        func part(_ name: String) -> Int? {
            table.range(of: #"\b\#(name)\s*=\s*\d{1,6}(?!\d)"#, options: .regularExpression).flatMap { Int(table[$0].split(separator: "=")[1].trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        guard let major = part("major"), let minor = part("minor") else { return nil }
        return "\(major).\(minor).\(part("revision") ?? 0)"
    }

    private var target: URL { modules.appendingPathComponent(Self.pluginFolder, isDirectory: true) }
    private static func kind(_ url: URL) -> mode_t? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    public func pluginStatus() -> PluginStatus {
        let kind = Self.kind(target), available = Self.version(of: bundled), installed = kind == nil ? nil : Self.version(of: target)
        let state: PluginStatus.State
        if kind == nil { state = .missing }
        else if kind == S_IFLNK { state = .linked }
        else if let installed, let available {
            switch installed.compare(available, options: .numeric) {
            case .orderedAscending: state = .outdated
            case .orderedDescending: state = .newer
            case .orderedSame: state = .current
            }
        } else { state = .unknown }
        return PluginStatus(state: state, installed: installed, available: available)
    }

    /// Copies the plugin into Lightroom's folder. An older one is replaced only once the new one is complete, so a copy that fails leaves it as it was.
    /// Returns what to tell the user.
    public func installPlugin() async throws -> String {
        let before = pluginStatus()
        guard before.available != nil else { throw Failure("This copy of ImageFlow has no Lightroom plugin to install.") }
        let kind = Self.kind(target)
        if kind == S_IFLNK { throw Failure("ImageFlow.lrplugin in Lightroom’s Modules folder is a link to another copy. Remove the link to install this version.") }
        if let kind, kind != S_IFDIR { throw Failure("Lightroom’s Modules folder holds a file named ImageFlow.lrplugin. Remove it to install the plugin.") }
        let files = FileManager.default
        try files.createDirectory(at: modules, withIntermediateDirectories: true)
        // Names Lightroom does not load: they do not end in .lrplugin.
        let staging = modules.appendingPathComponent(".imageflow-install-" + UUID().uuidString.lowercased(), isDirectory: true)
        let previous = modules.appendingPathComponent(".imageflow-previous-" + UUID().uuidString.lowercased(), isDirectory: true)
        defer { for folder in [staging, previous] { try? files.removeItem(at: folder) } }
        try files.copyItem(at: bundled, to: staging)
        if kind != nil { try files.moveItem(at: target, to: previous) }
        do { try files.moveItem(at: staging, to: target) } catch {
            if kind != nil { try? files.moveItem(at: previous, to: target) }
            throw error
        }
        let what = (before.installed != nil ? "Updated the ImageFlow plugin to " : "Installed the ImageFlow plugin ") + (pluginStatus().installed ?? "") + "."
        if await isRunning() { return what + " Quit and reopen Lightroom Classic to load it." }
        return what + " It loads the next time you open Lightroom Classic" + (before.installed != nil ? "." : "; if File → Plug-in Manager lists it as disabled, enable it there.")
    }
}
#endif
