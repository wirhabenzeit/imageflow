import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ShellApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup(server.book.title) {
            BookWindow()
        }
        .defaultSize(width: 1100, height: 850)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // `swift run` starts a bare executable: make it a regular app with a Dock icon and focus.
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
final class ShellModel: ObservableObject {
    @Published var message = "Rendering…"
    @Published var busy = false
    @Published var report: String?
    @Published var zoom = 0.75
    @Published var surface = Surface.interior
    let webView: WKWebView

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(server, forURLScheme: "imageflow")
        // The export frame stacks its print pages at the left edge: for reading, centre them on a grey desk.
        configuration.userContentController.addUserScript(WKUserScript(source: """
            const style = document.createElement('style');
            style.textContent = 'html { background: #6e6e6e; } body { margin: 0; padding: 24px 0; } ' +
              '.if-print-page { margin: 0 auto 24px; box-shadow: 0 2px 14px rgba(0, 0, 0, .45); }';
            document.documentElement.append(style);
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.pageZoom = zoom
        load()
    }

    func load() {
        var url = server.bookURL
        if surface == .cover { url = URL(string: url.absoluteString + "?view=cover")! }
        webView.load(URLRequest(url: url))
        message = server.book.title
        if let path = ProcessInfo.processInfo.environment["SHELL_SNAPSHOT"] {
            // Debugging: the preview as a PNG a few seconds after it loads, then quit.
            Task {
                for _ in 0..<600 where (try? await webView.evaluateJavaScript("!!window.imageflowRenderStatus")) as? Bool != true {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .seconds(1))
                if let image = try? await webView.takeSnapshot(configuration: nil),
                   let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
                NSApp.terminate(nil)
            }
        }
    }

    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = server.book.title + (surface == .cover ? " - Cover" : "") + " (WebKit).pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        report = nil
        let exporter = Exporter(server: server, repo: options.repo) { [weak self] in self?.message = $0 }
        Task {
            do {
                let started = Date()
                report = try await exporter.export(surface, to: url)
                message = String(format: "Exported in %.1f s", Date().timeIntervalSince(started))
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                message = "Export failed"
                report = String(describing: error)
            }
            busy = false
        }
    }
}

struct WebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

struct BookWindow: View {
    @StateObject private var model = ShellModel()

    var body: some View {
        HSplitView {
            WebView(webView: model.webView)
                .background(Color(nsColor: .underPageBackgroundColor))
                .frame(minWidth: 500)
            if let report = model.report {
                ScrollView {
                    Text(report).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .frame(minWidth: 280, idealWidth: 360)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Surface", selection: $model.surface) {
                    Text("Spreads").tag(Surface.interior)
                    Text("Cover").tag(Surface.cover)
                }
                .pickerStyle(.segmented)
                .onChange(of: model.surface) { model.load() }
            }
            ToolbarItem(placement: .status) {
                Text(model.message).foregroundStyle(.secondary)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Slider(value: $model.zoom, in: 0.25...1.5) { Text("Zoom") }
                    .frame(width: 120)
                    .onChange(of: model.zoom) { model.webView.pageZoom = model.zoom }
                Button {
                    model.export()
                } label: {
                    Label("Export PDF", systemImage: "square.and.arrow.up")
                }
                .disabled(model.busy)
            }
        }
    }
}
