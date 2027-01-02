import ImageFlowBookCore
import ImageFlowPageChannel
import SwiftUI

/// The floating bottom edit bar over the canvas: photo crop controls, text formatting buttons,
/// or schema-driven element/popover settings, rendered natively in SwiftUI on macOS and iPadOS.
public struct EditBarContentView: View {
    public static let barHeight: CGFloat = 40
    public static let cornerRadius: CGFloat = 12

    @Bindable public var controller: EditBarController
    /// The text size the reader chose. The bar, which has one height, follows it only so far; what opens from it follows it all the way.
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(controller: EditBarController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 8) {
            if let note = controller.note { EditBarNoteView(note: note, controller: controller).frame(maxWidth: min(controller.availableWidth > 0 ? controller.availableWidth : .infinity, 420)) }
            WidthLimit(width: controller.availableWidth > 0 ? controller.availableWidth : .infinity) { bar }.fixedSize(horizontal: true, vertical: false)
        }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            switch controller.snapshot.kind {
            case .none:
                EmptyView()
            case .crop:
                cropControls
            case .text:
                textControls
            case .element, .popover:
                settingsControls
            }

            Divider()
                .frame(height: 18)
                .padding(.horizontal, 4)

            Button("Done") {
                controller.pressDone()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fontWeight(.semibold)
            .fixedSize()
            .help("Done (↩)")
            .accessibilityLabel("Done")
        }
        .padding(.horizontal, 12)
        .frame(height: Self.barHeight)
        .compactTextSize()
        .modifier(EditBarGround())
        .help(controller.snapshot.bar?.hint ?? "")
    }

    // MARK: - Crop mode

    /// What goes into the menu, one step after another, as the canvas gets narrower; the photo's name goes last. The zoom and the resolution stay.
    enum CropFit: Int, CaseIterable {
        case all, turnsInMenu, wordsInMenu, tight

        var showsTurns: Bool { self == .all }
        var showsWords: Bool { rawValue < CropFit.wordsInMenu.rawValue }
        var isTight: Bool { self == .tight }
    }
    private var hasSettings: Bool { controller.showsPhotoSettings && controller.photo?.settings.contains { !$0.visibleFields.isEmpty } == true }
    private var hasCaption: Bool { controller.showsPhotoSettings && controller.photo?.state?.selectedPhoto?.caption?.printed == true }

    private var cropControls: some View {
        ViewThatFits(in: .horizontal) { ForEach(CropFit.allCases, id: \.self) { cropRow($0) } }
            .overControlPlaces { _, places in
                if let place = places["Settings"] { PopoverPlace().popover(isPresented: shows(.settings), arrowEdge: .top) { if let photo = controller.photo { BoxSettings(photo: photo).dynamicTypeSize(typeSize) } }.placed(at: place) }
                if let place = places["Photo actions"] {
                    PopoverPlace().popover(isPresented: shows(.photos), arrowEdge: .top) { if let photo = controller.photo { PhotoChoices(model: photo) { controller.cropPanel = nil }.dynamicTypeSize(typeSize) } }.placed(at: place)
                    PopoverPlace().popover(isPresented: shows(.values), arrowEdge: .top) { CropValues(settings: controller.cropValues).dynamicTypeSize(typeSize) }.placed(at: place)
                }
            }
            .padding(.trailing, 4)
    }

    private func cropRow(_ fit: CropFit) -> some View {
        let state = controller.snapshot
        return HStack(spacing: 8) {
            if !fit.isTight {
                WidthLimit(width: 180) { Text(state.label).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail) }
                    .padding(.trailing, 4)
            }

            Slider(
                value: Binding(
                    get: { controller.sliderLogZoom },
                    set: { controller.zoomChanged($0) }
                ),
                in: controller.minLogZoom...controller.maxLogZoom,
                onEditingChanged: { controller.zoomEditingChanged($0) }
            )
            .controlSize(.small)
            .frame(width: fit.isTight ? 90 : 130)
            .accessibilityLabel("Zoom")
            .accessibilityValue(String(format: "%.1f times", state.zoom))

            Text(String(format: "%.1f×", state.zoom))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(minWidth: 34, alignment: .trailing)
                // The slider says it.
                .accessibilityHidden(true)

            if let ppi = state.ppi {
                ResolutionBadgeView(ppi: ppi, status: state.resolutionStatus)
            }

            if state.canTurn, fit.showsTurns {
                Button("Rotate Left", systemImage: "rotate.left") { controller.turn(.left) }.modifier(IconInBar(hint: "Rotate Left ([)"))
                Button("Rotate Right", systemImage: "rotate.right") { controller.turn(.right) }.modifier(IconInBar(hint: "Rotate Right (])"))
            }

            if fit.showsWords {
                Button("Reset Crop") { controller.resetCrop() }
                    .buttonStyle(.bordered).controlSize(.small).fixedSize()
                    .disabled(!state.canReset)
                    .help("Fit the photo to its frame")
            }

            if hasSettings {
                Button { controller.cropPanel = .settings } label: { Label { Text("Settings") } icon: { Self.icon("slider.horizontal.3") } }
                    .modifier(IconInBar(hint: "Settings of the box"))
                    .controlPlace("Settings", row: fit.rawValue)
            }
            if hasCaption, fit.showsWords {
                Button("Caption…") { controller.onCaption?() }.buttonStyle(.bordered).controlSize(.small).fixedSize().help("Edit the caption of the photo")
            }

            Menu { photoActions(fit) } label: { Label { Text("More photo actions") } icon: { Self.icon("ellipsis") } }
                .labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.bordered).menuIndicator(.hidden).controlSize(.small).fixedSize()
                .help("More photo actions")
                .controlPlace("Photo actions", row: fit.rawValue)
        }
    }

    @ViewBuilder func photoActions(_ fit: CropFit) -> some View {
        let state = controller.snapshot
        if controller.photo != nil { Button("Replace Photo…") { controller.cropPanel = .photos }.disabled(controller.photo?.canReplace != true) }
        if hasCaption, !fit.showsWords { Button("Caption…") { controller.onCaption?() } }
        if state.center != nil { Button("Crop Values…") { controller.cropPanel = .values } }
        if !fit.showsWords { Button("Reset Crop") { controller.resetCrop() }.disabled(!state.canReset) }
        if state.canTurn {
            Divider()
            if !fit.showsTurns {
                Button("Rotate Left") { controller.turn(.left) }
                Button("Rotate Right") { controller.turn(.right) }
            }
            Button("Flip Horizontally") { controller.turn(.flipHorizontal) }
            Button("Flip Vertically") { controller.turn(.flipVertical) }
        }
        if state.canRemove {
            Divider()
            Button("Remove Photo", role: .destructive) { controller.removePhoto() }
        }
    }

    /// As high as the pictures of the buttons beside it, which these are not by themselves.
    private static func icon(_ name: String) -> some View { Image(systemName: name).frame(width: 14, height: 14) }

    private func shows(_ panel: EditBarController.CropPanel) -> Binding<Bool> {
        Binding { controller.cropPanel == panel } set: { if $0 { controller.cropPanel = panel } else if controller.cropPanel == panel { controller.cropPanel = nil } }
    }

    // MARK: - Text mode

    @ViewBuilder
    private var textControls: some View {
        let state = controller.snapshot

        WidthLimit(width: 180) { Text(state.label).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail) }
            .padding(.trailing, 4)

        ForEach(state.buttons) { button in
            FormatToggleButton(button: button) {
                controller.toggleFormat(button.id)
            }
        }

        if let elsewhere = state.elsewhere {
            WidthLimit(width: 240) { Text(elsewhere).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }.help(elsewhere)
        }
    }

    // MARK: - Element / Popover settings mode

    /// The row with as many of its settings as there is room for, and the others behind `More`.
    private var settingsControls: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((0...controller.rowFields.count).reversed(), id: \.self) { settingsRow(inRow: $0) }
        }
        .overControlPlaces { count, places in
            if let place = places["More"] {
                PopoverPlace().popover(isPresented: $controller.isMorePresented, arrowEdge: .bottom) { moreSettings(behind: count) }.placed(at: place)
            }
        }
        .padding(.trailing, 4)
    }

    private func settingsRow(inRow count: Int) -> some View {
        HStack(spacing: 12) {
            ForEach(controller.labels) { item in
                WidthLimit(width: 220) {
                    Text(item.text)
                        .font(.callout.weight(item.tone == .title ? .semibold : .regular))
                        .foregroundStyle(labelColor(for: item.tone))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                    .help(item.hint ?? "")
            }

            ForEach(controller.menus) { menu in
                Menu {
                    EditBarOptionList(options: menu.options) { optionID in
                        controller.chooseMenuOption(menuID: menu.id, optionID: optionID)
                    }
                } label: {
                    Label(menu.label, systemImage: "doc.text")
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 220, alignment: .leading)
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .fixedSize()
                .disabled(!menu.isEnabled)
                .help(menu.hint ?? "")
                .accessibilityLabel(menu.label)
            }

            ForEach(controller.rowFields.prefix(count)) { inline in
                SettingControl(state: inline.state, isInRow: true)
                    .controlSize(.small)
                    .font(.callout)
                    .fixedSize()
                    .disabled(!inline.state.isEnabled)
            }

            if count < controller.rowFields.count || controller.moreSettings != nil { moreButton(inRow: count) }

            ForEach(controller.actionButtons) { button in
                Button(button.label) {
                    controller.pressItemButton(button.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(!button.isEnabled)
                .help(button.hint ?? "")
            }
        }
    }

    private func moreButton(inRow count: Int) -> some View {
        let isAlone = count == 0
        return Button {
            controller.isMorePresented.toggle()
        } label: {
            Label(isAlone ? "Settings" : "More", systemImage: "slider.horizontal.3")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help(isAlone ? "" : "More settings")
        .controlPlace("More", row: count)
    }

    private func moreSettings(behind count: Int) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(controller.rowFields.dropFirst(count)) { SettingsView(settings: $0.settings) }
                if let more = controller.moreSettings { SettingsView(settings: more) }
            }
            .padding(16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 440)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 280)
        .dynamicTypeSize(typeSize)
    }

    private func labelColor(for tone: EditBarDescription.Label.Tone?) -> Color {
        switch tone {
        case .error: .red
        case .title: .primary
        case .warning, nil: .secondary
        }
    }
}

