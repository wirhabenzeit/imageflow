import Foundation
import ImageFlowBookCore
import Observation

/// The list of the Asset panel: the assets of the book, and what its tab, filter, search and View settings leave of them, in the order of the tiles.
@MainActor @Observable
public final class AssetStripModel {
    /// One run of tiles: the whole list, or one capture day or time gap with its heading and count.
    public struct Section {
        public let label: String?
        /// "3 photos", "2 of 5 photos", "1 unused photo"
        public let count: String?
        public let assets: [Asset]
    }

    /// What a change asks of the view that shows the list.
    public enum Change {
        /// The same tiles, which may look different.
        case looks
        /// Other tiles, or another order. What was selected stays so where it is still listed.
        case list
        /// Another tab: nothing is selected.
        case tab
    }

    public private(set) var state = AssetState.empty
    public private(set) var activeTab: AssetKind = .photo
    public private(set) var searchText = ""
    public private(set) var viewOptions = AssetViewOptions.standard
    public private(set) var sections: [Section] = []
    /// The providers of the tab's assets and of its filter, in the order of the filter's buttons.
    public private(set) var sources: [String] = []
    /// The marks that the libraries of the book's photos have.
    public private(set) var declaredMarks: Set<AssetViewOptions.Mark> = []
    /// Photos, Texts and Files filter apart: their sources and marks differ.
    private var filters: [AssetKind: AssetFilter] = [:]
    private var shown: [AssetKind: Int] = [:]
    /// One row of small tiles without a header or headings.
    public var isCompact = false {
        didSet { if isCompact != oldValue { relist() } }
    }

    /// `before`: the sections until now, which the selection of the view is still about.
    @ObservationIgnored public var onChange: ((_ change: Change, _ before: [Section]) -> Void)?
    /// Before `onChange`; the header fits its controls into its width.
    @ObservationIgnored var willTell: (() -> Void)?
    /// The View settings that the user had for the book in the Electron app, while it has none here.
    @ObservationIgnored public var viewOptionsBefore: (() -> AssetViewOptions?)?
    /// The key in the user defaults of the book whose View settings are loaded.
    @ObservationIgnored private var viewDefaultsKey: String?
    /// The assets of each tab in the order of its tiles, whatever the search and the filter hide. A search only filters them; they are made again once `state` or
    /// the setting they follow is another. Nil until a tab needs its own.
    @ObservationIgnored private(set) var photoOrder: PhotoOrder?
    @ObservationIgnored private var textOrder: (sort: AssetViewOptions.TextSort, texts: [TextAsset])?
    @ObservationIgnored private var fileOrder: [FileAsset]?
    /// What `sources` was made of; nil once the assets are others.
    @ObservationIgnored private var sourcesOf: (tab: AssetKind, filter: Set<String>)?

    public init() {}

    // MARK: - What is listed

    public func filter(of kind: AssetKind) -> AssetFilter { filters[kind] ?? .all }
    public var activeFilter: AssetFilter { filter(of: activeTab) }
    /// How many tiles a tab has now.
    public func shownCount(of kind: AssetKind) -> Int { shown[kind] ?? 0 }
    public func totalCount(of kind: AssetKind) -> Int {
        switch kind { case .photo: state.photos.count; case .text: state.texts.count; case .file: state.fileList.count }
    }
    public var visibleCount: Int { shownCount(of: activeTab) }
    public var isGrouped: Bool { !isCompact && activeTab == .photo && viewOptions.grouping != .none }
    /// Only then do the tiles say where each asset comes from.
    public var hasMultipleSources: Bool { sources.count > 1 }
    /// The files whose original is outside the book.
    public var outsideFiles: [FileAsset] { state.fileList.filter { ($0.provider ?? "package") != "package" } }
    /// One is missing that a folder may have.
    public var hasMissingFiles: Bool { state.fileList.contains { ($0.sourceState ?? "available") != "available" && ($0.repairs ?? ["locate-folder"]).contains("locate-folder") } }

    public func asset(_ kind: AssetKind, _ id: String) -> Asset? {
        switch kind {
        case .photo: state.photos.first { $0.id == id }.map(Asset.photo)
        case .text: state.texts.first { $0.id == id }.map(Asset.text)
        case .file: state.fileList.first { $0.id == id }.map(Asset.file)
        }
    }

