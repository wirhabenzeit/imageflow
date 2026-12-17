# Native previews with one live React spread (#519)

The SwiftUI window and AppKit scroll view display cached starter sheets.
Double-click a sheet or select **Edit spread** (Cmd-E) to fit it and open the
existing Electron editor over its bounds. Click a title or photo inside that
spread. On a two-page layout the first click may select the page. Apply or
cancel in the React toolbar, then choose **Done editing** in the native
inspector to replace the preview. Leaving the sheet also ends the session.

## Run

On Apple Silicon with macOS 13+, Swift 5.9+ and the repository's Node version,
run from the repository root after installing dependencies with `npm ci`.

```sh
node_modules/.bin/vite build
node scripts/stage-desktop.mjs
node spikes/native-canvas/run.mjs
```

The launcher builds in release mode and captures 17 sheets before opening
the window. The worker opens a disposable copy of the starter in an isolated
Electron profile. Quit the native app to discard changes. No user project is
opened. Cmd-R rerenders the original starter after a 500 ms worker delay,
retaining edited previews on top. Only the edited spread gets a new preview
on exit. Other spreads with dependent content can remain stale.

## What crosses the boundary

- Swift sends open, move and finish messages with global screen bounds in
  points. Intermediate move requests coalesce. The renderer handles pointer,
  keyboard, typography, crop transforms and saving in the live session.
- The spike stages a temporary frameless Electron document window using
  `stage-live.mjs`. This is a separate macOS window, not a child NSView.
  Clipping, Spaces, focus, simultaneous window motion and display changes
  need manual evaluation. Only a fully visible spread is interactive.
- A hidden render window captures a 2400 px PNG on exit. The Swift side
  consumes the file and removes it. There is no PNG round trip per gesture.
  Native viewport-only mode is available via
  `swift run --package-path spikes/native-canvas NativeCanvas /absolute/path/to/sheets`.

## Checks

```sh
fixture=$(mktemp -d)
node spikes/native-canvas/refresh.mjs "$fixture"
node spikes/native-canvas/worker.mjs --smoke "$fixture/edited"
CANVAS_FIXTURE="$fixture" CANVAS_NODE="$(command -v node)" \\
  CANVAS_WORKER="$PWD/spikes/native-canvas/worker.mjs" \\
  swift test --package-path spikes/native-canvas
```

The fixture is retained for inspection. Use a dedicated directory because
capture replaces numbered sheet PNGs. Without the environment variables the
Swift tests skip real artwork and window handoff. The worker smoke test
uses the second sheet from the starter to exercise title and crop edits.

Compare the same book on the same Mac against the shipping editor. Record
frame pacing, pointer drift, interaction latency and memory across processes.
Try divider drags, window resizing, pinch reversal, scrolling back to cached
pages, and Cmd-R during a gesture. Check the transition to the active editor
and back for visible shifts and stale artwork. The experiment does not alter
the production PDF pipeline.
