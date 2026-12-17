# Embedded Chromium on macOS (#519)

This experiment keeps the AppKit sheet stack from the native canvas spike.
The active sheet hosts a windowed CEF browser directly in the document view.
With `--node`, a standalone Node worker owns a disposable starter book,
compilation and saves. The default launcher still uses the hidden Electron
service so the original experiment can be repeated.

## Local development

Use an Apple Silicon Mac with Xcode, the repository's Node version, and npm
dependencies installed. From the repository root:

```sh
node_modules/.bin/vite build
node scripts/stage-desktop.mjs
node spikes/cef/run.mjs --node  # AppKit + CEF + standalone Node
node spikes/cef/run.mjs         # original hidden Electron service
```

The build downloads the CEF arm64 minimal distribution from the public CEF
build archive, verifies its SHA-256 and builds a development app under
`.build/cef-canvas`. The SDK is pinned to Chromium 156.0.8078.80, matching
Electron 45.2.3. The SDK, browser framework and starter artwork are generated
locally and should not be committed. This build is for local testing only.

The selected spread becomes interactive automatically. Scroll to another
spread and pause, or click it to select it immediately. When the status says
the spread is ready, click a photo or a title. Use React's own toolbar to
finish an edit. Changing spreads also asks the editor to commit. Cmd-Q
discards the temporary book.

AppKit retains control of ordinary wheel scrolling even over the embedded
view. The editor stays mounted between selections. CEF's React adapter
uses the existing two-frame revision handoff so text remains visible during
photo decoding and text flow. Unchanged spreads with existing artwork skip preview capture.
A changed spread still needs a full preview for the native scroll view.

## Progressive previews

With `--node` and an empty cache, the first sheet renders at 2400 px before
the editor mounts. The starter uses one sheet size throughout. The canvas
uses that first image to reserve space for all remaining sheets so scrolling
and selection work immediately. Mixed-size books would need per-sheet sizes.
A temporary CEF browser runs alongside the editor, using a single navigation
history entry. After each capture it checks the current viewport, fills
visible gaps, backs the selected sheet and then renders nearby sheets in
order of distance. Work pauses between captures during a switch.

A live snapshot supplies the preview if the user edits a sheet or leaves it
before the background pass reaches it. A revision and image check prevents
an older capture from overwriting the live result. The temporary browser
closes after the pass. Previews persist in `~/Library/Caches/ImageFlowSpike/previews`
(override with `CANVAS_PREVIEW_CACHE`), keyed by content revision, template
hash, spread and sheet index.

## Comparing with Electron

After the Vite build and desktop staging above, run the following on macOS.
Staging supplies the native ImageIO addon to Node as well as the Electron baseline.

```sh
bash spikes/cef/build.sh
node spikes/cef/benchmark.mjs electron cef cef electron electron cef
```

Each argument launches one fresh app and emits a JSON line. Use `VERBOSE=1`
for native logs. To isolate the cost of generating previews, optionally run
`node spikes/native-canvas/capture.mjs .build/bench-fixture` once, then
`node spikes/cef/benchmark.mjs cached`. The latter uses prebuilt PNGs and
excludes their generation time. No Electron process runs during that CEF test.

Both apps open disposable copies of the Photobook starter directly, use an
1100 × 840 point content area and select sheet 4. After five seconds the
harness records `first`, alternates between sheets 2 and 4 six times with a
600 ms pause after each selection, then waits another five seconds for `last`.
The first visit to sheet 2 can incur extra work. The macOS helper reads
`ri_phys_footprint` in bytes from every live process in the app tree. The
reported totals are sums in MiB, including GPU helpers and the Node service,
excluding the benchmark driver. Progressive runs also record
`duringPreviews` after seven background sheets. None of these samples is
a peak measurement.
The harness rejects unexpected Electron descendants in a CEF run.

`firstPreview` and `allPreviews` mark the first image and the end of the
background pass in milliseconds from launch. The benchmark verifies that
the editor opened between them and all 17 PNGs exist before cleanup.
`launch` measures milliseconds from launch through first live sheet readiness.
Electron starts under Playwright with a prepared book and fresh profile. CEF
also builds the Node backend and copies the book inside the timed interval.
`switches` measures selection to the current live iframe being ready in
Electron, and selection through finish and editor acknowledgement in CEF.
These endpoints approximate editor availability. They cannot establish
display latency, scrolling smoothness or dropped frames. The prototype omits
production features including full book diagnostics and parts of the UI.

### Cache, idle esbuild and windowless results on 2026-12-17

Three launches per mode, run sequentially with `BENCH_DETAIL=1` and
`IMAGEFLOW_ESBUILD_IDLE_MS=5000` (production default 30 s) so the idle stop
lands before `last`. Electron was restaged with the same esbuild change.
Medians; `-v3` rows in the raw samples.

