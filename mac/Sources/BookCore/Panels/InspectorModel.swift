// What the Inspector shows for a selection (`InspectorModel` of src/inspector-model.ts), and what is on the sheet.

/// What is selected.
public struct InspectorSelection: Equatable, Sendable {
    /// The parameters that the selected box, element or text on the page edits, by their paths (`ParameterAddress(path:)`).
    public enum Edits: Equatable, Sendable {
        /// All of the box or element, and those marked on it besides, such as a setting of the layout in a caption.
        case all(and: [String] = [])
        /// These alone.
        case only([String])
    }
    /// A spread, or the cover (`coverID`).
    public let sheet: ExactString
    /// Which page of a spread shown as two; without one, such a spread has only the settings of the book.
    public let page: PageSide?
    /// The selected box, which may be an item of a photo set, or element; `.layout` for neither.
    public let owner: ParameterAddress.Owner
    public let edits: Edits

    public init(sheet: ExactString, page: PageSide? = nil, owner: ParameterAddress.Owner = .layout, edits: Edits = .all()) {
        self.sheet = sheet; self.page = page; self.owner = owner; self.edits = edits
    }
}

/// The settings to show for a selection, as data: which there are, in which order and groups, and where a new value goes.
/// How a control is drawn is not decided here.
public struct InspectorModel: Equatable, Sendable {
    /// Why there are no settings of a layout. Those of the book are there all the same.
    public enum Problem: String, Sendable {
        case missingSheet = "missing-sheet"
        /// The spread is shown as pages and none is chosen, or the other way round.
        case pageRequired = "page-required", noSuchPage = "no-such-page"
        /// A blank page, or a cover that has no layout.
        case noLayout = "no-layout"
        /// The template does not have the layout any more.
        case unknownLayout = "unknown-layout"
    }
    /// The sheet or page the model is about.
    public struct Place: Equatable, Sendable {
        public let sheet: ExactString, page: PageSide?
        public let isCover: Bool, isSplit: Bool
        public let layout: ExactString?
        public let problem: Problem?
        /// "Spread settings"
        public var settingsTitle: String { isCover ? "Cover settings" : page == nil ? "Spread settings" : "Page settings" }
        /// "On this spread"
        public var contentsTitle: String { isCover ? "On the cover" : page == nil ? "On this spread" : "On this page" }
    }

    /// The control of one parameter.
    public struct Field: Equatable, Sendable {
        /// Where a box or element that says which parameters are in the row of its edit bar has this one.
        public enum BarPlace: Equatable, Sendable { case row(Int), overflow }
        /// The parameter that `set_parameter` sets.
        public let target: ParameterAddress
        /// All the template declares of it.
        public let parameter: Parameter
        public let label: String
        /// Shown under the control. What the parameter says of itself is `parameter.description`.
        public let description: String?
        /// The saved value; the default if there is none or it is not allowed.
        public let value: Value
        /// Shown only while the values of the section meet this (`InspectorModel.meets`).
        public let when: ControlCondition?
        /// nil where the choice is the bar's.
        public let bar: BarPlace?
        /// The same setting of the other page of the sheet, and what it is there.
        public struct Facing: Equatable, Sendable {
            public let target: ParameterAddress, value: Value
            public init(target: ParameterAddress, value: Value) { self.target = target; self.value = value }
        }
        /// nil unless the layout of the other page declares a setting of this name with the same choices and shows it now.
        public var facing: Facing?

        public init(target: ParameterAddress, parameter: Parameter, label: String, description: String? = nil, value: Value, when: ControlCondition? = nil, bar: BarPlace? = nil, facing: Facing? = nil) {
            self.facing = facing; self.target = target; self.parameter = parameter; self.label = label; self.description = description; self.value = value; self.when = when; self.bar = bar
        }
        /// `compactParameter`: whether the control fits a toolbar.
        public var isCompact: Bool {
            switch parameter.kind {
            case .boolean, .number: return true
            case .options(let options): return options.count <= 4
            default: return false
            }
        }
    }
    public struct Group: Equatable, Sendable {
        public let label: String, description: String?
        public let when: ControlCondition?
        public let items: [Item]
        public init(label: String, description: String? = nil, when: ControlCondition? = nil, items: [Item]) {
            self.label = label; self.description = description; self.when = when; self.items = items
        }
    }
    public enum Item: Equatable, Sendable {
        case field(Field), group(Group)
        public var when: ControlCondition? { switch self { case .field(let field): return field.when; case .group(let group): return group.when } }
    }

