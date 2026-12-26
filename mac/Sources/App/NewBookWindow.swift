import AppKit
import ImageFlowBook
import ImageFlowBookDocument
import ImageFlowLibrary
import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers

/// New Book (src/StarterPicker.tsx): a window with the templates, then the panel that asks for the name and the place. The book is written whole and opened as any other.
@MainActor
final class NewBookWindow: NSWindowController, NSWindowDelegate {
    /// Checks choose the place without the panel.
    static var place: URL?

    let state = NewBookState()
    private let templates: AppTemplates, books: BookDocumentController

    init(_ templates: AppTemplates, _ books: BookDocumentController) {
        (self.templates, self.books) = (templates, books)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 500), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "New Book"
        (window.isReleasedWhenClosed, window.isRestorable, window.isExcludedFromWindowsMenu, window.minSize) = (false, false, true, NSSize(width: 520, height: 400))
        state.onCreate = { [weak self] in self?.create($0, withOpeningSpreads: $1) }
        state.onCancel = { [weak self] in self?.window?.performClose(nil) }
        state.onManage = { NSApp.sendAction(#selector(DocumentAppDelegate.showTemplates(_:)), to: nil, from: nil) }
        templates.onChange { [weak self] in self?.show() }
        let host = NSHostingView(rootView: NewBookContentView(state: state))
        host.sizingOptions = []
        window.contentView = host
        window.delegate = self
        window.center()
        QuietChecks.keepBack(window)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func show() { if let all = templates.templates { state.show(all) } }

    /// `template`: the one that is chosen at first.
    func open(choosing template: String? = nil) {
        if window?.isVisible != true { (state.start, state.failure) = (.opening, nil) }
        if let template, !state.isBusy { state.selected = template }
        templates.look()
        show()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// A book that is being written comes whole or not at all: the window stays for what is to be said about it.
    func windowShouldClose(_ sender: NSWindow) -> Bool { !state.isBusy }

    private func create(_ template: LibraryTemplate, withOpeningSpreads: Bool) {
        guard let window, !state.isBusy else { return }
        state.isBusy = true
        Task {
            defer { state.isBusy = false }
            guard let place = await place(for: template, window) else { return }
            do {
                let folder = try await books.makeBook(from: template.id, withOpeningSpreads: withOpeningSpreads, at: place, templates)
                state.isBusy = false
                window.close()
                books.openDocument(withContentsOf: folder, display: true) { [books] document, _, error in
                    if let error { _ = books.presentError(error) } else { (document as? BookDocument)?.syncFromTheStart() }
                }
            } catch { state.failure = error.localizedDescription }
        }
    }

    private func place(for template: LibraryTemplate, _ window: NSWindow) async -> URL? {
        if BookJobs.automated { return Self.place }
        let panel = NSSavePanel()
        panel.title = "New Book"
        panel.prompt = "Create"
        panel.nameFieldStringValue = template.bookName
        if let type = UTType(BookDocument.type) { panel.allowedContentTypes = [type] }
        panel.delegate = FreePlace.shared
        let response = await withCheckedContinuation { answer in panel.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        return response == .OK ? panel.url : nil
    }
}

/// For a save panel: a book is never written over something that is there.
@MainActor
final class FreePlace: NSObject, NSOpenSavePanelDelegate {
    static let shared = FreePlace()
    struct Taken: LocalizedError {
        let name: String
        var errorDescription: String? { "“\(name)” already exists there. Choose another name." }
    }
    func panel(_ sender: Any, validate url: URL) throws { if FileManager.default.fileExists(atPath: url.path) { throw Taken(name: url.lastPathComponent) } }
}

extension BookDocumentController {
    /// Writes a new book to a place where nothing is yet.
    func makeBook(from template: String, withOpeningSpreads: Bool, at place: URL, _ templates: AppTemplates) async throws -> URL {
        guard let setup else { throw CocoaError(.featureUnsupported) }
        let place = place.pathExtension == BookDocument.fileExtension ? place : place.appendingPathExtension(BookDocument.fileExtension)
        guard !FileManager.default.fileExists(atPath: place.path) else { throw FreePlace.Taken(name: place.lastPathComponent) }
        let start = try await templates.library.book(from: template, title: place.deletingPathExtension().lastPathComponent, withOpeningSpreads: withOpeningSpreads)
        // For an agent that is to change the template, as in the books of the Electron app.
        let files = start.files.merging(Self.skill()) { own, _ in own }
        // Under its own name, as a book is opened: its state is found by that.
        let folder = BookPlace.canonical(place.deletingLastPathComponent()).appendingPathComponent(place.lastPathComponent, isDirectory: true)
        try await NewBook(documents: start.documents, files: files, trusted: templates.trusted(start.template), templateHash: start.template.hash).write(to: folder, locations: setup.locations(folder))
        return folder
    }

    private static func skill() -> [String: Data] {
        let name = "imageflow-templates", folder = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/skills/" + name, isDirectory: true)
        guard let paths = FileManager.default.enumerator(atPath: folder.path) else { return [:] }
        return paths.reduce(into: [:]) { files, path in
            guard let path = path as? String, !path.hasSuffix(".DS_Store"), paths.fileAttributes?[.type] as? FileAttributeType == .typeRegular,
                  let data = try? Data(contentsOf: folder.appendingPathComponent(path)) else { return }
            files[".claude/skills/\(name)/\(path)"] = data
        }
    }
}

extension BookDocument {
    static let fileExtension = "imageflow"

    /// A new book syncs from the start where sync is set up, as in the Electron app; not one whose template is still to be trusted, which would have to be asked first.
    func syncFromTheStart() {
        Task {
            guard let sync, sync.offers.start, TemplateTrust(await session.approvals).isTrusted else { return }
            sync.start()
        }
    }
}