| Mode | Editable ms | All previews ms | Peak MiB | First MiB | Last MiB | Switch ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Electron | 7385* | | | 741 | 722 | 194 |
| CEF, empty cache | 2363 | 7882 | 1074 | 798 | 515 | 208 |
| CEF, warm cache (`warm`) | 1204 | from cache | none | 456 | 529 | 208 |
| CEF, empty cache, `CEF_PREVIEW_OSR=1` | 1352 | 6810 | 995 | 913 | 723 | 209 |

\* Electron launches ranged widely; compare its memory, not its launch time.

The warm cache never creates a preview browser, so the transient peak
disappears on every launch after the first. Stopping the idle esbuild
service removes about 80 MiB from both apps. The windowless preview browser
saves little at peak (GPU helper 416 vs 448 MiB) and its renderer survives
the preview pass (8 processes at `last`), so it is not worth pursuing.

### Progressive results on 2026-12-17

Same machine and harness, three empty-cache launches after progressive
previews landed. Medians of three; switch time pooled over 18 selections.

| Mode | First preview s | Editable s | All previews s | During MiB | First MiB | Last MiB | Switch ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| CEF + Node, progressive | 1.05 | 1.49 | 6.76 | 998 | 785 | 572 | 194 |

The editor becomes usable about 4.5× sooner than the sequential empty-cache
run (6.70 s). While the temporary preview browser runs, the tree briefly
exceeds Electron (907–1061 MiB versus 849 MiB); after it closes, memory
settles 33% below Electron. The first trial's 2.9 s first preview included
a cold build cache. Switching now matches Electron (194 versus 195 ms).

### Original sequential results on 2026-12-17

Apple M6, 16 GiB, macOS 27.3, 2× display. [Raw samples](benchmark-results.jsonl)
include three launches per mode and six switches per launch. Footprints and
launch times are medians of three samples. Switch times are pooled medians
of 18 selections. The cached trials preceded integration of CEF capture.
The empty-cache trials ran together afterwards. Compare launch times
cautiously. Electron ranged from 1.59 to 7.60 s and cached CEF from 1.20 to
7.07 s. Empty-cache CEF ranged from 6.67 to 7.35 s.

| Mode | First MiB | Last MiB | Launch s | Switch ms |
| --- | ---: | ---: | ---: | ---: |
| Electron | 809 | 849 | 2.75 | 195 |
| CEF + Node, empty cache | 590 | 613 | 6.70 | 210 |
| CEF + Node, prebuilt previews | 523 | 593 | 2.24 | 209 |

Rendering 17 sheets took 5.61–5.75 s before the editor could open. In a separate
empty-cache smoke run, the edited sheet took 246 ms to recapture. The crop
saved, the text aligned to within one pixel and 42 compositor samples had no
blank text. The cached numbers exclude the cost
of producing and validating a reusable cache.

## Native thumbnail sidebar

`node spikes/cef/run.mjs --sidebar` opens a disposable copy of the starter book in CEF with the Node
document service and an AppKit sidebar (`Sidebar.swift`, `SidebarHost.swift`) in an `NSSplitView`
next to the canvas. The sidebar changes the book itself: move, page swap, undo and redo go through
the production `spreadOrder`, `canSwapPagesOf`, `swapPages` and session history in
`spikes/node-service/backend.ts`.

- Drag a thumbnail to reorder it. An insertion line marks the drop and Esc cancels the drag. Drag one
  half of a facing-page spread onto the other half to swap: over its own spread the drag image shrinks
  to the grabbed page, elsewhere it shows the whole spread. Reorders slide in the list and on the canvas
  (0.3 s, off with Reduce Motion), and the canvas scrolls to the moved spread.
- The list autoscrolls only in a band of at most 28 pt at its top and bottom edges, never while the
  pointer is over the dragged spread, and only after 0.35 s, then ramps to at most 600 pt/s.
  `NSTableView`'s own drop autoscroll moved the list by up to 130 pt during a swap, so the table is not
  a drop destination; its scroll view is. `NSTableView` also never validates a drop over the dragged
  row, so a swap is applied when the drag session ends over the other half.
- Previews are decoded before a replacement or a reorder scroll is installed, and the canvas cache
  keeps them until the animation ends. A long move (sheet 3 to 10) drew no placeholders.
- With the list focused: arrows, Home/End and Page Up/Down select; ⌥⌘↑/↓ move; ⌥⌘←/→ or ⌥⌘S swap;
  ⌘Z/⇧⌘Z undo and redo. ⌃⌘S toggles the sidebar and ⌘1 focuses it.
- The divider is limited to 150–340 pt and keeps at least 340 pt for the canvas. Collapsing restores
  the previous width.
- One structural edit runs at a time. The host finishes the active editor first, keeps previews
  attached to spread IDs and regenerates only the spreads whose contents or position changed.
- If a mutation leaves the same sheet index selected, the worker opens another sheet and then that
  one again, so the editor reloads the saved revision. That costs one extra open, about 130 to 360 ms.

