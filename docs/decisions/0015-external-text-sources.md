# 0015: External text sources, synced cached content and text providers

Status: proposed, 2026-12-02. Builds on [0005](0005-linked-sources.md) (linked sources), [0010](0010-sync-revisions-and-cloud-assets.md) (sync snapshots, named local roots and portable book-state revisions), [0011](0011-lightroom-classic.md) (source providers) and [0012](0012-sync-backend-and-library.md) (sync by reach). Motivated by the review of PR #399 (Obsidian Markdown notes as linked texts).

## Problem

Authors frequently write book prose outside ImageFlow — in Obsidian vaults, Markdown editors (iA Writer, Bear, Ulysses), Apple Notes, Notion or Google Docs — and want edits made there to flow into a book without manual copy-paste.

Today, [0011](0011-lightroom-classic.md) covers photos only (*"Texts and files stay files"*). External texts can only be linked as plain files (`{ path, linked: true }` in `project.json`). Looking closely at what it takes to support even a file-based app like Obsidian well exposes three structural gaps:

1. **Linked texts and parameter files do not survive multi-Mac sync.**
   Under [0010](0010-sync-revisions-and-cloud-assets.md), linked photos and provider photos (Lightroom Classic, Apple Photos) sync their `assets-meta.json` facts (including `digest`) and a 1400 px screen preview in `ProxyStore`. A second Mac without the originals can still lay out, crop and inspect the entire book; missing originals are grouped into a single quiet `away` note ("Needed for printing"), and **Locate Folder…** can batch-relink moved files by filename and synced digest.

   Linked texts and parameter files have none of this:
   - `captureBookState` (`desktop/revisions.ts`) skips every linked text and file, so no bytes and no digest are uploaded to the sync remote.
   - `portableManifests` (`src/sync-snapshot.ts`) strips each linked path down to its filename, and a pull on a second Mac writes `/imageflow-unlocated/<name>` (`state: 'unapproved'`).
   - On the second Mac, placed text boxes render **empty**, Book check flags each linked text as an error rather than a quiet `away` note (`src/away-originals.ts` handles photos only), and **Locate Folder…** skips them completely because `relinkFolder` (`desktop/source-actions.ts`) only reads synced digests for photos. Every synced linked text must be located one by one before the book even renders.

2. **Per-file approvals clash with apps that rename and move notes.**
   Under [0005](0005-linked-sources.md), a linked approval binds one canonical absolute path. Apps such as Obsidian rename a note's file whenever its title changes and move notes across folders inside a vault. Keeping notes linked without a vault-level approval forces either manual **Locate…** on every rename or carving out an exception in ADR 0005 to walk an unapproved ancestor directory tree and auto-approve moved paths.

3. **No provider or external-app seam for texts.**
   Wiring app-specific flags and actions (`SourceStatus.obsidian`, `open-obsidian`) across renderer menus, `BoxContent`, `SourceInspector`, `desktop.ts` and `desktop/project.ts` does not scale to a second text app (iA Writer, Bear, Logseq, Apple Notes, Notion, Google Docs) and leaves no place for truly non-file text sources that have stable non-path IDs, authentication, async fetching, HTML/block-to-Markdown conversion or `offline`/`needs-sign-in`/`denied` states.

## Principle

1. **Every source syncs enough state to render everywhere.**
   Extend ADR 0010's photo-preview contract to every source kind: a photo, Markdown text or parameter file — regardless of provider — syncs enough derived/cached state (outside the `.imageflow` working tree's owned `texts/` and `files/` folders) to render spreads, flow text, compute headings/excerpts and evaluate layouts on any Mac or web view. The live original remains authoritative on Macs that can reach it and remains required for final print.

2. **Markdown dialect belongs in the renderer, not in a provider.**
   Obsidian Markdown extensions (`[[wikilinks]]`, `%%comments%%`, `==highlights==`, callouts) are properties of the text syntax, not of a live link to a vault. Rendering them globally in `src/markdown.ts` ensures that **Copy into Book** or importing a standalone `.md` exported from Obsidian, Logseq or Bear continues to print identically instead of reverting to raw brackets when detached from its source app.

3. **Keep file-based roots and non-file providers under one lightweight contract, separate from photo rendering.**
   Photo providers (`desktop/source-provider.ts`) exist around pixels: dimensions, EXIF, 1400 px `ProxyStore` previews and on-demand full-resolution `materialize`. Texts have none of that. A text provider contract should be small, pure UTF-8 Markdown + metadata, and validated on paper against truly non-file apps (Apple Notes, Notion) before locking it in — not designed solely around Obsidian's filesystem quirks.

## Decision

