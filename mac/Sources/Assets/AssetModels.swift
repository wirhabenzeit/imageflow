import Foundation

/// What the asset strip shows: the project's photos, its text clips, or the files of file parameters.
enum AssetKind: String, Codable, Equatable {
    case photo
    case text
    case file
}

/// A sheet that shows (or sets aside) an asset, for Go to Page: the label a person reads and the sidebar's
/// sheet index.
struct AssetPlace: Codable, Equatable {
    let label: String
    let sheet: Int
}

/// One photo of the book, as the document service reports it.
///
/// The optional fields decode as nil when the JSON omits them or sends null, so a smaller or older payload
/// still materializes; only `id`, `title`, `fileName`, `usage` and `unused` are required.
struct PhotoAsset: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let fileName: String
    /// Downsampled preview file, when one exists; the strip decodes this first and falls back to the original.
    let thumbnailPath: String?
    let originalPath: String?
    /// Lightroom-style star rating; nil or 0 means unrated.
    let rating: Int?
    /// Lightroom-style flag: "pick" or "reject".
    let flag: String?
    /// Short, human-readable placement such as "Page 3"; empty means the photo is not placed.
    let usage: String
    let unused: Bool
    /// Width divided by height, when known; tiles keep the preview's shape with it.
    let aspectRatio: Double?
    /// Lightroom colour label (`red`, `yellow`, `green`, `blue`, `purple`).
    var color: String? = nil
    /// Apple Photos favourite.
    var favorite: Bool? = nil
    /// Where the photo comes from: `package`, `linked`, `lightroom` or `photos`.
    var provider: String? = nil
    /// The source's state as the Electron asset menu sees it: `available`, `missing`, `unapproved`, `denied`,
    /// `unreadable`, `offline` or `needs-sign-in`. Nil while an older payload carries none.
    var sourceState: String? = nil
    /// Why the source cannot be read, as the Electron menu quotes it; nil while it can.
    var sourceProblem: String? = nil
    /// The repairs the source's provider offers while it is unavailable: `locate`, `locate-folder`, `launch`.
    var repairs: [String]? = nil
    /// The mark kinds the photo's provider declares (`stars`, `flag`, `color`, `heart`). A property filter asks
    /// only photos whose provider declares it (ADR 0014): a minimum rating leaves photos of other sources shown.
    /// Nil (an older payload) declares every kind.
    var properties: [String]? = nil
    /// The keywords/tags the photo's provider reports (Apple Photos' addon reads them; Lightroom Classic's
    /// plugin reports none), so the strip's search can reach them.
    var keywords: [String]? = nil
    /// The caption the photo's provider reports (ADR 0011), for the strip's search.
    var caption: String? = nil
    /// Capture wall time, `YYYY-MM-DDTHH:MM:SS`; nil when undated.
    var captured: String? = nil
    var capturedEstimated: Bool? = nil
    /// Position in import order.
    var importIndex: Int? = nil
    var places: [AssetPlace]? = nil

    func declares(_ kind: String) -> Bool { properties?.contains(kind) ?? true }
}

/// One text clip of the book, as the document service reports it. The optionals tolerate missing keys like
/// `PhotoAsset`'s do.
struct TextAsset: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let fileName: String
    /// A couple of lines of preview text shown on the tile.
    let excerpt: String
    let words: Int
    let originalPath: String?
    /// Short, human-readable placement such as "Page 3"; empty means the clip is not placed.
    let usage: String
    let unused: Bool
    /// `package` or `linked`.
    var provider: String? = nil
    /// The text's source state, problem and repairs, as `PhotoAsset.sourceState` carries them.
    var sourceState: String? = nil
    var sourceProblem: String? = nil
    var repairs: [String]? = nil
    var importIndex: Int? = nil
    var places: [AssetPlace]? = nil
}

