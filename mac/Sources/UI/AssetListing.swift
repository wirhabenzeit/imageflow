import Foundation
import ImageFlowBookCore

// The assets of the book as the Asset panel lists them, and what it shows of them.

public struct AssetState: Equatable, Sendable {
    public let photos: [AssetItem], texts: [AssetItem], files: [AssetItem]
    /// The extensions that the template's file parameters accept.
    public let fileTypes: [String]
    /// The ID of the book; nil for none.
    public let book: String?
    /// What becomes of a file that is dropped or imported.
    public let importMode: ImportMode

    public init(photos: [AssetItem], texts: [AssetItem], files: [AssetItem] = [], fileTypes: [String] = [], book: String? = nil, importMode: ImportMode = .copy) {
        (self.photos, self.texts, self.files, self.fileTypes, self.book, self.importMode) = (photos, texts, files, fileTypes, book, importMode)
    }

    public static let empty = AssetState(photos: [], texts: [])

    /// Every asset, the photos first.
    public var items: [AssetItem] { photos + texts + files }
    public func items(_ kind: AssetKind) -> [AssetItem] { switch kind { case .photo: photos; case .text: texts; case .file: files } }
    public subscript(_ key: AssetKey) -> AssetItem? { items(key.kind).first { $0.source == key.id } }

    /// Whether the Files tab is offered at all: the template's file parameters accept something, or the
    /// book already holds files (Sources.tsx `hasAssets`).
    public var offersFiles: Bool { !fileTypes.isEmpty || !files.isEmpty }
}

// MARK: - What a filter leaves

extension AssetFilter {
    public func matches(_ asset: AssetItem) -> Bool {
        guard matchesPlacement(unused: asset.isUnused), matchesSource(asset.provider), !needsAttention || asset.needsAttention else { return false }
        guard let photo = asset.photo else { return true }
        if minRating > 0, photo.marks.contains(.stars), (photo.rating ?? 0) < minRating { return false }
        if photo.marks.contains(.flag) {
            switch flag {
            case .any: break
            case .picked: if photo.flag != .pick { return false }
            case .rejected: if photo.flag != .reject { return false }
            case .notRejected: if photo.flag == .reject { return false }
            }
        }
        if !colors.isEmpty, photo.marks.contains(.color), !(photo.color.map(colors.contains) ?? false) { return false }
        if favoritesOnly, photo.marks.contains(.heart), !photo.isFavorite { return false }
        return true
    }
}

/// A group of photos when the strip groups by capture day or time gap: the heading its band shows and the
/// photos in strip order.
public struct AssetPhotoGroup: Equatable {
    /// `YYYY-MM-DD` for a day group, the gap's start `YYYY-MM-DDTHH:MM` for a time-gap group, or nil for
    /// the undated photos, which come last.
    public let day: String?
    public let photos: [AssetItem]
    /// The group's own label when the day key alone does not read as one (a gap's date and start time).
    public let customLabel: String?
    /// How many photos the day or gap holds, before the filter or search narrowed what shows — the count
    /// the heading reports as "n of total".
    public let total: Int

    public init(day: String?, photos: [AssetItem], customLabel: String? = nil, total: Int? = nil) {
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

    /// Its name and that of its file, then the caption and keywords that a photo's provider reported, or how a text begins.
    func matches(_ asset: AssetItem) -> Bool {
        words.allSatisfy { word in
            if word.isIn(asset.name) || word.isIn(asset.fileName) { return true }
            return switch asset.content {
            case .photo(let photo): photo.caption.map(word.isIn) == true || photo.keywords.contains(where: word.isIn)
            case .text(let text): word.isIn(text.excerpt)
            case .file: false
            }
        }
    }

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
    public static func photos(_ state: AssetState, filter: AssetFilter, search: String, view: AssetViewOptions) -> [AssetItem] {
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

    public static func texts(_ state: AssetState, filter: AssetFilter, search: String, view: AssetViewOptions) -> [AssetItem] {
        let search = AssetSearch(search)
        return sorted(state.texts, by: view.textSort).filter { filter.matches($0) && search.matches($0) }
    }

    public static func sorted(_ texts: [AssetItem], by sort: AssetViewOptions.TextSort) -> [AssetItem] {
        let byImport = texts.sorted { $0.importIndex < $1.importIndex }
        switch sort {
        case .importOrder:
            return byImport
        case .name:
            // Finder order by file name, numbers by value; equal names keep import order.
            return byImport.enumerated().sorted { left, right in
                let order = left.element.fileName.localizedStandardCompare(right.element.fileName)
                return order == .orderedSame ? left.offset < right.offset : order == .orderedAscending
            }.map(\.element)
        }
    }

    /// The Files tab's order: Finder's, by name.
    public static func sorted(_ files: [AssetItem]) -> [AssetItem] {
        files.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    /// Import order is the stable fallback of every sort, as it is in the Electron strip.
    public static func sorted(_ photos: [AssetItem], by sort: AssetViewOptions.PhotoSort) -> [AssetItem] {
        let byImport = photos.sorted { $0.importIndex < $1.importIndex }
        switch sort {
        case .importOrder:
            return byImport
        case .capture:
            // Dated photos by wall time (the strings compare in time order), undated last.
            return byImport.enumerated().sorted { left, right in
                switch (left.element.photo?.captured, right.element.photo?.captured) {
                case let (l?, r?) where l != r: return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default: return left.offset < right.offset
                }
            }.map(\.element)
        case .name:
            return byImport.enumerated().sorted { left, right in
                let order = left.element.name.localizedStandardCompare(right.element.name)
                return order == .orderedSame ? left.offset < right.offset : order == .orderedAscending
            }.map(\.element)
        }
    }

    /// Photos in strip order split by capture day, in order of first appearance, with the undated last
    /// (photo-view.ts `photoGroups`).
    public static func groupedByDay(_ photos: [AssetItem]) -> [AssetPhotoGroup] {
        var days: [String] = []
        var byDay: [String: [AssetItem]] = [:]
        var undated: [AssetItem] = []
        for photo in photos {
            guard let captured = photo.photo?.captured, captured.count >= 10 else { undated.append(photo); continue }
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
    public static func groupedByGap(_ photos: [AssetItem], minutes: Int) -> [AssetPhotoGroup] {
        var starts: [String] = []
        var labels: [String: String] = [:]
        var byStart: [String: [AssetItem]] = [:]
        var undated: [AssetItem] = []
        var previous: Date?
        var current: String?
        let gap = TimeInterval(minutes) * 60
        for photo in photos {
            guard let captured = photo.photo?.captured, captured.count >= 19,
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
    public static func groups(all: [AssetItem], shown: [AssetItem], view: AssetViewOptions) -> [AssetPhotoGroup] {
        let visible = Set(shown.map(\.source))
        return runs(all, by: view.grouping, gapMinutes: view.gapMinutes).map { group in
            AssetPhotoGroup(day: group.day, photos: group.photos.filter { visible.contains($0.source) },
                            customLabel: group.customLabel, total: group.total)
        }.filter { !$0.photos.isEmpty }
    }

    /// The day or time-gap runs of photos in strip order.
    static func runs(_ photos: [AssetItem], by grouping: AssetViewOptions.Grouping, gapMinutes: Int) -> [AssetPhotoGroup] {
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