### 1. Synced read-only cached snapshots for non-package texts and parameter files

Consistent with [0010](0010-sync-revisions-and-cloud-assets.md), linked and provider-backed texts are **never** copied into the `.imageflow` package's `texts/` or `files/` directories. Those directories remain exclusively for document-owned, locally editable files counted in `bookStateRevision`.

Instead, ImageFlow syncs a derived read-only cached snapshot for every non-package text and parameter file, paralleling photo proxies:

- **Derived metadata and content-addressed blobs.** When a Mac reads an available linked or provider-backed text or parameter file, it records its content SHA-256 `digest` (and, where applicable, provider `revision` and observation time) in derived metadata outside the two-manifest save journal and outside `bookStateRevision`. Sync uploads the UTF-8 bytes once as a content-addressed preview blob under the book's remote prefix (distinct from owned `content/` blobs, or referenced by a dedicated `cachedSources` / `textPreviews` map on `StateBlob`).
- **Per-source auto-resolve.** Like `assets-meta.json` for photos, cached text snapshots never cause book-level merge conflicts: a Mac with an available live original updates the snapshot on its next sync.
- **Behaviour on a Mac without the original:**
  - Spreads render from the cached snapshot — text flow, pagination, frontmatter `meta`, headings, excerpts, word counts and file-parameter inputs (such as GPX tracks) all work without the original on disk.
  - Availability remains honest: the source is still unavailable for print, and `src/away-originals.ts` extends its single-line `away` grouping beyond photos (`other-mac`, `vault`, `offline`, etc.) so a laptop without the external text source sees one quiet note rather than per-box errors.
  - **Strictly read-only while away.** ImageFlow's Markdown editor refuses edits to a cached-only text until the original is located on this Mac or copied into the book (**Copy into Book**), preventing silent edit forks against an external source.
  - **Locate Folder… works for synced texts and files.** Because the synced digest is now known on Mac B, `relinkFolder` (`desktop/source-actions.ts`) can batch-relink moved or synced linked texts and parameter files just as it does for linked photos.
- **Size and schema compatibility.** Existing UTF-8 and size caps apply (5 MB for Markdown, 20 MB for parameter files). Because `stateBlobSchema` (`src/sync-snapshot.ts`) is `.strict()`, adding an optional field for cached source snapshots cleanly triggers `NewerSyncFormatError` on older builds rather than silently dropping data.

### 2. Why Obsidian is a named local root, not a Lightroom-style rendering provider

Comparing the four classes of external sources clarifies why Obsidian should neither be forced into the photo `SourceProvider` interface nor left as an ad-hoc flag on `linked` files:

| Dimension | Plain `linked` file | Obsidian / named local root | Non-file text app (Apple Notes, Notion, Bear, Google Docs) | Photo provider (Lightroom, Apple Photos) |
| --- | --- | --- | --- | --- |
| Storage on disk | Arbitrary single file | Plain `.md` files inside an approved folder/vault | Database, native API or cloud service | Parametric RAW catalog / PhotoKit library |
| Stable ID across renames | None (path + local inode) | None built-in (vault-relative path + local inode) | Native UUID / page ID / `x-coredata://` ID | Catalog UUID / `PHCloudIdentifier` |
| Render / materialization | None (direct UTF-8 read) | None (direct UTF-8 read) | API/DB fetch + HTML/block → Markdown | 1400 px preview + on-demand full-res render |
| Works while app is closed | Yes | Yes | Depends (cloud API yes; AppleScript/local IPC no) | No (Lightroom) / Yes (PhotoKit) |
| Multi-Mac identity | Filename only (`/imageflow-unlocated/`) | Vault/root name + **vault-relative path** | Portable provider ID | Portable catalog UUID / cloud ID |
| Trust boundary | Per-file approval ([0005](0005-linked-sources.md)) | Explicit per-Mac root/vault approval ([0010](0010-sync-revisions-and-cloud-assets.md)) | App permission or OAuth account | Loopback token / PhotoKit entitlement |

Obsidian has no built-in note UUID (even `obsidian://open` addresses notes by path or `vault` + `file`) and needs no plugin or rendering engine. What it *does* have is a **shared vault folder** whose **vault-relative paths** (`Portugal/03.11. Odeceixe.md`) stay identical across Macs synced via Obsidian Sync, iCloud Drive, Dropbox, Syncthing or Git.

Modelling Obsidian vaults as **named local roots** (the `local-root` direction already sketched in [0010](0010-sync-revisions-and-cloud-assets.md), section 4):

