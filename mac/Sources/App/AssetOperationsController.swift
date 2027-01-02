import AppKit
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowUI
import Photos
import PhotosUI
import UniformTypeIdentifiers

/// What a book window does with the photos, texts and files of its book: importing them from files, Apple Photos and Lightroom Classic, finding those that were
/// moved, and removing, renaming and copying them. The dialogs are sheets of the window that the command came from (`askingWindow`).
/// The commands of the Assets menu come here through the responder chain, and the panels and the page call it.
///
/// Of Lightroom Classic and Apple Photos the library names the photos that were chosen, and one edit puts them on the book's list. Their previews and facts come as
/// those of all other pictures do (`DocumentPictures`).
@MainActor
final class AssetOperationsController: NSObject, NSMenuItemValidation, PHPickerViewControllerDelegate {
    private unowned let book: BookWindowController
    /// Whether the app has asked, since it started, for a book that holds photos it could not read.
    private static var askedForPhotos = false

    init(book: BookWindowController) {
        self.book = book
        super.init()
    }

    private var editing: BookEditing { book.editing }

    // MARK: - Import

    /// Imports `paths` (files or folders) with the chosen mode (`copy` or `link`), as the panel chose or a
    /// drop delivered. Folders are walked, and what the book cannot take is skipped and told of.
    func importFiles(paths: [String], mode: ImportMode) {
        guard !paths.isEmpty else { return }
        guard book.acceptsEdits else {
            QuietChecks.beep()
            return
        }
        book.report("Importing files…")
        // Read before anything else is dragged.
        let dragged = paths.contains(where: PhotosDrop.isInLibrary) ? PhotosLibraries.shared.dragged() : []
        changeSources { try await $0.importFiles(paths, mode: mode, dragged: dragged).words }
    }