    public struct Section: Equatable, Sendable {
        public enum Kind: String, Sendable {
            case document, layout, cover, box, element
            /// Parameters marked on the page that are not those of the selected box or element.
            case marked
            /// What an editor of the template edits, as ordinary controls, for a window that cannot show the editor.
            case editorFallback = "editor-fallback"
        }
        public struct Editor: Equatable, Sendable {
            public enum Kind: String, Sendable { case document, element }
            public let kind: Kind, id: String
        }
        /// The same for the same section of the next model: `document`, `layout`, `box:<id>`, `element:<id>`, `marked`,
        /// `document-editor:<id>`, `element-editor:<id>`.
        public let id: String
        public let kind: Kind
        public let title: String
        /// All of them, also those whose condition is not met now.
        public let items: [Item]
        /// What the conditions read: a value for every parameter of the scope.
        public let values: Record
        /// Of an `editorFallback`: the editor it stands for.
        public let editor: Editor?
    }

    /// The family of the sheet's layout, if it has a picker.
    public struct Family: Equatable, Sendable {
        public struct Option: Equatable, Sendable {
            public let value: String, label: String
            /// The layout to switch to, which keeps what is chosen along the other axes.
            public let layout: String
            public init(value: String, label: String, layout: String) { self.value = value; self.label = label; self.layout = layout }
        }
        public struct Axis: Equatable, Sendable {
            public let label: String, tag: String
            /// The value the sheet's layout has; nil if it has none.
            public let current: String?
            public let options: [Option]
            public init(label: String, tag: String, current: String?, options: [Option]) { self.label = label; self.tag = tag; self.current = current; self.options = options }
        }
        public let id: String, label: String
        /// Whether the template draws the picker itself; the axes are then for a window that cannot show it.
        public let hasComponent: Bool
        public let axes: [Axis]
    }

    /// A box or element of the layout, for the list of what is on the sheet.
    public struct Content: Equatable, Sendable {
        public enum Kind: String, Sendable { case photo, markdown, photoSet, element }
        public let id: String
        public let kind: Kind
        public let label: String
        /// What is in it, in words: the name of a photo, the file of a text, how many photos a set has.
        public let value: String
        /// The photo or text in it.
        public let source: ExactString?
        /// The photos of a set.
        public let items: [Content]
        /// Whether this photo of a set is one more than the layout shows.
        public let isOverLimit: Bool
    }
    /// The print formats to choose from.
    public struct Formats: Equatable, Sendable {
        public let current: String
        /// Whether the book names a format that the template does not have. `current` is then that one.
        public let isMissing: Bool
        /// The labels, by ID.
        public let options: OrderedMap<String>
    }
    /// The box that is selected, if it is one for a photo. Its parameters are the section `box:<id>`, and what is marked on it besides
    /// is `marked`.
    public struct SelectedPhoto: Equatable, Sendable {
        public struct Photo: Equatable, Sendable {
            public let id: ExactString
            /// The title the book gave it, or else its ID.
            public let title: String
            /// nil for a photo the book does not list.
            public let caption: String?
            /// Whether its picture is still being fetched.
            public let isPending: Bool
        }
        public let box: ExactString, label: String
        /// nil for an empty box.
        public let photo: Photo?
        /// Whether this box can print a caption. True for all boxes of a template that does not say so of any.
        public let printsCaption: Bool
    }
    /// What is known of a photo besides what the book says.
    public struct PhotoFacts: Equatable, Sendable {
        /// Those its library or its file has, which count where the book has none.
        public let title: String?, caption: String?
        public let isPending: Bool
        public init(title: String? = nil, caption: String? = nil, isPending: Bool = false) { self.title = title; self.caption = caption; self.isPending = isPending }
    }

    public let place: Place
    public let family: Family?
    /// In this order: the layout or cover, the selected box or element, what is marked, the book, the fallbacks of editors.
    public let sections: [Section]
    public let contents: [Content]
    /// nil if there is nothing to choose.
    public let formats: Formats?
    public let selectedPhoto: SelectedPhoto?

    public func section(_ id: String) -> Section? { sections.first { sameBytes($0.id, id) } }
    /// The template's editors of document parameters, by what they are called.
    public var documentEditors: [(id: String, label: String)] { sections.documentEditors }

    /// `matches`: whether a control with this condition shows.
    public static func meets(_ when: ControlCondition?, _ values: Record) -> Bool {
        (when?.entries ?? []).allSatisfy { key, allowed in values[ExactString(key)].map(allowed.contains) ?? false }
    }
}

extension Array where Element == InspectorModel.Item {
    /// The fields, those in groups too.
    public var fields: [InspectorModel.Field] {
        flatMap { item -> [InspectorModel.Field] in switch item { case .field(let field): return [field]; case .group(let group): return group.items.fields } }
    }
    /// `visibleControls`: what shows with these values. A group with nothing to show is left out.
    public func visible(with values: Record) -> [InspectorModel.Item] {
        compactMap { item in
            guard InspectorModel.meets(item.when, values) else { return nil }
            guard case .group(let group) = item else { return item }
            let items = group.items.visible(with: values)
            return items.isEmpty ? nil : .group(.init(label: group.label, description: group.description, when: group.when, items: items))
        }
    }
}
