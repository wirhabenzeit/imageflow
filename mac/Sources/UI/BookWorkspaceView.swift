import SwiftUI

/// Cross-platform SwiftUI outer workspace shell (`NavigationSplitView` + `.inspector` + `.toolbar`):
/// full-height sidebar on the leading side, canvas column + trailing inspector above the status bar,
/// and unified toolbar actions bound to `BookChromeState`.
public struct BookWorkspaceView<SidebarContent: View, CanvasColumnContent: View, InspectorContent: View, StatusBarContent: View>: View {
    public static var minimumCanvasWidth: CGFloat { 400 }
    public static var sidebarWidths: ClosedRange<CGFloat> { 180...340 }
    public static var inspectorWidths: ClosedRange<CGFloat> { 240...360 }

    @Bindable public var chrome: BookChromeState
    public var onCanvasSizeChanged: ((CGSize) -> Void)?
    public var onSidebarWidthChanged: ((CGFloat) -> Void)?
    public var onInspectorWidthChanged: ((CGFloat) -> Void)?
    @ViewBuilder public var sidebar: () -> SidebarContent
    @ViewBuilder public var canvasColumn: () -> CanvasColumnContent
    @ViewBuilder public var inspector: () -> InspectorContent
    @ViewBuilder public var statusBar: () -> StatusBarContent

    public init(
        chrome: BookChromeState,
        onCanvasSizeChanged: ((CGSize) -> Void)? = nil,
        onSidebarWidthChanged: ((CGFloat) -> Void)? = nil,
        onInspectorWidthChanged: ((CGFloat) -> Void)? = nil,
        @ViewBuilder sidebar: @escaping () -> SidebarContent,
        @ViewBuilder canvasColumn: @escaping () -> CanvasColumnContent,
        @ViewBuilder inspector: @escaping () -> InspectorContent,
        @ViewBuilder statusBar: @escaping () -> StatusBarContent
    ) {
        self.chrome = chrome
        self.onCanvasSizeChanged = onCanvasSizeChanged
        self.onSidebarWidthChanged = onSidebarWidthChanged
        self.onInspectorWidthChanged = onInspectorWidthChanged
        self.sidebar = sidebar
        self.canvasColumn = canvasColumn
        self.inspector = inspector
        self.statusBar = statusBar
    }

    private var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { chrome.sidebarMode == .hidden ? .detailOnly : .all },
            set: { next in
                if next == .detailOnly {
                    if chrome.sidebarMode != .hidden {
                        chrome.onChooseSidebarMode(.hidden)
                    }
                } else if chrome.sidebarMode == .hidden {
                    chrome.onChooseSidebarMode(chrome.sidebarLastVisibleMode)
                }
            }
        )
    }

    private var inspectorPresentedBinding: Binding<Bool> {
        Binding(
            get: { chrome.inspectorMode != .hidden },
            set: { shown in
                if !shown {
                    if chrome.inspectorMode != .hidden {
                        chrome.onChooseInspectorMode(.hidden)
                    }
                } else if chrome.inspectorMode == .hidden {
                    chrome.onChooseInspectorMode(chrome.inspectorLastVisibleMode)
                }
            }
        )
    }

    private var effectiveSidebarMode: PanelMode { chrome.sidebarMode == .hidden ? chrome.sidebarLastVisibleMode : chrome.sidebarMode }
    private var effectiveInspectorMode: PanelMode { chrome.inspectorMode == .hidden ? chrome.inspectorLastVisibleMode : chrome.inspectorMode }

    private var sidebarMin: CGFloat { effectiveSidebarMode == .compact ? PanelMode.compactExtent : Self.sidebarWidths.lowerBound }
    private var sidebarIdeal: CGFloat { effectiveSidebarMode == .compact ? PanelMode.compactExtent : chrome.sidebarSavedWidth }
    private var sidebarMax: CGFloat { effectiveSidebarMode == .compact ? PanelMode.compactExtent : Self.sidebarWidths.upperBound }

    private var inspectorMin: CGFloat { effectiveInspectorMode == .compact ? PanelMode.compactExtent : Self.inspectorWidths.lowerBound }
    private var inspectorIdeal: CGFloat { effectiveInspectorMode == .compact ? PanelMode.compactExtent : chrome.inspectorSavedWidth }
    private var inspectorMax: CGFloat { effectiveInspectorMode == .compact ? PanelMode.compactExtent : Self.inspectorWidths.upperBound }

    public var body: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            sidebar()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    onSidebarWidthChanged?(width)
                }
                #if os(macOS)
                // Must precede `navigationSplitViewColumnWidth` so macOS preserves column-width traits.
                .toolbar(removing: .sidebarToggle)
                #endif
                .navigationSplitViewColumnWidth(min: sidebarMin, ideal: sidebarIdeal, max: sidebarMax)
        } detail: {
            VStack(spacing: 0) {
                canvasColumn()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        onCanvasSizeChanged?(size)
                    }
                    .inspector(isPresented: inspectorPresentedBinding) {
                        inspector()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                                onInspectorWidthChanged?(width)
                            }
                            .inspectorColumnWidth(min: inspectorMin, ideal: inspectorIdeal, max: inspectorMax)
                    }
                    .transaction { if !chrome.animatePanelTransitions { $0.disablesAnimations = true } }

                statusBar()
                    .frame(height: StatusBarContentView.barHeight)
            }
            .frame(minWidth: Self.minimumCanvasWidth, maxWidth: .infinity, maxHeight: .infinity)
        }
        .transaction { if !chrome.animatePanelTransitions { $0.disablesAnimations = true } }
        .toolbar {
            BookWorkspaceToolbar(chrome: chrome)
        }
    }
}

