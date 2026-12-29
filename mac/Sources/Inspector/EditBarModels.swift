import Foundation
import ImageFlowPageChannel
import ImageFlowUI

/// Which on-page editor is open and the controls the native edit bar shows for it: what the page reports
/// (`EditBarReport`, the `editBar` event; mac/web/sheet/editBar.ts), with what it left out filled in.
///
/// `version` only ever increases, and changes whenever anything else does, so a new state can be told from the one
/// already applied.
public struct EditBarState: Decodable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case none
        case crop
        case text
        case element
        case popover
    }

    /// How the photo's print resolution compares with the template's limits: fine, below the target (`warn`),
    /// or below the minimum (`low`).
    public enum ResolutionStatus: String, Equatable, Sendable {
        case ok
        case warn
        case low
    }

    public var kind: Kind
    public var version: Int
    /// The name of the box or field being edited: "Main photo", "Title".
    public var label: String
    /// Crop: the current zoom and its range.
    public var zoom: Double
    public var minZoom: Double
    public var maxZoom: Double
    /// Crop: the middle of the part that shows, in parts of the photo.
    public var center: CGPoint?
    /// Crop: the print resolution of the visible part of the photo, when the box has a print size.
    public var ppi: Int?
    public var resolutionStatus: ResolutionStatus
    public var canReset: Bool
    public var canTurn: Bool
    public var canRemove: Bool
    /// Crop: the photo box's rectangle in editor-viewport CSS pixels, so zoom over the photo can pass through.
    public var frame: EditBarRect?
    /// Crop: the box's identity for the native Inspector's selected-photo section: the sheet's spread ID, its page
    /// (on a split sheet), the box key, and the marked edit paths attached to its box node.
    public var spread: String?
    public var page: String?
    public var box: String?
    public var attached: [String]
    /// Text: the formatting buttons.
    public var buttons: [EditBarButton]
    /// Text: what is typed in the field so far, which the app keeps if the page ends before it saves it.
    public var draft: EditBarDraft?
    /// Element and popover: the bar's controls.
    public var bar: EditBarDescription?

    public init(kind: Kind = .none, version: Int = 0, label: String = "", zoom: Double = 1, minZoom: Double = 1, maxZoom: Double = 1,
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

    /// Only `kind` and `version` are always there; each editor sends the fields it has. A kind this build does not know
    /// shows no bar.
    public init(_ report: EditBarReport) {
        self.init(kind: Kind(rawValue: report.kind) ?? .none, version: report.version, label: report.label ?? "",
                  zoom: report.zoom ?? 1, minZoom: report.minZoom ?? 1, maxZoom: report.maxZoom ?? 1, ppi: report.ppi,
                  resolutionStatus: report.resolutionStatus.flatMap(ResolutionStatus.init) ?? .ok,
                  canReset: report.canReset ?? false, canTurn: report.canTurn ?? false, canRemove: report.canRemove ?? false,
                  frame: report.frame, spread: report.spread, page: report.page, box: report.box,
                  attached: report.attached ?? [], buttons: report.buttons ?? [], draft: report.draft)
        if let x = report.centerX, let y = report.centerY { center = CGPoint(x: x, y: y) }
        bar = report.bar.flatMap(EditBarDescription.init)
        // Controls this build cannot read are no bar.
        if bar == nil, kind == .element || kind == .popover { kind = .none }
    }

    public init(from decoder: Decoder) throws { self.init(try EditBarReport(from: decoder)) }

    /// No editor is open: the bar is hidden.
    public static let none = EditBarState()

    /// Whether the two show the same bar, whatever their versions.
    public func sameBar(as other: EditBarState) -> Bool {
        var copy = other
        copy.version = version
        return self == copy
    }

    public var uiSnapshot: EditBarSnapshot {
        let mappedKind: EditBarKind = switch kind {
        case .none: .none
        case .crop: .crop
        case .text: .text
        case .element: .element
        case .popover: .popover
        }
        let mappedStatus: EditBarResolutionStatus = switch resolutionStatus {
        case .ok: .ok
        case .warn: .warn
        case .low: .low
        }
        return EditBarSnapshot(
            kind: mappedKind,
            label: label,
            zoom: zoom,
            minZoom: minZoom,
            maxZoom: maxZoom,
            center: center,
            ppi: ppi,
            resolutionStatus: mappedStatus,
            canReset: canReset,
            canTurn: canTurn,
            canRemove: canRemove,
            buttons: buttons.map {
                EditBarFormatButton(id: $0.id, label: $0.label, symbol: $0.symbol, active: $0.active, isDisabled: $0.isDisabled)
            },
            bar: bar
        )
    }
}

extension EditBarButton: Identifiable {
    var isDisabled: Bool { disabled ?? false }
}
