import ImageFlowLibrary
import Observation
import SwiftUI

/// The template library as its window shows it (src/TemplateSettings.tsx).
@MainActor @Observable
public final class TemplatesState {
    /// nil while they are read for the first time.
    public private(set) var templates: [LibraryTemplate]?
    public var search = "" { didSet { selectShown() } }
    public var selected: String?
    /// Those whose sites the user has allowed for new books.
    public var trusted: Set<String> = []
    public var isBusy = false
    /// What came of the last command: a line for each template.
    public var results: [Result] = []
    /// What the user should know of the sync of the library.
    public var syncNotices: [LibrarySyncNotice] = []
    @ObservationIgnored public var onAnswer: ((LibrarySyncNotice.Answer, LibrarySyncNotice) -> Void)?
    public struct Result: Identifiable, Equatable, Sendable {
        public let id = UUID(), words: String, details: [String], isProblem: Bool
        public init(_ words: String, details: [String] = [], isProblem: Bool = false) { (self.words, self.details, self.isProblem) = (words, details, isProblem) }
    }

    public enum Action: String, CaseIterable, Sendable { case newBook = "New Book…", showInFinder = "Show in Finder", export = "Export…", remove = "Move to Trash" }
    @ObservationIgnored public var onPerform: ((Action, LibraryTemplate) -> Void)?
    /// nil: the user is to choose.
    @ObservationIgnored public var onImport: (([URL]?) -> Void)?
    @ObservationIgnored public var onAllow: ((Bool, LibraryTemplate) -> Void)?

    public init() {}

    public func show(_ templates: [LibraryTemplate]) {
        self.templates = templates
        selectShown()
    }
    private func selectShown() { if !shown.contains(where: { $0.id == selected }) { selected = shown.first?.id } }

    /// Every word that is searched for is in what the template says of itself.
    public var shown: [LibraryTemplate] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return (templates ?? []).filter { template in
            let text = ([template.label, template.id, template.description ?? "", template.version, template.shape ?? ""] + template.formats + template.layouts).joined(separator: "\n")
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }
    var own: [LibraryTemplate] { shown.filter { !$0.isBuiltIn } }
    var shipped: [LibraryTemplate] { shown.filter(\.isBuiltIn) }
    public var current: LibraryTemplate? { shown.first { $0.id == selected } }
    public func offers(_ action: Action, _ template: LibraryTemplate) -> Bool {
        guard !isBusy else { return false }
        return switch action { case .newBook, .export: template.unavailable == nil; case .showInFinder: true; case .remove: !template.isBuiltIn }
    }
    @discardableResult public func perform(_ action: Action, on id: String) -> Bool {
        guard let template = templates?.first(where: { $0.id == id }), offers(action, template) else { return false }
        onPerform?(action, template)
        return true
    }
}

extension TemplatesState.Action {
    /// What its button says here.
    public func title(on platform: PlatformCapabilities) -> String { self == .showInFinder ? platform.showInFileBrowser : rawValue }
    /// Those there are for a template here, whether or not they can be used now.
    static func all(on platform: PlatformCapabilities, isBuiltIn: Bool) -> [Self] { allCases.filter { ($0 != .remove || !isBuiltIn) && ($0 != .export || platform.supportsExport) } }
}

public struct TemplatesContentView: View {
    @Bindable var state: TemplatesState
    @Environment(\.platformCapabilities) private var platform
    public init(state: TemplatesState) { self.state = state }

    public var body: some View {
        NavigationSplitView {
            list.navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            VStack(spacing: 0) {
                if let template = state.current { TemplateDetail(state: state, template: template) } else if state.templates == nil {
                    ProgressView("Loading templates…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if state.templates?.isEmpty == false {
                    ContentUnavailableView.search(text: state.search)
                } else { ContentUnavailableView("No Templates", systemImage: "square.grid.2x2", description: platform.supportsTemplateAuthoring ? Text("Import a template to start a new book.") : nil) }
                ForEach(state.syncNotices, content: notice)
                results
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if platform.supportsTemplateAuthoring {
                        Button("Import…", systemImage: "square.and.arrow.down") { state.onImport?(nil) }.help("Import a template from a folder or an .imageflow-template file").disabled(state.isBusy)
                    }
                    if platform.supportsExport { Button("Export…", systemImage: "square.and.arrow.up") { perform(.export) }.help("Export the template to a file").disabled(!offers(.export)) }
                    Button("New Book…", systemImage: "book.closed") { perform(.newBook) }.help("Start a book from this template").disabled(!offers(.newBook))
                }
            }
        }
        .searchable(text: $state.search, placement: .sidebar, prompt: "Search")
        .frame(minWidth: 680, minHeight: 420)
        .dropDestination(for: URL.self) { urls, _ in
            guard platform.supportsTemplateAuthoring, !state.isBusy, urls.contains(where: \.isFileURL) else { return false }
            state.onImport?(urls.filter(\.isFileURL))
            return true
        }
    }
    private func offers(_ action: TemplatesState.Action) -> Bool { state.current.map { state.offers(action, $0) } ?? false }
    private func perform(_ action: TemplatesState.Action) { if let template = state.current { state.perform(action, on: template.id) } }