public extension BookWorkspaceView where StatusBarContent == StatusBarContentView {
    /// Convenience initializer using `StatusBarContentView` directly (e.g. on iPadOS).
    init(
        chrome: BookChromeState,
        onCanvasSizeChanged: ((CGSize) -> Void)? = nil,
        onSidebarWidthChanged: ((CGFloat) -> Void)? = nil,
        onInspectorWidthChanged: ((CGFloat) -> Void)? = nil,
        @ViewBuilder sidebar: @escaping () -> SidebarContent,
        @ViewBuilder canvasColumn: @escaping () -> CanvasColumnContent,
        @ViewBuilder inspector: @escaping () -> InspectorContent
    ) {
        self.init(
            chrome: chrome,
            onCanvasSizeChanged: onCanvasSizeChanged,
            onSidebarWidthChanged: onSidebarWidthChanged,
            onInspectorWidthChanged: onInspectorWidthChanged,
            sidebar: sidebar,
            canvasColumn: canvasColumn,
            inspector: inspector,
            statusBar: { StatusBarContentView(chrome: chrome) }
        )
    }
}

/// Cross-platform SwiftUI toolbar bound to `BookChromeState`: sidebar toggle, undo/redo, zoom group,
/// export menu, Focus Mode, and inspector toggle.
public struct BookWorkspaceToolbar: ToolbarContent {
    public let chrome: BookChromeState

    public init(chrome: BookChromeState) {
        self.chrome = chrome
    }

    public var body: some ToolbarContent {
        ToolbarItem(id: "imageflow.sidebar", placement: .navigation) {
            Menu {
                panelModeMenu(current: chrome.sidebarMode, choose: chrome.onChooseSidebarMode)
            } label: {
                Label("Sidebar", systemImage: "sidebar.leading")
            } primaryAction: {
                chrome.onToggleSidebar()
            }
            .help(chrome.sidebarTooltip)
        }

        ToolbarItem(id: "imageflow.undo", placement: .primaryAction) {
            Button {
                chrome.onUndo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .disabled(!chrome.canUndo)
            .help(chrome.undoTooltip)
        }

        ToolbarItem(id: "imageflow.redo", placement: .primaryAction) {
            Button {
                chrome.onRedo()
            } label: {
                Label("Redo", systemImage: "arrow.uturn.forward")
            }
            .disabled(!chrome.canRedo)
            .help(chrome.redoTooltip)
        }

        ToolbarItem(id: "imageflow.zoom", placement: .primaryAction) {
            HStack(spacing: 0) {
                Button {
                    chrome.onZoomOut()
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 24, height: 22)
                }
                .disabled(!chrome.canZoomOut)
                .help("Zoom Out (⌘−)")
                .accessibilityLabel("Zoom Out")

                Divider().frame(height: 14)

                Button {
                    chrome.onZoomFit()
                } label: {
                    Text(chrome.zoomLabel)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(chrome.isZoomFitted ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                        .frame(width: 58, height: 22)
                }
                .help(chrome.zoomTooltip)
                .accessibilityLabel(chrome.zoomLabel)

                Divider().frame(height: 14)

                Button {
                    chrome.onZoomIn()
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 22)
                }
                .disabled(!chrome.canZoomIn)
                .help("Zoom In (⌘+)")
                .accessibilityLabel("Zoom In")
            }
            .buttonStyle(.borderless)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Zoom")
        }

        if let canPresent = chrome.canPresent {
            ToolbarItem(id: "imageflow.presentation", placement: .primaryAction) {
                Button {
                    chrome.onPresent()
                } label: {
                    Label("Presentation", systemImage: "play.rectangle")
                }
                .disabled(!canPresent)
                .help(chrome.presentationTooltip)
            }
        }

        ToolbarItem(id: "imageflow.export", placement: .primaryAction) {
            Menu {
                Button("Export Content PDF…") { chrome.onExportContent() }
                    .disabled(!chrome.canExportContent)
                Button("Export Cover PDF…") { chrome.onExportCover() }
                    .disabled(!chrome.canExportCover)
                Button("Export Proof…") { chrome.onExportProof() }
                    .disabled(!chrome.canExportProof)
            } label: {
                Label(
                    chrome.isExporting ? "Cancel Export" : "Export PDF",
                    systemImage: chrome.isExporting ? "xmark" : "square.and.arrow.up"
                )
            } primaryAction: {
                chrome.onExportClick()
            }
            .disabled(!chrome.canExport)
            .help(chrome.exportTooltip)
        }

        ToolbarItem(id: "imageflow.focus", placement: .primaryAction) {
            Button {
                chrome.onToggleFocusMode()
            } label: {
                Label(
                    "Focus Mode",
                    systemImage: chrome.isFocusMode
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right"
                )
            }
            .help(chrome.focusTooltip)
        }

        ToolbarItem(id: "imageflow.inspector", placement: .primaryAction) {
            Menu {
                panelModeMenu(current: chrome.inspectorMode, choose: chrome.onChooseInspectorMode)
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            } primaryAction: {
                chrome.onToggleInspector()
            }
            .help(chrome.inspectorTooltip)
        }
    }

    @ViewBuilder
    private func panelModeMenu(current: PanelMode, choose: @escaping (PanelMode) -> Void) -> some View {
        ForEach(PanelMode.allCases, id: \.self) { mode in
            Button {
                choose(mode)
            } label: {
                if current == mode {
                    Label(mode.title, systemImage: "checkmark")
                } else {
                    Text(mode.title)
                }
            }
        }
    }
}
