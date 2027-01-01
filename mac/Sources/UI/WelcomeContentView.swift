import CoreGraphics
import Foundation
import ImageFlowConcurrency
import ImageFlowLibrary
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import Observation
import SwiftUI

/// A book in the Welcome window: one that was opened on this Mac, one that syncs with it, or both, or one that only the storage has.
public struct WelcomeBook: Identifiable, Equatable, Sendable {
    public enum Action: String, CaseIterable, Sendable {
        case open = "Open", download = "Download…", cancelDownload = "Cancel Download", showInFinder = "Show in Finder", rename = "Rename…", locate = "Locate…", manageSync = "Manage Synced Books…", remove = "Remove from Recents"
    }
    public let id: String
    public let title: String, place: String, detail: String
    /// Where it is; nil for one that is not on this Mac, or was not found there.
    public let folder: URL?
    /// It was on this Mac and is not where it was.
    public let isMissing: Bool
    /// The storage has it, and this Mac does not.
    public let isRemote: Bool
    public let recentID: String?, syncedID: String?, bookID: String?
    /// The first is what a double click does.
    public let actions: [Action]

    /// `recents` with where each is now, as `RecentBooks.places` found them, nil while that is not known; `resolved`: what `resolved(_:at:)` said of them, without which a folder
    /// counts as it is written; `synced`: the rows of Synced Books. A book is one row, whichever lists have it.
    public static func list(_ recents: [RecentBook], at places: [String: URL]?, resolved: [String: URL] = [:], _ synced: [SyncedBookRow], day: (Date) -> String = { $0.formatted(.relative(presentation: .named)) }) -> [WelcomeBook] {
        var left = synced
        let known = recents.map { recent -> WelcomeBook in
            let folder = places.map { $0[recent.id] } ?? recent.folder
            // By its place first: a copy the Finder made has the same ID.
            let own = (resolved[recent.id] ?? folder ?? recent.folder).path
            let at = left.firstIndex { $0.resolved?.path == own || resolved[recent.id] == nil && $0.folder?.path == own }
                ?? left.firstIndex { $0.folder == nil && $0.bookID != nil && $0.bookID == recent.bookID && folder == nil }
            let row = at.map { left.remove(at: $0) }, isMissing = folder == nil, opened = "Opened " + day(recent.openedAt)
            var actions: [Action] = isMissing ? [.locate] : [.open, .showInFinder, .rename]
            // One that was thrown away here and is in the storage comes back from there.
            if let row, isMissing { actions = row.actions.compactMap(Action.init(download:)) + actions }
            actions += (row == nil ? [] : [.manageSync]) + [.remove]
            return WelcomeBook(id: "recent:" + recent.id, title: recent.title, place: Self.place(folder ?? recent.folder), detail: isMissing ? row?.isBusy == true ? row!.status : "Not found" : row.map { $0.needsUser || $0.isBusy ? $0.status : opened } ?? opened,
                               folder: folder, isMissing: isMissing, isRemote: false, recentID: recent.id, syncedID: row?.id, bookID: recent.bookID, actions: actions)
        }
        return known + left.map { row in
            WelcomeBook(id: "synced:" + row.id, title: row.title, place: row.folder.map(Self.place) ?? row.place, detail: row.status, folder: row.folder, isMissing: false, isRemote: row.folder == nil, recentID: nil, syncedID: row.id,
                        bookID: row.bookID, actions: (row.folder == nil ? row.actions.compactMap(Action.init(download:)) : [.open, .showInFinder, .rename]) + [.manageSync])
        }
    }
    /// The one URL of the folder of each, however it is written: where it is now, or was. Not on the main thread, as `RecentBooks.places`.
    public nonisolated static func resolved(_ recents: [RecentBook], at places: [String: URL]) async -> [String: URL] {
        await offMain { Dictionary(recents.map { ($0.id, SyncScheduler.plain(places[$0.id] ?? $0.folder)) }) { first, _ in first } }
    }
    /// The two folders it is in.
    private static func place(_ folder: URL) -> String { folder.deletingLastPathComponent().pathComponents.suffix(2).filter { $0 != "/" }.joined(separator: " › ") }
}
extension WelcomeBook.Action {
    /// What its button says here.
    public func title(on platform: PlatformCapabilities) -> String { self == .showInFinder ? platform.showInFileBrowser : rawValue }
    fileprivate init?(download action: SyncedBookRow.Action) { switch action { case .download: self = .download; case .cancelDownload: self = .cancelDownload; default: return nil } }
}

