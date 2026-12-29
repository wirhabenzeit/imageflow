import ImageFlowPageChannel
import SwiftUI

@MainActor @Observable
final class Spike {
    static let shared = Spike()
    var book: SpikeBook?
    var problem: String?
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: SpikeBook.bundled.appendingPathComponent("books").path)) ?? []).sorted()
    @ObservationIgnored var server: ControlServer?

    @discardableResult
    func open(_ name: String, viewport: Bool = true, wall: Bool = true) async throws -> SpikeBook {
        book?.end()
        book = nil
        do {
            let next = try await SpikeBook.open(name, viewport: viewport, wall: wall)
            book = next
            return next
        } catch { problem = "\(error)"; throw error }
    }
}

@main
struct SpikeApp: App {
    var body: some Scene { WindowGroup { RootView().onAppear { Spike.shared.server = Spike.shared.server ?? ControlServer() } } }
}

struct RootView: View {
    private var spike = Spike.shared
    var body: some View {
        NavigationSplitView {
            List {
                Section("Books") {
                    ForEach(spike.names, id: \.self) { name in
                        Button(name) { Task { if let book = try? await spike.open(name), let first = book.sheets.first { _ = try? await book.show(first) } } }
                    }
                }
                if let book = spike.book {
                    Section("Sheets of " + book.name) {
                        ForEach(book.sheets, id: \.self) { sheet in Button(sheet) { Task { _ = try? await book.show(sheet) } }.bold(sheet == book.shown) }
                    }
                }
            }
        } detail: {
            VStack(spacing: 0) {
                ZStack {
                    Stage()
                    Color(uiColor: .secondarySystemBackground)
                    if let book = spike.book { LivePage(book: book).id(ObjectIdentifier(book)).aspectRatio(book.aspect, contentMode: .fit).padding(12) }
                }
                Divider()
                HStack(spacing: 20) {
                    Text(spike.book?.editing?.label ?? spike.problem ?? "Nothing is edited").lineLimit(1)
                    Spacer()
                    if let zoom = spike.book?.bar?.zoom { Text("Zoom \(zoom, specifier: "%.2f")") }
                    ForEach(spike.book?.bar?.buttons ?? [], id: \.id) { button in Button(button.label) { Task { try? await spike.book?.act(button.id) } } }
                    Button("Undo") { Task { await spike.book?.undo() } }.disabled(spike.book?.history.undo == nil)
                    Button("Done") { Task { try? await spike.book?.finish() } }.disabled(spike.book?.editing == nil)
                }.padding(12)
            }
        }
    }
}
/// Where the hidden pages lie, below what is shown.
private struct Stage: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { let view = UIView(); view.clipsToBounds = true; WebKitHiddenPages.stage = view; return view }
    func updateUIView(_ view: UIView, context: Context) {}
}
private struct LivePage: UIViewRepresentable {
    let book: SpikeBook
    func makeUIView(context: Context) -> UIView { book.editor.web }
    func updateUIView(_ view: UIView, context: Context) {}
}
