# Release-candidate profile — 2026-12-10

Third profiling pass, for #338, on main `12f7ebb6` (1.0.0-beta.45 and #479), against the [17 Nov pass](../render-2026-11-17/README.md) on beta.8. Since then the template API was renamed, the starters reworked (#478), sync runs beside editing, and the book opens its panels before its contents (37bcc441). This pass reruns the render, edit and insert benchmarks, and adds a long-session memory soak (`scripts/soak-memory.mjs`).

## Findings

1. **No rendering regression; edits are 25–50 % faster than on beta.8.** A document change is on screen in 160 ms at 21 spreads (260 ms on 17 Nov), 190 ms at 61 (350 ms) and 330 ms at 151 (660 ms). The layout picker follows 50–75 ms later. The steps that grew with the book in November, waiting for pictures to decode and collecting the Book check findings, now take 20 ms and 12 ms at 151 spreads instead of 104 ms and 78 ms. The text checks (54 ms) and the layout (37 ms) are unchanged and now the largest steps.
2. **A book shows in about a second at every size.** Since 37bcc441 the views no longer wait for every thumbnail, so the follow-up from 17 Nov (#337) is mostly met: the book view, thumbnails and layout picker are ready 0.96 s after opening a 21-spread book with an empty cache, 1.2 s at 61 and 151 spreads (1.6 s, 4.0 s and 9.7 s on 17 Nov), and the thumbnails on screen are drawn 40–60 ms later. Reopening takes 0.5–0.9 s, as before.
3. **Switching a setting on and off quickly kept it on (fixed).** A field sent a change only when it differed from the saved value, so a second click before the first had saved was dropped, and the switch went back to the first click's value. It applied to every parameter field (switches, choices, numbers) in Book settings and the Inspector, and the window grows with the save time, so with the book. A field now compares with the last value it sent. The benchmark's five rapid edits found it.
4. **The editor window's memory grows by about 0.3 MB per book edit (#485).** Over 20 rounds of 16 edits in one session it went from 160 MB to 282 MB and did not level off. Document changes and Add Spread/Undo both cause it; opening and closing the Markdown and Assets windows and presentations does not. The editor's JS heap (10–11 MB after a garbage collection), its documents (2), DOM nodes and listeners stay flat, so it is native memory in the renderer, not something the app's code keeps. A long session of a thousand edits would add about 300 MB.
5. **Nothing else grows.** Closing and reopening a book ten times returns to the same memory each time (1.19 GB closed, 1.80 GB open). Each window keeps three render frames however many edits replace them, the render frames level off at about 520 MB, and the GPU process at 160 MB.
6. **The main process holds about 375 MB after a book's renditions are made (#486).** It starts at 175 MB and stays at 550–800 MB once photo renditions have been made, of which 15 MB is JS heap and 20–60 MB external buffers. libvips's operation cache is empty by then and turning it off frees nothing: it is memory the allocator kept after decoding 6000-pixel photos ten threads at a time. It levels off, so it is not a leak, but it is the largest single part of the 1.6–1.9 GB idle total and the place to look for savings.
7. **Spread edits and inserts on real-sized books are where they were.** On the heavy book (244 pages, 300 linked photos), Add, Delete, Move and Duplicate show their first feedback in 67–103 ms (63–85 ms on 20 Nov, #222) and the rendered book in 0.5–1.5 s (0.8–1.2 s). An insert on the Kyrgyzstan book shows after 0.89–0.93 s, on 68 spreads; on 19 Nov (#211) it was 0.82 s on 58 pages. Rendering the book's React tree is the largest step there, 330–350 ms, with the maps' pictures kept from the previous frame.

## Rendering

`bench-render`, the starter book with a distinct copy of a 6000 × 4000 sample photo in every photo box, hidden windows, single runs; edits are the median of five, measured after a 20 s settle.

| Spreads | Photos | Views ready, 17 Nov | Views ready, now | Thumbnails on screen drawn | Reopen, 17 Nov → now | Edit until shown, 17 Nov → now (book / layout picker) | Five rapid edits, 17 Nov → now |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 21 | 32 | 1.6 s | 0.96 s | 1.0 s | 0.54 → 0.52 s | 260 → 160 / 213 ms | 265 → 191 ms |
| 61 | 100 | 4.0 s | 1.17 s | 1.22 s | 0.74 → 0.58 s | 350 → 190 / 252 ms | 335 → 325 ms |
| 151 | 271 | 9.7 s | 1.23 s | 1.29 s | 1.12 → 0.94 s | 660¹ → 330 / 407 ms | 440¹ → 416 ms |

¹ Measured after the background cover had finished, as now.

On 17 Nov the first open waited for every thumbnail's rendition. The views are now ready before all their pictures have loaded, and pictures load only near the screen, so "thumbnails on screen drawn" is the closest comparison.

Render steps of the book view for one edit, in ms (median of five), as marked in `src/render.tsx`:

| Spreads | template | react | decode | findings | text-checks | layout | output |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 21 | 4 (19) | 6 (6) | 14 (49) | 10 (34) | 5 (4) | 5 (4) | 9 (11) |
| 61 | 4 (43) | 13 (12) | 4 (72) | 12 (60) | 11 (9) | 14 (11) | 12 (45) |
| 151 | 4 (19) | 28 (28) | 20 (104) | 12 (78) | 54 (51) | 37 (33) | 11 (50) |

In parentheses: 17 Nov at 20, 60 and 150 spreads. `data`, `index`, `validate`, `pictures` and `flow` stayed under 20 ms. At 151 spreads the book and thumbnail frames each have one long task of about 115 ms per edit, in their own process.

Working set of all processes (`app.getAppMetrics()`), idle after opening, and peak during the edits: 1.60 / 1.78 GB at 21 spreads (1.39 / 1.57 GB on 17 Nov), 1.71 / 1.99 GB at 61 (1.95 / 1.99 GB), 1.92 / 2.31 GB at 151 (2.08 / 2.32 GB). The difference at 21 spreads is within run-to-run variation: a run with a 1.5 s settle, while the cover still renders, read 2.0 GB.

## Spread edits and inserts

`bench-edits --profile` (and `--photo`) on the heavy book, three runs each, in ms. *Feedback* is the first painted frame showing the edit, *shown* the book view showing its render, *settled* the window not changing for 2 s (screenshots, which slow *shown* down two to three times).

| Edit | Feedback | Shown | Settled |
|---|---:|---:|---:|
| Add | 85–103 | 583–971 | 1591–1958 |
| Delete | 77–91 | 554–1124 | 2031–2405² |
| Move down | 67–94 | 748–1337 | 1700–2409² |
| Duplicate | 72–91 | 517–1497 | 1688–2653 |
| Remove photo (`--photo`) | – | 714–809 | 1950–2058 |
| Undo the removal | – | 959–1159 | 2470–2897 |

² Four of the 30 edits only settled after 5 s, 29 s, 30 s and 30 s (the limit): something in the window kept changing. Not investigated; the other runs of the same edit settled in about 2 s.

`bench-insert --book kyrgyzstan.imageflow --repeat 3` (68 spreads, maps and terrain pictures): opened in 1.0 s; each insert shown after 886, 927 and 913 ms, of which `render.react` took 326–354 ms and long tasks 820–890 ms per frame.

## Memory over a long session

`soak-memory --rounds 20 --reopen 10`, the 21-spread book. Each round: ten document edits (Page numbers on and off), three Add Spread and three Undo, the Markdown and Assets windows opened and closed, and a presentation entered and left. After each round, 3 s idle and a garbage collection in every renderer, then the working set per process. Medians of the first and last five samples:

| Process | Rounds 1–5 | Rounds 16–20 | Closed, cycles 1–3 → 8–10 | Reopened, cycles 1–3 → 8–10 |
|---|---:|---:|---:|---:|
| Editor window | 207 MB | 274 MB | – | 158 → 158 MB |
| Book view and layout picker (one process) | 516 MB | 520 MB | – | 280 → 279 MB |
| Thumbnails | 202 MB | 204 MB | – | 163 → 164 MB |
| Main | 753 MB | 821 MB | 796 → 792 MB | 812 → 798 MB |
| GPU | 146 MB | 164 MB | 158 → 159 MB | 161 → 161 MB |
| Start window | 130 MB | 132 MB | 132 → 133 MB | 132 → 133 MB |
| Utility (network) | 107 MB | 108 MB | 108 → 108 MB | 108 → 108 MB |
| **All** | 2065 MB | 2213 MB | 1194 → 1192 MB | 1816 → 1801 MB |

The editor's JS heap stayed at 10–11 MB, its documents at 2 and its frames at 3 in every round.

The same soak with one kind of work per round (`--only`, 15 rounds), for the editor window and the main process:

| Each round | Editor, round 1 → 15 | Main, round 1 → 15 | Main JS heap used |
|---|---:|---:|---:|
| 10 document edits | 186 → 231 MB | 604 → 642 MB | 16 → 19 MB |
| 3 Add Spread, 3 Undo | 180 → 221 MB | 767 → 670 MB | 16 → 17 MB |
| Markdown, Assets, presentation | 168 → 168 MB | 665 → 675 MB | 15 → 16 MB |

## The installed release (1.0.0-beta.45)

The same benchmarks on the signed, notarized beta.45 from `/Applications`, with `--app` (a fresh profile, so no sync backend and none of the user's books). Release builds leave out the render-step marks. Data in [installed-beta45.json](installed-beta45.json).

| Spreads | Views ready | Thumbnails on screen drawn | Reopen | Edit until shown (book / layout picker) | Idle / peak memory |
|---:|---:|---:|---:|---:|---:|
| 21 | 0.97 s | 1.04 s | 0.51 s | 158 / 217 ms | 1.58 / 1.75 GB |
| 61 | 1.06 s | 1.10 s | 0.57 s | 182 / 249 ms | 1.83 / 1.99 GB |
| 151 | 1.24 s | 1.29 s | 0.86 s | 326 / 404 ms | 1.87 / 2.26 GB |

Within a few percent of the development build above. Five rapid edits read 93–164 ms instead of 191–416 ms: beta.45 does not have the fix in finding 3, so some of the five clicks are never sent and fewer edits render.

Spread edits on the heavy book (`bench-edits --app --photo`, three runs) and inserts on the Kyrgyzstan book (`bench-insert --app`) also match: first feedback after 68–98 ms, the rendered book after 572–1361 ms, settled within 1.5–2.8 s (no 30 s outliers in this run); an insert shows after 906 and 941 ms, and 1725 ms for the first one after opening.

The soak (20 rounds, 10 reopens) matches as well: the editor window grows from 155 MB to 274 MB over the session (#485), the main process levels off at 780–790 MB (#486), and after closing and reopening the book returns to 1.13 GB closed and 1.72–1.76 GB open every time.

## Painting: a visible window

`trace-visible --app /Applications/ImageFlow.app` on beta.45, three runs, a 21-spread book with the starter's map spread and its real map tiles, on the built-in 120 Hz display. Frames are counted per document from `requestAnimationFrame`, missed frames as intervals over 17 ms (one missed refresh at 120 Hz) and over 33 ms. Per-run data in [visible-trace.json](visible-trace.json); the Chromium traces (about 22 MB each) are not kept, the script writes them again.

| Scenario | Editor window | Book view | Map editor | GPU process |
|---|---|---|---|---:|
| Idle, 3 s | 120 fps, none missed | 120 fps, ≤ 1 missed | – | 125 MB |
| Scroll the canvas through the book, 5 s | 120 fps, none missed | 120 fps, none missed | – | 125 → 210 MB |
| Select the map spread | 120 fps | 1 missed (max 25 ms) | – | 210 → 130 MB |
| Open the map editor | 1 missed (max 26–32 ms) | 0–3 missed | 0–2 missed | 138 MB |
| Pan the map, four drags, 8.5 s | 120 fps, ≤ 1 missed | 100–103 fps; 6–7 missed, 4–5 over 33 ms (max 58–75 ms) | 104–105 fps; 29–33 missed, 19–23 over 33 ms (max 75–117 ms) | 138 → 330–345 MB |
| Zoom the map with the wheel | none missed | none missed | none missed | 345 → 170 MB |
| Close the map editor | none missed | none missed | – | 170 → 152 MB |

- **Scrolling the canvas does not drop frames,** with every photo of the book on screen at some point. Compositing it costs the GPU process about 85 MB while it scrolls, released afterwards.
- **Panning a map drops about one frame in 30, and the book view drops some too.** The map editor runs in the render process of the book, thumbnail and layout frames, as on 17 Nov, so the book view and thumbnails miss 4–7 frames during the pan. The editor window, in its own process, stays at 120 fps. In the trace, the long tasks in that process (168 of the 218 over 30 ms) are animation-frame callbacks running script (the map's drawing and the microtasks after it); painting, compositing and GPU work in them are small.
- **The GPU process grows to about 340 MB while a map pans** and returns to 150–170 MB when the map editor closes.

## Memory with sync and an agent

`soak-memory --app /Applications/ImageFlow.app --sync --mcp --rounds 20 --reopen 10` on beta.45. The book syncs through the folder backend (`IMAGEFLOW_SYNC_FOLDER=1`, a temporary folder; the same sync engine as iCloud, without CloudKit), and an agent connected through the app's MCP bridge makes five title changes per round, besides the editor's own work; each round ends once the book is in sync again. Data under `soakSyncMcp` in [installed-beta45.json](installed-beta45.json).

| Process (medians) | Without sync and agent, rounds 1–5 → 16–20 | With them, rounds 1–5 → 16–20 | With them, closed, cycles 1–3 → 8–10 |
|---|---:|---:|---:|
| Main | 746 → 791 MB | 998 → 1021 MB | 1004 → 1006 MB |
| Editor window | 199 → 264 MB | 208 → 293 MB | – |
| Sync window (stays open, hidden) | – | 115 → 126 MB | 127 → 127 MB |
| Book view and layout picker | 492 → 534 MB | 415 → 453 MB | – |
| **All** | 2019 → 2192 MB | 2288 → 2458 MB | 1514 → 1517 MB |

- **Sync and an agent add about 230 MB to the main process, once.** It goes from 588 MB to 984 MB in the first round, then stays at 1013–1021 MB for the other 19, and at 1004–1006 MB with the book closed. Its JS heap stays at 21–23 MB, so this is native memory as well, the same kind as #486.
- **The editor window grows with every edit, the agent's included:** 162 → 304 MB over 20 rounds of 21 edits, about 0.34 MB per edit (#485).
- **Nothing else grows.** The sync folder stays at 45–47 MB (the snapshots of 420 small edits), closing and reopening the book returns to the same memory every time, and the Sync window's process stays at 126 MB.

## Not covered yet

- Real iCloud sync (CloudKit) over a long session: the folder backend above runs the same engine, and the release checklist's multi-Mac iCloud validation covers CloudKit itself.

## Changes in this pass

- `src/Fields.tsx`: a field compares a new value with the last value it sent, while that save is on the way, instead of only the saved value (finding 3). `scripts/smoke-draft.mjs` switches Page numbers on and off within one task and checks the book ends without them.
- `scripts/soak-memory.mjs` (new): the long-session soak, with `--rounds`, `--reopen`, `--only`, `--idle` and `--out`.
- `scripts/bench-book.mjs` (new): builds the benchmark book, shared by `bench-render` and `soak-memory`, and the launch target for their new `--app` option, which runs an installed ImageFlow.app.
- `scripts/trace-visible.mjs` (new): frame intervals per document, GPU memory and a Chromium trace of scrolling the canvas and panning and zooming a map in a visible window.
- `bench-edits`, `bench-insert`: `--app` too. `soak-memory`: `--sync` (folder backend) and `--mcp` (an agent on the app's bridge).
- `scripts/bench-render.mjs`: reports when the thumbnails on screen are drawn (`thumbsShownMs`); clicks the Page numbers switch itself rather than at its coordinates, which landed on the spread list while Book settings opened; waits for each of the five rapid edits to show on the switch, not for its render.

## Method and limits

Apple M4 Pro, 14 CPU cores, 48 GB RAM, macOS 27.2.1; Node 22.22.0, Electron 45.2.3, React 19.2.3. All runs with `IMAGEFLOW_HIDE_WINDOW=1`, single runs on one machine: treat differences under about 20 % as noise. The data is in [render-benchmark.json](render-benchmark.json), [edits-benchmark.json](edits-benchmark.json) and [soak.json](soak.json).

## Reproduce

```sh
IMAGEFLOW_PROFILE=1 npm run build && node scripts/stage-desktop.mjs
node scripts/bench-render.mjs --spreads 61 --unique --repeat 5 --settle 20000   # also 21 and 151
node scripts/bench-edits.mjs --profile                                         # and --photo
node scripts/bench-insert.mjs --book <a copy of a real book> --repeat 3
node scripts/soak-memory.mjs --rounds 20 --reopen 10 --out .build/soak.json
node scripts/soak-memory.mjs --rounds 15 --reopen 0 --only edits               # spreads; markdown,assets,presentation
node scripts/bench-render.mjs --app /Applications/ImageFlow.app --spreads 61 --unique --repeat 5 --settle 20000
node scripts/soak-memory.mjs --app /Applications/ImageFlow.app --rounds 20 --reopen 10
node scripts/soak-memory.mjs --app /Applications/ImageFlow.app --sync --mcp --rounds 20 --reopen 10
node scripts/bench-edits.mjs --app /Applications/ImageFlow.app --photo
node scripts/trace-visible.mjs --app /Applications/ImageFlow.app --label run-1     # takes the screen for about a minute
npm run build && node scripts/stage-desktop.mjs                                # restore the normal build
```
