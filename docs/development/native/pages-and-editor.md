# Pages and the live editor

The browsers that draw the sheets, the live sheet, and the channel between the pages and the app. Part of [How the native app works](index.md). Paths such as `Sources/Book` and `web` are below `mac/`.

## The live sheet

The sheet that is edited is a page of its own, `https://editor/`: `web/editor.tsx` with the modules of `web/sheet/`. It draws that one sheet and the editors that open on it. The app draws everything around it: the other sheets as previews,
the panels, the edit bar, the guides and the outline of what is edited. It lays the page out at the size of the sheet.

- **The sheet** is drawn by `src/LiveSheetFrame.tsx`, and so are the editors of a crop, a text, a caption, an element and a document (`src/CropEditor.tsx`,
  `src/InlineTextEditor.tsx`, `src/EditPopover.tsx`, `src/ElementEditor.tsx`).
- **The book and its template** are read at addresses of the page (`/__imageflow/project`, `/__imageflow/template`, `EditorPage`); each later change comes as a message, and the page shows its book with that change
  (`host.ts`, `hostEdits.ts`). The cover that the format completes the book to is a sheet like any other, always with a layout: the app lists a cover only if the format has a layout for one.
- **A press** is worked out from where the boxes of the drawn sheet are (`geometry.ts`), and does something only while what is drawn is the book as it is (`data-ready`). A click opens the editor of what it is on (`useEditors.ts`), a double click on a
  text shows it in Quick Look, and a drag moves what is in a box to another box or into a photo set (`useMove.ts`, `moves.ts`).
