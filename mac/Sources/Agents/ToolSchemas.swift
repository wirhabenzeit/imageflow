import ImageFlowBookCore

/// One of the tools agents call. The description says what it is for and when to call it; the facts about an argument are on its schema.
struct ToolSchema: Sendable {
    let name: String, title: String, description: String
    /// Whether it changes nothing.
    let isReadOnly: Bool
    let arguments: AgentSchema, result: AgentSchema

    /// As `tools/list` has it.
    var listed: Value {
        func text(_ text: String) -> Value { .text(ExactString(text)) }
        let hints = Record([("title", text(title)), ("readOnlyHint", .bool(isReadOnly)), ("destructiveHint", .bool(!isReadOnly)), ("idempotentHint", .bool(true)), ("openWorldHint", .bool(false))])
        return .record(Record([("name", text(name)), ("title", text(title)), ("description", text(description)), ("inputSchema", SchemaText.root(arguments, isInput: true)),
                               ("annotations", .record(hints)), ("outputSchema", SchemaText.root(result, isInput: false))]))
    }

    static let all = [
        ToolSchema(name: "list_books", title: "List open books", description: "List authorized open books: handles, revisions, sync state. Call first.",
                   isReadOnly: true, arguments: .object([:]), result: .listBooksResult),
        ToolSchema(name: "get_authoring_context", title: "Get authoring context",
                   description: "Read parsed declarations, template identity and files. Before editing a template, request reference topics, examples and source files: those calls return just what they request.",
                   isReadOnly: true, arguments: .getAuthoringContext, result: .getAuthoringContextResult),
        ToolSchema(name: "inspect_book", title: "Inspect book",
                   description: "Read saved spreads, cover, sources (photos with pixel width and height) or parameters, see photos that are not placed, or measure layout elements (photo boxes with ppi). Returns the revision for checks and commands.",
                   isReadOnly: true, arguments: .inspectBook, result: .inspectBookResult),
        ToolSchema(name: "check_book", title: "Check book", description: "Check content or the exterior cover without saving. Supports previews, type checks, drafts and synthetic fixtures.",
                   isReadOnly: true, arguments: .checkBook, result: .checkBookResult),
        ToolSchema(name: "apply_book_changes", title: "Apply changes", description: "Save commands atomically as one Undo step. See get_authoring_context with docs: [\"project-commands\"] for examples.",
                   isReadOnly: false, arguments: .applyBookChanges, result: .applyBookChangesResult),
        ToolSchema(name: "list_book_checkpoints", title: "List book checkpoints",
                   description: "List the book history, newest first: a checkpoint per committed save, with what it changed. Look up a lost reply by idempotencyKey after reopening.",
                   isReadOnly: true, arguments: .listBookCheckpoints, result: .listBookCheckpointsResult),
        ToolSchema(name: "rebuild_dependencies", title: "Rebuild template dependencies",
                   description: "Install the npm packages listed in template/package.json outside the book, in a cache ImageFlow manages, and bundle the ones the template imports into template/vendor/, which is all the book renders. Call it after changing template/package.json or adding a package import; never run npm install in template/. A long install answers state \"installing\": call again until it is \"ready\", then check_book.",
                   isReadOnly: false, arguments: .object(["project": .project]), result: .rebuildDependenciesResult),
        ToolSchema(name: "list_library_templates", title: "List library templates", description: "List built-in and imported templates. Compare their hashes with a book's templateIdentity.",
                   isReadOnly: true, arguments: .object([:]), result: .listLibraryTemplatesResult),
        ToolSchema(name: "read_library_template", title: "Read library template",
                   description: "List a library template's files, or read one, such as a newer starter's, to port its changes into a book's fork. With project, says which files differ from the book's template/.",
                   isReadOnly: true, arguments: .readLibraryTemplate, result: .readLibraryTemplateResult),
        ToolSchema(name: "save_template_to_library", title: "Save template to library",
                   description: "Validate a book's template/ folder and save it into the template library, so New Book offers it. Raise version for a changed template. A conflict result names the entry it would replace; pass its hash as replaceHash only when the user wants it replaced.",
                   isReadOnly: false, arguments: .saveTemplateToLibrary, result: .saveTemplateToLibraryResult),
        ToolSchema(name: "import_sources", title: "Import sources",
                   description: "Register files you copied into the book's inbox/ folder as photos, Markdown texts or files, and return their source IDs for assign_source or file parameters.",
                   isReadOnly: false, arguments: .importSources, result: .importSourcesResult),
        ToolSchema(name: "rename_source", title: "Rename source",
                   description: "Rename a stored text or file, as Rename… in Assets does. Its ID and assignments stay. Photos are named by title (set_photo_metadata). Not undoable.",
                   isReadOnly: false, arguments: .renameSource, result: .renameSourceResult),
        ToolSchema(name: "resolve_sync_conflicts", title: "Resolve sync conflicts", description: "Inspect (dryRun: true) or resolve sync conflicts on a diverged book with 3-way merge.",
                   isReadOnly: false, arguments: .resolveSyncConflicts, result: .resolveSyncConflictsResult),
    ]
}