/// One file of the book's file parameters (a GPX track and the like), as the document service reports
/// it. The optionals tolerate missing keys as `PhotoAsset`'s do.
struct FileAsset: Codable, Equatable, Identifiable {
    let id: String
    let fileName: String
    /// The readable original on disk, for Quick Look and Show in Finder.
    let originalPath: String?
    /// The parameters' assignments as a person reads them ("Pages 2, 5" or "Book settings"); empty when unused.
    let usage: String
    let unused: Bool
    /// `package` or `linked`.
    var provider: String? = nil
    /// The file's source state, problem and repairs, as `PhotoAsset.sourceState` carries them.
    var sourceState: String? = nil
    var sourceProblem: String? = nil
    var repairs: [String]? = nil
    var places: [AssetPlace]? = nil
}

/// Everything the strip can show, as one Codable snapshot the controller pushes through `apply`.
struct AssetState: Codable, Equatable {
    let photos: [PhotoAsset]
    let texts: [TextAsset]
    /// The book's files of file parameters; nil while an older payload carries none.
    var files: [FileAsset]? = nil
    /// The extensions the template's file parameters accept, as the Files tab's Import… offers them; nil
    /// when the book cannot take files at all.
    var fileTypes: [String]? = nil
    /// The book's identity for per-book view settings.
    var book: String? = nil
    /// The book's own import policy (ADR 0011): what "Import…" and a plain drop do — `copy` or `link`.
    var importMode: String? = nil

    static let empty = AssetState(photos: [], texts: [])

    /// The book's import policy as a drop or the panel defaults to: copy unless the book says it links.
    var importPolicy: String { importMode == "link" ? "link" : "copy" }

    /// The files the service reported, or none for an older payload.
    var fileList: [FileAsset] { files ?? [] }

    /// Whether the Files tab is offered at all: the template's file parameters accept something, or the
    /// book already holds files (Sources.tsx `hasAssets`).
    var offersFiles: Bool { !(fileTypes ?? []).isEmpty || !fileList.isEmpty }
}

// MARK: - Filter

/// The Lightroom colour labels, in the order the Electron filter lists them.
enum AssetColorLabel: String, CaseIterable, Codable {
    case red, yellow, green, blue, purple

    var title: String { rawValue.capitalized }
}

/// The strip's filter, the native counterpart of src/photo-filter.ts's `PhotoFilter`: placement and source
/// for photos and texts alike, curation marks for photos. A mark filter asks only photos whose provider
/// declares that mark, as `photoFilterPredicate` does; texts never carry marks.
struct AssetFilter: Equatable, Codable {
    enum Placement: String, Codable { case all, unused, placed }
    enum Flag: String, Codable { case any, picked, notRejected, rejected }

    var placement = Placement.all
    /// Minimum star rating; 0 for none.
    var minRating = 0
    var flag = Flag.any
    /// Any of these colour labels; empty for none.
    var colors: Set<AssetColorLabel> = []
    var favoritesOnly = false
    /// Providers whose assets show; empty shows all.
    var sources: Set<String> = []

    static let all = AssetFilter()
    static let unused = AssetFilter(placement: .unused)
    static let placed = AssetFilter(placement: .placed)

    /// What highlights the Filter button and enables Clear Filters.
    var isActive: Bool { self != .all }

    func matches(_ photo: PhotoAsset) -> Bool {
        guard matchesPlacement(unused: photo.unused), matchesSource(photo.provider) else { return false }
        if minRating > 0, photo.declares("stars"), (photo.rating ?? 0) < minRating { return false }
        if photo.declares("flag") {
            switch flag {
            case .any: break
            case .picked: if photo.flag != "pick" { return false }
            case .rejected: if photo.flag != "reject" { return false }
            case .notRejected: if photo.flag == "reject" { return false }
            }
        }
        if !colors.isEmpty, photo.declares("color"),
           !(photo.color.flatMap(AssetColorLabel.init(rawValue:)).map(colors.contains) ?? false) { return false }
        if favoritesOnly, photo.declares("heart"), photo.favorite != true { return false }
        return true
    }

    func matches(_ text: TextAsset) -> Bool {
        matchesPlacement(unused: text.unused) && matchesSource(text.provider)
    }

    func matches(_ file: FileAsset) -> Bool {
        matchesPlacement(unused: file.unused) && matchesSource(file.provider)
    }

