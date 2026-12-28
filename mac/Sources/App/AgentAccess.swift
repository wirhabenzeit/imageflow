import AppKit
import ImageFlowAgentLink
import ImageFlowAgentTools
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookDocument
import ImageFlowOpenBook
import ImageFlowSyncSetup

/// Whether agents may use the open books, and what they get. While it is on, the app listens for its helper (Contents/Helpers/imageflow-mcp), which agents start.
@MainActor
final class AgentAccess {
    /// Of this app only: the Electron app has a switch of its own in settings.json, and both may be in use for now.
    private let settings: NativeSettings
    private let connectionFile: String
    private let controller: BookDocumentController
    private let templates: () -> AppTemplates
    private var listener: AgentListener?

    private(set) var isOn = false
    private(set) var clients: [AgentClient] = []
    /// Why it is on and yet no agent can connect.
    private(set) var problem: String?
    private var listeners: [() -> Void] = []
    func onChange(_ body: @escaping () -> Void) { listeners.append(body) }
    private func changed() { for body in listeners { body() } }

    init(_ userData: URL, _ controller: BookDocumentController, templates: @escaping () -> AppTemplates) {
        settings = NativeSettings.ofApp(userData)
        // Where agents that were connected to the Electron app look, too.
        connectionFile = userData.appendingPathComponent("mcp-connection.json").path
        (self.controller, self.templates) = (controller, templates)
    }

    /// As the user left it. Off until turned on.
    func start() {
        isOn = settings.agentAccess
        if isOn { listen() }
        changed()
    }
    /// Turning it on while it cannot listen tries again. Throws when the choice cannot be kept: then it is not turned on, but off it is, whatever happens.
    func set(_ on: Bool) throws {
        guard !on else {
            try settings.set(agentAccess: true)
            isOn = true
            listen()
            return changed()
        }
        stop()
        isOn = false
        changed()
        do { try settings.set(agentAccess: false) } catch {
            throw EditorError("Agent access is off, but ImageFlow could not save that. It may be on again the next time ImageFlow opens. " + error.localizedDescription)
        }
    }
    /// Closes the connections and removes the connection file.
    func stop() {
        listener?.stop()
        (listener, clients, problem) = (nil, [], nil)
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
            }, answer: { [weak self] call, client in
                guard let self else { throw LinkError("CONNECTION_CLOSED", "ImageFlow is quitting.") }
                return try await self.answer(call, AgentCaller(name: client.name, session: client.session))
            })
        } catch { problem = error.localizedDescription }
    }
    private func show(_ clients: [AgentClient]) {
        // It may have been turned off since.
        guard listener != nil else { return }
        self.clients = clients
        changed()
    }

    // MARK: Tools

    private func answer(_ call: AgentCall, _ caller: AgentCaller) async throws -> AgentValue {
        do {
            switch call {
            case .listBooks: return try await AgentValue(encoding: listBooks(for: caller))
            case .applyBookChanges(let request): return try await editing(request.project, request.dryRun ? nil : caller) { try await AgentValue(encoding: $0.apply(request, by: caller)) }
            case .listBookCheckpoints(let request): return try await AgentValue(encoding: book(request.project).checkpoints(request))
            case .getAuthoringContext(let request): return try await AgentValue(encoding: book(request.project).context(request, by: caller))
            case .checkBook(let request): return try await AgentValue(encoding: book(request.project).check(request, by: caller))
            case .rebuildDependencies(let request): return try await AgentValue(encoding: book(request.project).rebuildPackages(request))
            case .inspectBook(let request):
                let document = try document(request.project)
                return try await AgentValue(encoding: document.agent.inspect(request, by: caller, sync: document.agentSync))
            case .importSources(let request): return try await editing(request.project, caller) { try await AgentValue(encoding: $0.importSources(request, by: caller)) }
            case .renameSource(let request): return try await editing(request.project, caller) { try await AgentValue(encoding: $0.renameSource(request, by: caller)) }
            case .resolveSyncConflicts(let request): return try await AgentValue(encoding: resolve(request, caller))
            case .listLibraryTemplates: return try await AgentValue(encoding: library.list())
            case .readLibraryTemplate(let request): return try await AgentValue(encoding: library.read(request, book: request.project.map { try folder($0) }))
            case .saveTemplateToLibrary(let request): return try await AgentValue(encoding: library.save(request, book: folder(request.project)))
            }
        } catch let failure as AgentFailure { return failure.result }
    }
    private var library: LibraryTools { LibraryTools(templates().library, templates().trust) { BookSites.isOwn($0) } }
    private func folder(_ handle: String) throws -> URL {
        guard let folder = try document(handle).fileURL else { throw AgentFailure.closed }
        return folder
    }
    private func document(_ handle: String) throws -> BookDocument {
        guard let document = controller.books.first(where: { $0.agentHandle == handle && $0.closing == nil }) else { throw AgentFailure.closed }
        return document
    }
    private func book(_ handle: String) throws -> AgentBook { try document(handle).agent }
    /// Changes of an agent are sent soon after it has made them, not once the user has been idle.
    /// `caller`: nil for a dry run.
    private func editing(_ handle: String, _ caller: AgentCaller?, _ edit: (AgentBook) async throws -> AgentValue) async throws -> AgentValue {
        let document = try document(handle), sync = caller == nil ? nil : document.agentSync
        let notice = await sync?.noticeForWrite(), answer = try await edit(document.agent)
        document.sync?.agentFinished()
        guard let sync, let caller, let notice else { return answer }
        return await sync.told(notice, in: answer, to: caller)
    }

    private func resolve(_ request: ResolveSyncConflictsArguments, _ caller: AgentCaller) async throws -> ResolveSyncConflictsResult {
        let document = try document(request.project)
        // For a moment while the book opens.
        guard let sync = document.agentSync else { throw AgentFailure("SYNC_UNAVAILABLE", "This book is still being opened. Try again.") }
        return try await sync.resolve(request, by: caller)
    }

    private func listBooks(for caller: AgentCaller) async -> ListBooksResult {
        var projects: [ListBooksResult.Project] = [], shown: [(AgentSync, AgentSync.State)] = []
        for document in controller.books where document.closing == nil {
            let state = await document.session.current, snapshot = state.snapshot
            // Neither on the main thread: they read the whole book.
            let revision = await document.agent.revision(of: snapshot)
            let title = await Task.detached { (try? JSONParser.parse(snapshot.project))?.object?.string("title") ?? snapshot.folder.deletingPathExtension().lastPathComponent }.value
            guard document.closing == nil else { continue }
            let history = AgentHistory(undo: state.history.undo, redo: state.history.redo)
            // Missing for a book that does not sync here.
            var sync: AgentMap<AgentValue> = [:]
            if let agentSync = document.agentSync, let state = await agentSync.state() {
                sync = ["sync": state.value]
                shown.append((agentSync, state))
            }
            projects.append(ListBooksResult.Project(project: document.agentHandle, title: title, folder: snapshot.folder.path, writable: snapshot.bookID != nil, revision: revision, history: history, more: sync))
        }
        for (sync, state) in shown { await sync.wasShown(state, to: caller) }
        return ListBooksResult(projects: projects, scope: "The books that are open in ImageFlow. Handles expire when a book is closed or reopened.")
    }
}

/// What the status bars of all books show of the agents.
@MainActor
enum AgentsAtWork {
    static var shown: [String]? {
        guard let agents = (NSApp.delegate as? DocumentAppDelegate)?.agents, agents.isOn, agents.problem == nil else { return nil }
        return Set(agents.clients.map(\.name)).sorted()
    }
}