/// How much one call may ask for. Agents are told these in the schemas, and some again with the authoring context.
public enum ContractLimits {
    public static let previewEdge = 1600, sheetPhotos = 48, contactSheetSpreads = 12
    public static let fixtureLayouts = 24, fixtureFormats = 4, fixturePreviews = 12
}

// MARK: Arguments

extension AgentSchema {
    private static let maxPreviewEdge = Double(ContractLimits.previewEdge)

    fileprivate static let project = string.length(1...128).says("Book handle from list_books.")
    private static let hash = string.matching("^[a-f0-9]{64}$", "Expected a SHA-256 input revision.")
    private static let expectedRevision = hash.says("The revision returned by the latest inspect, check or context call. The call fails with REVISION_CONFLICT when the book changed since.")
    private static let idempotencyKey = string.matching("^[a-zA-Z0-9_-]{1,128}$", "Use a unique key with letters, digits, underscores or hyphens.")
        .says("A new unique key for each intended change. Retrying with the same key and request returns the original result instead of applying it again.")
    /// Of the three tools that edit a book. A book of an older format is converted only when its user says so.
    private static let convert = oneOf("in-place", "keep-copy").type("Convert").optional
        .says("The user's answer to CONVERSION_REQUIRED: save the book in the new format, or keep a copy for ImageFlow 1.1 first. Never decide it yourself.")
    private static func path(in folders: String...) -> AgentSchema {
        string.length(1...512).checked(.relativePath(folders), "Use a path relative to the book folder, inside " + folders.joined(separator: " or ") + ".")
    }
    private static let short = string.length(1...256)
    static let pageSide = oneOf("left", "right").type("PageSide")
    private static let imageFormat = oneOf("png", "jpeg").type("ImageFormat")
    static let previewBounds = oneOf("trim", "bleed").type("PreviewBounds")

    /// The reference topics: docs/template-api/topics.json, in its order (`testEveryArgumentIsDescribedAndTheListStaysSmall`).
    static let topics = ["authoring-workflow", "project-commands", "package", "declaration", "page-layouts", "parameters", "list-parameters", "boxes-and-elements", "print-formats", "template-library",
                         "switching-layouts", "layout-families", "dependencies", "render-function", "rendered-images", "svg-maps", "click-to-edit", "anchors-and-index", "editing-ui", "element-editors",
                         "document-editors", "editing-on-the-page", "file-parameters", "template-findings", "geometry", "platform-components", "css-contract", "validation", "stored-data", "compatibility",
                         "inline-text", "formatted-text"]

