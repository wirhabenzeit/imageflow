import AppKit

/// The drags of checks in the window of a book, and how its canvas moves (`TestControl`). The pointer is not moved: behind a locked screen AppKit neither moves nor
/// ends a dragging session, so checks have what comes before it (what the strip drags) and after it (what AppKit asks of the views under the pointer).
///
///   {"cmd":"pointer","op":"rect","sheet":n}   where a sheet of the canvas is, in window points from the top left
///   {"cmd":"pointer","op":"dragAsset","asset":id,"kind":…,"path":[[x,y],…],"cancel":true}   what AppKit asks of the views while a tile is dragged: the strip for
///                                                     what to drag, then the view under each point that takes such a drag; what each answered
///   {"cmd":"pointer","op":"dragFiles","files":[path,…],"path":…}   the same with files, as from the Finder
///   {"cmd":"pointer","op":"record"} … {"cmd":"pointer","op":"recorded"}   where the canvas is, and whether the live editor shows, 120 times a second
@MainActor
final class PointerTestControl {
    private var samples: [[Double]] = []
    private var recorder: Timer?

    func run(_ command: [String: Any], _ book: BookWindowController) async -> [String: Any] {
        guard let content = book.window.contentView, let frame = content.superview else { return ["error": "no window"] }
        let point = { (pair: [Double]) in NSPoint(x: pair[0], y: frame.bounds.height - pair[1]) }
        let path = (command["path"] as? [[Double]] ?? []).filter { $0.count == 2 }.map(point)
        let kind = AssetKind(rawValue: command["kind"] as? String ?? "") ?? .photo
        switch command["op"] as? String {
        case "rect":
            let document = book.canvas.document
            guard let sheet = command["sheet"] as? Int, document.sheetFrames.indices.contains(sheet) else { return ["error": "no sheet"] }
            let rect = document.convert(document.sheetFrames[sheet], to: nil)
            return ["rect": [Double(rect.minX), Double(frame.bounds.height - rect.maxY), Double(rect.width), Double(rect.height)]]
        case "dragAsset", "dragFiles":
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("imageflow-check-" + UUID().uuidString))
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            if let files = command["files"] as? [String] {
                pasteboard.writeObjects(files.map { URL(fileURLWithPath: $0) as NSURL })
            } else {
                guard let id = command["asset"] as? String, let writer = book.assetStrip.dragWriter(kind, id) else { return ["error": "the strip drags no such tile"] }
                pasteboard.writeObjects([writer])
            }
            return await drag(PretendedDrag(pasteboard, in: book.window), along: path, cancel: command["cancel"] as? Bool == true, content)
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

    /// The part of a dragging session that a destination sees. AppKit gives a drag to the view under the pointer, or to the nearest one around it that
    /// registered for what is dragged.
    private func drag(_ info: PretendedDrag, along path: [NSPoint], cancel: Bool, _ content: NSView) async -> [String: Any] {
        var target: NSView?, answer: NSDragOperation = [], answers: [UInt] = []
        let types = Set(info.draggingPasteboard.types ?? [])
        for (index, place) in path.enumerated() {
            info.draggingLocation = place
            var under = content.hitTest(content.superview?.convert(place, from: nil) ?? place)
            while let view = under, types.isDisjoint(with: view.registeredDraggedTypes) { under = view.superview }
            if under !== target {
                target?.draggingExited(info)
                target = under
                answer = target?.draggingEntered(info) ?? []
            }
            // AppKit asks again and again while the pointer rests, which gives the page the time to say what is there.
            for _ in 0..<(index == path.count - 1 ? 12 : 3) {
                answer = target?.draggingUpdated(info) ?? []
                try? await Task.sleep(for: .milliseconds(30))
            }
            answers.append(answer.rawValue)
        }
        let taker = target.map { String(describing: type(of: $0)) } ?? "none"
        guard let target, !cancel, !answer.isEmpty else {
            target?.draggingExited(info)
            target?.draggingEnded(info)
            return ["taker": taker, "answers": answers, "dropped": false]
        }
        let dropped = target.prepareForDragOperation(info) && target.performDragOperation(info)
        if dropped { target.concludeDragOperation(info) }
        target.draggingEnded(info)
        return ["taker": taker, "answers": answers, "dropped": dropped]
    }
}

private final class PretendedDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    private weak var window: NSWindow?
    var draggingLocation = NSPoint.zero
    init(_ pasteboard: NSPasteboard, in window: NSWindow) { (draggingPasteboard, self.window) = (pasteboard, window) }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .link, .generic] }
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
