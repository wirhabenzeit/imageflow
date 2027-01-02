# Agents

The tools that agents call, and how they reach the app. Part of [How the native app works](index.md). Paths such as `Sources/Book` and `web` are below `mac/`.

## The agent contract

`Sources/Agents` (`ImageFlowAgents`) is the interface agents call over MCP. [Agent access](#agent-access) serves it. It needs Foundation and the document core only.

The schemas in Swift are the one place the tools are written: `ToolSchemas.swift` (names, titles, descriptions, arguments), `CommandSchemas.swift` (the operations of a batch) and
`ResultSchemas.swift`. An `AgentSchema` is a value that says what a JSON value looks like and what an agent is told of it. Three things are made of it:

- **The tool list** (`SchemaText`), JSON Schema as it goes to the program at `tools/list`. It is made when the app or the helper starts, in about 3 ms.
- **The check of the arguments** (`ArgumentCheck.swift`, `ArgumentMessages.swift`). `AgentContract.call` takes a tool's name and arguments and returns an `AgentCall`, or throws an
  `ArgumentError`. The MCP Swift SDK does not check arguments. The order of the checks and their words are those of zod, which wrote them until the schemas moved to Swift; agents know them.
  Rules that involve more than one field are in `WrittenRule.swift`.
- **The Swift types** of every tool's arguments and results, `ContractTypes.generated.swift`. A field a result has beyond its schema goes into `more`. The commands of a batch stay JSON,
  which is what the document core reads; it checks them again by its own rules (`BookCore/Commands`).

Two files are written from the schemas, and `ContractTests` fails while one of them is out of date: the types, and `Tests/AgentsTests/Fixtures/mcp-catalog.json`, the whole tool list. The second
is there to be read: its diff is what a change means for agents. `scripts/compat-api.mjs` compares it with what 1.0 had, and the unit tests of the pages take the commands from it. After changing a schema:

```sh
npm run generate:agent-contract
npm run test:mac:unit -- -only-testing:AgentsTests
```

The types are part of the module whose test writes them. If they come out so that they do not compile, take the last ones back (`git checkout mac/Sources/Agents/ContractTypes.generated.swift`) before the next try.

The pages check the requests for a preview and an inspection once more as they get them, with `src/preview.ts` and `src/inspection.ts`.

## Agent access

**Settings… → Agents** lets agents on this Mac use the open books. `list_books`, `get_authoring_context`, `inspect_book`, `check_book`, `rebuild_dependencies`, `apply_book_changes`,
`import_sources`, `rename_source`, `list_book_checkpoints`, `resolve_sync_conflicts` and the three of the template library are there, which is all of the contract.  Agents start a program of their own, which forwards their calls to the app:

```
agent ── MCP over stdio ── Contents/Helpers/imageflow-mcp ── private Unix socket ── the app (AgentListener) ── AgentAccess
```

- `AgentHelper` is the helper, a SwiftPM package of its own, so that the MCP Swift SDK and what it depends on stay out of the app. `Package.swift` names the
  SDK's exact version, `Package.resolved` those of the others; the target `ImageFlowAgentHelper` of the Xcode project builds with these, and the licences go into `Resources/licenses`. Of the packages it resolves, swift-log, swift-system, swift-crypto (Apple's CryptoKit here) and Yams with libyaml are linked, and swift-nio, swift-atomics, swift-collections and swift-asn1 are not. It answers `initialize`,
  `tools/list` and the skills by itself, also while the app is closed, and connects for each call.
- `Sources/AgentLink` (`ImageFlowAgentLink`) is both ends of the connection, without AppKit. The connection file and the messages are those of the Electron app:
  bridges of the Electron app reach this app too, and the helper that one. Once connected, the helper serves the tools as the app describes them, and
  tells its agent when they differ from its own.
- `AgentAccess` in the app has the switch and answers the tools. The switch is kept in `preferences.json` and not in the user's defaults, which would not say that turning it off was not saved ([0021](../../decisions/0021-what-is-kept-where.md)), apart from the Electron app's, in the folder that `--user-data`
  names. `mcp-connection.json` is there while the app listens; the app that listens first has it.

The SDK reads arguments into dictionaries, without the order of their keys, and refuses half characters and deep nesting without a word an agent can use.
So `ArgumentReader` takes the arguments out of each `tools/call` before the SDK sees it, and the document core reads them.

