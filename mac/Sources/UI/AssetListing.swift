import Foundation

// The assets of the book as the Asset panel lists them, and what it shows of them.

public struct AssetState: Equatable, Sendable {
    public let photos: [PhotoAsset]
    public let texts: [TextAsset]
    public var files: [FileAsset]? = nil
    public var fileTypes: [String]? = nil
    public var book: String? = nil
    public var importMode: String? = nil
    public init(
        photos: [PhotoAsset], texts: [TextAsset], files: [FileAsset]? = nil, fileTypes: [String]? = nil, book: String? = nil,
        importMode: String? = nil
    ) {
        (self.photos, self.texts, self.files, self.fileTypes, self.book, self.importMode) = (photos, texts, files, fileTypes, book, importMode)
    }
}

public struct PhotoAsset: Equatable, Sendable {
    public let id: String
    public let title: String
    public let fileName: String
    public let thumbnailPath: String?
    public let originalPath: String?
    public let rating: Int?
    public let flag: String?
    public let usage: String
    public let unused: Bool
    public let aspectRatio: Double?
    public var color: String? = nil
    public var favorite: Bool? = nil
    public var provider: String? = nil
    public var sourceState: String? = nil
    public var sourceProblem: String? = nil
    public var repairs: [String]? = nil
    public var sourcePending: Bool? = nil
    public var sourceOutOfDate: Bool? = nil
    public var properties: [String]? = nil
    public var keywords: [String]? = nil
    public var caption: String? = nil
    public var captured: String? = nil
    public var capturedEstimated: Bool? = nil
    public var importIndex: Int? = nil
    public var places: [AssetPlace]? = nil
    public init(
        id: String, title: String, fileName: String, thumbnailPath: String?, originalPath: String?, rating: Int?, flag: String?, usage: String,
        unused: Bool, aspectRatio: Double?, color: String? = nil, favorite: Bool? = nil, provider: String? = nil, sourceState: String? = nil,
        sourceProblem: String? = nil, repairs: [String]? = nil, sourcePending: Bool? = nil, sourceOutOfDate: Bool? = nil, properties: [String]? = nil,
        keywords: [String]? = nil, caption: String? = nil, captured: String? = nil, capturedEstimated: Bool? = nil, importIndex: Int? = nil,
        places: [AssetPlace]? = nil
    ) {
        (self.id, self.title, self.fileName, self.thumbnailPath, self.originalPath, self.rating) = (id, title, fileName, thumbnailPath, originalPath, rating)
        (self.flag, self.usage, self.unused, self.aspectRatio, self.color, self.favorite) = (flag, usage, unused, aspectRatio, color, favorite)
        (self.provider, self.sourceState, self.sourceProblem, self.repairs, self.sourcePending, self.sourceOutOfDate) = (provider, sourceState, sourceProblem, repairs, sourcePending, sourceOutOfDate)
        (self.properties, self.keywords, self.caption, self.captured, self.capturedEstimated, self.importIndex) = (properties, keywords, caption, captured, capturedEstimated, importIndex)
        self.places = places
    }
}

public struct TextAsset: Equatable, Sendable {
    public let id: String
    public let title: String
    public let fileName: String
    public let excerpt: String
    public let words: Int
    public let originalPath: String?
    public let usage: String
    public let unused: Bool
    public var provider: String? = nil
    public var sourceState: String? = nil
    public var sourceProblem: String? = nil
    public var repairs: [String]? = nil
    public var sourcePending: Bool? = nil
    public var sourceOutOfDate: Bool? = nil
    public var importIndex: Int? = nil
    public var places: [AssetPlace]? = nil
    public init(
        id: String, title: String, fileName: String, excerpt: String, words: Int, originalPath: String?, usage: String, unused: Bool,
        provider: String? = nil, sourceState: String? = nil, sourceProblem: String? = nil, repairs: [String]? = nil, sourcePending: Bool? = nil,
        sourceOutOfDate: Bool? = nil, importIndex: Int? = nil, places: [AssetPlace]? = nil
    ) {
        (self.id, self.title, self.fileName, self.excerpt, self.words, self.originalPath) = (id, title, fileName, excerpt, words, originalPath)
        (self.usage, self.unused, self.provider, self.sourceState, self.sourceProblem, self.repairs) = (usage, unused, provider, sourceState, sourceProblem, repairs)
        (self.sourcePending, self.sourceOutOfDate, self.importIndex, self.places) = (sourcePending, sourceOutOfDate, importIndex, places)
    }
}

