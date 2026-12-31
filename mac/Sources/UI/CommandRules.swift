// Which commands a book takes for an asset or a spread, and for which of those that are chosen. Every menu, toolbar, key and accessibility action asks here twice: as it offers a
// command, and again as the command is chosen, since the book may be another one by then.

// MARK: - Assets

/// What can be done with assets of a book.
public enum AssetCommand: Hashable, Sendable {
    case edit, quickLook, placeOnCurrentSpread, rename, copyIntoBook, reveal, openInApp
    /// A sheet that has the asset, as the sidebar counts them.
    case goTo(Int)
    case showInLightroom, refreshLightroom, showInPhotos
    /// For one that cannot be had.
    case launchLightroom, allowPhotos, retry, locate, locateFolder
    case remove

    /// It changes the book, so one that takes no edits does not have it.
    public var isEdit: Bool {
        switch self {
        case .edit, .placeOnCurrentSpread, .rename, .copyIntoBook, .locate, .locateFolder, .remove: true
        case .quickLook, .reveal, .openInApp, .goTo, .showInLightroom, .refreshLightroom, .showInPhotos, .launchLightroom, .allowPhotos, .retry: false
        }
    }
}

/// What the rules have to know of an asset, wherever it is listed.
public struct AssetSubject: Equatable, Sendable {
    public let kind: AssetKind, id: String
    /// `package`, `linked`, `lightroom` or `photos`
    public var provider: String?
    /// Nil while it is not known, else as `PictureReport.State` has it.
    public var state: String?
    /// It is being fetched. Its state is no failure then, whatever it says.
    public var isPending = false
    /// What its provider offers while it cannot be had: "locate", "locate-folder", "launch", "allow".
    public var repairs: [String] = []
    /// There is a file on this device to look at.
    public var hasFile = false
    /// The sheets that have it.
    public var sheets: [Int] = []

    public init(kind: AssetKind, id: String, provider: String? = nil, state: String? = nil, isPending: Bool = false, repairs: [String] = [], hasFile: Bool = false, sheets: [Int] = []) {
        (self.kind, self.id, self.provider, self.state) = (kind, id, provider, state)
        (self.isPending, self.repairs, self.hasFile, self.sheets) = (isPending, repairs, hasFile, sheets)
    }
    public init(_ item: AssetItem) {
        self.init(kind: item.kind, id: item.source, provider: item.provider, state: item.state, isPending: item.isPending, repairs: item.repairs, hasFile: item.path != nil,
                  sheets: item.places.compactMap(\.sheet))
    }
    public init(_ asset: AssetStripModel.Asset) {
        let isPending = if case .photo(let photo) = asset { photo.sourcePending == true } else { false }
        self.init(kind: asset.kind, id: asset.id, provider: asset.provider, state: asset.sourceState, isPending: isPending, repairs: asset.repairs ?? ["locate", "locate-folder"],
                  hasFile: asset.path != nil, sheets: asset.places.map(\.sheet))
    }

    public var isInBook: Bool { provider == nil || provider == "package" }
    public var isAvailable: Bool { state == nil || state == "available" }
    /// It was looked for and cannot be had. Only then is there something to repair.
    public var isBroken: Bool { !isAvailable && !isPending }
}

/// What the book and its window can do now.
public struct AssetCommandContext: Equatable, Sendable {
    public var acceptsEdits: Bool
    /// A sheet is open that can take a photo or a text.
    public var canPlace: Bool
    public var supportsLightroom: Bool

    public init(acceptsEdits: Bool, canPlace: Bool = false, supportsLightroom: Bool = true) {
        (self.acceptsEdits, self.canPlace, self.supportsLightroom) = (acceptsEdits, canPlace, supportsLightroom)
    }
}

public enum AssetCommandRules {
    public struct Offer: Equatable, Sendable {
        /// Those of the chosen assets that the command is for.
        public let subjects: [AssetSubject]
        public let isEnabled: Bool
    }

    /// Nil where the command has no place, as Locate… for an asset that is there: a menu leaves it out.
    public static func offer(_ command: AssetCommand, for chosen: [AssetSubject], in context: AssetCommandContext) -> Offer? {
        guard let first = chosen.first else { return nil }
        let isOne = chosen.count == 1
        func offer(_ subjects: [AssetSubject], if isPossible: Bool = true) -> Offer? {
            subjects.isEmpty ? nil : Offer(subjects: subjects, isEnabled: isPossible && (context.acceptsEdits || !command.isEdit))
        }
        func from(_ provider: String) -> [AssetSubject] { chosen.filter { $0.provider == provider } }
        func broken(_ repair: String) -> [AssetSubject] { chosen.filter { $0.isBroken && $0.repairs.contains(repair) } }

        switch command {
        case .edit: return isOne && first.kind == .text ? offer(chosen, if: first.hasFile || first.provider == "linked") : nil
        case .quickLook: return offer(chosen, if: chosen.contains(where: \.hasFile))
        case .placeOnCurrentSpread: return first.kind == .file ? nil : offer(chosen.filter { $0.kind == first.kind }, if: context.canPlace)
        // A linked original keeps its name.
        case .rename: return isOne && first.kind != .photo ? offer(chosen, if: first.isInBook && first.isAvailable) : nil
        case .copyIntoBook: return offer(chosen.filter { !$0.isInBook })
        case .reveal: return offer(chosen, if: chosen.allSatisfy(\.hasFile))
        case .openInApp: return isOne && first.kind == .text ? offer(chosen, if: first.hasFile) : nil
        case .goTo(let sheet): return isOne && first.sheets.contains(sheet) ? offer(chosen) : nil
        case .showInLightroom:
            // Lightroom can show one while its catalog can be reached and still holds it.
            return context.supportsLightroom ? offer(from("lightroom"), if: from("lightroom").contains { $0.state != "offline" && $0.state != "missing" }) : nil
        case .refreshLightroom: return context.supportsLightroom ? offer(from("lightroom").filter(\.isAvailable)) : nil
        case .showInPhotos: return offer(from("photos"), if: from("photos").contains { $0.state != "denied" && $0.state != "missing" })
        case .launchLightroom: return context.supportsLightroom ? offer(broken("launch")) : nil
        case .allowPhotos: return offer(broken("allow"))
        // Where no provider offers anything better.
        case .retry: return broken("locate").isEmpty && broken("locate-folder").isEmpty ? offer(chosen.filter(\.isBroken)) : nil
        case .locate: return isOne ? offer(broken("locate")) : nil
        case .locateFolder: return offer(broken("locate-folder"))
        case .remove: return offer(chosen)
        }
    }

