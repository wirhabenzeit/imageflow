# Releasing ImageFlow for Mac

**The version decides which app is released.** Below 1.2.0, with all prereleases of 1.1, it is the Electron app; from 1.2.0-beta.1 on it is the native app (`scripts/release-app.mjs` has the rule). Each is tagged on its own branch and released by the workflow and the scripts of that branch: the native app on `main`, a 1.1.x on the maintenance branch `maintenance/1.1` ([Two release lines](development/native-release.md#two-release-lines), with [the steps of a 1.1.x](development/native-release.md#a-repair-release-from-the-maintenance-branch)). This page is about a release from `main`, and about what both have in common: the feeds, the tags and the retries. What is particular to the Electron app, such as its packaged tests and its signed upgrade test, is in [the copy of this page on its branch](https://github.com/wirhabenzeit/imageflow/blob/maintenance/1.1/docs/releasing.md). [Releasing the native Mac app](development/native-release.md) has the build, the signing, the updates and [the order of the first releases](development/native-release.md#the-order-of-the-releases).

The **Release** workflow builds Apple silicon downloads when a `v*.*.*` tag is pushed. It checks the tag against `package.json` and verifies that the tagged commit belongs to `origin/main` (`scripts/release-branch.mjs`), then builds and tests the Developer ID signed app, notarizes and staples the app and DMG, then stages the ZIP, the DMG and what the update feeds are made of in a draft with generated notes and automatically publishes beta and stable releases. A tag alone is enough: every check a release needs runs in that workflow, before it publishes. Approving the protected **release** environment is the only release approval. The workflow explicitly starts **Pages** on `main` to refresh and verify the update feeds. Rehearsal and other experimental prerelease tags remain drafts. Ordinary PR checks stay separate.

The seven release secrets in [Mac signing and notarization](signing.md) (six for signing and notarization, and the provisioning profile for iCloud) must be configured in the protected **release** environment first, with no repository-level copies. It also needs `SPARKLE_ED_PRIVATE_KEY`, [the key of its updates](development/native-release.md#the-key-of-the-updates). It accepts only `v*` tags, requires approval by `wirhabenzeit`, and disables administrator bypass. The repository is public, so release downloads and channel feeds are accessible without credentials; they would stop working for users if it were made private.

## Prepare and tag

1. On a release-preparation branch, choose the version and update both package files:

   ```sh
   npm version 1.2.0 --no-git-tag-version
   ```

   It also writes `mac/Config/Version.xcconfig`, the version as Xcode reads it.

   Then record the built-in templates this version ships, so books made from them stay trusted for their network sites after a later update changes them:

   ```sh
   node scripts/released-templates.mjs
   ```

   Commit `package.json`, `package-lock.json`, `mac/Config/Version.xcconfig` and `sample/released-templates.json`, open a PR, and merge after checks pass. The release workflow stops before approval when a built-in template's hash is missing from that list. To withdraw trust from a released built-in, for example because a site it uses changed owner, remove its hash in a later release. **ImageFlow → About ImageFlow** shows this version.

   The third-party notices need no step: every build writes `Acknowledgements.txt` from what it ships and stops when a shipped package has no licence text (`mac/acknowledgements.mjs`). After changing the Photobook starter's packages, run `node scripts/generate-notices.mjs --refresh-vendored`, which also writes the licence files of the packages inside MapLibre's published bundles back into the starter's `template/vendor/LICENSES/`; a dependency rebuild of the starter leaves them out, and `node scripts/generate-notices.mjs --starter-licences` alone restores them.

   Merging this commit starts the **Packaged app** workflow, as it does for every push to `main` that changes the version in `package.json`. On one hosted Mac it builds the app and runs the Swift tests (`node scripts/mac-suites.mjs swift`), `mac/checks/release.mjs` and `mac/checks/upgrade.mjs`. It is the first time that a hosted Mac, with its older Swift, sees what was merged since the last version, or the last nightly run. **It is an early warning, not a condition:** the release runs all of these steps again on the tagged commit before it signs anything. But a failure there costs the version, so wait for a green run unless you are in a hurry. For any other commit, start it from **Actions → Packaged app**, for example after a change to the build or the packaging: nothing else notices a break there before the next version.

2. From the merged commit on `main`, create and push the matching tag:

   ```sh
   git switch main
   git pull --ff-only
   git tag -a v1.2.0 -m "ImageFlow 1.2.0"
   git push origin v1.2.0
   ```

   `v1.2.0` must match `package.json` version `1.2.0` exactly. A mismatch, a version of the Electron app or a commit outside `origin/main` fails before release approval or credential access. Semver build metadata (`+...`) is rejected because the updater does not treat it as a distinct version; use a new version or a prerelease suffix instead.

3. In **Actions → Release**, review the tagged commit and approve the pending **release** environment deployment. The app is built and tested before the approval, in a job without credentials; the approval is for the job that signs it ([The workflow](development/native-release.md#the-workflow)). Once all checks succeed, it publishes the release and starts the Pages feed refresh. Wait for both workflows to succeed. The published release has [these files](development/native-release.md#what-a-release-publishes). A release that lacks one of them, or has one of the Electron app, is not published.

## Published downloads

**Notes written by hand.** The release has the list of pull requests that GitHub generates, and the updater shows it. For what people have to know before they update, put `docs/release-notes/<version>.md` (such as `1.2.0.md`) on the branch before the tag: the draft has it above the generated list (`scripts/release-draft.mjs`).

After approval and successful automated checks, the release is public under **GitHub → Releases**. Review the generated notes and download the DMG for an installation spot check. On an Apple silicon Mac that has not run ImageFlow before, open it, drag ImageFlow to Applications, eject the disk image, then launch the installed app. Check that Gatekeeper accepts it, **About ImageFlow** shows the expected version, and a new book made from a built-in template opens, accepts a few imported photos and exports a proof PDF.

No separate **Publish release** click is needed for beta or stable tags. Keep all assets attached under their original names. The built-in updater uses the public ZIP.

## Test tags and retries

For a full workflow rehearsal, use an unused prerelease version such as `1.2.0-test.1`, merge that version through a PR onto the branch of its app, then tag the merged commit `v1.2.0-test.1`. The version chooses the app and the branch here too: `1.1.0-test.1` and every version below 1.2 rehearses the Electron release, from the maintenance branch, and `1.2.0-test.1` the native one, from `main`. Such tags produce drafts also marked **prerelease**. Leave the test draft unpublished. Drafts and rehearsal prereleases (`-test.N`) are excluded from both update feeds. Published `-beta.N` releases enter only the beta feed. A tag on an unmerged feature/test branch is deliberately rejected before credential access; no bypass is provided for rehearsals.

**If a test fails before the signing**, nothing was signed or published, and there is no draft. If the code is wrong, fix it on the branch, and release a new version with a new tag. If the test fails only now and then, [fix the test](development/testing.md#flaky-tests) all the same: `build-native` can be rerun for the same tag without an approval, but the next release would stop at it again.

A job that no hosted Mac took ("The job was not acquired by Runner…") is started again by itself, up to four times (`rerun-unacquired.yml`). If it is a job that signs, approve the **release** environment again; what the other jobs built is kept.

If the failure is transient or external, such as an Apple service outage, a network error or misconfigured secrets, fix that cause and rerun the failed jobs for the same tag. A rerun uses the original tagged commit and its workflow/scripts. If a fix needs a code change, merge it onto `main`, bump to a new version (for example, the next prerelease), and push a new matching tag. Leave any failed draft unpublished or delete it; do not move an existing release tag.

Existing draft assets can be replaced on a rerun. Draft creation requires an explicit not-found response and a successful complete lookup of pending drafts; authentication, network, rate-limit and server errors stop the job. Multiple drafts for the same tag also stop the job for manual resolution. The workflow refuses to modify an already published release; release a new version for a published-build fix.

Signing and notarization child output streams directly to Actions, including before failure or cancellation. `notarytool` still waits internally for Apple's final response; if a run is interrupted before it reports a submission ID, use `xcrun notarytool history` with the same API credentials to find it, then `xcrun notarytool log <id>` to inspect it.

Signing credentials are imported only for the separate signing and notarization operations and removed immediately afterward; the API key file exists only during notarization. Only the files of the release pass to the job that stages the draft; publication follows automatically after it validates them. Publication and feed refresh use separate jobs, so a failed feed dispatch can be retried without modifying the published release. Action artifacts are retained for seven days; the assets attached to the draft release remain there.

## Stable and beta updates

The native app has [feeds of its own](development/native-release.md#updates) below `updates/native/`: a signed appcast for each channel, and [one pinned release](development/native-release.md#the-pinned-release) that the Electron app hands over to, which a new release does not change. The Electron app reads small JSON feeds published with the documentation at imageflow.uk, which name only versions below 1.2:

- Stable: `https://imageflow.uk/updates/stable/darwin-arm64/RELEASES.json`
- Beta: `https://imageflow.uk/updates/beta/darwin-arm64/RELEASES.json`

Builds before 1.0.0 read the same files under `https://wirhabenzeit.github.io/imageflow/updates/` and refuse redirects, so the **Pages** workflow keeps publishing them there too (see [Documentation site](development/docs-site.md#checks-and-publishing)).

The signed ZIPs remain GitHub Release assets. **Settings → General → Updates → Channel** selects Stable or Beta. Until a channel is chosen there, the app follows the version it is running and stores nothing: a `-beta.N` build checks Beta, a final release checks Stable, so a tester who installs a beta and never opens Settings moves to Stable with the final release that beta leads to. A chosen channel is stored in `settings.json` and survives upgrades, with one exception: the betas up to beta.30 stored `"updateChannel": "beta"` with every settings write, chosen or not, so the first final release that runs on a profile drops a stored Beta, once, and records that as `updateChannelGraduated`. A channel chosen in beta.31 or later, or in any final release, is stored with that mark, so it stays through later betas and final releases; a stored Stable is never dropped. Beta receives both beta and final releases, choosing the greatest semantic version. Stable receives final releases only. Switching to Stable never downgrades a newer beta: stable updates resume once a newer final release exists. Channel changes are disabled while a check/download or staged update is in progress. Going back to beta.30 or earlier by hand resets all settings, sync included: those builds reject a `settings.json` holding a key they do not know, such as `updateChannelGraduated`.

The app compares semantic versions before starting Electron's native updater. It validates the channel head against a versioned per-release payload, then asks Squirrel.Mac to download, verify and install the ZIP using server mode. This handles `1.0.0-beta.10 → 1.0.0` correctly; Squirrel's static-JSON numeric comparison would consider that a downgrade. No separate updater framework or dynamic update server is needed. The SHA-256 digest and size in the payload are informational: Squirrel downloads the ZIP from its URL and accepts it only if the contained app satisfies the running app's code-signing requirement (same Developer ID team and bundle ID). That signature check, not the digest, protects installation.

**Pages** regenerates both channel heads after every push to `main` and after a release is published, edited, unpublished or deleted. It can also run manually. It reads all release pages, ignores drafts, rehearsal/alpha/RC versions and incomplete platform assets, validates the expected GitHub ZIP URL and GitHub's SHA-256 asset digest, and selects by SemVer rather than publication date. An API or metadata error stops deployment, preserving the existing site. With no published release, the feed explicitly reports no available version. The same step writes `updates/downloads.json`, the DMG of each channel head, for the **Download for Mac** button on the documentation home page: it offers the stable DMG once one exists, the beta DMG until then, and the releases page if neither loads. Apple silicon is shipped; the x64 feed remains empty until matching x64 assets exist.

Publishing, editing, unpublishing or deleting a release starts the **Pages** workflow on `main`; it doesn't deploy from the release's tag. (For `v1.0.0-beta.3`, deployments made in the tag context reported success but GitHub Pages kept serving the previous site, so the beta feed stayed empty until `main` deployed again.) Every deployment ends with a **verify** job that waits for the live stable and beta feeds to announce the versions just built, so a deployment that doesn't go live turns the run red. After publishing, check that this run succeeded.

GitHub Pages is configured to use Actions, with its protected `github-pages` environment allowing `main` and `v*` tags. To keep it working:

1. Keep the default site URL above stable (feed requests refuse redirects, so adding a Pages custom domain would make every check fail until the app's feed URL changes) and retain the environment's `main` and `v*` policies (published-release events run in their tag context).
2. Run **Actions → Pages** from `main`. Check that both URLs return JSON without credentials. Published beta assets must also be downloadable without credentials.
3. Keep `.github/workflows/pages.yml` as the only Pages deployment workflow. It builds the documentation, copies that output into `.build/pages/`, and generates `updates/` alongside it before uploading one artifact. Every main push and release refresh rebuilds both components. PR builds validate without deploying. Feed/API or documentation build failures stop the entire deployment, preserving the previously published site.

Publishing either beta or stable uses the same path: update package files, merge onto `main`, push the matching tag, and approve the protected release environment. Successful tests, signing and notarization automatically lead to publication and a Pages refresh. The workflow uses an explicit `workflow_dispatch`: publishing with `GITHUB_TOKEN` does not trigger another release-event workflow. Pages verifies the live feeds after deployment; if its run fails, retry that Pages run rather than publishing again.

Until the first stable release exists, betas are automatically marked as GitHub's latest full release so the repository shows the current download. After that, betas are marked as prereleases and leave the stable release as Latest, and a final version becomes Latest only if no later final version is published (a 1.1.x after 1.2.0 does not). The version decides the updater channel regardless of that GitHub flag: `-beta.N` enters only the beta feed, and final versions enter stable and beta. Rehearsal (`-test.N`) and other experimental prerelease tags stay unpublished drafts.

## Updates in the app and their tests

What the native app does with an update, and how that is tested, is in [Releasing the native Mac app](development/native-release.md#updates). For the Electron app, with its signed upgrade test, see [the page on its branch](https://github.com/wirhabenzeit/imageflow/blob/maintenance/1.1/docs/releasing.md#automated-signed-upgrade-test). That test is part of every release of a 1.1.x. Its own workflow, `upgrade-test.yml`, can no longer be started by hand: GitHub starts a workflow by hand only if the default branch has it.

## 1.0 freeze

The freeze was carried out in the release-preparation PR of 1.0.0, in December 2026: the commit tagged `v1.0.0` is the commit the frozen files describe. Since then the contract-1 baseline is fixed ([ADR 0008](decisions/0008-baseline-freeze-at-release.md)), the compatibility books never change, and the book format, the template API and the MCP tools change only by addition (#77): CI fails a pull request that removes or changes an entry of the surface. The steps are kept as a record, and as the model for a later contract; the scripts of the Electron app that they name are on `maintenance/1.1`.

1. On the release-preparation branch, after `npm version 1.0.0 --no-git-tag-version` and `node scripts/released-templates.mjs`, with every change meant for 1.0.0 already on `main`.
2. Recreate the compatibility books from the built-in starters as they ship, and record what they are:

   ```sh
   node scripts/compat-books.mjs --write
   ```

   Then update `tests/compat/expected.json` (format, page count and trim size of each book, and the warnings a sample shows on purpose; a failed assertion of `scripts/smoke-compat-books.mjs` names the value it found) and check the books with `node scripts/test-unit.mjs` and `npm run build && node scripts/stage-desktop.mjs && node scripts/run-smokes.mjs smoke-compat-books`.
3. Record the compatibility surface, and check that the report is clean in strict mode:

   ```sh
   npm run compat:snapshot
   npm run compat:report -- --strict
   ```

4. Make CI strict. In `.github/workflows/ci.yml`, the step **Report compatibility surface changes** becomes `run: npm run compat:report -- --strict`, and its comment says that a removed or changed entry fails. Pushing a workflow file needs a credential with the `workflow` scope.
5. In `.github/workflows/release.yml`, add the provisioning profile to the `env` of **Validate release credentials before building**, so a missing profile stops the release before the build and not only at signing (`scripts/release-secrets.mjs` checks it as soon as the step passes it):

   ```yaml
   APPLE_PROVISIONING_PROFILE_BASE64: ${{ secrets.APPLE_PROVISIONING_PROFILE_BASE64 }}
   ```
6. Replace the "not frozen yet" wording with the rule that now holds (removed or changed entries fail; the books never change again) in:
   - `scripts/compat-api.mjs` (the header comment and the `advice` text),
   - `tests/compat/README.md` (the introduction, "Until the release, recreate the books…", "It never fails the build" and the last paragraph),
   - `scripts/compat-books.mjs` (its header: from now on it is not run),
   - `src/runtime-exports.ts` (the comments above `contract1Capabilities` and `capabilities`: the baseline is the list as of `v1.0.0`; later features are appended to `capabilities` only and declared in `requires`),
   - `docs/template-api/compatibility.md` ("Extensions after the first public release will use `requires`" becomes the present rule), followed by `npm run generate:docs`.
7. In [ADR 0007](decisions/0007-template-v1-baseline.md), [ADR 0008](decisions/0008-baseline-freeze-at-release.md) and [ADR 0009](decisions/0009-page-templates.md), state that "the first public release" is 1.0.0, tagged `v1.0.0`, not the public betas before it, and that `contract1Capabilities` at that tag is the frozen baseline. In this section, replace the first paragraph with the date of the freeze.
8. Commit, open the PR, merge after checks pass, and tag and publish `v1.0.0` as in [Prepare and tag](#prepare-and-tag).
9. Once `v1.0.0` is published and is GitHub's Latest release, mark the betas before it as pre-releases. They were published as full releases while no final release existed:

   ```sh
   gh release list --limit 100 --json tagName,isPrerelease --jq '.[] | select(.tagName | test("-beta\\.")) | select(.isPrerelease | not) | .tagName' |
     while read -r tag; do gh release edit "$tag" --prerelease; done
   gh release view v1.0.0 --json isLatest,isPrerelease
   ```

   Each edit starts a **Pages** run; the feeds do not change, since the version decides the channel, not this flag. Check that the last run succeeded and that the stable feed announces 1.0.0.
10. Close #77 with a link to the release commit.

After the freeze, a pull request that removes or changes an entry of the surface fails `check`. Extending the surface (a new optional field, a new capability in `capabilities`, a new tool) is reported, and the pull request updates the snapshot with `npm run compat:snapshot`.

## Release-candidate checks for 1.0.0

Clean-Mac Gatekeeper acceptance (#73), live auto-update and the signed-upgrade workflow (#74), a real print (#78), a real MCP client against the packaged app (#79), the rendering and memory profile (#338) and real iCloud sync were checked on the betas before 1.0.0; #464 records the results. The rejections of a newer book format, a later template contract and an unknown required capability (#77) are checked in the signed app by every release: `scripts/smoke-compat-books.mjs --packaged` is part of `npm run test:packaged:existing`.
