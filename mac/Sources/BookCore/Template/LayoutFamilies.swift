// Layouts that are variants of one design, and choosing among them (src/layouts.ts). A variant is a layout like any other.

public struct LayoutFamily: Sendable {
    /// A choice between the variants by one of their tags: what each value of the tag is called.
    public struct Axis: Sendable {
        public let label: String, tag: String
        public let options: OrderedMap<String>
    }
    public struct Picker: Sendable {
        public let label: String?
        /// Whether the template draws the picker itself, on a page that can run its component.
        public let hasComponent: Bool
        /// Either one choice, which has no label of its own, or several.
        let choice: (tag: String, options: OrderedMap<String>)?
        let choices: [Axis]?
    }
    public let label: String
    public let picker: Picker?

    init(_ json: JSON) throws {
        guard let declared = json.object else { throw TemplateError(problem: "a layout family is no object") }
        label = declared.string("label") ?? ""
        picker = declared.object("picker").map { picker in
            Picker(label: picker.string("label"), hasComponent: picker["component"]?.bool == true,
                   choice: picker.object("choice").map { ($0.string("tag") ?? "", $0.labels("options")) },
                   choices: picker.array("choices")?.items.compactMap(\.object).map { Axis(label: $0.string("label") ?? "", tag: $0.string("tag") ?? "", options: $0.labels("options")) })
        }
    }

    /// `pickerAxes`: what the picker chooses along; none without a picker, or with one that is only a component.
    public var axes: [Axis] {
        if let choices = picker?.choices, !choices.isEmpty { return choices }
        return picker?.choice.map { [Axis(label: picker?.label ?? label, tag: $0.tag, options: $0.options)] } ?? []
    }
}

extension Template {
    /// `familyLayouts`: the variants of a family, in the order the template declares them.
    func variants(of family: String) -> [String] {
        layouts.entries.filter { $0.value.family.map { sameBytes($0, family) } ?? false }.map(\.key)
    }
    /// `pickerFamily`: the family a layout is a variant of, if that has a picker.
    func pickerFamily(of layout: String) -> String? {
        guard let family = layouts[layout]?.family, families[family]?.picker != nil else { return nil }
        return family
    }
    /// `resolveVariant`: the variant that choosing `value` for a tag leads to. Of those with this value it is the one that
    /// shares the most other tags with the layout `current`, the first of several. With `among`, only these tags count.
    func variant(of family: String, from current: String?, choosing value: String, for tag: String, among: [String]? = nil) -> String? {
        let held = (current.flatMap { layouts[$0] }?.variant.entries ?? []).filter { key, _ in
            !sameBytes(key, tag) && among?.contains { sameBytes($0, key) } ?? true
        }
        var best: (id: String, score: Int)?
        for id in variants(of: family) {
            guard let tags = layouts[id]?.variant, let own = tags[tag], sameBytes(own.tagText, value) else { continue }
            let score = held.filter { tags[$0.key] == $0.value }.count
            if score > best?.score ?? -1 { best = (id, score) }
        }
        return best?.id
    }
}

extension Value {
    /// `String(value)` of a tag, by which the options of a picker name it.
    var tagText: String {
        if case .text(let text) = self { return text.text }
        return String(decoding: JSONText.compact(self), as: UTF8.self)
    }
}
