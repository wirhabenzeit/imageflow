# 0015: External text sources: a mirror in the book, text providers and dialects

Status: proposed, 2026-12-03. Builds on [0004](0004-document-packages.md) (document packages), [0005](0005-linked-sources.md) (linked sources), [0010](0010-sync-revisions-and-cloud-assets.md) (sync snapshots and the portable book-state revision), [0011](0011-lightroom-classic.md) (source providers) and [0012](0012-sync-backend-and-library.md) (sync by reach). Motivated by the review of PR #399 (Obsidian notes as linked texts).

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
2. **Three small seams, and the core owns everything between them.** Where a text's bytes come from (a *text provider*), how its syntax reads (a *dialect*), and which app it can be opened in (an *app integration*) are independent. Everything an app needs sits in one module that implements one or more of them.
3. **What decides rendering is stored in the book.** A text must print the same on a Mac that has no vault and after **Copy into Book**. Nothing about rendering is detected from the surroundings of a file at render time.
4. **Templates see blocks and metadata, never a source format.** This is already so: a composition receives `{ blocks, meta }` (`TextComposition`). The seams sit below that boundary, and the contract-1 block vocabulary stays closed.

## Decision

### 1. A mirror of every linked text and parameter file, in the package and in sync

- **In the package.** When a Mac reads a linked text or parameter file, it writes the bytes to `mirror/texts/<id><ext>` or `mirror/files/<id><ext>` in the `.imageflow` package, named by source ID so that there is one file per source and the package stays readable by hand. It records `{ digest, ext, observed }` for the source in `mirror.json` (`{ version, sources }`). `texts/` and `files/` stay what they are: document-owned, editable and counted in `bookStateRevision`. The mirror is derived state like `assets-meta.json`: outside the save journal, outside Undo and outside `bookStateRevision`.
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
- **Parameter files get the mirror and nothing else.** They have no syntax for a dialect, and **Edit in Default App** opens them. Sections 3 and 4 are for texts.

### 2. The text provider contract

Mirroring [0011](0011-lightroom-classic.md), in two halves.

- **Pure half (`src/`).** A text or file reference is read through a locator kind, with the `LocatorKind` shape of `src/source-locator.ts`. Two kinds exist: `package` (a relative path) and `linked` (`{ path, linked: true }`). They read the reference shapes books have today, so this half changes no file.
- **Main-process half (`desktop/`).** Today's file code (`desktop/providers/files.ts`) moves behind this interface:

  ```ts
  export type TextObserved =
    | { state: 'available'; revision: string; modified?: string;
        /** Set by a provider whose texts are files: the host reads it in place. */
        file?: string }
    | { state: Unavailable; problem: string };

  export type TextRead =
    | { id: string; revision: string; format: 'markdown'; body: string; name?: string; meta?: TextMeta }
    | { id: string; state: Unavailable; problem: string };

  export interface TextProvider<L extends Locator> {
    provider: L['provider'];
    /** Cheap: state and revision of each text, no content. */
    observe(book: string, refs: readonly SourceRef<L>[], options?: { signal?: AbortSignal }): Promise<TextObserved[]>;
    /** Content, asked for only when the revision differs from the known one. Left out by a provider of files. */
    read?(book: string, refs: readonly SourceRef<L>[], options: { signal: AbortSignal }): AsyncIterable<TextRead>;
    watch(book: string, refs: readonly SourceRef<L>[], changed: (ids: string[]) => void): () => void;
    repairs(state: Unavailable): readonly Repair[];
  }
  ```

