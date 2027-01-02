# Testing and CI

```sh
npm run test:unit       # the tests of the code in TypeScript
npm run test:pr         # what a pull request needs tested on a Mac, with the result on its commit
npm run test:mac        # all Swift tests and all checks of the app
```

The app and the rules of a book are written in Swift, and [`mac/README.md`](../../mac/README.md) describes their tests: those of the Swift package, those in the running app, and the checks of other processes.

`npm run test:unit` runs `tests/*.test.ts` in Node: what `src/` has for the pages of a book, the [web viewer](../../viewer/README.md), the update feeds, the scripts and workflows of a release, and the generated files. Name files to run only those (`npm run test:unit -- layouts edit-bar`); `-- --timings` prints the slowest files and tests. `tests/compat` has books as ImageFlow 1.0 saved them, which the Swift tests open too ([`tests/compat/README.md`](../../tests/compat/README.md)). The rules of a book were tested here until they were only in Swift; [Rule coverage](rule-coverage.md) says where those tests went.

One of these files opens a browser: `tests/viewer-end-to-end.test.ts` builds the web viewer, serves it on its two origins with the code of its Worker, and has an installed Google Chrome read two books from a fake iCloud, one as ImageFlow 1.1 syncs it and one as the native app does. It passes when "Opening…" goes away and frames of the render origin show a sheet with its heading, its photo and its text, and fails for a request to anywhere else or an error that no page caught. Run it alone with `npm run test:unit -- viewer-end-to-end`, in about three seconds. Without Chrome it is skipped on your computer and fails in CI.