public struct FileAsset: Equatable, Sendable {
    public let id: String
    public let fileName: String
    public let originalPath: String?
    public let usage: String
    public let unused: Bool
    public var provider: String? = nil
    public var sourceState: String? = nil
    public var sourceProblem: String? = nil
    public var repairs: [String]? = nil
    public var sourcePending: Bool? = nil
    public var sourceOutOfDate: Bool? = nil
    public var places: [AssetPlace]? = nil
    public init(
        id: String, fileName: String, originalPath: String?, usage: String, unused: Bool, provider: String? = nil, sourceState: String? = nil,
        sourceProblem: String? = nil, repairs: [String]? = nil, sourcePending: Bool? = nil, sourceOutOfDate: Bool? = nil, places: [AssetPlace]? = nil
    ) {
        (self.id, self.fileName, self.originalPath, self.usage, self.unused, self.provider) = (id, fileName, originalPath, usage, unused, provider)
        (self.sourceState, self.sourceProblem, self.repairs, self.sourcePending, self.sourceOutOfDate, self.places) = (sourceState, sourceProblem, repairs, sourcePending, sourceOutOfDate, places)
    }
}

public struct AssetPlace: Equatable, Sendable {
    public let label: String
    public let sheet: Int
    public init(label: String, sheet: Int) { (self.label, self.sheet) = (label, sheet) }
}

extension PhotoAsset: Identifiable {
    /// Whether the photo's provider declares this mark kind; an asset that names none declares every kind.
    public func declares(_ kind: String) -> Bool { properties?.contains(kind) ?? true }
}

extension TextAsset: Identifiable {}
extension FileAsset: Identifiable {}

extension AssetState {
    public static let empty = AssetState(photos: [], texts: [])

    /// The book's import policy as a drop or the panel defaults to: copy unless the book says it links.
    public var importPolicy: String { importMode == "link" ? "link" : "copy" }

    /// The files of the book, or none.
    public var fileList: [FileAsset] { files ?? [] }

    /// Whether the Files tab is offered at all: the template's file parameters accept something, or the
    /// book already holds files (Sources.tsx `hasAssets`).
    public var offersFiles: Bool { !(fileTypes ?? []).isEmpty || !fileList.isEmpty }
}

// MARK: - Filter matching against protocol asset records

extension AssetFilter {
    public func matches(_ photo: PhotoAsset) -> Bool {
        guard matchesPlacement(unused: photo.unused), matchesSource(photo.provider),
              !needsAttention || Self.needsAttention(state: photo.sourceState, isPending: photo.sourcePending == true, isOutOfDate: photo.sourceOutOfDate == true) else { return false }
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

    public func matches(_ text: TextAsset) -> Bool {
        matchesPlacement(unused: text.unused) && matchesSource(text.provider) && (!needsAttention || Self.needsAttention(state: text.sourceState, isPending: false, isOutOfDate: false))
    }

    public func matches(_ file: FileAsset) -> Bool {
        matchesPlacement(unused: file.unused) && matchesSource(file.provider) && (!needsAttention || Self.needsAttention(state: file.sourceState, isPending: false, isOutOfDate: false))
    }
}

/// A group of photos when the strip groups by capture day or time gap: the heading its band shows and the
/// photos in strip order.
public struct AssetPhotoGroup: Equatable {
    /// `YYYY-MM-DD` for a day group, the gap's start `YYYY-MM-DDTHH:MM` for a time-gap group, or nil for
    /// the undated photos, which come last.
    public let day: String?
    public let photos: [PhotoAsset]
    /// The group's own label when the day key alone does not read as one (a gap's date and start time).
    public let customLabel: String?
    /// How many photos the day or gap holds, before the filter or search narrowed what shows — the count
    /// the heading reports as "n of total".
    public let total: Int

    public init(day: String?, photos: [PhotoAsset], customLabel: String? = nil, total: Int? = nil) {
        self.day = day
        self.photos = photos
        self.customLabel = customLabel
        self.total = total ?? photos.count
    }

    /// "Sat 12 Aug" for a day, its start time added for a gap, "No date" for the undated.
    public var label: String { customLabel ?? day.flatMap(AssetListing.dayLabel) ?? "No date" }
}

/// What the search field asks for: every word appears in one of an asset's fields, ignoring case and diacritics.
struct AssetSearch {
    private struct Word {
        let text: Substring
        /// In lower case, if it is ASCII.
        let ascii: [UInt8]?

        init(_ text: Substring) {
            self.text = text
            ascii = text.utf8.allSatisfy { $0 < 0x80 } ? text.utf8.map(AssetSearch.lowercased) : nil
        }

