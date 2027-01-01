import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowTemplateCompiler

/// What the template of a book declares, as far as that is known now.
public enum AgentTemplate: Sendable {
    case declared(DefaultFormatDeclarations)
    case fault(TemplateFault)
    /// Nobody can say, which is not the template's fault. The text is for the agent.
    case unavailable(String)

    /// Its declarations, what is wrong with it, and how the first two checks of a book ended.
    var outcome: (declared: Template?, findings: [AgentDiagnostic], checks: AgentChecks) {
        func checks(_ bundle: AgentCheckOutcome, _ declarations: AgentCheckOutcome) -> AgentChecks {
            AgentChecks(bundle: bundle, declarations: declarations, layout: .notRun, typescript: .notRun, fixtures: .notRun, print: .notRun)
        }
        switch self {
        case .declared(let declarations): return (declarations.template, [], checks(.passed, .passed))
        case .fault(let fault): return (nil, fault.diagnostics, fault.isCompileError ? checks(.failed, .notRun) : checks(.passed, .failed))
        case .unavailable(let why):
            return (nil, [AgentDiagnostic(code: "template-not-read", stage: .template, severity: .error, message: why, suggestion: "This says nothing about the template. Try again.")], checks(.notRun, .notRun))
        }
    }
}

/// One state of a book, for the tools that change nothing: the book, its template and the revision all belong together.
struct BookReading: Sendable {
    let book: BookSnapshot, history: BookHistoryState, revision: String
    let inspection: BookInspection
    /// Of the template, or of the whole book once it was drawn (`AgentBook.drawn`).
    var findings: [AgentDiagnostic], checks: AgentChecks
    let identity: AgentTemplateIdentity
    /// Whether the template declares what the pages need: only then can the book be drawn.
    var isDrawable: Bool { checks.declarations == .passed }

    init(_ state: BookState, revision: String, _ template: AgentTemplate) throws {
        (book, history, self.revision) = (state.snapshot, state.history, revision)
        let project = Array(book.project), photos = Array(book.photos)
        let declared: Template?
        var findings: [AgentDiagnostic]
        (declared, findings, checks) = template.outcome
        inspection = BookInspection(try declared.map { try LiveBook(project: project, photos: photos, template: $0) } ?? LiveBook.withoutTemplate(project: project, photos: photos), hasTemplate: declared != nil)
        var hash: String?
        do { hash = try Self.templateHash(book.url(of: "template")) } catch { findings.append(Self.unavailable("template", error)) }
        identity = try Self.identity(saved: inspection.savedTemplate, declared, hash: hash)
        self.findings = findings
    }

    /// A file that could not be read, as a finding: `unavailable` of desktop/authoring-service.ts.
    static func unavailable(_ path: String, _ error: Error) -> AgentDiagnostic {
        AgentDiagnostic(code: "context-input-unavailable", stage: .project, severity: .error, message: (error as? AgentFailure)?.message ?? error.localizedDescription, location: .init(path: path))
    }

    /// Of the files as they are, which the library knows a template by; not of the revision.
    private static func templateHash(_ folder: URL) throws -> String {
        let files = try TemplateSnapshot(folder: folder)
        if let link = files.links.keys.sorted().first { throw AgentFailure("AUTHORING_FAILED", link + " is a symbolic link. Templates must contain their files.") }
        guard let hash = files.templateHash else { throw AgentFailure("AUTHORING_FAILED", "This folder is not an ImageFlow template: it has no index.tsx.") }
        return hash
    }
    private static func identity(saved: Record?, _ template: Template?, hash: String?) throws -> AgentTemplateIdentity {
        let origin = template?.basedOn.map { AgentTemplateIdentity.Current.BasedOn(id: $0.id, version: $0.version) }
        let recorded = saved?["hash"]?.text?.text
        var matches: Bool?
        if let recorded, !recorded.isEmpty, let hash { matches = recorded == hash }
        var notice: String?
        if matches == false {
            notice = "The template files differ from the library template this book was made from (saved). That is expected once template/ has been edited: the book renders and exports its own copy, and nothing updates saved.hash, which records where the template came from."
            if let template, saved?["id"]?.text == ExactString(template.id), origin == nil {
                notice! += " If the template is now a fork, give it an id of its own and name the original as basedOn: { id, version }, so it is not mistaken for an outdated copy."
            }
        }
        return AgentTemplateIdentity(saved: try saved.map { try AgentValue(.record($0)).decoded() }, current: .init(id: template?.id, version: template?.version, hash: hash, basedOn: origin),
                                     matchesSavedHash: matches, notice: notice)
    }
}

extension AgentMap where Element == AgentValue {
    init(_ record: Record) { self.init(record.entries.map { ($0.key.text, AgentValue($0.value)) }) }
}
