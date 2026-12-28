#if !IMAGEFLOW_RELEASE
import AppKit
import ImageFlowMacViews
import ImageFlowPageChannel
import ImageFlowUI

/// The drags of checks in the window of a book, and how its canvas moves (`TestControl`). The pointer is not moved: behind a locked screen AppKit neither moves nor
/// ends a dragging session, so checks have what comes before it (what the strip drags) and after it (what AppKit asks of the views under the pointer).
///
///   {"cmd":"pointer","op":"rect","sheet":n}   where a sheet of the canvas is, in window points from the top left
///   {"cmd":"pointer","op":"dragAsset","asset":id,"kind":…,"path":[[x,y],…],"cancel":true}   what AppKit asks of the views while a tile is dragged: the strip for
///                                                     what to drag, then the view under each point that takes such a drag; what each answered, and what of
///                                                     the canvas was outlined there. `selected`: the tiles that are selected before
///   {"cmd":"pointer","op":"dragContent","content":{…},"path":…}   the same with what a box has (`DraggedContent`), once it has left its sheet
///   {"cmd":"pointer","op":"carried","end":true}   what the page says is being dragged out of a box; `end`: takes the drag from it, as when the app begins one with it
///   {"cmd":"pointer","op":"canvas"}   where the canvas is
///   {"cmd":"pointer","op":"places","sheet":n}   where a drop can land on a sheet, as the canvas knows it
///   {"cmd":"pointer","op":"dragFiles","files":[path,…],"path":…}   the same with files, as from the Finder
///   {"cmd":"pointer","op":"record"} … {"cmd":"pointer","op":"recorded"}   where the canvas is, and whether the live editor shows, 120 times a second
@MainActor
final class PointerTestControl {
    private var samples: [[Double]] = []
    private var recorder: Timer?

