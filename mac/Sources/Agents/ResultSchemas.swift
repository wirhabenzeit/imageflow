import ImageFlowBookCore

/// What the tools answer. Objects are open: a later version may add fields, but never removes or retypes one that is declared here. An answer that failed
/// (`isError`) has none of these shapes: it is `{ state: 'error', error: { code, message, … } }` (docs/mcp.md). A check that found problems did not fail: its state is
/// `error` and its diagnostics say why.
extension AgentSchema {
    private static let revision = string.matching("^[a-f0-9]{64}$").nullable
        .says("SHA-256 of the book inputs this result describes, or null when they could not be captured. Pass it as expectedRevision.")
    private static let history = open([
        "undo": string.optional.says("Name of the step Undo would revert."), "redo": string.optional.says("Name of the step Redo would apply."),
    ]).type("History").says("The app's shared Undo history after this call.")

    /// `occurrences`, the places of a finding that is one problem in many, is described in docs/mcp.md only: this schema is part of most results, and the list of tools has to
    /// stay small (`testEveryArgumentIsDescribedAndTheListStaysSmall`).
    private static let diagnostic = open([
        "code": string.says("Stable diagnostic code."),
        "stage": oneOf("project", "template", "render", "preview"),
        "severity": oneOf("error", "warning"),
        "message": string,
        "location": open([
            "path": string.optional.says("Project-relative file."),
            "line": number.optional, "column": number.optional,
            "spread": string.optional, "cover": onlyTrue.optional, "page": pageSide.optional, "box": string.optional, "element": string.optional,
            "source": string.optional.says("Source ID."),
            "parameter": string.optional,
            "where": string.optional.says("Readable location."),
            "declaration": string.optional.says("Path inside the template declaration."),
        ]).optional,
        "details": record(either(string, number)).optional.says("Measured and allowed values."),
        "suggestion": string.optional,
    ]).type("Diagnostic")
    private static let checkOutcome = oneOf("passed", "failed", "not-run").type("CheckOutcome"), renderOutcome = oneOf("completed", "failed", "not-run").type("RenderOutcome")
    private static let checks = open([
        "bundle": checkOutcome, "declarations": checkOutcome, "layout": renderOutcome, "typescript": checkOutcome, "fixtures": renderOutcome, "print": oneOf("not-run"),
    ]).type("Checks").says("Which checks ran and how they ended. not-run means the check gives no answer, not that it passed.")
    private static let report: Fields = ["revision": revision, "diagnostics": array(diagnostic), "checks": checks]
    private static let templateIdentity = open([
        "saved": open(["id": string, "version": string, "hash": string.optional]).nullable.says("Template identity saved in project.json when the book was made or its template last updated."),
        "current": open(["id": string.nullable, "version": string.nullable, "hash": string.nullable, "basedOn": open(["id": string, "version": string]).optional])
            .says("Identity declared by the template files now, and the library hash of those files."),
        "matchesSavedHash": boolean.nullable.says("Whether the template files are unchanged since the book was made; null when either hash is unknown."),
        "notice": string.optional.says("What a mismatch means."),
    ]).type("TemplateIdentity")

    // MARK: Pictures

    private static let pixels = number.says("Pixels.")
    private static let mimeType = oneOf("image/png", "image/jpeg").type("MimeType").says("The image itself is the image content block of this result.").shared
    private static let size: Fields = ["width": pixels, "height": pixels, "widthMm": number, "heightMm": number, "bounds": previewBounds]
    private static let detail = open(["box": string.optional, "element": string.optional, "xMm": number, "yMm": number]).type("Detail").optional
        .says("Close-up crop, in millimetres from the sheet's outer bleed corner.").shared
    private static let overlays: Fields = ["guides": onlyTrue.optional, "labels": onlyTrue.optional]
    private static let pageImage: Fields = size + [
        "spread": string, "side": oneOf("left", "right", "spread", "page").type("PrintSide"),
        "page": open(["left": number.optional, "right": number.optional, "number": number.optional]).type("PageNumbers").shared, "detail": detail,
    ] + overlays
    private static let imageFlags: Fields = [
        "mimeType": mimeType,
        "draft": onlyTrue.optional.says("Shows an unsaved draft.").shared,
        "fixture": onlyTrue.optional.says("The image shows synthetic fixtures, never the saved book.").shared,
    ]
    private static let image = union([
        "page": open(pageImage + imageFlags),
        "cover": open(["cover": onlyTrue, "interiorPages": number, "previewPages": number.optional] + size + ["detail": detail] + overlays + imageFlags),
        "contactSheet": open([
            "kind": constant("contact-sheet"), "width": number, "height": number, "bounds": previewBounds, "columns": number,
            "banner": open(["text": string, "height": number]).optional,
        ] + overlays + ["cells": array(open(pageImage + ["x": number, "y": number, "label": string]))] + imageFlags),
        "picker": open([
            "kind": constant("picker"), "width": number, "height": number, "spread": string, "page": pageSide.optional,
            "family": string, "picker": oneOf("choice", "choices", "component"),
            "variants": array(open(["id": string, "label": string, "variant": record(either(string, number, boolean))])),
            "current": string.says("The variant shown as chosen."), "chosen": string.optional.says("The variant the choose click picked."),
            "notices": array(string).optional,
        ] + imageFlags),
    ]).says("Metadata of the returned image.")
    /// Its cells also have rectangles in pixels (x, y, width, height), as docs/mcp.md says.
    private static let photoSheetImage = open([
        "kind": constant("photo-sheet"), "width": number, "height": number, "mimeType": mimeType,
        "cells": array(open(["photo": string, "missing": string.optional])),
    ])

