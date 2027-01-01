# The rules of a book

The rules by which a book is read, edited and merged, and the queue that every edit goes through. Part of [How the native app works](index.md). Paths such as `Sources/Book` and `web` are below `mac/`.

## The document core

`Sources/BookCore` (`ImageFlowBookCore`) holds the rules of a book in Swift, as [ADR 0018](../../decisions/0018-native-app-swift-session.md)
decided. The app and the modules around it use them. It imports Foundation and nothing else, so it can be built for other Apple systems.

| Folder | What it does |
| --- | --- |
| `JSON` | Reads and writes JSON as JavaScript does: key order, numbers, and strings that are equal only byte for byte (`ExactString`). Everybody has it as `Value` and `Record`, which cannot change and go to any thread. `JSON`, `JObject` and `JArray`, which a parse, a command and a merge change in place, are internal to this module. |
| `Schema` | Checks `project.json` and `photos.json` as `src/project.ts` does. A refusal is a `DocumentError` with the place in the file. |
| `Template` | What the template declares (the JSON of `templateInfo`): layouts, parameters, print formats, boxes. |
| `Live` | `LiveBook`, the open book as a value whose states share what did not change; `LiveChange`, what lies between two states; `LiveSession`, a book with Undo and Redo. |
| `Panels` | What the window's panels show, from the book and its template alone: the layout picker (`LiveBook.layoutPicker`) and the key that names the drawing of its tiles (`layoutTileKey`), the Inspector (`LiveBook.inspector`), and the settings of the whole book (`LiveBook.bookSettings`). |
| `Commands` | The operations on a book: `EditOperation`, which says what is wanted in Swift types, its reader for the records that pages and agents send, and a command for each, which carries it out. A refusal is a `CommandError` with the code and message of the TypeScript rules. |
| `Panels` | What the window's panels show, worked out from a `LiveBook` alone: the list of sheets (`LiveBook.sheetList`) and the book as a whole (`LiveBook.facts`). |
| `Merge` | The three-way merge of two versions of a book. |
| `YAML` | The part of the `yaml` package that merging a text's front matter needs, without any other package: an iPad app builds this module too. |

It does not read or write files, take locks, notice changes from outside or render: the first three are the book store's.
The template still has to be run in JavaScript to learn what it declares.

`SwiftBookRules` (`Sources/Book`) puts the core behind the book store: it hands back the changed files, and the `LiveBook` with them
(`BookChange.held`), which stays with the snapshot. What changed between two states is a `LiveChange` of their books. It is given two things from outside:

- **The template's declarations in its default format**, whatever format the book chose (`DefaultFormatDeclarations`), at the start or from a
  `TemplateDeclarationsSource`, which is asked when the book opens. The panels' `templates.info(book)` is in the book's format, and does not
  say which one is the default. So `DefaultFormatDeclarations(reported:)` takes what the page of `TemplatePages` answers:
  - `info`: `templateInfo(chooseFormat(template))`, read from the JSON text. As a decoded dictionary it would lose the order of the layouts;
  - `defaultFormatId`: `!template.formats ? "default" : template.defaultFormat ?? Object.keys(template.formats)[0]`. Declarations with another `formatId` are refused. It has to come from the
    template and not from the declarations, or it checks nothing;
  - or, for a template that does not load, `error` and `issues`, which become a `TemplateDeclarationFault`.
- **What is known of photos' originals**, with each `replace_source` (`RulesContext(originals:)`): size and own caption. Without them the command
  is refused as `ORIGINALS_UNKNOWN`, since it would reset the crops. A photo whose original cannot be read is passed as nil, and then
  its crop is reset, as in TypeScript. A photo replaced with itself needs neither.

**A book whose template does not load opens all the same**, as in today's app: opening checks the two files, which takes no template, and waits for none. Until there
are declarations, edits are refused as `TEMPLATE_UNAVAILABLE`, with the error of the source if that is a `LocalizedError`. Each such edit asks the source again. When the template
was repaired, or edited, the app calls `SwiftBookRules.use(template:)`; the book need not be opened again. Two limits play a part:

| | |
| --- | --- |
| `limitSeconds` of `TemplatePages`, 30 s | how long a template may take to load. Then its page is closed, and that is said as an error of the template. |
| `patience` of `SwiftBookRules(template:patience:)`, 20 s | how long an edit waits for a source that is being asked. Then it is refused with "ImageFlow is still reading the template of this book"; the source goes on, and a later edit has its answer |

**The first edit writes the book's id.** A `project.json` without a `bookId`, or with the one of another book, gets this one with the first edit, also with an edit that else changes only
`photos.json` (the title of a photo). `project.json` is then written as the app writes it, so one that was formatted by hand is formatted anew.

### Known differences from TypeScript

Swift does what the TypeScript does, down to the byte, except for these. `KnownDifferenceTests` pins them, `FrontMatterMergeTests` those of the front matter, and `SyncEngineTests` the order of the files.

**What both Macs set aside in one spread** a merge puts into one order, whichever Mac merges: what both had, then the rest. TypeScript has the other Mac's first.

**A front matter that both Macs changed keeps its lines.** TypeScript writes it anew: comments go, `1.10` becomes `1.1`, and numbers beyond 2^53 are rounded, also in fields nobody touched (#617). Swift merges the same fields with the same
conflicts, but puts the result together of the lines of both sides (`mergeWritten`), each field with the comments above it, also inside a field that both changed. It then reads what it made, and uses it only if that says what the merge by value says. Else, as with references
between fields, the header is written anew as before; of a field in braces that both changed, only that field is.

- *A change that YAML reads the same is a change* (#626): a comment, another spelling, a placeholder that was repaired by hand. TypeScript lets the other side's header win without a word. If both changed one field and only one of them its value, that one counts. If one Mac removed the
  front matter and the other only added a comment, that is a conflict here.
- *A key that is a collection*, such as `[a]: 1` or what YAML makes of an unquoted `{{placeholder}}`, does not keep a header from being merged by field, as nothing has to be written back. TypeScript merges such headers by line, and reports overlapping edits where the fields next
  to each other are different ones. So Swift has a conflict for each field, whose ID ends in the field (`text-content:content/texts/intro.md/title`), where TypeScript has one for the text (`text-content:content/texts/intro.md`). That ID names here only what overlaps in the body, or a
  header that cannot be merged by field: a choice under it decides nothing about a field. Swift gives its own IDs to whoever chooses, `resolve_sync_conflicts` refuses any other, and the sync engine asks again rather than let a side win.
- *A header that ends its file with a lone carriage return* is closed properly when the other side adds a body.

**The files keep this Mac's order.** A snapshot has every record sorted by its keys, and Electron writes them so. Swift puts what a version or a merge brings into the order that the files here have, new entries last (`PortableManifests.ordered`), so "Import Order" stays, and no
line moves that nobody touched (#617). The format of a snapshot does not change, so photos that come from another Mac are among themselves in the order of their IDs.

**Books Electron opens and Swift refuses**, with this error:

| In `project.json` or `photos.json` | What the user would see |
| --- | --- |
| A text with half a character, such as `"\ud83d"` | `project.json: A text holds half a character` |
| Bytes that are not UTF-8 | `project.json: A text is not UTF-8` |
| Values nested more than 256 levels deep, which only an unknown key can hold | `project.json: The values are nested too deeply` |

A Swift string can hold neither of the first two, so a save would change bytes that nobody edited. (Electron shows bytes that are not UTF-8 as
U+FFFD and writes them that way.) ImageFlow itself writes neither. The third keeps a damaged file from exhausting the
stack; Electron's own limit is between 3,000 and 4,000 levels.

**Drops the editor carries out and `drag_content` refuses**, on purpose, since `swap_content` refuses them too:

- onto or from a photo box that holds a text (`BOX_TYPE_MISMATCH`);
- of a photo that `photos.json` does not list (`SOURCE_NOT_FOUND`).

**Front matter in rare YAML** is merged by line whenever both headers would be compared, where TypeScript still merges by key if it can
do so without damage: directives, `!!pairs` and `!!merge`, a field with an object of another type (`!!timestamp`, `!!binary`) as its
key, a field named `__proto__`, a value with half a character, nesting beyond about 62 levels, and lists or maps as keys that
hold themselves, a comment or a blank line (or have one behind them), a tag, or a number written with an exponent or beyond 2^53. Swift counts such a header as readable where the
`yaml` package does; only beyond 62 levels it does not look for errors. An unquoted `{{placeholder}}` is none of these.

### The files of a book

`project.json` and `photos.json` have a form of their own, which does not depend on who wrote the code for it. `JSONText.file` writes it, and the two are always written whole:

- UTF-8 without a byte order mark, two spaces for each level, one line for each value, `[]` and `{}` where there is nothing in them, and one line feed at the end.
- **The order of the keys stays.** A value that is changed keeps its place, and a new one goes last.
- **What the app does not know stays.** A field that no schema names, of the book, a spread, a box or a photo, is kept with its value, also over Undo, and goes only with what it is a field of.
  What a book needs a newer app for is named in `requires`, and such a book is refused instead.
- A number is written with the fewest digits that read back as the same number, a text with `\"`, `\\` and the escapes of control characters and no others, as ECMAScript's `JSON.stringify` does.

So a save changes the lines of what was edited, and the same book is the same bytes on every Mac. What the files may say is the schema's ([What the formats are](#what-the-formats-are)).

### Snapshots for sync

`Sources/BookCore/Sync/` makes and reads what a remote holds of a book, for books of formats 1 to 7 as `src/sync-snapshot.ts` does. It has no disk and no network:
the caller says what reading each file gave.

- `SyncState` is the book as it is on this Mac. A file that could not be read, or that nobody read, throws: without it the book would
  look as if the user had removed it. `snapshot(following:)` also refuses a file that is missing here while a snapshot before has it, and reads its own bytes back.
  What the caller reports of each file (`FileReading`) decides whether something can get lost:
  - `.unreadable` is for everything TypeScript throws for: a text over 5 MB or a file over 20 MB, no permission to read, a link in a circle, a path or link out of its folder. **Never report one of these
    as `.missing`:** a missing text or file that no snapshot before has is accepted, and left out.
  - `.danglingLink` is a link without a target. In `template/` it is skipped, as in TypeScript, and the revision is the same without it: Emacs keeps `.#index.tsx` there while a file has unsaved changes.
    A text or file that is such a link is missing.
- `StateBlob` is a snapshot, `CommitHeader` a commit, each in [two versions](sync.md#two-versions-of-the-sync-format), `RemoteRecords.swift` the other records and the keys. `StateBlob.book` and `SyncState.portable` are the `BookVersion` that `mergeBooks` takes.
- `StateRevision` and `ContentDigest` name them. A snapshot is stored under the digest of its bytes (`CanonicalJSON`), so **the same book has to give the same bytes** as in
  every other version of the app that writes the format.
- `SyncSchema` refuses what a newer version wrote (`SyncFormatError.newer`): a higher version, or a field it does not know. Such a commit is never skipped.
- `SyncDecision` says what a sync has to do, `ObservedPhotos` and `CaptureTime` what changed about the photos.

`SnapshotTests` has the form of the JSON and the digests.

It differs from TypeScript where a Swift string or the parser holds less, or a refusal is safer (`KnownDifferenceTests`):

- Half a character: a snapshot with one is refused. In the title of a commit, which the Electron app may cut through an emoji, it is read as U+FFFD, and a new title loses the whole emoji.
  The Electron app also cuts the name of the Mac in `named` (`by`), at 100 units. An emoji across that place makes this commit unreadable to the native app, and every later one that still carries the entry.
- Values nested beyond 256 levels are refused, in a commit as those of a newer version.
- A date of a photo in another spelling than the app writes counts as unknown.
- A template file that was listed and is gone when it is read (`.missing`) stops the snapshot; TypeScript leaves it out. A link without a target is not such a file.

### What the formats are

`BookSchema` and `SyncSchema` say what they take as well as check it (`DescribedShape`). `SavedFormatsTests` compares that with `Tests/BookCoreTests/Fixtures/saved-formats.json`, which has book format 8, the older ones
and the records of sync. After changing a schema run `npm run generate:saved-formats`. Its diff is what the change means for the books there are, and `npm run compat:report` fails for one that removes or changes something, or asks for more than before
([Compatibility checks](../../../tests/compat/README.md)).

### The golden cases

The rules were written in TypeScript first, for the Electron app. The Swift tests replay golden cases that this code produced and compare every answer, refusal
and written file byte for byte. The scripts that wrote the cases went with the Electron app (#794), so **the files in `Tests/BookCoreTests/Fixtures` are the
specification now**: nothing writes them again, and a test that fails on one says that the app no longer treats a book as it did. The commands and the merge in TypeScript are gone
(#873): `UnitTestReplayTests` replays what their unit tests asked of them, from `Fixtures/unit-tests`, and [Rule coverage](../rule-coverage.md) says where each
of those tests went. The rules in `src/` that the pages use (which layouts fit, what a gesture changes) are still there; a change of one of them is made in Swift too, with a test in each language.

```sh
IMAGEFLOW_FULL_TESTS=1 swift test --package-path mac --filter 'BookCoreTests|BookTests|EditingTests'
```

The tests need neither Node nor network. The fixtures hold only the sample books and made-up ones. **Never commit cases of a real book.** The folders named by
`IMAGEFLOW_BOOK_GOLDENS` are replayed too, for cases that were made of a copy of one earlier; of those the tests report only how many differ, never their content.

`PortabilityTests` fails on any import other than Foundation, and in the full run type-checks the core for the iOS Simulator where Xcode has that SDK
(skipped elsewhere). That is not a build for iOS.

### Adding a command

An operation is an `EditOperation` from whoever asks to `run`, in Swift types. Only what a page or an agent sends is a record: `EditOperation(_ record:)` reads it where it comes in, and nothing writes one again. Most
of the places below that are forgotten the compiler asks for.

1. Give it a case in `EditOperation`, and in `OperationName`, the list of what the operations are called in a record. `isOffered` says whether agents are told of it.
2. Write `Sources/BookCore/Commands/<Name>.swift` with an `OperationCommand`: an initialiser that takes the values of the case and throws for those that no book takes, the fields of its record (`OperationShape`), and `run`.
   `run` finds and changes things only through `CommandRun`, which checks each changed sheet. What several commands of one group need goes into a file of that group, as an extension of `CommandRun`.
3. Name its command in `EditOperation+Command.swift`, and read its record in `EditOperation+Record.swift`. A record with fields the operation does not have, or without one it needs, stays as it came (`.unread`),
   and is refused in the words of the shape. `EditOperationTests` compares the two ways in, and its writer of records (`OperationRecords.swift`) is for tests only.
4. If agents are offered it, describe its arguments in `CommandSchemas.swift` (`Sources/Agents`). `ContractTests` fails while that list and `OperationName.offered` differ. Then run `npm run generate:agent-contract`.
5. Write its tests in Swift, for accepted and refused operations, Undo included. The golden cases have only the commands there were when they were written.

What a template declares has cases of its own, `Fixtures/template/<template>.json`: of every template
that was in the repository and of `complete`, a made-up one, which declares everything there is. `TemplateTests` reads each into the model
(`Sources/BookCore/Template/`) and writes it back, so a declaration the model drops fails, and compares what follows from it:
sizes, covers, page sequences, the variant a picker leads to, resolved values. `Template(reported:)` is the way in for
declarations a page reported: it refuses what `infoSchema`, the schema the cases were made with, refuses. `Template(json:)` checks
less, for declarations that were checked before. A new field of `TemplateInfo` goes into the model and `TemplateSchema.swift`, with a test of its own.

The cases of the layout picker, `Fixtures/layout-picker/<book>.json`, are answers of the Node process that the first native versions had,
for every sheet, then again after layout switches, other edits and changes of the format. A photo's revision and the ID of a drawing are
different in every run, so names stand for them. The tile key is TypeScript's byte for byte, except for a text whose front matter
is YAML that Swift does not read (see above): the key then holds the header as it is written.
`Sources/BookCore/Panels/` computes what the window's panels show from the book, its template and the selection. See [The layout picker and the Inspector](documents-and-window.md#the-layout-picker-and-the-inspector). `LiveBook.inspector(of:onPage:photos:)` is `inspectorModel` of `src/inspector-model.ts`, so it has the sections, groups and
conditions of Electron, with what is on the sheet, the formats and the selected photo. `Fixtures/inspector/<book>.json` has every sheet, page, box and element of the sample books as the
selection, with the declarations of `Fixtures/template/`.
The list of sheets is compared with what that Node process answered in many states of each book: `Fixtures/sheet-list/<book>.json`.

The cases of the merge are split in the same way: `Fixtures/merge/<book>/<family>.json` and
`Fixtures/merge-rules/<topic>.json`. `mixed` has edits of its own, not those of the
other families.

**What the commands can rely on:**

- *The whole book can change.* `CommandRun` sets the title, the format, spreads that come or go, and the lists of photos,
  texts and files, the import mode and all parameters of the document. `setParameter` with nil resets one. `LiveChange` names each. After another format the rest of the batch goes by that one. A `LiveBook` holds the declarations of all
  formats and goes by the one its `project.json` names, also after Undo.
- *Names in a batch.* A new spread can have a `ref`; later operations write `$name` wherever a spread is named. The edit
  says which IDs the names stand for, and which spreads were `created`.
- *All or nothing.* A batch with a refused operation leaves the book and its history as they were. An agent's batch has at most
  100 operations. The editor passes `limit: nil`, since deleting 150 selected spreads is one step, and so does
  `SwiftBookRules`: whoever passes on an agent's batch holds it to `LiveBook.agentBatchLimit`.
- *Sources that come and go.* A step knows by itself which photos, texts and files its batch took out
  (`SourceMembership`), and Undo and Redo change exactly those: what was added later stays listed. A photo that Undo
  brings back is listed after all others; a text or file returns to its old place. Photos of a library come in by `add_sources`;
  imports of files go through `LiveSession.record`. The `sources` fixtures replay both.
- *Originals of photos.* `run.originals` has the size and own caption of those the caller knows (`applying(_:originals:)`,
  `LiveSession.apply`). In the generator they are `originals` of an `apply` step or of `History.apply`.

**One difference to settle before imports of files move over.** Undo of an import takes the photos off the list again in
`ProjectSession` and in `LiveSession`. The book store asks for the opposite for files ("what an import put into the book stays listed"), so
`SwiftBookRules` keeps them. Photos of a library go, as there (`add_sources`).

### Measuring

```sh
IMAGEFLOW_BOOK_CORE_MEASURE=1 swift test --package-path mac -c release -Xswiftc -enable-testing --filter BookCoreMeasurements
```

times opening, the commands, Undo and a merge on a generated book of 400 spreads and 10,000 photos. It is skipped otherwise.
On the development Mac (medians, December 2026) opening took 35 ms and a merge 73 ms. Most commands took 0.6 ms and their Undo
under 0.05 ms. Those that change the list of photos took longer: `replace_source` 1.5 ms, `set_photo_metadata` 2.2 ms (Undo
1.6 ms) and `remove_sources` for one photo 3.6 ms (Undo 2.4 ms).

## The edit queue

`Sources/Editing` (`ImageFlowEditing`) stands before the `BookSession` of an open book: `EditQueue.submit` takes an `EditRequest` from a panel, a menu or
the page, and answers `applied`, `unchanged` or `refused` with a message for the user. It needs neither AppKit nor the browser.

- *Order.* One edit at a time, Undo and Redo among them, in the order of the calls of `submit`.
- *No repeats.* Each `submit` is an edit, and the queue keeps nothing of it once it is answered: a panel has its answer by the call. Only a page can lose one on the way, and ask again. That is settled before the queue, by
  the log of that page ([Edits from the page](documents-and-window.md#edits-from-the-page)). Agents have receipts of their own, in the history of the book's saves.
- *Older books.* `basedOn` is the `BookRevision` the sender saw. Unless the sender says otherwise, an edit of an older book is refused as
  `STALE_REVISION` (`ifStale: .refuse`), Undo and Redo as well. With `.apply` it is applied to the book as it is now, if it is valid there. With `.applyIfEmpty` it is applied if the book has no spread. With `.applyIf(expectation)` it is applied if the sheet's page
  still has the layout, and the box the photo, that the sender saw, and is refused as `PLACE_CHANGED` otherwise. The queue checks that on the current book and hands the session that book's revision, so nothing can
  come between the check and the edit: if the book has changed by then, it checks again. With `.applyBeside` the queue carries the edit out on the book the sender saw, compares what it changes with what has
  changed since (`ChangedParts`: sheets by page, the order, each setting, each photo or text), does the same with what it changes in the book as it is now, and applies it if both have nothing in
  common with the change since, or came to the same value. After a change of the format or the template it is always refused; choosing a format is refused only then. It keeps the last 16 books for
  that; an edit of an older one is refused. Other rules go into `EditRequest.StaleRule` and `EditQueue.commit`.
- *Two kinds of ids.* `BookRevision` names a state of the book. `RenderID` names what a page shows; the app makes a new one when a linked
  picture arrives, which is no edit. They are different types, and edits only take the first.
- *Followers.* Whatever shows the book follows `EditQueue.follow()` and nothing else, not the answers. It tells of every change, whoever made it: edits, Undo, another program,
  a decided conflict. Each call is a listener, which begins with the book as it is. One that is behind
  gets the latest book only. `FollowerBook.number` grows in the session's order: whoever also asks `current()` leaves out a book with a lower number than the last.
  If only the history changed, the revision is the one before and there is nothing to show. That the folder has moved is said by `BookSession.events` alone.
- *Reloads.* `needsReload` says that more changed than the two files tell: a text, a source or the template.
- *Closing* is the session's and waits for the edits submitted before (see [What is shown and what is safe](book-store.md#what-is-shown-and-what-is-safe)). The queue has nothing to be called for it.
- *Saving* stays the session's. `saveNow` includes every edit submitted before, for an export or a book check.

`EditingTests` replays the edits of the native panels from the golden cases through all layers: the first few of each kind, and all
with `IMAGEFLOW_EDITING_REPLAY=all`, as the nightly run does. How long an edit takes on a real book, of which `<cases>` were made before the scripts for it went ([above](#the-golden-cases)):

```sh
IMAGEFLOW_REAL_BOOK=<book> IMAGEFLOW_EDITING_MEASURE=<cases>/edits/<name> swift test --package-path mac -c release -Xswiftc -enable-testing --filter EditingMeasurements
```

`EditingStress` lets edits, another program, listeners that come and go, and closing meet in any order, for as many rounds as it is told:

```sh
IMAGEFLOW_EDITING_STRESS=3000 swift test --package-path mac --filter EditingStress
```
