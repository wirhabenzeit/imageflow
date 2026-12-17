# Persistent Core Animation previews

On 17 December 2026 the layer experiment did not improve scrolling or pinch frame delivery on the PR #528 benchmark Mac. The same executable showed **11 fewer scroll frames and 9 more scroll hitches** with layers enabled. Keep the bitmap path as the default.

## Reproduce

Follow the [canvas benchmark setup](README.md), then run these commands with an awake, unlocked display.

```sh
bash spikes/cef/build.sh
CANVAS_LAYERS=0 node spikes/canvas-bench/bench.mjs --reps 3 native
CANVAS_LAYERS=1 node spikes/canvas-bench/bench.mjs --reps 3 native
node spikes/canvas-bench/bench.mjs --reps 3 electron
```

Each cached spread uses a persistent CALayer with CGImage contents below the live CEF editor. The document keeps visible sheets and one neighbor on either side. AppKit scrolls and magnifies the document. After 120 ms without viewport changes, the canvas requests the target resolution while retaining available artwork. The recorder's settle metric measures visible pixel changes and does not measure the completion of that request.

## Ordinary gestures

Three repetitions per row, medians in recording order. Same 60 Hz schedule, starter book and 1100 × 840 point content area. Hitches are gaps over 25 ms. First is time to the first changed frame in milliseconds. The original binary was built from 6387b712. The final two rows used the same experimental executable, explicitly selecting each path. The short runs selected ordinary gestures only. Startup timeout was extended after one launch failed before recording. No input or analyzer changes were made.

| Build | Pinch / 60 | Hitches | First | Scroll / 146 | Hitches | First |
|---|---:|---:|---:|---:|---:|---:|
| Original | 47 | 13 | 25.9 | 115 | 29 | 9.7 |
| Electron | 55 | 4 | 47.6 | 140 | 4 | 47.4 |
| Original full run | 56 | 4 | 23.5 | 131 | 14 | 24.2 |
| Layers full run | 53 | 7 | 20.9 | 119 | 26 | 28.1 |
| Layers off | 54 | 6 | 23.3 | 127 | 19 | 10.7 |
| Layers on | 52 | 8 | 10.1 | 116 | 28 | 10.4 |

The unchanged original varied by 16 scroll frames between runs, more than the 11-frame difference in the final pair. Screen Sharing and system load were not controlled. The measurements do not isolate a causal slowdown. The two apps use different input routes, so first-frame measurements are specific to this harness.

## Full native runs

| Scenario | Original frames | Layers frames | Original worst gap ms | Layers worst gap ms |
|---|---:|---:|---:|---:|
| Pinch | 56 | 53 | 34.2 | 34.2 |
| Pinch during editor stall | 55 | 52 | 34.5 | 36.7 |
| Scroll | 131 | 119 | 51.9 | 51.9 |
| Scroll during editor stall | 132 | 120 | 51.6 | 48.7 |
| Scroll during service stall | 125 | 118 | 52.1 | 54.2 |
| Resize | 117 | 118 | 38.6 | 35.5 |

Both builds reported zero blank time on scroll revisits and zero reading drift on resize. Median pointer drift was 4.5 pt for both. In the first pinch recording of each full run, the live editor crops matched exactly at the start and end. The cached sheet crops differed by 0.39 gray levels on average out of 255. At scroll end the differences were 0 and 0.34 respectively. These are spot checks. They do not establish sharpness throughout motion.

The offscreen DrawBench calls draw directly and bypasses layer composition, so it cannot compare GPU presentation costs. To locate the remaining bottleneck, trace display-link deadlines, Core Animation commits and presented frames together, preferably on a local display without Screen Sharing.
