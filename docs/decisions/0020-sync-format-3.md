# 0020: Sync format 3: a snapshot is the book, and each version is read by its own rule

Status: accepted and implemented, 2026-12-30 (#805, part of #801; proposed the day before), with the recommendations under [Open questions](#open-questions-for-the-maintainer); [Built differently](#built-differently) has what the code does otherwise. Ships together with [0019](0019-book-format-8-source-locations.md) (book format 8); neither is released alone. Builds on [0010](0010-sync-revisions-and-cloud-assets.md) (snapshots, the portable book-state revision, canonical JSON), [0012](0012-sync-backend-and-library.md) (the object store, the remote layout, commit header version 2), [0015](0015-external-text-sources.md) (the mirror in a snapshot) and [0018](0018-native-app-swift-session.md) (the merge in Swift). On acceptance it amends 0010 and 0012 in the points listed under [What changes](#what-changes).

Decided on 2026-12-29 (#801) and taken as given: a book that 1.2 has pushed is not pulled by the Electron app, which refuses its commit header (`NewerSyncFormatError`, `src/sync-snapshot.ts`).

## Problem

Three things in sync exist only because a book held a path of one Mac, and [0019](0019-book-format-8-source-locations.md) takes the path out:

- `PortableManifests.portable` and `.adopted` rewrite the manifests on the way out and in (`BookCore/Sync/PortableManifests.swift`);
- `StateRevision.of` hashes a projection that leaves the paths out (`BookCore/Sync/StateRevision.swift`);
- `SyncState.givesBack` writes the snapshot as a Mac would that has nothing of the book, to see that it still names the same state (`BookCore/Sync/SyncState.swift`).

The format also carries what was needed to stay byte-compatible with the Electron app:

- **A comparison by locale.** `CommitHistory.isAfter` (`BookCore/Merge/CommitAncestors.swift`) is `a.localeCompare(b) > 0`, ported as a comparison with the locale `en_US`.
- **The revision one beta wrote.** `StateRevision.ofBetaMerge` is the form 1.0.0-beta.32 put into the header of a merge. `SyncDecision.make` and `StateBlob.revision(named:)` accept it beside the real one.
- **Lengths as JavaScript counts them.** `CommitHeader.shortened` cuts a title at 400 UTF-16 units, and `CommitHeader.read` replaces half a character where the Electron app cut through one.
- **Optional fields for older builds.** `StateBlob.named` and `.mirror` are left out of a book that has none, "which older versions can then read".
- **The lowest format in the revision.** The revision hashes `schemaVersion` as `BookSchema.format(of:)` computes it, the rule [0019](0019-book-format-8-source-locations.md) ends for the book itself.

And one thing reads like a leftover but is not: `CanonicalJSON` sorts keys by UTF-16 units and writes numbers as ECMAScript does. That is what RFC 8785 specifies (section 7).

The hard part is the transition. The same book has one name as a version 2 state and another as a version 3 state. Books that nobody has edited with 1.2 must go on syncing with 1.1. And two Macs must reach the same merge whichever of them converted first.

One statement of #805 cannot hold together with its own table and is settled in section 1: "Version 2 is still read; only version 3 is written" against the row "Sync in the background before the first edit: pushes and pulls version 2 as before".

## Decision

1. **The version of a commit follows the format of the book in it.** A book in format 8 is synced as version 3. A book still in format 1 to 7 on this Mac is synced as version 2, by the rules of today, frozen.
2. **Commit header version 3**: the fields of version 2, each with a plain rule, and the book's format.
3. **State blob version 2 holds the book as it is.** Nothing is rewritten on the way out or in.
4. **The revision of a version 3 commit is a new one**, `imageflow-book-state-2`, without the format number.
5. **A state is compared with a commit by the rule of that commit's version.** No commit carries two revisions.
6. **Order by bytes**, for both versions.
7. **The canonical form is RFC 8785**, with the two differences found written down.
8. **The store, its layout and its records stay.**

## 1. Which version is written

| The book on this Mac | It is sent as | A version 2 commit is taken in as | A version 3 commit is taken in as |
| --- | --- | --- | --- |
| format 1 to 7 (legacy) | version 2 | a legacy book, as today | format 8: the pull converts (section 5) |
| format 8 | version 3 | format 8: the snapshot is converted | format 8 |

A version 3 commit always names a blob of version 2 with a format 8 book in it, and a version 2 commit a blob of version 1 with a book of format 1 to 7. A reader refuses any other pairing as a snapshot that does not match its commit (`SyncFormatError.notItsCommit`). A merge whose inputs are all legacy books gives a legacy book and a version 2 commit; with one format 8 input it gives format 8 and version 3.

**Why the writer of version 2 stays.** Without it an unconverted book could not send what this Mac learns of its photos (a fact alone is a push, `ObservedPhotos.areAhead`), nor a change made to its files outside the app, nor be synced for the first time. And taking in a 1.1 peer's commit would have to convert the book, which only the user's decision may do ([0019](0019-book-format-8-source-locations.md), section 5). The first two rows of #805's table ask for exactly this. So "only version 3 is written" is true of a converted book, and `PortableManifests` and the placeholder `/imageflow-unlocated/<name>` go from the version 3 path and stay in the version 2 path.

**Frozen means:** the version 2 code is today's, gathered under one name (`SyncV2`): `PortableManifests.portable` and `.adopted`, `StateRevision.of` and `.ofBetaMerge` with `BookSchema.format(of:)`, `CommitHeader` version 2 with `shortened`, `StateBlob` version 1, and `SyncState.givesBack` as it is. It gets no feature. It is held in place by the version 2 fixtures (`mac/Tests/BookCoreTests/Fixtures/sync`, `merge`, `merge-rules`), which are the specification of that boundary (#801). When it can be deleted is [open question 1](#open-questions-for-the-maintainer).

## 2. Commit header version 3

Stored where version 2 is, `books/<bookId>/snapshots/<commitId>.json`, as canonical JSON and one line feed.

| Field | Version 2 (`SyncSchema.commitHeader`) | Version 3 | Why |
| --- | --- | --- | --- |
| `version` | `2` | `3` | The Electron app refuses it (section 8) |
| `commitId` | a UUID, hex digits in either case | a UUID in lower case | Order by bytes is then the only order there can be (section 6) |
| `bookId` | a UUID, either case | lower case | It is a key of the store; `BookFormat.id` lowers it already |
| `parents` | at most 16 UUIDs | at most 16, lower case, in the order of `CommitHeader.tips(of:)` | As above. The order was the writer's habit and is now the rule |
| `bookStateRevision` | `imageflow-book-state-1`, or the form of 1.0.0-beta.32 | `imageflow-book-state-2` (section 4) | |
| `createdAt` | an ISO instant with any fraction of a second | `YYYY-MM-DDTHH:MM:SS.sssZ`, exactly | Then the order of the bytes is the order in time. With fractions of different lengths it is not: `…:00Z` sorts after `…:00.5Z` |
| `title` | at most 400, cut by UTF-16 units | at most 400 Unicode scalar values, cut between two | A plain rule, the same in every language, and never half a character. Not by grapheme: what a grapheme is changes with the system's Unicode version, and a joined commit's ID is a hash of its header |
| `stateDigest` | SHA-256 of the state blob | the same | |
| `coverDigest` | optional | optional, the same | |
| `bookFormat` | none | the `schemaVersion` of the book in the blob, `8` | A list of books can say "needs a newer ImageFlow" from the header. Today that takes the blob (`StateBlob.read`: `BookSchema.isNewerFormat`). The bridge had to work around a newer book under a header it could read (#802) |

- A key this version does not know, or a higher `version`, still means "written by a newer version" and stops sync of that book (`SyncSchema.isNewer`, `SyncFormatError.newer`). It is never passed over.
- **A joined commit** is made as today (`CommitHeader(joining:)`): its ID is the first 32 hex digits of the SHA-256 of its own header with a zero ID, shaped as a UUID of version 8, its time that of its last parent. Whoever joins the same versions gets the same commit.
- **A reader checks the form.** A version 3 header whose bytes are not the canonical form of what they hold, followed by one line feed, is not a header. That refuses duplicate keys, other spellings of a number and half characters in one test (section 7).

## 3. State blob version 2

Stored where version 1 is, `books/<bookId>/content/<digest>`, as canonical JSON, named by the SHA-256 of its bytes.

| Field | Version 1 | Version 2 |
| --- | --- | --- |
| `version` | `1` | `2` |
| `project`, `photos` | the manifests with every linked path cut to its file name and without this Mac's Photos identifier (`PortableManifests.portable`); "not validated as a book" | **the manifests of the book**, format 8, as values. They are a valid book, and a writer and a reader both check that |
| `content` | the digest of each text and file the book holds and refers to, and of each template file | the same |
| `assetsMeta` | `assets-meta.json` | the same |
| `originals`, `proxies` | by photo ID; by the digest of the original | the same, with the same names |
| `named` | optional | always there, empty for none |
| `mirror` | optional, "nil for a book that never had any, which older versions can then read" | always there, empty for none |

**A snapshot is the book's state.** Taking one in writes `project` and `photos` as the book's manifests, and sending one reads them. No source is rewritten in either direction, because nothing in a format 8 book belongs to one Mac. This Mac's locations are in `locations.json` by source ID and are not touched by a pull: a source that the snapshot has and this Mac located stays located.

Two things are still not in a snapshot, as before:

- **The order of members in the files.** A blob is canonical, so its keys are sorted. A pull keeps the order this Mac's files have and puts what is new behind (`PortableManifests.ordered`, which is not about paths and moves to the pull). See [open question 7](#open-questions-for-the-maintainer).
- **Derived files other than the facts and the mirror map**, and the originals themselves, which are blobs of their own.

## 4. The revision of a version 3 state

```
rev3 = SHA-256( JCS( { "version": "imageflow-book-state-2",
                       "project": P, "photos": Q, "content": C } ) )
```

- `P` is `project.json` as a value, **without `schemaVersion`**, and with `name` left out of the `linked` object of each text and file.
- `Q` is `photos.json` as a value, with `name` left out of each entry's `linked`, `lightroom` or `photos` object.
- `C` is `content` as in the blob.
- Everything else counts as it is, members this version does not know included.

**Why without the format number.** The revision names what the user made. Which rules wrote the file is not part of that. Version 2 hashed the number, and that alone would give every book another name at this cut. A later format then changes no revision, and needs no section like the next one.

**Why without names.** A `name` is a label ([0019](0019-book-format-8-source-locations.md), section 1): what a file was called where it was linked, or what a library calls a picture on one Mac. It is synced, and a change of it alone is neither an edit nor a conflict. That is today's rule for Lightroom and Photos names (`SourceLocator.portable`) extended to linked files, whose path counted for nothing before.

For comparison, the revision of version 2, which stays as it is (`StateRevision.of`): the tag `imageflow-book-state-1`; `project` with `schemaVersion` set to the lowest format that holds the project alone; a linked text or file as `{ "linked": true }` with its `dialect`, without any other member; a linked photo as its entry without `path`; Lightroom and Photos entries without `name` and `local`.

## 5. Equal content across the two versions

### The rule

`SyncState.swift` ties three things together: the form a state is sent in (`portable`), the revision that names it (`StateRevision.of`), and the check that the stored bytes give that revision back (`givesBack`). All three become **per version**, and one rule joins the versions:

> **To ask whether a state is the one a commit names, compute the state's revision by the rule of that commit's version, and compare it with the revision in the commit.**

Both directions are defined for every state there is in 1.2:

- **By the rule of version 3**, for a legacy state `S`: `rev3(convert(S))`, where `convert` is the conversion of [0019](0019-book-format-8-source-locations.md), section 4. It is a function of the book alone, so every Mac computes the same.
- **By the rule of version 2**, for a format 8 state `S`: `rev2(legacy(S))`, where `legacy` gives the projection that `StateRevision.of` hashes: a linked source as `{ "linked": true }` (with a text's `dialect`), and `schemaVersion` as the lowest format that holds the project. No path is needed for it, because version 2 never hashed one. It is used to compare and never written into a commit. It belongs to the reading of version 2.

The answers to #805's three questions follow.

1. **Which revision does a version 3 commit record for a state that also exists as version 2?** Its own: `rev3`. A header has one revision, by the rule of its version. The two strings are never compared with each other.
2. **How is a version 2 ancestor compared with a version 3 tip?**
   - *Deciding* (`SyncDecision.make`): each comparison is made in the form of the commit compared with. "Has this book changed since it last synced" is asked by the version of the last synced commit, and "is this book the state of the tip" by the version of the tip. A book that was only converted since its last sync has the same `rev2` as before, so the conversion alone is no edit and is not pushed.
   - *Merging* (`mergeBooks`): the base, and any side that is a version 2 snapshot, is converted first. The three sides are then format 8 values, and what differs between them is what somebody changed. The merge compares sources without their names, as it does today without their paths (`Merger.mergeSourceRefs`, `Merger.mergePhotos`).
3. **`givesBack` checks each version by its own rule.**
   - *Version 2*, unchanged: the bytes are read as a blob of version 1; its revision by `rev2` (or the form of 1.0.0-beta.32) is the commit's; and the manifests as a Mac without the book would write them (`PortableManifests.adopted(here: nil)`, parsed and written as a file) still have it.
   - *Version 3*: the bytes are the canonical form of a blob of version 2; `project` and `photos` are a valid format 8 book; written as files and read back (`JSONText.file`, `BookSchema.load`) they are the same values; and `rev3` of them is the commit's. No other Mac is simulated, because no Mac writes them differently.

**The two rules agree.** For two legacy states, `rev2` is equal exactly when `rev3` of their conversions is: each hashes the same information, with one exception. `rev2` leaves out members it does not know in a linked text's or file's reference (`StateRevision.reference` keeps `linked` and `dialect` only), and `rev3` counts them. No released version writes such a member. Where one exists, two states can be equal by version 2 and different by version 3. The effect is a push or a merge of equal content, never a change that is missed.

### Worked through

A book with one spread, one text in the book, one linked text and one linked photo. On Mac A, where the photo was linked:

```jsonc
// project.json (format 1)
{ "schemaVersion": 1, "title": "Summer", "bookId": "3f1c2a9e-5b7d-4c61-9a0e-2d4b6f8a1c35",
  "template": { "id": "photobook", "version": "0.16.0" }, "params": {},
  "texts": { "intro": "texts/intro.md", "notes": { "path": "/Users/anna/Notes/notes.md", "linked": true } },
  "files": {},
  "spreads": [ { "id": "s1", "definition": "hero", "params": {}, "boxes": { "main": { "photo": "p1", "params": {} } }, "elements": {} } ] }
// photos.json
{ "p1": { "path": "/Users/anna/Export/DSC_0042.jpg", "linked": true, "caption": "Harbour" } }
// content
{ "texts/intro.md": "8f43…7aa4", "template/index.tsx": "2c26…e7ae" }
```

On Mac B, which has not located the photo, `photos.json` has `"path": "/imageflow-unlocated/DSC_0042.jpg"`.

**As version 2.** Both Macs send the same blob, in which the photo is `{ "caption": "Harbour", "linked": true, "path": "DSC_0042.jpg" }` and the text `{ "linked": true, "path": "notes.md" }`, and both hash this:

```json
{"content":{…},"photos":{"p1":{"caption":"Harbour","linked":true}},"project":{…,"schemaVersion":1,…,"texts":{"intro":"texts/intro.md","notes":{"linked":true}},…},"version":"imageflow-book-state-1"}
```

`rev2 = d269f5b998c34272951d168e7b4d7035108293e5b548f409260d31a9b23dc9d8`, and the blob's digest is `dc5a17cbb5fdb266c436b37b61faba56ed845485d2674dddb6cac86e003d19ba`, on both. (Run with `StateRevision.of` and `SyncState.snapshot` as they are on `main`; the content digests are `8f434346648f6b96df89dda901c5176b10a6d83961dd3c1ac88b59b2dc327aa4` and `2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae`.) Call the commit `T`. Below, the hashes are named by their first eight digits.

**Converted.** On either Mac the conversion gives the same book:

```jsonc
"texts": { "intro": "texts/intro.md", "notes": { "linked": { "name": "notes.md" } } }      // project.json, "schemaVersion": 8
{ "p1": { "linked": { "name": "DSC_0042.jpg" }, "caption": "Harbour" } }                    // photos.json
```

and `rev3` hashes

```json
{"content":{…},"photos":{"p1":{"caption":"Harbour","linked":{}}},"project":{…,"texts":{"intro":"texts/intro.md","notes":{"linked":{}}},…},"version":"imageflow-book-state-2"}
```

`rev3 = b50ea885e708c90d3e62cdf681c050d15304d8c8e975c73d38b96911b8159f43`. (Computed from the definition in section 4 with a script; `v3/revision.json` holds the app to it.)

Now the questions that come up:

- **Mac A has converted the book and undone the edit. Is there something to push?** The last synced commit is `T`, version 2. `rev2(legacy(book))`: `legacy` turns `{ "linked": { "name": … } }` back into `{ "linked": true }` and finds the lowest format, 1. The hash is `d269f5b9`, which is `T`'s. Nothing has changed and nothing is pushed. The remote stays version 2, and 1.1 peers go on.
- **Mac A changes the caption and pushes.** The book is format 8, so the commit `C` is version 3, with `parents: [T]` and the `rev3` of the edited book.
- **Mac B, still legacy and unchanged, sees `C`.** Has B changed since `T`? By `T`'s rule: `rev2` of B's book is `d269f5b9`. No. So it takes `C` in (the table of section 6). Afterwards its book is `C`'s by `C`'s rule.
- **Mac B had changed the title offline.** The merge gets `convert(T's blob)` as base, `convert(B's book)` and `C`'s blob. Base and B differ in the title, base and `C` in the caption. The entry of `p1` is `{ "linked": { "name": "DSC_0042.jpg" }, … }` on all three sides, so the format is nowhere a difference. The result is a version 3 commit with `C` as parent.
- **A later commit restores the state of `T`.** It is version 3 and records `b50ea885`. That it names the same content as `T` is found, where it matters, by converting `T`'s blob and hashing it, not by looking at `d269f5b9`.

## 6. The transition, case by case

"Legacy" is a book in format 1 to 7 on this Mac. `T` is a version 2 tip that this Mac last synced.

| Case | What happens | Why |
| --- | --- | --- |
| **A legacy book is opened and not changed** | Nothing is written to the book and no commit is made. `rev2` of the book is `T`'s: in sync | Opening converts nothing ([0019](0019-book-format-8-source-locations.md)); 1.1 peers go on syncing the book |
| **Sync in the background before the first edit** | Version 2 in both directions, by the frozen code. A push (facts of the photos, a change made outside the app, the first sync) sends a version 2 commit through `PortableManifests.portable`. A pull writes the manifests in the format they have in the snapshot, with this Mac's paths or the placeholder, through `PortableManifests.adopted`. So does opening a book from the library whose tip is version 2 | Only the user's decision moves a book to version 3. A writer that sent version 3 here would cut off every 1.1 peer of a book nobody edited |
| **The book is converted here, by an edit** | The conversion is a save ([0019](0019-book-format-8-source-locations.md), section 5). The next push, which the edit causes, is version 3 with `T` as parent | "A book whose tip is version 2 gets a version 3 commit with the next push" |
| **Converted here, and the content is `T`'s again** (the edit undone) | In sync by `T`'s rule. Nothing is pushed; the remote stays version 2 | A format alone is not a change (section 5) |
| **A version 2 commit arrives for a book converted here** (a 1.1 peer, or a native Mac whose copy is still legacy) | Unchanged here since `T`: the snapshot is converted and taken in as format 8, and this Mac records that commit. Changed here: a merge, as below. The book is never written as legacy again | A converted book stays converted; the other Mac's work is not refused for its format |
| **A version 3 commit arrives for a book that is legacy here, unchanged since `T`** | The pull converts. First this Mac's locations go into `locations.json`, as step 1 of the conversion. Then the snapshot is written as format 8 through the ordinary staged pull, the legacy `.imageflow/` is resolved, and the book's state records that sync converted it. The user is told once, in the window and the sync status: "This book was converted on another Mac. ImageFlow 1.1 can no longer open it." No question | The decision was made for this book on the user's other Mac. To refuse would stop the book here for good. Nothing of this Mac is lost: its content is `T`'s, which is in the history |
| **A version 3 commit arrives for a book that is legacy here, with unsaved or unsynced changes** | The question of [0019](0019-book-format-8-source-locations.md) is asked first, saying that the book was converted on another Mac. *Convert* or *Keep a Copy and Convert*: the book is converted as a save of its own (the copy, if wanted, is the package as it is on disk), then merged with the remote in format 8 and pushed as version 3. *Not Now*: nothing is written; the book stays legacy and editable here, and its sync stands in a state of its own, "Converted on another Mac", which is no error and is not retried. Other books go on. A sync in the background, or of a closed book, never asks by itself: it stops in that state, and the question comes when the user opens the book or clicks the status | This Mac's work would otherwise be converted behind the user's back, or lost |
| **A native Mac converts while another native Mac has edits made offline** | The other Mac's edits converted its book too (it asked there). Both are format 8, each after `T`. The second to sync finds a version 3 tip that is not its own and merges: base `convert(T's blob)`, its own book, the tip. It pushes a version 3 commit with the tip as parent. Conflicts are asked about, or both are kept as copies (**Keep Both**), as today | Both sets of edits are kept. Because `convert` is one function, the two conversions agree wherever nobody edited |
| **A native Mac converts while a 1.1 Mac has edits made offline** | If the 1.1 Mac lists the remote after the version 3 commit is there, it refuses the book and pushes nothing (section 8). Its edits stay in its package, and it says why it does not sync. They travel when that package is opened by 1.2, on that Mac or another, where it merges like any copy that diverged. If its version 2 commit `D` reached the remote first (two tips, `C` and `D`, both after `T`), any native Mac joins them: base `convert(T's blob)`, `convert(D's blob)`, `C`'s blob, into a version 3 commit with both as parents. The 1.1 Mac then refuses the book | Never a silent loss: either the commit is merged into the version 3 line, or the Mac that holds the edits says that they have not been sent |
| **A merge whose common ancestor is version 2** | The same commit on every native peer, whatever their order, because every input is the same on each: the converted base (`convert` has no input but the book); the sides as format 8 values; the order of the parents and the choice among several nearest ancestors by bytes (section 7); the commit named by its content (`CommitHeader(joining:)`) | Two Macs that join the same versions at the same time send one commit ("it is named by what is in it", `Sync/Engine/Merge.swift`) |
| **An old version is restored after conversion** | The snapshot is converted if it is version 2, written as format 8, and sent as a new version 3 commit after the tip. This Mac's locations stay; no path comes back | [0019](0019-book-format-8-source-locations.md), section 5 |
| **The bridge meets a version 3 remote** | It refuses that book and goes on with the others (section 8). It writes nothing to the book, its state folder or the remote | #802 |

A version 2 commit never follows a version 3 one when every writer keeps to the table: a native Mac that sees a version 3 commit converts before it sends, and a 1.1 Mac that sees one sends nothing. A reader does not rely on that. Such a commit is read like any version 2 commit, and joined.

## 7. One order, and one canonical form

### Order by bytes

`CommitHistory.isAfter` decides two things: the order of several tips (`CommitHeader.tips(of:)`, oldest first, by `createdAt` and then by `commitId`), which is the order of a joined commit's parents, and the choice among several nearest common ancestors (`CommitHistory.commonAncestor`, which only a test calls today; the engine uses `commonAncestors`, which does not order). It compares with the locale `en_US`. It becomes a comparison of UTF-8 bytes, **for both versions at once**.

Whether that changes any version 2 merge was checked, not assumed: with a program outside the repository, linked against `ImageFlowBookCore`, comparing Foundation's `en_US` order with the order of the bytes on random pairs.

| Input | Pairs | Ordered differently |
| --- | --- | --- |
| UUIDs in lower case | 300,000 | 0 |
| ISO instants, with no, 1, 2, 3 and 6 digits of fraction mixed | 300,000 | 0 |
| Instants of the same second, with every kind of fraction | 2,000 | 0 |
| UUIDs with hex digits in both cases | 300,000 | 23,104 |

- **What every released writer produces orders the same under both rules.** Commit IDs are in lower case: the Electron app's `randomUUID()` (`desktop/sync-engine.ts`), the native app's `UUID().uuidString.lowercased()` (`Sync/Engine/Push.swift`), and a joined commit's hex digits of a digest. Times are `toISOString()` and `SyncTime.text`, both with three digits of fraction. The characters that occur are `-`, `.`, the digits, `:`, `T`, `Z` and `a` to `f`; the locale and the bytes put them in the same order. **Version 2 merges stay reproducible**, between native Macs and between a native Mac and 1.1.
- **The one input that differs** is a commit ID with a capital hex digit, which the version 2 schema accepts (`isUUID`) and nobody writes. The locale takes `A` and `a` as the same letter at first and orders `a…` before `B…`; the bytes put every capital before every small letter. A 1.1 Mac and a native Mac that met such a header could order two tips differently and so make two different joined commits, which would then be joined once more. Nothing would be lost. Version 3 rules it out in the schema.
- **A quirk both rules share**: with fractions of different lengths, the order of the strings is not the order in time (`…:00Z` sorts after `…:00.5Z`). No writer produces that either, and version 3 fixes the form (section 2).

### The canonical form is RFC 8785

`CanonicalJSON.bytes` (`BookCore/Sync/CanonicalJSON.swift`, with `JSONText.number` and `JSONText.writeText` in `BookCore/JSON/JSONText.swift`) was compared with the text of RFC 8785 (JSON Canonicalization Scheme), rule by rule, and run against the RFC's own samples by the same program.

| RFC 8785 | What the code does | Result |
| --- | --- | --- |
| 3.1 No duplicate property names (I-JSON) | The serializer cannot write one: an object has one value per key. The **parser** accepts a repeated key and keeps the last value, as `JSON.parse` does: `{"a":1,"b":2,"a":3}` is read as `{"a":3,"b":2}` | **Differs on input.** Closed for version 3 by the reader's check below |
| 3.1 Strings are Unicode; 3.2.2.2 a lone surrogate is an error | A Swift string cannot hold one, so none is written. `JSONParser.parse` refuses `"\ud800"` (`JSONError.halfCharacter`) | Conforms. **One exception, on input:** `CommitHeader.read` parses with `replacingHalfCharacters`, which puts U+FFFD there, because the Electron app cuts a title through an emoji. That header is shown and never written again. Version 2 only |
| 3.1 Numbers are IEEE 754 doubles | Parsed as `Double` | Conforms |
| 3.1 Strings are not altered; no Unicode normalization | Text is written from its UTF-8 bytes (`writeText`), and keys and values are compared by bytes (`ExactString`, `sameBytes`) | Conforms |
| 3.2.1 No whitespace | None is written | Conforms |
| 3.2.2.1 `null`, `true`, `false` | | Conforms |
| 3.2.2.2 `\b \t \n \f \r`; other characters below U+0020 as `\u00hh` in lower case; `\"` and `\\`; everything else as it is | `writeText` does exactly this. U+007F, U+2028, U+2029 and `/` are written as they are (run) | Conforms |
| 3.2.2.3 Numbers as ECMAScript's `Number::toString` | `JSONText.number`. All 24 finite samples of Appendix B give the RFC's text, among them `-0` as `0`, `5e-324`, `1e+21`, `999999999999999900000`, `0.000001`, `9.999999999999997e-7`, `1424953923781206.2` | Conforms on the samples. **Not checked:** the large file of sample values the RFC points to in Appendix I |
| 3.2.2.3 NaN and Infinity are an error | `CanonicalJSON.NotFinite`; `1e400`, which reads as infinity, is refused | Conforms |
| 3.2.3 Properties sorted, in nested objects and in objects inside arrays; arrays keep their order | `write` recurses | Conforms |
| 3.2.3 Sorted by the UTF-16 code units of the unescaped names | `precedes` (`utf16.lexicographicallyPrecedes`). The RFC's test object comes out in the RFC's order: carriage return, `1`, U+0080, `ö`, `€`, the emoji, U+FB33 | Conforms |
| 3.2.4 UTF-8 | The sample of 3.2.2 gives the bytes that 3.2.4 lists | Conforms |

So the keys by UTF-16 units and the numbers as ECMAScript writes them are the standard, not a habit of the port. Two things are ours and not the RFC's, and are part of the format:

- **A commit header, `remote.json`, a tombstone and a template operation are the canonical bytes and one line feed** (`CommitHeader.encoded`, `RemoteIdentity.encoded`, `BookTombstone.encoded`, `TemplateOperation.stored`). A state blob is the canonical bytes alone. The ID of a joined commit is a hash of the bytes with the line feed.
- **A version 3 record is checked on reading**: its bytes must be the canonical form of the value they parse to (and the line feed, for a header). That closes the difference in the first row for version 3: a record with a repeated key is not its own canonical form. It also makes "the same state gives the same bytes" something a reader can rely on. It is not asked of version 2, whose records exist.

On the TypeScript side, `src/canonical-json.ts` sorts with `Object.keys().sort()` and writes strings and numbers with `JSON.stringify`, which is the construction of the RFC's Appendix A. It was read, not run, for this record. `JSON.stringify` writes a lone surrogate as an escape where the RFC asks for an error. That is how a version 2 header with half a character comes to be.

## 8. What stays

- **The store.** The object store under the sync engine ([0012](0012-sync-backend-and-library.md), section 2) and its CloudKit form: one record per key, a zone per book, the `index` zone for what is not a book's (`Sync/CloudKit/CloudKitSyncStore.swift`). It keeps other stores and a web reader possible, and a zone per book fits sharing later (#440). Of its header comment, only "so each app reads what the other wrote" goes: the reason for the layout is the layout.
- **The keys** ([0012](0012-sync-backend-and-library.md), section 4; `RemoteKey`): `books/<bookId>/snapshots/<commitId>.json`, `content/<digest>`, `originals/<digest><ext>`, `proxies/<digest>-preview-v1<ext>`, `covers/<digest>.jpg`, `bundles/…`, `deleted.json`, `deleted/<bookId>.json`, `remote.json`. Headers of both versions lie side by side in `snapshots/`, and blobs of both in `content/`.
- **Immutable records named by their content** or by a commit's ID. Nothing is replaced. A converted book's history still begins with its version 2 commits, and they are read for good: for the merge base, and to restore a version.
- **`remote.json` and tombstones**, version 1.
- **Facts and the mirror**: resolved per photo and per source, never a reason for a book to diverge ([0010](0010-sync-revisions-and-cloud-assets.md), [0015](0015-external-text-sources.md)).
- **The merge rules.** #617 and #626 are bugs in rules that both versions share. See [open question 6](#open-questions-for-the-maintainer).

### What the bridge does on meeting version 3

Read in the code of 1.1 as it is on `main` after #802 (#823), not run for this record:

- `readCommitHeader` (`src/sync-snapshot.ts`) throws `NewerSyncFormatError` for a header whose `version` is above 2. `remoteCommits` (`desktop/sync-remote.ts`) reads every header of a book, so **one version 3 commit anywhere in a book's history** makes the whole book one that a newer version synced. It is not skipped, which would hide a commit and make the Mac push a fork.
- The book's sync is then a state of its own (`newer`: "Needs ImageFlow 1.2" on a Mac that cannot run 1.2, "Needs an update" on one that can), not an error that is retried. `remoteBooks` lists it with `newer` and no tips, so the other books go on.
- Nothing is written: no pull, no push, and Clean Up leaves the book alone (`keptBlobs` in `desktop/sync-sweep.ts` answers "cannot be told" for such a book and deletes nothing of it).
- Releases before 1.1 refuse in the same places with the request to update.
- The local package on that Mac is untouched and still opens in 1.1, since it is a legacy book. `newerSyncMessage` (`src/newer-format.ts`) says "This Mac can no longer open or sync it". For a book that 1.2 converted on another Mac, that is true of syncing and not of the copy that is here. See [open question 8](#open-questions-for-the-maintainer).

## 9. The web viewer and the template library

**The viewer** (`viewer/`) reads commit headers and state blobs from CloudKit in the browser, with the Electron app's schemas (`commitHeaderSchema`, `stateBlobSchema`, `deriveTips` from `src/sync-snapshot.ts`).

- **Today it passes over a header it cannot read** (`viewer/main.ts`: "unreadable (newer ImageFlow?)", and it moves on). For a book with a version 3 tip it would show the last version 2 state as if it were the newest, or nothing. Unlike the apps, it does not stop. That must change before the first 1.2 that writes version 3: the viewer reads version 3, and a version it does not know is "saved by a newer ImageFlow", not skipped.
- It needs: the header of section 2; the blob of section 3; the entries of [0019](0019-book-format-8-source-locations.md) (a file's name and extension from `linked.name`; today from the path, `viewer/books.ts`); and not to compute a lowest format (`withBookFormat`). It goes on reading version 2, for books nobody converted.
- It needs no revision. It reads a tip and shows it.
- It is a web deployment, so it can ship first. A viewer that reads both versions is harmless while no version 3 exists.
- Its readers are the Electron app's TypeScript. When that goes from `main` (#794), the viewer's readers are its own, tested against the same fixtures as the Swift ones.

**The template library's sync** has records of its own ([0012](0012-sync-backend-and-library.md), section 6; `BookCore/Sync/TemplateRecords.swift`): an operation per change at `templates/operations/<template>/<revision>-<id>.json`, version 1, written as canonical JSON and a line feed; archives named by their digest; and `template-library-sync.json` in the app's settings, version 1. None of them holds a book, a book format or a commit header. **They do not change, and their version stays 1**, so 1.1 and 1.2 go on sharing one template library. A template is no book: [0019](0019-book-format-8-source-locations.md) changes no template API. What a template declares is gated by its own contract ([0006](0006-template-capabilities.md), [0007](0007-template-v1-baseline.md)). Whether a library record is ever ordered by a locale was not examined beyond that file.

## What changes

- `BookCore/Sync`: `CommitHeader` reads 2 and 3 and writes the one the book asks for; `StateBlob` versions 1 and 2; `StateRevision` gains the revision of section 4 and the projection `legacy`; `SyncState` holds a state with the version it is sent in, and its `givesBack` is two checks; `SyncDecision.make` compares by the version of each commit, and takes the form of 1.0.0-beta.32 only from the version 2 side; the version 2 code under one name.
- `BookCore/Merge`: `isAfter` by bytes; `mergeBooks` is given format 8 values, with the base converted; the comparison of sources ignores `name` and knows no path.
- `Sync/Engine`: a pull of version 3 writes the snapshot's manifests as they are; the pull that converts; the state "Converted on another Mac"; `PortableManifests.ordered` moves to the pull.
- `SaveLedger` and `CommitHeader`: the comments about JavaScript go. A label is at most 160 UTF-16 code units and whole characters, which is what `BookCheckpoint` does already; a title is as section 2 says.
- `viewer/`: as section 9.
- On acceptance, under [0010](0010-sync-revisions-and-cloud-assets.md): the canonical form is RFC 8785 (a note is there since this record was written); the portable revision of a format 8 book is section 4 here. Under [0012](0012-sync-backend-and-library.md), section 4: commit header version 3 and state blob version 2.

## Consequences

- For a converted book, sync has no step that knows about one Mac: no rewriting, no placeholder, no simulated other Mac.
- A book nobody edits with 1.2 is as it was, on disk and on the remote. A household with one Mac on 1.1 keeps syncing every book until somebody edits it on 1.2 and says yes.
- From the first version 3 commit of a book, every 1.1 Mac is out of that book's sync, and says so.
- The version 2 code stays in the app, frozen, for as long as unconverted books sync. That is the price of the first two rows of the table.
- The next change of the book format changes no revision.
- A record of version 3 is exactly one sequence of bytes for one value, and a reader holds writers to it.

## Deferred

- Deleting the version 2 writer ([open question 1](#open-questions-for-the-maintainer)).
- Carrying the order of members in a snapshot ([open question 7](#open-questions-for-the-maintainer)).
- The RFC's large file of number samples as a test (section 7).
- Sharing a book with another person (#440), which this layout leaves possible.
- The rules of the book schema that exist because of JavaScript (reserved keys, the names every object has: `BookSchema.inheritedNames`). They say what a valid book is in every format and are not part of the sync format.

## Built differently

- **A state is compared by the rules of both versions**, not only by that of the commit's: `SyncState.isNamed(by:)` asks whether the revision it is given is one that the state has by any rule. The revisions are digests of texts that begin with the version's own tag, so none is another's by accident, and whoever compares need not know which version the commit has.
- **The version 2 code is not under one name.** `SyncVersion` says which rule applies, and the files hold both: `StateRevision.inVersion2`, `.inVersion3` and `.ofBetaMerge`, `CommitHeader`, `StateBlob` and `SyncSchema` by version. `PortableManifests` and `StagedSnapshot` serve version 2 alone.
- **A line that has a version 3 commit anywhere is a converted one.** Every version this Mac then makes of the book is version 3, also where the tip is one of version 2.
- **A book that has nothing of its own is found by the content**, as before: the state last synced, or that of a tip. A legacy book that lacks a text it refers to counts as changed, and is asked about.
- **What sync leaves for the user to be told** (`home.json`, `convertedBySync`) is written with `locations.json`, before the book is touched. Both say nothing about a book that is still legacy, so a cut leaves one that means what it did. The notice is said once in the line at the bottom of the window, on the next opening for a book that was closed, and not in the sync status.
- **"Converted on another Mac" is looked at again** as slowly as a conflict is, and says nothing new; it is no error and no question comes from it. The question comes once for each opening, and with a click on the status or Sync Now. Agents see it as `unavailable`, with the reason in `detail`. An answer that was given to an edit before counts here too: the book is converted without another question.
- **Keep Both on a converted line** whose chosen version is one of version 2 sends that version anew as version 3.
- **The time of a joined commit of version 3** is that of its last parent cut to milliseconds, as a parent of version 2 may have another fraction.
- **A copy of a version from the remote** (one that no merge can join) that is written in format 8 has this Mac's location of each linked source that it has under the same key and the same name as the book. The others are there by name only, and nothing else in it is approved. In a copy in formats 1 to 7 nothing is approved, as before.
- **Beside a converted book a version 2 commit is kept as a copy in format 8**, and compared with what the conversion makes of the version. Of a book made by hand (an absolute path without `linked`, `linked: false`, a member `requires`) that is another state than the one the commit names. For the same reason the record of a version 2 commit that was taken in converted has the revision of the converted state: otherwise such a book would count as edited at once. A copy that does not hold what it is to hold is removed, with its state.
- **A book in format 8 counts as agreed to** (`BookHome.note` sets `accepted` for every one). So if manifests of formats 1 to 7 come back into it later, from a backup or from Git, they are converted without a question. That holds also where nobody was asked on this Mac, and only the user of another Mac had answered.
- **A Mac that has not converted the book, and has no edits in it, joins tips of both versions itself** when it sees them, and sends the join as version 3. Its own book is then converted by that commit, as by any other of version 3.
- **There is no command yet that restores an older synced version.** The row of section 6 is the rule for one. Today it applies to somebody who puts the manifests of such a version into the folder, where they are taken as any change on the disk.
- **The fixtures of version 3** are `canonical-rfc8785.json`, `order.json` and `v3/header.json`, `revision.json` and `pairing.json`. Merges have none of their own: the sync tests have books of format 8, and the engine's run a second time with books of format 3 (`LegacyFormatTests`), and the rows of section 6 are `FormatTransitionTests`.
- **The rows with a real bridge build were not run.** The reader that ImageFlow 1.1 has is represented by the schemas of version 2 alone (`FrozenReader`), which take every version 2 commit of these tests and refuse every one of version 3.
- **The viewer** has its own schemas of version 3 (`viewer/sync-format.ts`) and hands the renderer in `src/` linked sources in the form of version 2, as `src/` stays what ImageFlow 1.1 has. It lists a book of a newer version with its title, and opening it says why it cannot be shown. It does not check the canonical form. Its caches from before are read anew, since they have left out commits of version 3.
- **#617 and #626** were fixed in the Swift merge before.

## Open questions for the maintainer

Answered by the recommendations, which are built; 8 is about ImageFlow 1.1 and was not part of it.

1. **Does 1.2 write version 2 at all?** #805 says "only version 3 is written", and its table says that a legacy book "pushes and pulls version 2 as before". *Recommendation: the table is right* (section 1). The alternative is that an unconverted book syncs read-only, or not at all until it is converted: less code, but then sync, not an edit, forces the decision, and a photo's facts from this Mac never reach the others. If the version 2 writer stays, *recommendation:* delete it when 1.1 is no longer supported, and from then on an unconverted book is taken in by a pull and asked about before it is sent.
2. **A new revision, or version 2's for good?** A version 3 commit could keep recording `imageflow-book-state-1`, computed through the `legacy` projection. Section 5 would shrink to "the revisions are equal". *Recommendation: the new one.* The old one hashes a lowest format number, so it keeps the rule that [0019](0019-book-format-8-source-locations.md) ends alive inside every future commit, and it has to be thought about again at every later format.
3. **`bookFormat` in the header.** Not in #805. *Recommendation: add it*; it costs one integer and lets a list of books be honest without fetching blobs.
4. **A pull that converts without asking**, where this Mac has nothing of its own to lose (section 6). The table of #805 says so. *Recommendation: as written, with the notice, and no copy.* The user who wanted a copy for 1.1 was offered one where the book was converted. The alternative, asking on every Mac, stops a book's sync on each of them until somebody answers.
5. **Opening a book from the library whose tip is version 2.** *Recommendation: it is written as a legacy book, as today*, so that the one question of [0019](0019-book-format-8-source-locations.md) covers the local format and the sync line together. Written as format 8 straight away, the first edit would push version 3 without the user ever having been told.
6. **#617 and #626 before the version 3 fixtures.** *Recommendation: fix both first.* The golden merges of version 3 are made after them. Otherwise the new fixtures freeze the bugs, and version 3 has them for good ([0018](0018-native-app-swift-session.md) already holds #617 back from counting as expected).
7. **The order of members.** A snapshot does not carry the order of `photos.json`'s members, which Import Order goes by on each Mac (`PortableManifests.ordered`). "A snapshot is the book's state" is therefore true of the values, not of that order. *Recommendation: leave it in this cut* and decide it on its own; carrying it means an explicit list in the book, which is a format change of its own.
8. **The words of 1.1 for a book converted elsewhere.** "This Mac can no longer open or sync it" (`newerSyncMessage`) is shown for a book whose local copy 1.1 still opens. *Recommendation:* if 1.1.0 final is not tagged yet, say "can no longer sync it" in the sync message and keep "open" for `newerBookMessage`. After the tag it cannot be changed (#802).
9. **A reader that checks the canonical form** (sections 2 and 7). *Recommendation: yes, for version 3 only.*

## Tests that prove it

**Fixtures** (frozen files under `mac/Tests/BookCoreTests/Fixtures/sync/`, read by Swift and by the viewer's tests)

- `canonical-rfc8785.json`: the 24 number samples of Appendix B with their IEEE 754 bits, NaN and Infinity as refused, the object of section 3.2.2 with the bytes of 3.2.4, and the sorting object of 3.2.3 with its order. They replace the claim of section 7 by a test; `SnapshotTests.testCanonicalJSONAsTypeScript` stays for what the TypeScript wrote.
- `v3/header.json`: headers that are valid and, each with the reason, ones that are not: a capital hex digit in each ID field, a `createdAt` with no fraction and with six digits, a title of 401 scalar values, a repeated key, a space, a missing line feed, `bookFormat` missing, a key that is not known (newer), `version: 4` (newer).
- `v3/revision.json`: books with their `rev2`, their conversion, and their `rev3`, the worked example of section 5 among them with the three hashes given there. For each pair of states: whether they are equal by each rule. The exception of section 5 (a member that is not known in a linked reference) is a case.
- `v3/pairing.json`: a version 3 header with a blob of version 1, and the reverse, are refused.
- The version 2 fixtures as they are (`sync/`, `merge/`, `merge-rules/`): **pulled and merged as before**, with `isAfter` by bytes. No expected value changes.
- `order.json`: pairs of IDs and times with the order by bytes; and the statement of section 7 as a test that runs both comparisons over the IDs and times of every version 2 fixture and finds no difference.

**Per version** (`mac/Tests/BookCoreTests`)

- `givesBack`, version 2: unchanged tests. Version 3: a blob whose manifests are not a book, are not format 8, hold an absolute path, or do not read back as written, is not sent (`SnapshotRefused.notReadBack`).
- A converted book whose content is its last synced version 2 commit's is in sync; the same with a title changed is not.
- `convert` is the same from a book on disk with this Mac's paths, from one with placeholder paths, and from the snapshot.

**Each row of the table is a test with two stores** (`mac/Tests/SyncTests`, on the fake store and through `StoreConformance`), and each ends by comparing the two books and listing the remote:

1. A legacy book opened and synced on two native Macs: no byte of either book changes and no commit is added.
2. A legacy book with a new fact, and with a change made outside the app: a version 2 commit that the frozen fixtures' reader takes.
3. Convert by an edit: one version 3 commit after the version 2 tip. Undo the edit before syncing: none.
4. A version 2 commit into a converted book, unchanged and changed here.
5. A version 3 commit into a legacy book, unchanged: converted, its located sources still located, one notice, no question.
6. The same with unsynced changes: nothing is written until the answer; *Not Now* leaves the book, its state and the remote as they were, and another book syncs; *Convert* merges; *Keep a Copy and Convert* leaves a copy whose manifests are the bytes from before.
7. Two native Macs both convert offline and edit different things, then sync in both orders: the same tip, the same book on both, both edits in it.
8. The same with the same field edited: a conflict to decide, or two copies. Nothing is dropped.
9. Tips `C` (version 3) and `D` (version 2) after `T`: two native Macs join them at once and send one commit.
10. Restore a version 2 commit in a converted book: format 8, a version 3 commit, locations kept.
11. `SyncEngineCrashTests`: a crash at each step of the converting pull leaves a book that is legacy or converted, and the next sync finishes it.

**With a real bridge build** (#794), against a store that has a book with a version 3 tip and one without:

- The bridge refuses the first with the state of #802 and syncs the second. Listing the store before and after shows that it wrote nothing. Clean Up deletes nothing of the first.
- The bridge with offline edits and a version 2 tip pushes; a native Mac that has converted meanwhile joins the two (row 9 with a real writer of version 2).
- The bridge opens the copy that *Keep a Copy and Convert* made.

**The viewer** (`tests/`, with `tests/viewer-policy.test.ts`): a book with a version 3 tip is presented from that tip; a header of version 4 gives "saved by a newer ImageFlow" for that book and does not fall back to an older tip; a linked file's name and extension come from `linked.name`.

**The template library**: `LibrarySyncTests` and `TemplateBundleSyncTests` unchanged, and one test that a store written by this version's library sync is read by the version 1 reader of the fixtures.
