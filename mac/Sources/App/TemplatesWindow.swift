import AppKit
import ImageFlowLibrary
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers

/// Templates (src/TemplateSettings.tsx): the library that new books are made from.
@MainActor
final class TemplatesWindow: NSWindowController {
    /// Checks choose the file of an export without the panel, and what is imported.
    static var place: URL?

    let state = TemplatesState()
    private let templates: AppTemplates, sync: AppSync

    init(_ templates: AppTemplates, _ sync: AppSync) {
        (self.templates, self.sync) = (templates, sync)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "Templates"
        (window.isReleasedWhenClosed, window.isRestorable, window.isExcludedFromWindowsMenu, window.minSize, window.toolbarStyle) = (false, false, true, NSSize(width: 700, height: 440), .unified)
        state.onPerform = { [weak self] in self?.perform($0, $1) }
        state.onImport = { [weak self] in self?.importTemplates($0) }
        state.onAllow = { [weak self] isAllowed, template in self?.attempt { try self?.templates.allow(isAllowed, template) } }
        // Of the storage that the notice is about.
        state.onAnswer = { [weak self] in self?.sync.templates.answer($0, to: $1.question, self?.sync.connection?.storage.id) }
        templates.onChange { [weak self] in self?.show() }
        sync.onChange { [weak self] in self?.showSync() }
        showSync()
        let host = NSHostingController(rootView: TemplatesContentView(state: state))
        host.sizingOptions = []
        // The toolbar and the search field are the view's.
        host.sceneBridgingOptions = [.toolbars]
        window.contentViewController = host
        window.setContentSize(NSSize(width: 860, height: 600))
        window.center()
        if !BookJobs.automated { windowFrameAutosaveName = "TemplatesWindow" }
        QuietChecks.keepBack(window)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible != true { state.results = [] }
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        templates.look()
        show()
    }
    private func show() {
        guard let all = templates.templates else { return }
        state.show(all)
        state.trusted = Set(all.filter { !$0.network.isEmpty && templates.trusted($0) != nil }.map(\.id))
    }

    private func showSync() { if state.syncNotices != sync.templates.notices { state.syncNotices = sync.templates.notices } }

    private func attempt(_ body: @escaping () async throws -> Void) {
        Task { do { try await body() } catch { state.results = [.init(error.localizedDescription, isProblem: true)] } }
    }
    private func perform(_ action: TemplatesState.Action, _ template: LibraryTemplate) {
        guard let window else { return }
        switch action {
        case .newBook: (NSApp.delegate as? DocumentAppDelegate)?.newBooks.open(choosing: template.id)
        case .showInFinder: Outside.show(template.folder)
        case .export:
            attempt { [self] in
                guard let place = await place(for: template, window) else { return }
                state.isBusy = true
                defer { state.isBusy = false }
                try await templates.library.export(template.id, to: place)
                state.results = [.init("\(template.label) \(template.version) was exported to “\(place.lastPathComponent)”.")]
            }
        case .remove:
            attempt { [self] in
                guard await SyncQuestion.removing(template).ask(on: window) == 0 else { return }
                try await templates.library.remove(template.id)
                state.results = [.init("\(template.label) \(template.version) was moved to the Trash.")]
            }
        }
    }
    private func place(for template: LibraryTemplate, _ window: NSWindow) async -> URL? {
        if BookJobs.automated { return Self.place }
        let panel = NSSavePanel(), name = (template.label + " " + template.version).trimmingCharacters(in: .whitespaces)
        (panel.title, panel.prompt, panel.nameFieldStringValue) = ("Export Template", "Export", String(name.map { "/\\:".contains($0) ? "-" : $0 }))
        panel.allowedContentTypes = [Self.archive]
        let response = await withCheckedContinuation { answer in panel.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        return response == .OK ? panel.url : nil
    }
    private static var archive: UTType { UTType(filenameExtension: TemplateArchive.fileExtension) ?? .data }

    // MARK: Importing

    /// From these folders and files, or from those the user chooses.
    func importTemplates(_ urls: [URL]?) {
        guard let window, !state.isBusy else { return NSSound.beep() }
        state.isBusy = true
        attempt { [self] in
            defer { state.isBusy = false }
            var chosen = urls
            if chosen == nil { chosen = await sources(window) }
            guard let sources = chosen else { return }
            state.results = []
            for source in sources {
                let answer = TrustAnswer(), result = await templates.library.add(source) { await self.agrees(to: $0, answer, window) }
                if result.isInLibrary, result.status != .unchanged, let asked = answer.template, answer.isAllowed { try templates.trust.allow(asked.network, hash: asked.hash, id: asked.id, version: asked.version) }
                var details: [String] = [], isProblem = false
                if case .failed(let problem) = result.status { (details, isProblem) = (problem.details, true) }
                if result.status != .cancelled { state.results.append(.init(result.words, details: details, isProblem: isProblem)) }
                Logs.app("import of a template: " + result.words)
                guard result.isInLibrary, let id = result.id else { continue }
                _ = await templates.current()
                show()
                (state.search, state.selected) = ("", id)
            }
        }
    }
    @MainActor private final class TrustAnswer { var isAllowed = false, template: LibraryTemplate? }

    private func agrees(to asked: TemplateImport, _ answer: TrustAnswer, _ window: NSWindow) async -> Bool {
        if let question = SyncQuestion.replacing(asked), await question.ask(on: window) != 0 { return false }
        let alert = SyncQuestion.importing(asked.template).alert
        if !asked.template.network.isEmpty {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = SyncQuestion.allowSites
        }
        let response = await withCheckedContinuation { answer in alert.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        (answer.isAllowed, answer.template) = (alert.suppressionButton?.state == .on && !asked.template.network.isEmpty, asked.template)
        return response == .alertFirstButtonReturn
    }
    private func sources(_ window: NSWindow) async -> [URL]? {
        let panel = NSOpenPanel()
        (panel.title, panel.message, panel.prompt) = ("Import Templates", "Choose template folders or .imageflow-template files.", "Import")
        (panel.canChooseDirectories, panel.canChooseFiles, panel.allowsMultipleSelection) = (true, true, true)
        panel.allowedContentTypes = [Self.archive, .folder]
        let response = await withCheckedContinuation { answer in panel.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        return response == .OK ? panel.urls : nil
    }
}
