# Testing and CI

```sh
npm run test:unit       # unit tests
npm run test:desktop    # build, full unit tests and desktop suite
npm run test:desktop:suite # the full smoke suite, of an existing build
npm run test:desktop -- --visible  # include native desktop checks (CI or VM)
npm run test:packaged   # package and test the app
npm run test:pr         # what a pull request needs tested on a Mac, with the result on its commit
```

Desktop checks require [Poppler](https://poppler.freedesktop.org) (`brew install poppler`). They cover rendering, PDF geometry, text flow, preflight, imports, autosave and live reload.

The smoke runner defaults to invisible windows: no native focus, fullscreen, Dock icon or interactive dialogs. Unexpected native prompts and uncaught exceptions fail with a terminal error; tests exercising confirmations mock their answers explicitly. `smoke-inline-editors` and `smoke-mcp-context` require compositor hit testing in shown windows and are reported as skipped. Use `node scripts/run-smokes.mjs --visible <scripts…>` or the full-suite command above on an isolated desktop to include them and the native presentation focus/fullscreen checks. Direct invocation of those two scripts also requires `--visible`. Build and staging must finish before running smoke scripts. An already-running staged app must be restarted to pick up these changes.

`test:desktop:suite` names its smoke scripts one by one, so a new `scripts/smoke-*.mjs` runs nowhere until it is added there (`tests/ci-workflow.test.ts` checks that the nightly jobs together run exactly that list). Of the scripts in `scripts/`, one is not in it: `smoke-document-registration` is packaged-only. It checks the built app bundle's document types and Finder open events, and runs in `npm run test:packaged:existing`.

`smoke-ui-polish` (native Undo in text fields, Delete and zoom shortcuts, the custom editor's keys, selection and Quick Look in the Assets window) runs in the nightly suite only. It passes on an idle Mac in under 25 s, and failed one run of five on a busy one, with a 30 s timeout at the custom editor's Escape key.

`npm run test:desktop:smoke` is the part of the suite that pull requests need ([below](#before-a-pull-request-the-tests-on-a-mac)), and `npm run test:updates` the updater and quit scripts alone.

Packaged checks cover document registration, Finder open events, proof and print export, linked sources and the MCP bridge. Use `npm run test:packaged:existing` to test an existing build. Packaged checks include Finder integration and the visible MCP context test, so run them on an isolated desktop too.

## Sync testing

`npm run test:unit` runs the store conformance suite against the memory, folder and fake CloudKit stores, and the core set of the sync engine scenarios (`core` and `coreEach` in `tests/sync.test.ts`, about 25 tests) against the memory store. The rest of that file (`test`, `each`) runs only in the full run: add new sync tests there unless they guard a user's data or are the one test of a feature. `npm run test:unit:full` runs all of them, also against the folder store and the fake CloudKit, which takes several minutes; `npm run test:desktop`, and so the nightly run, includes it.

The pull request run is meant to take about two minutes on a hosted runner. Other files keep to that the same way: a test marked `nightly` (`tests/nightly.ts`) runs only in the full run and is listed as skipped in the short one. Tests that need a real book make it with `copyLeanStarter` (`tests/lean-starter.ts`), the starter with small photos and without its map library: opening, syncing and copying a book hashes and decodes all of it each time. The short run also leaves out the disk flush after each saved file (`scripts/test-without-fsync.mjs`). `node scripts/test-unit.mjs --timings` prints the slowest files and tests.

In the app, Settings → Sync offers iCloud only in a build signed with the provisioning profile, and a folder only with `IMAGEFLOW_SYNC_FOLDER=1` (see [setup](setup.md)). The sync smokes (`smoke-sync`, `smoke-sync-auto`, `smoke-sync-settings`, `smoke-library`) use the folder backend. Clean Up's grace period is tested by passing a later `now` to `planCleanUp` (`desktop/sync-sweep.ts`) instead of ageing objects, so the sweep tests run against every store (`each` in `tests/sync.test.ts`). `smoke-sync` turns *Sync automatically* off, so every sync in it is one it asks for; `smoke-sync-auto` covers automatic sync with a short idle wait (`IMAGEFLOW_SYNC_IDLE_MS`) and automatic syncs slowed down (`IMAGEFLOW_SYNC_TEST_SLOW_MS`), so an edit meets one; `smoke-sync-poll` a book in the background that takes another Mac's changes by itself within a short look interval (`IMAGEFLOW_SYNC_POLL_MS`), with the sync state and warnings agents see over MCP; `smoke-newer-book` a book that ImageFlow 1.2 saved or synced, which is refused and left as it is, on a Mac that cannot run 1.2 and on one that can.

Push notifications from iCloud (#284) need a signed build with the `aps-environment` entitlement: the unit tests cover the subscription over the fake CloudKit and the scheduler that a push starts, not the push itself.

## Flaky tests

CI's hosted Macs have a few slow cores, so a test that waits for the wrong thing, or an app timeout that is too tight, fails there now and then while passing locally. To make such failures show up on a fast Mac, run the scripts at background priority, which keeps them on the efficiency cores (three to four times slower, about like CI), again and again:

```sh
npm run build && node scripts/stage-desktop.mjs
node scripts/stress-smokes.mjs --runs 5 --load 0 smoke-ui-details smoke-quit   # background priority only
node scripts/stress-smokes.mjs --runs 5 smoke-ui-details                       # plus 6 busy loops: far slower than CI
```

The logs of failed runs are kept in `.build/stress/`. Two Swift tests are known to fail now and then on a hosted Mac, and so can stop the build of a release: `UITests.WorkspaceShellTests.testBookWorkspaceViewLayoutModesToolbarAndDividerDrag` and `BookTests.BookDurabilityContractTests.testAConflictIsNoRevisionOnTheDiskUntilOneIsChosen`. Neither is turned off, as the second guards a user's data. If one of them alone failed, rerun the failed job ([Test tags and retries](../releasing.md#test-tags-and-retries)).

When a test times out waiting for the book, `describeBookFrames(page)` from `scripts/ui-actions.mjs` reports what each book view and thumbnail frame shows, read inside the frames. After an edit, wait with `bookShows(page, { since })` until the book view shows the edited revision: a frame marked ready may still be the previous revision's. Close the app in cleanup with `closeApp(app)`, which kills an app that does not quit, so the test's own error is reported instead of the 6-minute script limit.

## Performance at a real book's size

The sample books are small, so they hide costs that only a long book shows. `scripts/heavy-book.mjs` writes a heavy test book to `.build/heavy-book/`: 244 pages, 300 linked photos at camera size, long Markdown stories with front matter, and a Terrain layout whose picture is drawn on a canvas about as slowly as a map's relief. It works offline. The photos are generated once (about 1.8 GB, 1–2 minutes) and kept. `approvals.json` beside the book holds the approvals its linked photos need in a test profile.

```sh
npm run build && node scripts/stage-desktop.mjs
node scripts/bench-edits.mjs            # Add, Delete, Move Down and Duplicate on the heavy book
node scripts/bench-edits.mjs --photo    # also removing a photo from its box with Backspace, and Undo
node scripts/bench-edits.mjs --book ~/Books/Trip.imageflow   # a copy of your own book, with your app's approvals
```

For each edit it reports the first painted frame that shows it (*feedback*), when the book view shows its render (*shown*), and when the window stops changing (*settled*). With a profiling build (`IMAGEFLOW_PROFILE=1 npx vite build`), `--profile` adds the render steps and every picture drawn. A benchmark that shows no photos fails, rather than measuring a book without them.

Older benchmarks are kept beside it; none of them runs in CI. `bench-insert.mjs`, `bench-render.mjs`, `soak-memory.mjs` and `profile-editor.mjs` say how to run them in their header; the table says it for the other two:

| Script | Measures |
| --- | --- |
| `scripts/bench-insert.mjs --book <book>` | Adding a spread to a copy of an existing book, until the book view and thumbnails show it; `--double` for two in a row, `--profile` for CPU profiles of the new render frames. `bench-edits.mjs` covers the same edit on the heavy book. |
| `scripts/bench-render.mjs` | One edit until every book frame is ready, memory, and rapid consecutive edits, on a book built from the starter's spreads. |
| `scripts/soak-memory.mjs` | Memory per process over a long session (edits, spreads, Markdown and Assets windows, presentations) and over closing and reopening a book; `--only` limits the rounds to some of that work. Results are in [`docs/performance/render-2026-12-10`](../performance/render-2026-12-10/README.md). |
| `scripts/bench-authoring.mjs` | The MCP authoring calls on a 300-photo book. Its commands are `prepare`, `prepare-baseline` and `run --app <staged desktop> --label <baseline\|current>`; the [large-book authoring benchmark](../authoring-performance.md) gives the full sequence under *Reproduce*. |
| `scripts/profile-editor.mjs`, `scripts/summarize-editor-profile.mjs` | React commits in the editor, by scenario and component; `profile-editor.mjs` prints the folder it wrote its recordings to, and `node scripts/summarize-editor-profile.mjs <that folder>` prints a line per scenario and writes `summary.json` there. Results of two passes are in [`docs/performance`](../performance/editor-2026-11-15/README.md). |

## Environment variables

Variables that tests, smoke scripts and development builds read. A packaged app ignores the ones that only serve tests and development: `IMAGEFLOW_SYNC_IDLE_MS`, `IMAGEFLOW_SYNC_POLL_MS`, the `IMAGEFLOW_SYNC_TEST_*` delays, `IMAGEFLOW_TEST_NATIVE_APP`, `IMAGEFLOW_LIGHTROOM_MODULES`, `IMAGEFLOW_BENCHMARK`, and the `IMAGEFLOW_DEV_*` and preview-rendering variables. It does read `IMAGEFLOW_SYNC_FOLDER`.

| Variable | Read by | What it does |
| --- | --- | --- |
| `SMOKE_TIMEOUT_MINUTES` | `scripts/run-smokes.mjs` | Time limit per smoke script, after which it and its app are killed. Default 6. |
| `SMOKE_RETRIES` | `scripts/run-smokes.mjs` | How often a script that exits with a failure is run again. Default 1 on GitHub Actions and 0 elsewhere. A script that passes the second time is reported as flaky and does not fail the run; timeouts are not retried. |
| `SMOKE_SHARD` | `scripts/run-smokes.mjs` | `1/2`, `2/2`, …: run every nth of the scripts named, for jobs that run side by side. Same as `--shard=`. |
| `SMOKE_DUMP` | `scripts/smoke-photo-render.mjs` | A file to write the exported PDF's drawing operators to, to see why the clipping check failed. |
| `SMOKE_OTHER` | `scripts/smoke-layout-picture-cache.mjs` | The ID of the spread the script moves to and back from (default `last-notes`). |
| `IMAGEFLOW_HIDE_WINDOW` | the app | `1` keeps windows hidden and out of the Dock, with no native focus or dialogs. The smoke runner sets it unless `--visible` is given. |
| `IMAGEFLOW_TEST_FULL` | `tests/sync.test.ts`, `tests/nightly.ts` | `1` runs every sync scenario, not the core set, and the tests marked `nightly`. Set by `npm run test:unit:full`. |
| `IMAGEFLOW_TEST_TIMINGS` | `scripts/test-timings-reporter.mjs` | With `--timings`: a file to write every test's time and outcome to, as JSON. |
| `IMAGEFLOW_SYNC_TEST_STORE` | `tests/sync.test.ts` | `folder` or `cloudkit`: the store the sync scenarios run against (memory otherwise). Set by `tests/sync-folder-store.test.ts` and `tests/sync-cloudkit-engine.test.ts`, which `--store=` of `scripts/test-unit.mjs` selects. |
| `IMAGEFLOW_SYNC_FOLDER`, `IMAGEFLOW_SYNC_IDLE_MS`, `IMAGEFLOW_SYNC_POLL_MS` | the app | The folder backend and shorter waits for automatic sync; see [setup](setup.md). A packaged app reads only the first. |
| `IMAGEFLOW_SYNC_TEST_SLOW_MS` | the app | Makes each automatic sync wait this long at its start, so a test's edit meets one (`smoke-sync-auto`, `smoke-sync-sending`). |
| `IMAGEFLOW_SYNC_TEST_SENDING_MS` | the app | Makes a sync wait this long while it sends its previews, so `smoke-sync-sending` can read, save and stop during a long first sync. |
| `IMAGEFLOW_TEST_NATIVE_APP` | the app | `1` or `0`: whether this Mac counts as one that can run ImageFlow 1.2, the native app, whatever it is. It decides what a book that 1.2 saved or synced says (`smoke-newer-book`, `smoke-library`, `smoke-compat-books`), not the hand-over. |
| `IMAGEFLOW_SYNC_TEST_DOWNLOAD_MS` | the app | Slows a library download down, so `smoke-library` sees its progress. |
| `IMAGEFLOW_TEMPLATES` | the app | Another template library folder (`smoke-template-library`, `smoke-template-previews`); see [setup](setup.md). |
| `IMAGEFLOW_LIGHTROOM_MODULES` | the app | Another Lightroom Modules folder for **Install Plugin**, so trying the install never touches Lightroom's own. |
| `IMAGEFLOW_CLOUDKIT_ADDON` | `tests/cloudkit-real.ts` | The path of the built CloudKit addon. `npm run test:cloudkit` (`scripts/test-cloudkit.mjs`) sets it; it is not set by hand. |
| `IMAGEFLOW_DEV_SERVER`, `IMAGEFLOW_DEV_STATE`, `IMAGEFLOW_DEV_SAMPLE`, `IMAGEFLOW_DEV_PORT` | the app, `vite.config.ts` | Set by `npm run dev` (`scripts/dev.mjs`): the Vite server the windows load from, the file that remembers which books were open, the sample folder used in place of the staged one, and the server's port. Not set by hand. |
| `IMAGEFLOW_RENDER_TEMPLATE_PREVIEWS`, `IMAGEFLOW_SAMPLE` | the app | Set by `scripts/render-template-previews.mjs` during packaging: render the built-in templates' opening spreads into this folder, from these sample books, and quit. |
| `IMAGEFLOW_PROFILE` | `vite build` | `1` builds the renderer with render timings for the benchmarks above. |
| `IMAGEFLOW_BENCHMARK` | the app | Set by `scripts/bench-authoring.mjs`; see the [benchmark](../authoring-performance.md). |
| `IMAGEFLOW_APP` | `.claude-plugin/imageflow-mcp.sh` | The ImageFlow.app whose MCP bridge the Claude plugin starts, when it is not in `/Applications` or `~/Applications`. Not read by the app or the tests. |

## Before a pull request: the tests on a Mac

**Before you open or update a pull request that touches Swift or desktop code, commit, push the branch, and run on a Mac:**

```sh
npm run test:pr
```

It compares the branch with the base of its pull request, runs what the change needs, and posts the result to the commit as the status `local/swift` or `local/desktop`. **A pull request that needs one of them and has no green one on its last commit is not ready to merge.** Nothing on GitHub enforces this: `check` only warns. A new commit needs a new run, also after a rebase. This holds for agents as for people.

| Suite | Runs | Needed for |
| --- | --- | --- |
| `local/swift` | Xcode builds the app, its in-app tests and the tests of the Swift package, and runs the latter; then `swift test` of `mac/AgentHelper`, and an optimized build of the app | the Swift packages, the build of the app, and the parts of the Electron app that they have to match. Not on `maintenance/1.1` |
| `local/desktop` | `npm run test:desktop:smoke -- --visible`. **It opens windows and takes the keyboard for a few minutes** | anything but files that no smoke script reads (`site/`, `viewer/`, `mac/`, workflows, decision records, benchmarks, images, the README) |

`scripts/ci-changes.mjs` has the exact rule, and `scripts/mac-suites.mjs` the steps, which hosted Macs run too. `--swift`, `--desktop` and `--all` run suites whether needed or not, `--base <branch>` compares with another branch, and `--no-status` posts nothing. Statuses are posted with the GitHub CLI (`gh auth login`), and only if the commit is what was tested: nothing uncommitted before or after, and pushed to `origin`. A run that you interrupt posts nothing. One that hangs is stopped after 45 minutes (Swift) or 20 (desktop) and posts a failure. The statuses say the versions of macOS and Swift and the number of tests, nothing else of your Mac. The command keeps the display awake, does not start the smoke tests while the screen is locked, and waits while other checks of the app run on this Mac (`/tmp/imageflow-checks.lock`). It does not install packages, but stops if those installed are not the ones of `package-lock.json`. `npm run test:mac` is another command: all checks of the native app ([`mac/README.md`](../../mac/README.md)).

What is lost against hosted runs for each pull request:

- **The hosted Macs have an older Swift (6.3.3, of Xcode 26.6) than Xcode 27.** Code that only the older one refuses is no longer found in the pull request, but in the nightly run, at the version commit, or at the latest in the build of the release, which is made with it and stops before anything is signed. When it matters, for example after a change of concurrency or generics, [build with that toolchain](../../mac/README.md) on your Mac, or start the hosted job on the branch: `gh workflow run packaged.yml --ref <branch>`.
- **The branch is tested, and not what merging it makes.** A hosted run tested the pull request merged into its base. The command warns if the branch is behind, and the status says by how many commits. Rebase first if what is new there may touch your change.
- A developer's Mac is faster and has another screen, so a [flaky test](#flaky-tests) or a layout for a small screen may fail only on a hosted one.
- The status is the word of whoever ran the tests: everybody who may write to the repository can post one.
- A pull request from a fork gets no status from its author, who may not post to this repository. Whoever merges it reads the change first, as it runs on their Mac, and then runs `gh pr checkout <number> && npm ci && npm run test:pr`. That posts the status, as the commit is the head of a pull request here.

Keep the pull request suites lean: a new smoke script or a slow test suite goes into `npm run test:desktop`, unless it guards something a pull request is likely to break.

The scripts of `test:desktop:smoke` are named in `package.json`: details of the editor's interface, presentation windows, the main end-to-end run of imports, editing, rendering and saves, print export and covers, opening and closing books, and the updater and quitting.

## Continuous integration

GitHub Actions runs:

The **CI** workflow (`ci.yml`) runs on every pull request and every push to `main` and to the maintenance branch of 1.1 (`maintenance/1.1`, [Two release lines](native-release.md#two-release-lines)). It has one job, **check**, on Linux: build, app/template/API type checks and unit tests (`npm run test:unit`, without the sync engine reruns per store), and `npm run compat:report`, which lists changes to the book format, the template API and the MCP tool shapes against `tests/compat/api-snapshot.json` and fails for one that breaks it ([`tests/compat/README.md`](../../tests/compat/README.md)). No pull request and no ordinary merge takes a hosted Mac: [the tests that need one](#before-a-pull-request-the-tests-on-a-mac) are run on yours. The last step of `check` warns if their result is missing on a pull request, and never fails.

Other workflows:

- **Pages** (`pages.yml`): site build and internal link checks on every pull request, with documentation and update feeds published together from `main`. See [Documentation site](docs-site.md).
- **Packaged app** (`packaged.yml`): what a version commit gets, that is, a push to `main` or to the maintenance branch that changes the version in `package.json`: one job on one hosted Mac, without release credentials. For the native app it runs the Swift tests and the checks of the release build, for about three quarters of an hour; for the Electron app the packaged tests and the desktop smoke tests. The desktop smoke tests do not run for a version of the native app: `main` releases no Electron app, and the nightly suite covers the shared editor. Start it from Actions for any other commit or branch, for example after a change to the build or the packaging. It is an early warning before the tag. Neither pull requests nor releases wait for it: the Release workflow runs every one of its steps itself, before anything is signed, and is the gate (`tests/release-workflow.test.ts` holds it to that).
- **Signed upgrade test** (`upgrade-test.yml`): real signed upgrades between four builds, in the protected `release` environment. Started by hand on an existing version tag; the Release workflow has the same steps in its job for the Electron app; see [Automated signed upgrade test](../releasing.md#automated-signed-upgrade-test).
- **Template screenshots** (`template-screenshots.yml`): regenerates `docs/images/` from the built-in samples and opens a pull request with them. Started by hand from `main`; see [Template screenshots](docs-site.md#template-screenshots).
- **Release** (`release.yml`): on a version tag; see [Releasing](../releasing.md).
- **Restart jobs without a runner** (`rerun-unacquired.yml`): GitHub is short of hosted Macs, and cancels a job that none took ("The job was not acquired by Runner…"). When a run of a workflow with a Mac job ends like that, this starts its failed jobs again after 2, 4, 6 and 8 minutes, four times at most. It leaves a run alone that a person cancelled, or that a newer run for the branch replaced (for **Packaged app** only one that builds). A job that really failed is not repeated: if another job of the same run was lost, only that one starts again (`scripts/rerun-unacquired.mjs`; `--dry-run` with `GH_REPO`, `RUN_ID` and `RUN_ATTEMPT` says what it would do with a run). `desktop-full-rerun.yml` does so once for a nightly run in which another job really failed.

The **Full desktop suite** workflow runs the complete desktop suite nightly on `main` (02:30 UTC; on the maintenance branch only when started by hand), in jobs that run side by side: the full unit tests (`--full --without-stores`), the sync scenarios against each other store (`--full --store=…`), and every smoke script in two halves (`SMOKE_SHARD`), among them `smoke-sync-auto`, `smoke-sync-settings` and `smoke-library`, so a breakage shows up the day after the merge that caused it; start it from Actions to check a branch or release candidate. Each smoke script has a time limit (`SMOKE_TIMEOUT_MINUTES`, default 6), and the run reports every failing script at the end. The release workflow runs packaged-app checks. Review UI appearance and animation manually.

Use `npm run test:updates` for the focused updater and quit checks. `npm run test:upgrade:signed` exercises real signed upgrades; see [Automated signed upgrade test](../releasing.md#automated-signed-upgrade-test) for its requirements.

For branch protection, require `check` alone. The `local/…` statuses cannot be required: a pull request that does not need them would wait for them for ever.