    // MARK: Changes

    private static let state = oneOf("ready", "error").type("State")
    private static let superseded = open(["revision": string]).type("Superseded").optional.says("Saved again during the check; this is the revision now.")
    private static let checkedRevision = string.optional.says("The revision of diagnostics and checks, when it is an earlier one.")
    private static let changes: Fields = [
        "changes": array(string).optional.says("One line per change, as shown in Undo."),
        "unchanged": array(string).optional,
        "affectedSpreads": array(string).optional.says("Spreads inserted, removed, moved or changed, in book order."),
        "affectedSpreadCount": number.optional.says("Instead of affectedSpreads when a change affects every spread of a book with more than 12."),
        "renumbered": string.optional.says("Spreads that only moved pages, e.g. \"41 spreads, now pages 5–86\"."),
        "affectedCover": onlyTrue.optional,
        "references": record(string).optional.says("Spread IDs created for $alias batch references."),
        "reflow": boolean.optional.says("Whether text may reflow on other spreads."),
    ]
    private static let revisionMoved = open(["expectedRevision": string, "revision": string]).type("RevisionMoved").optional
        .says("The book changed after expectedRevision; planned at revision instead.")
    private static let committed = union(["bool": boolean, "pending": constant("pending")]).type("Committed")
    private static let checkpoint: Fields = [
        "checkpointId": string.nullable.optional.says("The book history checkpoint of this commit, or null when nothing changed."),
        "requestFingerprint": string.optional,
    ]
    private static let templateSource = oneOf("built-in", "imported").type("TemplateSource")
    private static let templateVersion = open(["id": string, "version": string, "hash": string, "source": templateSource]).type("TemplateVersion").shared

    // MARK: Tools