    public static func allows(_ command: AssetCommand, for chosen: [AssetSubject], in context: AssetCommandContext) -> Bool { offer(command, for: chosen, in: context)?.isEnabled == true }
}

// MARK: - Spreads

/// What can be done with the spreads of a book, as the sidebar, the menus, the keys and the page ask for it. It goes with the IDs of the sheets it is for, which stay the same while
/// their places change.
public enum SpreadCommand: Hashable, Sendable {
    case newSpread, duplicate, delete, moveUp, moveDown, moveToStart, moveToEnd, swapPages
    /// Behind another sheet, the cover among them; nil puts it first.
    case move(after: String?)
    case chooseLayout(String)
    /// The cover is shown on the canvas, or not. It changes nothing of the book.
    case toggleCover
}

/// The book as its window has it now.
public struct SpreadCommandContext {
    public let state: SidebarState?
    public let acceptsEdits: Bool
    /// What several spreads can do together (`SidebarModel.groupActions`).
    public let groupActions: ((Set<String>) -> SidebarSheetActions)?

    public init(_ state: SidebarState?, acceptsEdits: Bool, groupActions: ((Set<String>) -> SidebarSheetActions)? = nil) {
        (self.state, self.acceptsEdits, self.groupActions) = (state, acceptsEdits, groupActions)
    }
}

public enum SpreadCommandRules {
    /// Whether the book takes the command for these sheets, by their IDs: one that is gone by now takes none.
    public static func allows(_ command: SpreadCommand, on sheets: [String], in context: SpreadCommandContext) -> Bool {
        guard let state = context.state else { return false }
        if command == .toggleCover { return state.ids.contains(cover) }
        guard context.acceptsEdits else { return false }
        // It is the first one, behind no other or behind the cover.
        if command == .newSpread, state.isWithoutSpreads { return sheets.allSatisfy(state.ids.contains) }
        let places = sheets.compactMap { state.ids.firstIndex(of: $0) }
        guard let place = places.first, places.count == sheets.count, !sheets.contains(cover) || command == .newSpread else { return false }
        guard places.count == 1 else { return context.groupActions.map { allows(command, $0(Set(sheets))) } ?? false }

        switch command {
        case .move(let other): return self.place(of: sheets[0], after: other, in: state.ids).map { canMove(from: place, to: $0, state) } ?? false
        case .swapPages: return state.swappable.indices.contains(place) && state.swappable[place]
        case .chooseLayout(let layout): return state.layouts(at: place).choices.contains { $0.id == layout }
        default: return allows(command, state.actions(at: place))
        }
    }

    /// "Delete Spread", or for several "Delete 12 Spreads", as the Electron app names them.
    public static func title(_ verb: String, for count: Int) -> String { count > 1 ? "\(verb) \(count) Spreads" : "\(verb) Spread" }

    private static let cover = ".cover"

    /// Where a sheet will be once it is behind the other one; nil if the book lacks one of them.
    static func place(of sheet: String, after other: String?, in ids: [String]) -> Int? {
        guard let from = ids.firstIndex(of: sheet) else { return nil }
        guard let other else { return 0 }
        return other == sheet ? nil : ids.firstIndex(of: other).map { $0 < from ? $0 + 1 : $0 }
    }

    private static func allows(_ command: SpreadCommand, _ actions: SidebarSheetActions) -> Bool {
        switch command {
        case .newSpread: actions.add
        case .duplicate: actions.duplicate
        case .delete: actions.delete
        case .moveUp: actions.up
        case .moveDown: actions.down
        case .moveToStart: actions.start
        case .moveToEnd: actions.end
        case .move, .swapPages, .chooseLayout, .toggleCover: false
        }
    }

    /// None that has to stay where it is may be in the way.
    private static func canMove(from place: Int, to target: Int, _ state: SidebarState) -> Bool {
        guard state.ids.indices.contains(target), target != place else { return false }
        if target == place - 1, state.actions(at: place).up { return true }
        if target == place + 1, state.actions(at: place).down { return true }
        return (min(place, target)...max(place, target)).allSatisfy { state.movable.indices.contains($0) && state.movable[$0] }
    }
}