        func isIn(_ field: String) -> Bool {
            // Foundation's search takes most of the time of a keystroke. Between two ASCII texts it only ignores the case of A to Z, which the bytes tell as well.
            if let ascii, let found = field.utf8.withContiguousStorageIfAvailable({ AssetSearch.find(ascii, in: $0) }), let found { return found }
            return field.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
    private let words: [Word]

    init(_ text: String) { words = text.split(whereSeparator: \.isWhitespace).map(Word.init) }

    /// Its title and file name, then the caption and keywords its provider reported.
    func matches(_ photo: PhotoAsset) -> Bool {
        words.allSatisfy { word in
            word.isIn(photo.title) || word.isIn(photo.fileName) || photo.caption.map(word.isIn) == true || photo.keywords?.contains(where: word.isIn) == true
        }
    }
    func matches(_ text: TextAsset) -> Bool { words.allSatisfy { $0.isIn(text.title) || $0.isIn(text.fileName) || $0.isIn(text.excerpt) } }
    func matches(_ file: FileAsset) -> Bool { words.allSatisfy { $0.isIn(file.fileName) } }

    /// Whether `word` (ASCII in lower case, not empty) is in `field`; nil if that is not all ASCII.
    private static func find(_ word: [UInt8], in field: UnsafeBufferPointer<UInt8>) -> Bool? {
        guard field.allSatisfy({ $0 < 0x80 }) else { return nil }
        guard field.count >= word.count else { return false }
        return (0...field.count - word.count).contains { start in
            word.indices.allSatisfy { lowercased(field[start + $0]) == word[$0] }
        }
    }
    private static func lowercased(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte }
}

/// The strip's list logic without AppKit: what a tab shows under a search, a filter and the View settings,
/// in the order its tiles appear. The comparisons follow src/photo-view.ts `orderedPhotos` and
/// src/source-items.ts `orderedTexts`.
public enum AssetListing {
    public static func photos(_ state: AssetState, filter: AssetFilter, search: String, view: AssetViewOptions) -> [PhotoAsset] {
        let search = AssetSearch(search)
        return sorted(state.photos, by: view.photoSort).filter { filter.matches($0) && search.matches($0) }
    }

    public enum Move: Equatable { case by(Int), first, last }
    /// What the arrow keys, Home and End select of `count` tiles in a row: from the tile that stays to the one reached, which are one and the same without ⇧.
    /// `reach`: that of the selection, if the keys made it.
    public static func moved(_ move: Move, extending: Bool, in count: Int, selected: [Int], reach: (from: Int, to: Int)?) -> (from: Int, to: Int)? {
        guard count > 0 else { return nil }
        let isBack = move == .first || { if case .by(let step) = move { step < 0 } else { false } }()
        let now = reach ?? selected.first.map { first in isBack ? (selected.last!, first) : (first, selected.last!) }
        let to: Int = switch move {
        case .first: 0
        case .last: count - 1
        case .by(let step): now.map { min(count - 1, max(0, $0.to + step)) } ?? (step > 0 ? 0 : count - 1)
        }
        return (extending ? now?.from ?? to : to, to)
    }

    public static func texts(_ state: AssetState, filter: AssetFilter, search: String, view: AssetViewOptions) -> [TextAsset] {
        let search = AssetSearch(search)
        return sorted(state.texts, by: view.textSort).filter { filter.matches($0) && search.matches($0) }
    }

    public static func sorted(_ texts: [TextAsset], by sort: AssetViewOptions.TextSort) -> [TextAsset] {
        let indexed = texts.enumerated().map { ($0.offset, $0.element) }
        switch sort {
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

    /// The Files tab's order: Finder's, by name.
    public static func sorted(_ files: [FileAsset]) -> [FileAsset] {
        files.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    /// Import order is the stable fallback of every sort, as it is in the Electron strip.
    public static func sorted(_ photos: [PhotoAsset], by sort: AssetViewOptions.PhotoSort) -> [PhotoAsset] {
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
    public static func groupedByDay(_ photos: [PhotoAsset]) -> [AssetPhotoGroup] {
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
    public static func groupedByGap(_ photos: [PhotoAsset], minutes: Int) -> [AssetPhotoGroup] {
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
    public static func groups(all: [PhotoAsset], shown: [PhotoAsset], view: AssetViewOptions) -> [AssetPhotoGroup] {
        let visible = Set(shown.map(\.id))
        return runs(all, by: view.grouping, gapMinutes: view.gapMinutes).map { group in
            AssetPhotoGroup(day: group.day, photos: group.photos.filter { visible.contains($0.id) },
                            customLabel: group.customLabel, total: group.total)
        }.filter { !$0.photos.isEmpty }
    }

    /// The day or time-gap runs of photos in strip order.
    static func runs(_ photos: [PhotoAsset], by grouping: AssetViewOptions.Grouping, gapMinutes: Int) -> [AssetPhotoGroup] {
        switch grouping {
        case .none, .day: groupedByDay(photos)
        case .gap: groupedByGap(photos, minutes: gapMinutes)
        }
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

    public static func dayLabel(_ day: String) -> String? {
        wallParser.date(from: day + "T12:00:00").map(dayFormatter.string(from:))
    }

    /// "12 Aug, 14:05" for a tile, as photo-view.ts `captureLabel` reads.
    public static func captureLabel(_ captured: String?) -> String? {
        guard let captured, captured.count >= 19 else { return nil }
        return wallParser.date(from: String(captured.prefix(19))).map(timeFormatter.string(from:))
    }

    /// "14:05" alone, as the day's heading already names the date (C-11: time only when grouped by day).
    public static func captureTimeOnly(_ captured: String?) -> String? {
        guard let captured, captured.count >= 16 else { return nil }
        return String(captured.dropFirst(11).prefix(5))
    }
}