/// What is in it at its own width, and no wider than this: then it is offered this width, and shows what fits. A frame with a `maxWidth` would take all the room there is.
private struct WidthLimit: SwiftUI.Layout {
    let width: CGFloat

    private func offer(_ proposal: ProposedViewSize, to view: LayoutSubview) -> ProposedViewSize {
        let limit = min(proposal.width ?? .infinity, width), own = ProposedViewSize(width: nil, height: proposal.height)
        return view.sizeThatFits(own).width <= limit ? own : ProposedViewSize(width: limit, height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first.map { $0.sizeThatFits(offer(proposal, to: $0)) } ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if let view = subviews.first { view.place(at: bounds.origin, proposal: offer(proposal, to: view)) }
    }
}

/// What the bar floats on: Liquid Glass, which has an edge of its own, and before macOS 26 and iPadOS 26 a material with a hairline.
struct EditBarGround: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: EditBarContentView.cornerRadius, style: .continuous)
        if #available(macOS 26, iOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).overlay { shape.strokeBorder(Color.hairline, lineWidth: 1) }
        }
    }
}

private struct IconInBar: ViewModifier {
    let hint: String
    func body(content: Content) -> some View { content.labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.small).help(hint) }
}

/// The crop as numbers, which is all there is for a frame that the template turns.
private struct CropValues: View {
    let settings: SettingsModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeading("Crop Values")
            SettingsView(settings: settings).panelControls()
        }
        .padding(16).frame(width: 260)
    }
}

