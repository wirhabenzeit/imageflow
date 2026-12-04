# 0015: External text sources: a mirror in the book, text providers and Markdown dialects

Status: accepted, 2026-12-04; both steps implemented (see [Implementation](#implementation)). Proposed 2026-12-03 (#400). Builds on [0004](0004-document-packages.md) (document packages), [0005](0005-linked-sources.md) (linked sources), [0010](0010-sync-revisions-and-cloud-assets.md) (sync snapshots and the portable book-state revision), [0011](0011-lightroom-classic.md) (source providers) and [0012](0012-sync-backend-and-library.md) (sync by reach). Motivated by the review of PR #399 (Obsidian notes as linked texts).

## Problem

Authors write book prose outside ImageFlow, most often as Markdown notes in an Obsidian vault, and want edits made there to reach the book. Today such a text can only be a linked file (`{ path, linked: true }` in `project.json`). Supporting even one such app well exposes three gaps.

1. **A linked text or parameter file exists only where its original is.**
   - `captureBookState` (`desktop/revisions.ts`) skips linked texts and files, so sync uploads neither their bytes nor a digest.
   - `portableManifests` (`src/sync-snapshot.ts`) reduces a linked path to its file name, and a pull writes an unlocated placeholder.
   - On a second Mac the text boxes are empty, Book check reports each text as an error, and **Locate Folder…** skips them, because `relinkFolder` knows synced digests for photos only.
   - The same happens on one Mac when the original's drive is unplugged or the package is moved by hand: the only copy of the content is the per-Mac source cache in the app data folder, which does not travel with the book.

2. **App specifics have no place to live.** PR #399 puts Obsidian's syntax into `src/markdown.ts`, an `obsidian` flag on `SourceStatus`, an `open-obsidian` action through seven renderer and IPC files, and a vault walk into the code that reads linked files. A second app would repeat all of it.

3. **Texts are outside the provider contract.** [0011](0011-lightroom-classic.md) covers photos only ("texts and files stay files"), so there is nothing to build a later text source on.

## Principles

1. **The book holds a complete copy of every text and parameter file it uses.** For a photo, sync carries a 1400 px preview and print needs the original. A text is different: its copy is the whole source, only possibly older. So the model for texts and files is *mirror and upstream*, not *preview and original*. A book renders and prints from its mirror; the link is how the mirror is kept up to date.
2. **One source seam, and Markdown at the centre.** Where a text comes from is a *text provider*. What a provider hands over, what the mirror holds and what the book prints is always Markdown with a YAML header. An app's own syntax is a *dialect* of that Markdown, named per text. Everything an app needs sits in one small module behind these two.
3. **What decides rendering is stored in the book, and plain Markdown is not redefined.** A text must print the same on a Mac that has no vault and after **Copy into Book**, so nothing about rendering is detected from the surroundings of a file at render time. A text without a dialect prints as plain Markdown does today. Syntax beyond that is opt-in per text, so 1.0 fixes no app's syntax for every book and a later dialect never changes how an existing text prints.
4. **Templates see blocks and metadata, never a source format.** This is already so: a composition receives `{ blocks, meta }` (`TextComposition`). Providers and dialects sit below that boundary, and the contract-1 block vocabulary stays closed.

## Decision

### 1. A mirror of every linked text and parameter file, in the package and in sync

- **In the package.** When a Mac reads a linked text or parameter file, it writes the bytes to `mirror/texts/<id><ext>` or `mirror/files/<id><ext>` in the `.imageflow` package, named by source ID so that there is one file per source and the package stays readable by hand. It records `{ digest, ext, observed }` for the source in `mirror.json` (`{ version, sources }`). An entry keeps keys this build does not know, as `project.json` does, so a later provider can record more with a mirror, such as what it left out of a text, without a new mirror format. `texts/` and `files/` stay what they are: document-owned, editable and counted in `bookStateRevision`. The mirror is derived state like `assets-meta.json`: outside the save journal, outside Undo and outside `bookStateRevision`.
- **A text's mirror is always Markdown.** `mirror/texts/<id>.md` holds Markdown with its metadata as a YAML header, whatever the source: it can be read by hand, and Copy into Book makes an editable text of it without a converter.
- **Written whole, checked on read.** A mirror file is written to a temporary file and renamed into place. Its bytes are checked against the digest in `mirror.json`; a file that does not match is treated as absent and read from the original or fetched from sync again.
- **Not a cache to clear.** A Mac that has the originals rebuilds `mirror/` and `mirror.json` on its next read. A Mac without them has the text nowhere else until its next pull.
- **In sync.** `StateBlob` gains the `sources` map of `mirror.json` as an optional field, and the bytes are content-addressed blobs under the book's existing `content/` prefix. The field is written only for a book that has linked texts or files, so other books stay readable by builds that do not know it. Because `stateBlobSchema` is strict, such a build refuses the snapshot with `NewerSyncFormatError` instead of dropping the mirror.
- **Who updates it.** A Mac that reads the live original uses its own reading and pushes it; a change in the original alone is pushed as changed photo facts are today. A Mac without the original takes the mirror of the snapshot it pulls. The mirror resolves per source and never makes a book diverge.
- **Versions.** Every snapshot carries the mirror map of its time. A named version restored on a Mac without the original shows the text as it was then; a Mac with the original shows the text as it is now, as today.
- **A source that is not on this Mac, or has moved:**
  - Spreads render and print from the mirror. This revises [0005](0005-linked-sources.md) for texts and parameter files: their mirror satisfies print. Book check reports one warning per reason, such as "3 texts are printed from their copy of 2 December; the source is not on this Mac", through `src/away-originals.ts`, which so far handles photos only.
  - The text is read-only in ImageFlow's Markdown editor until it is located here or copied into the book.
  - **Copy into Book** works from the mirror, on any Mac.
  - **Locate Folder…** relinks texts and files by file name and synced digest, as it does photos.
- **What this means for linking.** Linking a text now places its whole content in the package and, for a synced book, in the sync remote. The link dialog and the user guide say so. Only texts and files the book uses are mirrored, never a folder.
- **Limits.** The existing caps apply: 5 MB for a text and 20 MB for a parameter file.
- **Parameter files get the mirror and nothing else.** They have no syntax for a dialect, and **Edit in Default App** opens them. Dialects and file apps are for texts.

### 2. The text provider contract

Mirroring [0011](0011-lightroom-classic.md), in two halves. It is the one seam for where a text comes from.

- **Pure half (`src/`).** A text or file reference is read through a locator kind, with the `LocatorKind` shape of `src/source-locator.ts`, which includes its `reach` (`book`, `mac` or `online`, [0012](0012-sync-backend-and-library.md)): sync and refresh treat a text by its reach as they treat a photo. Two kinds exist: `package` (a relative path, reach `book`) and `linked` (`{ path, linked: true }`, reach `mac`). They read the reference shapes books have today, so this half changes no file.
- **Main-process half (`desktop/`).** Today's file code (`desktop/providers/files.ts`) moves behind this interface:

  ```ts
  export type TextObserved =
    | { state: 'available'; revision: string; modified?: string;
        /** Set by a provider whose texts are files: the host reads it in place. */
        file?: string;
        /** The app the text can be opened in, as `SourceStatus.openIn` carries it. */
        openIn?: { id: string; label: string } }
    | { state: Unavailable; problem: string };

  /** Markdown with the text's metadata as its YAML header. */
  export type TextRead =
    | { id: string; revision: string; body: string; name?: string }
    | { id: string; state: Unavailable; problem: string };

  export interface TextProvider<L extends Locator> {
    provider: L['provider'];
    /** Cheap: state and revision of each text, no content. */
    observe(book: string, refs: readonly SourceRef<L>[], options?: { signal?: AbortSignal }): Promise<TextObserved[]>;
    /** Content, asked for only when the revision differs from the known one. Left out by a provider of files. */
    read?(book: string, refs: readonly SourceRef<L>[], options: { signal: AbortSignal }): AsyncIterable<TextRead>;
    /** Left out by a provider that cannot tell when a text changes: the host observes again when the book opens, comes to the front or is exported. */
    watch?(book: string, refs: readonly SourceRef<L>[], changed: (ids: string[]) => void): () => void;
    repairs(state: Unavailable): readonly Repair[];
    /** Opens the text where it is written. Offered when `observe` answers `openIn`. */
    open?(book: string, ref: SourceRef<L>): Promise<void>;
  }
  ```

- **A provider hands over Markdown.** One whose source is not Markdown converts it, writes the metadata as the YAML header and reports what it left out. The host has one parser and one mirror format.
- **Opening a text has one path.** `SourceStatus.openIn` and one action (`open-app`) are all the UI knows; menus, `BoxContent` and `SourceInspector` have no branch per app. The provider answers both.
- **File apps are a helper of the file providers**, not a seam of their own. An app that owns files a book links, such as Obsidian with its vaults, is described in one file: whether a file is the app's, which dialect such a text is written in, and how to open it. The `linked` provider asks these for `openIn` and `open`, and an import asks them for the dialect.
  - To tell whether a file is an app's, a file app may test whether one fixed name exists in the folders above a file the user chose (`.obsidian`). It never lists or reads those folders. This is a narrow addition to [0005](0005-linked-sources.md).
- **The host owns** text IDs, the source cache, the mirror and its digests, source status, `away` notices, rendering, Book check and Copy into Book.
- **`read` has no implementation in 1.0.** It is in the contract so that checking and reading are separate from the start, which a source that is not a file needs (see [Direction](#direction-not-decided-here)).

### 3. Markdown dialects

A dialect is the syntax an app adds to Markdown, such as Obsidian's wikilinks, comments, highlights and callouts. It is pure, and one module is the only place that knows the syntax. How the renderer asks it is not part of this decision.

- **The dialect is stored with the text.** A text reference may name one: `{ path, linked: true, dialect: 'obsidian' }` for a linked text, `{ path, dialect: 'obsidian' }` for one in the book. A text without the key is plain Markdown and prints exactly as today.
  - This is **book format 6**, written only for a book that has such a text.
  - The dialect is book state: it counts in `bookStateRevision`, syncs, and setting it is one Undo step.
  - It is set when a text is linked or imported from a file an app claims (section 2), and kept by Copy into Book.
  - The Text Inspector shows it as **Syntax** and lets the user change it, for a note exported from its app or a vault that is not recognised.
  - A dialect a build does not know prints as plain Markdown and is kept.
- **Output stays inside the contract.** A dialect produces the five block types of `TextBlock` and the elements the CSS contract lists.
- **The markup is generic, the syntax is not.** The CSS contract gains `mark` for a highlight and `blockquote[data-callout]` with `p[data-callout-title]` for a callout, before the contract-1 baseline is fixed ([0008](0008-baseline-freeze-at-release.md)). They are documented as elements any text may contain where its syntax has them, not as Obsidian's. Which characters produce them is the dialect's, so no syntax is switched on for plain Markdown.
- **Not supported.** Embeds (`![[note]]`) are the one dialect feature that needs other files. They print nothing, as do images, and Book check says how many a text leaves out.

### 4. Renamed originals

A linked text or file that is missing at its path is looked for once in its own folder, by inode and extension, and followed when exactly one file matches. A rename that changes only the name's case is followed too. This is a property of the `linked` provider and the same for every app; it covers the common case, a note renamed with its title.

A note moved to another folder is not followed: it keeps rendering from the mirror and asks for **Locate…**. Nothing is searched beyond the file's own folder, so no approval reaches further than the folder of a file the user chose.

### 5. Wording fixed before the contract-1 freeze

- `BookText.title` is documented as the text's name, not its file name.
- `TextMeta` is documented as the text's metadata, which a Markdown text takes from its YAML header.
- `TextBlock.type` is a closed union in contract 1. Content a later source format has no block for is left out and reported, never passed through.

## What changes in PR #399

PR #399 has the right behaviour and the wrong places. Reworked onto this ADR:

| In #399 | Becomes |
| --- | --- |
| Obsidian syntax in `src/markdown.ts`, applied to every text | One dialect module (`src/dialects/obsidian.ts`), applied to texts that name the dialect. The renderer asks the text's dialect and names no app. |
| `printed()` in `src/source-items.ts` repeats the syntax rules | Calls the text's dialect (`printed`). |
| `SourceStatus.obsidian`, `asset-open-obsidian`, `open-obsidian` | `SourceStatus.openIn`, `asset-open-app`, `open-app`. |
| `desktop/obsidian.ts`, imported by `main.ts`, `project.ts` and `renamed-originals.ts` | One file app (`desktop/providers/file-apps/obsidian.ts`), asked through a registry by the file code and the import. |
| Every linked `.md` in a vault prints Obsidian syntax | Linking or importing a claimed file stores `dialect: 'obsidian'` (book format 6); the Inspector's **Syntax** control. |
| `renamedOriginal` walks the whole vault | The same-folder and case-only parts stay, without any knowledge of Obsidian. The vault walk is removed. |
| The revision of ADR 0005 names Obsidian | States the generic rule of section 4 and the allowance of section 2. |
| CSS contract: "from texts written in Obsidian" | `mark` and `blockquote[data-callout]` as elements any text may contain, with Obsidian's dialect as the one syntax that produces them today. |
| A text's `title` used in the Inspector, Book check and drag messages | Unchanged. |

Texts that are plain Markdown print as they do on `main`, so #399 no longer changes the output of existing books.

## Phasing

All of it lands before 1.0, in two steps. Both touch what 1.0 fixes: the CSS contract and book format 6 in the first, the sync snapshot and the package layout in the second.

1. **The Obsidian module (PR #399 reworked).** The dialect, the file app, `openIn`, the `dialect` key and format 6, section 4 and section 5. Moving the file-reading code behind `TextProvider` (`package` and `linked`) is a refactor that touches no Obsidian code and is a pull request of its own within this step.
2. **The mirror.** Section 1: the package folder, the `StateBlob` field, print from the mirror, `away` notices for texts and files, and Locate Folder… for them.

The first step does not depend on the second.

## Implementation

- **Step 1** is PR #399: `src/text-dialect.ts`, `src/dialects/`, `desktop/providers/file-apps/`, `SourceStatus.openIn`, the `dialect` key and book format 6. The file code is not behind `TextProvider` yet.
- **Step 2, in the package:** `src/mirror.ts` (the format of `mirror.json` and the file names) and `desktop/mirror.ts` (reading, checking and writing). A writable load mirrors what it read of each linked text and file and drops the mirror of a source that is no longer linked (`readContent` in `desktop/project.ts`). A load that cannot read an original takes the mirror, with `SourceStatus.away` `mirror` and the time the copy was read. What it settled beyond the text above:
  - `mirror.json` keys its entries by source key (`markdown:<id>`, `file:<id>`), since a text and a file may share an ID.
  - The mirror is written only while this process holds the book's writer lock, as `assets-meta.json` is, and never over a `mirror.json` of another version.
  - A book from before the mirror, opened without an original, is mirrored from what the per-Mac source cache still holds of it.
  - The mirror is read whether or not the original's location is approved on this Mac: it is the book's own content. The location stays unread.
  - In the app's Book check the finding is a note, like originals that are elsewhere, and counts neither as an error nor as a warning; `check_book` reports it as one warning (`source-mirrored`).
  - The Markdown editor does not open a mirrored text read-only: opening one explains why and offers **Copy into Book**.
  - Linking has no dialog, so what linking places in the package is said in the user guide.
- **Step 2, in sync:** `StateBlob.mirror` (`src/sync-snapshot.ts`), the rule per source (`mirrorWinner` in `src/mirror.ts`) and `desktop/sync-mirror.ts`, called from the sync engine. What it settled beyond the text above:
  - **The rule per source.** The same bytes on both sides need nothing. Otherwise the reading made later (`observed`) wins, and the snapshot's on a tie. A sync first mirrors every original this Mac can read now, so a changed original has a later time than any snapshot and goes up. A Mac that only took its mirror from a snapshot has that snapshot's time and never pushes it back. No per-Mac sync record is needed, so `sync.json` is unchanged.
  - **A Mac that reads an original never takes the snapshot's mirror of it.** Two Macs whose originals differ each show their own; the snapshot holds the reading made last, and neither pushes in turn.
  - **A later reading counts as ahead** in the sync status, so an edit of a note in its own app syncs by itself, as an edit of the book does. The push has the same book-state revision as its parent, as a push of photo facts has.
  - **The same holds without the remote.** The push after an idle wait, the push at close and the status after a reload compare `mirror.json` with the mirror of the snapshot the book last synced, which the process remembers from its last read of it. A reading to send makes a book ahead, never diverged.
  - **A push names only mirrored bytes that are on the remote.** Where a reading of this Mac is gone from the package by the time it uploads, the sync stops as for a book that changed during it.
  - **A reading is compared for the book as it is after a pull or merge**, so a text that the other Mac copied into the book or removed sends nothing.
  - **Taking the mirror is a step after the sync**, from the snapshot this Mac is at then, and never fails it. A download of a book takes the mirror of every linked text and file.
  - **Locate Folder…** finds a text or file by its file name and the mirrored digest. A parameter file found that way is approved with its own extension on a Mac that never approved it.
  - **A folder chosen with Locate Folder… is remembered** for the book on that Mac, and a linked text or file that arrives later through sync is located in it by itself, by the same rule (`locateInChosenFolders` in `desktop/source-actions.ts`, called by the document session after opening and after a sync that changed the book). This widens [0005](0005-linked-sources.md) (revised 2026-12-04): a Mac reads a file in such a folder that matches the book's record of it, and only files of a name looked for are read, to compare digests.
  - What the source cache kept of an original that is away is mirrored with the time its snapshot was made, not the time it was mirrored, so it never counts as later than a reading another Mac made since.
  - Named versions cannot be restored yet, so a snapshot's mirror is only ever taken from the snapshot a Mac is at.

## Direction (not decided here)

These were worked through to check that the provider contract holds. None is planned.

- **A named folder as a provider** (an Obsidian vault, an iA Writer library): a locator of a root name and a path relative to it, with each Mac mapping the root to a folder once. It would follow moves inside the root and resolve on a second Mac without Locate Folder…. It needs a new locator and broadens approval from a file to a folder ([0010](0010-sync-revisions-and-cloud-assets.md), named local roots). iA Writer fits it without code of its own, which is why Obsidian is not a provider itself.
- **A source that is not a file** (Bear, Apple Notes, Notion, Google Docs): a provider with `read` and `open`, usually without `watch`, and a locator with the app's own ID and reach `mac` or `online`. It converts what it reads to Markdown with a YAML header, names a dialect for syntax beyond plain Markdown (an existing one or one of its own), and records what it left out with the mirror entry.

## Alternatives considered

1. **Obsidian as plain linked files with its specifics in the core (PR #399 as drafted).** Rejected for gap 2, and because syntax applied to every text changes how existing books print.
2. **Obsidian as a provider with a vault locator.** Rejected for 1.0. Obsidian has no note ID and no rename record, so the provider would add only a folder mapping, which brings a per-Mac setup step and the question of identifying a note that was renamed and edited elsewhere. The mirror makes a lost link harmless, which removes the reason to solve that now.
3. **The mirror only in the sync remote** (the first draft of this ADR). Rejected: a book moved by hand, or opened while the original's drive is away, would still be empty.
4. **Copying linked texts into `texts/`.** Rejected: it mixes copies of external files with owned ones, counts them in `bookStateRevision` and Undo, and makes them editable in place.
5. **The mirror counts as "unavailable for print", as a photo's preview does.** Rejected: the mirror is the complete text, and blocking print on a Mac that has all of it protects nothing.
6. **The dialect detected at render time.** Rejected by principle 3.
7. **Following a note moved inside its vault** (PR #399 walks up to 20,000 vault entries for the file with the original's inode). Rejected for 1.0: with the mirror a missed move costs one Locate, and the walk was the only approval that reached beyond the file's own folder. It could return behind an optional `container(file)` of a file app that bounds the search.
8. **A second source format (`html`) for providers whose source is not Markdown** (an earlier draft). Rejected: the block vocabulary is a subset of Markdown, so converting in the provider loses nothing the book can show. One format keeps a single parser in the host, a uniform mirror and Copy into Book without a converter.
9. **App integrations as a seam beside text providers** (an earlier draft). Rejected: an online source opens from its locator, not from a file, so opening would have had two paths. Opening is a provider capability, and file apps are a helper of the file providers.
10. **Highlights and callouts as part of plain Markdown for every text.** Rejected: it would fix syntax taken from particular apps for all books at 1.0. The markup is generic; the syntax stays opt-in per text.
11. **The mirror's digests in `assets-meta.json`.** Rejected: its facts are photo-shaped (`width` and `height` are required) and sync reads every entry through the photo index. A file of its own leaves that schema and its consumers alone.
12. **Mirror files named by digest.** Rejected: files that never change in place suit a package kept in a file-sync folder slightly better, but they need garbage collection and cannot be read by hand. The per-Mac source cache already gives rendering its immutable snapshots.
13. **Reusing the photo `SourceProvider` for texts.** Rejected: it is shaped around dimensions, previews and full-resolution files. The pattern is shared, the interface is not.
