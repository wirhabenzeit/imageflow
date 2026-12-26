import AppKit
import ImageFlowEditing
import ImageFlowPictures

/// Photos of Lightroom Classic and Apple Photos into a book that the app edits: the library names those that were chosen, and one edit puts them on the
/// book's list. Their previews and facts come as those of all other pictures do (`DocumentPictures`).
extension BookWindowController {
    /// Import Selected from Lightroom Classic….
    func importFromLightroom() {
        guard let editing, let libraries = editing.pictures?.libraries else { return refuseUnsupported() }
        guard libraries.plugin != nil else { return offerLightroom() }
        Task { [weak self] in
            let answer: Result<LightroomSent, any Error>
            do { answer = .success(try await libraries.selectedInLightroom()) } catch { answer = .failure(error) }
            guard let self, self.editing === editing else { return }
            switch answer {
            case .failure(let error): alertSheet(error.localizedDescription, detail: nil)
            case .success(let selection):
                askToImport(selected: selection.photos.count) { [weak self] in
                    self?.add(selection.photos.map { .lightroom(catalog: selection.catalog, uuid: $0.uuid, name: $0.name) })
                }
            }
        }
    }

    /// What the user sent from Lightroom Classic, which asked for it there.
    func take(sent: LightroomSent) {
        Task { [weak self] in
            // A book that is just being opened takes them once it is there.
            for _ in 0..<600 where self?.acceptsEdits == false { try? await Task.sleep(for: .milliseconds(100)) }
            guard let self, !coordinator.isClosing else { return }
            guard acceptsEdits, editing?.pictures != nil else {
                return alertSheet("The photos from Lightroom Classic were not added", detail: "This book cannot be changed now. Send them again once it can.")
            }
            report("Importing \(sent.photos.count) photo\(sent.photos.count == 1 ? "" : "s") from Lightroom Classic…")
            add(sent.photos.map { .lightroom(catalog: sent.catalog, uuid: $0.uuid, name: $0.name) })
        }
    }
    /// Refresh from Lightroom Classic. The previews show as they come.
    func refreshFromLightroom(_ ids: [String]) {
        guard let pictures = editing?.pictures, !ids.isEmpty else { return refuseUnsupported() }
        report(ids.count == 1 ? "Refreshing the preview from its source…" : "Refreshing \(ids.count) previews from their source…")
        pictures.refresh(Set(ids))
    }

    /// Import from Photos…, once the user has picked: `locals` are the identifiers of this Mac's library.
    func importPicked(_ locals: [String]) {
        guard let editing, let libraries = editing.pictures?.libraries else { return refuseUnsupported() }
        report("Importing \(locals.count) photo\(locals.count == 1 ? "" : "s")…")
        editing.begin { [weak self] in
            do {
                let photos = try await libraries.named(picked: locals)
                guard let self, self.editing === editing else { return }
                guard !photos.isEmpty else { return alertSheet("Only still photos can be linked from Photos.", detail: nil) }
                if let words = await editing.add(photos.map { .photos(cloud: $0.cloud, local: $0.local, name: $0.name) }) { report(words) }
            } catch let failure as PhotosSourceFailure { self?.alertSheet(failure.message, detail: nil) } catch { self?.alertSheet(error.localizedDescription, detail: nil) }
        }
    }

    private func add(_ photos: [LibraryPhoto]) {
        guard let editing else { return }
        editing.begin { [weak self] in
            if let words = await editing.add(photos) { self?.report(words) }
        }
    }
}

/// Files, and originals that were moved, of a book that the app edits (`BookEditing+Sources`) or of one that the service has.
extension BookWindowController {
    /// Runs such a change and tells the user what came of it.
    func changeSources(_ work: @escaping @MainActor (BookEditing) async throws -> String) {
        guard let editing else { return }
        editing.begin { [weak self] in
            do { editing.sourceWords = try await work(editing); self?.report(editing.sourceWords) } catch { self?.editing?.refuse(error.localizedDescription) }
        }
    }
    /// Copy Imported Files into Book, of the Assets menu.
    @objc func toggleCopiesImports() {
        guard let assets else { return }
        let copies = assets.importPolicy == "link"
        changeSources { try await $0.set(copiesImports: copies) }
    }
    func locateAsset(_ key: String, at path: String) {
        report("Looking for the original…")
        if editing != nil { return changeSources { try await $0.locate(key, at: path) } }
        runBookChange(.source) { LocateSourceRequest(sheet: $0, key: key, path: path) }
    }
    func removeSources(_ keys: [String]) {
        if editing != nil { return changeSources { try await $0.remove(keys) } }
        runBookChange(.source) { RemoveSourcesRequest(sheet: $0, keys: keys) }
    }
    func renameSource(_ key: String, to name: String) {
        if editing != nil { return changeSources { try await $0.rename(key, to: name) } }
        runBookChange(.source) { RenameSourceRequest(sheet: $0, key: key, name: name) }
    }
    /// Of a book that the app edits: an empty text, which its program then opens.
    func addText(_ file: String) {
        changeSources { [weak self] editing in
            let (words, place) = try await editing.newText(file)
            self?.editText(path: place.path)
            return words
        }
    }
    func locateMissing(in folder: String) {
        report("Looking for the originals…")
        if editing != nil { return changeSources { try await $0.locate(in: folder) } }
        runBookChange(.source) { LocateSourcesInFolderRequest(sheet: $0, folder: folder) }
    }
}
