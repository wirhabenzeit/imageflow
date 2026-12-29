import Foundation
import Observation

/// The window with every asset of the book in one list (src/AssetsWindow.tsx), and the files that the book does not use any more.
@MainActor @Observable
public final class ManageAssetsModel {
    public enum Command: Hashable, Sendable {
        case quickLook, edit, open, reveal, rename, copy, remove, showInLightroom, refresh, showInPhotos, launchLightroom, allowPhotos, locate, locateFolder, importFiles
        /// A sheet, as the sidebar counts them.
        case goTo(Int)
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
    /// The buttons of the footer, for the selection or else for all assets.
    public var buttons: [Choice] {
        var buttons: [Choice] = []
        func add(_ command: Command, _ title: (Int) -> String, _ wanted: (AssetItem) -> Bool) {
            let some = items.filter(wanted)
            if !some.isEmpty { buttons.append(Choice(command: command, title: title(some.count), items: some)) }
        }
        func offers(_ repair: String) -> (AssetItem) -> Bool { { !$0.isAvailable && !$0.isPending && $0.repairs.contains(repair) } }
        add(.locateFolder, { _ in "Locate Folder…" }, offers("locate-folder"))
        if platform.supportsLightroom {
            add(.refresh, { "Refresh \($0) Photo\($0 == 1 ? "" : "s") from Lightroom Classic" }) { $0.isOutOfDate && $0.provider == "lightroom" }
            add(.launchLightroom, { _ in "Open Lightroom Classic" }, offers("launch"))
        }
        add(.allowPhotos, { _ in "Allow Access to Photos…" }, offers("allow"))
        let chosen = self.chosen
        if chosen.isEmpty { add(.copy, { "Copy All \($0) into Book…" }) { !$0.isInBook } } else {
            let some = chosen.filter { !$0.isInBook }
            if items.contains(where: { !$0.isInBook }) { buttons.append(Choice(command: .copy, title: "Copy \(some.count) Selected into Book…", isEnabled: !some.isEmpty, items: some)) }
        }
        return buttons
    }
    /// The menu of these assets, in groups.
    public func menu(for ids: Set<AssetItem.ID>) -> [[Choice]] {
        let some = shown.filter { ids.contains($0.id) }
        guard let first = some.first else { return [] }
        let one = some.count == 1
        func title(_ word: String, _ rest: String = "") -> String { one ? word + rest : word + " \(some.count)" + (rest.isEmpty ? " Items" : rest) }
        var groups: [[Choice]] = [[]]
        func add(_ command: Command, _ title: String, isEnabled: Bool = true, _ items: [AssetItem]? = nil) { groups[groups.count - 1].append(Choice(command: command, title: title, isEnabled: isEnabled, items: items ?? some)) }

        if one, first.kind == .text { add(.edit, "Edit Text…") }
        add(.quickLook, title("Quick Look"), isEnabled: some.contains { $0.path != nil })
        if one { for place in first.places { if let sheet = place.sheet { add(.goTo(sheet), "Go to " + place.label) } } }
        groups.append([])
        if one, first.kind != .photo { add(.rename, "Rename…", isEnabled: first.isInBook && first.isAvailable) }
        let outside = some.filter { !$0.isInBook }
        if !outside.isEmpty { add(.copy, outside.count == 1 ? "Copy into Book…" : "Copy \(outside.count) into Book…", outside) }
        groups.append([])
        add(.reveal, platform.showInFileBrowser, isEnabled: some.allSatisfy { $0.path != nil })
        if one, first.kind == .text { add(.open, "Open in Its App", isEnabled: first.path != nil) }
        let lightroom = platform.supportsLightroom ? some.filter { $0.provider == "lightroom" } : [], photos = some.filter { $0.provider == "photos" }
        if !lightroom.isEmpty { add(.showInLightroom, "Show in Lightroom Classic", isEnabled: lightroom.contains { !["offline", "missing"].contains($0.state) }, lightroom) }
        if lightroom.contains(where: \.isAvailable) { add(.refresh, "Refresh from Lightroom Classic", lightroom.filter(\.isAvailable)) }
        if !photos.isEmpty { add(.showInPhotos, "Show in Photos", isEnabled: photos.contains { !["denied", "missing"].contains($0.state) }, photos) }
        if one, !first.isAvailable, !first.isPending, first.repairs.contains("locate") { add(.locate, "Locate…") }
        groups.append([])
        add(.remove, one ? "Remove from Book" : "Remove \(some.count) Assets from Book")
        return groups.filter { !$0.isEmpty }
    }
    /// Those that change the book.
    public static func edits(_ command: Command) -> Bool {
        switch command {
        case .edit, .rename, .copy, .remove, .locate, .locateFolder, .importFiles: true
        default: false
        }
    }
    public func run(_ choice: Choice) {
        guard choice.isEnabled, isEnabled || !Self.edits(choice.command) else { return }
        notice = nil
        onCommand?(choice.command, choice.items)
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
