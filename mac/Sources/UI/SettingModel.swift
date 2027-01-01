import Foundation
import ImageFlowBookCore
import Observation

// The settings that `InspectorModel` describes, with what the user is entering in them. The Inspector, the section of a selected photo, the
// edit bar and the sidebar's Book settings show theirs with these and the views of `SettingViews.swift`.

/// Settings and groups of them, which may hold groups themselves.
@MainActor @Observable
public final class SettingsModel: Identifiable {
    public typealias FileChooser = ([String]) async -> String?
    /// Which settings there are: with another plan the model has to be made anew.
    public indirect enum Plan: Equatable {
        case field(ParameterAddress, label: String, description: String?, Parameter)
        case group(label: String, description: String?, [Plan])
        public init(_ item: InspectorModel.Item) {
            switch item {
            case .field(let field): self = .field(field.target, label: field.label, description: field.description, field.parameter)
            case .group(let group): self = .group(label: group.label, description: group.description, group.items.map(Plan.init))
            }
        }
    }
    public enum Node: Identifiable {
        case field(SettingState), group(SettingGroup)
        nonisolated public var id: ObjectIdentifier { switch self { case .field(let field): ObjectIdentifier(field); case .group(let group): ObjectIdentifier(group) } }
    }

    public let nodes: [Node]
    /// Of the settings in groups too, in order.
    @ObservationIgnored public let states: [SettingState]
    /// The settings that show now, in order.
    public private(set) var visibleFields: [InspectorModel.Field] = []
    @ObservationIgnored public var onCommit: ((SettingState, Value) -> Void)?
    @ObservationIgnored public var onChooseFile: FileChooser?

    /// `showsFilesOnly`: a setting that names a file cannot be changed.
    public init(_ items: [InspectorModel.Item], showsFilesOnly: Bool = false) {
        var states: [SettingState] = []
        func build(_ items: [InspectorModel.Item]) -> [Node] {
            items.map { item in
                switch item {
                case .field(let field):
                    states.append(SettingState(field, showsFilesOnly: showsFilesOnly))
                    return .field(states.last!)
                case .group(let group): return .group(SettingGroup(label: group.label, description: group.description, nodes: build(group.items)))
                }
            }
        }
        nodes = build(items)
        self.states = states
        for state in states {
            state.onCommit = { [weak self, weak state] value in if let state { self?.onCommit?(state, value) } }
            state.onChooseFile = { [weak self] types in await self?.onChooseFile?(types) }
        }
    }

    /// Shows these values, which are of the same plan. False if none of the settings shows with them.
    @discardableResult
    public func show(_ settings: InspectorForm.Settings, files: [InspectorForm.File]?, enabled: Bool, basis: ControlBasis?) -> Bool {
        var visible: [InspectorModel.Field] = []
        func show(_ nodes: [Node], _ items: [InspectorModel.Item], _ isShown: Bool) -> Bool {
            var isAnyShown = false
            for (node, item) in zip(nodes, items) {
                var isShown = isShown && InspectorModel.meets(item.when, settings.values)
                switch (node, item) {
                case (.field(let state), .field(let field)):
                    if state.isShown != isShown { state.isShown = isShown }
                    state.show(field, files: files ?? [], enabled: enabled, basis: basis)
                    if isShown { visible.append(field) }
                case (.group(let shown), .group(let group)):
                    isShown = show(shown.nodes, group.items, isShown)
                    if shown.isShown != isShown { shown.isShown = isShown }
                default: break
                }
                isAnyShown = isAnyShown || isShown
            }
            return isAnyShown
        }
        _ = show(nodes, settings.items, true)
        if visible != visibleFields { visibleFields = visible }
        return !visible.isEmpty
    }

    /// The field in which something is entered that is not committed, with that.
    public var uncommitted: (field: InspectorModel.Field, value: Value)? {
        for state in states { if let value = state.uncommitted { return (state.field, value) } }
        return nil
    }
    public func state(forKey key: String) -> SettingState? { states.first { $0.field.target.key.text == key } }
    public func commitPending() { for state in states { state.commitPending() } }
    /// `path`: `ParameterAddress.editPath`.
    public func discard(_ path: String) { for state in states where state.field.target.editPath == path { state.discard() } }
}

