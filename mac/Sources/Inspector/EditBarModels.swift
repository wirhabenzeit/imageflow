import Foundation

/// What the embedded editor's `window.__imageflowEditBar.getState()` reports (mac/service/live-editor.mjs):
/// which on-page editor is open and the controls the native edit bar shows for it. The state is plain JSON, so it
/// decodes straight from the value a script evaluation returns.
///
/// `version` only ever increases, and changes whenever anything else does, so a host that polls or observes
/// the bridge can tell a new state from the one it already applied and never misses an update.
struct EditBarState: Codable, Equatable {
    enum Kind: String, Codable, Equatable {
        case none
        case crop
        case text

        init(from decoder: Decoder) throws {
            // A kind this build does not know shows no bar, rather than failing the whole state.
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .none
        }
    }

    /// How the photo's print resolution compares with the template's limits: fine, below the target (`warn`),
    /// or below the minimum (`low`).
    enum ResolutionStatus: String, Codable, Equatable {
        case ok
        case warn
        case low

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = ResolutionStatus(rawValue: raw) ?? .ok
        }
    }

    var kind: Kind
    var version: Int
    /// The name of the box or field being edited: "Main photo", "Title".
    var label: String
    /// Crop: the current zoom and its range.
    var zoom: Double
    var minZoom: Double
    var maxZoom: Double
    /// Crop: the print resolution of the visible part of the photo, when the box has a print size.
    var ppi: Int?
    var resolutionStatus: ResolutionStatus
    var canReset: Bool
    var canTurn: Bool
    var canRemove: Bool
    /// Crop: the photo box's rectangle in editor-viewport CSS pixels, so zoom over the photo can pass through.
    var frame: EditBarRect?
    /// Crop: the box's identity for the native Inspector's selected-photo section: the sheet's spread ID, its page
    /// (on a split sheet), the box key, and the marked edit paths attached to its box node.
    var spread: String?
    var page: String?
    var box: String?
    var attached: [String]
    /// Text: the formatting buttons.
    var buttons: [EditBarButton]
    /// Text: what is typed in the field so far, which the app keeps if the document service ends before the page saves it.
    var draft: EditBarDraft?

    init(kind: Kind = .none, version: Int = 0, label: String = "", zoom: Double = 1, minZoom: Double = 1, maxZoom: Double = 1,
         ppi: Int? = nil, resolutionStatus: ResolutionStatus = .ok, canReset: Bool = false, canTurn: Bool = false,
         canRemove: Bool = false, frame: EditBarRect? = nil, spread: String? = nil, page: String? = nil, box: String? = nil,
         attached: [String] = [], buttons: [EditBarButton] = [], draft: EditBarDraft? = nil) {
        self.kind = kind
        self.version = version
        self.label = label
        self.zoom = zoom
        self.minZoom = minZoom
        self.maxZoom = maxZoom
        self.ppi = ppi
        self.resolutionStatus = resolutionStatus
        self.canReset = canReset
        self.canTurn = canTurn
        self.canRemove = canRemove
        self.frame = frame
        self.spread = spread
        self.page = page
        self.box = box
        self.attached = attached
        self.buttons = buttons
        self.draft = draft
    }

    /// Only `kind` is always present; each editor sends the fields it has.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 0
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        zoom = try container.decodeIfPresent(Double.self, forKey: .zoom) ?? 1
        minZoom = try container.decodeIfPresent(Double.self, forKey: .minZoom) ?? 1
        maxZoom = try container.decodeIfPresent(Double.self, forKey: .maxZoom) ?? 1
        ppi = try container.decodeIfPresent(Int.self, forKey: .ppi)
        resolutionStatus = try container.decodeIfPresent(ResolutionStatus.self, forKey: .resolutionStatus) ?? .ok
        canReset = try container.decodeIfPresent(Bool.self, forKey: .canReset) ?? false
        canTurn = try container.decodeIfPresent(Bool.self, forKey: .canTurn) ?? false
        canRemove = try container.decodeIfPresent(Bool.self, forKey: .canRemove) ?? false
        frame = try container.decodeIfPresent(EditBarRect.self, forKey: .frame)
        spread = try container.decodeIfPresent(String.self, forKey: .spread)
        page = try container.decodeIfPresent(String.self, forKey: .page)
        box = try container.decodeIfPresent(String.self, forKey: .box)
        attached = try container.decodeIfPresent([String].self, forKey: .attached) ?? []
        buttons = try container.decodeIfPresent([EditBarButton].self, forKey: .buttons) ?? []
        // A draft the app cannot read is no draft: the bar still shows.
        draft = try? container.decodeIfPresent(EditBarDraft.self, forKey: .draft)
    }

    /// No editor is open: the bar is hidden.
    static let none = EditBarState()

    /// The state out of the value `getState()` returned (a dictionary, or its JSON text); nil when it is neither.
    static func decode(_ value: Any?) -> EditBarState? {
        let data: Data
        if let text = value as? String {
            data = Data(text.utf8)
        } else if let value, JSONSerialization.isValidJSONObject(value),
                  let encoded = try? JSONSerialization.data(withJSONObject: value) {
            data = encoded
        } else {
            return nil
        }
        return try? JSONDecoder().decode(EditBarState.self, from: data)
    }

    /// Whether the two show the same bar, whatever their versions.
    func sameBar(as other: EditBarState) -> Bool {
        var copy = other
        copy.version = version
        return self == copy
    }
}

/// The text typed into an open inline editor, as the page backs it up (src/inline-draft.ts): the field it belongs to
/// (the page's backup key), the editor session that typed it, the text and the text the field had when it opened.
struct EditBarDraft: Codable, Equatable {
    var field: String
    var session: String
    var text: String
    var before: String
}

/// One formatting button of the text bar (Bold, Italic, Strikethrough).
struct EditBarButton: Codable, Equatable, Identifiable {
    /// What `action("format", { id })` takes.
    var id: String
    var label: String
    /// The short mark the button shows ("B", "I", "S"); the label when there is none.
    var symbol: String?
    /// The mark applies at the caret or selection.
    var active: Bool
    var disabled: Bool?

    init(id: String, label: String, symbol: String? = nil, active: Bool = false, disabled: Bool? = nil) {
        self.id = id
        self.label = label
        self.symbol = symbol
        self.active = active
        self.disabled = disabled
    }

    var isDisabled: Bool { disabled ?? false }
}

/// The active crop box's rectangle in editor-viewport CSS pixels.
struct EditBarRect: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}