- **What the app asks** the page for, such as another sheet, a zoom, or to finish what is open, is answered in `lifecycle.ts`; what the page tells without being asked is in `report.ts`.
- **What is the page's and what is the app's.** The page has what only a browser knows: the layout, where things are, the caret, a word that an input method composes, and a crop or a drag under way. None of that waits for the app.
  The app has the rest, and the page tells it as it happens:

  | | The page tells | The app |
  |---|---|---|
  | Typed text | the text with every change (`editBar.draft`) | [keeps the backups](#text-that-is-being-typed), offers one again, asks before it discards (`EditBarNote`) |
  | The bar | what is on, also bold or italic at the caret, and why something cannot be saved (`problem`) | draws it, words the problem |
  | A right click | the box and what is in it (`contextMenu`) | makes the menu from the book as it is (`BoxMenu`, `SidebarModel`) and runs the commands |
  | Keys that the sheet does not use | which key (`canvasKey`) | goes to another sheet, deletes or presents |
  | The caption of a photo that the sheet does not print | which box (`editCaption`) | has the field (`CaptionEditor`), its backup and the edit |
  | Pictures and texts of a box | that a file is to be chosen (`chooseFiles`), or the source opened (`sourceAction`) | opens the panel, the file or Quick Look |
  | Words for the user | `showNotice` | shows them |

  Still the page's: the popover of a box whose settings are open on the sheet, and the editors and dialogs that a template brings, which are React components of the template.
- **The checks** read the page through `window.__imageflowSheetTest` (`testHook.ts`). Nothing else uses it, and a release build does not have it: `bundle.sh` gives `web/build.mjs` `--release` for one.

## The built pages

The app has three pages. Each starts in a document of its own in `web`, and none finds out from its address what it is:

| Document | Starts | Served at |
|---|---|---|
| `editor.html` | `editor.tsx`: the live sheet | `https://editor/` (`EditorPage`) |
| `presentation.html` | `presentation.tsx`: the [presentation](documents-and-window.md#the-presentation), with its way to the app | `https://editor/presentation` (`EditorPage`) |
| `render.html` | `render.ts`: `src/render.tsx`, which draws the sheets in their frames, the previews and the print, and reads the declarations of a template. The only page that runs a template | `https://render/render/…` (`BookPageServer`, `DeclarationsPage`) |

`web/build.mjs` builds them together with Vite (`web/vite.config.ts`), so that what several load is built once, and writes `pages.json` beside them: for each page its document and every file it loads, sooner or later, with its lazy imports, styles and fonts.
The build fails if a page or a file is missing, if a document or a style names a file that its page does not have, and if there is a file that no page loads. `mac/sign.mjs` looks for every file of the list in the app that it checks, and the app itself says what
it lacks when it first runs a template (`BuiltPage.problem`).

Every build of the app runs it, into the scratch folder of its own target and configuration, and gets exactly what is there. So a development build, a release build and `npm run build` can run at the same time. It compares the sources and its
output by their hashes, and builds nothing while both are as they were, for example after a change of Swift alone. `.build/pages`, which `npm run build` leaves, is in no app: it only shows that the pages can be built. A pull request that changes `src/` alone
is tested by the Linux job, which builds them too (`tests/app-pages.test.ts`); one that changes `mac/web` needs the Swift tests as well (`scripts/ci-changes.mjs`). The [web viewer](https://github.com/wirhabenzeit/imageflow/blob/main/viewer/README.md) has a build, a page that draws sheets and a policy of its own.

## The channel between the page and the app

The page and the app send each other messages (#542). Neither asks the other by a timer: the page tells what
changed when it changes, and the app asks only when it wants something done.

`src/page-protocol.ts` names every message with its shape. TypeScript infers its types from it, and
`npm run generate:protocol` writes the Swift ones (`Sources/Protocol/PageProtocol.generated.swift`; `npm run build`,
`mac/build.sh` and `tests/page-channel.test.ts` fail while that file is out of date). The two ends are `src/page-channel.ts`, installed
in each page by `web/page-base.ts` as its script starts, and `Sources/Protocol/PageChannel.swift`.

- **Requests**, either way: an ID, a kind and a payload, answered once with a reply or an error.
  `page.request(PageAsksSelectOwner(…))` in Swift, `channel.request('ping', …)` in the page.
- **Events**, either way: the *present state* of a kind (`editBar`, `editing`, `places`). One of a kind is on its way at a
  time; until the other side has taken it, a newer one replaces the one that waits. So a burst costs what the receiver
  can take, and nothing that has to arrive one by one may be an event.
- **Order.** Messages of one direction arrive in the order they were sent, and a request never overtakes an event sent
  before it.
- **Bounds.** 64 requests in flight for each side (the next fails with `busy`; what a person did goes all the same,
  `mustGo`), and 2 Mi characters for one message (`too-large`, before it is sent). A round trip whose answer is 100 KB
  takes about 1 ms in CEF and one of 1 MB about 10 ms; with the payload both ways it is 2 and 22 ms. So messages are for what is small. Send what can pass a few hundred KB, a whole book or a picture, as
  an address the other side fetches.
- **Errors**: `page-gone`, `closed`, `too-large`, `busy`, `timeout`, `refused` (it came out of its order),
  `unknown-kind`, `bad-payload`, `failed`, `unavailable`. Every request ends with a reply or one of these, on either
  side; without another time given, `timeout` comes after 10 seconds.
- **The edit bar** sends one zoom at a time and joins those that wait into one, so a pinch over a slow page costs one
  message; any other request sends them first (`EditBarActions`). Every action reaches the page, unless the page goes
  first; one it does not take, because its editor has been finished and is only closing, is logged and not tried again.
- **What a person did goes first.** The app finishes the editor and opens a sheet only after what the user did in the page
  has been answered (`afterActions`, for the requests sent with `mustGo`), for at most the 10 seconds a request may take.

**When the page changes.** Every document has a random name, which every message carries. When the main frame loads a
document, a document says it is there, or a message cannot be delivered, the app asks the main frame's document who it
is. If it is another, the requests sent to the old one fail with `page-gone`, requests of the old one still being
answered are dropped, and requests that had not been sent go to the new one. A renderer that ends fails them the same way;
the app does not load the page again by itself, as before. Closing the editor fails everything with `closed`.

**Who can speak.** Template code runs in frames of another origin (see [Template code](template-code.md#template-code)).

- A page sends with a function the DevTools protocol installs (`Runtime.addBinding`, `__imageflowToApp`).
  It goes into the page's own context as the document starts to load, and into no frame the page opens later, so
  template code does not have it. Nothing rests on that alone: with every call V8 names the JavaScript context it came from, which the caller cannot choose. The app
  listens to one context: the one that sent back a random secret the app had just passed to a script it ran in the main
  frame. What another context sends is counted and dropped, unread but for a header of at most 1 KB that can only make
  the app ask the main frame again.
- The app answers into that one context (`Runtime.callFunctionOn`), so a reply cannot land in another document or frame.
- A frame cannot read the page's `__imageflowChannel`: it is cross-origin.
- Script of the editor page itself is trusted, as it always was: it edits the book.

**When a page connects** the messages of that connection are numbered from 1, and every message names the connection:
the same document can be connected twice, and what was sent under the first is dropped. The app reads the assets again
when a second page connects, as the first may have saved something it did not live to say.

**For edits** there are `requestEdit` and `applyChange` (see [Edits from the page](documents-and-window.md#edits-from-the-page)). Operations, the bar of an element and the values an edit
expects are JSON within the message, not text in it: Swift has them as `Record` and `Value`. A kind that the other side does not know is answered with `unknown-kind`.

What the channel does not do, and whoever uses it has to:

- **Requests overlap.** They arrive in order, but the second starts while the first is being answered and can be answered
  before it. For edits there is the [edit queue](document-core.md#the-edit-queue).
- **An error does not say whether the work was done.** After `timeout`, `page-gone` or `unavailable` the other side may
  have done it, may yet do it, or never got it. An edit has an ID of its own that makes a repetition harmless.
- **Payloads are checked on arrival only, and only by the app.** TypeScript and Swift have the same types for every message, and for each operation of an edit. What the page is sent, it takes as it is.

**What still evaluates scripts**: the introduction of a page, the text under the pointer for input methods, the marks by which a paint is known, and the test control. **What still looks repeatedly**: the hidden pages of
previews until they are drawn, a preview pass while an edit is under way, and CEF's message pump (at least 30 times a second
while anything happens, 4 times when nothing has for a quarter of a second, `Bridge.mm`).

**Finishing what is open.** `LivePage.finish` asks the page to end its editor and tells how that went, once: the question has its number before it is sent, so an answer that comes at once counts, and one that comes twice, too late or
for another question does not. An input method is ended first, and the actions of the bar go before it. Nothing that the user does next overtakes the end: a click on another sheet, ⌘S and closing wait for it, and an edit that is refused leaves the
editor open with its text. Every wait ends with the page, too: its renderer, its window or another document.

## The picture of the sheet that leaves

A sheet that leaves the editor is pictured, so that the canvas shows at once what was typed in it (`SheetCapture`, `web/sheet/capture.ts`):

1. `prepareCapture`: the page waits until the sheet is drawn in the revision that is asked for, hides what its editors draw over it, and says where the sheet is and whether it has all its pictures.
2. The engine takes the picture (`EditorPageView.picture`).
3. `endCapture`: the page shows everything again, and says whether the sheet stayed as it was. Otherwise the picture is thrown away.

Each step has a limit of its own, and the call into the engine does, too. All of it ends at once when the renderer ends, another document loads or the sheet is given up. The page is told of the end in each case and goes on by itself after 15 s
without a word. A picture that comes later is nobody's. `PreviewPipeline` takes only a picture of the book as it is now, and a later one of a sheet wins over an earlier.

## Pages of an open book

`ImageFlowBookPages` answers what the pages of a book load: the editor (`https://editor/`), the live sheet, the previews, the Book
check and the export (`https://render/`). `checks/no-node.mjs` holds that: the app, copied out of the checkout and with an environment that knows no Node, opens, edits,
saves, previews, checks and exports a book, and nothing runs but the app and macOS.

- `SwiftPages.editor` and `SwiftPages.host` (`Sources/OpenBook/SwiftPages*.swift`) answer the editor and the hidden pages. Only these two hosts are the app's own in a page; every
  other address goes through the rules of [the sites](template-code.md#sites-a-template-may-reach).
- `LocalDrawings` decides which sheets are drawn again, by what each draws of the book, its pictures and its texts.
- `BookChecks` has the Book check and `BookExports` the export, with the changes that end them, both for the whole document. An edit during an export stops it, new facts of a picture that was fetched for it do not.

- `PageBook` is a book as its pages know it, made anew after each edit and then never changed: `data` is what a page draws the
  book from, `summary` what the live sheet knows of it: only what the page reads (`testTheEditorIsToldOnlyWhatItReads`), so neither the Undo history nor where the book is.
- `BookPageServer` answers `https://render/…` with the built app, the data, the photos (`photo`, `thumb`, `proof-photo`, turned
  and at a width), the template and the pictures it draws. Nothing listens on a port. The address of a photo stays the same from edit to edit for as long as the picture does.
- `FontFile` reads which characters a font has and its PostScript names, from WOFF2 too, without Core Text.
- `SwiftPages` (in the app) makes the `PageBook` of an open book. `forPrint` makes the copy for an export, with the originals; `PrintCopy.checkIsCurrent` refuses the PDF
  when the book was changed meanwhile. The linked texts and parameter files are read again for that, and count as changed when they hold something else than the copy, or cannot be read: of one that was saved just before the export the system often tells only during it. Of one that is away the book’s own copies are compared.

The Book check and the print come from the page that drew the book:

- The app asks such a page through `window.imageflowRender` (`src/render-protocol.ts`): `status`, `sheet`, `layouts`, `print`, `declarations` and `stop`. The Swift types of what is asked and answered are generated, like those of the editor's channel. The page has no channel to the app, so the call is evaluated in it (`RenderAsk.script`, `Sources/Protocol/RenderPage.swift`).
- The `report` of `status` is what a page found, as it found it. `PageReport` (`Sources/BookCheck`) makes the report and the rows of the panel from it, and the agents' tools word their findings with the same code.
  The line of the template that a layout threw at comes from the bundle's source map (`SourceMapResolver`).
- `print` (`src/print-plan.ts`) marks the pages with unavailable originals and says what the PDF has to be. `PrintedBook.finish` then checks the pages'
  number and size, the fonts and the transparency, and sets the boxes; `PrintedBook.save` puts the PDF in place in one step. The mark is
  a picture without transparency, so that it brings neither a font nor anything a format forbids.
- PDFKit writes the PDF. It keeps every stream of a Chromium PDF byte for byte (photos, fonts, contents), and leaves out a crop or bleed box that is the whole page, which is what a
  missing one means.

Tests: `BookPagesTests` compares a small book with what the TypeScript gives for it (`Fixtures/book.json`, which stays as it is).
A book of 43 sheets and 1,193 photos is made in about 0.2 s.

## Text that is being typed

The app keeps a backup of every text that is typed on a sheet and is not in the book yet, and offers it when that field is opened again. The page only tells what is typed; it stores nothing.

- `BookDrafts` (`Sources/OpenBook`) has the backups of an open book, one for all its windows, so that none writes over what was typed in another. `LivePage` gives it each text with the event that brings it, which asks nothing of the page and holds up no key.
- **What is there at once and what is not.** A text is in `BookDrafts` with the message that brings it. The file is written 0.3 s after the first change, off the main thread. Closing an editor or a window and quitting write what waits without that pause.
- **The backup is not the save.** A switch, ⌘S, a close and a quit first finish the editor, which puts its last text into the book. The backup is for what then goes wrong: a renderer that ends, an edit that is refused, a crash, or Discard.
- **It goes** once the book has that text, or when the user restores or dismisses it. A text typed since, or open in another window, stays.
- **If the file cannot be written**, the user is told once, the backups stay in memory, and it is tried again after 1, 5 and then every 30 s.
- **The files** are `~/Library/Application Support/<bundle id>/inline-drafts/<hash>.json`, one per book, by the key under which its pages know it, so a renamed or moved book keeps them. They are replaced whole (mode 0600). The file goes with its last backup, and files that nothing
  was saved to for 30 days are removed when a book opens. They have the format of the builds before, whose backups are still offered. A temporary copy keeps its file in its work folder, and a run under the test control below `--work`.
  Whoever makes the window gives it the folder and, in a test, the disk (`BookDrafts.Disk`): nothing here asks which mode the app runs in.

A caption that is typed in the app's own field (`CaptionEditor`) is kept in the same way.

## Off-screen CEF editor (#537)

CEF uses off-screen rendering for the live editor by default. Add `IMAGEFLOW_OSR_SOFTWARE=1` to
exercise the software paint callback.

The live sheet is an AppKit view inside the scrolling document. Its bounds map mouse and drag
coordinates into a 1200 CSS pixel wide viewport, whose device scale is always 2: a sheet's frame has a process of its own and
learns of a new scale apart from its new size, so it would paint a frame laid out for the wrong width. Zoom changes only
how Chromium paints the page (DevTools' emulation scale and the pinch zoom), which no layout sees. Up to 3 pixels
per CSS pixel the texture shows the whole sheet, in steps of 0.5; above that it shows the part in view at the screen's own resolution,
so its size follows the window and not the zoom, and scrolling out of the part asks for another.
The raster follows when the zoom pauses for 60 ms. Until then, and until the new paint is there, the previous image is stretched.
The size of a frame does not tell what it shows: after a change the page marks two corners of what it should paint, and the first frame
without the marks after one with both in place is the next to be presented (`IFTakes` in `Surface.inc`).
When the editor takes the place of a sheet's preview, the marks wait for the sheet's own frame: it says that it is ready once it has been rendered, but a heavy sheet, such as a map with its terrain,
is drawn up to some tenths of a second later, and the page would show an empty frame until then. So the page asks it first (`sheet-drawn`, `web/sheet/drawn.ts`, `afterDrawing` in `src/render.tsx`),
and the preview stays for as long, at most 1.5 s.
A heavy sheet is drawn sharp at the new scale only after that, in its own process, and Chromium may not hand over the picture with that last
change. So the page goes on changing one invisible pixel for 3 s after a zoom (`view.follow`), which brings it.
The other sheets have only their previews, 2400 pixels wide. Where one is shown more than 1.25 times as large, the part in view is drawn in a
hidden page at the screen's resolution, and laid over the preview (`SheetDetailDrawer`, `SheetDetail`). There are two such pages while the canvas is
zoomed in, and they have the sheets ready that may come into view next: to begin a page and lay out a sheet with a map takes up to a second, another part of it some hundredths of one.
So the parts follow a scroll: the next one is drawn once half of the room around what is in view is used up. The page paints the part itself (DevTools' `viewport`, which has no limit
of 3 but leaves the frame of the live sheet stretched), and the frame is taken from the paint callback. After a change of the scale the first frames can still be stretched, so the page marks two corners here too (`PagePart`).
Without a marked frame within 5 s the part is captured as a PNG, which takes about a tenth of a second.
The log identifies the paint path, dimensions, synchronous copy time and the time since the zoom for the first frame at
each size. The copy time excludes the IOSurface lock, downstream compositing and display latency.

When jumping beyond the canvas cache, the canvas can use the matching sidebar thumbnail until
the full-size decode completes. A replacement preview has its own ID even at the same file path.

For visual evaluation, pinch back and forth with those editors open, scroll, resize the window,
and try dead keys and candidate windows with your usual keyboard layout.

CEF lends the IOSurface only during the paint callback, so this version
uses a Metal blit into an app-owned IOSurface and waits for completion before returning to CEF.
It reuses up to three surfaces per size, skipping the current image and surfaces still in use.
A 3600 × 1818 BGRA frame alone costs about 25 MiB, a part in a window that fills a 5K display about 40 MiB. Software paints and unsupported textures
use a CPU copy into an immutable CGImage.  Live editor accessibility remains incomplete.

### Pointer input

The live view translates Chromium cursor updates into AppKit cursor rectangles. CEF supplies the
menu model for right-click and Control-click. AppKit displays it and returns the command or cancellation.
Dropdown widgets paint into a separate layer in sheet coordinates. A wheel over a dropdown scrolls
the list. Scrolling elsewhere and pinching dismiss it so the canvas or crop editor can handle the gesture.

Text goes into the frames of the template too (a heading edited on the page). Whether such a frame shares the editor page's
renderer process or has its own, as now, matters to an input method: Chromium then leaves the sizes of composed characters unscaled and does not report
a commit that keeps the caret's offset, and `Sources/Editor/CEF/SurfaceText.inc` makes up for both.

In test mode the menu is built normally but
the harness chooses or cancels its command without entering AppKit's modal menu loop. For a manual
check, select text in a heading, Control-click it and try Copy. Check that Escape dismisses the
menu, that pointer shapes reset at the sheet edge and that switching windows dismisses a dropdown.

## Books shown with WebKit

**Settings → General → Experimental → Show books with WebKit** (off at first) tries on real books what an iPad has to use. It is read once, when the app starts.

| | WebKit | Chromium, as always |
| --- | --- | --- |
| **Shown** | The live sheet and its editing, the previews (also those of the template library), the layout picker, the presentation | |
| **Asked** | What a template declares | |
| **Decided, or leaves the app** | | The Book check, PDFs, agents' checks and pictures |

A line can therefore break elsewhere in a PDF than in the window. The Book check goes by the PDF.

- What every engine gives is in portable modules: `EditorPageView` (`Sources/LiveEditor`: end an input method, take a picture), `HiddenPageHost` (`Sources/OpenBook`) and `PageTransport` (`Sources/Protocol`). Views, events and windows are the adapters': `EditorEngine` in
  `Sources/Editor`. `HiddenPageContractAppTests` holds both hosts of hidden pages to the same rules, and `WebSheetCaptureTests` and `LiveEditorAppTests` have a picture end in both engines.
- `WebKitEngine` (`Sources/Editor/WebKit`) is the `EditorEngine` of this mode. It has a `CEFEngine` for the right column, which starts Chromium with the first
  check, PDF or drawing for an agent, and not with the app: until then none of its processes runs.
- `Sources/WebPages` is what an iPad app would share: the hidden pages, the live page, and what keeps a template in.
- WebKit lets no app answer `https`. So a book that is shown is at `imageflow-render://render` and its editor at `imageflow-editor://editor`, and a copy that is checked or printed stays at
  `https://render` (`PageOrigins`; `BookPageServer.origins` and `apart`).
- **Zoom:** the canvas would only stretch a web view. `WebSheetView` makes it as large as the sheet is on the screen and zooms the page by as much, once the pinch pauses. The page stays 1200 points
  wide, for which the view has to be a whole number of points wide, and `testASheetIsLaidOutTheSameAtEveryZoom` checks that its lines break at the same words. Before macOS 27 WebKit draws no
  letter smaller than 9 points of the web view, so a page that was zoomed out had larger letters and other line breaks: there the page is never zoomed below its own size, and the view shrinks its
  picture (`leastZoom`). WebKit draws the page in a process of its own, some frames after the view has its new size, so a picture of the old drawing covers the page until then (`WebSheetView.redraw`,
  with public calls alone, as an iPad needs it). For the same reason the view of a sheet that was opened comes only once WebKit has drawn it, and the canvas keeps its preview until then (`setShown`).
- **What must not depend on the zoom:** WebKit counts the zoom of a page into `devicePixelRatio` and rounds `offsetWidth` in zoomed points, so a sheet and its preview would draw their maps in other sizes:
  a page gets the screen's pixel ratio, and `boxSize` (`src/rendered-image.tsx`) the exact size. `text-wrap: pretty` breaks the lines at other words at each zoom, and narrower than its box: a template's
  styles come without it (`WebPages.evenlyWrapped`). `balance` is the same at every zoom.
  So is every named font, but not the system's, which has other widths at each size: a label on a sheet (`.if-placeholder`) has `font-optical-sizing: none`.
- **Network:** a content rule list blocks everything but the app's own schemes and the sites the template may reach, before the first page loads and again when trust is taken away. No rule and no policy sees WebRTC,
  which gets out of a page. So a template's page has an origin of its own (`sandbox allow-scripts`, `WebPages.apart`), and a script removes the `RTC…` names from every window. Neither is enough alone;
  together they need no private API ([`spikes/webkit-isolation`](../../../spikes/webkit-isolation)). The `sandbox` attribute of the frames ([Template code](template-code.md#the-frames-of-the-live-editor)) cannot widen that policy: the two are intersected, so a form of a
  template's editor is not submitted in WebKit. Messages from such a page come from the origin `null`: who listens goes by `event.source`.
- **Hidden pages** are in a window that is never on the screen and says that it is (`Backstage`): WebKit gives a page that nobody can see no `requestAnimationFrame`, and a map would never be done.
  Whoever shows the book makes the stage and hands it over (`WebHiddenPages(on: WebStage())`; on an iPad `WebStage(behind:)` with a view of the scene): two scenes share none, and nothing is static.
- **Keys and menus:** a frame of another origin gets the keys only from the app, so the field of a text asks for them (`WebEditorPage.focusField`). A right click goes to the frame that draws the sheet although it
  takes no clicks; the page gets it back. A drag that the app takes over is ended with `pointercancel` (`EditorEngine.endDrag`), as WebKit goes by the button of the mouse itself.
- **Animation frames:** WebKit gives a frame of another origin only 30 a second until the user has done something in it, and the frame that draws a sheet takes no clicks. The sheet waits for four frames before
  it says that it is drawn, so another sheet came after 133 ms where Chromium takes 67. A script that the app runs in a frame counts as the user's doing: `WebEditorPage.lively` runs an empty one in each frame as it
  gets a document. The template's page is then one the user "has been active" in, and may do no more for it: a new window, the file panel and moving the top page stay refused. WebKit does not promise the frames
  ([`spikes/ipad-webkit`](../../../spikes/ipad-webkit#what-closes-the-difference-in-showing)).
- The previews are kept apart from Chromium's (`PreviewCache` goes by the engine's name).

`WebPagesTests` tries the ways out of a page against a listener on this Mac, and the zoom, clicks, typing and undo of a sheet. `ImageFlowAppTests` run with Chromium; those of `SurfaceInputAndPopupsAppTests` are about its surface alone.