@MainActor @Observable
public final class SettingGroup {
    public let label: String, description: String?, nodes: [SettingsModel.Node]
    public var isShown = true
    public init(label: String, description: String?, nodes: [SettingsModel.Node]) { (self.label, self.description, self.nodes) = (label, description, nodes) }
}

/// A setting: what the book has, and what the user entered that is not in the book yet.
@MainActor @Observable
public final class SettingState {
    /// What the user is entering stays on show, whatever the book gets meanwhile.
    private enum Entry: Equatable {
        /// Typed, and committed on Return or as the field loses the focus.
        case typed(String)
        /// The slider is held here.
        case held(Double)
        /// Picked: a panel or a stepper tells of every step, so it is committed once the user pauses.
        case picked(Value)
    }
    public private(set) var field: InspectorModel.Field
    /// What the setting showed when the change that is under way began, or shows now.
    @ObservationIgnored public private(set) var basis: ControlBasis?
    /// Those of the book, for a setting that names one.
    public private(set) var files: [InspectorForm.File] = []
    public private(set) var isEnabled = true
    public var isShown = true
    /// The template does not allow what was entered.
    public private(set) var hasProblem = false
    /// The value the book has, or is about to have.
    public private(set) var current: Value
    private var entry: Entry?
    /// A text that the template does not allow stays until it is changed, or the book has another one.
    private var isRejected = false
    /// Counts the wishes to have the focus.
    public private(set) var focusWishes = 0
    public let showsFilesOnly: Bool
    /// The items, of a setting that is a list.
    public private(set) var list: SettingList?
    @ObservationIgnored public var onCommit: ((Value) -> Void)?
    @ObservationIgnored public var onChooseFile: SettingsModel.FileChooser?
    @ObservationIgnored private var pause: Task<Void, Never>?

    public init(_ field: InspectorModel.Field, showsFilesOnly: Bool = false) {
        (self.field, self.showsFilesOnly, current) = (field, showsFilesOnly, field.value)
        if case .list = field.parameter.kind { list = SettingList(self) }
    }

    public func show(_ next: InspectorModel.Field, files: [InspectorForm.File], enabled: Bool, basis: ControlBasis?) {
        if !isChanging { self.basis = basis }
        if self.files != files { self.files = files }
        if isEnabled != enabled { isEnabled = enabled }
        if isRejected, next.value != current { forget() }
        if field != next { field = next }
        if current != next.value { current = next.value }
        list?.show(next.value)
    }

    /// Whether the other page of the sheet has this setting with another value than is shown here.
    public var differsFromFacing: Bool { field.facing.map { $0.value != uncommitted ?? current } ?? false }

    /// The user has begun to change the value and it is not committed.
    public var isChanging: Bool { entry != nil && !isRejected || list?.isChanging == true }

    /// What was entered and is not committed yet; nil if nothing was, or nothing that differs from what the book has.
    public var uncommitted: Value? {
        if let list { return list.uncommitted }
        switch entry {
        case .typed(let text) where isNumber: return NumberText.parse(text).map(normalized).flatMap { isCurrent($0) ? nil : .number($0) }
        case .typed(let text): return isRejected || text == currentText ? nil : .text(ExactString(text))
        case .held(let value): return isCurrent(normalized(value)) ? nil : .number(normalized(value))
        case .picked(let value): return value == current ? nil : value
        case nil: return nil
        }
    }

    /// Whether the template does not allow what is entered, or it is no value at all. The user is told at the field, which keeps it.
    public func refusesEntry() -> Bool {
        let isRefused: Bool
        if let list { isRefused = list.refusesEntry() || list.uncommitted.map { !field.parameter.allows($0) } ?? false } else {
            switch entry {
            case .typed(let text) where isNumber: isRefused = NumberText.parse(text) == nil
            case .typed(let text): isRefused = !field.parameter.allows(.text(ExactString(text)))
            case .picked(let value): isRefused = !field.parameter.allows(value)
            case .held, nil: isRefused = false
            }
        }
        guard isRefused else { return false }
        hasProblem = true
        if case .typed = entry, !isNumber { isRejected = true }
        return true
    }

    /// Commits at once what `uncommitted` holds back.
    public func commitPending() {
        if let list { return list.commitPending() }
        guard !isRejected else { return }
        submit()
    }

    /// Forgets what was entered and not committed.
    public func discard() {
        forget()
        list?.discard()
    }
    private func forget() {
        pause?.cancel()
        (pause, entry, isRejected, hasProblem) = (nil, nil, false, false)
    }