@MainActor @Observable
public final class WelcomeState {
    /// A cover of the storage, or the file with one that this Mac made.
    public struct Cover { public let image: CGImage?, file: URL?, changed: Date?; public init(image: CGImage? = nil, file: URL? = nil, changed: Date? = nil) { (self.image, self.file, self.changed) = (image, file, changed) } }

    public var version = ""
    public var books: [WelcomeBook] = []
    public var covers: [String: Cover] = [:]
    /// How much of a download is done; nil within it while that is not known.
    public var downloads: [String: Double?] = [:]
    public var isSyncSetUp = false
    /// The user sees no list of the storage: why.
    public var problem: String?
    public var selected: String?
    /// The book whose title is being changed.
    public var renaming: WelcomeBook?
    public var newTitle = ""

    public enum Command: String, CaseIterable, Sendable { case newBook = "New Book…", open = "Open…", templates = "Templates", sync = "Synced Books" }
    @ObservationIgnored public var onCommand: ((Command) -> Void)?
    @ObservationIgnored public var onPerform: ((WelcomeBook.Action, WelcomeBook) -> Void)?
    @ObservationIgnored public var onRename: ((WelcomeBook, String) -> Void)?

    public init() {}

    public func title(of command: Command) -> String { command == .sync && !isSyncSetUp ? "Set Up Sync…" : command.rawValue }
    /// Does what a click does. False for what the book does not offer.
    @discardableResult public func perform(_ action: WelcomeBook.Action, on id: String) -> Bool {
        guard let book = books.first(where: { $0.id == id }), book.actions.contains(action) else { return false }
        if action == .rename { (renaming, newTitle) = (book, book.title) } else { onPerform?(action, book) }
        return true
    }
    public func finishRenaming() {
        guard let book = renaming else { return }
        renaming = nil
        let title = String(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(BookTitle.longest))
        if !title.isEmpty, title != book.title { onRename?(book, title) }
    }
    var here: [WelcomeBook] { books.filter { !$0.isRemote } }
    var remote: [WelcomeBook] { books.filter(\.isRemote) }
}

/// The words of the window that are others on another system.
extension PlatformCapabilities {
    var renamingNote: String { "The title is the book’s own name. Its file keeps its name in \(fileBrowserInSentence)." }
    var openHelp: String { "Open a book on " + deviceName }
    var templatesHelp: String { supportsTemplateAuthoring && supportsExport ? "Browse, import and export templates" : "Browse templates" }
    var setUpSyncHelp: String { "Keep books the same on your " + devicesName }
    var booksHere: String { "On " + capitalizedDeviceName }
    var booksElsewhere: String { "Not on " + capitalizedDeviceName }
}

/// What the app starts with: a new book, or one of those there are.
public struct WelcomeContentView: View {
    @Bindable var state: WelcomeState
    @Environment(\.platformCapabilities) private var platform
    private let icon: Image?
    public init(state: WelcomeState, icon: Image?) { (self.state, self.icon) = (state, icon) }

