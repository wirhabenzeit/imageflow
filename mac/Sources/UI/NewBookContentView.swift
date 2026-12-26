import ImageFlowLibrary
import Observation
import SwiftUI

/// What New Book offers and what is chosen there (src/StarterPicker.tsx).
@MainActor @Observable
public final class NewBookState {
    public struct Group: Identifiable, Equatable { public let title: String, templates: [LibraryTemplate]; public var id: String { title } }
    public enum Start: String, Hashable, Sendable { case opening, empty }

    /// nil while they are read for the first time.
    public private(set) var templates: [LibraryTemplate]?
    public var selected: String?
    public var start = Start.opening
    /// The book is being made.
    public var isBusy = false
    public var failure: String?

    @ObservationIgnored public var onCreate: ((LibraryTemplate, _ withOpeningSpreads: Bool) -> Void)?
    @ObservationIgnored public var onCancel: (() -> Void)?
    @ObservationIgnored public var onManage: (() -> Void)?

    public init() {}

    public func show(_ templates: [LibraryTemplate]) {
        self.templates = templates
        if chosen == nil { selected = usable.first?.id }
    }

    /// The user's own come first: whoever has some mostly wants those. Without any the app's need no heading.
    public var groups: [Group] {
        let all = templates ?? [], own = all.filter { !$0.isBuiltIn }, shipped = all.filter(\.isBuiltIn)
        guard !own.isEmpty else { return shipped.isEmpty ? [] : [Group(title: "", templates: shipped)] }
        return [Group(title: "Your Templates", templates: own), Group(title: "ImageFlow", templates: shipped)].filter { !$0.templates.isEmpty }
    }
    private var usable: [LibraryTemplate] { groups.flatMap(\.templates).filter { $0.unavailable == nil } }
    public var chosen: LibraryTemplate? { usable.first { $0.id == selected } }
    public var canCreate: Bool { chosen != nil && !isBusy }
    /// Some template cannot be used: the Templates window says why.
    public var offersManaging: Bool { templates.map { $0.contains { $0.unavailable != nil } || usable.isEmpty } ?? false }

    /// With the arrow keys, over the headings.
    public func move(by steps: Int) {
        guard !isBusy, let at = usable.firstIndex(where: { $0.id == selected }) else { return }
        selected = usable[min(max(0, at + steps), usable.count - 1)].id
    }
    public func create() {
        guard canCreate, let chosen else { return }
        failure = nil
        onCreate?(chosen, chosen.openingSpreads > 0 && start == .opening)
    }
}

/// The templates a new book can be made from.
public struct NewBookContentView: View {
    @Bindable var state: NewBookState
    @FocusState private var hasFocus: Bool
    @State private var columns = 3
    public init(state: NewBookState) { self.state = state }

    private static let cell: CGFloat = 190, gap: CGFloat = 20

    public var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView {
                    content.padding(20)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columns = max(1, Int(($0 - 40 + Self.gap) / (Self.cell + Self.gap))) }
                .focusable()
                .focusEffectDisabled()
                .focused($hasFocus)
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                    state.move(by: [.leftArrow: -1, .rightArrow: 1, .upArrow: -columns][press.key] ?? columns)
                    if let selected = state.selected { withAnimation { scroller.scrollTo(selected) } }
                    return .handled
                }
            }
            Divider()
            footer.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(minWidth: 480, minHeight: 360)
        .onAppear { hasFocus = true }
    }

    @ViewBuilder private var content: some View {
        if state.templates == nil {
            ProgressView("Loading templates…").controlSize(.small).frame(maxWidth: .infinity, minHeight: 280)
        } else if state.groups.isEmpty {
            ContentUnavailableView("No Templates", systemImage: "book.closed", description: Text("Import a template in the Templates window."))
        }
        VStack(alignment: .leading, spacing: 24) {
            ForEach(state.groups) { group in
                VStack(alignment: .leading, spacing: 12) {
                    if !group.title.isEmpty { Text(group.title).font(.headline) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cell), spacing: Self.gap, alignment: .top)], alignment: .leading, spacing: Self.gap) {
                        ForEach(group.templates) { cell($0).id($0.id) }
                    }
                }
            }
        }
    }

    private func cell(_ template: LibraryTemplate) -> some View {
        let isSelected = state.selected == template.id, isUsable = template.unavailable == nil
        return VStack(spacing: 8) {
            TemplateCover(template: template)
                .frame(height: 130)
                .padding(8)
                .background(isSelected ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2) }
            VStack(spacing: 2) {
                Text(template.label).fontWeight(isSelected ? .semibold : .regular).lineLimit(1)
                Text(isUsable ? template.formatSummary : "Can’t be used").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .opacity(isUsable ? 1 : 0.5)
        .help(template.unavailable ?? template.description ?? "")
        .onTapGesture(count: 2) { if isUsable { state.selected = template.id; state.create() } }
        .simultaneousGesture(TapGesture().onEnded { if isUsable, !state.isBusy { (state.selected, hasFocus) = (template.id, true) } })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(template.label)
        .accessibilityValue(isUsable ? template.formatSummary : template.unavailable ?? "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if isUsable { state.selected = template.id } }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let failure = state.failure { Label(failure, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 12) {
                if let template = state.chosen, template.openingSpreads > 0 {
                    Picker("Start with:", selection: $state.start) {
                        Text(template.openingSpreads == 1 ? "1 starting spread" : "\(template.openingSpreads) starting spreads").tag(NewBookState.Start.opening)
                        Text("Empty book").tag(NewBookState.Start.empty)
                    }
                    .fixedSize()
                    .help(state.start == .opening ? "The spreads this template starts a book with, ready for your photos and text" : "No spreads; add them as you go")
                }
                if state.offersManaging { Button("Manage Templates…") { state.onManage?() } }
                Spacer()
                if state.isBusy { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { state.onCancel?() }.keyboardShortcut(.cancelAction)
                Button("Create…") { state.create() }.keyboardShortcut(.defaultAction).disabled(!state.canCreate)
            }
            .disabled(state.isBusy)
        }
    }
}

/// A picture of what a template makes, or the shape of its page.
struct TemplateCover: View {
    let template: LibraryTemplate
    var body: some View {
        FilePicture(file: template.picture) {
            RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                .overlay { Image(systemName: template.unavailable == nil ? "book.closed" : "exclamationmark.triangle").font(.title).foregroundStyle(.tertiary) }
                .aspectRatio(min(max(template.aspect ?? 1, 0.5), 2), contentMode: .fit)
        }
        .clipShape(.rect(cornerRadius: 3))
        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