    /// False for a value that the template does not allow, which the user is told at the field.
    @discardableResult
    public func commit(_ value: Value) -> Bool {
        let isAllowed = field.parameter.allows(value)
        hasProblem = !isAllowed
        if isAllowed {
            if list == nil { current = value }
            onCommit?(value)
        }
        return isAllowed
    }

    // MARK: Text and numbers

    private var isNumber: Bool { if case .number = field.parameter.kind { return true }; return false }
    private var currentText: String { isNumber ? NumberText.format(number) : current.string ?? "" }

    /// What a text field shows, and is typed into.
    public var text: String {
        get {
            switch entry {
            case .typed(let text): text
            case .held(let value): NumberText.format(normalized(value))
            default: currentText
            }
        }
        set {
            guard newValue != text else { return }
            pause?.cancel()
            (isRejected, entry) = (false, newValue == currentText ? nil : .typed(newValue))
            if entry == nil { hasProblem = false }
        }
    }

    /// Return was pressed, or the field lost the focus, or the slider was let go of.
    public func submit() {
        pause?.cancel()
        pause = nil
        guard let entry else { return }
        switch entry {
        case .typed(let text) where isNumber:
            (self.entry, hasProblem) = (nil, false)
            if let number = NumberText.parse(text) { commitIfChanged(normalized(number)) }
        case .typed(let text):
            guard text != currentText else { return forget() }
            if commit(.text(ExactString(text))) { self.entry = nil } else { isRejected = true }
        case .held(let value):
            self.entry = nil
            commitIfChanged(normalized(value))
        case .picked(let value):
            self.entry = nil
            if value != current { commit(value) }
        }
    }
    private func commitIfChanged(_ value: Double) { if !isCurrent(value) { commit(.number(value)) } }

    /// How long the text is and may be, while one with a limit is being changed.
    public var length: (count: Int, limit: Int)? {
        guard case .typed(let text) = entry, !isNumber else { return nil }
        return field.parameter.length(of: text).map { ($0.count, $0.limit) }
    }

    /// Starts typing `text` behind what the field shows without committing it (the checks' stand-in for a user who is mid-edit).
    public func beginTyping(_ text: String) -> Bool {
        guard isEnabled else { return false }
        switch field.parameter.kind {
        case .string, .number:
            focusWishes += 1
            self.text += text
        case .color:
            guard HexColor.parse(text) != nil else { return false }
            pick(.text(ExactString(text.lowercased())))
        case .list: return list?.beginTyping(text) ?? false
        default: return false
        }
        return true
    }

    public var range: (min: Double?, max: Double?) { if case .number(let min, let max, _) = field.parameter.kind { return (min, max) }; return (nil, nil) }
    private var isInteger: Bool { if case .number(_, _, true) = field.parameter.kind { return true }; return false }
    private func isCurrent(_ value: Double) -> Bool { abs(value - number) <= 1e-9 }
    /// The number the book has.
    private var number: Double { current.number ?? field.parameter.defaultValue.number ?? range.min ?? 0 }
    /// Where the slider is.
    public var position: Double { if case .held(let value) = entry { return value }; return number }
    public func hold(_ value: Double) { (isRejected, entry) = (false, .held(value)) }

    /// Clamps to the declared range and snaps to the step (relative to the minimum), trimming float noise.
    private func normalized(_ raw: Double) -> Double {
        var value = raw
        let (min, max) = range
        if let step = field.parameter.step ?? (isInteger ? 1 : nil), step > 0 {
            let base = min ?? 0
            value = base + ((value - base) / step).rounded() * step
        }
        if let min { value = Swift.max(value, min) }
        if let max { value = Swift.min(value, max) }
        return (value * 1_000_000).rounded() / 1_000_000
    }

    // MARK: Colours, dates and choices