- **The host owns** text IDs, the source cache, the mirror and its digests, source status, `away` notices, rendering, Book check and Copy into Book.
- **`read` has no implementation in 1.0.** It is in the contract so that checking and reading are separate from the start, which a source that is not a file needs (see [Direction](#direction-not-decided-here)).

### 3. Dialects

A dialect is the syntax an app adds to Markdown. It is pure, lives in `src/dialects/<id>.ts`, and is the only place that knows the syntax.

```ts
export interface TextDialect {
  id: string;
  label: string;
  /** Blanks or replaces syntax before parsing, without moving any offset: the flow and the editors count from the file. */
  prepare?(body: string): string;
  /** The value of a parsed text node or URL as it prints: what `prepare` replaced, put back. */
  text?(value: string): string;
  /** The children of one node with the dialect's inline syntax resolved. */
  inline?(children: readonly RootContent[]): DialectInline[];
  /** A blockquote the dialect gives a meaning of its own, such as a callout; undefined for any other. */
  quote?(node: Blockquote): DialectQuote | undefined;
  /** A source text as it prints, for excerpts and word counts, which do not parse it. */
  printed?(text: string): string;
}
```

- **Output stays inside the contract.** A dialect produces the five block types of `TextBlock` and the elements the CSS contract lists. The Obsidian dialect adds `mark` and `blockquote[data-callout]` with `p[data-callout-title]` to that list, before the contract-1 baseline is fixed ([0008](0008-baseline-freeze-at-release.md)).
- **The dialect is stored with the text.** A text reference may name one: `{ path, linked: true, dialect: 'obsidian' }` for a linked text, `{ path, dialect: 'obsidian' }` for one in the book. A text without the key is plain Markdown and prints exactly as today.
  - This is **book format 6**, written only for a book that has such a text.
  - The dialect is book state: it counts in `bookStateRevision`, syncs, and setting it is one Undo step.
  - It is set when a text is linked or imported from a file an app integration claims (section 4), and kept by Copy into Book.
  - The Text Inspector shows it as **Syntax** and lets the user change it, for a note exported from its app or a vault the integration does not recognise.
- **Not supported.** Embeds (`![[note]]`) are the one dialect feature that needs other files. They print nothing, as do images, and Book check says how many a text leaves out.

### 4. App integrations

An integration is what ImageFlow knows about an app that owns files: `desktop/integrations/<id>.ts`.

```ts
export interface AppIntegration {
  id: string;
  label: string;
  /** The dialect a text of this app is written in. */
  dialect?: string;
  /** The file extensions the app's files have. A file with another is never asked about. */
  extensions: readonly string[];
  /** Whether a file is one of this app's, such as a note in a vault. */
  claims(file: string): Promise<boolean>;
  /** Opens the file in the app. */
  open(file: string): Promise<void>;
}
```

- **One generic seam in the UI.** `SourceStatus` carries `openIn?: { id: string; label: string }`. One command (`asset-open-app`) and one action (`open-app`) use the label; menus, `BoxContent` and `SourceInspector` have no branch per app.
- **What `claims` may look at.** This is a narrow addition to [0005](0005-linked-sources.md): for a linked file the user approved, an integration may test whether one fixed name exists in the folders above it (`.obsidian` for Obsidian). It never lists or reads those folders.
- **The Obsidian integration** is `claims` (a folder above the file holds `.obsidian`), `open` (`obsidian://open?path=…`) and `dialect: 'obsidian'`. Together with `src/dialects/obsidian.ts` it is all of Obsidian in the app.

### 5. Renamed originals

A linked text or file that is missing at its path is looked for once in its own folder, by inode and extension, and followed when exactly one file matches. A rename that changes only the name's case is followed too. This is a property of the `linked` provider and the same for every app; it covers the common case, a note renamed with its title.

A note moved to another folder is not followed: it keeps rendering from the mirror and asks for **Locate…**. Nothing is searched beyond the file's own folder, so no approval reaches further than the folder of a file the user chose.

### 6. Wording fixed before the contract-1 freeze

- `BookText.title` is documented as the text's name, not its file name.
- `TextMeta` is documented as the text's metadata, which a Markdown text takes from its YAML header.
- `TextBlock.type` is a closed union in contract 1. Content a later source format has no block for is left out and reported, never passed through.

## What changes in PR #399

PR #399 has the right behaviour and the wrong places. Reworked onto this ADR:

| In #399 | Becomes |
| --- | --- |
| Obsidian syntax in `src/markdown.ts`, applied to every text | `src/dialects/obsidian.ts` behind `TextDialect`, applied to texts that name the dialect. Its `prepare`, `restore`, `inline` and `calloutOf` are the hooks `prepare`, `text`, `inline` and `quote`. |
| `printed()` in `src/source-items.ts` repeats the syntax rules | Calls the text's dialect (`printed`). |
| `SourceStatus.obsidian`, `asset-open-obsidian`, `open-obsidian` | `SourceStatus.openIn`, `asset-open-app`, `open-app`. |
| `desktop/obsidian.ts`, imported by `main.ts`, `project.ts` and `renamed-originals.ts` | `desktop/integrations/obsidian.ts` behind `AppIntegration`; the three callers ask the registry. |
| Every linked `.md` in a vault prints Obsidian syntax | Linking or importing a claimed file stores `dialect: 'obsidian'` (book format 6); the Inspector's **Syntax** control. |
| `renamedOriginal` walks the whole vault | The same-folder and case-only parts stay, without any knowledge of Obsidian. The vault walk is removed. |
| The revision of ADR 0005 names Obsidian | States the generic rule of section 5 and the allowance of section 4. |
| CSS contract: "from texts written in Obsidian" | "from texts in the Obsidian dialect". |
| A text's `title` used in the Inspector, Book check and drag messages | Unchanged. |

Texts that are plain Markdown print as they do on `main`, so #399 no longer changes the output of existing books.

## Phasing

All of it lands before 1.0, in two steps. Both touch what 1.0 fixes: the CSS contract and book format 6 in the first, the sync snapshot and the package layout in the second.

1. **Seams and the Obsidian module (PR #399 reworked).** `TextDialect`, `AppIntegration`, `openIn`, the `dialect` key and format 6, section 5 and section 6. Moving the file-reading code behind `TextProvider` (`package` and `linked`) is a refactor that touches no Obsidian code and is a pull request of its own within this step.
2. **The mirror.** Section 1: the package folder, the `StateBlob` field, print from the mirror, `away` notices for texts and files, and Locate Folder… for them.

The first step does not depend on the second.

## Direction (not decided here)

These were worked through to check that the seams hold. None is planned.

- **A named folder as a provider** (an Obsidian vault, an iA Writer library): a locator of a root name and a path relative to it, with each Mac mapping the root to a folder once. It would follow moves inside the root and resolve on a second Mac without Locate Folder…. It needs a new locator and broadens approval from a file to a folder ([0010](0010-sync-revisions-and-cloud-assets.md), named local roots). iA Writer fits it without code of its own, which is why Obsidian is not a provider itself.
- **A source that is not a file** (Bear, Apple Notes, Notion): a provider with `read`, a locator with the app's note ID, and for Notion a second `format` (`html`) that the host reduces to the block vocabulary. `meta` then comes from the provider, and `read` reports what it left out.

## Alternatives considered

1. **Obsidian as plain linked files with its specifics in the core (PR #399 as drafted).** Rejected for gap 2, and because syntax applied to every text changes how existing books print.
2. **Obsidian as a provider with a vault locator.** Rejected for 1.0. Obsidian has no note ID and no rename record, so the provider would add only a folder mapping, which brings a per-Mac setup step and the question of identifying a note that was renamed and edited elsewhere. The mirror makes a lost link harmless, which removes the reason to solve that now.
3. **The mirror only in the sync remote** (the first draft of this ADR). Rejected: a book moved by hand, or opened while the original's drive is away, would still be empty.
4. **Copying linked texts into `texts/`.** Rejected: it mixes copies of external files with owned ones, counts them in `bookStateRevision` and Undo, and makes them editable in place.
5. **The mirror counts as "unavailable for print", as a photo's preview does.** Rejected: the mirror is the complete text, and blocking print on a Mac that has all of it protects nothing.
6. **The dialect detected at render time.** Rejected by principle 3.
7. **Following a note moved inside its vault** (PR #399 walks up to 20,000 vault entries for the file with the original's inode). Rejected for 1.0: with the mirror a missed move costs one Locate, and the walk was the only approval that reached beyond the file's own folder. It could return behind an optional `container(file)` of `AppIntegration` that bounds the search.
8. **The mirror's digests in `assets-meta.json`.** Rejected: its facts are photo-shaped (`width` and `height` are required) and sync reads every entry through the photo index. A file of its own leaves that schema and its consumers alone.
9. **Mirror files named by digest.** Rejected: files that never change in place suit a package kept in a file-sync folder slightly better, but they need garbage collection and cannot be read by hand. The per-Mac source cache already gives rendering its immutable snapshots.
10. **Reusing the photo `SourceProvider` for texts.** Rejected: it is shaped around dimensions, previews and full-resolution files. The pattern is shared, the interface is not.
