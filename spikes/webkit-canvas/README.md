# Embedded WebKit on macOS (#519)

The same AppKit canvas, document service and React editor as `spikes/cef`,
with a `WKWebView` in place of the CEF browser. `build.sh` compiles
`spikes/cef/main.swift` with `-D WEBKIT` against `Browser.swift`, which
implements the CEF bridge entry points with WebKit. No browser is bundled.

```sh
node_modules/.bin/vite build
node spikes/webkit-canvas/run.mjs              # Node document service, no Electron
node spikes/webkit-canvas/run.mjs --electron   # hidden Electron worker, as the CEF build
```

By default the WebKit build runs without Electron. `spikes/node-service/worker.mjs`
opens the book with `desktop/project.ts` in plain Node and serves the editor and
render origins through the shared `spikes/cef/server.mjs`. Its first line lists a
render URL per sheet, and `Snapshot.swift` renders each preview at 2400 px in an
offscreen WKWebView that reports itself visible to WebKit. The selected
spread opens after its first preview. The shared progressive queue then
prioritizes the viewport and releases the snapshotter after the pass; a sheet changed by an edit is captured
from the live editor view instead. The `--electron` path needs
`node scripts/stage-desktop.mjs`.

`WEBKIT_SMOKE=1` runs `Probe.swift`, the WebKit counterpart of
`spikes/cef/probe.mjs`: preview alignment, opening the crop on Arriving,
three photo pans while snapshotting the text column, a saved crop, then
switching to sheet 2 and back. Input is native `NSEvent`s delivered to the
`WKWebView`. Test-only switches: `CANVAS_FLOAT=1` keeps the window above
others without activating the app, `CANVAS_TRACE=1` logs each frame's
visibility, animation frames and render status once a second, and
`WEBKIT_THROTTLE=1` restores WebKit's default inactive scheduling.
`CANVAS_ASSUME_VISIBLE=1` disables WebKit's window occlusion detection for the
live editor, so tests measure it as on an awake display.

## Results on 2026-12-16

Flowed body text was missing in WebKit. The template's column fitter
(`src/text-flow.js`) trusted `scrollWidth` to detect overflow. After a
`column-span: all` head (the starter's section heads), WebKit reports an
empty trailing column there, so filling stopped early, no character was
found past the box, and the box was emptied as unresolvable. The flow fix in
this PR (`endOutside()` in `src/text-flow.js`) confirms overflow by where the
content ends. With a narrower fix of the same check, the Arriving body had the
same 27 lines and break as Chromium. WebKit drops the space above the
"Changing weather" head, which Chromium keeps.

Smoke run, Arriving: alignment 0 px horizontally and 1 px vertically against
the Chromium preview, crop overlay visible with 135 px of photo past the
frame, 0 of 75–82 snapshots without body text during the pans, crop saved.

Timings in this session are not comparable with CEF. The display was asleep
and the session locked, so WebKit reported every page as `hidden`: no
animation frames and timers throttled to about one every 2 s. CEF keeps
rendering in that state. First mount took 13–57 s, warm switches about 1 s
and finishing an edit 116–215 ms. Repeat these measurements with the screen
on.

Physical footprint after the first spread, same book and method: Swift +
WebKit processes 173 MiB, Node 105 MiB, hidden Electron 518 MiB, 796 MiB in
all. The CEF build measured 250–262 MiB for Swift + CEF, with Electron
between 550 and 690 MiB. WebKit's content, networking and GPU processes are
XPC services, not children of the app, and were attributed by launch time.

## Without Electron

Smoke runs with `CANVAS_ASSUME_VISIBLE=1`, display asleep and locked: 17
previews in 4.2–4.6 s, first spread ready in 395–500 ms, warm switches about
256 ms, preview-to-live alignment 0 px in both directions. The crop opened in
16–69 ms, and the median input step while panning was 9 ms. No text sample was
blank in 96. 20 of 20 runs passed.

After an edit, the sheet preview is captured from the live editor view in
about 80–100 ms, with editor overlays hidden for the capture. The offscreen
snapshotter only renders the startup previews and is then released. A finish
without an edit in that session keeps the existing preview.

The canvas keeps preview PNGs on disk and decodes only visible sheets plus one
neighbour on each side, at display size (at most 6 cached). Clicking a sheet
that is at least partly visible no longer scrolls, and scrolling only picks a
new sheet once the edited one has left the viewport.

The Node service answers book status itself instead of rendering the whole
book in a hidden frame, and loads the Photos ImageIO addon. Its book status is
minimal (no flow or overflow diagnostics).

The earlier 60 s first-spread timeout was a race in `live-editor.mjs`: on a cold
mount the geometry refresher could be installed before React rendered
`.stage`, and then never measured. The refresh looped forever, or, once
bounded, left stale geometry so photo clicks missed. `mountEditor` now waits
for `.stage`, and the refresh loop is bounded.

Physical footprint after the smoke's edits and switches: app 123 MiB, Node
218 MiB, WebKit processes 182 MiB (one WebContent), 523 MiB in all. Before
these changes the same state measured about 915 MiB (two WebContent processes,
all previews decoded, sharp in Node). Electron alone measured 538 MiB.
