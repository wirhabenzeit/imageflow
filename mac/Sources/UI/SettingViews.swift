#if os(macOS)
import AppKit
#endif
import ImageFlowBookCore
import SwiftUI

/// Settings one below the other, and groups of them with a heading. Those that follow each other stand closer than groups do.
public struct SettingsView: View {
    public let settings: SettingsModel
    public init(settings: SettingsModel) { self.settings = settings }
    public var body: some View { SettingNodesView(nodes: settings.nodes).controlSize(.small).font(.subheadline) }
}

private struct SettingNodesView: View {
    let nodes: [SettingsModel.Node]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(nodes) { node in
                switch node {
                case .field(let state): if state.isShown { SettingRow(state: state) }
                case .group(let group):
                    if group.isShown {
                        VStack(alignment: .leading, spacing: 10) {
                            if !group.label.isEmpty { PanelLabel(group.label).fontWeight(.semibold).foregroundStyle(.secondary) }
                            if let description = group.description, !description.isEmpty { SettingCaption(description) }
                            SettingNodesView(nodes: group.nodes)
                        }
                        .padding(.top, 6)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What is said below a setting.
public struct SettingCaption: View {
    private let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

/// The name of a setting, which is never broken into lines, and its control: beside it, or below it where there is no room.
public struct LabeledRow<Control: View>: View {
    public let label: String
    @ViewBuilder public let control: Control

    public init(label: String, @ViewBuilder control: () -> Control) {
        self.label = label
        self.control = control()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                PanelLabel(label).fixedSize()
                Spacer(minLength: 0)
                control.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                PanelLabel(label)
                control.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

public extension View {
    /// A menu as wide as the room it has, where the system offers that.
    @ViewBuilder func fillsRow() -> some View {
        if #available(macOS 26, iOS 26, *) { buttonSizing(.flexible) } else { self }
    }

    @ViewBuilder func borderlessMenuChrome() -> some View {
        #if os(macOS)
        menuStyle(.borderlessButton)
        #else
        menuStyle(.button)
        #endif
    }
}

/// A setting: its control, what is said about it, and what is wrong with what was entered.
public struct SettingRow: View {
    public let state: SettingState
    /// Of a page or a spread; none around the other settings.
    @Environment(ParameterInspector.self) private var inspector: ParameterInspector?
    public init(state: SettingState) { self.state = state }

    public var body: some View {
        if let inspector {
            // It stands for that of the section here, so it has what is in there.
            row.contextMenu {
                if state.field.facing != nil {
                    Button("Apply to Both Pages") { inspector.applyToBothPages(state) }.disabled(!inspector.isEnabled || !state.differsFromFacing)
                    Divider()
                }
                ResetSettingsButton(model: inspector)
            }
        } else { row }
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingControl(state: state, isInRow: false)
            if state.differsFromFacing, let other = state.field.facing?.target.page { FacingMark(page: other) }
            if let description = state.field.description, !description.isEmpty { SettingCaption(description) }
            if state.hasProblem {
                Text("Enter a value within the field’s limits.").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(!state.isEnabled)
        // What the parameter says of itself is written for agents too. Without a description for the control it is there on demand.
        .help(state.field.description == nil ? state.field.parameter.description ?? "" : "")
    }
}

/// Below a setting that the other page of the sheet has with another value.
private struct FacingMark: View {
    let page: PageSide
    var body: some View {
        Label(page == .left ? "Different on the left page" : "Different on the right page", systemImage: "rectangle.split.2x1")
            .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
            .help("To give both pages this value, right-click the setting and choose Apply to Both Pages.")
    }
}

/// `isInRow`: in one line, for a bar: without its slider.
public struct SettingControl: View {
    @Bindable public var state: SettingState
    public let isInRow: Bool
    @Environment(\.self) private var environment

    public init(state: SettingState, isInRow: Bool) {
        self.state = state
        self.isInRow = isInRow
    }

    private var label: String { state.field.label }

    public var body: some View {
        switch state.field.parameter.kind {
        case .boolean:
            HStack(spacing: 8) {
                name
                if !isInRow { Spacer(minLength: 0) }
                Toggle(label, isOn: Binding { state.isOn } set: { state.commit(.bool($0)) }).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
        case .options: ChoiceControl(label: label, options: state.options, current: state.current.string, isInRow: isInRow) { state.choose($0) }
        case .number: number
        case .string: text
        case .color:
            HStack(spacing: 8) {
                name
                if !isInRow { Spacer(minLength: 0) }
                ColorPicker(label, selection: color, supportsOpacity: false).labelsHidden()
            }
        case .date:
            HStack(spacing: 8) {
                name
                if !isInRow { Spacer(minLength: 0) }
                DateField(state: state).fixedSize()
            }
        case .file:
            if state.showsFilesOnly {
                HStack(spacing: 8) {
                    name.layoutPriority(1)
                    Spacer(minLength: 0)
                    PanelLabel(state.current.string ?? "No file").foregroundStyle(.secondary)
                }
            } else { FileControl(state: state, isInRow: isInRow) }
        case .list:
            if let list = state.list { ListControl(state: state, list: list) }
        }
    }

    private var name: some View { PanelLabel(label).fixedSize(horizontal: isInRow, vertical: isInRow) }

    @ViewBuilder private var number: some View {
        let field = HStack(spacing: 4) {
            SettingTextField(state: state).frame(width: 64).multilineTextAlignment(.trailing).monospacedDigit()
            if let unit = state.field.parameter.unit { Text(unit).foregroundStyle(.secondary).fixedSize() }
        }
        if isInRow {
            HStack(spacing: 6) { name; field }
        } else {
            LabeledRow(label: label) { field }
            if let min = state.range.min, let max = state.range.max, max > min {
                Slider(value: Binding { state.position } set: { state.hold($0) }, in: min ... max) { Text(label) }
                    onEditingChanged: { if !$0 { state.submit() } }
                    .labelsHidden()
            }
        }
    }

    @ViewBuilder private var text: some View {
        if isInRow {
            HStack(spacing: 6) { name; SettingTextField(state: state).frame(width: 180) }
        } else {
            name
            SettingTextField(state: state)
            if let length = state.length {
                Text("\(length.count) / \(length.limit)").font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var color: Binding<Color> {
        Binding {
            HexColor.parse(state.picked.string ?? "").map { Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue) } ?? .black
        } set: { color in
            let resolved = color.resolve(in: environment)
            state.pick(.string(HexColor.format(Double(resolved.red), Double(resolved.green), Double(resolved.blue))))
        }
    }
}

/// What is typed is committed on Return, or as the field loses the focus. In a text of several lines ⌥Return begins a new one.
private struct SettingTextField: View {
    @Bindable var state: SettingState
    @FocusState private var isFocused: Bool

    private var isMultiline: Bool { state.field.parameter.isMultiline }

    var body: some View {
        TextField(state.field.label, text: $state.text, prompt: state.field.parameter.placeholder.map { Text($0) }, axis: isMultiline ? .vertical : .horizontal)
            .labelsHidden()
            // A field whose label is hidden has no name, and its prompt is not one.
            .accessibilityLabel(state.field.label)
            .textFieldStyle(.roundedBorder)
            .lineLimit(isMultiline ? 3 ... 8 : 1 ... 1)
            .focused($isFocused)
            .onSubmit { state.submit() }
            .onChange(of: isFocused) { if !isFocused { state.submit() } }
            .onChange(of: state.focusWishes) { isFocused = true }
    }
}

/// A few short options are side by side, others in a menu.
public struct ChoiceControl: View {
    public let label: String
    public let options: [(value: String, label: String)]
    /// None, for a value that is not among them.
    public let current: String?
    public var isInRow: Bool
    public let choose: (String) -> Void

    public init(label: String, options: [(value: String, label: String)], current: String?, isInRow: Bool = false, choose: @escaping (String) -> Void) {
        self.label = label
        self.options = options
        self.current = current
        self.isInRow = isInRow
        self.choose = choose
    }

    public var body: some View {
        let choice = Binding<String?> { options.contains { $0.value == current } ? current : nil } set: { if let value = $0, value != current { choose(value) } }
        let picker = Picker(label, selection: choice) { ForEach(options, id: \.value) { Text($0.label).tag(Optional($0.value)) } }.labelsHidden()
        if isInRow {
            HStack(spacing: 6) {
                PanelLabel(label)
                if areShort { picker.pickerStyle(.segmented).fixedSize() } else { picker.pickerStyle(.menu).frame(width: 180).fixedSize() }
            }
        } else if areShort { LabeledRow(label: label) { picker.pickerStyle(.segmented) } }
        else { LabeledRow(label: label) { picker.pickerStyle(.menu).fillsRow() } }
    }
    private var areShort: Bool { options.count <= 3 && options.allSatisfy { $0.label.count <= 12 } || options.count == 4 && options.allSatisfy { $0.label.count <= 5 } }
}

/// One of the book's files of the types that the setting takes, or a new one.
private struct FileControl: View {
    let state: SettingState
    let isInRow: Bool

    var body: some View {
        let choices = state.fileChoices, current = state.current.string ?? ""
        let menu = Menu {
            Picker(state.field.label, selection: Binding { current } set: { state.choose($0) }) { ForEach(choices, id: \.id) { Text($0.name).tag($0.id) } }
                .pickerStyle(.inline).labelsHidden()
            Divider()
            Button("Choose File…") { state.chooseFile() }
        } label: { Text(choices.first { $0.id == current }?.name ?? "No file").lineLimit(1).truncationMode(.middle) }
        if isInRow { HStack(spacing: 6) { PanelLabel(state.field.label); menu.frame(width: 180).fixedSize() } }
        else { LabeledRow(label: state.field.label) { menu.fillsRow() } }
    }
}

#if os(macOS)
/// A day or a month, which the compact stepper picker of SwiftUI does not have on macOS.
private struct DateField: NSViewRepresentable {
    let state: SettingState

    @MainActor final class Target: NSObject {
        var state: SettingState
        init(_ state: SettingState) { self.state = state }
        @objc func changed(_ sender: NSDatePicker) { state.pick(.string(BookDate.format(sender.dateValue, isMonth: state.field.parameter.precision == .month))) }
    }
    func makeCoordinator() -> Target { Target(state) }
    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = state.field.parameter.precision == .month ? .yearMonth : .yearMonthDay
        picker.calendar = BookDate.calendar
        picker.timeZone = BookDate.calendar.timeZone
        picker.controlSize = .small
        picker.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        if case .date(let min, let max) = state.field.parameter.kind { (picker.minDate, picker.maxDate) = (min.flatMap(BookDate.parse), max.flatMap(BookDate.parse)) }
        picker.target = context.coordinator
        picker.action = #selector(Target.changed(_:))
        picker.setAccessibilityLabel(state.field.label)
        return picker
    }
    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.state = state
        picker.isEnabled = context.environment.isEnabled
        if let date = BookDate.parse(state.picked.string ?? ""), date != picker.dateValue { picker.dateValue = date }
    }
}
#else
/// Cross-platform SwiftUI date picker for iPadOS / iOS.
private struct DateField: View {
    let state: SettingState

    private var isMonth: Bool { state.field.parameter.precision == .month }
    private var selection: Binding<Date> {
        Binding {
            BookDate.parse(state.picked.string ?? "") ?? Date()
        } set: { date in
            state.pick(.string(BookDate.format(date, isMonth: isMonth)))
        }
    }

    var body: some View {
        if case .date(let min, let max) = state.field.parameter.kind, let low = min.flatMap(BookDate.parse), let high = max.flatMap(BookDate.parse), low <= high {
            DatePicker(state.field.label, selection: selection, in: low ... high, displayedComponents: .date)
                .labelsHidden()
                .environment(\.calendar, BookDate.calendar)
                .environment(\.timeZone, BookDate.calendar.timeZone)
        } else {
            DatePicker(state.field.label, selection: selection, displayedComponents: .date)
                .labelsHidden()
                .environment(\.calendar, BookDate.calendar)
                .environment(\.timeZone, BookDate.calendar.timeZone)
        }
    }
}
#endif

extension SettingList {
    struct Row: Identifiable, Equatable {
        /// The item's own ID, with which its row keeps its view and the focus in it wherever the item goes. One without an ID, or with that of an item before it, has its place.
        enum ID: Hashable { case item(ExactString), place(Int) }
        let id: ID, index: Int, isOpen: Bool
    }
    var rows: [Row] {
        var known: Set<ExactString> = []
        return items.enumerated().map { index, item in
            let own = Self.id(item)
            return Row(id: own.flatMap { known.insert($0).inserted ? .item($0) : nil } ?? .place(index), index: index, isOpen: own != nil && own == openID)
        }
    }
}

/// A row for each item, which opens to its fields.
private struct ListControl: View {
    let state: SettingState
    let list: SettingList

    var body: some View {
        let (_, min, max) = list.declared
        VStack(alignment: .leading, spacing: 6) {
            PanelLabel(state.field.label)
            if !list.items.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(list.rows) { row in
                        if row.index > 0 { Divider() }
                        ListItemRow(list: list, index: row.index, isOpen: row.isOpen, min: min, max: max)
                    }
                }
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            }
            HStack {
                Button("Add", systemImage: "plus") { list.add() }.disabled(list.items.count >= max).accessibilityLabel("Add to " + state.field.label)
                if list.items.count >= max { SettingCaption("At most \(max).") }
            }
        }
    }
}

private struct ListItemRow: View {
    let list: SettingList
    let index: Int, isOpen: Bool, min: Int, max: Int

    var body: some View {
        let (words, color) = list.summary(index), name = list.name(index)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button { list.toggle(index) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0))
                        if let rgb = color.flatMap(HexColor.parse) {
                            RoundedRectangle(cornerRadius: 2).fill(Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)).frame(width: 10, height: 10)
                        }
                        Text(words).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).help(words).accessibilityLabel((isOpen ? "Close " : "Open ") + words)
                Menu {
                    Button("Move Up", systemImage: "chevron.up") { list.move(index, by: -1) }.disabled(index == 0)
                    Button("Move Down", systemImage: "chevron.down") { list.move(index, by: 1) }.disabled(index == list.items.count - 1)
                    Button("Duplicate", systemImage: "plus.square.on.square") { list.duplicate(index) }.disabled(list.items.count >= max)
                    Divider()
                    Button("Remove", systemImage: "trash", role: .destructive) { list.remove(index) }.disabled(list.items.count <= min)
                } label: { Image(systemName: "ellipsis.circle") }
                    .borderlessMenuChrome().menuIndicator(.hidden).fixedSize().help("Move, duplicate or remove \(name)").accessibilityLabel("Actions of \(name)")
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            if isOpen {
                VStack(alignment: .leading, spacing: 10) { ForEach(list.fields, id: \.key) { SettingRow(state: $0.state) } }
                    .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 10)
            }
        }
    }
}