    // MARK: - Instead of the tiles, when there are none

    /// Empty while there are tiles.
    public var emptyMessage: String {
        guard visibleCount == 0 else { return "" }
        if state.photos.isEmpty && state.texts.isEmpty && state.fileList.isEmpty { return "This book has no assets yet" }
        if activeFilter.isActive { return "No \(activeTab.nounPlural) match the filters" }
        if !searchText.isEmpty { return "No \(activeTab.nounPlural) match “\(searchText)”" }
        switch activeTab { case .photo: return "No photos"; case .text: return "No text clips"; case .file: return "No files" }
    }
    /// The button that shows the assets again, unless there are none.
    public var clearTitle: String? {
        guard visibleCount == 0, !(state.photos.isEmpty && state.texts.isEmpty && state.fileList.isEmpty) else { return nil }
        return activeFilter.isActive ? "Clear Filters" : searchText.isEmpty ? nil : "Clear Search"
    }
    /// Whatever hides every asset goes, the filter and the search.
    public func clear() {
        filters[activeTab] = nil
        searchText = ""
        relist()
    }

    // MARK: - Changes

    /// The book or its assets changed.
    public func apply(_ state: AssetState) {
        let before = sections
        if state.photos != self.state.photos { photoOrder = nil }
        if state.texts != self.state.texts { textOrder = nil }
        if state.fileList != self.state.fileList { fileOrder = nil }
        sourcesOf = nil
        self.state = state
        declaredMarks = Set(state.photos.flatMap { $0.properties ?? [] }.compactMap(AssetViewOptions.Mark.init))
        let hasOtherOptions = loadViewOptions()
        list()
        let isSame = !hasOtherOptions && sections.map { $0.assets.map(\.id) } == before.map { $0.assets.map(\.id) }
        tell(isSame ? .looks : .list, before)
    }

    public func setTab(_ kind: AssetKind) {
        guard kind != activeTab else { return }
        activeTab = kind
        relist(.tab)
    }

    public func setFilter(_ filter: AssetFilter) {
        guard filter != activeFilter else { return }
        filters[activeTab] = filter
        relist()
    }

    public func setSearch(_ text: String) {
        guard text != searchText else { return }
        searchText = text
        relist()
    }

    public func setViewOptions(_ options: AssetViewOptions) {
        guard options != viewOptions else { return }
        let before = viewOptions
        viewOptions = options
        saveViewOptions()
        let isSameList = options.photoSort == before.photoSort && options.textSort == before.textSort && options.grouping == before.grouping && options.gapMinutes == before.gapMinutes
        if isSameList { tell(.looks, sections) } else { relist() }
    }
    public func updateView(_ change: (inout AssetViewOptions) -> Void) {
        var options = viewOptions
        change(&options)
        setViewOptions(options)
    }

    /// The edge of the panel is dragged. `isOver` keeps the height for the book.
    public func setHeight(_ height: Double, isOver: Bool) {
        if viewOptions.height != height { viewOptions.height = height }
        if isOver { saveViewOptions() }
    }

    private func relist(_ change: Change = .list) {
        let before = sections
        list()
        tell(change, before)
    }
    private func tell(_ change: Change, _ before: [Section]) {
        willTell?()
        onChange?(change, before)
    }

