import ImageFlowBookCore

/// The commands of a batch, which `apply_book_changes` saves and `check_book` tries. They are carried out, and checked again, by the document core
/// (Sources/BookCore/Commands); the pages of the app send the same ones.
extension AgentSchema {
    /// What may be an ID in a book.
    static let identifier = string.matching("^[a-zA-Z0-9][a-zA-Z0-9_-]*$", "Use letters, digits, underscores, or hyphens.").rule(.notInherited, "This identifier is reserved.").shared
    private static let id = identifier.checked(.maxUnits(256), "Identifiers must be at most 256 characters.")
    private static let referenceMessage = "Use a spread ID or a string such as \"$chapter\" for a batch reference."
    /// A spread of the book, or one that an earlier command of the batch makes.
    static let spreadReference = either(id, string.checked(.startsWith("$")).rule(.batchReference, referenceMessage), message: referenceMessage).shared

    private static let scalar = either(string, boolean, number)
    /// A list parameter's value is its whole array of items, each with its `id`.
    private static let value = either(scalar, array(record(scalar)))
        .says("The new value, of the type the parameter declares. A list parameter takes its whole array of items, each with its id.").shared
    private static let parameterValues = record(value, key: id).says("Parameter values by parameter ID; omitted parameters take their defaults.").shared
    private static let standardValues = parameterValues.standard(.record(Record()))
    private static let itemValues = record(scalar, key: id).shared

    private static let placement: Fields = [
        "centerX": number.within(0...1).says("Horizontal centre of the visible region, 0 (left edge of the photo) to 1 (right edge).").shared,
        "centerY": number.within(0...1).says("Vertical centre of the visible region, 0 (top) to 1 (bottom).").shared,
        "zoom": number.within(1...20).says("1 fills the box with the whole photo cropped to its shape; larger values zoom in.").shared,
    ]
    private static let orientation: Fields = [
        "rotation": AgentSchema.turns.optional.says("Turn the photo, degrees clockwise."),
        "mirror": boolean.optional.says("Mirror left to right, before turning."),
    ]
    private static let initialBox = object([
        "photo": id.optional.says("Photo source ID."), "text": id.optional.says("Markdown text source ID."),
        "params": standardValues,
        "crops": record(object(placement), key: id).optional.says("Saved crop per layout ID."),
        "focus": object(placement.only("centerX", "centerY")).says("The point to keep visible when the photo is cropped to other layouts.").optional,
    ]).rule(.boxSource, "A box has one source, and only photos have crops or focus.")

    private static let spread = spreadReference.says("Spread ID or its unique start (6+ characters), or a $ref defined earlier in this batch.").shared
    private static let box = id.says("Box ID, as the spread's layout declares it.").shared
    private static let page = oneOf("left", "right").optional.says("Split-sheet page; omit for unsplit units.").shared
    private static let address: Fields = ["spread": spread.optional, "page": page, "cover": onlyTrue.optional.says("Target the exterior cover. Omit spread and page.").shared]
    private static let boxAddress: Fields = address + ["box": box]
    private static let addressMessage = "Choose a spread (with an optional page) or cover: true."
    private static let parameter: Fields = address + [
        "scope": oneOf("document", "spread", "cover", "box", "element").says("Where the parameter is saved: document, spread, cover layout, box or element.").shared,
        "owner": id.optional.says("Box or element ID of a box or element parameter.").shared,
        "key": id.says("Parameter ID.").shared,
    ]
    private static let parameterMessage = "Use document or cover for layout-wide settings, spread with a spread ID, or box/element with an owner and a spread or cover target."
    private static let after = spreadReference.nullable.optional.says("Insert after this spread ID or $ref; null inserts at the start; omitted appends at the end.").shared
    private static let reference = id.optional.says("Name for the new spread, usable as $name in later operations of this batch and in draft preview targets.").shared
    private static let layout = id.says("Layout ID from the target’s layout declarations.").shared
    private static let item = id.says("ID of an existing list item.").shared
    /// A photo set is addressed like a box, by its ID, and each item by its own box key, which the box commands also take.
    private static let set: Fields = ["spread": spread, "page": page, "box": box]
    private static let setItem = id.says("Item key, from inspect_book photoSets.").shared
    /// Content set aside, as `inspect_book` lists it under `kept`. Its source makes a list that is out of date harmless: whatever is stored there by then is another item.
    private static let kept: Fields = ["spread": spread.optional, "cover": address.only("cover").list[0].schema, "item": object([
        "location": oneOf("spread", "left", "right").says("Where it is stored: location of the kept record."),
        "box": id.says("Box ID it is stored under: id of the kept record; a photo set kept as a whole has the ID of the set."),
        "source": id.says("Its photo or text: source of the kept record."),
        "displaced": integer.within(0...).optional.says("Only for a kept record with replaced: true: its index in the displaced list of the spread record."),
    ]).says("The content, from inspect_book kept.").shared]
    private static let boxes = record(initialBox, key: id).standard(.record(Record())).says("Initial box content by ID.").shared
    private static let elements = record(object(["params": standardValues]), key: id).standard(.record(Record())).says("Initial element parameters by ID.").shared
    private static let initialPage = object(["definition": layout.optional, "params": standardValues, "boxes": boxes, "elements": elements]).shared