    /// What was picked last, or what the book has.
    public var picked: Value { if case .picked(let value) = entry { return value }; return current }
    public func pick(_ value: Value) {
        guard value != picked else { return }
        entry = .picked(value)
        let patience = field.parameter.kind == .color ? 350 : 700
        pause?.cancel()
        pause = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(patience))
            if !Task.isCancelled { self?.submit() }
        }
    }

    public var isOn: Bool { current.isTrue || current.number.map { $0 != 0 } == true }
    /// The options, of a setting with some.
    public var options: [(value: String, label: String)] {
        guard case .options(let options) = field.parameter.kind else { return [] }
        return options.map { ($0, field.parameter.optionLabels[$0] ?? $0) }
    }
    public func choose(_ option: String) { if .text(ExactString(option)) != current { commit(.text(ExactString(option))) } }

    // MARK: Files

    private var types: [String] { if case .file(let types) = field.parameter.kind { return types }; return [] }
    public var fileChoices: [(id: String, name: String)] {
        let current = current.string ?? ""
        var choices = [(id: "", name: "No file")]
        if !current.isEmpty, !files.contains(where: { $0.id == current }) { choices.append((current, "Missing file")) }
        return choices + files.filter { $0.isAccepted(types) || $0.id == current }.map { ($0.id, $0.name) }
    }
    public func chooseFile() { Task { if let id = await onChooseFile?(types) { choose(id) } } }
}

/// The items of a setting that is a list, each with fields of its own; one of them is open. Every change is one of the whole list, so it is one step of Undo.
@MainActor @Observable
public final class SettingList {
    public private(set) var items: [Value]
    /// The fields of the open item.
    public private(set) var fields: [(key: ExactString, state: SettingState)] = []
    public private(set) var openID: ExactString?
    /// The book's list when the first of `sent` was made, and the lists that were sent since and that it has not shown. The user goes on with the last one.
    @ObservationIgnored private var base: Value
    @ObservationIgnored private var sent: [Value] = []
    /// A view may outlast it for a moment.
    @ObservationIgnored private weak var setting: SettingState?
    private let target: ParameterAddress, parameter: Parameter, label: String

    fileprivate init(_ setting: SettingState) {
        self.setting = setting
        (target, parameter, label) = (setting.field.target, setting.field.parameter, setting.field.label)
        base = setting.field.value
        items = base.list ?? []
    }

    public var declared: (fields: OrderedMap<Parameter>, min: Int, max: Int) {
        guard case .list(let fields, let min, let max) = parameter.kind else { return (.init(), 0, .max) }
        return (fields, min ?? 0, max ?? .max)
    }
    public static func id(_ item: Value) -> ExactString? { item.record?["id"]?.text }

    fileprivate func show(_ value: Value) {
        if let at = sent.lastIndex(of: value) { (base, _) = (value, sent.removeFirst(at + 1)) } else if value != base { sent = [] }
        // Otherwise the book is still on its way to the last change.
        if sent.isEmpty {
            base = value
            // What is being typed belongs to an item, wherever that is now.
            if items != value.list ?? [] { items = value.list ?? [] }
        }
        refresh()
    }
    private func refresh() {
        guard let openID, let item = items.first(where: { Self.id($0) == openID })?.record else {
            if openID != nil || !fields.isEmpty { (openID, fields) = (nil, []) }
            return
        }
        for (key, state) in fields {
            guard let field = field(key, of: item) else { continue }
            state.show(field, files: setting?.files ?? [], enabled: setting?.isEnabled ?? false, basis: setting?.basis)
        }
    }
    private func field(_ key: ExactString, of item: Record) -> InspectorModel.Field? {
        declared.fields[key.text].map { .init(target: target, parameter: $0, label: $0.label, value: item[key] ?? $0.defaultValue) }
    }
    private func open(_ id: ExactString?) {
        (openID, fields) = (id, [])
        guard let id, let item = items.first(where: { Self.id($0) == id })?.record else { return refresh() }
        fields = declared.fields.entries.compactMap { key, _ in
            let key = ExactString(key)
            guard let field = field(key, of: item) else { return nil }
            let state = SettingState(field)
            state.onCommit = { [weak self] value in if let self, let id = self.openID, let next = self.with(id, key, value) { self.apply(next) } }
            state.onChooseFile = { [weak self] types in await self?.setting?.onChooseFile?(types) }
            return (key, state)
        }
        refresh()
    }

    /// One line for an item: its colour, and the first two of its file, its texts, its choices and its numbers.
    public func summary(_ index: Int) -> (words: String, color: String?) {
        var parts: [String] = [], color: String?
        for (key, parameter) in declared.fields.entries {
            let value = items[index].record?[ExactString(key)] ?? parameter.defaultValue, text = value.string ?? ""
            switch parameter.kind {
            case .color: if color == nil, HexColor.parse(text) != nil { color = text }
            case .file: parts.append(text.isEmpty ? "No file" : setting?.files.first { $0.id == text }?.name ?? "Missing file")
            case .options: parts.append(parameter.optionLabels[text] ?? text)
            case .string: if !text.isEmpty { parts.append(parameter.plainText(text)) }
            case .number: if parts.count < 2 { parts.append(text + (parameter.unit.map { " " + $0 } ?? "")) }
            default: break
            }
        }
        let words = parts.prefix(2).joined(separator: " · ")
        return (words.isEmpty ? name(index) : words, color)
    }
    public func name(_ index: Int) -> String { "\(label) \(index + 1)" }