    private func matchesPlacement(unused: Bool) -> Bool {
        switch placement {
        case .all: true
        case .unused: unused
        case .placed: !unused
        }
    }

    private func matchesSource(_ provider: String?) -> Bool {
        sources.isEmpty || sources.contains(provider ?? "")
    }

    /// The source names the Electron filter's pills use.
    static func sourceTitle(_ source: String) -> String {
        switch source {
        case "package": "In Book"
        case "linked": "Linked"
        case "lightroom": "Lightroom Classic"
        case "photos": "Apple Photos"
        default: "Other"
        }
    }

    /// The distinct sources among `providers`, in the Electron pills' order (photo-filter.ts `orderedSources`).
    static func orderedSources(_ providers: [String?]) -> [String] {
        let order = ["package", "linked", "lightroom", "photos"]
        let rank = { (source: String) in order.firstIndex(of: source) ?? order.count }
        return Set(providers.compactMap { $0 }).sorted { (rank($0), $0) < (rank($1), $1) }
    }

    /// A short description of what is in effect, for the Filter button's tooltip and accessibility value.
    func summary(for kind: AssetKind) -> String {
        var parts: [String] = []
        switch placement {
        case .all: break
        case .unused: parts.append("Unused")
        case .placed: parts.append("Used")
        }
        if !sources.isEmpty { parts.append(Self.orderedSources(Array(sources)).map(Self.sourceTitle).joined(separator: ", ")) }
        if kind == .photo {
            if minRating > 0 { parts.append(String(repeating: "★", count: minRating) + (minRating < 5 ? "+" : "")) }
            switch flag {
            case .any: break
            case .picked: parts.append("Picked")
            case .rejected: parts.append("Rejected")
            case .notRejected: parts.append("Not Rejected")
            }
            if !colors.isEmpty {
                parts.append(AssetColorLabel.allCases.filter(colors.contains).map(\.title).joined(separator: ", "))
            }
            if favoritesOnly { parts.append("Favorites") }
        }
        return parts.joined(separator: " · ")
    }

    /// One removable chip of the bar, the native counterpart of a photo-filter.ts `FilterChip`: what it
    /// reads, what its tooltip says, the origins it starts with, and the filter without it.
    struct Chip: Equatable {
        let key: String
        let label: String
        let title: String
        /// The sources the chip's mark belongs to, for the leading badges; nil for the chip itself.
        let origins: [String]?
        let remove: AssetFilter
    }

    /// The chips of this filter, in the popover's order (photo-filter.ts `filterChips`): placement, the
    /// sources, then each mark. A mark chip carries its provider's origin.
    func chips(for kind: AssetKind) -> [Chip] {
        var chips: [Chip] = []
        switch placement {
        case .all: break
        case .unused:
            chips.append(Chip(key: "placement", label: "Unused", title: "Only \(kind.nounPlural) not placed in the book",
                              origins: nil, remove: AssetFilter(placement: .all, minRating: minRating, flag: flag,
                                colors: colors, favoritesOnly: favoritesOnly, sources: sources)))
        case .placed:
            chips.append(Chip(key: "placement", label: "Used", title: "Only \(kind.nounPlural) placed in the book",
                              origins: nil, remove: AssetFilter(placement: .all, minRating: minRating, flag: flag,
                                colors: colors, favoritesOnly: favoritesOnly, sources: sources)))
        }
        if !sources.isEmpty {
            let ordered = Self.orderedSources(Array(sources))
            chips.append(Chip(key: "sources", label: ordered.map(Self.sourceTitle).joined(separator: ", "),
                              title: "Only \(kind.nounPlural) from " + ordered.map(Self.sourceTitle).joined(separator: ", "),
                              origins: ordered,
                              remove: AssetFilter(placement: placement, minRating: minRating, flag: flag,
                                colors: colors, favoritesOnly: favoritesOnly, sources: [])))
        }
        if kind == .photo {
            if minRating > 0 {
                chips.append(Chip(key: "rating", label: String(repeating: "★", count: minRating) + (minRating < 5 ? "+" : ""),
                                  title: "Photos with \(minRating) star\(minRating == 1 ? "" : "s")\(minRating < 5 ? " or more" : "")",
                                  origins: nil, remove: AssetFilter(placement: placement, minRating: 0, flag: flag,
                                    colors: colors, favoritesOnly: favoritesOnly, sources: sources)))
            }
            if flag != .any {
                let label = flag == .picked ? "Picked" : flag == .rejected ? "Rejected" : "Not Rejected"
                chips.append(Chip(key: "flag", label: label,
                                  title: "Only \(flag == .picked ? "picked" : flag == .rejected ? "rejected" : "not rejected") photos",
                                  origins: nil, remove: AssetFilter(placement: placement, minRating: minRating, flag: .any,
                                    colors: colors, favoritesOnly: favoritesOnly, sources: sources)))
            }
            if !colors.isEmpty {
                let names = AssetColorLabel.allCases.filter(colors.contains)
                chips.append(Chip(key: "colors", label: names.map(\.title).joined(separator: ", "),
                                  title: "Photos with a \(names.map(\.title).joined(separator: " or ").lowercased()) label",
                                  origins: nil, remove: AssetFilter(placement: placement, minRating: minRating, flag: flag,
                                    colors: [], favoritesOnly: favoritesOnly, sources: sources)))
            }
            if favoritesOnly {
                chips.append(Chip(key: "favorites", label: "Favorites", title: "Favorite photos only",
                                  origins: nil, remove: AssetFilter(placement: placement, minRating: minRating, flag: flag,
                                    colors: colors, favoritesOnly: false, sources: sources)))
            }
        }
        return chips
    }
}

