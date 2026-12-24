import Foundation
import ImageFlowAgentLink
import ImageFlowAgents
import ImageFlowBookCore
import MCP
import Synchronization

/// The MCP server that an agent starts: it answers `initialize` and `tools/list` by itself, also while the app is closed, and hands calls to the app.
public final class AgentHelper: Sendable {
    private let server: Server, link: AgentLink, transport: ArgumentReader
    private let skills: SkillFolder?
    private let client: ClientName

    /// `contract`: the folder of mcp-catalog.json and mcp-rules.json. `skills`: the folder of the skills that go with the app.
    public init(connectionFile: String, version: String, contract folder: URL, skills: URL?, transport: any Transport, limits: AgentLimits = AgentLimits()) async throws {
        let contract = try AgentContract(resources: folder), client = ClientName()
        let skills = skills.flatMap(SkillFolder.init)
        var capabilities: Server.Capabilities = [.tools(listChanged: true)]
        if skills != nil { capabilities = [.tools(listChanged: true), .resources(listChanged: true)] }
        let server = Server(name: "imageflow", version: version, instructions: contract.instructions, capabilities: capabilities, admissionCheck: { context in
            if let name = context.clientInfo?.name { client.set(name) }
        })
        let link = AgentLink(connectionFile: connectionFile, version: version, tools: ServedTools(contract), limits: limits, onTools: {
            try? await server.notify(ToolListChangedNotification.message())
        }, onConnection: {
            // The app may have been updated since, and its skills with it.
            if await skills?.reload() == true { try? await server.notify(ResourceListChangedNotification.message()) }
        })
        (self.server, self.link, self.transport, self.skills, self.client) = (server, link, ArgumentReader(transport), skills, client)
    }

    /// Serves until the agent closes its end.
    public func run() async throws {
        let (link, transport, client) = (link, transport, client)
        await server.setHandler(for: ListTools.self) { _, _ in
            ListTools.Result(tools: try await link.tools.tools.map { try Self.decoded(Tool.self, .record($0)) })
        }
        await server.setHandler(for: CallTool.self) { call, context in
            let name = context.clientInfo?.name ?? client.name
            let arguments: ImageFlowBookCore.Value
            do { arguments = try transport.arguments(of: call) } catch { return try Self.result(ToolReply(error)) }
            do {
                var tools = await link.tools
                if !tools.has(tools.served(call.name)) {
                    // The app may be newer than this helper.
                    try await link.connect(as: name)
                    tools = await link.tools
                    guard tools.has(tools.served(call.name)) else { throw MCPError.invalidParams("Tool " + call.name + " not found") }
                }
                return try Self.result(ToolReply(try await link.call(call.name, arguments, as: name)))
            } catch let error as MCPError { throw error } catch { return try Self.result(ToolReply(error)) }
        }
        await server.addNotificationHandler(for: InitializedNotification.self) { _ in
            // So that the app shows the agent, and a list that differs is announced before the first call. The app may be closed: every call tries again.
            Task { try? await link.connect(as: client.name) }
        }
        if let skills { await server.serveSkills(from: skills.catalog) }
        try await server.start(transport: transport)
        try await server.waitUntilFinished()
        await link.close()
    }

    private static func result(_ reply: ToolReply) throws -> CallTool.Result {
        var content: [ContentBlock] = [.text(reply.text)]
        if let image = reply.image {
            guard let data = Data(base64Encoded: image.base64) else { return try result(ToolReply(LinkError("INVALID_RESPONSE", "ImageFlow returned an invalid picture."))) }
            content.append(.image(data, mimeType: image.mimeType))
        }
        return CallTool.Result(content: content, structuredContent: try decoded(MCP.Value.self, .record(reply.structured)), isError: reply.isError)
    }
    private static func decoded<T: Decodable>(_ type: T.Type, _ value: ImageFlowBookCore.Value) throws -> T {
        try JSONDecoder().decode(type, from: Data(JSONText.compact(value)))
    }
}

/// How the agent's program called itself.
private final class ClientName: Sendable {
    private let held = Mutex("MCP client")
    var name: String { held.withLock { $0 } }
    func set(_ name: String) { held.withLock { $0 = name } }
}

/// The app's agent skills, served with MCP's Skills extension.
private final class SkillFolder: Sendable {
    let catalog: InMemorySkillCatalog
    private let folder: URL
    init?(_ folder: URL) {
        let packages = Self.read(folder)
        guard !packages.isEmpty else { return nil }
        (self.folder, catalog) = (folder, InMemorySkillCatalog(packages))
    }
    /// Says whether they are others now.
    func reload() async -> Bool {
        let new = Self.read(folder), old = await catalog.skills
        guard !new.isEmpty, new.map(\.files) != old.map(\.files) else { return false }
        await catalog.replaceSkills(with: new)
        return true
    }
    private static func read(_ folder: URL) -> [SkillPackage] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        return names.compactMap { name in
            do { return try SkillPackage(path: name, directory: folder.appendingPathComponent(name)) } catch {
                FileHandle.standardError.write(Data("ImageFlow skills: \(name): \(error.localizedDescription)\n".utf8))
                return nil
            }
        }
    }
}
