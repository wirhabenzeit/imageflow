@testable import ImageFlowBookCore

/// An operation of the app as a page or an agent would send it. Nothing in the app writes this form: the tests compare with it what the two ways of asking for the same edit come to.
extension EditOperation {
    var record: Record {
        switch self {
        case .setTitle(let title): Self.record(.setTitle, ["title": .text(title)])
        case .selectFormat(let format): Self.record(.selectFormat, ["format": .text(format)])
        case .setImportMode(let mode): Self.record(.setImportMode, ["mode": mode.value])

        case .setParameter(let at, let value): Self.record(.setParameter, at.fields, ["value": value])
        case .resetParameter(let at): Self.record(.resetParameter, at.fields)
        case .insertListItem(let item, let at, let place): Self.record(.insertListItem, at.fields, ["item": .record(item), "after": place.after])
        case .updateListItem(let id, let at, let values): Self.record(.updateListItem, at.fields, ["id": .text(id), "values": .record(values)])
        case .removeListItem(let id, let at): Self.record(.removeListItem, at.fields, ["id": .text(id)])
        case .moveListItem(let id, let at, let other): Self.record(.moveListItem, at.fields, ["id": .text(id), "after": .orNull(other)])

        case .insertSpread(let layout, let content, let place): Self.record(.insertSpread, ["definition": .text(layout)], content.fields, place.fields)
        case .insertPagePair(let left, let right, let place): Self.record(.insertPagePair, ["pages": .record(Record(["left": left?.value, "right": right?.value]))], place.fields)
        case .duplicateSpread(let spread, let place): Self.record(.duplicateSpread, ["spread": .text(spread)], place.fields)
        case .moveSpread(let spread, let other): Self.record(.moveSpread, ["spread": .text(spread), "after": .orNull(other)])
        case .moveSpreads(let spreads, let direction): Self.record(.moveSpreads, ["spreads": .texts(spreads), "to": direction.value])
        case .removeSpread(let spread): Self.record(.removeSpread, ["spread": .text(spread)])
        case .swapPages(let spread): Self.record(.swapPages, ["spread": .text(spread)])
        case .clearPage(let spread, let page): Self.record(.clearPage, ["spread": .text(spread), "page": page.value])
        case .switchLayout(let sheet, let page, let layout): Self.record(.switchLayout, Self.place(sheet, page), ["definition": .text(layout)])

        case .assignSource(.photo(let photo), let at): Self.record(.assignSource, at.fields, ["kind": .text("photo"), "source": .text(photo)])
        case .assignSource(.text(let text), let at): Self.record(.assignSource, at.fields, ["kind": .text("text"), "source": .text(text)])
        case .clearBox(let at): Self.record(.clearBox, at.fields)
        case .swapContent(let from, let to): Self.record(.swapContent, ["from": .record(Record(from.fields)), "to": .record(Record(to.fields))])
        case .dragContent(let from, let to): Self.record(.dragContent, ["from": .record(Record(from.fields)), "to": .record(to.record)])
        case .setCrop(let at, let crop, let rotation, let mirror):
            Self.record(.setCrop, at.fields, ["centerX": .number(crop.centerX), "centerY": .number(crop.centerY), "zoom": .number(crop.zoom), "rotation": rotation.map { .number(Double($0)) }, "mirror": mirror.map(Value.bool)])
        case .turnPhoto(let at, let turn): Self.record(.turnPhoto, at.fields, ["by": turn.value])
        case .addSetItems(let photos, let at, let other): Self.record(.addSetItems, at.fields, ["sources": .texts(photos), "before": other.map(Value.text)])
        case .removeSetItem(let item, let at): Self.record(.removeSetItem, at.fields, ["item": .text(item)])
        case .moveSetItem(let item, let at, let other): Self.record(.moveSetItem, at.fields, ["item": .text(item), "before": .orNull(other)])
        case .placeKept(let kept, let to, let isSwapping):
            Self.record(.placeKept, Self.place(to.sheet, nil), ["item": kept.value, "to": .record(Record(["page": to.page?.value, "box": .text(to.box)])), "swap": isSwapping ? .bool(true) : nil])
        case .discardKept(let kept, let sheet): Self.record(.discardKept, Self.place(sheet, nil), ["item": kept.value])

        case .addSources(let photos, let ids, let files, let passedOver):
            Self.record(.addSources, ["sources": photos.isEmpty ? nil : .list(photos.map(\.value)), "ids": ids.isEmpty ? nil : .texts(ids),
                                        "files": files.isEmpty && !photos.isEmpty ? nil : .list(files.map(\.value)), "passedOver": passedOver.value])
        case .replaceSource(let photo, let other): Self.record(.replaceSource, ["source": .text(photo), "with": .text(other)])
        case .removeSources(let kind, let ids): Self.record(.removeSources, ["kind": kind.value, "sources": .texts(ids)])
        case .relocateSources(let sources, let areCopies): Self.record(.relocateSources, ["sources": .list(sources.map(\.value)), "copies": areCopies ? .bool(true) : nil])
        case .setPhotoMetadata(let photo, let texts): Self.record(.setPhotoMetadata, ["photo": .text(photo), "values": .record(PhotoText.record(texts))])
        case .setTextDialect(let text, let dialect): Self.record(.setTextDialect, ["text": .text(text), "dialect": .orNull(dialect)])

        case .unread(let record): record
        }
    }

