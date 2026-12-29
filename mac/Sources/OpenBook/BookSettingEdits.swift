import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// The edits that one window makes to the settings of the whole book: its parameters and its format.
///
/// Each is made against the book its control showed (`EditRequest.StaleRule.applyBeside`). It is refused if the same setting has another value since, or the book another format or template:
/// what the user chose was chosen over a value they did not see change. An edit of a sheet, or of another setting, is no reason. It is refused as well if the book that the control showed is
/// one that the queue cannot compare any more (`EditQueue.known`).
///
/// A control goes on showing the book it was made for until the panel is read again. So what this window itself set since then is no change that the user has not seen: a second step of the same
/// control is made against the first. Another window has its own, and is somebody else.
@MainActor
public final class BookSettingEdits {
    private let editing: BookEditing
    /// The books that this window's last edit of each setting made, by its path.
    private var made: [String: BookRevision] = [:]
    /// One after another: the next one has to know what the one before made.
    private var last: Task<Bool, Never>?

    public init(_ editing: BookEditing) { self.editing = editing }

    /// `shown`: the book that the control showed when the user began. False if it was refused, which the user has been told.
    public func set(_ setting: ParameterAddress, to value: Value, label: String, shown: BookRevision?) async -> Bool {
        await make(.setParameter(setting, to: value), of: setting.editPath, label: label, shown: shown)
    }
    public func select(format: String, label: String, shown: BookRevision?) async -> Bool {
        await make(.selectFormat(ExactString(format)), of: "format", label: label, shown: shown)
    }

    private func make(_ operation: EditOperation, of setting: String, label: String, shown: BookRevision?) async -> Bool {
        let next = Task { [before = last] in
            _ = await before?.value
            var basis = shown
            if let shown, let own = made[setting], editing.queue.isKnown(shown, before: own) { basis = own }
            guard let revision = await editing.making([operation], label: label, basedOn: basis, ifStale: .applyBeside) else { return false }
            made[setting] = revision
            return true
        }
        last = next
        return await next.value
    }
}
