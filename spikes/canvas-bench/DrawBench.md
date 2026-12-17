# Offscreen canvas draw benchmark

`DrawBench.swift` measures the native canvas's drawing CPU time without a window, ScreenCaptureKit, GPU, display
link, or main run loop. It runs while the Mac is locked and compiles unchanged against either `Canvas.swift`:

```sh
# Baseline
mkdir -p .build/baseline .build/canvas-bench
git show 6387b712:spikes/native-canvas/Sources/Canvas.swift > .build/baseline/Canvas.swift
swiftc -O -parse-as-library spikes/canvas-bench/DrawBench.swift .build/baseline/Canvas.swift \
  -o .build/canvas-bench/draw-bench-baseline
.build/canvas-bench/draw-bench-baseline --label baseline \
  --json .build/canvas-bench/draw-bench-baseline.json

# Working tree (bitmap drawing only)
swiftc -O -parse-as-library spikes/canvas-bench/DrawBench.swift spikes/native-canvas/Sources/Canvas.swift \
  -o .build/canvas-bench/draw-bench-optimized
.build/canvas-bench/draw-bench-optimized --label optimized \
  --json .build/canvas-bench/draw-bench-optimized.json
```

Defaults: 5 repetitions of 120 frames each, 1 untimed warm-up pass, 1100×840 pt viewport at the screen backing
scale, scroll and pinch scenarios.

## What it drives

- The real `CanvasScrollView`, document view and `SheetImageCache` linked from the supplied `Canvas.swift`.
- **Scroll:** the clip view travels from the top to the bottom of the book and back, as `NSScrollView`'s precise
  scroll handling and the gesture benchmark do.
- **Pinch:** real `magnify(by:atWindowPoint:)` calls through 1× → 2× → 1× → 0.5× → 1×, anchored at a viewport point.
- **Cached images:** `.build/fixture`'s captured PNG sheets when present, otherwise deterministic synthetic
  2400×1212 PNGs generated in a temporary directory (or pass `--sheets DIR`). Before each frame the benchmark waits
  outside the timed region for the exact buckets that draw will request, so timed frames are cache-hit draws over
  decoded `CGImage`s. Cache-miss placeholder frames are counted in the `misses` column and should be 0.

## What it measures

Each frame is rendered by calling the document view's own `draw(_:)` into a reusable 2200×1680 8-bit sRGB CPU
`CGContext`. The timed interval is thread CPU time (`CLOCK_THREAD_CPUTIME_ID`) around that `draw` call; cache
warming, scroll/pinch input, bitmap clearing and the view-to-bitmap transform are outside it. Wall time is also
reported. The final bitmap checksum is printed for sanity checking (identical rendering should produce the same
checksum on the same fixture and options).

Use `--json -` for JSON only on stdout, `--reps`, `--frames`, `--warmup`, `--scenario`, `--viewport`, `--sheet-count`,
`--synthetic`, and `--png PATH` to inspect the last frame. Run the binary with `--help` for the full list.