**Who may connect.** Whoever can read the connection file, which is for the user only (0600), as is the folder of the socket (0700, in the user's own temporary folder,
under a new name each time). Both ends check that the other runs as the same user, and the app compares the token in constant time before it takes any call.
An app that listens holds a lock on `mcp-connection.json.lock`, which macOS releases when the app ends in any way, so a busy app is not taken for one that crashed. The
Electron app has no such lock: the socket it names is tried for a second, and only one that is missing or refuses throughout counts as left behind. What a crashed app left is removed. A client has 5 s and 4 KiB to say who it is, then 1 MiB per
message, 4 calls at a time and 180 s for each. These limits hold before a message is parsed. A connection counts among the 8 until its socket is closed,
and one that takes nothing of what the app writes for 30 s is closed.

**Off** closes the connections and cancels the calls that run, but does not wait for them: a tool that edits a book has to check for cancellation right before it commits.

**A change by an agent** (`Sources/AgentTools`, one `AgentBook` for each open book) is an `EditRequest` like the user's, so it shows in the window and is one step of Undo. Around it:

- *Revisions* are of the book's contents (`BookSnapshot.contents`), not the session's: after Undo the book has its old one again. Files that the book does not list, as Undo of an import
  leaves them in the folder, do not count.
- *The user goes first.* The window is asked before the edit is sent and again when the rules have answered (`EditTerms.origin`), right before the commit. An editor open in the page keeps
  its spread, or its page of a split one; a crop, and a value typed into a field of the window but not entered, keep the whole book (`EDIT_IN_PROGRESS`). The page says where its editor is with
  `editing`. A drag, and edits of the user that are under way, are waited for, up to 30 s. That is done outside the queue, where those edits may wait themselves.
  They come before the question about an open editor, so what the user has just changed in one is saved first. An edit that the window hears of only after the agent's commit is an edit of an older book: see
  `.applyBeside` in [The edit queue](document-core.md#the-edit-queue).
- *Cancelling* counts until `EditTerms.mayCommit`, which nothing separates from the commit. After it the change is saved, recorded and its answer kept, whether or not anybody waits.
- *The answer comes when the change is on disk.* One that cannot be saved stays in the open book and is answered with `SAVE_RECOVERY_REQUIRED`; the same request again tries to save, and changes nothing.
  If the user has meanwhile taken the version from disk, the change was never made: the request counts as new, and as it names the revision from before, it is normally answered with `REVISION_CONFLICT`.
  Undo brings the change back, and then the request counts as made again.
- *The template* of a book has to load, as for any edit. `dryRun` plans by the same rules, also beside an open editor. It is bounded as a change is:
  the rules wait 20 s for a template that does not answer, and the call tries again until its 30 s are over, so after about 40 s at most it is answered with `EDIT_IN_PROGRESS`.

`import_sources` and `rename_source` (`SourceWrites.swift`) go the same way: `AgentBook.commit` asks a request (`BookWrite`) for its edit, and for how to take back what it prepared if the edit is not made. Both concern the
whole book, so any open editor refuses them.

- *An import* takes files from the book's `inbox/`, looks at them as an import by the user does (see [Files, and originals that were moved](pictures.md#files-and-originals-that-were-moved)), and always copies them. It is one step of Undo, "Import assets"; the history
  of saves has it as "Import sources", as in Electron. All files are imported or none: one that cannot be read is named in an `INVALID_IMPORT`. Electron leaves it out without a word, and gives the ids of the others with the wrong paths.
  A file that the book has already is answered with its id.
- *A new name* (`FileRename`) is for texts and parameter files in the book's folder. It keeps the id in front, the folder and the extension. Everything that uses a source names its id, so only the book's list changes, with
  `relocate_sources`. **It is no step of Undo**, as in Electron. A text is a document of the session, so the rules move it in the same save. A parameter file has both names until the book is saved
  (`BookSession.duplicate(resource:as:)`, then `drop`), so the book on disk always finds it. After a crash in between an unlisted copy may stay in `files/`.
  If another program saves the file under its old name meanwhile, that version becomes the book's; if it changed the copy, both stay. If one of the two is deleted meanwhile, the other gets the name that the book lists.

**What an agent sees** (`inspect_book`, `get_authoring_context`) is one state of the open book, whose revision the answer names:

- `AgentBook.read` takes one snapshot of the session and never the edit queue, so it neither waits for edits nor holds any up. An edit made meanwhile is not in the answer. The template's files are
  not in the snapshot: if they are others when the answer is ready, it is made again, up to four times, then `SOURCE_CHANGED`. The session looks at the folder first (`checkOutside`), as agents
  edit the template with tools of their own and ask right after.
- `BookInspection` in the document core says what is on spreads, cover and sources; `BookInspector` and `AuthoringContext` make the answers of it. The declarations come from `TemplatePages`. With a template that does not load, the book
  is described without layouts and page numbers, and `diagnostics` say why.
- *The layout* is in every answer, as in Electron: a book that was not drawn since it changed is drawn for it (see below), so `checks.layout` is `completed` and `diagnostics` have what the pages found. The next answers about the same book have it
  from there. A book counts as changed when its revision is another one, or when `SwiftPages.changes` is: a photo or a linked file looks different, or the template does.
- `sync` is in the `summary` view, and left out for a book that does not sync. `sdk` says whether `template/.imageflow-sdk` is this app's; `rebuild_dependencies` makes it so.
- `sheet` is drawn by `PhotoSheet` from the photos' files and previews. A photo whose original is away is drawn from its preview.
- Topics and examples are those of the skill in `Resources/skills`. `Resources/agents/template-api.json` has the list of topics and what the template API has; `npm run generate:docs` writes it. The guide and the capabilities are in `AgentReference`.

**A check** (`check_book`, the `elements` view, and the layout in other answers) draws books in hidden pages of their own, beside the window and without a trace in it:

- *What to draw, and what to say of it, is Swift* (`Sources/AgentTools`), after the Electron app's modules for checks, fixtures and diagnostics. `BookCheck` asks for one drawing after the other and reports what they found; `FixturePlan`, `FixtureBook` and `FixtureCheck` do the
  fixtures; `RenderFindings`, `AwayOriginals` and `CheckReply` say what was found, and `CheckRows` has the rows of the Book check; `SourceMapResolver` finds the line of the template where a layout threw. The app's process runs no JavaScript for it. Template code runs in the hidden pages, as always.
- *Drawings* (`SwiftPages.drawing`) are `check`, `cover-check`, `artwork` and `cover-artwork` of the render app, in a `PageBook` made for the check. A picture is taken only when the page shows the artwork that was asked for, whole and with its
  photos: a strip of colours below it, another one for each request, has to be in the same capture (`PreviewSentinel`). They are taken at one pixel per CSS pixel. Electron takes them at the display's scale and makes them smaller, so
  on a Retina display its pictures are a little crisper.
- *Drafts* are planned by the rules like a `dryRun` (`EditQueue.draft`) and drawn, never committed. *Fixtures* are synthetic books with two photos drawn by `SyntheticPhotos`.
- *Findings* that a connection was told of already are counted instead of listed, until `include` asks for them. Those of drafts and fixtures do not count as told.
- One check at a time for each book. If the book changes while it is drawn, `superseded` names the new revision.
- `typescript` is the template's own type check, which the Book check uses too.

For the starter with one more sheet, 19 of 20 answers of the two apps were the same but for their revision and for places within 0.02 mm. The other is `view: elements` of the cover, which Electron’s tool refuses to send. It takes about 0.3 to 0.6 s for a call.

**Sync** (`AgentSync`, `AgentSyncState`). `list_books` and the summary of `inspect_book` have `sync` for each book that syncs here; `resolve_sync_conflicts` looks at conflicts (`dryRun`) and decides them:

| `state` | |
| --- | --- |
| none | Sync is off in Settings, or for this book: never started, stopped, of other storage or of another account. |
| `unknown`, `syncing`, `in-sync` | |
| `to-send` | Edits wait to be sent; with a `detail` if the storage is full. |
| `to-fetch` | A version waits until the user has finished what is open in the book. |
| `diverged` | With the `conflicts`. The `detail` says if a choice was made that is still to be carried out. |
| `arriving`, `needs-update`, `removed` | |
| `interrupted` | An update was cut off, or the template's files are gone. |
| `unavailable` | The storage does not answer, the Mac is offline, iCloud needs a sign-in, a sync failed, or the user has to say which book this is. The `detail` says which. |

- *Answers with `sync`* ask nothing of the storage and save nothing. `in-sync` is said only of the very state of the book that was synced last (`SyncEngine.isAsSynced`), so not while an edit is unsaved or unsent.
- *A look* (`SyncEngine.look`) goes through the steps of a sync and ends before it would send something or take a version in. It writes nothing on the remote and finishes no update that was cut off. **It does save**: edits that are
  still in memory go into the book's folder, as with any save, since a look is about the saved book. A push of this Mac whose answer was lost counts as sent. If a sync would first put missing files back or send the end of a merge, the answer is
  that the conflicts are not known yet; a call without `dryRun` then syncs, and decides nothing.
- *An agent decides what it was shown*, in a `dryRun`, in `sync` or in an earlier answer on the same connection. The contract names a conflict only by its place, so if it was not shown, or either side has changed since,
  nothing is done and the conflicts of now come back as `diverged`. Electron decides these unseen. What counts is what earlier calls had answered when the deciding call arrived, not what one beside it finds, nor one that was cancelled. The
  contract has no field in which an agent could say which conflicts it means. So if it sends two calls at once and the first is answered before the second arrives, the second counts as knowing that answer. Choices go through `ConflictChoices` and `ConflictResolver`, with the same rules as the sheet's.
- *The user goes first.* While the sheet is open, or while something that they have decided waits or runs, an agent gets `EDIT_IN_PROGRESS`, except for a `dryRun`; so does a second agent while another's decision is carried out. The sheet does not open
  during that time either. When it opens, a decision of an agent that still waits is dropped.
- *While the user has something open in the book*, the call waits up to `SyncTiming.heldBack` and is then answered with `deferred`. The decision is kept and carried out later; Electron makes the agent ask again. The same holds if the storage does
  not answer. If the decision no longer fits by then, the window says so, and nobody is asked.
- *A copy* of this Mac's version is made if `keepBackup` says so; without it, whenever the sheet would suggest one; and always when the choices take a text or file of this Mac out of the book or replace it, also with `keepBackup: false`, which Electron follows. Versions that cannot be merged are both kept, as with Keep Both. If the remote has several of these, only the user can choose.
- *The window says* what an agent's decision has done to the book, and where the copy is, as soon as the book has it (`ConflictResolver.Decision.words`), also if the sync fails after that.
- With nothing in conflict it is Sync Now.
- `changed` is about the book on this Mac, and is false if that already was what was decided. Electron always says true after a merge.
- *A write* of a book that has changes to fetch, or that differs on two Macs, answers with `sync` and its `notice`, in Electron's words (`AgentSync.told`).
- *Not there:* a sync before an agent's write, and so `pulled`: the scheduler takes changes as soon as it hears of them. `SYNC_UNTRUSTED` does not occur, as trust is asked for at Start Syncing.

**The template library** (`LibraryTools`). `list_library_templates`, `read_library_template` and `save_template_to_library` answer as Electron's do, about the library of the Templates window:

- *No argument becomes a path.* A template's ID and a file's path are looked up among what the library has, and files are read into memory first. The template of a book is the folder `template/` in it, and not a link.
- *Saving is an import* like the user's: loaded and checked, put in place in one step, and what it replaces goes to the Trash. Where the window would ask, or the entry cannot be loaded and so has no version to compare, the answer is a `conflict` with the entry that is there, and `replaceHash` has to name just that one. It is compared again right before the template is put in place.
- *Saving allows no sites.* The user does that in the Templates window.
- *A saved template syncs* to the user's other Macs, as an imported one does.
- An ID that differs from another only in upper and lower case needs `replaceHash`, too. A long text is not cut in the middle of a character.

**The history of saves** is Electron's `history/ledger.jsonl`, in the state folder of the book on this Mac and not in the book: one line per edit with who made it and the digests of the two manifests
before and after, never their contents. The session writes a line for *every* edit that changes a manifest, also the user's and Undo, or `list_book_checkpoints` would call them changes from outside.
Several edits that one save puts on disk have a line each; Electron saves each edit by itself. Lines are written after the save. A crash in between loses the line but not the
edit, and an agent that asks again is told `REVISION_CONFLICT`. A history that cannot be written holds up no save and no closing; its lines wait
for the next save and are tried once more when the book closes. At most 1000 wait, as digests; beyond that the oldest are given up. An edit that the user discarded has no line, unless Undo brings it back, and a line that is in the file already is not written again. Synced versions have no line yet, so they count as changes from outside.

`npm run test:mac:unit -- -only-testing:AgentToolsTests` has calls with their recorded answers.

**Old registrations** start `ImageFlow …/mcp-bridge.cjs --connection FILE` with `ELECTRON_RUN_AS_NODE=1`. `HelperLaunch`, first of all in `main.swift`, makes
exactly that the helper beside the running executable. It uses no other path of the command line, and everything else starts the app as usual.
No release rewrites such a registration by itself: Settings → Agents shows it as added for another copy of ImageFlow, and **Update** writes the helper's path. The shim goes with 1.3.0 (ADR 0018).

```sh
swift test --package-path mac --filter AgentLinkTests
swift test --package-path mac/AgentHelper    # fetches the SDK; CI does not run it
npm run test:mac:app                         # AgentsAppTests, SyncAppTests and all other in-app tests
```
