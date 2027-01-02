import AppKit
import ImageFlowUI

/// `PackageInstallationView` as a sheet of the book window.
@MainActor
final class PackageInstallationSheet {
    /// Takes the sheet down that is on show: the window is closing.
    private(set) var dismiss: (() -> Void)?

    func ask(_ command: String, again: Bool, ports: AppPorts, in window: NSWindow) async -> PackageInstallationState.Answer {
        dismiss?()
        let state = PackageInstallationState(command: command, isAskedAgain: again) { ports.copy($0) }
        let sheet = SheetHost(PackageInstallationView(state: state), state: state, dismissed: PackageInstallationState.Answer.cancel)
        state.onAnswer = { [weak sheet] in sheet?.end($0) }
        dismiss = { [weak sheet] in sheet?.dismiss() }
        defer { dismiss = nil }
        return await sheet.ask(on: window)
    }

    /// The folder where the user has installed the packages.
    func choose(in window: NSWindow) async -> URL? {
        let panel = NSOpenPanel()
        panel.message = "Choose the folder that npm install was run in. It has the template’s package.json and a node_modules folder."
        panel.prompt = "Rebuild"
        (panel.canChooseFiles, panel.canChooseDirectories, panel.treatsFilePackagesAsDirectories) = (false, true, true)
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }
}
