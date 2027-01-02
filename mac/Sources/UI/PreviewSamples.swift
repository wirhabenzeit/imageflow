#if DEBUG
import CoreGraphics
import ImageFlowBookCore
import ImageFlowPageChannel
import ImageFlowSyncSetup
import SwiftUI

/// The bars and panels in states that are hard to fit, for the previews below and for `PanelLayoutTests`, which lays each of them out as narrow as the window makes it.
@MainActor
enum PreviewSample: String, CaseIterable {
    case cropBar, textBar, settingsBar, assetHeader, assetFilter, statusBar, settings

    /// As long as a template's author, or a translation, may make them.
    private nonisolated static let long = (title: "Bildunterschrift mit Aufnahmeort", choice: "Außermittig ausgerichtet", setting: "Mindestabstand zum Seitenrand", group: "Veröffentlichungseinstellungen")

    /// The least that the window leaves it, and what it has in a usual one.
    var widths: ClosedRange<CGFloat> {
        switch self {
        // `minimumCanvasWidth` of the window's shell, less the margins of the bar.
        case .cropBar, .textBar, .settingsBar: 376 ... 900
        case .assetHeader: 400 ... 1000
        // `minimumWidth` of the window's shell.
        case .statusBar: 822 ... 1440
        case .assetFilter: 320 ... 320
        // The Inspector, less its insets.
        case .settings: 208 ... 328
        }
    }
    /// It is no higher than this whatever is in it; nil for one that may grow.
    var height: CGFloat? {
        switch self {
        case .cropBar, .textBar, .settingsBar: EditBarContentView.barHeight
        case .assetHeader: AssetHeaderState.barHeight
        case .statusBar: StatusBarContentView.barHeight
        case .assetFilter, .settings: nil
        }
    }

    @ViewBuilder func view(width: CGFloat) -> some View {
        switch self {
        case .cropBar:
            EditBarContentView(controller: bar(EditBarState(kind: .crop, label: Self.long.title, zoom: 1.4, minZoom: 1, maxZoom: 4, center: CGPoint(x: 0.5, y: 0.5), ppi: 184, resolutionStatus: .warn,
                                                            canReset: true, canTurn: true, canRemove: true), width))
        case .textBar:
            EditBarContentView(controller: bar(EditBarState(kind: .text, label: Self.long.title, buttons: [
                EditBarButton(id: "bold", label: "Bold", symbol: "B", active: true), EditBarButton(id: "italic", label: "Italic", symbol: "I", active: false),
                EditBarButton(id: "strike", label: "Strikethrough", symbol: "S", active: false, disabled: true)]), width))
        case .settingsBar:
            EditBarContentView(controller: bar(EditBarState(kind: .element, bar: EditBarDescription(owner: "element:map", revision: 1, hint: nil, items: [
                .label(.init(id: "title", text: Self.long.title, tone: .title, hint: nil))] + Self.fields.map { .field(.init(id: $0.target.key.text, isEnabled: true, field: $0)) })), width))
        case .assetHeader: AssetHeaderContentView(state: Self.header)
        case .assetFilter: AssetFilterContentView(state: Self.header.filter)
        case .statusBar: StatusBarContentView(chrome: Self.chrome)
        case .settings: SettingsView(settings: SettingsModel(Self.fields.map { .field($0) } + [.group(.init(label: Self.long.group, items: [.field(Self.fields[1])]))])).panelControls()
        }
    }

    private func bar(_ state: EditBarState, _ width: CGFloat) -> EditBarController {
        let bar = EditBarController()
        bar.availableWidth = width
        bar.apply(state)
        return bar
    }
    private static let fields: [InspectorModel.Field] = {
        func field(_ key: String, _ kind: Parameter.Kind, _ value: Value) -> InspectorModel.Field {
            let label = long.setting + " " + key
            return .init(target: ParameterAddress(sheet: nil, key: ExactString(key)), parameter: Parameter(kind, label: label, defaultValue: value, unit: kind == .boolean ? nil : "mm"), label: label, value: value)
        }
        return [field("A", .number(min: 0, max: 40, isInteger: false), .number(12)), field("B", .options([long.choice, long.group]), .string(long.choice)), field("C", .boolean, .bool(true))]
    }()
    private static let header: AssetHeaderState = {
        let list = AssetStripModel(), providers: [SourceProvider] = [.package, .linked, .photos]
        list.apply(AssetState(photos: providers.map { AssetItem(.photo(.init(rating: 4, marks: Set(AssetViewOptions.Mark.allCases))), source: $0.rawValue, name: $0.rawValue, fileName: "a.jpg", provider: $0, isUnused: true) }, texts: []))
        list.setFilter(AssetFilter(placement: .unused, minRating: 3, colors: [.red, .blue]))
        let header = AssetHeaderState(list)
        header.filter.prepare()
        return header
    }()
    private static let busy = Busy()
    private static let chrome: BookChromeState = {
        let chrome = BookChromeState()
        chrome.source = busy
        chrome.isClosedToEditing = true
        chrome.spreadPosition = "Spread 103 of 117"
        return chrome
    }()

    private final class Busy: BookChromeSource {
        let isBusy = true, isExporting = true, canExportContent = true
        let activeTask: BookChromeState.TaskProgress? = .init(text: "Exporting " + long.title, done: 103, total: 117, canCancel: true)
        let checkBadge: BookChromeState.CheckBadge? = .init(isChecking: false, hasReport: true, text: "12 errors, 103 warnings", errorCount: 12, warningCount: 103, isErrorState: true)
        let syncWords: SyncWords? = nil, agents: [String]? = ["Claude"]
    }
}

#Preview("Edit bar") {
    VStack(spacing: 16) { ForEach([PreviewSample.cropBar, .textBar, .settingsBar], id: \.self) { bar in ForEach([bar.widths.upperBound, bar.widths.lowerBound], id: \.self) { bar.view(width: $0) } } }.padding().frame(width: 940)
}
#Preview("Asset bar") {
    VStack(spacing: 16) { ForEach([1000, 640, 400] as [CGFloat], id: \.self) { PreviewSample.assetHeader.view(width: $0).frame(width: $0) } }.padding()
}
#Preview("Asset filter") { PreviewSample.assetFilter.view(width: 320) }
#Preview("Status bar") { PreviewSample.statusBar.view(width: 900).frame(width: 900) }
#Preview("Settings") { HStack(alignment: .top, spacing: 32) { ForEach([328, 208] as [CGFloat], id: \.self) { PreviewSample.settings.view(width: $0).frame(width: $0) } }.padding() }
#endif