    fileprivate typealias Fields = KeyValuePairs<ExactString, Value?>
    private static func record(_ name: OperationName, _ fields: Fields...) -> Record {
        var record = Record(["op": .string(name.rawValue)])
        for (key, value) in fields.joined() { if let value { record.set(key, value) } }
        return record
    }
    fileprivate static func place(_ sheet: ExactString, _ page: PageSide?) -> Fields { sheet == coverID ? ["cover": .bool(true)] : ["spread": .text(sheet), "page": page?.value] }
}

// MARK: Writing

extension Value {
    fileprivate static func orNull(_ text: ExactString?) -> Value { text.map(Value.text) ?? .null }
    fileprivate static func texts(_ texts: [ExactString]) -> Value { .list(texts.map(Value.text)) }
}
extension RawRepresentable<String> { fileprivate var value: Value { .string(rawValue) } }

extension ParameterAddress {
    fileprivate var fields: EditOperation.Fields {
        let isOnCover = sheet == coverID, spread: Value? = isOnCover ? nil : sheet.map(Value.text), page = isOnCover ? nil : page?.value
        // For its own parameters the cover is the scope.
        switch owner {
        case .layout: return ["scope": .text(sheet == nil ? "document" : isOnCover ? "cover" : "spread"), "spread": spread, "page": page, "key": .text(key)]
        case .box(let id): return ["scope": .text("box"), "cover": isOnCover ? .bool(true) : nil, "spread": spread, "page": page, "owner": .text(id), "key": .text(key)]
        case .element(let id): return ["scope": .text("element"), "cover": isOnCover ? .bool(true) : nil, "spread": spread, "page": page, "owner": .text(id), "key": .text(key)]
        }
    }
}
extension BoxPlace {
    fileprivate var fields: EditOperation.Fields { sheet == coverID ? ["cover": .bool(true), "box": .text(box)] : ["spread": .text(sheet), "page": page?.value, "box": .text(box)] }
}
extension DropPlace {
    fileprivate var record: Record {
        var record = Record(EditOperation.place(target.sheet, target.page))
        record.set(isSet ? "set" : "box", .text(target.box))
        return record
    }
}
extension ListPlace {
    fileprivate var after: Value? { switch self { case .last: nil; case .first: .null; case .after(let item): .text(item) } }
}
extension NewSpreadPlace {
    fileprivate var fields: EditOperation.Fields {
        let after: Value? = switch place { case nil: nil; case .first: .null; case .after(let spread): .text(spread) }
        return ["ref": name.map(Value.text), "after": after]
    }
}
extension NewContent {
    fileprivate var fields: EditOperation.Fields {
        ["params": parameters.isEmpty ? nil : .record(parameters), "boxes": boxes.isEmpty ? nil : .record(boxes), "elements": elements.isEmpty ? nil : .record(elements)]
    }
}
extension NewPage {
    fileprivate var value: Value {
        var record = Record(["definition": layout.map(Value.text)])
        for (key, value) in content.fields { if let value { record.set(key, value) } }
        return .record(record)
    }
}
extension KeptPlace {
    fileprivate var value: Value { .record(Record(["location": page?.value ?? .text("spread"), "box": .text(box), "source": .text(source), "displaced": displaced.map { .number(Double($0)) }])) }
}
extension ImportedFile {
    fileprivate var value: Value {
        func text(_ text: String?) -> Value? { text.map { .string($0) } }
        return .record(Record(["kind": kind.value, "id": text(id), "path": text(path), "title": text(title), "dialect": text(dialect), "linked": isLinked ? .bool(true) : nil]))
    }
}
extension LibraryPhoto {
    fileprivate var value: Value {
        func text(_ text: String?) -> Value? { text.map { .string($0) } }
        switch self {
        case .photos(let cloud, let local, let name): return .record(Record(["photos": .record(Record(["cloud": text(cloud), "local": text(local), "name": text(name)]))]))
        case .lightroom(let catalog, let uuid, let name): return .record(Record(["lightroom": .record(Record(["catalog": text(catalog), "uuid": text(uuid), "name": text(name)]))]))
        }
    }
}
extension PassedOver {
    fileprivate var value: Value? {
        func count(_ count: Int) -> Value? { count == 0 ? nil : .number(Double(count)) }
        return self == PassedOver() ? nil : .record(Record(["existing": count(existing), "skipped": count(skipped), "failed": count(failed)]))
    }
}
extension RelocatedSource {
    fileprivate var value: Value { .record(Record(["kind": kind.value, "id": .text(id), "path": .text(path), "provided": provided.isEmpty ? nil : .record(PhotoText.record(provided))])) }
}
extension PhotoText {
    fileprivate static func record(_ texts: [PhotoText]) -> Record {
        var record = Record()
        for text in texts { record.set(ExactString(text.field.rawValue), .orNull(text.text)) }
        return record
    }
}
