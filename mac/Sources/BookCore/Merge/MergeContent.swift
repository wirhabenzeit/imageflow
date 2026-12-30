extension Merger {
    /// Which version each content file of the merged book is taken from. A text that both sides edited merges by line.
    func mergeContent(_ project: JObject, _ base: JObject, _ local: JObject, _ remote: JObject, _ texts: [ExactString: TextVersions]) -> OrderedMap<MergedBook.Content> {
        func isSame(_ a: String?, _ b: String?) -> Bool { a.map(ExactString.init) == b.map(ExactString.init) }
        var content = OrderedMap<MergedBook.Content>()
        func whole(_ kind: MergeConflict.Kind, _ path: String, _ l: String, _ r: String) {
            let winner = chooseSide(kind, ["content", path])
            record(kind, ["content", path], path, label: "\(path) (edited on both Macs)", "This Mac’s version", "Other Mac’s version", winner)
            content[path] = winner == .local ? .local(l) : .remote(r)
        }
        for path in unionKeys(base, local, remote).filter({ $0.begins(with: "template/") }).sorted(by: precedes) {
            let b = base.string(path), l = local.string(path), r = remote.string(path)
            if isSame(l, r) || isSame(r, b) { content[path] = l.map(MergedBook.Content.local); continue }
            if isSame(l, b) { content[path] = r.map(MergedBook.Content.remote); continue }
            if let l, let r { whole(.templateFile, path, l, r); continue }
            let winner = chooseSide(.templateFile, ["content", path], l != nil ? .local : .remote), kept = winner == .local ? l : r
            record(.templateFile, ["content", path], path, label: "\(path) (deleted on one Mac, edited on the other; \(kept != nil ? "kept" : "deleted"))",
                   l != nil ? "Edited on this Mac" : "Deleted", r != nil ? "Edited on other Mac" : "Deleted", winner)
            content[path] = kept.map { winner == .local ? .local($0) : .remote($0) }
        }
        func ownedPaths(_ section: String) -> [String] {
            let owned = (project.object(section)?.allValues ?? []).filter { $0.object?.isLinkedReference != true }
            return unique(owned.compactMap { $0.string ?? $0.object?.string("path") }.map(ExactString.init)).map(\.text).sorted(by: precedes)
        }
        for (section, kind) in [("texts", MergeConflict.Kind.textContent), ("files", .fileContent)] {
            for path in ownedPaths(section) {
                let b = base.string(path), l = local.string(path), r = remote.string(path)
                guard let l else { content[path] = r.map(MergedBook.Content.remote) ?? b.map(MergedBook.Content.base); continue }
                guard let r else { content[path] = .local(l); continue }
                if isSame(l, r) || isSame(r, b) { content[path] = .local(l); continue }
                if isSame(l, b) { content[path] = .remote(r); continue }
                guard kind == .textContent, let supplied = texts[ExactString(path)] else { whole(kind, path, l, r); continue }
                func at(_ field: String?) -> [String] { ["content", path] + (field.map { $0.isEmpty ? [] : [$0] } ?? []) }
                let merged = mergeMarkdown(supplied.base ?? "", supplied.local, supplied.remote, prefer: prefer) { self.chooseSide(.textContent, at($0), $1) }
                for issue in merged.conflicts {
                    let field = issue.field.flatMap { $0.isEmpty ? nil : $0 }
                    guard let field else { record(.textContent, at(nil), path, label: "\(path) (overlapping edits)", "This Mac’s edits", "Other Mac’s edits", issue.winner); continue }
                    let place = "\(path) (\(field))"
                    record(.textContent, at(field), place, label: conflictDetail(place, issue.local, issue.remote, issue.winner),
                           summarizeValue(issue.local, "This Mac’s value"), summarizeValue(issue.remote, "Other Mac’s value"), issue.winner)
                }
                content[path] = .merged(merged.text)
            }
        }
        return content
    }
}
