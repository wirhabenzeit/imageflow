# Native motion experiment, 17 December 2026

The candidate did not improve visible smoothness reliably. Keep the original for now.
The next experiment should isolate presentation from drawing by moving persistent preview layers under a common transform and measuring submission and presentation timestamps.

## Window recordings

PR #528 at 6387b712, same Mac and unlocked session, original 60 Hz gesture schedule and starter book. Each row gives the median of three runs per gesture in recording order. The short controls select only the two ordinary scenarios. The driver and analyzer are unchanged for these gestures. Screen Sharing and other system load were not controlled.

| Build | Pinch frames / 60 | Pinch hitches | First ms | Scroll frames / 146 | Scroll hitches | First ms |
|---|---:|---:|---:|---:|---:|---:|
| Original native | 56 | 3 | 26.4 | 140 | 5 | 25.0 |
| Electron | 56 | 2 | 43.7 | 138 | 6 | 57.7 |
| Medium interpolation during pinch¹ | 49 | 8 | 23.9 | 131 | 11 | 24.2 |
| Original native repeat | 57 | 2 | 23.9 | 134 | 9 | 25.3 |
| Electron repeat | 55 | 2 | 40.2 | 138 | 5 | 38.5 |
| Low interpolation during both gestures | 55 | 4 | 24.7 | 132 | 11 | 28.3 |
| Original native final control² | 28 | 7 | 22.8 | 136 | 6 | 29.2 |

¹ Offscreen benchmark development overlapped this recording. One pinch took 1.27 s to settle.
² Two recordings ended at tracked scales of 2.01 and 1.49 instead of 1.0, with 500 and 277 ms gaps. These are unreliable pinch controls. The cause is unknown.

The final candidate invalidates the visible region, reuses cached preview sizes, defers intermediate decodes and redraws at high quality after 120 ms of inactivity. The analyzer reported a median of zero additional visible milliseconds after pinch and scroll. That metric does not confirm when full resolution returned. No scroll reported blanks. With a 500 ms editor stall the candidate's median worst scroll gap was 52.9 ms versus Electron's 504.4 ms and original native's 37.8 ms. Under a service stall the candidate delivered only 116 scroll frames versus 141 originally. Resize delivered 118 frames of 120 with zero reading drift.

## Offscreen draw cost

[DrawBench](DrawBench.md) used 17 captured starter PNGs, 1100 × 840 points at 2×, one warmup pass and three passes of 60 frames each. Both builds used swiftc -O. These are thread CPU milliseconds for a full viewport draw with warm images. They exclude input handling, decode and presentation.

| Gesture | Original median | Candidate median | Original p95 | Candidate p95 |
|---|---:|---:|---:|---:|
| Scroll | 13.145 | 12.313 | 16.284 | 12.873 |
| Pinch | 11.005 | 11.365 | 13.000 | 12.823 |

No placeholder frames occurred. Motion bitmap checksums differed as expected with different interpolation. The measurements do not establish identical settled pixels. All eight native tests passed on both builds with the fixture and live editor enabled.
