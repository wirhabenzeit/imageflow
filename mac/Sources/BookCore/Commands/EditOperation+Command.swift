extension EditOperation {
    /// What carries it out. Throws a `CommandError` if one of its values is none that the operation takes in any book.
    func command() throws -> any BookCommand {
        switch self {
        case .setTitle(let title): try SetTitle(title)
        case .selectFormat(let format): try SelectFormat(format)
        case .setImportMode(let mode): SetImportMode(mode: mode)

        case .setParameter(let at, let value): try SetParameter(at, to: value)
        case .resetParameter(let at): try ResetParameter(at)
        case .insertListItem(let item, let at, let place): try InsertListItem(item, in: at, at: place)
        case .updateListItem(let id, let at, let values): try UpdateListItem(id, in: at, values)
        case .removeListItem(let id, let at): try RemoveListItem(id, from: at)
        case .moveListItem(let id, let at, let other): try MoveListItem(id, in: at, after: other)

        case .insertSpread(let layout, let content, let place): try InsertSpread(layout, content, at: place)
        case .insertPagePair(let left, let right, let place): try InsertPagePair(left: left, right: right, at: place)
        case .duplicateSpread(let spread, let place): try DuplicateSpread(spread, at: place)
        case .moveSpread(let spread, let other): try MoveSpread(spread, after: other)
        case .moveSpreads(let spreads, let direction): try MoveSpreads(spreads, to: direction)
        case .removeSpread(let spread): try RemoveSpread(spread)
        case .swapPages(let spread): try SwapPages(spread)
        case .clearPage(let spread, let page): try ClearPage(spread, page)
        case .switchLayout(let sheet, let page, let layout): try SwitchLayout(sheet, page: page, to: layout)

        case .assignSource(let source, let at): try AssignSource(source, to: at)
        case .clearBox(let at): try ClearBox(at)
        case .swapContent(let one, let other): try SwapContent(one, other)
        case .dragContent(let from, let to): try DragContent(from, to: to)
        case .setCrop(let at, let crop, let rotation, let mirror): try SetCrop(at, crop, rotation: rotation, mirror: mirror)
        case .turnPhoto(let at, let turn): try TurnPhoto(at, turn)
        case .addSetItems(let photos, let at, let other): try AddSetItems(photos, to: at, before: other)
        case .removeSetItem(let item, let at): try RemoveSetItem(item, from: at)
        case .moveSetItem(let item, let at, let other): try MoveSetItem(item, in: at, before: other)
        case .placeKept(let kept, let at, let isSwapping): try PlaceKept(kept, to: at, swapping: isSwapping)
        case .discardKept(let kept, let sheet): try DiscardKept(kept, of: sheet)

        case .addSources(let photos, let ids, let files, let passedOver): try AddSources(photos, ids: ids, files: files, passedOver: passedOver)
        case .replaceSource(let photo, let other): try ReplaceSource(photo, with: other)
        case .removeSources(let kind, let ids): try RemoveSources(kind, ids)
        case .relocateSources(let sources, let areCopies): try RelocateSources(sources, areCopies: areCopies)
        case .setPhotoMetadata(let photo, let texts): try SetPhotoMetadata(photo, texts)
        case .setTextDialect(let text, let dialect): try SetTextDialect(text, dialect)

        case .unread(let record): throw Self.refusal(of: record)
        }
    }

    /// What is wrong with a record that could not be read, in the words that whoever wrote it knows.
    private static func refusal(of record: Record) -> CommandError {
        let object = record.object
        guard let name = OperationName(record) else {
            return CommandError(invalid: "Invalid discriminator value. Expected " + OperationName.offered.map { "'" + $0.rawValue + "'" }.joined(separator: " | "))
        }
        let shape = name.command.shape, all = OperationShape([OperationShape.required("op", .anything)] + shape.fields, rule: shape.rule)
        return CommandError(invalid: all.check.problem(.object(object)) ?? "The operation " + name.rawValue + " cannot be read.")
    }
}

extension OperationName {
    init?(_ operation: Record) {
        guard let name = operation["op"]?.text else { return nil }
        self.init(rawValue: name.text)
    }
    var command: any OperationCommand.Type {
        switch self {
        case .setTitle: SetTitle.self
        case .selectFormat: SelectFormat.self
        case .setParameter: SetParameter.self
        case .resetParameter: ResetParameter.self
        case .insertListItem: InsertListItem.self
        case .updateListItem: UpdateListItem.self
        case .removeListItem: RemoveListItem.self
        case .moveListItem: MoveListItem.self
        case .insertSpread: InsertSpread.self
        case .insertPagePair: InsertPagePair.self
        case .clearPage: ClearPage.self
        case .swapPages: SwapPages.self
        case .duplicateSpread: DuplicateSpread.self
        case .moveSpread: MoveSpread.self
        case .removeSpread: RemoveSpread.self
        case .switchLayout: SwitchLayout.self
        case .assignSource: AssignSource.self
        case .replaceSource: ReplaceSource.self
        case .removeSources: RemoveSources.self
        case .clearBox: ClearBox.self
        case .placeKept: PlaceKept.self
        case .discardKept: DiscardKept.self
        case .swapContent: SwapContent.self
        case .setCrop: SetCrop.self
        case .addSetItems: AddSetItems.self
        case .removeSetItem: RemoveSetItem.self
        case .moveSetItem: MoveSetItem.self
        case .setPhotoMetadata: SetPhotoMetadata.self
        case .turnPhoto: TurnPhoto.self
        case .addSources: AddSources.self
        case .relocateSources: RelocateSources.self
        case .moveSpreads: MoveSpreads.self
        case .dragContent: DragContent.self
        case .setImportMode: SetImportMode.self
        case .setTextDialect: SetTextDialect.self
        }
    }
}
