import SwiftUI

private struct EditorReply: Decodable {
    let id: Int
    var sheet: Int?
    var path: String?
    var error: String?
}

private struct EditorCommand: Encodable {
    let id: Int
    let action: String
    let sheet: Int
    let bounds: [String: Int]?
}

// Only window placement and completed artwork cross the process boundary.
// Text input, crop gestures, history and saving stay in the same React session.
@MainActor
final class EditingSession: ObservableObject {
    @Published private(set) var liveSheet: Int?
    @Published private(set) var status = ""
    @Published private(set) var ready = false
    @Published private(set) var finishing = false
    @Published private(set) var artwork: [Int: SheetItem] = [:]
    @Published private(set) var revision = 0
    private let worker = Process()
    private let input = Pipe()
    private var directory: URL?
    private var serial = 0
    private var presentingID: Int?
    private var openingID: Int?
    private var movingID: Int?
    private var pendingBounds: CGRect?
    private var nextSheet: (Int, CGRect)?

    func start(directory: URL, env: [String: String] = ProcessInfo.processInfo.environment) {
        guard let node = env["CANVAS_NODE"], let script = env["CANVAS_WORKER"],
              worker.executableURL == nil else { return }
        let output = Pipe()
        let edits = directory.appendingPathComponent("edits", isDirectory: true)
        self.directory = edits
        worker.executableURL = URL(fileURLWithPath: node)
        worker.arguments = [script, edits.path]
        worker.standardInput = input
        worker.standardOutput = output
        status = "Starting editor…"
        do {
            try FileManager.default.createDirectory(at: edits, withIntermediateDirectories: true)
            try worker.run()
        } catch { status = error.localizedDescription; return }
        Task {
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    if let reply = try? JSONDecoder().decode(EditorReply.self, from: Data(line.utf8)) {
                        await receive(reply)
                    } else { fputs(line + "\n", stderr) }
                }
                status = "Editing worker stopped"
            } catch { status = error.localizedDescription }
            ready = false
            liveSheet = nil
            finishing = false
        }
    }

    func stop() { try? input.fileHandleForWriting.close() }

    func open(_ index: Int, _ bounds: CGRect) {
        guard ready else { return }
        if liveSheet != nil || finishing {
            nextSheet = (index, bounds)
            finish()
            return
        }
        liveSheet = index
        status = "Opening spread…"
        openingID = send("open", sheet: index, bounds: bounds)
    }

    func move(_ bounds: CGRect?) {
        guard let sheet = liveSheet, !finishing else { return }
        guard let bounds else { finish(); return }
        if movingID != nil || openingID != nil {
            pendingBounds = bounds
        } else {
            movingID = send("move", sheet: sheet, bounds: bounds)
        }
    }

    func finish() {
        guard let sheet = liveSheet, !finishing else { return }
        pendingBounds = nil
        finishing = true
        status = "Updating preview…"
        send("finish", sheet: sheet)
    }

    @discardableResult
    private func send(_ action: String, sheet: Int, bounds: CGRect? = nil) -> Int {
        serial += 1
        let rect = bounds.map {
            ["x": Int($0.minX.rounded()), "y": Int($0.minY.rounded()),
             "width": Int($0.width.rounded()), "height": Int($0.height.rounded())]
        }
        do {
            var data = try JSONEncoder().encode(EditorCommand(id: serial, action: action, sheet: sheet, bounds: rect))
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch {
            status = error.localizedDescription
            liveSheet = nil
            finishing = false
        }
        return serial
    }

    private func receive(_ reply: EditorReply) async {
        if reply.id == 0 {
            ready = true
            status = "Double-click a spread to edit"
            return
        }
        if let error = reply.error {
            status = error
            liveSheet = nil
            finishing = false
            openingID = nil
            movingID = nil
            pendingBounds = nil
            nextSheet = nil
            return
        }
        if reply.id == openingID || reply.id == movingID {
            if reply.id == openingID {
                openingID = nil
                if !finishing { status = "Editing in ImageFlow" }
            } else { movingID = nil }
            if let bounds = pendingBounds {
                pendingBounds = nil
                move(bounds)
            }
            return
        }
        if reply.id == presentingID {
            presentingID = nil
            return
        }
        guard finishing else { return }
        if let sheet = reply.sheet, let path = reply.path,
           URL(fileURLWithPath: path).deletingLastPathComponent().path == directory?.path {
            let item = await Task.detached {
                let url = URL(fileURLWithPath: path)
                let item = SheetItem(url: url)
                try? FileManager.default.removeItem(at: url)
                return item
            }.value
            if item.image != nil {
                artwork[sheet] = item
                revision += 1
                status = "Preview updated"
                // Let SwiftUI install the new artwork before uncovering the native canvas.
                await Task.yield()
                NSApplication.shared.windows.forEach { $0.displayIfNeeded() }
                CATransaction.flush()
            } else { status = "Unreadable preview" }
            presentingID = send("presented", sheet: sheet)
        }
        liveSheet = nil
        finishing = false
        if let (index, bounds) = nextSheet {
            nextSheet = nil
            open(index, bounds)
        }
    }
}
