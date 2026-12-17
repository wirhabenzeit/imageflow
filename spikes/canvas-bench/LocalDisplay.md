# Local display follow-up, 17 December 2026

At d9b551c7 on the same M6 iMac, macOS reported a 2240 × 1260 point display at 2× and 60 Hz. The user logged in locally. No Screen Sharing assertion was present at the checks before, between or after runs. Each row gives medians of three repetitions in execution order. Only ordinary pinch and scroll were recorded. The driver and analyzer were unchanged, with an extra second before recorder startup and exact scenario selection. No Instruments capture ran concurrently.

| Path | Scroll / 146 | Scroll gaps >25 ms | First scroll ms | Pinch / 60 | First pinch ms | Pinch settle ms |
|---|---:|---:|---:|---:|---:|---:|
| Native bitmap | 123 | 22 | 26.4 | 55 | 25.8 | 0 |
| Electron | 140 | 5 | 23.5 | 57 | 23.8 | 173.1 |
| Native layers | 114 | 31 | 24.5 | 50 | 9.2 | 0 |
| Layers + IOSurface + recent cache | 115 | 28 | 24.2 | 55 | 10.7 | 0 |
| Native bitmap repeat | 126 | 18 | 26.7 | 57 | 24.4 | 0 |

Electron's weakest scroll delivered 138 frames. The best of the 12 native scroll runs delivered 127. The two bitmap controls bracketed the experiment. No bitmap or IOSurface scroll had a gap over 17.6 ms between successive input events within either active leg. The layer-only runs had one input gap over 25 ms each. Regular input did not ensure regular recorded presentation. No path reported blank time on revisits.

The earlier native first-scroll advantage did not repeat. The layer paths responded sooner to pinch, and native had no median visible settling delay. Screen Sharing is unnecessary for the observed scroll gap. ScreenCaptureKit still measured changed window frames, and the two apps still used different synthetic input paths. This comparison cannot isolate actual panel presentation from capture effects or establish real trackpad latency. It did not test 120 Hz or injected stalls.

## What this means for the native shell

The main decision is whether ImageFlow can keep window layout, sidebar selection and drag feedback predictable while the editor is busy. Scroll throughput answers only part of that question.

The [earlier resize test](README.md#results-17-december-2026) recorded 117 of 120 frames for both apps. The median maximum displacement of the anchored reading position was 0 pt in native and 13.5 pt in Electron, as reported by the apps. The [native canvas](../native-canvas/Sources/Canvas.swift) explicitly saves the viewport anchor before changing the frame size and restores it after layout. This is application logic. The local run above did not retest resizing.

The [SwiftUI shell](../native-canvas/Sources/Shell.swift) demonstrates a split view and selectable list. The benchmark used the CEF hybrid and did not exercise production sidebar interactions. AppKit can handle divider tracking, list selection, drag sessions, insertion feedback and edge autoscroll. ImageFlow still needs to distinguish moving a spread between thumbnails from swapping pages within one thumbnail, as the [existing reorder code](../../src/useSpreadReorder.ts) does. The shell must also reconcile selection, undo and document changes with the embedded editor.

A useful next comparison would run the same tasks in Electron and a native thumbnail sidebar, both normally and during a 500 ms editor stall.

- Resize the window, drag a divider, then hide and restore a sidebar. Measure reading-position drift and check that the live editor stays aligned and keyboard focus survives.
- Drag a spread past the viewport edge, reverse direction and drop between thumbnails. Check autoscroll, insertion feedback, final order and selection.
- Swap facing pages, cancel a drag with Escape, and undo a completed move. Verify that a cancelled drag changes nothing and that undo restores the prior order and selection.

Keep interaction feedback on the shell's main thread and avoid synchronous editor calls during tracking. A stalled renderer can still interrupt the experience if the shell waits for it.
