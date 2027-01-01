# Native Mac app

A native AppKit shell for ImageFlow, built on the findings of the #519 spikes (PR #528). AppKit owns the window,
the book canvas, the thumbnail sidebar and every gesture; the sheet that is edited is a small React page (`web/sheet-editor.tsx`) in an embedded browser placed over
the selected sheet, and Swift owns the book.

After `npm run build`, `node mac/run.mjs` opens the app with a disposable copy of the starter book. `node mac/run.mjs --book PATH`
tries a copy of an existing book (the original stays untouched), and `node mac/run.mjs --edit PATH` edits the book
where it is (see [Editing a book in place](#editing-a-book-in-place)). The native shell includes an asset strip,
sidebar, layout picker and parameter inspector. The strip imports photos, Markdown texts and other files — copied into
the book or linked to their originals, from its Import… panel, a Finder drop (Option links where the book copies) or
Apple Photos and Lightroom Classic — and repairs missing linked originals (Retry, Locate…, Locate Folder…). It follows
changes made to the book outside the app (see [Changes from outside](#changes-from-outside)). Books are documents of the app, which
needs no Node for them (see [Books as documents](#books-as-documents) and [Pages of an open book](#pages-of-an-open-book)).

Where this page or a comment names a file in `desktop/`, it is one of the Electron app, on the branch [`maintenance/1.1`](https://github.com/wirhabenzeit/imageflow/tree/maintenance/1.1), whose rules this app took over.

```sh
npm run build        # the type checks, also of the pages the app embeds
npm run start:mac    # builds and opens the app with a copy of the starter book
npm run test:pr            # what a pull request needs: the Swift tests and the app compiled; posts the result
npm run test:mac:quick     # builds the app and runs the sandbox check on it
npm run test:mac           # all Swift tests and all checks of the app
npm run test:mac:unit      # all tests of the Swift package, about a minute once they are built; `npm run test:mac:unit -- -only-testing:SyncTests` those of one target
npm run test:mac:headless  # the same with nothing left out, some three minutes; also nightly in CI
npm run test:mac:app       # the tests in the running app, some three minutes; `npm run test:mac:app -- -only-testing:ImageFlowAppTests/SyncAppTests` those of one class
```

Xcode runs all of these by the two test plans (Cmd+U runs the first), several classes at once: a class is the unit, so one long test holds up only its own. `swift test --package-path mac` runs the tests of the package one after the other, which takes several times as long.
They replay the golden cases of each kind once, skip disk images and long timeouts, and do not wait for the disk after each file that is saved (`DiskFlush`).
`IMAGEFLOW_FULL_TESTS=1` leaves nothing out, as `test:mac:headless` does each night; `xcodebuild` hands it to the tests as `TEST_RUNNER_IMAGEFLOW_FULL_TESTS=1`. Set it after a change of the rules, their fixtures or how a book is saved. A new test target has to be added to `ImageFlow.xctestplan` and to the scheme (a unit test compares both with `Package.swift`).

The app needs macOS 15. Its first build downloads the CEF binary distribution into `.build/cef` and verifies its checksum, and fetches the packages of the [agents' helper](#agent-access) at their exact versions.

GitHub's hosted Macs, which build the releases, have an older compiler than Xcode 27: Swift 6.3.3, of Xcode 26.6. They compile the modules, the tests and the app for a version commit or by hand (`packaged.yml`), each night, and in every release, but pull requests are tested with the Swift of your Mac (`npm run test:pr`, [Before a pull request](../docs/development/testing.md#before-a-pull-request-the-tests-on-a-mac)). So what only the older one refuses shows late. To build the app with it on a Mac
that has both, without `xcode-select` and in a worktree of its own, so that the two builds do not mix, after `npm ci && npm run build` (`SDKROOT`, since without it `clang++` can take the SDK of the Command Line Tools):

```sh
export DEVELOPER_DIR="/path/to/Xcode_26.6.app/Contents/Developer"
SDKROOT="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" bash mac/build.sh   # the tests: npm run test:mac:unit
```

### Checks

In-process tests of the running app live in `mac/Tests/AppTests` (`ImageFlowAppTests`, run via Xcode's `ImageFlowApp` test plan or `npm run test:mac:app`). Xcode shares the classes among up to four copies of the app, and each keeps its settings, books, caches and log in
`.build/xcode/app-tests/<process>` (`TestFolder.swift`). So a test must not use what the copies share: a fixed path outside its folder, or the clipboard for longer than a moment. Nothing takes `/tmp/imageflow-checks.lock` for them: do not run them beside `mac/checks/run.mjs`.

Most of their time goes into drawing previews. So a test gets a copy of the starter book with small photos and only the sheets its class names (`AppTestCase.sheets`; all 17 only where their number matters), and previews of half the size (`IMAGEFLOW_PREVIEW_WIDTH`). Wait for a state (`wait(for:)`), not for a time, and set the app's own delays low where a test is about what comes after them (`SyncAppTests.timing`).

`node mac/checks/run.mjs` runs the remaining external black-box checks in `mac/checks` (`no-node`, `sandbox`, `upgrade`, `release`) that inspect external processes, OS sandboxing, Sparkle self-replacement or the hardened release build. The app stays in the background meanwhile:
it has no icon in the Dock, never takes the keyboard, and its windows lie behind those of all other apps (`QuietChecks.swift`). `IMAGEFLOW_VISIBLE=1` shows it, one check at a time. A locked screen is no hindrance. A display that sleeps slows wheel-animation assertions (`caffeinate -du` wakes it and keeps it awake).

A check that fails is run once more by itself. One that then passes is listed as `UNSTEADY`: the check needs work, or is to go. No check may take longer than five minutes.

- **What a check is for:** what only an external process or the running app can show, such as windows, Chromium, OS sandboxing, Sparkle updates, quitting and other programs. Rules of the book, its files, sync and the state of a view belong in the Swift package tests; in-app UI, editor, asset, sync and agent flows belong in `ImageFlowAppTests`.
- **No new test compares with the Electron app or runs its code.** What still has to be true of 1.0 is that its books and settings open here. The golden cases were recorded from the TypeScript rules and stay as cases of the book rules.
- **What does not belong in a check:** each case of a rule (one edit of a kind is enough to see that edits arrive), and limits on how long something takes.
- **A change of the app's window or its views** is not tested by the Swift package tests alone: run `ImageFlowAppTests` (`npm run test:mac:app`) before it is merged.

### Release builds

`mac/build.sh --release` builds `.build/mac-release/ImageFlow.app`: ImageFlow's own bundle ID, versions, icons and documents, and none of what is only for checks (`CheckMode.swift`; `#if !IMAGEFLOW_RELEASE` around whole files such as
`DocumentTestControl.swift`). `mac/sign.mjs` signs it and `mac/release.mjs` packages it. `mac/checks/release.mjs` launches copies of it with the hardened runtime. Never launch the build itself in the account where you use ImageFlow: it opens
that app's books and settings. See [Releasing the native Mac app](../docs/development/native-release.md).

**What only checks may do** asks `CheckMode`, not the environment, so that a release build cannot be told to do it.

### Updates

Sparkle looks for updates and installs them in release builds, from one signed appcast for each channel (`mac/appcast.mjs`). `Sources/Updates`, a module without AppKit that the iPad does not get, says when it may: not while the import of the
Electron app's data runs, and after one that failed only a release that repeats it. It also looks into the archive before it is offered (`ArchiveCheck`). `Sources/App/SparkleUpdater.swift` is what Sparkle talks to and shows none of its
windows; the state is `UpdatesState` in `Sources/UI`, shown in Settings and by `UpdateNoticeView`. A development build looks for nothing. `mac/checks/upgrade.mjs` updates a throwaway app with the real Sparkle.
More in [Releasing the native Mac app](../docs/development/native-release.md#updates).

### Xcode

`mac/ImageFlow.xcodeproj` is the build of the app: Xcode 27 builds, runs, debugs and profiles it from there, and `mac/build.sh` runs the same project with `xcodebuild` (Profile for the development build, Release for `--release`) into `.build/xcode` and copies the app to `.build/mac` or `.build/mac-release`. It also builds with the hosted runner's Xcode 26.6. Run `npm ci` first. The app's target has
`Sources/App` and `Sources/Editor` as folders, so a new file there needs no change of the
project; `ImageFlowCEFHelper` builds Chromium's helper binary, `ImageFlowThumbnail` (`Sources/ThumbnailExtension`) builds the sandboxed Quick Look thumbnail extension embedded in `Contents/PlugIns/`, and everything else the app uses comes from `Package.swift`, as its product `ImageFlowModules`. All of it, the app included, is in Swift 6 language mode. What the bundle has beside the program is put there by `mac/bundle.sh`, in two script phases, and `mac/Info.plist` is the property list. The product is not signed (`mac/sign.mjs`). Its **Release** configuration is
the app as users get it, with the ID of the Electron app: do not build it in Xcode on a Mac where ImageFlow is used, as Xcode registers what it builds as an app for `.imageflow` books. `mac/build.sh` takes that registration back after each build. Only `mac/build.sh --release` makes the build that is shipped: it also sets `IMAGEFLOW_RELEASE` for the package's modules, which Xcode's own Release and Archive do not, so those contain the fake Photos library of the checks (unreachable, as a release reads none of the checks' variables, but there). **Profile**, which Product → Profile
uses, is an optimized development build.

Product → Test (Cmd+U) of the `ImageFlow` scheme runs the unit tests of the package, those of `swift test --package-path mac`, by the test plan `ImageFlow.xctestplan`. The tests that need the running app as their host have a plan of their own, `ImageFlowApp.xctestplan`.

The app needs no browser outside it: template code runs in its own (see [Template code](#template-code)).

## Template code

A book's `template.js` is code from whoever made the book. The app itself, which has the file system and the network, never
evaluates it: what runs it is a page in a renderer process in Chromium's sandbox. For what the template declares
([The template of an open book](#the-template-of-an-open-book)), the Book check, the PDF export and all previews that is a hidden page, `checks/no-node.mjs`
holds that every process the app starts is its own or macOS's.

A hidden page (`Sources/Editor/CEF/CEFHiddenPages.swift`, `HiddenPage.inc`) is a windowless browser in a request context of its own, held in memory, whose
renderer can be ended alone. The app answers each of its requests from the built editor app and the one book, runs its own script in the page within a deadline and
size limit, and refuses navigation, popups, downloads, dialogs, permissions and printing (but for an export's page). `checks/sandbox.mjs` tries
to get out of one.

Each sheet preview and each batch of the layout picker's tiles is
a render in a hidden page too (`Sources/Editor/CEF/CEFPreviewRenderer.swift`), with the network rule of
the check and export. Two pages draw sheets side by side, each navigated from one to the next, and a third draws the tiles.
Their requests are answered off the main thread (`PreviewSource.answer`). The pictures are sRGB,
whatever the display's colour profile. A sheet is ready before the pictures its
template draws itself (`<RenderedImage>`, a map from network tiles, say): its preview shows without them at first, and
is rendered again, waiting for them, in two more hidden pages. These start once every visible sheet
has a preview, so they delay none of them, and take visible sheets first: a map that is looked at does not wait for the
rest of the book. While pictures of the book arrive (Lightroom, Photos) the sheets are drawn again: out of view, those
without any preview come before those with an older one. Only a preview with all its pictures is kept for the next launch.

`PreviewCache` keeps them under the content of the whole book. So whenever a pass has ended, the previews of all sheets are kept as those of the book as it is then,
also of the sheets the last edit did not change (`keepPreviews`): the next launch draws nothing. Where the book is another one than the previews are of (it was
changed outside the app, or the app ended before the pass did), the launch shows the newest preview it has of each spread at once, and draws them all again.
The app logs when each step of the launch was done (`Launch: … at … ms`, `LaunchClock`) and what each preview took.

The picture taken of a sheet as it leaves the live editor follows the same rule: the app asks the sheet's frame whether its
pictures are drawn (`sheet-pictures`), and one that lacks some is shown for now, while the sheet waits for those pages.

The live editor runs the template too:

- CEF always runs with Chromium's sandbox on. The app does not start when launched with one of Chromium's own
  switches that would run template code outside it (`--no-sandbox`, `--single-process` and the like). The helpers enter it through the framework's
  `libcef_sandbox.dylib` (`Sources/Editor/CEF/Helper.mm`), and a renderer that was given no sandbox to enter exits.
  Without that library the app says so and does not start.
- `Sources/AppSupport/NavigationRule.swift` decides every navigation: the page loads only the URL the
  app sent it to, and a frame only a render view of the book or an empty document. No popups, new windows or downloads.

The frames of the live editor that run the template (the live sheet, the inline text, the element editor) have a
renderer process of their own, so a layout that computes for seconds does not hold up the editor page. The answers of `https://render`
carry `Origin-Agent-Cluster: ?1`, which parts the processes and leaves cookies and `SameSite` as they were.
The frames still share that one process, so a slow live sheet does hold up the inline text and an element editor.
Known limit: a `<select>` in an inline element
editor that is shown scaled opens its list too far below its field and unscaled; choosing from it works. What Chromium tells input methods of such a frame differs,
which `Sources/Editor/CEF/SurfaceText.inc` makes up for (the size of composed characters, and the text after a
composition).

The app also decides every request of the editor browser itself, those of workers and redirects included (`EditorRequestRule`, asked by `IFMakeResourceFilter` in
`Guard.inc`): it lets through what the app serves, and the [sites the template may reach](#sites-a-template-may-reach). The content security
policy of the pages says the same, but does not reach everything.

CEF asks that filter only about what a page or its own workers load. So each editor browser has a request context of its own, in memory (`Sources/Editor/CEF/EditorContext.inc`), which stops the rest:

- Requests that belong to no page, as those of service and shared workers, are cancelled, in every book.
- Sockets, preconnects, WebTransport and WebRTC over TCP go through a proxy that is not there, but to the `https` sites the template may reach (`HiddenPageProxy`, as in
  hidden pages). It follows the list while the editor is open. A template may not use WebSockets, also not to its declared sites: a policy that names an `https:` site allows no `wss:`.
- Chromium looks up no name and connects to nothing ahead of time (`net.network_prediction_options`), and WebRTC sends no UDP past the proxy (`webrtc.ip_handling_policy`). Both hold in every book.

A browser is created once its context is ready, so an editor may be closed before Chromium was asked for one. Cookies and `localStorage` of an editor are its own and end with it.
What stays open: on a Mac with a proxy of its own the
rules are a PAC script, which knows hosts but neither ports nor schemes, and Chromium never sends connections to this Mac itself through a proxy then.

#### What Chromium asks for itself

Chromium also contacts Google of its own accord: for updates of its components, the time, what a form's fields mean (it sends hashes of them) and whether its AI features may be shown.
It also starts its notification services on every launch, so that macOS asks the user to allow notifications of the app and of its Alerts helper; the app shows none, and `SystemNotifications` is off for that.
None of what it asks for passes the rules above, as it belongs to no page. `Sources/Editor/CEF/Outside.inc` stops it twice, for the editor and hidden pages alike:

- **At its source**: each such feature is switched off, by a command line switch, a feature name or a default preference.
- **At the network**: the global request context goes through the proxy that is not there, so what a later Chromium adds goes nowhere either. Chromium asks for the time before CEF lets
  the app set a proxy, so the same preference is written into the profile, a new temporary folder, before CEF starts. If the proxy cannot be set, the app creates no page at all.

The contexts of the pages have their own proxy rules, so the sites the user trusts are still reached. Chromium's net log of a session may still name `2001:4860:4860::8888`: Chromium asks the system for a route there to see whether there is IPv6, and sends nothing.

`checks/sandbox.mjs` fails if the app loses the sandbox or one of those refusals. The content security policy comes with
scripts too, as a worker goes by the policy of its own script (the app's scripts have the one without sites); the frames name `worker-src`, and a service worker's script is refused.

### Sites a template may reach

A template declares the sites it loads maps or data from (`network`, ADR 0006), and the app decides which of them it reaches. Trust belongs to the book, as in Electron:
a trusted one is never asked about again, also not after its template changed.

- **`TemplateGate`** (`Sources/Book/TemplateTrust.swift`, tested without the app) decides from three things: what the template declares, the hash of its files, and the book's record. A trusted book reaches every declared site; a site that is new to it is
  recorded, and the status bar says "This book’s template now also loads maps or data from …", unless no site was recorded before. A template of ImageFlow's own (`Resources/own-templates.json`, written by `build.sh`) reaches its sites without a
  question, but only while it is that template: its book is not trusted for it, and nothing is recorded. Once it is edited the book is asked like any other (Electron's `updateNetwork` keeps the sites). Any other book reaches none, and is asked. While
  the declarations cannot be read, a book reaches nothing, trusted or not.
- **`BookSites`** (`Sources/OpenBook/`) looks at the opening and whenever the template or what it declares changed, asks with the sheet of `BookTrust.swift`, and writes the answer. The book opens and is drawn without waiting for it. After Not Now the
  book asks again when its template or its sites change, and when it is opened again; nothing is written.
- **The record** is `approvals.json` in the app's own [state of the book](#books-as-documents), which has the linked originals of a book from 1.1 too: `trust:book` for the book, and `network:<site>` for each site with the hash of the template that asked. Any of
  these makes a book trusted, as in Electron. The form is Electron's, whose record of a book is copied there when the book is opened here for the first time; a downloaded book has `trust:book` from the start. Electron's own store is only read,
  so what is trusted here afterwards is not known there. A record that cannot be read trusts nothing, and is left as it is. If the answer cannot be written (a read-only book), it holds until the book is closed.
- **Where it is held.** `ReachableSites` is the one list. The request filter of the editor browser reads it for each request, and so does that of a hidden page (previews, layout tiles, Book check, export) for the sites it was made with, so both hold it even if the
  content security policy does not. What the filter is not asked about [goes by the same list](#template-code). The page in which the declarations are read has no network at all. The template is compiled in either case: the compiler runs none of its code.
- Other sites are a reason to draw every sheet again, though the book is the same.
- **Trust given ahead.** A book that is made from a template whose sites the user has allowed in [the library](#the-template-library), or from one of ImageFlow's own, is trusted from the start: `NewBook` writes the record into the book's state.
- **Book → Template → Stop Trusting This Book’s Template…** empties `ReachableSites` first, so that no page starts another request, not even a hidden one that Chromium has yet to end; what was sent before is not
  called back, and may still arrive. Then it takes the record back (`BookSession.stopTrustingTemplate`), and ends an export or a Book check that runs, also one of an agent, as its hidden page was made with the sites; a check that the user had asked for is made again. An untrusted book never syncs, so its sync ends on this Mac (`SyncScheduler.endHere`), also without a storage or with one that is out of reach. The question comes again when the book is opened again, or when its template or its sites change.
- Not done: a declined question is not asked again when an element editor opens.

## Template panel surfaces (ADR 0016)

What this app cannot draw is `picker-components`. The app says so in the data of a book (`PageBook`), which render frames, the template's
`capabilities` and the Book check read.

- The native Inspector draws a layout family's `choice` or `choices` and never mounts its `picker.component`. A
  component-only picker shows nothing, and the Book check warns of every component picker
  (`declaration-host-picker`). A template that lists `picker-components` in `requires` is refused as one that
  requires controls this app does not draw, without advice to update.
- `panel-editors` is present: an element's or a document's custom editor opens in the [live sheet](#the-live-sheet), over the sheet
  (or on the page, for `presentation: 'inline'`), from a click on its element or marked node. Neither needs that node
  to be drawn: every document editor has a row under the sidebar's Book settings, which opens it as a dialog on the
  selected sheet (one with a layout), and an element's On this spread row opens its editor. As in the Electron app,
  the document parameters an editor owns get no control of their own.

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
| **Shown** | The live sheet and its editing, the previews, the layout picker, the presentation | |
| **Decided, or leaves the app** | | What a template declares, the Book check, PDFs, agents' checks and pictures |

A line can therefore break elsewhere in a PDF than in the window. The Book check goes by the PDF.

- `WebKitEngine` (`Sources/Editor/WebKit`) is the `EditorEngine` of this mode. It has a `CEFEngine` for the right column, so Chromium still starts and its memory is not all saved.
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
  together they need no private API ([`spikes/webkit-isolation`](../spikes/webkit-isolation)). Messages from such a page come from the origin `null`: who listens goes by `event.source`.
- **Hidden pages** are in a window that is never on the screen and says that it is (`Backstage`): WebKit gives a page that nobody can see no `requestAnimationFrame`, and a map would never be done.
  Whoever shows the book makes the stage and hands it over (`WebHiddenPages(on: WebStage())`; on an iPad `WebStage(behind:)` with a view of the scene): two scenes share none, and nothing is static.
- **Keys and menus:** a frame of another origin gets the keys only from the app, so the field of a text asks for them (`WebEditorPage.focusField`). A right click goes to the frame that draws the sheet although it
  takes no clicks; the page gets it back. A drag that the app takes over is ended with `pointercancel` (`EditorEngine.endDrag`), as WebKit goes by the button of the mouse itself.
- **Animation frames:** WebKit gives a frame of another origin only 30 a second until the user has done something in it, and the frame that draws a sheet takes no clicks. The sheet waits for four frames before
  it says that it is drawn, so another sheet came after 133 ms where Chromium takes 67. A script that the app runs in a frame counts as the user's doing: `WebEditorPage.lively` runs an empty one in each frame as it
  gets a document. The template's page is then one the user "has been active" in, and may do no more for it: a new window, the file panel and moving the top page stay refused. WebKit does not promise the frames
  ([`spikes/ipad-webkit`](../spikes/ipad-webkit#what-closes-the-difference-in-showing)).
- The previews are kept apart from Chromium's (`PreviewCache` goes by the engine's name).

`WebPagesTests` tries the ways out of a page against a listener on this Mac, and the zoom, clicks, typing and undo of a sheet. `ImageFlowAppTests` run with Chromium; those of `SurfaceInputAndPopupsAppTests` are about its surface alone.

## The live sheet

The sheet that is edited is a page of its own, `https://editor/`: `web/sheet-editor.tsx` with the modules of `web/sheet/`. It draws that one sheet and the editors that open on it. The app draws everything around it: the other sheets as previews,
the panels, the edit bar, the guides and the outline of what is edited. It lays the page out at the size of the sheet.

- **The sheet** is drawn by the frame that the Electron app has too (`src/LiveSheetFrame.tsx`), and so are the editors of a crop, a text, a caption, an element and a document (`src/CropEditor.tsx`,
  `src/InlineTextEditor.tsx`, `src/EditPopover.tsx`, `src/ElementEditor.tsx`). The rest of the Electron window (`src/App.tsx`) is not part of the page.
- **The book and its template** are read at addresses of the page (`/__imageflow/project`, `/__imageflow/template`, `EditorPage`); each later change comes as a message, and the page shows its book with that change
  (`host.ts`, `hostEdits.ts`). The cover that the format completes the book to is a sheet like any other, always with a layout: the app lists a cover only if the format has a layout for one.
- **A press** is worked out from where the boxes of the drawn sheet are (`geometry.ts`), and does something only while what is drawn is the book as it is (`data-ready`). A click opens the editor of what it is on (`useEditors.ts`), a double click on a
  text shows it in Quick Look, and a drag moves what is in a box to another box or into a photo set (`useMove.ts`, `moves.ts`).
- **What the app asks** the page for, such as another sheet, a zoom, or to finish what is open, is answered in `lifecycle.ts`; what the page tells without being asked is in `report.ts`.
- **The checks** read the page through `window.__imageflowSheetTest` (`testHook.ts`). Nothing else uses it, and a release build does not have it: `bundle.sh` gives `web/build.mjs` `--release` for one.

`web/build.mjs` builds all pages: the live sheet, and the renderer (`src/main.tsx`), which draws the sheets in their frames, the previews and the print, reads the declarations of a template, and is the page of the [presentation](#the-presentation).
Every build of the app runs it, into the scratch folder of its own target and configuration, and gets exactly what is there. So a development build, a release build and `npm run build` can run at the same time. It compares the sources and its
output by their hashes, and builds nothing while both are as they were, for example after a change of Swift alone. `dist`, which `npm run build` leaves, is in no app: it only shows that the renderer can be built.

## The channel between the page and the app

The page and the app send each other messages (#542). Neither asks the other by a timer: the page tells what
changed when it changes, and the app asks only when it wants something done.

`src/page-protocol.ts` names every message with its shape. TypeScript infers its types from it, and
`npm run generate:protocol` writes the Swift ones (`Sources/Protocol/PageProtocol.generated.swift`; `npm run build`,
`mac/build.sh` and `tests/page-channel.test.ts` fail while that file is out of date). The two ends are `src/page-channel.ts`, installed
in each page by `web/page-base.ts` as its script starts, and `Sources/Protocol/PageChannel.swift`. Electron has
neither.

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

**Who can speak.** Template code runs in frames of another origin (see [Template code](#template-code)).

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

**For edits** there are `requestEdit` and `applyChange` (see [Edits from the page](#edits-from-the-page)). `readBook` is still reserved in `reservedKinds` and
answered with `unknown-kind`.

What the channel does not do, and whoever uses it has to:

- **Requests overlap.** They arrive in order, but the second starts while the first is being answered and can be answered
  before it. For edits there is the [edit queue](#the-edit-queue).
- **An error does not say whether the work was done.** After `timeout`, `page-gone` or `unavailable` the other side may
  have done it, may yet do it, or never got it. An edit has an ID of its own that makes a repetition harmless.
- **Payloads are checked on arrival only, and only by the app.** The crop and text editors publish the state of
  `editBar` as `state: object`: a field renamed there
  compiles, and the app then drops the event with a line in its log. What the page is sent, it takes as it is.

**What still evaluates scripts**: reading the open editor's text out of a page that is being taken down (one script,
which also works on a page that never connected), the capture of the live sheet, the text
under the pointer for input methods, and the test control. **What still looks repeatedly**: the hidden pages of
previews until they are drawn, a preview pass while an edit is under way, and CEF's message pump (at least 30 times a second
while anything happens, 4 times when nothing has for a quarter of a second, `Bridge.mm`).

## Layout

| Path | What it is |
| --- | --- |
| `Sources/SyncConnection` | `ImageFlowSyncConnection`: the one place that chooses iCloud and opens its store. The settings (`ImageFlowSyncSetup`), their views and the agents' tools are without CloudKit. |
| `Sources/UI` | `ImageFlowUI`: the cross-platform SwiftUI views and `@Observable` models shared with a future iPad app (`BookWorkspace`, `BookChromeState`, `StatusBarContentView`, `EmptyBookContentView`, `BookCheckState`/`BookCheckPanelView`, `AssetStripModel` (what the asset strip lists: tab, search, filters, sort, sections), `AssetPhotoTile`/`AssetPhotoTileModel` (a photo of the strip, with its badges and its picture from `AssetThumbnailCache`), `AssetTextCard` and `AssetFileCard` (its texts and files), `AssetTilesModel`/`AssetTilesView` (the row of them: what is in sight, selected and scrolled to, over the places that `AssetTileLayout` works out), `AssetHeaderState`/`AssetHeaderContentView`, `AssetFilterState`/`AssetFilterContentView`, `EditBarDescription`/`EditBarContentView`, `BookTrustSheetView`, `AppSettingsState`/`SettingsPaneView`, `SyncedBooksContentView`, `ConflictSheetContentView`, `SidebarView`, `BookSettings`, `InspectorView`, `LayoutPickerModel`/`LayoutPickerView`, `SpreadContents`, `KeptContents`, `ParameterInspector`, `SelectedPhoto`, `SettingsModel`, `SettingViews`, `PanelMode`, `PanelPreferences`, `PanelSection`), and the logic behind the AppKit views of `ImageFlowMacViews` that needs no AppKit (`SheetLayout`, `SheetDetail`, `SheetPlaces`, `EditBarState`, `EditBarActions`, `PageMarkMemory`, `LayoutPreviewCache`, and how an `AssetState` is made of a book's sources). Compiles for both macOS 26 and iPadOS 18 (`node mac/check-ios.mjs`). |
| `Sources/MacViews/Canvas` | Part of `ImageFlowMacViews` (which also holds `Sidebar`, `Assets` and `Inspector`): `CanvasScrollView` and `SheetDocumentView`: sheets in a column or grid of a native scroll view, with captions, guides and hover outlines, pinch zoom, resizing that keeps the viewport on the same spot, scroll-to-sheet that decodes first, and reorder animation. `SheetImageCache` decodes downsampled previews off the main thread. |
| `Sources/MacViews/Sidebar` | Part of `ImageFlowMacViews`: `ThumbnailSidebar`, which hosts `ImageFlowUI`'s [`SidebarView`](#the-list-of-sheets) and gives it the keys and the menus of AppKit, and `PanelMenu` (`NSMenu` mode builders). |
| `Sources/MacViews/Inspector` | Part of `ImageFlowMacViews`: macOS AppKit host and specialised controls for the Inspector: `InspectorPane` (hosts `ImageFlowUI`'s `InspectorView`) and `EditBarView` (hosts `ImageFlowUI`'s `EditBarContentView`). |
| `Sources/Protocol` | `ImageFlowPageChannel`: `PageChannel`, the app's end of the channel to the editor page, with the Swift types generated from `src/page-protocol.ts`; what a hidden page may do (`HiddenPageRules`); and the Book check's report and the rows its panel lists. |
| `Sources/PhotosFake` | A fake Photos library for tests and checks: `ImageFlowPhotosFake` for the package's tests, and compiled into the app itself, which leaves it out of a release. |
| `Sources/Photos` | `ImageFlowPhotosLibrary`: the Photos library as the app needs it (`PhotosLibraryPort`), through PhotoKit, and drags out of the Photos app (`PhotosDrop`). Compiles for iPadOS too: it is one of the portable modules that `node mac/check-ios.mjs` builds. |
| `Sources/App` | `BookWindowController` is the window of a book: it makes and owns the parts named here and goes between them. What the window shows of the book is in `ImageFlowUI`'s `BookWorkspace` (the sheets, and for each its preview and whether that is out of date; what is requested, live and selected; the modes of the panels), and every part reads it there. `WorkspaceShell` is the window's AppKit frame: two `NSSplitViewController`s (the sidebar at full height; canvas and Inspector above `StatusBarView`) and the `NSToolbar`, with `PanelPreferences`, file drops and live split-resize hooks; `AssetStripController` has the place of the asset strip below the canvas; what the toolbar and the status bar show is `BookChromeState`, which follows its owners ([The bars of the window](#the-bars-of-the-window)); `SidebarController` turns sidebar actions into book edits; `BookEditing+Mac.swift` supplies the Mac compiler, caches and Lightroom hooks for `ImageFlowOpenBook`'s `BookEditing`; `UndoRouting.swift` shares one Undo/Redo target resolver across menus, toolbar and commands; `PreviewCache` keeps previews between launches. Parts of the window's work have classes of their own: `PreviewPipeline` draws the pictures of the sheets that are not live (the previews of the canvas and the sidebar, one pass at a time, and the tiles of the layout picker), `EditorBridge` hands the live editor from sheet to sheet and is the window's side of its page, `BookJobs` exports and checks the book, `CanvasController` says how the canvas shows it, and `AssetOperationsController` does what the asset strip and its menus ask for. `SheetHost` asks a question in a SwiftUI sheet and answers once; `HostedWindow.swift` sets up the windows that hold one SwiftUI view. |
| `Sources/Editor` | `EditorEngine`, which the app asks for its browsers, `CEF`, Chromium, like the Electron app's artwork and print path, and `WebKit`, which shows books with the system's engine when the user turns it on (see [Books shown with WebKit](#books-shown-with-webkit)). |
| `Sources/WebPages` | `ImageFlowWebPages`: the pages of a book in WebKit, for the Mac and an iPad: `WebHiddenPages`, `WebEditorPage`, `WebWall` (what they reach), and the Mac's `WebSheetView`. |
| `Sources/OpenBook` | `ImageFlowOpenBook`: the logic of an open book, without its window and without AppKit: `BookEditing` (queueing edits, undo history, texts, sources and copies), `BookPlacement` (validated spread placement planning and commit), `SwiftPages` (the pages it answers, its check and its print), `TemplatePages`, `BookSites`, `LocalDrawings`, `DocumentPictures`, `TemplateSync`, `TileClock` and `LaunchClock`, with the hidden pages (`HiddenPageHost`). Compiles for iPadOS (`node mac/check-ios.mjs`). |
| `Sources/AppSupport` | `ImageFlowAppSupport`: `NavigationRule`, where the embedded browsers may navigate, and the window's rules without AppKit: `CheckOrder` (when a check is due), `DocumentCoordinator` (the sheets the editor shows), `InlineDrafts` (the page's unsaved texts) and `SheetNames`. |
| `web` | The page of the [live sheet](#the-live-sheet) (`sheet-editor.tsx`, `sheet/`), what the presentation's page gets besides the built renderer (`presentation-bridge.ts`), what both have (`page-base.ts`: the page's end of the channel to the app), and `page-menus.ts`. `web/build.mjs` bundles them, and `bundle.sh` puts all into `Contents/Resources`. |
| `checks` | What drives the built app: see [Checks](#checks). |
| `Sources/Concurrency` | `ImageFlowConcurrency`: an answer that is waited for at most so long (`FirstAnswer`), work done one after the other (`OneByOne`), and a continuation that several callbacks may try (`Once`); see [Threads](#threads). |
| `Sources/Book` | `ImageFlowBook`: the book store in Swift (see [The book store](#the-book-store)). |
| `Sources/Locations` | `ImageFlowLocations`: `FileBookmark`, the only caller of the bookmark and security-scope functions, and `SourceLocations`, the only code that knows where a linked file is (see [Where linked files are](#where-linked-files-are)). |
| `Sources/LegacyImport` | `ImageFlowLegacyImport`: all that reads what the Electron app left on a Mac, and the record of what was imported of it (see [What the Electron app left](#what-the-electron-app-left)). The store asks it through `FormerApp`, and nothing else names that app's data. |
| `Sources/BookDocument` | `ImageFlowBookDocument`: what books as documents need besides AppKit: one opening per folder, the questions on closing and quitting, which commands are offered (see [Books as documents](#books-as-documents)). |
| `Sources/BookCore` | `ImageFlowBookCore`: the document rules in Swift (see [The document core](#the-document-core)). |
| `Sources/BookRules` | `ImageFlowBookRules`: `SwiftBookRules`, the document core as the `BookRules` of the book store. |
| `Sources/TemplateCompiler` | `ImageFlowTemplateCompiler`: a book's template to the bundle its pages run, without Node, and the cache of these bundles(see [Compiling templates in Swift](#compiling-templates-in-swift)). |
| `Sources/BookTemplate` | `ImageFlowBookTemplate`: `BookTemplate`, the compiled template of one open book (see [Compiling templates in Swift](#compiling-templates-in-swift)). |
| `Sources/BookPages` | `ImageFlowBookPages`: what the pages of an open book load, answered by the app, and the finishing of a printed PDF (see [Pages of an open book](#pages-of-an-open-book)). |
| `Sources/Editing` | `ImageFlowEditing`: `EditQueue`, through which every edit of an open book goes (see [The edit queue](#the-edit-queue)). |
| `Sources/Sync` | `ImageFlowSync`: the storage that books sync through and the engine that syncs an open book, in Swift (see [The sync storage](#the-sync-storage) and [The sync engine](#the-sync-engine)). |
| `Sources/SyncSchedule` | `ImageFlowSyncSchedule`: when books sync, what the user can do about it, and how it stands, without any UI (see [When books sync](#when-books-sync)). |
| `Sources/SyncSetup` | `ImageFlowSyncSetup`: what sync is set to and through what it goes, and how a status is said, in the status bar and the menu (see [Sync in the app](#sync-in-the-app)). |
| `Sources/Agents` | `ImageFlowAgents`: the tools agents may call, and which arguments they take (see [The agent contract](#the-agent-contract)). |
| `Sources/AgentTools` | `ImageFlowAgentTools`: what the tools do with an open book, without its window (see [Agent access](#agent-access)). |
| `Sources/AgentLink` | `ImageFlowAgentLink`: the connection between the app and its helper for agents (see [Agent access](#agent-access)). |
| `AgentHelper` | `Contents/Helpers/imageflow-mcp`, the program that agents start, a package of its own with the MCP Swift SDK (see [Agent access](#agent-access)). |
| `Tests` | Swift unit tests of the canvas, caches, navigation rule, book store, documents, edit queue, document core and the open book (`swift test --package-path mac`). |

## Threads

What more than one thread uses is an actor, belongs to the main actor, or is in a `Mutex` that holds it, so that the compiler sees that nobody gets at it otherwise. `@unchecked Sendable` is for what the
compiler cannot know: a type of the system that does not say what it is safe for, a bare pointer, or what belongs to a dispatch queue on which the system calls. A line above it says which of these it is. An
`NSLock` guards only what is not memory, such as a file that is read and then written, or a folder in which a name is taken.

`FirstAnswer` gives up waiting for a question after a time, or when whoever asks is cancelled, but the work it waited for may go on. What has to wait for the end of the work it cancels (`ClosedBooks`), to end a
process (`ProgramRun`), or to tell the other side (`AgentLink`) does so itself. `OneByOne` runs each piece whatever became of the one before; the edits of a book have a queue of their own (`EditQueue`), which
takes them from any thread.

The blocks that the app hands to CEF say in their headers where they are called: `NS_SWIFT_UI_ACTOR` for the main thread, `NS_SWIFT_SENDABLE` for any other.

## Editing a book in place

`node mac/run.mjs --edit PATH` opens a `.imageflow` book where it is, as the Finder and File → Open do; without `--edit` it works on a copy. A book that is open in ImageFlow 1.0
or in another run is refused, and edits are saved into it (see [Books as documents](#books-as-documents)). Only the flag does this, never a variable that was left in the shell.

## Changes from outside

Another editor saving a text, a sync or an agent editing the template or `project.json` changes the open book, in place
and in a disposable copy alike: `BookSession` notices it (see [The book store](#the-book-store)). Linked originals outside the
book are watched where they are (see [Pictures that are files](#pictures-that-are-files)). Photos of Apple Photos and Lightroom Classic are watched through their providers: they
load again when the provider becomes available or reports a change (see [Photos and Lightroom pictures](#photos-and-lightroom-pictures)).

- The live sheet follows every change. An open inline editor keeps its typing; if the field it
  edits changed, or its sheet is gone, it cannot be saved, and leaving it is refused until it is discarded.
- The sidebar, Inspector, asset strip and Undo follow, and only the sheets that are drawn differently have their previews made
  again (`LocalDrawings`). The live editor stays on its sheet, also when the sheet moved; when the sheet is gone,
  the one now in its place opens.
- A load that draws no sheet differently (`redraw` is empty), as when Lightroom connects and has nothing new, changes nothing
  on the screen: the page keeps its drawing and any editor open in it (`web/sheet/hostEdits.ts`).
- A book that does not load (a half-written `project.json`, say) shows why in the status bar and keeps the last good
  sheets; other sheets cannot open until it loads again.
- A template that fails to load, or is still loading, does not keep the window from closing or the app from quitting:
  only a save that fails does. Saved edits answer without the template, with the sheets' last names or their layouts'
  IDs.
- What becomes of an edit that was not saved yet, and of Undo, is said in [Changes from outside, and Undo](#changes-from-outside-and-undo).

## Photos and Lightroom pictures

Pictures that are not files (Apple Photos, Lightroom Classic) are read through their providers and travel to the pages
as files. The app reads the libraries itself, one set for all its windows: see
[Pictures in Swift](#pictures-in-swift).

- **PhotoKit** (`Sources/Photos/`: a small `PhotosLibrary` protocol, `PhotoKitLibrary` for the real one) is a Swift port of the PhotoKit calls
  in `desktop/native/photos.mm`, with the same request options, iCloud download, error codes and facts.
- **Access.** A change of the status has the previews fetched again. A book with Photos pictures asks for access once per run when the status
  is not determined; "Allow Access to Photos…" in the strip's menu asks again, or opens System Settings when the user
  declined. Denied shows the same problem text as the Electron app.
- **Previews** are in the store that the Electron app uses (`<userData>/Cache/proxies`, also for disposable copies). Those a book lacks are fetched in the
  background (status bar: "Loading previews n of m…"), and the sheets that show them are drawn again as they arrive. Retry clears failed requests.
  Pictures whose provider is not ready show a loading state in the strip (`AssetItem.isPending`). While the user is editing
  in the page (an open inline text, crop, element or parameter editor, or a spread being dragged: the page tells the app, event
  `editing`), changes of pictures wait.
- **Import from Photos…** asks for access through the same library (`PhotosLibraries.shared`), so the answer to the
  system prompt counts for all windows, as for the open-time ask.
- **The prompt names ImageFlow only when ImageFlow is the responsible app.** macOS asks the app that started the
  process. `node mac/run.mjs` starts the app as a child of the terminal, so the terminal answers for it: Photos pictures
  then need a terminal that declares Photos use (Ghostty does; Terminal.app does not, and macOS then refuses the request
  or ends the app). `node mac/run.mjs --as-app` starts it through LaunchServices instead (`open -n -W`, with the
  environment passed by `--env` and stdin, stdout and stderr through named pipes), as the Finder would. ImageFlow then
  also answers for the folders it reads: started that way from a checkout on an external volume the book did not load,
  for a reason not yet found. The window checks in `mac/checks/` start the binary directly: they use the fake library.
- **Testing without a library.** The app uses a fake library only with `IMAGEFLOW_TEST_CONTROL=1` and
  `IMAGEFLOW_FAKE_PHOTOS=<fixture>`; the `photos` test-control command changes its status. `IMAGEFLOW_USER_DATA`
  (also only with test control) keeps the previews and the plugin's bridge file out of the real user folder. No automated check reads the real library; the PhotoKit path is tried by hand.

## Pictures in Swift

`Sources/Pictures/` (target `ImageFlowPictures`) follows the pictures of a book in Swift, as the providers of the Electron app do, and makes the editor's renditions, of which the app uses the thumbnails. It knows neither AppKit nor the canvas,
so it builds for iOS too. Tests:
`swift test --package-path mac --filter PicturesTests`.

**In the app** `PictureLibraries` is made at launch and shared by all books. It writes `lightroom-bridge.json`, which the
plugin looks for, and removes it at the end. Each open book has a `DocumentPictures` (`Sources/OpenBook/`): it follows the photos of the book, writes what
is learned through `BookSession.record(pictureFacts:)`, and holds changes back while the user edits in the page. `LocalDrawings` has the
sheets drawn again that show a picture which arrived, and while previews come after 1.5 s, 5 s and then every 10 s. The previews of open books are never evicted; the limit of 1 GB is for the others, and is kept
once a book is open. Opening Lightroom Classic and installing its plugin is `LightroomApp`; the app offers it where Import Selected from Lightroom Classic… finds no plugin.

**Two apps at once**, two runs of this one or this one and Electron. The one started last writes the bridge file. The plugin stays
with the app it is connected to until that ends, and then reads the file again. An app removes only a file of its own. If the one that wrote it last
ends first, the other keeps its connection, but Lightroom, once restarted, does not find it.
Electron evicts previews at its start without knowing which books are open here.

| Part | Replaces |
| --- | --- |
| `PictureProvider`: `PhotosProvider` (over `PhotosSource`, which a library is handed over as), `LightroomProvider` (over `LightroomListener`) | `desktop/source-provider.ts`, `desktop/providers/`, `desktop/lightroom/bridge.ts` and `protocol.ts`, `desktop/place-zones.ts` |
| `PicturePreviewStore`, `PicturePreview` | `desktop/proxy-store.ts`, `compactPreview` |
| `PictureFetch`, `BookPictures` | `desktop/provided-photos.ts`, `desktop/preview-requests.ts` |
| `BookFileSources`, `FileSource`, `PhotoFile` | `desktop/providers/files.ts`, the digests and previews of `desktop/project.ts` |
| `BookMirror` (`Sources/Book`) | `desktop/mirror.ts` |
| `PictureRenditions`, `BookThumbnails` | `desktop/photos.ts` (thumbnails and screen previews), `desktop/rendition-cache.ts` |
| `PictureDetails` | the photos of the asset panel (`src/asset-usage.ts`) |

**What stays as it is**, because users' books and Lightroom's plugin have it: the locators in `photos.json`; the entries of
`assets-meta.json`, fields of a newer version included; the revisions, letter for letter (one that came out differently
would fetch every preview of every book again); the plugin protocol; the preview store
(`<userData>/Cache/proxies/<digest>-preview-v1.(jpg|png)`, 1 GB, least recently used first); and the names and keys of
renditions (512 MB), so thumbnails made by Electron are used. The renditions and the originals for print can be made again, so they are in
`~/Library/Caches/<bundle id>/pictures`, which the system may clear and no backup holds; the release build moves the Electron app's `<userData>/Cache/renditions` and
`Cache/originals` there once (`PictureLibraries.ofApp`). An app that was given `--user-data`, and every check, keeps them in that folder. `Tests/PicturesTests/Fixtures`
holds what the Electron app's own code wrote, and stays as it is.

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

*Import Selected from Lightroom Classic…* and *Import from Photos…* are the app's own (`BookWindowController+LibraryImport.swift`). `PictureLibraries` says which photos are meant
(`selectedInLightroom()` asks the plugin, `named(picked:)` gives the picker's choice its cloud identifiers), and `BookEditing.add` puts them on the list with the command `add_sources`, one step of Undo called "Import assets".
A photo that the book has is not added again. Everything else follows from the changed book: `DocumentPictures` fetches the previews and facts, and the strip shows them. No sheet is drawn again, since none shows the new photo.
What the plugin's own *Send to ImageFlow* sends goes into the book in front. *Refresh from Lightroom Classic* fetches pictures anew; one that was edited there since has the badge “Out of date”.

### Files, and originals that were moved

Files come into a book (`BookEditing+Sources.swift`), from *Import…*, a drop, or a drag out of Photos.

- **Looking comes first** (`FileImport`, after `importIntoProject` of `desktop/project.ts`): photos, Markdown texts and the types the template's file parameters accept; folders with all that is in them, in Finder's
  order. A photo with the bytes of one that the book has is the same; a text or parameter file only as the book's own copy of a file of that name. Every file is read whole before the book changes.
- **Copied or linked** is the book's setting; Option in a drop, or the panel's choice, is the other for these files. A linked one is approved on this Mac before the book refers to it (`BookSession.approve`).
- **Copies** (`BookSession.copyIn`, `BookImport`) are made in a folder of their own in the book and then renamed. A record in the state folder names them until the book on disk lists them, so the next opening after a crash takes away
  what no list names. If the edit is refused they are taken out at once.
- **One command**, `add_sources`, puts all on the lists: one step of Undo. **Undo leaves the copies in the folder**, as the Electron app does, since Redo needs them.
- **Photos dragged out of Photos** arrive as files inside its library, small copies that Photos keeps for itself. The system's drag pasteboard names the photos, and those are linked (`PhotosDrop`). A file from there that the last drag does not name is refused.
- **Locate…** takes the chosen file for the source, whatever its bytes are. **Locate Folder…** looks for everything that is missing: a file at its own path only needs to be approved; any other is found by name and bytes, which are known of photos from their
  facts and of linked texts and parameter files from `mirror/`. Of several matches none is taken, and the message names them. The command is `relocate_sources`, which also takes a relative path, for a new name in the book's folder. **It is no step of Undo**, and Undo of another edit leaves the original where it was found.

**Without being asked** (`SourceSearch.inChosenFolders`, once for a source or folder): originals that are missing are looked for in the folders that were chosen with Locate Folder… before, which `locations.json` has. Only the bytes count there, never the name that the book gives, so no book has this Mac
read a file by naming it. An original on a disk that is not connected (`/Volumes/…`) is away, not missing, and not looked for: a backup of it is not to take its place. A folder with too much in it is forgotten. A linked text or parameter file that got another name in its folder is found by its
file number and the time it was created or, where that is not known, its size and date (`BookFileSources.follow`). Neither is a step of Undo; the status bar says it.

### Where linked files are

A linked source's entry in the book is `{ "linked": { "name": … } }` (ADR 0019). Where the file is on this Mac is in `locations.json` in the book's state folder: by the key of the source (`photo:<id>`) a bookmark, the last
path and, for a parameter file, the types that were allowed; the last eight folders of *Locate Folder…*; and the identifiers that Apple Photos has for its photos on this Mac.

- **Having an entry is the permission.** Only what the user does makes one: an import, *Locate…*, *Locate Folder…*. A source that is found by its bytes in an allowed folder gets one, too.
- **`FileBookmark`** resolves by path first and then by the bookmark, so a file that was renamed or moved on its disk is found, and one that another program replaced where it was is still that file.
- **A book of formats 1 to 7** still has the paths itself. There an entry of `locations.json` comes first, and else the path of the book counts if `approvals.json` allows just that one.
- **`unapproved`** has the paths of a converted book that nobody had approved. They allow nothing, and serve only Locate Folder….
- **`prepared`** marks what was taken over for a conversion until that has happened. Such an entry gives way when the book has another path by then (`SourceLocations.take`, `settle`).
- **`approvals.json`** allows a source of a converted book that has no entry yet, by its key and the name of the file (`SourceLocations.takeGrants`).
- **A damaged file** is read entry by entry, and kept as `locations-damaged-<digest>.json` before a new one is written.
- **Relocating** writes `locations.json`, and changes the book only if the file has another name. A book of formats 1 to 7 is not converted for it.
- A damaged file means that the user is asked again. One of a newer version is never overwritten.
- Duplicate, a Finder copy, a move and a restore treat it as `approvals.json` (`BookClaim`).

### Copy into Book

*Copy into Book…* and *Copy All into Book…* (`BookEditing+Copies.swift`, `BookCopies`, after `collectSources` of `desktop/source-actions.ts`) copy the originals of linked files into the book's folder; photos of Lightroom Classic and Photos are made by their app in full size.

- **It always asks first**. The question, and the answer afterwards, name the texts and files whose original is away: of those the book's own copy (`mirror/`) is taken, which may be older.
- **A text that is written meanwhile** is copied as it is at the end. The photos are copied first, which can take minutes; then the texts are saved in their editors, which take no keys until the book has the copies, and just before the edit each text and file is compared with its copy
  (`BookSession.areCurrent`) and copied anew if it differs.
- **What cannot be read is said first** (`OpenBookPictures.unreachable`, by the rules of the copying itself): instead of the question a sheet (`UnreachableCopiesView`) says how many originals are away and where they are, by library and folder, with a few of the names; *Copy List* puts all of them
  on the pasteboard. *Locate Folder…* looks for them, and *Copy the Other …* goes on to the question with the rest.
- Nothing is made if an original goes away after that. A photo that its library cannot make stays where it is, and the answer names it.
- The copies come into the folder as those of an import do: with the record that a crash is cleaned up by, and then one `relocate_sources`. That is refused, and the copies are taken out, if a source was located or replaced meanwhile.
- **It is no step of Undo**, as in Electron, and the question before it says so. The originals are only read.

### Files the book no longer uses

Undo of an import and removing an asset leave the copy in the folder, for Redo. `BookSession.unusedFiles` lists those in `photos/`, `texts/` and `files/` that nothing names: not the book, no step of Undo or Redo, not the version of Revert to Last Opened or the place where that would look for a source that was located or copied since, not `project.json` and `photos.json` as they are on disk, no import that is under way. None is listed while a change of another program waits for the user. Any string of a
manifest counts as a name, so a field of a later version keeps its file. Manage Assets says how many there are; *Review…* lets the user choose, with nothing chosen at first, as in a folder that other Macs change a file can come before the book that uses it; what is chosen goes to the Trash, if it is still as listed and still unused. Nothing goes there by itself, and nothing is deleted.

### Pictures that are files

`BookFileSources` follows the photos in the book's `photos/` and the linked photos, texts and parameter files outside it, one actor for each open book.

- **Where a file is** comes from the book (`photos.json`, `project.json`) or, for a linked one, from [`SourceLocations`](#where-linked-files-are). A linked file that is not allowed there is not opened, looked at or watched: it
  is `unapproved`, and shown from the preview the store still has.
- **What is made of it** is what Electron makes: the SHA-256 of its bytes as digest, the preview under that digest in the shared store, and its fact (size, date, camera, rating …), without `revisions`.
- **Nothing is read twice.** `pictures.json` in the book's [state folder](#state-of-this-mac) holds the stamp each file had and its digest. A file with the same stamp, whose fact and preview are there, is not opened.
  A lost `pictures.json` costs reading the files again, no more.
- **Watching** is by folder, with FSEvents. A folder on a volume that does not report changes is looked at every 10 s. A file is read once it was quiet, and not while the user edits in the page.
- **`mirror/`** holds copies of the linked texts and parameter files, for other Macs. `BookSession.record(mirror:linked:)` writes it as Electron does, outside the journal and Undo like the facts. `take(mirror:)` puts copies there that other Macs sent (see [the sync engine](#what-is-written-in-which-order)).
- A linked text or parameter file that changed is an event of its own (`linked`). Only the sheets that show it, or a changed photo, are drawn again.

### The asset strip

`StripAssets` (`Sources/App/`) puts together

- what the book says (`BookSources`, `Sources/BookCore/Live/`): its photos, texts and parameter files, where each is used or set aside, and the types of file its template takes;
- how each picture is (`OpenBookPictures.details()`): state, thumbnail, size, date, rating and the rest of its fact;
- what the texts hold (`TextExcerpt`): from the book as it is edited, and of a linked one from its file, or from `mirror/` while that is away.

`AssetState+Book` makes the strip's state of it. A photo that is not as it should be says so on its tile (`AssetItem.stateLabel`): Loading, Missing, Offline, No access, On another Mac, Not approved, Unavailable; the tooltip has the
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
takes tiles as if they were dropped beside its boxes.

**The Files tab** has a menu “…” with Locate Folder…, Copy All into Book… and Manage Assets…; the filter has *Needs Attention Only*. A double click is Quick Look, ⇧ with the arrows extends the selection, Home and End go to the ends. The View menu of the strip has a switch for each mark that the photos' libraries know (stars, flags, colour
labels, favorites); a rejected photo is dimmed while its flag shows.

**Manage Assets** (Assets menu, `ManageAssetsWindow` around `ManageAssetsView`) lists all assets of a book in a table, with filters by kind and by what needs attention. Its commands are those of the strip, for all that is selected, and its questions appear in it. It never becomes the main
window: menu bar and Undo stay those of the book.

**The tiles** are SwiftUI, in a row whose places are known before anything is drawn (`AssetTileLayout`): a photo's width follows from its shape and the height of the strip. So only the tiles in sight and a few on either side are made, a resize scrolls to the right place in
the same step, and clicks and scrolls need no collection view. `AssetStripView` around them keeps what only AppKit has: the files dropped on the strip, the wheel over its header, the keys, the context menu, Quick Look and the drag of tiles (`AssetTilesHost`: SwiftUI drags several only from macOS 26 on). A drag of a selected tile takes the whole selection along,
one of any other tile that tile alone. There is no selecting with a box: ⇧ and ⌘ extend the selection, and a click on a heading takes its group.

The top edge of the strip is dragged to make it taller, from 120 points to half the height between the toolbar and the status bar (at most 600). The tiles have no size of their own: photos fill the height in one row, text cards show more lines, and files a larger icon. While it is dragged, goes to the compact row or back, or gets another width, what is in the middle
of the tiles stays there (`AssetStripCentre`): held by the asset, not by a distance, until the user scrolls. A list that is all in view stays at its beginning. The height
is kept for each book. In a narrow window the header first shortens the search, then shows its buttons as symbols with tooltips, then leaves out the filter chips and the counts (`AssetHeaderState`).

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

**What a library made is kept** in `pictures/originals` of the caches (`PictureOriginalStore`; above), so the next export has it at once, and the renditions made of it for print too. The name has the
picture and a revision (`PictureRevisions.printKey`):

- In Lightroom any change that it counts makes the photo anew, a rating too: the hash of the develop settings may miss an edit (ADR 0011). In Photos the content revision, which moves with every visual edit;
  a new caption does not count. (Electron asks again for that too.) One that changes while it is made is asked for up to three times.
- A file reaches the disk before it gets its name, as do the renditions for print, and is looked at once in each run of the app before it is printed: one that is not whole is made again.
- A whole file is never replaced, as another export may be reading it: a photo that is in a book twice, or in two books, is printed from the same one.
- The store holds 5 GB. The older versions of a photo, then those used longest ago, go when the app starts, and nothing goes that this run of the app has printed.

**Export Proof…** (⌥⌘E) prints 1, 4 or 12 spreads to an A4 sheet, for reading. The shared page lays the sheets out (`view=proof`, `view=cover-proof`; `src/proof-sheet.ts`), with photos no
larger than they show there. `SwiftPages.proof` draws the spreads, then the cover, in one hidden page after the other, and `PrintedBook.bind` puts the cover first. A cover that cannot be drawn is left out, which the
notice says. The choices are SwiftUI (`ProofOptionsView`) in the accessory view of an `NSSavePanel`, since SwiftUI's `fileExporter` has no place for choices; `ProofChoices` remembers them.

**The question before an export with problems** (`ExportQuestionView`, a sheet) and the notice after it use Electron's own words: `ExportReport` (`Sources/AgentTools`) is `src/export-errors.ts` in Swift. Originals that cannot be had are
one line for each cause. After the export of the content its findings, those about the PDF itself included, are the Book check of that state of the book, with the rows for its panel (`ExportReport.exportCheck`, `CheckPanel`; a text is named after its file there); what the last check said of the cover and of the template's types
stays (`BookJobs.printed`). If the book was not checked in that state, a check follows. In UI checks nobody is asked, unless `export` is told `"asks": true`.

## Compiling templates in Swift

`Sources/TemplateCompiler/` (target `ImageFlowTemplateCompiler`) makes of a book's template what `bundleTemplate` in `desktop/project.ts`
makes of it, byte for byte: the script and its source map, the styles, the pictures and fonts, the URLs of `assets/`, the
picture scopes, the warning about outdated packages, and the template hash. See [The template of an open book](#the-template-of-an-open-book).

- **`TemplateCompiler`** is what a session depends on: `compile(template)` answers a `TemplateBundle`, or throws a `TemplateCompileError` (the template's
  fault: the message and the problems with file, line and column that the Book check shows today) or a `TemplateCompilerFailure` (the compiler gave no
  answer, which says nothing about the template). Neither knows of esbuild or a process, so an iPad app can fill it with something else;
  all but `EsbuildTemplateCompiler.swift` compiles for iOS.
- **`TemplateFiles`** is where the files come from. `TemplateSnapshot` holds them in memory and can read them from a folder.
- **`TemplateResolver`** decides what an import means: a file of the template, a package saved in `vendor/`, or `imageflow` and React, which the app gives.
  Everything else is refused, with the messages of the Electron app.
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
those of the Electron app's TypeScript 5.9. In a signed app it needs what esbuild needs; Microsoft's signature and its entitlements are not needed.

What it finds otherwise than the check of the Electron app (`desktop/typecheck.ts`), all from TypeScript 7 itself, also on its command line:

- `import './nothing'` that is not found is error 2882, not 2307.
- While a field of `defineTemplate` itself is wrong, the functions inside have no types: that is reported (7006, 7031), and what is wrong inside them only when the field is mended. 5.9 reports both at once.
- Messages: of several overloads only the last is explained; the members of a union or an `Omit` may be in another order. Paths in a message are the book's (`template/parts/a.ts`), not those of this Mac.

And from the snapshot it is given: dotfiles are not checked, and a link that leads nowhere counts as absent (Electron gives up on the whole check).

**Tests:** `npm run test:mac:unit -- -only-testing:TemplateCompilerTests`.

Differences from the Electron app, all in what a template hardly does:

- An `import()` or `require()` whose path is put together at run time (``import(`./maps/${name}.ts`)``) is an error that says so. Electron looks for matching files on the disk.
- An import that leads out of `template/` is always refused as that. Electron says "Could not resolve" when there is no such file.
- Dotfiles in `assets/` get no URL.
- `"type": "module"` in a `package.json` does not change how `index.tsx` sees the default export of a CommonJS file, and an object as `browser` field is not read.
- The source map of a script that itself names a `.map` file leads to that script, not to what it was made from.
- `vendor/manifest.json` that is no JSON is reported as an invalid manifest, without the parser's message.

### Rebuilding packages

A template's npm packages are a bundle in the book, `template/vendor/` ([ADR 0006](../docs/decisions/0006-template-capabilities.md)); a `node_modules` is never read. **Book → Template → Rebuild Template Dependencies** makes it anew. `TemplatePackages` (`build(for: template)` answers a `PackageBuild`, or throws a `TemplatePackagesFailure`) is as free of processes as
the other two interfaces; a platform without packages passes none. `NpmTemplatePackages` (macOS) does what `rebuildTemplateDependencies` in `desktop/dependency-install.ts` does, and its files are the same bytes:

- **npm** is the user's own (`Npm.Search`): the first `npm` on the app's `PATH`, else in the usual places, version managers first: nvm (`$NVM_DIR` or `~/.nvm`: the default version, else the newest), fnm (`$FNM_DIR` or its usual folders: the default version), Volta, mise and asdf (their
  shims), then `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin` and `/usr/bin`. Only if none has it is the user's login shell asked for its `PATH` (`$SHELL -lc`, 8 s). That shell is not interactive: what a `.zshrc` does would be done in the name of the app, whose permissions macOS then asks for.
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
The Electron app's window has no type check in its Book check: only its agent tool asks for one. Without the helper there is none here either, and the log says
`The Book check leaves out the template's types:` and why. A template that cannot be compiled is reported as that alone.

**Errors.** A `TemplateCompileError` is said in the status bar, the sheets of before stay, and the Book check lists its problems as `template-compile-error`. It is kept until the template
changes. A `TemplateCompilerFailure` has words of its own (`template-compiler-failed` in the check), and is tried again at the next question. Without the helper in the app bundle, or when the cache cannot be
written, the book cannot be shown, and the window says why.

`swift test --package-path mac --filter BookTemplateTests` tests the cache and when it compiles.

**What it declares.** `TemplatePages` (`Sources/OpenBook/`) is the `TemplateDeclarationsSource` of the rules. It opens a hidden page (`view=declarations` of `src/render.tsx`) with the compiled bundle.
`DeclarationsPage` (`Sources/BookTemplate/`) answers each request of that page and refuses all others: the page has no network.

- It gets the scripts and assets of the template and the ID of the template that the book names, which the page compares. The photos, texts and files of the book are empty: declarations are made when the
  template is loaded, before there is a book. A template that calls `file()` while it is loaded gets no file. The styles are left out too.
- It is read in the default format, once for each compiled bundle. An edit of the book opens no page. Until new declarations are there, or if they are not valid, edits are judged by those before.
- The page is of the template's author, so its answer is not trusted: at most 8 MB, within 30 s, and checked (`Template(reported:)`).
- The renderer comes from `Contents/Resources/editor`, where `bundle.sh` puts what `web/build.mjs` built. It is the same in development and in a packaged app.
- What is wrong is said in the status bar. In the Book check it is `template-declaration-invalid` or `template-id-mismatch` for each problem of the declarations, `template-load-failed` for a template that throws or does not
  finish, and `template-page-failed` when the page itself failed, which is tried again at the next question.
- Without the helper in the app bundle there is no compiled bundle here and so there are no declarations: edits are refused with the reason.

## Pages of an open book

`ImageFlowBookPages` answers what the pages of a book load: the editor (`https://editor/`), the live sheet, the previews, the Book
check and the export (`https://render/`). `checks/no-node.mjs` holds that: the app, copied out of the checkout and with an environment that knows no Node, opens, edits,
saves, previews, checks and exports a book, and nothing runs but the app and macOS.

- `SwiftPages.editor` and `SwiftPages.host` (`Sources/OpenBook/SwiftPages*.swift`) answer the editor and the hidden pages. Only these two hosts are the app's own in a page; every
  other address goes through the rules of [the sites](#sites-a-template-may-reach).
- `LocalDrawings` decides which sheets are drawn again, by what each draws of the book, its pictures and its texts.
- `BookJobs` has the Book check, the export and the changes that end them. An edit during an export stops it, new facts of a picture that was fetched for it do not.

- `PageBook` is a book as its pages know it, made anew after each edit and then never changed: `data` is what `renderData` of `desktop/project.ts` gives, `summary` what
  `projectSummary` gives. Left out are the state `not-downloaded` and the apps a source opens in.
- `BookPageServer` answers `https://render/…` with the addresses that the Electron app's render server has: the built app, the data, the photos (`photo`, `thumb`, `proof-photo`, turned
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

Tests: `BookPagesTests` compares a small book with what the TypeScript gives for it (`Fixtures/book.json`, which stays as it is).
A book of 43 sheets and 1,193 photos is made in about 0.2 s.

## Text that is being typed

A page keeps a backup of what is typed in its inline editor (`src/inline-draft.ts`), and offers it when that field is opened again after the text was not saved. Its own store,
`localStorage`, is gone with each editor browser, so the app keeps a copy for it (`InlineDrafts.swift`, `PageDrafts.swift`): it mirrors the page's while a text editor is
open, after each save (also while the window closes, so a saved text's backup goes) and when the editor is taken down, and puts it into each new editor page before the editor
is shown, so the page's own recovery offers it. There is one file per book,
`~/Library/Application Support/<bundle id>/inline-drafts/<hash of the page's key for the book>.json` (the key is `PageBook.viewKey`, under which the
page files the book's drafts, so a renamed or moved book keeps them),
written whole and moved into place (mode 0600), so two running apps never overwrite each other's; only the open
book's backups go into its page. The file goes with its last draft, and files nothing was saved to for 30 days are removed
when a book opens. A temporary copy keeps its file in its work folder. A run
under the test control (`IMAGEFLOW_TEST_CONTROL=1`) keeps the folder under its `--work` folder instead
(`IMAGEFLOW_DRAFT_STORE` names another). Electron is unchanged: only the native shell reads the bar's `draft` field.

## Books as documents

`node mac/run.mjs` runs the app with an `NSDocument` for each book (`Sources/App/BookDocument*.swift`) in front of a
`BookSession` of [the book store](#the-book-store). The window shows the session's book and edits it
(see [Editing in the window](#editing-in-the-window)), and the app answers its pages (ADR 0018). Started without any argument, as by the Finder, the app keeps its state in ImageFlow's
folder in Application Support.

```sh
node mac/run.mjs [--as-app] [--book PATH]   # a copy, of the starter or of PATH; its state goes with it
node mac/run.mjs --edit PATH [--state DIR]  # PATH itself
```

The app opens each `--book PATH` where it is; copying is the caller's matter. What it keeps outside a book (approvals, the history of saves, the record of a save that is
under way; not unsaved edits, which are only in memory until they are saved) is in one folder per book:

- in `books` of the user's `Application Support/ImageFlow`, or of `--user-data DIR` instead of that. What 1.0 keeps of the book there is taken over at the first opening, and a book that 1.0
  or another run has open is refused. The other way round 1.0 does not see that this app has a book open. `--state DIR` names another folder than `books`, for tests;
- in `state` of `--copies DIR`, for the books in that folder: disposable copies, for which nothing of 1.0 is looked at.

AppKit never opens, saves, copies or reverts a book, and does not decide about quitting. What it calls goes to the session (the table under
[Under an `NSDocument`](#under-an-nsdocument)); what it tries otherwise is refused and noted (`AppKitRefusals`), and the check wants no notes.

- **Opening and restoration.** `BookDocumentController` opens a folder once: a second request for it, by any path, joins the first. Requests from before the app is ready, while
  it quits or while the book is closing wait. In normal user runs, open book windows save their book URL, a bookmark (so books renamed while closed still reopen, unless moved to the Trash), and selected sheet; macOS window restoration (`restoreWindow` / `reopenDocument`) reopens them through `BookDocumentController`'s `BookSession` path (never `NSDocument`'s `super`) without prematurely centering or presenting the window before AppKit restores its frame and state. Missing, trashed, or unreadable books are skipped without an alert, and Welcome appears only if no book opened. Separate `--user-data` profiles and trial runs (`--copies`, `--settings`, `--state`, iCloud test builds, and automated checks) keep restoration off.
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

`build.sh` leaves the modules to Xcode, which compiles each only when it changed (`.build/xcode`). An unchanged build takes about 15 seconds, most of it the script phases.

### Starting a book

- **New Book…** (⌘N, `NewBookWindow`, `NewBookContentView`) shows the templates of the library with a picture of each, and whether the book starts with the template's opening spreads or empty. Then the save panel asks for the name, which is also the title.
  `NewBookDocuments` (`Sources/Library/`) decides what is in it, as `createBook` in `desktop/main.ts` does; `NewBook` (`Sources/Book/`) writes it beside its place and moves it there, so a book is whole or not there. It then opens as any other.
- **The built-in templates** are in `Contents/Resources/starters`, with their names in `starters.json`; `bundle.sh` puts them there, for `build.sh` and for the Xcode project. A new book gets the declarations for those who edit its template from `AuthoringSDK`, as after a rebuild of its packages.
- **Welcome** (⇧⌘1, `WelcomeWindow`, `WelcomeContentView`) comes at launch if no book opens, with a click on the Dock icon while no window is open, and after a book that failed to open. It goes when a book's window comes up. `WelcomeBook.list` makes one list of the books
  that were opened on this Mac and those that [sync](#sync-in-the-app); a book is one row, whichever list has it. Rename changes the title in the book: one that is not open is opened for it without a window, saved and closed (`BookDocumentController.retitle`).
- **The recent books** (`RecentBooks`, also for File → Open Recent) are `recents.json` beside the app's settings, at most 20, with a picture of each cover in `Recent Covers`. A book that was moved is found by its bookmark. The first start takes over
  the Electron app's `recent-documents.json`, which is only read (`LegacyImport`). The system's list of recent documents, for the Dock's menu, is noted only by an app with the user's own settings that is not in a check: copies in temporary folders are no use there.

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

`TemplateSync` (`Sources/OpenBook/`) joins it to the storage of the books; the Templates window and Settings → Sync show `LibrarySyncStatus`. `LibraryPassTests` has two Macs over one storage, one that is cut off, and records as Electron 1.x wrote them; `LibrarySyncTests` has the times. `node mac/checks/icloud.mjs` has the two Macs over the real iCloud.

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

### Editing in the window

| | |
| --- | --- |
| `BookEditing` | One per document: takes the edits of the controls and the page to the [edit queue](#the-edit-queue), tells the pages and the windows what each change of the book changed, and is the document's Undo history. [Several windows](#several-windows-of-one-book) may observe it. |
| `BookPanels` | What the window asks for the panels: the sheets with the facts of the book (`ShownSheets`), layouts and Inspector by spread and page, and the settings of the whole book, which need no sheet (`bookSettings`). `onDrawing` brings the previews (`ShownDrawing`), later and by spread. `onNews` says that a panel must be asked for again although the book did not change. |
| `SwiftPanels` | Implements `BookPanels`. The [sidebar](#the-sidebar), the [layout picker and the Inspector](#the-layout-picker-and-the-inspector) come from the book itself; what the template calls a sheet from the page; the previews and the drawings of the layout tiles from `LocalDrawings`. |
| `BookSettingEdits` | One per window: the edits of the book's parameters and format, one after another, refused if [somebody else](#edits-from-the-native-controls) has changed the same setting. |
| `StripAssets` | The [asset strip](#the-asset-strip), from the book and the pictures. |
| `LocalDrawings` | Has the sheets and layout tiles drawn, and decides which are drawn again: those that draw something else of the book, its pictures, its texts or its template than before. |
| `SwiftPages` | [Answers the pages](#pages-of-an-open-book) of the book, makes its check and its copy for print. |
| `BookSites` | Decides [which sites the template reaches](#sites-a-template-may-reach), asks the user and keeps the answer. |
| `TemplatePages` | Reads [what the template declares](#the-template-of-an-open-book) in a hidden page, for the rules, and says what is wrong with it. |

An edit does not take the live sheet out of the editor and open it again. The page changes in place, the
sidebar is made again at once, the layout picker and the Inspector are made again only when the edit touches the selected sheet or the whole book, the Book settings only when it touches the whole book (`BookWorkspace.refreshScope`), and the previews of the changed sheets are drawn again once the edits pause for 0.3 s (`BookWindowController+Editing.swift`).
The asset strip is made again only after an edit that may change which sources there are or where they are used (`BookDifference.concernsSources`):
not after a parameter that names no source, nor after a crop.

- **Before ⌘S, closing, quitting, an export and a check** the window takes what is being typed (`settle()`): it ends the typing in a native field, enters at once what a control
  still holds back (a colour waits for a pause; `InspectorController.enterPending()`), waits for the answers to the edits of its own controls,
  and then always asks the page to finish, which ends an open crop or text and tells the edits that still wait there. If one is refused or cannot be entered, that step stops and says why; ⌘S then
  answers its completion handler with `NSUserCancelledError`, so that nobody takes the book for saved and no second alert comes up (`SavingBook`). A page that has told
  of no editor and no waiting edit (`editing`, `editBar`, `pending`) gets 3 s to answer, and is then not waited for. Before an edit of a native control only a page that has told of something is asked.
- **An export or a check** takes the book as it is then. An edit during an export stops it, with the reason.
- **Every edit of the book goes this way**, imports and relinking too. Which text a box holds is an edit like any other.
  The contents of a Markdown text (a file under `texts/`) have an edit of their own (`EditRequest.Edit.text`, `BookEditing.write`), as there is no command for them: one step of Undo, saved with the
  rest, and drawn again where it shows. A linked text, which is outside the folder, is refused. **Nothing in the window sends it yet**: the app has no Markdown editor, so texts are still changed in another program.
- **Spreads that come and go.** `EditQueue.newSpread(behind:)` works out what Add Spread adds, as the Electron editor does (`BookCore/Commands/NewSpread.swift`). The new spread or copy is selected, after a deletion the
  one that takes its place, and Undo and Redo select what they bring back (`SheetSelection`). What is still being typed in the Inspector is entered before the spread is duplicated, swapped or deleted.
- **What a layout set aside** is listed in the Inspector (`InspectorKept`, `KeptContents`), in the sections "Set aside" and "Replaced" as in Electron. The list comes from the book (`EditQueue.keptContent`), not from the
  page. *Place in…* sends `place_kept` and is refused if the box no longer holds what the menu said (`.applyIf`), so a box filled meanwhile is not overwritten; *Discard* sends `discard_kept`, which names the photo or text
  and is refused once that is gone (`.apply`). Not there: dragging an item of the list onto the page, and the line that names element settings kept for other layouts.
- **A book without spreads.** The last spread can be deleted, as in the Electron editor. The window then shows `EmptyBookView`, in the middle or below the cover: the template's opening spreads as one step, or
  one of the layouts that can start a book (`EditQueue.firstSpreads`; New Spread takes the first). The page shows no such choice of its own here, and no sheet is open in it until there is one
  (`DocumentCoordinator.hasSheets`). The content export is off meanwhile.
- **A book that moved** is served from its new place, and the open sheet loads again.

### The sidebar

The rows, their labels, what may be done to each, the choices of *Change Layout*, the format, the cover and the counts come from the newest book (`EditQueue.sheets()`: `LiveBook.sheetList` and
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
  `src/spread-order.ts` does.

#### The list of sheets

The whole sidebar is SwiftUI, in `ImageFlowUI`: `SidebarView` has the header, the Book settings and `SheetListView`. `SidebarModel` says what can be done with the sheets, and tells the window. `SheetListModel` has the
selection, what is in sight and the drag; `SheetListLayout` works out where every sheet is from the shapes of the sheets and the width, so only the tiles in sight are made (with VoiceOver, all).

- **The drag** is one `DragGesture` on all the sheets, not on a tile: a tile that scrolls away is gone, and its drag with it. It is no drag of the system, as nothing outside the list takes a sheet. On an iPad it
  begins with a long press, since a finger that moves at once scrolls; that compiles, but no app uses it yet.
- **The picture under the pointer** stays whole within the list, whose pane would cut it off, and pales outside, where letting go does nothing.
- **Never scroll within an update of the views** (`onChange`, also that of a `TimelineView`): SwiftUI then writes the new position and the one before into the `ScrollPosition` in turns, for ever, and the app hangs.
  `SheetListView.later` waits until the update is over.
- **Another width** is told to the model before AppKit lays the sidebar out (`ThumbnailSidebar.setFrameSize`), so the tiles and the scroll follow the divider in the same frame.
- **AppKit** keeps two things: the keys, by the first responder, which the menus ask for; and the menu of a sheet, which the canvas has too.

### The canvas

`SheetDocumentView` draws the sheets and what stands above them; `CanvasController` says what, and holds the choices of the View menu.

- **Captions**: the pages and the name of each sheet, the issue dot, and for the selected one how its pages are laid out.
- **Guides** (View → Show Guides, off in a new window): bleed, safe area, and on the cover the spine and flaps. The page works them out from the template's format with the geometry the Electron app draws them with
  (`web/sheet/canvasGuides.ts`) and hands them to the app (`canvasInfo`), which draws them over the previews and the live editor alike.
- **Hover** outlines the sheet, page and box under the pointer, but for the selected sheet, which its editor marks itself. The boxes are those kept with each picture.
- **What the edit bar is about** has an outline in the accent colour with a white line beside it, 2 points thick at every zoom, for as long as its editor is open: a box, an element or
  a text. The page says where it is (event `edited`) and draws none itself here; the outline of the sheet and of the page fades meanwhile.
- **Canvas Layout** is one column or a grid of 1–4 (`SheetLayout`, pure); in a grid the up and down arrows go by rows. **Show Cover** hides the cover on the canvas only; choosing it in the list shows it again.
  The layout is the window's, the hidden cover the book's (see [Whose a choice is](#whose-a-choice-is)). A book of only a cover shows it.
- **Space-drag** moves a canvas that is zoomed in, unless text is being typed.

### Whose a choice is

| Whose | What | Where |
| --- | --- | --- |
| The window's | selected sheets, page and photos; the modes of the panels, the widths of the side panes, the layout of the canvas (`BookWindowLayout`) | `BookWorkspace`; macOS keeps the selected sheet and the layout with the window (`BookWindowState`) |
| The next new window's | the layout and the size of the window that was arranged last; which sections of the Inspector are folded | `PanelPreferences`, in the user defaults |
| The book's, on this Mac | whether its cover is hidden | `BookFlag`, by the book's ID, so it stays when the book is renamed or moved |
| Nobody's | Focus Mode, zoom, guides, the photo that is open | gone with the window |

- **Focus Mode** hides the panels and notes the modes from before (`BookWorkspace.modesBeforeFocus`). Those are the window's layout meanwhile, for macOS and for the next window. A panel that is brought back by hand ends it.
- A window that macOS opens again gets its own layout, which does not become that of the next new one.
- UI checks neither read nor write the user defaults; `PanelPreferences.noted` says what a check would have kept.

### The bars of the window

The toolbar, the status bar and the panels show what `BookChromeState` and their own models have. Nobody asks for them to be drawn again. The owners of the state are observable (`BookJobs`, `EditorBridge`, `PreviewPipeline`, `DocumentSync`, `BookWorkspace`), and `BookWindowController.followState` has one `Follower` for each part, which works
it out again when something it read has changed. A new part of a bar gets a follower of its own or reads in SwiftUI. What AppKit does not make observable is told where it happens: the zoom (`showZoom`), Undo and Redo (`historyChanged`), a question on the window, a presentation, and the sheets on the canvas (`Follower.again`). A follower only shows: work that has to be done when something begins or ends, such as holding back a synced version, is called there.

A command has one selector and one owner. The menu bar finds the owner through `BookWindowController.supplementalTarget`, the toolbar names it, and its `validateMenuItem` says whether it is offered. Undo and Redo go by `UndoRouting`.

### Commands about spreads

Every one is a `SpreadCommand` with the IDs of its sheets, never their places: another window, a sync or an agent may order the sheets anew while a menu is open or a drag is under way. A move names the sheet it goes behind.
The menu bar and the keys take the selection of the window (`BookWorkspace.sheets(for:)`), a menu of the list the sheets it was opened for, the page the sheet of its button. All end in
`SidebarController.perform(_:on:)`, which asks `SpreadCommandRules` once more, against the book as it is then: a command for a sheet that is gone, or to a place that is, does nothing but beep and
bring the list up to date. The same rules enable the menu items and the buttons. Undo and Redo are about no sheet, and go by `UndoRouting` to the text that is being typed or to the book.

### Several windows of one book

A document can have more than one window (`BookDocument.makeWindow`; no command opens a second one yet). All of them edit by its one `BookEditing`, and each has a `BookWorkspace`, panels and a live page of its own.

- **Observers.** Whoever shows the book observes `BookEditing` (`BookObserver`), and its drawings, pictures and sites, for as long as it keeps the `ObservationToken` (`Sources/OpenBook/Observers.swift`). A window that closes cancels
  its own; `BookEditing.end` is only for the end of the document. macOS restores the first window alone.
- **Before an edit** every window enters what is open in it, one after another. The first that keeps something stops the edit.
- **Whose edit it is** (`BookEditing.origin`): a refusal is told in the window that asked, and only that one goes to the sheet that its edit or its Undo is about. A refusal that belongs to no window is told in all.
- **Closing** one of several windows enters what is typed there. The book is saved, or asked about, with the last one.

### The layout picker and the Inspector

Both are worked out in the app (`Sources/App/SwiftPanels.swift`, owned by the window alongside `BookWorkspace`) from the newest book and the declarations of its template, with `LiveBook.layoutPicker` and
`LiveBook.inspector` of [the document core](#the-document-core). They are made again when an edit touches the selected sheet or the whole book, and when another sheet, page or photo is selected.
An answer is shown only if the selection is still the one it was asked for (`BookWorkspace.selectionGeneration`: going to another sheet and back is another selection) and no later one was shown before it. A slider that is dragged shows the
answers in between. A layout is chosen only while the picker shows the sheet and the page that are selected. The settings of the whole book, in the sidebar, are read apart from both (`LiveBook.bookSettings`), also in a book without any sheet.
`InspectorForm` is what the views draw; the settings are held by `SettingsModel` and drawn by `SettingsView` (`Sources/UI/SettingModel.swift`, `SettingViews.swift`).

- **The page says what is marked on it** (event `marks` of `src/page-protocol.ts`), since only a drawn layout knows. The Inspector leaves out the settings that are edited on the page, and lists the marked texts.
  `PageMarkMemory` keeps the answer for each layout. After a switch to a layout that the page has not drawn yet, the old settings stay, disabled, until it has, for 3 s at most.
- **The pictures of the layout tiles** are drawn in a hidden page, a batch at a time. Until they are there the tiles keep
  the pictures they have, also when another sheet is chosen: its choices, their labels and what a click does are there at once, a layout the last sheet had too keeps that sheet's
  picture, and one it had not is an empty card. The new pictures replace them all in one step. Grey tiles with a symbol show only where there was nothing before, or after 2 s without
  new pictures (`LayoutPickerModel.patience`). The key they are kept under (`layoutTileKey`) is made of the book, so Undo finds the old pictures again.
- **A sheet shown as pages** has settings for each. Those of the left page are shown, or of the page with the selected photo.
- **Reset to Template Defaults** is in the context menu of the settings (`reset_parameter`). It leaves what is edited on the page.

**One selected asset** takes the place of the sheet's sections (`InspectorAsset`, `AssetInspectorView`) until its × is pressed, a sheet is chosen or an editor is opened. A photo has title, credit, alternative text and caption, each with the way back to what its original says; when and with what it was
taken, its size and up to what size it prints; and where it is placed. A text has its length, the fields of its header and what is wrong with them, its syntax, the beginning, and where it is placed. What was typed goes to the asset it was typed for, whatever is selected by then.

**A photo in its box** has a bar below the canvas while its crop is edited (`EditBarContentView`): zoom, both turns, Reset Crop, and in its menu Replace Photo… (thumbnails with a search, `PhotoPicker`), Crop Values… (the middle and the zoom as numbers), the flips and Remove Photo. While the Inspector is
closed the bar also has the settings of the box and Caption….

### The automatic Book check

It draws the whole book, so it waits until 4 s after the last edit (1 s after any other change), and until the user is done editing in the page: it would end the typing. `CheckOrder` (tested without the app) decides when a check begins, which one a change
makes useless and which need not run; `BookJobs` carries that out. `SwiftPages.check()` runs a check in a hidden page and is cancelled like
an export, which closes the page.

- **A change of the book ends the check that runs by itself**, at once. The badge keeps the last report. One by hand runs to its end, and is
  never answered from an earlier one.
- **The cover is checked too**, in a page of its own (`?view=cover-check`), and its findings are added to the report (`withCover` in `src/check-report.ts`).
- **A book that was checked before gets that report again**, after Undo, say. The last 8 reports are kept with what they are of (`SwiftPages`): the contents of the
  book's documents, the stamps of its other files, and how often what is outside the book was read again (pictures and previews, linked files, the sites the template
  may reach). `BookRevision` cannot tell: Undo makes a new one. The count only grows, so whatever changed there makes every earlier report unusable.
- **A report is not kept** if something could not be loaded or drawn (a code that ends in `-failed`: a map without a network, but not one from a site the user has not allowed), or if the book changed while a check by hand ran.

**The panel** (`BookCheckController`; `BookCheckPanelView` and `BookCheckState` in `Sources/UI`) is a utility window of its book that stays open while the book is edited. It opens from the status bar's badge,
Book → Check Book (⇧⌘K) and Check This Spread, which lists that sheet's findings alone. Findings are grouped by problem, with the titles and words of `src/issue-groups.ts`: the page makes the rows
(`src/check-panel.ts`) with its report, with names for IDs and what tells each place from the others, and the app adds page numbers and pictures. A row's places are shown as pictures of their photos;
a place takes the window to its sheet and outlines its box. ‹ › step through the places and keep their position when the report is made again. Findings the app makes without a page (a template that does not
compile) are grouped by their code. Notes that are only good to know are listed last and counted nowhere.

### Edits from the page

The page never changes the book itself. It names each edit as [operations](#the-agent-contract) (`web/sheet/actions.ts`, `moves.ts`) and sends them to the app (`requestEdit`, `hostEdits.ts`) with the revision that it shows;
the app carries them out, saves the book and tells the page what changed. Edits queue in the page (`edits.ts`), so operations that say something of
the book, as a turn does of the crop, are a function of the book that the edit changed, never of the one on screen when the user asked. An edit from a page that shows an older book is
carried out only if everything it changes is still as the page showed it (`ifStale: .applyBeside`): an agent may have changed another sheet a moment ago. Otherwise it is refused, as it may mean another box than there is now.

An edit may instead say what it is meant for (`expects`: the layout of a sheet or page, a box with what is in it, values it replaces). The app then carries it out on the book as it is
by then, if that still holds there (`.applyIf`, `PageEditRule.swift`), as it does for a control of the Inspector: two quick edits of one sheet do not get in each other's way. The answer says
whether the book changed (`applied`) or was as the edit wanted it already (`unchanged`).

Where the change depends on the book, the page does not work it out but says what the user did, and the app says what that changes: a caption typed at a box (`saveCaption`: the
first caption of a photo switches on that the box prints it, `LiveBook.captionSwitch`), a layout chosen in the menu of a sheet (`chooseLayout`, carried out as a choice of the Layouts panel),
and Place on Current Spread, which never reaches the page (`LiveBook.plan(dropping:)`, as a drop). A turn or a flip is an operation of its own (`turn_photo`).

Each page edit carries a client-generated `operationId` (`edits.ts`, `hostEdits.ts`). Confirmed host refusals are reported once, whereas a transport timeout or lost reply stays unresolved until reconciled with the host (`EditQueue`'s per-operation answer cache and `BookEditing`'s caption answer cache guarantee retries and late replies never double-apply or add a second undo step; if later edits already went out, reconciliation queries with `answerOnly` so a dropped older edit cannot overwrite newer work). Save, close, navigation, and agent access (`WindowForAgents`) see unconfirmed edits and offer Try Again / Discard / Cancel recovery when reconciliation fails.

### Menus of the page

The page has the entries of its menus and their words, the app shows them: the page asks it with `showMenu` (`web/page-menus.ts`, `web/sheet/boxMenu.ts`, `sheetMenu.ts`, `PageMenu`). Its menus are the context menus of a photo, a text and a sheet. The choice is then an edit from the page. New Spread, Duplicate, Delete, Move and Swap Pages are not: the page
passes them on (`spreadCommand`), and the window does what the sidebar does for them. Change Layout goes the same way (`chooseLayout`). What is about the file of a box (choosing or replacing it,
Edit Text…, Quick Look, Show in Finder, in Assets, in Lightroom Classic or in Photos, Open in Obsidian) the page hands to the app, too (`BookWindowController+Page.swift`). The app itself adds Check This Spread to the menu of a sheet with findings. In a run under test control a menu waits unseen for `{"cmd":"pageMenu"}`.

### The presentation

View → Presentation (⇧W) shows the book on the whole screen, from the selected sheet on; Present from Beginning (⌥⇧W) starts at the first. `BookPresentation` has a window without a frame over the screen
of the book's window, and in it a page of its own, `https://editor/presentation`: Electron's (`src/PresentationWindow.tsx`), so keys, clicks, the overview and the zoom are the same. `web/presentation-bridge.ts`
gives that page the book to read, and nothing with which to change it. The page tells the app the sheet on show and when it wants to end (`presentation`), and hears of a new version of the book (`bookChanged`).
Its surface fills the window (`IFSurfaceFillsWindow`): the page is as wide as the screen, not 1200 points as in the editor.

It is not a full-screen window of macOS, which would take a Space of its own. While it has the keys, the menu bar and the Dock hide, the zoom commands are its own and the item is End Presentation. The window and
the page go when it ends, with the book's window at the latest, and the editor is then on the sheet shown last. It is not offered while an editor is open on the page. A plain ⇧W is typed where a text has the keys.

### The text editor

Edit Text… opens a text in a window of its own (`TextEditorWindow.swift`, around `MarkdownEditorView`), one for each text; *Open in Default App* is beside it. The text view is the system's, for its find bar (⌘F, ⌘G), spelling and Undo; the fields of the header, the words, the preview and the
questions are SwiftUI. `MarkdownEditorModel` decides what is written and is tested without a window.

- **Saved while typing**, after a short pause, on ⌘S and before the window or the book closes: only what the user typed, and only over the text that was read. The book has one step of Undo for what is typed without a pause of a minute.
- **A version from outside** is taken over if nothing is typed that is not saved. Otherwise the window asks which to keep, and until then nothing is written. A text that is taken over is a step of Undo in the window, and if the user had typed there, a line says that it was replaced.
- **A text whose original is outside the book** asks first: *Edit Original*, or *Copy into Book* and edit that. The answer is kept while the book is open. The original is written in place (`LinkedText`), so it keeps its tags, permissions and hard links; that it is still the file that was read is looked at before the record is made, again just before the write, and after it. As that cannot be done in one step, the state folder
  records before it what was there and what is to be; the next opening finishes a write that was cut short, or, if somebody has changed the file since, keeps what was typed as a copy in the state folder and says where it is.
- **Closing, Duplicate, the two Reverts and Copy into Book** save the open texts first, and do not go on if one cannot be saved. While a book closes, and while its texts are copied into it, the editors take no keys.
- **A read-only book** offers no editor.

The preview is the system's reading of Markdown, not what the page draws.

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
| Settings of the whole book, also one that the template marks on a photo, and its format | `.applyBeside` (`BookSettingEdits`): refused if the same setting, or the format or the template, has changed since the control was drawn; the control then shows the book's value. An edit of a sheet or of another setting does not matter, nor does this window's own last step of the same control. |
| Settings of a page or spread, also one marked on a photo, the choice within a layout family | `.applyIf` the page still has that layout. |
| Settings of a photo in its box or in a photo set, Replace Photo | `.applyIf` the page still has that layout and the box that photo. |
| Placing what a layout set aside | `.applyIf` the page still has that layout and the box what the menu said: nothing, or the photo or text to exchange. |
| Discarding it | `.apply`: it names the photo or text and where it is stored. |
| The contents of a text | `.applyBeside`, refused if the text has changed: the whole of it is replaced, and with it what the newer book has there. |
| Settings of another box, marked on a photo | `.applyBeside`, refused if the page has changed: the control does not know which photo that box had. |

Every change of the book, whoever made it, reaches the page as `applyChange`: a `LiveChange` with the new data of the changed sheets, from one revision to the next. The page puts it into its project
and draws the sheet in a second frame behind the one on show, as after its own edits in Electron. If it cannot (it shows another revision, or the change brings a picture, a text file or a template), it answers
`taken: false` and takes the whole book, which `projectChanged` offers it. A frame that the page opens in between, for a sheet that is new, waits until the pages have that book (`BookPageServer`).

`swift test --package-path mac --filter BookDocumentTests` tests the part without AppKit.

## The book store

`Sources/Book` (`ImageFlowBook`) owns an open book in Swift: it opens a book folder, holds its state and Undo, saves it and
notices changes from outside (#612). See [Books as documents](#books-as-documents) for how the app uses it. What a
command does to a book is asked of `BookRules`, which `SwiftBookRules` is in the app and rules of their own in the tests of the store: a `BookEdit` goes in, and a `BookChange` comes back, with the new
contents of the files, a label and an `EditReport` of what was done. Each `BookSnapshot` has the `LiveBook` of [the document core](#the-document-core) with it (`HeldBook`): the one that the edit made, also
after Undo and Redo, or, for a state that came from the disk, one that is read when it is first asked for. `BookSession` is the entry point.

The native app replaces ImageFlow 1.0 on every Mac. The store reads and finishes what 1.0 left; 1.0 cannot read what the
store leaves on this Mac. The book folder itself stays in the format both know.

**What is on disk.** A book is a folder with `project.json`, `photos.json`, `template/`, `photos/`, `texts/`, `files/` and
derived files (`assets-meta.json`, `mirror.json`, `mirror/`), which the store leaves alone. The store holds the two
manifests and `texts/` as bytes, and a save writes only the files that changed. It reads their JSON only as far as it needs
(`JSONObject`), accepts what JavaScript accepts, and never writes it anew. Of `template/`, `photos/` and `files/` it
knows which files there are and their stamps.

**Revisions** are random UUIDs, one per published state. Render URLs and commands only hand them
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
missed (up to 20). [The edit queue](#the-edit-queue) is fed from it. Each call of `events` and `durability` is a listener of its own, too. `durability` begins with the present state, `events` with what is wrong now (a conflict, a missing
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
- A program may also *replace* the displaced file under its hidden name. On macOS 26 `Data.write` with `.atomic` first asks the system where the file it replaces is.
  When that falls into the instant of the save's rename, the answer is the staging name, and the new version goes there when it is written, perhaps after the last look.
  So the displaced file gets another name before that look, and is deleted under that one. What comes to the old name before the look goes in place; what comes later is kept
  (`.imageflow-write-kept-….tmp`) and reported at the next save, look or opening, also after a save that was taken back or interrupted.
  For this the store remembers every hidden name a file of the book has had until the app quits, and never deletes what it does not know there. The session looks at them once more when it
  ends. For the next opening each save notes its names in the state folder (`names-….json`: paths, digests before and after, names) before it moves the first file. The last eight
  notes stay, also when the book is opened or an interrupted save is finished, as something may still come. A note that cannot be read stops nothing: then every
  hidden file nobody knows is kept and reported. Nor does a hidden file that holds only what is known and cannot be removed (locked, or held open on a share): it stays until it can. What is *not* known and cannot be
  kept stops the opening, not a save. What is kept is written down first (`sync/pull-kept.json`), so that the next opening reports it if the app ended before the user was told. **Not covered:** (1) *a power loss.* The note is not flushed, as every save would wait for the disk once more; it survives the end of the process, however
  that comes. (2) A version that arrives more than eight saves after its own, when the app has quit in between. The same if an opening finds
  a file aside that no note tells of (HFS+, a save of another Mac), and the process ends between the two looks at it. (3) A book
  that is opened on another Mac first, which has no such note.
- HFS+ has no such exchange, but can give a file a name only if the name is free. There the old file is moved aside
  (`.imageflow-write-old-….tmp`, always the same name for the same file) and the new one takes its place, unless another program was quicker: a conflict. In between
  the file is missing for an instant for whoever reads it. So a save of one file has a record there, too, and the next opening brings the file back. Where the record
  is not, on another Mac, the name itself says which file it is (the path in Base64; a path too long for that must be listed in `project.json`). Opening the book, or a look
  while it is open, puts a missing file back and says so (`broughtBack`). If the file is there, nobody knows which version is newer: the one that is aside is kept and
  reported (`kept`), also where the new version had been saved and only the end of the save was cut off, so that nothing is lost and the notice says nothing new.
  A file whose folder is a file now is kept, too. If the text was deleted after such a crash, it comes back. Read-only, the file is read where it is. A missing manifest is refused read-only as long as opening for
  editing can put it back.
- exFAT, FAT and some network shares have neither. There the old file is kept open, so that writes into it are found as above. A file that *takes its
  place* between the last look (its inode, right before) and the rename is lost. The same instant is there again when a save is taken back.
- `exchangedata`, which HFS+ also has, must not be used: with another program replacing the file at the same time it hung in the system (macOS 27.3).
  The process could not be killed, and no disk image could be made or ejected any more.
- A call of the system that is interrupted (`EINTR`) or finds the file busy (`EAGAIN`) is made again, up to ten times within a quarter of a second
  (`BookFiles.call`). The store itself says `EAGAIN` when a file was written to or replaced while it was read, and reads it again. If that does not
  help, the file cannot be read *now*: that is never taken for "it is gone", for its contents or for the end of a folder. The save fails, is taken back and is
  made again after 2 s. A rename that was made although the system says it was interrupted is not made twice. A flush is never replaced by a weaker one for this.
- Files and folders are flushed with `F_FULLFSYNC`. A power loss is covered as far as the disk honours it; tests cover killed processes only.

A call of the rules is given up at once when its task is cancelled or the book closes. It has no time limit: the rules compute in the app's process, and the one thing they wait for, a page that says what
the template declares, has [a limit of its own](#the-document-core). `save()` waits behind a call, as it includes that edit. A save of the session's own does not,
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

#### One writer across both apps

A Mac may have the Electron app (1.1, the bridge) and this one, and a book is edited by one process. Both take **one lock of the
kernel**, before anything else is done with a book that is opened for editing, and hold it until the book is closed (#821):

- **The file** is `<books>/writers/<inode>-<birth time in ns>.lock`, empty and never removed. Here `FolderLock` takes it with
  `flock` (`Sources/Book/BridgeLock.swift`), from `BookClaim.hold()`: the session calls that before it puts manifests back or
  finishes a pull, and `settle()` calls it for everyone else. The bridge has no `flock` and starts `/usr/bin/lockf` on the file, which
  runs `cat` on a pipe of the app; when the app is gone, however it went, the pipe closes and `lockf` ends (`desktop/shared-lock.ts`).
- **A folder that is no book gets none**: that is looked at first, only reading, and once more when the lock is held. So there is one empty
  file for each folder that was opened as a book, however often. They are not cleared away: whoever removes one while the other app is between opening and
  locking it makes two locks of one book, and `lockf` does not look whether its file is still the one of that name.
- **The folder that is opened is the one that is locked.** A program that does not coordinate can put another folder in the book's place meanwhile. So
  its inode and birth time are compared with the lock's once that is held, and again after the book was read; if they differ the opening is refused
  (`busy`), and the next try takes the lock of the folder that is there.
- **Its name is the folder's**, not the path's and not the volume's: a rename keeps the lock and a copy has its own. The volume is
  left out because each app finds its UUID in its own way, some volumes have none, and a device number changes when a disk is
  connected again. A file of its own, and not `<books>/<bookId>/writer.lock`: the state folder is found only once it is clear whose a
  `bookId` is, and is renamed and set aside on the way. And not the book folder: the app's folder is on the startup disk, which has locks.
- **Either order, and both at once:** the kernel gives it to one. The other is refused, `alreadyOpen` here and "already open for
  editing" there, before it has read anything for recovery or written anything. **A crash frees the book:** the kernel drops the lock
  with the process. There is no record to judge as stale and no socket to ask.
- **A lock that cannot be taken** (`<books>` on a volume without locks; in the bridge also a Mac without `/usr/bin/lockf`): the book
  is not opened for editing, and the error says why. Reading it needs no lock.
- **The bridge's `lockf` ends while the bridge runs** (somebody killed it alone): the bridge takes the lock again at once. Until it
  has it, and for good if this app took it meanwhile, the bridge counts the book as not locked and saves nothing to it; the edit
  fails with the reason, and the book has to be closed and opened again.
- **A book moved to another disk** while open (`moved(to:)`) is another folder: its lock is taken before the old one is let go.
- `<books>/<bookId>/writer.lock` stays what it was, the lock of the state, between sessions and syncs of this app. The bridge still
  looks for it too (`desktop/native-lock.ts`), for the native betas that took only that one.
- **What is finished in a book needs it.** `PullRun` and `ElectronPull` take the `FolderLock` as an argument and compare it with the folder,
  so no pull is finished without it. Where a pull follows a folder that was moved to another disk, the lock of the folder it was is taken
  as well: a bridge that had the book open then still has its record.
- **It is the only thing asked** (#803). This app no longer looks for the owner of Electron's own lock, which answers on a socket. The oldest
  bridge that is still expected beside this app has the lock of both: `1.1.0-beta.9`, and `1.1.0` in the stable channel.
- **Accepted:** a 1.0.x and the betas of 1.1 up to `beta.8` take no such lock. Nothing keeps one out of a book that is
  open here, in either order, and both would save it. The bridge is the release that is meant to stay installed beside this app.

`BookBridgeLockTests` has both orders, both at once and the end of the bridge, with `lockf` and `cat` standing in for it as it starts
them itself; `tests/shared-lock.test.ts` has the same for the bridge, with `lockf` standing in for this app, and kills the bridge itself.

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

#### What the Electron app left

`ImageFlowLegacyImport` (`Sources/LegacyImport`) is the only code that reads it (#803). The store has no word of Electron: it asks `FormerApp` and `FormerBook`, which
`BookLocations` carries, and the app puts them there (`Sources/App/DocumentLaunch+Legacy.swift`, from `LegacyImport.locations`). No portable module knows of the import, and `DocumentLaunch`
only asks whoever puts the app together for these locations. The module is to leave the app whole (ADR 0018).

**Once, at the start.** `DocumentAppDelegate` calls `LegacyImport.atLaunch`, the one call there is: the settings and the recent books at once, then in the background each book folder
that `persistence/`, `source-access/` or `source-cache/books/` has something of. **The record** is `<books>/legacy-import/`, one small file per item (`settings.json`,
`recents.json`, `book-<key>.json`): `taken` says that what Electron had was copied and is never read there again, so that nothing old comes back when state is lost here;
`waiting` says why the item is not done. There is no mark for the whole: a start that is killed anywhere is followed by one that goes on with the next item, and running it
again changes nothing. No release is asked for: a Mac that was updated, one where this app was downloaded beside the old data, and one restored from a backup all find what
the record does not call done. `<books>/taken-over/<key>`, which builds before the record wrote, still counts as taken. A Mac without Electron's files gets no record.

**Without the book.** The key is `volume-<volume UUID>-<inode>-<birth time>`, which is the folder itself, as `home.json` records it. So for a book whose sync record names
its `bookId` the state is made at the start (`BookClaim.begin`), also when its disk is away: history, approvals, the index of previews and the sync record, with a home that
names the folder and, if Electron's list of recent books has the id once, where it was. The book is found by that when it is opened. It then waits as `bookNotSeen`.

**What waits for the book**, and is settled by the store when the book is opened, exactly as before:

| `waiting` | |
|---|---|
| `bookNotSeen` | the state is here; a release before ADR 0010 may have left a journal inside the book |
| `interruptedSave`, `stagedPull` | Electron left a save or a pull unfinished. They are finished in the book, forward. Found again at each start, also for a book that was done: then Electron was used since |
| `idInBook` | the book never synced, its record names no `bookId`, or the book that is there has another one |
| `folderUnknown` | the key has a device number for a volume without a UUID, which says nothing when the disk is away |
| `idInUse` | this Mac has state under the id or of the folder already, or another folder of Electron's may be the book with that id (below) |
| `unreadable`, `failed` | nothing waits for the book: the record of the sync is damaged, or a step failed and the next start tries it again. Only these are in `LegacyImport.leftOver` (#810) |

**When it goes:** with 1.3.0 (ADR 0018). `LegacyImport.leftOver` stays, by which a later release sees what was never taken over.

The first opening for editing of a book that was not imported at the start takes over as before, and notes it in the record. What is found under the key:

| 1.0 | |
|---|---|
| `persistence/<key>/pending-save.json`, or in the book's `.imageflow/persistence/` | finished first, then removed |
| `…/writer.lock`, `writer-lock-acquire/`, or in the book's `.imageflow/` | not looked at. The bridge (1.1) is kept out by [the lock both take](#one-writer-across-both-apps), a 1.0 by nothing |
| `…/history/ledger.jsonl`, or in the book's `.imageflow/history/` | copied once, and continued in the same format (see [Agent access](#agent-access)) |
| `…/sync/sync.json`, `sync-marks.json`, `sync-cover.json` | copied byte for byte (the marks name `sync.json` by its digest) if it is of the id the folder keeps. A folder that gets a new id keeps only `enabled: false`, `startWith` (if it never synced) and `copiedFrom` |
| `…/sync/sync.json` with an unfinished pull | finished first, or given up as 1.0 would, when the book is opened for editing ([A pull that Electron left unfinished](#a-pull-that-electron-left-unfinished)). Reading it only is refused |
| `source-access/<key>.json` (linked originals, folders, sites, trust), or the older files by device number | copied to `approvals.json`, from which the conversion takes the linked originals to `locations.json`. It is found by the folder itself, so a book cannot claim another's by its `bookId` |
| `source-cache/books/<key>.json` | copied to `sources.json`: how a picture's preview is found while its original's disk is offline. The previews stay in `source-cache/`, so that must not be deleted |
| the arrangement of the photos and a hidden cover, in Electron's `localStorage` | not taken over |
| `…/sync/staged/`, `import-*.json`, `save-*/`, `writer-*` | left. A copy that an import was killed over stays in `photos/` |

When several folders had one id in 1.0, the book is the one that syncs, whichever is opened first; then one that synced and was stopped, as by
"Sync This Copy Instead". A record of a sync from before records named the book counts for the id in its folder's `project.json`; if that folder's
disk is not connected, it cannot be known and does not count.

Limits: a clone of a whole disk has the same volume UUID, inodes and birth times, so its books count as the same folders. Only a
clone or restore with an *older* version is noticed, and reported (`olderBook`); it uses the state all the same. A copy that was cut short by a crash is removed when the next
book is opened. A copy made by `copy(to:)` of a book that syncs begins with a `sync.json` that says where its originals
are in the sync store (1.0's `copiedFrom`, `SyncRecord.CopySource`), and nothing else: it does not sync by itself.

### Changes from outside, and Undo

Whoever opens a book says who tells the session that something changed (`OutsideChanges`, without a default). On the Mac that is `.watched`: the session watches the folder with FSEvents.
With `.reportedByHost` it watches nothing, and the host calls `checkOutside()`: once when it has begun to listen, for each change it hears of, as from an `NSFilePresenter`, and when the app
comes to the front. Off the Mac there is only the latter, so that a host for the iPad cannot leave it out unnoticed. The store then reads the folder and compares, so its own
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

`Tests/EditingTests/Fixtures/electron-pulls.json` has the states that 1.0's code left when it was stopped at its writes, and what it made of each when it opened the book. `ElectronPullTests` opens each, and compares;
without `IMAGEFLOW_FULL_TESTS=1` one of three of the stops. The script that wrote them ran the code of `desktop/`, and is in the history (`a9efa416`).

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
AppKit's own `writeSafely` replaces the whole folder. For the full save, file-coordination, close, and termination contract between `BookDocument` and `BookSession`, see [the document save contract](../docs/development/document-save-contract.md).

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

### Books of formats 1 to 7

`BookSchema` reads all formats into one model and writes format 8; `LegacyConversion` (`Sources/BookCore/Schema/`) is the conversion, a function of the two manifests that hands over the paths and identifiers of this Mac separately. A
book of an earlier format is shown, checked, exported and duplicated as it is, and converted before its first edit (`BookSession+Conversion.swift`, ADR 0019).

- **The user decides once per book**, and `home.json` keeps the answer. Until then the session refuses an edit with `conversionUndecided`, after Don't Edit with `conversionDeclined`. `EditQueue.request` has the question asked
  (`BookEditing+Conversion.swift`, `ConversionQuestionView`) and sends the edit once more. No edit waits in the queue for the user. Whoever is not the user passes `asks: false`: agents get `CONVERSION_REQUIRED`.
- **In this order:** the copy for 1.1, if it is wanted; the answer; `locations.json`, flushed; an early history of saves out of `.imageflow/`; both manifests in a save of its own; `.imageflow/` goes. A cut anywhere leaves a book that is
  whole in one format or the other, and `ConversionTests` cuts it at every step. One that fails is undone in memory too, and the next edit tries again without a question.
- **It is no step of Undo.** The steps from before, of *Use the Version on Disk*, are converted with it, and *Revert to Last Opened* leads to the converted book.
- Old manifests that come back, as by Git, are converted with the next edit. A converted book that another program or another Mac puts in place has the locations of the old one taken over first.
- `requires` in `project.json` names what a version must know to edit the book. A name that this version does not know refuses the book as a newer format does. Nothing writes it yet.
- **Sync** converts a book, too, when another Mac has done so: see [Two versions of the sync format](#two-versions-of-the-sync-format).

## The document core

`Sources/BookCore` (`ImageFlowBookCore`) holds the rules of a book in Swift, as [ADR 0018](../docs/decisions/0018-native-app-swift-session.md)
decided. The app and the modules around it use them. It imports Foundation and nothing else, so it can be built for other Apple systems.

| Folder | What it does |
| --- | --- |
| `JSON` | Reads and writes JSON as JavaScript does: key order, numbers, and strings that are equal only byte for byte (`ExactString`). |
| `Schema` | Checks `project.json` and `photos.json` as `src/project.ts` does. A refusal is a `DocumentError` with the place in the file. |
| `Template` | What the template declares (the JSON of `templateInfo`): layouts, parameters, print formats, boxes. |
| `Live` | `LiveBook`, the open book as a value whose states share what did not change; `LiveChange`, what lies between two states; `LiveSession`, a book with Undo and Redo. |
| `Panels` | What the window's panels show, from the book and its template alone: the layout picker (`LiveBook.layoutPicker`) and the key that names the drawing of its tiles (`layoutTileKey`), the Inspector (`LiveBook.inspector`), and the settings of the whole book (`LiveBook.bookSettings`). |
| `Commands` | Operations of `apply_book_changes`, and `drag_content`, the editor's drop. A refusal is a `CommandError` with the code and message of the TypeScript rules. |
| `Panels` | What the window's panels show, worked out from a `LiveBook` alone: the list of sheets (`LiveBook.sheetList`) and the book as a whole (`LiveBook.facts`). |
| `Merge` | The three-way merge of two versions of a book. |
| `YAML` | The part of the `yaml` package that merging a text's front matter needs. |

It does not read or write files, take locks, notice changes from outside or render: the first three are the book store's.
Every other operation is refused as `UNSUPPORTED_OPERATION`. The template still has to be run
in JavaScript to learn what it declares.

`Sources/BookRules` puts the core behind the book store: `SwiftBookRules` hands back the changed files, and the `LiveBook` with them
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
- `StateBlob` is a snapshot, `CommitHeader` a commit, each in [two versions](#two-versions-of-the-sync-format), `RemoteRecords.swift` the other records and the keys. `StateBlob.book` and `SyncState.portable` are the `BookVersion` that `mergeBooks` takes.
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

### The golden cases

The rules were written in TypeScript first, for the Electron app. The Swift tests replay golden cases that this code produced and compare every answer, refusal
and written file byte for byte. The scripts that wrote the cases went with the Electron app (#794), so **the files in `Tests/BookCoreTests/Fixtures` are the
specification now**: nothing writes them again, and a test that fails on one says that the app no longer treats a book as it did. The commands and the merge in TypeScript are gone
(#873): `UnitTestReplayTests` replays what their unit tests asked of them, from `Fixtures/unit-tests`, and [Rule coverage](../docs/development/rule-coverage.md) says where each
of those tests went. The rules in `src/` that the pages use (which layouts fit, what a gesture changes) are still there; a change of one of them is made in Swift too, with a test in each language.

```sh
IMAGEFLOW_FULL_TESTS=1 swift test --package-path mac --filter 'BookCoreTests|BookRulesTests|EditingTests'
```

The tests need neither Node nor network. The fixtures hold only the sample books and made-up ones. **Never commit cases of a real book.** The folders named by
`IMAGEFLOW_BOOK_GOLDENS` are replayed too, for cases that were made of a copy of one earlier; of those the tests report only how many differ, never their content.

`PortabilityTests` fails on any import other than Foundation, and in the full run type-checks the core for the iOS Simulator where Xcode has that SDK
(skipped elsewhere). That is not a build for iOS.

### Adding a command

1. Write `Sources/BookCore/Commands/<Name>.swift` with a `BookCommand`: its name, its fields (`OperationShape`) and `run`.
   `run` finds and changes things only through `CommandRun`, which checks each changed sheet. What several commands of one group need goes into a file of that group, as an extension of `CommandRun`.
2. Add its line to the list of its group (`SpreadCommands.swift`, `ValueCommands.swift`, `BoxCommands.swift` or
   `SourceCommands.swift`), in alphabetical order.
3. Write its tests in Swift, for accepted and refused operations, Undo included. The golden cases have only the commands there were when they were written.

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
`Sources/BookCore/Panels/` computes what the window's panels show from the book, its template and the selection. See [The layout picker and the Inspector](#the-layout-picker-and-the-inspector). `LiveBook.inspector(of:onPage:photos:)` is `inspectorModel` of `src/inspector-model.ts`, so it has the sections, groups and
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
| `RemoteCache` | What is kept of a remote. `FileRemoteCache` keeps it between launches, for iCloud ([below](#what-is-kept-for-the-next-start)); otherwise it is in memory. |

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
| `CloudKitEntitlements` | Whether this process may use CloudKit: on the Mac from its own entitlements, which on an iPad no process can read. There the app says in its Info.plist what it is signed with: `ImageFlowCloudKitContainer`, and `ImageFlowCloudKitEnvironment` (`Production` where it is left out). Only a build signed with the entitlements may have these keys, as nothing can check them. **A `CKContainer` in a process without them ends the process**, so `CloudKitSyncStore.iCloud()` and `SystemCloudKitDatabase.open()` look first and throw `unavailable`. |

- *Account.* `SyncRemote(store, beforeCommit: store.accountCheck(for: user))` with the `userRecordID` that the sync began with. After `accountChanges`, compare `userRecordID`: CloudKit also says so when nothing changed.
- *Retries.* `requestRateLimited`, `zoneBusy`, `serviceUnavailable` and `networkFailure` are sent again, five times in all, after the time CloudKit names. A wait of more than a minute is left to the caller (`retryAfter`).
- *Lost replies.* If a put is retried and finds the object there with the SHA-256 it sent, it answers `created`. The Electron app answers that it existed.
- *Pushes.* `subscribe()` saves the subscription. The app has to register for remote notifications and ask `CloudKitSyncStore.isNotification`.
- *Downloads* are checked against the record's SHA-256 before they replace the file. `get` is not checked; `SyncRemote` checks blobs, and skips a commit that is not whole.

- *Limits.* CloudKit takes 400 records in a request. A larger batch is `declined`, as is one that CloudKit itself finds too large (`limitExceeded`), and `SyncRemote` halves it.
- *Writes to a zone go one after the other.* Each takes over half a second, whatever is in it and however many are sent at once. So what is small goes in batches of up to 50 objects and 1 MB, one batch at a time: the files of a book, and its
  previews (`SyncRemote.putPreviews`). Reads are not held up like that: previews, files and originals come down six at a time.
- *Cancelling.* An upload that is cancelled at its very end may be there, whole, although the call says that it was cancelled.

`swift test` never reaches the real CloudKit. [`node mac/checks/icloud.mjs`](../docs/development/icloud-sync-test.md#the-automated-check) runs `ICloudTests.swift` with it, in the Development environment.

### What is kept for the next start

`FileRemoteCache` keeps two files for each book in `sync-index/<remote>` of the `--user-data` folder: `<book>.index.json`, the key index with the change token it goes with, and `<book>.commits.json`, the commits as they were read. So a start
asks iCloud only for what changed since the last one, and reads no commit twice. Only stores with a change feed have an index: a folder is listed each time, and nothing is kept of it.

A file begins with the SHA-256 of the rest and names its format (`version`), remote, account and book. One that is missing or damaged, or of another format, remote, account or book, does not count: the book is listed in full, and the file made anew. The same
goes for a token that iCloud no longer takes, which is also its answer when the zone was deleted and made again. When the zone is gone, or the book was deleted from sync here, both files of the book go, and the files of another remote go when this one is first written to. The folder can be deleted at any time. Older builds and the Electron app do not look at it.

An index that was kept is as old as the last launch. *Nothing is decided by it alone*:

| Who asks the index | Why an old one does no harm |
| --- | --- |
| The commits of a book, its objects, what it takes up (`commits`, `objects`, `usage`) | The kept index is first joined with what the feed has since its token. If the feed cannot be asked, the call fails, and nobody sees the index. |
| Whether a file, a preview or a cover need not be sent (`lists`), which originals are there (`listed`) | Says no until this launch has asked the feed, as each step of a sync does first. A no costs a request to store what is there already, which changes nothing. |
| Previews that are listed (`putPreviews`) | They are read back. One that is gone is sent. |
| Whether a book may have a tombstone (`mayHaveTombstone`) | It uses only what this launch found within the last five seconds. |
| Clean Up | Forgets the index of every book before it plans and again before it deletes. The objects are listed from the store besides, and a book is left alone if a commit is listed that could not be read. |
| Delete from Sync | The warning compares the commits with a listing of the store, and the deletion deletes what such a listing has. |
| What this Mac has just stored (`noteStored`) | Counts at once, and is kept for the next start only when the feed has it, too. |

A kept commit is used only while the index has it with the same size and time, and its file is whole.

### Tests of the storage

`npm run test:mac:unit -- -only-testing:SyncTests`. `StoreConformance.swift` is the contract of a store: a new store subclasses it.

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

### Two versions of the sync format

A book in format 8 syncs in version 3 of the sync format, one of formats 1 to 7 in version 2, which ImageFlow 1.1 reads and writes ([ADR 0020](../docs/decisions/0020-sync-format-3.md)). `SyncVersion` says which rule applies. Version 2 is frozen: its
fixtures are its specification, and it gets no feature.

| | Version 2 | Version 3 |
| --- | --- | --- |
| Commit header | IDs in either case, any fraction of a second, a title of 400 UTF-16 units | IDs in lower case, milliseconds, a title of 400 characters, `bookFormat`; refused unless its bytes are the canonical form (RFC 8785) and a line feed |
| Snapshot | `StateBlob` version 1: the manifests with linked paths cut to file names (`PortableManifests`) | version 2: the manifests as they are, which must be a valid book |
| Revision | `StateRevision.inVersion2`, with the lowest format number; `ofBetaMerge` as 1.0.0-beta.32 wrote it into merges, only to compare with | `inVersion3`, without the format number and without the names of sources |

- *A book is compared with a commit by the rule of that commit's version* (`SyncState.isNamed(by:)`). So a conversion alone is no edit, and nothing is sent for it.
- *One commit of version 3 makes the book's history a converted one.* From then on this Mac makes no version 2 commit of the book. A merge converts its base and every side first, so all Macs that join the same versions make the same commit, whichever of them converted first.
- *A book of an earlier format that has nothing of its own is converted by the pull*, without a question. `BookSession.take` writes `locations.json` and that the user is to be told before the marker, and the version replaces the manifests as in any pull. So a cut leaves the old book with the
  same locations, or the new one.
- *One with changes of its own is not touched*: the outcome is `convertedElsewhere`, until the user has answered (`BookEditing.convertForSync`). Not Now writes nothing.
- *A book on the remote whose latest version is of version 2 is downloaded as it is*, and asked about before its first edit.

`FormatTransitionTests` has a test for each case, `NewestFormatTests` runs the engine's tests again with books of format 8, and `SyncVersionTests` has the fixtures.

### What is written, in which order

**A push**

| | Written | If it ends here |
| --- | --- | --- |
| 1 | The files the remote lacks, and the previews, under their digests, in batches that are stored whole or not at all | No commit refers to them. The next push finds them and sends only the others, or a clean-up takes them away. Of a preview that is there already, the bytes are read back, and the version names those. |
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
and imports neither AppKit nor CloudKit nor Network. [The app](#sync-in-the-app) creates it.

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

`AppSync` is there once and owns the scheduler; each window has a `DocumentSync`. What needs no AppKit is in `Sources/SyncSetup`:

| | |
| --- | --- |
| `NativeSettings` | `preferences.json` in the folder of `--user-data`: `agentAccess`, `sync` (`{"kind":"folder","path":…}` or `{"kind":"icloud"}`; absent is off), `syncedBooks`, the books that sync, at most 100, `formerSync`, the last five storages before, and `syncAutomatically` and `keepOriginals`, which are only there when turned off. Other keys are kept. |
| `SyncConnection` | The storage of a setting, or why there is none. |
| `SyncWords`, `SyncOffers` | A `BookSyncStatus` as label, tooltip and what a click does; which commands File → Sync offers. |
| `ConflictChoices`, `ConflictWords` | What is chosen for a divergence: a side for each conflict, by name; and what the sheet says. |
| `ConflictNames` (`BookCore/Merge`) | Where a conflict is, as the sheet says it: page numbers and the sidebar's name of a sheet, the template's label of a field or box, an asset's name. A sheet or asset that only another version has is named by that version, and one that none has by its ID. The agents' tool and the merge keep the names of the files (`MergeConflict.location`), as Electron shows them. |
| `ConflictResolver` | Carries out a decision about a divergence, and keeps it while it cannot be. No AppKit: the sheet and the agents' `resolve_sync_conflicts` both decide through it, never at the same time. |
| `SyncQuestion` | What is asked before a book is stopped, deleted from the storage or started anew, and when it does not open. |
| `BookList`, `StorageWords` | The rows of Synced Books; sizes and the clean-up plan in words. |
| `CoverPicture` | The cover of a version: the first sheet's preview, 320 px wide, its right half if that sheet is a spread. |

- **Settings → Sync** has Off and iCloud, and in a development build Folder, which is for tests and development ([ADR 0012](../docs/decisions/0012-sync-backend-and-library.md)); a release shows Folder only where one is set already. iCloud can be chosen only in a build with the entitlement. A folder inside a book is refused. A folder that is away is never made anew (`FolderStore(isExpected:)`): books say “Sync unavailable” until it is back.
- **A book syncs once File → Sync → Start Syncing is chosen for it.** Before that the user is asked to trust it, as its template runs on the other Macs.
  A new book starts by itself if the user has asked for that and its template is trusted; if the storage is not known yet or away, as soon as it is there, while the book stays open (`DocumentSync.startOnceItCan`). Electron also remembers that after the book was closed.
- **The status** is at the end of the status bar; a click syncs, opens Settings, or asks what the book waits for. File → Sync has the same and Sync Now, Download Originals and Stop Syncing.
- **The signals:** the window in front, wake, unlock, screens on, the network (only for iCloud), change notifications of iCloud, and the end of an agent's edits.
- **Opening** goes through `AppSync.opening`: `willOpen`, the session, `opened` or `failedToOpen`, with `fetchLostFiles` in between when files of a pull are missing. **Closing** (`ClosingBooks.prepare`): what is being typed is entered, `willClose` sends, and what was typed meanwhile is entered, too, right before the session closes; from there until then the window takes no keys and no clicks. A book that does not sync has nothing to wait for: its text is entered once, and its window is not blocked. Then `closed`, or `closeWasCancelled`. Quitting does so with all books at once, then `shutDown`. A book that was closing already ends that first, and if it stays open the app does, too. While the user is asked about one book the other windows are usable, and what was typed there is entered before the next attempt.
- **Books without a window** (`ClosedBook`) are opened with the same rules, facts and pictures. A launch syncs those in `syncedBooks`.
- **What the user is doing** holds back synced versions (`BookWindowController.isUserAtWork`): typing in the page or in a field, an open editor, a drag in a list, an export. Each calls `DocumentSync.lookAtWork` where it begins and where it ends, and nothing else has to; while a version is just being put in place nothing can be held back, so whatever comes with that calls it again. A field in which nothing was typed stops doing so after 10 s (`FieldHold`). A text or an editor that is open in the page holds them back until it is closed, as the page does not say whether something in it is not entered yet. Agents and queued edits do so through `EditQueue`. The automatic check of the book some seconds after a change enters what a field has, which ends that.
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

`SyncSetupTests`, `ConflictResolverTests`, `SyncStartAnewTests` and `SyncOptionsTests` have the logic without the app. The app itself was never run with iCloud: [the test with two Macs](../docs/development/icloud-sync-test.md#by-hand-with-two-macs) is the owner's, with `node mac/sign.mjs --development`.

`SyncPlanTests` has the times. `SyncSchedulerTests` and `ScheduledClosingTests` have Macs over one store and a time that only the test moves (`ManualTime`); `AppPicturesTests` has the engine with the real picture code.

## The edit queue

`Sources/Editing` (`ImageFlowEditing`) stands before the `BookSession` of an open book: `EditQueue.submit` takes an `EditRequest` from a panel, a menu or
the page, and answers `applied`, `unchanged` or `refused` with a message for the user. It needs neither AppKit nor the browser.

- *Order.* One edit at a time, Undo and Redo among them, in the order of the calls of `submit`.
- *Repeats.* A request has an `OperationID`. The same request sent again gets the first answer and changes nothing. A different one with that id is refused as `OPERATION_ID_REUSED`, so
  ids must be unique for as long as the book is open: a page that counts from 1 needs something of its own in them. The last 100 answers are kept; an older request is refused as
  `ALREADY_ANSWERED`.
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
- *Closing* is the session's and waits for the edits submitted before (see [What is shown and what is safe](#what-is-shown-and-what-is-safe)). The queue has nothing to be called for it.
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
  SDK's exact version, `Package.resolved` those of the others; `mac/build.sh` builds with these, and puts the licences into `Resources/licenses`. Of the packages it resolves, swift-log, swift-system, swift-crypto (Apple's CryptoKit here) and Yams with libyaml are linked, and swift-nio, swift-atomics, swift-collections and swift-asn1 are not. It answers `initialize`,
  `tools/list` and the skills by itself, also while the app is closed, and connects for each call.
- `Sources/AgentLink` (`ImageFlowAgentLink`) is both ends of the connection, without AppKit. The connection file and the messages are those of `desktop/mcp-connection.ts`:
  bridges of the Electron app reach this app too, and the helper that one. Once connected, the helper serves the tools as the app describes them, and
  tells its agent when they differ from its own.
- `AgentAccess` in the app has the switch and answers the tools. The switch is kept in `preferences.json`, apart from the Electron app's, in the folder that `--user-data`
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

## How the pieces work together

1. A book is opened by its `BookDocument`: `BookSession` reads it and takes its lock, `BookTemplate` compiles the template, and `TemplatePages` reads what it declares. The window shows the sheets
   the book has, with the previews kept from an earlier launch.
2. `SwiftPages` answers the pages. Previews are drawn two at a time in hidden pages: visible sheets first, then the
   selected one, then outwards. Sheets that still draw pictures are rendered again in pages of their own.
3. Selecting a sheet places the editor over it. Leaving it asks the page to finish, captures the live
   sheet as its new preview, and opens the next sheet. Only the latest selection opens.
4. Every edit, of a panel, a menu, the page or an agent, goes through the [edit queue](#the-edit-queue) to the session. The page and the panels show it at once,
   the sheets slide to their new places, and only the spreads whose output can have changed are drawn again.

Every replacement preview is decoded before it is installed, so neither the canvas nor the sidebar flashes a
placeholder.

## Menus, Settings and logs

- **The menus** are `MainMenu.swift`, in AppKit. Those of Book act on the selected spread whatever has the keys; Delete acts on a thumbnail that has them. Pages on the web are opened with `Outside`, which only notes them in a check. A shortcut of the Electron app that
  macOS uses otherwise has the one of macOS: the Inspector is ⌥⌘I.
- **What the Electron app kept in its windows' storage** (the sizes of its panels, the arrangement of each book's photos, a hidden cover) is not taken over: these begin as this app has them (#803).
- **Settings** is an AppKit window with toolbar tabs (`SettingsWindow.swift`) around SwiftUI panes of `ImageFlowUI` (`SettingsPaneView`, `AppSettingsState`): General, Sources, Sync and Agents. If there is no `preferences.json`,
  what is in the Electron app's `settings.json` is taken over once (`LegacyImport`, `ElectronSettings`), the update channel and whether to look for updates included, but not S3 storage, which this app does not have, nor sync while the Electron app still waits for an answer which books sync (`syncBooksUnchosen`).
  A damaged `preferences.json` is kept beside the new one as `preferences.damaged-<date>.json`, one that cannot be read is not written over, and `app.log` says so.
  `mac/run.mjs` gives a run settings of its own (`--settings DIR`), but with `--edit`: otherwise a try-out would use up the takeover.
- **Other apps** (the plugin folder of Lightroom Classic, the settings of Claude Code, Codex and Antigravity) are only reached through `OtherApps`, whose home a check replaces with `IMAGEFLOW_TEST_HOME`. ImageFlow is added by the app's own program where it has one (`AgentApps`).
- **Assets → Copy Imported Files into Book** is the book's own setting (`set_import_mode`, a command without a TypeScript counterpart).
- **The Dock** shows one share of all that is counted: originals prepared for an export, files being copied into a book, and downloads (`CombinedProgress`, drawn by `DockProgress`).
- **`app.log` and `sync.log`** are in `~/Library/Logs/ImageFlow`, the files the Electron app writes, too: starting and quitting step by step and what failed; how each sync ended. Help → Show Sync Log shows the latter in the Finder.

## Interaction notes

- A selected tile of the assets has a ring of 3 pt in the accent colour, grey while its window is not in use (`AssetTileRing`).
- The sidebar is 180–340 pt wide and the Inspector 240–360 pt, with at least 400 pt between them for the canvas.
  ⌃⌘S toggles the sidebar and ⌥⌘I the Inspector, each at the width it had; dragging an edge well past the minimum
  hides it too. ⌘1 focuses the sidebar. The rail of either (88 pt, pictures alone) is chosen in the View menu or by a
  long press of its button in the toolbar, never by dragging. The sidebar's button is over the sidebar while that is
  expanded, and at the leading end of the toolbar while it is hidden or a rail, which is no wider than the window's own
  three buttons. The Inspector's is at the trailing end, after the other buttons: the toolbar goes across the Inspector, which begins below it.
- A scroll of the canvas never selects a sheet: a click, the list and the keys do. The live editor stays on the selected sheet, also out of view; its edit bar
  is hidden until the sheet is back, unless one of its fields has the keyboard. Nothing changes a sheet that the user cannot see: whatever acts on the
  selected one first brings it into view (`BookWindowController.revealSelection`, which says what counts as in view). Delete, and any key for an open photo or element, only does that the first time;
  what is typed or pasted into an open text shows the sheet at once and goes in; a command, a setting or a click on the selected tile of the list shows it as it is carried out.
- The sidebar, the Inspector and the assets slide as they open, close or change their mode, all three for 0.25 s
  (`PanelMotion`); not with Reduce Motion, nor in the checks, which read the layout right after. The live sheet follows each step.
- A control of the sidebar, the Inspector or the edit bar keeps what is being entered (`SettingState`), whatever the
  book gets meanwhile: a text is committed on Return or as its field loses the focus, a slider as it is let go of, a
  colour and a date once the user pauses.
- The sidebar reaches from the top of the window to its bottom. The toolbar and the status bar go across the rest, above and below the canvas and the Inspector. ⌥⌘3 or the button at the left
  end of the status bar shows and hides the assets; its right click has the panel's modes.
- ⌘− and ⌘+ zoom the book, the middle segment returns to fit, ⌘0 does the same. The status bar says what is wrong with the book,
  spins while previews render or an edit runs, and names the selected spread.
- Keyboard: arrows, Home/End and Page Up/Down select; ⌥⌘↑/↓ move; ⌥⌘←/→ or ⌥⌘S swap; ⌘Z/⇧⌘Z undo and redo.
- While dragging over its own spread, the drag image shrinks to the grabbed page, which changes places with the other one when it is let go there. Escape ends a drag, and no other key does anything meanwhile.
- The list autoscrolls only within 28 pt of its edges, never while the pointer is over the dragged spread, and only
  after 0.35 s.
- Reorders slide for 0.3 s in the list and on the canvas; Reduce Motion turns that off.
