import AppKit
import ImageFlowAgentLink
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookDocument

/// Whether agents may use the open books, and what they get. While it is on, the app listens for its helper (Contents/Helpers/imageflow-mcp), which agents start.
@MainActor
final class AgentAccess {
    /// Of this app only: the Electron app has a switch of its own in settings.json, and both may be in use for now.
    private let settings: URL
    private let connectionFile: String
    private let controller: BookDocumentController
    private var listener: AgentListener?

    private(set) var isOn = false
    private(set) var clients: [AgentClient] = []
    /// Why it is on and yet no agent can connect.
    private(set) var problem: String?
    var onChange: () -> Void = {}

    init(_ userData: URL, _ controller: BookDocumentController) {
        settings = userData.appendingPathComponent("native-settings.json")
        // Where agents that were connected to the Electron app look, too.
        connectionFile = userData.appendingPathComponent("mcp-connection.json").path
        self.controller = controller
    }

    /// As the user left it. Off until turned on.
    func start() {
        isOn = read()["agentAccess"] as? Bool == true
        if isOn { listen() }
        onChange()
    }
    /// Turning it on while it cannot listen tries again. Throws when the choice cannot be kept: then it is not turned on, but off it is, whatever happens.
    func set(_ on: Bool) throws {
        guard !on else {
            try keep(true)
            isOn = true
            listen()
            return onChange()
        }
        stop()
        isOn = false
        onChange()
        do { try keep(false) } catch {
            throw EditorError("Agent access is off, but ImageFlow could not save that. It may be on again the next time ImageFlow opens. " + error.localizedDescription)
        }
    }
    private func keep(_ on: Bool) throws {
        var values = read()
        values["agentAccess"] = on
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]).write(to: settings, options: .atomic)
    }
    /// Closes the connections and removes the connection file.
    func stop() {
        listener?.stop()
        (listener, clients, problem) = (nil, [], nil)
    }
    private func read() -> [String: Any] {
        guard let data = try? Data(contentsOf: settings) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func listen() {
        guard listener == nil else { return }
        problem = nil
        do {
            guard let resources = Bundle.main.resourceURL else { throw EditorError("This copy of the app has no resources.") }
            let contract = try AgentContract(resources: resources.appendingPathComponent("agents"))
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            listener = try AgentListener(connectionFile: connectionFile, contract: contract, version: version, onClients: { [weak self] clients in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(clients) } }
            }, answer: { [weak self] call, _ in
                guard let self else { throw LinkError("CONNECTION_CLOSED", "ImageFlow is quitting.") }
                return try await self.answer(call)
            })
        } catch { problem = error.localizedDescription }
    }
    private func show(_ clients: [AgentClient]) {
        // It may have been turned off since.
        guard listener != nil else { return }
        self.clients = clients
        onChange()
    }

    // MARK: Tools

    private func answer(_ call: AgentCall) async throws -> AgentValue {
        if case .listBooks = call { return try await AgentValue(encoding: listBooks()) }
        throw LinkError("TOOL_NOT_AVAILABLE", "\(call.tool.rawValue) is not available in this version of ImageFlow yet. Only list_books is.")
    }

    private func listBooks() async -> ListBooksResult {
        var projects: [ListBooksResult.Project] = []
        for document in controller.books where document.closing == nil {
            let state = await document.session.current, snapshot = state.snapshot
            // Off the main thread: it hashes the documents.
            let (title, revision) = await Task.detached { () -> (String, String) in
                let title = (try? JSONParser.parse(snapshot.project))?.object?.string("title")
                return (title ?? snapshot.folder.deletingPathExtension().lastPathComponent, snapshot.contents)
            }.value
            guard document.closing == nil else { continue }
            let history = AgentHistory(undo: state.history.undo, redo: state.history.redo)
            // `sync` is missing, as for every book that does not sync: this app cannot yet.
            projects.append(ListBooksResult.Project(project: document.agentHandle, title: title, folder: snapshot.folder.path, writable: snapshot.bookID != nil, revision: revision, history: history))
        }
        return ListBooksResult(projects: projects, scope: "The books that are open in ImageFlow. Handles expire when a book is closed or reopened.")
    }
}
