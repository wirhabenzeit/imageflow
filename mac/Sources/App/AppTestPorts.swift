import AppKit
import ImageFlowSyncSetup
import UniformTypeIdentifiers

/// What the app asks of the user by a panel or an alert, and what it hands to other programs: the windows go through `AppPorts.current` for it. That is `live`, unless a test in the app
/// (mac/Tests/AppTests) answers for the user: `AppPorts.withOverrides`.
@MainActor
struct AppPorts {
    /// What a place is asked for.
    enum Purpose { case locateBook, newBook, exportTemplate, importTemplates, syncFolder, downloadBook }

    /// Something that is there already: folders, books or files.
    struct Opening {
        let purpose: Purpose
        var title: String? = nil, message = "", prompt: String
        var types: [UTType] = []
        var files = true, folders = false, several = false, makesFolders = false
    }
    /// The name and the place of something that is to be written.
    struct Saving {
        let purpose: Purpose
        let title: String, prompt: String, name: String
        var types: [UTType] = []
        /// Nothing that is there is written over.
        var needsFreePlace = false
    }
    enum Handing: Equatable {
        /// A page, or a file in the program it belongs to.
        case open(URL)
        /// In the Finder.
        case show(URL)
        var words: String { switch self { case .open(let url): url.absoluteString; case .show(let file): file.path } }
    }

    // The answers come by a call and not from an `async` function: one that is there already is taken at once, as the checks of the settings expect.

    /// Answers nil where the user cancels.
    var chooseFolder: @MainActor (Opening, NSWindow, @escaping @MainActor ([URL]?) -> Void) -> Void
    var chooseSavePlace: @MainActor (Saving, NSWindow, @escaping @MainActor (URL?) -> Void) -> Void
    var openOutside: @MainActor (Handing) -> Void
    var presentAlert: @MainActor (NSAlert, NSWindow, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void

    private(set) static var current = live

    #if !IMAGEFLOW_RELEASE
    /// Other ports for as long as `body` runs, for all that the app does meanwhile: what a button of a window starts goes by them too. So `body` waits for what it has started.
    static func withOverrides<Result>(_ change: (inout AppPorts) -> Void, _ body: @MainActor () async throws -> Result) async rethrows -> Result {
        let before = current
        change(&current)
        defer { current = before }
        return try await body()
    }
    #endif
}

// MARK: - The app's own

extension AppPorts {
    /// The panels, alerts and programs of the Mac. In a check nobody answers a panel, and nothing is opened: `presetPlaces` answers, and `handed` has what would have been.
    static let live = AppPorts(chooseFolder: { asked, window, answer in
        if BookJobs.automated { return answer(presetPlaces[asked.purpose].map { [$0] }) }
        let panel = NSOpenPanel()
        if let title = asked.title { panel.title = title }
        (panel.message, panel.prompt) = (asked.message, asked.prompt)
        (panel.canChooseFiles, panel.canChooseDirectories, panel.allowsMultipleSelection, panel.canCreateDirectories) = (asked.files, asked.folders, asked.several, asked.makesFolders)
        if !asked.types.isEmpty { panel.allowedContentTypes = asked.types }
        panel.beginSheetModal(for: window) { response in MainActor.assumeIsolated { answer(response == .OK ? panel.urls : nil) } }
    }, chooseSavePlace: { asked, window, answer in
        if BookJobs.automated { return answer(presetPlaces[asked.purpose]) }
        let panel = NSSavePanel()
        (panel.title, panel.prompt, panel.nameFieldStringValue) = (asked.title, asked.prompt, asked.name)
        if !asked.types.isEmpty { panel.allowedContentTypes = asked.types }
        if asked.needsFreePlace { panel.delegate = FreePlace.shared }
        panel.beginSheetModal(for: window) { response in MainActor.assumeIsolated { answer(response == .OK ? panel.url : nil) } }
    }, openOutside: { handing in
        note(handing.words)
        guard !BookJobs.automated else { return }
        switch handing {
        case .open(let url): NSWorkspace.shared.open(url)
        case .show(let file): NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }, presentAlert: { alert, window, answer in
        alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { answer(response) } }
    })

    /// The checks of mac/checks answer panels with these: `WelcomeWindow.place` and its like set them (DocumentTestControl.swift).
    static var presetPlaces: [Purpose: URL] = [:]
    /// For those checks: what was handed to other programs, or would have been.
    private(set) static var handed: [String] = []
    static func note(_ what: String) { handed.append(what) }
}

// MARK: - Asking

extension AppPorts {
    static func open(_ asked: Opening, on window: NSWindow) async -> [URL]? {
        await withCheckedContinuation { continuation in current.chooseFolder(asked, window) { continuation.resume(returning: $0) } }
    }
    static func place(_ asked: Saving, on window: NSWindow) async -> URL? {
        await withCheckedContinuation { continuation in current.chooseSavePlace(asked, window) { continuation.resume(returning: $0) } }
    }
    static func answer(to alert: NSAlert, on window: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in current.presentAlert(alert, window) { continuation.resume(returning: $0) } }
    }
    /// The number of the button. The last one for a sheet that was taken down.
    static func answer(to question: SyncQuestion, on window: NSWindow) async -> Int {
        let index = await answer(to: question.alert, on: window).rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return question.buttons.indices.contains(index) ? index : question.buttons.count - 1
    }
    /// Says what went wrong, and waits for nobody.
    static func tell(_ error: any Error, on window: NSWindow) { current.presentAlert(NSAlert(error: error), window) { _ in } }
}
