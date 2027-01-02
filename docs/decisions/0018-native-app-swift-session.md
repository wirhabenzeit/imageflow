# 0018: In the native Mac app, Swift owns the book and Chromium draws it

Status: accepted, 2026-12-22 (#612), and in force. Books run on the Swift session since #702; the Node document service was removed on 2026-12-27 (#726). Of the checks under [Before switching over](#before-switching-over), three are still open: a large-book performance check in CI, preview, check and export in a signed packaged build, and the memory measured again (#727).

## Context

The native Mac app (`mac/`) was built as an AppKit shell around the Electron app's parts: the editor page in Chromium (CEF), and a Node "document service" that owns each open book, applies and saves every edit, and reaches Apple Photos, Lightroom and the file system for the shell. On a real book of 43 sheets and 1,193 pictures this was slower than Electron in most respects and used about three times its memory (#612, measurements of 21 December). Each edit sent a save request of about 233 KB to the service and got a summary of about 1.3 MB back, and the page remounted one or two sheets.

Three things changed the question since the service was designed:

- The native app replaces the Electron app and ships as its update. No Mac goes back, and no book has to stay editable by both. Sharing the TypeScript command implementation between two apps is therefore no longer a requirement.
- A future iPad app is wanted. Neither Node nor a JIT-compiled JavaScript engine is available to it.
- Experiments (#612). Correctness was checked on six books, the real one among them:
  - The sync merge (`mergeBookStates`) ported to Swift matched the TypeScript on 3,136 of 3,136 cases, and on 5,270 further cases generated from other seeds.
  - Three commands ported to Swift replayed 927 of 927 recorded cases byte for byte.

  Timings are from the real book alone:
  - A validated book kept in memory in Swift applies an edit in 7.5–28 µs and describes the change in 65–600 bytes. The best JavaScript host (JavaScriptCore with JIT) took 0.9 ms per edit, Node 2.5 ms, JavaScriptCore without JIT 6.6 ms; about 90 % of that is validating the whole book on every edit, which is a property of the design and not of the language.
  - With the editor page handing its edits to a Swift session, the median time from input to visible update fell from 735 to 83 ms for a layout switch, from 253 to 84 ms for a drop and from 923 to 82 ms for undo (Electron: 140, 152 and 149 ms), with no sheet remounted and about 350 bytes sent and at most 1,161 returned. Swift's part and both crossings take 1–2 ms; the rest is the page drawing. These timings were taken on a busy machine and are to be repeated on a quiet one.

## Decision

1. **Swift owns the live book.** One session per open book, in the app's process, holds the validated book in memory and is the only writer of its folder. It owns opening, saving, the journal, the lock, recovery, undo history, outside changes, sync and its merge, the picture providers (Apple Photos, Lightroom, files) with their previews and change detection, and permissions. It uses the platform's own tools for these (`NSDocument`, `NSFileCoordinator`, FSEvents, PhotoKit, ImageIO, CloudKit), not a bridge to Node.
2. **Every committed edit goes through that session**, whether it comes from AppKit (sidebar, inspector, menus), from the editor page or from an agent. A request names the revision it was made against. The session validates what the edit can affect, applies it, registers one undo step, and answers with a description of what changed. An accepted edit advances the revision in memory and can be shown at once; it does not wait for the disk. Saves run in the background and may be combined. The session tracks what is pending and which revision is durable, so a save that completes late cannot mark a newer edit as saved. A request against a revision the session has moved past is refused, and the requester redraws from the current state.
3. **Chromium owns what a template is.** Sandboxed, it runs template code, computes layout and geometry, renders pages, previews and exports, composes inline text, and shows transient feedback during an interaction (a drag's highlight, a slider's or crop's preview). It commits once per gesture. Swift is the sole authority for committed book state; the page keeps only what is not committed yet, such as text being composed, the selection and a crop's preview. It is updated in place from the session's change descriptions and is not reloaded for an edit.
4. **The document rules are written in Swift.** The TypeScript rules remain the Electron app's, and are the reference the Swift rules are replayed against until Electron is retired. (Done: the commands and the merge in TypeScript were removed with #873, and [what their tests held](../development/rule-coverage.md) is replayed from fixtures.) The comparison of JavaScript hosts for shared rules (Node, JavaScriptCore, V8 in CEF) is closed. Shared rules in JavaScriptCore stay the fallback if porting a rule turns out to be impractical. The Swift document model, commands, validation, undo history and merge logic build and run without AppKit, CEF or macOS-specific document infrastructure. The Mac app joins that core to `NSDocument` and the editor.
5. **The app is an `NSDocument` app that saves in place.** A book has a `bookId`, written at its first save, and per-book state is kept under that id, not under the folder's path. State written by the native app need not be readable by the Electron app.
6. **The book format does not change with this decision.** The native app reads every book the Electron app wrote, including an unfinished 1.0 journal.

## Migration

The Node service stays selectable while the Swift session is built, behind a launch flag first. A book has one writer at a time: a window uses either the service or the Swift session for its edits, never both. The service is removed once the Swift path passes the checks below.

This is done: since #702 the Swift session was the default and the service was behind a flag, and #726 removed it with the flag.

## What was there for the Electron app, and when it goes

Decided with #803. The native app takes over what the Electron app left on a Mac once, at its start, by one module, `mac/Sources/LegacyImport`, and what needs a book when that book is next opened. Every 1.2.x after `1.2.0-beta.1` has it.

| What | Goes with | Condition |
| --- | --- | --- |
| The question whether Electron's own lock has a live owner | 1.2.0 | done: the oldest bridge expected beside the native app, `1.1.0-beta.9` and `1.1.0`, holds the lock of the kernel that the native app takes (#821). An older Electron app is not kept out, which is accepted |
| `LegacyImport`, its call at the start, and the caches that `PictureLibraries+App.swift` takes along | **1.3.0** | an importer of its own, built from the same module, is there for late arrivals. `LegacyImport.leftOver` stays in the app |
| Finishing a pull that Electron staged forward (`ElectronPull`) | with `LegacyImport` | giving it up instead needs the fault-injection tests of #803 first |
| The start as `ELECTRON_RUN_AS_NODE=1 … mcp-bridge.cjs` (`HelperLaunch`) | **1.3.0** | the 1.2.x write the new configuration when the user presses **Update** in Settings → Agents. None does so by itself, so an agent whose entry was not updated by then has to be added again |
| The lock that the bridge and this app both take for a book (`Sources/Book/BridgeLock.swift`) | date open | 1.1 is no longer supported, and nobody is expected to run it beside the native app. What finishes something in a book asks for this lock as an argument, so it is what keeps the bridge out that ends, not every lock |
| `FormerApp`, `StagedState` and `StagedSnapshot`: what the store asks about the app before | with `LegacyImport` | only `LegacyImport` answers them |
| `PullSign.startsMixed` | written: with `LegacyImport`. Read: date open | `ElectronPull` alone writes it. It is read as long as a book folder may still have the sign of such a pull, which was cut off |
| `AgentListener`'s wait for an app that listens without a lock | date open | 1.1 is no longer supported. The wait stays for a lock that cannot be taken |
| Writing version 2 of the sync format, for a book of formats 1 to 7 (`PortableManifests.portable` and what sends a commit of that version) | date open | 1.1 is no longer supported. From then on such a book is taken in by a pull and asked about before it is sent ([0020](0020-sync-format-3.md), open question 1). **Not with it:** reading version 2 (`PortableManifests.adopted`, `StateRevision.inVersion2`), as its commits are read for good, and `LegacySchema` and `BookSession+Conversion`, which open and convert books of formats 1 to 7 |
| The update feed of the Electron app (`updates/{stable,beta}/…`, `updates/releases/…`, `updates/downloads.json`, `buildUpdateFeeds`), with the website's link for macOS 13 and 14 | date open | no 1.1.x is published any more, and an older Electron app no longer has to find the bridge ([Releasing](../development/native-release.md#the-feeds-with-two-release-lines)) |
| `HANDOVER.json` and the pinned release that it names (`scripts/handover-pin.mjs`) | date open | no Electron app is to be handed over to the native one any more. A channel set to `null` stops it for that channel |
| The `-native-` in the names of the release files | date open | no later release can become the pinned one (`scripts/release-app.mjs`), as that is found by these names |
| What `scripts/generate-update-feeds.mjs` makes for `1.2.0-beta.1` alone: `updates/native/…/RELEASES.json` and the unsigned `appcast.xml` of the pinned release | date open | no Mac with `1.2.0-beta.1` is to get an update any more. `firstNativeRelease` also keeps that release out of the signed appcasts and the check for the import, which stays while it is published |
| The six preferences that `preferences.json` still has as 1.2.0 wrote them, and their copy into the defaults (`NativeSettings.migrate`) | date open | nobody is expected to start from 1.2.0 any more. The file itself stays ([0021](0021-what-is-kept-where.md)) |
| Taking over `native-settings.json` and `native-recents.json`, the names before `1.2.0-beta.1` | next release | done: removed after 1.2.0; no such build was ever released |

*Since then (2026-12-31):* the rows from the lock on were added. "date open" means that only the condition is known, and no release has been chosen.

## Before switching over

1. **Durability.** The session tracks which revision is visible and which is safely on disk. Tested: a failed save, closing with writes pending, recovery after a crash, and an outside edit racing a background save. A late save completion never marks newer edits as saved.
2. **Editing.** Every mutation the editor page makes today (the 23 `edit()` sites of `src/App.tsx`) is mapped to a session request, with its undo boundary and its behaviour on a stale revision. Inline drafts, stale replies, refused drops and undo boundaries are verified without reloading the page.
3. **Compatibility.** The replay against the TypeScript rules and the existing merge tests run against Swift in CI, with independently chosen cases from real editing histories. #617 (a merge that loses a front matter without a conflict) is resolved before its outputs count as expected. A reproducible large-book performance check runs beside the correctness suite. The generated cases stay as fixtures and keep running against Swift after Electron is retired, without the TypeScript implementation that produced them.
4. **Node removal.** Compiling templates and serving the page and pictures get explicit replacements, and a packaged build without Node passes preview, check and export. Memory is measured again after #619.

## Not part of this decision

- Whether the iPad app can embed the editor page as it is. Only the document core is chosen with it in mind.
- Where templates are compiled once Node is gone (in Chromium, or ahead of time).
- The channel between the page and the app (#542) beyond what item 2 requires of it.
- Document versions in the title-bar menu. In-place saving is decided; Versions are left off for now, because they fail on exFAT volumes and restoring one replaces the book's folder.