extension AssetKind {
    /// The noun the strip's empty state and chips name the tab's assets by.
    var nounPlural: String {
        switch self {
        case .photo: "photos"
        case .text: "texts"
        case .file: "files"
        }
    }
}

// MARK: - View options

/// The strip's View settings, the native counterpart of src/photo-view.ts's `PhotoView`. Persisted per book.
struct AssetViewOptions: Codable, Equatable {
    enum PhotoSort: String, Codable, CaseIterable { case capture, name, importOrder }
    enum TextSort: String, Codable, CaseIterable { case name, importOrder }
    enum Grouping: String, Codable { case none, day, gap }

    var photoSort = PhotoSort.capture
    var textSort = TextSort.importOrder
    var grouping = Grouping.none
    /// Minutes without a photo that start a new group while grouping by time gap (1…10080).
    var gapMinutes = 120
    var showCaptureTime = false
    /// Whether the tiles carry a badge for where an asset comes from (photo-view.ts `showSource`).
    var showSourceIndicators = true
    /// Thumbnail size from 0 (smallest one-row tiles) to 1 (largest, filling the strip).
    var tileScale = 1.0

    static let standard = AssetViewOptions()

    /// A stored value, tolerating keys a later build added or an earlier one lacked.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        photoSort = (try? container.decode(PhotoSort.self, forKey: .photoSort)) ?? .capture
        textSort = (try? container.decode(TextSort.self, forKey: .textSort)) ?? .importOrder
        grouping = (try? container.decode(Grouping.self, forKey: .grouping)) ?? .none
        if let minutes = try? container.decode(Int.self, forKey: .gapMinutes) {
            gapMinutes = min(10080, max(1, minutes))
        }
        showCaptureTime = (try? container.decode(Bool.self, forKey: .showCaptureTime)) ?? false
        showSourceIndicators = (try? container.decode(Bool.self, forKey: .showSourceIndicators)) ?? true
        tileScale = min(1, max(0, (try? container.decode(Double.self, forKey: .tileScale)) ?? 1))
    }

    init() {}
}

/// A group of photos when the strip groups by capture day or time gap: the heading its band shows and the
/// photos in strip order.
struct AssetPhotoGroup: Equatable {
    /// `YYYY-MM-DD` for a day group, the gap's start `YYYY-MM-DDTHH:MM` for a time-gap group, or nil for
    /// the undated photos, which come last.
    let day: String?
    let photos: [PhotoAsset]
    /// The group's own label when the day key alone does not read as one (a gap's date and start time).
    let customLabel: String?
    /// How many photos the day or gap holds, before the filter or search narrowed what shows — the count
    /// the heading reports as "n of total".
    let total: Int

