extension Merger {
    static let projectKnownKeys: Set<ExactString> = ["schemaVersion", "title", "bookId", "importMode", "template", "format", "params", "texts", "files", "cover", "spreads"]

    func merge(_ base: WorkingVersion, _ local: WorkingVersion, _ remote: WorkingVersion, _ texts: [ExactString: TextVersions]) throws -> MergedBook {
        let format = local.version
        let bp = base.project, lp = local.project, rp = remote.project
        let bTemplate = bp.object("template"), lTemplate = lp.object("template"), rTemplate = rp.object("template")
        if let b = bTemplate?["id"] {
            let l = lTemplate?["id"], r = rTemplate?["id"]
            if (!same(l, b) || !same(r, b)) && !same(l, r) { throw MergeRefused("Template changed on one or both Macs; falling back to conflict copy.") }
        }
        /// `a ?? b ?? c`, which skips `null` too.
        func first(_ key: String, _ records: JObject...) -> JSON? { records.lazy.compactMap { $0[key] }.first { !$0.isNull } }
        func atomic(_ key: String, _ location: String) -> JSON? { mergeAtomic(.bookField, [key], location, bp[key], lp[key], rp[key]) }

        let project = JObject()
        project["schemaVersion"] = first("schemaVersion", rp, lp, bp) ?? .number(1)
        project["title"] = atomic("title", "Book title")
        project["bookId"] = first("bookId", lp, rp, bp)
        project["importMode"] = atomic("importMode", "Import mode")
        project["format"] = atomic("format", "Book format")
        let template = JObject()
        for key in unionKeys(bTemplate, lTemplate, rTemplate) {
            template[key] = mergeAtomic(.bookField, ["template", key], "Template \(key)", bTemplate?[key], lTemplate?[key], rTemplate?[key])
        }
        project["template"] = .object(template)
        project["params"] = mergeValues(.bookParam, ["params"], "Book settings", bp.object("params"), lp.object("params"), rp.object("params"))
        let bTexts = bp.object("texts"), lTexts = lp.object("texts"), rTexts = rp.object("texts")
        let mergedTexts = mergeSourceRefs(.textRef, "texts", "Text", bTexts, lTexts, rTexts, removed: &removedTexts)
        project["texts"] = .object(mergedTexts)
        let bFiles = bp.object("files"), lFiles = lp.object("files"), rFiles = rp.object("files")
        let mergedFiles = mergeSourceRefs(.fileRef, "files", "File", bFiles, lFiles, rFiles, removed: &removedFiles)
        project["files"] = .object(mergedFiles)

        let bCover = bp.object("cover"), lCover = lp.object("cover"), rCover = rp.object("cover")
        let cover: JObject?
        if let value = unchallenged(bCover, lCover, rCover) { cover = value }
        else if let lCover, let rCover { cover = mergeLayoutState(["cover"], "Cover", field: .cover, param: .cover, bCover, lCover, rCover) }
        else { cover = removedOrEdited(.cover, ["cover"], "Cover", lCover, rCover) }
        project["cover"] = cover.map(JSON.object)

        func spreads(_ project: JObject) -> [(id: String, item: JObject)] { (project.array("spreads")?.items ?? []).compactMap { s in s.object.flatMap { o in o.string("id").map { ($0, o) } } } }
        let merged = mergeByID(spreads(bp), spreads(lp), spreads(rp), deleteKind: .spreadDeleteEdit, orderKind: .spreadOrder, path: ["spreads"], location: { "Spread “\($0)”" }) { id, b, l, r in
            if let value = self.unchallenged(b, l, r) { return value ?? l }
            return self.mergeSpread(id, b, l, r)
        }
        if merged.order.conflicted { recordOrder(.spreadOrder, ["spreads"], "Spread order (\(merged.order.movedConflicts.map { "“\($0)”" }.joined(separator: ", ")))", merged.winner) }
        project["spreads"] = .list(merged.items)
        for key in unionKeys(bp, lp, rp) where !Merger.projectKnownKeys.contains(ExactString(key)) { if let chosen = atomic(key, "Book \(key)") { project[key] = chosen } }

        let photos = mergePhotos(base.photos, local.photos, remote.photos, format)
        func parsedProject() throws -> JObject {
            do { return format == .two ? try LegacySchema.parseProject(.object(project)) : try BookSchema.parseProject(.object(project)) } catch let e as DocumentError { throw MergeRefused("Merged project.json failed validation: " + e.localizedDescription) }
        }
        let known = { (a: JObject?, b: JObject?, c: JObject?) in Set(unionKeys(a, b, c).map(ExactString.init)) }
        let refs = referencedIDs(try parsedProject(), photos: known(base.photos, local.photos, remote.photos), texts: known(bTexts, lTexts, rTexts), files: known(bFiles, lFiles, rFiles))
        restoreReferenced(.photo, "photos", "Photo", refs.photos.keys, into: photos, base.photos, local.photos, remote.photos, removed: &removedPhotos)
        restoreReferenced(.textRef, "texts", "Text", refs.texts.keys, into: mergedTexts, bTexts, lTexts, rTexts, removed: &removedTexts)
        restoreReferenced(.fileRef, "files", "File", refs.files.keys, into: mergedFiles, bFiles, lFiles, rFiles, removed: &removedFiles)
        stripDeletedReferences(project)

        let finalPhotos: JObject
        do { finalPhotos = format == .two ? try LegacySchema.parsePhotos(.object(photos)) : try BookSchema.parsePhotos(.object(photos)) } catch let e as DocumentError { throw MergeRefused("Merged photos.json failed validation: " + e.localizedDescription) }
        let finalProject = format == .two ? LegacySchema.withFormat(try parsedProject(), finalPhotos) : try parsedProject()
        return MergedBook(project: Record(finalProject), photos: Record(finalPhotos), content: mergeContent(finalProject, base.content, local.content, remote.content, texts), conflicts: conflicts)
    }
}
