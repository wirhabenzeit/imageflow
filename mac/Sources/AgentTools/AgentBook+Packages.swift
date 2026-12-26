import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowTemplateCompiler

/// `rebuild_dependencies`
extension AgentBook {
    /// npm may take longer than a call may: then the next one waits for the same. `limit` is that of desktop/document-session.ts.
    public func rebuildPackages(_ asked: RebuildDependenciesArguments, limit: Duration = .seconds(100)) async throws -> RebuildDependenciesResult {
        let book = await session.current.snapshot
        guard book.bookID != nil else { throw AgentFailure.readOnly }
        let build: PackageBuild?
        do { build = try await first(within: limit) { [window] in try await window.rebuildPackages() } } catch let failure as TemplatePackagesFailure {
            switch failure {
            case .unavailable(let message): throw AgentFailure("NPM_UNAVAILABLE", message)
            case .failed(let message): throw AgentFailure("NPM_FAILED", message)
            case .invalid(let message): throw AgentFailure("PACKAGE_INVALID", message)
            }
        } catch BookError.closed { throw AgentFailure.closed } catch let error where !(error is AgentFailure) && !(error is CancellationError) {
            throw AgentFailure("AUTHORING_FAILED", error.localizedDescription)
        }
        guard let build else {
            return RebuildDependenciesResult(state: .installing, project: asked.project, notice: "npm is still installing the template packages. Call rebuild_dependencies again to wait for it.")
        }
        var isFolder: ObjCBool = false
        let isLeft = FileManager.default.fileExists(atPath: await session.current.snapshot.url(of: "template/node_modules").path, isDirectory: &isFolder) && isFolder.boolValue
        return RebuildDependenciesResult(state: .ready, project: asked.project, packages: AgentMap(build.packages.sorted { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }.map { ($0.key, $0.value) }),
                                         imports: build.imports, untyped: build.untyped, reused: build.isReused, lockfileUpdated: build.lockfile != nil, leftoverNodeModules: isLeft,
                                         notice: "Saved the bundle in template/vendor/" + (build.unwritten.isEmpty ? " and refreshed generated authoring types and agent references" : "")
                                             + "; the book renders it now. Run check_book." + build.unwritten.map { " " + $0 }.joined()
                                             + (isLeft ? " template/node_modules is no longer used; ask the user before deleting it." : ""))
    }

    /// nil when it is not done by then. `work` goes on: it is not this call's alone.
    private func first<Answer: Sendable>(within limit: Duration, _ work: @escaping @Sendable () async throws -> Answer) async throws -> Answer? {
        let (answers, mailbox) = AsyncThrowingStream<Answer?, any Error>.makeStream()
        Task { do { mailbox.yield(try await work()) } catch { mailbox.finish(throwing: error) } }
        let clock = Task { try await Task.sleep(for: limit); mailbox.yield(nil) }
        defer { clock.cancel() }
        for try await answer in answers { return answer }
        // The caller has gone.
        throw CancellationError()
    }
}
