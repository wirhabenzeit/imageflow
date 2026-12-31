# The editor page in a WKWebView on iPadOS

**The code of this spike is not here any more** (removed after `8b1e2df7`, where all of it can be read). Only [`engines/Sources/join.swift`](engines/Sources/join.swift) is kept, which the measurements of [`webkit-print`](../webkit-print/README.md) describe. The file names and commands below are those of the removed code.

**Question.** Can an iPad app show and edit a book with the pages the Mac app has, in WebKit instead of the embedded Chromium: the app's own schemes, the page channel, touch and the keyboard, and sheets that look the same?

**Answer (29 December 2026): yes, with the page as it is and a short list of changes.** Nothing needs a second page, a server or private API. The list is under [What the iPad app has to do](#what-the-ipad-app-has-to-do).

Measured in the iPad Simulator (iOS 27.0, Apple silicon) against Chrome 159; the Mac app embeds Chromium 158. **Not on an iPad**: times and memory are of a Mac.

## What was built

`Sources/` is an iPad app on the package's `ImageFlowPortable` product: the real `BookSession`, rules, edit queue, pictures, `SwiftPages` and `PageChannel`, and templates that were compiled on the Mac (it has no compiler). New is only the engine, `WebKitEngine.swift`, about 300 lines. An HTTP server on the loopback lets the scripts here ask it.

## Schemes and network

| | |
| --- | --- |
| `imageflow-editor:` with `imageflow-render:` in a frame | Works: modules, fonts, pictures, `postMessage` between the two, `localStorage`, `crypto.subtle` (the pages are secure contexts) |
| Requests that failed, 56 sheets | 0 |
| `PUT` of a drawn picture | Text and bytes arrive whole (3 MB); a `Blob` arrives **empty**. `src/preview-picture.ts` sends bytes already |
| `fetch`, images, styles, sockets, beacons, popups, `eval` to elsewhere | Nothing arrives, already by the content security policy alone; the rule list (`Wall`) is a second wall |
| **WebRTC** | **Gets out**: 3 STUN packets per connection, past the policy and the rule list. [ADR 0006](../../docs/decisions/0006-template-capabilities.md) closes this in CEF with a preference WebKit does not have. Taking `RTC*` out of every frame before its scripts run: 0 packets in these tests, but **not enough**: a page that looks into a new `srcdoc` frame at once still finds them. With an origin of its own for the page as well: 0 of 69 ways, with public API ([`webkit-isolation`](../webkit-isolation)) |

## Page channel

| | |
| --- | --- |
| Round trip, 10 characters / 200,000 / 2,000,000 | 0.12 ms / 0.4 ms / 2.5 ms (median) |
| A template's frame posts as the page | It can reach the handler (`webkit.messageHandlers` is in every frame). `isMainFrame` and the origin tell it apart; it is refused |
| First sheet in a new view / the next ones | 1.7 s / 0.13 s, worst 0.16 s |
| Reload | Connects again by itself |
| Web process killed | Reported; loading again shows the sheet after 2.2 s |
| Memory after 18 sheets | App 0.4 GB, web process 0.5 GB (simulator) |

Connect on the page's `ready`, as `PageChannel` does. A `pageMayHaveChanged()` at `didFinish` is too early: the page has no answers yet.

## Touch and keyboard

Real touches and the on-screen keyboard, through the device tool.

| | As the page is | With |
| --- | --- | --- |
| Tap a photo: crop editor | Works | |
| Drag in the crop | Works, one edit | |
| Drag a photo to another box | Works; no `pointercancel` | |
| Undo, Done, the native edit bar | Work | |
| **Pinch in the crop** | **Nothing.** The page waits for ctrl-wheel, and takes either finger's moves for a drag | `gesturechange` told as ctrl-wheel, and no drag while two fingers are down: 1.60 for a pinch of 1.6 (`pinch.mjs`) |
| **Tap a text** | **The editor opens with no caret and no keyboard**; another tap is needed. Its frame loads after the tap has ended | One `callAsyncJavaScript` that focuses the field in its frame, which counts as the user's (`focusText`) |
| Keyboard after Done | Stays | `endEditing` (`endText`) |
| **Long press** | **No menu**: iPadOS sends no `contextmenu`, and it counts as a tap | A native long press that dispatches one: the page's own menu, 14 entries, and no tap (`held`) |
| Layout | 980 points wide, scaled to 0.83: `EditorPage.swift` names no viewport | A viewport `meta`: 810 points at scale 1 |

The keyboard covers nothing: SwiftUI makes the page's place smaller, the bar rides on the keyboard, and the page does not scroll.

## The same sheet in both engines

Every sheet of the five sample books, from the same bytes in the same viewport at scale 2: `node parity.mjs`.

| Book | Sheets | Lines | Line breaks elsewhere | Blocks with another number of lines | Largest shift of a line | Pixels off, median / worst |
| --- | --- | --- | --- | --- | --- | --- |
| calendar | 13 | 939 | 0 | 0 | 0.5 px | 0.4% / 0.5% |
| field-notes | 1 | 13 | 0 | 0 | 0.2 px | 1.6% |
| spread-starter | 17 | 181 | 1 | 0 | 0.5 px | 0.1% / 1.9% |
| starter | 18 | 181 | 2 | 0 | **4.4 px** | 0.2% / 6.9% |
| typography | 7 | 49 | 0 | 0 | 1.0 px | 0.6% / 2.3% |

Off is a pixel more than 32 of 255 away after a 3×3 mean. Apart from the fault below it is the edges of letters and of scaled photos.

**One fault, in WebKit** (`starter`: *Arriving*, *From the notebook*, *The last notes*). Before a heading with `column-span: all` the margin under the paragraph is lost, and WebKit may paint a slice of the text that follows in its place. It is not the template's: a few lines of HTML show it (`node quirks.mjs`). With the margin on the heading instead both engines agree, in one column and in two; making it padding helps in one column only. Checked on those few lines, not yet in the template or in `src/text-flow.js`.

**Line breaks** (`node lines.mjs`: 14 paragraphs of the starter at 60 widths, 5,500 lines). Hyphenated, 5.8% of the paragraphs break elsewhere and 0.5% have another number of lines; not hyphenated, 0.7% and 0.1%. The two hyphenate the test words, English and German, alike.

So a story that flows through several boxes can now and then turn the page a line earlier on the iPad. **The Mac's layout is the one that is printed**: export and the print check stay there, and the iPad is a very close preview.

CSS a template may use that Chrome 159 has and this WebKit does not: `initial-letter`, `corner-shape`, `hyphenate-limit-chars`, `font-variant-emoji`, `reading-flow`, `text-spacing-trim`. The other way round: `hanging-punctuation`.

## Against CEF on the Mac

The same book session, pages and preview renderer in one small Mac app (`engines/`), over the app's own `CEFEngine` or over `WebKitEngine.swift`. Apple M4 Pro, 48 GB; Chromium 158, the Mac's WebKit. Medians of three runs in alternating order; 18 sheets of `starter`, 13 of `calendar`; a live sheet of 1000 × 505 points at scale 2, previews 2000 pixels wide. Memory is the physical footprint of the app and every process it is responsible for.

| | starter: CEF | WebKit | calendar: CEF | WebKit |
| --- | --- | --- | --- | --- |
| Memory, one live sheet | 343 MB | **126 MB** | 346 MB | **118 MB** |
| Memory, all sheets seen | 387 MB | **226 MB** | 383 MB | **182 MB** |
| Memory, just after a preview of every sheet | 1068 MB | **584 MB** | 982 MB | **444 MB** |
| Memory, 8 s later | 640 MB | **335 MB** | 569 MB | **276 MB** |
| CPU in those 8 s | 197 ms | **39 ms** | 215 ms | **45 ms** |
| Engine start | 81 ms | 0 | 76 ms | 0 |
| Book open | **232 ms** | 322 ms | **156 ms** | 218 ms |
| First live sheet | 323 ms | 317 ms | **192 ms** | 306 ms |
| Another live sheet | **67 ms** | 183 ms | **67 ms** | 183 ms |
| … with the wait for frames cut to 20 ms (one run) | | 52 ms | | 53 ms |
| Preview, after the first | **183 ms** | 295 ms | **209 ms** | 407 ms |
| … of which the spike's own PNG encoder | | 186 ms | | 300 ms |

- **The memory** is saved outside the pages: the page processes are as large in both once all sheets were seen (157 and 165 MB). CEF adds its GPU and utility processes and a larger app process.
- **Another live sheet** is slower in WebKit because of waiting, not drawing. `src/render.tsx` waits for two animation frames twice (`settle`, `afterPaint`), and WebKit gives the frame that holds the sheet, which is of another origin, one only every 45 ms or so; Chromium one every 17 ms. The 20 ms cap only shows the size of it; whether the sheet is always painted by then was not checked, and CEF was not run with it. The Mac app now gets every frame: see [below](#what-closes-the-difference-in-showing).
- **The preview**'s page is ready equally fast (*Arriving*: 109 and 105 ms). WebKit's snapshot takes 10–14 ms; the PNG after it is made on the main thread by `NSBitmapImageRep` and is 2.6 times as large as CEF's. An app would take the image, or encode it better.
- Animation is even in both: 60 frames a second, worst gap 17 and 19 ms.

**Limits.** One Mac, a bench and not the whole app, no export. The screen was locked and asleep, so what reaches the screen, and 120 Hz, was not measured. For that WebKit's test switch `_setWindowOcclusionDetectionEnabled:` had to turn off its throttle for hidden windows: private, only in the bench. WebKit answers no `https`, so its pages have the app's own schemes, by two lines that `engines/build.sh` changes in its copy of `mac/Sources`.

```sh
cd engines && ./build.sh PATH/TO/.build     # a .build that mac/build.sh has made: CEF comes from there
node run.mjs starter 3 && node table.mjs starter
```

### What closes the difference in showing

Measured again with the Mac app's own WebKit pages (`mac/Sources/WebPages`; `GAP=app node run.mjs …`) beside the spike's, on an Apple M6 with 16 GB and a display of 60 Hz, the screen locked. Medians of three runs, in ms. The Mac is not the one named above, so only the columns of this table are to be set against each other.

| | starter: CEF | WebKit, the app's pages | WebKit, the spike's | calendar: CEF | the app's | the spike's |
| --- | --- | --- | --- | --- | --- | --- |
| Book open | 217 | 256 | 278 | 151 | 204 | 196 |
| First live sheet | 308 | **173** | 239 | 173 | 173 | 346 |
| Another live sheet | 67 | 67 | 133 | 67 | 82 | 133 |
| A sheet seen before | 67 | 67 | 133 | 67 | 67 | 133 |
| Preview, after the first | 179 | **159** | 261 | 209 | 215 | 361 |

- **Another live sheet is all waiting, in both engines**: four animation frames, which are 67 ms at 60 a second. WebKit gives a frame of another origin only 30 a second until the user has done something in it (`ThrottlingReason::NonInteractedCrossOriginFrame` in its source): 133 ms. (Why the frames above came 45 ms apart and not 33 was not looked for.) The frame that draws a sheet takes no clicks, so it stays held back. A script that the app runs in a frame counts as the user's doing, with public API: `WebEditorPage` runs an empty one in each frame as it gets a document (`lively`). The spike's own pages do not, which is the column beside. WebKit does not promise this; without it the frame is only slower.
  **What the frame gains by it** (`activation.swift`, a frame with `sandbox="allow-scripts"`, built with the SDK of macOS 27.3): `navigator.userActivation.hasBeenActive`, and nothing else. It is not active once the script has ended, and a new window, the file panel, moving the top page, full screen and sharing are refused as before. An app built with an older SDK may leave the frame active for some seconds; that was not tried.

  ```sh
  mkdir -p out && swiftc -swift-version 5 activation.swift -o out/activation && out/activation plain && out/activation lift
  ```
- **Fewer frames to wait for** make both engines faster. Tried with a patch of `src/render.tsx` that is not in the repository, one run each, another live sheet / a preview in ms:

  | The page waits for | CEF | WebKit, held back |
  | --- | --- | --- |
  | two animation frames, twice (as it is) | 67 / 179 | 133 / 159 |
  | two frames of the page, told by a new `ResizeObserver`, which WebKit does not hold back | 67 / 181 | 67 / 156 |
  | one such frame and the task after it, by which the frame is painted | 33 / 140 | 33 / 112 |
  | that only once: nothing before the sheet is measured | 17 / 120 | 17 / 98 |

  The last two change when a sheet is measured and when it counts as painted, for the print as well. What they gave the same as the wait as it is: every preview of `starter` and `calendar`, pixel for pixel, in both
  engines (18 and 13 pictures; a second run of the wait as it is gave the same too), and Chromium's PDF of `starter` on all 32 pages, 66 bytes of 121 MB apart. The export was no faster for them: the book is laid out in
  3.0 s either way. Not tried: a template that lays itself out over several frames, whether a live sheet is seen before it is painted (the screen was asleep), the repository's checks of the rendering, real books.
- **A preview** is no slower with the app's encoder (ImageIO, 8 bits, off the main thread) than Chromium's. With one PNG filter for all rows (`kCGImagePropertyPNGCompressionFilter`, "up") it took 136 ms in place of 156, for files 5% larger. On a Mac `takeSnapshot` paints anew, so the page's wait for a painted frame (33 ms) is not needed before it.
- **Book open** is 40 to 50 ms slower by the start of a web process for the page that reads what a template declares: a new web view has its document after 46 to 63 ms. In the Mac app Chromium reads the declarations. Making the rules for the network takes under 1 ms, and an empty document loaded meanwhile gained nothing.
- **A sheet of `calendar` that is shown for the first time** takes one frame longer in WebKit (82 ms); why was not looked for.

## What the iPad app has to do

1. Make an engine of `WebKitEngine.swift`: `PageTransport`, `HiddenPageHost`, scheme handler, rule list, **no WebRTC**.
2. `EditorPage.swift`: a viewport `meta`. Harmless on the Mac.
3. `src/CropEditor.tsx`: follow pointers by their id, and pinch with two.
4. The app focuses the text's frame when its editor opens, and ends the keyboard when it closes.
5. A native long press that asks the page for its menu, shown as a `UIMenu`.
6. The margin before a heading over all columns, in `src/text-flow.js` or the starter template.
7. Say in the iPad app that the Mac's layout is what is printed, or check there before export.

## Not answered

- A real iPad: speed, memory limits, ProMotion, Apple Pencil.
- A hardware keyboard (arrows, Delete, Escape, ⌘B) and a trackpad: the device tool sends neither.
- Dragging a photo in from the native side or another app, and the HTML5 drags in the page's popovers.
- The template's own editors, Quick Look, the presentation, and hidden pages for checks. PDF is measured in [`webkit-print`](../webkit-print).
- WebKit before iOS 27.0; the spike's minimum is 18.0.

## Running it

```sh
npm ci && npm run build          # in the repository
./prepare.sh && ./build.sh       # out/Spike.app, for the simulator, without Xcode's project
```

Install and open `out/Spike.app` in a booted simulator (`./run.sh <agent-device command>` does both), then `node parity.mjs`, `parity-report.mjs -v`, `quirks.mjs`, `lines.mjs`, `channel.mjs`, `rest.mjs <device id>`. `call.mjs` asks the app anything `ControlServer.swift` answers. `touch.mjs` says what the page saw of a touch; `tap.sh` expects the device tool as `out/ad`.