- **Portable locator:** stores the root/vault identity and the root-relative path (e.g. `Portugal/03.11. Odeceixe.md`), never a machine-local absolute path.
- **Explicit per-Mac approval:** each Mac approves the local folder for a vault/root once in **Settings → Sources** (or via a one-time **Locate Vault…** prompt on a synced book). On macOS, `~/Library/Application Support/obsidian/obsidian.json` may be inspected to *suggest* matching vaults in that picker, but never to grant read access silently (two Macs can easily have unrelated vaults both named `Notes`).
- **Clean ADR 0005 boundary:** reading, watching and following in-vault renames/moves stay strictly confined within the user-approved root (`realpath` containment, no symlink traversal out, runtime `dev` + `ino` match). No unapproved ancestor-directory walk is required.
- **Cross-Mac renames:** when Mac A follows a local rename inside the vault and updates the vault-relative path in `project.json`, syncing carries the new relative path to Mac B automatically. (Renames arriving from another device via Obsidian Sync, iCloud Drive or Git create a new inode on disk and remain outside inode tracking.)

### 3. A lightweight `TextLocatorKind` and `TextProvider` contract

Mirroring the pure/main-process split of [0011](0011-lightroom-classic.md):

1. **Pure half (`src/`):** `TextLocatorKind<L>` with the same shape as `LocatorKind` (`provider`, `reach`, `fields`, `read`, `write`, `portable`, `shared`, `adopt`, `key`, `name`), covering `package` (owned `texts/*.md`), `linked` (single approved path), named roots / `obsidian`, and future non-file providers. Non-file locators in `project.texts` gate on a book format bump (format 6 in `src/project.ts`, mirroring format 4 for non-file photos).
2. **Main-process half (`desktop/`):** `TextProvider<L>` — intentionally smaller than photo `SourceProvider`:
   - `observe(book, refs, options)` → `available` with `{ revision, modified?, file }` (read in place by the host) or `{ revision, modified?, text }` (UTF-8 Markdown produced by the provider), or `Unavailable` (`missing`, `unreadable`, `denied`, `unapproved`, `offline`, `needs-sign-in`).
   - `watch(book, refs, changed)` → returns unsubscribe function.
   - `repairs(state)` → subset of `locate`, `locate-folder`, `locate-root`, `launch`, `sign-in`, `allow`.
   - `open?(book, ref)` → opens the note in its native app or browser (`obsidian://open?…`, `notion://…`, `bear://…`, Notes).
3. **Provider-agnostic UI seam (`SourceStatus.openIn`):**
   Rather than adding per-app booleans (`SourceStatus.obsidian`) and per-app actions (`open-obsidian`, `asset-open-obsidian`) across renderer files, `SourceStatus` (`src/source-locations.ts`) carries a generic optional descriptor:

   ```ts
   /** External app that owns or edits this source and can open it directly (e.g. Obsidian, Bear, Notion). */
   openIn?: { id: string; label: string };
   ```

   One generic command (`'asset-open-app'`) and IPC action (`action: 'open-app'`) use `showContextMenu`'s existing dynamic label override (`src/App.tsx`). Menus, `BoxContent` and `SourceInspector` render the button whenever `status.openIn` is present and contain zero provider-specific branches.

4. **Host responsibilities:** stable `tx-…` IDs, `SourceStore` snapshots, synced read-only cached snapshots, `away` notices, **Copy into Book** (converts any text provider to `package`), Markdown rendering (including Obsidian syntax) and print checks. Templates never see providers — only Markdown text and `meta`.

### 4. Fit check against non-file text providers (on paper)

Before committing to `TextProvider`, check that genuinely non-file apps fit without host changes (just as [0011](0011-lightroom-classic.md) checked Immich on paper before building Lightroom):

- **Apple Notes:** locator `{ notes: { id, name? } }` (CoreData/Note identifier); `reach: 'mac'` (resolves on Macs sharing the same iCloud Notes account); `observe` reads via macOS Automation or a native helper and converts note HTML to Markdown; failure states map to `denied` (`allow`), `missing` and `offline`; `open` reveals the note in Notes.
- **Notion / Google Docs:** locator `{ notion: { pageId, name? } }` or `{ gdocs: { fileId, name? } }`; `reach: 'online'` (any signed-in Mac can refresh and print); `observe` fetches via authenticated REST API using local credentials and converts blocks/HTML to Markdown, keying `revision` on the API's last-edited timestamp or ETag; failure states map to `needs-sign-in` (`sign-in`), `offline` and `missing`; `open` opens the document URL.
- **Bear / Ulysses:** locator with stable note/sheet UUID; `reach: 'mac'`; `open` uses `bear://` / `ulysses://` URLs.