    func run(_ command: [String: Any], _ book: BookWindowController) async -> [String: Any] {
        guard let content = book.bookWindow.contentView, let frame = content.superview else { return ["error": "no window"] }
        let point = { (pair: [Double]) in NSPoint(x: pair[0], y: frame.bounds.height - pair[1]) }
        let path = (command["path"] as? [[Double]] ?? []).filter { $0.count == 2 }.map(point)
        let kind = AssetKind(rawValue: command["kind"] as? String ?? "") ?? .photo
        switch command["op"] as? String {
        case "rect":
            let document = book.canvas.document
            guard let sheet = command["sheet"] as? Int, document.sheetFrames.indices.contains(sheet) else { return ["error": "no sheet"] }
            let rect = document.convert(document.sheetFrames[sheet], to: nil)
            return ["rect": [Double(rect.minX), Double(frame.bounds.height - rect.maxY), Double(rect.width), Double(rect.height)]]
        case "carried":
            let content = book.carried.flatMap { try? JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
            if command["end"] as? Bool == true { book.endDragOfPage() }
            return ["content": content ?? NSNull()]
        case "canvas":
            let rect = book.canvas.convert(book.canvas.bounds, to: nil)
            return ["canvas": [Double(rect.minX), Double(frame.bounds.height - rect.maxY), Double(rect.width), Double(rect.height)]]
        case "places":
            guard let sheet = command["sheet"] as? Int, book.canvas.document.sheets.indices.contains(sheet) else { return ["error": "no sheet"] }
            let own = SheetPlaces.kept(with: book.canvas.document.sheets[sheet].url)
            let live = book.editorShowsSheet && book.active == sheet ? (book.sidebar.state?.ids[sheet]).flatMap { book.livePlaces[$0] } : nil
            let plain = { (places: SheetPlaces?) -> Any in places.flatMap { try? JSONSerialization.jsonObject(with: JSONEncoder().encode($0.places)) } ?? NSNull() }
            return ["preview": plain(own), "live": plain(live)]
        case "dragAsset", "dragFiles", "dragContent":
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("imageflow-check-" + UUID().uuidString))
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            if let files = command["files"] as? [String] {
                pasteboard.writeObjects(files.map { URL(fileURLWithPath: $0) as NSURL })
            } else if let content = command["content"] {
                guard let data = try? JSONSerialization.data(withJSONObject: content), let dragged = try? JSONDecoder().decode(DraggedContent.self, from: data) else { return ["error": "no content"] }
                pasteboard.writeObjects([dragged.pasteboardItem])
            } else {
                if let selected = command["selected"] as? [String] { book.assetStrip.select(ids: selected) }
                let writers = (command["asset"] as? String).map { book.assetStrip.dragWriters(kind, $0) } ?? []
                guard !writers.isEmpty else { return ["error": "the strip drags no such tile"] }
                pasteboard.writeObjects(writers)
            }
            let document = book.canvas.document
            return await drag(PretendedDrag(pasteboard, in: book.bookWindow), along: path, cancel: command["cancel"] as? Bool == true, content) {
                guard let drop = document.drop else { return NSNull() }
                return ["sheet": drop.sheet, "box": drop.box.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) } ?? NSNull()] as [String: Any]
            }
        case "record":
            samples = []
            recorder?.invalidate()
            let started = ProcessInfo.processInfo.systemUptime
            let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self, weak book] _ in
                MainActor.assumeIsolated {
                    guard let self, let book else { return }
                    self.samples.append([(ProcessInfo.processInfo.systemUptime - started) * 1000, Double(book.canvas.contentView.bounds.minY),
                                         (book.browser?.alphaValue ?? 0) >= 0.5 ? Double(book.active ?? -1) : -1, Double(book.canvas.document.placeholderDraws)])
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            recorder = timer
            return ["recording": true]
        case "recorded":
            recorder?.invalidate()
            recorder = nil
            return ["samples": samples, "viewport": Double(book.canvas.documentVisibleRect.height)]
        default: return ["error": "unknown pointer op"]
        }
    }

    private func exited(_ view: NSView?, _ info: NSDraggingInfo) { if let view, view.responds(to: #selector(NSView.draggingExited(_:))) { view.draggingExited(info) } }
    private func ended(_ view: NSView?, _ info: NSDraggingInfo) { if let view, view.responds(to: #selector(NSView.draggingEnded(_:))) { view.draggingEnded(info) } }

    /// The part of a dragging session that a destination sees. AppKit gives a drag to the view under the pointer, or to the nearest one around it that
    /// registered for what is dragged.
    private func drag(_ info: PretendedDrag, along path: [NSPoint], cancel: Bool, _ content: NSView, outlined: () -> Any) async -> [String: Any] {
        var target: NSView?, answer: NSDragOperation = [], answers: [UInt] = [], outlines: [Any] = [], counts: [Int] = []
        let types = Set(info.draggingPasteboard.types ?? [])
        for (index, place) in path.enumerated() {
            info.draggingLocation = place
            var under = content.hitTest(content.superview?.convert(place, from: nil) ?? place)
            while let view = under, types.isDisjoint(with: view.registeredDraggedTypes) { under = view.superview }
            if under !== target {
                exited(target, info)
                target = under
                answer = target?.draggingEntered(info) ?? []
            }
            // AppKit asks again and again while the pointer rests, which gives the page the time to say what is there.
            for _ in 0..<(index == path.count - 1 ? 12 : 3) {
                answer = target?.draggingUpdated(info) ?? []
                try? await Task.sleep(for: .milliseconds(30))
            }
            answers.append(answer.rawValue)
            outlines.append(outlined())
            counts.append(info.numberOfValidItemsForDrop)
        }
        let taker = target.map { String(describing: type(of: $0)) } ?? "none"
        guard let target, !cancel, !answer.isEmpty else {
            exited(target, info)
            ended(target, info)
            return ["taker": taker, "answers": answers, "outlines": outlines, "counts": counts, "dropped": false]
        }
        // Views need not have all of these methods, and AppKit asks for each.
        let prepares = target.responds(to: #selector(NSView.prepareForDragOperation(_:))), concludes = target.responds(to: #selector(NSView.concludeDragOperation(_:)))
        let dropped = (!prepares || target.prepareForDragOperation(info)) && target.performDragOperation(info)
        if dropped, concludes { target.concludeDragOperation(info) }
        ended(target, info)
        return ["taker": taker, "answers": answers, "outlines": outlines, "counts": counts, "dropped": dropped]
    }
}

private final class PretendedDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    private weak var window: NSWindow?
    var draggingLocation = NSPoint.zero
    init(_ pasteboard: NSPasteboard, in window: NSWindow) { (draggingPasteboard, self.window) = (pasteboard, window) }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .link, .generic, .move] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
#endif
