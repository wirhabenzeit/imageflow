import AppKit
import ImageFlowBookCore
import SwiftUI

/// Settings one below the other, and groups of them with a heading. Those that follow each other stand closer than groups do.
struct SettingsView: View {
    let settings: SettingsModel
    var body: some View { SettingNodesView(nodes: settings.nodes).controlSize(.small).font(.subheadline) }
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
struct SettingCaption: View {
    private let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

/// The name of a setting, which is never broken into lines, and its control: beside it, or below it where there is no room.
struct LabeledRow<Control: View>: View {
    let label: String
    @ViewBuilder let control: Control

    var body: some View {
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

extension View {
    /// A menu as wide as the room it has, where the system offers that.
    @ViewBuilder func fillsRow() -> some View {
        if #available(macOS 26, *) { buttonSizing(.flexible) } else { self }
    }
}

/// A setting: its control, what is said about it, and what is wrong with what was entered.
struct SettingRow: View {
    let state: SettingState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingControl(state: state, isInRow: false)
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

/// `isInRow`: in one line, for a bar: without its slider.
struct SettingControl: View {
    @Bindable var state: SettingState
    let isInRow: Bool

    private var label: String { state.field.label }

    var body: some View {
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
                    if !isInRow { Spacer(minLength: 0) }
                    Text(state.current.string ?? "—").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            } else { FileControl(state: state, isInRow: isInRow) }
        case .list: if let list = state.list { ListControl(state: state, list: list) }
        }
    }
    private var name: some View { PanelLabel(label) }

    @ViewBuilder private var number: some View {
        HStack(spacing: 6) {
            name
            if !isInRow { Spacer(minLength: 0) }
            SettingTextField(state: state).multilineTextAlignment(.trailing).monospacedDigit().frame(width: 54)
            if let unit = state.field.parameter.unit, !unit.isEmpty { Text(unit).foregroundStyle(.secondary).lineLimit(1).fixedSize() }
        }
        if !isInRow, let min = state.range.min, let max = state.range.max, max > min {
            Slider(value: Binding { state.position } set: { state.hold($0) }, in: min ... max) { Text(label) } onEditingChanged: { if !$0 { state.submit() } }
                .labelsHidden()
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
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            state.pick(.text(ExactString(HexColor.format(rgb.redComponent, rgb.greenComponent, rgb.blueComponent))))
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
            .textFieldStyle(.roundedBorder)
            .lineLimit(isMultiline ? 3 ... 8 : 1 ... 1)
            .focused($isFocused)
            .onSubmit { state.submit() }
            .onChange(of: isFocused) { if !isFocused { state.submit() } }
            .onChange(of: state.focusWishes) { isFocused = true }
    }
}

/// A few short options are side by side, others in a menu.
struct ChoiceControl: View {
    let label: String
    let options: [(value: String, label: String)]
    /// None, for a value that is not among them.
    let current: String?
    var isInRow = false
    let choose: (String) -> Void

    var body: some View {
        let choice = Binding<String?> { options.contains { $0.value == current } ? current : nil } set: { if let value = $0, value != current { choose(value) } }
        let picker = Picker(label, selection: choice) { ForEach(options, id: \.value) { Text($0.label).tag(Optional($0.value)) } }.labelsHidden()
        if isInRow {
            HStack(spacing: 6) {
                PanelLabel(label)
                if areShort { picker.pickerStyle(.segmented).fixedSize() } else { picker.pickerStyle(.menu).frame(maxWidth: 180).fixedSize() }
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
        if isInRow { HStack(spacing: 6) { PanelLabel(state.field.label); menu.frame(maxWidth: 180).fixedSize() } }
        else { LabeledRow(label: state.field.label) { menu.fillsRow() } }
    }
}

/// A day or a month, which the picker of SwiftUI does not have.
private struct DateField: NSViewRepresentable {
    let state: SettingState

    @MainActor final class Target: NSObject {
        var state: SettingState
        init(_ state: SettingState) { self.state = state }
        @objc func changed(_ sender: NSDatePicker) { state.pick(.text(ExactString(BookDate.format(sender.dateValue, isMonth: state.field.parameter.precision == .month)))) }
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
                    ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                        if index > 0 { Divider() }
                        ListItemRow(list: list, index: index, isOpen: list.openID != nil && SettingList.id(item) == list.openID, min: min, max: max)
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
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Move, duplicate or remove \(name)").accessibilityLabel("Actions of \(name)")
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            if isOpen {
                VStack(alignment: .leading, spacing: 10) { ForEach(list.fields, id: \.key.text) { SettingRow(state: $0.state) } }
                    .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 10)
            }
        }
    }
}
