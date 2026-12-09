# ImageFlow Viewer

A read-only web page that lists the books a user syncs to iCloud and presents one with the app's own renderer (#440). The browser reads iCloud itself with CloudKit JS; there is no account system, database or stored secret of ours. It grew out of the spike in [`spikes/cloudkit-web`](../spikes/cloudkit-web/README.md), which has the measurements and the reasoning.

Scope for now: the signed-in user's own books, from iCloud only.

## Two origins, one deployment

| Origin | What runs there | Files |
| --- | --- | --- |
| `https://view.imageflow.uk` | The viewer: sign-in, the library, the presentation. Holds the iCloud session | `index.html`, `main.ts`, `books.ts`, `template-build.ts`, `font-coverage.ts` |
| `https://render.imageflow.uk` | A book's template code, in the app's render frames (ADR 0006). Never sees the session | `bridge.html`, `bridge.ts`, `frame.html`, `render-frame.ts`, `public/sw.js` |

One Cloudflare Worker (`worker.ts`, `wrangler.jsonc`) serves both from the same static build and decides what each host may serve. The service worker on the render origin answers a frame's requests for the book's data, template and photos, as the app's main process does; photos come from the viewer through the bridge, which serves only photos of the book on screen.

**The frame's Content Security Policy** comes from the Worker, because template code can write everything the render origin stores. The viewer puts the network origins the user allowed into the frame's address (`policy.ts`, `renderId`), and the Worker turns them into the policy only when the browser reports that another origin opened the frame (`Sec-Fetch-Site`, `Sec-Fetch-Dest`). A frame that navigates itself gets the policy without network origins. Frames are also sandboxed, so they cannot open windows or navigate the viewer away.

## Build and run

```sh
npm run viewer:build     # type check, then a production build into viewer/dist
npm run viewer:dev       # a local build, served by `wrangler dev` at http://localhost:5173
```

- **API token.** The build reads `VITE_CLOUDKIT_API_TOKEN`: locally from `viewer/.env.local` (not committed), on Cloudflare from the build's variables. Make it in CloudKit Console → the container → Tokens & Keys → API Tokens, for the Production environment. It is not a secret, since it ends up in the page; limit its *Allowed Origins* to the viewer's origin.
- **Origins.** A production build uses the origins of `.env.production`; the Worker has the same two in `wrangler.jsonc`. Any other mode builds for `http://localhost:5173` (viewer) and `http://127.0.0.1:5173` (render), which `wrangler dev --env local` answers from one port.
- **Sign-in needs a real browser.** Apple's sign-in fails in embedded browsers (the spike's README, §2).
- `?env=development` reads CloudKit's Development environment, `?grid` shows a book's photos instead of presenting it.

## Deploying on Cloudflare

The Worker project is connected to this repository (Workers → Create → Import a repository), with the repository root as its root directory:

| Setting | Value |
| --- | --- |
| Build command | `npm run viewer:build` |
| Deploy command | `npx wrangler deploy --config viewer/wrangler.jsonc` |
| Build variable | `VITE_CLOUDKIT_API_TOKEN` = the Production API token |
| Build variable | `ELECTRON_SKIP_BINARY_DOWNLOAD` = `1` (the build needs none of the app's Electron) |

`wrangler.jsonc` names the two hosts as custom domains, so a deployment attaches them; `imageflow.uk` must be a zone of the same Cloudflare account.

## The page

- **Signed out:** one panel with Apple's sign-in button. **Signed in:** the library, a grid of the books with their synced thumbnail, title and date.
- **A book** opens over the library at `#book/<id>`, so Back closes it, Forward opens it again, and a reload stays in the book. The buttons over the book close it, show all spreads and list the keyboard shortcuts; they fade while the pointer rests.
- **The thumbnail** is the front cover when the book has an exterior cover, else the first page: it is what the Mac app syncs (`captureCover` in `desktop/main.ts`).
- **`?debug`** shows the sync log under the page; `?debug&grid` also lists a book's photos instead of presenting it.

## Tests

`tests/viewer-policy.test.ts` (in `npm run test:unit`) covers what decides a frame's policy and what each origin serves. `npm run build` type checks this folder. Presenting a real book needs an Apple sign-in and is checked by hand.

## What stays in the browser

- **The book on screen only.** A tab keeps the book it presents (render data, compiled template, the previews fetched so far) in a cache of its own on the render origin, and deletes it when another book opens or the presentation closes. A book's template code therefore finds no other book there. Signing out deletes every tab's books, and a tab that starts alone deletes what closed tabs left behind.
- **Two tabs** each keep their own book; the service worker asks every tab for a photo, and the one presenting the book answers.
- **The library's cache** (`localStorage` of the viewer's origin): per book, the zone's change token, its record names and commit headers (with the book's title), and the network origins allowed for it. No photos. Signing out deletes it; a session that merely expired keeps it, so the next visit need not list every record again.
- **The session cookie** is CloudKit JS's, on the viewer's host. A page on the render origin cannot read it, but could set a cookie of the same name for all of `imageflow.uk`; the viewer expires domain-wide cookies before CloudKit JS starts, which does not cover one set while the page is open. Serving the render origin from another registrable domain would rule this out altogether.

## Not done yet

- Signing out was not exercised by hand (it would end the test profile's session); it uses the same deletion as closing a book.
- The read path is still the spike's own (`main.ts`, `books.ts`), not shared with `desktop/sync-remote.ts`.
- The library's cache keeps every record name of a book, which is large for many big books.
