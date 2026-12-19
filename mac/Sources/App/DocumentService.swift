import Foundation

/// One JSON line from mac/service/worker.mjs. The first (id 0) carries the editor URL. A null id is a reply the
/// service cannot attribute to a command (worker.mjs answers invalid input with `{"id":null,"error":…}`).
struct ServiceReply: Decodable {
    var id: Int? = nil
    var sheet: Int? = nil
    var url: String? = nil
    /// The name of the session cookie the render origin requires; rides the startup reply with the URL.
    var cookieName: String? = nil
    var error: String? = nil
    /// Render URLs of every sheet at the current revision, at startup and after a sidebar edit.
    var previews: [String]? = nil
    /// The finished sheet's render URL.
    var preview: String? = nil
    var sidebar: SidebarState? = nil
    /// The asset strip's view of the book — every photo and text with usage, ratings and flags. Rides along
    /// every reply that can follow a book change (startup, finish, sidebar, reload) and every explicit
    /// `{"action":"assets","op":"state"}` query; see worker.mjs.
    var assets: AssetState? = nil
    /// The layout picker's view of the sheet a reply names (#535): its choices, its current layout, and the
    /// one render URL that draws every choice's tile in a single page load. Rides the layouts switch reply
    /// and every explicit `{"action":"layouts","op":"state"}` query.
    var layouts: LayoutsState? = nil
    /// The parameter inspector's view of the sheet a reply names (#536): family choices, the layout's and the
    /// book's settings with their conditions, and the values those evaluate against. Rides the inspector
    /// `set` reply and every explicit `{"action":"inspector","op":"state"}` query.
    var inspector: InspectorState? = nil
    /// The book revision after a mutation, when the service reports it.
    var revision: String? = nil
    /// Spread IDs whose rendered output a mutation can have changed (including undo and redo).
    var affectedSpreadIDs: [String]? = nil
    /// What an import or a repair finished with — the notice the Electron status bar shows ("Imported 2 photos…",
    /// "3 assets located.").
    var message: String? = nil
    /// The Lightroom Classic connection a `source` query reports: the open catalog's name and the plugin's
    /// version. Nil while the plugin is not connected.
    var lightroom: LightroomConnection? = nil
    /// The photos selected in Lightroom Classic a `source` `lightroom-selection` query reports.
    var selection: LightroomSelection? = nil
    /// A long job's progress line (`{"id":null,"progress":{…}}`): the print export's stage and count.
    var progress: ServiceProgress? = nil
    /// A print export's start acknowledgement, its finished render (staged PDF and findings) or its commit.
    var export: ExportMessage? = nil
    /// The authoring check's start acknowledgement or its finished report (`{"id":null,"check":{…}}`).
    var check: CheckMessage? = nil
    /// The book's title, cover and print size; rides the startup reply and every `bookInfo` query.
    var book: BookInfo? = nil
    /// The book changed outside the app (worker.mjs, an unrequested line). The one that ends the reload also
    /// carries the new `sidebar`, `previews`, `revision`, `assets` and `book`.
    var changed: BookChangeNotice? = nil
}

/// Where the service is with a book that changed outside the app: loading it, failed to, or (neither) done.
struct BookChangeNotice: Decodable {
    var building: Bool? = nil
    var error: String? = nil
}

/// The plugin connection as the document service reports it: what a "not connected" dialog names.
struct LightroomConnection: Decodable {
    /// The open catalog's name, when the plugin reports one.
    var catalog: String? = nil
    /// The plugin's own version.
    var plugin: String
}

/// The photos selected in Lightroom Classic, as the bridge's selection job answers.
struct LightroomSelection: Decodable {
    struct Photo: Decodable {
        let uuid: String
        var name: String? = nil
    }
    /// The catalog identity the selected photos belong to.
    let catalog: String
    let photos: [Photo]
}

/// Runs the Node document service and exchanges JSON lines with it. Commands are answered in order.
@MainActor
final class DocumentService {
    var onReply: ((ServiceReply) -> Void)?
    var onStop: ((String) -> Void)?

    private let process = Process()
    private let input = Pipe()
    private var stopped = false
    private var reader: Task<Void, Never>?
    private var readHandle: FileHandle?

    init(node: URL, script: URL, directory: URL) {
        process.executableURL = node
        process.arguments = [script.path, directory.appendingPathComponent("edits").path]
    }

    func start() throws {
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        // Reaps the worker when it exits, so `isRunning` stays truthful without waitUntilExit.
        process.terminationHandler = { _ in }
        try process.run()
        readHandle = output.fileHandleForReading
        reader = Task { @MainActor [weak self] in
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    if let reply = try? JSONDecoder().decode(ServiceReply.self, from: Data(line.utf8)) {
                        self?.onReply?(reply)
                    } else {
                        // stdout speaks only JSON, so a line that fails to decode is a failed reply, not a
                        // diagnostic: report it, or the pending command waits for a reply that never comes.
                        fputs(line + "\n", stderr)
                        self?.onReply?(ServiceReply(id: nil, error: "The document service sent an unreadable reply."))
                    }
                }
                self?.onStop?("The document service stopped.")
            } catch {
                self?.onStop?(error.localizedDescription)
            }
        }
    }

    func send(_ command: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: command)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    /// Closing stdin ends the service, which releases a book it edits in place or deletes its disposable copy. A worker that ignores that is
    /// terminated after a grace period, so a hung one cannot outlive the window.
    func stop() {
        guard !stopped else { return }
        stopped = true
        try? input.fileHandleForWriting.close()
        reader?.cancel()
        reader = nil
        try? readHandle?.close()
        readHandle = nil
        guard process.isRunning else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.process.isRunning else { return }
            }
            self?.process.terminate()
        }
    }
}

/// Parts of the URLs the document service hands out.
enum ServiceURL {
    /// The book revision in a render URL (`/render/<revision>?…`).
    static func revision(_ string: String) -> String? {
        guard let url = URL(string: string), let range = url.path.range(of: "/render/") else { return nil }
        return url.path[range.upperBound...].split(separator: "/").first.map(String.init)
    }

    /// The spread ID in a render URL's `spread` query item.
    static func spread(_ string: String) -> String? {
        URLComponents(string: string)?.queryItems?.first { $0.name == "spread" }?.value
    }

    /// The editor session secret in the editor URL's `/s/<secret>/` path.
    static func secret(_ base: URL) -> String? {
        guard let range = base.path.range(of: "/s/") else { return nil }
        return base.path[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
