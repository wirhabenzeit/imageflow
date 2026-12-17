# Embedded Chromium on macOS (#519)

This experiment keeps the AppKit sheet stack from the native canvas spike.
The active sheet hosts a windowed CEF browser directly in the document view.
The Electron document service stays hidden. It owns a disposable copy of the
starter, compilation, save operations and the final artwork capture. Neither
the browser nor the service opens a separate editing window.

## Local development

Use an Apple Silicon Mac with Xcode, the repository's Node version, and npm
dependencies installed. From the repository root:

```sh
node_modules/.bin/vite build
node scripts/stage-desktop.mjs
node spikes/cef/run.mjs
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
photo decoding and text flow. Unchanged spreads skip preview capture.
A changed spread still needs a full preview for the native scroll view.

## Checks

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

The spike still runs two Chromium runtimes. A production decision needs
memory and startup measurements, browser sandbox and distribution work,
and a supported document transport. It does not change the shipping editor
or print pipeline.

The development CEF bridge runs with the Chromium sandbox disabled. Use only
the trusted starter with this spike. Do not distribute it or load external books.

The launcher uses Chromium's mock keychain for the temporary profile.
A normal Keychain lookup blocked browser startup during repeated local
rebuilds. No existing browser profile or saved credentials are required.

## Results on 2026-12-16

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