    init(day: String?, photos: [PhotoAsset], customLabel: String? = nil, total: Int? = nil) {
        self.day = day
        self.photos = photos
        self.customLabel = customLabel
        self.total = total ?? photos.count
    }

    /// "Sat 12 Aug" for a day, its start time added for a gap, "No date" for the undated.
    var label: String { customLabel ?? day.flatMap(AssetListing.dayLabel) ?? "No date" }
}

/// The strip's list logic without AppKit: what a tab shows under a search, a filter and the View settings,
/// in the order its tiles appear. The comparisons follow src/photo-view.ts `orderedPhotos` and
/// src/source-items.ts `orderedTexts`.
enum AssetListing {
    /// Whether every word of `query` appears in one of `fields`, ignoring case and diacritics.
    static func matches(_ query: String, _ fields: [String]) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        return words.allSatisfy { word in
            fields.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    static func photos(_ state: AssetState, filter: AssetFilter, search: String, view: AssetViewOptions) -> [PhotoAsset] {
        let shown = state.photos.filter { filter.matches($0) && matches(search, searchFields($0)) }
        return sorted(shown, by: view.photoSort)
    }

    /// The fields a photo's search runs over: its title and file name, then the caption and keywords its
    /// provider reported — the same every-word, case- and accent-insensitive rule as every other field.
    static func searchFields(_ photo: PhotoAsset) -> [String] {
        var fields = [photo.title, photo.fileName]
        if let caption = photo.caption { fields.append(caption) }
        fields.append(contentsOf: photo.keywords ?? [])
        return fields
    }

    static func texts(_ state: AssetState, filter: AssetFilter, search: String, view: AssetViewOptions) -> [TextAsset] {
        let shown = state.texts.filter { filter.matches($0) && matches(search, [$0.title, $0.fileName, $0.excerpt]) }
        let indexed = shown.enumerated().map { ($0.offset, $0.element) }
        switch view.textSort {
        case .importOrder:
            return indexed.sorted { ($0.1.importIndex ?? $0.0) < ($1.1.importIndex ?? $1.0) }.map(\.1)
        case .name:
            // Finder order by file name, numbers by value; equal names keep import order.
            return indexed.sorted {
                let order = $0.1.fileName.localizedStandardCompare($1.1.fileName)
                return order == .orderedSame ? ($0.1.importIndex ?? $0.0) < ($1.1.importIndex ?? $1.0) : order == .orderedAscending
            }.map(\.1)
        }
    }

    /// The Files tab's list: what its filter and search leave, in Finder's name order.
    static func files(_ state: AssetState, filter: AssetFilter, search: String) -> [FileAsset] {
        state.fileList
            .filter { filter.matches($0) && matches(search, [$0.fileName]) }
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    /// Import order is the stable fallback of every sort, as it is in the Electron strip.
    static func sorted(_ photos: [PhotoAsset], by sort: AssetViewOptions.PhotoSort) -> [PhotoAsset] {
        let indexed = photos.enumerated().map { (index: $0.element.importIndex ?? $0.offset, photo: $0.element) }
        let byImport = indexed.sorted { $0.index < $1.index }
        switch sort {
        case .importOrder:
            return byImport.map(\.photo)
        case .capture:
            // Dated photos by wall time (the strings compare in time order), undated last.
            return byImport.enumerated().sorted { left, right in
                switch (left.element.photo.captured, right.element.photo.captured) {
                case let (l?, r?) where l != r: return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default: return left.offset < right.offset
                }
            }.map(\.element.photo)
        case .name:
            return byImport.enumerated().sorted { left, right in
                let order = name(left.element.photo).localizedStandardCompare(name(right.element.photo))
                return order == .orderedSame ? left.offset < right.offset : order == .orderedAscending
            }.map(\.element.photo)
        }
    }

    private static func name(_ photo: PhotoAsset) -> String {
        photo.title.isEmpty ? photo.fileName : photo.title
    }

    /// Photos in strip order split by capture day, in order of first appearance, with the undated last
    /// (photo-view.ts `photoGroups`).
    static func groupedByDay(_ photos: [PhotoAsset]) -> [AssetPhotoGroup] {
        var days: [String] = []
        var byDay: [String: [PhotoAsset]] = [:]
        var undated: [PhotoAsset] = []
        for photo in photos {
            guard let captured = photo.captured, captured.count >= 10 else { undated.append(photo); continue }
            let day = String(captured.prefix(10))
            if byDay[day] == nil { days.append(day) }
            byDay[day, default: []].append(photo)
        }
        var groups = days.map { AssetPhotoGroup(day: $0, photos: byDay[$0]!) }
        if !undated.isEmpty { groups.append(AssetPhotoGroup(day: nil, photos: undated)) }
        return groups
    }

    /// Photos in strip order split where more than `minutes` passes between neighbours, each group named by
    /// its day and start time, with the undated last (photo-view.ts `photoGroups` for `group: 'gap'`).
    static func groupedByGap(_ photos: [PhotoAsset], minutes: Int) -> [AssetPhotoGroup] {
        var starts: [String] = []
        var labels: [String: String] = [:]
        var byStart: [String: [PhotoAsset]] = [:]
        var undated: [PhotoAsset] = []
        var previous: Date?
        var current: String?
        let gap = TimeInterval(minutes) * 60
        for photo in photos {
            guard let captured = photo.captured, captured.count >= 19,
                  let time = wallParser.date(from: String(captured.prefix(19))) else { undated.append(photo); continue }
            if current == nil || previous == nil || abs(time.timeIntervalSince(previous!)) > gap {
                let start = String(captured.prefix(16))
                let label = dayLabel(String(start.prefix(10))).map { $0 + " · " + String(start.dropFirst(11)) }
                    ?? String(start.dropFirst(11))
                current = start
                starts.append(start)
                labels[start] = label
            }
            byStart[current!, default: []].append(photo)
            previous = time
        }
        var groups = starts.map { AssetPhotoGroup(day: $0, photos: byStart[$0]!, customLabel: labels[$0]) }
        if !undated.isEmpty { groups.append(AssetPhotoGroup(day: nil, photos: undated)) }
        return groups
    }

    /// The groups a grouped strip shows, as Electron forms them: the day or time-gap runs come from every
    /// photo in strip order (so a hidden photo still holds its place in the day and the count), and each
    /// group keeps only the photos its filter and search show. Empty groups never appear.
    static func groups(all: [PhotoAsset], shown: [PhotoAsset], view: AssetViewOptions) -> [AssetPhotoGroup] {
        let formed: [AssetPhotoGroup]
        switch view.grouping {
        case .none, .day: formed = groupedByDay(all)
        case .gap: formed = groupedByGap(all, minutes: view.gapMinutes)
        }
        let visible = Set(shown.map(\.id))
        return formed.map { group in
            AssetPhotoGroup(day: group.day, photos: group.photos.filter { visible.contains($0.id) },
                            customLabel: group.customLabel, total: group.total)
        }.filter { !$0.photos.isEmpty }
    }

    // Wall times carry no zone: parse and format them in UTC so the clock reads as shot.
    private static let wallParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    private static let dayFormatter = formatter("EEEdMMM")
    private static let timeFormatter = formatter("dMMMjmm")

    static func dayLabel(_ day: String) -> String? {
        wallParser.date(from: day + "T12:00:00").map(dayFormatter.string(from:))
    }

    /// "12 Aug, 14:05" for a tile, as photo-view.ts `captureLabel` reads.
    static func captureLabel(_ captured: String?) -> String? {
        guard let captured, captured.count >= 19 else { return nil }
        return wallParser.date(from: String(captured.prefix(19))).map(timeFormatter.string(from:))
    }

    /// "14:05" alone, as the day's heading already names the date (C-11: time only when grouped by day).
    static func captureTimeOnly(_ captured: String?) -> String? {
        guard let captured, captured.count >= 16 else { return nil }
        return String(captured.dropFirst(11).prefix(5))
    }
}