    private var list: some View {
        List(selection: $state.selected) {
            if !state.own.isEmpty { Section("Your Templates") { ForEach(state.own, content: row) } }
            if !state.shipped.isEmpty { Section("ImageFlow") { ForEach(state.shipped, content: row) } }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let template = state.templates?.first(where: { $0.id == id }) {
                ForEach(TemplatesState.Action.all(on: platform, isBuiltIn: template.isBuiltIn), id: \.self) { action in
                    if action == .remove { Divider() }
                    Button(action.title(on: platform)) { state.perform(action, on: id) }.disabled(!state.offers(action, template))
                }
            }
        } primaryAction: { ids in if let id = ids.first { state.perform(.newBook, on: id) } }
        .deletesSelection { perform(.remove) }
        .accessibilityLabel("Templates")
    }
    private func row(_ template: LibraryTemplate) -> some View {
        HStack(spacing: 10) {
            TemplateCover(template: template).frame(width: 52, height: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(template.label).lineLimit(1)
                Text(template.unavailable == nil ? "Version " + template.version : "Can’t be used").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .help(template.unavailable ?? template.description ?? "")
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func notice(_ notice: LibrarySyncNotice) -> some View {
        Divider()
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label(notice.words, systemImage: notice.isProblem ? "exclamationmark.triangle" : "info.circle").foregroundStyle(notice.isProblem ? .red : .secondary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).help(notice.details.joined(separator: "\n"))
            Spacer(minLength: 0)
            ForEach(notice.answers, id: \.self) { answer in Button(answer.rawValue) { state.onAnswer?(answer, notice) }.help(answer.help).fixedSize() }
        }
        .font(.footnote).padding(.horizontal, 20).padding(.vertical, 9)
    }

    @ViewBuilder private var results: some View {
        Divider()
        VStack(alignment: .leading, spacing: 4) {
            if state.results.isEmpty { Text("Each book keeps its own copy of its template.").foregroundStyle(.secondary) }
            ForEach(state.results) { result in
                Label(result.words, systemImage: result.isProblem ? "exclamationmark.triangle" : "checkmark.circle").foregroundStyle(result.isProblem ? .red : .secondary).help(result.details.joined(separator: "\n"))
                ForEach(Array(result.details.prefix(3).enumerated()), id: \.offset) { Text($1).font(.caption).foregroundStyle(.secondary).padding(.leading, 22) }
            }
        }
        .font(.footnote).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.vertical, 9)
    }
}

/// What a template is, and what may be done with it.
private struct TemplateDetail: View {
    let state: TemplatesState, template: LibraryTemplate
    @Environment(\.platformCapabilities) private var platform

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                TemplateCover(template: template).frame(height: 240).frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 4) {
                    Text(template.label).font(.title2.bold())
                    Text("Version \(template.version) · " + (template.isBuiltIn ? "Built-in" : template.replacesBuiltIn ? "Imported, in place of the built-in one" : "Imported")).font(.callout).foregroundStyle(.secondary)
                    if let description = template.description { Text(description).padding(.top, 4) }
                }
                if let problem = template.unavailable { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
                    if !template.formats.isEmpty { line("Formats", template.formats.joined(separator: ", ")) }
                    if !template.layouts.isEmpty { line("Layouts", template.layouts.joined(separator: ", ")) }
                    if template.openingSpreads > 0 { line("Starts with", template.openingSpreads == 1 ? "1 spread" : "\(template.openingSpreads) spreads") }
                    if let date = template.importedAt { line("Imported", date.formatted(date: .abbreviated, time: .omitted)) }
                    if !template.packages.isEmpty { line("Packages", template.packages.map { $0.name + " " + $0.version + ($0.license.isEmpty ? "" : " (" + $0.license + ")") }.joined(separator: "\n")) }
                    if !template.network.isEmpty { line("Network", template.network.joined(separator: "\n")) }
                }
                if !template.network.isEmpty, !template.isBuiltIn {
                    Toggle("Allow network access", isOn: Binding { state.trusted.contains(template.id) } set: { state.onAllow?($0, template) })
                        .help("Books made from this version reach these sites without asking. Books there are already keep what you allowed them.").disabled(state.isBusy)
                }
                HStack {
                    Button(TemplatesState.Action.showInFinder.title(on: platform)) { state.perform(.showInFinder, on: template.id) }
                    if !template.isBuiltIn { Button(TemplatesState.Action.remove.rawValue, role: .destructive) { state.perform(.remove, on: template.id) }.disabled(!state.offers(.remove, template)) }
                }
            }
            .padding(24)
        }
        .frame(maxHeight: .infinity)
    }
    private func line(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension View {
    /// The Delete key, on a Mac.
    @ViewBuilder fileprivate func deletesSelection(_ delete: @escaping () -> Void) -> some View {
        #if os(macOS)
        onDeleteCommand(perform: delete)
        #else
        self
        #endif
    }
}
