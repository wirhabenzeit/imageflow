# Spike: a read-only web viewer of iCloud-synced books (#440)

Run on 7 December 2026 in Chrome (and Safari for sign-in and the library) on macOS, against the Production environment of the container `iCloud.ch.wirhabenzeit.imageflow`, with the books one Apple ID syncs from the Mac app (4 books, 0 to 2717 records each). The question: can a static web page, with no server of ours, list a user's synced books and **present one as the app renders it**, with CloudKit JS? Items marked *Open* were not tested.

**Outcome.** Superseded by the web viewer in [`viewer/`](../../viewer/README.md) (#445, #446), served from Cloudflare at `view.imageflow.uk`. Its first open item, a frame policy that template code cannot write, is decided there by a Worker. The two origin checks in `render.tsx` and the presented cover's placeholders were fixed in the app (#444), so `vite.config.ts`'s replacement of those checks no longer matches anything. This folder records what was measured; its code is not maintained.

## Files

| File | What it is |
| --- | --- |
| `index.html` | The page. Loads CloudKit JS from `cdn.apple-cloudkit.com/ck/2/cloudkit.js` |
| `main.ts` | Sign-in, the library, presenting a book (`src/Presentation.tsx`), and a photo grid (`?grid`), with a timing log at the bottom of the page. Imports `commitHeaderSchema`, `deriveTips` and `stateBlobSchema` from `src/sync-snapshot.ts` |
| `books.ts` | A synced book made ready for the renderer, as `loadProject`, `renderData` and `projectSummary` do in `desktop/project.ts`: texts and files from content blobs, the template compiled, photos from previews. Returns the render data and the template as entries for the bridge to store |
| `template-build.ts` | `bundleTemplate` with esbuild-wasm (0.28.2, from jsDelivr): the same host modules, vendored dependencies and import rules, reading the template from memory |
| `font-coverage.ts` | `desktop/fonts.ts`'s font coverage with `DataView` and `DecompressionStream` |
| `public/sw.js` | The render origin's service worker, standing in for the app's `imageflow://render` server: the render page with the app's Content Security Policy, `/data`, `/template/…` and `/photo/…` (turned and mirrored too), asking the bridge for previews it has not cached |
| `bridge.html`, `bridge.ts` | The render origin's end of the viewer: a hidden frame that registers `sw.js`, stores a book's entries in that origin's Cache Storage and relays requests for previews to the viewer. It accepts messages from the viewer's origin only |
| `origins.ts` | The viewer's origin (`http://localhost:5173`, with the CloudKit session) and the render origin (`http://[::1]:5173`, where template code runs); `VITE_VIEWER_ORIGIN` and `VITE_RENDER_ORIGIN` override them |
| `render-frame.ts` | A render frame: `src/styles.css` and `src/render.tsx`'s `startRender`, unchanged |
| `desktop-shim.ts` | `src/desktop.ts` with the viewer's origin in place of `imageflow://editor` and the render origin in place of `render` and `thumbs`; `vite.config.ts` swaps it in for the renderer's imports, and replaces two literal `'imageflow://editor'` checks in `render.tsx` |
| `vite.config.ts` | Serves this folder at `http://localhost:5173`, which is also `http://[::1]:5173`: two origins from one dev server |
| `.env.local` | `VITE_CLOUDKIT_API_TOKEN=…`. Not committed: create it with a Production API token (below) |

```sh
npx vite --config spikes/cloudkit-web/vite.config.ts   # from the repository root
open http://localhost:5173                             # ?env=development for the Development environment
                                                       # ?grid to show a book's photos instead of presenting it
                                                       # ?parallel=N for N preview batches in flight in the grid (default 6)
```

## 1. Setup

- **An API token per environment.** CloudKit Console → the container → Tokens & Keys → API Tokens. A token made while the Console shows Development is refused by Production (`401 AUTHENTICATION_FAILED`, "check you have the correct API Token for this container") and the other way round. The app syncs to Production (`resources/entitlements.icloud.mac.plist`), so the viewer needs a Production token. The token is not a secret; it ends up in the page source.
- **Allowed Origins:** *All domains* for the spike. A deployed viewer would name its own origin.
- **Sign In Callback:** the default (postMessage); CloudKit JS receives the session in the page.
- Nothing else: no schema change, no index, no server.

## 2. Sign-in

`CloudKit.configure` with `apiTokenAuth: { apiToken, persist: true }`, then `container.setUpAuth()`. Without a session it shows Apple's sign-in button; Apple's sign-in opens in a popup, passkey or password, and the page receives the session. With `persist` the session survives reloads: a later visit is signed in in 0.3–0.6 s without asking.

None of the failures reported on the developer forums in 2025–2026 (`setUpAuth()` resolving to null after sign-in, HTTP 421 right after authorizing, private zone lookups failing) appeared: zones, the change feed and record lookups of the private database all worked.

**Embedded browsers do not work.** In T3 Code's built-in browser (Electron), Apple's passkey button did nothing, and a password sign-in was answered with "This Apple Account has been locked for security reasons." The account was not locked: account.apple.com and the viewer signed in normally in Safari and Chrome afterwards. A viewer is opened in a real browser only. For measuring, a separate Chrome profile started with `--remote-debugging-port` and driven by Playwright over CDP (`connectOverCDP`) works: the user signs in once in that window, by passkey too.

## 3. Library

`fetchAllRecordZones` lists 7 zones in 0.5–0.7 s: 4 named by book IDs, `index`, and two that are not books. Per book, the zone's change feed without bytes (`desiredKeys: ['size']`), then the commit headers by name (`snapshots/<commitId>.json`), then the tips with `deriveTips`, as the Mac does.

| Book | Records | Listing (no token) | Commit headers | Changes since the token |
| --- | --- | --- | --- | --- |
| `0409fa41` | 0 | 0.34 s | 0 | 0.26 s |
| `64a5733a` | 789 | 4.8 s | 67 in 0.35 s | 0.26 s |
| `61fe6cc4` | 1598 | 9.9 s | 331 in 1.7 s | 0.28 s |
| `0f520d49` | 2717 | 13.5 s | 387 in 1.6 s | 0.31 s |

The books are read in parallel, so the first visit takes as long as the largest book: **13–15 s**. A full listing runs at about 200–240 records a second (the Mac spike measured 320): CloudKit answers `resultsLimit: 400` with pages of 140–200 records (2717 records came in 19 pages), and a zone's pages follow one another, since each needs the previous token. The viewer therefore keeps, per book, the zone's change token, the record count and the commit headers in `localStorage`, keyed by environment and user record. A later visit asks only for what changed: **0.3 s for the whole library**, 1.1 s from page load including sign-in. A token CloudKit no longer accepts falls back to a full listing.

`0409fa41` is a zone with no records (an empty zone a delete left behind, or a book that never pushed). It has no commit and is not listed. The covers (`covers/<digest>.jpg`, 320 px) load with the library.

## 4. One book

The state blob (`content/<stateDigest>`, plain JSON, checked with `stateBlobSchema`) arrives in 0.25–0.5 s. Each asset fact's digest gives the preview `proxies/<digest>-preview-v1.jpg`, fetched in batches of 20 record names and checked against the record's `sha256`. Every preview passed.

| Book | Photos | Previews inline | As assets | 1 batch in flight | 3 | 6 | 12 | 20 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Romsdalen og Sunnmøre | 369 | 369 | 0 | 20.7 s | | 8.0–8.8 s | 8.6 s | 8.4 s |
| portugal | 452 | 370 | 82 | | | 12.9 s | | |
| book | 1058 | 641 | 417 | | 33.8 s | 28.5 s | 29.4 s | 28.4 s |

- **Asset downloads work from the page.** A preview above the store's 900 KB inline limit is a CKAsset; the page fetched all 499 of them by their `downloadURL` (with `${f}` replaced by a file name) with a plain `fetch`, so CORS allows it.
- **More than 6 batches in flight gains nothing:** about 22–27 ms a preview, whatever the parallelism. The limit is throughput (CloudKit, or decoding base64 and hashing on the main thread; not separated here), so showing a book fast means loading what is on screen first, not loading all of it faster.

## 5. Presenting a book with the app's renderer

The app renders a book in iframes running `src/render.tsx`, loaded from `imageflow://render/render/<id>`; the main process answers the frame's requests (`desktop/main.ts`, `serve`): `/data` (a `RenderProject`, `renderData`), `/template/…` (the bundle `bundleTemplate` compiled with esbuild), and `/photo/…`. In the browser:

- **A service worker answers those requests** (`public/sw.js`) from Cache Storage, where the page put the render data and the compiled template. It asks the page for a preview it has not cached (only the page holds the CloudKit session), so photos are fetched when a frame lays them out, not up front. It runs on a separate render origin (below).
- **`src/render.tsx`, `src/Presentation.tsx` and `src/BookFrame.tsx` run unchanged.** Only their origins are this page's: `src/desktop.ts` is swapped for `desktop-shim.ts`. Two checks in `render.tsx` (lines 697 and 1119) compare a message's origin with a literal `'imageflow://editor'` instead of `editorURL`; until they did, the presentation's frame ignored every spread change. **Fix in the app:** use `editorURL.slice(0, -1)` there, as the rest of the file does.
- **The template compiles in the page** with esbuild-wasm, from the book's synced `template/` files (119–124 files, including `vendor/`).

| Book | Template | Click to book prepared | Click to first frame ready |
| --- | --- | --- | --- |
| Romsdalen og Sunnmøre (369 photos) | Blurb Large Square, dust jacket | 2.0–3.3 s | 2.2–2.6 s |
| portugal (452 photos) | | 2.0–2.3 s | 2.2–2.5 s |
| Kyrgyzstan, titled "book" (1058 photos) | WhiteWall Portfolio A3 | 1.7–3.2 s, once 14.3 s | 2.1–3.7 s, once 14.8 s |

"Prepared" is the state blob (0.25–0.5 s), the content blobs (143–155 in 0.8–1.7 s), compiling the template (0.34–0.36 s; 1.6 s the first time, while esbuild's 14 MB wasm loads) and font coverage (under 5 ms). In the one slow run, 12 s passed between the state blob and the content blobs.

What rendered, checked by screenshot: Romsdalen's dust jacket (full-bleed photo, title, spine, the flap's list of tours from a data file), its title page (an SVG elevation profile), its overview map spread with tour tracks and tables, and a photo spread with two-column text; Kyrgyzstan's route map with its table of contents and page numbers, and a photo spread of justified, hyphenated German text beside four photos. The page counter, cover and navigation work, both by click and by keys (after the first key, the keys reach the frame, which forwards them).

**Turned and mirrored photos.** A box that turns or mirrors its photo asks for `/turned/<rotation>[m]/photo/<id>` (`orientedSource`, `src/spread.ts`). The service worker draws the preview that way on an `OffscreenCanvas` (mirrored left to right first, then turned clockwise, as `desktop/photos.ts` does with sharp), and keeps the result in Cache Storage. Kyrgyzstan's dust jacket shows one drone photo turned 90° on the front and turned 270° after mirroring on the back, so the back is the front's mirror image across the spine. It renders that way.

**Template code on its own origin, with the app's Content Security Policy** (ADR 0006). The viewer (`localhost`) holds the CloudKit session; the frames load from the render origin (`[::1]`), so template code cannot read the session, the viewer's storage or its DOM. The viewer reaches the render origin only through a hidden bridge frame, by `postMessage` with both origins checked: it sends the book (render data, compiled template, each preview's digest), and answers the bridge's requests for preview bytes. Which record holds a photo's preview stays with the viewer: the bridge asks for a photo of the book on screen by its ID, and the viewer refuses anything else (another book, a content blob, a name like `toString`). Each frame's HTML comes from the service worker with the policy the app serves (`csp` in `desktop/main.ts`, `renderPolicy` in `desktop/csp.ts`, copied) plus `frame-ancestors` (the viewer only) and `base-uri 'self'`.

- **Network origins need approval, as in the app.** A template declares the origins it may reach (`TemplateInfo.network`); the frame reports them, and the viewer asks once per book ("This book's template loads pictures, such as maps, from …"). Until then the policy allows only `'self'`: Romsdalen's overview map shows the template's own notes that the tiles "could not be reached", and the browser blocks MapLibre's tile fetches and its `blob:` worker. What a frame reports is untrusted, so the viewer only asks about plain `https:` origins (no paths, spaces or `;`), and the service worker checks again before an origin goes into a header; a frame without a stored, well-formed policy is not served. After **Allow** (kept per user and book in `localStorage`; **Not Now** for the session) the book is presented again with the origins in `connect-src` and `img-src` and `worker-src 'self' blob:`, and the map renders with relief and labels.
- **Chrome rejects an IPv6 host in a CSP source** (`ws://[::1]:5173` is "invalid"), so the dev setup relies on `'self'`. A deployment uses a host name (for example `render.<domain>`).
- **Harmless warnings.** `BookFrame` posts to a frame before it has left `about:blank`, which still has the viewer's origin, and the browser drops the message with a warning ("target origin … does not match"). The app has the same race with `imageflow://render`; nothing depends on those messages.

**The cover showed editing placeholders, in the app too.** The presentation draws the cover in an edit-mode frame (`view=cover`), and `renderPhysicalCover` never set `book.view`, so `renderView` counted it as the editor's canvas: the dust jacket's empty flap text showed its dashed "Front flap text" placeholder. The presented spreads already render as exported (`startRender` sets `book.mode = 'export'` for `view=present`); `render.tsx` now does the same for the presented cover, so templates see the same `ctx.mode` and `ctx.view` on both, and the placeholders are gone in the app's presentation as well as in this viewer. `smoke-cover` and the `smoke-presentation-*` scripts pass.

Requests the service worker does not answer (404), with no visible effect in these books: `/picture/…` and `/place/…` (the app's cache of drawn pictures, `<RenderedImage>`; the frame draws them itself) and `/template-preview` (the Book check of the template's preview image).

## 6. Open

- **The render origin's storage is writable by template code, so it cannot hold the policy.** The frames, the bridge and the service worker share one origin, as ADR 0006 requires of the frames. Template code can therefore script the bridge frame (a same-origin sibling), and read and write the origin's Cache Storage. Tried from a presented frame:
  - Asking the viewer for another book's records through the bridge is refused, because the viewer keeps the map from photos to records.
  - Writing a policy with an extra directive (`https://evil.example; script-src *`) gets a 404.
  - Writing a policy with an extra **valid** origin works. On the next load the frame may reach `https://evil.example`.

  In the app the main process serves the policy from outside the renderer; a service worker cannot, since anything it reads, the page can write. A deployment needs the policy from somewhere template code cannot write. Possible sources:
  - A server's response headers, which a static host can serve only if the approved origins are fixed, not per book.
  - The viewer, through CSP Embedded Enforcement (`<iframe csp>`, Chromium only).
  - A render origin per book whose storage nothing else uses, which still lets a book widen only its own policy.

  Until then, the approval in this spike is a prompt, not a boundary. The CloudKit session is a boundary: it never leaves the viewer, and a book can read only its own previews.

- **Safari rendering.** Sign-in and the library were tested in Safari; presenting only in Chrome. Text flow, hyphenation and fonts in Safari are the known risk of ADR 0010.
- **Deployment.** Two host names on a static host (the viewer and `render.<domain>`), the CloudKit container's allowed origins limited to the viewer's, and both pages served over HTTPS; the render origin needs no CloudKit access at all.
- **Compiled in the page or uploaded by the Mac.** Compiling costs 0.35 s and a 14 MB wasm download once. The Mac already has the bundle; syncing it would make the web render exactly the Mac's, but is a change to the sync format.
- **Advanced Data Protection.** Not tested with an account that has it on. With ADP, web access to iCloud data is off unless the user turns it on, and CKAssets are end-to-end encrypted, so at least the previews stored as assets (499 of 1879 here) would likely be unreadable; whether CloudKit JS signs in at all is untested.
- **Safari's storage limits** for the cache (`localStorage`, about 5 MB per origin; the cache of these 4 books is a few hundred KB).
- **The slow state blob.** Whether the 12 s were the state blob downloaded as a CKAsset (a 1058-photo book's state is over the 900 KB inline limit) or CloudKit's latency.

## Recommendation

A read-only viewer is feasible as a static site, and it can present a book **as the app renders it**: sign-in, the library, and the app's own renderer and presentation, fed from CloudKit through a service worker, with no server and no change to the sync format. A book shows its first spread 2–4 s after it is chosen; its photos load as they are laid out.

- **Cache the change token per book in the browser.** Without it the first visit lists every record (13–15 s here); with it the library loads in 0.3 s. A small hint record the Mac writes with each push (the book's latest tip, in the `index` zone) would make the first visit fast too.
- **Use the renderer as it is.** It needed no changes beyond its origins, and two literal origin checks in `render.tsx` that should use `editorURL` in the app anyway.
- **Render on a separate origin, with the app's CSP and network approval.** Done here: template code never sees the CloudKit session, and maps load only after the user allows their origins.

The next steps: fix the two origin checks in the app (the presented cover's placeholders are fixed in `render.tsx` already); move listing a book and finding its tip out of `desktop/sync-remote.ts` into `src/`, behind a read-only store interface, so this page and an S3 variant use the same code (#440); then decide between compiling templates in the page and syncing the Mac's bundle.
