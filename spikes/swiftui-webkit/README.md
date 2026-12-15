# Spike: a SwiftUI shell that renders a book with WebKit and exports a print PDF (#519)

Run on 15 December 2026 on Apple Silicon, macOS 27.2, Swift 6.4, against Electron 45's Chromium as the app exports today. The question: can a minimal native shell (SwiftUI + `WKWebView`) present an ImageFlow book with the app's own renderer and export a PDF that passes the app's print preflight, using #519's per-page `createPDF(rect:)` and post-processing? The book is the starter sample (`sample/starter`, "Along the coast": 32 pages, 216 × 216 mm with 3 mm bleed, 9 photos up to 6000 × 4000, Source Serif 4 and Inter). Items marked *Open* were not tested.

**Outcome.** The shell works end to end: it renders the book with `src/render.tsx` unchanged, and exports 32 pages that pass preflight, with page boxes exact to the point and every photo at Chromium's resolution, in 15 s. At first `src/text-flow.js` left three texts out in WebKit; with the change in section 4 it flows every text, and both engines put the same words on the same lines, apart from one hyphenation. WebKit's PDF also printed the cover's fading scrim as solid black; the shell now redraws such gradients as images before printing (section 5), and the cover matches Chromium's. What still differs is WebKit's own (section 6): some hyphenation, and the margin before a head that spans the columns.

## Files

| File | What it is |
| --- | --- |
| `dump-book.ts` | Loads a book with `loadProject` and writes what an export frame asks for: `renderData` (`data.json`), the compiled template (`template/`), and each photo's original and the bundled font names (`book.json`). The shell needs no Node at render time |
| `Shell/` | The SwiftUI app (Swift package, `ImageFlowShell`) |
| `Shell/…/BookServer.swift` | A `WKURLSchemeHandler` for `imageflow://render`: the page and its assets from `dist/`, `/data`, `/template/…`, and photo renditions made with ImageIO (`(turned/…/)photo/<id>/<width>`, mirrored then turned, resampled, JPEG Q95) as `desktop/photos.ts` makes them with sharp. Proxies for export (below) |
| `Shell/…/Exporter.swift` | The export: a hidden `WKWebView`, the render status, translucent gradients flattened (`Flatten.swift`), then per `.if-print-page`: scroll into view, decode its photos, two animation frames, a 1 × 1 snapshot after screen updates, `createPDF(rect:)`. Then `postprocess.ts` |
| `Shell/…/Flatten.swift` | The script that redraws each CSS `linear-gradient` with a translucent stop on a canvas and swaps it in as a PNG, and reports the gradients it cannot redraw (section 5) |
| `Shell/…/ShellApp.swift`, `main.swift` | The window: the book's print pages, a Spreads/Cover switch, zoom, Export PDF, and the post-processor's report. `--export` runs headless |
| `postprocess.ts` | `printBook`'s second half for WebKit: each page scaled from CSS pixels onto the exact page size with Media/Crop/Bleed/TrimBox (`trimBox`, `coverTrimBox`), photos replaced (below), `preflightPage` from `desktop/export.ts`, and a check that every photo the page shows is in WebKit's PDF |
| `chromium-baseline.ts` | The same book exported the app's way, in Electron: `loadProject`, the same routes, `photoFile` and `printBook` |
| `compare.mjs` | Renders two PDFs with Poppler and reports the difference page by page |
| `run.mjs` | Bundles a step with esbuild and runs it (`dump`, `sample`, `postprocess`, `chromium`) |
| `Shell/…/WebKitPage/main.swift` | A `WKWebView` driven by JSON lines on stdin (load HTML, evaluate a script, `createPDF` a rectangle), for running page checks in WebKit |
| `transparency.mjs` | A scrim written 17 ways (CSS gradients, `mask-image`, SVG, canvas, PNG, and CSS gradients after `Flatten.swift`), each printed with `createPDF`, sampled against the colour it should have, with what the PDF draws it with |
| `flow-check.mjs` | Runs `scripts/check-flow.mjs` unchanged in WebKit (through `WebKitPage`, standing in for Playwright's page) or in Electron's Chromium, or `flow-stress.mjs` in either |
| `flow-stress.mjs` | check-flow's randomized chains under book-like styles: paragraphs with a bottom margin (the starter's `.reading`), two columns, justified hyphenated text, heads that span the columns. Counts per style: emptied boxes, clipped characters, content changes, rule violations, and the characters the boxes hold |