Checks: `node spikes/node-service/sidebar-test.mjs` (headless) and, after `bash spikes/cef/build.sh`,
`node spikes/cef/sidebar-smoke.mjs` (opens a window; the Mac must be unlocked). The smoke test drives
selection, keyboard navigation, divider resize, collapse and restore, move, undo, redo and swap, and
checks that the embedded editor shows the selected spread at the saved revision after each step.

## Checks

Run `CEF_SMOKE=1 CEF_RAPID_CLICK=1 PROBE_SHEET=2 node spikes/cef/run.mjs --node`
to select Arriving from The coast and click the photo 50 ms later. Use
`PROBE_SHEET=3` for the reverse direction. The test sends both clicks through
AppKit, checks that the switch is pending and verifies the crop editor opens.

Run `CEF_SMOKE=1 PROBE_SHEET=2 node spikes/cef/run.mjs --node` to pan
The coast and select Arriving while the crop toolbar is still open.
The live capture checks its PNG dimensions against the current viewport.
Only hidden startup captures use a scaled clip. Live previews retain the
current backing resolution, which can be lower than 2400 px in small windows.

Run `CEF_SMOKE=1 PROBE_SHEET=13 node spikes/cef/run.mjs --node` for the
sheet 14 panorama regression. It compares pixels and project content across
four crops, including a missing pointer release and a missing release plus
lost-capture notification. Each Done must preserve the visible crop.

Set `CANVAS_FIXTURE` to the absolute path of an existing starter PNG directory
to skip initial capture. Generate one with
`node spikes/native-canvas/capture.mjs "$(mktemp -d)"`.
Set `CEF_SMOKE=1` to start on sheet 4, pan the photograph three times,
switch to sheet 2 and return to sheet 4. This test enables a temporary
loopback DevTools endpoint for the disposable CEF process only. The normal
launcher does not enable it. The test records timings and processes
Chromium screencast frames in memory. It checks for dark pixels in a
fixed body text region of the starter and verifies a crop was saved.
This samples compositor frames, not every display refresh. The alignment
estimate compares the text region against the native source PNG scaled to
the same dimensions. It does not capture final macOS window composition.
The RSS snapshot includes shared mappings in each process and cannot be
interpreted as a physical memory footprint.

For a manual comparison record only the CanvasCEF window. Check text selection
and caret rendering, pan a photo next to body text, resize the window, move it
between displays, scroll across the live sheet boundary and return to cached
artwork. Check that a finished crop does not revert to the old preview.

## Scope

Only the original Electron-backed mode runs two Chromium runtimes.
The standalone Node mode uses two views within one CEF runtime during
startup. The live editor remains after the preview view closes. The optional
fixture simulates a persistent cache.

Shipping would require sandbox and distribution work, full document
diagnostics, a supported transport and testing on large books. The shipping
editor and print pipeline are unchanged.

The development CEF bridge runs with the Chromium sandbox disabled. Use only
the trusted starter with this spike. Do not distribute it or load external books.

The launcher uses Chromium's mock keychain for the temporary profile.
A normal Keychain lookup blocked browser startup during repeated local
rebuilds. No existing browser profile or saved credentials are required.

## Original Electron-backed results on 2026-12-16

The embedded smoke run mounted sheets 2 and 1 consecutively in one CEF view,
checked its child view and AppKit window identity at 2× backing scale, and
returned a fresh preview after each finish. A separate Playwright run using
system Chrome and the loopback adapter exercised title and crop saves against
the disposable Electron document. The title was also checked in project.json.
These tests leave CEF-specific pointer, keyboard and IME behavior, visual
handoff quality, window recording and performance unverified.

## Warm switching and crop diagnostics

The first embedded page loads once. Later selections use a command on the
existing bridge. After a save, the worker waits 220 ms for additional edits
and starts preparing the native preview in the background. It only adopts
the result for the matching revision and sheet. A fast switch can still
wait for capture. Unchanged sheets skip this step.

On the starter, three simulated pans on the Arriving spread produced 14
blank body-text samples in 52 compositor frames with in-place revision
updates. The two-frame handoff produced none in 49 samples in an isolated
comparison. The first warm switch run took 935 ms to finish the edited
spread and 305 ms to mount the next one. With background preview preparation
those steps took 148 ms and 317 ms in one run. Timings vary with concurrent
rendering. These are individual measurements, not benchmark averages.

Final integrated check on Arriving: 49 compositor samples with no blank
body-text region, and 135.25 CSS pixels of loaded photo extending beyond
the crop across the gutter. Edited finish took 143 ms, followed by 240 ms
to mount sheet 2. Returning took 18 ms to finish and 221 ms to mount.
First mount took 927 ms after the document service was ready. Estimated
text translation was 0 pixels horizontally and 1 vertically at 2104 × 1062.
Summed resident memory at the start of the crop test was 479 MiB for
AppKit/CEF, 127 MiB for Node and 1698 MiB for Electron. This includes
shared mappings and does not measure peak usage.
