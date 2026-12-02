# Testing and CI

```sh
npm run test:unit       # unit tests
npm run test:desktop    # build, full unit tests and desktop suite
npm run test:desktop:suite # the full smoke suite, of an existing build
npm run test:desktop -- --visible  # include native desktop checks (CI or VM)
npm run test:packaged   # package and test the app
```

Desktop checks require [Poppler](https://poppler.freedesktop.org) (`brew install poppler`). They cover rendering, PDF geometry, text flow, preflight, imports, autosave and live reload.

The smoke runner defaults to invisible windows: no native focus, fullscreen, Dock icon or interactive dialogs. Unexpected native prompts and uncaught exceptions fail with a terminal error; tests exercising confirmations mock their answers explicitly. `smoke-inline-editors` and `smoke-mcp-context` require compositor hit testing in shown windows and are reported as skipped. Use `node scripts/run-smokes.mjs --visible <scripts…>` or the full-suite command above on an isolated desktop to include them and the native presentation focus/fullscreen checks. Direct invocation of those two scripts also requires `--visible`. Build and staging must finish before running smoke scripts. An already-running staged app must be restarted to pick up these changes.

`test:desktop:suite` names its smoke scripts one by one, so a new `scripts/smoke-*.mjs` runs nowhere until it is added there (`tests/ci-workflow.test.ts` checks that the nightly jobs together run exactly that list). Of the scripts in `scripts/`, one is not in it: `smoke-document-registration` is packaged-only. It checks the built app bundle's document types and Finder open events, and runs in `npm run test:packaged:existing`.

`smoke-ui-polish` (native Undo in text fields, Delete and zoom shortcuts, the custom editor's keys, selection and Quick Look in the Assets window) runs in the nightly suite only. It passes on an idle Mac in under 25 s, and failed one run of five on a busy one, with a 30 s timeout at the custom editor's Escape key.

`npm run test:desktop:smoke` is the part of the suite that pull requests run ([below](#continuous-integration)), and `npm run test:updates` the updater and quit scripts alone.

Packaged checks cover document registration, Finder open events, proof and print export, linked sources and the MCP bridge. Use `npm run test:packaged:existing` to test an existing build. Packaged checks include Finder integration and the visible MCP context test, so run them on an isolated desktop too.

## Sync through an S3-compatible bucket

The S3 store (`desktop/sync-store-s3.ts`) is tested against an in-process fake server (`tests/s3-fake.ts`) that checks every request's SigV4 signature and payload SHA-256 and injects failures; `npm run test:unit` runs the store conformance suite against it, and the core set of the sync engine scenarios (`core` and `coreEach` in `tests/sync.test.ts`, about 30 tests) against the memory store. The rest of that file (`test`, `each`) runs only in the full run: add new sync tests there unless they guard a user's data or are the one test of a feature. `npm run test:unit:full` runs all of them, also against the folder store, the fake S3 server and the fake CloudKit, which takes several minutes; `npm run test:desktop`, and so the nightly run, includes it.

The same tests run against a real bucket when these variables name one, which is how the spike of #281 is run against R2, B2, MinIO or S3. Use a bucket (or a prefix) for tests only and a key limited to it; each run writes below `<prefix>run-<uuid>/` and deletes what it wrote at the end.

```sh
export IMAGEFLOW_S3_TEST_ENDPOINT=https://<account>.r2.cloudflarestorage.com   # https, or http://127.0.0.1:9000 for a local MinIO
export IMAGEFLOW_S3_TEST_REGION=auto                     # us-east-1, auto for R2, the bucket's region for B2 (us-west-004, …)
export IMAGEFLOW_S3_TEST_BUCKET=imageflow-test
export IMAGEFLOW_S3_TEST_ACCESS_KEY_ID=…
export IMAGEFLOW_S3_TEST_SECRET_ACCESS_KEY=…
export IMAGEFLOW_S3_TEST_PREFIX=imageflow-test/          # optional
export IMAGEFLOW_S3_TEST_ADDRESSING=path                 # optional: path or virtual
export IMAGEFLOW_S3_TEST_REPORT=s3-spike-r2.json         # optional: the spike's answers as JSON
npm run test:unit:full
```

`tests/sync-s3-real.test.ts` answers the spike's questions (conditional writes, checksum verification, addressing, listing right after a put, a large single PUT) as test diagnostics and in the report file. Never commit the variables or the report's endpoint if it names an account.

In the app, Settings → Sync offers an S3-compatible bucket; iCloud only in a build signed with the provisioning profile, and a folder only with `IMAGEFLOW_SYNC_FOLDER=1` (see [setup](setup.md)). Development builds can keep the bucket's access key in memory instead of the keychain with `IMAGEFLOW_SYNC_CREDENTIALS=memory`. The sync smokes (`smoke-sync`, `smoke-sync-auto`, `smoke-sync-settings`, `smoke-library`) set the folder backend up in a profile's `settings.json`. `smoke-sync-settings` also counts the storage and runs Clean Up over the fake S3 server. Clean Up's grace period is tested by passing a later `now` to `planCleanUp` (`desktop/sync-sweep.ts`) instead of ageing objects, so the sweep tests run against every store (`each` in `tests/sync.test.ts`). `smoke-sync` turns *Sync automatically* off, so every sync in it is one it asks for; `smoke-sync-auto` covers automatic sync with a short idle wait (`IMAGEFLOW_SYNC_IDLE_MS`) and automatic syncs slowed down (`IMAGEFLOW_SYNC_TEST_SLOW_MS`), so an edit meets one; `smoke-sync-poll` a book in the background that takes another Mac's changes by itself within a short look interval (`IMAGEFLOW_SYNC_POLL_MS`), with the sync state and warnings agents see over MCP.

Push notifications from iCloud (#284) need a signed build with the `aps-environment` entitlement: the unit tests cover the subscription over the fake CloudKit and the scheduler that a push starts, not the push itself.

## Flaky tests

CI's hosted Macs have a few slow cores, so a test that waits for the wrong thing, or an app timeout that is too tight, fails there now and then while passing locally. To make such failures show up on a fast Mac, run the scripts at background priority, which keeps them on the efficiency cores (three to four times slower, about like CI), again and again:

```sh
npm run build && node scripts/stage-desktop.mjs
node scripts/stress-smokes.mjs --runs 5 --load 0 smoke-ui-details smoke-quit   # background priority only
node scripts/stress-smokes.mjs --runs 5 smoke-ui-details                       # plus 6 busy loops: far slower than CI
```

The logs of failed runs are kept in `.build/stress/`. When a test times out waiting for the book, `describeBookFrames(page)` from `scripts/ui-actions.mjs` reports what each book view and thumbnail frame shows, read inside the frames. After an edit, wait with `bookShows(page, { since })` until the book view shows the edited revision: a frame marked ready may still be the previous revision's. Close the app in cleanup with `closeApp(app)`, which kills an app that does not quit, so the test's own error is reported instead of the 6-minute script limit.

## Performance at a real book's size

The sample books are small, so they hide costs that only a long book shows. `scripts/heavy-book.mjs` writes a heavy test book to `.build/heavy-book/`: 244 pages, 300 linked photos at camera size, long Markdown stories with front matter, and a Terrain layout whose picture is drawn on a canvas about as slowly as a map's relief. It works offline. The photos are generated once (about 1.8 GB, 1–2 minutes) and kept. `approvals.json` beside the book holds the approvals its linked photos need in a test profile.

```sh
npm run build && node scripts/stage-desktop.mjs
node scripts/bench-edits.mjs            # Add, Delete, Move Down and Duplicate on the heavy book
node scripts/bench-edits.mjs --photo    # also removing a photo from its box with Backspace, and Undo
node scripts/bench-edits.mjs --book ~/Books/Trip.imageflow   # a copy of your own book, with your app's approvals
```

For each edit it reports the first painted frame that shows it (*feedback*), when the book view shows its render (*shown*), and when the window stops changing (*settled*). With a profiling build (`IMAGEFLOW_PROFILE=1 npx vite build`), `--profile` adds the render steps and every picture drawn. A benchmark that shows no photos fails, rather than measuring a book without them.

Older benchmarks are kept beside it; none of them runs in CI. `bench-insert.mjs`, `bench-render.mjs` and `profile-editor.mjs` say how to run them in their header; the table says it for the other two:

| Script | Measures |
| --- | --- |
| `scripts/bench-insert.mjs --book <book>` | Adding a spread to a copy of an existing book, until the book view and thumbnails show it; `--double` for two in a row, `--profile` for CPU profiles of the new render frames. `bench-edits.mjs` covers the same edit on the heavy book. |
| `scripts/bench-render.mjs` | One edit until every book frame is ready, memory, and rapid consecutive edits, on a book built from the starter's spreads. |
| `scripts/bench-authoring.mjs` | The MCP authoring calls on a 300-photo book. Its commands are `prepare`, `prepare-baseline` and `run --app <staged desktop> --label <baseline\|current>`; the [large-book authoring benchmark](../authoring-performance.md) gives the full sequence under *Reproduce*. |
| `scripts/profile-editor.mjs`, `scripts/summarize-editor-profile.mjs` | React commits in the editor, by scenario and component; `profile-editor.mjs` prints the folder it wrote its recordings to, and `node scripts/summarize-editor-profile.mjs <that folder>` prints a line per scenario and writes `summary.json` there. Results of two passes are in [`docs/performance`](../performance/editor-2026-11-15/README.md). |

## Environment variables

Variables that tests, smoke scripts and development builds read. A packaged app ignores the ones that only serve tests and development: `IMAGEFLOW_SYNC_CREDENTIALS`, `IMAGEFLOW_SYNC_IDLE_MS`, `IMAGEFLOW_SYNC_POLL_MS`, the `IMAGEFLOW_SYNC_TEST_*` delays, `IMAGEFLOW_LIGHTROOM_MODULES`, `IMAGEFLOW_BENCHMARK`, and the `IMAGEFLOW_DEV_*` and preview-rendering variables. It does read `IMAGEFLOW_SYNC_FOLDER`.

| Variable | Read by | What it does |
| --- | --- | --- |
| `SMOKE_TIMEOUT_MINUTES` | `scripts/run-smokes.mjs` | Time limit per smoke script, after which it and its app are killed. Default 6. |
| `SMOKE_RETRIES` | `scripts/run-smokes.mjs` | How often a script that exits with a failure is run again. Default 1 on GitHub Actions and 0 elsewhere. A script that passes the second time is reported as flaky and does not fail the run; timeouts are not retried. |
| `SMOKE_SHARD` | `scripts/run-smokes.mjs` | `1/2`, `2/2`, …: run every nth of the scripts named, for jobs that run side by side. Same as `--shard=`. |
| `SMOKE_DUMP` | `scripts/smoke-photo-render.mjs` | A file to write the exported PDF's drawing operators to, to see why the clipping check failed. |
| `SMOKE_OTHER` | `scripts/smoke-layout-picture-cache.mjs` | The ID of the spread the script moves to and back from (default `last-notes`). |
| `IMAGEFLOW_HIDE_WINDOW` | the app | `1` keeps windows hidden and out of the Dock, with no native focus or dialogs. The smoke runner sets it unless `--visible` is given. |
| `IMAGEFLOW_TEST_FULL` | `tests/sync.test.ts` | `1` runs every sync scenario, not the core set. Set by `npm run test:unit:full`. |
| `IMAGEFLOW_SYNC_TEST_STORE` | `tests/sync.test.ts` | `folder`, `s3` or `cloudkit`: the store the sync scenarios run against (memory otherwise). Set by `tests/sync-folder-store.test.ts` and its siblings, which `--store=` of `scripts/test-unit.mjs` selects. |
| `IMAGEFLOW_S3_TEST_*` | `tests/s3-remote.ts` | A real bucket for the S3 tests; see [above](#sync-through-an-s3-compatible-bucket). |
| `IMAGEFLOW_SYNC_FOLDER`, `IMAGEFLOW_SYNC_CREDENTIALS`, `IMAGEFLOW_SYNC_IDLE_MS`, `IMAGEFLOW_SYNC_POLL_MS` | the app | The folder backend, keys kept in memory, and shorter waits for automatic sync; see [setup](setup.md). A packaged app reads only the first. |
| `IMAGEFLOW_SYNC_TEST_SLOW_MS` | the app | Makes each automatic sync wait this long at its start, so a test's edit meets one (`smoke-sync-auto`, `smoke-sync-sending`). |
| `IMAGEFLOW_SYNC_TEST_SENDING_MS` | the app | Makes a sync wait this long while it sends its previews, so `smoke-sync-sending` can read, save and stop during a long first sync. |
| `IMAGEFLOW_SYNC_TEST_DOWNLOAD_MS` | the app | Slows a library download down, so `smoke-library` sees its progress. |
| `IMAGEFLOW_TEMPLATES` | the app | Another template library folder (`smoke-template-library`, `smoke-template-previews`); see [setup](setup.md). |
| `IMAGEFLOW_LIGHTROOM_MODULES` | the app | Another Lightroom Modules folder for **Install Plugin**, so trying the install never touches Lightroom's own. |
| `IMAGEFLOW_CLOUDKIT_ADDON` | `tests/cloudkit-real.ts` | The path of the built CloudKit addon. `npm run test:cloudkit` (`scripts/test-cloudkit.mjs`) sets it; it is not set by hand. |
| `IMAGEFLOW_DEV_SERVER`, `IMAGEFLOW_DEV_STATE`, `IMAGEFLOW_DEV_SAMPLE`, `IMAGEFLOW_DEV_PORT` | the app, `vite.config.ts` | Set by `npm run dev` (`scripts/dev.mjs`): the Vite server the windows load from, the file that remembers which books were open, the sample folder used in place of the staged one, and the server's port. Not set by hand. |
| `IMAGEFLOW_RENDER_TEMPLATE_PREVIEWS`, `IMAGEFLOW_SAMPLE` | the app | Set by `scripts/render-template-previews.mjs` during packaging: render the built-in templates' opening spreads into this folder, from these sample books, and quit. |
| `IMAGEFLOW_PROFILE` | `vite build` | `1` builds the renderer with render timings for the benchmarks above. |
| `IMAGEFLOW_BENCHMARK` | the app | Set by `scripts/bench-authoring.mjs`; see the [benchmark](../authoring-performance.md). |
| `IMAGEFLOW_APP` | `.claude-plugin/imageflow-mcp.sh` | The ImageFlow.app whose MCP bridge the Claude plugin starts, when it is not in `/Applications` or `~/Applications`. Not read by the app or the tests. |

## Continuous integration

GitHub Actions runs:

The **CI** workflow (`ci.yml`) runs on every pull request and every push to `main`:

- **check:** build, app/template/API type checks and unit tests on Linux (`npm run test:unit`, without the sync engine reruns per store). Its last step, `npm run compat:report`, lists changes to the book format, the template API and the MCP tool shapes against `tests/compat/api-snapshot.json`; it reports and never fails ([`tests/compat/README.md`](../../tests/compat/README.md)).
- **changes:** decides whether a pull request needs the macOS job (`scripts/ci-changes.mjs`). A pull request that only touches files no smoke script reads (`site/`, `spikes/`, `notes/`, decision records, benchmarks, images, the README, other workflows) skips `desktop`; anything else, an unreadable diff and every push to `main` run it.
- **desktop:** `npm run test:desktop:smoke -- --visible` on Apple silicon, eight to ten minutes. Its twenty scripts cover the app in the background (`smoke-background`); details of the editor's interface (`smoke-ui-round2`, `smoke-ui-details`, `smoke-mac-titlebar`, `smoke-thumbnail-scroll`, `smoke-rotate`); presentation windows (`smoke-presentation-startup`, `-window`, `-reload`, `-pictures`) and pictures that fail to load (`smoke-picture-failures`); the main end-to-end run of imports, editing, rendering and saves (`smoke-desktop`); print export, proofs and covers (`smoke-export`, `smoke-proof`, `smoke-cover`); creating, opening and closing books (`smoke-project-lifecycle`); the updater and quitting (`smoke-updates`, `smoke-quit`); the frozen compatibility books (`smoke-compat-books`); and one sync run (`smoke-sync`).

Keep `check` and `desktop` lean: a new smoke script or a slow test suite goes into `npm run test:desktop`, not into the PR checks, unless it guards something a PR is likely to break.

Other workflows:

- **Pages** (`pages.yml`): site build and internal link checks on every pull request, with documentation and update feeds published together from `main`. See [Documentation site](docs-site.md).
- **Packaged app** (`packaged.yml`): `npm run test:packaged` on every push to `main`, about fifteen minutes, without release credentials. Pull requests do not wait for it. The Release workflow refuses a tag whose commit has no passing run; rerun it from Actions after a flaky failure.
- **Signed upgrade test** (`upgrade-test.yml`): real signed upgrades between four builds, in the protected `release` environment. The Release workflow calls it before drafting a release, and it can be started by hand on an existing version tag; see [Automated signed upgrade test](../releasing.md#automated-signed-upgrade-test).
- **Template screenshots** (`template-screenshots.yml`): regenerates `docs/images/` from the built-in samples and opens a pull request with them. Started by hand from `main`; see [Template screenshots](docs-site.md#template-screenshots).
- **Release** (`release.yml`): on a version tag; see [Releasing](../releasing.md).

The **Full desktop suite** workflow runs the complete desktop suite nightly on `main` (02:30 UTC), in jobs that run side by side: the full unit tests (`--full --without-stores`), the sync scenarios against each other store (`--full --store=…`), and every smoke script in two halves (`SMOKE_SHARD`), among them `smoke-sync-auto`, `smoke-sync-settings` and `smoke-library`, so a breakage shows up the day after the merge that caused it; start it from Actions to check a branch or release candidate. Each smoke script has a time limit (`SMOKE_TIMEOUT_MINUTES`, default 6), and the run reports every failing script at the end. The release workflow runs packaged-app checks. Review UI appearance and animation manually.

Use `npm run test:updates` for the focused updater and quit checks. `npm run test:upgrade:signed` exercises real signed upgrades; see [Automated signed upgrade test](../releasing.md#automated-signed-upgrade-test) for its requirements.

For branch protection, require the `check` and `desktop` checks produced by GitHub Actions after both have passed. A pull request on which `changes` skips `desktop` still satisfies it: GitHub counts a job skipped by its own condition as passed. The repository is public; `desktop` has a second condition that would skip pull requests in a private repository, to save macOS minutes.
