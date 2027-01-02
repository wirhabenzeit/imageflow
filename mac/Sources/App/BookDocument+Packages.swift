import AppKit
import ImageFlowTemplateBundles

/// Book → Template → Rebuild Template Dependencies. The app bundles packages, but does not install them: where they are missing, it says what to run.
extension BookDocument {
    @objc func rebuildTemplateDependencies(_ sender: Any?) {
        guard !isRebuildingPackages, !session.isReadOnly, let book else { return ports.beep() }
        isRebuildingPackages = true
        Task {
            defer { isRebuildingPackages = false }
            await rebuildPackages(book)
        }
    }

    private func rebuildPackages(_ book: BookWindowController) async {
        var chosen: URL?, isAskedAgain = false
        while !book.editorBridge.coordinator.isClosing {
            book.report("Bundling template packages…")
            do {
                let build = try await editing.template.rebuildPackages(installedIn: chosen)
                // The window says that it loaded the book again. This is said after it, and not over what is wrong with a template that does not compile with its new packages.
                guard await editing.drawings.showsTemplate(), !book.editorBridge.coordinator.isClosing else { return }
                let count = build.imports.count
                book.report((count == 0 ? "The template imports no packages." : "Rebuilt the template’s dependencies: \(count) import" + (count == 1 ? "" : "s") + " bundled into template/vendor.") + build.unwritten.map { " " + $0 }.joined())
                return await offerToRemoveInstalledPackages(from: book.bookWindow)
            } catch TemplatePackagesFailure.notInstalled(let installation) {
                guard !book.editorBridge.coordinator.isClosing else { return }
                book.report("The template’s packages are not installed.")
                switch await book.packageInstallation.ask(installation.command, again: isAskedAgain, ports: ports, in: book.bookWindow) {
                case .rebuild: isAskedAgain = true
                case .choose:
                    guard let folder = await book.packageInstallation.choose(in: book.bookWindow) else { continue }
                    (chosen, isAskedAgain) = (folder, true)
                case .cancel: return
                }
            } catch {
                guard !book.editorBridge.coordinator.isClosing else { return }
                let words = error.localizedDescription
                // What esbuild says does not fit into the status bar.
                book.report("The template’s dependencies were not rebuilt. " + (words.components(separatedBy: "\n").first ?? ""))
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "The template’s dependencies could not be rebuilt."
                alert.informativeText = words
                alert.addButton(withTitle: "OK")
                return alert.beginSheetModal(for: book.bookWindow) { _ in }
            }
        }
    }

    /// A `node_modules` that somebody installed into the template only makes the book larger.
    private func offerToRemoveInstalledPackages(from window: NSWindow) async {
        let folder = await session.current.snapshot.url(of: "template/node_modules")
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return }
        let alert = NSAlert()
        alert.messageText = "Move the template’s node_modules folder to the Trash?"
        alert.informativeText = "The book doesn’t use it: it renders the saved bundle in template/vendor, and packages are installed outside the book. Removing it makes the book smaller."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Keep").keyEquivalent = "\u{1b}"
        let answer = await withCheckedContinuation { continuation in alert.beginSheetModal(for: window) { continuation.resume(returning: $0) } }
        guard answer == .alertFirstButtonReturn else { return }
        do { try FileManager.default.trashItem(at: folder, resultingItemURL: nil) } catch { book?.report(error.localizedDescription) }
    }
}
