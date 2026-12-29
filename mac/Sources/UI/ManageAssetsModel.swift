import Foundation
import Observation

/// The window with every asset of the book in one list (src/AssetsWindow.tsx), and the files that the book does not use any more.
@MainActor @Observable
public final class ManageAssetsModel {
    public enum Command: Hashable, Sendable {
        case quickLook, edit, open, reveal, rename, copy, remove, showInLightroom, refresh, showInPhotos, launchLightroom, allowPhotos, locate, locateFolder, importFiles
        /// A sheet, as the sidebar counts them.
        case goTo(Int)

        /// Nil for one that is about no asset.
        var rule: AssetCommand? {
            switch self {
            case .quickLook: .quickLook
            case .edit: .edit
            case .open: .openInApp
            case .reveal: .reveal
            case .rename: .rename
            case .copy: .copyIntoBook
            case .remove: .remove
            case .showInLightroom: .showInLightroom
            case .refresh: .refreshLightroom
            case .showInPhotos: .showInPhotos
            case .launchLightroom: .launchLightroom
            case .allowPhotos: .allowPhotos
            case .locate: .locate
            case .locateFolder: .locateFolder
            case .goTo(let sheet): .goTo(sheet)
            case .importFiles: nil
            }
        }
    }
    /// A file of the book's folder that nothing in the book names.
    public struct UnusedFile: Identifiable, Equatable, Sendable {
        public let id: String, name: String, size: Int
        public init(id: String, name: String, size: Int) { (self.id, self.name, self.size) = (id, name, size) }
    }

    /// In the order of the strip, the photos first.
    public private(set) var items: [AssetItem] = []
    /// Nil for all.
    public var kind: AssetKind?
    public var needsAttentionOnly = false
    public var placement = AssetFilter.Placement.all
    public var search = ""
    public var selection: Set<AssetItem.ID> = []
    public var order: [KeyPathComparator<AssetItem>] = []
    public var isEnabled = true
    /// What is going on, as "Copying 3 of 20…", and what ends it.
    public var progress: String?
    /// What became of the last command.
    public var notice: String?
    @ObservationIgnored public var onCancel: (() -> Void)?
    @ObservationIgnored public var onCommand: ((Command, [AssetItem]) -> Void)?

    public private(set) var unusedFiles: [UnusedFile] = []
    /// Those of them that the user chose to move to the Trash: none before that.
    public var chosenFiles: Set<String> = []
    public var showsUnusedFiles = false
    @ObservationIgnored public var onTrash: (([String]) -> Void)?
    @ObservationIgnored public var onRevealUnused: ((String) -> Void)?

    /// What the device can do, and its words.
    let platform: PlatformCapabilities

    public init(platform: PlatformCapabilities = .current) { self.platform = platform }

    public func show(_ items: [AssetItem]) {
        guard self.items != items else { return }
        self.items = items
        selection.formIntersection(items.map(\.id))
    }
    public func show(unused files: [UnusedFile]) {
        if unusedFiles != files { unusedFiles = files }
        chosenFiles.formIntersection(files.map(\.id))
        if files.isEmpty { showsUnusedFiles = false }
    }

    // MARK: The list

