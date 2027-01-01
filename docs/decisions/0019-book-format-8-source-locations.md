# 0019: Book format 8: where a linked source is on this Mac is no part of the book

Status: accepted and implemented in the native app, 2026-12-30 (#804, part of #801), with the recommendations under [Open questions](#open-questions-for-the-maintainer); [Built differently](#built-differently) has what the code does otherwise. The web viewer and sync read it since #805. Ships together with [0020](0020-sync-format-3.md) (sync commit header version 3); neither is released alone. Builds on [0004](0004-document-packages.md) (document packages), [0005](0005-linked-sources.md) (linked sources), [0009](0009-page-templates.md) (book format gating), [0010](0010-sync-revisions-and-cloud-assets.md) (guardrails 2, 3 and 5, and the proposed provider-tagged locators), [0013](0013-apple-photos.md) (the Photos locator), [0015](0015-external-text-sources.md) (the mirror) and [0018](0018-native-app-swift-session.md) (the Swift session). It amends 0004, 0005, 0009, 0010 and 0013 in the points listed under [What changes in earlier records](#what-changes-in-earlier-records).

Decided on 2026-12-29 (#801) and taken as given here: nothing in the native app is shaped by an Electron choice; existing books and templates stay readable; a one-way format cut is accepted, so a book that 1.2 has saved is not opened by the Electron app (1.1 and earlier) and does not sync back to it.

## Problem

A linked photo is `{ "path": "/Users/anna/Export/DSC_0042.jpg", "linked": true }` in `photos.json`, and a linked text or parameter file is `{ "path": "/Users/…", "linked": true }` in `project.json` (`SourceLocator.linked(path:)`, `BookCore/Schema/SourceLocator.swift`; `linkedText` and `linkedFile` in `BookCore/Schema/BookSchema.swift`). A document that is copied, committed and synced therefore holds a path of one Mac. Everything below follows from that.

- **Sync rewrites the book in both directions.** `PortableManifests.portable` reduces each linked path to its file name on the way out, and `PortableManifests.adopted` puts this Mac's own path back on the way in, or `/imageflow-unlocated/<name>` for a source this Mac never located (`BookCore/Sync/PortableManifests.swift`). `SyncState.givesBack` has to simulate a Mac that has nothing of the book to check that a snapshot reads back (`BookCore/Sync/SyncState.swift`).
- **The revision has to look away.** `StateRevision.of` hashes a linked photo as `{ "linked": true }` and a linked text as `{ "linked": true, "dialect"? }`, so that two Macs agree (`BookCore/Sync/StateRevision.swift`). The merge does the same (`Merger.mergeSourceRefs`, `Merger.mergePhotos` in `BookCore/Merge/MergeSources.swift`).
- **Undo has to be told where files are.** A step of Undo holds the bytes of the manifests, paths included, so `SourcePlaces` (`Book/SourcePlaces.swift`) tracks sources that were located since, and every step is corrected by it.
- **The Photos locator has the same flaw in small.** `{ "photos": { "cloud", "local"?, "name"? } }` carries `local`, this Mac's `localIdentifier`, which "never syncs" ([0013](0013-apple-photos.md)): `SourceLocator.shared` drops it and `SourceLocator.adopted` puts this Mac's back.
- **An approval is a path compared with a path.** `SourceApprovals.allows` (`Pictures/SourceFiles.swift`) grants a linked source when `approvals.json` has the same path under `photo:<id>`, `markdown:<id>` or `file:<id>`. The app has no security-scoped bookmark for any source. The only bookmark it makes is a plain one for a recent book's folder (`RecentBooks.note`, `Library/RecentBooks.swift`). So the app cannot be sandboxed, and a book cannot be opened on an iPad, where a path means nothing between two launches.
- **A shared book discloses the account.** [0005](0005-linked-sources.md) had Save a Copy warn that linked locators "can disclose account names and folder layout".

[0010](0010-sync-revisions-and-cloud-assets.md) named this and proposed provider-tagged locators with the machine-specific part in local settings; it was deferred because the Electron app had to keep reading the book. That constraint is gone.

Two statements of #804 do not match the code and are corrected here:

- "Approvals are keyed by device and inode" is the Electron app's layout. In the native app `approvals.json` lies in the book's state folder, which is named by the book's `bookId` and bound to one folder by `home.json` (volume UUID, inode and birth time, `FolderIdentity` in `Book/BookHome.swift`; the rules are `BookClaim`, `Book/BookClaim.swift`). The store this record needs exists already.
- "Lightroom and Apple Photos entries already have no path and are the model" holds for Lightroom. The Photos entry has `local`, which moves out of the book with this cut as well.

## Decision

1. **A linked source's entry holds that it is linked and what its file was called. Nothing else.**
2. **Where it is on this Mac, and that the user allowed it, lives in the book's state folder on this Mac**, as a bookmark with the last known path beside it.
3. **One type, `FileBookmark`, makes and resolves bookmarks and brackets access. One store, `SourceLocations`, is the only code that knows where a linked source is.**
4. **The native app writes book format 8 and no other.** It reads formats 1 to 7 for good, into the same model in memory.
5. **On this Mac only an edit converts a book, and only after the user has decided.** Opening, looking at, checking, exporting and syncing an unchanged book convert nothing. The one other way a book becomes format 8 here is that it was converted on another Mac and arrives by sync ([0020](0020-sync-format-3.md), section 6).
6. **A named root is not part of this cut.**

The sections below give each with its reasons and the alternatives.

## 1. What an entry holds

### The three shapes

```jsonc
// photos.json
{
  "p1": { "path": "photos/p1-harbour.jpg", "caption": "Harbour" },          // in the book: unchanged
  "p2": { "linked": { "name": "DSC_0042.jpg" }, "caption": "Quay" },        // linked: new
  "p3": { "lightroom": { "catalog": "…", "uuid": "…", "name": "…" } },      // unchanged
  "p4": { "photos": { "cloud": "…", "name": "IMG_1204.HEIC" } }             // without "local"
}
// project.json
"texts": {
  "intro": "texts/intro.md",                                                // in the book: unchanged
  "notes": { "linked": { "name": "Harbour notes.md" }, "dialect": "obsidian" }
},
"files": {
  "route": { "linked": { "name": "day-3.gpx" } }
}
```

- `linked` is an object. Its one member this version knows is `name`, optional: the last part of the path the source was linked from, one line without separators and control characters, at most 255 UTF-16 code units, which is the rule `SourceLocator.name` already applies to Lightroom and Photos names. Members it does not know are kept (section 4).
- An entry has exactly one of `path`, `linked`, `lightroom`, `photos`. `path` is always relative and inside `photos/`, `texts/` or `files/`. An entry with both `path` and `linked`, an absolute `path`, or `linked: true` is not format 8 and is refused in a book that says it is.
- `dialect` stays on a text's reference, linked or not: it is book state on every Mac ([0015](0015-external-text-sources.md)).
- `photos.local` is gone from the book. This Mac's `localIdentifier` for a `cloud` identifier is a cache of a lookup and is kept with the other things this Mac knows (section 2).

### What `name` is, and is not

`name` is a label: what the book shows for a source that is not on this Mac ("DSC_0042.jpg, on another Mac"), and what **Locate Folder…** uses to choose which files of a folder to hash. It is not an identity and never a location: no file is read because its name matches ([0005](0005-linked-sources.md): "never by name alone").

A label is synced but is not what the user made. So it does not count in the book-state revision and never makes a merge conflict, exactly as the `name` of a Lightroom or Photos entry does not today (`SourceLocator.portable`). [0020](0020-sync-format-3.md) defines that. When a linked original is found under another file name (Locate, or a rename followed by its inode, [0005](0005-linked-sources.md) revision of 2026-12-03), `name` is updated in the book, without a step of Undo, as locating is today.

### Why no digest, size or kind in the entry

- **Kind** is where the entry stands: `photos.json`, `texts` or `files`. A parameter file's accepted extensions are part of the approval on this Mac, not of the book (`SourceGrant.accept`).
- **Digest.** The identity of a source in a book is its ID: "Locations do not become IDs" ([0005](0005-linked-sources.md)), and neither do contents. A linked original is re-exported in place and then has another digest while being the same source in every box that shows it. The digest is a fact about the original as one Mac last saw it. It already has its place and its rules: `assets-meta.json` for photos ([0010](0010-sync-revisions-and-cloud-assets.md), section 1: written outside the save journal, not an edit, resolved per asset in sync) and `mirror.json` for texts and files ([0015](0015-external-text-sources.md)). Both are in the package and in every snapshot. Putting a digest into the entry would make every Lightroom re-export an edit of the book, with a step of Undo to answer for and a sync conflict to have.
- **Size** identifies nothing that the digest does not, and is derived as well.

**A linked source whose digest is not known yet** ([0005](0005-linked-sources.md) computes a linked photo's digest in the background after opening) is therefore a complete entry. On the Mac that linked it, it is located and needs no digest. A push does not wait for it either; the fact follows when it is known, since a fact alone is something to push (`ObservedPhotos.areAhead`, `BookCore/Sync/SyncDecision.swift`). On another Mac the source is away. Until the fact arrives, Locate Folder… cannot match it (it compares digests) and passes it over; choosing the one file with **Locate…** works, because the user's choice of a file is the approval. A linked text or file has its digest as soon as it has been read once, which linking does.

### Alternatives rejected

- **Keep `path` and declare it advisory.** Every reader would still have to rewrite it for sync and distrust it for access. It is the present state.
- **`{ "linked": true, "name": "…" }`.** Flat, and nearer to formats 1 to 7. But a boolean has no room for what a later locator needs (a named root, section 3), and the other providers are already objects under their own key. One shape for all four.
- **A digest as the entry's identity** (`{ "linked": { "sha256": … } }`). See above; it also cannot be written at the moment of linking without hashing up to 50 MB per photo on the main path of an import.
- **A per-Mac section inside the book** (`"locations": { "<deviceId>": … }`). It keeps the paths in a synced, shared document, grows with every Mac, and [0010](0010-sync-revisions-and-cloud-assets.md) guardrail 4 already rules out anything keyed by a device ID, which Migration Assistant clones.

## 2. Where the location lives

### The store

`locations.json` in the book's state folder, beside `home.json` and `approvals.json` (`<books>/<bookId>/`, `BookClaim.url`):

```jsonc
{
  "version": 1,
  "sources": {
    "photo:p2":      { "bookmark": "<base64>", "path": "/Users/anna/Export/DSC_0042.jpg" },
    "markdown:notes": { "bookmark": "<base64>", "path": "/Users/anna/Vault/Harbour notes.md" },
    "file:route":     { "bookmark": "<base64>", "path": "/Users/anna/GPS/day-3.gpx", "accept": [".gpx"] }
  },
  "folders": [ { "bookmark": "<base64>", "path": "/Users/anna/Export" } ],
  "photos": { "p4": { "local": "9F2C…/L0/001" } }
}
```

- **`bookmark`** is what resolves the source: bookmark data made by `FileBookmark` (section 3) from the URL the user chose. It follows a file that is renamed or moved on its volume, which today needs a search by inode (`FileSource.renamed`).
- **`path`** is the last known path, for display ("was at …"), for Reveal, and as the fallback of an unsandboxed app (below). It is never compared with anything in the book, because the book has nothing to compare it with.
- **An entry is the approval.** A source with no entry is not approved on this Mac, whatever any file says. A manifest was never permission to read a file ([0005](0005-linked-sources.md)); now it cannot even name one.
- **`accept`** as today, for parameter files.
- **`folders`**: the folders the user chose with Locate Folder… for this book, the latest eight, the latest last, as the `folder:<path>` grants of `approvals.json` are today (`SourceGrant.adding`, `Book/BookImport.swift`), each now with a bookmark, so that a sandboxed app can search them again.
- **`unapproved`**: see [Built differently](#built-differently).
- **`photos`**: this Mac's `localIdentifier` per photo ID. A cache; when it is missing the provider looks the photo up by `cloud`, as it already does for a locator from another Mac.

`approvals.json` keeps what is not a source: `trust:book` and `network:<site>` (`TemplateTrust`, `Book/TemplateTrust.swift`). It is not changed by this record.

### Its key: the book's lineage and the one folder, both

The state folder is named by `bookId` and belongs to one folder, its home (`home.json`: path and `FolderIdentity`). That is the right key for locations and approvals, for the reasons `BookClaim` gives for sync and history: by `bookId` alone a copy would inherit the right to read the original's files; by folder identity alone a book would lose its locations with every restore. [0010](0010-sync-revisions-and-cloud-assets.md) guardrail 3 asked for exactly this split.

No new rule is needed for the cases. They are `BookClaim`'s, and `locations.json` goes where `approvals.json` goes today:

| What happens to the book | What the claim does (as today) | Its linked sources on this Mac |
| --- | --- | --- |
| **Duplicate**, **Save As** (`BookSession.copy`, `BookCopy.write`) | A new `bookId` and a state folder of its own, begun with what the user allowed this book | Located and approved, as in the original: the copy's state begins with `locations.json` too. A copy with all assets links nothing and gets none (`CopyChanges.isWhole`) |
| **A copy made in the Finder** | The folder has the original's `bookId` while the original is still there: it gets an id of its own and starts without the original's state (`BookNotice.newID`) | Away, to be located. Today such a copy shows "Locate to approve access" for each; the user's step is the same |
| **Moved or renamed on its volume** | Same folder identity: nothing changes | Unchanged. The bookmarks are of the sources, not relative to the book |
| **Moved to another volume** | Another identity. If the home is gone and the book is the same version (`BookHome.content`), it takes the state; if that cannot be told (the old disk is not connected, exFAT), the user is asked (`BookQuestion.moved`) | Kept once the state is taken; until an answer, a copy's: away |
| **Restored from a backup** to its place | Another identity; an older version than the state knows is asked about (`BookQuestion.restored`) | Kept after the answer "the same book" |
| **A whole Mac restored or migrated** | State folders arrive with the app's data; each book is found or asked about as above | Bookmarks may not resolve on the new system. Unsandboxed, the last known path is tried (below). Sandboxed, the user chooses the folder once (Locate Folder…) |
| **A second user account**, or a book in a shared folder | That account has no state for the book (`BookQuestion.unseen`) | Away. Each account has its own locations, and the book shows neither's |
| **Another Mac**, by sync, AirDrop or Git | No state there | Away, listed by `name`, located by digest (section 7) |

### When a bookmark does not resolve

A bookmark can be stale or fail (a volume reformatted, a system restored). Then:

- **Unsandboxed**, the app tries `path`. If a regular file is there, it is taken back as this source only if its content is what the book knows for this source: the digest in `assets-meta.json` or `mirror.json`. A new bookmark is made. A file with other content at the old path is not taken: it is offered as **Locate…** would offer it.
- **Sandboxed**, `path` cannot be read, and the source is away until the user locates it or a chosen folder.

In neither case does anything in the book change.

### An unconverted book

A book in format 1 to 7 that has not been converted still has its paths in its manifests and its grants in `approvals.json`. `SourceLocations` reads both and answers from them, read-only (section 3). If the user locates a source in such a book, the new location goes into `locations.json`, which is asked first. So **locating never writes a legacy book**, and never converts one.

### Alternatives rejected

- **A store keyed by folder identity** (the Electron app's `source-access/<key>.json`). Loses every location on a restore, and on a volume without stable inodes.
- **Keyed by `bookId` alone, app-wide.** A Finder copy, or a book made by hand with another book's `bookId`, would be allowed to read that book's originals.
- **Document-scoped bookmarks stored in the package.** They are meant to travel with a document and to be resolved by whoever has it. That is the opposite of an approval per Mac and per account, and it would put a location back into the book.
- **One store for all books** (a database in the app's settings). A book's locations have the life of its state: they are set aside, reclaimed and deleted with it by code that exists and is tested (`BookQuestionTests`, `BookHomeTests`).

## 3. One owner of bookmarks, and of linked paths

Two types, in a module that builds without AppKit ([0018](0018-native-app-swift-session.md), item 4; #816):

**`FileBookmark`** is a value: bookmark data and the last known path. It is the only place in the app that calls `URL.bookmarkData`, `URL(resolvingBookmarkData:)`, `startAccessingSecurityScopedResource` and `stopAccessingSecurityScopedResource`.

- `FileBookmark(_ url: URL, readOnly: Bool)` makes one from a URL the user chose (a panel, a drop, the document picker).
- `resolve() -> Resolved?` gives the URL, whether the data was stale, and a new `FileBookmark` when it was.
- `access<T>(_ body: (URL) throws -> T) -> T` resolves, starts access, runs `body` and stops access, on every path out. `open() -> FileAccess` gives a token that holds access until it is released, for what lasts: a folder watch, an export that reads many originals.
- **Unsandboxed, start and stop do nothing**, and bookmarks are made without security scope, as `RecentBooks` makes them today. Whether the process is sandboxed is asked once, of the process itself, not compiled in: the same build then works when the entitlement is added.
- `RecentBooks` uses it for a book's folder instead of calling Foundation itself. Under a sandbox a recent book needs scope as much as a source does.

**`SourceLocations`** is the store of section 2 for one open book. Nothing else in the app holds or reads the path of a linked source.

- `grant(_ url: URL, to key: SourceKey, accept: [String]?)`, `grant(folder:)`, `forget(_:)`: what the user did.
- `access(_ key: SourceKey, _ body: (URL) throws -> T)` and `open(_:)`: reading a source. They throw why not, in the cases `FileSource.find` has today (`missing`, `denied`, `unapproved`, `unreadable`).
- `place(of:) -> (path: String, isHere: Bool)?` for display, Reveal and `inspect_book`.
- For an unconverted book it is given the legacy paths and grants and answers from them where it has no entry of its own.

What changes hands: `FileSource.find` and `SourceApprovals` (`Pictures/SourceFiles.swift`), the readers in `Pictures/BookFileSources.swift` and `Book/LinkedText.swift`, `SourceSearch` (Locate Folder…), `FileRename`, the mirror, export and `PicturesForSync` reach a linked original through `SourceLocations`. A source in the book's own folder is not its business: that is a relative path inside a folder the app has anyway.

### What iPadOS needs of it

- **No path is a location.** A container's path changes between launches. `path` in the store is a label there, and the fallback of section 2 does not exist.
- **Access is always bracketed.** A URL from the document picker is security-scoped, and the scope must be started before the bookmark is made as well as before the file is read. `FileBookmark.init` and `access` do both; no caller can forget.
- **Read through file coordination** where the file belongs to a file provider (iCloud Drive, another app's container). `access` is the one place to add it.
- **A folder, not only a file.** A photo book links hundreds of files; granting them one by one is not possible on an iPad. `folders` with bookmarks is what makes Locate Folder… the way to give access there.
- The bookmark options differ by platform (security scope is asked for explicitly on macOS). Which options an iPadOS build passes, and whether a bookmark made there survives an app update, were not verified for this record; #816 settles them inside `FileBookmark` without touching its callers.

### A named root: deferred

[0010](0010-sync-revisions-and-cloud-assets.md) proposed a named `local-root`: the book says "`DSC_0042.jpg` in the root *Export*", and each Mac maps *Export* to a folder. It is not part of this cut.

- **It puts a location back into the book**: a path relative to a root is one Mac's folder layout, which every other Mac would have to share.
- **It widens trust** from the file the user chose to everything the book names under a folder ([0010](0010-sync-revisions-and-cloud-assets.md), section 5). [0005](0005-linked-sources.md) decided against exactly that on 2026-12-04: "a book cannot have this Mac read, mirror and sync a file of a chosen folder by naming where it is."
- **What it would give is mostly here.** Chosen folders are remembered per book and per Mac, and a source that is away is found in them by digest when a book opens and after a sync. Section 2 gives those folders bookmarks.
- **Nothing in format 8 is in its way.** `linked` is an object that keeps members it does not know. A root can be added as a member; a version that does not know it still finds the source by its own location or by digest.

## 4. The format

**Format 8** (`schemaVersion: 8`) is formats 1 to 7 with the entries of section 1. A reader of format 8 must understand, besides everything of formats 1 to 7 (page states and `split`, the cover, provider locators, turned and mirrored boxes, a text's `dialect`, photo sets):

- `linked` as an object, in `photos.json`, `texts` and `files`;
- that a `photos` locator has no `local`;
- that no `path` is absolute and none stands beside `linked`.

**Every book the native app saves is written as format 8**, a new book from its first save. The rule "a book is written in the lowest format that holds its data" ([0009](0009-page-templates.md): `bookFormatOf`, `withBookFormat`; `BookSchema.format(of:)`, `BookSchema.withFormat`) ends for the writer. It existed so that a book without page states still opened in a version from before them. That version is the Electron app, which no format 8 book opens in. `BookSchema.newestFormat` and `BookFormat.newest` become 8. The computation of a lowest format stays in one place, the reading and writing of sync version 2, which names a state by it ([0020](0020-sync-format-3.md)).

**Formats 1 to 7 are read for good, into the same model.** `BookSchema.load` gives the session the book in the shape of format 8 whatever was on disk, and beside it what the old entries held that the model has no place for:

```swift
struct LegacyLocations {            // empty for a book in format 8
    var paths: [SourceKey: String]  // the absolute path of each linked source
    var locals: [String: String]    // photo ID -> this Mac's Photos identifier
}
```

`SourceLocator.linked` carries a name, not a path, and no command, rule, merge or page code sees another shape. `LegacyLocations` is handed to `SourceLocations` and to nothing else. The format the book had on disk is kept by the session, because it decides whether a save is a conversion (section 5).

**The conversion of an entry** is a function of the entry alone, with no input from this Mac, the time or chance:

- `{ "path": P, "linked": true, …rest }` becomes `{ "linked": { "name": N }, …rest }`, where `N` is the last part of `P` by either separator, with each control character replaced by `-`, cut to 255 UTF-16 code units at a character boundary; an empty `N` is left out. `…rest` is every other member, known or not, in its order.
- `{ "photos": { "cloud", "local", "name" } }` loses `local`.
- `schemaVersion` becomes 8. Nothing else in the book changes.

Two Macs that convert the same book therefore write the same book. [0020](0020-sync-format-3.md) depends on that.

**Unknown fields are kept as before** ([0010](0010-sync-revisions-and-cloud-assets.md), guardrail 2). `readFields` in `BookSchema.swift` keeps every member it does not know after the known ones, at every level, and that does not change. It now also holds inside `linked`, and through the conversion. A Mac and an iPad of different versions will share a book; additive data must survive the older one's save.

**What is given up:** a book that uses nothing new could, under the old rule, still be opened by the version before. After the cut a format number says which rules wrote the book, not what the book needs. A later format 9 is then a cut for every book that the newer version saves, unless something else gates per book. See [open question 3](#open-questions-for-the-maintainer).

### What the Electron app does with a format 8 book

It refuses it and leaves it unchanged. `unsupportedBookMessage` (`src/project.ts`) answers any integer `schemaVersion` above `bookFormatVersion` (7) with `newerBookMessage` (`src/newer-format.ts`, #802): "This book was saved by ImageFlow 1.2 or later (book format 8)", followed by the request to update on a Mac that can run 1.2 and otherwise by why this Mac can no longer open it. Releases before 1.1 refuse with the older request to update.

## 5. Conversion

### Only an edit converts

A book in format 1 to 7 stays as it is on disk while it is opened, looked at, checked, previewed, exported, duplicated, or synced without a change ([0020](0020-sync-format-3.md) says what sync writes for such a book). The session writes a manifest only for a committed edit (`BookSession.commit`), and the first such write of a legacy book is the conversion.

Not edits, and so no conversion: writing `assets-meta.json`, `mirror.json` and `mirror/` (derived, outside the save); locating a source (section 2); the `bookId` a book without one is given, which is in its state until the first save (`BookHome.assigned`); a change to `template/` made by an editor, an agent's workspace tools or Git, which the app does not write.

### The user decides, once per book

With autosave nobody sees the first save. So the first edit of a legacy book is not applied until the user has answered, once:

> **Edit “Summer” with this version of ImageFlow?**
> To be edited, this book is saved in a new format. ImageFlow 1.1 and earlier can then no longer open it, on this or any other Mac, and no longer sync it.
> **Convert** · **Keep a Copy and Convert** · **Don't Edit**

- **Convert.** The book is converted and the edit applied.
- **Keep a Copy and Convert.** A copy that 1.1 opens is made first (below), then as Convert.
- **Don't Edit.** Nothing is written. The book stays open and closed to editing: it can be looked at, checked, exported and duplicated. The window says so and offers the question again (**File → Convert Book…**).

The answer is kept in the book's state (`home.json`), so it is the book's on this Mac and not asked again. That holds also when legacy manifests come back later into a book that was converted (a Git checkout, a file restored): the next edit converts again without a question, since the user has decided for this book.

The edit that raised the question is refused with a reason of its own (`BookError.conversionUndecided`), as a request against a stale revision is refused ([0018](0018-native-app-swift-session.md), item 2). After Convert the window sends it again if the book has not changed meanwhile.

### A book that was converted on another Mac

A book that the user converted on one Mac reaches the others by sync as a version 3 commit. [0020](0020-sync-format-3.md), section 6, decides what happens there: where this Mac has nothing of its own in the book, the pull converts it and says so, without a question, since the decision was made for this book; where it has changes of its own, this question is asked first, with a third answer **Not Now** in place of Don't Edit. Either way steps 1 and 3 of the conversion below are done here: this Mac's locations are taken into `locations.json` before a manifest is replaced.

### What agents get instead of a dialog

A write tool on a legacy book that has no answer yet fails with a code the agent can act on, and changes nothing:

```jsonc
{ "code": "CONVERSION_REQUIRED",
  "message": "This book is in a format of ImageFlow 1.1 (book format 5). Editing it saves it in format 8, which ImageFlow 1.1 can no longer open or sync. Ask the user, then repeat the call with convert: \"in-place\" or convert: \"keep-copy\".",
  "details": { "format": 5, "writes": 8, "options": ["in-place", "keep-copy"], "copy": "/Users/anna/Books/Summer (ImageFlow 1.1).imageflow" } }
```

- `apply_book_changes`, `import_sources` and `rename_source` take an optional `convert`. Given, it is the user's answer by way of the agent, and is recorded like one. On a book that is format 8 already it is ignored.
- `apply_book_changes` with `dryRun` needs no answer and reports `wouldConvert: true`.
- A book the user closed to editing answers `CONVERSION_DECLINED`: an agent cannot overrule **Don't Edit**.
- `list_books` and `inspect_book` report `format` and `editable: false` with the reason, so an agent can ask before it plans.

### The copy is one that 1.1 opens

A checkpoint cannot be the way back. The save ledger records which contents the manifests had, their SHA-256 before and after each save, not what was in them (`BookCheckpoint`, `Book/SaveLedger.swift`: "It says which contents the manifests had, not what was in them"). And a state that only 1.2 could restore does not help a Mac that only runs 1.1.

So the copy is **the package as it is on disk before the conversion**: every file as `BookCopy` copies a book (`Book/BookCopy.swift`; not `.imageflow/`, `.git`, `node_modules` or staging files, `BookPath.ignores`), with `photos.json` byte for byte and `project.json` byte for byte except its `bookId`. It is written beside the book as `<name> (ImageFlow 1.1).imageflow`, staged in a hidden folder and renamed into place when complete, never over something that is there.

- **Cloned where the volume allows.** On APFS the files are clones (`BookCopy`: "which take no time and no space"), so the size of the photos is no reason against the copy. Where the volume cannot clone, the question says how large the copy will be.
- **A new `bookId`,** as every copy the app makes has. With the original's, a 1.1 that syncs the copy would push into the history of a book it can no longer read. The copy is a book of its own and does not sync until the user says so.
- **Its paths stay in it.** It is a legacy book. In 1.1 its linked sources need Locate Folder… once, as any Finder copy does there, because 1.1 keeps approvals by folder. The native app writes nothing into the Electron app's settings to spare that.
- If the copy cannot be made, nothing is converted and the question stands.

### The conversion is a save of its own

After the answer, in this order:

1. `SourceLocations` takes every legacy location: a bookmark and the path for each linked source that `approvals.json` grants at that path, the chosen folders, the Photos identifiers. A linked source without a grant gets no entry: it was not approved, and is not now. This is written and synced to disk first; a crash after it leaves a legacy book with locations it also still has itself.
2. The manifests as converted (section 4), with no other change, are saved through the ordinary journal (`BookSaver`), and the save ledger gets a line, origin `app`, label "Convert to format 8".
3. The legacy `.imageflow/` is resolved (section 6).
4. The edit is applied to the converted book, as its first step of Undo.

So **once a book is converted, everything the session holds is format 8**: the book as opened (`opened`), every step of Undo and Redo, and the disk. Undo of the first edit leads to the converted book, not to the legacy one. The conversion is not a step of Undo.

### Going back to a version from before

- **Undo, Revert to Saved, Revert to Last Opened** (`BookSession.revert`) cannot reach across the conversion, by the order above.
- **Restoring an older synced version** takes a snapshot of sync version 2. It is converted as section 4 says and written as format 8. This Mac's locations are in `locations.json` by source ID and are not touched: a source the old version has and this Mac located is located; one the old version has and this Mac never had is away. No path comes back into the book.
- **Legacy manifests put back by hand** (Git, a backup) are read as a legacy book, with the store asked first for each source (section 2). The next edit converts them again.

Because locations are no longer in the manifests, `SourcePlaces` (`Book/SourcePlaces.swift`) loses its reason for linked sources: no step of Undo names a linked location. It remains for a text or file renamed inside the book.

## 6. A legacy `.imageflow/` inside the package

Releases before [0010](0010-sync-revisions-and-cloud-assets.md) kept a writer lock, a save journal and the save ledger in `.imageflow/` in the package. The native app still looks there at every open: for a live lock (`ElectronState.isOpen`, `Book/ElectronState.swift`), a journal to finish (`PendingSave.finishElectron`, `Book/PendingSave.swift`) and a ledger to continue (`ElectronState.ledger`, `SaveLedger.append`).

At conversion it is resolved once:

- A live lock and an unfinished journal were dealt with when the book was opened for editing; a book with either is not open, and so not converted.
- `history/ledger.jsonl` is taken into the state's ledger if that has no line yet, ahead of the conversion's own line, as `SaveLedger.append` does today with the first line it writes.
- The folder is then removed from the package. If that fails, it is left and never read again.

**A book in format 8 has no `.imageflow/` that means anything.** No version that wrote one opens a format 8 book, so there can be no lock of theirs to respect and no journal of theirs to finish. The checks above are made for a legacy book only, and what format a book has is known from `project.json`, which is read anyway. The name stays in `BookPath.ignores`, so a folder left behind is neither copied nor synced.

Whether the Electron app has a book open by its lock in its own settings folder is #821's question, not this record's.

## 7. What Git and agent users see

**`import_sources` is unchanged.** Its paths must resolve inside the book's `inbox/` (`ImportSourcesArguments.originals`, `AgentTools/SourceWrites.swift`: `PATH_NOT_ALLOWED` otherwise), and the files are copied into `photos/`, `texts/` or `files/` and listed with relative paths. The path goes into the book, and nothing goes into `locations.json`. #804 asks to "say where the path goes" on the assumption that an agent can link a file by path. It cannot, and that stays so: choosing a file outside the book is the user's act in the app's own panels (`docs/mcp.md`, "Copied and linked sources"). `rename_source` renames files in the book only and is unchanged too.

**`inspect_book`** reports a linked source as `locator: { provider: "linked", name }`, and beside it what this Mac knows: `location: { path, state }`, absent where the source is away. Today the path is inside `locator` for a photo and is `path` with `linked: true` for a text or file (`SourceEntry`, `BookCore/Schema/SourceEntry.swift`). An agent that read the path there reads `location.path`.

**`docs/mcp.md` must say:**

- under *Copied and linked sources*: a linked source's entry holds its name; where it is on this Mac is in the app's state for the book and is reported as `location`; an entry written by hand (`{ "linked": { "name": … } }`) links nothing, and is away until the user locates it in the app;
- under the tools: `convert`, `CONVERSION_REQUIRED`, `CONVERSION_DECLINED`, `wouldConvert`, and `format` and `editable` in `list_books` and `inspect_book`;
- under the Git advice: `project.json` and `photos.json` of a converted book hold no path of this Mac, so they can be pushed to a shared repository as they are. A checkout on another Mac shows linked sources as away. Commit `assets-meta.json`, `mirror.json` and `mirror/` if that Mac is to find the photos by digest, see sizes and dates, and print the texts; a checkout from before the conversion brings the old manifests back, and the next edit converts them again;
- under *Saves and recovery*: the state folder is named by the book's `bookId` and bound to one folder. The page still describes the Electron app's `persistence/<book key>/` by folder identity, which the native app does not use (`BookClaim`).

**A book checked out or copied to another Mac** opens with every linked source away, as a synced book does now: one line in the editor that sums them up (`SourceStatus.away`), each listed by `name` in the Assets window, a photo drawn from its sync preview where one was fetched and otherwise as a frame of its known size, a text or parameter file shown and printed from `mirror/` where that came along. **Locate Folder…** finds them by digest.

## The web viewer

The viewer (`viewer/`) reads sync snapshots, not packages, so [0020](0020-sync-format-3.md) says what it needs. Of this record it needs the entry shapes: `compileBook` (`viewer/books.ts`) takes a file's name and extension from a reference's `path` (`sourcePath`, `readableFileName`) and decides by `sourceLinked` whether to read the mirror. For a format 8 reference the name and extension come from `linked.name`. It also calls `withBookFormat`, which must not rewrite the `schemaVersion` of a format 8 book.

## What changes

- `BookCore/Schema`: `SourceLocator.linked(name:)`, `.photos` without `local`; `BookSchema` reads 1 to 8 into one shape with `LegacyLocations`, validates format 8 entries, writes 8; `format(of:)` and `withFormat` leave the writer; `SourceEntry` reports `name` and no path for a linked source.
- New, without AppKit: `FileBookmark`, `SourceLocations` and `locations.json`.
- `Pictures`, `Book/LinkedText.swift`, `Book/BookMirror.swift`, export and sync's reading of originals reach linked files through `SourceLocations`. `SourceApprovals` remains as the reader of legacy grants.
- `Book`: the decision and its state in `BookHome`; the conversion save in `BookSession`; `BookCopy` for the 1.1 copy; `locations.json` beside `approvals.json` in `BookClaim.fill` and in `BookSession.writeCopy`; `.imageflow/` resolved once.
- `BookCore/Commands`: `RelocateSources` and `SourcePlaces` no longer move a linked path in the book; a located source changes at most its `name`.
- `Library/RecentBooks.swift` makes its bookmark through `FileBookmark`.
- `AgentTools`: `convert` and the two errors; `inspect_book`'s `location`.
- `docs/mcp.md` and the user guide's pages on linked assets and on moving from 1.1.
- [0020](0020-sync-format-3.md): everything in `BookCore/Sync` and `BookCore/Merge` that exists because a path was in the book.

### What changes in earlier records

To be noted under each when this record is accepted:

- [0004](0004-document-packages.md): a legacy `.imageflow/` is resolved at conversion and then not looked at.
- [0005](0005-linked-sources.md), *Persisted locations and identity*: a linked source's entry is `{ linked: { name } }`; approvals and locations are in `locations.json`, by bookmark. The rules for what may be read, and for Locate Folder…, stand.
- [0009](0009-page-templates.md): the lowest format that holds a book is no longer what is written.
- [0010](0010-sync-revisions-and-cloud-assets.md), sections 3 and 4 and guardrail 5: there are no machine-local paths in a format 8 book to exclude; named roots stay deferred, for the reasons of section 3 here.
- [0013](0013-apple-photos.md): `local` is not in the locator.

## Consequences

- A book is the same bytes on every Mac that has the same version of it. It can be shared, committed and synced as it is, and tells nothing about where anyone keeps their files.
- Sync stops rewriting manifests, and the revision stops looking away from paths ([0020](0020-sync-format-3.md)).
- The app has what a sandbox and an iPad need in one place. Turning the sandbox on is not part of this: bookmarks made by an unsandboxed app carry no scope, so on that day each book's folders are granted once more. That migration is decided with the sandbox.
- A source survives being renamed or moved on its volume without a search.
- A book that 1.2 has edited is closed to 1.1, on every Mac. The user is told before it happens, and can keep a copy that 1.1 opens.
- A user who only looks at old books with 1.2 changes none of them.
- A hand-written manifest can no longer point the app at a file. That was never permission; now it is not even expressible.
- Locations that were in the book are, after conversion, only in this Mac's state. A user who deletes the app's data has to locate the sources again, by folder and digest. Before, the paths would still have been in the book, unapproved.

## Deferred

- A named root (section 3).
- The sandbox itself, and the re-granting it needs.
- The iPadOS options of `FileBookmark`, and file coordination (#816).
- Locators of cloud providers (`s3`, `webdav`, `immich`: [0010](0010-sync-revisions-and-cloud-assets.md), section 4). Format 8 leaves them the same door as before: a new provider key.
- A way to forget chosen folders by hand, still not offered ([0005](0005-linked-sources.md)).

## Built differently

- **`inspect_book` and `list_books` report `bookFormat`**, not `format`: that name is the print format there. `notEditable` has the code of the reason. `location.state` is `available`, `missing` or `not-allowed`.
- **The agent contract** got `convert` for this app alone, as the Electron app shared the rest of it and converts nothing. Since the schemas are in Swift (`mac/Sources/Agents`), it is one argument like the others.
- **The refused edit is sent again by the edit queue**, under its own operation ID, and refused as stale if the book has changed meanwhile. Edits that come while the user is asked share the question.
- **An accepted decision stays after a conversion that failed**, so the next edit converts without a question. The copy that was made stays, too.
- **An early history of saves in `.imageflow/`** is taken into the state before the converted manifests are saved, not after (step 3 of the order in section 5): afterwards a crash would leave it where nothing reads it. The folder itself goes after the save.
- **Steps of Undo from before the conversion**, which only *Use the Version on Disk* and a program that changed the book can leave, are converted with the book instead of dropped.
- **An entry of `locations.json` comes before the path that a legacy book has**, also before the conversion, so that a legacy book can be relocated without a change of the book.
- **A legacy photo with an absolute path and no `linked`** becomes a linked source without permission. `linked: false` is dropped.
- **A half-converted pair**, `project.json` in format 8 beside a `photos.json` with paths, is refused as unreadable.
- **New books are written in format 8.**
- **Paths of sources that nobody had approved are kept**, in the member `unapproved` of `locations.json` (`{ "photo:p3": "/Users/anna/Export/DSC_0043.jpg" }`), as after the conversion nothing else has them. Such a path is never an approval and nothing is read by it. Only *Locate Folder…* uses it, as it used the path in the book: what is in the chosen folder at its own path is approved without a known digest, while the book still calls the file so. A path goes from there when its source is located.
- **What is taken for a conversion is marked until the conversion has happened**, in the member `prepared` of `locations.json`: the key of the source and the path that the book had (`photos:<id>` and the local identifier for a photo of Apple Photos). The locations are on the disk before the book is touched, so a conversion that is refused or cut off then leaves entries for a book that still has its paths, and that ImageFlow 1.1 may link to another file. A marked entry counts only while the book has that path, and gives way to the path that it has at the conversion that does happen. *Locate…* takes the mark away, so what the user chose in this app comes before what the book says. After the conversion the marks go, and manifests that come back later change no location.
- **A book in format 8 counts as agreed to**: `home.json` says `accepted` for it, whoever converted it and wherever they were asked. What follows for older manifests that come back is in [0020](0020-sync-format-3.md#built-differently).
- **`approvals.json` still counts for a book in format 8**, for a source without an entry in `locations.json`: the book was converted while it was closed here, or before the user answered that it is the book this Mac knows. The path of the grant has nothing in the book to be compared with any more. It counts if its file has the name that the book gives, or, where the path in `unapproved` is known, if it is that one. So nothing is read that the user did not choose for this source of this book.
- **A damaged `locations.json`** is read entry by entry, and before it is written anew it is kept as `locations-damaged-<digest>.json` beside it. An entry whose bookmark cannot be read is none.
- **A member `requires` in a book of formats 1 to 7** was an unknown one there. The conversion calls it `legacyRequires`, as under its own name format 8 would obey it. `linked` with anything but `true` is dropped, for texts and files as for photos.

## Open questions for the maintainer

Answered by the recommendations, which are built.


1. **The key and shape of a linked entry.** `{ "linked": { "name": … } }` reuses the key `linked` with another type than formats 1 to 7 gave it (`true`). *Recommendation: keep it.* The reader tells the two apart by the type, the provider is called `linked` everywhere else already (`SourceEntry.provider`, `inspect_book`), and a format 8 book is read by no code that expects a boolean. The alternative is a new key such as `file`.
2. **Whether the 1.1 copy gets a new `bookId`.** #804 says the copy is "the package as it is on disk". This record changes one member of one file. *Recommendation: a new id*, for the reason in section 5; without it the copy and the converted book are one book to sync.
3. **How a later format is gated per book**, now that "lowest format" is gone. A Mac and an iPad of different versions will share books, and a format 9 written for every book would lock the older one out of all of them. *Recommendation: decide now, because it only works if 1.2 already obeys it* (as with guardrail 2 of [0010](0010-sync-revisions-and-cloud-assets.md)): a format 8 reader refuses a book whose `project.json` has a `requires` list naming something it does not know. 1.2 knows nothing to put there and writes none. A later feature that an older version must not edit then names itself in the books that use it, and no number has to rise for the others.
4. **Whether an agent may give the answer.** #804 asks for "an error they can answer". *Recommendation: yes, by the explicit `convert` argument, never by default, and never against the user's Don't Edit.* The alternative is that only the app's dialog converts and agents wait.
5. **Whether `photos.local` moves out in this cut.** It is not in #804. *Recommendation: yes.* Otherwise sync still rewrites one kind of entry, and `PortableManifests` cannot go for format 8 books.
6. **Where the answer Don't Edit is undone.** *Recommendation:* File → Convert Book…, and the notice in the window; not a setting.

## Tests that prove it

Fixtures are frozen files, readable without the TypeScript that made them ([0018](0018-native-app-swift-session.md), risk 3).

**Reading and writing** (`mac/Tests/BookCoreTests`)

- `Fixtures/format8/entries.json`: for each legacy entry (a linked photo with and without other members, with a member this version does not know, with a Windows path, with a name longer than 255 units, with control characters, with an empty last part; a linked text with a dialect; a linked file; a Photos entry with and without `local`), the format 8 entry. The conversion is checked both ways it can be reached: by `BookSchema.load` and by restoring a version 2 snapshot.
- `Fixtures/format8/refused.json`: what a book that says 8 may not hold (`linked: true`, an absolute `path`, `path` beside `linked`, `photos.local`), each with its error.
- Every book of `Fixtures/schema-everything.json` and `schema-quirks.json`, of `tests/compat/books/` (starter, calendar, typography) and of the golden edits **opens, is saved once, and reads back with the same content**: the model after loading the legacy book equals the model after loading what was saved, `LegacyLocations` aside, and `schemaVersion` is 8.
- The same book converted twice, and on two state folders, gives the same bytes.
- Unknown members at every level, inside `linked` too, are in the saved file after a round trip, in their order.

**Nothing but an edit writes** (`mac/Tests/BookTests`)

- A legacy book with linked photos, texts and files is opened, checked, exported, duplicated and closed; a source is located; `assets-meta.json` and the mirror are written. The bytes of `project.json` and `photos.json` and their modification times are as before.
- The first edit is refused with `conversionUndecided`; nothing is on disk; after **Don't Edit** the book refuses edits and the next open asks nothing.
- After **Convert**: every source that was located is located (resolved through its bookmark, and through `path` when the bookmark is made to fail), every source that was unapproved is unapproved, the chosen folders are there, `approvals.json` still has its trust entries.
- Undo of the first edit, Revert to Saved and Revert to Last Opened each leave a format 8 book. No file with an absolute path is written at any step (a probe on `BookSaver`).
- A crash at each step of the conversion (through the `probe` that `BookSaver` and `BookClaim` take): the book is either the legacy one or the converted one, and its sources are located in both.
- The ledger has one line for the conversion, with the digests of the legacy and of the converted manifests.

**The copy**

- After **Keep a Copy and Convert** the copy's `photos.json` is byte for byte the original's, its `project.json` differs in `bookId` only, and it has every file of the book.
- **The Electron app opens the copy and refuses the converted book** with the message of #802: run against the reproducible bridge build of #794 (`scripts/smoke-newer-book.mjs` is the existing check of the refusal).
- On a volume that cannot clone, the copy is whole and the question named its size.

**Where the state goes** (`BookQuestionTests`, `BookHomeTests`, `DuplicateTests`)

- For each row of the table in section 2: Duplicate and Save As carry the locations; a Finder copy has none; a book moved on its volume and to another volume keeps them; a restored book has them after the answer "the same book"; another state root (a second account) has none.

**`FileBookmark` and `SourceLocations`**

- A source renamed and moved on its volume is read at its new place; a stale bookmark is replaced; `access` stops access when its body throws; unsandboxed, start and stop are not called.
- No other file in `mac/Sources` calls the four Foundation functions, and none outside `SourceLocations` builds a path to a linked source: a test that reads the source files.
- A file with other content at a source's last known path is not taken when the bookmark fails.

**`.imageflow/`**

- A legacy book with `.imageflow/history/ledger.jsonl` converts: the lines are in the state's ledger, the folder is gone. A format 8 book with a planted `.imageflow/writer.lock` opens for editing, and nothing in the folder is read.

**Agents** (`mac/Tests/AgentToolsTests`)

- `apply_book_changes` on a legacy book: `CONVERSION_REQUIRED` and an unchanged book; with `dryRun`, `wouldConvert`; with `convert: "keep-copy"`, a copy and a converted book; after the user's Don't Edit, `CONVERSION_DECLINED` whatever `convert` says.
- `import_sources` into a converted book writes relative paths and no entry in `locations.json`.
- `inspect_book` of a book with a linked source that is here, and of one where it is away.