    /// The strip's and the menu's Import…: the panel the Electron app shows, files and folders together, with
    /// its "Copy into book" accessory checked as the book's policy says (ADR 0011; unchecked links).
    @objc func runImportPanel() {
        guard book.acceptsEdits else { return }
        let panel = NSOpenPanel()
        panel.title = "Import"
        panel.message = "Choose photos, Markdown texts or other files this book accepts"
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = true
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 34))
        let copyIntoBook = NSButton(checkboxWithTitle: "Copy into book", target: nil, action: nil)
        copyIntoBook.state = (book.assets?.importMode ?? .copy) == .copy ? .on : .off
        copyIntoBook.translatesAutoresizingMaskIntoConstraints = false
        accessory.addSubview(copyIntoBook)
        NSLayoutConstraint.activate([
            copyIntoBook.leadingAnchor.constraint(equalTo: accessory.leadingAnchor, constant: 4),
            copyIntoBook.centerYAnchor.constraint(equalTo: accessory.centerYAnchor)
        ])
        panel.accessoryView = accessory
        panel.beginSheetModal(for: book.askingWindow) { [weak self] response in
            guard let self, response == .OK, !panel.urls.isEmpty else { return }
            self.importFiles(paths: panel.urls.map(\.path), mode: copyIntoBook.state == .on ? .copy : .link)
        }
    }

    /// Copy Imported Files into Book, of the Assets menu.
    @objc func toggleCopiesImports() {
        guard let assets = book.assets else { return }
        let copies = assets.importMode == .link
        changeSources { try await $0.set(copiesImports: copies) }
    }

    // MARK: - Apple Photos

    /// The Photos privacy pane of System Settings. The system asks once, after that only this gives access to the library.
    static let photosPrivacySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!
    /// The library of this Mac; nil in a build without it.
    private var photosLibrary: (any PhotosLibraryPort)? { PhotosLibraries.shared }

    /// Import from Photos… (ADR 0013): the system photo picker as a sheet on this window. Picking needs no
    /// access; naming the photos (their archival cloud identifiers) does.
    @objc func importFromPhotos() {
        guard book.acceptsEdits else { return }
        guard #available(macOS 15.2, *) else {
            book.alertSheet("Photos from Apple Photos need macOS 15.2 or later.",
                            detail: "To use these photos anyway, export them from Photos (File → Export) and import the files.")
            return
        }
        // Through the app's Photos library, so that an answer to the system prompt is its status: the pictures imported here do not show as unreadable.
        let library = photosLibrary
        switch library?.status ?? "unsupported-build" {
        case "authorized":
            showPhotosPicker()
        case "notDetermined":
            // The system prompt names this app; the answer re-enters with the picker.
            Task { @MainActor [weak self] in
                // Asked once: an answer other than "not yet" re-enters, so this cannot loop on a library that stays unasked.
                if let answer = await library?.requestAccess(), answer != "notDetermined" { self?.importFromPhotos() }
            }
        default:
            book.alertSheet("ImageFlow may not read the Photos library, so it cannot link photos from it.",
                            detail: "Allow it in System Settings → Privacy & Security → Photos.")
        }
    }

    @available(macOS 15.2, *)
    private func showPhotosPicker() {
        var configuration = PHPickerConfiguration(photoLibrary: PHPhotoLibrary.shared())
        configuration.selectionLimit = 0
        configuration.selection = .ordered
        configuration.filter = .images
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        let sheet = NSWindow(contentViewController: picker)
        sheet.setContentSize(NSSize(width: min(980, max(640, book.bookWindow.frame.width - 120)),
                                    height: min(720, max(480, book.bookWindow.frame.height - 120))))
        book.bookWindow.beginSheet(sheet)
    }

    /// The photos picked, named by their local identifiers.
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        if let sheet = picker.view.window { book.bookWindow.endSheet(sheet) }
        let locals = results.compactMap(\.assetIdentifier)
        guard !locals.isEmpty else { return }
        importPicked(locals)
    }

    /// Import from Photos…, once the user has picked: `locals` are the identifiers of this Mac's library.
    func importPicked(_ locals: [String]) {
        guard let libraries = editing.pictures?.libraries else { return book.refuseUnsupported() }
        book.report("Importing \(locals.count) photo\(locals.count == 1 ? "" : "s")…")
        book.begin { [weak book, editing] in
            do {
                let photos = try await libraries.named(picked: locals)
                guard let book else { return }
                guard !photos.isEmpty else { return book.alertSheet("Only still photos can be linked from Photos.", detail: nil) }
                if let words = await editing.add(photos.map { .photos(cloud: $0.cloud, local: $0.local, name: $0.name) }) { book.report(words) }
            } catch let failure as PhotosSourceFailure { book?.alertSheet(failure.message, detail: nil) } catch { book?.alertSheet(error.localizedDescription, detail: nil) }
        }
    }

    /// Show in Photos: its app shows one photo at a time.
    func showInPhotos(_ ids: [String]) {
        Task { [weak self, editing] in
            do {
                let (url, words) = try await editing.photosAddress(of: ids)
                if BookJobs.automated { self?.book.filesOpened.append(url.absoluteString) } else { NSWorkspace.shared.open(url) }
                if let words { self?.book.report(words) }
            } catch { self?.book.alertSheet(error.localizedDescription, detail: nil) }
        }
    }

    /// A book that holds Photos pictures, opened while the system has not been asked yet, asks (once per run): its
    /// pictures show as unreadable until it is answered, and a book window is where the user can answer. A library that
    /// was asked already, or an app that cannot read it, is not asked again.
    func askForPhotosAccessIfNeeded(_ state: AssetState) {
        guard !Self.askedForPhotos,
              state.photos.contains(where: { $0.provider == .photos && $0.state == .denied }),
              let library = photosLibrary, library.status == "notDetermined" else { return }
        Self.askedForPhotos = true
        Task { @MainActor in _ = await library.requestAccess() }
    }

    /// Allow Access to Photos…, the repair menu item of photos the library of which ImageFlow may not read: asks the
    /// system while it has not been asked, else says where access is given. Once it is, the book reads its photos again.
    func allowPhotosAccess() {
        guard let library = photosLibrary else { return }
        Task { @MainActor [weak self] in
            var access = library.status
            if access == "notDetermined" { access = await library.requestAccess() }
            guard let self else { return }
            switch access {
            case "authorized":
                // The book hears of it from the library.
                break
            case "unsupported-system", "unsupported-build":
                self.book.alertSheet("ImageFlow cannot read the Photos library.", detail: access == "unsupported-system"
                    ? "Photos from Apple Photos need macOS 15.2 or later." : "This build of ImageFlow cannot read the Photos library.")
            case "restricted":
                self.book.alertSheet("Allow ImageFlow to read your Photos library", detail: "Access to the Photos library is restricted on this Mac.")
            default:
                // Where it was refused (or limited), only System Settings can give it.
                self.book.alertSheet("Allow ImageFlow to read your Photos library",
                    detail: "ImageFlow links photos from Photos and reads them as they are when the book is shown or printed. It never changes them. Allow it in System Settings → Privacy & Security → Photos.",
                    buttons: [("Open System Settings", { NSWorkspace.shared.open(Self.photosPrivacySettings) })])
            }
        }
    }

    // MARK: - Lightroom Classic

    /// Import Selected from Lightroom Classic…: the plugin answers with the catalog's selection; the dialogs
    /// match the Electron app's, minus its Settings window.
    @objc func importSelectedFromLightroom() {
        guard book.acceptsEdits else { return }
        importFromLightroom()
    }

    private func importFromLightroom() {
        guard let libraries = editing.pictures?.libraries else { return book.refuseUnsupported() }
        guard libraries.plugin != nil else { return offerLightroom() }
        Task { [weak self] in
            let answer: Result<LightroomSent, any Error>
            do { answer = .success(try await libraries.selectedInLightroom()) } catch { answer = .failure(error) }
            guard let self else { return }
            switch answer {
            case .failure(let error): book.alertSheet(error.localizedDescription, detail: nil)
            case .success(let selection):
                askToImport(selected: selection.photos.count) { [weak self] in
                    self?.add(selection.photos.map { .lightroom(catalog: selection.catalog, uuid: $0.uuid, name: $0.name) })
                }
            }
        }
    }

    /// Asks before `add` puts what is selected in Lightroom into the book.
    private func askToImport(selected total: Int, _ add: @escaping () -> Void) {
        guard total > 0 else {
            return book.alertSheet("No photos are selected in Lightroom Classic",
                detail: "Select the photos to add in Lightroom Classic, then choose Import Selected from Lightroom Classic… again. Videos are left out.")
        }
        book.alertSheet("Import \(total == 1 ? "the photo" : "\(total) photos") selected in Lightroom Classic?",
            detail: "Their previews come from Lightroom. Photos the book holds already are not added again.",
            buttons: [("Import", { [weak self] in
                self?.book.report("Importing \(total) photo\(total == 1 ? "" : "s")…")
                add()
            })])
    }

    /// What the user sent from Lightroom Classic, which asked for it there.
    func take(sent: LightroomSent) {
        Task { [weak self] in
            // A book that is just being opened takes them once it is there.
            guard let self, await book.waits(within: 60, until: { self.book.acceptsEdits }) else { return }
            guard book.acceptsEdits, editing.pictures != nil else {
                return book.alertSheet("The photos from Lightroom Classic were not added", detail: "This book cannot be changed now. Send them again once it can.")
            }
            book.report("Importing \(sent.photos.count) photo\(sent.photos.count == 1 ? "" : "s") from Lightroom Classic…")
            add(sent.photos.map { .lightroom(catalog: sent.catalog, uuid: $0.uuid, name: $0.name) })
        }
    }

    /// Refresh from Lightroom Classic. The previews show as they come.
    func refreshFromLightroom(_ ids: [String]) {
        guard let pictures = editing.pictures, !ids.isEmpty else { return book.refuseUnsupported() }
        book.report(ids.count == 1 ? "Refreshing the preview from its source…" : "Refreshing \(ids.count) previews from their source…")
        pictures.refresh(Set(ids))
    }

    /// Show in Lightroom Classic: the plugin selects the photos and brings Lightroom to the front.
    func showInLightroom(photoIDs: [String]) {
        Task { [book] in
            do {
                let words = try await book.editing.showInLightroom(photoIDs)
                try? await Self.lightroom?.launch()
                if let words { book.report(words) }
            } catch { book.alertSheet(error.localizedDescription, detail: nil) }
        }
    }

    /// Open Lightroom Classic, the repair while its photos are offline: the plugin connects by itself, the
    /// provider's watch reports the photos and the book observes them again (ADR 0011).
    func launchLightroomClassic() {
        guard let lightroom = Self.lightroom else { return }
        Task { [book] in
            do {
                try await lightroom.launch()
                book.report("Opening Lightroom Classic. Its photos come back once the ImageFlow plugin connects.")
            } catch { book.alertSheet(error.localizedDescription, detail: nil) }
        }
    }

    /// Lightroom Classic on this Mac, with the plugin that the app brings. No check opens it or installs anything.
    private static let lightroom = BookJobs.automated ? nil : Bundle.main.resourceURL.map(LightroomApp.init(resources:))

    /// The plugin is not connected: opens Lightroom Classic, or first installs the plugin where that helps.
    private func offerLightroom() {
        let open: (String, () -> Void) = ("Open Lightroom Classic", { [weak self] in self?.launchLightroomClassic() })
        guard let lightroom = Self.lightroom, case let status = lightroom.pluginStatus(), status.canInstall else {
            return book.alertSheet("Lightroom Classic is not connected",
                                   detail: "Open Lightroom Classic, select the photos to add, and choose Import Selected from Lightroom Classic… again.", buttons: [open])
        }
        book.alertSheet("Lightroom Classic is not connected",
                   detail: "ImageFlow reads Lightroom’s photos through a plugin, which is \(status.state == .missing ? "not installed" : "not the one of this version"). It is copied into Lightroom’s Modules folder.",
                   buttons: [(status.state == .missing ? "Install Plugin" : "Update Plugin", { [book] in
                       Task {
                           do { book.alertSheet(try await lightroom.installPlugin(), detail: nil, buttons: [open]) } catch { book.alertSheet(error.localizedDescription, detail: nil) }
                       }
                   }), open])
    }

    private func add(_ photos: [LibraryPhoto]) {
        book.begin { [weak self, editing] in
            if let words = await editing.add(photos) { self?.book.report(words) }
        }
    }

    // MARK: - Missing originals

    /// The repair menu's Retry: the book reads its sources again, as the Electron asset menu's Retry does.
    @objc func retrySources() {
        guard let pictures = editing.pictures else { return book.refuseUnsupported() }
        book.report("Looking for the missing sources again…")
        pictures.retry()
    }

    /// The repair menu's Locate…: the file this asset's original moved to. The panel's types follow the
    /// asset's kind, as the Electron dialog's filter does.
    func locateAsset(kind: AssetKind, id: String) {
        let panel = NSOpenPanel()
        panel.title = "Locate Original"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        switch kind {
        case .photo: panel.allowedContentTypes = [.image]
        case .text: panel.allowedContentTypes = UTType(filenameExtension: "md").flatMap { [$0] } ?? []
        case .file:
            panel.allowedContentTypes = (book.assets?.fileTypes ?? []).compactMap { UTType(filenameExtension: String($0.dropFirst())) }
        }
        panel.beginSheetModal(for: book.askingWindow) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.locateAsset(AssetKey(kind, id).text, at: url.path)
        }
    }

    /// The menu's Locate…, for the strip's selection.
    @objc func locateChosenAsset() {
        guard let chosen = chosenToLocate else { return QuietChecks.beep() }
        locateAsset(kind: chosen.kind, id: chosen.id)
    }
    /// The one asset chosen in the strip, by kind and ID, if `AssetCommandRules` lets it be located.
    private var chosenToLocate: AssetSubject? {
        let selected = book.assetStrip.selectedKeys
        guard selected.count == 1, let asset = book.assets?[selected[0]] else { return nil }
        let chosen = AssetSubject(asset, hasFile: asset.shownPath != nil)
        return AssetCommandRules.allows(.locate, for: [chosen], in: AssetCommandContext(acceptsEdits: book.acceptsEdits)) ? chosen : nil
    }

    /// The repair menu's Locate Folder…: every missing source the chosen folder holds is located and approved,
    /// not only the selected ones (F-045).
    @objc func locateMissingAssets() { askForFolder(on: book.askingWindow) }

    private func askForFolder(on window: NSWindow) {
        let panel = NSOpenPanel()
        panel.title = "Locate Missing Assets in Folder"
        panel.prompt = "Locate"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.locateMissing(in: url.path)
        }
    }

    func locateAsset(_ key: String, at path: String) {
        book.report("Looking for the original…")
        changeSources { try await $0.locate(key, at: path) }
    }

    func locateMissing(in folder: String) {
        book.report("Looking for the originals…")
        changeSources { try await $0.locate(in: folder) }
    }

    // MARK: - The commands of the lists

    /// Runs a command of the asset strip or of Manage Assets for these assets, which the rules have let through (`AssetCommandRules`).
    func run(_ command: AssetCommand, _ items: [AssetItem]) {
        let ids = items.map(\.source)
        switch command {
        // Each list has its own.
        case .quickLook: break
        case .edit: if let first = ids.first { editText(first) }
        case .placeOnCurrentSpread: if let first = items.first { book.placeAssets(kind: first.kind, ids: ids) }
        case .goTo(let sheet): book.goToSheet(sheet)
        case .rename: if let item = items.first { renameAsset(kind: item.kind, id: item.source, currentName: item.fileName) }
        case .copyIntoBook: copyIntoBook(items.map(\.id.text))
        case .reveal: reveal(items.compactMap(\.shownPath))
        case .openInApp: if let text = items.first.flatMap({ book.assets?[$0.id] }), let problem = openText(text) { book.alertSheet(problem, detail: nil) }
        case .showInLightroom: showInLightroom(photoIDs: ids)
        case .refreshLightroom: refreshFromLightroom(ids)
        case .showInPhotos: showInPhotos(ids)
        case .launchLightroom: launchLightroomClassic()
        case .allowPhotos: allowPhotosAccess()
        case .retry: retrySources()
        case .locate: if let item = items.first { locateAsset(kind: item.kind, id: item.source) }
        case .locateFolder: locateMissingAssets()
        case .remove: removeAssets(items)
        case .newText: createText()
        case .importFiles: runImportPanel()
        case .manage: book.manageAssets()
        }
    }
    func reveal(_ paths: [String]) {
        if BookJobs.automated { book.filesOpened.append("reveal " + paths.map { ($0 as NSString).lastPathComponent }.joined(separator: " ")) } else {
            NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
        }
    }

    // MARK: - Remove, rename, new text

    /// Remove from Book (C-12, C-13): what is placed is confirmed first, then an edit removes the entries
    /// and clears their placements as one undoable step, as the Electron asset menu's removal does.
    func removeAssets(kind: AssetKind, ids: [String]) {
        guard let assets = book.assets else { return }
        removeAssets(ids.compactMap { assets[AssetKey(kind, $0)] })
    }
    func removeAssets(_ items: [AssetItem]) {
        guard !items.isEmpty else { return }
        let placed = items.filter { !$0.isUnused }, run = { [weak self] in self?.removeSources(items.map(\.id.text)) ?? () }
        guard !placed.isEmpty else { return run() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = items.count == 1 ? "Remove “\(placed[0].name)” from the book?" : "Remove \(items.count) assets from the book?"
        alert.informativeText = "\(items.count == 1 ? "It is" : placed.count == 1 ? "One of them is" : "\(placed.count) of them are") placed in the book. Removing takes \(placed.count == 1 ? "it" : "them") out of those places. Undo brings everything back."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: book.askingWindow) { if $0 == .alertFirstButtonReturn { run() } }
    }

    /// Rename… for a text or file the book owns (C-13): its stored copy keeps its ID prefix and extension, the
    /// Electron rules apply (a linked original keeps its name; the menu offers it only for the book's own).
    func renameAsset(kind: AssetKind, id: String, currentName: String) {
        guard kind != .photo else { return }
        askForName(title: "Rename", message: "Enter a new name for “\(currentName)”.", initial: currentName, button: "Rename") { [weak self] name in
            guard name != currentName else { return }
            self?.renameSource(AssetKey(kind, id).text, to: name)
        }
    }

    /// New Text, the Texts tab's button: asks for the name, adds an empty Markdown text to the book (one undoable
    /// step) and opens it.
    func createText() {
        askForName(title: "New Text", message: "Name the new text.", initial: "", button: "Create") { [weak self] name in
            let file = name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ".md", with: "", options: [.caseInsensitive, .anchored, .backwards]) + ".md"
            self?.addText(file)
        }
    }

    /// A one-line name prompt as a sheet on the book window.
    private func askForName(title: String, message: String, initial: String, button: String, done: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        field.setAccessibilityIdentifier("assets.nameField")
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: book.askingWindow) { response in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if response == .alertFirstButtonReturn, !name.isEmpty { done(name) }
        }
    }

    func removeSources(_ keys: [String]) {
        changeSources { try await $0.remove(keys) }
    }

    func renameSource(_ key: String, to name: String) {
        changeSources { try await $0.rename(key, to: name) }
    }

    /// An empty text, which is then edited.
    func addText(_ file: String) {
        changeSources { [weak self] editing in
            let (words, id) = try await editing.newText(file)
            self?.editText(id)
            return words
        }
    }

    // MARK: - Texts

    /// Edit Text…: in a window of its own.
    func editText(_ id: String) {
        guard book.acceptsEdits else { return book.refuseUnsupported() }
        book.textEditors.edit(id)
    }
    /// The program that the folder of a linked text belongs to, and what opens the text there.
    func program(of text: AssetItem) -> (name: String, open: () -> Void)? {
        guard text.provider == .linked, let path = text.path, let address = Obsidian.address(of: path) else { return nil }
        return ("Obsidian", { [weak self] in self?.openInObsidian(address) })
    }
    private func openInObsidian(_ address: URL) {
        if BookJobs.automated { return book.filesOpened.append(address.absoluteString) }
        if !NSWorkspace.shared.open(address) { book.alertSheet("Obsidian could not be opened", detail: "Is it installed?") }
    }
    /// Opens a text's file in its own program. Returns why it could not.
    func openText(_ text: AssetItem) -> String? {
        if let program = program(of: text) {
            program.open()
            return nil
        }
        guard let path = text.path, FileManager.default.fileExists(atPath: path) else { return "The text’s file is missing." }
        if BookJobs.automated { book.filesOpened.append("open " + (path as NSString).lastPathComponent) } else if !NSWorkspace.shared.open(URL(fileURLWithPath: path)) { return "No app could open " + (path as NSString).lastPathComponent + "." }
        return nil
    }

    // MARK: - Copy into Book

    /// The assets with these keys (nil: all) as the question before Copy into Book needs them.
    func question(of keys: Set<String>?) -> CopyQuestion {
        CopyQuestion((book.assets?.items ?? []).filter { keys?.contains($0.id.text) != false })
    }

    /// Copy into Book… of these assets, or Copy All into Book…, asked in the window that the command came from.
    func copyIntoBook(_ keys: [String]?) {
        guard book.acceptsEdits else { return book.refuseUnsupported() }
        let question = question(of: keys.map(Set.init))
        guard !question.keys.isEmpty else { return book.report("All assets are in the book already.") }
        // What cannot be copied is not asked about. The window may be another one after a wait.
        let window = book.askingWindow
        Task { [self, book] in
            // The questions may outlast the window.
            defer { withExtendedLifetime(book) {} }
            let away = await editing.unreachable(of: question.keys)
            guard !away.isEmpty else { return confirmCopy(question, on: window) }
            let gone = Set(away.map(\.key)), others = question.keys.filter { !gone.contains($0) }
            switch await UnreachableCopiesSheet.ask(UnreachableCopies(away.map { .init(name: $0.name, place: $0.place.shown) }, others: others.count), on: window) {
            case .locateFolder: askForFolder(on: window)
            case .copyOthers: confirmCopy(self.question(of: Set(others)), on: window)
            case .cancel: break
            }
        }
    }

    private func confirmCopy(_ question: CopyQuestion, on window: NSWindow) {
        let run = { [weak self] in
            guard let self else { return }
            book.report("Copying into the book…")
            changeSources { editing in
                try await editing.copyIntoBook(question.keys) ?? "Copying was cancelled. The book was not changed."
            }
        }
        guard let words = question.words else { return book.report("All assets are in the book already.") }
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (words.message, words.detail)
        alert.addButton(withTitle: "Copy into Book")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { run() } }
    }

    @objc func copyAllIntoBook() { copyIntoBook(nil) }
    @objc func copyChosenIntoBook() { copyIntoBook(book.assetStrip.selectedIDs.map { AssetKey(book.assetStrip.model.activeTab, $0).text }) }

    var canCopyChosen: Bool { !question(of: Set(book.assetStrip.selectedIDs.map { AssetKey(book.assetStrip.model.activeTab, $0).text })).keys.isEmpty }

    // MARK: - One change of the sources

    /// Runs such a change and tells the user what came of it.
    func changeSources(_ work: @escaping @MainActor (BookEditing) async throws -> String) {
        book.begin { [weak self, editing] in
            do { editing.sourceWords = try await work(editing); self?.book.report(editing.sourceWords) } catch { editing.refuse(error.localizedDescription) }
        }
    }

    // MARK: - Menu

    private static func subject(_ asset: AssetItem) -> AssetSubject { AssetSubject(asset, hasFile: asset.shownPath != nil) }

    /// Whether an item of the Assets menu has something to act on. AppKit asks this, as the menu's command comes here (`BookWindowController.supplementalTarget`).
    /// Nothing that changes the book runs in one that is open for reading only, or not open yet. Retry and Locate Folder… need a source that is genuinely unavailable (never while
    /// still loading); Locate… asks `AssetCommandRules` for the strip's single `(kind, id)` selection.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let state = book.assets
        func hasBroken(requiring repair: AssetRepair? = nil) -> Bool {
            (state?.items ?? []).contains { !$0.isAvailable && !$0.isPending && repair.map($0.repairs.contains) != false }
        }
        // It says how things are also where it cannot be changed.
        if item.action == #selector(toggleCopiesImports) { item.state = state?.importMode == .link ? .off : .on }
        guard book.acceptsEdits else { return false }
        switch item.action {
        case #selector(toggleCopiesImports): return state != nil
        case #selector(copyChosenIntoBook): return canCopyChosen && editing.copying == nil
        case #selector(copyAllIntoBook): return !question(of: nil).keys.isEmpty && editing.copying == nil
        case #selector(retrySources): return hasBroken()
        case #selector(locateMissingAssets): return hasBroken(requiring: .locateFolder)
        case #selector(locateChosenAsset): return chosenToLocate != nil
        default: return true
        }
    }
}

extension UnreachableOriginal.Place {
    fileprivate var shown: UnreachableCopies.Place {
        switch self {
        case .lightroom: .library("Lightroom Classic")
        case .photos: .library("Photos")
        case .folder(let path): .folder((path as NSString).abbreviatingWithTildeInPath)
        }
    }
}
