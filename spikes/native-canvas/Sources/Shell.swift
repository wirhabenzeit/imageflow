import SwiftUI

@main
struct NativeCanvas: App {
    let directory: URL

    init() {
        guard CommandLine.arguments.count == 2 else {
            fputs("Usage: NativeCanvas DIRECTORY_OF_PNGS\n", stderr)
            exit(2)
        }
        directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("ImageFlow · Native canvas", id: "canvas") {
            Workspace(directory: directory)
                .frame(minWidth: 760, minHeight: 480)
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }.defaultSize(width: 1200, height: 800)
    }
}

struct Workspace: View {
    let directory: URL
    @StateObject private var editing = EditingSession()
    private var artwork: [SheetItem] {
        sheets.enumerated().map { editing.artwork[$0.offset] ?? $0.element }
    }
    @State private var sheets: [SheetItem] = []
    @State private var selection = 0
    @State private var editRequest = 0
    @State private var revision = 0
    @State private var refreshing = false
    @State private var message = ""

    var body: some View {
        HSplitView {
            List(sheets.indices, id: \.self, selection: Binding<Int?>(
                get: { selection }, set: { if let index = $0 { selection = index } }
            )) { index in
                Label("Sheet \(index + 1)", systemImage: "doc")
            }
            .listStyle(.sidebar)
            .frame(minWidth: 130, idealWidth: 170, maxWidth: 300)

            if sheets.isEmpty {
                Text("Waiting for PNG sheets").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SheetCanvas(sheets: artwork, selection: $selection, revision: revision + editing.revision,
                            onEdit: { index, rect in DispatchQueue.main.async { editing.open(index, rect) } },
                            onMove: { rect in DispatchQueue.main.async { editing.move(rect) } },
                            editRequest: editRequest, liveSheet: editing.liveSheet)
                    .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }

            VStack(alignment: .leading, spacing: 12) {
                if sheets.indices.contains(selection) {
                    Text("Sheet \(selection + 1) of \(sheets.count)").font(.headline)

                }
                if editing.liveSheet == nil {
                    Button("Edit spread") { editRequest += 1 }
                        .keyboardShortcut("e").disabled(!editing.ready || sheets.isEmpty)
                } else {
                    Button("Done editing") { editing.finish() }
                        .buttonStyle(.borderedProminent).disabled(editing.finishing)
                    Text("Click text or a photo to edit. Use the spread toolbar to apply or cancel.")
                }
                Text(editing.status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("Changes last until you quit.").font(.caption).foregroundStyle(.secondary)
                Divider()
                Button("Reload artwork") { reload(render: true) }.keyboardShortcut("r")
                    .disabled(refreshing || editing.liveSheet != nil)
                if refreshing { ProgressView().controlSize(.small) }
                Text(message).font(.caption).foregroundStyle(.secondary)

            }.padding().frame(minWidth: 220, idealWidth: 255, maxWidth: 320)
        }.onAppear {
            reload()
            editing.start(directory: directory)
        }
        .onChange(of: selection) { index in
            if editing.liveSheet != index { editing.finish() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willMiniaturizeNotification)) { _ in
            editing.finish()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            editing.stop()
        }
    }

    private func reload(render: Bool = false) {
        refreshing = true
        let folder = directory
        Task {
            defer { refreshing = false }
            do {
                let files = try await Task.detached {
                    let env = ProcessInfo.processInfo.environment
                    var source = folder
                    if render, let node = env["CANVAS_NODE"], let script = env["CANVAS_CAPTURE"] {
                        source = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
                        let worker = Process()
                        worker.executableURL = URL(fileURLWithPath: node)
                        worker.arguments = [script, source.path]
                        try worker.run()
                        worker.waitUntilExit()
                        guard worker.terminationStatus == 0 else {
                            throw CocoaError(.fileReadUnknown)
                        }
                    }
                    return try FileManager.default.contentsOfDirectory(at: source,
                        includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                        .filter { $0.pathExtension.lowercased() == "png" }
                        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                        .map { SheetItem(url: $0) }
                }.value
                guard !files.isEmpty else {
                    message = "No PNG files in \(folder.path)"
                    return
                }
                selection = min(selection, files.count - 1)
                sheets = files
                revision += 1
                message = "Loaded \(files.count) sheets"
            } catch { message = error.localizedDescription }
        }
    }
}

