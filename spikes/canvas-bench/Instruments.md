# Instruments profile of the native canvas

17 December 2026 · PR #528 at 6387b712 with the experimental Core Animation path · Apple M6 · macOS 27.3 · 60 Hz

**The layer path has an intermittent cost when installing new previews.** The typical scroll update was fast, but the longest updates spent much of their sampled main-thread time preparing an image for Core Animation. The same stack was absent in both bitmap controls. Pinch did not reproduce this cost.

## Scroll

All durations are milliseconds. Each row is one trace in recording order. A 60 Hz refresh takes 16.67 ms. The render and GPU intervals can overlap other work and should not be added to app update times.

| Trace | App median | App p95 | App max | Render p95 | GPU p95 | Instruments hitches |
|---|---:|---:|---:|---:|---:|---:|
| Bitmap 1 | 0.47 | 2.11 | 12.63 | 5.81 | 2.08 | 1 |
| Layers 1 | 0.20 | 1.27 | 29.92 | 12.69 | 1.69 | 4 |
| Layers 2 | 0.20 | 1.29 | 18.73 | 14.45 | 1.42 | 5 |
| Bitmap 2 | 1.04 | 2.40 | 10.46 | 5.97 | 1.59 | 1 |

In the two layer runs, 63 of 130 and 65 of 172 active-scroll main-thread samples included CA::Render::prepare_image. In the controls the counts were 0 of 72 and 0 of 132. Among the eight layer app updates over 10 ms, 74 of 79 main-thread samples included image preparation. Samples show where CPU time went while running. They do not account for all elapsed time.

In Layers 1, inspect the 29.92 ms update at 7.788 s and the 24.04 ms update at 8.038 s. In Layers 2, inspect the 18.73 ms update at 8.018 s. The sampled path goes through the completion of SheetImageCache.request:

```text
SheetDocumentView.previewImageDecoded
  CA::Transaction::pop / commit
    CA::Layer::prepare_contents
      CA::Render::prepare_image / copy_image
        create_image_by_rendering
          CGContextDrawImage
```

The decode queue delivers a CGImage to the main thread. Assigning it to layer contents can still trigger a synchronous copy. Instruments also flagged potentially expensive renders. These traces do not establish that the copy caused every missed refresh, or whether pixel format, backing storage or another image property triggered it. GPU work was generally short. No active scroll GPU interval exceeded 5.6 ms.

## Pinch

| Trace | App median | App p95 | App max | Render p95 | GPU p95 | Instruments hitches |
|---|---:|---:|---:|---:|---:|---:|
| Bitmap 1 | 0.22 | 0.58 | 4.41 | 10.74 | 1.22 | 2 |
| Layers 1 | 0.73 | 1.36 | 1.45 | 6.43 | 2.21 | 0 |
| Layers 2 | 0.29 | 1.14 | 1.30 | 5.40 | 2.16 | 0 |
| Bitmap 2 | 1.71 | 3.72 | 6.29 | 6.58 | 3.03 | 1 |

No active pinch samples contained CA::Render::prepare_image. The two layer runs had no Instruments pinch hitches, but the sample is small and the [window recordings](CoreAnimation.md) did not establish a consistent frame-count advantage.

## Method and limitations

Four successful 12-second xctrace Animation Hitches captures attached to the same release-built CanvasCEF executable after the starter preview pass. CANVAS_LAYERS was set to 0, 1, 1, 0. Each capture drove one ordinary pinch and one out-and-back scroll with the existing gesture driver. No screen recorder or injected stalls ran during these captures. The driver received the trace-start notification before running. Exported time-info supplied the Mach epoch and timebase. Intervals were selected by start timestamp in the active input ranges, using the actual event timestamps at pinch indices [0,30) and [48,78), and scroll indices [0,73) and [103,176). Pauses and settling were excluded.

The statistics use hitches-updates, hitches-renders, hitches-gpu, hitches and time-profile. Render and GPU data are display pipeline events and may include other system activity. The Instruments hitch count is distinct from the window recorder's count of gaps over 25 ms. Core Animation FPS was unavailable on macOS, and a separate Core Animation Commits instrument produced a backtrace-type error. Those attempts were excluded. The successful traces use the Animation Hitches template's built-in sampling and frame diagnostics.

## Next test

Pre-render the decoded preview into a display-compatible bitmap on the worker queue, then repeat the same scroll while checking CA::Render::prepare_image samples, long updates, memory and image fidelity. Also test retaining a few recently used prepared previews across the return fling. The current cache evicts sheets beyond the visible range plus one neighbor on each side. Test these changes separately.
