import AppKit
import ImageFlowBookCore
import ImageFlowPictures
import ImageFlowUI
import UniformTypeIdentifiers

/// The files of a drag from another app that the book can take: those of the Finder, or ones that the other app has yet to write, as a browser's pictures.
public struct DroppedFiles {
    /// All of them, if the book takes one: the import counts the others as skipped.
    public var files: [URL] = []
    var promises: [NSFilePromiseReceiver] = []
    /// How many the book takes, as far as their names say.
    public private(set) var accepted = 0
    /// What there is for a box, `photo` or `markdown`. A folder may hold both.
    public private(set) var kinds: Set<String> = []

    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// `accept`: the extensions that the template's file parameters take. nil if the book takes none of the files.
    init?(_ pasteboard: NSPasteboard, accept: [String]) {
        self.init(pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [], accept: accept)
        guard accepted == 0 else { return }
        // A drag that has the files themselves is not asked for others.
        guard files.isEmpty else { return nil }
        for case let promise as NSFilePromiseReceiver in pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) ?? [] {
            let types = promise.fileTypes.map { UTType($0) ?? UTType(filenameExtension: $0) }
            guard types.contains(where: { type in type.map { type in type.tags[.filenameExtension]?.contains { note(type: "." + $0.lowercased(), accept) } == true } ?? false }) else { continue }
            promises.append(promise)
            accepted += 1
        }
        if promises.isEmpty { return nil }
    }
    init(_ files: [URL], accept: [String]) {
        self.files = files
        for file in files {
            if (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                kinds.formUnion(["photo", "markdown"])
                accepted += 1
            } else if note(type: "." + file.pathExtension.lowercased(), accept) { accepted += 1 }
        }
    }
    private mutating func note(type: String, _ accept: [String]) -> Bool {
        if FileImport.photoTypes.contains(type) { kinds.insert("photo") } else if type == ".md" { kinds.insert("markdown") } else { return accept.contains { $0.lowercased() == type } }
        return true
    }

    /// What a drop does: the book's own way, and the other one while Option is held (ADR 0011).
    @MainActor public static func mode(_ state: AssetState?, optionHeld: Bool = NSEvent.modifierFlags.contains(.option)) -> ImportMode {
        let own = state?.importMode ?? .copy
        return optionHeld ? (own == .link ? .copy : .link) : own
    }
    /// The badge at the pointer: a plus for a copy, the arrow of an alias for a link, where the source of the drag allows it.
    public func operation(_ allowed: NSDragOperation, mode: ImportMode) -> NSDragOperation {
        // What is only promised has no original to link to.
        let wanted: NSDragOperation = mode == .link && promises.isEmpty ? .link : .copy
        return allowed.contains(wanted) ? wanted : allowed.intersection([.copy, .link, .generic])
    }

    /// Lets the other app write what it promised into a folder of its own, which whoever asked removes. To be called while the drop is taken.
    @MainActor public func receive() -> (folder: URL, files: Task<[URL], Never>)? {
        guard !promises.isEmpty else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-promised-" + UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let queue = OperationQueue(), (written, writer) = AsyncStream<URL?>.makeStream()
        var expected = 0
        for promise in promises {
            // `@Sendable`, as it is called on `queue`: a closure of the main actor would end the app there.
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { @Sendable file, error in writer.yield(error == nil ? file : nil) }
            expected += max(1, promise.fileNames.count)
        }
        // An app that never answers does not keep the book waiting.
        Task {
            try? await Task.sleep(for: .seconds(120))
            writer.finish()
        }
        return (folder, Task { [expected] in
            var files: [URL] = [], answers = 0
            guard expected > 0 else { return [] }
            for await file in written {
                if let file { files.append(file) }
                answers += 1
                if answers == expected { break }
            }
            _ = queue
            return files
        })
    }
}

/// Reads the pasteboard of a drag once, however often the drag asks what a drop would do.
@MainActor
final class DropReader<Read> {
    private var last: (name: NSPasteboard.Name, change: Int, read: Read?)?
    func read(_ info: NSDraggingInfo, _ how: (NSPasteboard) -> Read?) -> Read? {
        let pasteboard = info.draggingPasteboard
        if let last, last.name == pasteboard.name, last.change == pasteboard.changeCount { return last.read }
        let read = how(pasteboard)
        last = (pasteboard.name, pasteboard.changeCount, read)
        return read
    }
    func forget() { last = nil }
}

/// The content of a book's window. It takes the files that are dropped where nothing in it does, on the sidebar or the inspector: they are imported.
public final class FileDropView: NSView {
    public var assets: () -> AssetState? = { nil }
    public var takesFiles: () -> Bool = { false }
    public var onDrop: ((DroppedFiles, ImportMode) -> Void)? { didSet { registerForDraggedTypes(onDrop == nil ? [] : DroppedFiles.types) } }
    private let reader = DropReader<DroppedFiles>()

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        reader.forget()
        return draggingUpdated(sender)
    }
    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard takesFiles(), let dropped = dropped(sender) else { return [] }
        sender.numberOfValidItemsForDrop = dropped.accepted
        return dropped.operation(sender.draggingSourceOperationMask, mode: DroppedFiles.mode(assets()))
    }
    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard takesFiles(), let dropped = dropped(sender) else { return false }
        onDrop?(dropped, DroppedFiles.mode(assets()))
        return true
    }
    private func dropped(_ info: NSDraggingInfo) -> DroppedFiles? { reader.read(info) { DroppedFiles($0, accept: assets()?.fileTypes ?? []) } }
}