    private func list() {
        // The last file removed while its tab was open takes the tab with it.
        if activeTab == .file && !state.offersFiles { activeTab = .photo }
        let state = state, search = AssetSearch(searchText)
        // Of the tabs that are not open only the count is needed.
        let photoFilter = filter(of: .photo), textFilter = filter(of: .text), fileFilter = filter(of: .file)
        let isShownPhoto = { (photo: PhotoAsset) in photoFilter.matches(photo) && search.matches(photo) }
        let isShownText = { (text: TextAsset) in textFilter.matches(text) && search.matches(text) }
        let isShownFile = { (file: FileAsset) in fileFilter.matches(file) && search.matches(file) }
        let photos: Int, texts: Int, files: Int
        if activeTab == .photo {
            let onlyUnused = photoFilter.placement == .unused && photoFilter.chips(for: .photo).count == 1
            (sections, photos) = orderedPhotos().sections(onlyUnused: onlyUnused, where: isShownPhoto)
        } else {
            photos = state.photos.count(where: isShownPhoto)
        }
        if activeTab == .text {
            let shown = orderedTexts().filter(isShownText)
            texts = shown.count
            sections = [Section(label: nil, count: nil, assets: shown.map(Asset.text))]
        } else {
            texts = state.texts.count(where: isShownText)
        }
        if activeTab == .file {
            let shown = orderedFiles().filter(isShownFile)
            files = shown.count
            sections = [Section(label: nil, count: nil, assets: shown.map(Asset.file))]
        } else {
            files = state.fileList.count(where: isShownFile)
        }
        shown = [.photo: photos, .text: texts, .file: files]
        listSources()
    }

    private func listSources() {
        let filter = activeFilter.sources
        if let sourcesOf, sourcesOf == (activeTab, filter) { return }
        let providers: [String?] = switch activeTab {
        case .photo: state.photos.map(\.provider)
        case .text: state.texts.map(\.provider)
        case .file: state.fileList.map(\.provider)
        }
        sources = AssetFilter.orderedSources(providers + filter.map { Optional($0) })
        sourcesOf = (activeTab, filter)
    }

    private func orderedPhotos() -> PhotoOrder {
        let sort = viewOptions.photoSort, grouping = isGrouped ? viewOptions.grouping : .none, minutes = viewOptions.gapMinutes
        if let photoOrder, photoOrder.sort == sort {
            if photoOrder.grouping == grouping, grouping != .gap || photoOrder.gapMinutes == minutes { return photoOrder }
            // Other groups of the same order.
            let order = PhotoOrder(photoOrder.photos, sort: sort, grouping: grouping, gapMinutes: minutes)
            self.photoOrder = order
            return order
        }
        let order = PhotoOrder(AssetListing.sorted(state.photos, by: sort), sort: sort, grouping: grouping, gapMinutes: minutes)
        photoOrder = order
        return order
    }
    private func orderedTexts() -> [TextAsset] {
        if let textOrder, textOrder.sort == viewOptions.textSort { return textOrder.texts }
        let texts = AssetListing.sorted(state.texts, by: viewOptions.textSort)
        textOrder = (viewOptions.textSort, texts)
        return texts
    }
    private func orderedFiles() -> [FileAsset] {
        if let fileOrder { return fileOrder }
        let files = AssetListing.sorted(state.fileList)
        fileOrder = files
        return files
    }
    private static func count(shown: Int, total: Int, onlyUnused: Bool) -> String {
        (shown == total ? "\(total)" : "\(shown) of \(total)") + (onlyUnused ? " unused " : " ") + (shown == 1 && total == 1 ? "photo" : "photos")
    }

    // MARK: - View settings, which each book has of its own

    /// Whether they are others now.
    private func loadViewOptions() -> Bool {
        let key = state.book.map { "AssetStrip.view." + $0 }
        guard key != viewDefaultsKey else { return false }
        viewDefaultsKey = key
        guard let key else { return false }
        let own = ViewOptionsStore.data(key).flatMap { try? JSONDecoder().decode(AssetViewOptions.self, from: $0) }
        guard let stored = own ?? viewOptionsBefore?(), stored != viewOptions else { return false }
        viewOptions = stored
        return true
    }
    private func saveViewOptions() {
        guard let key = viewDefaultsKey, let data = try? JSONEncoder().encode(viewOptions) else { return }
        ViewOptionsStore.set(data, key)
    }
}

extension AssetStripModel {
    /// Every photo of the book in the order of the tiles, and the runs that they form: a day or a gap each, or all of them. The runs come from every photo, so a hidden
    /// photo still holds its day and the count.
    @MainActor
    final class PhotoOrder {
        private struct Run {
            let label: String?
            /// Where its photos are in `photos`.
            let places: [Int]
            let assets: [Asset]
        }
        let photos: [PhotoAsset]
        let sort: AssetViewOptions.PhotoSort
        let grouping: AssetViewOptions.Grouping
        let gapMinutes: Int
        private let runs: [Run]

