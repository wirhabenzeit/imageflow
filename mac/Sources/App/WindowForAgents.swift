import Foundation
import ImageFlowAgents
import ImageFlowAgentTools
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowPictures
import ImageFlowTemplateCompiler

/// What the tools of agents ask about a book's window (`AgentBook`).
@MainActor
final class WindowForAgents: AgentWindow {
    private weak var document: BookDocument?
    init(_ document: BookDocument) { self.document = document }

    func state() async -> WindowState {
        guard let document else { return .free }
        // The book is free if all of its windows are.
        for book in document.books { if let state = state(of: book, document) { return state } }
        return .free
    }
    /// nil: nothing is open in it.
    private func state(of book: BookWindowController, _ document: BookDocument) -> WindowState? {
        // First: the user's edits on their way were chosen in the book as it is, also those of an editor that is still open.
        // One whose answer did not reach the page is among them: whether the book has it is not known. The page goes on asking.
        if let change = book.editorBridge.pageUnconfirmed { return .busy("confirming the change “" + change + "”") }
        if book.editorBridge.pageHasEdits || document.editing.running > 0 { return .busy("an edit") }
        if let open = book.editorBridge.pageEditing {
            guard let label = open.label else { return .busy("a drag") }
            return .editing(OpenEditor(label: label, spread: open.spread, page: open.page, field: open.field))
        }
        // A field of the window itself has no sheet to keep: like a focused field of the Electron app it holds back the whole book.
        if let inspector = book.inspector, inspector.uncommittedNotice != nil {
            // Its fields for a setting, for the selected photo and for what is selected in the asset panel.
            let sections = inspector.sections
            return .editing(OpenEditor(label: "Inspector", field: inspector.uncommittedParameter?.field.label ?? sections.photo.uncommittedEdit?.field.label ?? sections.asset.uncommitted?.field.label))
        }
        return nil
    }

    func originals(of book: BookSnapshot) async -> RulesContext {
        var known: [ExactString: PhotoOriginal?] = [:]
        for (id, photo) in await document?.editing.pictures?.details() ?? [:] {
            guard let width = photo.width, let height = photo.height, width > 0, height > 0 else { continue }
            known[ExactString(id)] = PhotoOriginal(width: width, height: height, caption: photo.caption)
        }
        return RulesContext(originals: known)
    }

    func pictures() async -> [String: AgentPicture] {
        guard let pictures = document?.editing.pictures else { return [:] }
        await pictures.firstAnswer()
        let reports = await pictures.reports(), details = await pictures.details()
        return Dictionary(uniqueKeysWithValues: reports.map { id, report in
            (id, AgentPicture(fact: report.fact, file: details[id]?.original, thumbnail: details[id]?.thumbnail, problem: report.problem))
        })
    }

    func looking(at files: [String], as kind: FileSource.Kind, accept: [String], in book: BookSnapshot) async -> FileImport? {
        await document?.editing.pictures?.looking(at: files, as: kind, links: false, isExplicit: false, accept: accept, in: book)
    }

    func looks() async -> Int? { document?.editing.pages.changes }
    func drawing(of book: BookSnapshot, fixture: Data?, template: URL?) async throws -> any DrawnBook {
        guard let document, document.closing == nil else { throw AgentFailure.closed }
        return try await document.editing.pages.drawing(of: book, fixture: fixture, template: template)
    }

    func types(with files: [String: Data]) async -> AgentTypes {
        guard let editing = document?.editing else { return .failed("typescript-unavailable", "The book is closed.") }
        switch await files.isEmpty ? editing.template.types() : editing.template.types(with: files) {
        case .report(let report):
            let found = report.problems.map { problem in
                AgentDiagnostic(code: "typescript-error", stage: .template, severity: .error, message: problem.message,
                                location: problem.path.map { AgentDiagnostic.Location(path: $0, line: problem.line.map(Double.init), column: problem.column.map(Double.init)) },
                                details: ["typescriptCode": AgentValue(.number(Double(problem.code)))])
            }
            return AgentTypes(found, total: report.total, files: AgentTypes.sources(of: await document?.session.current.snapshot, with: files.keys))
        case .failure(let failure): return .failed(failure.code, failure.localizedDescription)
        case .unavailable(let why): return .failed("typescript-unavailable", why)
        }
    }

    func sdk() async -> AuthoringSDK.State? { await document?.editing.template.sdkState() }
    func rebuildPackages() async throws -> PackageBuild {
        guard let document, document.closing == nil else { throw AgentFailure.closed }
        return try await document.editing.template.rebuildPackages()
    }

    func template() async -> AgentTemplate {
        guard let editing = document?.editing else { return .unavailable("The book is closed.") }
        do { return .declared(try await editing.declarations.current()) } catch {
            if let fault = await fault(of: editing) { return .fault(fault) }
            return .unavailable("ImageFlow could not read the template: " + error.localizedDescription)
        }
    }
    func template(with files: [String: Data]) async -> (template: AgentTemplate, bundle: URL?) {
        guard let editing = document?.editing else { return (.unavailable("The book is closed."), nil) }
        switch await editing.template.outcome(with: files) {
        case .bundle(let file):
            do { return (.declared(try await editing.declarations.declarations(of: file)), file) } catch {
                if error is TemplateDeclarationFault || error is TemplateDeclarationsError, let fault = Self.fault(TemplatePages.report(of: error)) { return (.fault(fault), nil) }
                return (.unavailable("ImageFlow could not read the template: " + error.localizedDescription), nil)
            }
        case .fault(let error): return (.fault(Self.fault(error)), nil)
        case .failure(let failure): return (.unavailable("ImageFlow could not compile the template: " + failure.localizedDescription), nil)
        case .unavailable(let why): return (.unavailable(why), nil)
        }
    }

    private func fault(of editing: BookEditing) async -> TemplateFault? {
        if case .fault(let error) = await editing.template.current() { return Self.fault(error) }
        return Self.fault(await editing.declarations.report())
    }
    private static func fault(_ error: TemplateCompileError) -> TemplateFault {
        TemplateFault(isCompileError: true, error.problems.map { problem in
            let place = problem.location.map { AgentDiagnostic.Location(path: $0.path, line: Double($0.line), column: Double($0.column)) }
            return AgentDiagnostic(code: "template-compile-error", stage: .template, severity: .error, message: problem.message, location: place, suggestion: problem.suggestion)
        })
    }
    private static func fault(_ report: CheckReport?) -> TemplateFault? {
        guard let issues = report?.issues else { return nil }
        return TemplateFault(isCompileError: false, issues.map { issue in
            AgentDiagnostic(code: issue.code ?? "template-load-failed", stage: .template, severity: .error, message: issue.message,
                            location: issue.location?.path.map { AgentDiagnostic.Location(path: $0) }, suggestion: issue.suggestion)
        })
    }
}
