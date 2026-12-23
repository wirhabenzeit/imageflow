import ImageFlowBookCore

/// Which sheet a window goes to when its sheets have changed, by their ids. nil if none was added or taken away: the one that is selected stays.
public enum SheetSelection {
    /// After an edit: the new sheet; or the one now in the place of the first that went.
    public static func afterEdit(from old: [String], to new: [String]) -> String? {
        let (added, gone) = changes(old, new)
        if let added { return new[added] }
        return gone.flatMap { new.isEmpty ? nil : new[min($0, new.count - 1)] }
    }
    /// After Undo or Redo: the sheet that came back, or the one before the first that went.
    public static func afterStep(from old: [String], to new: [String]) -> String? {
        let (added, gone) = changes(old, new)
        if let added { return new[added] }
        return gone.flatMap { new.isEmpty ? nil : new[min(max($0 - 1, 0), new.count - 1)] }
    }
    /// The first of each. The cover comes and goes with the format, which nobody means by it.
    private static func changes(_ old: [String], _ new: [String]) -> (added: Int?, gone: Int?) {
        let (before, after) = (Set(old), Set(new))
        return (new.firstIndex { $0 != coverID.text && !before.contains($0) }, old.firstIndex { $0 != coverID.text && !after.contains($0) })
    }
}