    fileprivate static let getAuthoringContext = object([
        "project": project,
        "docs": array(oneOf(topics)).length(...12).optional.says("Template API reference topics to return in full, by ID from topics. Start with authoring-workflow."),
        "includeExamples": union(["bool": boolean, "list": array(string.matching("^[a-z0-9-]{1,64}$")).length(1...12)]).optional
            .says("Example sources to include. Pass names from examples, or true for all."),
        "includeSource": array(path(in: "template", "texts").says("A path from templateFiles, or a Markdown file under texts/.")).length(...8).optional
            .says("Template or Markdown files to return, up to 32,000 characters each."),
        "includeTemplate": boolean.optional.says("With docs, includeExamples or includeSource, also return declarations, files, topics and capabilities."),
    ])

    private static let moment = string.matching(#"^\d{4}(-\d\d(-\d\d(T\d\d(:\d\d(:\d\d)?)?)?)?)?$"#, "Use a date or time such as 2026-07-12T13:30.").shared
    private static let captured = object([
        "from": moment.optional.says("Earliest, such as 2026-07-12 or 2026-07-12T13:30."),
        "to": moment.optional.says("Latest, inclusive: a date covers its whole day."),
    ]).rule(.someEnd, "Give from, to or both.")
    private static let photoSheet = object([
        "columns": integer.within(1...8).standard(.number(6)).says("Photos per row."),
        "maxEdge": integer.within(400...maxPreviewEdge).standard(.number(maxPreviewEdge)).says("Longest image edge in pixels."),
        "format": imageFormat.standard(.text("jpeg")).says("Image encoding."),
    ])
    fileprivate static let inspectBook = object([
        "project": project,
        "view": oneOf("summary", "spreads", "cover", "sources", "parameters", "elements")
            .says("summary: book details and the spread count, without the spreads. spreads and cover: saved layout state; split sheets give restoreDefinition, not definition. sources: registry, usage and counts per kind. parameters: saved values and declarations. elements: bounds, typography and edit paths."),
        "offset": integer.within(0...).standard(.number(0)).says("Index of the first item to return, for paging."),
        "limit": integer.within(1...100).optional.says("Number of items to return, by default 30, or every named photo. Continue from nextOffset."),
        "spread": short.optional.says("Spread ID or its unique start (6+ characters), for element measurements or to filter spreads and parameters."),
        "cover": onlyTrue.optional.says("Elements view only: measure the exterior cover."),
        "page": pageSide.optional.says("Elements view only: facing page of a split sheet."),
        "box": short.optional.says("Elements view only: measure just this box."),
        "element": short.optional.says("Elements view only: measure just this element."),
        "kind": oneOf("photo", "text", "file").optional.says("Sources view only: list just photos, texts or files. The counts per kind are always returned."),
        "photos": array(short).length(1...ContractLimits.sheetPhotos).optional.says("Sources view: just these photos, in order."),
        "unplaced": onlyTrue.optional.says("Sources view: just photos no page or cover shows, by capture time."),
        "captured": captured.optional.says("Sources view: just photos taken in this camera-local time range, by capture time."),
        "sheet": photoSheet.optional.says("Sources view: also an image of the listed photos, uncropped, with ID and capture time. At most " + String(ContractLimits.sheetPhotos) + "."),
    ]).rule(.inspectBook)

    // What the picture of a page shows and what is measured on it, as the page reads them too (src/preview.ts, src/inspection.ts).
    private static let owner = identifier.checked(.maxUnits(256))
    private static let padding = number.within(0...20).standard(.number(2)).says("Margin around the box or element, in millimetres.").shared
    private static let previewSpread = spreadReference.says("Spread ID or its unique start (6+ characters), or a $ref of the draft.").shared
    private static let facingPage = pageSide.optional.says("Facing page of a split sheet.")
    private static let previewTarget = union([
        "spread": object(["spread": previewSpread, "side": oneOf("left", "right", "page").optional
            .says("One page of a facing spread (left, right), or page in a format without facing pages. Omit for the whole spread."),
            "page": pageSide.optional.says("The same as side: left or right.")]).rule(.sideOrPage, "Name the page with page or side, not both.").says("A spread or one of its pages."),
        "page": object(["page": integer.checked(.above(0)).says("Page number as printed in the book.")]).says("The spread that holds this page. Requires expectedRevision."),
        "cover": object(["cover": onlyTrue, "box": owner.optional.says("Cover box ID."), "element": owner.optional.says("Cover element ID."), "paddingMm": padding.optional])
            .rule(.boxOrElement, "Choose either a cover box or a cover element.").says("The exterior cover. Name a box or element for a close-up."),
        "box": object(["spread": previewSpread, "page": facingPage, "box": owner.says("Box ID."), "paddingMm": padding]).says("A close-up of one box."),
        "element": object(["spread": previewSpread, "page": facingPage, "element": owner.says("Element ID."), "paddingMm": padding]).says("A close-up of one element."),
        "picker": object(["spread": previewSpread, "page": facingPage, "picker": onlyTrue,
            "family": owner.optional.says("Layout family; by default the shown layout's."), "current": owner.optional.says("Variant to show as chosen; by default the saved layout."),
            "choose": string.length(1...200).optional.says("Click the picker control with this label and report the variant chosen.")])
            .says("A layout family's picker, as the settings show it. Nothing is saved."),
        "contactSheet": object(["spreads": array(previewSpread).length(1...ContractLimits.contactSheetSpreads).says("Up to 12 spreads, in order."), "columns": integer.within(1...4).standard(.number(3)).says("Spreads per row.")])
            .says("A labelled contact sheet of several spreads."),
    ])
    /// What is said of a target that is none of them.
    static let previewTargets = "Use {spread} for a spread, {spread, page: \"left\"} or \"right\" for one page, {page} with a positive page number and expectedRevision, {cover: true} for a cover, {spread, box} or {cover: true, box} for a close-up (also accepts element), {spreads: [...]} for a contact sheet, or {spread, picker: true} for a layout family's picker."
    private static let preview = object([
        "target": previewTarget.says("Spread, page, cover, close-up, picker or contact sheet."),
        "bounds": previewBounds.standard(.text("trim")).says("Crop to the trimmed page, or include the bleed."),
        "maxEdge": integer.within(1...maxPreviewEdge).standard(.number(1000)).says("Longest image edge in pixels. Contact sheets need at least 128."),
        "format": imageFormat.standard(.text("png")).says("Image encoding. JPEG is smaller for photo-heavy spreads."),
        "guides": boolean.standard(.bool(false)).says("Draw trim (magenta) and safe-area (cyan, dashed) guides over the artwork."),
        "labels": boolean.standard(.bool(false)).says("Outline every box and element and label it with its ID."),
    ]).rule(.contactSheetEdge, "Contact sheets require maxEdge of at least 128 pixels.")
    private static let inspection = object([
        "spread": spreadReference.optional.says("Spread to measure: ID or its unique start (6+ characters), or a $ref of the draft."),
        "cover": onlyTrue.optional.says("Measure the cover. Omit spread and page."),
        "page": pageSide.optional.says("Restrict measurements to one facing page of a split sheet."),
        "box": owner.optional.says("Measure just this box."), "element": owner.optional.says("Measure just this element."),
        "offset": integer.within(0...).standard(.number(0)).says("Index of the first item to return, for paging."),
        "limit": integer.within(1...100).standard(.number(30)).says("Number of items to return. Continue from nextOffset."),
    ]).rule(.boxOrElement, "Choose either a box or an element.").rule(.address, "Choose a spread or the cover.")

    /// The synthetic contents a layout can be tried with.
    static let fixtureCases = ["typical", "long-text", "empty", "portrait-photos", "malformed-files", "alternate-files"]
    private static let fixtureID = identifier.checked(.maxUnits(128), "Identifiers must be at most 128 characters.")
    private static let fixtureCase = oneOf(fixtureCases).type("FixtureCase").shared
    private static let fixtureValues = record(either(string.length(...1000), number, boolean), key: fixtureID).shared
    private static let fixtures = object([
        "layouts": array(fixtureID).length(1...ContractLimits.fixtureLayouts).optional.says("Layout IDs to test, including layouts the book does not use yet. Defaults to every declared layout (at most 24)."),
        "formats": union(["all": constant("all"), "list": array(fixtureID).length(1...ContractLimits.fixtureFormats)]).optional
            .says("Print format IDs to test (at most four per check), or \"all\" for the first four declared formats. Defaults to the book's current format."),
        "cases": array(fixtureCase).length(1...fixtureCases.count).optional.says("Synthetic content cases. Defaults to every case that applies to each layout."),
        "params": fixtureValues.optional.says("Values of layout, box and element settings by name, such as { \"photoEdge\": \"bleed\" }. Without layouts, tests the layouts that have one."),
        "document": fixtureValues.optional.says("Document settings to use instead of the saved ones."),
        "cover": object([
            "layout": fixtureID.says("Cover layout ID."), "pages": integer.within(0...).says("Interior page count to size the cover against."),
            "format": fixtureID.optional.says("Cover-enabled format ID. Defaults to the active format."),
        ]).optional.says("Check a cover layout with synthetic content."),
        "preview": object([
            "printFormat": fixtureID.optional.says("Format whose fixtures appear in the image. Defaults to the first tested format."),
            "cells": array(object(["layout": fixtureID.says("Layout ID."), "case": fixtureCase.says("Fixture case.")])).length(1...ContractLimits.fixturePreviews).optional
                .says("Fixtures to show, in order. Defaults to the first 12 tested fixtures of that format."),
            "columns": integer.within(1...4).standard(.number(3)).says("Fixtures per row."),
            "bounds": previewBounds.standard(.text("trim")).says("Crop to the trimmed page, or include the bleed."),
            "maxEdge": integer.within(128...1600).standard(.number(1200)).says("Longest image edge in pixels."),
            "format": imageFormat.standard(.text("png")).says("Image encoding."),
            "guides": boolean.standard(.bool(false)).says("Draw trim and safe-area guides."),
            "labels": boolean.standard(.bool(false)).says("Outline and label every box and element."),
        ]).optional.says("Return a labelled contact sheet of synthetic fixtures. It never shows the saved book."),
    ]).rule(.coverFixture, "A cover fixture uses cover and cases. Interior layouts, formats and contact sheet previews are separate requests.")

    fileprivate static let checkBook = object([
        "project": project,
        "cover": onlyTrue.optional.says("Check the exterior cover."),
        "includeTemplate": boolean.optional.says("Include full template declarations and render summary."),
        "include": array(oneOf("units", "flow", "anchors", "occurrences")).length(...4).optional
            .says("Render lists to return for the whole book, not just the addressed spreads; occurrences: every place of a finding."),
        "expectedRevision": hash.optional
            .says("Required for drafts and page-number previews. A changed book fails with REVISION_CONFLICT; a draft without a page-number preview is planned at the current revision instead (revisionMoved)."),
        "preview": preview.optional.says("Render artwork of a page, spread, cover, box, element, contact sheet or layout-family picker."),
        "inspect": inspection.optional.says("Measure boxes and elements of one cover or spread. Photo boxes include print: original pixels and effective ppi, measured or estimated."),
        "typescript": boolean.optional.says("Check template types against the installed runtime."),
        "draft": object([
            "operations": commandBatch.optional.says("Preview and inspect can address inserted spreads by $ref."),
            "template": path(in: "inbox").optional.says("Folder of changed and new template/ files, such as inbox/draft."),
        ]).rule(.someDraft, "Give operations, template or both.").optional.says("Render unsaved commands or template files."),
        "fixtures": fixtures.optional.says("Render layouts with synthetic content per format and report coverage."),
    ]).rule(.checkBook)

    fileprivate static let applyBookChanges = object([
        "project": project, "expectedRevision": expectedRevision, "idempotencyKey": idempotencyKey,
        "label": string.checked(.trim).length(1...120).says("Name of the change in the Undo menu, such as \"Add chapter spreads\"."),
        "operations": commandBatch,
        "dryRun": boolean.standard(.bool(false)).says("Validate and report the changes without saving them."),
        "convert": convert,
    ])
    fileprivate static let listBookCheckpoints = object([
        "project": project,
        "idempotencyKey": string.matching("^[a-zA-Z0-9_-]{1,128}$").optional.says("Only checkpoints committed with this key, such as a request whose reply was lost."),
        "cursor": uuid.optional.says("nextCursor from the previous page."),
        "limit": integer.within(1...100).standard(.number(20)).says("Number of checkpoints to return, newest first."),
        "include": array(oneOf("changes")).length(...1).optional
            .says("changes: each agent checkpoint's full lists of changes, affected spreads, references and sources, instead of their counts."),
    ])
    fileprivate static let readLibraryTemplate = object([
        "template": string.matching("^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$").says("Template ID from list_library_templates."),
        "path": string.length(1...512).optional.says("A text file from the file list, such as index.tsx. Without it, lists the files."),
        "project": string.length(1...128).optional.says("Compare the file list with this book's template/."),
    ])
    fileprivate static let saveTemplateToLibrary = object([
        "project": project,
        "replaceHash": string.matching("^[a-f0-9]{64}$", "Expected a template hash from list_library_templates.").optional
            .says("Hash of the library entry with the same ID that this save may replace, from list_library_templates or a conflict result. Needed to replace a built-in template, the same version with other files, or a later version."),
    ])
    /// One object, not a union by kind: clients that show only top-level properties would show none.
    fileprivate static let importSources = object([
        "project": project, "expectedRevision": expectedRevision, "idempotencyKey": idempotencyKey,
        "paths": array(path(in: "inbox").says("A file you copied into the book, such as inbox/IMG_0042.jpg.")).length(1...20)
            .says("Up to 20 files inside the book's inbox/ folder, at most 100 MB together. Each must match kind."),
        "kind": sourceKind.says("photo: .jpg, .jpeg, .png, .webp, .avif, and .heic, .heif where this Mac decodes them. markdown: .md texts. file: for file parameters, such as GPX tracks."),
        "accept": array(string.matching(#"^\.[a-z0-9]{1,10}$"#).says("A lower-case extension with its dot, such as .gpx.")).length(1...20)
            .says("Required with kind file: the extensions the file parameter accepts, matching its accept option.").optional,
        "convert": convert,
    ]).rule(.importSources)
    fileprivate static let renameSource = object([
        "project": project, "expectedRevision": expectedRevision, "idempotencyKey": idempotencyKey,
        "source": short.says("ID of a text or file stored in the book, not linked."),
        "name": string.checked(.trim).length(1...200).says("New file name. The extension is kept."),
        "convert": convert,
    ])
    fileprivate static let resolveSyncConflicts = object([
        "project": project,
        "defaultSide": syncSide.standard(.text("remote")).says("Side for conflicts not in choices. Defaults to remote."),
        "choices": record(syncSide, key: short).optional.says("Per-conflict side by conflict id from dryRun or sync.conflicts."),
        "keepBackup": boolean.optional.says("Save a conflict copy first. Defaults to true for file conflicts."),
        "dryRun": boolean.standard(.bool(false)).says("Inspect conflicts without changing the book or pushing."),
    ])
    static let sourceKind = oneOf("photo", "markdown", "file").type("SourceKind")
    static let syncSide = oneOf("local", "remote").type("SyncSide")
}
