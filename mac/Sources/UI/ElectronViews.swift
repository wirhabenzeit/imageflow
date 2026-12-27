import Foundation

/// How the user had the windows of the Electron app: its panels (src/panels.tsx), the order and groups of the photos of each book (src/PhotoViewMenu.tsx) and the books whose cover
/// was hidden. Read once from that app's own storage, and never written there. What this app has a choice of its own about stays as it is.
@MainActor
public struct ElectronViews {
    private let store: UserDefaults
    public init(_ store: UserDefaults) { self.store = store }

    private enum Key { static let taken = "electron.taken", covers = "electron.hiddenCovers", photos = "electron.photoViews", height = "electron.assetsHeight" }

    /// Before the first window. What belongs to a book waits here until that book is opened, as only its folder says which it is there. Returns whether anything was read.
    @discardableResult
    public func takeOver(from userData: URL) -> Bool {
        guard !store.bool(forKey: Key.taken), let storage = ElectronStorage(userData, origin: "imageflow://editor") else { return false }
        store.set(true, forKey: Key.taken)
        let panels = storage.json("imageflow.workspace.v1") as? [String: Any] ?? [:]
        for (theirs, ours) in [("left", "sidebar"), ("right", "inspector"), ("bottom", "assets")] where !panels.isEmpty {
            let mode: PanelMode = panels[theirs + "Hidden"] as? Bool == true ? .hidden : panels[theirs + "Compact"] as? Bool == true ? .compact : .expanded
            if store.object(forKey: "panels.\(ours).mode") == nil { store.set(mode.rawValue, forKey: "panels.\(ours).mode") }
            guard let size = panels[theirs] as? Double, (1...10_000).contains(size) else { continue }
            // The height of the assets is each book's own here. Its usual one is the same in both.
            if ours == "assets" { if size != 170 { store.set(size, forKey: Key.height) } } else if store.object(forKey: "panels.\(ours).size") == nil { store.set(size, forKey: "panels.\(ours).size") }
        }
        if let covers = storage.json("imageflow.canvas-cover-hidden.v1") as? [Any] { store.set(covers.compactMap { $0 as? String }, forKey: Key.covers) }
        if let views = storage.json("imageflow.photo-view.v1") as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: views) { store.set(data, forKey: Key.photos) }
        return true
    }

    /// `book`: the name that app has for it (`ElectronBook.viewKey`).
    public func hidesCover(_ book: String) -> Bool { store.stringArray(forKey: Key.covers)?.contains(book) == true }

    /// nil when that app had nothing but its usual one.
    public func photoView(_ book: String) -> AssetViewOptions? {
        let views = store.data(forKey: Key.photos).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, height = store.object(forKey: Key.height) as? Double
        guard let view = views?[book] as? [String: Any] else {
            guard let height else { return nil }
            var options = AssetViewOptions.standard
            options.height = height
            return options
        }
        var options = AssetViewOptions.standard
        options.height = height
        options.photoSort = switch view["sort"] as? String { case "name": .name; case "import": .importOrder; default: .capture }
        options.textSort = view["textSort"] as? String == "name" ? .name : .importOrder
        options.grouping = (view["group"] as? String).flatMap(AssetViewOptions.Grouping.init) ?? .none
        if let minutes = view["gapMinutes"] as? Double, (1...10080).contains(minutes) { options.gapMinutes = Int(minutes) }
        options.showCaptureTime = view["showTime"] as? Bool == true
        options.showSourceIndicators = view["showSource"] as? Bool != false
        let marks = view["sourceProps"] as? [String: Any] ?? [:]
        for (name, mark) in [("lightroom:rating", AssetViewOptions.Mark.stars), ("lightroom:flag", .flag), ("lightroom:color", .color), ("photos:favorite", .heart)] where marks[name] as? Bool == false {
            options.hiddenMarks.insert(mark)
        }
        return options
    }
}