/// What the Inspector has of the box, while that is closed.
private struct BoxSettings: View {
    let photo: SelectedPhoto
    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) { ForEach(photo.settings.filter { !$0.visibleFields.isEmpty }) { SettingsView(settings: $0) } }.panelControls().padding(16)
        }
        .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 440).fixedSize(horizontal: false, vertical: true).frame(width: 280)
    }
}

private struct FormatToggleButton: View {
    let button: EditBarButton
    let action: () -> Void

    var body: some View {
        // The page answers with what the text has now.
        Toggle(isOn: Binding { button.active } set: { _ in action() }) { labelText.frame(minWidth: 22) }
            .toggleStyle(.button)
            .controlSize(.small)
            .disabled(button.isDisabled)
            .help(button.label)
            .accessibilityLabel(button.label)
    }

    private var labelText: Text {
        let text = button.symbol ?? button.label
        switch button.id {
        case "italic":
            return Text(text).font(.body).italic()
        case "strike":
            return Text(text).font(.body.weight(.semibold)).strikethrough()
        default:
            return Text(text).font(.body.weight(.semibold))
        }
    }
}

private struct ResolutionBadgeView: View {
    let ppi: Int
    let status: EditBarState.ResolutionStatus

    var body: some View {
        Text("\(ppi) ppi")
            .font(.subheadline.weight(.medium).monospacedDigit())
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .quietGround(background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
            .help(tooltip)
            .accessibilityLabel("Print resolution")
            .accessibilityValue("\(ppi) ppi")
    }

    private var foreground: Color {
        switch status {
        case .ok: .secondary
        case .warn: .orange
        case .low: .red
        }
    }

    private var background: Color {
        switch status {
        case .ok: .secondary.opacity(0.12)
        case .warn: .orange.opacity(0.18)
        case .low: .red.opacity(0.18)
        }
    }

    private var tooltip: String {
        switch status {
        case .ok: "Print resolution"
        case .warn: "Print resolution below the template's target"
        case .low: "Print resolution below the template's minimum"
        }
    }
}

private struct EditBarOptionList: View {
    let options: [EditBarDescription.Option]
    let onChoose: (String) -> Void

    var body: some View {
        ForEach(Array(options.enumerated()), id: \.offset) { _, option in
            if option.startsGroup { Divider() }
            if let nested = option.options {
                Menu(option.label) {
                    EditBarOptionList(options: nested, onChoose: onChoose)
                }
                .disabled(!option.isEnabled)
            } else {
                Button(option.label) {
                    onChoose(option.id)
                }
                .disabled(!option.isEnabled)
                .help(option.hint ?? "")
            }
        }
    }
}