    private static func named(_ op: String) -> Fields { ["op": constant(op)] }
    private static let text = string.nullable.optional

    /// New ones go last: agents that were told the list before are told the same one and more.
    static let command = commands([
        "set_title": object(named("set_title") + ["title": string.checked(.trim).length(1...).says("The book title.")]).says("Rename the book."),
        "select_format": object(named("select_format") + ["format": id.says("Format ID from template.formats.")]).says("Choose one of the template's print formats."),
        "set_parameter": object(named("set_parameter") + parameter + ["value": value]).rule(.parameterTarget, parameterMessage).says("Set a document, spread, box or element parameter."),
        "reset_parameter": object(named("reset_parameter") + parameter).rule(.parameterTarget, parameterMessage).says("Remove a saved parameter value, including one the template no longer declares."),
        "insert_list_item": object(named("insert_list_item") + parameter + [
            "item": itemValues.says("Field values; missing fields take their defaults. An id is generated unless given."),
            "after": id.nullable.optional.says("Item id to insert after, null for the start; omitted appends."),
        ]).rule(.parameterTarget, parameterMessage).says("Add an item to a list parameter."),
        "update_list_item": object(named("update_list_item") + parameter + ["id": item, "values": itemValues.says("Field values to change; other fields keep their values.")])
            .rule(.parameterTarget, parameterMessage).says("Change fields of one list item."),
        "remove_list_item": object(named("remove_list_item") + parameter + ["id": item]).rule(.parameterTarget, parameterMessage).says("Remove one list item."),
        "move_list_item": object(named("move_list_item") + parameter + ["id": item, "after": id.nullable.says("Item id to move after, or null to move to the start.")])
            .rule(.parameterTarget, parameterMessage).says("Move one list item."),
        "insert_spread": object(named("insert_spread") + ["definition": layout, "ref": reference, "after": after, "params": standardValues, "boxes": boxes, "elements": elements])
            .says("Add a spread with the given layout."),
        "insert_page_pair": object(named("insert_page_pair") + ["ref": reference, "after": after, "pages": object([
            "left": initialPage.optional.says("Left page; omitted is blank."), "right": initialPage.optional.says("Right page; omitted is blank."),
        ]).rule(.somePage, "Declare at least one page; use an empty object for a blank page.").says("Facing page layouts and initial contents. A page without a layout is blank.")])
            .says("Insert a full facing sheet with independent page layouts. An omitted side is blank."),
        "clear_page": object(named("clear_page") + ["spread": spread, "page": oneOf("left", "right").says("Page to clear.")])
            .says("Show a blank page on one side of a full facing sheet, keeping its content for recovery."),
        "swap_pages": object(named("swap_pages") + ["spread": spread]).says("Exchange the complete left and right page states of a split sheet."),
        "duplicate_spread": object(named("duplicate_spread") + ["spread": spread, "ref": reference, "after": after]).says("Copy a spread with its contents. after defaults to directly after the original."),
        "move_spread": object(named("move_spread") + ["spread": spread,
            "after": spreadReference.nullable.says("Required destination. Use null to move to the start, or an existing spread ID or $alias to move immediately after it.")]).says("Move a spread."),
        "remove_spread": object(named("remove_spread") + ["spread": spread]).says("Remove a spread."),
        "switch_layout": object(named("switch_layout") + address + ["definition": layout]).rule(.address, addressMessage)
            .says("Change a spread to another layout with the same page footprint, carrying over content with matching IDs. Also switches layout family variants."),
        "assign_source": object(named("assign_source") + boxAddress + [
            "kind": oneOf("photo", "text").says("photo for photo boxes, text for Markdown boxes."), "source": id.says("Source ID from inspect_book sources or import_sources."),
        ]).rule(.address, addressMessage).says("Put a photo or Markdown text into a box."),
        "replace_source": object(named("replace_source") + ["source": id.says("Photo to replace."), "with": id.says("Photo that takes its place.")])
            .says("Swap a photo for another in every box, set aside or not. Crops stay if the shapes match; the change names each box with crop kept, crop reset or no crop saved."),
        "remove_sources": object(named("remove_sources") + ["kind": oneOf("photo", "text", "file").says("Kind of all of them."), "sources": array(id).length(1...1000).says("Source IDs.")])
            .says("Remove sources from the book and clear every use. Their files stay; dryRun counts the uses."),
        "clear_box": object(named("clear_box") + boxAddress).rule(.address, addressMessage).says("Remove the content of a box."),
        "place_kept": object(named("place_kept") + kept + [
            "to": object(["page": page, "box": box]).says("Box of the same spread, or of the cover, that a shown layout declares."),
            "swap": onlyTrue.optional.says("Exchange it with what the box holds, which is set aside instead. Without it a box with content is refused."),
        ]).rule(.address, addressMessage).rule(.coverWithoutPages, "The cover has no pages.").says("Put a photo or text that a layout change set aside into an empty box of its spread."),
        "discard_kept": object(named("discard_kept") + kept).rule(.address, addressMessage)
            .says("Remove content set aside by a layout change from its spread. The photo or text stays in the book."),
        "swap_content": object(named("swap_content") + ["from": target.says("First box."), "to": target.says("Second box.")])
            .says("Exchange the contents of two boxes, on the same or different spreads."),
        "set_crop": object(named("set_crop") + boxAddress + placement + orientation).rule(.address, addressMessage)
            .says("Set the crop of the photo in a box for the spread's current layout, measured on the photo as turned. A turn applies in every layout."),
        "add_set_items": object(named("add_set_items") + set + ["sources": array(id).length(1...100).says("Photo IDs, each a new item."), "before": setItem.optional.says("Insert before this item; omitted appends.")])
            .says("Add photos to a photo set, within its max."),
        "remove_set_item": object(named("remove_set_item") + set + ["item": setItem]).says("Remove an item from a photo set."),
        "move_set_item": object(named("move_set_item") + set + ["item": setItem, "before": setItem.nullable.says("Move before this item; null moves to the end.")]).says("Move an item of a photo set."),
        "set_photo_metadata": object(named("set_photo_metadata") + ["photo": id.says("Photo source ID."), "values": object([
            "title": text.says("Short title of the photo."), "caption": text.says("Caption text that templates may print with the photo."),
            "credit": text.says("Photographer or source credit."), "altText": text.says("Description of the photo for accessibility."),
        ]).says("Fields to change; null clears a field or reverts it to its source, omitted fields stay.")]).says("Change the title, caption, credit or alt text saved with a photo."),
        "turn_photo": object(named("turn_photo") + boxAddress + ["by": oneOf("left", "right", "flip-horizontal", "flip-vertical").says("A quarter turn, or a flip.")]).rule(.address, addressMessage)
            .says("Turn or flip the photo in a box from how it stands now; its crops keep their part of the picture."),
    ])
    private static let target = object(boxAddress).rule(.address, addressMessage).shared
    static let commandBatch = array(command).length(1...100).says("Up to 100 operations, applied in order as one atomic step: either all succeed or none is saved.")
    static let commandNames: [String] = if case .command(let options) = command.kind { options.map(\.op) } else { [] }
}