    public var body: some View {
        HStack(spacing: 0) {
            welcome.frame(width: 300)
            Divider()
            list.frame(minWidth: 320, maxWidth: .infinity)
        }
        .frame(minWidth: 640, minHeight: 400)
        .alert("Rename “\(state.renaming?.title ?? "")”", isPresented: Binding { state.renaming != nil } set: { if !$0 { state.renaming = nil } }) {
            TextField("Title", text: $state.newTitle)
            Button("Rename") { state.finishRenaming() }
            Button("Cancel", role: .cancel) { state.renaming = nil }
        } message: { Text(platform.renamingNote) }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            if let icon { icon.resizable().scaledToFit().frame(width: 112, height: 112).accessibilityHidden(true) }
            Text("ImageFlow").font(.largeTitle.bold()).padding(.top, 8)
            Text("Version " + state.version).font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 24)
            VStack(spacing: 8) {
                command(.newBook, "book.closed", "Start a book from a template").buttonStyle(.borderedProminent)
                command(.open, "folder", platform.openHelp)
                command(.templates, "square.grid.2x2", platform.templatesHelp)
                command(.sync, "arrow.triangle.2.circlepath", state.isSyncSetUp ? "All books in your sync" : platform.setUpSyncHelp)
            }
            .controlSize(.large)
            .padding(.horizontal, 36)
            Spacer(minLength: 28)
        }
        .frame(maxHeight: .infinity)
    }
    private func command(_ command: WelcomeState.Command, _ symbol: String, _ help: String) -> some View {
        Button { state.onCommand?(command) } label: {
            Label { Text(state.title(of: command)) } icon: { Image(systemName: symbol).frame(width: 20) }.frame(maxWidth: .infinity, alignment: .leading)
        }.help(help)
    }

    @ViewBuilder private var list: some View {
        if state.books.isEmpty {
            ContentUnavailableView("No Books Yet", systemImage: "books.vertical", description: Text("Create a new book from a template or open an existing book to see it here."))
        } else {
            List(selection: $state.selected) {
                if !state.here.isEmpty { Section(state.isSyncSetUp ? platform.booksHere : "Recent Books") { ForEach(state.here, content: row) } }
                if !state.remote.isEmpty { Section(platform.booksElsewhere) { ForEach(state.remote, content: row) } }
                if let problem = state.problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
            }
            .listStyle(.sidebar)
            .contextMenu(forSelectionType: String.self) { ids in
                if let book = book(ids) { menu(book) }
            } primaryAction: { ids in
                if let book = book(ids), let first = book.actions.first { state.perform(first, on: book.id) }
            }
            .accessibilityLabel("Books")
        }
    }
    private func book(_ ids: Set<String>) -> WelcomeBook? { ids.first.flatMap { id in state.books.first { $0.id == id } } }

    private func menu(_ book: WelcomeBook) -> some View {
        ForEach(book.actions, id: \.self) { action in
            if action == .manageSync || action == .remove && !book.actions.contains(.manageSync) { Divider() }
            Button(action.title(on: platform)) { state.perform(action, on: book.id) }
        }
    }

    private func row(_ book: WelcomeBook) -> some View {
        HStack(spacing: 12) {
            cover(book).frame(width: 52, height: 40).opacity(book.isMissing ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).lineLimit(1).foregroundStyle(book.isMissing ? .secondary : .primary)
                Text(book.isRemote ? book.detail : book.place + " · " + book.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                if let done = state.downloads[book.id] { ProgressView(value: done).controlSize(.small).accessibilityLabel("Downloading") }
            }
            Spacer(minLength: 0)
            if let first = book.actions.first, first != .open { Button(first == .cancelDownload ? "Cancel" : first.title(on: platform)) { state.perform(first, on: book.id) }.controlSize(.small) }
        }
        .padding(.vertical, 3)
        .help(book.folder?.path ?? "")
        .accessibilityElement(children: .combine)
    }
    @ViewBuilder private func cover(_ book: WelcomeBook) -> some View {
        let cover = state.covers[book.id]
        if let image = cover?.image { Image(decorative: image, scale: 1).resizable().scaledToFit() } else {
            FilePicture(file: cover?.file, edge: 160, version: cover?.changed) { Image(systemName: book.isRemote ? "icloud.and.arrow.down" : "book.closed").font(.title2).foregroundStyle(.tertiary) }
        }
    }
}

/// The title of a book as the user may enter it.
public enum BookTitle {
    static let longest = 200
    /// What the book is called where it is shown: by the name of its file, if it has no title.
    public static func shown(_ title: String, file: String) -> String { title.contains { !$0.isWhitespace } ? title : file }
}