        /// `photos`: in the order of `sort`.
        init(_ photos: [PhotoAsset], sort: AssetViewOptions.PhotoSort, grouping: AssetViewOptions.Grouping, gapMinutes: Int) {
            (self.photos, self.sort, self.grouping, self.gapMinutes) = (photos, sort, grouping, gapMinutes)
            guard grouping != .none else {
                runs = [Run(label: nil, places: Array(photos.indices), assets: photos.map(Asset.photo))]
                return
            }
            let places = Dictionary(zip(photos.map(\.id), photos.indices)) { first, _ in first }
            runs = AssetListing.runs(photos, by: grouping, gapMinutes: gapMinutes).map { group in
                Run(label: group.label, places: group.photos.compactMap { places[$0.id] }, assets: group.photos.map(Asset.photo))
            }
        }

        /// What is left of the runs, and how many photos.
        func sections(onlyUnused: Bool, where isShown: (PhotoAsset) -> Bool) -> (sections: [Section], count: Int) {
            let shown = photos.map(isShown), count = shown.count { $0 }
            guard grouping != .none else { return ([Section(label: nil, count: nil, assets: assets(of: runs[0], shown))], count) }
            return (runs.compactMap { run in
                let assets = assets(of: run, shown)
                return assets.isEmpty ? nil : Section(label: run.label, count: AssetStripModel.count(shown: assets.count, total: run.assets.count, onlyUnused: onlyUnused), assets: assets)
            }, count)
        }
        private func assets(of run: Run, _ shown: [Bool]) -> [Asset] {
            let count = run.places.count { shown[$0] }
            if count == run.places.count { return run.assets }
            if count == 0 { return [] }
            return zip(run.places, run.assets).compactMap { shown[$0] ? $1 : nil }
        }
    }

    /// An asset of any kind, as its tile and its menu need it.
    public enum Asset {
        case photo(PhotoAsset)
        case text(TextAsset)
        case file(FileAsset)

        public var kind: AssetKind {
            switch self { case .photo: .photo; case .text: .text; case .file: .file }
        }
        public var id: String {
            switch self { case .photo(let photo): photo.id; case .text(let text): text.id; case .file(let file): file.id }
        }
        public var title: String {
            switch self { case .photo(let photo): photo.title; case .text(let text): text.title.isEmpty ? text.fileName : text.title; case .file(let file): file.fileName }
        }
        public var places: [AssetPlace] {
            switch self { case .photo(let photo): photo.places ?? []; case .text(let text): text.places ?? []; case .file(let file): file.places ?? [] }
        }
        /// The file to look at: of a photo its preview, if the original is not here.
        public var path: String? {
            switch self { case .photo(let photo): photo.originalPath ?? photo.thumbnailPath; case .text(let text): text.originalPath; case .file(let file): file.originalPath }
        }
        /// `package`, `linked`, `lightroom` or `photos`
        public var provider: String? {
            switch self { case .photo(let photo): photo.provider; case .text(let text): text.provider; case .file(let file): file.provider }
        }
        /// Nil while it is not known.
        public var sourceState: String? {
            switch self { case .photo(let photo): photo.sourceState; case .text(let text): text.sourceState; case .file(let file): file.sourceState }
        }
        /// What its provider offers while it cannot be had.
        public var repairs: [String]? {
            switch self { case .photo(let photo): photo.repairs; case .text(let text): text.repairs; case .file(let file): file.repairs }
        }
    }
}

/// Where the strip keeps how each book is viewed: the app's preferences. A check keeps it for its own run only, as it does the panels' sizes (`PanelPreferences`): none
/// then sees what another one left there, or what the user chose for a book of the same name.
@MainActor
private enum ViewOptionsStore {
    private static var ofCheck: [String: Data] = [:]
    static func data(_ key: String) -> Data? { CheckMode.isOn ? ofCheck[key] : UserDefaults.standard.data(forKey: key) }
    static func set(_ data: Data, _ key: String) {
        if CheckMode.isOn { ofCheck[key] = data } else { UserDefaults.standard.set(data, forKey: key) }
    }
}
