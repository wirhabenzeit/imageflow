import AppKit
import ImageFlowTemplateCompiler

/// Book → Template → Rebuild Template Dependencies: as in the Electron app (`rebuildBookDependencies` in desktop/main.ts), with the same words.
extension BookDocument {
    @objc func rebuildTemplateDependencies(_ sender: Any?) {
        guard !isRebuildingPackages, let book else { return QuietChecks.beep() }
        isRebuildingPackages = true
        book.report("Installing and bundling template packages…")
        Task {
            defer { isRebuildingPackages = false }
            do {
                let build = try await editing.template.rebuildPackages()
                // The window says that it loaded the book again. This is said after it, and not over what is wrong with a template that does not compile with its new packages.
                guard await editing.drawings.showsTemplate(), !book.editorBridge.coordinator.isClosing else { return }
                let count = build.imports.count
                book.report((count == 0 ? "The template imports no packages." : "Rebuilt the template’s dependencies: \(count) import" + (count == 1 ? "" : "s") + " bundled into template/vendor.") + build.unwritten.map { " " + $0 }.joined())
                await offerToRemoveInstalledPackages(from: book.bookWindow)
            } catch {
                guard !book.editorBridge.coordinator.isClosing else { return }
                let words = error.localizedDescription
                // npm's own lines do not fit into the status bar.
                book.report("The template’s dependencies were not rebuilt. " + (words.components(separatedBy: "\n").first ?? ""))
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "The template’s dependencies could not be rebuilt."
                alert.informativeText = words
                alert.addButton(withTitle: "OK")
                alert.beginSheetModal(for: book.bookWindow) { _ in }
            }
        }
    }

    /// A `node_modules` that somebody installed into the template only makes the book larger.
    private func offerToRemoveInstalledPackages(from window: NSWindow) async {
        let folder = await session.current.snapshot.url(of: "template/node_modules")
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return }
        let alert = NSAlert()
        alert.messageText = "Move the template’s node_modules folder to the Trash?"
        alert.informativeText = "The book doesn’t use it: it renders the saved bundle in template/vendor, and ImageFlow installs packages outside the book. Removing it makes the book smaller."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Keep").keyEquivalent = "\u{1b}"
        let answer = await withCheckedContinuation { continuation in alert.beginSheetModal(for: window) { continuation.resume(returning: $0) } }
        guard answer == .alertFirstButtonReturn else { return }
        do { try FileManager.default.trashItem(at: folder, resultingItemURL: nil) } catch { book?.report(error.localizedDescription) }
    }
}
