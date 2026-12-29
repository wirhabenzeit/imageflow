import AppKit
import SwiftUI

// SidebarDrag [FOLDER] [--check]   FOLDER has a PNG for each sheet. With --check the app drags by itself, says what came of it and quits.
let arguments = CommandLine.arguments.dropFirst(), isCheck = arguments.contains("--check")

private struct AppKitList: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct Comparison: View {
    let book: Book
    @State private var times = 1

    var body: some View {
        HSplitView {
            column("SwiftUI", SheetListView(model: book.list, pictures: book.pictures))
            column("AppKit (the app’s)", AppKitList(view: book.appKit))
            VStack(alignment: .leading, spacing: 8) {
                Picker("Book", selection: $times) { Text("43 sheets").tag(1); Text("430 sheets").tag(10) }.pickerStyle(.segmented).onChange(of: times) { book.open(times: times) }
                Text("Drag a sheet between others to move it, a page onto the page beside it to swap them, and rest at an edge to scroll. Escape cancels.").foregroundStyle(.secondary)
                List(Array(book.log.enumerated().reversed()), id: \.offset) { Text($0.element) }
            }
            .padding().frame(minWidth: 240, maxWidth: .infinity)
        }
        .overlay(alignment: .topLeading) { DraggedPicture(model: book.list, pictures: book.pictures) }
        .coordinateSpace(.named(DraggedPicture.space))
    }
    private func column(_ title: String, _ list: some View) -> some View {
        VStack(spacing: 0) { Text(title).font(.headline).padding(8); Divider(); list }.frame(minWidth: 140, idealWidth: 240, maxWidth: 420)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let folder = arguments.first { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
    let book = try! Book(folder: folder)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 800), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Sidebar drag"
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Comparison(book: book))
    window.center()
    let menu = NSMenu(), item = NSMenuItem()
    item.submenu = NSMenu()
    item.submenu!.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    menu.addItem(item)
    app.mainMenu = menu
    NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in MainActor.assumeIsolated { NSApp.terminate(nil) } }
    window.makeKeyAndOrderFront(nil)
    // Also for a check: SwiftUI gives no drag to an app that is not the active one.
    app.activate(ignoringOtherApps: true)
    if isCheck { Task { await Check(book: book, window: window).run() } }
    app.run()
}