All three fit `TextProvider` + synced cached snapshots cleanly without adding pixel/proxy concepts or leaking provider logic into `src/` UI components.

## Phasing and relationship to PR #399 and 1.0

Because the 1.0 template and MCP contracts were just frozen (#397), format-level changes (`StateBlob` and book format 6) should be landed deliberately rather than rushed behind a single-app feature:

- **Phase 0 (now, zero format changes):**
  - Land provider-independent **Obsidian Markdown printing** (`[[wikilinks]]`, `%%comments%%`, `==highlights==`, callouts) and consistent heading/`title` naming across the UI (including `SourceInspector`).
  - If lightweight **Open in Obsidian** for linked `.md` files ships ahead of full text providers, wire it through the generic `SourceStatus.openIn` + `open-app` seam and a small main-process `desktop/` integration registry rather than hardcoding `obsidian` across the renderer.
- **Phase 1 (Synced cached snapshots for linked texts & parameter files):**
  - Add read-only cached snapshots and synced digests for non-package texts and parameter files to `StateBlob`, extend `away` notices beyond photos, enforce read-only behaviour on cached-only texts, and enable **Locate Folder…** for synced texts/files. This fixes multi-Mac sync for *all* linked texts and parameter files without changing `project.json`'s book format.
- **Phase 2 (`TextLocatorKind`, `TextProvider` and named local roots / Obsidian vaults):**
  - Introduce book format 6 for provider-tagged text locators, **Settings → Sources** vault/root approval and mapping, and root-scoped rename/move following.
- **Phase 3 (First non-file text provider, e.g. Apple Notes or Notion):**
  - Exercise async fetch, auth/`offline`/`denied` states and HTML/block-to-Markdown conversion against the `TextProvider` contract.

## Alternatives considered

1. **Keep Obsidian as plain `linked` files with ad-hoc hooks (PR #399 as drafted).**
   Fastest path for single-Mac Obsidian use and requires no format bump or Settings setup, but leaves multi-Mac sync broken for linked texts (blank spreads and broken `Locate Folder…`), carves out an unapproved vault-walk exception in ADR 0005, and hardcodes `obsidian` across seven renderer/IPC files.
2. **Copy linked texts into the `.imageflow` package's `texts/` folder as a fallback.**
   Rejected. Mixing cached snapshots of external files into `texts/` blurs ownership, pollutes `bookStateRevision` and Undo, risks accidental edits to a linked note inside ImageFlow's Markdown editor, and contradicts ADR 0010's separation of working-tree book state from derived sync caches.
3. **Reuse photo `SourceProvider` directly for texts.**
   Rejected. Photo `SourceProvider` is shaped around dimensions, EXIF, 1400 px `ProxyStore` renditions and batched full-resolution `materialize`. Sharing the *pattern* (`LocatorKind`, `reach`, `Unavailable`, `repairs`, `SourceStatus.openIn`) while keeping `TextProvider` focused on UTF-8 text avoids dead abstractions.

## Open questions

To settle before moving this ADR from `proposed` to `accepted`:

1. **Synced cached snapshot placement:** Should cached non-package text/file digests live in a generalized `assets-meta.json` (currently photo-only) or in a sibling metadata map on `StateBlob` (e.g. `cachedTexts` / `cachedFiles`)?
2. **Obsidian vault locator vs. generic `local-root`:** Should Obsidian have its own locator tag (`{ obsidian: { vault, path } }`) with its own `SourceBadge` icon and Settings card, or use a generic named `local-root` (`{ root: { id, path } }`) that detects `.obsidian` for `openIn` and vault-wide rename following?
3. **Auto-promotion on drop/import:** When a user drops or imports a `.md` file from inside an already-approved Obsidian vault, should ImageFlow automatically store a vault locator (as Apple Photos intercepts drops from `.photoslibrary`, [0013](0013-apple-photos.md)), or require an explicit **Import from Obsidian…** action?
4. **In-vault rename tracking across synced devices:** Local `rename()` preserves the inode, but renames synced via Obsidian Sync, iCloud Drive or Git create a new inode. Inside an approved vault, should ImageFlow remain strictly inode-based (falling back to explicit Locate), or optionally support a user-supplied frontmatter ID?
5. **Parameter files (`project.files`):** Should Phase 1 (synced cached snapshots) cover linked parameter files (GPX, JSON, CSV) alongside linked Markdown texts, and should Phase 2's named `local-root` locator apply to parameter files too?
6. **Release timing relative to 1.0:** Ship Phase 0 before 1.0 and hold Phases 1–2 for 1.1, or include Phase 1 (synced cached snapshots for linked texts/files) before 1.0 so linked texts work cleanly with sync at launch?