    public var shown: [AssetItem] {
        let filter = AssetFilter(placement: placement)
        let words = search.split(whereSeparator: \.isWhitespace)
        let some = items.filter { item in
            (kind == nil || item.kind == kind) && filter.matchesPlacement(unused: item.isUnused) && (!needsAttentionOnly || item.needsAttention)
                && words.allSatisfy { word in [item.name, item.fileName].contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
        }
        return order.isEmpty ? some : some.sorted(using: order)
    }
    public var isNarrowed: Bool { kind != nil || needsAttentionOnly || placement != .all || !search.isEmpty }
    public func showAll() { (kind, needsAttentionOnly, placement, search) = (nil, false, .all, "") }
    /// The chosen ones that are in view, in its order: nothing is done to what the user does not see.
    public var chosen: [AssetItem] { shown.filter { selection.contains($0.id) } }
    public var summary: String {
        let shown = self.shown, chosen = shown.count { selection.contains($0.id) }, unused = shown.count(where: \.isUnused), pending = shown.count(where: \.isPending)
        return "\(shown.count) of \(items.count)" + (chosen > 0 ? " · \(chosen) selected" : " · \(unused) unused") + (pending > 0 ? " · \(pending) loading" : "")
    }

    // MARK: What the buttons and menus offer

    public struct Choice: Identifiable, Sendable {
        public let command: Command, title: String
        public var isEnabled = true
        /// The assets it is for.
        public let items: [AssetItem]
        public var id: String { title }
    }
    /// While it is copied into, the book takes no edits either.
    private var context: AssetCommandContext { .init(acceptsEdits: isEnabled, supportsLightroom: platform.supportsLightroom) }
    private func offer(_ command: Command, for some: [AssetItem]) -> (items: [AssetItem], isEnabled: Bool)? {
        guard let offer = command.rule.flatMap({ AssetCommandRules.offer($0, for: some.map(AssetSubject.init), in: context) }) else { return nil }
        let ids = Set(offer.subjects.map { AssetItem.key($0.kind, $0.id) })
        return (ids.count == some.count ? some : some.filter { ids.contains($0.id) }, offer.isEnabled)
    }

    /// The buttons of the footer, for the selection or else for all assets.
    public var buttons: [Choice] {
        var buttons: [Choice] = []
        func add(_ command: Command, for some: [AssetItem]? = nil, _ title: (Int) -> String) {
            guard let offer = offer(command, for: some ?? items) else { return }
            buttons.append(Choice(command: command, title: title(offer.items.count), isEnabled: offer.isEnabled, items: offer.items))
        }
        add(.locateFolder) { _ in "Locate Folder…" }
        add(.refresh, for: items.filter(\.isOutOfDate)) { "Refresh \($0) Photo\($0 == 1 ? "" : "s") from Lightroom Classic" }
        add(.launchLightroom) { _ in "Open Lightroom Classic" }
        add(.allowPhotos) { _ in "Allow Access to Photos…" }
        let chosen = self.chosen
        if chosen.isEmpty { add(.copy) { "Copy All \($0) into Book…" } } else if items.contains(where: { !$0.isInBook }) {
            // Also with none to copy among those that are chosen, so that the button does not come and go.
            let some = offer(.copy, for: chosen)
            buttons.append(Choice(command: .copy, title: "Copy \(some?.items.count ?? 0) Selected into Book…", isEnabled: some?.isEnabled ?? false, items: some?.items ?? []))
        }
        return buttons
    }
    /// The menu of these assets, in groups.
    public func menu(for ids: Set<AssetItem.ID>) -> [[Choice]] {
        let some = shown.filter { ids.contains($0.id) }
        guard let first = some.first else { return [] }
        let one = some.count == 1
        var groups: [[Choice]] = [[]]
        func add(_ command: Command, _ title: (Int) -> String) {
            guard let offer = offer(command, for: some) else { return }
            groups[groups.count - 1].append(Choice(command: command, title: title(offer.items.count), isEnabled: offer.isEnabled, items: offer.items))
        }

        add(.edit) { _ in "Edit Text…" }
        add(.quickLook) { $0 == 1 ? "Quick Look" : "Quick Look \($0) Items" }
        if one { for place in first.places { if let sheet = place.sheet { add(.goTo(sheet)) { _ in "Go to " + place.label } } } }
        groups.append([])
        add(.rename) { _ in "Rename…" }
        add(.copy) { $0 == 1 ? "Copy into Book…" : "Copy \($0) into Book…" }
        groups.append([])
        add(.reveal) { _ in platform.showInFileBrowser }
        add(.open) { _ in "Open in Its App" }
        add(.showInLightroom) { _ in "Show in Lightroom Classic" }
        add(.refresh) { _ in "Refresh from Lightroom Classic" }
        add(.showInPhotos) { _ in "Show in Photos" }
        add(.locate) { _ in "Locate…" }
        groups.append([])
        add(.remove) { $0 == 1 ? "Remove from Book" : "Remove \($0) Assets from Book" }
        return groups.filter { !$0.isEmpty }
    }
    /// Those that change the book.
    public static func edits(_ command: Command) -> Bool { command.rule?.isEdit ?? true }
    /// The assets may be others since the choice was offered: it is for those that are left, if they still have it.
    public func run(_ choice: Choice) {
        var items = choice.items
        if choice.command.rule == nil { guard choice.isEnabled, isEnabled else { return } } else {
            let now = Dictionary(self.items.map { ($0.id, $0) }) { first, _ in first }
            guard choice.isEnabled, let offer = offer(choice.command, for: items.compactMap { now[$0.id] }), offer.isEnabled else { return }
            items = offer.items
        }
        notice = nil
        onCommand?(choice.command, items)
    }

    // MARK: Files the book does not use

    public var leaving: [UnusedFile] { unusedFiles.filter { chosenFiles.contains($0.id) } }
    public static func size(_ files: [UnusedFile]) -> String { files.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file)) }
    public var unusedTitle: String { (unusedFiles.count == 1 ? "1 file" : "\(unusedFiles.count) files") + " the book no longer uses · " + Self.size(unusedFiles) }
    public func trash() {
        let files = leaving.map(\.id)
        if !files.isEmpty { onTrash?(files) }
    }
}