The Electron app is tested on its own branch, `maintenance/1.1`, with the smoke tests, benchmarks and variables that [its copy of this page](https://github.com/wirhabenzeit/imageflow/blob/maintenance/1.1/docs/development/testing.md) describes.

## Flaky tests

No test is known to fail now and then. One that does is fixed at its cause, or removed if it tests nothing that ships; it is not rerun until it passes. When the Swift tests fail, the log says what each failed test said (`scripts/mac-suites.mjs`), also on a hosted Mac, where the result bundle is gone with the runner.

## Environment variables

Those of the app and its checks are in [`mac/README.md`](../../mac/README.md). Beside them:

| Variable | Read by | What it does |
| --- | --- | --- |
| `IMAGEFLOW_TEST_TIMINGS` | `scripts/test-timings-reporter.mjs` | With `--timings`: a file to write every test's time and outcome to, as JSON. |
| `IMAGEFLOW_APP` | `.claude-plugin/imageflow-mcp.sh` | The ImageFlow.app whose MCP bridge the Claude plugin starts, when it is not in `/Applications` or `~/Applications`. Not read by the app or the tests. |

## Before a pull request: the tests on a Mac

**Before you open or update a pull request that touches Swift code, commit, push the branch, and run on a Mac:**

```sh
npm run test:pr
```

It compares the branch with the base of its pull request, runs what the change needs, and posts the result to the commit as the status `local/swift`. **A pull request that needs it and has no green one on its last commit is not ready to merge.** Nothing on GitHub enforces this: `check` only warns. A new commit needs a new run, also after a rebase. This holds for agents as for people.

`local/swift` means that Xcode builds the app, its in-app tests and the tests of the Swift package, and runs the latter; then that the portable modules build for iPadOS (`mac/check-ios.mjs`, for which Xcode needs its iOS platform), `swift test` of `mac/AgentHelper`, and an optimized build of the app. It is needed for the Swift packages and the build of the app.

`scripts/ci-changes.mjs` has the exact rule, and `scripts/mac-suites.mjs` the steps, which hosted Macs run too. `--swift` runs them whether needed or not, `--base <branch>` compares with another branch, and `--no-status` posts nothing. Statuses are posted with the GitHub CLI (`gh auth login`), and only if the commit is what was tested: nothing uncommitted before or after, and pushed to `origin`. A run that you interrupt posts nothing. One that hangs is stopped after 45 minutes and posts a failure. The statuses say the versions of macOS and Swift and the number of tests, nothing else of your Mac. The command keeps the Mac awake. It does not install packages, but stops if those installed are not the ones of `package-lock.json`. `npm run test:mac` is another command: all checks of the native app ([`mac/README.md`](../../mac/README.md)).

What is lost against hosted runs for each pull request:

- **The hosted Macs have an older Swift (6.3.3, of Xcode 26.6) than Xcode 27.** Code that only the older one refuses is no longer found in the pull request, but in the nightly run, at the version commit, or at the latest in the build of the release, which is made with it and stops before anything is signed. When it matters, for example after a change of concurrency or generics, [build with that toolchain](../../mac/README.md#the-compiler-of-the-hosted-macs) on your Mac, or start the hosted job on the branch: `gh workflow run packaged.yml --ref <branch>`.
- **The branch is tested, and not what merging it makes.** A hosted run tested the pull request merged into its base. The command warns if the branch is behind, and the status says by how many commits. Rebase first if what is new there may touch your change.
- A developer's Mac is faster and has another screen, so a [flaky test](#flaky-tests) or a layout for a small screen may fail only on a hosted one.
- The status is the word of whoever ran the tests: everybody who may write to the repository can post one.
- A pull request from a fork gets no status from its author, who may not post to this repository. Whoever merges it reads the change first, as it runs on their Mac, and then runs `gh pr checkout <number> && npm ci && npm run test:pr`. That posts the status, as the commit is the head of a pull request here.

Keep these tests quick: a slow one is skipped there and runs at night (`IMAGEFLOW_FULL_TESTS`, [`mac/README.md`](../../mac/README.md)).

## Continuous integration

The **CI** workflow (`ci.yml`) runs on every pull request and every push to `main`. It has one job, **check**, on Linux: build, app/template/API type checks and unit tests (`npm run test:unit`), and `npm run compat:report`, which lists changes to the book and sync formats, the template API and the MCP tool shapes against `tests/compat/api-snapshot.json` and fails for one that breaks it ([`tests/compat/README.md`](../../tests/compat/README.md)). No pull request and no ordinary merge takes a hosted Mac: [the tests that need one](#before-a-pull-request-the-tests-on-a-mac) are run on yours. The last step of `check` warns if their result is missing on a pull request, and never fails.

Other workflows:

- **Pages** (`pages.yml`): site build and internal link checks on every pull request, with documentation and update feeds published together from `main`. See [Documentation site](docs-site.md).
- **Packaged app** (`packaged.yml`): what a version commit gets, that is, a push to `main` that changes the version in `package.json`: one job on one hosted Mac, without release credentials. It runs the Swift tests and the checks of the release build, for about three quarters of an hour. Start it from Actions for any other commit or branch, for example after a change to the build or the packaging. It is an early warning before the tag. Neither pull requests nor releases wait for it: the Release workflow runs every one of its steps itself, before anything is signed, and is the gate (`tests/release-workflow.test.ts` holds it to that).
- **Release** (`release.yml`): on a version tag; see [Releasing](../releasing.md).
- **Restart jobs without a runner** (`rerun-unacquired.yml`): GitHub is short of hosted Macs, and cancels a job that none took ("The job was not acquired by Runner…"). When a run of a workflow with a Mac job ends like that, this starts its failed jobs again after 2, 4, 6 and 8 minutes, four times at most. It leaves a run alone that a person cancelled, or that a newer run for the branch replaced (for **Packaged app** only one that builds). A job that really failed is not repeated: if another job of the same run was lost, only that one starts again (`scripts/rerun-unacquired.mjs`; `--dry-run` with `GH_REPO`, `RUN_ID` and `RUN_ATTEMPT` says what it would do with a run).

The **Full desktop suite** workflow (`desktop-full.yml`) runs `node scripts/mac-suites.mjs nightly` on `main` (02:30 UTC): the Swift tests with nothing left out, the build for iPadOS, the tests of `mac/AgentHelper`, whether an archive of Xcode is the app of `mac/build.sh --release` (`mac/checks/archive.mjs`, with the checks of a release on that archive), and the tests in the running app. So a breakage shows up the day after the merge that caused it. Start it from Actions to check a branch or a release candidate. Review the look of the app and its animation by hand.

The maintenance branch of 1.1 has workflows of its own by the same names, which run for its pushes, pull requests and tags ([Two release lines](native-release.md#two-release-lines)).

For branch protection, require `check` alone. `local/swift` cannot be required: a pull request that does not need it would wait for it for ever.