    static let listBooksResult = open([
        "projects": array(open([
            "project": string.says("Handle for the other tools. It expires when the book closes or reopens."),
            "title": string, "folder": string, "writable": boolean, "revision": revision, "history": history,
        ])),
        "scope": string.optional, "notice": string.optional,
    ])
    static let getAuthoringContextResult = open([
        "project": string, "root": string.says("The book folder."), "guide": string,
        "revision": revision.optional, "diagnostics": array(diagnostic).optional, "checks": checks.optional, "checkedRevision": checkedRevision,
        "template": open([:]).optional.says("Parsed template declarations: the active format, every format in full (printFormats), parameters, layouts with their boxes and elements, layout families and opening spreads."),
        "templateIdentity": templateIdentity.optional, "notice": string.optional,
        "sources": record(open(["text": string, "sha256": string, "truncated": boolean])).optional.says("Requested includeSource files."),
        "templateFiles": array(string).optional
            .says("Files under template/. Generated folders are listed once, ending in /. Like template, topics and capabilities, left out when only docs, examples or sources were requested."),
        "topics": array(open(["id": string, "title": string, "summary": string, "bytes": number])).optional
            .says("Table of contents of the template API reference. Request topics with docs."),
        "docs": record(string).optional.says("Requested reference topics as Markdown, by topic ID."),
        "examples": array(open(["name": string, "description": string, "source": string.optional])).says("Shipped example templates. Requested ones include their source."),
        "capabilities": open([:]).optional,
    ])
    static let inspectBookResult = open(["project": string] + report + [
        "superseded": superseded, "checkedRevision": checkedRevision,
        "activeEditor": object(["label": string.length(1...200), "spread": string.length(...256).optional, "page": pageSide.optional, "field": string.length(...500).optional]).optional
            .says("Editor open in ImageFlow at the time of summary inspection, with its saved field address when available."),
        "templateIdentity": templateIdentity.optional,
        "cover": open([:]).optional.says("Cover availability, saved artwork and resolved geometry for the active format."),
        "items": array(open([:])).optional, "total": number.optional, "nextOffset": number.nullable.optional,
        "image": photoSheetImage.optional,
    ])
    static let checkBookResult = open(["state": state.says("error: the book could not be rendered, for the reasons in diagnostics. The call itself succeeded.")] + report + [
        "superseded": superseded,
        "image": image.optional,
        "typecheck": open(["files": array(string), "totalDiagnostics": number, "truncated": boolean, "elapsedMs": number]).optional,
        "draft": open(["applied": boolean, "committed": constant(.bool(false))] + changes + [
            "template": open(["folder": string, "replaced": array(string), "added": array(string)]).optional,
        ]).optional.says("For a draft check."),
        "fixtures": open([:]).optional.says("Fixture coverage matrix and findings, present when fixtures were requested."),
        "revisionMoved": revisionMoved, "notice": string.optional,
    ])
    static let applyBookChangesResult = open([
        "state": state, "revision": revision,
        "committed": committed.says("Whether the batch was saved: false for a dry run."),
        "dryRun": boolean.optional,
    ] + changes + [
        "revisionMoved": revisionMoved,
        "replayed": onlyTrue.optional.says("This idempotencyKey was already applied; this is the original result."),
    ] + checkpoint + ["history": history.optional, "notice": string.optional])
    static let listBookCheckpointsResult = open([
        "project": string,
        "checkpoints": array(open([
            "checkpointId": string, "time": string, "origin": oneOf("app", "mcp"), "label": string,
            "changed": array(string).says("Manifests, and files a sync pull wrote."),
            "changedOutsideBefore": array(string).optional.says("Manifests changed outside ImageFlow since the previous checkpoint."),
            "mcp": open(["tool": string, "idempotencyKey": string, "requestFingerprint": string, "session": string]).optional,
        ])).says("Newest first."),
        "nextCursor": string.nullable,
        "retained": number.optional, "oldest": string.nullable.optional, "unreadable": number.optional,
        "changedOutsideSinceLatest": array(string).says("Manifests on disk that differ from the newest checkpoint."),
    ])
    static let rebuildDependenciesResult = open([
        "state": oneOf("ready", "installing").says("\"installing\" while npm is still installing; call again to wait for it."),
        "project": string,
        "packages": record(string).optional.says("Packages and versions in the new saved bundle."),
        "imports": array(string).optional.says("The package imports the new bundle provides."),
        "untyped": array(string).optional.says("Imports without type declarations; add their @types packages and rebuild."),
        "reused": boolean.optional.says("npm did not run: an earlier install of the same package.json and lockfile was reused. The bundle is rebuilt either way, from the current sources of linked `file:` packages too."),
        "lockfileUpdated": boolean.optional.says("npm updated template/package-lock.json."),
        "leftoverNodeModules": boolean.optional.says("template/node_modules exists. The book does not use it; ask the user before deleting it."),
        "notice": string.optional,
    ])
    static let listLibraryTemplatesResult = open(["templates": array(open([
        "id": string, "version": string, "label": string, "description": string.optional,
        "source": templateSource, "replacesBuiltIn": boolean.optional,
        "hash": string.says("As in templateIdentity."), "importedAt": string.optional,
        "formats": array(string), "layouts": array(string), "openingSpreads": number,
        "shape": oneOf("Square", "Landscape", "Portrait").optional,
        "packages": array(open(["name": string, "version": string, "license": string])).optional,
        "network": array(string).optional, "networkTrust": oneOf("built-in", "allowed").optional,
        "unavailable": string.optional.says("Why no book can be made from it."),
    ]))])
    static let readLibraryTemplateResult = open([
        "template": templateVersion,
        "files": array(open(["path": string, "files": number.optional.says("Files in a generated folder, listed once."), "status": oneOf("same", "changed", "library-only", "book-only").optional])).optional,
        "changelog": string.optional.says("The file that lists changes per version."),
        "path": string.optional, "text": string.optional, "truncated": boolean.optional, "sha256": string.optional,
    ])
    static let saveTemplateToLibraryResult = open([
        "status": oneOf("saved", "replaced", "unchanged", "conflict").says("conflict: nothing was saved; see reason and current."),
        "template": open(["id": string, "version": string, "label": string, "hash": string.optional]),
        "reason": oneOf("changed", "older", "built-in", "replaced-meanwhile").optional,
        "current": templateVersion.optional.says("The entry a conflict would replace."),
        "replaced": templateVersion.optional,
        "notice": string.optional,
    ])
    static let importSourcesResult = open([
        "state": state, "revision": revision, "committed": committed,
        "sources": array(open(["id": string, "path": string, "kind": sourceKind])).optional.says("Registered source IDs, in the order of paths."),
        "replayed": onlyTrue.optional,
    ] + checkpoint + ["history": history.optional, "notice": string.optional])
    static let renameSourceResult = open([
        "state": state, "revision": revision, "committed": committed,
        "source": open(["id": string, "kind": oneOf("markdown", "file"), "path": string]).optional,
        "replayed": onlyTrue.optional,
    ] + checkpoint + ["notice": string.optional])
    static let resolveSyncConflictsResult = open([
        "project": string,
        "action": oneOf("preview", "merged", "in-sync", "fast-forward", "push", "diverged", "deferred"),
        "dryRun": boolean, "revision": revision, "canMerge": boolean.optional,
        "conflicts": array(open([
            "id": string,
            "kind": oneOf("book-field", "book-param", "cover", "spread-order", "spread-delete-edit", "spread-field", "spread-param", "box", "box-param", "element-param",
                          "photo", "text-ref", "file-ref", "text-content", "file-content", "template-file"),
            "location": string, "label": string, "localSummary": string, "remoteSummary": string, "winner": syncSide,
        ])),
        "suggestBackup": boolean.optional, "remoteDate": string.optional, "conflictCopy": string.optional,
        "pushed": array(string).optional, "pulled": string.optional, "changed": boolean.optional,
        "history": history.optional,
        "notice": string,
    ])
}