    // MARK: Changes

    private func with(_ id: ExactString, _ key: ExactString, _ value: Value) -> [Value]? {
        guard let index = items.firstIndex(where: { Self.id($0) == id }), let item = items[index].record else { return nil }
        var next = items
        next[index] = .record(item.setting([key], value))
        return next
    }
    private func apply(_ next: [Value]) {
        guard next != items, setting?.commit(.list(next)) == true else { return }
        sent.append(.list(next))
        items = next
        refresh()
    }
    /// The list as a button of a row changes it, with what is being typed.
    private func change(_ index: Int, _ edit: (inout [Value]) -> Void) {
        commitPending()
        guard items.indices.contains(index) else { return }
        var next = items
        edit(&next)
        apply(next)
    }
    public func toggle(_ index: Int) {
        commitPending()
        guard items.indices.contains(index) else { return }
        let id = Self.id(items[index])
        open(openID == id ? nil : id)
    }
    public func add() {
        commitPending()
        guard let item = parameter.newItem(beside: items) else { return }
        apply(items + [item])
        if items.last == item { open(Self.id(item)) }
    }
    public func move(_ index: Int, by step: Int) { change(index) { if $0.indices.contains(index + step) { $0.swapAt(index, index + step) } } }
    public func duplicate(_ index: Int) {
        change(index) {
            guard let copy = $0[index].record?.setting(["id"], .text(ExactString(Parameter.newItemID(beside: $0)))) else { return }
            $0.insert(.record(copy), at: index + 1)
        }
    }
    public func remove(_ index: Int) { change(index) { $0.remove(at: index) } }

    fileprivate var isChanging: Bool { fields.contains { $0.state.isChanging } }
    fileprivate var uncommitted: Value? {
        guard let openID else { return nil }
        return fields.lazy.compactMap { field in field.state.uncommitted.flatMap { self.with(openID, field.key, $0) } }.first.map(Value.list)
    }
    /// Each field that is refused says so.
    fileprivate func refusesEntry() -> Bool { fields.map { $0.state.refusesEntry() }.contains(true) }
    fileprivate func commitPending() { for field in fields { field.state.commitPending() } }
    fileprivate func discard() {
        sent = []
        for field in fields { field.state.discard() }
        base = setting?.field.value ?? base
        if items != base.list ?? [] { items = base.list ?? [] }
        refresh()
    }
    fileprivate func beginTyping(_ text: String) -> Bool { fields.contains { $0.state.beginTyping(text) } }
}

public extension Value {
    var number: Double? { if case .number(let value) = self { return value }; return nil }
    /// As a field shows it.
    var string: String? {
        switch self {
        case .text(let value): return value.text
        case .number(let value): return NumberText.format(value)
        case .bool(let value): return value ? "true" : "false"
        case .null, .list, .record: return nil
        }
    }
}

public enum NumberText {
    public static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 4
        formatter.isLenient = true
        return formatter
    }()

    public static func format(_ value: Double) -> String { formatter.string(from: NSNumber(value: value)) ?? String(value) }

    public static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = formatter.number(from: trimmed) { return number.doubleValue }
        return Double(trimmed.replacingOccurrences(of: ",", with: "."))
    }
}

/// `#rrggbb`, as the red, green and blue of sRGB.
public enum HexColor {
    public static func parse(_ text: String) -> (red: Double, green: Double, blue: Double)? {
        var hex = text.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }
    public static func format(_ red: Double, _ green: Double, _ blue: Double) -> String {
        func byte(_ component: Double) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(red), byte(green), byte(blue))
    }
}

/// `yyyy-mm-dd`. Dates of a book have no time zone.
public enum BookDate {
    public static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
    public static func parse(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) : nil
    }
    public static func format(_ date: Date, isMonth: Bool) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1, parts.month ?? 1, isMonth ? 1 : parts.day ?? 1)
    }
}
