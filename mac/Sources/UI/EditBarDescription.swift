import Foundation
import ImageFlowBookCore

/// The bar of an element's editor or of a popover, as the page describes it (`EditBar` of src/edit-bar.ts, ADR 0017).
public struct EditBarDescription: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public let id: String
        public let label: String
        public let isEnabled: Bool
        public let hint: String?
        public let startsGroup: Bool
        public let options: [Option]?

        public init(id: String, label: String, isEnabled: Bool, hint: String?, startsGroup: Bool, options: [Option]?) {
            self.id = id
            self.label = label
            self.isEnabled = isEnabled
            self.hint = hint
            self.startsGroup = startsGroup
            self.options = options
        }
    }

    public struct Field: Equatable, Sendable {
        public let id: String
        public let isEnabled: Bool
        public let field: InspectorModel.Field

        public init(id: String, isEnabled: Bool, field: InspectorModel.Field) {
            self.id = id
            self.isEnabled = isEnabled
            self.field = field
        }
    }

    public struct Label: Identifiable, Equatable, Sendable {
        public enum Tone: String, Sendable { case title, warning, error }
        public var id: String
        public let text: String
        public let tone: Tone?
        public let hint: String?
    }

    public struct Button: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let isEnabled: Bool
        public let hint: String?
    }

    public struct Menu: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let isEnabled: Bool
        public let hint: String?
        public let options: [Option]
    }

    public indirect enum Item: Equatable, Sendable {
        case label(Label)
        case button(Button)
        case menu(Menu)
        case flyout([Item])
        case field(Field)
        case group(String, description: String?, [Item])
    }

    public let owner: String
    public let revision: Int
    public let hint: String?
    public let items: [Item]

    public init(owner: String, revision: Int, hint: String?, items: [Item]) {
        self.owner = owner
        self.revision = revision
        self.hint = hint
        self.items = items
    }

    public init?(_ text: String) {
        guard let bar = try? JSONParser.parse(text).object, bar.number("schema") == 1,
              let owner = bar.object("owner"), let kind = owner.string("kind"), let id = owner.string("id"),
              let revision = bar.number("revision"), let groups = bar.array("groups") else { return nil }
        self.owner = kind + ":" + id
        self.revision = Int(revision)
        hint = bar.string("hint")
        items = groups.items.flatMap { Self.items($0.object?.array("items")) }
    }

    private static func items(_ list: JArray?) -> [Item] {
        var items: [Item] = []
        for one in list?.items.compactMap(\.object) ?? [] {
            let id = one.string("id") ?? "", label = one.string("label") ?? "", hint = one.string("hint"), isEnabled = one["enabled"]?.bool ?? true
            switch one.string("kind") {
            case "label":
                // What is said about a setting stands under it.
                if id.hasPrefix("note:"), case .field(let last)? = items.last {
                    items[items.count - 1] = .field(Field(id: last.id, isEnabled: last.isEnabled, field: last.field.described(label)))
                } else { items.append(.label(Label(id: id, text: label, tone: one.string("tone").flatMap(Label.Tone.init), hint: hint))) }
            case "button", "toggle": items.append(.button(Button(id: id, label: label, isEnabled: isEnabled, hint: hint)))
            case "menu":
                items.append(.menu(Menu(id: id, label: [label, one.string("detail")].compactMap { $0 }.joined(separator: "  "), isEnabled: isEnabled, hint: hint,
                                        options: options(one.array("options")) ?? [])))
            case "flyout": items.append(.flyout(self.items(one.array("items"))))
            case "group": items.append(.group(label, description: one.string("description"), self.items(one.array("items"))))
            case "parameter": if let field = field(one) { items.append(.field(Field(id: id, isEnabled: isEnabled, field: field))) }
            default: break
            }
        }
        return items
    }

    private static func options(_ list: JArray?) -> [Option]? {
        list?.items.compactMap(\.object).map { one in
            Option(id: one.string("id") ?? "", label: one.string("label") ?? "", isEnabled: one["enabled"]?.bool ?? true, hint: one.string("hint"),
                   startsGroup: one["separatorBefore"]?.bool ?? false, options: options(one.array("options")))
        }
    }

    private static func field(_ item: JObject) -> InspectorModel.Field? {
        guard let node = item.object("field"), let target = node.object("target"), let key = target.string("key"),
              let declared = node["param"], let parameter = try? Parameter(declared) else { return nil }
        let owner: ParameterAddress.Owner = switch (target.string("scope"), target.string("owner")) {
        case ("box", let id?): .box(ExactString(id))
        case ("element", let id?): .element(ExactString(id))
        default: .layout
        }
        // `scope` "document" has neither; the sheet is only there to tell the two apart.
        let sheet = target.string("scope") == "document" ? nil : ExactString(target.string("spread") ?? "cover")
        return .init(target: ParameterAddress(sheet: sheet, page: target.string("page").flatMap(PageSide.init), owner: owner, key: ExactString(key)),
                     parameter: parameter, label: node.string("label") ?? parameter.label,
                     description: node.string("description"), value: node["value"].map(Value.init) ?? parameter.defaultValue)
    }
}

private extension InspectorModel.Field {
    func described(_ note: String) -> Self {
        .init(target: target, parameter: parameter, label: label,
              description: [description, note].compactMap { $0 }.joined(separator: " "), value: value, when: when, bar: bar)
    }
}

public extension EditBarDescription.Item {
    /// The settings in it, those of groups and flyouts too.
    var fields: [EditBarDescription.Field] {
        switch self {
        case .field(let field): return [field]
        case .group(_, _, let items), .flyout(let items): return items.flatMap(\.fields)
        default: return []
        }
    }

    /// For the box that shows the settings which are not in the row.
    var settings: [InspectorModel.Item] {
        switch self {
        case .field(let field): return [.field(field.field)]
        case .group(let label, let description, let items): return [.group(.init(label: label, description: description, items: items.flatMap(\.settings)))]
        case .flyout(let items): return items.flatMap(\.settings)
        default: return []
        }
    }

    /// A setting that fits in one line.
    var row: EditBarDescription.Field? {
        guard case .field(let field) = self else { return nil }
        switch field.field.parameter.kind {
        case .list: return nil
        case .string: return field.field.parameter.isMultiline ? nil : field
        default: return field
        }
    }
}
