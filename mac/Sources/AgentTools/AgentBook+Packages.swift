import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowConcurrency
import ImageFlowTemplateBundles

/// `rebuild_dependencies`
extension AgentBook {
    /// The app installs nothing: where the packages are missing, the answer is the command that installs them, for the agent to run. Bundling may take longer than a call may: then the
    /// next one waits for the same. `limit` is how long one call waits.
    public func rebuildPackages(_ asked: RebuildDependenciesArguments, limit: Duration = .seconds(100)) async throws -> RebuildDependenciesResult {
        let book = await session.current.snapshot
        guard book.bookID != nil else { throw AgentFailure.readOnly }
        let build: PackageBuild?
        do { build = try await first(within: limit) { [window] in try await window.rebuildPackages() } } catch let failure as TemplatePackagesFailure {
            switch failure {
            case .unavailable(let message): throw AgentFailure("AUTHORING_FAILED", message)
            case .notInstalled(let installation):
                throw AgentFailure("PACKAGES_NOT_INSTALLED", "The packages of template/package.json are not installed outside the book yet, and ImageFlow does not install them. Run this in a shell with Node.js, then call rebuild_dependencies again:\n" + installation.command)
            case .failed(let message): throw AgentFailure("PACKAGES_FAILED", message)
            case .invalid(let message): throw AgentFailure("PACKAGE_INVALID", message)
            }
        } catch BookError.closed { throw AgentFailure.closed } catch BookError.readOnly { throw AgentFailure.readOnly } catch let error where !(error is AgentFailure) && !(error is CancellationError) {
            throw AgentFailure("AUTHORING_FAILED", error.localizedDescription)
        }
        guard let build else {
            return RebuildDependenciesResult(state: .installing, project: asked.project, notice: "The template packages are still being bundled. Call rebuild_dependencies again to wait for it.")
        }
        var isFolder: ObjCBool = false
        let isLeft = FileManager.default.fileExists(atPath: await session.current.snapshot.url(of: "template/node_modules").path, isDirectory: &isFolder) && isFolder.boolValue
        return RebuildDependenciesResult(state: .ready, project: asked.project, packages: AgentMap(build.packages.sorted { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }.map { ($0.key, $0.value) }),
                                         imports: build.imports, untyped: build.untyped, reused: true, lockfileUpdated: build.lockfile != nil, leftoverNodeModules: isLeft,
                                         notice: "Saved the bundle in template/vendor/" + (build.unwritten.isEmpty ? " and refreshed generated authoring types and agent references" : "")
                                             + "; the book renders it now. Run check_book." + build.unwritten.map { " " + $0 }.joined()
                                             + (isLeft ? " template/node_modules is no longer used; ask the user before deleting it." : ""))
    }

    /// nil when it is not done by then. `work` goes on: it is not this call's alone.
    private func first<Answer: Sendable>(within limit: Duration, _ work: @escaping @Sendable () async throws -> Answer) async throws -> Answer? {
        let task = Task { try await work() }, result: Result<Answer, any Error>
        do { result = try await FirstAnswer.answer(within: limit) { await task.result } } catch is NoAnswer { return nil }
        return try result.get()
    }
}
