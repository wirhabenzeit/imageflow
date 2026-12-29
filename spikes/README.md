# Spikes

Experiments that answered a question before the feature was built. Each folder's README records what was measured and when. None of this code is shipped, built or tested with the app, and none of it is maintained: the production code named below superseded it.

| Spike | Question | Superseded by |
| --- | --- | --- |
| [`electron`](electron/README.md) | Can templates render as HTML/CSS in Electron and export a print PDF from it? | The app itself (`desktop/`, `src/`); [ADR 0001](../docs/decisions/0001-rendering.md) |
| [`pdf-format`](pdf-format/README.md) | Which page boxes, bleed, fonts and colour does Chromium's PDF need for a printer? | [`desktop/export.ts`](../desktop/export.ts) |
| [`text-flow`](text-flow/README.md) | Can one Markdown source flow through a chain of boxes of different sizes? | The flow engine, [`src/text-flow.js`](../src/text-flow.js) |
| [`cover-sizing`](cover-sizing/README.md) | How do printers size a cover and its spine? | [`src/cover.ts`](../src/cover.ts) and the starter's print presets ([`sample/starter/template/print-presets.ts`](../sample/starter/template/print-presets.ts)); its measurements are test fixtures in [`tests/fixtures/cover-sizing`](../tests/fixtures/cover-sizing) |
| [`lightroom-classic`](lightroom-classic/README.md) | What can a Lightroom Classic plugin report and render, and how fast? | [`resources/ImageFlow.lrplugin`](../resources/ImageFlow.lrplugin), [`desktop/lightroom`](../desktop/lightroom) and [`desktop/providers/lightroom.ts`](../desktop/providers/lightroom.ts); [ADR 0011](../docs/decisions/0011-lightroom-classic.md) |
| [`cloudkit`](cloudkit/README.md) | Can CloudKit serve as a sync backend beside an S3 bucket? | [`desktop/native/cloudkit.mm`](../desktop/native/cloudkit.mm) and [`desktop/sync-store-cloudkit.ts`](../desktop/sync-store-cloudkit.ts); [ADR 0012](../docs/decisions/0012-sync-backend-and-library.md) |
| [`apple-photos`](apple-photos/README.md) | What does PhotoKit give for linking photos from the Photos library? | [`desktop/native/photos.mm`](../desktop/native/photos.mm) and [`desktop/providers/photos.ts`](../desktop/providers/photos.ts); [ADR 0013](../docs/decisions/0013-apple-photos.md) |
| [`cloudkit-web`](cloudkit-web/README.md) | Can a static web page list a user's iCloud-synced books with CloudKit JS and present one with the app's renderer, with no server? | The web viewer, [`viewer/`](../viewer/README.md) |
| [`ipad-webkit`](ipad-webkit/README.md) | Can an iPad app embed the editor page in a WKWebView: schemes, page channel, touch, keyboard, and sheets that look as in Chromium? | [`mac/Sources/WebPages`](../mac/README.md#books-shown-with-webkit), with which the Mac app can show books; the iPad app is to be built on it |
