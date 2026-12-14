# CSS panel previews for #508

Run `npm run start:artwork` from this checkout. It builds ImageFlow and launches a separate Electron profile with a copy of the Photobook sample. The copy lives in `.build/artwork-poc/Artwork Preview.imageflow` and retains changes across launches. Opening another book edits that book normally. For a quick relaunch of the staged build, run `node scripts/start-artwork.mjs --staged`. Both this launcher and `npm start` use CSS panel previews by default.

## What to try

1. Drag the Sidebar from narrow to wide and back. Pause midway and after release. The thumbnail label and the next image should keep the same spacing throughout.
2. Do the same with the Inspector. Check the row gaps for page and spread layouts. Collapse and expand each panel.
3. Select a page by clicking the left or right half of a thumbnail. Try reordering a spread, then undoing it. Check the selection, order and pictures against the canvas.
4. Scroll quickly through a long book. Newly visible images may take a moment to appear. Their space should already be reserved.
5. Try switching a layout, removing a photo and editing the cover. The preview should catch up with the canvas without moving the controls.

## Scope

The main canvas remains live. The isolated renderer captures a batch of sheets with a paint marker. The editor arranges the resulting WebP images and labels in CSS Grid. Artwork dimensions come from the book format. Pointer hit testing reads the image rectangle only during interaction.

Each panel reuses a hidden window in-page for consecutive batches within a render session (without reloading via `loadURL`, keeping template, styles, fonts, and book index warm across scroll jumps). Up to two idle windows are retained for two seconds. The sidebar requests up to six sheets at a time within 300 px of the viewport, preempting off-screen in-flight batches when scrolling away. It keeps up to 36 thumbnails or 12 megapixels, whichever limit comes first, plus any nearby sheets. The Inspector caches four recent batches. Captures transfer binary WebP buffers over IPC into managed `Blob` URLs.

If a sidebar batch fails, the editor retries individual sheets. Missing images keep their reserved space. If Inspector capture fails, the layout names remain selectable. Neither panel switches back to live frames.

## Regression checks

After `npm run build` and `node scripts/stage-desktop.mjs`, run `node scripts/run-smokes.mjs smoke-layout-artwork smoke-thumbnail-artwork smoke-resize-sync smoke-thumbnail-scroll smoke-layout-picture-cache`. Run `node scripts/bench-artwork.mjs` separately to measure navigation in a temporary 122-spread book and check window reuse and idle cleanup. The memory samples sum Electron process working sets, so shared pages may be counted more than once.