```sh
npm ci && npx vite build                                              # dist/, which the shell serves
node spikes/swiftui-webkit/run.mjs sample .build/swiftui-webkit/starter  # copy the starter book and dump it
(cd spikes/swiftui-webkit/Shell && swift build -c release)
spikes/swiftui-webkit/Shell/.build/release/ImageFlowShell .build/swiftui-webkit/starter                 # the window
spikes/swiftui-webkit/Shell/.build/release/ImageFlowShell .build/swiftui-webkit/starter --export out.pdf # headless
node spikes/swiftui-webkit/run.mjs chromium .build/swiftui-webkit/starter chromium.pdf                    # baseline
node spikes/swiftui-webkit/compare.mjs out.pdf chromium.pdf
node spikes/swiftui-webkit/flow-check.mjs webkit            # scripts/check-flow.mjs in WebKit (chromium: in Electron)
node spikes/swiftui-webkit/flow-check.mjs webkit stress 80  # flow-stress.mjs, 80 chains per style
node spikes/swiftui-webkit/transparency.mjs                 # how WebKit's PDF draws transparency
```

The shell runs from the repository root (or `--repo`): it serves `dist/` and calls `run.mjs postprocess` with Node. `ELECTRON=…` points the baseline at an Electron binary if this checkout has not downloaded one. Debugging: `SHELL_TRACE=1` (per-page timings, the frame's console), `SHELL_EVAL='<js>'` (an expression in the export frame), `SHELL_SNAPSHOT=<png>` (the window's preview once rendered), `SHELL_FULL_PHOTOS=1` (no proxies), `SHELL_OCCLUSION=1` (leave WebKit's occlusion detection on), `SHELL_KEEP_GRADIENTS=1` (print gradients as WebKit does, unflattened).

## 1. Serving the renderer

`src/render.tsx` runs unchanged, as in `spikes/cloudkit-web`, but a scheme handler is simpler than that spike's service worker: WebKit sends every `imageflow://render/…` request to Swift, the custom scheme is a proper origin (module scripts, `fetch`, dynamic `import()` of the template all work), and the handler could set the app's CSP header. The dump takes 0.3 s; the shell's handler is about 120 lines. *Open:* the CSP and network approval (ADR 0006), `<RenderedImage>` pictures (`/picture/…`, 404 here as in the cloudkit-web spike), HEIC and other formats that need `desktop/photo-decode.ts`.

## 2. Exporting with WebKit: what it took

| Step | Starter book, 32 pages | Note |
| --- | --- | --- |
| #519 as written: alpha-0 window, decode, wait, `createPDF(rect:)` per page | Hung on the first page | `requestAnimationFrame` never fires: macOS reports the window occluded and WebKit stops painting frames |
| + 500 ms fallback for the frames | 83 s WebKit + 40 s post-processing; 216 MB | Pages 20 and 26 (the left halves of two-page photos) came out blank, and the cover photo cut off two-fifths of the way down. WebKit embeds every photo as a decoded 6000 × 4000 FlateDecode bitmap: 918 MB of pixels before #519's re-encoding |
| + `-[WKWebView _setWindowOcclusionDetectionEnabled:NO]` (SPI) | Pages paint in 9–150 ms | Still 50 s in WebKit: `createPDF` compressing the bitmaps |
| + the shell's own JPEGs in place of WebKit's bitmaps, one object per photo | 134 MB; post-processing 7–15 s | Matched by pixel size and a 16 × 16 thumbnail; bitmaps WebKit passed through as JPEG are matched by their bytes |
| + **proxies**: WebKit gets a JPEG about 1024 px wide for each rendition, the PDF gets the rendition | **11 s WebKit + 2.5 s post-processing; 133.4 MB** | The blank halves are gone. A PDF image fills the unit square whatever its pixel count, so swapping a proxy for its rendition changes nothing on the page. Each proxy has a width of its own (1024 + n), so the renditions of one photo at two sizes, which look alike, are not confused |

The proxies also answer #519's "double JPEG" caveat: the print PDF carries the same rendition bytes Chromium's would (Chromium passes the JPEG through), not WebKit's decode encoded again.

## 3. Result against Chromium

| | Chromium (`printBook`) | WebKit shell |
| --- | ---: | ---: |
| Time (load, render, print, check) | 7.7 s | 15.3 s (11.7 s WebKit, 3.6 s post-processing) |
| Pages, page size | 32, 830.55 × 839.06 pt | 32, 830.55 × 839.06 pt (scaled by 0.7503 from WebKit's CSS pixels) |
| PDF | 134.0 MB, 27 JPEG images | 133.4 MB, 27 JPEG images |
| Photos per page | | Identical pixel sizes on every page (one differs by a row of rounding, ImageIO against sharp). WebKit also references the facing page's photo on pages where it is clipped out of sight: one shared object, no extra bytes |
| Preflight (`preflightPage`) | Pass | Pass: fonts embedded TrueType subsets of the bundled fonts, no Type 3, no transparency found |
| Render errors | None | None (before section 4's change: 3 × "Text … does not fit") |
| Cover scrim | Image with a soft mask, alpha 0.85 | The same, after `Flatten.swift` (before: a plain shading, printed black) |

Page by page (`compare.mjs`, 24 dpi; "off" = pixels more than 48/255 apart), with section 4's change: 24 pages under 1 %, pages 6, 13, 25 and 28 1.6–3.1 % and pages 7, 18 and 30 5.6–10.3 % (the same words on the same lines, set about 1.2 pt lower; one hyphenation and the margin before a spanning head move the lines after them). Page 1, the cover, is 0.4 % off with its gradient flattened, 37 % without. Before the change, page 7 was empty where Chromium sets two columns of text.

## 4. A WebKit-safe text flow

**What went wrong.** The app flows every text with the `columns` strategy of `src/text-flow.js`: the box becomes a multi-column container of its own size, the browser fragments the content, and the break is the first character that lands in an overflow column. The engine took the box's scroll size as the sign that the content overflows. WebKit overstates it: it opens an empty overflow column for the bottom margin of the last block, and after a head that spans the columns (`column-span: all`, the starter's `.reading h2`). In the starter, a box 869 px wide reported a `scrollWidth` of 1761 while its last character sat 535 px down a 650 px box. The engine then looked for the character in the overflow column, found none, returned the content to the queue and left the box empty; the next boxes did the same, and the text was reported as not fitting. Where it did find a break, the phantom made it give up line after line until the scroll size fitted, so WebKit's boxes held less text.

**The change** (`src/text-flow.js`, about 50 lines). Overflow is decided by where the content is, which both engines report alike: when the scroll size says the box overflows, the engine checks the end of the content: its last visible character, or its last element without text (a picture, a rule), and the fragments of the elements that hold it, whose padding or border may spill. Content is laid out in order, so if its end is inside the box, all of it is. `columnsBreak` also takes a character below the box as the break, since WebKit lays what follows a spanning head out in a row of columns under it. The scroll size is still checked first, so a box that fits costs no more than before. `scripts/check-flow.mjs`'s "clipped box" check had the same assumption and now checks characters and pictures instead of the scroll size.

**Checks**, Chromium and WebKit, through `flow-check.mjs`:

| | WebKit before | WebKit after | Chromium before and after |
| --- | --- | --- | --- |
| `scripts/check-flow.mjs` (120 Markdown + 60 composed chains, rules, numbering) | Pass (boxes gave up lines) | Pass | Pass |
| Stress, spanning heads, 2 columns (80 chains × 6 boxes) | 41 boxes emptied, 29 empty boxes mid-chain | None | None |
| Characters placed, check-flow styles | 304 275 | 305 855 | 305 855 |
| … paragraph margins | 295 062 | 303 082 | 303 082 |
| … margins, 2 columns | 307 703 | 311 196 | 310 690 |
| … margins, justified, hyphens | 296 152 | 304 530 | 304 517 |
| … margins, 2 columns, spanning heads | 269 918 | 305 287 | 304 406 |
| Starter book | 3 texts not fitting | Every text flows | Unchanged: no page differs at 24 dpi |

No clipped character and no content change in any style in either engine. Each engine had one or two "heading at end" or orphan cases per 80 chains in the stress styles, before and after (the stress styles differ from check-flow's own; not followed up). Characters placed match exactly where line breaks are a matter of font metrics, which both engines read from the same WOFF2; they differ by up to 0.3 % with two columns and spanning heads, where the engines balance and break columns differently.

On the starter book, pages 6, 7, 18 and 30 have the same number of words on every line in both engines; the remaining differences are WebKit's own (section 6).

## 5. Transparent gradients

The starter cover's `.shade`, `linear-gradient(rgba(0,0,0,0), rgba(0,0,0,.45))` over the photo, is right on screen but came out of `createPDF` as solid black over the lower 55 % of the cover. `transparency.mjs` prints a scrim in 17 ways over an orange base and samples the top, middle and bottom against the colour it should have (worst channel off, of 255):

| Written as | Worst Δ | WebKit's PDF draws it with |
| --- | ---: | --- |
| CSS `linear-gradient` whose alpha varies (`rgba(…,0)`, `transparent`, `rgba(…,.1)` → `.45`; over a div or a JPEG) | 199–220 | a plain shading (`ShadingType 2`): the colours, no alpha |
| black with a `mask-image` gradient | 220 | the same |
| SVG `<linearGradient>` with `stop-opacity` | 220 | the same |
| a constant alpha: `rgba(0,0,0,.45)`, `opacity: .45`, an opaque gradient with `opacity` | 1 | an alpha in the graphics state |
| a canvas, or a PNG `<img>`, of the same gradient (also over a JPEG) | 1 | an image with a soft mask |
| CSS gradients flattened by `Flatten.swift`: the starter's, `to top` with three stops, `135deg`, stops in px | 1 | an image with a soft mask |

So WebKit's PDF loses any alpha that varies across a gradient, whatever writes it: masks and SVG, the ways a template could write it instead, fail the same way. A constant alpha and an image with alpha survive, and an image with a soft mask is what Chromium writes for the same CSS.

The shell therefore flattens before it prints (`Flatten.swift`, about 130 lines of page script): every element in a print page whose background has a `linear-gradient` with a translucent stop gets that layer drawn on a canvas, at the element's size, with the CSS gradient line (angle or `to` side/corner, stops in % or px) and swapped in as a PNG data URL. Other layers stay as they are. On the starter this flattens one gradient; the cover's scrim is then written as an image with a soft mask and alpha 0.85, as in Chromium's PDF, and the page is 0.4 % off Chromium's instead of 37 %. It costs a few milliseconds.

What it does not redraw it reports, and the post-processor lists each as a preflight-style issue: radial and conic gradients, gradient layers with their own size, position or repeat, `mask-image` gradients, and SVG stops with `stop-opacity` below 1. Radial gradients and sized layers could be drawn the same way; masks and SVG would need the element rasterized, which WebKit cannot do from page script. A template rule against those would be the simpler answer. The canvas is drawn at one pixel per CSS pixel (about 96 dpi on the page); a smooth scrim does not need more, but a gradient with a hard stop would show the resolution.

## 6. What WebKit gets wrong, which the shell cannot fix

- **Hyphenation.** WebKit hyphenates with the system's dictionaries, Chromium with its own: on page 30 WebKit breaks "Leav-ing" where Chromium does not, which moves the lines after it. A template that sets hyphenation itself (soft hyphens from one dictionary, with `hyphens: manual`) would set the same breaks in both.
- **Margins before a spanning head.** WebKit drops the bottom margin of the paragraph before a `column-span: all` head (the starter's "Afterwards"); Chromium keeps it.
- **Baselines** sit about 1.2 pt lower in WebKit's PDF.
- **Text extraction.** WebKit's per-page TrueType subsets map ligatures badly (`fi`, `fl`, `ft`, `fj` extract as `=`, `1`, `6`, `?`), as #519 found; the print is right, copying and searching text in the PDF is not.
- **`NSPrintOperation` and `@page`** (#519) were not used: per-page `createPDF(rect:)` gives exact pages and no blank ones.

## 7. Open

- Covers: the starter's format has no cover layout ("Choose a cover layout for this format" in both engines), so `--cover` is untested; the post-processor handles it as `printBook` does.
- A book with formats that forbid transparency, maps and other `<RenderedImage>` pictures, HEIC photos, photos with EXIF orientation passed through, CMYK, and print-house RIPs against WebKit's per-page TrueType subsets (MacRoman and WinAnsi, several subsets of one font per page).
- iOS/iPadOS: the shell is AppKit; `_setWindowOcclusionDetectionEnabled:` is macOS SPI, so an iOS export needs #519's on-screen alpha-0.01 view and its own check that animation frames run. The post-processor is Node (`pdf-lib`, `sharp`) and would have to be ported to Swift.
- The SPI: a shipping app would need a public way to keep a hidden web view painting, or an on-screen view behind the window.

## Effort

The shell, the dump, the post-processor and the baseline took about a day of spike work, the WebKit-safe text flow and its checks most of another. What a production WebKit export would still need, apart from porting the engine (`desktop/`) to Swift:

- hyphenation the template or app controls, so both engines break words alike (section 6), and a check of existing books against WebKit's layout;
- the gradient flattener extended to radial gradients and sized layers, and a template rule against gradient masks and SVG `stop-opacity` (section 5);
- the post-processor in Swift (a small PDF object writer: page boxes, image swap, dedup, preflight);
- the cover, network origins, `<RenderedImage>`, HEIC and colour checks above.

## Recommendation

A SwiftUI shell can host the renderer as it is, and WebKit's PDF can be made print-ready by post-processing: exact boxes, Chromium's photo bytes, a passing preflight, in under twice Chromium's time. The text flow no longer depends on the engine: with section 4's change it fills boxes in WebKit as in Chromium, and the starter book sets the same words on the same lines in both, apart from one hyphenation. That change is worth taking on its own, since Chromium's result does not change and the flow stops relying on a scroll size the CSS specification leaves to the engine. WebKit's PDF loses gradient transparency, but redrawing the gradients as images before printing restores it and gives the same PDF structure Chromium writes. What remains between the engines is smaller and nameable: hyphenation and the margin before a spanning head. Hyphenation the app controls would remove the largest of these. Unless an iPad editor makes WebKit necessary, keep Chromium for layout and export (#519's conclusion); if one does, this shell, the post-processing and the flow change are where it would start.
