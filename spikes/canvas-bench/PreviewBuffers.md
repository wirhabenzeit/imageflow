# Native preview buffers and return-scroll caching

17 December 2026 · PR #528 experiment · Apple M6, macOS 27.3, 60 Hz

Direct IOSurface contents removed the sampled Core Animation image-preparation stack in both configurations tested. That change did not yield a reliable increase in visible frame delivery. Leave these options disabled by default.

## What changed

- With `CANVAS_BUFFER=bitmap`, the worker renders a decoded preview into an aligned 32-bit premultiplied BGRA sRGB bitmap before the main thread installs it.
- With `CANVAS_BUFFER=surface`, the worker writes the same format into an IOSurface. The cached CGImage retains the surface through its data provider. The layer uses the surface directly. Preparation failure falls back to the decoded thumbnail.
- With `CANVAS_RECENT=1`, the cache keeps up to 24 additional previews with a combined pixel budget of 64 MiB beyond the six priority entries. This budget excludes layer references, in-flight work and system allocations. Peak process memory was not measured.

Use the [benchmark setup](README.md), then select a configuration. Unset CANVAS_BUFFER for the original decoded image path. CANVAS_LAYERS=1 is required for the layer experiment.

```sh
CANVAS_LAYERS=1 CANVAS_BUFFER=surface CANVAS_RECENT=1 node spikes/canvas-bench/bench.mjs --only pinch,scroll --reps 3 native
```

The standard command also includes stalls. This comparison filtered to ordinary gestures only. It used a fresh app per configuration and the same starter book, window and schedule. The first control used the saved pre-change layer executable. The last used the new executable with both options off. Two IOSurface launches that failed to find the window before recording and a locked-screen trace without gestures were excluded.

## ScreenCaptureKit results

Medians of three repetitions. Hitches are gaps over 25 ms. The unchanged layer controls differed by nine scroll frames. No candidate exceeded the better control on scrolling.

| Configuration | Scroll / 146 | Scroll hitches | Worst scroll gap ms | Pinch / 60 | Pinch hitches |
|---|---:|---:|---:|---:|---:|
| Original layers | 116 | 28 | 50.6 | 52 | 7 |
| Prepared bitmap | 122 | 21 | 53.1 | 55 | 5 |
| IOSurface | 115 | 30 | 52.1 | 50 | 10 |
| Recent cache | 125 | 21 | 50.9 | 51 | 8 |
| IOSurface + recent | 118 | 26 | 52.4 | 54 | 6 |
| Original layers repeated | 125 | 21 | 35.1 | 53 | 7 |
| Prepared bitmap + recent | 123 | 22 | 50.8 | 54 | 6 |

Median blank time was zero throughout. In the first repetition of each gesture, end-frame cached-preview crops matched the control exactly for prepared bitmaps and differed by at most 0.12 gray levels on average out of 255 for IOSurface. This checks alignment and brightness on the fixture. It does not verify wide-gamut color fidelity.

## Instruments results

One separate Animation Hitches trace per configuration, using the [prior method](Instruments.md). Each trace contains one pinch and one out-and-back scroll. During active scrolling, the sample column counts main-thread stacks containing CA::Render::prepare_image divided by all main-thread samples. These counts are not image counts or durations. Render intervals may include system work. Instruments and the window recorder define hitches differently.

| Configuration | Preparation samples | App update max ms | Render p95 ms | Instruments hitches |
|---|---:|---:|---:|---:|
| Original layers | 67 / 132 | 13.63 | 12.40 | 3 |
| Prepared bitmap | 68 / 167 | 10.92 | 12.99 | 2 |
| IOSurface | 0 / 92 | 16.47 | 5.86 | 2 |
| Recent cache | 36 / 116 | 13.33 | 6.11 | 0 |
| IOSurface + recent | 0 / 79 | 14.41 | 5.20 | 2 |
| Prepared bitmap + recent | 41 / 157 | 16.18 | 9.23 | 1 |
| Original layers repeated | 59 / 164 | 16.25 | 8.80 | 1 |

The image preparation stack disappeared with IOSurface, while maximum update durations still approached a 16.67 ms refresh. The cache reduced preparation samples with CGImage contents. The remaining delays need separate investigation before attributing them to drawing or the display pipeline.

All 17 native tests passed with default settings and with IOSurface plus recent caching. The four layer tests also passed with prepared bitmaps and recent caching.
