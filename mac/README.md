# Native Mac app

A native AppKit shell for ImageFlow, built on the findings of the #519 spikes (PR #528). AppKit owns the window,
the book canvas, the thumbnail sidebar and every gesture; the React editor runs in an embedded browser placed over
the selected sheet, and Swift owns the book.

The prototype edits a disposable copy of the starter book. After building the editor, `node mac/run.mjs --book PATH`
tries a copy of an existing book (the original stays untouched), and `node mac/run.mjs --edit PATH` edits the book
where it is (see [Editing a book in place](#editing-a-book-in-place)). The native shell includes an asset strip,
sidebar, layout picker and parameter inspector. The strip imports photos, Markdown texts and other files — copied into
the book or linked to their originals, from its Import… panel, a Finder drop (Option links where the book copies) or
Apple Photos and Lightroom Classic — and repairs missing linked originals (Retry, Locate…, Locate Folder…). It follows
changes made to the book outside the app (see [Changes from outside](#changes-from-outside)). Books are documents of the app, which
needs no Node for them (see [Books as documents](#books-as-documents) and [Pages without the document service](#pages-without-the-document-service)).
`node mac/run.mjs --document-service` runs the app as it was before: one window, whose book the document service in `mac/service` has. The WebKit build
has only that. Where this page speaks of the service, it means that mode, unless it says otherwise.

```sh
npm run build        # the editor the app embeds, and the type check of mac/service
npm run start:mac    # builds and opens the app with the CEF editor (node mac/run.mjs --webkit for WebKit)
npm run test:mac:quick     # builds the app, opens a book in it, edits, types, saves and quits: for every change of the app
npm run test:mac           # all Swift tests and all checks of the app
node mac/test.mjs          # all Swift tests, about a minute; `node mac/test.mjs SyncTests` those of one target
npm run test:mac:headless  # the same with nothing left out; also nightly in CI
```

`node mac/test.mjs` runs the test targets in four processes at once. It replays the golden cases of each kind once, skips disk images and long timeouts, and does not wait for the disk after each file that is saved (`DiskFlush`), like `swift test --package-path mac`, which each pull request runs.
`IMAGEFLOW_FULL_TESTS=1` runs everything, as `test:mac:headless` does each night. Set it after a change of the rules, their fixtures or how a book is saved.

The app needs macOS 15. Its first build downloads the CEF binary distribution into `.build/cef` and verifies its checksum, and fetches the packages of the [agents' helper](#agent-access) at their exact versions.

### Checks

`node mac/checks/run.mjs` runs the checks in `mac/checks` with the built app, up to four at a time, and `node mac/checks/run.mjs zoom sync` these two. The app stays in the background meanwhile:
it has no icon in the Dock, never takes the keyboard, and its windows lie behind those of all other apps (`QuietChecks.swift`). `IMAGEFLOW_VISIBLE=1` shows it, one check at a time. A locked screen is no hindrance.

A check that fails is run once more by itself. One that then passes is listed as `UNSTEADY`: the check needs work, or is to go. No check may take longer than five minutes.

The checks are of the app as it is used. The document service (`--document-service`) and the WebKit build are no longer checked, beyond the protocol test in `tests/`; they are to be removed (#726).

- **What a check is for:** what only the running app can show, such as windows, Chromium, processes, quitting and other programs. Rules of the book, its files, sync and the state of a view belong in the Swift tests.
- **No new test compares with the Electron app or runs its code.** What still has to be true of 1.0 is that its books and settings open here. The golden cases were recorded from the TypeScript rules and stay as cases of the book rules.
- **What does not belong in a check:** each case of a rule (one edit of a kind is enough to see that edits arrive), and limits on how long something takes.
- **A change of the app's window or its views** is not tested by the Swift tests alone: `npm run test:mac:quick`, before it is merged.

### Xcode

`mac/ImageFlow.xcodeproj` builds, runs, debugs and profiles the CEF app from Xcode 27. Run `npm ci` and `npm run build` first, as for `mac/build.sh`. The app's target has
`Sources/App`, `Protocol`, `Canvas`, `Sidebar`, `Assets`, `Inspector`, `Photos`, `Navigation` and the CEF part of `Editor` as folders, so a new file there needs no change of the
project; the other modules come from `Package.swift`, as its product `ImageFlowModules`. What the bundle has beside the program is put there by `mac/bundle.sh`, which `mac/build.sh`
uses too, and `mac/Info.plist` is the property list of both. The product is not signed, like that of `mac/build.sh`. The WebKit build has only the script, and the unit
tests run with `swift test`, not from the project's scheme.

The CEF build needs no browser outside the app: template code runs in the app's own (see [Template code](#template-code)).
The WebKit build has none to offer, so it needs Playwright's Chromium (`npx playwright-core install chromium`) to read a
book's template before it can show the book, and to check and export it.

## Template code

A book's `template.js` is code from whoever made the book. The document service, which has the file system and the
network, never evaluates it. `service/template-reader.ts` has it loaded in a hidden page, in the render app the
editor's frames use (`view=declarations`), and takes the declarations and sheet names back as data, which it checks.
The page has no server, session cookie or network: the service answers each of its requests from the built app and the
one book, and refuses the rest. Without `--document-service` the app opens such a page itself for the rules of the book
(see [The template of an open book](#the-template-of-an-open-book)).

The service's own jobs that run the template (its declarations and sheet names, the Book check and PDF export) have one
of two hosts for their pages (`service/pages.ts`), chosen when the app says `hello`:

- **The app's hidden pages**, in the CEF build. The service then never loads Playwright, and the app starts, looks for
  and needs no other browser: `checks/no-node.mjs` holds that every process it starts is its own or macOS's.
- **A Chromium outside the app**, driven by Playwright (`service/chromium.ts`), for hosts that have no pages: the
  headless checks, the unit tests and the WebKit build. The WebKit build is a development variant and bundles no browser,
  so it needs this one (`npx playwright-core install chromium`, or name a Chromium in
  `PLAYWRIGHT_CHROMIUM_EXECUTABLE`; the browser itself, as one started through a wrapper script is left running when the
  service is killed while a page is open). Without it a book does not open, and the message says so.

In the CEF build the hidden page (`service/app-frames.ts`, `Sources/Editor/CEF/HiddenPage.inc`) is a
windowless browser in a request context of its own, held in memory, whose renderer can be ended alone. The app asks the
service for each resource (`pageResource`), runs the service's script in the page within a deadline and size limit,
and refuses navigation, popups, downloads, dialogs, permissions and printing. `checks/sandbox.mjs` and
`checks/template-trust.mjs` try to get out of one. In Playwright's Chromium the pages are sandboxed too, with no popups, no WebRTC around
the proxy and, unless the template is a trusted one with declared origins, no network but the render origin (the
declarations page: no network at all).
`tests/mac-service-template-isolation.test.ts` fails if the service evaluates template code again.

Previews run the template as well. In the CEF build each sheet preview and each batch of the layout picker's tiles is
a render in a hidden page too (`Sources/Editor/CEF/CEFPreviewRenderer.swift`), with no cookie of the editor's and no way
to its servers or the service's. The app drives the page, because the picture is for the app and stays in its memory;
the service only says what may be loaded (`preparePreview`, `pageResource`, `releasePreview`), with the network rule of
the check and export. Two pages draw sheets side by side, each navigated from one to the next, and a third draws the tiles.
Pages of a book that Swift serves have their requests answered off the main thread (`PreviewSource.answer`). The pictures are sRGB,
whatever the display's colour profile. A sheet is ready before the pictures its
template draws itself (`<RenderedImage>`, a map from network tiles, say): its preview shows without them at first, and
is rendered again, waiting for them, in two more hidden pages. These start once every visible sheet
has a preview, so they delay none of them, and take visible sheets first: a map that is looked at does not wait for the
rest of the book. While pictures of the book arrive (Lightroom, Photos) the sheets are drawn again: out of view, those
without any preview come before those with an older one. Only a preview with all its pictures is kept for the next launch.

`PreviewCache` keeps them under the content of the whole book. So whenever a pass has ended, the previews of all sheets are kept as those of the book as it is then,
also of the sheets the last edit did not change (`keepPreviews`): the next launch draws nothing. Where the book is another one than the previews are of (it was
changed outside the app, or the app ended before the pass did), the launch shows the newest preview it has of each spread at once, and draws them all again.
`checks/swift-panels.mjs` holds that. The app logs when each step of the launch was done (`Launch: … at … ms`, `LaunchClock`) and what each preview took.

The picture taken of a sheet as it leaves the live editor follows the same rule: the app asks the sheet's frame whether its
pictures are drawn (`sheet-pictures`), and one that lacks some is shown for now, while the sheet waits for those pages.
`checks/late-pictures.mjs` holds that. The WebKit build still renders previews in web views of its own,
which load from the render server with the editor's session.

The app's own browsers run the template too, in the live editor and in the WebKit build's previews:

- CEF always runs with Chromium's sandbox on. The app does not start when launched with one of Chromium's own
  switches that would run template code outside it (`--no-sandbox`, `--single-process` and the like). The helpers enter it through the framework's
  `libcef_sandbox.dylib` (`Sources/Editor/CEF/Helper.mm`), and a renderer that was given no sandbox to enter exits.
  Without that library the app says so and does not start.
- In both engines `Sources/Navigation/NavigationRule.swift` decides every navigation: the page loads only the URL the
  app sent it to, and a frame only a render view of the book or an empty document (in a WebKit preview page also a `blob:`
  document of its own origin). No popups, new windows or downloads.

In CEF the frames of the live editor that run the template (the live sheet, the inline text, the element editor) have a
renderer process of their own, so a layout that computes for seconds does not hold up the editor page. The editor page and
the render server differ only in their port, which is one site, and Chromium would keep them in one process; the render
server's answers carry `Origin-Agent-Cluster: ?1`, which parts the processes and leaves cookies and `SameSite` as they were.
The frames still share that one process, so a slow live sheet does hold up the inline text and an element editor. WebKit
keeps all of them in the page's process. `checks/template-process.mjs` holds this. Known limit: a `<select>` in an inline element
editor that is shown scaled opens its list too far below its field and unscaled; choosing from it works. What Chromium tells input methods of such a frame differs,
which `Sources/Editor/CEF/SurfaceText.inc` makes up for (the size of composed characters, and the text after a
composition); `checks/template-text.mjs` types, inserts and composes in one.

For [books as documents](#books-as-documents) the app also decides every request of the editor browser itself, those of workers and redirects included (`EditorRequestRule`, asked by `IFMakeResourceFilter` in
`Guard.inc`): it lets through what the document service and the app serve, and the [sites the template may reach](#sites-a-template-may-reach). The content security
policy of the pages says the same, but the service writes that.

CEF asks that filter only about what a page or its own workers load. So each editor browser has a request context of its own, in memory (`Sources/Editor/CEF/EditorContext.inc`), which stops the rest:

- Requests that belong to no page, as those of service and shared workers, are cancelled, in every book.
- Sockets, preconnects, WebTransport and WebRTC over TCP go through a proxy that is not there, but to the origins the app and the service serve and to the `https` sites the template may reach (`HiddenPageProxy`, as in
  hidden pages). It follows the list while the editor is open. A template may not use WebSockets, also not to its declared sites: a policy that names an `https:` site allows no `wss:`.
- Chromium looks up no name and connects to nothing ahead of time (`net.network_prediction_options`), and WebRTC sends no UDP past the proxy (`webrtc.ip_handling_policy`). Both hold in every book.

A browser is created once its context is ready, so an editor may be closed before Chromium was asked for one. Cookies and `localStorage` of an editor are its own and end with it.
What stays open: in a window with `--document-service` the app does not know the sites, so there is no proxy: WebRTC can reach a relay over TCP there, and only the service's policy stops sockets and preconnects. On a Mac with a proxy of its own the
rules are a PAC script, which knows hosts but neither ports nor schemes, and Chromium never sends connections to this Mac itself through a proxy then.

`checks/sandbox.mjs` fails if the CEF build loses the sandbox or one of those refusals. In WebKit, which does not
limit WebRTC in the editor either, and in a CEF window with `--document-service`, only the content security policy limits the hosts a page reaches. The service sends that policy with
scripts too, as a worker goes by the policy of its own script (the app's scripts have the one without sites); the frames name `worker-src`, and a service worker's script is refused (`codePolicy` in `service/backend.ts`, `service/editor-server.mjs`).

### Sites a template may reach

A template declares the sites it loads maps or data from (`network`, ADR 0006). For [books as documents](#books-as-documents) [the app decides](#the-sites-of-a-book-as-a-document) which of them it reaches. In a window
with `--document-service` the service does: which of them the book's
frames, previews, Book check and PDF export may reach (`prepareNetwork` in `service/backend.ts`), as the Electron app does and
from the same stored approvals (`source-access` in the desktop app's folder), so a book trusted in one app is trusted in the
other:

- A **trusted** book (the user trusted it, or allowed any site for it) reaches every site its template declares; sites it
  newly declares are recorded as approved.
- Otherwise the book reaches what is approved for it, plus everything a built-in or released template declares.
- What is left is asked once, with Electron's words: a sheet on the book window, "Trust this book's template?", with Trust
  This Book and Not Now (`confirmBookTrust`, answered by `Sources/App/BookTrust.swift`). **The book does not wait for it**: it opens and
  renders without those sites. On Trust This Book the service records the approvals and the trust mark and publishes a new
  revision as a change from outside does, so the editor's frames and every preview load again with the sites. Not Now changes
  nothing and is not asked again until the book opens again (Electron also asks again when an element editor opens).
- A disposable copy (`--book`) is a new folder with no approvals, and its approvals live in its own workspace, so it asks the
  same question and its answer neither reaches the desktop app's store nor outlives the copy.

`checks/template-trust.mjs` holds this for the books that the app edits itself. Not done here, and different from Electron:
Settings → Templates' trust by template hash is not consulted; a built-in or trusted template that is edited in a book that
is not itself trusted loses its sites and asks (Electron's `updateNetwork` carries them over); a declined question is not asked
again when an element editor opens; there is no notice naming newly declared sites, and no way to stop trusting a book.

#### The sites of a book as a document

Trust belongs to the book, as in Electron: a trusted one is never asked about again, also not after its template changed. The document service has no part in it.

- **`TemplateGate`** (`Sources/Book/TemplateTrust.swift`, tested without the app) decides from three things: what the template declares, the hash of its files, and the book's record. A trusted book reaches every declared site; a site that is new to it is
  recorded, and the status bar says "This book’s template now also loads maps or data from …", unless no site was recorded before. A template of ImageFlow's own (`Resources/own-templates.json`, written by `build.sh`) reaches its sites without a
  question, but only while it is that template: its book is not trusted for it, and nothing is recorded. Once it is edited the book is asked like any other (Electron's `updateNetwork` keeps the sites). Any other book reaches none, and is asked. While
  the declarations cannot be read, a book reaches nothing, trusted or not.
- **`BookSites`** (`Sources/App/`) looks at the opening and whenever the template or what it declares changed, asks with the sheet of `BookTrust.swift`, and writes the answer. The book opens and is drawn without waiting for it. After Not Now the
  book asks again when its template or its sites change, and when it is opened again; nothing is written.
- **The record** is `approvals.json` in the app's own [state of the book](#books-as-documents), which also has the linked originals: `trust:book` for the book, and `network:<site>` for each site with the hash of the template that asked. Any of
  these makes a book trusted, as in Electron. The form is Electron's, whose record of a book is copied there when the book is opened here for the first time; a downloaded book has `trust:book` from the start. Electron's own store is only read,
  so what is trusted here afterwards is not known there. A record that cannot be read trusts nothing, and is left as it is. If the answer cannot be written (a read-only book), it holds until the book is closed.
- **Where it is held.** `ReachableSites` is the one list. The request filter of the editor browser reads it for each request, and so does that of a hidden page (previews, layout tiles, Book check, export) for the sites it was made with, so both hold it even if the service's
  content security policy does not. What the filter is not asked about [goes by the same list](#template-code). The page in which the declarations are read has no network at all. The template is compiled in either case: the compiler runs none of its code.
- The service is only told whether its pages may have the declared sites (`reachesSites` of `openBook.follow` and `followBook`), for the policy it writes and for the drawings it keeps, which are other ones with sites than without. It asks nothing. Other sites are a reason to draw every sheet again, though the book is the same.
- **Trust given ahead.** A book that is made from a template whose sites the user has allowed in [the library](#the-template-library), or from one of ImageFlow's own, is trusted from the start: `NewBook` writes the record into the book's state.
- **Book → Template → Stop Trusting This Book’s Template…** empties `ReachableSites` first, so that no page starts another request, not even a hidden one that Chromium has yet to end; what was sent before is not
  called back, and may still arrive. Then it takes the record back (`BookSession.stopTrustingTemplate`), and ends an export or a Book check that runs, also one of an agent, as its hidden page was made with the sites; a check that the user had asked for is made again. An untrusted book never syncs, so its sync ends on this Mac (`SyncScheduler.endHere`), also without a storage or with one that is out of reach. The question comes again when the book is opened again, or when its template or its sites change.
- Not done: a declined question is not asked again when an element editor opens.

`checks/template-trust.mjs` runs it in the app with a server on this Mac as the sites, and pages without a content security policy.

## Template panel surfaces (ADR 0016)

The document service declares what this app cannot draw once, at start (`setHostWithout` in `service/context.ts`):
`picker-components`. Render frames, the template's `capabilities`, the Book check and the embedded page's
`window.imageflow.hostWithout()` all read that one list.

- The native Inspector draws a layout family's `choice` or `choices` and never mounts its `picker.component`. A
  component-only picker shows nothing, and the Book check warns of every component picker
  (`declaration-host-picker`). A template that lists `picker-components` in `requires` is refused as one that
  requires controls this app does not draw, without advice to update.
- `panel-editors` is present: an element's or a document's custom editor opens in the embedded page, over the sheet
  (or on the page, for `presentation: 'inline'`), from a click on its element or marked node. Neither needs that node
  to be drawn: every document editor has a row under the sidebar's Book settings, which opens it as a dialog on the
  selected sheet (one with a layout), and an element's On this spread row opens its editor. As in the Electron app,
  the document parameters an editor owns get no control of their own.

## Off-screen CEF editor (#537)

CEF uses off-screen rendering for the live editor by default. Add `IMAGEFLOW_OSR_SOFTWARE=1` to
exercise the software paint callback. The WebKit build remains windowed.
No check runs the WebKit build.
Each build compiles its own `EditorPresentation.swift`. Only WebKit includes the viewport overlay,
zoom transform and screenshot cover.

The live sheet is an AppKit view inside the scrolling document. Its bounds map mouse and drag
coordinates into a 1200 CSS pixel wide viewport, whose device scale is always 2: a sheet's frame has a process of its own and
learns of a new scale apart from its new size, so it would paint a frame laid out for the wrong width. Zoom changes only
how Chromium paints the page (DevTools' emulation scale and the pinch zoom), which no layout sees. Up to 3 pixels
per CSS pixel the texture shows the whole sheet, in steps of 0.5; above that it shows the part in view at the screen's own resolution,
so its size follows the window and not the zoom, and scrolling out of the part asks for another.
The raster follows when the zoom pauses for 60 ms. Until then, and until the new paint is there, the previous image is stretched.
The size of a frame does not tell what it shows: after a change the page marks two corners of what it should paint, and the first frame
without the marks after one with both in place is the next to be presented (`IFTakes` in `Surface.inc`). `checks/zoom.mjs` holds all this.
The log identifies the paint path, dimensions, synchronous copy time and the time since the zoom for the first frame at
each size. The copy time excludes the IOSurface lock, downstream compositing and display latency.

`checks/input.mjs` exercises viewport and iframe size, layer raster width, native hit testing,
text composition, drag selection, and crop and inline text geometry across zoom.

When jumping beyond the canvas cache, the canvas can use the matching sidebar thumbnail until
the full-size decode completes. A replacement preview has its own ID even at the same file path.

For visual evaluation, pinch back and forth with those editors open, scroll, resize the window,
and try dead keys and candidate windows with your usual keyboard layout.

CEF lends the IOSurface only during the paint callback, so this version
uses a Metal blit into an app-owned IOSurface and waits for completion before returning to CEF.
It reuses up to three surfaces per size, skipping the current image and surfaces still in use.
A 3600 × 1818 BGRA frame alone costs about 25 MiB, a part in a window that fills a 5K display about 40 MiB. Software paints and unsupported textures
use a CPU copy into an immutable CGImage. Sheet changes still use the existing service readiness
and preview capture protocol. Live editor accessibility remains incomplete.

### Pointer input

The live view translates Chromium cursor updates into AppKit cursor rectangles. CEF supplies the
menu model for right-click and Control-click. AppKit displays it and returns the command or cancellation.
Dropdown widgets paint into a separate layer in sheet coordinates. A wheel over a dropdown scrolls
the list. Scrolling elsewhere and pinching dismiss it so the canvas or crop editor can handle the gesture.

Text goes into the frames of the template too (a heading edited on the page). `checks/template-text.mjs` types, inserts and
composes in one and reads back what an input method would. It holds whether such a frame shares the editor page's
renderer process or has its own, as now: Chromium then leaves the sizes of composed characters unscaled and does not report
a commit that keeps the caret's offset, and `Sources/Editor/CEF/SurfaceText.inc` makes up for both.

`checks/popups.mjs` is a part of `checks/input.mjs`. In test mode the menu is built normally but
the harness chooses or cancels its command without entering AppKit's modal menu loop. For a manual
check, select text in a heading, Control-click it and try Copy. Check that Escape dismisses the
menu, that pointer shapes reset at the sheet edge and that switching windows dismisses a dropdown.

## The channel between the page and the app

The editor page and the app send each other messages (#542). Neither asks the other by a timer: the page tells what
changed when it changes, and the app asks only when it wants something done.

`src/page-protocol.ts` names every message with its shape. TypeScript infers its types from it, and
`npm run generate:protocol` writes the Swift ones (`Sources/Protocol/PageProtocol.generated.swift`; `npm run build`,
`mac/build.sh` and `tests/page-channel.test.ts` fail while that file is out of date). The two ends are `src/page-channel.ts`, installed
in the page by `service/page-host.ts` before any other script, and `Sources/Protocol/PageChannel.swift`. Electron has
neither.

- **Requests**, either way: an ID, a kind and a payload, answered once with a reply or an error.
  `page.request(PageAsksSelectOwner(…))` in Swift, `window.__imageflowChannel.request('ping', …)` in the page.
- **Events**, either way: the *present state* of a kind (`editBar`, `editing`, `saved`). One of a kind is on its way at a
  time; until the other side has taken it, a newer one replaces the one that waits. So a burst costs what the receiver
  can take, and nothing that has to arrive one by one may be an event.
- **Order.** Messages of one direction arrive in the order they were sent, and a request never overtakes an event sent
  before it.
- **Bounds.** 64 requests in flight for each side (the next fails with `busy`; what a person did goes all the same,
  `mustGo`), and 2 Mi characters for one message (`too-large`, before it is sent). A round trip whose answer is 100 KB
  takes about 1 ms in CEF and one of 1 MB about 10 ms; with the payload both ways it is 2 and 22 ms (WebKit: at most
  0.2 and 1 ms). So messages are for what is small. Send what can pass a few hundred KB, a whole book or a picture, as
  an address the other side fetches from the document service.
- **Errors**: `page-gone`, `closed`, `too-large`, `busy`, `timeout`, `refused` (it came out of its order),
  `unknown-kind`, `bad-payload`, `failed`, `unavailable`. Every request ends with a reply or one of these, on either
  side; without another time given, `timeout` comes after 10 seconds.
- **The edit bar** sends one zoom at a time and joins those that wait into one, so a pinch over a slow page costs one
  message; any other request sends them first (`EditBarActions`). Every action reaches the page, unless the page goes
  first; one it does not take, because its editor has been finished and is only closing, is logged and not tried again.
- **Next to the document service.** The service finishes the editor and opens sheets through the page's long poll, which
  has no order with this channel. So the app sends `finishSheet` and `openSheet` only after what the user did in the page
  has been answered (`afterActions`, for the requests sent with `mustGo`), for at most the 10 seconds a request may take.

**When the page changes.** Every document has a random name, which every message carries. When the main frame loads a
document, a document says it is there, or a message cannot be delivered, the app asks the main frame's document who it
is. If it is another, the requests sent to the old one fail with `page-gone`, requests of the old one still being
answered are dropped, and requests that had not been sent go to the new one. A renderer that ends fails them the same way;
the app does not load the page again by itself, as before. Closing the editor fails everything with `closed`.

**Who can speak.** Template code runs in frames of another origin (see [Template code](#template-code)).

- In CEF a page sends with a function the DevTools protocol installs (`Runtime.addBinding`, `__imageflowToApp`).
  It goes into the page's own context as the document starts to load, and into no frame the page opens later, so
  template code does not have it. Nothing rests on that alone: with every call V8 names the JavaScript context it came from, which the caller cannot choose. The app
  listens to one context: the one that sent back a random secret the app had just passed to a script it ran in the main
  frame. What another context sends is counted and dropped, unread but for a header of at most 1 KB that can only make
  the app ask the main frame again.
- The app answers into that one context (`Runtime.callFunctionOn`), so a reply cannot land in another document or frame.
- In WebKit it is a script message handler, and WebKit names the frame and its origin: only the main frame at the
  editor's origin is listened to. Every frame has the handler, so what another one sends is refused before it is read:
  WebKit ends its connection to a page once 50,000 messages wait for the app, and decoding a flood let them pile up.
- A frame cannot read the page's `__imageflowChannel`: it is cross-origin.
- Script of the editor page itself is trusted, as it always was: it holds the session with the document service.

**When a page connects** the messages of that connection are numbered from 1, and every message names the connection:
the same document can be connected twice, and what was sent under the first is dropped. The app reads the assets again
when a second page connects, as the first may have saved something it did not live to say.

**For edits** there are `requestEdit` and `applyChange` (see [Edits from the page](#edits-from-the-page)). `readBook` is still reserved in `reservedKinds` and
answered with `unknown-kind`.

What the channel does not do, and whoever uses it has to:

- **Requests overlap.** They arrive in order, but the second starts while the first is being answered and can be answered
  before it. For edits there is the [edit queue](#the-edit-queue).
- **An error does not say whether the work was done.** After `timeout`, `page-gone` or `unavailable` the other side may
  have done it, may yet do it, or never got it. An edit has an ID of its own that makes a repetition harmless.
- **Payloads are checked on arrival only, and only by the app.** `editBar` and `saved` come from untyped code
  (`live-editor.mjs`, `editor-bridge.js`), and the crop and text editors publish `state: object`: a field renamed there
  compiles, and the app then drops the event with a line in its log. What the page is sent, it takes as it is.

**What still evaluates scripts**: reading the open editor's text out of a page that is being taken down (one script,
which also works on a page that never connected), the capture of the live sheet, WebKit's wait for a paint, the text
under the pointer for input methods, and the test control. **What still looks repeatedly**: the hidden pages of
previews until they are drawn, a preview pass while an edit is under way, CEF's message pump (at least 30 times a second
while anything happens, 4 times when nothing has for a quarter of a second, `Bridge.mm`), and the page's long poll of
the document service (`editor-bridge.js`), which is not a channel to the app.

`checks/page-channel.mjs` runs all of this in the app (`--measure` for times).

## Layout

| Path | What it is |
| --- | --- |
| `Sources/UI` | `ImageFlowUI`: the cross-platform SwiftUI views and `@Observable` models shared with a future iPad app (`BookChromeState`, `BookWorkspaceView`/`BookWorkspaceToolbar`, `StatusBarContentView`, `EmptyBookContentView`, `ServiceBannerContentView`, `BookCheckState`/`BookCheckPanelView`, `AssetHeaderModel`/`AssetHeaderContentView`, `AssetFilterModel`/`AssetFilterContentView`, `EditBarDescription`/`EditBarContentView`, `BookTrustSheetView`, `AppSettingsState`/`SettingsPaneView`, `SyncedBooksContentView`, `ConflictSheetContentView`, `SidebarView`, `BookSettings`, `InspectorView`, `SpreadContents`, `KeptContents`, `ParameterInspector`, `SelectedPhoto`, `SettingsModel`, `SettingViews`, `PanelMode`, `PanelPreferences`, `PanelSection`). Compiles for both macOS 15 and iPadOS 18 (`bash mac/check-ios.sh`). |
| `Sources/Canvas` | `CanvasScrollView` and `SheetDocumentView`: sheets in a column or grid of a native scroll view, with captions, guides and hover outlines, pinch zoom, resizing that keeps the viewport on the same spot, scroll-to-sheet that decodes first, and reorder animation. `SheetImageCache` decodes downsampled previews off the main thread. |
| `Sources/Sidebar` | `ThumbnailSidebar`: an `NSTableView` of sheets with keyboard navigation, selection of several sheets, drag to reorder, drag one page onto its facing page to swap, and drag autoscroll, hosted inside `ImageFlowUI`'s `SidebarView` beside `PanelMenu` (`NSMenu` mode builders). |
| `Sources/Inspector` | macOS AppKit host and specialised controls for the Inspector: `InspectorPane` (hosts `ImageFlowUI`'s `InspectorView` with the `NSCollectionView` `LayoutPickerView`), `EditBarView` (hosts `ImageFlowUI`'s `EditBarContentView`), `PageMarkMemory`, and legacy `--document-service` bridges (`InspectorForm+Service`). |
| `Sources/Protocol` | The app's end of the channel to the document service: `ServiceChannel` (requests by ID, replies, events, the service's own requests) and the Swift types generated from `src/service-protocol.ts`. Likewise `PageChannel` and `src/page-protocol.ts` for the channel to the editor page. |
| `Sources/App` | `BookWindowController` hands the live editor from sheet to sheet; `WorkspaceShell` hosts `ImageFlowUI`'s SwiftUI `BookWorkspaceView` (`NavigationSplitView` + `.inspector` + `.toolbar`) and `StatusBarView` with macOS `PanelPreferences`, file drops, and live split-resize hooks; `SidebarController` turns sidebar actions into book edits; `DocumentService` talks to the Node process; `PreviewCache` keeps previews between launches. |
| `Sources/Editor` | `EditorEngine`, with two implementations chosen at build time: `CEF` (default, Chromium like the Electron app's artwork and print path) and `WebKit` (`build.sh --webkit`, no bundled browser). |
| `Sources/Navigation` | `NavigationRule`: where the embedded browsers may navigate. |
| `service` | The document service: `worker.mjs` (starts the service and connects it to the app), `channel.ts` and `session.ts` (the messages of `src/service-protocol.ts` and what each operation does), `context.ts` (what the process holds once: state folders, source providers, the Lightroom bridge, the photo-decode turn and, for a host without pages, the browsers), `backend.ts` (one book, through `desktop/project.ts` and `desktop/project-session.ts`), `template-reader.ts`, `pages.ts` (the pages template code runs in), `app-frames.ts` (the app's) and `chromium.ts` (Playwright's, for hosts without pages), `editor-server.mjs` and `editor-bridge.js` (the editor on two loopback origins), `live-editor.mjs` (the editor reduced to one live sheet), `page-host.ts` (the page's end of the channel to the app). |
| `checks` | What drives the built app: see [Checks](#checks). |
| `Sources/Book` | `ImageFlowBook`: the book store in Swift, not used by the app with `--document-service` (see [The book store](#the-book-store)). |
| `Sources/BookDocument` | `ImageFlowBookDocument`: what books as documents need besides AppKit: one opening per folder, the questions on closing and quitting, which commands are offered (see [Books as documents](#books-as-documents)). |
| `Sources/BookCore` | `ImageFlowBookCore`: the document rules in Swift, not used by the app with `--document-service` (see [The document core](#the-document-core)). |
| `Sources/BookRules` | `ImageFlowBookRules`: `SwiftBookRules`, the document core as the `BookRules` of the book store. |
| `Sources/TemplateCompiler` | `ImageFlowTemplateCompiler`: a book's template to the bundle its pages run, without Node, and the cache of these bundles; not used by the app with `--document-service` (see [Compiling templates in Swift](#compiling-templates-in-swift)). |
| `Sources/BookTemplate` | `ImageFlowBookTemplate`: `BookTemplate`, the compiled template of one open book, not used by the app with `--document-service` (see [Compiling templates in Swift](#compiling-templates-in-swift)). |
| `Sources/BookPages` | `ImageFlowBookPages`: what the pages of an open book load, answered by the app without the document service, and the finishing of a printed PDF (see [Pages without the document service](#pages-without-the-document-service)). |
| `Sources/Editing` | `ImageFlowEditing`: `EditQueue`, through which every edit of an open book goes, not used by the app with `--document-service` (see [The edit queue](#the-edit-queue)). |
| `Sources/Sync` | `ImageFlowSync`: the storage that books sync through and the engine that syncs an open book, in Swift (see [The sync storage](#the-sync-storage) and [The sync engine](#the-sync-engine)). |
| `Sources/SyncSchedule` | `ImageFlowSyncSchedule`: when books sync, what the user can do about it, and how it stands, without any UI (see [When books sync](#when-books-sync)). |
| `Sources/SyncSetup` | `ImageFlowSyncSetup`: what sync is set to and through what it goes, and how a status is said, in the status bar and the menu (see [Sync in the app](#sync-in-the-app)). |
| `Sources/Agents` | `ImageFlowAgents`: the tools agents may call, and which arguments they take (see [The agent contract](#the-agent-contract)). |
| `Sources/AgentTools` | `ImageFlowAgentTools`: what the tools do with an open book, without its window (see [Agent access](#agent-access)). |
| `Sources/AgentLink` | `ImageFlowAgentLink`: the connection between the app and its helper for agents (see [Agent access](#agent-access)). |
| `AgentHelper` | `Contents/Helpers/imageflow-mcp`, the program that agents start, a package of its own with the MCP Swift SDK (see [Agent access](#agent-access)). |
| `Tests` | Swift unit tests of the canvas, caches, navigation rule, book store, documents, edit queue and document core (`swift test --package-path mac`). |

## Editing a book in place

`--edit PATH` opens a `.imageflow` book the way the desktop app does. Only the flag does: the service ignores a book
path left in the environment, so a check or a plain run never writes a real book.

- The service takes the book's writer lock before loading it. A book open elsewhere is refused with the lock's message,
  which the app shows before quitting. A lock left by a process that died does not block the next open.
- The lock, save journal and history are in the desktop app's folder,
  `~/Library/Application Support/ImageFlow/persistence` (the released app and a development run of Electron share it;
  one started with `--user-data-dir` does not). Approvals of linked originals and of the sites a template may reach are shared too (`source-access`).
- Quitting the app, closing the service's stdin, or SIGINT, SIGTERM or SIGHUP finishes the live editor, waits for
  running writes, closes the book and releases the lock. An app that is gone while a sheet was still opening is not
  waited for.
- Nothing is copied or removed: the service writes what the desktop app would write into a book (its manifests, imported
  files, `assets-meta.json`). Its cache and source cache stay in its own temporary workspace.

Sync proxies of originals that are not on this Mac are not read.

## Following a book the app edits

Where Swift's `BookSession` edits a book (`docs/decisions/0018-native-app-swift-session.md`), it is the book's only writer and the
service can follow it (`service/follower.ts`). **The app no longer does this**: it answers its pages itself ([Pages without the document service](#pages-without-the-document-service)).
The service's side is still here until the service goes. The app opened the book with
`openBook {follow: {folder, approvals?}}` and hands over every committed edit with `followBook {revision, order?, project,
photos, approvals?, reachesSites?, reload?}`: the text of the two manifests, saved or not. The state queries, renders and PDF export then
answer from it; the Book check is of the last save.

- **Nothing is written into the book.** It is loaded read-only: no writer lock, no save journal or cut-off sync pull is
  finished (also not on a later load; they are the writer's), and its folder is not watched, which the app does. The
  service's state for it (history, approvals, caches) is in its temporary workspace. `approvals` is the text of the app's
  `approvals.json`; without it no linked original is read. Of the [sites of the template](#the-sites-of-a-book-as-a-document) the service only hears `reachesSites`: with it its
  pages reach every declared site, without it none, and it never sends `confirmBookTrust`. A change of it loads the book again. Approvals that cannot be read are refused, and a follow that fails leaves the ones before it in
  force: the app hands them over again with the next.
- **The revision is the app's**, a lower-case UUID, and names the state in every render URL. A revision that was used
  for another state is refused, as is anything of another shape. When the service draws the same state anew (a linked
  original or a preview changed), it uses an ID of its own and says in `bookChanged` which revision it `followed`.
  `order`, where the app gives one, counts its states up: a follow that is not newer than the last accepted one is
  refused, unless it repeats that revision.
- **When files are read again**: by itself when the manifests name a source the service has not read, which is one that is
  new, points at another file, or came back by Undo of a removal; and when `approvals` changed. The app asks with
  `reload: true` for what the manifests cannot tell: anything under `template/`, or a changed text, picture or file. That
  also asks again for previews that failed. `templateBundle` is the path of the template as the app
  [compiled it](#the-template-of-an-open-book), given at the opening and with each `reload`; the service keeps it for its own loads until the next one. A `reload` without it has the service bundle the template. **It reads the disk, so save first**: a text the app has changed and not
  written yet is read as it was. A new source in the book whose file is not there yet is missing until a follow after the
  save that brings it; that one reads it by itself, but with no edit to follow, the app sends a reload. Every load takes the manifests last handed over, never the ones on the disk, which may be older. A load that fails is refused
  and the state before it stays, so the app sends it again once the cause is gone.
- **Only reads are answered**, from a list (`followerRefusal`): saves, undo, imports, source repairs and reloads are
  refused, whether the app or the page asks. `history`, `canUndo` and `canRedo` say nothing about such a book, no answer
  calls it read-only, and `getBookInfo` leaves out `editsInPlace`.
- **`followBook` does not wait** for a sheet that is opening, nor for Lightroom Classic, and `getSidebar` of such a book not for the sheet either. Any other request answers for the
  follows sent before it, and perhaps for a later one: an answer names the one revision that all of it is of. Assets or
  book info of a revision that is no longer kept (24 are) are left out of it.
- **A sheet is opened by its spread**: `openSheet {sheet, spread}`, where `sheet` is not looked at, because an edit can move
  the sheets while the request waits. The answer says where the spread is in the `revision` that the page drew. A spread
  that is gone by then is refused. The other queries still take an index, which counts the sheets of the revision they
  answer for; `getLayouts` and `getInspector` name the spread they describe (`spreadId`), to be compared.
- **What the template declares** is said for the panels only, in the format that the book chose. What the rules of a book need, its
  declarations in the default format, the app [reads itself](#the-template-of-an-open-book). `followBook` and `bookChanged` carry the
  `templateHash` of what the service draws. A template that does not compile refuses the follow, and the one before stays.
- **Save before a Book check.** It reads the folder, so it is of the last save, and where a save was cut off and is not
  finished (`BookSession` does that as it opens the book) it reports so instead. A PDF export prints the manifests last
  followed, with the other files as they are on the disk. `commitExport` writes the PDF to whatever path the app names.

**Pictures.** With `pictures` in `follow` the app owns the photo libraries and follows the files, and says there how each picture of the book is,
those that are files included: its state, its entry of `assets-meta.json`, whose digest names its preview in the shared store, and what is wrong with it. The service then has no
bridge to Lightroom, tracks nothing in Photos, fetches, makes and evicts no preview, opens no picture that is a file, also not for a Book check (which compares what the app told of each), watches no linked file, and leaves `assets` out of its answers, as the app makes the [strip](#the-asset-strip). `showPictures` hands over the pictures that are others now:
the service reads those alone again (`withPhotosReadAgain`), not the book or its template, and its `bookChanged` names the sheets that show them.
`mac/service/handed-pictures.ts` answers the desktop modules in the place of the providers. For the originals of an export it asks the
app (`photosImage`, and `lightroomJob` for a job of the plugin), and reads those that are files itself. Linked texts and parameter files are still read by the service when it loads
the book; the app tells it with `reload` when one changed. Without `pictures`, as in tests, the service has the libraries
itself and hands over what it learns in `photoFacts` events.

The facts of a photo that leaves the book go from `assets-meta.json`, and come back if Undo brings it back. Known gap: the Mac's sync record is
not read either, so a photo whose newer original is still uploading elsewhere is not marked as such.

`getSidebar {assets: false}` leaves out the assets, most of the answer in a book with many photos.

## Changes from outside

Another editor saving a text, a sync or an agent editing the template or `project.json` loads the book again, in place
and in a disposable copy alike. The service uses the desktop app's folder watcher (`desktop/project-watch.ts`), which
holds the book while it loads, so a command sent meanwhile runs against the reloaded book. Linked originals outside the
book are watched where they are (without `--document-service` by the app, see [Pictures that are files](#pictures-that-are-files)). Photos of Apple Photos and Lightroom Classic are watched through their providers: they
load again when the provider becomes available or reports a change (see [Photos and Lightroom pictures](#photos-and-lightroom-pictures)).

- The embedded editor gets the same changes as Electron's. An open inline editor keeps its typing; if the field it
  edits changed, or its sheet is gone, it cannot be saved, and leaving it is refused until it is discarded.
- The app gets a `bookChanged` event and refreshes the sidebar, previews, Inspector,
  asset strip and undo state. The service also loads the book again when no file changed: Lightroom or Photos answers,
  previews arrive, or the user trusts the template. `fromDisk` marks the changes on the disk, and only those are reported
  in the status bar. `redraw` names the sheets that are drawn differently (`service/drawn-sources.ts` compares what each
  photo, text and the template were with what they are), and only their previews are rendered again; without it, all are. The live editor stays on its sheet, also when the sheet moved; when the sheet is gone,
  the one now in its place opens.
- A load that draws no sheet differently (`redraw` is empty), as when Lightroom connects and has nothing new, changes nothing
  on the screen without `--document-service`: the page keeps its drawing and any editor open in it (`src/host-edits.ts`).
- A book that does not load (a half-written `project.json`, say) shows why in the status bar and keeps the last good
  sheets; other sheets cannot open until it loads again.
- A template that fails to load, or is still loading, does not keep the window from closing or the app from quitting:
  only a save that fails does. Saved edits answer without the template, with the sheets' last names or their layouts'
  IDs.
- A sheet edit chosen before the manifests changed outside is refused ("The book changed…"), since its sheet index
  may name another sheet now. Undo and Redo start over, as in Electron.

## Photos and Lightroom pictures

Pictures that are not files (Apple Photos, Lightroom Classic) are read through their providers and travel to the editor
as files, never as bytes on the protocol.

Without `--document-service` the app reads the libraries itself, one set for all its windows: see
[Pictures in Swift](#pictures-in-swift). What follows about previews and changes is the app with that flag.

- **PhotoKit runs in the app.** The service is a plain Node process without a bundle, so the addon reports
  `unsupported-build` there. The app answers the service's `photos*` requests instead (`Sources/Photos/`: `PhotosBridge`
  over a small `PhotosLibrary` protocol, `PhotoKitLibrary` for the real one). It is a Swift port of the PhotoKit calls
  in `desktop/native/photos.mm`, with the same request options, iCloud download, error codes and facts; the service
  side is `mac/service/photos-remote.ts`, which fills `desktop/photos-library.ts`. `imageInfo`, `decode` and
  `rendition` (ImageIO only) stay on the addon where it loads in the service.
- **Access.** `status()` is synchronous, so the app tells the service the status in `hello` and with `photosStatus`
  whenever it changes (also when the service restarts: the new service gets it at `hello`). A change makes the service
  retry the previews and load the book again. A book with Photos pictures asks for access once per run when the status
  is not determined; "Allow Access to Photos…" in the strip's menu asks again, or opens System Settings when the user
  declined. Denied shows the same problem text as the Electron app.
- **Previews.** The service opens the preview store (`<userData>/Cache/proxies`, also for disposable copies) and, as the
  Electron app does, fetches the previews a book lacks in the background, reports them in a `previewProgress` event
  (status bar: "Loading previews n of m…"), and loads the book again as they arrive. Retry clears failed requests.
  Pictures whose provider is not ready show a loading state in the strip (`sourcePending`). While the user is editing
  in the page (an open inline text, crop, element or parameter editor, or a spread being dragged: the page tells the app, event
  `editing`, and the app sends `editing` to the service), these reloads
  wait, since a reload of the page throws the editing away; the book loads once when the editing ends.
- **Import from Photos…** asks for access through the same library (`PhotosLibraries.shared`), so the answer to the
  system prompt reaches the service as a status change, as for the open-time ask.
- **The prompt names ImageFlow only when ImageFlow is the responsible app.** macOS asks the app that started the
  process. `node mac/run.mjs` starts the app as a child of the terminal, so the terminal answers for it: Photos pictures
  then need a terminal that declares Photos use (Ghostty does; Terminal.app does not, and macOS then refuses the request
  or ends the app). `node mac/run.mjs --as-app` starts it through LaunchServices instead (`open -n -W`, with the
  environment passed by `--env` and stdin, stdout and stderr through named pipes), as the Finder would. ImageFlow then
  also answers for the folders it reads: started that way from a checkout on an external volume the book did not load,
  for a reason not yet found. The window checks in `mac/checks/` start the binary directly: they use the fake library.
- **Testing without a library.** The app uses a fake library only with `IMAGEFLOW_TEST_CONTROL=1` and
  `IMAGEFLOW_FAKE_PHOTOS=<fixture>`; the `photos` test-control command changes its status. `IMAGEFLOW_SERVICE_USER_DATA`
  (also only with test control) keeps the service's state out of the real user folder. No automated check reads the real library; the PhotoKit path is tried by hand.

## Pictures in Swift

`Sources/Pictures/` (target `ImageFlowPictures`) does in Swift what the document service does with `--document-service` for the pictures of a book, and makes the editor's renditions, of which the app uses the thumbnails. It knows neither AppKit nor the canvas,
so it builds for iOS too. Tests:
`swift test --package-path mac --filter PicturesTests`.

**In the app**, without `--document-service`: `PictureLibraries` is made at launch and shared by all books. It writes `lightroom-bridge.json`, which the
plugin looks for, and removes it at the end. Each open book has a `DocumentPictures` (`Sources/App/`): it follows the photos of the book, writes what
is learned through `BookSession.record(pictureFacts:)`, and holds changes back while the user edits in the page. `LocalDrawings` has the
sheets drawn again that show a picture which arrived, and while previews come after 1.5 s, 5 s and then every 10 s. The previews of open books are never evicted; the limit of 1 GB is for the others, and is kept
once a book is open. Opening Lightroom Classic and installing its plugin is `LightroomApp`; the app offers it where Import Selected from Lightroom Classic… finds no plugin.
`checks/picture-facts.mjs` drives all of it with a simulated plugin and a fake Photos library.

**Two apps at once.** The flag is of a whole run, so windows of both kinds are two processes. The one started last writes the bridge file. The plugin stays
with the app it is connected to until that ends, and then reads the file again. An app removes only a file of its own. If the one that wrote it last
ends first, the other keeps its connection, but Lightroom, once restarted, does not find it. A service, and
Electron, evict previews at their start without knowing which books are open here.

| Part | Replaces |
| --- | --- |
| `PictureProvider`: `PhotosProvider` (over `PhotosSource`, which a library is handed over as), `LightroomProvider` (over `LightroomListener`) | `desktop/source-provider.ts`, `desktop/providers/`, `desktop/lightroom/bridge.ts` and `protocol.ts`, `desktop/place-zones.ts` |
| `PicturePreviewStore`, `PicturePreview` | `desktop/proxy-store.ts`, `compactPreview` |
| `PictureFetch`, `BookPictures` | `desktop/provided-photos.ts`, `desktop/preview-requests.ts`, the reloads of `mac/service/backend.ts` |
| `BookFileSources`, `FileSource`, `PhotoFile` | `desktop/providers/files.ts`, the digests and previews of `desktop/project.ts` |
| `BookMirror` (`Sources/Book`) | `desktop/mirror.ts` |
| `PictureRenditions`, `BookThumbnails` | `desktop/photos.ts` (thumbnails and screen previews), `desktop/rendition-cache.ts` |
| `PictureDetails` | the photos of `assetsState` in `mac/service/backend.ts` |

**What stays as it is**, because users' books and Lightroom's plugin have it: the locators in `photos.json`; the entries of
`assets-meta.json`, fields of a newer version included; the revisions, letter for letter (one that came out differently
would fetch every preview of every book again); the plugin protocol; the preview store
(`<userData>/Cache/proxies/<digest>-preview-v1.(jpg|png)`, 1 GB, least recently used first); and the names and keys of
renditions (`<userData>/Cache/renditions`, 512 MB), so thumbnails made by Electron are used. `Tests/PicturesTests/Fixtures`
holds what the Electron app's own code wrote; `node mac/Tests/PicturesTests/Fixtures/make.mjs` writes it again.

**`BookPictures`** is the part a book's session uses. `open(pictures)` returns how each is shown now and fetches missing
previews in the background, one fetch per library (4 pictures at once from Photos, jobs of 24 from Lightroom, 8
compressions). `events` is one stream of status, changes and progress; what a busy consumer has not taken is merged.
Reports of a library are looked at once it was quiet for 0.3 s, or after 2 s. While `setEditing(true)`, changes wait.
The facts are kept by whoever implements `PictureFactStore`. A picture in `redrawn` has another preview, perhaps under the
digest it had: ask `PictureRenditions` for it again.

Nothing waits for ever: a picture from Photos is given up after 60 s without progress and asked for with the next look; a
place's time zone has 15 s, in the background, and arrives as a change; a connection without a request is closed after
10 s; and a listener that fails starts again with a new port and token.

### Import from Lightroom and Photos

Without `--document-service` *Import Selected from Lightroom Classic…* and *Import from Photos…* are the app's own (`BookWindowController+LibraryImport.swift`). `PictureLibraries` says which photos are meant
(`selectedInLightroom()` asks the plugin, `named(picked:)` gives the picker's choice its cloud identifiers), and `BookEditing.add` puts them on the list with the command `add_sources`, one step of Undo called "Import assets".
A photo that the book has is not added again. Everything else follows from the changed book: `DocumentPictures` fetches the previews and facts, and the strip shows them. The service is told of the book as after any edit; it reads the
folder again for a new photo, but no sheet is drawn again, since none shows it. `checks/import-library.mjs` drives it with the stand-ins. It cannot open the system's picker, and hands over what that would.
What the plugin's own *Send to ImageFlow* sends goes into the book in front. *Refresh from Lightroom Classic* fetches pictures anew; one that was edited there since has the badge “Out of date”.

### Files, and originals that were moved

Without `--document-service` files come into a book by the app (`BookEditing+Sources.swift`), from *Import…*, a drop, or a drag out of Photos.

- **Looking comes first** (`FileImport`, after `importIntoProject` of `desktop/project.ts`): photos, Markdown texts and the types the template's file parameters accept; folders with all that is in them, in Finder's
  order. A photo with the bytes of one that the book has is the same; a text or parameter file only as the book's own copy of a file of that name. Every file is read whole before the book changes.
- **Copied or linked** is the book's setting; Option in a drop, or the panel's choice, is the other for these files. A linked one is approved on this Mac before the book refers to it (`BookSession.approve`).
- **Copies** (`BookSession.copyIn`, `BookImport`) are made in a folder of their own in the book and then renamed. A record in the state folder names them until the book on disk lists them, so the next opening after a crash takes away
  what no list names. If the edit is refused they are taken out at once.
- **One command**, `add_sources`, puts all on the lists: one step of Undo. **Undo leaves the copies in the folder**, as the Electron app does, since Redo needs them.
- **Photos dragged out of Photos** arrive as files inside its library, small copies that Photos keeps for itself. The system's drag pasteboard names the photos, and those are linked (`PhotosDrop`). A file from there that the last drag does not name is refused.
- **Locate…** takes the chosen file for the source, whatever its bytes are. **Locate Folder…** looks for everything that is missing: a file at its own path only needs to be approved; any other is found by name and bytes, which are known of photos from their
  facts and of linked texts and parameter files from `mirror/`. Of several matches none is taken, and the message names them. The command is `relocate_sources`, which also takes a relative path, for a new name in the book's folder. **It is no step of Undo**, and Undo of another edit leaves the original where it was found.

`checks/import-files.mjs` drives all of it without the panels, and compares the saved book with what Electron's own import writes for the same files.
**Without being asked** (`SourceSearch.inChosenFolders`, once for a source or folder): originals that are missing are looked for in the folders that were chosen with Locate Folder… before, which `approvals.json` has. Only the bytes count there, never the name that the book gives, so no book has this Mac
read a file by naming it. An original on a disk that is not connected (`/Volumes/…`) is away, not missing, and not looked for: a backup of it is not to take its place. A folder with too much in it is forgotten. A linked text or parameter file that got another name in its folder is found by its
file number and the time it was created or, where that is not known, its size and date (`BookFileSources.follow`). Neither is a step of Undo; the status bar says it.

### Copy into Book

*Copy into Book…* and *Copy All into Book…* (`BookEditing+Copies.swift`, `BookCopies`, after `collectSources` of `desktop/source-actions.ts`) copy the originals of linked files into the book's folder; photos of Lightroom Classic and Photos are made by their app in full size.

- **It always asks first**, also while something is away or still loading. The question, and the answer afterwards, name the texts and files whose original is away: of those the book's own copy (`mirror/`) is taken, which may be older.
- **A text that is written meanwhile** is copied as it is at the end. The photos are copied first, which can take minutes; then the texts are saved in their editors, which take no keys until the book has the copies, and just before the edit each text and file is compared with its copy
  (`BookSession.areCurrent`) and copied anew if it differs.
- Nothing is made if one original is missing. A photo that its library cannot make stays where it is, and the answer names it.
- The copies come into the folder as those of an import do: with the record that a crash is cleaned up by, and then one `relocate_sources`. That is refused, and the copies are taken out, if a source was located or replaced meanwhile.
- **It is no step of Undo**, as in Electron, and the question before it says so. The originals are only read.

### Files the book no longer uses

Undo of an import and removing an asset leave the copy in the folder, for Redo. `BookSession.unusedFiles` lists those in `photos/`, `texts/` and `files/` that nothing names: not the book, no step of Undo or Redo, not the version of Revert to Last Opened or the place where that would look for a source that was located or copied since, not `project.json` and `photos.json` as they are on disk, no import that is under way. None is listed while a change of another program waits for the user. Any string of a
manifest counts as a name, so a field of a later version keeps its file. Manage Assets says how many there are; *Review…* lets the user choose, with nothing chosen at first, as in a folder that other Macs change a file can come before the book that uses it; what is chosen goes to the Trash, if it is still as listed and still unused. Nothing goes there by itself, and nothing is deleted.

### Pictures that are files

`BookFileSources` follows the photos in the book's `photos/` and the linked photos, texts and parameter files outside it, one actor for each open book.

- **Where a file is** comes from the book (`photos.json`, `project.json`) and, for a linked one, from this Mac's `approvals.json`. A linked file that is not approved there is not opened, looked at or watched: it
  is `unapproved`, and shown from the preview the store still has.
- **What is made of it** is what Electron makes: the SHA-256 of its bytes as digest, the preview under that digest in the shared store, and its fact (size, date, camera, rating …), without `revisions`.
- **Nothing is read twice.** `pictures.json` in the book's [state folder](#state-of-this-mac) holds the stamp each file had and its digest. A file with the same stamp, whose fact and preview are there, is not opened.
  A lost `pictures.json` costs reading the files again, no more.
- **Watching** is by folder, with FSEvents. A folder on a volume that does not report changes is looked at every 10 s. A file is read once it was quiet, and not while the user edits in the page.
- **`mirror/`** holds copies of the linked texts and parameter files, for other Macs. `BookSession.record(mirror:linked:)` writes it as Electron does, outside the journal and Undo like the facts. `take(mirror:)` puts copies there that other Macs sent (see [the sync engine](#what-is-written-in-which-order)).
- A linked text or parameter file that changed is an event of its own (`linked`): the service loads the book again. A photo is not: its new report goes over in `showPictures`, and only its sheets are drawn again.

### The asset strip

Without `--document-service` the strip is made in the app, and the service is asked nothing for it: `StripAssets` (`Sources/App/`) puts together

- what the book says (`BookSources`, `Sources/BookCore/Live/`): its photos, texts and parameter files, where each is used or set aside, and the types of file its template takes;
- how each picture is (`OpenBookPictures.details()`): state, thumbnail, size, date, rating and the rest of its fact;
- what the texts hold (`TextExcerpt`): from the book as it is edited, and of a linked one from its file, or from `mirror/` while that is away.

`AssetState+Book` makes the strip's state of it. A photo that is not as it should be says so on its tile (`assetStateLabel`): Loading, Missing, Offline, No access, On another Mac, Not approved, Unavailable; the tooltip has the
whole reason. Its thumbnail stays if there is one. Missing thumbnails are made in the background and come in groups. Retry in a tile's menu looks at the files and asks the libraries again; a photo of Lightroom that is offline also offers to open
Lightroom Classic, and a file Locate… and Locate Folder….

### Drags

The canvas (`CanvasDrops.swift`) takes three kinds of drags, over the live editor too, as that view registers for none. `BookWindowController+Drops.swift` says where one lands and makes one edit of it, on the live sheet and on a preview alike.
No page is asked: the page that draws a sheet says where its boxes are (`SheetPlaces`, event `places`; `measureSheetMetadata` of `src/render.tsx`), and that is kept as an attribute of the preview's file, so it goes with every link and copy of it.

- **Tiles of the strip.** A selected tile takes the whole selection along, any other goes alone and leaves the selection as it was. The first one goes into the box under the pointer, whatever that holds, the others into empty boxes of their kind in
  the layout's order, and photos that are left over to the first photo set with room (`LiveBook.plan`, after `sourcePlan` of `src/source-placement.ts`). Beside the boxes they fill the empty ones.
- **Files** of the Finder, and those that another app has yet to write (`NSFilePromiseReceiver`). On a box they are imported and the first that fits is placed; a photo set gets all photos. Beside the boxes, on the strip and anywhere else in the
  window (`FileDropView`) they are only imported. A drag with nothing the book takes is refused, and Option turns copying into linking and back.
- **The photo or text of a box.** On its sheet the page moves it. Where the drag leaves the sheet, or comes within 48 points of the canvas' upper or lower edge, the app begins a drag of the system with it (event `carrying`), which goes to
  any sheet; the canvas scrolls at these edges. It moves into an empty box, swaps with a filled one, and joins a photo set at its end (`drag_content`).

What would get the drop is outlined: the box, or the sheet if its empty boxes would be filled. Where nothing is outlined, tiles and the content of a box are refused. A preview that was drawn before the app kept the places has none: its sheet
takes tiles as if they were dropped beside its boxes. With `--document-service` only tiles are placed, one at a time: by the page on the live sheet (`AssetDragBridge`), and on another once that is in the editor.

**The Files tab** has a menu “…” with Locate Folder…, Copy All into Book… and Manage Assets…; the filter has *Needs Attention Only*. A double click is Quick Look, ⇧ with the arrows extends the selection, Home and End go to the ends. The View menu of the strip has a switch for each mark that the photos' libraries know (stars, flags, colour
labels, favorites); a rejected photo is dimmed while its flag shows.

**Manage Assets** (Assets menu, `ManageAssetsWindow` around `ManageAssetsView`) lists all assets of a book in a table, with filters by kind and by what needs attention. Its commands are those of the strip, for all that is selected, and its questions appear in it. It never becomes the main
window: menu bar and Undo stay those of the book.

The top edge of the strip is dragged to make it taller, from 120 points to half the height between the toolbar and the status bar (at most 600). The tiles have no size of their own: photos fill the height in one row, text cards show more lines, and files get more rows. The height
is kept for each book. In a narrow window the header first shortens the search, then shows its buttons as symbols with tooltips, then leaves out the filter chips and the counts (`AssetStripView.fitBar`). `checks/asset-panel.mjs` holds all of this.

The strip follows edits, changed files and libraries, at most every 0.3 s, or 1 s while previews come. While the template cannot be read, everything that is kept counts as used, and the spreads are numbered.

### What a digest means (#587)

**The digest of a picture without a file is the name of its preview, not a checksum.** It is made once, from the bytes of
the first preview stored of new content. After that it is looked up and compared with other digests, never computed again
from a stored file. Whether a picture changed is told by its library's content revision, which no encoder influences.

1. The preview is stored and the content revision is the recorded one: digest and preview stay, whoever made them.
2. The content revision is the recorded one but the preview is gone (pruned, or not synced): the new one is stored under
   the recorded digest.
3. The content revision moved, or the user chose Refresh: a new preview, named by its own bytes.

So the first time an updated Mac opens a book whose previews Electron made, nothing is fetched, recorded or uploaded for
them; only edits from then on make previews with ImageIO. When two updated Macs sync that book, both hold the same
digests and there is nothing to send. An edit in a shared library reaches both, each makes its own preview, and their
digests may differ. Sync compares the content revisions (`PushedFacts.haveSameContent`): if both facts are of the same content of the same
picture, the version that is on the remote keeps its fact and its preview, this Mac takes them, and nothing goes up. Without a content revision on both sides the digests are compared. Sync checks downloaded bytes against their own SHA-256 beside the digest, which stays right.

Two costs. A preview remade under rule 2 does not have the bytes a snapshot recorded: should the remote lose that
preview, this Mac cannot put it back as it was, and its next push uploads its own. And an edit that moves the content
revision but no pixel counts as a change once, where Electron, comparing its own bytes, saw none.

**A "relink" that points a photo ID at another asset must remove its fact.** With the same revision (which holds only the
last edit, the size and the caption, for Photos), another photo would keep the old one's preview, and one remade under
rule 2 would put the new photo's pixels under the old digest.

**The 1 GB limit of the store can evict previews of a large book.** The one real store looked at holds 1.0 GB already.
What is evicted is fetched again, under rule 2, where its library can be reached.

ImageIO's quality 0.5 is about mozjpeg's 82: on 51 photos of a real book at 700 px, 33.2 dB to 32.6 at 9% more bytes.

CMYK originals convert to slightly different colours than Electron's, as ColorSync does it here ([how much](#print-and-export)).

### Thumbnails of the asset strip (#614)

`PictureRenditions.thumbnails` hands out what is on disk at once and makes the rest 8 at a time (fewer on a small Mac).
On a real preview store of 3,801 previews (1 GB, in the system's file cache; Apple M6, release build):

| At a time | None made yet | All made |
| --- | --- | --- |
| 1 | 27.3 s (7.2 ms each) | 0.18 s |
| 4 | 6.8 s (1.8 ms each) | 0.17 s |
| 8 | 4.2 s (1.1 ms each) | 0.18 s |

For the 1,193 pictures of #614 that is about 1.3 s once and 0.06 s from then on. They take 20 KB each. To measure again:
`IMAGEFLOW_REAL_PROXIES=<copy of a store> swift test --package-path mac -c release -Xswiftc -enable-testing --filter PicturesMeasurements`.

### Print and export

`PictureRenditions.print` makes the renditions for print (`-print`) as sharp does for the Electron app: upright, in sRGB, mirrored and
then turned as the box says, scaled down to the placement's width and never up, as JPEG, or as PNG with transparency. An upright
sRGB JPEG that needs none of this is passed through. Three are made at once: a photo of 24 megapixels takes up to 0.45 GB meanwhile.

The scaling is vImage's Lanczos. Against sharp's lanczos3, for three sample photos from 6000 to 1600 pixels across:

| | Island | Aurora | Peaks |
| --- | --- | --- | --- |
| vImage, as used | 41.7 dB | 43.5 dB | 43.6 dB |
| vImage, high quality (5 lobes) | 40.1 dB | 42.5 dB | 41.1 dB |
| Core Graphics, high | 36.5 dB | 39.3 dB | 34.9 dB |

What the JPEG then loses, and its size:

| | Island | Aurora | Peaks |
| --- | --- | --- | --- |
| sharp, 95, 4:4:4 | 41.4 dB, 875 KB | 41.6 dB, 784 KB | 42.6 dB, 695 KB |
| `FullColorJPEG`, 95, 4:4:4 (used) | 41.4 dB, 879 KB | 41.7 dB, 786 KB | 42.7 dB, 706 KB |
| ImageIO, 0.98, 4:2:0 | 39.8 dB, 817 KB | 40.7 dB, 740 KB | 41.1 dB, 660 KB |

ImageIO halves the colour resolution at every quality, 1.0 too, and none of its options changes that; single pixels are then wrong by up to 83 of 255, instead of 27. So `FullColorJPEG` writes the file: a baseline JPEG
with libjpeg's tables for the quality, which are the ones in Electron's files, the fixed codes of the standard, and an sRGB profile. It works on all cores, about 70 ms for 24 megapixels.

**CMYK originals** come out slightly different from Electron's, since ColorSync converts them here and lcms there. The same photo in the Generic CMYK profile differs by 0.9 of 255 in the mean and 12 at most, in sharp's own CMYK
profile by 2.3 and 35. The rendering intent makes no difference, and neither of the two is the right one, so this stays.

`OpenBookPictures.printOriginals` finds the originals: files from their places, pictures in a library made by the library. A photo that cannot be had is printed from its preview and
its page marked.

**What a library made is kept** in `<user data>/Cache/originals` (`PictureOriginalStore`), so the next export has it at once, and the renditions made of it for print too. The name has the
picture and a revision (`PictureRevisions.printKey`):

- In Lightroom any change that it counts makes the photo anew, a rating too: the hash of the develop settings may miss an edit (ADR 0011). In Photos the content revision, which moves with every visual edit;
  a new caption does not count. (Electron asks again for that too.) One that changes while it is made is asked for up to three times.
- A file reaches the disk before it gets its name, as do the renditions for print, and is looked at once in each run of the app before it is printed: one that is not whole is made again.
- A whole file is never replaced, as another export may be reading it: a photo that is in a book twice, or in two books, is printed from the same one.
- The store holds 5 GB. The older versions of a photo, then those used longest ago, go when the app starts, and nothing goes that this run of the app has printed.

**Export Proof…** (⌥⌘E) prints 1, 4 or 12 spreads to an A4 sheet, for reading. The shared page lays the sheets out (`view=proof`, `view=cover-proof`; `src/proof-sheet.ts`), with photos no
larger than they show there. `SwiftPages.proof` draws the spreads, then the cover, in one hidden page after the other, and `PrintedBook.bind` puts the cover first. A cover that cannot be drawn is left out, which the
notice says. The choices are SwiftUI (`ProofOptionsView`) in the accessory view of an `NSSavePanel`, since SwiftUI's `fileExporter` has no place for choices; `ProofChoices` remembers them.

**The question before an export with problems** (`ExportQuestionView`, a sheet) and the notice after it use Electron's own words: `CheckScript` runs `src/export-errors.ts`. Originals that cannot be had are
one line for each cause. After the export of the content its findings, those about the PDF itself included, are the Book check of that state of the book, with rows for its panel made in JavaScriptCore (`exportCheck` of `service/agent-checks.ts`; a text is named after its file there); what the last check said of the cover and of the template's types
stays (`BookJobs.printed`). If the book was not checked in that state, a check follows. In UI checks nobody is asked, unless `export` is told `"asks": true`.

## Compiling templates in Swift

`Sources/TemplateCompiler/` (target `ImageFlowTemplateCompiler`) makes of a book's template what `bundleTemplate` in `desktop/project.ts`
makes of it in the document service, byte for byte: the script and its source map, the styles, the pictures and fonts, the URLs of `assets/`, the
picture scopes, the warning about outdated packages, and the template hash. **The app uses it except with `--document-service`** (see [The template of an open book](#the-template-of-an-open-book)).

- **`TemplateCompiler`** is what a session depends on: `compile(template)` answers a `TemplateBundle`, or throws a `TemplateCompileError` (the template's
  fault: the message and the problems with file, line and column that the Book check shows today) or a `TemplateCompilerFailure` (the compiler gave no
  answer, which says nothing about the template). Neither knows of esbuild or a process, so an iPad app can fill it with something else;
  all but `EsbuildTemplateCompiler.swift` compiles for iOS.
- **`TemplateFiles`** is where the files come from. `TemplateSnapshot` holds them in memory and can read them from a folder.
- **`TemplateResolver`** decides what an import means: a file of the template, a package saved in `vendor/`, or `imageflow` and React, which the app gives.
  Everything else is refused, with the service's messages.
- **`EsbuildTemplateCompiler`** (macOS) runs the native esbuild binary, one process per compile. It asks over its stdout for every import and file and is answered from
  memory; it is told of a folder that does not exist, gets an empty environment and writes nothing. After 30 s, or when the task is cancelled, it is killed. If it dies, that compile fails and the
  next one has a new process. No template code runs here.

**The binary** is the one `npm ci` installs (`node_modules/@esbuild/darwin-arm64/bin/esbuild`), which the Electron app ships too. `mac/build.sh` copies it to `Contents/Helpers/esbuild`. Its stdio
protocol is private to esbuild, so the build stops when its version is not `EsbuildTemplateCompiler.version`, and `tests/mac-template-compiler.test.ts` fails when `package.json` pins another one. That
test also compares the lists of exports in `HostModules.swift`. A signed app needs the helper signed as nested code before the app: hardened runtime, a timestamp and no entitlements (it needs neither JIT nor
files). In an app with the App Sandbox it would need `com.apple.security.app-sandbox` and `com.apple.security.inherit`, and nothing else. A packaged app also has to carry esbuild's licence.

### Checking types

`TemplateTypeChecker` (`check(template)` answers a `TemplateTypeReport`, or throws a `TemplateTypeCheckFailure`) is as free of processes as `TemplateCompiler`, so an iPad app can fill it with the JavaScript
TypeScript in a web view. `TypeCheckProgram` holds the rules of `desktop/typecheck-worker.ts`: the compiler options, which files are checked, the limits (512 files, 8 MiB, 32 levels) and which findings count.

`NativeTypeChecker` (macOS) runs TypeScript 7, the native compiler, one process per check: `tsc --api -async`, JSON-RPC over its stdin and stdout. The whole file system it sees goes with the first question
(`fileSystem` of kind `full`): the template's sources, the declarations in `vendor/types`, the app's `imageflow` and React types, and TypeScript's libraries. It has no other. The callbacks it could ask for the disk with are set to
`error` as well, its environment is empty and it writes nothing. The names in that file system are made up (`/imageflow-book/template/…`), so a report is the same for every book with the template. It is killed after 15 s, above
1 GB of memory (looked at every 50 ms) and when the task is cancelled.

**The binary** is `@typescript/typescript-darwin-arm64` (Apache 2.0; 25 MB, arm64 only), an optional dependency whose version and checksum `package-lock.json` has. `mac/build.sh` copies it to `Contents/Helpers/tsc`, and the declarations with
TypeScript's licence and notices to `Contents/Resources/template-types` (5 MB). It does not start without a `lib.d.ts` beside it, though it reads none of it: `Helpers/lib.d.ts` is a link, as a file there would keep the app from being signed. The API belongs to one version: the build stops when it is not `NativeTypeChecker.version`. For another one, run `TypeCheckTests`, which compares its findings with
those of the service's TypeScript 5.9. In a signed app it needs what esbuild needs; Microsoft's signature and its entitlements are not needed.

What it finds otherwise than the check of the Electron app (`desktop/typecheck.ts`), all from TypeScript 7 itself, also on its command line:

- `import './nothing'` that is not found is error 2882, not 2307.
- While a field of `defineTemplate` itself is wrong, the functions inside have no types: that is reported (7006, 7031), and what is wrong inside them only when the field is mended. 5.9 reports both at once.
- Messages: of several overloads only the last is explained; the members of a union or an `Omit` may be in another order. Paths in a message are the book's (`template/parts/a.ts`), not those of this Mac.

And from the snapshot it is given: dotfiles are not checked, and a link that leads nowhere counts as absent (the service gives up on the whole check).

**Tests:** `node mac/test.mjs TemplateCompilerTests`, and `node mac/checks/run.mjs template` with the app.

Differences from the service, all in what a template hardly does:

- An `import()` or `require()` whose path is put together at run time (``import(`./maps/${name}.ts`)``) is an error that says so. The service looks for matching files on the disk.
- An import that leads out of `template/` is always refused as that. The service says "Could not resolve" when there is no such file.
- Dotfiles in `assets/` get no URL.
- `"type": "module"` in a `package.json` does not change how `index.tsx` sees the default export of a CommonJS file, and an object as `browser` field is not read.
- The source map of a script that itself names a `.map` file leads to that script, not to what it was made from.
- `vendor/manifest.json` that is no JSON is reported as an invalid manifest, without the parser's message.

### Rebuilding packages

A template's npm packages are a bundle in the book, `template/vendor/` ([ADR 0006](../docs/decisions/0006-template-capabilities.md)); a `node_modules` is never read. **Book → Template → Rebuild Template Dependencies** (windows with
the app's own windows; the native app had no such command before, and its document service never ran npm) makes it anew. `TemplatePackages` (`build(for: template)` answers a `PackageBuild`, or throws a `TemplatePackagesFailure`) is as free of processes as
the other two interfaces; a platform without packages passes none. `NpmTemplatePackages` (macOS) does what `rebuildTemplateDependencies` in `desktop/dependency-install.ts` does, and its files are the same bytes:

- **npm** is the user's own: the first `npm` on the app's `PATH`, else on the one the user's shell has (`$SHELL -ilc`, 8 s), else in `/opt/homebrew/bin`, `/usr/local/bin`, `~/.volta/bin`, `~/.local/bin` or `/usr/bin`.
  It runs `npm install --ignore-scripts --no-audit --no-fund --loglevel=error` with the app's environment, that `PATH`, and `npm_config_update_notifier`, `_fund` and `_audit` off. The registry and credentials are those of the user's npm
  configuration; an `.npmrc` in the template is not read. After 15 minutes it gets SIGTERM. No script of a package runs.
- **Where:** `~/Library/Caches/<bundle id>/template-dependencies/<hash of package.json and lockfile>` (in checks `$IMAGEFLOW_PREVIEW_CACHE/template-dependencies`), never in the book. The same packages again need no npm; the last four installations stay. One that
  runs goes on when the book is closed, and its result is there for the next rebuild.
- **The bundle** is esbuild's, reading the installed packages from the disk. TypeScript's command line says which declarations each import reaches (`PackageTypes`), and `tsconfig.json` is written for code editors.
- **Into the book:** `BookSession.replaceResources` exchanges `vendor/` and writes `package-lock.json` and `tsconfig.json` in one turn of the session, so all of it is one change: the template is compiled once and the page loads once. The same bundle again
  changes nothing. The template hash covers `vendor/`, and with it the key of the bundle cache.

**For code editors and agents** the rebuild also writes this app's declarations into `template/.imageflow-sdk/` and the skill into `.claude/skills/imageflow-templates/` (`AuthoringSDK`), byte for byte as the Electron app does, so neither takes
the other's for old. Both are no part of the book, and opening a book writes neither. [A new book and an exported template](#starting-a-book) get the declarations at once. The agent tool `rebuild_dependencies` is this same rebuild.
Nothing is written through a symbolic link in the book, such as a `.claude/skills` that leads to a shared folder. What was not written, for that or another reason, the window and the tool's `notice` say; the bundle is saved all the same.

The npm of all tests and checks is a script; none asks a registry.

### The template of an open book

`BookTemplate` (`Sources/BookTemplate/`), one per open book, follows the book's session. When something under `template/` changed it takes a `TemplateSnapshot` and compiles it;
a newer change ends the compile before, and an edit of the book does nothing here. `current()` waits for the template as it is now and answers with a file that holds the bundle, or
with what is wrong. It knows the `TemplateCompiler` protocol only. The session, the edit queue and the rules know of neither.

**Who draws from it.** `SwiftPages` serves the file to the page, to the previews and to the hidden pages of the Book check and the export.

**The cache** (`TemplateBundleCache`) is `~/Library/Caches/<bundle id>/templates`, one per user, for all books; in checks `$IMAGEFLOW_PREVIEW_CACHE/templates`.

- The key is the template hash and the compiler's `fingerprint`: the version of esbuild, its flags, the lists of exports of `imageflow` and React, and `EsbuildTemplateCompiler.generation`,
  **which has to be counted up when a change of the Swift code changes what comes out**. Books with the same template share an entry.
- A template with symbolic links has no hash. It is compiled each time the book opens, and its file is never looked up.
- It holds at most 256 MB, the type reports included. What was used longest ago goes first, never the entry just written.
- An entry is written beside its place and moved there. It starts with its own SHA-256, so one that is not whole is removed and compiled again.

**Types.** `types()` checks them when the Book check asks, once for each state of the template, also between launches: the report is in the same cache, under the template hash and the checker's `fingerprint` (version,
options and a hash of all declarations). `SwiftPages.check()` puts the findings first in the report as `checkProject` does with those of
the Node type check: `typescript-error`, with file, line and column; `typescript-timeout`, `typescript-out-of-memory` and `typescript-unavailable` for a check without a result, which is not kept.
A window with `--document-service` has no type check in its Book check (nor has the Electron app's window: only its agent tool asks for one). Without the helper there is none either, and the log says
`The Book check leaves out the template's types:` and why. A template that cannot be compiled is reported as that alone.

**Errors.** A `TemplateCompileError` is said in the status bar as the service says it, the sheets of before stay, and the Book check lists its problems as `template-compile-error`. It is kept until the template
changes. A `TemplateCompilerFailure` has words of its own (`template-compiler-failed` in the check), and is tried again at the next question. Without the helper in the app bundle, or when the cache cannot be
written, the book cannot be shown, and the window says why.

`swift test --package-path mac --filter BookTemplateTests` tests the cache and when it compiles. `node mac/checks/swift-document.mjs --only template` (`checks/swift-template.mjs`) has the app
open, edit, check and export a book after changes of its template.

**What it declares.** `TemplatePages` (`Sources/App/`) is the `TemplateDeclarationsSource` of the rules. It opens a hidden page (`view=declarations` of `src/render.tsx`) with the compiled bundle, and needs no
document service. `DeclarationsPage` (`Sources/BookTemplate/`) answers each request of that page and refuses all others: the page has no network.

- It gets the scripts and assets of the template and the ID of the template that the book names, which the page compares. The photos, texts and files of the book are empty: declarations are made when the
  template is loaded, before there is a book. A template that calls `file()` while it is loaded gets no file. The styles are left out too.
- It is read in the default format, once for each compiled bundle. An edit of the book opens no page. Until new declarations are there, or if they are not valid, edits are judged by those before.
- The page is of the template's author, so its answer is not trusted: at most 8 MB, within 30 s, and checked as `readDeclarations` does (`Template(reported:)`).
- The editor app comes from `Contents/Resources/editor`, where `build.sh` copies `dist/index.html` and `dist/assets`: run `npm run build` first. It is the same in development and in a packaged app.
- What is wrong is said in the status bar. In the Book check it is `template-declaration-invalid` or `template-id-mismatch` for each problem of the declarations, `template-load-failed` for a template that throws or does not
  finish, and `template-page-failed` when the page itself failed, which is tried again at the next question.
- Without the helper in the app bundle there is no compiled bundle here and so there are no declarations: edits are refused with the reason.

## Pages without the document service

`ImageFlowBookPages` answers what the pages of a book load, so that no Node process has to: the editor (`https://editor/`), the live sheet, the previews, the Book
check and the export (`https://render/`). `checks/no-node.mjs` holds that: the app, copied out of the checkout and with an environment that knows no Node, opens, edits,
saves, previews, checks and exports a book, and nothing runs but the app and macOS.

- `SwiftPages.editor` and `SwiftPages.host` (`Sources/App/SwiftPages*.swift`) answer the editor and the hidden pages. Only these two hosts are the app's own in a page; every
  other address goes through the rules of [the sites](#sites-a-template-may-reach).
- `LocalDrawings` decides which sheets are drawn again, by what each draws of the book, its pictures and its texts.
- `BookJobs` has the Book check, the export and the changes that end them. An edit during an export stops it, new facts of a picture that was fetched for it do not.

- `PageBook` is a book as its pages know it, made anew after each edit and then never changed: `data` is what `renderData` of `desktop/project.ts` gives, `summary` what
  `projectSummary` gives. Left out are the state `not-downloaded` and the apps a source opens in.
- `BookPageServer` answers `https://render/…` with the addresses of the render server: the built app, the data, the photos (`photo`, `thumb`, `proof-photo`, turned
  and at a width), the template and the pictures it draws. Nothing listens on a port. The address of a photo stays the same from edit to edit for as long as the picture does.
- `FontFile` reads which characters a font has and its PostScript names, from WOFF2 too, without Core Text.
- `SwiftPages` (in the app) makes the `PageBook` of an open book. `forPrint` makes the copy for an export, with the originals; `PrintCopy.checkIsCurrent` refuses the PDF
  when the book was changed meanwhile.

The Book check and the print come from the page that drew the book, in place of a second program that reads its status:

- `window.imageflowCheckReport()` (`src/check-report.ts`) gives the findings as `desktop/check.ts` does, which calls the same functions. The line of the template that a layout threw at
  comes from the bundle's source map, which the page reads (`src/template-location.ts`; the Electron app does it in Node).
- `window.imageflowPreparePrint()` (`src/print-plan.ts`) marks the pages with unavailable originals and says what the PDF has to be. `PrintedBook.finish` then checks the pages'
  number and size, the fonts and the transparency, and sets the boxes; `PrintedBook.save` puts the PDF in place in one step. `desktop/export-pdf.ts` goes by the same plan. The mark is
  a picture without transparency, so that it brings neither a font nor anything a format forbids.
- PDFKit writes the PDF. It keeps every stream of a Chromium PDF byte for byte (photos, fonts, contents), and leaves out a crop or bleed box that is the whole page, which is what a
  missing one means.

Tests: `BookPagesTests` compares a small book with what the TypeScript gives for it (`Fixtures/book.json`, made anew with `node mac/Tests/BookPagesTests/Generator/generate.mjs`).
A book of 43 sheets and 1,193 photos is made in about 0.2 s.

## When the document service stops

A document service that ends by itself (a crash, a memory kill, a signal) no longer ends the window. The window starts a
new service, opens the same book in it and carries on, in the same window and on the same sheet:

```
running ──service ends──▶ reconnecting ──book open again──▶ running   (a notice says what the crash cost)
   ▲                         │  ▲ the service ends again, or the book cannot be opened
   └──── Try Again ──── stopped ◀┘   (3 deaths within a minute, or the reopen is refused)
```

- **While it reconnects** a banner over the canvas says so and nothing takes an edit: the Inspector, sidebar, import,
  repair, export and Undo/Redo refuse (`acceptsEdits`), and every request that was waiting on the dead service has
  failed, so no control stays busy. The sidebar, previews and canvas stay as they were.
- **The book** comes back through a normal open: a save the dead service had begun is recovered from its journal, and
  its writer lock is taken over. A book edited in place keeps what was saved; a disposable copy (no `--edit`) starts over
  from the starter book, and the notice says so.
- **Text in an open inline editor** is read from the editor's page before it is taken down. If the field still holds what
  the text started from, the text is saved as an ordinary change of that field; if the service saved it first, nothing is
  done; otherwise (the field changed, is gone, or is a caption) it is kept and the field offers it through its own
  recovery (`src/inline-draft.ts`). A temporary copy cannot offer it again, so there the notice shows the text itself.
  **What was entered into a field** of the Inspector, the book settings or the selected photo and not yet committed (a
  text being typed, a number, a colour waiting for its pause) is read before the focus moves (which would commit it into a
  window that takes no edit) and treated like a request in flight; a selected photo's field is named, not applied. An
  open **crop editor** is named in the notice: what was changed in it is not saved. A save that was out when the service
  ended is mentioned only when the page cannot say whether anything was open in it.
- **The request in flight, and edits waiting behind it,** are never sent again blindly. A parameter set from the Inspector
  (in flight, waiting behind the live editor's save, or typed) is sent again only if the reopened book still holds the old
  value, and only if the book and the sheet are still as they were when that was read; if the service refuses it, the
  notice gives the service's own reason. A text that went into no field is never lost: the whole is kept as a draft where
  the field's editor can offer it, and the notice shows it shortened with a **Copy Text** button for the whole. Anything else the service may have carried out (a save, an import, a structural edit) is told as "may not have been
  applied". An edit the window held back (Duplicate Spread, an import or repair waiting behind the save, a layout switch) was
  never sent, and the notice says it "was not applied". A request for a change that comes while the window reconnects says
  so in the status bar instead of doing nothing.
- **Undo and Redo** start over, as after a change from outside: the history lived in the service.
- **Stopped.** After three deaths within a minute, or when the book cannot be opened again (a writer lock that is stuck,
  say, whose message is shown), the window stops with the reason and two buttons: "Try Again" and "Close Book".
- **Quit and close** work in every state, also while reconnecting, and leave no process behind.

The editor page's backup of typed text lives in `localStorage` of a loopback origin with a random port, in a CEF cache that
is new for each app run (it is not made persistent), so neither a new service nor a relaunch ever found it. The app now
mirrors the page's copy into a file of its own while a text editor is open, after each save (also while the window closes,
so a saved text's backup goes) and when the editor is taken down, and puts it into each new editor page before the editor
is shown, so the page's own recovery offers it. There is one file per book,
`~/Library/Application Support/<bundle id>/inline-drafts/<hash of the page's key for the book>.json` (the key is the one the
page files the book's drafts under, which the service reports as `BookInfo.draftKey`, so a renamed or moved book keeps its
drafts), written whole and moved into place (mode 0600), so two running apps never overwrite each other's; only the open
book's backups go into its page. The file goes with its last draft, and files nothing was saved to for 30 days are removed
when a book opens. A temporary copy keeps its file in its work folder. A run
under the test control (`IMAGEFLOW_TEST_CONTROL=1`) keeps the folder under its `--work` folder instead
(`IMAGEFLOW_DRAFT_STORE` names another). Electron is unchanged: only the native shell reads the bar's `draft` field.

`ServiceRestart.swift` holds the decisions (restart or stop, the request in flight, the rescued text, the draft store),
`BookWindowController+Restart.swift` carries them out.

## Books as documents

`node mac/run.mjs` runs the app with an `NSDocument` for each book (`Sources/App/BookDocument*.swift`) in front of a
`BookSession` of [the book store](#the-book-store). The window shows the session's book and edits it
(see [Editing in the window](#editing-in-the-window)), and the app answers its pages (ADR 0018). Started without any argument, as by the Finder, the app keeps its state in ImageFlow's
folder in Application Support.

```sh
node mac/run.mjs [--as-app] [--book PATH]   # a copy, of the starter or of PATH; its state goes with it
node mac/run.mjs --edit PATH [--state DIR]  # PATH itself
```

It needs the CEF build: the WebKit editor has no hidden pages to read a template in.

The app opens each `--book PATH` where it is; copying is the caller's matter. What it keeps outside a book (approvals, the history of saves, the record of a save that is
under way; not unsaved edits, which are only in memory until they are saved) is in one folder per book:

- in `books` of the user's `Application Support/ImageFlow`, or of `--user-data DIR` instead of that. What 1.0 keeps of the book there is taken over at the first opening, and a book that 1.0, the
  document service or another run has open is refused. The other way round 1.0 and the service do not see that this app has a book open. `--state DIR` names another folder than `books`, for tests;
- in `state` of `--copies DIR`, for the books in that folder: disposable copies, for which nothing of 1.0 is looked at.

AppKit never opens, saves, copies or reverts a book, and does not decide about quitting. What it calls goes to the session (the table under
[Under an `NSDocument`](#under-an-nsdocument)); what it tries otherwise is refused and noted (`AppKitRefusals`), and the check wants no notes.

- **Opening.** `BookDocumentController` opens a folder once: a second request for it, by any path, joins the first. Requests from before the app is ready, while
  it quits or while the book is closing wait. Books that AppKit wants to bring back after a restart are refused.
- **Closing.** A book that cannot be saved asks in a sheet: Try Again, Save a Copy…, Don’t Save, Cancel. After a copy, an edit that is not in it is asked about again.
- **Quitting** closes all books and asks about each that cannot be saved. A Cancel loses nothing, since what is given up is dropped after the last question; books that were closed by then stay closed. `applicationShouldTerminate`
  answers later, and AppKit waits in a run loop that does not run the main queue if `terminate` was called from it: code quits with
  `DocumentAppDelegate.requestQuit()`. While a sheet is up, AppKit refuses to quit.
- **Off** in the menus: AppKit's own Duplicate and Revert To Saved (the app has [commands of its own](#duplicate-revert-and-the-title)), Save As, Lock, Browse Versions, Move to iCloud, Print, Page Setup, Export as PDF, Share. The Finder’s Print does nothing. Rename and Move To work.
- **The type.** `build.sh` declares `ch.wirhabenzeit.imageflow.book` as imported and with rank Alternate; the Electron app exports it and is the Owner. As an owner a
  build of a checkout could become what the Finder opens books with. This changes when the app replaces the Electron one.
- **Undo** in the menu is the book's, except while text is typed, in a native field or in the page: then it is only about that text.
- **A book that cannot be saved** (a failed save, a conflict, a missing folder) says so in the status bar, in red and in front of everything else, until it can be saved again; the whole text is in the tooltip.
- **Not there yet:** Ctrl-C as a quit.

`build.sh` compiles the book modules to static libraries in `.build/mac-modules`, each only when its sources, flags or the compiler changed.

### Starting a book

- **New Book…** (⌘N, `NewBookWindow`, `NewBookContentView`) shows the templates of the library with a picture of each, and whether the book starts with the template's opening spreads or empty. Then the save panel asks for the name, which is also the title.
  `NewBookDocuments` (`Sources/Library/`) decides what is in it, as `createBook` in `desktop/main.ts` does; `NewBook` (`Sources/Book/`) writes it beside its place and moves it there, so a book is whole or not there. It then opens as any other.
- **The built-in templates** are in `Contents/Resources/starters`, with their names in `starters.json`; `bundle.sh` puts them there, for `build.sh` and for the Xcode project. A new book gets the declarations for those who edit its template from `AuthoringSDK`, as after a rebuild of its packages.
- **Welcome** (⇧⌘1, `WelcomeWindow`, `WelcomeContentView`) comes at launch if no book opens, with a click on the Dock icon while no window is open, and after a book that failed to open. It goes when a book's window comes up. `WelcomeBook.list` makes one list of the books
  that were opened on this Mac and those that [sync](#sync-in-the-app); a book is one row, whichever list has it. Rename changes the title in the book: one that is not open is opened for it without a window, saved and closed (`BookDocumentController.retitle`).
- **The recent books** (`RecentBooks`, also for File → Open Recent) are `native-recents.json` beside the app's settings, at most 20, with a picture of each cover in `Recent Covers`. A book that was moved is found by its bookmark. The first start takes over
  the Electron app's `recent-documents.json`, which is only read. The system's list of recent documents, for the Dock's menu, is noted only by an app with the user's own settings that is not in a check: copies in temporary folders are no use there.

### The template library

**Window → Templates** (`TemplatesWindow`, `TemplatesContentView`) lists, searches, imports, exports and removes templates, and starts a book from one. `TemplateLibrary` (`Sources/Library/`, tested without the app) is the Electron app's library: `Templates` beside the settings, with a folder and
a `library.json` for each template, and `template-trust.json` for the sites that are allowed. Either app reads what the other has written, and an `.imageflow-template` file is the same.

- **Importing** takes a folder or an `.imageflow-template` file, from the panel, dropped on the window or opened in the Finder. The files are copied first and judged there, and the template is loaded once in a hidden page without network, to hear what it declares. The
  question names its packages and sites. One with the same ID is moved aside before the new one takes its place, and then goes to the Trash; if the app ends in between, it is back or gone once the library is looked at again, and if it cannot be moved to the Trash,
  it is kept and nothing is imported. `travel` replaces `Travel` where the volume takes both for one name, and the user is asked then, too; the Electron app compares the IDs alone.
- `TemplateArchive` reads and writes the file without any other program. It refuses paths that leave the folder, links, and archives that are too large, as `desktop/template-archive.ts` does.
- **Removing** moves the folder to the Trash; in a check, to `Trash` beside its settings. A built-in template that an imported one had replaced is there again.
- **Pictures.** A template without a `preview` of its own is drawn: its first opening spread, in a hidden page. One whose sites the user has not allowed is not drawn, and has no picture. Which sites it may reach is of its hash,
  so it is drawn from the very files with that hash, or not at all if the library has others by then.
- **Not here:** pickers that a template brings of itself.

### Sync of the template library

The templates that were imported are the same on all Macs that sync their books through one storage (`Sources/Library/LibraryPass.swift`, `LibrarySync.swift`, without AppKit). The records are Electron's (`desktop/template-library-sync.ts`): `templates/operations/<id>/<revision>-<uuid>.json` says that a
template is there, with its hash and its archive, or that it was removed, and `templates/archives/<sha256>` has the files. What this Mac and each storage last had in common is in `template-library-sync.json` beside the settings, which either app reads.

- **A pass** (`LibraryPass`) first sends what has changed here since then, then takes in what holds in the storage. Of two records the one with the higher revision holds, of two with the same the one stored later, then the greater ID: every Mac sees the same one win.
- **Stored later is not made later.** A Mac that has not seen the latest record compares the versions first, which the templates themselves say. If the storage has the higher one, that is taken. If this Mac changed the template since they last had it in common, its version is sent,
  also with an equal number, as in Electron. If they never had one in common (the first sync), the user chooses in the Templates window: **Keep This Mac’s** or **Use the Other**. Until then neither is touched, and the other templates sync. That is also asked for equal versions with different files.
  Electron sends in all these cases, and an old copy could replace a newer template on every Mac.
- **A removal is only of what was seen.** If another Mac has changed a template since, it comes back here, and is not removed there.
- **What is replaced here** goes to the Trash, called by its name and version (Electron's `.replaced-…` is hidden there; so it was for imports). The Templates window names each template that another Mac's version replaced, until the user clicks OK. Records and archives stay in the storage, as in Electron.
- **Nothing is deleted.** A template that was replaced or removed elsewhere goes to the Trash. If the Trash does not take it, it stays and the pass says so; Electron deletes it then.
- **What is only missing is no removal.** A library folder that is gone, files that cannot be read, an import that was cut off: none of these takes a template away from another Mac. Only a template that is gone from a library that is there does.
- **Cut off anywhere**, the next pass goes on. An archive is stored before the record that names it; a template is in its place before it is noted; the notes are saved after each one. The ID of a record is made of what it says, so a record whose answer was lost is stored again as the same,
  with the time it had. With a new one it would win over a change that another Mac made in between.
- **A template of another Mac is not trusted here.** It is checked as an import is, without asking and without allowing its sites: a grant is for one hash on one Mac ([ADR 0006](../docs/decisions/0006-template-trust-boundary.md)). One that this app cannot load, or whose archive is damaged, is left out and named, and the others go on.
- **Another storage or account.** Nothing is sent or changed until the user chooses **Sync Templates Here**, in the Templates window or in Settings → Sync. The first pass then merges both: what was noted of that storage before is forgotten, so no removal is sent, and an old removal there does not
  take a template of this Mac, which is stored again after it. The wish is noted before anything is sent, so a pass that was cut off does not count for the next account. A storage that the user has just chosen in Settings is taken without that question.
- **IDs that differ only in upper and lower case** have one place in most libraries and sync folders. One that has nothing to do with the other is not sent, and the Templates window names both. If an import has put `Travel` in the place of `travel`, that is stored as a change of `travel`, and no removal. ImageFlow 1.x reads that
  record and keeps its own version, as it wants the same spelling. Records that 1.x has stored in the folder of the other ID are passed over.
- **Records of a newer format** stop the sync of the library until the app is updated.

`LibrarySync` decides when: when the app starts, comes to the front (not within 5 s), wakes or is online again, half a second after the library changed, when the storage says that it changed, with Sync Now of a book, and otherwise every minute (all numbers but the half second are of [`SyncTiming`](#when-books-sync)). After a failure it waits longer each time, up to 15 min.
A full storage gets nothing more for a while, or until the library changes; what others have sent still arrives. A pass that finds nothing new reads one file and one list, and writes nothing. With **Sync automatically** off only Sync Now, Sync Templates Here and the button in Settings start one.

Other differences from Electron: a record that the storage has lost is stored again at its revision, not one higher, so it does not win over a change that another Mac made after it and that arrives late. A template with the files of a built-in one is taken in like any other.

`TemplateSync` in the app joins it to the storage of the books; the Templates window and Settings → Sync show `LibrarySyncStatus`. `LibraryPassTests` has two Macs over one storage, one that is cut off, and records as Electron 1.x wrote them; `LibrarySyncTests` has the times. Real iCloud was not tried.

### Duplicate, Revert and the title

These are commands of the app (`BookDocument+Commands.swift`), not AppKit's, which would copy or replace the folder behind the session's back.

- **Duplicate…** (⇧⌘S) copies the book as it is shown, with what is not saved yet, and opens the copy. “Include all files” is there if the book links files or has photos from Photos or Lightroom. `OpenBookPictures.collect` then gets every original, all or none, and
  `DuplicatedBook` writes into the copy's manifests where they are; the user's permission for the files elsewhere does not go along. The copy is written whole or not at all.
- **Revert To → Last Opened** asks, and can be undone. **Version on Disk** is there while something is not saved, and lets go of it, which Undo brings back, too.
- **Another program's change beside unsaved edits** asks which version to keep; Decide Later leaves both, and nothing is saved until then. Version on Disk asks again. If it is changed once more before the user has answered,
  they are asked about that version, too (`BookSession.settleOutsideChange`). If what is on the disk cannot be read, it is asked about after 3 s, as another program may still be writing.
- **The title** is the book's own (`set_title`), and what its window is called; a book without one goes by its file's name, which the title does not change. It is changed in the sidebar, where the file's name is offered, too.
- **A book that cannot be written** opens for reading only. It says so under its title, its spreads are shown as their previews and take no edits, and it can be exported and duplicated.
- **Quitting and closing** ask first if a book is being exported, and quitting also while originals are still being uploaded or a book is downloading.

`checks/new-books.mjs` makes a book from each built-in template, edits, closes and opens it again. `checks/library-windows.mjs` has the Welcome and Templates windows and the commands above. Given a folder, both save pictures of the windows there.

### Editing in the window

| | |
| --- | --- |
| `BookEditing` | One per document: takes the edits of the controls and the page to the [edit queue](#the-edit-queue), tells the page and the window what each change of the book changed, and is the document's Undo history. |
| `BookPanels` | What the window asks for the panels, by spread: the sheets with the facts of the book (`ShownSheets`), layouts, Inspector. `onDrawing` brings the previews (`ShownDrawing`), later and by spread. `onNews` says that a panel must be asked for again although the book did not change. |
| `SwiftPanels` | Implements `BookPanels`. The [sidebar](#the-sidebar), the [layout picker and the Inspector](#the-layout-picker-and-the-inspector) come from the book itself; what the template calls a sheet from the page; the previews and the drawings of the layout tiles from `LocalDrawings`. |
| `StripAssets` | The [asset strip](#the-asset-strip), from the book and the pictures. It knows nothing of the service. |
| `LocalDrawings` | Has the sheets and layout tiles drawn, and decides which are drawn again: those that draw something else of the book, its pictures, its texts or its template than before. |
| `SwiftPages` | [Answers the pages](#pages-without-the-document-service) of the book, makes its check and its copy for print. |
| `BookSites` | Decides [which sites the template reaches](#the-sites-of-a-book-as-a-document), asks the user and keeps the answer. It knows nothing of the service. |
| `TemplatePages` | Reads [what the template declares](#the-template-of-an-open-book) in a hidden page, for the rules, and says what is wrong with it. It knows nothing of the service. |

What the window does different from one with `--document-service`: an edit does not take the live sheet out of the editor and open it again. The page changes in place, the
sidebar, the layout picker and the Inspector are made again at once, and the previews of the changed sheets are drawn again once the edits pause for 0.3 s (`BookWindowController+Editing.swift`).
The asset strip is made again only after an edit that may change which sources there are or where they are used (`BookDifference.concernsSources`):
not after a parameter that names no source, nor after a crop.

- **Before ⌘S, closing, quitting, an export and a check** the window takes what is being typed (`settle()`): it ends the typing in a native field, enters at once what a control
  still holds back (a colour waits for a pause; `InspectorController.enterPending()`), waits for the answers to the edits of its own controls,
  and then always asks the page to finish, which ends an open crop or text and tells the edits that still wait there. If one is refused or cannot be entered, that step stops and says why; ⌘S then
  answers its completion handler with `NSUserCancelledError`, so that nobody takes the book for saved and no second alert comes up (`SavingBook`). A page that has told
  of no editor and no waiting edit (`editing`, `editBar`, `pending`) gets 3 s to answer, and is then not waited for. Before an edit of a native control only a page that has told of something is asked.
- **An export or a check** takes the book as it is then. An edit during an export stops it, with the reason.
- **Every edit of the book goes this way**, imports and relinking too. Which text a box holds is an edit like any other.
  The contents of a Markdown text (a file under `texts/`) have an edit of their own (`EditRequest.Edit.text`, `BookEditing.write`), as `src/project-commands.ts` has no command for them: one step of Undo, saved with the
  rest, and drawn again where it shows. A linked text, which is outside the folder, is refused. **Nothing in the window sends it yet**: the app has no Markdown editor, so texts are still changed in another program.
- **Spreads that come and go.** `EditQueue.newSpread(behind:)` works out what Add Spread adds, as the Electron editor does (`BookCore/Commands/NewSpread.swift`). The new spread or copy is selected, after a deletion the
  one that takes its place, and Undo and Redo select what they bring back (`SheetSelection`). What is still being typed in the Inspector is entered before the spread is duplicated, swapped or deleted.
- **What a layout set aside** is listed in the Inspector (`InspectorKept`, `KeptContents`), in the sections "Set aside" and "Replaced" as in Electron. The list comes from the book (`EditQueue.keptContent`), not from the
  service. *Place in…* sends `place_kept` and is refused if the box no longer holds what the menu said (`.applyIf`), so a box filled meanwhile is not overwritten; *Discard* sends `discard_kept`, which names the photo or text
  and is refused once that is gone (`.apply`). Not there: dragging an item of the list onto the page, and the line that names element settings kept for other layouts.
- **A book without spreads.** The last spread can be deleted, as in the Electron editor. The window then shows `EmptyBookView`, in the middle or below the cover: the template's opening spreads as one step, or
  one of the layouts that can start a book (`EditQueue.firstSpreads`; New Spread takes the first). The page shows no such choice of its own here, and no sheet is open in it until there is one
  (`DocumentCoordinator.hasSheets`). The content export is off meanwhile.
- **A book that moved** is served from its new place, and the open sheet loads again.

### The sidebar

Without `--document-service` the rows, their labels, what may be done to each, the choices of *Change Layout*, the format, the cover and the counts come from the newest book (`EditQueue.sheets()`: `LiveBook.sheetList` and
`LiveBook.facts`) as soon as an edit is in it. With a template that cannot be read the sidebar shows what the book and the last valid declarations give.

- **Drawings come later, by spread.** A sheet that is new shows a placeholder until it is drawn, one that is gone goes at once, one that moved takes its picture along, and one that did not change keeps it.
  A sheet that the pages do not know yet can be selected; it opens once they have the book (`DocumentCoordinator.undrawn`).
- **Names.** What a template calls a sheet by its `title` function is known only to a page that runs the template. The editor's page is one: the frame of the live sheet works out the names of all sheets with every book it is given
  (`applySheet` in `src/render.tsx`, `pageTitles`), whoever made the edit, and sends them on before it draws. The page tells the app (event `names` of `src/page-protocol.ts`) with the revision of the book they are of. `SheetNames`
  (tested without the app) takes only those of the very book that is listed. It keeps the last name of a sheet as long as its layout is the same, also when its text changes, and otherwise shows the label of the layout until the page has named it.
  - It costs no page and no evaluation of its own, and nothing while a text is typed: that is no edit until it is entered. Of edits in quick succession the frame leaves out those that a newer one has overtaken.
  - A sheet whose `title` throws keeps the name it had; the others get theirs. The page itself then shows the error of the template, as in Electron. One that never returns holds up the frame, and with it all names.
  - A copy or a new sheet is named like the others, by what it holds itself and where it is: until its own page is there, the sheet that was open before stays in the page, and its frame names the whole book, also after Undo.
    Only when the page has to load another frame do the names wait for it: when the open sheet itself is deleted (also by Undo, once a copy is open), or when the book comes whole, as with a new picture
    or template. Until then the sheets keep the names they had.
- **A sheet that is gone while it opens** (Duplicate and at once Undo) is given up by the page (`gone`), and the one that is then selected opens (`DocumentCoordinator.openOvertaken`).

- **Issue dots.** A sheet on which the Book check found an error or a warning has a dot by its pages, in the list and above the sheet on the canvas, and Check This Spread in its menu.
- **Several spreads** are selected with ⌘-click, ⇧-click, ⇧-arrows and ⌘A, and deleted, duplicated or moved together, each as one step of Undo. The cover is selected alone, and the sheet on show is one of the selection. A sheet chosen on the canvas (a click, its menu, an arrow key) is selected alone, so a command there never takes spreads that only the list shows as selected; the menus say how many they mean.
  What a selection can do is worked out from the book (`SheetList.selections`, `spreadCommandState` of `src/spread-commands.ts`). A move is the command `move_spreads`, which orders the book as `spreadSelectionOrder` of
  `src/spread-order.ts` does. A window with `--document-service` selects one sheet at a time.

`node mac/checks/swift-document.mjs --only panels` makes every edit of the sheets and its Undo, and checks the list and what is on disk.
`--only names` (`checks/swift-names.mjs`, also part of `panels`) reads the names in the three samples, renames sheets, and prints how long a name takes.

### The canvas

`SheetDocumentView` draws the sheets and what stands above them; `CanvasController` says what, and holds the choices of the View menu.

- **Captions**: the pages and the name of each sheet, the issue dot, and for the selected one how its pages are laid out.
- **Guides** (View → Show Guides, off in a new window): bleed, safe area, and on the cover the spine and flaps. The page works them out from the template's format with the geometry the Electron app draws them with
  (`src/canvas-guides.ts`) and hands them to the app (`canvasInfo`), which draws them over the previews and the live editor alike.
- **Hover** outlines the sheet, page and box under the pointer, but for the selected sheet, which its editor marks itself. The boxes are those kept with each picture.
- **Canvas Layout** is one column or a grid of 1–4 (`SheetLayout`, pure); in a grid the up and down arrows go by rows. **Show Cover** hides the cover on the canvas only; choosing it in the list shows it again.
  Both are kept: the layout for all windows, the hidden cover by the book's path. A book of only a cover shows it.
- **Space-drag** moves a canvas that is zoomed in, unless text is being typed.

`checks/canvas.mjs` runs all of this in the app.

### The layout picker and the Inspector

Without `--document-service` both are worked out in the app (`Sources/App/SwiftPanels.swift`) from the newest book and the declarations of its template, with `LiveBook.layoutPicker` and
`LiveBook.inspector` of [the document core](#the-document-core). They are made again when an edit is in the book and when another sheet or photo is selected.
Windows with `--document-service` get both from the service (`service/inspector-parts.ts`). `InspectorForm` is what the views draw in either case; the settings are held by `SettingsModel` and drawn by `SettingsView` (`Sources/Inspector/SettingModel.swift`, `SettingViews.swift`).

- **The page says what is marked on it** (event `marks` of `src/page-protocol.ts`), since only a drawn layout knows. The Inspector leaves out the settings that are edited on the page, and lists the marked texts.
  `PageMarkMemory` keeps the answer for each layout. After a switch to a layout that the page has not drawn yet, the old settings stay, disabled, until it has, for 3 s at most.
- **The pictures of the layout tiles** are drawn in a hidden page, a batch at a time. Until they are there the tiles keep
  the pictures they have, also when another sheet is chosen: its choices, their labels and what a click does are there at once, a layout the last sheet had too keeps that sheet's
  picture, and one it had not is an empty card. The new pictures replace them all in one step. Grey tiles with a symbol show only where there was nothing before, or after 2 s without
  new pictures (`LayoutPickerView.patience`). The key they are kept under (`layoutTileKey`) is made of the book, so Undo finds the old pictures again.
- **A sheet shown as pages** has settings for each. Those of the left page are shown, or of the page with the selected photo.
- **Reset to Template Defaults** is in the context menu of the settings (`reset_parameter`). It leaves what is edited on the page.

**One selected asset** takes the place of the sheet's sections (`InspectorAsset`, `AssetInspectorView`) until its × is pressed, a sheet is chosen or an editor is opened. A photo has title, credit, alternative text and caption, each with the way back to what its original says; when and with what it was
taken, its size and up to what size it prints; and where it is placed. A text has its length, the fields of its header and what is wrong with them, its syntax, the beginning, and where it is placed. What was typed goes to the asset it was typed for, whatever is selected by then.

**A photo in its box** has a bar below the canvas while its crop is edited (`EditBarContentView`): zoom, both turns, Reset Crop, and in its menu Replace Photo… (thumbnails with a search, `PhotoPicker`), Crop Values… (the middle and the zoom as numbers), the flips and Remove Photo. While the Inspector is
closed the bar also has the settings of the box and Caption….

`node mac/checks/swift-document.mjs --only panels` (`checks/swift-panels.mjs`) checks this in the app.

### The automatic Book check

It draws the whole book, so it waits until 4 s after the last edit (1 s after any other change), and until the user is done editing in the page: it would end the typing. `CheckOrder` (tested without the app) decides when a check begins, which one a change
makes useless and which need not run; `BookJobs` carries that out. `SwiftPages.check()` runs a check in a hidden page and is cancelled like
an export, which closes the page.

- **A change of the book ends the check that runs by itself**, at once. The badge keeps the last report. One by hand runs to its end, and is
  never answered from an earlier one.
- **A book that was checked before gets that report again**, after Undo, say. The last 8 reports are kept with what they are of (`SwiftPages`): the contents of the
  book's documents, the stamps of its other files, and how often what is outside the book was read again (pictures and previews, linked files, the sites the template
  may reach). `BookRevision` cannot tell: Undo makes a new one. The count only grows, so whatever changed there makes every earlier report unusable.
- **A report is not kept** if something could not be loaded or drawn (a code that ends in `-failed`: a map without a network, but not one from a site the user has not allowed), or if the book changed while a check by hand ran.
- A window with `--document-service` has a new revision after each change, also Undo, so there a check is ended but never answered from an earlier one.

**The panel** (`BookCheckController`; `BookCheckPanelView` and `BookCheckState` in `Sources/UI`) is a utility window of its book that stays open while the book is edited. It opens from the status bar's badge,
Book → Check Book (⇧⌘K) and Check This Spread, which lists that sheet's findings alone. Findings are grouped by problem, with the titles and words of `src/issue-groups.ts`: the page makes the rows
(`src/check-panel.ts`) with its report, with names for IDs and what tells each place from the others, and the app adds page numbers and pictures. A row's places are shown as pictures of their photos;
a place takes the window to its sheet and outlines its box. ‹ › step through the places and keep their position when the report is made again. Findings the app makes without a page (a template that does not
compile) are grouped by their code. Notes that are only good to know are listed last and counted nowhere.

`checks/book-check.mjs` runs this in the app; with `--measure --book PATH` it prints the CPU of all processes while a copy of that book is edited; `--previews PATH` gives it a copy of that state folder, so that photos whose originals are not there are shown.

### Edits from the page

`src/host-edits.ts` is the page's side. The editor makes an edit as it does in Electron, and names the same change as operations of `src/project-commands.ts`. With the document service it saves the
project; here it sends the operations (`requestEdit`) with the revision that it shows, and an edit without operations is refused before anything is sent. Edits queue in the page, so operations that say something of
the book, as a turn does of the crop, are a function of the book that the edit changed, never of the one on screen when the user asked. An edit from a page that shows an older book is
carried out only if everything it changes is still as the page showed it (`ifStale: .applyBeside`): an agent may have changed another sheet a moment ago. Otherwise it is refused, as it may mean another box than there is now.

### Menus of the page

The page has the entries of its menus and their words, the app shows them: `popupMenu` and `showContextMenu` ask it with `showMenu` (`service/page-menus.ts`, `PageMenu`). That goes for every menu of the page, with
`--document-service` or without: the text of a story, the context menus of a photo, a text and a sheet. The choice is then an edit from the page. New Spread, Duplicate, Delete, Move and Swap Pages are not: the page
passes them on (`spreadCommand`), and the window does what the sidebar does for them. What is about the file of a box (choosing or replacing it,
Edit Text…, Quick Look, Show in Finder, in Assets, in Lightroom Classic or in Photos, Open in Obsidian) the page hands to the app, too (`BookWindowController+Page.swift`). The app itself adds Check This Spread to the menu of a sheet with findings. In a run under test control a menu waits unseen for `{"cmd":"pageMenu"}`.

### The presentation

View → Presentation (⇧W) shows the book on the whole screen, from the selected sheet on; Present from Beginning (⌥⇧W) starts at the first. `BookPresentation` has a window without a frame over the screen
of the book's window, and in it a page of its own, `https://editor/presentation`: Electron's (`src/PresentationWindow.tsx`), so keys, clicks, the overview and the zoom are the same. `service/presentation-bridge.js`
gives that page the book to read, and nothing with which to change it. The page tells the app the sheet on show and when it wants to end (`presentation`), and hears of a new version of the book (`bookChanged`).
Its surface fills the window (`IFSurfaceFillsWindow`): the page is as wide as the screen, not 1200 points as in the editor.

It is not a full-screen window of macOS, which would take a Space of its own. While it has the keys, the menu bar and the Dock hide, the zoom commands are its own and the item is End Presentation. The window and
the page go when it ends, with the book's window at the latest, and the editor is then on the sheet shown last. It is not offered while an editor is open on the page. A plain ⇧W is typed where a text has the keys.

`checks/preview-mode.mjs` holds this, up to closing the book and quitting while it is on.

### The text editor

Edit Text… opens a text in a window of its own (`TextEditorWindow.swift`, around `MarkdownEditorView`), one for each text; *Open in Default App* is beside it. The text view is the system's, for its find bar (⌘F, ⌘G), spelling and Undo; the fields of the header, the words, the preview and the
questions are SwiftUI. `MarkdownEditorModel` decides what is written and is tested without a window.

- **Saved while typing**, after a short pause, on ⌘S and before the window or the book closes: only what the user typed, and only over the text that was read. The book has one step of Undo for what is typed without a pause of a minute.
- **A version from outside** is taken over if nothing is typed that is not saved. Otherwise the window asks which to keep, and until then nothing is written. A text that is taken over is a step of Undo in the window, and if the user had typed there, a line says that it was replaced.
- **A text whose original is outside the book** asks first: *Edit Original*, or *Copy into Book* and edit that. The answer is kept while the book is open. The original is written in place (`LinkedText`), so it keeps its tags, permissions and hard links; that it is still the file that was read is looked at before the record is made, again just before the write, and after it. As that cannot be done in one step, the state folder
  records before it what was there and what is to be; the next opening finishes a write that was cut short, or, if somebody has changed the file since, keeps what was typed as a copy in the state folder and says where it is.
- **Closing, Duplicate, the two Reverts and Copy into Book** save the open texts first, and do not go on if one cannot be saved. While a book closes, and while its texts are copied into it, the editors take no keys.
- **A read-only book** offers no editor.

The preview is the system's reading of Markdown, not what the page draws. `checks/text-editor.mjs` runs all this, and `checks/asset-panel.mjs` the Inspector of assets, the bar of a photo, Copy into Book and unused files.

### Edits from the native controls

A control sends with its edit what it showed when the user began: the revision of the book, the spread, the page, the layout and, for a photo, its box and file (`ControlBasis`).
The panels name the revision and the layout they are of. What may be done to a newer book is said by each sender, and a refused edit puts the book's value back into the control:

| Sender | On a newer book |
| --- | --- |
| Undo, Redo | `.apply`: they mean whatever came last. |
| Adding, duplicating, deleting and moving a spread, swapping its pages, choosing a layout or a blank page | `.apply`: they name the spreads, or the sheet and the layout, by id. |
| The page's menus: another text, a turn, a flip, Reset Crop, removing a photo or text, a layout | `.applyBeside`, as every edit from the page: refused if that sheet has changed, as the box may hold something else by now. |
| New Spread, Duplicate, Delete, Move and Swap Pages in the page's menu | `.apply`: the window's own commands, by the spread's id. |
| The first spreads of an empty book | `.applyIfEmpty`: pressed twice, they are added once. An unrelated newer book does not matter. |
| Settings of the whole book, also one that the template marks on a photo, and its format | `.apply`: the setting is the same one in any book. |
| Settings of a page or spread, also one marked on a photo, the choice within a layout family | `.applyIf` the page still has that layout. |
| Settings of a photo in its box or in a photo set, Replace Photo | `.applyIf` the page still has that layout and the box that photo. |
| Placing what a layout set aside | `.applyIf` the page still has that layout and the box what the menu said: nothing, or the photo or text to exchange. |
| Discarding it | `.apply`: it names the photo or text and where it is stored. |
| The contents of a text | `.applyBeside`, refused if the text has changed: the whole of it is replaced, and with it what the newer book has there. |
| Settings of another box, marked on a photo | `.applyBeside`, refused if the page has changed: the control does not know which photo that box had. |

Every change of the book, whoever made it, reaches the page as `applyChange`: a `LiveChange` with the new data of the changed sheets, from one revision to the next. The page puts it into its project
and draws the sheet in a second frame behind the one on show, as after its own edits in Electron. If it cannot (it shows another revision, or the change brings a picture, a text file or a template), it answers
`taken: false` and takes the whole book, which `projectChanged` offers it. A frame that the page opens in between, for a sheet that is new, waits until the pages have that book (`BookPageServer`).

`checks/swift-document.mjs [--book PATH] [--only edits|panels|names|template|documents] [--step WORDS]` runs all this on copies (`--step 'crop|layout'`: only the steps of an edit whose names have one of these); `swift test --package-path mac --filter BookDocumentTests` is the part without AppKit.

## The book store

`Sources/Book` (`ImageFlowBook`) owns an open book in Swift: it opens a book folder, holds its state and Undo, saves it and
notices changes from outside (#612). **The app uses it except with `--document-service`** (see [Books as documents](#books-as-documents)); otherwise the
document service still owns the book. What a
command does to a book is not in it: that is asked of `BookRules`, a protocol of three functions that take and return
whole files as bytes. Rules that keep the book in memory return their state with a change (`BookChange.rulesState`) and get it back
with every snapshot that has the same documents, also after Undo. `BookSession` is the entry point.

The native app replaces ImageFlow 1.0 on every Mac. The store reads and finishes what 1.0 left; 1.0 cannot read what the
store leaves on this Mac. The book folder itself stays in the format both know.

**What is on disk.** A book is a folder with `project.json`, `photos.json`, `template/`, `photos/`, `texts/`, `files/` and
derived files (`assets-meta.json`, `mirror.json`, `mirror/`), which the store leaves alone. The store holds the two
manifests and `texts/` as bytes, and a save writes only the files that changed. It reads their JSON only as far as it needs
(`JSONObject`), accepts what JavaScript accepts, and never writes it anew. Of `template/`, `photos/` and `files/` it
knows which files there are and their stamps.

**Revisions** are random UUIDs, one per published state, as in the document service. Render URLs and commands only hand them
back, and `NavigationRule` and `HiddenPageRules` require their shape. The preview cache is keyed by content, sync hashes the
folder itself (`computeBookStateRevision`), and an agent's `expectedRevision` is 1.0's own hash of the files.

### What is shown and what is safe

An edit is answered when it is committed in memory. It never waits for the disk (ADR 0018). The session saves by itself:
0.3 s after the last edit, and at most 2 s after the first that is not saved (`BookSaving`; `.onRequest` leaves it to the caller).
Saves follow one another and write the latest state, so revisions in between may never reach the disk.

`current.durability` and the stream `durability` say how things stand:

| | |
|---|---|
| `current` | the revision that is shown |
| `durable` | the newest revision of which every document is on disk: flushed by the store, or read from there as another program left it. nil when none is known to be: another program changed a document beside unsaved edits or broke a manifest, or the folder is `missing` |
| `writing` | the revision a save is writing, or could not end writing |
| `pending` | the documents whose present contents are not known to be on disk |
| `hasUnsavedEdits` | what the document's "edited" mark shows. Also true while a save runs whose edits were undone since: it puts them on disk; and without an edit when the book in memory may be the only good one, because its manifests on disk cannot be shown or the folder is `missing` |
| `problem` | why the book cannot be saved now, with or without edits |

A save takes the snapshot it finds when it begins and vouches for that one only. What is edited while it runs stays unsaved and gets a save
of its own. `save()` includes the edits asked for before it, returns when they are safe, and names the revision: call it before another
process reads the book. With `within:` it throws `stillSaving` after that time, and the save goes on.

**What a crash loses**: the edits made after `durable`. An edit is on disk at the latest 2 s after it was made, plus the save it was made
during and its own (15–25 ms each on a real book), and plus any wait for another program that holds the folder. While saves fail, or a conflict
waits, it is everything since the last good save. The Undo history is only in memory,
as before: after a crash, or after closing, there is none. The next opening finds the durable revision, or the one that was being written, whole.

**When a save fails** the edits stay and more are taken. `events` says why once (`saveFailed`: `diskFull`, `notWritable`, `busy`, `saveInterrupted` or
`saveFailed` with the system's words), and again only for another reason or after a success. What `save` or `close` has told its caller is not repeated there; a failure after the caller gave
up is. The session tries again after 2, 5, 15 and then every 60 s,
and at once when `save()` is called. A folder that is gone (`missing`) is saved to when it is back; a conflict waits for `resolve`.

**Closing.** `close(within:)` refuses further edits, saves, and gives the book free: `.closed`. If the edits cannot be saved, or not in time (10 s), it
answers `.notSaved` with the reason; the book is then still open and locked, takes edits again and goes on trying. The app asks the user: try again,
save a copy, decide the conflict, or drop the edits with `abandon()`. A save that has begun is never cut short, and until it ends the book stays locked.
A book without edits is also refused if its manifests on disk are broken or its folder is gone. Otherwise it closes at once, whatever another program or the rules
hold up. The limit is for the whole call. If someone calls `abandon()` meanwhile and edits are dropped, the answer is `.abandoned`.

**Edits in a queue.** `close`, `prepareToClose` and `closeAll` first wait for the edits that were submitted to an `EditQueue` before (`waitBeforeClosing`), within the same limit. If one of them
takes too long the answer is `stillEditing`: the book stays open and nothing is dropped. An edit submitted later waits for the outcome: if the book takes edits again it is carried out, and
if the book closes it is refused. What is given directly to `BookSession.apply` is not waited for.

`close` has two halves. `prepareToClose(within:)` refuses edits and saves, and keeps the book open and locked; then `finish()` closes it, or `resume()` takes edits
again. `finish()` drops nothing: if the book in memory has become the only good one in between, it answers `notSaved`.

**Letting go of a session** without closing it loses nothing: it keeps itself while `hasUnsavedEdits`, so also without an edit when it has the only good version, and
the book stays locked until then. That can last until the app quits: saves go on failing, a conflict waits, the folder never comes back. The app finds
such a session with `BookSession.session(at:)`, before it opens a book or when that throws `alreadyOpen`, and goes on with it instead of a new one. With `.onRequest` nobody
would save the edits; that is a mistake of the caller, and stops a debug build.

**Quitting.** `BookSession.live` are all sessions that have a book open for editing. `closeAll(within:)` closes all of them or none, and returns those that cannot be saved, with
the reason. (Except when a book breaks on the disk while others still save: then only that one is returned and goes on, and the others are closed.) The app asks, and calls it again or `abandonAll(within:)`. Both end in a bounded time. While something is unsaved the session holds off sudden termination
(`ProcessInfo.disableSuddenTermination`), from before an edit is answered until it is safe, so an app that supports it need not do anything itself.

**Listening.** `updates` tells of every change of the book and of its history, whoever made it, numbered in the session's order. A listener gets the latest state only, with the steps it
missed (up to 20). It is what the document service is fed from, by [the edit queue](#the-edit-queue). Each call of `events` and `durability` is a listener of its own, too. `durability` begins with the present state, `events` with what is wrong now (a conflict, a missing
or unreadable folder, a failed save). Notices that came before anybody listened go to the first listener, that is, to the first use of `events`, whether it reads on or not.
A listener that does not read misses the oldest of more than 1000. If a book cannot be opened after all, because it does not read or the rules refuse it, what the attempt
put back or kept is not told: the files are there, and the next opening has nothing to say of them. `BookError.recoverySuggestion` says what the user can do.

**Another program changes the book while a save is planned or under way:**

| It changes | What happens |
|---|---|
| a file with unsaved edits, before the save replaces it | what the save replaced already is taken back. Theirs is on disk, ours in memory: `conflict`. Nothing is saved until `resolve` |
| a file that this save has replaced, or replaced earlier | ours was saved, theirs is newer. It is taken in (`reloaded`), and Undo forgets the steps of that file. With newer edits of the file: `conflict` |
| another file | both stay. It is taken in at the next look, and Undo keeps the steps of the other files |

The first is found by the save itself. The others show in `durability` once the session has looked at the folder, as the system reports the change.
The questions of `session.question` are about which book a folder is; none was needed for these.

### How a save writes

- A save of one file is one atomic exchange. The old book or the new one is on disk at every instant (but see HFS+ below).
- A save of several files writes a record (`pending-save.json`) into the state folder first, then exchanges the files one by
  one. Between the first and the last the folder holds some of each: every file is whole and the book opens, but a program
  that reads it at that instant, or after a crash before ImageFlow opens it again, sees the mixture. The next open for
  editing finishes the save. The record also names the manifest that the save did not change. If any of these files was changed
  since, all stay as they are, and the record is set aside and reported.
- An error during a save takes the exchanged files back. If that fails, or a file cannot be read to tell what it holds,
  `save` throws `saveInterrupted` and removes nothing it is unsure of. The next `save` reads the folder and goes on from what is there. What the
  interrupted save has put in place is the session's own, not a change from outside. It is flushed before it counts as safe, and before the record goes.
- The exchange (`RENAME_SWAP`) hands back the displaced file. If it is not what the session last read, another program wrote it
  meanwhile: it goes back in place, and the save ends as a conflict. If it cannot go back, it is kept in the book folder as
  `.imageflow-write-kept-….tmp`, which nothing reads or sweeps, and reported. If even that name cannot be given, the state folder notes the file (`doubt-…`), and no staging
  file is swept before it has one. If that note cannot be written either, the store remembers the file until the app quits, and only then may the next opening
  sweep it. A book that was moved to another disk, or copied, has the notes of all state on this Mac looked through. **On another Mac there is no such note:**
  a book that is opened there before it was opened again here loses the file.
- A program that had the file open may write into the displaced one. It is read again when all files are in place (a change takes the whole save back) and
  once more just before it is deleted (a change takes back that file). What such a program writes after that instant is lost; nothing can tell.
- HFS+ has no such exchange, but can give a file a name only if the name is free. There the old file is moved aside
  (`.imageflow-write-old-….tmp`, always the same name for the same file) and the new one takes its place, unless another program was quicker: a conflict. In between
  the file is missing for an instant for whoever reads it. So a save of one file has a record there, too, and the next opening brings the file back. Where the record
  is not, on another Mac, the name itself says which file it is (the path in Base64; a path too long for that must be listed in `project.json`). Opening the book, or a look
  while it is open, puts a missing file back and says so (`broughtBack`). If the file is there, nobody knows which version is newer: the one that is aside is kept and
  reported (`kept`), also where the new version had been saved and only the end of the save was cut off, so that nothing is lost and the notice says nothing new.
  A file whose folder is a file now is kept, too. If the text was deleted after such a crash, it comes back. Read-only, the file is read where it is. A missing manifest is refused read-only as long as opening for
  editing can put it back.
- exFAT, FAT and some network shares have neither. There the old file is kept open, so that writes into it are found as above. A file that *takes its
  place* between the last look (its inode, right before) and the rename is lost.
- `exchangedata`, which HFS+ also has, must not be used: with another program replacing the file at the same time it hung in the system (macOS 27.3).
  The process could not be killed, and no disk image could be made or ejected any more.
- A call of the system that is interrupted (`EINTR`) or finds the file busy (`EAGAIN`) is made again, up to ten times within a quarter of a second
  (`BookFiles.call`). The store itself says `EAGAIN` when a file was written to or replaced while it was read, and reads it again. If that does not
  help, the file cannot be read *now*: that is never taken for "it is gone", for its contents or for the end of a folder. The save fails, is taken back and is
  made again after 2 s. A rename that was made although the system says it was interrupted is not made twice. A flush is never replaced by a weaker one for this.
- Files and folders are flushed with `F_FULLFSYNC`. A power loss is covered as far as the disk honours it; tests cover killed processes only.

The rules may run in an engine that hangs. A call that has not answered after 30 s (`rulesPatience`) is given up, at once when its
task is cancelled or the book closes. Until then `save()` waits behind it, as it includes that edit. A save of the session's own does not,
unless a change from outside is being taken in.

### State of this Mac

State is outside the book, in `<books>/<bookId>/`; the caller names the folders (`BookLocations`). `home.json` in it names the one book
folder that may use it: path, volume UUID, inode, birth time, and a digest of what the book held when last seen (the bytes of the
manifests, texts and template, and names and sizes of pictures and files). In doubt a folder is a copy, because two books' sync and
history cannot be taken apart again once mixed. `session.bookID` is the id the state is kept under.

**Opening writes nothing into the book**, except to finish an interrupted save. A book without an id (before ADR 0010) and a copy
get theirs with the first save that writes something, as in 1.0; so a disk that cannot be written, a shared folder and a book that is only
looked at stay as they are. Until then the id is reserved: the state folder already has its name, and is found by the book's
folder. If another Mac saves such a book first and its id arrives, that one is taken instead, so both agree. If both save before they see
each other's file, the ids differ, and the user is asked (`otherID`). While a book is open its id is the store's: edits, Undo and other programs do not
change it. Because `project.json` may still have another id, whoever tells books apart (sync, an agent) must ask `bookID`.

| The folder that is opened | Its `bookId` | Its state |
|---|---|---|
| is the home, also renamed or moved on its disk | stays | the same |
| is the home, and `project.json` went back to the id of the book it was copied from | its own | the same |
| is the home, and has the id of another book on this Mac | its own | the same (`idKept` notice) |
| another one, the home exists | a new one | new (`newID` notice) |
| another one, the home is gone or in the Trash, same content | stays | the same: it was moved to another disk |
| has no id | a new one | from 1.0, if any |

**What only the user can say** is in `session.question`. Until the app calls `answer(_:)` the store does what cannot mix two books, and asks
again each time the book is opened. State that an answer replaces is kept beside, as `<bookId>-replaced-…`.

| `question.kind` | Until answered | `.same` | `.separate` |
|---|---|---|---|
| `moved`: the original's disk is not connected, or is exFAT or FAT, which cannot say where a folder went | new id, new state | takes the original's id and state. The original, if it returns, is the copy | stays as it is |
| `restored`: the original is gone and this is another version, such as a backup. `unfinishedSave` says that a save never ended in it | same id, new state | takes the old state back; an unfinished save in it is set aside, not finished | a new id |
| `displaced`: this folder came back, as from the Trash, after another took its id | new id, with its own history and approvals, no sync | takes id and state back; the other folder is asked when it is opened | stays as it is |
| `otherID`: the home of a book has an id that was never seen here | the new id, new state | takes the known id and state back, also when the other id arrives again | stays as it is |
| `unseen`: the id was never seen here. The app asks its sync store, and answers `.same` itself if that does not know it | same id, new state | stays as it is | a new id |

`answer` refuses with `stillThere` when the original has turned up, and with `alreadyOpen` when it is open. The approvals of an old
state replace those given since the question was asked.

**A book that cannot be written** (permission, a read-only disk, locked in Finder) is refused for editing with `notWritable`, and leaves no
state. The app then opens it read-only. Read-only writes nothing anywhere; `session.approvals` has what the user allowed, also from 1.0.

**A disk that is disconnected** while the book is open: the session reports `missing` and looks every two seconds until the folder is back
(`found`). `rescue(to:)` writes the manifests and texts, with unsaved edits, elsewhere as a book of its own; template and
pictures are not in memory, and it returns which are lacking.

**What 1.0 left** is found under its key, `<volume UUID>-<inode>-<birth time>`, and only read, but for a save and a pull that were cut off. The first opening for editing takes over,
once: `<books>/taken-over/<key>` notes it, so that nothing old comes back when state is lost here.

| 1.0 | |
|---|---|
| `persistence/<key>/pending-save.json`, or in the book's `.imageflow/persistence/` | finished first, then removed |
| `…/writer.lock`, `writer-lock-acquire/`, or in the book's `.imageflow/` | if its owner is alive (it answers on its socket, as 1.0 checks), the book is refused: `alreadyOpen`. A dead owner's lock is ignored. It is only looked at when opening, and 1.0 does not see the store's own lock: **a 1.0 started later can open the same book** |
| `…/history/ledger.jsonl`, or in the book's `.imageflow/history/` | copied, and continued in the same format (see [Agent access](#agent-access)) |
| `…/sync/sync.json`, `sync-marks.json`, `sync-cover.json` | copied byte for byte (the marks name `sync.json` by its digest) if it is of the id the folder keeps. A folder that gets a new id keeps only `enabled: false`, `startWith` (if it never synced) and `copiedFrom` |
| `…/sync/sync.json` with an unfinished pull | finished first, or given up as 1.0 would, when the book is opened for editing ([A pull that Electron left unfinished](#a-pull-that-electron-left-unfinished)). Reading it only is refused |
| `source-access/<key>.json` (linked originals, folders, sites, trust), or the older files by device number | copied to `approvals.json`. It is found by the folder itself, so a book cannot claim another's by its `bookId` |
| `source-cache/books/<key>.json` | copied to `sources.json`: how a picture's preview is found while its original's disk is offline. The previews stay in `source-cache/`, so that must not be deleted |
| the arrangement of the photos and a hidden cover, in Electron's `localStorage` under a hash of the key | not copied. `formerViewKey` is that hash, for what the native app stored under it |
| `…/sync/staged/`, `import-*.json`, `save-*/`, `writer-*` | left. A copy that an import was killed over stays in `photos/` |

When several folders had one id in 1.0, the book is the one that syncs, whichever is opened first; then one that synced and was stopped, as by
"Sync This Copy Instead". A record of a sync from before records named the book counts for the id in its folder's `project.json`; if that folder's
disk is not connected, it cannot be known and does not count.

Limits: a clone of a whole disk has the same volume UUID, inodes and birth times, so its books count as the same folders. Only a
clone or restore with an *older* version is noticed, and reported (`olderBook`); it uses the state all the same. A copy that was cut short by a crash is removed when the next
book is opened. A copy made by `copy(to:)` of a book that syncs begins with a `sync.json` that says where its originals
are in the sync store (1.0's `copiedFrom`, `SyncRecord.CopySource`), and nothing else: it does not sync by itself.

### Changes from outside, and Undo

FSEvents says that something changed; the store then reads the folder and compares, so its own
saves need no bookkeeping. A changed file without unsaved edits is taken in. One with unsaved edits is a conflict, which blocks saving until
`resolve` keeps one side; the two manifests count as one file here. Taking the version on disk is a step of Undo. Manifests that cannot be
read or that the rules refuse are reported and the last good book stays. A renamed book is followed.

Undo steps hold only the files they changed. A change from outside removes the steps that touched the same files and those
before them, instead of all. Undo restores bytes. The rules replay the step instead where a change that is not undoable came
in between, and where Undo would take a photo or file out of the book's list: an imported file stays listed, since its
copy stays in the folder. A photo of Lightroom or Apple Photos has no copy there, so Undo of its import takes it off the list again, as in 1.0
(`BookChange.takesSourcesBack`). Revert to Last Opened keeps it listed.

Where a source is does not go back, also not for one that the book did not list when the step was taken. The session remembers the place of every source that was located or renamed since the
book was opened (`SourcePlaces`), by its id. A step, or the book as it was opened, that names an older place is not restored byte for byte but by the rules, which put the source where it is (`BookStep.moved`). The steps themselves are not rewritten.
Only a step that itself exchanged the places, as taking the version on disk does, takes them back, if the file is still there. Taking that version also moves a text whose new name was not saved yet to where the book now lists it.

### Taking in a synced version

`BookSession.takeIn(_:)` makes the open book a version that somebody has downloaded or merged and staged. It knows no network and no store. `SyncEngine` calls it. The caller
puts every file that differs, named by its SHA-256, into `stagingFolder()` and hands over a `StagedVersion`: the version (`SyncedSnapshot` in `Sources/BookRules`), the state revision of the book
it was made from (`basedOn`), and what is then "last synced". The answers:

| `SyncTaken` | the book | the marker |
| --- | --- | --- |
| `applied` | is the version, on disk and in memory, as one new revision | gone, `lastSynced` is written |
| `mergeAgain` | is another one than the version was made from. It is saved and comes with the answer | never written |
| `refused` | as before | never written |
| `unfinished` | a disk error after the marker: half of each on disk, the old one in memory. No edit is taken, the session tries again, else the next opening finishes it | there |

Only `CancellationError` is thrown, and only when nothing was changed.

**The order.** In front of the marker (steps 1 to 4) nothing of the book changes; behind it, it only goes forward.

1. Wait until no edit is open (`beginEdit()` gives a token that whoever shows a text, a crop or a field holds) and none is queued or computed. A sync never ends the user's typing.
   From step 4 until the version is in place, `beginEdit()` throws `syncing`, or, once a try has failed, `syncStuck` with the reason.
2. With the turn for the folder: save; look for changes from outside; compare the state revision of the files with `basedOn`.
3. Check the version: its paths, its `bookId`, that it gives the state revision it says, that the volume can hold its names, that there is room, that the rules accept it, and that no file it replaces or removes, nor its folder, is locked or without permission (`notWritable`
   with the path in the book). Check and flush every staged file, and copy the resources beside their places.
4. With the turn for edits too: look again that nobody edits, that no edit came and that no file's stamp changed (else back to 1). Write `sync/pull-plan.json`, and then
   the sign, `.imageflow-sync-unfinished.json`, into the book folder.
5. **The marker:** `sync/sync.json` gets `pull`.
6. Rename the resources into place; save the documents with the save journal (texts, `photos.json`, `project.json`, then texts that go); remove the resources that go.
7. Read every file of the plan again. Each must have the digest of the version, or 6 is done once more. Flush.
8. In a folder that was moved to another disk, `home.json` names the new place. Then `sync/sync.json` gets `lastSynced` and loses `pull`, in one rename. Then the marker's digest is
   noted in `sync/pull-ended.json`, the sign goes, then the plan and `sync/staged/`, and the new revision is published.

**The folder without its state.** The marker is in the state on this Mac, which a book folder can leave behind. The sign (`PullSign`) goes with it, and has the digest of every file of the plan before and after. A folder with a
sign opens, for editing or reading, only if that is safe:

| The folder with the sign | Opening it for editing |
| --- | --- |
| is where the pull was begun | the pull is finished |
| was moved to another disk, and the old folder is gone | the pull is finished there, and the state is that folder's from then on |
| the state is here, but it cannot be told whether the old folder is gone (its disk is not connected, or is exFAT or FAT), and there are some files of each version | `unfinishedSyncElsewhere` with the old place, until the user says that the book was moved: `open(…, finishingSyncHere: true)` |
| is a copy beside the original, or is on another Mac: no file was changed yet, or every one was | it opens as any copy or unknown book does, and the sign goes |
| the same, but with some files of each version | `unfinishedSync`, whatever is tried here. The Mac that began can finish its folder. Nothing is changed in this one |
| no marker is in the state, which has the plan, or the sign's marker among the last 32 that have ended | left over from a pull that never began or has ended, or the sign alone was brought back by a backup or another Mac. However the files were edited since, the book opens and the sign goes. The same if the folder was moved and the old one is gone |
| the sign's marker is among those that have ended, but every file is as before the pull, as after it or missing (cut off between two renames), with some of both | the mixture itself was brought back, by a backup or as a copy made during the pull: `unfinishedSync`. Only where the pull was given up is that mixture the user's book, and it opens |
| a folder or a link has the sign's name | it is no sign and stays. The book opens. A pull is refused (`notWritable` with the name) before its marker |

An open session looks for the sign, too, before it takes in what is in the folder or copies it. One that was left over it takes away before each save, with each look and when it closes: with an edit beside it the
folder would look like a mixture on a Mac that knows no better.

**Two explicit calls** are for what no Mac can decide. The app offers them; nothing does either by itself.

- `BookSession.open(…, finishingSyncHere: true)`, after `unfinishedSyncElsewhere`. It finishes the pull in this folder and makes the state its own (`home.json`, right before the marker goes). *Tell the user before:* only if they moved
  the book; if this is a copy, the original, when its disk is back, is the one without its state, does not finish by itself, and is refused. If the original is there, the call changes nothing (`unfinishedSync`).
  A file that the first attempt had moved aside stays in the book folder under its hidden name (`.imageflow-…`), without a notice: the name was written down with the old place.
- `BookSession.copyUnfinished(_:to:locations:)`, the last resort where the state is lost. It writes the files as they are into a new book where nothing is yet, with a new `bookId` and no sync record, and only reads the folder. It also copies
  the files the pull had moved aside, and returns them. *Tell the user before:* pages, texts and template may be of two versions and not fit together; the whole version is still in the sync, for another Mac or a fresh download; the original
  stays; the copy does not sync until they start it, and then as another book.

**What cannot be had cheaply.** (Known, and left so.) A whole folder that was moved to another disk after the marker was written and before any file changed, while the old disk is away, opens as a separate book, and cannot get its sync state back. The sign of another Mac's pull that finishing a pull of Electron's replaced with its own is not put back if that is given up later (it takes a run that was cut off, and then staged files that are lost). A copy that leaves hidden files out has no sign, and **shows the mixture**: the manifests have no place for a mark that Electron's strict schema and older versions would accept, and only a digest of
all files would tell. In a folder that two Macs share, the files and the sign arrive in any order: files that come before the sign show a mixture until it arrives, and an open session then stops taking anything in until the sign is gone. In both cases nothing
is lost, as the last synced version stays in the sync, and a sync finds a state revision that is no version's: it is taken for edits of whoever has it. Such a folder is safe only when it is whole on both.

A crash up to 4 leaves the old book. From 5 to 8 the next opening for editing finishes the pull (`PullRun.resume`, before `BookClaim` looks at the book), and reading it only is refused. It is the same work as 6 to 8 and
may itself be cut off anywhere.

**What it relies on**

- *Whether it can be finished is decided before the marker.* The plan and all bytes are on the disk by then, so that finishing needs neither the document core nor the remote.
- *When every file of the plan has its digest, the book has the version's state revision.* Step 3 computed it from just these digests and the files that stay.
- *The plan belongs to one marker,* by the SHA-256 of the bytes of `pull`. A plan left alone means nothing, and a marker in this store's own state without its plan is never guessed at: `unfinishedSync`.
- *What is in the way is never replaced after a look.* It is moved aside under a name nobody sweeps and then looked at. Only what the pull began with, or its own file, is deleted; what another program wrote is kept in the
  book folder and reported (`BookNotice.kept`), also when it was written after a crash.
  Its name is written down in the state (`sync/pull-kept.json`) before it gets it, until an opening that succeeded has reported it.
- *A file is moved only when its successor is in hand,* and nothing is touched before every file that is still to come was found whole and the marker is on the disk.
- *Missing is not deleted.* A text or file goes only if the version no longer refers to it. One it refers to without having it stays as it is here.
  A local file that cannot be read stops the pull.
- *What is derived does not hold it up:* `assets-meta.json` gets the new facts if it can.
- *The sign says less than the state.* What this Mac's state knows of a pull counts before what the files look like, but only for the folder it is the state of: a copy beside the original may have been made in the middle.
- *That a pull has ended says nothing of a folder that is just what the pull was cut off in.* So the files are compared before a sign counts as left over from an ended pull. A pull that was given up is noted as such (`given up: ` before its marker in `pull-ended.json`).
- *Typing begins on the new text.* The session has the new documents before `beginEdit()` works again.
- *While a pull is unfinished the folder is neither version.* So the session does not look at it, save, copy or edit before it is finished.

**The marker** is Electron's `pull` (`syncStateSchema` in `desktop/sync-pull.ts`), member for member. Its schema is strict, so what the store needs besides is in the plan. The rest of `sync.json` stays byte for byte.

**Undo.** A pull is no step of Undo, and Revert to Last Opened does not take it back. Steps are forgotten as after a change from outside: those that touched a document it changed, and what is only reached through them.

**Limits.** A version is refused if a folder of texts only changes the case of its name, if a text is over 5 MB or a file in `files/` over 20 MB, or if a name is one that a book ignores. If a staged file is lost after the marker, the book opens
only when it is staged again. Behind a save that hangs, being cancelled takes effect only when that ends.

### A pull that Electron left unfinished

A marker without a plan, in Electron's own state folder of the book (`persistence/<key>`), is a pull that 1.0 was cut off in. `ElectronPull` ends it when the book is opened for editing, before `BookClaim` takes the record over: forward, with the
same `PullRun`, or by giving it up as `abandonPull` does. Either way the book opens. The rules of the book read the staged snapshot (`BookRules.stagedStates`); with rules that do not, the book is refused as before.

| What 1.0 left | What happens |
| --- | --- |
| staged files and no marker | nothing: the pull never began. The files stay in Electron's folder |
| the marker, whatever of the pull is done: template partly pruned, files partly placed, stale originals gone or not, its save journal there and half applied, manifests saved, facts written | finished: the plan has what is still missing. `sync.json` gets `lastSynced` and loses `pull` and `abandoned`; everything else in it stays byte for byte (`remoteId`, `enabled`, `startWith`, `copiedFrom`) |
| the marker without `sync-marks.json`, or with one that names another record | the same, and the marks count as not synced, as in Electron |
| no marker any more, marks and staged files not cleaned up; or `abandoned` written | it had ended. The record is taken over |
| the staged snapshot or a file still needed is missing or damaged; the version does not give its state revision; a folder or link is where one of its files goes | given up: `pull` and `lastSynced` go, `abandoned` says why, with `atOpen` and the state revision of the book as it was left. The next sync takes the book for this Mac's own version and keeps both |

**Stricter than Electron,** which gives the pull up on any error:

- What may be better tomorrow keeps the marker, and the book is refused with the reason (`syncStuck`): a locked file, by name; a full disk or one that fails; a snapshot, a marker or a `sync.json` (`version` other than 1) of a newer version of the app; `project.json` or `photos.json` here damaged (Electron
  does not open the book then either, and has given the pull up).
- A file somebody wrote after the marker, by its change time against that of `sync.json` (on HFS+, exFAT and FAT also within the two seconds before, which they cannot tell), is kept beside the book and reported. So is a link in the template that goes. Electron replaces and deletes them.
- What cannot be finished is known before a file is touched, where Electron writes until it fails.

**What it relies on,** besides the above:

- *Only one writes to the folder.* The lock of the store's own state of the book, if there is one, is held from before Electron's save is finished until the pull has ended: a book that is open here is refused (`alreadyOpen`).
- *What cannot be written at the end is refused at the start.* The version of `sync.json` is read before anything is changed, and the room for all files, documents and the journal is there before the sign is written.
- *No staging file goes that some state knows of.* Before the journal's recovery sweeps with only this pull's folder in view, the files that any state on this Mac is in doubt of are kept and reported.
- *Only a sign that is known goes.* One of another Mac's pull stays when this pull is given up, and the folder is then refused for it.

**A folder that was moved to another disk** after the sign was written. The sign names the marker, and the marker is found in Electron's record under the old key (`ElectronPull.begun`). Where the old folder was is in `home.json` of `electron-pull-<key>/`, written before the sign.
If the old folder is there, this one is a copy: `unfinishedSync`. If that cannot be told, `unfinishedSyncElsewhere` until the user says so (`finishingSyncHere: true`). If it is gone, all that is known goes to the new key (`ElectronPull.follow`), and the pull is ended as if it had begun there:
1. `electron-pull-<key>/` is renamed. 2. The `home.json` of the store's own state of the book, if there is one, names the new place. 3. The new key is noted as taken over, if the old one was. 4. Electron's `persistence/<key>` is renamed.
*A crash in between:* until 4 the record is found under the old key, and each step that is done already is passed over. If Electron has a record under the new key too, because 1.0 opened the folder there, nothing is moved and that record leads: its unfinished pull is ended, a folder that is whole opens, and a mixture stays refused (`copyUnfinished` is the way out).
Electron's record and `electron-pull-<key>/` under the old key then stay for good. They are looked up only by a sign with their marker, so they do nothing to a folder without one. If `electron-pull-<key>/` had its new name already, its plan counts for nothing there: it is of the old record. The approvals of a book
that was never open in this app stay under the old key, as in Electron, so the user is asked again.

*Not found:* a folder that was moved before this app wrote its sign. Without one it cannot be told from an older or an edited copy of the book, and finishing would write over that. It opens as an unknown book, with the question of where its sync is.

Different too: the history has no line for the pull, a folder of the template that is empty now may stay, and a version that changes only the case of a folder of texts is given up.

**What is written,** each on the disk before the next. The marker, the record and `sync/staged/` stay in Electron's folder, so that until the end 1.0 could finish it, too. The store's own files are in `<books>/electron-pull-<key>/`,
since the lock and the journal would have the names of Electron's.

1. Electron's unfinished save is finished. 2. The version's manifests, by digest, into Electron's `sync/staged/`. *A crash up to here: planned anew.*
3. `sync/pull-plan.json`. 4. The sign, which says that the folder is a mixture already (`startsMixed`). 5. Files, read-back, flush, facts, as steps 6 and 7 above. *A crash in these: plan and marker lead the next opening on.*
6. Electron's `sync.json`, in one rename; its marker's digest into `pull-ended.json`; then the sign, the plan and `sync/staged/` go. *A crash after the rename: the pull has ended, and the next opening tidies up.*
7. When the book is open, the digest is noted in its own state, and the folder of step 3 goes.

Giving up: files that a run had moved aside go back or are kept; if the book was taken over before, `abandoned` goes into the store's own `sync.json` *first*, and then into Electron's, each in one rename. *A crash between the two:* Electron's marker is still there and it is given up again.
The other way round the store's `lastSynced` would make the mixture look like edits of that version. A book that was taken over before and whose pull is finished keeps the store's older `lastSynced`: a merge from there finds the same changes on both sides.

No test covers these any more: they were compared with what 1.0 itself made of each state, when this was written.

### What is known of the pictures

`assets-meta.json` is derived (ADR 0010), so it is no document of the book: `record(pictureFacts:)` writes it outside the journal, the
revision, Undo and what counts as unsaved, and a look at the folder does not read it, so neither the session's own write nor
another program's is a change from outside. A write takes its turn among the saves, but no save waits on its outcome:

- The file is read again right before each write, and only the entries of the pictures just learned of are replaced, whole. All
  others stay, as do keys this version does not know. If another program replaces the file meanwhile, that is read first.
- A file of a newer version is never written over. A damaged one begins anew.
- What could not be written is tried again with the next facts and after the next save. What is left when the book closes is
  dropped; the next launch asks the library again.

An entry carries the revision its preview was read at, so an old one cannot hide an edit: the provider compares it with the
library at each launch.

### Under an `NSDocument`

`BookDocument` in `Sources/App` is this class. Its data is the session, and it never lets AppKit write the package:
AppKit's own `writeSafely` replaces the whole folder.

| `NSDocument` | does |
|---|---|
| opening | open the `BookSession` first (it is asynchronous), then make the document with it and call `setPresenter(BookPresenter(document))`. `read(from:ofType:)` does nothing then |
| `autosavesInPlace` | true; `preservesVersions` false (below) |
| `save(to:ofType:for:completionHandler:)` | for `.saveOperation` and `.autosaveInPlaceOperation`: `session.save()`, then `fileModificationDate` from what it returns (`BookSaved.folderModified`); not `super`. The session also saves by itself, so at each value of the stream `durability` and each `reloaded` take `current.folderModified`. Save As is off |
| `writeSafely(to:ofType:for:)` | is not reached. It could call the store too, but would block the main thread while it does |
| `move(to:)`, and Rename and Move To in the title bar | `super`, then `session.moved(to:)` when it is done |
| `presentedItemDidMove(to:)` | `super`, then `session.moved(to:)` |
| `presentedItemDidChange`, `presentedSubitemDidChange(at:)` | `session.checkOutside()`, not `super`, which may revert or warn by itself |
| `duplicate()` | off, as it copies the book to `~/Library/Autosave Information` on the startup disk. Duplicate… is `duplicateBook(_:)`: `session.copy(to:changing:)` to the place the user chooses, then open that |
| `revertToSaved(_:)`, `revert(toContentsOf:ofType:)` | off. Revert To is `revertToDisk(_:)` and `revertToOpened(_:)`: `session.revert(to: .saved)`, or `.opened` |
| `undoManager`, `updateChangeCount` | neither is used: the session's history is the Undo. To AppKit the document is never edited, or it would save and ask by itself; the dot is set on the window from the stream `durability` |
| `applicationShouldTerminate` with `.terminateLater` | `BookSession.closeAll(within:)`, which also has the sessions without a document |
| `canClose(withDelegate:…)` | `session.close(within:)`. On `.notSaved(reason)` the window stays and the app asks; "Don't Save" is `session.abandon()` |
| `close()` | only after that |

`setPresenter` matters. The document is a file presenter, which the system asks to save when someone else writes the
folder. If the store wrote as someone else, the document would ask the store to save while it saves, and each would wait
for the other until the store gives up after 30 s.

What cannot be made right:

- A book on another disk is another folder. `moved(to:)` keeps the state, lock and unsaved edits if the old folder is gone and the new one
  holds what the session last read or wrote. If the old disk is only disconnected, or is exFAT or FAT, it throws `mayReturn`: the app asks,
  and calls `moved(to:confirmed:)`. Between the two the session reports `missing`. A book that Finder "moves" to
  another disk while it is open is missing until someone tells the session where it went.
- File coordination is voluntary. Another program that reads the folder without it can see a save of several files half done.
- **Versions.** With them, AppKit keeps the whole package at each version. A copy of a real book (7.6 MB, 240 files) took 60–150 ms per
  version and, on an APFS disk image, 10 MB for the first and at most 2 MB for each later one, as APFS shares unchanged files; with 400 MB of photos added it was
  the same. Bringing a version back took 0.2–15 s and puts a *new folder* in place, which the store would have to follow as
  after a move. On exFAT `NSFileVersion` fails (Cocoa error 512): there are no versions there.

### Tests

`BookTests` (`swift test --package-path mac --filter BookTests`) stops a save at each step and opens what is on disk then. The tests of the
session's own saves move the time themselves (`ManualClock`) and hold a save at any step (`Gate`). `BookFiles.fault` fails single calls of the system. With
`IMAGEFLOW_REAL_BOOK=<book>` it also times a copy of that book. `IMAGEFLOW_BOOK_TEST_FOLDER=<folder>` puts the books
elsewhere, to run it on another kind of volume (exFAT, FAT32, HFS+, case-sensitive APFS); the state stays on the startup disk. In the full run some tests make a
small disk image with `hdiutil`, and are skipped where that fails or hangs. `IMAGEFLOW_BOOK_STRESS=<number>` is how many times another program writes a file beside constant
saves (50 by default, 200 in the full run). Everything a run makes is in one folder `imageflow-book-tests-…`; a small process beside it removes that, and the images in it, however the run ends.

## The document core

`Sources/BookCore` (`ImageFlowBookCore`) holds the rules of a book in Swift, as [ADR 0018](../docs/decisions/0018-native-app-swift-session.md)
decided. **The app links it but does not use it yet.** It imports Foundation and nothing else, so it can be built for other Apple systems.

| Folder | What it does |
| --- | --- |
| `JSON` | Reads and writes JSON as JavaScript does: key order, numbers, and strings that are equal only byte for byte (`ExactString`). |
| `Schema` | Checks `project.json` and `photos.json` as `src/project.ts` does. A refusal is a `DocumentError` with the place in the file. |
| `Template` | What the template declares (the JSON of `templateInfo`): layouts, parameters, print formats, boxes. |
| `Live` | `LiveBook`, the open book as a value whose states share what did not change; `LiveChange`, what lies between two states; `LiveSession`, a book with Undo and Redo. |
| `Panels` | What the window's panels show, from the book and its template alone: the layout picker (`LiveBook.layoutPicker`) and the key that names the drawing of its tiles (`layoutTileKey`), and the Inspector (`LiveBook.inspector`). The app uses it except with `--document-service`. |
| `Commands` | Operations of `apply_book_changes`, and `drag_content`, the editor's drop ([which ones are ported, and what the others need](CORE-COMMANDS.md)). A refusal is a `CommandError` with the code and message of the TypeScript rules. |
| `Panels` | What the window's panels show, worked out from a `LiveBook` alone: the list of sheets (`LiveBook.sheetList`) and the book as a whole (`LiveBook.facts`). Nothing uses it yet. |
| `Merge` | The three-way merge of `src/sync-merge.ts`. |
| `YAML` | The part of the `yaml` package that merging a text's front matter needs. |

It does not read or write files, take locks, notice changes from outside or render: the first three are the book store's.
Every other operation of `src/project-commands.ts` is refused as `UNSUPPORTED_OPERATION`. The template still has to be run
in JavaScript to learn what it declares.

`Sources/BookRules` puts the core behind the book store: `SwiftBookRules` hands back the changed files, and the `LiveBook` with them
(`BookChange.rulesState`), which the store returns with those files. Its reply to a command contains the `LiveChange` as JSON. It is given two things from outside:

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
was repaired, or edited, the app calls `SwiftBookRules.use(template:)`; the book need not be opened again. Three limits play a part:

| | |
| --- | --- |
| `limitSeconds` of `TemplatePages`, 30 s | how long a template may take to load. Then its page is closed, and that is said as an error of the template. `declarationsLoadMs` of `mac/service/pages.ts` is the same limit for the page of the panels |
| `patience` of `SwiftBookRules(template:patience:)`, 20 s | how long an edit waits for a source that is being asked. Then it is refused with "ImageFlow is still reading the template of this book"; the source goes on, and a later edit has its answer |
| `rulesPatience` of `BookSession.open`, 30 s | how long the rules may take for an edit, that wait included. It has to be longer than `patience` |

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
- *An unquoted `{{placeholder}}`* does not keep a header from being merged by field, as nothing has to be written back. TypeScript merges such headers by line, and reports overlapping edits where the fields next to each other are different ones.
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

### Snapshots for sync

`Sources/BookCore/Sync/` makes and reads what a remote holds of a book, as `src/sync-snapshot.ts` does. Nothing in the app uses it yet. It has no disk and no network:
the caller says what reading each file gave.

- `SyncState` is the book as it is on this Mac. A file that could not be read, or that nobody read, throws: without it the book would
  look as if the user had removed it. `snapshot(following:)` also refuses a file that is missing here while a snapshot before has it, and reads its own bytes back.
  What the caller reports of each file (`FileReading`) decides whether something can get lost:
  - `.unreadable` is for everything TypeScript throws for: a text over 5 MB or a file over 20 MB, no permission to read, a link in a circle, a path or link out of its folder. **Never report one of these
    as `.missing`:** a missing text or file that no snapshot before has is accepted, and left out.
  - `.danglingLink` is a link without a target. In `template/` it is skipped, as in TypeScript, and the revision is the same without it: Emacs keeps `.#index.tsx` there while a file has unsaved changes.
    A text or file that is such a link is missing.
- `StateBlob` is a snapshot, `CommitHeader` a commit, `RemoteRecords.swift` the other records and the keys. `StateBlob.book` and `SyncState.portable` are the `BookVersion` that `mergeBooks` takes.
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

### The rules are written twice

The TypeScript in `src/` is the reference until the app has moved over. The Swift tests replay golden cases it produced
and compare every answer, refusal and written file byte for byte. After changing a rule in `src/`, or `yaml`, regenerate them and make the
Swift tests pass again. The generator keeps the history of an open book by itself (`Generator/session.ts`), as `ProjectSession` needs a
book folder; `tests/book-core-session.test.ts` fails when the two part:

```sh
npm ci
node mac/Tests/BookCoreTests/Generator/generate.mjs          # writes Tests/BookCoreTests/Fixtures, about 21 s
IMAGEFLOW_FULL_TESTS=1 swift test --package-path mac --filter 'BookCoreTests|BookRulesTests|EditingTests'
```

The same sources give the same fixtures, so `git diff` shows what a rule change did. The tests themselves need neither Node
nor network. The fixtures hold only the sample books and books made up in `Generator/books.ts`. **Never commit cases of a
real book.** Two kinds stay outside the repository:

```sh
node mac/Tests/BookCoreTests/Generator/generate.mjs --large /tmp/large                             # 400 spreads, 10,000 photos
node mac/Tests/BookCoreTests/Generator/generate.mjs --book <book folder> --name real --out /tmp/real   # work on a copy
IMAGEFLOW_BOOK_GOLDENS=/tmp/large:/tmp/real swift test --package-path mac --filter BookCoreTests
```

Of a book given with `--book` the tests report only how many cases differ, never its content.

`PortabilityTests` fails on any import other than Foundation, and in the full run type-checks the core for the iOS Simulator where Xcode has that SDK
(skipped elsewhere). That is not a build for iOS.

### Adding a command

1. Write `Sources/BookCore/Commands/<Name>.swift` with a `BookCommand`: its name, its fields (`OperationShape`) and `run`.
   `run` finds and changes things only through `CommandRun`, which checks each changed sheet. What several commands of one group need goes into a file of that group, as an extension of `CommandRun`.
2. Add its line to the list of its group (`SpreadCommands.swift`, `ValueCommands.swift`, `BoxCommands.swift` or
   `SourceCommands.swift`), in alphabetical order.
3. Write its cases, accepted and refused ones, in `Tests/BookCoreTests/Generator/edits/<name>.ts`, add its line to
   `edits/index.ts`, and regenerate the fixtures. A test fails for a command that changes nothing in any case of some book. Where the
   template leaves it nothing to do, the file says so with `cases.refusedHere = '<why>'`, and every case has to be refused or change nothing.

Each file there has its own random sequence and becomes one fixture per book, `Fixtures/edits/<book>/<name>.json`; cases
are numbered per name. So a new command, or a new case, changes the fixtures of that command only, and several people can
add commands at once. (`Fixtures/edits/<book>/book.json` is the book its cases start from; `histories` and `batches` mix the
commands there are, `sources` holds steps no command makes, and these grow only when someone adds to them. A change of `Generator/books.ts` changes everything.)
Fixtures are never merged by hand: after a conflict, regenerate them.

What a template declares has cases of its own, `Fixtures/template/<template>.json` from `Generator/template.ts`: of every template
in the repository and of `complete`, made up there, which declares everything there is. `TemplateTests` reads each into the model
(`Sources/BookCore/Template/`) and writes it back, so a declaration the model drops fails, and compares what follows from it:
sizes, covers, page sequences, the variant a picker leads to, resolved values. `Template(reported:)` is the way in for
declarations a page reported: it refuses what `infoSchema` of `service/template-reader.ts` refuses. `Template(json:)` checks
less, for declarations that were checked before. A new field of `TemplateInfo` goes into the model, `TemplateSchema.swift`, `complete` and the test's `Declared`.

The cases of the layout picker, `Fixtures/layout-picker/<book>.json`, are answers of the document service itself: `Generator/layout-picker.ts`
opens copies of the books with `openBook` of `service/backend.ts`, hands it the template's declarations in place of a browser, and asks
for every sheet, then again after layout switches, other edits and changes of the format. A photo's revision and the ID of a drawing are
different in every run, so names stand for them. The tile key is TypeScript's byte for byte, except for a text whose front matter
is YAML that Swift does not read (see above): the key then holds the header as it is written.
`Sources/BookCore/Panels/` computes what the window's panels show from the book, its template and the selection. The app shows it only with
`--swift-document` (see [The layout picker and the Inspector](#the-layout-picker-and-the-inspector)). `LiveBook.inspector(of:onPage:photos:)` is `inspectorModel` of `src/inspector-model.ts`, so it has the sections, groups and
conditions of Electron, with what is on the sheet, the formats and the selected photo from `service/inspector-parts.ts`. `Generator/inspector.ts`
writes `Fixtures/inspector/<book>.json`: every sheet, page, box and element of the sample books as the selection. It takes the
declarations from `Fixtures/template/`, so `main.ts` writes those first.
What the panels show is compared with what the document service itself answers: `Generator/sheet-list.ts` lets `service/backend.ts` follow each book through
many states, and tells it what the template declares, so no template runs and no browser starts. `Fixtures/sheet-list/<book>.json` holds the states and the answers.

The cases of the merge are split in the same way: `Fixtures/merge/<book>/<family>.json` from `Generator/merge/<family>.ts`, and
`Fixtures/merge-rules/<topic>.json` from `Generator/merge-rules/<topic>.ts`. `mixed` has edits of its own, not those of the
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

## The sync storage

`Sources/Sync` (`ImageFlowSync`) is `desktop/sync-store.ts` and `desktop/sync-remote.ts` in Swift: sync without Node
([ADR 0018](../docs/decisions/0018-native-app-swift-session.md)), with the remote layout of [ADR 0012](../docs/decisions/0012-sync-backend-and-library.md) as it is. [The scheduler](#when-books-sync)
decides when a book syncs, and [the app](#sync-in-the-app) says through what. The storage imports Foundation, CryptoKit and `ImageFlowBookCore`; only [the engine](#the-sync-engine) in `Engine/` knows an open book. The iCloud store is a library of its own
beside it, `ImageFlowSyncCloudKit` in `Sources/Sync/CloudKit`, so this one builds without CloudKit; a build that takes all of `Sources/Sync` as one module has to leave that folder out.

| | |
| --- | --- |
| `SyncStore` | What a transport has to do: put if absent, get, download, head, list, delete, and what only some can (`features`): batches, copies, a change feed, notifications. An object that is missing, or there already, is an answer; the rest is a `SyncStoreError`. Cancelling the task stops a call. |
| `MemoryStore`, `FolderStore` | For tests and development. `MemoryStore(.likeCloudKit)` has a change feed and batches and no copies, as iCloud. A folder is the same for `FolderStore` and the Electron app's. |
| `SyncRemote` | The layout over a store: commits, blobs, the identity, tombstones, the key index. It checks the digest of every blob it reads or stores. |
| `RemoteRecords.swift` | Reads and writes the records of `ImageFlowBookCore` (`CommitHeader`, `RemoteIdentity`, `BookTombstone`) as they are stored. A snapshot is bytes with a digest here. |
| `RemoteCache` | What is kept of a remote between launches. So far only in memory. |

Differences from TypeScript:

- A blob with other bytes than its key names is an error (`damaged`) and never reaches the caller. In TypeScript the engine checks. A preview is named by its original, so its own digest has to be given.
- A sync over a store without a change feed (a folder) lists what it needs each time; there is no one listing kept for the whole sync (`prepareSync`).
- Half an emoji at the end of a title that TypeScript cut is read as U+FFFD.

### iCloud

`CloudKitSyncStore` is `desktop/sync-store-cloudkit.ts` in Swift, over plain CloudKit operations. Zones, record names and fields are the same, so each app reads what the other wrote.

| | |
| --- | --- |
| `CloudKitDatabase` | The calls the store needs, answered as CloudKit answers them. `FakeCloudKit` in the tests is one in memory. |
| `SystemCloudKitDatabase` | The real one, and the only file that imports CloudKit. |
| `CloudKitEntitlements` | Whether this process may use CloudKit, from its own entitlements. **A `CKContainer` in a process without them ends the process**, so `CloudKitSyncStore.iCloud()` and `SystemCloudKitDatabase.open()` look first and throw `unavailable`. |

- *Account.* `SyncRemote(store, beforeCommit: store.accountCheck(for: user))` with the `userRecordID` that the sync began with. After `accountChanges`, compare `userRecordID`: CloudKit also says so when nothing changed.
- *Retries.* `requestRateLimited`, `zoneBusy`, `serviceUnavailable` and `networkFailure` are sent again, five times in all, after the time CloudKit names. A wait of more than a minute is left to the caller (`retryAfter`).
- *Lost replies.* If a put is retried and finds the object there with the SHA-256 it sent, it answers `created`. The Electron app answers that it existed.
- *Pushes.* `subscribe()` saves the subscription. The app has to register for remote notifications and ask `CloudKitSyncStore.isNotification`.
- *Downloads* are checked against the record's SHA-256 before they replace the file. `get` is not checked; `SyncRemote` checks blobs, and skips a commit that is not whole.

No test reaches the real CloudKit.

### Tests of the storage

`node mac/test.mjs SyncTests`. `StoreConformance.swift` is the contract of a store: a new store subclasses it.

## The sync engine

`SyncEngine` (`Sources/Sync/Engine`) syncs one open book with one remote, whenever it is asked to. It is `desktop/sync-engine.ts` in Swift. It sees a `BookSession`, a `SyncRemote` over any `SyncStore`,
and the app's pictures through `SyncPictures`; it knows neither AppKit nor CloudKit nor a schedule. [The scheduler](#when-books-sync) runs it.

| Call | |
| --- | --- |
| `sync()` | Sends, takes in, or joins what both sides changed. Conflicts change nothing: the outcome is `diverged`, with both values of each, both titles and dates, and the Macs as far as they are known. |
| `start()`, `stop()` | The book syncs on this Mac from now on, or no longer. A book that has a history with another remote is not started here (`off(.otherRemote)`). |
| `resolve(id, choices:, keepingCopy:)` | Joins with the choice for each conflict, or one side for all. |
| `keepBoth(id, goingOnWith:)` | This Mac's version becomes a book of its own beside this one, `<Book> (Conflict <date>).imageflow`, and this book the one of the remote. If the remote has others besides, they are joined with that one, or the outcome is a divergence about them. One that no merge can join with it (another template) becomes a book of its own beside this one, too. |
| `openNotice()`, `openNoticeWasShown()` | A pull that was given up when the book was opened (`abandoned` with `atOpen`), to tell the user once. |
| `fetchOriginals(of:)` | Downloads originals this Mac lacks, of some photos or of the whole book, and says which have not arrived on the remote, and which Mac has them. |
| `deleteFromRemote()` | Deletes the book from sync for every Mac. The books on the Macs stay. |
| `BookDownload.download(id, to:)` | Makes a book of one that is only on the remote. `SyncRemote.library()` lists them, `cover(of:)` and `mac(of:)` say more of each. |
| `ClosedBookSyncs` | Syncs books without a window: one that closed before its last version was sent. |
| `SyncRemote.planCleanUp()`, `cleanUp(plan)` | What nothing on the remote needs any more, and its deletion. |
| `status`, `statuses()` | Whether it runs, how far the originals are (`originals`), the last outcome, the last error, and `needsUpdate` when a newer ImageFlow writes to this remote. |
| `SyncRepair.after(error)`, `fetchLostFiles` | What can be offered for a book that does not open as a sync was cut off, best first. |

A divergence has an ID, made of the versions on the remote, the state of the book here and the version last synced. `resolve` and `keepBoth` act on just that one; if anything changed since, they do nothing and answer with the divergence as it is now.

**How it goes.** In steps (`SyncEngine.step`), at most ten. Each saves the book and reads it from the disk, lists the commits, decides (`SyncDecision`) and does one thing. So an edit or another Mac's push in between is seen by the next step, and
a sync that was cut off anywhere is gone on with by the next. A book that never comes to rest ends as `neverAtRest`, with nothing lost on either side.

**What must hold**

- *A commit names as its parents only versions that it has in it, or that were kept as a copy.* A version nobody chose stays one of the latest on the remote until somebody joins it or, where no merge is possible, keeps both. So nothing another
  Mac sent falls out of the book unseen.
- *A merge of several versions is made of what is on the remote and nothing else, and its commit is named by what is in it.* No clock, no name of a Mac and nothing that only one Mac knows gets into it. So Macs that join the same versions at the same time
  send one and the same commit, as do those that decide a conflict alike. None has to wait for another, and versions do not pile up.
- *This Mac's version gives way only when it is elsewhere:* in the version that replaces it, in the merge, or in a conflict copy that was flushed, read again and found to have the same state revision. That it is on the remote as *another* version is not
  enough. And `takeIn` compares the book once more. A copy the user asked for (`keepingCopy`) is always made.
- *What a user takes back does not return by itself.* A merge compares both sides with what they began with. When several versions are the latest both have, as after two Macs joined the same ones and decided differently, that is the merge of all of
  them, not one. Where that merge has conflicts, it is what every decision leaves as it is, and only what was in dispute has no past: there both sides have the same by now, or it is a conflict (`agreement`). The order of a list is the exception:
  after two different decisions about it one of them holds. Only versions without any common past are compared with an empty book.
- *A file that cannot be read stops the sync* (`SnapshotRefused.unreadable`). One the book refers to and that is gone comes back from the version last synced, as nobody removed it from the book.
- *A pull that was given up is never a version to begin with.* Without `lastSynced` nothing is merged: the book counts as this Mac's own version and both are kept. Only if it still has the state it was given up in is it replaced without a copy.
- *A template without a file is no edit* while the version last synced has one: `templateMissing`, and nothing is sent. A single file that is gone is an edit.
- *Versions that only look like several are left alone:* while a commit names a parent that has not arrived, and that may be what lies between them, the outcome is `remoteBehind`. *If that commit is lost for good*, in a store that was damaged or put back from a backup in part, every Mac stays at `remoteBehind`, and there
  is no way out in the app yet: nothing tells a late commit from a lost one. The books stay whole on each Mac, and nothing is sent. The way out is by hand: duplicate the book with the latest state, and sync that.
- *A remote that lacks the version last synced gets nothing* (`remoteBehind`), nor does one with a newer format, a deleted book, or another identity.

### What is written, in which order

**A push**

| | Written | If it ends here |
| --- | --- | --- |
| 1 | The files the remote lacks, and the previews, under their digests | No commit refers to them. The next push finds them, or a clean-up takes them away. |
| 2 | `sync/push.json` in the book's state: the commit, its snapshot, and the record of 4 | The next sync looks for that commit. It is not there, so the very same one is sent, if the remote is as it was and still has the files, the previews and the cover that it names. Else an ordinary push or merge follows. |
| 3 | The snapshot and then the commit (one batch where the store has batches) | The next sync finds the commit and only does 4. The same when the reply was lost. No second version comes of it. |
| 4 | `sync.json`: `lastSynced`, without `abandoned` | The note names an older version than `lastSynced` and is dropped. |
| 5 | The note goes; then missing previews are fetched | The next sync fetches them. |
| 6 | The originals, outside the turn of the sync, so that the next edit does not wait for them | See below. |

If the commit of 3 arrives only after another push or merge, it is one more version, whose edits the book has already, and is joined without a conflict.

**A pull** writes nothing but `sync/staged/` before `BookSession.takeIn`, whose steps are [above](#taking-in-a-synced-version). Cut off before the marker, the book is the old one and the next sync begins again with the files that are staged; after it, the
session or the next opening finishes. If a staged file is lost then, the next sync, or `fetchLostFiles` for a book that does not open, gets it again. The manifests are on no remote and are made again from the snapshot; only the same bytes count. Those of a *merge*
may be nowhere else: then `copyUnfinished` is what is left.

**A merge with one version** of the remote is taken in first and sent afterwards, by an ordinary push. `lastSynced` is the remote's version then, and the merge an edit after it. *A crash in between:* the next sync pushes.

**A merge of several versions** is sent first and taken in afterwards, since no single one of them says what the book would have. The book stays as it is up to step 6. Whether the versions can be joined is known before anything is sent.

| | Written | If it ends here |
| --- | --- | --- |
| 1 | `sync/staged/`: the files of the merge; the conflict copy, if one was asked for | Nothing has changed. The copy stays; a second may come of the next try. |
| 2 | This Mac's edits, if it has some, as a version of their own after the one last synced: the push above, all its steps, with `lastSynced`. Then the commits are listed again | One more version on the remote, and the next sync joins them all. A choice the user made is asked for again. |
| 3 | The texts that were joined | No commit refers to them. |
| 4 | `sync/push.json` with the merge, without a record for `sync.json` | The next sync sends the very same merge, with the choices in it, if the remote has the same versions still. Else it joins anew. If the user decides again instead (`resolve`, `keepBoth`), the note is dropped, and only the new decision counts. |
| 5 | The snapshot and the commit, which follows every version it has in it; the note goes | The next sync takes the merge in, as one that follows its own version. The same when the reply was lost, or another Mac was first with this commit. |
| 6 | `takeIn`, with `lastSynced` the merge | As for any pull. |

An edit the user makes anywhere in between is one after `lastSynced`, which is just what the book had when they made it. So it is joined with the merge, or is a conflict, and is never undone silently.

**Keep both:** the chosen version of the remote is staged and checked, then the copy is made and compared, then the version is taken in, and `lastSynced` is that one alone. *A crash after the copy:* the book is as it was, and is asked about again; a second copy may come of it.
Then the others of the remote are joined with it as above. If that is not possible, each of them is written beside the book as a book of its own, with the originals that this Mac or the remote has, flushed, read again and compared; only when all are there, a
commit with the chosen version's snapshot follows them all (steps 4 to 6). *A crash before that commit's note:* the versions are all still on the remote, and are asked about again; second copies may come of it. *After it:* the next sync sends the commit.
The template of such a copy is one the user has to allow, as for any book from elsewhere. An original that has not arrived on the remote is not in the copy, which does not sync and so never gets it: the previews are fetched before the commit, and
the outcome names the photos (`missingInCopies`). The Mac that sent the version still has them.

**Originals.** Nothing about them is written down. What is to be sent or fetched is seen each time from the snapshot last synced, a listing of the remote and the files of the book, so any cut is gone on with by the next sync.

*Sending* (after each sync): the first original alone, then six at a time, each compared with its digest by the store. An error about one goes on with the others; a full store, a lost network or a deleted book ends it, and the outcome counts what is left.
An older version than the one named is not sent. The listing is made anew each time, so what a clean-up removed goes up again; so do the previews and the cover that the latest version names, if this Mac has the very same. If it has others in their place, as pictures drawn again have other bytes, it notes that in memory, and the next sync sends a version that names its own. While one sync sends, another only counts what is left: whoever sees `originalsLeft` syncs again.

*A duplicate.* The originals of a copy have keys of their own, but the remote has them already, under the book it was made from. The copy's `copiedFrom` names that book, its remote, and the originals that were last synced there. While the copy syncs with
that same remote, its first version also names those that are not on this Mac, if they are the ones its facts are of, and `moveOriginals` has the store copy them. The store compares the copy with its digest. If that is wrong, or the store cannot copy (iCloud), a file that is here is uploaded, and one that is not is downloaded from the
one book and uploaded to the other. One that the other book does not have (yet) waits for a later sync; it does not count as left, as this Mac has nothing to send. When all are there, `copiedFrom` goes; if that is cut off, the next sync finds them there.

*If that sync is cut off* after it has stored its preview and before its commit, the latest version names other bytes than there are. A Mac that needs this preview goes without, counts it in `previewsLeft` and syncs on; *keep both* makes its copy without it.
A Mac that has the picture finds it: it reads the previews that were stored after the version it had when it looked last, and its next version names what is there. **What remains:** until such a Mac syncs, the others lack the preview. One that gets the original only later, or that ends in the moment
between taking in a version and looking, does not look back; if no other does, it stays so. The original is not affected, and `fetchOriginals` gets it.

*Fetching*

| | Written | If it ends here |
| --- | --- | --- |
| 1 | `sync/originals/<digest>` in the book's state, under another name until the digest was compared | The book is as it was. What is whole is used by the next try, the rest is removed. |
| 2 | If an older version is at the place: that goes to the remote, unless it is there | It stays in the book, and the history on the remote has it. |
| 3 | A copy in the book's folder, `.imageflow-write-….tmp`, compared and flushed | The next opening removes it. |
| 4 | With an older version there: that is renamed to `.imageflow-write-kept-….tmp`, and compared under that name | There is no file at the place, and the next fetch puts the new one there. The old one stays hidden in the folder, and is never removed by itself. |
| 5 | The copy gets its name, which is never taken from another file; the folder is flushed; the old one goes | The photo has the new version. |
| 6 | `localDigests` in `sync.json`, unless it was changed for the photo since the fetch began, as by an export that has synced; if it cannot be written, right at the start of the next sync | The file is the one last synced, so it counts as no edit, and the next sync that finds nothing else to do writes it down. **What remains:** if the user puts the older file back before that sync, it counts as the older version and is replaced once more; it is on the remote. |

A file is replaced only if it has exactly the digest this Mac last synced for the photo, a version of the book names that digest, and the snapshot last synced names another. A pull or a merge records the digest of a file only if the facts of the book, the record before, the version last synced or the new one have it, so one that the app has not looked at yet is not taken for a synced one.
If the record has a digest that no version names, it is wrong: the entry is removed, and the file counts as an edit and goes up. While any version of the book cannot be read, that one may name it; then the file only stays. Any other file is this Mac's own, stays, and goes up with the next sync. If it changes between the look and the rename, step 4 sees it and puts it back.
If both Macs exported one, the later sync goes on with its own, and the other's stays on the remote as part of the history. Every sync replaces older versions; originals that are not here at all are fetched only when asked for.

**Downloading a book**

| | Written | If it ends here |
| --- | --- | --- |
| 1 | The files, each under its digest, in the `staging` folder the app names | No book. The next try uses what is whole. |
| 2 | `.imageflow-create-…`, a hidden folder beside the place, still empty | No book. An empty hidden folder may stay. |
| 3 | The state of the book: its sync record (`lastSynced` is the version), the trust in its template, and `home.json` with `creating` | No book. The next opening of any book, or the next download, removes the state and the hidden folder. |
| 4 | The files, the facts and the manifests in the hidden folder, flushed, read again, and compared with the revision that the commit names | The same. |
| 5 | The hidden folder gets the name of the book, which is never taken from anything | The whole book, which syncs. |
| 6 | `home.json` without `creating`; the staging goes | The next opening does the first. |

Refused are a name that is taken, a book deleted from sync, and one this Mac has (`BookError.stillThere` says where, also after a move; `mayReturn` when its disk is not connected). State of a book whose folder is gone is set aside, not removed.

**Copies of linked texts and files** (`mirror/`) go up with the snapshot that names them. They come down once the book has synced, and with every sync that finds nothing else to do: each that another Mac read later than this one, if this Mac has looked for the original and cannot read it.
One that was not looked for yet, as when the book has just been opened, waits for the next sync: what is then read here would else count as later than the copy that was taken.
They change no revision and are nothing to undo.

| | Written | If it ends here |
| --- | --- | --- |
| 1 | The copy, whole, in place of the old one (`mirror/texts/<id>.md`, `mirror/files/<id><ext>`) | The index names other bytes than the file has, so there is no copy, and never a wrong one. The next sync sees that, and gets it again. An old one with another ending is still there and still counts. |
| 2 | `mirror.json`, with the entry as the other Mac wrote it | The new copy counts. An old file with another ending may stay. |

One that has not arrived is counted in `copiesLeft`, keeps no book from syncing or being downloaded, and comes with the next sync. A downloaded book has those that had arrived before it has its name; a conflict copy of another Mac's version, which does not sync, gets them before it is a book.

**A cover** is stored before the commit that names it. If it cannot be, the version goes without: the one before is named on. A cover that was made after its version was sent follows in a commit of its own, with the same snapshot. Whether one is due is seen from the commits
alone (the cover named was first named for another state of the book), so after one Mac has sent it no other does, and nothing is written down.

**A closed book** is opened as a `BookSession` like any other and synced by a `SyncEngine`: one writer, the same steps, the same crash points. One at a time, within a limit. A book that is open anywhere is left alone.
**What the app has to do:** `stop` before it opens a book, which waits until the lock is free and reserves the book: no sync of it begins here until the reservation is given to `release`, after the window has closed or the opening has failed. Then `sync`. The book is known by its folder, not its path, so a rename in between changes nothing. Nothing of this is written down.

**Deleting a book:** `sync.json` says that the book does not sync here; then the marker, the commits, the tombstone and the rest on the remote. *A crash after the first:* the book is off and the remote as it was; `start` goes on. *After the marker:* it still is a book. *After some commits:* deleting again finishes it. If nothing was deleted, sync is turned on again.

### Clean-up

`planCleanUp` deletes nothing and returns what would go. `cleanUp` looks at everything once more and deletes only what is in the plan and still may go. It deletes originals, previews and covers, never a commit, a snapshot, a text or a file. One goes only if

1. **no commit of the book names it**, the oldest included,
2. no snapshot names it that was stored within the last week, also one without a commit, as of a push under way,
3. it was stored more than a week ago,
4. no other book names an original that it lacks and this one has.

A book is left alone (`skipped`) in which anything was stored within the last hour, of which a commit, a parent or a needed snapshot is missing or damaged, or which a newer ImageFlow syncs. *Cut off:* a part is gone, and the next plan has the rest. Of a book deleted from sync everything goes but the tombstone.

*What time it is* the store says, not this Mac: `probes/<uuid>` is written, its time read, and removed. It is all that `planCleanUp` writes. *Cut off there:* a small object stays, and a clean-up more than an hour later removes it. Without an answer nothing is cleaned up. On a full remote only what is left of deleted books goes (`skipped` is `full` for the others).
In a folder the times are those of the files, which in one that iCloud Drive or the like syncs come from the Mac that wrote them.

*What is not excluded:* a push that names something old that no version named before, and that the clean-up does not see. A push stores nothing for what it finds on the remote. On the Mac that pushes, the gap is open from the first thing it finds there to the commit; that is long when much is sent in between, or when a push is tried again that had stored everything, since then the rule of the hour sees nothing either.
On the Mac that cleans up, it is open from its last listing of the book to the deletion. The Mac that pushed has the originals, and its next sync sends them again, as it does previews and the cover (see *Sending*). Until then other Macs lack them.

Electron's rules differ, and three are not taken over. It keeps only what the latest versions name, and for a week what was removed from them: then an older version cannot be had back whole, and a Mac that was away for longer loses originals from its next merge.
It counts that week by `createdAt`, which is the clock of the Mac that sent the commit; here no rule uses it. And it takes no notice of commits that cannot be read. The price is that **the originals of photos that were removed from a book stay on the remote as long as the book does.** What is freed is what pushes left behind that were cut off, and deleted books.

### Differences from Electron

- A merge with one version of the remote goes into the book before it goes to the remote. Electron always sends it first. With several versions this app does, too, but sends this Mac's edits as a version of their own before.
- "Keep both" with several versions on the remote drops none. Electron names all of them as parents of the chosen one, and the others are in no book then.
- The commit is written down before it is sent. Electron recognizes a version whose reply was lost by its state, so after another edit it merges with its own.
- Conflicts never have a provisional winner in the book, also not when the user asked for the sync.
- Several versions are joined at once, also when they were just sent. Electron waits up to 15 s for the Mac that sent the last, as its merges have names of their own; one it makes at the same time is one more version, and is joined with the other.
- Versions whose templates are different are kept as separate books, and the chosen one goes on.
- With several versions on the remote and a conflict, each conflict is asked per version.

- An older original is replaced only once it is on the remote. Electron removes it without looking. It also compares the file again after moving it aside.
- The sync record of a downloaded book is there before the book has its name. Electron writes it after; a crash in between leaves a book that does not sync.
- A cover that is out of date is not sent, also when the remote has none. Electron notes which covers it has offered; here nothing is noted.
- Two Macs that each made a preview of the same edit in a library send one (#587). Electron compares the digests, and sends both, one after the other.
- A closed book also joins versions that have no conflict. Electron only sends or takes in.

**Not here:** when to sync ([the scheduler](#when-books-sync)); how much a clean-up could free later; [the template library](#sync-of-the-template-library).
An edit in a photo library that is made after a book was downloaded and before the library was first asked is not sent; the next one is. What the library shows then is the first this Mac knows of it, and nothing tells an edit from a library that is
still behind: a Lightroom revision is a hash, without an order. Electron does the same.
A commit does not say which Mac sent it, and the format stays: `SyncDivergence.Version.mac` and `mac(of:)` are known only when the version brought new originals.

One engine per book and session: two would send the same edits twice.

For the scheduler: with `Options.movesOriginals` off, a sync returns once the book is there, and `moveOriginals()` does the rest beside the next syncs. `hasEdits()` compares the book with the version last synced without asking the remote. A `sync()` that meets the divergence it found last
returns it without reading or merging anything again; the ID names all it was made of. `leftError` says why originals were left, as an error and not only as text.

`SyncEngineTests`, `SyncEngineCrashTests`, `SyncOriginalsTests`, `SyncCopiedBookTests`, `BookDownloadTests`, `ClosedBookTests` and `CleanUpTests` have one to four Macs, each with its own session, state and `SyncRemote`, over one store; `WatchedStore` cuts them off at any request.

## When books sync

`Sources/SyncSchedule` (`ImageFlowSyncSchedule`) is `desktop/sync-auto.ts` and the parts of `sync-service.ts` and `sync-closed.ts` around it. The app has one `SyncScheduler`, an actor, for as long as it runs. It decides when a book syncs, carries out what the user asks for, and says how everything stands, as values. It draws nothing and decides nothing in the user's place,
and imports neither AppKit nor CloudKit nor Network. [The app](#sync-in-the-app) creates it without `--document-service`.

| | |
| --- | --- |
| `SyncScheduler` | Open books, closed books, signals, status. `SyncActions.swift` has what the user does. |
| `SyncPlan` | When one book is due: what has happened goes in, `next` comes out. A value without a timer. |
| `SyncClock`, `SyncTiming` | The time, and all numbers below. |
| `BookSyncStatus`, `SyncOverview` | What there is to show. |
| `AppPictures`, `AppPreviews` | `SyncPictures` over `OpenBookPictures`, and over the previews alone for a download. |

### The triggers

| What happens | When it syncs |
| --- | --- |
| The book was opened | at once |
| It came to the front (`becameActive`) | at once, unless its last sync ended less than 5 s ago |
| The Mac woke; the network is back | at once, and what had failed is no longer put off |
| The remote changed | 1 s later; several within that second are one |
| It was saved (heard from the session) | after 8 s without another save, at the latest 60 s after the first |
| An agent has finished | 1.5 s after |
| Nothing | 60 s after the last sync, 15 s for the book in front. With a divergence, a question or a remote that is behind always 60 s. Not while a save waits. |

What comes together is one sync, and there are never two of a book. What comes while one runs leads to one more. After a save, the book is first compared with the version last synced: if it is the same, as after a pull, nothing is asked of the remote.

**After an error** the next try is 30 s later, then 60 s, doubling up to 15 min, or when the store says (`retryAfter`). Only the network, waking and the user end that. A **full** remote is left alone for 15 min, or until the book is saved or comes to the front. **Originals** that were left have the same waits on a count of their own, which edits do not wait for; without room for them they wait for Sync Now or the next opening.
A book that was deleted from sync, needs an update, does not sync here or belongs to another remote rests until the user asks. Without a network nothing is tried but Sync Now. While `BookSession.question` is open, only the session is looked at.

A pull waits in `BookSession.takeIn` while the user is in the middle of an edit, for at most 10 s (`SyncTiming.heldBack`). Then the sync ends without it, as `waitingForUser`: nothing was changed in the book, Sync Now tries again, and so does the scheduler when the user has finished (`userFinished`) and now and then. The user's own edits are not sent before that version is in the book, as a commit has to contain what the remote has.

**Closing:** `willClose` sends what is not sent yet, or waits for a start or a decision of the user's that is under way, and takes at most 5 s. It notes the revision that the remote had whole: only when a sync since the opening got as far as the originals and left none (`SyncEngine.hasSentOriginals`), as an earlier launch may have left some. Otherwise, and if the book is another one when it has closed, it goes on as a closed one.

**Another storage, or none,** ends what runs, also a start. A start that never came to a version binds the book to nothing: it is `off(.neverStarted)` with other storage and can begin there, and goes on with the first one if that comes back. **Quitting:** `shutDown` takes at most 5 s; a commit that is on its way then may arrive or not, and the next sync sees which.

Differences from Electron: a save does not wait longer than 60 s and puts off the poll, which there could send a version every 15 s while the user types; the poll counts from the end of the last sync; nothing is pushed while a pull waits for the user; closed books that failed are tried again when the network is back or the Mac wakes; a full remote is tried again after 15 min.

### The status

`statuses(of:)` for a window and `overviews()` for the app give the present value and then each change; whoever is slow gets the latest. `BookSyncStatus.state` is one of `BookSyncState`, and stays what it was while a sync runs (`isSyncing`):

| | |
| --- | --- |
| `unavailable(reason)` | There is no storage, and the reason the app gave. |
| `off` | `neverStarted`, `stopped`, `otherRemote`, `otherAccount`. |
| `notYetKnown`, `inSync` | With `lastSynced`, and `hasEdits` when something was saved since. |
| `waitingForNetwork`, `failed(text)` | Tried again at `retriesAt`. |
| `waitingForUser` | A version of another Mac waits for what the user has open. |
| `signInNeeded`, `storageFull`, `needsUpdate`, `templateMissing` | The user has to do something elsewhere. |
| `question` | Which book this is. Then `questionAnswered`. |
| `diverged` | The `SyncDivergence`: conflicts with both values, versions with title, date and, where known, Mac. `resolve` or `keepBoth`. |
| `deleted(at)`, `remoteBehind`, `stuck(cause, repairs)` | As the engine says. |

Beside it: the progress of originals sent and fetched, originals and previews left and why, the conflict copies made since the opening, and `notice`, which is shown once. `SyncOverview.summary` is one line for all books.

### Another account

`sync.json` keeps the identity of the remote and, for iCloud, the account (`SyncRecord.account`, written by `.start` and by a download). Another account's storage has an identity of its own, so nothing of the book goes there; with the account the app can also say so, after a launch too: `off(.otherAccount)`, and nothing is asked. A record without an account, such as Electron's, is as before.

### Sync in the app

Without `--document-service`. `AppSync` is there once and owns the scheduler; each window has a `DocumentSync`. What needs no AppKit is in `Sources/SyncSetup`:

| | |
| --- | --- |
| `NativeSettings` | `native-settings.json` in the folder of `--user-data`: `agentAccess`, `sync` (`{"kind":"folder","path":…}` or `{"kind":"icloud"}`; absent is off), `syncedBooks`, the books that sync, at most 100, `formerSync`, the last five storages before, and `syncAutomatically` and `keepOriginals`, which are only there when turned off. Other keys are kept. |
| `SyncConnection` | The storage of a setting, or why there is none. |
| `SyncWords`, `SyncOffers` | A `BookSyncStatus` as label, tooltip and what a click does; which commands File → Sync offers. |
| `ConflictChoices`, `ConflictWords` | What is chosen for a divergence: a side for each conflict, by name; and what the sheet says. |
| `ConflictResolver` | Carries out a decision about a divergence, and keeps it while it cannot be. No AppKit: the sheet and the agents' `resolve_sync_conflicts` both decide through it, never at the same time. |
| `SyncQuestion` | What is asked before a book is stopped, deleted from the storage or started anew, and when it does not open. |
| `BookList`, `StorageWords` | The rows of Synced Books; sizes and the clean-up plan in words. |
| `CoverPicture` | The cover of a version: the first sheet's preview, 320 px wide, its right half if that sheet is a spread. |

- **Settings → Sync** has Off, iCloud and Folder. iCloud can be chosen only in a build with the entitlement. A folder inside a book is refused. A folder that is away is never made anew (`FolderStore(isExpected:)`): books say “Sync unavailable” until it is back.
- **A book syncs once File → Sync → Start Syncing is chosen for it.** Before that the user is asked to trust it, as its template runs on the other Macs.
  A new book starts by itself if the user has asked for that and its template is trusted; if the storage is not known yet or away, as soon as it is there, while the book stays open (`DocumentSync.startOnceItCan`). Electron also remembers that after the book was closed.
- **The status** is at the end of the status bar; a click syncs, opens Settings, or asks what the book waits for. File → Sync has the same and Sync Now, Download Originals and Stop Syncing.
- **The signals:** the window in front, wake, unlock, screens on, the network (only for iCloud), change notifications of iCloud, and the end of an agent's edits.
- **Opening** goes through `AppSync.opening`: `willOpen`, the session, `opened` or `failedToOpen`, with `fetchLostFiles` in between when files of a pull are missing. **Closing** (`ClosingBooks.prepare`): what is being typed is entered, `willClose` sends, and what was typed meanwhile is entered, too, right before the session closes; from there until then the window takes no keys and no clicks. A book that does not sync has nothing to wait for: its text is entered once, and its window is not blocked. Then `closed`, or `closeWasCancelled`. Quitting does so with all books at once, then `shutDown`. A book that was closing already ends that first, and if it stays open the app does, too. While the user is asked about one book the other windows are usable, and what was typed there is entered before the next attempt.
- **Books without a window** (`ClosedBook`) are opened with the same rules, facts and pictures. A launch syncs those in `syncedBooks`.
- **What the user is doing** holds back synced versions (`BookWindowController.isUserAtWork`): typing in the page or in a field, an open editor, a drag in a list, an export. A field in which nothing was typed stops doing so after 10 s (`FieldHold`). A text or an editor that is open in the page holds them back until it is closed, as the page does not say whether something in it is not entered yet. Agents and queued edits do so through `EditQueue`. The automatic check of the book some seconds after a change enters what a field has, which ends that.
- **Picture facts:** the session says `.pictureFacts` after a pull that brought some, and `OpenBookPictures.take(facts:)` learns them. The user's own are kept.
- **Which book is this?** For a copy the app answers itself if the storage does not know the book; otherwise it asks: Same Book, Separate Copy or Not Now.
- **App Nap** is kept away while `SyncOverview.isWorking`.

- **Conflicts** (`ConflictSheet`). “Changed on two Macs” opens a sheet on the book's window, as does Sync Now: a side for each conflict, one side for all, a copy of this Mac's version beside the book, or Keep Both. If the book or the remote changes while it is up, it shows what is to be decided now, with what was chosen for the conflicts that are still the same.
  - *One side for all* names every conflict in `byID`. `defaultSide` alone would leave an item that one side has edited and the other deleted.
  - *A decision is kept* (`ConflictResolver`) when the user has something open for longer than `SyncTiming.heldBack`, and is carried out once that is finished; and when the storage does not answer, after the next sync that goes well, at most five times. Choices are applied to a later state of the book only if every conflict there was seen, and both versions still have the same in that place (`MergeConflict.content`, a digest of both sides, with what is in the texts and files that are named there); edits elsewhere in the book do not matter. For a photo, text or file that goes, the whole of `project.json` counts, as all its uses go with it. A conflict that only came up because of another choice is not in the divergence that a sync finds: the engine compares it as it merges with the choices (`MergeChoices.seen`), and if it is about something else, or does not come up any more, nothing is merged. Keep Both holds only for exactly the versions it was chosen for. Else the sheet comes back and says so. Once the book has taken a decision in, it is over, even if the sync fails right after (`BookSyncStatus.decided`). It is in memory only: after closing the book the user is asked again.
  - *Keep Both* with several versions on the remote asks which one to go on with. What that one and the others differ in is asked next.
  - A copy that was made before the sync failed is in `BookSyncStatus.conflictCopies`, and so in the tooltip of the status. If the book was edited after that, the next try makes another, and both are named.
- **A new history** (`SyncScheduler.startAnew`, `SyncEngine.startAnew`). A book that was deleted elsewhere is kept here only (`turnOff`) or synced again, with a new `bookId`, as the remote takes nothing more for the old one (`BookSession.becomeAnotherBook`). A book of other storage or another account starts here with the `bookId` it has. The record is written first (`SyncRecord.Change.startAnew`), then the id: a crash in between leaves a book that finds the deletion again. For a book of other storage the question counts the originals that are not on this Mac (`SyncEngine.missingOriginals`), which would not be in the new history. They can be downloaded first (`fetchMissingOriginals`, which only reads there and replaces no file here) if one of `formerSync` is the storage of the book's record and answers (`SyncConnection.remote`). A book with a pull that was given up starts no history (`SyncEngineError.halfUpdated`).
- **A book that does not open** as a sync was cut off asks in an alert, before there is a window (`BookDocumentController.openOrRepair`): I Moved It Here (`finishingSyncHere`), Try Again, or Open a Copy (`copyUnfinished`), which says what such a copy is.
- **A template that is gone** says so with Sync Again and Show in Finder.
- **Synced Books** (`SyncedBooks`, `SyncedBooksWindow`; Settings, File → Sync, the status' right-click menu) lists the books that sync here, those of the storage that were stopped here (`BookSession.known`), and those only the storage has. It downloads, stops, and deletes from the storage after a warning. What needs more than one question (Start Syncing, Sync Again, conflicts) opens the book and asks there. Books that are not open are stopped and deleted without a window (`SyncScheduler.withClosed`). Unfinished downloads are in `sync-downloads` of the `--user-data` folder.
- **The warning before a deletion** (`SyncDeletionWarning`, `Sync/Engine/Deletion.swift`) is of the storage as it is when asked: its latest versions that are not in the book here, their originals and those of the last synced version that this Mac lacks, and whether something could not be read, such as a version whose file has not all arrived. If the storage does not answer, there is an error and no question. The deletion looks again, and is refused if more would go than was said (`warningOutdated`); the user is then asked again. A book here that syncs with another storage is left alone, and goes on syncing there.
- **What was agreed to is only done with the storage it was asked for** (`SyncStorageID`, taken by `AppSync.asked()` before the question). Stop, start, start anew, delete and clean up are refused with `changedMeanwhile` if it is another one by then, even the same place chosen anew; starting anew also if the book no longer stands as in the question.
- **An action on a book without a window** that fails leaves its waiting sync as it was. Opening the book waits for the action to end.
- **Clean Up** shows the plan (`CleanUpPlan`) before anything goes. The scheduler leaves out books of this Mac whose last state is not on the remote yet.
- **Sync automatically** off: nothing is asked of the storage or sent to it, at closing and at a launch neither, until the user asks (`SyncPlan.isAutomatic`). **Keep originals on this Mac**: after a sync, those that are missing are downloaded (`SyncScheduler.keepsOriginals`); what another Mac has not sent yet is looked for again at most every 5 minutes. The ✕ beside the progress ends it until the user asks, or opens the book again.

**Not there yet:**

- in Synced Books: what of a book's size is unused and from when, and which of several versions to download (it takes the latest, and the first sync joins the others).
- Known limit: with several remote versions and edits here, a sync that ends as `waitingForUser` has already pushed this Mac's version and the commit that joins them. That is consistent, and the next sync goes on from there.

`node mac/checks/sync.mjs` has two app processes as two Macs with one folder. They look at it every 10 s (`IMAGEFLOW_SYNC_POLL`, for checks only). An agent on one of them follows a sync and decides conflicts. `SyncSetupTests`, `ConflictResolverTests`, `SyncStartAnewTests` and `SyncOptionsTests` have the logic without the app. iCloud itself was only constructed, never called.

`SyncPlanTests` has the times. `SyncSchedulerTests` and `ScheduledClosingTests` have Macs over one store and a time that only the test moves (`ManualTime`); `AppPicturesTests` has the engine with the real picture code.

## The edit queue

`Sources/Editing` (`ImageFlowEditing`) stands before the `BookSession` of an open book: `EditQueue.submit` takes an `EditRequest` from a panel, a menu or
the page, and answers `applied`, `unchanged` or `refused` with a message for the user. **The app uses it except with `--document-service`.** It needs neither AppKit nor the browser.

- *Order.* One edit at a time, Undo and Redo among them, in the order of the calls of `submit`.
- *Repeats.* A request has an `OperationID`. The same request sent again gets the first answer and changes nothing. A different one with that id is refused as `OPERATION_ID_REUSED`, so
  ids must be unique for as long as the book is open: a page that counts from 1 needs something of its own in them. The last 100 answers are kept; an older request is refused as
  `ALREADY_ANSWERED`.
- *Older books.* `basedOn` is the `BookRevision` the sender saw. Unless the sender says otherwise, an edit of an older book is refused as
  `STALE_REVISION` (`ifStale: .refuse`), Undo and Redo as well. With `.apply` it is applied to the book as it is now, if it is valid there. With `.applyIfEmpty` it is applied if the book has no spread. With `.applyIf(expectation)` it is applied if the sheet's page
  still has the layout, and the box the photo, that the sender saw, and is refused as `PLACE_CHANGED` otherwise. The queue checks that on the current book and hands the session that book's revision, so nothing can
  come between the check and the edit: if the book has changed by then, it checks again. With `.applyBeside` the queue carries the edit out on the book the sender saw, compares what it changes with what has
  changed since (`ChangedParts`: sheets by page, the order, each setting, each photo or text), does the same with what it changes in the book as it is now, and applies it if both have nothing in
  common with the change since, or came to the same value. After a change of the format or the template it is always refused. It keeps the last 16 books for
  that; an edit of an older one is refused. Other rules go into `EditRequest.StaleRule` and `EditQueue.commit`.
- *Two kinds of ids.* `BookRevision` names a state of the book. `RenderID` names what a page shows; the service makes a new one when a linked
  picture arrives, which is no edit. They are different types, and edits only take the first.
- *The follower.* The service is fed from `EditQueue.follow()` and from nothing else, not from the answers. It tells of every change, whoever made it: edits, Undo, another program,
  a decided conflict. Each call is a listener, which begins with the book as it is and a reload; so the app calls it again when the service was restarted. A listener that is behind
  gets the latest book only. `FollowerBook.number` grows in the session's order: whoever also asks `current()` leaves out a book with a lower number than the last. The service gets it as `order`.
  If only the history changed, the revision is the one before and there is nothing to send. That the folder has moved is said by `BookSession.events` alone.
- *Reloads.* `needsReload` says that the service has to read the folder too, so the app calls `saveNow` first. If that throws, the folder does not hold this book yet. The app then sends the two files
  without the reload, so that the layout is right, and remembers that a reload is due. After `unresolvedConflict` it asks the user, and when the conflict is over (its own `resolve` has returned, or `conflictEnded`)
  it saves again and sends `current()`, which has the reload. After another error it does so once `durability.hasUnsavedEdits` is false. Until then an export or a book check is refused with the
  same error, since both read the folder.
- *Closing* is the session's and waits for the edits submitted before (see [What is shown and what is safe](#what-is-shown-and-what-is-safe)). The queue has nothing to be called for it.
- *Saving* stays the session's. `saveNow` includes every edit submitted before, for an export or a book check.

`EditingTests` replays the edits of the native panels from the golden cases through all layers: the first few of each kind, and all
with `IMAGEFLOW_EDITING_REPLAY=all`, as the nightly run does. How long an edit takes on a real book, of which `<cases>` were made as [above](#the-rules-are-written-twice):

```sh
IMAGEFLOW_REAL_BOOK=<book> IMAGEFLOW_EDITING_MEASURE=<cases>/edits/<name> swift test --package-path mac -c release -Xswiftc -enable-testing --filter EditingMeasurements
```

`EditingStress` lets edits, another program, listeners that come and go, and closing meet in any order, for as many rounds as it is told:

```sh
IMAGEFLOW_EDITING_STRESS=3000 swift test --package-path mac --filter EditingStress
```

## The agent contract

`Sources/Agents` (`ImageFlowAgents`) is the interface agents call over MCP. [Agent access](#agent-access) serves it. It needs Foundation and the document core only.

`src/mcp-contract.ts` and `src/mcp-results.ts` stay the one place the tools are written. `npm run generate:mcp-contract` writes from them:

- `Resources/mcp-catalog.json`: the instructions and the tool list, whole. Written compactly in the order of its keys, `tools` is byte for byte what the
  Electron app answers to `tools/list`.
- `Resources/mcp-rules.json`: the schemas of the arguments as the Swift check reads them.
- `AgentContract.generated.swift`: the types of every tool's arguments and results. A field a result has beyond its schema goes into `more`. The commands
  of a batch stay JSON, which is what the document core reads.

`npm run build`, `mac/build.sh` and `tests/mac-agent-contract.test.ts` fail while one of them is out of date.

`AgentContract.call` takes a tool's name and arguments and returns an `AgentCall`, or throws an `ArgumentError` with the message
`parseMcpArguments` gives. The MCP Swift SDK does not check arguments. The order of the checks and their words are Zod's; an update of `zod`
can change them. Rules that are functions in TypeScript are written again in `WrittenRule.swift`. The generator knows them by
their message and refuses one it does not know.

After changing the contract:

```sh
npm run generate:mcp-contract
node mac/test.mjs AgentsTests
```

## Agent access

Without `--document-service`, **Settings… → Agents** lets agents on this Mac use the open books. `list_books`, `get_authoring_context`, `inspect_book`, `check_book`, `rebuild_dependencies`, `apply_book_changes`,
`import_sources`, `rename_source`, `list_book_checkpoints`, `resolve_sync_conflicts` and the three of the template library are there, which is all of the contract. With `--document-service` the app does not listen, and the helper answers `CONNECTION_UNAVAILABLE`. Agents start a program of their own, which forwards their calls to the app:

```
agent ── MCP over stdio ── Contents/Helpers/imageflow-mcp ── private Unix socket ── the app (AgentListener) ── AgentAccess
```

- `AgentHelper` is the helper, a SwiftPM package of its own, so that the MCP Swift SDK and what it depends on stay out of the app. `Package.swift` names the
  SDK's exact version, `Package.resolved` those of the others; `mac/build.sh` builds with these, and puts the licences into `Resources/licenses`. Of the packages it resolves, swift-log, swift-system, swift-crypto (Apple's CryptoKit here) and Yams with libyaml are linked, and swift-nio, swift-atomics, swift-collections and swift-asn1 are not. It answers `initialize`,
  `tools/list` and the skills by itself, also while the app is closed, and connects for each call.
- `Sources/AgentLink` (`ImageFlowAgentLink`) is both ends of the connection, without AppKit. The connection file and the messages are those of `desktop/mcp-connection.ts`:
  bridges of the Electron app reach this app too, and the helper that one. Once connected, the helper serves the tools as the app describes them, and
  tells its agent when they differ from its own.
- `AgentAccess` in the app has the switch and answers the tools. The switch is kept in `native-settings.json`, apart from the Electron app's, in the folder that `--user-data`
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
  `.applyBeside` in [The edit queue](#the-edit-queue).
- *Cancelling* counts until `EditTerms.mayCommit`, which nothing separates from the commit. After it the change is saved, recorded and its answer kept, whether or not anybody waits.
- *The answer comes when the change is on disk.* One that cannot be saved stays in the open book and is answered with `SAVE_RECOVERY_REQUIRED`; the same request again tries to save, and changes nothing.
  If the user has meanwhile taken the version from disk, the change was never made: the request counts as new, and as it names the revision from before, it is normally answered with `REVISION_CONFLICT`.
  Undo brings the change back, and then the request counts as made again.
- *The template* of a book has to load, as for any edit. `dryRun` plans by the same rules, also beside an open editor. It is bounded as a change is:
  the rules wait 20 s for a template that does not answer, and the call tries again until its 30 s are over, so after about 40 s at most it is answered with `EDIT_IN_PROGRESS`.

`import_sources` and `rename_source` (`SourceWrites.swift`) go the same way: `AgentBook.commit` asks a request (`BookWrite`) for its edit, and for how to take back what it prepared if the edit is not made. Both concern the
whole book, so any open editor refuses them.

- *An import* takes files from the book's `inbox/`, looks at them as an import by the user does (see [Files, and originals that were moved](#files-and-originals-that-were-moved)), and always copies them. It is one step of Undo, "Import assets"; the history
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
- Topics and examples are those of the skill in `Resources/skills`. `Resources/agents/mcp-context.json` has the guide, the capabilities and the list of topics; `scripts/generate-mcp-contract.mjs` writes it from `src/authoring-context.ts`.

**A check** (`check_book`, the `elements` view, and the layout in other answers) draws books in hidden pages of their own, beside the window and without a trace in it:

- *What to draw, and what to say of it, is the Electron app's own code.* `mac/service/agent-checks.ts` puts together its modules for checks, fixtures and diagnostics; `mac/service/build.mjs` bundles them without anything of Node, and
  `CheckScript` runs that in JavaScriptCore, a new engine for each check. No template code is in there: it runs in the hidden pages, as always. The script asks for one drawing after the other (`BookCheck`).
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

`node mac/test.mjs AgentToolsTests` has calls with their recorded answers.

**Old registrations** start `ImageFlow …/mcp-bridge.cjs --connection FILE` with `ELECTRON_RUN_AS_NODE=1`. `HelperLaunch`, first of all in `main.swift`, makes
exactly that the helper beside the running executable. It uses no other path of the command line, and everything else starts the app as usual.

```sh
swift test --package-path mac --filter AgentLinkTests
swift test --package-path mac/AgentHelper    # fetches the SDK; CI does not run it
node mac/checks/agents.mjs                   # the built app, its helper and a real MCP client
node mac/checks/sync.mjs                     # two processes of the built app that sync through a folder
```

## How the pieces work together

`src/service-protocol.ts` is the one place the messages between the app and the service are written: requests with their
own IDs, responses, events and cancel, one JSON object per line. The service validates what it receives and what it
answers. The Swift types come from it (`npm run generate:protocol`, part of `npm run build`); raise `protocolVersion`
when a message changes in a way an older build would not understand.

1. The app starts the document service, agrees on the protocol version (`hello`) and sends `openBook`. The service loads
   the book, reads its template and replies with the book's handle, the editor URL, a render URL per sheet and the sidebar
   state.
   The render URLs answer only with the book's session cookie, named in the same reply: cookies are scoped by host, not by
   port, so each server has a name of its own.
2. Previews come from those render URLs, two at a time in hidden pages: visible sheets first, then the
   selected one, then outwards. Sheets that still draw pictures are rendered again in pages of their own. Cached previews from an earlier launch show at once.
3. Selecting a sheet places the editor over it. Leaving it asks the service to finish and save, captures the live
   sheet as its new preview, and opens the next sheet. Only the latest selection opens.
4. A sidebar edit waits for the live sheet to finish, runs in the service with the editor's own `spreadOrder`,
   `canSwapPagesOf` and `swapPages`, slides the sheets to their new places, and renders again only the spreads whose
   output can have changed.

Every replacement preview is decoded before it is installed, so neither the canvas nor the sidebar flashes a
placeholder.

## Menus, Settings and logs

- **The menus** are `MainMenu.swift`, in AppKit. Those of Book act on the selected spread whatever has the keys; Delete acts on a thumbnail that has them. Pages on the web are opened with `Outside`, which only notes them in a check. A shortcut of the Electron app that
  macOS uses otherwise has the one of macOS: the Inspector is ⌥⌘I.
- **Settings** is an AppKit window with toolbar tabs (`SettingsWindow.swift`) around SwiftUI panes of `ImageFlowUI` (`SettingsPaneView`, `AppSettingsState`): General, Sources, Sync and Agents. If there is no `native-settings.json`,
  what is in the Electron app's `settings.json` is taken over once (`NativeSettings.takeOverElectronSettings`), but not S3 storage and the update channel, which this app does not have, nor sync while the Electron app still waits for an answer which books sync (`syncBooksUnchosen`).
  A damaged `native-settings.json` is kept beside the new one as `native-settings.damaged-<date>.json`, one that cannot be read is not written over, and `app.log` says so.
  `mac/run.mjs` gives a run settings of its own (`--settings DIR`), but with `--edit`: otherwise a try-out would use up the takeover.
- **Other apps** (the plugin folder of Lightroom Classic, the settings of Claude Code, Codex and Antigravity) are only reached through `OtherApps`, whose home a check replaces with `IMAGEFLOW_TEST_HOME`. ImageFlow is added by the app's own program where it has one (`AgentApps`).
- **Assets → Copy Imported Files into Book** is the book's own setting (`set_import_mode`, a command without a TypeScript counterpart).
- **The Dock** shows one share of all that is counted: originals prepared for an export, files being copied into a book, and downloads (`CombinedProgress`, drawn by `DockProgress`).
- **`app.log` and `sync.log`** are in `~/Library/Logs/ImageFlow`, the files the Electron app writes, too: starting and quitting step by step and what failed; how each sync ended. Help → Show Sync Log shows the latter in the Finder.

`checks/menus.mjs` and `checks/settings.mjs` hold this.

## Interaction notes

- The sidebar is 180–340 pt wide and the Inspector 240–360 pt, with at least 400 pt between them for the canvas.
  ⌃⌘S toggles the sidebar and ⌥⌘I the Inspector, each at the width it had; dragging an edge well past the minimum
  hides it too. ⌘1 focuses the sidebar. The rail of either (88 pt, pictures alone) is chosen in the View menu or by a
  long press of its button in the toolbar, never by dragging.
- A control of the sidebar, the Inspector or the edit bar keeps what is being entered (`SettingState`), whatever the
  book gets meanwhile: a text is committed on Return or as its field loses the focus, a slider as it is let go of, a
  colour and a date once the user pauses.
- The sidebar reaches from the top of the window to its bottom. The toolbar and the status bar go across the rest, above and below the canvas and the Inspector. ⌥⌘3 or the button at the left
  end of the status bar shows and hides the assets; its right click has the panel's modes.
- ⌘− and ⌘+ zoom the book, the middle segment returns to fit, ⌘0 does the same. The status bar reports the service's
  state, spins while previews render or an edit runs, and names the selected spread.
- Keyboard: arrows, Home/End and Page Up/Down select; ⌥⌘↑/↓ move; ⌥⌘←/→ or ⌥⌘S swap; ⌘Z/⇧⌘Z undo and redo.
- While dragging over its own spread, the drag image shrinks to the grabbed page. `NSTableView` never validates a
  drop over the dragged row, so a swap is applied when the drag ends over the other half.
- The list autoscrolls only within 28 pt of its edges, never while the pointer is over the dragged spread, and only
  after 0.35 s. (`NSTableView`'s own drop autoscroll moved the list during a swap, so the table is not a drop
  destination; its scroll view is.)
- Reorders slide for 0.3 s in the list and on the canvas; Reduce Motion turns that off.
